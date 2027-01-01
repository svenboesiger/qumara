import Foundation
import Testing
@testable import UjelangCore

@Suite("Hourly heatmap")
struct HourlyHeatmapTests {
    private static let fetchedAt = Date(timeIntervalSince1970: 1_797_000_000)

    private func make(_ days: [String: [HourRow]]) -> HourlyHeatmap {
        HourlyHeatmap.make(days: days, fetchedAt: Self.fetchedAt)
    }

    // MARK: - Averages

    @Test func heatmapAveragesPerWeekday() {
        // Two Mondays, a Tuesday without a row, and a Sunday.
        let heatmap = make([
            "2026-12-14": [HourRow(hour: 9, visits: 10), HourRow(hour: 10, visits: 3)],
            "2026-12-21": [HourRow(hour: 9, visits: 30)],
            "2026-12-22": [],
            "2026-12-27": [HourRow(hour: 23, visits: 7), HourRow(hour: 23, visits: 1)],
        ])
        #expect(heatmap.cells.count == 7)
        #expect(heatmap.cells.allSatisfy { $0.count == 24 })
        #expect(heatmap.cells[0][9] == 20)
        #expect(heatmap.cells[0][10] == 1.5, "a day without the hour counts as a day without visits")
        #expect(heatmap.cells[1].allSatisfy { $0 == 0 })
        #expect(heatmap.cells[6][23] == 8, "rows for the same hour add up")
        #expect(heatmap.dayCounts == [2, 1, 0, 0, 0, 0, 1])
        #expect(heatmap.fetchedAt == Self.fetchedAt)

        #expect(heatmap.peak == HourlyHeatmap.Slot(weekday: 0, hour: 9, value: 20))
        #expect(heatmap.peakValue == 20)
        #expect(heatmap.intensity(weekday: 0, hour: 9) == 1)
        #expect(heatmap.intensity(weekday: 6, hour: 23) == 0.4)
        #expect(heatmap.intensity(weekday: 3, hour: 3) == 0)
        #expect(heatmap.intensity(weekday: 7, hour: 0) == 0)
        #expect(heatmap.intensity(weekday: 0, hour: 24) == 0)
        #expect(heatmap.intensity(weekday: -1, hour: -1) == 0)

        // What is kept decodes again.
        #expect(try! JSONDecoder().decode(HourlyHeatmap.self, from: JSONEncoder().encode(heatmap)) == heatmap)
    }

    @Test func heatmapIgnoresUnknownKeysAndHours() {
        let heatmap = make([
            "2026-12-21": [HourRow(hour: 9, visits: 4), HourRow(hour: 24, visits: 99), HourRow(hour: -1, visits: 99), HourRow(hour: 8, visits: -5)],
            "2026-12": [HourRow(hour: 9, visits: 99)],
            "2026-02-30": [HourRow(hour: 9, visits: 99)],
            "2026-12-14,2026-12-20": [HourRow(hour: 9, visits: 99)],
            "": [HourRow(hour: 9, visits: 99)],
        ])
        #expect(heatmap.dayCounts == [1, 0, 0, 0, 0, 0, 0])
        #expect(heatmap.cells.flatMap { $0 }.reduce(0, +) == 4)
        #expect(heatmap.cells[0][9] == 4)
        #expect(heatmap.cells[0][8] == 0, "a negative count is no visits")
    }

    @Test func heatmapPeakIsNilWithoutVisits() {
        for days in [[:], ["2026-12-21": []], ["2026-12-21": [HourRow(hour: 9, visits: 0)]]] as [[String: [HourRow]]] {
            let heatmap = make(days)
            #expect(heatmap.peak == nil)
            #expect(heatmap.busiest.isEmpty)
            #expect(heatmap.peakValue == 0)
            #expect(heatmap.intensity(weekday: 0, hour: 9) == 0)
            #expect(heatmap.cells.count == 7)
        }
    }

