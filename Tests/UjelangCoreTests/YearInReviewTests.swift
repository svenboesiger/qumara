import Foundation
import Testing
@testable import UjelangCore

@Suite("Year in review")
struct YearInReviewTests {
    private static let shop = MatomoSite(id: 3, name: "Shop", mainURL: "https://shop.example.com", currency: "CHF", isEcommerce: true)
    private static let blog = MatomoSite(id: 3, name: "Blog", mainURL: "https://blog.example.com")

    private static func day(_ text: String) -> DayStamp {
        DayStamp(matomoString: text)!
    }

    // MARK: - Which year

    @Test(arguments: [
        ("2026-01-01", 2025), ("2026-06-30", 2025), ("2026-11-30", 2025), ("2026-12-01", 2026), ("2026-12-31", 2026), ("2027-01-01", 2026),
    ])
    func decemberShowsItsOwnYearAndTheOtherMonthsTheYearBefore(today: String, expected: Int) {
        #expect(YearInReview.defaultYear(today: Self.day(today)) == expected)
    }

    @Test func offersTheRunningYearAndTheOneBefore() {
        #expect(YearInReview.offeredYears(today: Self.day("2026-12-17")) == [2025, 2026])
    }

    @Test(arguments: [
        ("2026-12-14", false), ("2026-12-15", true), ("2026-12-31", true), ("2027-01-31", true), ("2027-02-01", false),
        ("2026-07-15", false),
    ])
    func theDashboardCardHasASeason(today: String, expected: Bool) {
        #expect(YearInReview.isSeason(today: Self.day(today)) == expected)
    }

    @Test(arguments: [("2026-12-30", true), ("2026-12-31", false), ("2027-01-01", false)])
    func isSoFarUntilTheLastDay(today: String, expected: Bool) {
        #expect(YearInReview.isSoFar(year: 2026, today: Self.day(today)) == expected)
    }

    // MARK: - Months and days

    @Test func theMonthsStandInTheirPlaceAndTheOnesToComeAreMissing() {
        let points = [
            SparklinePoint(dateKey: "2026-01", visits: 10), SparklinePoint(dateKey: "2026-02", visits: 30),
            SparklinePoint(dateKey: "2026-03", visits: 30), SparklinePoint(dateKey: "2025-12", visits: 99),
        ]
        let months = YearInReview.months(from: points, year: 2026)
        #expect(months.count == 12)
        #expect(Array(months.prefix(4)) == [10, 30, 30, nil])
        // The first of two equal months.
        #expect(Self.review(months: months).bestMonth == .init(month: 2, visits: 30))
    }

    @Test func withoutVisitsThereIsNoBestMonthAndNoBusiestDay() {
        #expect(YearInReview.months(from: [], year: 2026).isEmpty)
        #expect(Self.review(months: []).bestMonth == nil)
        #expect(Self.review(months: Array(repeating: 0, count: 12)).bestMonth == nil)
        #expect(YearInReview.busiestDay(in: [SparklinePoint(dateKey: "2026-02-03", visits: 0)], year: 2026) == nil)
    }

    @Test func theBusiestDayIsTheFirstWithTheMostVisits() {
        let points = [
            SparklinePoint(dateKey: "2026-03-02", visits: 7), SparklinePoint(dateKey: "2026-02-11", visits: 7),
            SparklinePoint(dateKey: "2026-02-10", visits: 5), SparklinePoint(dateKey: "2025-12-31", visits: 50),
            SparklinePoint(dateKey: "no day", visits: 90),
        ]
        #expect(YearInReview.busiestDay(in: points, year: 2026) == .init(day: Self.day("2026-02-11"), visits: 7))
    }

    @Test func aLeapDayCanBeTheBusiest() {
        let points = [SparklinePoint(dateKey: "2028-02-28", visits: 5), SparklinePoint(dateKey: "2028-02-29", visits: 9)]
        #expect(YearInReview.busiestDay(in: points, year: 2028)?.day == DayStamp(year: 2028, month: 2, day: 29))
    }

