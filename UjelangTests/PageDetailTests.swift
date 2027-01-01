import Foundation
import SnapshotTesting
import SwiftUI
import UjelangCore
import XCTest
@testable import Ujelang

/// The page detail's model: which rows open it, and how its three requests succeed and fail.
final class PageDetailTests: XCTestCase {
    private static let page = "https://stats.example.com/blog/post"
    private static let site = MatomoSite(id: 3, name: "Blog", mainURL: "https://stats.example.com")

    private static let metricsAnswer = #"[{"label":"/blog/post","nb_hits":"120","nb_visits":"90","entry_nb_visits":"40","exit_nb_visits":"35","bounce_rate":"45%"}]"#
    private static let loadTimeAnswer = #"[{"label":"/blog/post","nb_hits":120,"url":"https://stats.example.com/blog/post","avg_page_load_time":1.25}]"#
    private static let trendAnswer = #"{"2026-12-20":[{"nb_hits":"7"}],"2026-12-21":[],"2026-12-22":[{"nb_hits":5}]}"#
    private static let transitionsAnswer = #"""
    {"pageMetrics":{"pageviews":120,"entries":40,"exits":35,"loops":2},
     "previousPages":[{"label":"stats.example.com/","referrals":"30"}],"followingPages":[{"label":"stats.example.com/kontakt","referrals":22}],
     "referrers":[{"label":"Direct Entry","shortName":"direct","visits":25}],"outlinks":[],"downloads":[],
     "previousSiteSearches":[],"followingSiteSearches":[]}
    """#

    /// What a mocked request asked for: its method, and the period that tells the figures from the trend.
    nonisolated private static func part(of request: URLRequest) -> String {
        let url = request.url?.absoluteString ?? ""
        if url.contains("Transitions.getTransitionsForAction") { return "transitions" }
        if url.contains("Actions.getPageUrls") { return "loadTime" }
        if url.contains("Actions.getPageUrl") { return url.contains("date=last30") ? "trend" : "metrics" }
        return url
    }

    @MainActor
    private func makeDetail(
        _ harness: NavigationHarness, range: DashboardRange = .preset(.today), segment: String? = nil
    ) throws -> PageDetailViewModel {
        let server = try harness.saveServer(sites: [Self.site])
        return PageDetailViewModel(
            appState: harness.appState, profileID: server.id, site: Self.site, range: range, segment: segment,
            row: RankedRow(id: Self.page, label: "/blog/post", value: 120)
        )
    }

    // MARK: - Rows

    @MainActor
    func testPageRowsOpenDetailOnlyWithAnAddress() throws {
        let harness = NavigationHarness()
        defer { harness.cleanup() }
        let server = try harness.saveServer(sites: [Self.site])
        let dashboard = SiteDashboardViewModel(
            appState: harness.appState, destination: SiteDestination(profileID: server.id, site: Self.site)
        )
        dashboard.range = .preset(.last7)
        let withAddress = RankedRow(id: Self.page, label: "/blog/post", value: 9)
        let twice = RankedRow(id: Self.page + "#1", label: "/blog/post", value: 4)
        let withoutAddress = RankedRow(id: "/blog/post", label: "/blog/post", value: 9)
        let others = try XCTUnwrap(
            RankedRow.withUniqueIDs(try JSONDecoder().decode([RankedRow].self, from: Data(#"[{"label":"Others","nb_hits":3,"issummaryrow":true}]"#.utf8))).first
        )

        // The three page lists, and nothing else: an outlink or a referrer is no page of the site.
        for descriptor in BreakdownCatalog.all {
            let report = dashboard.makeBreakdownViewModel(for: descriptor)
            let opens = ["pages.urls", "pages.entry", "pages.exit"].contains(descriptor.id)
            XCTAssertEqual(report.makePageDetail(for: withAddress) != nil, opens, descriptor.id)
            XCTAssertNil(report.makePageDetail(for: withoutAddress), descriptor.id)
            XCTAssertNil(report.makePageDetail(for: others), descriptor.id)
        }

        // The dashboard's pages card and its full list. The detail is about the site, range and segment on screen.
        let detail = try XCTUnwrap(dashboard.makePageDetail(for: twice))
        XCTAssertEqual(detail.url, Self.page, "without the suffix that tells two rows apart")
        XCTAssertEqual(detail.title, "stats.example.com/blog/post")
        XCTAssertEqual(detail.range, .preset(.last7))
        XCTAssertEqual(detail.site, Self.site)
        XCTAssertEqual(detail.profileID, server.id)
        XCTAssertNil(detail.segment)
        XCTAssertNil(dashboard.makePageDetail(for: withoutAddress))
        XCTAssertNil(dashboard.makePageDetail(for: others))
        let segmented = BreakdownViewModel(
            appState: harness.appState, profileID: server.id, site: Self.site, range: .preset(.today),
            descriptor: try XCTUnwrap(BreakdownCatalog.descriptor(id: "pages.entry")), segment: "browserCode==FF"
        )
        XCTAssertEqual(segmented.makePageDetail(for: withAddress)?.segment, "browserCode==FF")

        // Every page row of the demo has an address, so Demo Mode shows the screen, too.
        harness.appState.enterDemoMode()
        let demo = SiteDashboardViewModel(
            appState: harness.appState,
            destination: SiteDestination(profileID: DemoDataProvider.demoProfileID, site: DemoDataProvider.sites[0])
        )
        for id in ["pages.urls", "pages.entry", "pages.exit"] {
            let report = demo.makeBreakdownViewModel(for: try XCTUnwrap(BreakdownCatalog.descriptor(id: id)))
            let rows = DemoDataProvider.breakdownRows(descriptorID: id, siteID: 1, range: .preset(.today))
            XCTAssertFalse(rows.isEmpty, id)
            XCTAssertTrue(rows.allSatisfy { report.makePageDetail(for: $0) != nil }, id)
        }
    }

    // MARK: - Loading

    @MainActor
    func testPageDetailLoadsItsThreePartsAndCachesNothing() async throws {
        let requests = RequestRecorder()
        let harness = NavigationHarness(transport: ConcurrentMockTransport { request in
            requests.record(request.url?.absoluteString ?? "")
            switch Self.part(of: request) {
            case "loadTime": return (Data(Self.loadTimeAnswer.utf8), 200)
            case "metrics": return (Data(Self.metricsAnswer.utf8), 200)
            case "trend": return (Data(Self.trendAnswer.utf8), 200)
            default: return (Data(Self.transitionsAnswer.utf8), 200)
            }
        })
        defer { harness.cleanup() }
        let detail = try makeDetail(harness, range: .preset(.last7), segment: "browserCode==FF")
        func files() -> [String] {
            (FileManager.default.enumerator(atPath: harness.folder.path)?.allObjects as? [String] ?? []).sorted()
        }
        let before = files()
        XCTAssertEqual(detail.metricsStatus, .idle)

        await detail.load()
        XCTAssertEqual(detail.metricsStatus, .loaded)
        XCTAssertEqual(detail.trendStatus, .loaded)
        XCTAssertEqual(detail.transitionsStatus, .loaded)
        XCTAssertEqual(detail.metrics?.pageviews, 120)
        XCTAssertEqual(detail.metrics?.entries, 40)
        XCTAssertEqual(detail.metrics?.avgLoadTimeSeconds, 1.25)
        XCTAssertEqual(detail.trend.map(\.visits), [7, 0, 5])
        XCTAssertEqual(detail.transitions?.referrers.map(\.label), ["direct"])
        XCTAssertFalse(detail.isOffline)
        XCTAssertNil(detail.commonFailure)
        XCTAssertEqual(files(), before, "a page's detail is never cached")

        XCTAssertEqual(requests.urls.count, 4)
        XCTAssertEqual(requests.urls.last?.contains("Actions.getPageUrls"), true, "the load time last")
        XCTAssertEqual(requests.urls.first.map { $0.contains("Actions.getPageUrl") && !$0.contains("date=last30") }, true, "the figures first")
        for url in requests.urls {
            XCTAssertTrue(url.contains("idSite=3"), url)
            XCTAssertTrue(url.contains("segment=browserCode%3D%3DFF"), url)
            XCTAssertTrue(url.contains("=https://stats.example.com/blog/post") || url.contains("Actions.getPageUrls"), url)
        }
        // The figures, the load time and the transitions are those of the range on screen; the trend is always the last 30 days.
        XCTAssertEqual(requests.urls.filter { $0.contains("period=range") && $0.contains("date=last7") }.count, 3)
        XCTAssertEqual(requests.urls.filter { $0.contains("period=day") && $0.contains("date=last30") }.count, 1)
    }

    @MainActor
    func testPageDetailKeepsFiguresWhenTransitionsUnavailable() async throws {
        let unavailable: [(body: String, status: Int)] = [
            (#"{"result":"error","message":"The plugin Transitions is not enabled."}"#, 200),
            (#"{"result":"error","message":"Transitions is not available for this period: the raw data was deleted."}"#, 200),
            ("Forbidden", 403),
            ("[]", 200),
            (#"{"pageMetrics":{"pageviews":0,"loops":0},"previousPages":[],"followingPages":[],"referrers":[]}"#, 200),
        ]
        for answer in unavailable {
            let harness = NavigationHarness(transport: ConcurrentMockTransport { request in
                switch Self.part(of: request) {
                case "metrics": return (Data(Self.metricsAnswer.utf8), 200)
                case "trend": return (Data(Self.trendAnswer.utf8), 200)
                default: return (Data(answer.body.utf8), answer.status)
                }
            })
            defer { harness.cleanup() }
            let detail = try makeDetail(harness)
            await detail.load()
            XCTAssertEqual(detail.transitionsStatus, .unavailable, answer.body)
            XCTAssertNil(detail.transitions, answer.body)
            XCTAssertEqual(detail.metricsStatus, .loaded, answer.body)
            XCTAssertEqual(detail.metrics?.pageviews, 120, answer.body)
            XCTAssertEqual(detail.trendStatus, .loaded, answer.body)
            XCTAssertEqual(detail.trend.count, 3, answer.body)
            XCTAssertFalse(detail.isOffline, answer.body)
            XCTAssertNil(detail.commonFailure, answer.body)
            XCTAssertFalse(harness.appState.snapshotCache.hasTokenRefusal(for: detail.profileID), "no refused token")
        }

        // The other way round: a server error for the figures leaves the trend and the transitions, with its message.
        let harness = NavigationHarness(transport: ConcurrentMockTransport { request in
            switch Self.part(of: request) {
            case "metrics": return (Data("Internal Server Error".utf8), 500)
            case "trend": return (Data("[]".utf8), 200)
            default: return (Data(Self.transitionsAnswer.utf8), 200)
            }
        })
        defer { harness.cleanup() }
        let detail = try makeDetail(harness)
        await detail.load()
        guard case .failed = detail.metricsStatus else {
            return XCTFail("expected a failure, got \(detail.metricsStatus)")
        }
        XCTAssertNil(detail.metrics)
        XCTAssertEqual(detail.trendStatus, .loaded)
        XCTAssertTrue(detail.trend.isEmpty)
        XCTAssertEqual(detail.transitionsStatus, .loaded)
        XCTAssertEqual(detail.transitions?.exits, 35)
        XCTAssertNil(detail.commonFailure)
    }

    @MainActor
    func testPageDetailStopsAfterRefusedToken() async throws {
        let refusals: [(body: String, status: Int)] = [
            (#"{"result":"error","message":"Unable to authenticate with the provided token. It is either invalid, expired or is required to be sent as a POST parameter."}"#, 401),
            ("", 401),
            (#"{"result":"error","message":"Too many failed logins. Try again in 60 minutes."}"#, 200),
        ]
        for refusal in refusals {
            let requests = RequestRecorder()
            let refuses = GoalsMode()
            refuses.value = 1
            let harness = NavigationHarness(transport: ConcurrentMockTransport { request in
                requests.record(Self.part(of: request))
                if refuses.value == 1 {
                    return (Data(refusal.body.utf8), refusal.status)
                }
                switch Self.part(of: request) {
                case "metrics": return (Data(Self.metricsAnswer.utf8), 200)
                case "trend": return (Data(Self.trendAnswer.utf8), 200)
                default: return (Data(Self.transitionsAnswer.utf8), 200)
                }
            })
            defer { harness.cleanup() }
            let detail = try makeDetail(harness)
            let cache = harness.appState.snapshotCache
            XCTAssertFalse(cache.hasTokenRefusal(for: detail.profileID), "the token has worked so far")

            // One failing request, no further ones.
            await detail.load()
            XCTAssertEqual(requests.urls, ["metrics"], refusal.body)
            XCTAssertNotNil(detail.commonFailure, "all three say the same, once")
            XCTAssertFalse(detail.isOffline)
            XCTAssertFalse(detail.isLoading)
            XCTAssertFalse(detail.hasContent)
            XCTAssertTrue(cache.hasTokenRefusal(for: detail.profileID), "remembered for the widgets and the checks")

            // "Retry" asks once again, not three times.
            await detail.load()
            XCTAssertEqual(requests.urls, ["metrics", "metrics"], refusal.body)

            // The token works again: the one request shows it, and the other two follow.
            refuses.value = 0
            requests.reset()
            await detail.load()
            XCTAssertEqual(requests.urls.first, "metrics")
            XCTAssertEqual(requests.urls.sorted(), ["loadTime", "metrics", "transitions", "trend"])
            XCTAssertEqual(detail.metricsStatus, .loaded)
            XCTAssertEqual(detail.trendStatus, .loaded)
            XCTAssertEqual(detail.transitionsStatus, .loaded)
            XCTAssertNil(detail.commonFailure)
            XCTAssertFalse(cache.hasTokenRefusal(for: detail.profileID))

            // Refused while the page is on screen: again one request, and what is there stays.
            refuses.value = 1
            requests.reset()
            await detail.load()
            XCTAssertEqual(requests.urls, ["metrics"], refusal.body)
            XCTAssertNotNil(detail.commonFailure)
            XCTAssertEqual(detail.metrics?.pageviews, 120)
            XCTAssertEqual(detail.trend.count, 3)
            XCTAssertNotNil(detail.transitions)
        }
    }

    /// The trend can't be asked for any more, and the transitions' own answer comes after that: it stays theirs.
    @MainActor
    func testPageDetailKeepsALateAnswerAfterAStop() async throws {
        let harness = NavigationHarness(transport: ConcurrentMockTransport { request in
            switch Self.part(of: request) {
            case "metrics":
                return (Data(Self.metricsAnswer.utf8), 200)
            case "trend":
                throw URLError(.notConnectedToInternet)
            default:
                // Not ended by the stop: the server has answered already.
                try? await Task.sleep(for: .milliseconds(60))
                return (Data(#"{"result":"error","message":"The plugin Transitions is not enabled."}"#.utf8), 200)
            }
        })
        defer { harness.cleanup() }
        let detail = try makeDetail(harness)
        await detail.load()
        XCTAssertEqual(detail.metricsStatus, .loaded)
        guard case .failed = detail.trendStatus else {
            return XCTFail("expected a failure, got \(detail.trendStatus)")
        }
        XCTAssertEqual(detail.transitionsStatus, .unavailable)
        XCTAssertNil(detail.commonFailure)
        XCTAssertFalse(detail.isOffline)
    }

    /// The sheet's own load, pull to refresh and "Retry" can meet: the newest one decides, the older asks no more.
    @MainActor
    func testPageDetailLoadsOverlapWithoutMixing() async throws {
        let requests = RequestRecorder()
        let harness = NavigationHarness(transport: ConcurrentMockTransport { request in
            requests.record(Self.part(of: request))
            try await Task.sleep(for: .milliseconds(20))
            switch Self.part(of: request) {
            case "metrics": return (Data(Self.metricsAnswer.utf8), 200)
            case "trend": return (Data(Self.trendAnswer.utf8), 200)
            default: return (Data(Self.transitionsAnswer.utf8), 200)
            }
        })
        defer { harness.cleanup() }
        let detail = try makeDetail(harness)
        async let first: Void = detail.load()
        async let second: Void = detail.load()
        _ = await (first, second)
        XCTAssertEqual(detail.metricsStatus, .loaded)
        XCTAssertEqual(detail.trendStatus, .loaded)
        XCTAssertEqual(detail.transitionsStatus, .loaded)
        XCTAssertFalse(detail.isLoading)
        XCTAssertEqual(requests.urls.sorted(), ["loadTime", "metrics", "metrics", "transitions", "trend"], "the older load stops after its figures")
    }

    @MainActor
    func testPageDetailSaysOfflineWhenTheServerCannotBeReached() async throws {
        let online = GoalsMode()
        let requests = RequestRecorder()
        let harness = NavigationHarness(transport: ConcurrentMockTransport { request in
            requests.record(Self.part(of: request))
            guard online.value == 1 else { throw URLError(.notConnectedToInternet) }
            switch Self.part(of: request) {
            case "metrics": return (Data(Self.metricsAnswer.utf8), 200)
            case "trend": return (Data(Self.trendAnswer.utf8), 200)
            default: return (Data(Self.transitionsAnswer.utf8), 200)
            }
        })
        defer { harness.cleanup() }
        let detail = try makeDetail(harness)
        await detail.load()
        XCTAssertTrue(detail.isOffline)
        XCTAssertEqual(requests.urls, ["metrics"], "nothing more is sent to a server that can't be reached")
        XCTAssertNotNil(detail.commonFailure)
        XCTAssertNil(detail.metrics)
        XCTAssertFalse(detail.isLoading)
        XCTAssertFalse(harness.appState.snapshotCache.hasTokenRefusal(for: detail.profileID))

        // "Retry".
        online.value = 1
        await detail.load()
        XCTAssertFalse(detail.isOffline)
        XCTAssertEqual(detail.metrics?.pageviews, 120)
        XCTAssertEqual(detail.transitionsStatus, .loaded)

        // Offline again: what is on screen stays, with the reason.
        online.value = 0
        await detail.load()
        XCTAssertFalse(detail.isOffline, "there is something to show")
        XCTAssertNotNil(detail.commonFailure)
        XCTAssertEqual(detail.metrics?.pageviews, 120)
        XCTAssertEqual(detail.trend.count, 3)
        XCTAssertTrue(detail.hasContent)

        // The screen says why once, above the figures, the trend and the transitions it still has.
        let screen = NavigationStack { PageDetailView(viewModel: detail) }
            .environment(harness.appState)
            .environment(\.locale, Locale(identifier: "en_US"))
            .environment(\.timeZone, TimeZone(secondsFromGMT: 0)!)
        assertSnapshot(
            of: screen,
            as: SnapshotTests.screenStrategy(traits: SnapshotTests.lightTraits, layout: .fixed(width: 390, height: 1500)),
            named: "kept"
        )

        // Nothing on screen and no network: the one "Offline" message.
        let empty = try makeDetail(harness)
        await empty.load()
        XCTAssertTrue(empty.isOffline)
        let offline = NavigationStack { PageDetailView(viewModel: empty) }
            .environment(harness.appState)
            .environment(\.locale, Locale(identifier: "en_US"))
        assertSnapshot(of: offline, as: SnapshotTests.screenStrategy(traits: SnapshotTests.lightTraits), named: "offline")
    }

    @MainActor
    func testPageDetailInDemoModeNeedsNoNetwork() async throws {
        let harness = NavigationHarness(transport: ConcurrentMockTransport { _ in
            XCTFail("Demo Mode must not hit the network")
            throw URLError(.notConnectedToInternet)
        })
        defer { harness.cleanup() }
        harness.appState.enterDemoMode()
        let now = Date(timeIntervalSince1970: 1_797_854_400)
        let dashboard = SiteDashboardViewModel(
            appState: harness.appState,
            destination: SiteDestination(profileID: DemoDataProvider.demoProfileID, site: DemoDataProvider.sites[0]),
            nowProvider: { now }
        )
        let row = try XCTUnwrap(DemoDataProvider.breakdownRows(descriptorID: "pages.urls", siteID: 1, range: dashboard.range, now: now).first)
        let detail = try XCTUnwrap(dashboard.makePageDetail(for: row))
        await detail.load()
        XCTAssertEqual(detail.metrics?.pageviews, row.value)
        XCTAssertEqual(detail.trend.count, 30)
        XCTAssertEqual(detail.transitionsStatus, .loaded)
        XCTAssertFalse(try XCTUnwrap(detail.transitions).previousPages.isEmpty)
    }
}
