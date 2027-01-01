import Foundation
import UIKit
import UjelangCore
import XCTest
@testable import Ujelang

/// "Year in Review": which year the sheet shows, what it asks the server, what it keeps, and the dashboard's card.
@MainActor
final class YearInReviewTests: XCTestCase {
    private static let site = MatomoSite(id: 3, name: "Blog", mainURL: "https://blog.example.com", timezone: "UTC")
    private static let other = MatomoSite(id: 4, name: "Docs", mainURL: "https://docs.example.com", timezone: "UTC")

    nonisolated private static func date(_ day: String) -> Date {
        ISO8601DateFormatter().date(from: "\(day)T12:00:00Z")!
    }

    nonisolated private static let bothYears = #"{"2025":{"nb_visits":1000},"2026":{"nb_visits":1500}}"#
    nonisolated private static let refusal = #"{"result":"error","message":"Unable to authenticate with the provided token."}"#

    /// The years as given, 40 pageviews, and nothing else.
    private func makeHarness(
        _ recorder: RequestRecorder, years: String = bothYears, isRefused: @escaping @Sendable () -> Bool = { false },
        isOffline: @escaping @Sendable () -> Bool = { false }
    ) -> NavigationHarness {
        NavigationHarness(transport: ConcurrentMockTransport { request in
            let url = request.url?.absoluteString ?? ""
            recorder.record(url)
            if isOffline() {
                throw URLError(.notConnectedToInternet)
            }
            if isRefused() {
                return (Data(Self.refusal.utf8), 401)
            }
            let json = if url.contains("VisitsSummary.get"), url.contains("period=year") {
                years
            } else if url.contains("Actions.get&") {
                #"{"nb_pageviews":40}"#
            } else {
                "[]"
            }
            return (Data(json.utf8), 200)
        })
    }

    private func makeModel(_ harness: NavigationHarness, server: ServerProfile, on day: String) -> YearInReviewViewModel {
        YearInReviewViewModel(
            appState: harness.appState, profileID: server.id, site: Self.site, nowProvider: { Self.date(day) }
        )
    }

    private func yearRequests(_ recorder: RequestRecorder) -> Int {
        recorder.urls.filter { $0.contains("VisitsSummary.get") && $0.contains("period=year") }.count
    }

    // MARK: - Sheet

    func testOpensWithTheYearOfTheSeasonAndSwitches() async throws {
        let recorder = RequestRecorder()
        let harness = makeHarness(recorder)
        defer { harness.cleanup() }
        let server = try harness.saveServer(sites: [Self.site])
        let model = makeModel(harness, server: server, on: "2026-12-17")
        XCTAssertEqual(model.year, 2026)
        XCTAssertNil(model.content(isDark: false))

        await model.load()
        XCTAssertEqual(model.status, .loaded)
        XCTAssertEqual(model.review?.visits, 1500)
        XCTAssertEqual(model.review?.pageviews, 40)
        XCTAssertEqual(model.selectableYears, [2025, 2026])

        let request = model.loadRequest
        model.select(2025)
        XCTAssertNotEqual(model.loadRequest, request)
        XCTAssertNil(model.review)
        await model.load()
        XCTAssertEqual(model.review?.year, 2025)
        XCTAssertEqual(model.review?.visits, 1000)
        XCTAssertEqual(yearRequests(recorder), 2)

        // Both are kept for the day, also for a new sheet.
        let again = makeModel(harness, server: server, on: "2026-12-17")
        await again.load()
        XCTAssertEqual(again.review?.visits, 1500)
        again.select(2025)
        await again.load()
        XCTAssertEqual(again.review?.visits, 1000)
        XCTAssertEqual(yearRequests(recorder), 2)
        // Nothing of single visitors is asked for.
        XCTAssertFalse(recorder.urls.contains { $0.contains("Live.") })
    }

