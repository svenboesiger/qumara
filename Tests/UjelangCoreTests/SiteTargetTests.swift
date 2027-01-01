import Foundation
import Testing
@testable import UjelangCore

@Suite("Monthly target")
struct SiteTargetTests {
    /// Day buckets from `first` on, oldest first, with the visits given.
    private func days(from first: DayStamp, visits: [Int]) -> [SparklinePoint] {
        visits.enumerated().map { offset, count in
            SparklinePoint(dateKey: first.adding(days: offset).matomoString, visits: count)
        }
    }

    // MARK: - Progress

    @Test func progressCountsOnlyTheLastBucketsMonth() throws {
        // 31 buckets from 2026-12-20 to 2027-01-19: twelve days of December, then nineteen of January.
        let buckets = days(from: DayStamp(year: 2026, month: 12, day: 20), visits: Array(repeating: 1000, count: 12) + Array(1...19))
        #expect(buckets.count == 31)
        #expect(buckets.last?.dateKey == "2027-01-19")
        let progress = try #require(TargetProgress.make(target: 500, days: buckets))
        #expect(progress.monthKey == "2027-01")
        #expect(progress.visits == (1...19).reduce(0, +))
        #expect(progress.target == 500)
        #expect(progress.fraction == 190.0 / 500.0)

        // The order the buckets come in doesn't matter, and a key that is no day counts for nothing.
        let shuffled = buckets.reversed() + [SparklinePoint(dateKey: "2027-01", visits: 9999), SparklinePoint(dateKey: "", visits: 7)]
        #expect(TargetProgress.make(target: 500, days: Array(shuffled)) == progress)

        #expect(TargetProgress.make(target: 500, days: []) == nil)
        #expect(TargetProgress.make(target: 500, days: [SparklinePoint(dateKey: "week 3", visits: 4)]) == nil)
        // A target that is none has no progress.
        #expect(TargetProgress.make(target: 0, days: buckets) == nil)
    }

    @Test func forecastUsesCompleteDaysOnly() throws {
        // Nine complete days of 100 visits, and a tenth, today, that has only 10 so far: June has 30 days.
        let buckets = days(from: DayStamp(year: 2027, month: 6, day: 1), visits: Array(repeating: 100, count: 9) + [10])
        let progress = try #require(TargetProgress.make(target: 2500, days: buckets))
        #expect(progress.visits == 910)
        #expect(progress.forecast == 3000)

        // A busy today doesn't raise it either.
        let busy = days(from: DayStamp(year: 2027, month: 6, day: 1), visits: Array(repeating: 100, count: 9) + [5000])
        #expect(TargetProgress.make(target: 2500, days: busy)?.forecast == 3000)

        // Rounded to whole visits: 7 visits in 3 days of a month of 31.
        let odd = days(from: DayStamp(year: 2027, month: 7, day: 1), visits: [2, 2, 3, 1])
        #expect(TargetProgress.make(target: 10, days: odd)?.forecast == 72)
    }

    @Test func forecastIsNilOnTheFirst() throws {
        let buckets = days(from: DayStamp(year: 2027, month: 2, day: 20), visits: Array(repeating: 50, count: 9) + [12])
        #expect(buckets.last?.dateKey == "2027-03-01")
        let progress = try #require(TargetProgress.make(target: 100, days: buckets))
        #expect(progress.monthKey == "2027-03")
        #expect(progress.visits == 12)
        #expect(progress.forecast == nil)
        #expect(progress.isOnTrack == nil)
        #expect(!progress.isReached)
    }

    @Test func forecastKnowsFebruary() {
        func forecast(year: Int, month: Int) -> Int? {
            let buckets = days(from: DayStamp(year: year, month: month, day: 1), visits: [10, 10, 10, 10, 0])
            return TargetProgress.make(target: 1, days: buckets)?.forecast
        }
        #expect(forecast(year: 2027, month: 2) == 280)
        #expect(forecast(year: 2028, month: 2) == 290)
        #expect(forecast(year: 2027, month: 4) == 300)
        #expect(forecast(year: 2027, month: 12) == 310)
    }