    @Test(arguments: [("2026-12-17", "2025-12-17"), ("2028-02-29", "2027-02-28"), ("2029-02-28", "2028-02-28")])
    func theSameDayAYearEarlier(today: String, expected: String) {
        #expect(YearInReview.sameDayAYearBefore(Self.day(today)) == Self.day(expected))
    }

    // MARK: - Change, sources, phones

    @Test func theChangeNeedsAYearBefore() throws {
        let locale = Locale(identifier: "en_US")
        #expect(Self.review(visits: 120, previousVisits: 100).change(locale: locale)?.formatted == "▲ 20.0%")
        #expect(Self.review(visits: 120, previousVisits: nil).change(locale: locale) == nil)
        #expect(Self.review(visits: 120, previousVisits: 0).change(locale: locale) == nil)
    }

    @Test func theSourcesAreMergedByVisits() {
        func row(_ label: String, _ value: Int) -> RankedRow { RankedRow(id: label, label: label, value: value) }
        let merged = YearInReview.topRows(from: [
            [row("news.example", 40), row("Others", 900), row("", 800)], [row("Google", 90), row("Bing", 5)],
            [row("Mastodon", 30)], [row("ChatGPT", 41), row("google", 3)],
        ])
        #expect(merged.map(\.label) == ["Google", "ChatGPT", "news.example"])
    }