    func testTheYearSwitchNeedsTwoYearsWithVisits() async throws {
        let harness = makeHarness(RequestRecorder(), years: #"{"2025":[],"2026":{"nb_visits":1500}}"#)
        defer { harness.cleanup() }
        let server = try harness.saveServer(sites: [Self.site])
        let model = makeModel(harness, server: server, on: "2026-12-17")
        await model.load()
        XCTAssertEqual(model.selectableYears, [2026])
    }

    /// A site that is new in January has nothing in the year the sheet would open with.
    func testShowsTheOtherYearWhenTheFirstHasNoVisits() async throws {
        let harness = makeHarness(RequestRecorder(), years: #"{"2025":[],"2026":[],"2027":{"nb_visits":12}}"#)
        defer { harness.cleanup() }
        let server = try harness.saveServer(sites: [Self.site])
        let model = makeModel(harness, server: server, on: "2027-01-20")
        XCTAssertEqual(model.year, 2026)
        await model.load()
        XCTAssertEqual(model.year, 2027)
        XCTAssertEqual(model.review?.visits, 12)
    }

    func testASiteWithoutVisitsHasNoPicture() async throws {
        let recorder = RequestRecorder()
        let harness = makeHarness(recorder, years: "[]")
        defer { harness.cleanup() }
        let server = try harness.saveServer(sites: [Self.site])
        let model = makeModel(harness, server: server, on: "2026-12-17")
        await model.load()
        XCTAssertTrue(model.hasNoVisits)
        XCTAssertNil(model.content(isDark: false))
        XCTAssertEqual(recorder.urls.count, 1)
    }

    func testARefusedTokenCostsOneRequest() async throws {
        let recorder = RequestRecorder()
        let harness = makeHarness(recorder, isRefused: { true })
        defer { harness.cleanup() }
        let server = try harness.saveServer(sites: [Self.site])
        let model = makeModel(harness, server: server, on: "2026-12-17")
        await model.load()
        guard case .failed = model.status else {
            return XCTFail("\(model.status)")
        }
        XCTAssertEqual(recorder.urls.count, 1)
        XCTAssertTrue(harness.appState.snapshotCache.hasTokenRefusal(for: server.id))
    }

    func testOlderFiguresStayWhenTheServerCanNotBeReached() async throws {
        let recorder = RequestRecorder()
        let harness = makeHarness(recorder, isOffline: { true })
        defer { harness.cleanup() }
        let server = try harness.saveServer(sites: [Self.site])
        let older = YearInReview(
            siteID: Self.site.id, year: 2026, asOf: DayStamp(year: 2026, month: 12, day: 10), visits: 1400,
            yearsWithVisits: [2025, 2026], fetchedAt: Self.date("2026-12-10")
        )
        try harness.appState.snapshotCache.saveYearInReview(older, profileID: server.id)
        let model = makeModel(harness, server: server, on: "2026-12-17")
        await model.load()
        XCTAssertEqual(model.review, older)
        guard case .failed = model.status else {
            return XCTFail("\(model.status)")
        }
        XCTAssertNotNil(model.content(isDark: false))
    }

    func testThePictureLeavesTheSiteOutWithItsName() async throws {
        let harness = makeHarness(RequestRecorder())
        defer { harness.cleanup() }
        let server = try harness.saveServer(sites: [Self.site])
        let model = makeModel(harness, server: server, on: "2026-12-17")
        await model.load()
        XCTAssertEqual(model.content(isDark: true)?.isDark, true)
        XCTAssertEqual(model.content(isDark: false)?.siteName, "Blog")
        XCTAssertEqual(model.content(isDark: false)?.fileName, "Qumara-Blog-2026.png")
        model.showsSiteName = false
        XCTAssertNil(try XCTUnwrap(model.content(isDark: false)).siteName)
        XCTAssertEqual(model.content(isDark: false)?.fileName, "Qumara-2026.png")
    }

    func testThePicturesHaveTheirSizeInPixels() throws {
        let review = DemoDataProvider.yearInReview(siteID: 1, year: 2026, now: Self.date("2026-12-17"))
        for (format, height) in [(YearInReviewContent.Format.story, 1920), (.square, 1080)] {
            for isDark in [false, true] {
                let content = YearInReviewContent(
                    review: review, siteName: "Alpenblog", currencyCode: "CHF", format: format, isDark: isDark
                )
                let image = try XCTUnwrap(UIImage(data: try XCTUnwrap(content.renderPNG()))?.cgImage)
                XCTAssertEqual([image.width, image.height], [1080, height])
            }
        }
    }

    // MARK: - Dashboard card

    private func dashboard(
        _ harness: NavigationHarness, profileID: UUID, site: MatomoSite = site, on day: String
    ) -> SiteDashboardViewModel {
        SiteDashboardViewModel(
            appState: harness.appState, destination: SiteDestination(profileID: profileID, site: site), nowProvider: { Self.date(day) }
        )
    }

    func testTheCardShowsInSeasonUntilItIsHidden() throws {
        let harness = NavigationHarness()
        defer { harness.cleanup() }
        let server = try harness.saveServer(sites: [Self.site, Self.other])
        XCTAssertNil(dashboard(harness, profileID: server.id, on: "2026-12-14").yearInReviewCard)
        XCTAssertEqual(dashboard(harness, profileID: server.id, on: "2026-12-15").yearInReviewCard, 2026)
        XCTAssertEqual(dashboard(harness, profileID: server.id, on: "2027-01-31").yearInReviewCard, 2026)
        XCTAssertNil(dashboard(harness, profileID: server.id, on: "2027-02-01").yearInReviewCard)

        let model = dashboard(harness, profileID: server.id, on: "2026-12-15")
        model.hideYearInReviewCard()
        XCTAssertNil(model.yearInReviewCard)
        // The same year in January, but not another site and not the next year.
        XCTAssertNil(dashboard(harness, profileID: server.id, on: "2027-01-05").yearInReviewCard)
        XCTAssertEqual(dashboard(harness, profileID: server.id, on: "2027-12-20").yearInReviewCard, 2027)
        model.selectSite(Self.other)
        XCTAssertEqual(model.yearInReviewCard, 2026)
        model.selectSite(Self.site)
        XCTAssertNil(model.yearInReviewCard)
    }

    func testAHiddenCardGoesWithItsServer() throws {
        let harness = NavigationHarness()
        defer { harness.cleanup() }
        let server = try harness.saveServer(sites: [Self.site])
        dashboard(harness, profileID: server.id, on: "2026-12-20").hideYearInReviewCard()
        XCTAssertTrue(harness.appState.yearInReviewCardStore.isHidden(siteID: 3, year: 2026, profileID: server.id))
        try harness.appState.deleteProfile(server.id)
        XCTAssertFalse(harness.appState.yearInReviewCardStore.isHidden(siteID: 3, year: 2026, profileID: server.id))
    }

    func testDemoModeForgetsAHiddenCard() async {
        let harness = NavigationHarness()
        defer { harness.cleanup() }
        harness.appState.enterDemoMode()
        let demoID = DemoDataProvider.demoProfileID
        let model = dashboard(harness, profileID: demoID, site: DemoDataProvider.sites[0], on: "2026-12-20")
        XCTAssertEqual(model.yearInReviewCard, 2026)
        model.hideYearInReviewCard()
        await model.loadAll()
        XCTAssertNil(model.yearInReviewCard)
        XCTAssertEqual(dashboard(harness, profileID: demoID, site: DemoDataProvider.sites[0], on: "2026-12-20").yearInReviewCard, 2026)

        let sheet = model.makeYearInReviewViewModel()
        await sheet.load()
        XCTAssertEqual(sheet.selectableYears, [2025, 2026])
        XCTAssertNotNil(sheet.review?.revenue)
    }
}
