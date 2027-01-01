import Foundation
import Testing
@testable import UjelangCore

/// M5.2: the interactive widget refresh button and the large widget's top 5 pages.
@Suite("Widget Refresh")
struct WidgetRefreshTests {
    private let fixedNow = Date(timeIntervalSince1970: 1_765_972_800) // 2025-12-17T12:00:00Z

    private static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private func transport() -> MockHTTPTransport {
        MockHTTPTransport { request in
            switch queryDictionary(from: request.url)["method"] {
            case "MultiSites.getAll":
                return (Data(#"[{"idsite":"3","label":"Network Shop","main_url":"https://shop.example.com","nb_visits":999,"previous_nb_visits":500,"nb_pageviews":1,"nb_actions":1}]"#.utf8), 200)
            case "VisitsSummary.get":
                return (Data(#"{"2025-12-16":{"nb_visits":500},"2025-12-17":{"nb_visits":999}}"#.utf8), 200)
            case "Actions.getPageUrls":
                let rows = (1 ... 7).map { #"{"label":"/p\#($0)","nb_hits":\#(100 - $0)}"# }.joined(separator: ",")
                return (Data("[\(rows)]".utf8), 200)
            default:
                return (Data("[]".utf8), 200)
            }
        }
    }

    private func makeLoader(_ transport: MockHTTPTransport) throws -> (TempContainer, WidgetDataLoader, SnapshotCache, ServerProfile) {
        let container = makeTempContainer()
        let registry = ProfileRegistry(containerURL: container.url)
        let cache = SnapshotCache(containerURL: container.url)
        let tokens = InMemoryTokenStore()
        let profile = makeProfile(name: "Refresh Server", baseURL: URL(string: "https://refresh.example.com")!)
        try tokens.save(token: "refresh-tok", for: profile.id)
        _ = try registry.upsert(profile, activate: true)
        let loader = WidgetDataLoader(
            profileRegistry: registry,
            snapshotCache: cache,
            tokenStore: tokens,
            apiClient: MatomoAPIClient(transport: transport),
            freshnessWindow: 300,
            calendar: Self.utcCalendar
        )
        return (container, loader, cache, profile)
    }

    @Test func refreshIgnoresAFreshCacheAndStoresTheNewNumbers() async throws {
        let transport = transport()
        let (container, loader, cache, profile) = try makeLoader(transport)
        defer { container.cleanup() }
        try cache.saveWidgetSite(
            WidgetSiteSnapshot(
                profileID: profile.id, siteID: 3, siteName: "Cached", visitsToday: 1, previousVisits: 1,
                sparkline: [], topPages: [], fetchedAt: fixedNow.addingTimeInterval(-30)
            )
        )

        let entry = await loader.refresh(
            .site(profileID: profile.id, siteID: 3, includeTopPages: false),
            now: fixedNow
        )
        #expect(await transport.recordedRequests().isEmpty == false)
        guard case let .site(data) = entry else {
            Issue.record("Expected a site entry")
            return
        }
        #expect(data.visitsToday == 999)
        #expect(cache.loadWidgetSite(profileID: profile.id, siteID: 3)?.visitsToday == 999)

        // The next timeline read is served from that cache without a request.
        let before = await transport.recordedRequests().count
        let next = await loader.loadSiteEntry(pinnedProfileID: profile.id, pinnedSiteID: 3, includeTopPages: false, now: fixedNow)
        #expect(next.visitsToday == 999)
        #expect(await transport.recordedRequests().count == before)
    }

    @Test func refreshOfTopSitesForcesTheNetwork() async throws {
        let transport = transport()
        let (container, loader, cache, profile) = try makeLoader(transport)
        defer { container.cleanup() }
        try cache.saveOverview(
            OverviewSnapshot(
                profileID: profile.id,
                period: .today,
                sites: [SiteOverviewItem(id: 3, label: "Old", mainURL: "", visits: 1, previousVisits: 1, pageviews: 1, actions: 1)],
                fetchedAt: fixedNow.addingTimeInterval(-10)
            )
        )
        let entry = await loader.refresh(.topSites(profileID: profile.id, period: .day), now: fixedNow)
        guard case let .topSites(data) = entry else {
            Issue.record("Expected a top sites entry")
            return
        }
        #expect(data.sites.first?.visits == 999)
        #expect(await transport.recordedRequests().contains { queryDictionary(from: $0.url)["method"] == "MultiSites.getAll" })
    }

    @Test func refreshInDemoModeNeverTouchesTheNetwork() async throws {
        let transport = transport()
        let (container, loader, _, _) = try makeLoader(transport)
        defer { container.cleanup() }
        let entry = await loader.refresh(
            .site(profileID: DemoDataProvider.demoProfileID, siteID: nil, includeTopPages: true),
            now: fixedNow
        )
        guard case let .site(data) = entry else {
            Issue.record("Expected a site entry")
            return
        }
        #expect(data.isDemo)
        #expect(await transport.recordedRequests().isEmpty)
    }

    @Test func siteEntriesCarryUpToFiveTopPagesForTheLargeWidget() async throws {
        let transport = transport()
        let (container, loader, _, profile) = try makeLoader(transport)
        defer { container.cleanup() }
        let entry = await loader.loadSiteEntry(pinnedProfileID: profile.id, pinnedSiteID: 3, includeTopPages: true, now: fixedNow)
        #expect(entry.topPages.map(\.label) == ["/p1", "/p2", "/p3", "/p4", "/p5"])
        #expect(WidgetDataLoader.demoSiteEntry(includeTopPages: true, now: fixedNow).topPages.count == 5)
    }

    @Test func refreshTargetRoundTripsThroughIntentParameters() {
        let profileID = UUID()
        let site = WidgetRefreshTarget.site(profileID: profileID, siteID: 4, includeTopPages: true)
        #expect(WidgetRefreshTarget(parameters: site.parameters) == site)
        let top = WidgetRefreshTarget.topSites(profileID: profileID, period: .month)
        #expect(WidgetRefreshTarget(parameters: top.parameters) == top)
        #expect(WidgetRefreshTarget(parameters: "garbage") == nil)
    }
}
