import Foundation
import SwiftUI
import UjelangCore
import XCTest
@testable import Ujelang

/// "Page Speed": the average first, then the trend and the pages, and what the screen says without data.
final class PageSpeedTests: XCTestCase {
    private static let site = MatomoSite(id: 3, name: "Blog", mainURL: "https://stats.example.com")
    nonisolated private static let now = ISO8601DateFormatter().date(from: "2026-12-24T12:00:00Z")!

    private static let speedAnswer = #"""
    {"avg_time_network":"0.1","avg_time_server":0.3,"avg_time_transfer":0.05,"avg_time_dom_processing":0.4,
     "avg_time_dom_completion":0.2,"avg_time_on_load":0,"avg_page_load_time":"1.05"}
    """#
    private static let historyAnswer = #"""
    {"2026-12-22":{"avg_page_load_time":1.2},"2026-12-23":[],"2026-12-24":{"avg_page_load_time":"0.9"}}
    """#
    private static let pagesAnswer = #"""
    [{"label":"/","url":"https://stats.example.com/","nb_hits":300,"avg_page_load_time":0.6},
     {"label":"/blog/post","url":"https://stats.example.com/blog/post","nb_hits":"40","avg_page_load_time":"2.5"},
     {"label":"/once","url":"https://stats.example.com/once","nb_hits":1,"avg_page_load_time":30},
     {"label":"/no-address","nb_hits":12,"avg_page_load_time":4}]
    """#

    /// What a mocked request asked for: its method, and the period that tells the average from the trend.
    nonisolated private static func part(of request: URLRequest) -> String {
        let url = request.url?.absoluteString ?? ""
        if url.contains("Actions.getPageUrls") { return "pages" }
        if url.contains("PagePerformance.get") { return url.contains("date=last30") ? "history" : "speed" }
        return url
    }

    @MainActor
    private func makeModel(
        _ harness: NavigationHarness, range: DashboardRange = .preset(.last7), segment: String? = nil
    ) throws -> PageSpeedViewModel {
        let server = try harness.saveServer(sites: [Self.site])
        return PageSpeedViewModel(
            appState: harness.appState, profileID: server.id, site: Self.site, range: range, segment: segment,
            nowProvider: { Self.now }
        )
    }

    // MARK: - Loading

    @MainActor
    func testPageSpeedAsksForTheAverageFirstThenTheTrendAndThePages() async throws {
        let requests = RequestRecorder()
        let harness = NavigationHarness(transport: ConcurrentMockTransport { request in
            requests.record(request.url?.absoluteString ?? "")
            switch Self.part(of: request) {
            case "speed": return (Data(Self.speedAnswer.utf8), 200)
            case "history": return (Data(Self.historyAnswer.utf8), 200)
            default: return (Data(Self.pagesAnswer.utf8), 200)
            }
        })
        defer { harness.cleanup() }
        let model = try makeModel(harness, segment: "browserCode==FF")
        func files() -> [String] {
            (FileManager.default.enumerator(atPath: harness.folder.path)?.allObjects as? [String] ?? []).sorted()
        }
        let before = files()
        XCTAssertEqual(model.status, .idle)
        XCTAssertFalse(model.hasNoTimingData)

        await model.load()
        XCTAssertEqual(model.status, .loaded)
        XCTAssertEqual(model.historyStatus, .loaded)
        XCTAssertEqual(model.pagesStatus, .loaded)
        XCTAssertFalse(model.isLoading)
        XCTAssertFalse(model.hasNoTimingData)
        XCTAssertEqual(model.speed?.total, 1.05)
        XCTAssertEqual(model.speed?.phases.map(\.seconds), [0.1, 0.3, 0.05, 0.4, 0.2])
        XCTAssertEqual(model.history, [
            PageSpeedDay(dateKey: "2026-12-22", seconds: 1.2), PageSpeedDay(dateKey: "2026-12-23", seconds: nil),
            PageSpeedDay(dateKey: "2026-12-24", seconds: 0.9),
        ])
        XCTAssertEqual(model.slowest.map(\.label), ["/no-address", "/blog/post", "/"], "slowest first, without the page seen once")

        XCTAssertEqual(requests.urls.count, 3)
        let first = try XCTUnwrap(requests.urls.first)
        for part in ["PagePerformance.get", "idSite=3", "period=range", "date=last7", "segment=browserCode%3D%3DFF"] {
            XCTAssertTrue(first.contains(part), "\(part): \(first)")
        }
        let history = try XCTUnwrap(requests.urls.first { $0.contains("date=last30") })
        for part in ["PagePerformance.get", "period=day", "segment=browserCode%3D%3DFF"] {
            XCTAssertTrue(history.contains(part), "\(part): \(history)")
        }
        let pages = try XCTUnwrap(requests.urls.first { $0.contains("Actions.getPageUrls") })
        for part in ["flat=1", "filter_sort_column=nb_hits", "filter_limit=100", "period=range", "date=last7", "segment=browserCode%3D%3DFF"] {
            XCTAssertTrue(pages.contains(part), "\(part): \(pages)")
        }
        XCTAssertEqual(files(), before, "nothing is kept on disk")

        // A slow page with an address opens its detail, for the same range and segment.
        let detail = try XCTUnwrap(model.makePageDetail(for: model.slowest[1]))
        XCTAssertEqual(detail.url, "https://stats.example.com/blog/post")
        XCTAssertEqual(detail.range, .preset(.last7))
        XCTAssertEqual(detail.segment, "browserCode==FF")
        XCTAssertEqual(detail.site, Self.site)
        XCTAssertNil(model.makePageDetail(for: model.slowest[0]), "no address, no detail")
    }

    @MainActor
    func testPageSpeedUnavailableWhenPluginOff() async throws {
        let unavailable: [(body: String, status: Int)] = [
            (#"{"result":"error","message":"The plugin PagePerformance is not enabled."}"#, 200),
            (#"{"result":"error","message":"You can't access this resource as it requires a 'view' access for the website id = 3."}"#, 200),
            ("Forbidden", 403),
        ]
        for answer in unavailable {
            let requests = RequestRecorder()
            let harness = NavigationHarness(transport: ConcurrentMockTransport { request in
                requests.record(request.url?.absoluteString ?? "")
                // Only the page speed report is missing.
                return Self.part(of: request) == "pages" ? (Data(Self.pagesAnswer.utf8), 200) : (Data(answer.body.utf8), answer.status)
            })
            defer { harness.cleanup() }
            let model = try makeModel(harness)

            await model.load()
            XCTAssertEqual(model.status, .unavailable, answer.body)
            XCTAssertNil(model.speed, answer.body)
            XCTAssertTrue(model.history.isEmpty, answer.body)
            XCTAssertTrue(model.slowest.isEmpty, answer.body)
            XCTAssertFalse(model.isLoading, answer.body)
            XCTAssertFalse(model.hasNoTimingData, "not the same as a period without data: \(answer.body)")
            XCTAssertEqual(requests.urls.count, 1, "nothing more is asked: \(answer.body)")
            XCTAssertFalse(harness.appState.snapshotCache.hasTokenRefusal(for: model.profileID), "no refused token: \(answer.body)")
        }
    }

    @MainActor
    func testPageSpeedSaysWhenThereIsNoTimingData() async throws {
        for answer in ["[]", "{}", #"{"avg_time_network":0,"avg_time_server":0,"avg_page_load_time":0}"#, #"{"avg_page_load_time":"0"}"#] {
            let requests = RequestRecorder()
            let harness = NavigationHarness(transport: ConcurrentMockTransport { request in
                requests.record(request.url?.absoluteString ?? "")
                return (Data(answer.utf8), 200)
            })
            defer { harness.cleanup() }
            let model = try makeModel(harness)

            await model.load()
            XCTAssertEqual(model.status, .loaded, answer)
            XCTAssertTrue(model.hasNoTimingData, answer)
            XCTAssertEqual(model.speed?.hasData, false, answer)
            XCTAssertTrue(model.history.isEmpty, answer)
            XCTAssertTrue(model.slowest.isEmpty, answer)
            XCTAssertFalse(model.isLoading, answer)
            XCTAssertEqual(requests.urls.count, 1, "a period without timing data has no slow pages to ask for: \(answer)")
        }
    }

    @MainActor
    func testPageSpeedAsksOnceAfterARefusedToken() async throws {
        let requests = RequestRecorder()
        let harness = NavigationHarness(transport: ConcurrentMockTransport { request in
            requests.record(request.url?.absoluteString ?? "")
            return (Data(#"{"result":"error","message":"Unable to authenticate with the provided token."}"#.utf8), 401)
        })
        defer { harness.cleanup() }
        let model = try makeModel(harness)
        await model.load()
        XCTAssertEqual(requests.urls.count, 1)
        guard case .failed = model.status else {
            return XCTFail("a refused token is no missing report: \(model.status)")
        }
        XCTAssertNil(model.speed)
        XCTAssertFalse(model.isLoading)
        XCTAssertTrue(harness.appState.snapshotCache.hasTokenRefusal(for: model.profileID))

        // Without a token nothing is sent.
        try harness.appState.tokenStore.deleteToken(for: model.profileID)
        await model.load()
        XCTAssertEqual(requests.urls.count, 1)
        guard case .failed = model.status else {
            return XCTFail("expected a failure, got \(model.status)")
        }
    }

    @MainActor
    func testPageSpeedKeepsTheAverageWhenAPartFails() async throws {
        let isOffline = LockedFlag()
        let harness = NavigationHarness(transport: ConcurrentMockTransport { request in
            if isOffline.value {
                throw URLError(.notConnectedToInternet)
            }
            switch Self.part(of: request) {
            case "speed": return (Data(Self.speedAnswer.utf8), 200)
            case "history": return (Data(Self.historyAnswer.utf8), 200)
            default: return (Data(#"{"result":"error","message":"The plugin Actions is not enabled."}"#.utf8), 200)
            }
        })
        defer { harness.cleanup() }
        let model = try makeModel(harness)
        await model.load()
        XCTAssertEqual(model.status, .loaded)
        XCTAssertEqual(model.historyStatus, .loaded)
        XCTAssertEqual(model.pagesStatus, .unavailable)
        XCTAssertEqual(model.speed?.total, 1.05)
        XCTAssertEqual(model.history.count, 3)
        XCTAssertTrue(model.slowest.isEmpty)

        // The server can't be reached: one request, and what was loaded stays under the message.
        isOffline.value = true
        await model.load()
        guard case let .failed(message) = model.status else {
            return XCTFail("expected a failure, got \(model.status)")
        }
        XCTAssertFalse(message.isEmpty)
        XCTAssertEqual(model.speed?.total, 1.05)
        XCTAssertEqual(model.history.count, 3)
        XCTAssertFalse(model.isLoading)
    }

    @MainActor
    func testPageSpeedInDemoModeNeedsNoNetwork() async throws {
        let requests = RequestRecorder()
        let harness = NavigationHarness(transport: ConcurrentMockTransport { request in
            requests.record(request.url?.absoluteString ?? "")
            throw URLError(.notConnectedToInternet)
        })
        defer { harness.cleanup() }
        harness.appState.enterDemoMode()
        let models = ScreenModels(appState: harness.appState)
        let site = SiteDestination(profileID: DemoDataProvider.demoProfileID, site: DemoDataProvider.sites[0])
        harness.appState.navigationPath = [.site(site)]
        let dashboard = models.dashboard(for: site)
        dashboard.range = .preset(.last7)
        await dashboard.loadSegments()
        dashboard.selectedSegment = try XCTUnwrap(dashboard.availableSegments?.first)
        let route = AppRoute.pageSpeed(site)
        XCTAssertEqual(route.destination, site)

        // Opened from More Reports, the screen takes over the dashboard's range and segment.
        harness.appState.navigationPath.append(route)
        let model = try XCTUnwrap(models.pageSpeed(for: route))
        XCTAssertTrue(models.pageSpeed(for: route) === model, "one model per screen")
        XCTAssertEqual(model.range, .preset(.last7))
        XCTAssertEqual(model.segment, dashboard.segmentDefinition)
        XCTAssertNotNil(model.segment)

        await model.load()
        XCTAssertEqual(model.status, .loaded)
        XCTAssertEqual(model.speed?.phases.count, 6)
        XCTAssertEqual(model.history.count, 30)
        XCTAssertFalse(model.slowest.isEmpty)
        XCTAssertTrue(model.slowest.allSatisfy { model.makePageDetail(for: $0) != nil }, "every demo page has an address")
        XCTAssertTrue(requests.urls.isEmpty)

        // A segment without visits has no timing data.
        let empty = PageSpeedViewModel(
            appState: harness.appState, profileID: DemoDataProvider.demoProfileID, site: site.site, range: .preset(.last7),
            segment: "referrerName==newsletter-dezember", nowProvider: { Self.now }
        )
        await empty.load()
        XCTAssertEqual(empty.status, .loaded)
        XCTAssertTrue(empty.hasNoTimingData)
    }

    // MARK: - Screen

    @MainActor
    func testPageSpeedTrendHasGapsOnDaysWithoutData() {
        let calendar = Calendar(identifier: .gregorian)
        func day(_ number: Int, _ seconds: Double?) -> PageSpeedDay {
            PageSpeedDay(dateKey: String(format: "2026-12-%02d", number), seconds: seconds)
        }
        let points = PageSpeedView.trendPoints(
            [day(1, nil), day(2, 1.2), day(3, 0.9), day(4, nil), day(5, nil), day(6, 2), day(7, 0), day(8, 1.1), day(9, 1)],
            calendar: calendar
        )
        XCTAssertEqual(points.map(\.id), ["2026-12-02", "2026-12-03", "2026-12-06", "2026-12-08", "2026-12-09"])
        XCTAssertEqual(points.map(\.run), [0, 0, 1, 2, 2], "a line never crosses a day without data")
        XCTAssertEqual(points.map(\.seconds), [1.2, 0.9, 2, 1.1, 1])
        XCTAssertEqual(points.first?.date, DayStamp(year: 2026, month: 12, day: 2).date(in: calendar))

        XCTAssertTrue(PageSpeedView.trendPoints([day(1, nil), day(2, 0)]).isEmpty)
        XCTAssertTrue(PageSpeedView.trendPoints([]).isEmpty)
        // A key that is no day is a gap, too.
        XCTAssertEqual(
            PageSpeedView.trendPoints([day(1, 1), PageSpeedDay(dateKey: "2026-12", seconds: 1), day(3, 1)]).map(\.run), [0, 1]
        )
    }

    @MainActor
    func testPageSpeedSecondsText() throws {
        XCTAssertEqual(
            PageSpeedView.secondsText(1.239, locale: Locale(identifier: "en_US")).filter(\.isNumber), "124", "two decimals"
        )
        XCTAssertEqual(PageSpeedView.secondsText(0, locale: Locale(identifier: "en_US")).filter(\.isNumber), "000")
        try XCTSkipUnless(Bundle.main.preferredLocalizations.first == "en", "English pass only")
        XCTAssertEqual(PageSpeedView.secondsText(1.239, locale: Locale(identifier: "en_US")), "1.24 s")
        XCTAssertEqual(PageSpeedView.secondsText(12, locale: Locale(identifier: "de_CH")), "12.00 s")
    }
}

/// A switch a mocked transport reads from any thread.
private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = false
    var value: Bool {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
