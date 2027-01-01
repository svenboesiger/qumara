import Foundation
import Testing
@testable import UjelangCore

/// A period that is still running is compared with the period before up to the same point.
@Suite("Comparison to date")
struct ComparisonToDateTests {
    private func day(_ y: Int, _ m: Int, _ d: Int) -> DayStamp {
        DayStamp(year: y, month: m, day: d)
    }

    private let zurich = TimeZone(identifier: "Europe/Zurich")!

    private func date(_ iso: String) throws -> Date {
        try #require(ISO8601DateFormatter().date(from: iso))
    }

    @Test func theTimeOfDayIsTheWebsites() throws {
        let now = try date("2026-12-03T08:15:00Z")
        #expect(DayProgress(now: now, timeZone: zurich) == DayProgress(hour: 9, fraction: 0.25))
        #expect(DayProgress(now: now, timeZone: TimeZone(identifier: "America/New_York")!) == DayProgress(hour: 3, fraction: 0.25))
        // Kathmandu is 5:45 ahead.
        #expect(DayProgress(now: now, timeZone: TimeZone(identifier: "Asia/Kathmandu")!) == DayProgress(hour: 14, fraction: 0))
        #expect(DayProgress(hour: 12, fraction: 0).dayFraction == 0.5)
    }

    @Test func yesterdayCountsUntilTheSameTime() {
        let hours = [HourRow(hour: 7, visits: 10), HourRow(hour: 9, visits: 40), HourRow(hour: 14, visits: 100), HourRow(hour: 23, visits: 50)]
        let morning = DayProgress(hour: 9, fraction: 0.25)
        #expect(morning.visitsAfter(in: hours) == 180)
        // 10 before nine, a quarter of the nine o'clock hour.
        #expect(morning.visitsToDate(whole: 200, days: 1, lastDayHours: hours) == 20)
        #expect(DayProgress(hour: 23, fraction: 1).visitsToDate(whole: 200, days: 1, lastDayHours: hours) == 200)
        #expect(DayProgress(hour: 0, fraction: 0).visitsToDate(whole: 200, days: 1, lastDayHours: hours) == 0)
        // Hours that tell more than the day did never make it negative.
        #expect(DayProgress(hour: 0, fraction: 0).visitsToDate(whole: 150, days: 1, lastDayHours: hours) == 0)
        // No visit after this time: the whole day.
        #expect(morning.visitsToDate(whole: 200, days: 1, lastDayHours: []) == 200)
    }

    @Test func withoutHoursTheTimeOfDayStandsIn() {
        let noon = DayProgress(hour: 12, fraction: 0)
        #expect(noon.visitsToDate(whole: 200, days: 1, lastDayHours: nil) == 100)
        // Seven days: only half of an average day is taken off.
        #expect(noon.visitsToDate(whole: 700, days: 7, lastDayHours: nil) == 650)
    }

    @Test func theOtherCountsFollowTheVisits() {
        let previous = VisitsSummary(
            visits: 200, uniqueVisitors: 150, actions: 600, pageviews: 500, actionsPerVisit: 3, avgTimeOnSiteSeconds: 80,
            bounceRate: FlexiblePercent(40)
        )
        let cut = DayProgress(hour: 12, fraction: 0).summaryToDate(previous, days: 1, lastDayHours: [HourRow(hour: 8, visits: 50), HourRow(hour: 18, visits: 150)])
        #expect(cut.visits == 50)
        #expect(cut.actions == 150)
        #expect(cut.pageviews == 125)
        #expect(cut.uniqueVisitors == nil)
        #expect(cut.actionsPerVisit == 3)
        #expect(cut.avgTimeOnSiteSeconds == 80)
        #expect(cut.bounceRate == FlexiblePercent(40))
        #expect(DayProgress(hour: 12, fraction: 0).summaryToDate(VisitsSummary(visits: 0, actions: 0), days: 1, lastDayHours: []).visits == 0)
    }