    @Test func busiestBreaksTiesByWeekdayThenHour() {
        let heatmap = make([
            // Wednesday, Monday, Tuesday.
            "2026-12-23": [HourRow(hour: 8, visits: 5), HourRow(hour: 20, visits: 9)],
            "2026-12-21": [HourRow(hour: 14, visits: 5), HourRow(hour: 7, visits: 5), HourRow(hour: 3, visits: 1)],
            "2026-12-22": [HourRow(hour: 0, visits: 5), HourRow(hour: 1, visits: 2)],
        ])
        #expect(heatmap.busiest == [
            HourlyHeatmap.Slot(weekday: 2, hour: 20, value: 9),
            HourlyHeatmap.Slot(weekday: 0, hour: 7, value: 5),
            HourlyHeatmap.Slot(weekday: 0, hour: 14, value: 5),
            HourlyHeatmap.Slot(weekday: 1, hour: 0, value: 5),
            HourlyHeatmap.Slot(weekday: 2, hour: 8, value: 5),
        ])
        #expect(heatmap.peak == heatmap.busiest.first)

        // Fewer than five hours with visits: no hour without any is listed.
        let few = make(["2026-12-21": [HourRow(hour: 9, visits: 2), HourRow(hour: 9, visits: 0), HourRow(hour: 4, visits: 2)]])
        #expect(few.busiest == [HourlyHeatmap.Slot(weekday: 0, hour: 4, value: 2), HourlyHeatmap.Slot(weekday: 0, hour: 9, value: 2)])
    }

    // MARK: - Decoding

    @Test func hourRowReadsPlainAndSuffixedLabels() throws {
        func rows(_ json: String) throws -> [HourRow] {
            try JSONDecoder().decode([HourRow].self, from: Data(json.utf8))
        }
        #expect(try rows(#"[{"label":"13","nb_visits":7},{"label":"13h","nb_visits":"8"},{"label":" 7 h ","nb_visits":2.0}]"#) == [
            HourRow(hour: 13, visits: 7), HourRow(hour: 13, visits: 8), HourRow(hour: 7, visits: 2),
        ])
        // A number as the label, a leading zero, and a row without visits.
        #expect(try rows(#"[{"label":0,"nb_visits":1},{"label":"05h"},{"label":"23h","nb_visits":"many"}]"#) == [
            HourRow(hour: 0, visits: 1), HourRow(hour: 5, visits: 0), HourRow(hour: 23, visits: 0),
        ])
        // The hour is the first run of digits, wherever it stands in the label.
        #expect(try rows(#"[{"label":"Hour 13","nb_visits":1},{"label":"h9","nb_visits":2},{"label":"um 07:30 Uhr","nb_visits":3},{"label":"1 - 2","nb_visits":4}]"#) == [
            HourRow(hour: 13, visits: 1), HourRow(hour: 9, visits: 2), HourRow(hour: 7, visits: 3), HourRow(hour: 1, visits: 4),
        ])
        for unreadable in [#"{"label":"h","nb_visits":1}"#, #"{"nb_visits":1}"#, #"{"label":"noon","nb_visits":1}"#, #"{"label":null}"#, #"{"label":""}"#] {
            #expect(throws: DecodingError.self, "\(unreadable)") {
                _ = try JSONDecoder().decode(HourRow.self, from: Data(unreadable.utf8))
            }
        }
    }

    @Test func weekdayIndexIsMondayBased() {
        #expect(DayStamp(year: 2026, month: 12, day: 21).weekdayIndex == 0)
        #expect(DayStamp(year: 2026, month: 12, day: 27).weekdayIndex == 6)
        #expect((0..<7).map { DayStamp(year: 2026, month: 12, day: 21).adding(days: $0).weekdayIndex } == Array(0..<7))
        #expect(DayStamp(year: 2024, month: 2, day: 29).weekdayIndex == 3)
    }

    // MARK: - Request

    @Test func hourlyVisitsSendsPrevious28() async throws {
        let answer = #"""
        {"2026-12-21":[{"label":"0h","nb_visits":3,"nb_actions":9},{"label":"9h","nb_visits":"12"},"x",{"label":"?","nb_visits":4}],
         "2026-12-22":[],
         "2026-12-23":{"0":{"label":"22","nb_visits":5},"3":{"label":"23","nb_visits":6}},
         "2026-12-24":"none"}
        """#
        let transport = MockHTTPTransport { _ in (Data(answer.utf8), 200) }
        let client = MatomoAPIClient(transport: transport)
        let days = try await client.hourlyVisits(profile: makeProfile(), token: "t", siteID: 4)
        #expect(days == [
            "2026-12-21": [HourRow(hour: 0, visits: 3), HourRow(hour: 9, visits: 12)],
            "2026-12-22": [],
            "2026-12-23": [HourRow(hour: 22, visits: 5), HourRow(hour: 23, visits: 6)],
            "2026-12-24": [],
        ])
        _ = try await client.hourlyVisits(profile: makeProfile(), token: "t", siteID: 4, days: 7, segment: "browserCode==FF")

        let queries = await transport.recordedRequests().map { queryDictionary(from: $0.url) }
        try #require(queries.count == 2)
        #expect(queries[0]["method"] == "VisitTime.getVisitInformationPerServerTime")
        #expect(queries[0]["idSite"] == "4")
        #expect(queries[0]["period"] == "day")
        #expect(queries[0]["date"] == "previous28")
        #expect(queries[0]["hideFutureHoursWhenToday"] == "0")
        #expect(queries[0]["segment"] == nil)
        #expect(queries[1]["date"] == "previous7")
        #expect(queries[1]["segment"] == "browserCode==FF")

        // No days at all, as PHP writes an empty object.
        let empty = MatomoAPIClient(transport: MockHTTPTransport { _ in (Data("[]".utf8), 200) })
        #expect(try await empty.hourlyVisits(profile: makeProfile(), token: "t", siteID: 4).isEmpty)
        // A server without the plugin is an error, not an empty answer.
        let off = MatomoAPIClient(transport: MockHTTPTransport { _ in
            (Data(#"{"result":"error","message":"The plugin VisitTime is not enabled."}"#.utf8), 200)
        })
        await #expect(throws: MatomoError.self) {
            _ = try await off.hourlyVisits(profile: makeProfile(), token: "t", siteID: 4)
        }
    }

    /// Hours labelled in a way the app can't read are an error, not a site without visits.
    @Test func hourlyVisitsFailWhenNoRowOfADayHasAnHour() async throws {
        func days(_ answer: String) async throws -> [String: [HourRow]] {
            try await MatomoAPIClient(transport: MockHTTPTransport { _ in (Data(answer.utf8), 200) })
                .hourlyVisits(profile: makeProfile(), token: "t", siteID: 4)
        }
        for answer in [
            #"{"2026-12-21":[{"label":"noon","nb_visits":3},{"label":"midnight","nb_visits":9}]}"#,
            #"{"2026-12-21":[{"label":"9h","nb_visits":3}],"2026-12-22":[{"label":"morning","nb_visits":9}]}"#,
            #"{"2026-12-21":{"0":{"label":"morning","nb_visits":9}}}"#,
            #"{"2026-12-21":["x"]}"#,
        ] {
            do {
                _ = try await days(answer)
                Issue.record("no error for \(answer)")
            } catch {
                guard case .decodingError = error as? MatomoError else {
                    Issue.record("\(error) for \(answer)")
                    continue
                }
                #expect(!BreakdownCatalog.isUnavailable(error), "a failure, not a missing report")
            }
        }
        // Some rows unreadable, days without rows: still an answer.
        #expect(try await days(#"{"2026-12-21":[{"label":"noon","nb_visits":3},{"label":"9h","nb_visits":2}],"2026-12-22":[],"2026-12-23":{}}"#) == [
            "2026-12-21": [HourRow(hour: 9, visits: 2)], "2026-12-22": [], "2026-12-23": [],
        ])
    }

    // MARK: - Cache

    @Test func bestTimesCacheIsReusedForADay() throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        let cache = SnapshotCache(containerURL: container.url)
        let profileID = UUID()
        let heatmap = make(["2026-12-21": [HourRow(hour: 9, visits: 4)]])
        try cache.saveBestTimes(heatmap, profileID: profileID, siteID: 3)

        let hour: TimeInterval = 3_600
        #expect(cache.loadBestTimes(profileID: profileID, siteID: 3, now: Self.fetchedAt + 23 * hour) == heatmap)
        #expect(cache.loadBestTimes(profileID: profileID, siteID: 3, now: Self.fetchedAt + 24 * hour) == nil)
        #expect(cache.loadBestTimes(profileID: profileID, siteID: 3, now: Self.fetchedAt - 1) == nil, "from the future, after a clock change")
        #expect(cache.loadStaleBestTimes(profileID: profileID, siteID: 3) == heatmap)

        // A segment and another site have files of their own.
        #expect(cache.loadStaleBestTimes(profileID: profileID, siteID: 3, segment: "browserCode==FF") == nil)
        #expect(cache.loadStaleBestTimes(profileID: profileID, siteID: 4) == nil)
        #expect(cache.loadStaleBestTimes(profileID: profileID, siteID: 3, segment: "") == heatmap)
        let segmented = make(["2026-12-22": [HourRow(hour: 1, visits: 1)]])
        try cache.saveBestTimes(segmented, profileID: profileID, siteID: 3, segment: "browserCode==FF")
        #expect(cache.loadStaleBestTimes(profileID: profileID, siteID: 3, segment: "browserCode==FF") == segmented)
        #expect(cache.loadStaleBestTimes(profileID: profileID, siteID: 3) == heatmap)
        let names = try FileManager.default.contentsOfDirectory(atPath: cache.snapshotsDirectoryURL.path).sorted()
        let files = names.filter { $0.hasPrefix("besttimes-") }
        #expect(files.count == 2)
        #expect(files.contains("besttimes-\(profileID.uuidString)-3.json"))
        #expect(files.contains { $0.hasPrefix("besttimes-\(profileID.uuidString)-3-seg") && $0.hasSuffix(".json") })

        // A file that is no grid of 7 days and 24 hours is not used.
        try Data(#"{"cells":[[1,2]],"dayCounts":[1],"fetchedAt":0}"#.utf8)
            .write(to: cache.snapshotsDirectoryURL.appendingPathComponent("besttimes-\(profileID.uuidString)-3.json"))
        #expect(cache.loadStaleBestTimes(profileID: profileID, siteID: 3) == nil)

        // Removing the grid of one segment leaves the other.
        try cache.saveBestTimes(heatmap, profileID: profileID, siteID: 3)
        cache.deleteBestTimes(profileID: profileID, siteID: 3)
        #expect(cache.loadStaleBestTimes(profileID: profileID, siteID: 3) == nil)
        #expect(cache.loadStaleBestTimes(profileID: profileID, siteID: 3, segment: "browserCode==FF") == segmented)
        cache.deleteBestTimes(profileID: profileID, siteID: 3)

        cache.deleteAll(for: profileID)
        #expect(cache.loadStaleBestTimes(profileID: profileID, siteID: 3, segment: "browserCode==FF") == nil)
    }

    // MARK: - Demo

    @Test func demoHourlyVisitsCoverTheLast28CompleteDays() {
        let now = ISO8601DateFormatter().date(from: "2026-12-17T12:00:00Z")!
        let days = DemoDataProvider.hourlyVisits(siteID: 1, now: now)
        let today = DayStamp(date: now)
        #expect(days.keys.sorted() == (1...28).reversed().map { today.adding(days: -$0).matomoString })
        #expect(days.values.allSatisfy { $0.map(\.hour) == Array(0..<24) })
        #expect(DemoDataProvider.hourlyVisits(siteID: 1, now: now) == days)

        let heatmap = HourlyHeatmap.make(days: days, fetchedAt: now)
        #expect(heatmap.dayCounts == Array(repeating: 4, count: 7))
        #expect(heatmap.busiest.count == 5)
        let peak = try! #require(heatmap.peak)
        #expect((7...21).contains(peak.hour), "a site is busiest by day")
        // A segment is a part of all visits.
        let part = HourlyHeatmap.make(days: DemoDataProvider.hourlyVisits(siteID: 1, segment: "visitorType==new", now: now), fetchedAt: now)
        #expect((part.peak?.value ?? 0) < peak.value)
    }
}