    @Test func reachedAndOnTrack() throws {
        let first = DayStamp(year: 2027, month: 1, day: 1)
        // 100 a day for 18 days, 40 so far on the 19th: 1,840 visits, heading for 3,100.
        let buckets = days(from: first, visits: Array(repeating: 100, count: 18) + [40])

        let ahead = try #require(TargetProgress.make(target: 3000, days: buckets))
        #expect(!ahead.isReached)
        #expect(ahead.isOnTrack == true)
        #expect(ahead.reachedDay == nil)
        #expect(ahead.forecast == 3100)

        let exact = try #require(TargetProgress.make(target: 3100, days: buckets))
        #expect(exact.isOnTrack == true)

        let behind = try #require(TargetProgress.make(target: 3101, days: buckets))
        #expect(!behind.isReached)
        #expect(behind.isOnTrack == false)

        // Reached on the day whose running total first met the target, not on the last one.
        let reached = try #require(TargetProgress.make(target: 1200, days: buckets))
        #expect(reached.isReached)
        #expect(reached.isOnTrack == true)
        #expect(reached.reachedDay == 12)
        #expect(reached.fraction > 1.5)
        #expect(try #require(TargetProgress.make(target: 1840, days: buckets)).reachedDay == 19)
        #expect(try #require(TargetProgress.make(target: 1, days: buckets)).reachedDay == 1)

        // What is encoded decodes again.
        #expect(try JSONDecoder().decode(TargetProgress.self, from: JSONEncoder().encode(reached)) == reached)
        #expect(try JSONDecoder().decode(TargetProgress.self, from: JSONEncoder().encode(behind)) == behind)
    }

    @Test func forecastIsRoundedForDisplay() {
        #expect(TargetProgress.rounded(11_342) == 11_300)
        #expect(TargetProgress.rounded(8_951) == 8_950)
        #expect(TargetProgress.rounded(1_234_567) == 1_230_000)
        #expect(TargetProgress.rounded(987) == 987)
        #expect(TargetProgress.rounded(0) == 0)
    }

    // MARK: - Store

    @Test func targetsRoundTripAndMissingFileIsEmpty() throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        let store = TargetStore(containerURL: container.url)
        let one = UUID()
        let two = UUID()
        #expect(store.load(profileID: one).isEmpty)

        let targets = [
            SiteTarget(siteID: 1, monthlyVisits: 10_000),
            SiteTarget(siteID: 7, monthlyVisits: 250, notifies: false, reachedMonth: "2027-01"),
        ]
        try store.save(targets, profileID: one)
        #expect(store.load(profileID: one) == targets)
        #expect(store.load(profileID: two).isEmpty)
        #expect(FileManager.default.fileExists(atPath: container.url.appendingPathComponent("targets-\(one.uuidString).json").path))
        #expect(targets[0].notifies)
        #expect(targets[0].reachedMonth == nil)
        #expect(targets[0].id == 1)

        // One site's target changes, the other stays; removing it leaves the other, too.
        try store.update(profileID: one) { $0.removeAll { $0.siteID == 1 } }
        try store.update(profileID: one) { $0.append(SiteTarget(siteID: 3, monthlyVisits: 40)) }
        #expect(store.load(profileID: one).map(\.siteID) == [7, 3])

        // A server's file goes with it, the other server's stays.
        try store.save([SiteTarget(siteID: 2, monthlyVisits: 5)], profileID: two)
        try store.removeAll(for: one)
        try store.removeAll(for: one)
        #expect(store.load(profileID: one).isEmpty)
        #expect(store.load(profileID: two) == [SiteTarget(siteID: 2, monthlyVisits: 5)])