    @Test func theWindowBeforeEndsOnTodaysCounterpart() {
        // Thursday 31 December 2026.
        let today = day(2026, 12, 31)
        #expect(PreviousToDate(period: .day, today: today) == PreviousToDate(start: day(2026, 12, 30), lastDay: day(2026, 12, 30)))
        #expect(PreviousToDate(period: .week, today: today) == PreviousToDate(start: day(2026, 12, 21), lastDay: day(2026, 12, 24)))
        #expect(PreviousToDate(period: .week, today: day(2026, 12, 28)) == PreviousToDate(start: day(2026, 12, 21), lastDay: day(2026, 12, 21)))
        #expect(PreviousToDate(period: .rolling(days: 7), today: today) == PreviousToDate(start: day(2026, 12, 18), lastDay: day(2026, 12, 24)))
        #expect(PreviousToDate(period: .rolling(days: 7), today: today).dayCount == 7)
        #expect(PreviousToDate(period: .rolling(days: 30), today: today).dateParameter == "2026-11-02,2026-12-01")
        // November has no 31st: all of it, to its last hour.
        #expect(PreviousToDate(period: .month, today: today) == PreviousToDate(start: day(2026, 11, 1), lastDay: day(2026, 11, 30), cutsLastDay: false))
        #expect(PreviousToDate(period: .month, today: day(2026, 12, 14)) == PreviousToDate(start: day(2026, 11, 1), lastDay: day(2026, 11, 14)))
        #expect(PreviousToDate(period: .month, today: day(2027, 1, 1)) == PreviousToDate(start: day(2026, 12, 1), lastDay: day(2026, 12, 1)))
        #expect(PreviousToDate(period: .month, today: day(2026, 3, 29)) == PreviousToDate(start: day(2026, 2, 1), lastDay: day(2026, 2, 28), cutsLastDay: false))
        #expect(PreviousToDate(period: .year, today: day(2027, 1, 1)) == PreviousToDate(start: day(2026, 1, 1), lastDay: day(2026, 1, 1)))
        #expect(PreviousToDate(period: .year, today: today) == PreviousToDate(start: day(2025, 1, 1), lastDay: day(2025, 12, 31)))
        #expect(PreviousToDate(period: .year, today: day(2028, 2, 29)) == PreviousToDate(start: day(2027, 1, 1), lastDay: day(2027, 2, 28), cutsLastDay: false))
    }

