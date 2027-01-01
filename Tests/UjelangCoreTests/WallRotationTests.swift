import Foundation
import Testing
@testable import UjelangCore

@Suite("Wall rotation")
struct WallRotationTests {
    private static let start = Date(timeIntervalSince1970: 1_798_200_000)

    private func site(_ id: Int, visits: Int) -> SiteOverviewItem {
        SiteOverviewItem(id: id, label: "Site \(id)", mainURL: "", visits: visits, previousVisits: 0, pageviews: 0, actions: 0)
    }

    /// Five sites as the server lists them, not by visits.
    private var five: [SiteOverviewItem] {
        [site(1, visits: 40), site(2, visits: 900), site(3, visits: 0), site(4, visits: 900), site(5, visits: 70)]
    }

    // MARK: - Sites

    @Test func wallSitesFollowScopeAndDropUnknownIDs() {
        // Busiest today first; equal sites keep the order given.
        let top = WallRotation.sites(all: five, favourites: [3], settings: WallSettings())
        #expect(top.map(\.id) == [2, 4, 5, 1, 3])

        // The favourites the server lists, busiest first, whatever order they were chosen in.
        let favourites = WallRotation.sites(all: five, favourites: [3, 99, 5, 4], settings: WallSettings(scope: .favourites))
        #expect(favourites.map(\.id) == [4, 5, 3])

        // The chosen sites in the chosen order, each once.
        let chosen = WallRotation.sites(
            all: five, favourites: [3], settings: WallSettings(scope: .chosen, chosenSiteIDs: [5, 77, 1, 5, 2])
        )
        #expect(chosen.map(\.id) == [5, 1, 2])
        #expect(chosen.first?.visits == 70, "with the numbers of the list")
    }