    @Test func phonesAreFoundInEveryLanguage() throws {
        let json = #"""
        [{"label":"Téléphone","nb_visits":50,"segment":"deviceType==smartphone"},
         {"label":"Klassisch","nb_visits":"5","segment":"deviceType==feature+phone"},
         {"label":"Groß","nb_visits":5,"logo":"plugins/Morpheus/icons/dist/devices/phablet.png"},
         {"label":"Ordinateur","nb_visits":35,"segment":"deviceType==desktop"},
         {"label":"Smartphone","nb_visits":5}]
        """#
        let rows = try JSONDecoder().decode([YearInReview.DeviceRow].self, from: Data(json.utf8))
        #expect(YearInReview.phoneShare(of: rows) == 0.65)
        #expect(YearInReview.phoneShare(of: []) == nil)
    }

    // MARK: - Requests

    private struct Asked: Sendable {
        let method: String
        let period: String
        let date: String
        let goal: String?

        init(_ request: URLRequest) {
            let query = queryDictionary(from: request.url)
            method = query["method"] ?? ""
            period = query["period"] ?? ""
            date = query["date"] ?? ""
            goal = query["idGoal"]
        }
    }

    private static let years = #"{"2025":{"nb_visits":1000},"2026":{"nb_visits":1500}}"#

    /// A server with every report of a shop.
    private static func answer(_ asked: Asked) -> String {
        switch (asked.method, asked.period) {
        case ("VisitsSummary.get", "year"): years
        case ("VisitsSummary.get", "range"): #"{"nb_visits":1200}"#
        case ("VisitsSummary.get", "month"): #"{"2026-01":{"nb_visits":700},"2026-02":{"nb_visits":800},"2026-03":[]}"#
        case ("VisitsSummary.get", "day"): #"{"2026-01-04":{"nb_visits":60},"2026-02-05":{"nb_visits":90},"2026-02-06":[]}"#
        case ("Actions.get", _): #"{"nb_pageviews":4000}"#
        case ("Actions.getPageUrls", _):
            #"[{"label":"/a","nb_hits":9},{"label":"/b","nb_hits":8},{"label":"/c","nb_hits":7},{"label":"/d","nb_hits":6}]"#
        case ("Referrers.getWebsites", _): #"[{"label":"news.example","nb_visits":40}]"#
        case ("Referrers.getSearchEngines", _): #"[{"label":"Google","nb_visits":90}]"#
        case ("Referrers.getSocials", _): #"[{"label":"Mastodon","nb_visits":30}]"#
        case ("Referrers.getAIAssistants", _): #"[{"label":"ChatGPT","nb_visits":41}]"#
        case ("Referrers.getReferrerType", _): #"[{"label":"Direct Entry","nb_visits":300}]"#
        case ("UserCountry.getCountry", _):
            #"[{"label":"Unknown","nb_visits":99,"code":"xx"},{"label":"Switzerland","nb_visits":80,"code":"ch"}]"#
        case ("DevicesDetection.getType", _):
            #"[{"label":"Smartphone","nb_visits":60,"segment":"deviceType==smartphone"},{"label":"Desktop","nb_visits":40}]"#
        case ("Goals.get", _): #"{"nb_conversions":12,"revenue":345.5}"#
        default: "[]"
        }
    }

    private static let missing = #"{"result":"error","message":"The method does not exist or is not available."}"#

    /// - Parameter failing: the answer and status for a request that isn't to succeed; `nil` for the others.
    private static func load(
        site: MatomoSite = shop, year: Int = 2026, today: String = "2026-12-17",
        failing: @escaping @Sendable (Asked) -> (String, Int)? = { _ in nil }
    ) async throws -> (review: YearInReview, asked: [Asked]) {
        let transport = MockHTTPTransport { request in
            let asked = Asked(request)
            let (text, status) = failing(asked) ?? (answer(asked), 200)
            return (Data(text.utf8), status)
        }
        let review = try await MatomoAPIClient(transport: transport).yearInReview(
            profile: makeProfile(), token: "token", site: site, year: year, today: day(today),
            now: Date(timeIntervalSince1970: 1_800_000_000)
        )
        return (review, await transport.recordedRequests().map(Asked.init))
    }

    @Test func readsAYearFromTheSitesReports() async throws {
        let (review, asked) = try await Self.load()
        #expect(review.year == 2026 && review.siteID == 3 && review.isSoFar)
        #expect(review.visits == 1500)
        #expect(review.pageviews == 4000)
        #expect(review.bestMonth == .init(month: 2, visits: 800))
        #expect(review.busiestDay == .init(day: Self.day("2026-02-05"), visits: 90))
        #expect(review.topPages.map(\.label) == ["/a", "/b", "/c"])
        #expect(review.topSources.map(\.label) == ["Google", "ChatGPT", "news.example"])
        #expect(review.topCountry?.code == "ch")
        #expect(review.phoneShare == 0.6)
        #expect(review.orders == 12 && review.revenue == 345.5)
        #expect(review.yearsWithVisits == [2025, 2026])
        #expect(!review.hasGaps)

        // The visits come first and alone; the days are one request.
        #expect(asked.first.map { [$0.method, $0.period, $0.date] } == ["VisitsSummary.get", "year", "2025-01-01,2026-12-17"])
        #expect(asked.filter { $0.period == "day" }.map(\.date) == ["2026-01-01,2026-12-17"])
        #expect(asked.filter { $0.period == "month" }.map(\.date) == ["2026-01-01,2026-12-17"])
        #expect(asked.filter { $0.method == "Goals.get" }.map(\.goal) == ["ecommerceOrder"])
        #expect(!asked.contains { $0.method == "Referrers.getReferrerType" })
        #expect(!asked.contains { $0.method.hasPrefix("Live.") })
    }

    /// A running year against the whole year before would look like a loss until December.
    @Test func aRunningYearIsComparedWithTheSameDays() async throws {
        let (review, asked) = try await Self.load()
        #expect(review.previousVisits == 1200)
        #expect(asked.filter { $0.period == "range" }.map(\.date) == ["2025-01-01,2025-12-17"])
    }

    @Test func aFinishedYearIsComparedWithTheWholeYearBefore() async throws {
        let (review, asked) = try await Self.load(today: "2027-03-04")
        #expect(!review.isSoFar)
        #expect(review.previousVisits == 1000)
        #expect(!asked.contains { $0.period == "range" })
        #expect(asked.first?.date == "2025-01-01,2027-03-04")
        #expect(asked.filter { $0.period == "day" }.map(\.date) == ["2026-01-01,2026-12-31"])
        #expect(asked.first { $0.method == "Actions.get" }?.date == "2026-12-31")
    }

    @Test func aFirstYearHasNoChange() async throws {
        let (review, asked) = try await Self.load { asked in
            asked.period == "year" && asked.method == "VisitsSummary.get" ? (#"{"2025":[],"2026":{"nb_visits":1500}}"#, 200) : nil
        }
        #expect(review.previousVisits == nil)
        #expect(review.yearsWithVisits == [2026])
        #expect(!asked.contains { $0.period == "range" })
    }

    @Test func aYearWithoutVisitsAsksForNothingMore() async throws {
        let (review, asked) = try await Self.load { _ in (#"{"2025":{"nb_visits":4},"2026":[]}"#, 200) }
        #expect(review.visits == 0)
        #expect(review.yearsWithVisits == [2025])
        #expect(asked.count == 1)
    }

    @Test func onlyAShopIsAskedForOrders() async throws {
        let (review, asked) = try await Self.load(site: Self.blog)
        #expect(review.orders == nil && review.revenue == nil)
        #expect(!asked.contains { $0.method == "Goals.get" })
    }

    @Test func partsAServerDoesNotHaveAreLeftOut() async throws {
        let (review, _) = try await Self.load { asked in
            asked.method == "VisitsSummary.get" && asked.period == "year" ? nil : (Self.missing, 200)
        }
        #expect(review.visits == 1500)
        #expect(review.pageviews == nil && review.previousVisits == nil && review.phoneShare == nil && review.orders == nil)
        #expect(review.months.isEmpty && review.busiestDay == nil && review.topCountry == nil)
        #expect(review.topPages.isEmpty && review.topSources.isEmpty)
        // The server has answered for all of them: there is nothing to try again.
        #expect(!review.hasGaps)
    }

    @Test func aPartThatFailedForNowIsAGap() async throws {
        let (review, _) = try await Self.load { $0.method == "UserCountry.getCountry" ? ("busy", 503) : nil }
        #expect(review.topCountry == nil)
        #expect(review.pageviews == 4000)
        #expect(review.hasGaps)
    }

    /// AI assistants are a report of newer servers only; without them the other three are still the sources.
    @Test func sourcesDoNotNeedTheAssistants() async throws {
        let (review, asked) = try await Self.load { $0.method == "Referrers.getAIAssistants" ? (Self.missing, 200) : nil }
        #expect(review.topSources.map(\.label) == ["Google", "news.example", "Mastodon"])
        #expect(!asked.contains { $0.method == "Referrers.getReferrerType" })
    }

    /// Without one of the three lists the order of the others would be wrong.
    @Test func sourcesFallBackToTheReferrerTypes() async throws {
        let (review, _) = try await Self.load { $0.method == "Referrers.getSearchEngines" ? (Self.missing, 200) : nil }
        #expect(review.topSources.map(\.label) == ["Direct Entry"])
    }

    /// Matomo locks an address out after too many refused requests.
    @Test func aRefusedTokenCostsOneRequest() async throws {
        let refused = #"{"result":"error","message":"Unable to authenticate with the provided token."}"#
        let transport = MockHTTPTransport { _ in (Data(refused.utf8), 401) }
        await #expect(throws: MatomoError.self) {
            _ = try await MatomoAPIClient(transport: transport).yearInReview(
                profile: makeProfile(), token: "token", site: Self.shop, year: 2026, today: Self.day("2026-12-17"), now: Date()
            )
        }
        #expect(await transport.recordedRequests().count == 1)
    }

    /// Refused in the middle: the whole load ends with it.
    @Test func aTokenRefusedLaterEndsTheLoad() async throws {
        let refused = #"{"result":"error","message":"Unable to authenticate with the provided token."}"#
        await #expect(throws: MatomoError.self) {
            _ = try await Self.load { $0.method == "Actions.getPageUrls" ? (refused, 401) : nil }
        }
    }

    // MARK: - Storage

    private static func review(
        year: Int = 2026, asOf: String = "2026-12-17", visits: Int = 1500, previousVisits: Int? = nil, months: [Int?] = [],
        fetchedAt: Date = Date(timeIntervalSince1970: 1_800_000_000)
    ) -> YearInReview {
        YearInReview(
            siteID: 3, year: year, asOf: day(asOf), visits: visits, previousVisits: previousVisits, months: months,
            yearsWithVisits: [year], fetchedAt: fetchedAt
        )
    }

    @Test func aStoredYearIsUsedForADay() throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        let cache = SnapshotCache(containerURL: container.url)
        let (server, other, now) = (UUID(), UUID(), Date(timeIntervalSince1970: 1_800_000_000))
        let review = Self.review(months: [5, nil], fetchedAt: now)
        try cache.saveYearInReview(review, profileID: server)
        func load(_ today: String, after seconds: TimeInterval, year: Int = 2026, profileID: UUID? = nil) -> YearInReview? {
            cache.loadYearInReview(
                profileID: profileID ?? server, siteID: 3, year: year, today: Self.day(today), now: now.addingTimeInterval(seconds)
            )
        }
        #expect(load("2026-12-17", after: 60) == review)
        #expect(load("2026-12-17", after: 60, year: 2025) == nil)
        #expect(load("2026-12-17", after: 60, profileID: other) == nil)
        // A running year grows with each day.
        #expect(load("2026-12-18", after: 60) == nil)
        #expect(load("2026-12-17", after: 86_400) == nil)
        #expect(cache.loadStaleYearInReview(profileID: server, siteID: 3, year: 2026) == review)

        // A year that was over when it was read doesn't.
        let finished = Self.review(year: 2025, asOf: "2026-12-17", fetchedAt: now)
        try cache.saveYearInReview(finished, profileID: server)
        #expect(load("2026-12-18", after: 60, year: 2025) == finished)

        cache.deleteReportMetadata(for: server)
        #expect(cache.loadStaleYearInReview(profileID: server, siteID: 3, year: 2026) == nil)
    }

    @Test func aHiddenCardStaysHiddenForItsSiteAndYear() throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        let store = YearInReviewCardStore(containerURL: container.url)
        let (server, other) = (UUID(), UUID())
        #expect(!store.isHidden(siteID: 3, year: 2026, profileID: server))
        try store.hide(siteID: 3, year: 2026, profileID: server)
        try store.hide(siteID: 4, year: 2026, profileID: server)
        try store.hide(siteID: 3, year: 2026, profileID: other)
        #expect(store.isHidden(siteID: 3, year: 2026, profileID: server))
        #expect(store.isHidden(siteID: 4, year: 2026, profileID: server))
        #expect(!store.isHidden(siteID: 3, year: 2027, profileID: server))

        try store.removeAll(for: server)
        try store.removeAll(for: server)
        #expect(!store.isHidden(siteID: 3, year: 2026, profileID: server))
        #expect(store.isHidden(siteID: 3, year: 2026, profileID: other))
    }

    // MARK: - Demo Mode

    @Test(arguments: [1, 2, 3])
    func theDemoHasAFullYear(siteID: Int) throws {
        let now = ISO8601DateFormatter().date(from: "2026-12-17T12:00:00Z")!
        let review = DemoDataProvider.yearInReview(siteID: siteID, year: 2026, now: now)
        #expect(review.isSoFar)
        #expect(review.visits == DemoDataProvider.dashboardSnapshot(siteID: siteID, preset: .year, now: now).summary.visits)
        #expect(review.months.compactMap { $0 }.reduce(0, +) == review.visits)
        #expect(review.months.count == 12)
        #expect(review.change(locale: Locale(identifier: "en_US"))?.direction == .up)
        #expect(try #require(review.busiestDay).day <= review.asOf)
        #expect(review.topPages.count == 3 && review.topSources.count == 3)
        #expect(!review.topSources.contains { $0.label == "Direct Entry" })
        #expect(review.topCountry != nil && review.phoneShare != nil)
        #expect((review.revenue != nil) == (siteID == 1))
        #expect(review.yearsWithVisits == [2025, 2026])

        let before = DemoDataProvider.yearInReview(siteID: siteID, year: 2025, now: now)
        #expect(!before.isSoFar)
        #expect(before.visits < review.visits)
        #expect(before.visits == review.previousVisits)
    }

    @Test func aRunningDemoYearEndsToday() throws {
        let now = ISO8601DateFormatter().date(from: "2027-03-05T12:00:00Z")!
        let review = DemoDataProvider.yearInReview(siteID: 1, year: 2027, now: now)
        #expect(review.months.map { $0 != nil } == Array(repeating: true, count: 3) + Array(repeating: false, count: 9))
        #expect(try #require(review.busiestDay).day <= DayStamp(year: 2027, month: 3, day: 5))
    }
}