    @Test func rangesThatIncludeTodayAreCut() {
        let today = day(2026, 12, 31)
        #expect(DashboardRange.preset(.yesterday).previousToDate(today: today) == nil)
        #expect(DashboardRange.preset(.today).previousToDate(today: today)?.lastDay == day(2026, 12, 30))
        #expect(DashboardRange.preset(.year).previousToDate(today: today)?.start == day(2025, 1, 1))
        #expect(DashboardRange.custom(start: day(2026, 12, 22), end: today).previousToDate(today: today)
            == PreviousToDate(start: day(2026, 12, 12), lastDay: day(2026, 12, 21)))
        #expect(DashboardRange.custom(start: day(2026, 12, 1), end: day(2026, 12, 14)).previousToDate(today: today) == nil)
        for preset in DatePreset.allCases {
            #expect(DashboardRange.preset(preset).comparisonCaption != nil)
        }
    }

    // MARK: - Overview

    private func overviewTransport(hours: String?, window: String? = nil) -> MockHTTPTransport {
        MockHTTPTransport { request in
            let q = queryDictionary(from: request.url)
            switch (q["method"], q["period"]) {
            case ("MultiSites.getAll", "range"):
                guard let window else { return (Data("no".utf8), 500) }
                return (Data(window.utf8), 200)
            case ("MultiSites.getAll", _):
                return (Data(#"[{"idsite":1,"label":"Shop","nb_visits":30,"previous_nb_visits":200},{"idsite":2,"label":"Blog","nb_visits":5,"previous_nb_visits":80},{"idsite":3,"label":"New","nb_visits":4}]"#.utf8), 200)
            case ("VisitTime.getVisitInformationPerServerTime", _):
                #expect(q["idSite"] == "all")
                guard let hours else { return (Data("no".utf8), 500) }
                return (Data(hours.utf8), 200)
            default:
                Issue.record("Unexpected \(q)")
                return (Data("[]".utf8), 500)
            }
        }
    }

    @Test func todayIsComparedWithYesterdayUntilNowInEachSitesTimeZone() async throws {
        let transport = overviewTransport(
            hours: #"{"1":[{"label":"03","nb_visits":20},{"label":"09","nb_visits":40},{"label":"20","nb_visits":140}],"2":[{"label":"02","nb_visits":30},{"label":"03","nb_visits":20},{"label":"12","nb_visits":30}]}"#
        )
        // 09:30 in Zurich, 03:30 in New York.
        let sites = try await MatomoAPIClient(transport: transport).topSitesOverview(
            profile: makeProfile(), token: "t", period: .today, toDate: .exact, now: try date("2026-12-03T08:30:00Z"),
            timeZones: [1: zurich, 2: TimeZone(identifier: "America/New_York")!]
        )
        #expect(sites.map(\.previousVisits) == [200, 80, 0], "the whole day stays for the alerts")
        #expect(sites.map(\.previousVisitsToDate) == [40, 40, nil])
        #expect(sites.map(\.comparableVisits) == [40, 40, 0])
        let asked = await transport.recordedRequests().map { queryDictionary(from: $0.url) }
        #expect(asked.map { $0["method"] } == ["MultiSites.getAll", "VisitTime.getVisitInformationPerServerTime"])
        #expect(asked[1]["date"] == "yesterday", "the server knows each site's yesterday")
        // Kept with the overview on the device.
        let copy = try JSONDecoder().decode([SiteOverviewItem].self, from: JSONEncoder().encode(sites))
        #expect(copy == sites)
    }

    @Test func withoutHoursOrARequestTheTimeOfDayStandsIn() async throws {
        let now = try date("2026-12-03T11:00:00Z") // noon in Zurich
        for detail in [MatomoAPIClient.ToDateDetail.exact, .estimated] {
            let transport = overviewTransport(hours: nil)
            let sites = try await MatomoAPIClient(transport: transport).topSitesOverview(
                profile: makeProfile(), token: "t", period: .today, toDate: detail, now: now, timeZones: [1: zurich, 2: zurich]
            )
            #expect(sites.map(\.previousVisitsToDate) == [100, 40, nil])
            #expect(await transport.recordedRequests().count == (detail == .exact ? 2 : 1))
        }
        let whole = try await MatomoAPIClient(transport: overviewTransport(hours: nil))
            .topSitesOverview(profile: makeProfile(), token: "t", period: .today)
        #expect(whole.map(\.previousVisitsToDate) == [nil, nil, nil])
        let yesterday = try await MatomoAPIClient(transport: overviewTransport(hours: nil))
            .topSitesOverview(profile: makeProfile(), token: "t", period: .yesterday, toDate: .exact)
        #expect(yesterday.map(\.previousVisitsToDate) == [nil, nil, nil], "a day that is over is compared in full")
    }

    @Test func theWeekIsComparedWithLastWeekUntilTheSameWeekdayAndTime() async throws {
        // Thursday 3 December 2026, noon in Zurich: last week from Monday 23 to Thursday 26 November.
        let now = try date("2026-12-03T11:00:00Z")
        let transport = overviewTransport(
            hours: #"{"1":[{"label":"08","nb_visits":10},{"label":"18","nb_visits":30}],"2":[]}"#,
            window: #"[{"idsite":1,"label":"Shop","nb_visits":120},{"idsite":2,"label":"Blog","nb_visits":50}]"#
        )
        let sites = try await MatomoAPIClient(transport: transport).topSitesOverview(
            profile: makeProfile(), token: "t", period: .week, toDate: .exact, now: now, timeZones: [1: zurich, 2: zurich]
        )
        #expect(sites.map(\.previousVisitsToDate) == [90, 50, nil])
        let asked = await transport.recordedRequests().map { queryDictionary(from: $0.url) }
        #expect(asked.first { $0["period"] == "range" }?["date"] == "2026-11-23,2026-11-26")
        #expect(asked.first { $0["method"] == "VisitTime.getVisitInformationPerServerTime" }?["date"] == "2026-11-26")

        // Without the window: the share of the week that is over (3.5 of 7 days), as Matomo's own overview does it.
        let estimated = try await MatomoAPIClient(transport: overviewTransport(hours: nil)).topSitesOverview(
            profile: makeProfile(), token: "t", period: .week, toDate: .exact, now: now, timeZones: [1: zurich, 2: zurich]
        )
        #expect(estimated.map(\.previousVisitsToDate) == [100, 40, nil])
    }
}