        // A target is between 1 and 1,000,000,000 visits.
        #expect(SiteTarget(siteID: 1, monthlyVisits: 0).monthlyVisits == 1)
        #expect(SiteTarget(siteID: 1, monthlyVisits: -4).monthlyVisits == 1)
        #expect(SiteTarget(siteID: 1, monthlyVisits: 2_000_000_000).monthlyVisits == 1_000_000_000)
        #expect(SiteTarget.isValid(monthlyVisits: 1))
        #expect(SiteTarget.isValid(monthlyVisits: 1_000_000_000))
        #expect(!SiteTarget.isValid(monthlyVisits: 0))
        #expect(!SiteTarget.isValid(monthlyVisits: 1_000_000_001))
    }

    @Test func corruptTargetsFileIsEmpty() throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        let store = TargetStore(containerURL: container.url)
        let id = UUID()
        let file = container.url.appendingPathComponent("targets-\(id.uuidString).json")
        try FileManager.default.createDirectory(at: container.url, withIntermediateDirectories: true)

        for text in ["[{\"siteID\":1,", "nonsense", "{\"siteID\":1,\"monthlyVisits\":10}", ""] {
            try Data(text.utf8).write(to: file)
            #expect(store.load(profileID: id).isEmpty, "\(text)")
        }

        // Fields a later version adds are skipped, missing ones have their default, and an entry that can't be read
        // doesn't cost the others.
        try Data(#"""
        [{"siteID":1,"monthlyVisits":10000,"metric":"pageviews"},
         {"siteID":2,"monthlyVisits":0},
         {"siteID":"three","monthlyVisits":5},
         "x",
         {"siteID":4,"monthlyVisits":300,"notifies":false,"reachedMonth":"2027-01"},
         {"siteID":1,"monthlyVisits":77}]
        """#.utf8).write(to: file)
        #expect(store.load(profileID: id) == [
            SiteTarget(siteID: 1, monthlyVisits: 10_000),
            SiteTarget(siteID: 4, monthlyVisits: 300, notifies: false, reachedMonth: "2027-01"),
        ])

        // A file that is no list can be written over.
        try Data("nonsense".utf8).write(to: file)
        try store.update(profileID: id) { $0.append(SiteTarget(siteID: 9, monthlyVisits: 12)) }
        #expect(store.load(profileID: id) == [SiteTarget(siteID: 9, monthlyVisits: 12)])
    }

    /// Deleting a server while the alert check notes a reached target must not bring the file back.
    @Test func removingAServersTargetsWaitsForAnUpdate() throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        let store = TargetStore(containerURL: container.url)
        let id = UUID()
        let file = container.url.appendingPathComponent("targets-\(id.uuidString).json")
        try store.save([SiteTarget(siteID: 1, monthlyVisits: 10)], profileID: id)

        let removed = DispatchSemaphore(value: 0)
        try store.update(profileID: id) { targets in
            Thread.detachNewThread {
                try? store.removeAll(for: id)
                removed.signal()
            }
            // Long enough for a removal that does not wait.
            #expect(removed.wait(timeout: .now() + 0.3) == .timedOut)
            targets[0].reachedMonth = "2027-01"
        }
        #expect(removed.wait(timeout: .now() + 5) == .success)
        #expect(!FileManager.default.fileExists(atPath: file.path))

        // And an update after the removal finds nothing to change, so it writes nothing.
        try store.update(profileID: id) { targets in
            if let index = targets.firstIndex(where: { $0.siteID == 1 }) { targets[index].reachedMonth = "2027-02" }
        }
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func readingTellsNoTargetsFromAFileThatCannotBeRead() throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        let store = TargetStore(containerURL: container.url)
        let id = UUID()
        let file = container.url.appendingPathComponent("targets-\(id.uuidString).json")
        #expect(try store.read(profileID: id).isEmpty)

        try FileManager.default.createDirectory(at: container.url, withIntermediateDirectories: true)
        try Data("nonsense".utf8).write(to: file)
        #expect(throws: TargetStore.DamagedFile.self) { try store.read(profileID: id) }

        // A folder in the file's place can't be read, as a file that is still locked can't: `update` leaves it
        // alone and doesn't call the change.
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        #expect(throws: (any Error).self) { try store.read(profileID: id) }
        #expect(throws: (any Error).self) {
            try store.update(profileID: id) { _ in Issue.record("The change must not run.") }
        }
    }

    /// The alert check and the widgets read the file in the background: like `alerts.json` it is readable from the
    /// first unlock on, and replaced in one step.
    @Test func targetsAreWrittenForReadingAfterTheFirstUnlock() {
        #expect(TargetStore.writingOptions == [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    @Test func progressCountsTheDaysLeftAndSaysWhereTheMonthStands() throws {
        let january = (1...19).map { SparklinePoint(dateKey: String(format: "2027-01-%02d", $0), visits: 100) }
        let behind = try #require(TargetProgress.make(target: 10_000, days: january))
        #expect(behind.daysLeft == 12)
        #expect(behind.status == .behind(3100))
        #expect(try #require(TargetProgress.make(target: 3000, days: january)).status == .onTrack(3100))
        #expect(try #require(TargetProgress.make(target: 1840, days: january)).status == .reached(19))
        #expect(try #require(TargetProgress.make(target: 500, days: Array(january.prefix(1)))).status == nil)

        let february = (1...28).map { SparklinePoint(dateKey: String(format: "2027-02-%02d", $0), visits: 1) }
        #expect(try #require(TargetProgress.make(target: 5, days: february)).daysLeft == 0)
        let leap = [SparklinePoint(dateKey: "2028-02-10", visits: 1)]
        #expect(try #require(TargetProgress.make(target: 5, days: leap)).daysLeft == 19)

        // A value stored before the days were counted.
        let old = try JSONDecoder().decode(
            TargetProgress.self, from: Data(#"{"target":5,"visits":2,"monthKey":"2027-01","forecast":9}"#.utf8)
        )
        #expect(old.daysLeft == nil)
        #expect(old.status == .onTrack(9))
    }

    // MARK: - Demo Mode

    @Test func demoHasATargetOnTheFirstSite() throws {
        let now = ISO8601DateFormatter().date(from: "2026-12-17T12:00:00Z")!
        let first = DemoDataProvider.sites[0].id
        let target = try #require(DemoDataProvider.target(siteID: first))
        #expect(target.siteID == first)
        #expect(target.notifies)
        for site in DemoDataProvider.sites.dropFirst() {
            #expect(DemoDataProvider.target(siteID: site.id) == nil)
        }

        let days = DemoDataProvider.targetDays(siteID: first, now: now)
        #expect(days.count == 31)
        #expect(days.last?.dateKey == DayStamp(date: now).matomoString)
        #expect(days == DemoDataProvider.targetDays(siteID: first, now: now))
        let progress = try #require(TargetProgress.make(target: target.monthlyVisits, days: days))
        #expect(progress.monthKey == String(DayStamp(date: now).matomoString.prefix(7)))
        // Under way and on track, so the card has something to say.
        #expect(progress.visits > 0)
        #expect(!progress.isReached)
        #expect(progress.isOnTrack == true)
    }

    // MARK: - Request

    @Test func targetDaysSendsLast31() async throws {
        let answer = #"""
        {"2027-01-18":{"nb_visits":120,"nb_actions":300},"2027-01-17":{"nb_visits":"80"},"2027-01-19":[]}
        """#
        let transport = MockHTTPTransport { _ in (Data(answer.utf8), 200) }
        let client = MatomoAPIClient(transport: transport)
        let days = try await client.targetDays(profile: makeProfile(), token: "t", siteID: 4)
        #expect(days.map(\.dateKey) == ["2027-01-17", "2027-01-18", "2027-01-19"])
        #expect(days.map(\.visits) == [80, 120, 0])

        let queries = await transport.recordedRequests().map { queryDictionary(from: $0.url) }
        try #require(queries.count == 1)
        #expect(queries[0]["method"] == "VisitsSummary.get")
        #expect(queries[0]["idSite"] == "4")
        #expect(queries[0]["period"] == "day")
        #expect(queries[0]["date"] == "last31")
        #expect(queries[0]["segment"] == nil)
    }
}