    @Test func wallFallsBackToTopWhenChoiceIsEmpty() {
        let top = [2, 4, 5, 1, 3]
        #expect(WallRotation.sites(all: five, favourites: [], settings: WallSettings(scope: .favourites)).map(\.id) == top)
        #expect(WallRotation.sites(all: five, favourites: [99], settings: WallSettings(scope: .favourites)).map(\.id) == top)
        #expect(WallRotation.sites(all: five, favourites: [1], settings: WallSettings(scope: .chosen)).map(\.id) == top)
        #expect(
            WallRotation.sites(all: five, favourites: [], settings: WallSettings(scope: .chosen, chosenSiteIDs: [77, 78])).map(\.id) == top
        )
        // A server without sites has none to show.
        #expect(WallRotation.sites(all: [], favourites: [1], settings: WallSettings(scope: .chosen, chosenSiteIDs: [1])).isEmpty)
    }

    @Test func wallCapsAtTwelve() {
        let many = (1...30).map { site($0, visits: $0) }
        #expect(WallRotation.maximumSites == 12)
        #expect(WallRotation.sites(all: many, favourites: [], settings: WallSettings()).map(\.id) == Array((19...30).reversed()))
        let ids = Array(1...30)
        #expect(WallRotation.sites(all: many, favourites: ids, settings: WallSettings(scope: .favourites)).count == 12)
        #expect(
            WallRotation.sites(all: many, favourites: [], settings: WallSettings(scope: .chosen, chosenSiteIDs: ids)).map(\.id)
                == Array(1...12)
        )
    }

    // MARK: - Pages

    @Test func wallIndexAdvancesEveryTwentySecondsAndWraps() {
        #expect(WallRotation.pageSeconds == 20)
        func index(after seconds: TimeInterval, count: Int = 3) -> Int {
            WallRotation.index(startedAt: Self.start, now: Self.start.addingTimeInterval(seconds), count: count)
        }
        #expect(index(after: 0) == 0)
        #expect(index(after: 19.9) == 0)
        #expect(index(after: 20) == 1)
        #expect(index(after: 39.9) == 1)
        #expect(index(after: 40) == 2)
        #expect(index(after: 60) == 0, "after the last site comes the first")
        #expect(index(after: 3 * 3600 + 25) == 1, "three hours are 540 pages")
        // One site, or none, never rotates; a clock set back shows the first.
        #expect(index(after: 500, count: 1) == 0)
        #expect(index(after: 500, count: 0) == 0)
        #expect(index(after: -45) == 0)
    }

    @Test func wallShiftStaysWithinEightPointsAndChangesEachMinute() {
        var before: (dx: Int, dy: Int)?
        var pairs: Set<[Int]> = []
        for minute in 0..<600 {
            let now = Self.start.addingTimeInterval(TimeInterval(minute) * 60)
            let shift = WallRotation.shift(now: now)
            #expect((-8...8).contains(shift.dx) && (-8...8).contains(shift.dy), "minute \(minute): \(shift)")
            // The same all minute long.
            let later = WallRotation.shift(now: now.addingTimeInterval(59.9))
            #expect(later.dx == shift.dx && later.dy == shift.dy)
            if let before {
                #expect(before.dx != shift.dx || before.dy != shift.dy, "minute \(minute) is where the minute before was")
            }
            before = shift
            pairs.insert([shift.dx, shift.dy])
        }
        #expect(pairs.count > 50, "the content wanders, it does not flip between two places")
        #expect(pairs.contains { $0[0] == 8 } && pairs.contains { $0[0] == -8 })
        // Before 1970, too.
        let early = WallRotation.shift(now: Date(timeIntervalSince1970: -90))
        #expect((-8...8).contains(early.dx) && (-8...8).contains(early.dy))
    }

    // MARK: - Today's hours

    @Test func todayByHourHidesFutureHours() async throws {
        // What the server sends at a quarter past two: the hours until now, numbers as strings, one row it can't read.
        let answer = #"""
        [{"label":"0h","nb_visits":3,"nb_actions":9},{"label":"1h","nb_visits":"12"},{"label":"2","nb_visits":5},"x"]
        """#
        let transport = MockHTTPTransport { _ in (Data(answer.utf8), 200) }
        let client = MatomoAPIClient(transport: transport)
        let hours = try await client.todayByHour(profile: makeProfile(), token: "t", siteID: 4)
        #expect(hours == [HourRow(hour: 0, visits: 3), HourRow(hour: 1, visits: 12), HourRow(hour: 2, visits: 5)])

        let queries = await transport.recordedRequests().map { queryDictionary(from: $0.url) }
        try #require(queries.count == 1)
        #expect(queries[0]["method"] == "VisitTime.getVisitInformationPerServerTime")
        #expect(queries[0]["idSite"] == "4")
        #expect(queries[0]["period"] == "day")
        #expect(queries[0]["date"] == "today", "the server knows which day it is at the website")
        #expect(queries[0]["hideFutureHoursWhenToday"] == "1")
        #expect(queries[0]["segment"] == nil)

        func rows(of answer: String) async throws -> [HourRow] {
            try await MatomoAPIClient(transport: MockHTTPTransport { _ in (Data(answer.utf8), 200) })
                .todayByHour(profile: makeProfile(), token: "t", siteID: 4)
        }
        // No hour yet, as PHP writes an empty list; and a list with gaps, which PHP writes as an object.
        #expect(try await rows(of: "[]").isEmpty)
        #expect(try await rows(of: #"{"0":{"label":"0h","nb_visits":1},"10":{"label":"10h","nb_visits":4},"2":{"label":"2h","nb_visits":2}}"#) == [
            HourRow(hour: 0, visits: 1), HourRow(hour: 2, visits: 2), HourRow(hour: 10, visits: 4),
        ])
        // Hours the app can't read, or days where hours are expected, are a failure and not a day without visits.
        for unreadable in [#"[{"label":"noon","nb_visits":3}]"#, #"{"2026-12-25":[{"label":"0h","nb_visits":3}]}"#, #""none""#] {
            do {
                _ = try await rows(of: unreadable)
                Issue.record("no error for \(unreadable)")
            } catch {
                guard case .decodingError = error as? MatomoError else {
                    Issue.record("\(error) for \(unreadable)")
                    continue
                }
                #expect(!BreakdownCatalog.isUnavailable(error))
            }
        }
        // A server without the plugin is an error that says so.
        do {
            _ = try await rows(of: #"{"result":"error","message":"The plugin VisitTime is not enabled."}"#)
            Issue.record("no error without the plugin")
        } catch {
            #expect(BreakdownCatalog.isUnavailable(error))
        }
    }

    @Test func demoTodayByHourEndsAtTheCurrentHour() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 3600)!
        let now = ISO8601DateFormatter().date(from: "2026-12-17T13:20:00Z")!
        let hours = DemoDataProvider.todayByHour(siteID: 1, now: now, calendar: calendar)
        #expect(hours.map(\.hour) == Array(0...14), "14:20 at the website")
        #expect(hours == DemoDataProvider.todayByHour(siteID: 1, now: now, calendar: calendar))
        let today = DemoDataProvider.overviewSnapshot(period: .today, now: now).sites.first { $0.id == 1 }?.visits
        #expect(hours.map(\.visits).reduce(0, +) == today, "the hours add up to today's visits")
        #expect(hours.allSatisfy { $0.visits >= 0 })
        #expect(DemoDataProvider.todayByHour(siteID: 999, now: now, calendar: calendar).isEmpty, "a site the demo does not have")
    }

    // MARK: - Settings

    @Test func wallSettingsReadWhatOtherVersionsWrote() throws {
        func decode(_ json: String) throws -> WallSettings {
            try JSONDecoder().decode(WallSettings.self, from: Data(json.utf8))
        }
        #expect(try decode("{}") == WallSettings())
        #expect(try decode(#"{"scope":"chosen","chosenSiteIDs":[3,1],"later":true}"#) == WallSettings(scope: .chosen, chosenSiteIDs: [3, 1]))
        // A scope this version doesn't know must not cost the chosen sites.
        #expect(try decode(#"{"scope":"groups","chosenSiteIDs":[3]}"#) == WallSettings(scope: .top, chosenSiteIDs: [3]))
        #expect(try decode(#"{"scope":"favourites","chosenSiteIDs":"all"}"#) == WallSettings(scope: .favourites))
    }

    @Test func wallSettingsAreKeptPerServerAndGoWithIt() throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        let store = WallSettingsStore(containerURL: container.url)
        let (one, other) = (UUID(), UUID())
        #expect(store.load(profileID: one) == WallSettings())

        try store.save(WallSettings(scope: .chosen, chosenSiteIDs: [4, 2]), profileID: one)
        #expect(store.load(profileID: one) == WallSettings(scope: .chosen, chosenSiteIDs: [4, 2]))
        #expect(store.load(profileID: other) == WallSettings())
        #expect(FileManager.default.fileExists(atPath: container.url.appendingPathComponent("wall-\(one.uuidString).json").path))

        // A file that is something else is the default.
        try Data("[1]".utf8).write(to: container.url.appendingPathComponent("wall-\(other.uuidString).json"))
        #expect(store.load(profileID: other) == WallSettings())

        try store.removeAll(for: one)
        try store.removeAll(for: one)
        #expect(store.load(profileID: one) == WallSettings())
        #expect(!FileManager.default.fileExists(atPath: container.url.appendingPathComponent("wall-\(one.uuidString).json").path))
    }

    @Test func wallRunsOnlyWhileItIsInFront() {
        let inFront = WallPresence()
        #expect(inFront.runs(onMac: false))
        #expect(inFront.runs(onMac: true))

        // Under Control Center, in the app switcher, during a call: not on iPhone and iPad. On a Mac another app is
        // in front and the wall goes on, as on a second screen.
        let inactive = WallPresence(isAppActive: false)
        #expect(!inactive.runs(onMac: false))
        #expect(inactive.runs(onMac: true))

        // In the background or closed: nowhere.
        let gone = [
            WallPresence(isSceneInBackground: true), WallPresence(isAppInBackground: true), WallPresence(isOnScreen: false),
            WallPresence(isAppInBackground: true, isAppActive: false),
        ]
        for presence in gone {
            #expect(!presence.runs(onMac: false), "\(presence)")
            #expect(!presence.runs(onMac: true), "\(presence)")
        }

        // Back in front after each of them.
        var presence = WallPresence(isSceneInBackground: true, isAppInBackground: true, isAppActive: false)
        presence.isSceneInBackground = false
        presence.isAppInBackground = false
        #expect(!presence.runs(onMac: false))
        presence.isAppActive = true
        #expect(presence.runs(onMac: false))
    }
}
