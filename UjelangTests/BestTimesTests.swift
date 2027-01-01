import Foundation
import SwiftUI
import UjelangCore
import XCTest
@testable import Ujelang

/// "Best Times": its one request, its cache of a day, and what the screen says.
final class BestTimesTests: XCTestCase {
    private static let site = MatomoSite(id: 3, name: "Blog", mainURL: "https://stats.example.com", timezone: "Europe/Zurich")
    nonisolated private static let now = ISO8601DateFormatter().date(from: "2026-12-24T12:00:00Z")!
    private static let method = "VisitTime.getVisitInformationPerServerTime"
    /// Two Mondays and a Tuesday.
    private static let answer = #"""
    {"2026-12-14":[{"label":"9h","nb_visits":"10"}],"2026-12-21":[{"label":"9h","nb_visits":30},{"label":"20h","nb_visits":8}],
     "2026-12-22":[{"label":"13","nb_visits":12}],"2026-12-23":[]}
    """#

    @MainActor
    private func makeModel(_ harness: NavigationHarness, segment: String? = nil, now: Date = now) throws -> BestTimesViewModel {
        let server = try harness.saveServer(sites: [Self.site])
        return BestTimesViewModel(
            appState: harness.appState, profileID: server.id, site: Self.site, segment: segment, nowProvider: { now }
        )
    }

    private func cached(at date: Date) -> HourlyHeatmap {
        HourlyHeatmap.make(days: ["2026-12-16": [HourRow(hour: 7, visits: 5)]], fetchedAt: date)
    }

    // MARK: - Loading

    @MainActor
    func testBestTimesAsksOnceForTheLast28DaysAndKeepsTheAnswer() async throws {
        let requests = RequestRecorder()
        let harness = NavigationHarness(transport: ConcurrentMockTransport { request in
            requests.record(request.url?.absoluteString ?? "")
            return (Data(Self.answer.utf8), 200)
        })
        defer { harness.cleanup() }
        let model = try makeModel(harness, segment: "browserCode==FF")
        XCTAssertEqual(model.status, .idle)

        await model.load()
        XCTAssertEqual(model.status, .loaded)
        XCTAssertFalse(model.isShowingCachedCopy)
        let heatmap = try XCTUnwrap(model.heatmap)
        XCTAssertEqual(heatmap.peak, HourlyHeatmap.Slot(weekday: 0, hour: 9, value: 20))
        XCTAssertEqual(heatmap.value(weekday: 1, hour: 13), 12)
        XCTAssertEqual(heatmap.dayCounts, [2, 1, 1, 0, 0, 0, 0])
        XCTAssertEqual(heatmap.fetchedAt, Self.now)

        XCTAssertEqual(requests.urls.count, 1)
        let url = try XCTUnwrap(requests.urls.first)
        for part in [Self.method, "idSite=3", "period=day", "date=previous28", "hideFutureHoursWhenToday=0", "segment=browserCode%3D%3DFF"] {
            XCTAssertTrue(url.contains(part), "\(part): \(url)")
        }

        // The answer is kept, for its segment only, and reused: opening the screen again asks for nothing.
        let cache = harness.appState.snapshotCache
        XCTAssertEqual(cache.loadBestTimes(profileID: model.profileID, siteID: 3, segment: "browserCode==FF", now: Self.now), heatmap)
        XCTAssertNil(cache.loadStaleBestTimes(profileID: model.profileID, siteID: 3))
        let again = BestTimesViewModel(
            appState: harness.appState, profileID: model.profileID, site: Self.site, segment: "browserCode==FF",
            nowProvider: { Self.now + 23 * 3_600 }
        )
        await again.load()
        XCTAssertEqual(again.heatmap, heatmap)
        XCTAssertEqual(again.status, .loaded)
        XCTAssertEqual(requests.urls.count, 1, "younger than a day")

        // Pulling down asks, and so does a copy that is a day old.
        await again.load(forceRefresh: true)
        XCTAssertEqual(requests.urls.count, 2)
        let later = BestTimesViewModel(
            appState: harness.appState, profileID: model.profileID, site: Self.site, segment: "browserCode==FF",
            nowProvider: { Self.now + 48 * 3_600 }
        )
        await later.load()
        XCTAssertEqual(requests.urls.count, 3)
        XCTAssertEqual(later.heatmap?.fetchedAt, Self.now + 48 * 3_600)
    }

    @MainActor
    func testBestTimesUnavailableWhenPluginOff() async throws {
        let unavailable: [(body: String, status: Int)] = [
            (#"{"result":"error","message":"The plugin VisitTime is not enabled."}"#, 200),
            (#"{"result":"error","message":"You can't access this resource as it requires a 'view' access for the website id = 3."}"#, 200),
            ("Forbidden", 403),
        ]
        for answer in unavailable {
            let harness = NavigationHarness(transport: ConcurrentMockTransport { _ in (Data(answer.body.utf8), answer.status) })
            defer { harness.cleanup() }
            let model = try makeModel(harness)
            // A copy from the time the server still had the report.
            try harness.appState.snapshotCache.saveBestTimes(cached(at: Self.now - 30 * 3_600), profileID: model.profileID, siteID: 3)

            await model.load()
            XCTAssertEqual(model.status, .unavailable, answer.body)
            XCTAssertNil(model.heatmap, answer.body)
            XCTAssertFalse(model.isShowingCachedCopy, answer.body)
            XCTAssertFalse(harness.appState.snapshotCache.hasTokenRefusal(for: model.profileID), "no refused token: \(answer.body)")
            // The copy is gone with the report: opening the screen again doesn't bring the old grid back.
            XCTAssertNil(harness.appState.snapshotCache.loadStaleBestTimes(profileID: model.profileID, siteID: 3), answer.body)
            let again = BestTimesViewModel(
                appState: harness.appState, profileID: model.profileID, site: Self.site, nowProvider: { Self.now }
            )
            await again.load()
            XCTAssertEqual(again.status, .unavailable, answer.body)
            XCTAssertNil(again.heatmap, answer.body)
        }
    }

    @MainActor
    func testBestTimesServesDayOldCacheOffline() async throws {
        let requests = RequestRecorder()
        let harness = NavigationHarness(transport: ConcurrentMockTransport { request in
            requests.record(request.url?.absoluteString ?? "")
            throw URLError(.notConnectedToInternet)
        })
        defer { harness.cleanup() }
        let model = try makeModel(harness)
        let old = cached(at: Self.now - 24 * 3_600)
        try harness.appState.snapshotCache.saveBestTimes(old, profileID: model.profileID, siteID: 3)

        await model.load()
        XCTAssertEqual(requests.urls.count, 1, "a day old: the server is asked")
        XCTAssertEqual(model.heatmap, old)
        XCTAssertTrue(model.isShowingCachedCopy)
        guard case let .failed(message) = model.status else {
            return XCTFail("expected a failure, got \(model.status)")
        }
        XCTAssertFalse(message.isEmpty)
        XCTAssertEqual(harness.appState.snapshotCache.loadStaleBestTimes(profileID: model.profileID, siteID: 3), old, "the copy stays")

        // Without a copy there is only the message.
        let segmented = BestTimesViewModel(
            appState: harness.appState, profileID: model.profileID, site: Self.site, segment: "browserCode==FF", nowProvider: { Self.now }
        )
        await segmented.load()
        XCTAssertNil(segmented.heatmap)
        XCTAssertFalse(segmented.isShowingCachedCopy)
        guard case .failed = segmented.status else {
            return XCTFail("expected a failure, got \(segmented.status)")
        }
    }

    @MainActor
    func testBestTimesShowsARefusedTokenAsAFailureAndSendsNothingWithoutAToken() async throws {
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
        XCTAssertNil(model.heatmap)
        XCTAssertTrue(harness.appState.snapshotCache.hasTokenRefusal(for: model.profileID))

        // Without a token nothing is sent.
        try harness.appState.tokenStore.deleteToken(for: model.profileID)
        await model.load(forceRefresh: true)
        XCTAssertEqual(requests.urls.count, 1)
        guard case .failed = model.status else {
            return XCTFail("expected a failure, got \(model.status)")
        }
    }

    @MainActor
    func testBestTimesInDemoModeNeedsNoNetwork() async throws {
        let requests = RequestRecorder()
        let harness = NavigationHarness(transport: ConcurrentMockTransport { request in
            requests.record(request.url?.absoluteString ?? "")
            throw URLError(.notConnectedToInternet)
        })
        defer { harness.cleanup() }
        harness.appState.enterDemoMode()
        let site = DemoDataProvider.sites[0]
        let dashboard = SiteDashboardViewModel(
            appState: harness.appState, destination: SiteDestination(profileID: DemoDataProvider.demoProfileID, site: site),
            nowProvider: { Self.now }
        )
        let model = dashboard.makeBestTimesViewModel()
        XCTAssertEqual(model.site, site)
        XCTAssertNil(model.segment)
        await model.load()
        XCTAssertEqual(model.status, .loaded)
        XCTAssertEqual(model.heatmap?.dayCounts, Array(repeating: 4, count: 7))
        XCTAssertEqual(model.heatmap?.busiest.count, 5)
        XCTAssertTrue(requests.urls.isEmpty)

        // A segment without visits has no busiest hour.
        let empty = BestTimesViewModel(
            appState: harness.appState, profileID: DemoDataProvider.demoProfileID, site: site,
            segment: "referrerName==newsletter-dezember", nowProvider: { Self.now }
        )
        await empty.load()
        XCTAssertEqual(empty.status, .loaded)
        XCTAssertNotNil(empty.heatmap)
        XCTAssertNil(empty.heatmap?.peak)
    }

    // MARK: - Screen

    @MainActor
    func testBestTimesOpensFromMoreReportsWithTheDashboardsSegment() async throws {
        let harness = NavigationHarness()
        defer { harness.cleanup() }
        harness.appState.enterDemoMode()
        let models = ScreenModels(appState: harness.appState)
        let site = SiteDestination(profileID: DemoDataProvider.demoProfileID, site: DemoDataProvider.sites[0])
        harness.appState.navigationPath = [.site(site)]
        let dashboard = models.dashboard(for: site)
        dashboard.range = .preset(.last7)
        await dashboard.loadSegments()
        dashboard.selectedSegment = try XCTUnwrap(dashboard.availableSegments?.first)
        let route = AppRoute.bestTimes(site)
        XCTAssertEqual(route.destination, site)

        harness.appState.navigationPath.append(route)
        let model = try XCTUnwrap(models.bestTimes(for: route))
        XCTAssertEqual(model.segment, dashboard.segmentDefinition)
        XCTAssertNotNil(model.segment)
        XCTAssertTrue(models.bestTimes(for: route) === model, "one model per screen")
    }

    @MainActor
    func testBestTimesTexts() {
        let german = Locale(identifier: "de_CH")
        let american = Locale(identifier: "en_US")
        XCTAssertEqual(BestTimesView.weekdayOrder(for: german), [0, 1, 2, 3, 4, 5, 6], "Monday first")
        XCTAssertEqual(BestTimesView.weekdayOrder(for: american), [6, 0, 1, 2, 3, 4, 5], "Sunday first")
        XCTAssertEqual(BestTimesView.weekdayOrder(for: Locale(identifier: "ar_EG")), [5, 6, 0, 1, 2, 3, 4], "Saturday first")
        XCTAssertEqual(BestTimesView.weekdayName(0, locale: american), "Monday")
        XCTAssertEqual(BestTimesView.weekdayName(6, locale: american), "Sunday")
        XCTAssertEqual(BestTimesView.weekdayName(1, locale: german), "Dienstag")
        XCTAssertEqual(BestTimesView.weekdayName(1, short: true, locale: american), "Tue")

        XCTAssertEqual(BestTimesView.figure(42.4), "42")
        XCTAssertEqual(BestTimesView.figure(9.96), "10")
        XCTAssertEqual(BestTimesView.figure(1), "1")
        XCTAssertEqual(BestTimesView.figure(0.02), "<0.1")
        XCTAssertEqual(BestTimesView.figure(0), "0")
        XCTAssertEqual(
            BestTimesView.figure(4.25).filter(\.isNumber), "42", "one decimal, with the separator of the device's region"
        )

        let heatmap = HourlyHeatmap.make(
            days: ["2026-12-21": (0..<6).map { HourRow(hour: $0, visits: [0, 1, 20, 21, 99, 100][$0]) }], fetchedAt: Self.now
        )
        XCTAssertEqual(
            (0..<7).map { BestTimesView.shade(of: heatmap.value(weekday: 0, hour: $0), peak: heatmap.peakValue) }, [0, 1, 1, 2, 5, 5, 0]
        )
        XCTAssertEqual(BestTimesView.shade(of: 0, peak: 0), 0)
        XCTAssertEqual(BestTimesView.shade(of: 3, peak: 0), 0)
    }

    /// The sentences in the language of the test run; the German pass draws them in `testBestTimesDemoGerman`.
    @MainActor
    func testBestTimesPeakSentence() throws {
        try XCTSkipUnless(Bundle.main.preferredLocalizations.first == "en", "English pass only")
        let locale = Locale(identifier: "en_US")
        XCTAssertEqual(
            BestTimesView.peakSentence(HourlyHeatmap.Slot(weekday: 1, hour: 10, value: 42.4), locale: locale),
            "Busiest: Tuesday, 10 to 11, about 42 visits"
        )
        XCTAssertEqual(
            BestTimesView.peakSentence(HourlyHeatmap.Slot(weekday: 6, hour: 23, value: 1), locale: locale),
            "Busiest: Sunday, 23 to 24, about 1 visit"
        )
        let slot = HourlyHeatmap.Slot(weekday: 1, hour: 10, value: 42.4)
        XCTAssertEqual(BestTimesView.slotTitle(slot, locale: locale), "Tuesday, 10 to 11")
        XCTAssertEqual(BestTimesView.slotSentence(slot, locale: locale), "Tuesday, 10 to 11, about 42 visits")
    }
}
