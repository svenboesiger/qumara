import Foundation
import Testing
@testable import UjelangCore

@Suite("Dashboard ranges, day stamps and comparisons")
struct DashboardRangeTests {
    private func day(_ y: Int, _ m: Int, _ d: Int) -> DayStamp {
        DayStamp(year: y, month: m, day: d)
    }

    @Test func dayStampArithmeticAcrossMonthAndLeapYearBoundaries() {
        #expect(day(2024, 2, 28).adding(days: 1) == day(2024, 2, 29))
        #expect(day(2024, 2, 28).adding(days: 2) == day(2024, 3, 1))
        #expect(day(2023, 2, 28).adding(days: 1) == day(2023, 3, 1))
        #expect(day(2026, 3, 1).adding(days: -1) == day(2026, 2, 28))
        #expect(day(2024, 3, 1).adding(days: -1) == day(2024, 2, 29))
        #expect(day(2026, 12, 31).adding(days: 1) == day(2027, 1, 1))
        #expect(day(2024, 1, 1).days(to: day(2025, 1, 1)) == 366)
        #expect(day(2025, 1, 1).days(to: day(2026, 1, 1)) == 365)
        #expect(day(2026, 12, 14).days(to: day(2026, 12, 1)) == -13)
        #expect(day(2026, 1, 9) < day(2026, 1, 10))
        #expect(day(2025, 12, 31) < day(2026, 1, 1))
        #expect(day(2026, 3, 5).matomoString == "2026-03-05")
        #expect(DayStamp(matomoString: "2024-02-29") == day(2024, 2, 29))
        #expect(DayStamp(matomoString: "2023-02-29") == nil)
    }

    /// The stamp is the calendar day where the user is; arithmetic never depends on the time zone.
    @Test(arguments: ["Pacific/Kiritimati", "America/Adak"])
    func dayStampIgnoresTimeZoneOnceCreated(_ zone: String) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: zone))
        let instant = try #require(ISO8601DateFormatter().date(from: "2026-03-01T05:00:00Z"))
        let stamp = DayStamp(date: instant, calendar: calendar)
        // +14 h is already 1 March evening; −10 h is still 28 February.
        #expect(stamp == (zone == "Pacific/Kiritimati" ? day(2026, 3, 1) : day(2026, 2, 28)))
        // Round trip through the same calendar gives the same day.
        #expect(DayStamp(date: stamp.date(in: calendar), calendar: calendar) == stamp)
        // Leap-year arithmetic is the same in both zones.
        #expect(day(2024, 2, 28).adding(days: 2) == day(2024, 3, 1))
        let range = try #require(DashboardRange.custom(from: day(2024, 3, 1), to: day(2024, 3, 31), today: day(2026, 12, 21)))
        #expect(range.comparison == .range(period: "range", date: "2024-01-30,2024-02-29"))
    }

    @Test func customRangeQueriesAndComparison() throws {
        let today = day(2026, 12, 21)
        let range = try #require(DashboardRange.custom(from: day(2026, 12, 1), to: day(2026, 12, 14), today: today))
        #expect(range.dayCount == 14)
        #expect(range.summaryQuery == ("range", "2026-12-01,2026-12-14"))
        #expect(range.sparklineQuery == ("day", "2026-12-01,2026-12-14"))
        #expect(range.comparison == .range(period: "range", date: "2026-11-17,2026-11-30"))
        #expect(range.cacheKey == "custom")
        #expect(range.preset == nil)

        // Up to 92 days the chart uses day buckets, above that weeks.
        let quarter = try #require(DashboardRange.custom(from: day(2026, 9, 21), to: day(2026, 12, 21), today: today))
        #expect(quarter.dayCount == 92)
        #expect(quarter.sparklineQuery.period == "day")
        let longer = try #require(DashboardRange.custom(from: day(2026, 9, 20), to: day(2026, 12, 21), today: today))
        #expect(longer.sparklineQuery == ("week", "2026-09-20,2026-12-21"))

        // Validation: order, future end, at most 366 days.
        #expect(DashboardRange.custom(from: day(2026, 12, 14), to: day(2026, 12, 1), today: today) == nil)
        #expect(DashboardRange.custom(from: day(2026, 12, 1), to: day(2026, 12, 22), today: today) == nil)
        #expect(DashboardRange.custom(from: day(2025, 12, 21), to: today, today: today)?.dayCount == 366)
        #expect(DashboardRange.custom(from: day(2025, 12, 20), to: today, today: today) == nil)
        // A single day is a valid range.
        #expect(DashboardRange.custom(from: today, to: today, today: today)?.dayCount == 1)
    }

    @Test func presetRangesKeepTheirQueriesAndGainComparisons() {
        #expect(DashboardRange.preset(.today).summaryQuery == ("day", "today"))
        #expect(DashboardRange.preset(.year).sparklineQuery == ("month", "last12"))
        #expect(DashboardRange.preset(.today).comparison == .dayBefore)
        #expect(DashboardRange.preset(.yesterday).comparison == .dayBefore)
        #expect(DashboardRange.preset(.last7).comparison == .doubledRange(period: "range", date: "last14"))
        #expect(DashboardRange.preset(.last30).comparison == .doubledRange(period: "range", date: "last60"))
        #expect(DashboardRange.preset(.month).comparison == .firstBucket(period: "month", date: "last2"))
        #expect(DashboardRange.preset(.year).comparison == .firstBucket(period: "year", date: "last2"))
        #expect(DashboardRange.preset(.last7).cacheKey == "last7")
        #expect(DashboardRange.preset(.month).comparisonCaption != nil)
        #expect(DashboardRange.preset(.today).comparisonCaption != nil)
    }

    @Test func customRangeLabelsFollowTheLocale() throws {
        let range = try #require(DashboardRange.custom(from: day(2026, 12, 1), to: day(2026, 12, 14), today: day(2026, 12, 21)))
        let en = range.title(locale: Locale(identifier: "en_US"))
        #expect(en.contains("Dec"))
        #expect(en.contains("1"))
        #expect(en.contains("14"))
        let de = range.title(locale: Locale(identifier: "de_CH"))
        #expect(de.contains("Dez"))
        #expect(range.kickerLabel(locale: Locale(identifier: "en_US")) == en.uppercased(with: Locale(identifier: "en_US")))
    }

    // MARK: - Snapshots and cache slots

    @Test func snapshotsFromOldCachesDecodeAsPresetRanges() throws {
        let legacy = """
        {"profileID":"8F2C3A51-0000-4000-8000-000000000001","siteID":3,"preset":"last7",
         "summary":{"nb_visits":12},"sparkline":[],"topPages":[],"topReferrers":[],"topCountries":[],
         "fetchedAt":700000000}
        """
        let snapshot = try JSONDecoder().decode(SiteDashboardSnapshot.self, from: Data(legacy.utf8))
        #expect(snapshot.range == .preset(.last7))
        #expect(snapshot.preset == .last7)
        #expect(snapshot.summary.visits == 12)
    }

    @Test func customRangeUsesOneCacheSlotAndChecksTheRange() throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        let cache = SnapshotCache(containerURL: container.url)
        let profileID = UUID()
        let today = day(2026, 12, 21)
        let first = try #require(DashboardRange.custom(from: day(2026, 12, 1), to: day(2026, 12, 14), today: today))
        let second = try #require(DashboardRange.custom(from: day(2026, 11, 1), to: day(2026, 11, 30), today: today))

        try cache.saveDashboard(makeSnapshot(profileID: profileID, range: first, visits: 140))
        try cache.saveDashboard(makeSnapshot(profileID: profileID, range: .preset(.last7), visits: 70))

        #expect(cache.loadDashboard(profileID: profileID, siteID: 3, range: first)?.summary.visits == 140)
        #expect(cache.loadDashboard(profileID: profileID, siteID: 3, range: second) == nil, "another custom range misses")
        #expect(cache.loadDashboard(profileID: profileID, siteID: 3, preset: .last7)?.summary.visits == 70)
        #expect(FileManager.default.fileExists(
            atPath: cache.dashboardURL(profileID: profileID, siteID: 3, cacheKey: "custom").path
        ))

        // The single custom slot is replaced by the next custom range.
        try cache.saveDashboard(makeSnapshot(profileID: profileID, range: second, visits: 300))
        #expect(cache.loadDashboard(profileID: profileID, siteID: 3, range: first) == nil)
        #expect(cache.loadDashboard(profileID: profileID, siteID: 3, range: second)?.summary.visits == 300)
        #expect(cache.loadDashboard(profileID: profileID, siteID: 3, preset: .last7)?.summary.visits == 70)
    }

    // MARK: - Requests

    @Test func customRangeDashboardRequestsExplicitDatesAndFullComparison() async throws {
        let transport = MockHTTPTransport { request in
            let q = queryDictionary(from: request.url)
            switch (q["method"], q["period"], q["date"]) {
            case ("VisitsSummary.get", "range", "2026-12-01,2026-12-14"):
                return (Data(#"{"nb_visits":"1400","nb_actions":"3000","nb_uniq_visitors":"1100","bounce_rate":"40%"}"#.utf8), 200)
            case ("VisitsSummary.get", "range", "2026-11-17,2026-11-30"):
                return (Data(#"{"nb_visits":"1000","nb_actions":"2500","nb_uniq_visitors":"900","bounce_rate":"44%"}"#.utf8), 200)
            case ("VisitsSummary.get", "day", "2026-12-01,2026-12-14"):
                return (Data(#"{"2026-12-01":{"nb_visits":100},"2026-12-14":{"nb_visits":90}}"#.utf8), 200)
            default:
                return (Data("[]".utf8), 200)
            }
        }
        let client = MatomoAPIClient(transport: transport)
        let range = try #require(DashboardRange.custom(from: day(2026, 12, 1), to: day(2026, 12, 14), today: day(2026, 12, 21)))
        let snapshot = try await client.fetchSiteDashboard(profile: makeProfile(), token: "t", siteID: 3, range: range)

        #expect(snapshot.range == range)
        #expect(snapshot.summary.visits == 1400)
        #expect(snapshot.sparkline.count == 2)
        let previous = try #require(snapshot.previousSummary)
        #expect(previous.visits == 1000)
        #expect(previous.actions == 2500)
        #expect(previous.uniqueVisitors == 900)

        let requests = await transport.recordedRequests().map { queryDictionary(from: $0.url) }
        let breakdowns = requests.filter { $0["method"] == "Actions.getPageUrls" }
        #expect(breakdowns.first?["period"] == "range")
        #expect(breakdowns.first?["date"] == "2026-12-01,2026-12-14")
    }

    /// A month that is running is compared with the month before up to the same day and time, not with all of it.
    @Test func monthComparisonStopsAtTheSameDayAndTime() async throws {
        let transport = MockHTTPTransport { request in
            let q = queryDictionary(from: request.url)
            switch (q["method"], q["period"], q["date"]) {
            case ("VisitsSummary.get", "month", "today"):
                return (Data(#"{"nb_visits":620,"nb_actions":1500}"#.utf8), 200)
            case ("VisitsSummary.get", "day", "2026-11-01,2026-11-03"):
                return (Data(#"{"2026-11-01":{"nb_visits":"100","nb_actions":"200"},"2026-11-02":{"nb_visits":"100","nb_actions":"200"},"2026-11-03":{"nb_visits":"200","nb_actions":"400"}}"#.utf8), 200)
            case ("VisitTime.getVisitInformationPerServerTime", "day", "2026-11-03"):
                return (Data(#"[{"label":"8","nb_visits":40},{"label":"9","nb_visits":60},{"label":"15","nb_visits":100}]"#.utf8), 200)
            case ("VisitsSummary.get", "month", "last2"), ("VisitsSummary.get", "range", _):
                Issue.record("The whole month before is not asked for")
                return (Data("[]".utf8), 200)
            default:
                return (Data("[]".utf8), 200)
            }
        }
        // 3 December, 09:30 in New York.
        let now = try #require(ISO8601DateFormatter().date(from: "2026-12-03T14:30:00Z"))
        let snapshot = try await MatomoAPIClient(transport: transport).fetchSiteDashboard(
            profile: makeProfile(), token: "t", siteID: 3, range: .preset(.month), now: now,
            timeZone: try #require(TimeZone(identifier: "America/New_York"))
        )
        // 400 in three days, less half of the 9 o'clock hour and all of the afternoon.
        #expect(snapshot.previousSummary?.visits == 270)
        #expect(snapshot.previousSummary?.actions == 540)
    }

    @Test func demoModeServesCustomRangesAndMonthComparisons() throws {
        let today = day(2026, 12, 21)
        let site = DemoDataProvider.sites[0].id
        let twoWeeks = try #require(DashboardRange.custom(from: day(2026, 12, 1), to: day(2026, 12, 14), today: today))
        let snapshot = DemoDataProvider.dashboardSnapshot(siteID: site, range: twoWeeks)
        #expect(snapshot.range == twoWeeks)
        #expect(snapshot.sparkline.count == 14)
        #expect(snapshot.sparkline.first?.dateKey == "2026-12-01")
        #expect(snapshot.summary.visits == snapshot.sparkline.reduce(0) { $0 + $1.visits })
        #expect(snapshot.previousSummary?.visits ?? 0 > 0)

        // A day has the same value in every range that contains it.
        let week = try #require(DashboardRange.custom(from: day(2026, 12, 8), to: day(2026, 12, 14), today: today))
        let weekPoints = DemoDataProvider.dashboardSnapshot(siteID: site, range: week).sparkline
        #expect(weekPoints.first?.visits == snapshot.sparkline[7].visits)

        // Long ranges are charted in weeks.
        let year = try #require(DashboardRange.custom(from: day(2026, 1, 1), to: day(2026, 12, 21), today: today))
        #expect(DemoDataProvider.dashboardSnapshot(siteID: site, range: year).sparkline.count == 51)

        #expect(DemoDataProvider.dashboardSnapshot(siteID: site, range: .preset(.month)).previousSummary != nil)
        #expect(DemoDataProvider.dashboardSnapshot(siteID: site, range: .preset(.year)).previousSummary != nil)
    }

    private func makeSnapshot(profileID: UUID, range: DashboardRange, visits: Int) -> SiteDashboardSnapshot {
        SiteDashboardSnapshot(
            profileID: profileID,
            siteID: 3,
            range: range,
            summary: VisitsSummary(visits: visits),
            actionsSummary: nil,
            sparkline: [],
            topPages: [],
            topReferrers: [],
            topCountries: [],
            fetchedAt: Date(timeIntervalSince1970: 1_800_000_000)
        )
    }
}
