import Foundation
import Testing
@testable import UjelangCore

@Suite("Widget Data Loader")
struct WidgetDataLoaderTests {
    private let fixedNow = Date(timeIntervalSince1970: 1_765_972_800) // 2025-12-17T12:00:00Z

    @Test func testEntityFirstLivePinnedWidgetIgnoresGlobalDemoMode() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let registry = ProfileRegistry(containerURL: dir)
        let cache = SnapshotCache(containerURL: dir)
        let tokens = InMemoryTokenStore()

        let liveProfile = ServerProfile(
            id: UUID(),
            name: "Production Matomo",
            baseURL: URL(string: "https://stats.example.com")!,
            authStyle: .postBody,
            allowInsecureHTTP: false,
            createdAt: fixedNow
        )
        try tokens.save(token: "live-widget-token", for: liveProfile.id)
        _ = try registry.upsert(liveProfile, activate: true)
        _ = try registry.setDemoMode(true)

        let transport = MockHTTPTransport { request in
            let query = queryDictionary(from: request.url)
            switch query["method"] {
            case "MultiSites.getAll":
                let json = """
                [
                  {"idsite":"7","label":"Live Analytics","main_url":"https://live.example.com","nb_visits":312,"previous_nb_visits":250,"nb_pageviews":890,"nb_actions":950},
                  {"idsite":"8","label":"Docs","main_url":"https://docs.example.com","nb_visits":120,"previous_nb_visits":100,"nb_pageviews":310,"nb_actions":340}
                ]
                """
                return (Data(json.utf8), 200)
            case "VisitsSummary.get":
                let json = #"{"2025-12-16":{"nb_visits":250},"2025-12-17":{"nb_visits":312}}"#
                return (Data(json.utf8), 200)
            case "Actions.getPageUrls":
                let json = #"[{"label":"/","nb_hits":180},{"label":"/pricing","nb_hits":95},{"label":"/docs","nb_hits":64},{"label":"/about","nb_hits":20}]"#
                return (Data(json.utf8), 200)
            case "VisitTime.getVisitInformationPerServerTime":
                // Yesterday's hours, for the change up to this time of day: none after it.
                return (Data(#"{"7":[],"8":[],"3":[],"1":[],"2":[]}"#.utf8), 200)
            default:
                Issue.record("Unexpected Matomo API method: \(query["method"] ?? "nil")")
                return (Data("[]".utf8), 404)
            }
        }

        let loader = WidgetDataLoader(
            profileRegistry: registry,
            snapshotCache: cache,
            tokenStore: tokens,
            apiClient: MatomoAPIClient(transport: transport)
        )

        let siteEntry = await loader.loadSiteEntry(
            pinnedProfileID: liveProfile.id,
            pinnedSiteID: 7,
            includeTopPages: true,
            now: fixedNow
        )

        #expect(siteEntry.isDemo == false)
        #expect(siteEntry.isStale == false)
        #expect(siteEntry.profileID == liveProfile.id)
        #expect(siteEntry.siteID == 7)
        #expect(siteEntry.siteName == "Live Analytics")
        #expect(siteEntry.visitsToday == 312)
        #expect(siteEntry.delta == MetricFormatter.trend(current: 312, previous: 250))
        #expect(siteEntry.sparkline.map(\.visits) == [250, 312])
        #expect(siteEntry.topPages.map(\.label) == ["/", "/pricing", "/docs", "/about"]) // M5.2: up to 5 pages for the large widget
        #expect(siteEntry.fetchedAt == fixedNow)
        #expect(siteEntry.deepLinkURL == DeepLinkRoute.site(profileID: liveProfile.id, siteID: 7).url)

        // SnapshotCache should also be updated for offline resilience.
        #expect(cache.loadOverview(profileID: liveProfile.id, period: .today)?.sites.count == 2)
        #expect(cache.loadWidgetSite(profileID: liveProfile.id, siteID: 7)?.sparkline.count == 2)
        #expect(cache.loadDashboard(profileID: liveProfile.id, siteID: 7, preset: .today) == nil)

        let topSitesEntry = await loader.loadTopSitesEntry(
            pinnedProfileID: liveProfile.id,
            now: fixedNow
        )
        #expect(topSitesEntry.isDemo == false)
        #expect(topSitesEntry.isStale == false)
        #expect(topSitesEntry.profileID == liveProfile.id)
        #expect(topSitesEntry.profileName == "Production Matomo")
        #expect(topSitesEntry.sites.map(\.id) == [7, 8])
        #expect(topSitesEntry.deepLinkURL == DeepLinkRoute.overview(profileID: liveProfile.id).url)
    }

    @Test func testEntityFirstDemoPinnedWidgetStaysDemoWhenLiveProfileExists() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let registry = ProfileRegistry(containerURL: dir)
        let cache = SnapshotCache(containerURL: dir)
        let tokens = InMemoryTokenStore()

        let liveProfile = ServerProfile(
            id: UUID(),
            name: "Live Server",
            baseURL: URL(string: "https://live.example.com")!,
            authStyle: .postBody,
            allowInsecureHTTP: false,
            createdAt: fixedNow
        )
        try tokens.save(token: "tok", for: liveProfile.id)
        _ = try registry.upsert(liveProfile, activate: true)

        let transport = MockHTTPTransport { _ in
            Issue.record("Demo-pinned widget must make zero network calls")
            throw URLError(.cannotConnectToHost)
        }

        let loader = WidgetDataLoader(
            profileRegistry: registry,
            snapshotCache: cache,
            tokenStore: tokens,
            apiClient: MatomoAPIClient(transport: transport)
        )

        let siteEntry = await loader.loadSiteEntry(
            pinnedProfileID: DemoDataProvider.demoProfileID,
            pinnedSiteID: 2,
            includeTopPages: true,
            now: fixedNow
        )

        #expect(siteEntry.isDemo == true)
        #expect(siteEntry.isStale == false)
        #expect(siteEntry.profileID == DemoDataProvider.demoProfileID)
        #expect(siteEntry.siteID == 2)
        #expect(siteEntry.siteName == "Kestrel Docs")
        #expect(siteEntry.visitsToday == 640)
        #expect(siteEntry.topPages.count == WidgetDataLoader.topPagesLimit) // M5.2: 5 pages
        #expect(siteEntry.deepLinkURL == DeepLinkRoute.site(profileID: DemoDataProvider.demoProfileID, siteID: 2).url)

        let topSitesEntry = await loader.loadTopSitesEntry(
            pinnedProfileID: DemoDataProvider.demoProfileID,
            now: fixedNow
        )
        #expect(topSitesEntry.isDemo == true)
        #expect(topSitesEntry.isStale == false)
        #expect(topSitesEntry.profileID == DemoDataProvider.demoProfileID)
        #expect(topSitesEntry.sites.count == 3)
        #expect(topSitesEntry.deepLinkURL == DeepLinkRoute.overview(profileID: DemoDataProvider.demoProfileID).url)
        #expect(await transport.recordedRequests().isEmpty)
    }

    @Test func testUnconfiguredWidgetFollowsGlobalStateAndDefaultsToDemoWhenEmpty() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let registry = ProfileRegistry(containerURL: dir)
        let cache = SnapshotCache(containerURL: dir)
        let tokens = InMemoryTokenStore()

        let transport = MockHTTPTransport { request in
            let query = queryDictionary(from: request.url)
            switch query["method"] {
            case "MultiSites.getAll":
                let json = #"[{"idsite":"5","label":"First Cached","main_url":"https://first.example.com","nb_visits":88,"previous_nb_visits":80,"nb_pageviews":200,"nb_actions":220}]"#
                return (Data(json.utf8), 200)
            case "VisitsSummary.get":
                return (Data(#"{"2025-12-17":{"nb_visits":88}}"#.utf8), 200)
            default:
                return (Data("[]".utf8), 200)
            }
        }

        let loader = WidgetDataLoader(
            profileRegistry: registry,
            snapshotCache: cache,
            tokenStore: tokens,
            apiClient: MatomoAPIClient(transport: transport)
        )

        // 1. Empty registry defaults to Demo Mode with zero network calls.
        let emptyEntry = await loader.loadSiteEntry(
            pinnedProfileID: nil,
            pinnedSiteID: nil,
            includeTopPages: false,
            now: fixedNow
        )
        #expect(emptyEntry.isDemo == true)
        #expect(emptyEntry.profileID == DemoDataProvider.demoProfileID)
        #expect(emptyEntry.siteID == 1)
        #expect(emptyEntry.siteName == "Alpenblog")
        #expect(await transport.recordedRequests().isEmpty)

        let emptyTop = await loader.loadTopSitesEntry(pinnedProfileID: nil, now: fixedNow)
        #expect(emptyTop.isDemo == true)
        #expect(emptyTop.profileID == DemoDataProvider.demoProfileID)

        // 2. Active live profile with cached site resolves live profile + first site.
        let liveProfile = ServerProfile(
            id: UUID(),
            name: "Active Live",
            baseURL: URL(string: "https://active.example.com")!,
            authStyle: .postBody,
            allowInsecureHTTP: false,
            createdAt: fixedNow
        )
        try tokens.save(token: "active-tok", for: liveProfile.id)
        try cache.saveSites([MatomoSite(id: 5, name: "First Cached", mainURL: "https://first.example.com")], for: liveProfile.id)
        _ = try registry.upsert(liveProfile, activate: true)

        let liveEntry = await loader.loadSiteEntry(
            pinnedProfileID: nil,
            pinnedSiteID: nil,
            includeTopPages: false,
            now: fixedNow
        )
        #expect(liveEntry.isDemo == false)
        #expect(liveEntry.profileID == liveProfile.id)
        #expect(liveEntry.siteID == 5)
        #expect(liveEntry.visitsToday == 88)

        let liveTop = await loader.loadTopSitesEntry(pinnedProfileID: nil, now: fixedNow)
        #expect(liveTop.isDemo == false)
        #expect(liveTop.profileID == liveProfile.id)

        // 3. Global Demo Mode enabled while live profile exists -> unconfigured widget follows Demo Mode.
        let requestCountBeforeDemo = await transport.recordedRequests().count
        _ = try registry.setDemoMode(true)
        let demoGlobalEntry = await loader.loadSiteEntry(
            pinnedProfileID: nil,
            pinnedSiteID: nil,
            includeTopPages: false,
            now: fixedNow
        )
        #expect(demoGlobalEntry.isDemo == true)
        #expect(demoGlobalEntry.profileID == DemoDataProvider.demoProfileID)
        #expect(await transport.recordedRequests().count == requestCountBeforeDemo)
    }

    @Test func testWidgetLoaderFallsBackWhenPinnedProfileWasDeleted() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let registry = ProfileRegistry(containerURL: dir)
        let cache = SnapshotCache(containerURL: dir)
        let tokens = InMemoryTokenStore()

        let remainingProfile = ServerProfile(
            id: UUID(),
            name: "Remaining Server",
            baseURL: URL(string: "https://remaining.example.com")!,
            authStyle: .header,
            allowInsecureHTTP: false,
            createdAt: fixedNow
        )
        try tokens.save(token: "rem-tok", for: remainingProfile.id)
        try cache.saveSites([MatomoSite(id: 12, name: "Fallback Site", mainURL: "https://fb.example.com")], for: remainingProfile.id)
        _ = try registry.upsert(remainingProfile, activate: true)

        let transport = MockHTTPTransport { request in
            let query = queryDictionary(from: request.url)
            switch query["method"] {
            case "MultiSites.getAll":
                let json = #"[{"idsite":"12","label":"Fallback Site","main_url":"https://fb.example.com","nb_visits":45,"previous_nb_visits":45,"nb_pageviews":90,"nb_actions":100}]"#
                return (Data(json.utf8), 200)
            case "VisitsSummary.get":
                return (Data(#"{"2025-12-17":{"nb_visits":45}}"#.utf8), 200)
            default:
                return (Data("[]".utf8), 200)
            }
        }

        let loader = WidgetDataLoader(
            profileRegistry: registry,
            snapshotCache: cache,
            tokenStore: tokens,
            apiClient: MatomoAPIClient(transport: transport)
        )

        let deletedProfileID = UUID()

        // Falls back to remaining active live profile and picks its valid site (not deleted site 999).
        let fallbackLive = await loader.loadSiteEntry(
            pinnedProfileID: deletedProfileID,
            pinnedSiteID: 999,
            includeTopPages: false,
            now: fixedNow
        )
        #expect(fallbackLive.isDemo == false)
        #expect(fallbackLive.profileID == remainingProfile.id)
        #expect(fallbackLive.siteID == 12)
        #expect(fallbackLive.siteName == "Fallback Site")
        #expect(fallbackLive.visitsToday == 45)

        let fallbackTopLive = await loader.loadTopSitesEntry(
            pinnedProfileID: deletedProfileID,
            now: fixedNow
        )
        #expect(fallbackTopLive.isDemo == false)
        #expect(fallbackTopLive.profileID == remainingProfile.id)

        // Delete remaining profile too -> falls back cleanly to Demo Mode.
        _ = try registry.deleteProfile(id: remainingProfile.id, tokenStore: tokens, snapshotCache: cache)

        let fallbackDemo = await loader.loadSiteEntry(
            pinnedProfileID: deletedProfileID,
            pinnedSiteID: 999,
            includeTopPages: true,
            now: fixedNow
        )
        #expect(fallbackDemo.isDemo == true)
        #expect(fallbackDemo.profileID == DemoDataProvider.demoProfileID)
        #expect(fallbackDemo.siteID == 1)
        #expect(fallbackDemo.siteName == "Alpenblog")
        #expect(!fallbackDemo.sparkline.isEmpty)
        #expect(fallbackDemo.topPages.count == WidgetDataLoader.topPagesLimit) // M5.2: 5 pages

        let fallbackTopDemo = await loader.loadTopSitesEntry(
            pinnedProfileID: deletedProfileID,
            now: fixedNow
        )
        #expect(fallbackTopDemo.isDemo == true)
        #expect(fallbackTopDemo.sites.count == 3)
    }

    @Test func testLiveFetchFailureServesCachedSnapshotAsStale() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let registry = ProfileRegistry(containerURL: dir)
        let cache = SnapshotCache(containerURL: dir)
        let tokens = InMemoryTokenStore()

        let liveProfile = ServerProfile(
            id: UUID(),
            name: "Offline Server",
            baseURL: URL(string: "https://offline.example.com")!,
            authStyle: .postBody,
            allowInsecureHTTP: false,
            createdAt: fixedNow
        )
        try tokens.save(token: "offline-tok", for: liveProfile.id)
        _ = try registry.upsert(liveProfile, activate: true)

        let earlier = fixedNow.addingTimeInterval(-3600)
        try cache.saveOverview(
            OverviewSnapshot(
                profileID: liveProfile.id,
                period: .today,
                sites: [
                    SiteOverviewItem(
                        id: 4,
                        label: "Cached Shop",
                        mainURL: "https://shop.example.com",
                        visits: 510,
                        previousVisits: 450,
                        pageviews: 1_200,
                        actions: 1_350
                    ),
                ],
                fetchedAt: earlier
            )
        )
        try cache.saveDashboard(
            SiteDashboardSnapshot(
                profileID: liveProfile.id,
                siteID: 4,
                preset: .today,
                summary: VisitsSummary(visits: 510, actions: 1_350, pageviews: 1_200),
                actionsSummary: ActionsSummary(pageviews: 1_200, uniquePageviews: 980),
                sparkline: [
                    SparklinePoint(dateKey: "2025-12-15", visits: 400),
                    SparklinePoint(dateKey: "2025-12-16", visits: 450),
                    SparklinePoint(dateKey: "2025-12-17", visits: 510),
                ],
                topPages: [
                    RankedRow(id: "/", label: "/", value: 300),
                    RankedRow(id: "/cart", label: "/cart", value: 150),
                    RankedRow(id: "/checkout", label: "/checkout", value: 90),
                    RankedRow(id: "/faq", label: "/faq", value: 40),
                ],
                topReferrers: [RankedRow(id: "Google", label: "Google", value: 210)],
                topCountries: [RankedRow(id: "ch:Switzerland", label: "Switzerland", value: 390, code: "ch")],
                fetchedAt: earlier
            )
        )

        let failingTransport = MockHTTPTransport { _ in
            throw URLError(.notConnectedToInternet)
        }

        let loader = WidgetDataLoader(
            profileRegistry: registry,
            snapshotCache: cache,
            tokenStore: tokens,
            apiClient: MatomoAPIClient(transport: failingTransport)
        )

        let staleSite = await loader.loadSiteEntry(
            pinnedProfileID: liveProfile.id,
            pinnedSiteID: 4,
            includeTopPages: true,
            now: fixedNow
        )
        #expect(staleSite.isDemo == false)
        #expect(staleSite.isStale == true)
        #expect(staleSite.profileID == liveProfile.id)
        #expect(staleSite.siteID == 4)
        #expect(staleSite.siteName == "Cached Shop")
        #expect(staleSite.visitsToday == 510)
        #expect(staleSite.delta == MetricFormatter.trend(current: 510, previous: 450))
        #expect(staleSite.sparkline.count == 3)
        #expect(staleSite.topPages.map(\.label) == ["/", "/cart", "/checkout", "/faq"]) // M5.2: up to 5 pages
        #expect(staleSite.fetchedAt == earlier)

        let staleTop = await loader.loadTopSitesEntry(
            pinnedProfileID: liveProfile.id,
            now: fixedNow
        )
        #expect(staleTop.isDemo == false)
        #expect(staleTop.isStale == true)
        #expect(staleTop.sites.first?.label == "Cached Shop")
        #expect(staleTop.sites.first?.visits == 510)
        #expect(staleTop.fetchedAt == earlier)

        // When zero cache exists for another profile and fetch fails, falls back to Demo data cleanly.
        let uncachedProfile = ServerProfile(
            id: UUID(),
            name: "Uncached Server",
            baseURL: URL(string: "https://uncached.example.com")!,
            authStyle: .postBody,
            allowInsecureHTTP: false,
            createdAt: fixedNow
        )
        try tokens.save(token: "uncached-tok", for: uncachedProfile.id)
        _ = try registry.upsert(uncachedProfile, activate: false)

        let demoFallback = await loader.loadSiteEntry(
            pinnedProfileID: uncachedProfile.id,
            pinnedSiteID: 1,
            includeTopPages: true,
            now: fixedNow
        )
        // A live profile with nothing cached never falls back to Demo data.
        #expect(demoFallback.isDemo == false)
        #expect(demoFallback.status == .needsData(.unreachable))
        #expect(demoFallback.profileID == uncachedProfile.id)
        #expect(demoFallback.visitsToday == 0)
        #expect(demoFallback.deepLinkURL == DeepLinkRoute.overview(profileID: uncachedProfile.id).url)
    }

    @Test func testWidgetRefreshLeavesDashboardCacheUntouchedAndHandlesMissingToken() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let registry = ProfileRegistry(containerURL: dir)
        let cache = SnapshotCache(containerURL: dir)
        let tokens = InMemoryTokenStore()

        let liveProfile = ServerProfile(
            id: UUID(),
            name: "Merge Server",
            baseURL: URL(string: "https://merge.example.com")!,
            authStyle: .postBody,
            allowInsecureHTTP: false,
            createdAt: fixedNow
        )
        _ = try registry.upsert(liveProfile, activate: true)

        let earlier = fixedNow.addingTimeInterval(-1800)
        try cache.saveOverview(
            OverviewSnapshot(
                profileID: liveProfile.id,
                period: .today,
                sites: [
                    SiteOverviewItem(
                        id: 3,
                        label: "Alpen Shop",
                        mainURL: "https://alpen.example.com",
                        visits: 200,
                        previousVisits: 180,
                        pageviews: 500,
                        actions: 560
                    ),
                ],
                fetchedAt: earlier
            )
        )
        try cache.saveDashboard(
            SiteDashboardSnapshot(
                profileID: liveProfile.id,
                siteID: 3,
                preset: .today,
                summary: VisitsSummary(
                    visits: 200,
                    uniqueVisitors: 165,
                    actions: 560,
                    pageviews: 500,
                    actionsPerVisit: 2.8,
                    avgTimeOnSiteSeconds: 190,
                    bounceRate: FlexiblePercent(42.5)
                ),
                actionsSummary: ActionsSummary(pageviews: 500, uniquePageviews: 410),
                sparkline: [SparklinePoint(dateKey: "2025-12-16", visits: 180)],
                topPages: [
                    RankedRow(id: "/", label: "/", value: 150),
                    RankedRow(id: "/a", label: "/a", value: 100),
                    RankedRow(id: "/b", label: "/b", value: 80),
                    RankedRow(id: "/c", label: "/c", value: 50),
                ],
                topReferrers: [RankedRow(id: "DuckDuckGo", label: "DuckDuckGo", value: 60)],
                topCountries: [RankedRow(id: "ch:Switzerland", label: "Switzerland", value: 140, code: "ch")],
                fetchedAt: earlier
            )
        )

        let transport = MockHTTPTransport { request in
            let query = queryDictionary(from: request.url)
            switch query["method"] {
            case "MultiSites.getAll":
                let json = #"[{"idsite":"3","label":"Alpen Shop","main_url":"https://alpen.example.com","nb_visits":245,"previous_nb_visits":180,"nb_pageviews":610,"nb_actions":670}]"#
                return (Data(json.utf8), 200)
            case "VisitsSummary.get":
                let json = #"{"2025-12-16":{"nb_visits":180},"2025-12-17":{"nb_visits":245}}"#
                return (Data(json.utf8), 200)
            case "Actions.getPageUrls":
                let json = #"[{"label":"/","nb_hits":190},{"label":"/new","nb_hits":120},{"label":"/a","nb_hits":105}]"#
                return (Data(json.utf8), 200)
            case "VisitTime.getVisitInformationPerServerTime":
                // Yesterday's hours: no visit after this time of day.
                return (Data(#"{"3":[]}"#.utf8), 200)
            default:
                return (Data("[]".utf8), 200)
            }
        }

        let loader = WidgetDataLoader(
            profileRegistry: registry,
            snapshotCache: cache,
            tokenStore: tokens,
            apiClient: MatomoAPIClient(transport: transport)
        )

        // Missing token serves cached snapshot as stale with zero network requests.
        let missingTokenEntry = await loader.loadSiteEntry(
            pinnedProfileID: liveProfile.id,
            pinnedSiteID: 3,
            includeTopPages: false,
            now: fixedNow
        )
        #expect(missingTokenEntry.isDemo == false)
        #expect(missingTokenEntry.isStale == true)
        #expect(missingTokenEntry.visitsToday == 200)
        #expect(await transport.recordedRequests().isEmpty)

        // Once a token exists, a live refresh updates the widget's own snapshot and leaves the app's
        // dashboard file byte-for-byte untouched.
        let dashboardBytes = try Data(contentsOf: cache.dashboardURL(profileID: liveProfile.id, siteID: 3, preset: .today))
        try tokens.save(token: "merge-tok", for: liveProfile.id)
        let refreshed = await loader.loadSiteEntry(
            pinnedProfileID: liveProfile.id,
            pinnedSiteID: 3,
            includeTopPages: true,
            now: fixedNow
        )
        #expect(refreshed.isStale == false)
        #expect(refreshed.visitsToday == 245)
        #expect(refreshed.topPages.map(\.label) == ["/", "/new", "/a"])

        #expect(try Data(contentsOf: cache.dashboardURL(profileID: liveProfile.id, siteID: 3, preset: .today)) == dashboardBytes)
        let widgetSnapshot = try #require(cache.loadWidgetSite(profileID: liveProfile.id, siteID: 3))
        #expect(widgetSnapshot.visitsToday == 245)
        #expect(widgetSnapshot.previousVisits == 180)
        #expect(widgetSnapshot.sparkline.map(\.visits) == [180, 245])
        #expect(widgetSnapshot.topPages?.map(\.label) == ["/", "/new", "/a"])
        #expect(widgetSnapshot.fetchedAt == fixedNow)

        // A later offline refresh serves the widget's own snapshot as stale.
        let offlineLoader = WidgetDataLoader(
            profileRegistry: registry,
            snapshotCache: cache,
            tokenStore: tokens,
            apiClient: MatomoAPIClient(transport: MockHTTPTransport { _ in throw URLError(.notConnectedToInternet) })
        )
        let offline = await offlineLoader.loadSiteEntry(
            pinnedProfileID: liveProfile.id,
            pinnedSiteID: 3,
            includeTopPages: true,
            now: fixedNow.addingTimeInterval(600)
        )
        #expect(offline.isStale == true)
        #expect(offline.visitsToday == 245)
        #expect(offline.topPages.map(\.label) == ["/", "/new", "/a"])
        #expect(offline.fetchedAt == fixedNow)
    }

    @Test func testTopSitesPeriodOverrideAndAppDefaultPersistenceAndFallback() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let registry = ProfileRegistry(containerURL: dir)
        let cache = SnapshotCache(containerURL: dir)
        let tokens = InMemoryTokenStore()

        let liveProfile = ServerProfile(
            id: UUID(),
            name: "Studio Stats",
            baseURL: URL(string: "https://stats.example.org")!,
            authStyle: .postBody,
            allowInsecureHTTP: false,
            createdAt: fixedNow
        )
        try tokens.save(token: "period-tok", for: liveProfile.id)
        _ = try registry.upsert(liveProfile, activate: true)
        _ = try registry.setDefaultWidgetPeriod(.week)

        let transport = MockHTTPTransport { request in
            let query = queryDictionary(from: request.url)
            if query["method"] == "VisitTime.getVisitInformationPerServerTime" || query["period"] == "range" {
                // The period before up to the same point: not told here.
                return (Data("[]".utf8), 500)
            }
            guard query["method"] == "MultiSites.getAll" else {
                Issue.record("Unexpected method: \(query["method"] ?? "nil")")
                return (Data("[]".utf8), 404)
            }
            if query["period"] == "week" && query["date"] == "today" {
                let json = #"[{"idsite":"1","label":"Week Top","main_url":"https://w.example.org","nb_visits":4200,"previous_nb_visits":3800,"nb_pageviews":9900,"nb_actions":10500}]"#
                return (Data(json.utf8), 200)
            }
            if query["period"] == "month" && query["date"] == "today" {
                let json = #"[{"idsite":"2","label":"Month Top","main_url":"https://m.example.org","nb_visits":18500,"previous_nb_visits":16200,"nb_pageviews":44000,"nb_actions":48000}]"#
                return (Data(json.utf8), 200)
            }
            Issue.record("Unexpected period/date query: \(query)")
            return (Data("[]".utf8), 400)
        }

        let loader = WidgetDataLoader(
            profileRegistry: registry,
            snapshotCache: cache,
            tokenStore: tokens,
            apiClient: MatomoAPIClient(transport: transport)
        )

        // Unset periodOverride follows ProfileRegistry.defaultWidgetPeriod (.week).
        let weekEntry = await loader.loadTopSitesEntry(
            pinnedProfileID: nil,
            periodOverride: nil,
            now: fixedNow
        )
        #expect(weekEntry.period == .week)
        #expect(weekEntry.isStale == false)
        #expect(weekEntry.sites.first?.label == "Week Top")
        #expect(cache.loadOverview(profileID: liveProfile.id, period: .week)?.sites.first?.visits == 4200)

        // Explicit override (.month) overrides app default (.week).
        let monthEntry = await loader.loadTopSitesEntry(
            pinnedProfileID: liveProfile.id,
            periodOverride: .month,
            now: fixedNow
        )
        #expect(monthEntry.period == .month)
        #expect(monthEntry.isStale == false)
        #expect(monthEntry.sites.first?.label == "Month Top")
        #expect(cache.loadOverview(profileID: liveProfile.id, period: .month)?.sites.first?.visits == 18500)

        // Demo mode also honors defaultWidgetPeriod.
        _ = try registry.setDemoMode(true)
        let demoWeek = await loader.loadTopSitesEntry(
            pinnedProfileID: nil,
            periodOverride: nil,
            now: fixedNow
        )
        #expect(demoWeek.isDemo == true)
        #expect(demoWeek.period == .week)

        // Offline fallback resolves the matching period's cached overview snapshot.
        let failingLoader = WidgetDataLoader(
            profileRegistry: registry,
            snapshotCache: cache,
            tokenStore: tokens,
            apiClient: MatomoAPIClient(transport: MockHTTPTransport { _ in
                throw URLError(.notConnectedToInternet)
            })
        )
        let offlineMonth = await failingLoader.loadTopSitesEntry(
            pinnedProfileID: liveProfile.id,
            periodOverride: .month,
            policy: .forceNetwork,
            now: fixedNow
        )
        #expect(offlineMonth.isStale == true)
        #expect(offlineMonth.isDemo == false)
        #expect(offlineMonth.period == .month)
        #expect(offlineMonth.sites.first?.label == "Month Top")
    }

    /// Rolling 7- and 30-day Top Sites periods (2026-12-21): the widget asks Matomo for the rolling window
    /// and the doubled window (prior window = doubled − current), shares the app's `overview-<profile>-lastN`
    /// cache, serves a fresh cache without network and falls back to stale cache or `.needsData` offline.
    @Test(arguments: [(WidgetPeriod.last7, "last7", "last14"), (WidgetPeriod.last30, "last30", "last60")])
    func topSitesRollingPeriods(period: WidgetPeriod, date: String, doubledDate: String) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let registry = ProfileRegistry(containerURL: dir)
        let cache = SnapshotCache(containerURL: dir)
        let tokens = InMemoryTokenStore()
        let profile = ServerProfile(
            id: UUID(),
            name: "Rolling Stats",
            baseURL: URL(string: "https://stats.example.org")!,
            authStyle: .postBody,
            allowInsecureHTTP: false,
            createdAt: fixedNow
        )
        try tokens.save(token: "rolling-tok", for: profile.id)
        _ = try registry.upsert(profile, activate: true)

        let requests = RequestLog()
        let transport = MockHTTPTransport { request in
            let query = queryDictionary(from: request.url)
            requests.append(query)
            if query["method"] == "VisitTime.getVisitInformationPerServerTime" {
                return (Data(#"{"1":[],"2":[]}"#.utf8), 200)
            }
            guard query["method"] == "MultiSites.getAll", query["period"] == "range" else {
                Issue.record("Unexpected query: \(query)")
                return (Data("[]".utf8), 400)
            }
            if query["date"] == date {
                let json = #"[{"idsite":"1","label":"Alpha","main_url":"https://a.example.org","nb_visits":700,"nb_pageviews":1500,"nb_actions":1600},{"idsite":"2","label":"Beta","main_url":"https://b.example.org","nb_visits":300,"nb_pageviews":600,"nb_actions":650}]"#
                return (Data(json.utf8), 200)
            }
            if query["date"] == doubledDate {
                let json = #"[{"idsite":"1","label":"Alpha","main_url":"https://a.example.org","nb_visits":1200,"nb_pageviews":2500,"nb_actions":2700},{"idsite":"2","label":"Beta","main_url":"https://b.example.org","nb_visits":700,"nb_pageviews":1400,"nb_actions":1500}]"#
                return (Data(json.utf8), 200)
            }
            Issue.record("Unexpected date: \(query["date"] ?? "nil")")
            return (Data("[]".utf8), 400)
        }
        let loader = WidgetDataLoader(
            profileRegistry: registry,
            snapshotCache: cache,
            tokenStore: tokens,
            apiClient: MatomoAPIClient(transport: transport)
        )

        // Live: rolling window plus doubled window, ranking and delta from the chosen window.
        let live = await loader.loadTopSitesEntry(pinnedProfileID: profile.id, periodOverride: period, now: fixedNow)
        #expect(live.period == period)
        #expect(live.isStale == false)
        #expect(live.isDemo == false)
        #expect(live.sites.map(\.label) == ["Alpha", "Beta"])
        #expect(live.sites.map(\.visits) == [700, 300])
        #expect(live.sites.map(\.previousVisits) == [500, 400])
        #expect(Set(requests.all.filter { $0["method"] == "MultiSites.getAll" }.compactMap { $0["date"] }) == [date, doubledDate])

        // Same cache file the app's overview writes for this period.
        let cached = cache.loadOverview(profileID: profile.id, period: period.overviewPeriod)
        #expect(cached?.sites.first?.visits == 700)
        let cacheFile = dir
            .appendingPathComponent("snapshots-v\(SnapshotCache.schemaVersion)")
            .appendingPathComponent("overview-\(profile.id.uuidString)-\(date).json")
        #expect(FileManager.default.fileExists(atPath: cacheFile.path))

        // Fresh cache: no network.
        let requestCount = requests.all.count
        let fresh = await loader.loadTopSitesEntry(
            pinnedProfileID: profile.id,
            periodOverride: period,
            now: fixedNow.addingTimeInterval(60)
        )
        #expect(fresh.isStale == false)
        #expect(fresh.sites.first?.visits == 700)
        #expect(requests.all.count == requestCount)

        // Offline: stale cache for this period.
        let offline = WidgetDataLoader(
            profileRegistry: registry,
            snapshotCache: cache,
            tokenStore: tokens,
            apiClient: MatomoAPIClient(transport: MockHTTPTransport { _ in throw URLError(.notConnectedToInternet) })
        )
        let stale = await offline.loadTopSitesEntry(
            pinnedProfileID: profile.id,
            periodOverride: period,
            policy: .forceNetwork,
            now: fixedNow
        )
        #expect(stale.isStale == true)
        #expect(stale.period == period)
        #expect(stale.sites.first?.label == "Alpha")

        // Offline with nothing cached for the other rolling period: `.needsData`, never Demo.
        let other: WidgetPeriod = period == .last7 ? .last30 : .last7
        let empty = await offline.loadTopSitesEntry(
            pinnedProfileID: profile.id,
            periodOverride: other,
            policy: .forceNetwork,
            now: fixedNow
        )
        #expect(empty.isDemo == false)
        #expect(empty.status.noDataReason == .unreachable)
        #expect(empty.period == other)

        // Demo Mode has data for the rolling period.
        let demo = WidgetDataLoader.demoTopSitesEntry(period: period, now: fixedNow)
        #expect(demo.isDemo == true)
        #expect(demo.period == period)
        #expect(demo.sites.isEmpty == false)
        #expect(demo.sites.map(\.visits) == demo.sites.map(\.visits).sorted(by: >))
    }

    /// Regression (audit 1.1): a widget refresh must never create or rewrite the app's `dashboard-*` cache.
    @Test func widgetRefreshNeverWritesDashboardCache() async throws {
        let container = makeTempContainer()
        defer { container.cleanup() }

        let registry = ProfileRegistry(containerURL: container.url)
        let cache = SnapshotCache(containerURL: container.url)
        let tokens = InMemoryTokenStore()
        let seeded = makeProfile(name: "Seeded", baseURL: URL(string: "https://seeded.example.com")!)
        let unseeded = makeProfile(name: "Unseeded", baseURL: URL(string: "https://unseeded.example.com")!)
        try tokens.save(token: "seeded-tok", for: seeded.id)
        try tokens.save(token: "unseeded-tok", for: unseeded.id)
        _ = try registry.upsert(seeded, activate: true)
        _ = try registry.upsert(unseeded, activate: false)

        try cache.saveDashboard(
            SiteDashboardSnapshot(
                profileID: seeded.id,
                siteID: 3,
                preset: .today,
                summary: VisitsSummary(visits: 200, uniqueVisitors: 165, bounceRate: FlexiblePercent(42.5)),
                actionsSummary: ActionsSummary(pageviews: 500, uniquePageviews: 410),
                sparkline: [SparklinePoint(dateKey: "2025-12-16", visits: 180)],
                topPages: [RankedRow(id: "/", label: "/", value: 150)],
                topReferrers: [RankedRow(id: "DuckDuckGo", label: "DuckDuckGo", value: 60)],
                topCountries: [RankedRow(id: "ch:Switzerland", label: "Switzerland", value: 140, code: "ch")],
                fetchedAt: fixedNow.addingTimeInterval(-1800)
            )
        )
        let seededURL = cache.dashboardURL(profileID: seeded.id, siteID: 3, preset: .today)
        let seededBytes = try Data(contentsOf: seededURL)

        let transport = MockHTTPTransport { request in
            switch queryDictionary(from: request.url)["method"] {
            case "MultiSites.getAll":
                let json = #"[{"idsite":"3","label":"Alpen Shop","main_url":"https://alpen.example.com","nb_visits":245,"previous_nb_visits":180,"nb_pageviews":610,"nb_actions":670}]"#
                return (Data(json.utf8), 200)
            case "VisitsSummary.get":
                return (Data(#"{"2025-12-16":{"nb_visits":180},"2025-12-17":{"nb_visits":245}}"#.utf8), 200)
            case "Actions.getPageUrls":
                return (Data(#"[{"label":"/new","nb_hits":120}]"#.utf8), 200)
            default:
                return (Data("[]".utf8), 200)
            }
        }
        let loader = WidgetDataLoader(
            profileRegistry: registry,
            snapshotCache: cache,
            tokenStore: tokens,
            apiClient: MatomoAPIClient(transport: transport)
        )

        let seededEntry = await loader.loadSiteEntry(pinnedProfileID: seeded.id, pinnedSiteID: 3, includeTopPages: true, now: fixedNow)
        #expect(seededEntry.isStale == false)
        #expect(seededEntry.visitsToday == 245)
        #expect((try? Data(contentsOf: seededURL)) == seededBytes)

        _ = await loader.loadSiteEntry(pinnedProfileID: unseeded.id, pinnedSiteID: 3, includeTopPages: true, now: fixedNow)
        #expect(cache.loadDashboard(profileID: unseeded.id, siteID: 3, preset: .today) == nil)
        #expect(cache.loadWidgetSite(profileID: unseeded.id, siteID: 3)?.visitsToday == 245)
    }

    /// Regression (audit 1.3): a live profile with no cache must never be shown as Demo data.
    @Test func liveProfileWithoutCacheNeverReturnsDemoEntry() async throws {
        let container = makeTempContainer()
        defer { container.cleanup() }

        let registry = ProfileRegistry(containerURL: container.url)
        let cache = SnapshotCache(containerURL: container.url)
        let tokens = InMemoryTokenStore()
        let profile = makeProfile(name: "Offline Live", baseURL: URL(string: "https://offline.example.com")!)
        try tokens.save(token: "offline-tok", for: profile.id)
        _ = try registry.upsert(profile, activate: true)

        let loader = WidgetDataLoader(
            profileRegistry: registry,
            snapshotCache: cache,
            tokenStore: tokens,
            apiClient: MatomoAPIClient(transport: MockHTTPTransport { _ in throw URLError(.notConnectedToInternet) })
        )

        let pinned = await loader.loadSiteEntry(pinnedProfileID: profile.id, pinnedSiteID: 1, includeTopPages: true, now: fixedNow)
        let unpinned = await loader.loadSiteEntry(pinnedProfileID: nil, pinnedSiteID: nil, includeTopPages: false, now: fixedNow)
        let top = await loader.loadTopSitesEntry(pinnedProfileID: profile.id, now: fixedNow)

        #expect(pinned.isDemo == false)
        #expect(pinned.profileID == profile.id)
        #expect(pinned.status == .needsData(.unreachable))
        #expect(pinned.deepLinkURL == DeepLinkRoute.overview(profileID: profile.id).url)
        #expect(unpinned.isDemo == false)
        #expect(unpinned.profileID == profile.id)
        #expect(unpinned.status == .needsData(.unreachable))
        #expect(unpinned.siteName == "Offline Live")
        #expect(top.isDemo == false)
        #expect(top.profileID == profile.id)
        #expect(top.status == .needsData(.unreachable))
        #expect(top.sites.isEmpty)

        // Without a token the reason says so, and no request is made.
        let tokenless = makeProfile(name: "No Token", baseURL: URL(string: "https://notoken.example.com")!)
        _ = try registry.upsert(tokenless, activate: false)
        let transport = MockHTTPTransport { _ in (Data("[]".utf8), 200) }
        let tokenlessLoader = WidgetDataLoader(
            profileRegistry: registry,
            snapshotCache: cache,
            tokenStore: tokens,
            apiClient: MatomoAPIClient(transport: transport)
        )
        let missing = await tokenlessLoader.loadSiteEntry(pinnedProfileID: tokenless.id, pinnedSiteID: 2, includeTopPages: false, now: fixedNow)
        #expect(missing.status == .needsData(.missingToken))
        #expect(missing.siteID == 2)
        let missingTop = await tokenlessLoader.loadTopSitesEntry(pinnedProfileID: tokenless.id, now: fixedNow)
        #expect(missingTop.status == .needsData(.missingToken))
        #expect(await transport.recordedRequests().isEmpty)
    }

    // MARK: - Freshness window (M1.3)

    private static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    @Test func failedRefreshesAreLoggedRedactedNewestFive() async throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        let registry = ProfileRegistry(containerURL: container.url)
        let cache = SnapshotCache(containerURL: container.url)
        let tokens = InMemoryTokenStore()
        let token = "secret-tok-1234567890abcdef"
        let profile = makeProfile(name: "Broken", baseURL: URL(string: "https://broken.example.com")!)
        try tokens.save(token: token, for: profile.id)
        _ = try registry.upsert(profile, activate: true)
        let log = WidgetDiagnosticsLog(containerURL: container.url)

        // The server echoes the token back inside its error message.
        let body = #"{"result":"error","message":"Invalid token_auth=\#(token) for \#(token)"}"#
        let loader = WidgetDataLoader(
            profileRegistry: registry,
            snapshotCache: cache,
            tokenStore: tokens,
            apiClient: MatomoAPIClient(transport: MockHTTPTransport { _ in (Data(body.utf8), 200) }),
            diagnosticsLog: log
        )

        // An hour apart: a refused token isn't tried more often.
        for offset in 0 ..< 7 {
            let entry = await loader.loadTopSitesEntry(
                pinnedProfileID: profile.id,
                now: fixedNow.addingTimeInterval(Double(offset) * 3600)
            )
            #expect(entry.status == .needsData(.unreachable))
        }
        _ = await loader.loadSiteEntry(pinnedProfileID: profile.id, pinnedSiteID: 1, includeTopPages: false, now: fixedNow.addingTimeInterval(7 * 3600))

        let entries = log.load()
        #expect(entries.count == WidgetDiagnosticsLog.limit)
        #expect(entries.first?.kind == "site")
        #expect(entries.first?.profileHost == "broken.example.com")
        #expect(entries.dropFirst().allSatisfy { $0.kind == "topSites" })
        #expect(entries.map(\.at) == entries.map(\.at).sorted(by: >))
        let raw = try String(contentsOf: log.fileURL, encoding: .utf8)
        #expect(!raw.contains(token))
        #expect(raw.contains("REDACTED"))
        #expect(log.fileURL.lastPathComponent == "widget-diagnostics.json")

        // The server goes, and its address with it.
        log.record(WidgetDiagnosticEntry(
            kind: "goals", profileHost: "other.example.com", redactedError: "offline", at: fixedNow.addingTimeInterval(9 * 3600)
        ))
        log.removeEntries(host: "broken.example.com")
        #expect(log.load().map(\.profileHost) == ["other.example.com"])
        log.removeEntries(host: "other.example.com")
        #expect(!FileManager.default.fileExists(atPath: log.fileURL.path))
        log.removeEntries(host: "other.example.com")

        // A fresh live load writes nothing.
        let quiet = WidgetDiagnosticsLog(containerURL: container.url.appendingPathComponent("quiet"))
        let demoLoader = WidgetDataLoader(
            profileRegistry: ProfileRegistry(containerURL: container.url.appendingPathComponent("empty")),
            snapshotCache: cache,
            tokenStore: tokens,
            diagnosticsLog: quiet
        )
        _ = await demoLoader.loadTopSitesEntry(pinnedProfileID: nil, now: fixedNow)
        #expect(quiet.load().isEmpty)
    }

    private func makeFreshnessFixture() throws -> (container: TempContainer, registry: ProfileRegistry, cache: SnapshotCache, tokens: InMemoryTokenStore, profile: ServerProfile) {
        let container = makeTempContainer()
        let registry = ProfileRegistry(containerURL: container.url)
        let cache = SnapshotCache(containerURL: container.url)
        let tokens = InMemoryTokenStore()
        let profile = makeProfile(name: "Fresh Server", baseURL: URL(string: "https://fresh.example.com")!)
        try tokens.save(token: "fresh-tok", for: profile.id)
        _ = try registry.upsert(profile, activate: true)
        return (container, registry, cache, tokens, profile)
    }

    private func liveTransport() -> MockHTTPTransport {
        MockHTTPTransport { request in
            switch queryDictionary(from: request.url)["method"] {
            case "MultiSites.getAll":
                return (Data(#"[{"idsite":"3","label":"Network Shop","main_url":"https://shop.example.com","nb_visits":999,"previous_nb_visits":500,"nb_pageviews":1,"nb_actions":1}]"#.utf8), 200)
            case "VisitsSummary.get":
                return (Data(#"{"2025-12-16":{"nb_visits":500},"2025-12-17":{"nb_visits":999}}"#.utf8), 200)
            case "Actions.getPageUrls":
                return (Data(#"[{"label":"/net","nb_hits":5}]"#.utf8), 200)
            default:
                return (Data("[]".utf8), 200)
            }
        }
    }

    @Test func freshWidgetCacheIsServedWithoutNetwork() async throws {
        let fixture = try makeFreshnessFixture()
        defer { fixture.container.cleanup() }
        let transport = liveTransport()
        let loader = WidgetDataLoader(
            profileRegistry: fixture.registry,
            snapshotCache: fixture.cache,
            tokenStore: fixture.tokens,
            apiClient: MatomoAPIClient(transport: transport),
            freshnessWindow: 300,
            calendar: Self.utcCalendar
        )

        // (a) The widget's own snapshot, 2 minutes old.
        try fixture.cache.saveWidgetSite(
            WidgetSiteSnapshot(
                profileID: fixture.profile.id,
                siteID: 3,
                siteName: "Cached Shop",
                visitsToday: 120,
                previousVisits: 100,
                sparkline: [SparklinePoint(dateKey: "2025-12-16", visits: 100), SparklinePoint(dateKey: "2025-12-17", visits: 120)],
                topPages: [RankedRow(id: "/", label: "/", value: 40)],
                fetchedAt: fixedNow.addingTimeInterval(-120)
            )
        )
        let fromWidget = await loader.loadSiteEntry(pinnedProfileID: fixture.profile.id, pinnedSiteID: 3, includeTopPages: true, now: fixedNow)
        #expect(fromWidget.status == .live)
        #expect(fromWidget.visitsToday == 120)
        #expect(fromWidget.topPages.map(\.label) == ["/"])
        #expect(fromWidget.fetchedAt == fixedNow.addingTimeInterval(-120))
        #expect(await transport.recordedRequests().isEmpty)

        // (b) The app just fetched today's overview (1 minute old): visits from it, sparkline from the
        // widget snapshot with its last point patched.
        try fixture.cache.saveOverview(
            OverviewSnapshot(
                profileID: fixture.profile.id,
                period: .today,
                sites: [SiteOverviewItem(id: 4, label: "App Site", mainURL: "", visits: 77, previousVisits: 70, pageviews: 1, actions: 1)],
                fetchedAt: fixedNow.addingTimeInterval(-60)
            )
        )
        try fixture.cache.saveWidgetSite(
            WidgetSiteSnapshot(
                profileID: fixture.profile.id,
                siteID: 4,
                siteName: "App Site",
                visitsToday: 50,
                previousVisits: 70,
                sparkline: [SparklinePoint(dateKey: "2025-12-16", visits: 70), SparklinePoint(dateKey: "2025-12-17", visits: 50)],
                topPages: nil,
                fetchedAt: fixedNow.addingTimeInterval(-3600)
            )
        )
        let fromOverview = await loader.loadSiteEntry(pinnedProfileID: fixture.profile.id, pinnedSiteID: 4, includeTopPages: false, now: fixedNow)
        #expect(fromOverview.status == .live)
        #expect(fromOverview.visitsToday == 77)
        #expect(fromOverview.sparkline.map(\.visits) == [70, 77])
        #expect(fromOverview.delta == MetricFormatter.trend(current: 77, previous: 70))

        // Top sites: a fresh overview for the period.
        let top = await loader.loadTopSitesEntry(pinnedProfileID: fixture.profile.id, periodOverride: .day, now: fixedNow)
        #expect(top.status == .live)
        #expect(top.sites.map(\.id) == [4])
        #expect(await transport.recordedRequests().isEmpty)
    }

    @Test func staleWidgetCacheTriggersNetwork() async throws {
        let fixture = try makeFreshnessFixture()
        defer { fixture.container.cleanup() }
        let transport = liveTransport()
        let loader = WidgetDataLoader(
            profileRegistry: fixture.registry,
            snapshotCache: fixture.cache,
            tokenStore: fixture.tokens,
            apiClient: MatomoAPIClient(transport: transport),
            freshnessWindow: 300,
            calendar: Self.utcCalendar
        )
        let snapshot = WidgetSiteSnapshot(
            profileID: fixture.profile.id,
            siteID: 3,
            siteName: "Cached Shop",
            visitsToday: 120,
            previousVisits: 100,
            sparkline: [SparklinePoint(dateKey: "2025-12-17", visits: 120)],
            topPages: [],
            fetchedAt: fixedNow.addingTimeInterval(-301)
        )
        try fixture.cache.saveWidgetSite(snapshot)

        let entry = await loader.loadSiteEntry(pinnedProfileID: fixture.profile.id, pinnedSiteID: 3, includeTopPages: false, now: fixedNow)
        #expect(entry.status == .live)
        #expect(entry.visitsToday == 999)
        #expect(await transport.recordedRequests().isEmpty == false)

        // Fresh by age but missing top pages that are now requested: fetch.
        let countBefore = await transport.recordedRequests().count
        try fixture.cache.saveWidgetSite(
            WidgetSiteSnapshot(
                profileID: fixture.profile.id, siteID: 5, siteName: "No Pages", visitsToday: 1, previousVisits: nil,
                sparkline: [], topPages: nil, fetchedAt: fixedNow
            )
        )
        _ = await loader.loadSiteEntry(pinnedProfileID: fixture.profile.id, pinnedSiteID: 5, includeTopPages: true, now: fixedNow)
        #expect(await transport.recordedRequests().count > countBefore)

        // A snapshot from yesterday (23:58 UTC) is never fresh, even 3 minutes later.
        let justAfterMidnight = Date(timeIntervalSince1970: 1_766_016_060) // 2025-12-18T00:01:00Z
        try fixture.cache.saveWidgetSite(
            WidgetSiteSnapshot(
                profileID: fixture.profile.id, siteID: 6, siteName: "Midnight", visitsToday: 1, previousVisits: nil,
                sparkline: [], topPages: [], fetchedAt: justAfterMidnight.addingTimeInterval(-180)
            )
        )
        let countBeforeMidnight = await transport.recordedRequests().count
        _ = await loader.loadSiteEntry(pinnedProfileID: fixture.profile.id, pinnedSiteID: 6, includeTopPages: false, now: justAfterMidnight)
        #expect(await transport.recordedRequests().count > countBeforeMidnight)

        // forceNetwork ignores a fresh cache.
        let countBeforeForce = await transport.recordedRequests().count
        _ = await loader.loadSiteEntry(pinnedProfileID: fixture.profile.id, pinnedSiteID: 3, includeTopPages: false, policy: .forceNetwork, now: fixedNow)
        #expect(await transport.recordedRequests().count > countBeforeForce)
    }

    @Test func cacheOnlyPolicyNeverHitsNetwork() async throws {
        let fixture = try makeFreshnessFixture()
        defer { fixture.container.cleanup() }
        let transport = liveTransport()
        let loader = WidgetDataLoader(
            profileRegistry: fixture.registry,
            snapshotCache: fixture.cache,
            tokenStore: fixture.tokens,
            apiClient: MatomoAPIClient(transport: transport),
            calendar: Self.utcCalendar
        )

        // Nothing cached: needsData, no request.
        let empty = await loader.loadSiteEntry(pinnedProfileID: fixture.profile.id, pinnedSiteID: 3, includeTopPages: true, policy: .cacheOnly, now: fixedNow)
        #expect(empty.status == .needsData(.unreachable))
        let emptyTop = await loader.loadTopSitesEntry(pinnedProfileID: fixture.profile.id, policy: .cacheOnly, now: fixedNow)
        #expect(emptyTop.status == .needsData(.unreachable))

        // Old cache: served as stale, still no request.
        try fixture.cache.saveWidgetSite(
            WidgetSiteSnapshot(
                profileID: fixture.profile.id, siteID: 3, siteName: "Old", visitsToday: 9, previousVisits: 9,
                sparkline: [], topPages: [], fetchedAt: fixedNow.addingTimeInterval(-7200)
            )
        )
        let old = await loader.loadSiteEntry(pinnedProfileID: fixture.profile.id, pinnedSiteID: 3, includeTopPages: true, policy: .cacheOnly, now: fixedNow)
        #expect(old.status == .stale)
        #expect(old.visitsToday == 9)
        #expect(await transport.recordedRequests().isEmpty)
    }

    // MARK: - Monthly target (P2.6)

    private struct TargetFixture {
        let container: TempContainer
        let registry: ProfileRegistry
        let cache: SnapshotCache
        let tokens: InMemoryTokenStore
        let targets: TargetStore
        let profile: ServerProfile
        let transport: MockHTTPTransport
        let loader: WidgetDataLoader

        func methods() async -> [String] {
            await transport.recordedRequests().compactMap { queryDictionary(from: $0.url)["method"] }
        }

        func load(_ siteID: Int? = 3, policy: WidgetLoadPolicy = .cacheIfFresh, at now: Date) async -> TargetWidgetEntryData {
            await loader.loadTargetEntry(pinnedProfileID: profile.id, pinnedSiteID: siteID, policy: policy, now: now)
        }
    }

    /// What the server answers for the month's days; `nil` can't be reached.
    private final class TargetDays: @unchecked Sendable {
        private let lock = NSLock()
        private var answer: String?

        init(_ answer: String?) {
            self.answer = answer
        }

        var value: String? {
            get { lock.withLock { answer } }
            set { lock.withLock { answer = newValue } }
        }
    }

    /// Seventeen days of December 2025 with 300 visits each, after two of November.
    private static let decemberDays: String = {
        let november = [29, 30].map { #""2025-11-\#($0)":{"nb_visits":9000}"# }
        let december = (1...17).map { #""2025-12-\#(String(format: "%02d", $0))":{"nb_visits":300}"# }
        return "{" + (november + december).joined(separator: ",") + "}"
    }()

    private func targetFixture(_ days: TargetDays = TargetDays(decemberDays)) throws -> TargetFixture {
        let container = makeTempContainer()
        let registry = ProfileRegistry(containerURL: container.url)
        let cache = SnapshotCache(containerURL: container.url)
        let tokens = InMemoryTokenStore()
        let profile = makeProfile(name: "Targets", baseURL: URL(string: "https://targets.example.com")!)
        try tokens.save(token: "target-tok", for: profile.id)
        _ = try registry.upsert(profile, activate: true)
        try cache.saveSites(
            [MatomoSite(id: 3, name: "Shop", mainURL: ""), MatomoSite(id: 4, name: "Blog", mainURL: "")], for: profile.id
        )
        let transport = MockHTTPTransport { request in
            let query = queryDictionary(from: request.url)
            switch query["method"] {
            case "VisitsSummary.get":
                #expect(query["period"] == "day")
                #expect(query["date"] == "last31")
                guard let body = days.value else { throw URLError(.notConnectedToInternet) }
                return (Data(body.utf8), 200)
            case "SitesManager.getSitesWithAtLeastViewAccess":
                return (Data(#"[{"idsite":"3","name":"Shop","main_url":""},{"idsite":"4","name":"Blog","main_url":""}]"#.utf8), 200)
            default:
                return (Data("[]".utf8), 200)
            }
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let loader = WidgetDataLoader(
            profileRegistry: registry, snapshotCache: cache, tokenStore: tokens,
            apiClient: MatomoAPIClient(transport: transport), calendar: calendar
        )
        return TargetFixture(
            container: container, registry: registry, cache: cache, tokens: tokens,
            targets: TargetStore(containerURL: container.url), profile: profile, transport: transport, loader: loader
        )
    }

    @Test func targetWidgetServesFreshCacheWithoutNetwork() async throws {
        let f = try targetFixture()
        defer { f.container.cleanup() }
        try f.targets.save([SiteTarget(siteID: 3, monthlyVisits: 10_000)], profileID: f.profile.id)

        let first = await f.load(at: fixedNow)
        #expect(first.status == .live)
        #expect(first.profileID == f.profile.id)
        #expect(first.siteID == 3)
        #expect(first.siteName == "Shop")
        #expect(first.target == 10_000)
        // December only: 17 days of 300, 16 of them complete.
        #expect(first.progress == TargetProgress(target: 10_000, visits: 5100, monthKey: "2025-12", forecast: 9300, daysLeft: 14))
        #expect(first.fetchedAt == fixedNow)
        #expect(first.deepLinkURL == DeepLinkRoute.site(profileID: f.profile.id, siteID: 3).url)
        #expect(await f.methods() == ["VisitsSummary.get"])
        #expect(queryDictionary(from: try #require(await f.transport.recordedRequests().first).url)["idSite"] == "3")
        let file = f.cache.widgetTargetURL(profileID: f.profile.id, siteID: 3)
        #expect(file.lastPathComponent == "widget-target-\(f.profile.id.uuidString)-3.json")
        #expect(f.cache.loadWidgetTarget(profileID: f.profile.id, siteID: 3)?.days.count == 19)

        let cached = await f.load(at: fixedNow.addingTimeInterval(299))
        #expect(cached == first)
        #expect(await f.methods().count == 1)

        // A changed target shows at once, from the cached days.
        try f.targets.update(profileID: f.profile.id) { $0[0].monthlyVisits = 5000 }
        let changed = await f.load(at: fixedNow.addingTimeInterval(299))
        #expect(changed.progress?.isReached == true)
        #expect(changed.progress?.reachedDay == 17)
        #expect(await f.methods().count == 1)

        // The gallery never asks; an older cache is shown as that.
        let gallery = await f.load(policy: .cacheOnly, at: fixedNow.addingTimeInterval(3600))
        #expect(gallery.status == .stale)
        #expect(gallery.progress?.visits == 5100)
        #expect(await f.methods().count == 1)

        // After the window the server is asked again, and a tap asks at any time.
        _ = await f.load(at: fixedNow.addingTimeInterval(301))
        #expect(await f.methods().count == 2)
        let refreshed = await f.loader.refresh(.target(profileID: f.profile.id, siteID: 3), now: fixedNow.addingTimeInterval(310))
        guard case let .target(tapped) = refreshed else {
            Issue.record("A target refresh answers with a target entry.")
            return
        }
        #expect(tapped.status == .live)
        #expect(await f.methods().count == 3)
        // The widget only reads the targets.
        #expect(f.targets.load(profileID: f.profile.id) == [SiteTarget(siteID: 3, monthlyVisits: 5000)])
    }

    @Test func targetWidgetSaysWhenThereIsNoTarget() async throws {
        let f = try targetFixture()
        defer { f.container.cleanup() }

        // No target at all, with and without a chosen site: nothing is asked.
        let none = await f.load(at: fixedNow)
        #expect(none.status == .needsData(.noTarget))
        #expect(none.progress == nil)
        #expect(none.target == nil)
        #expect(none.siteName == "Shop")
        #expect(none.deepLinkURL == DeepLinkRoute.site(profileID: f.profile.id, siteID: 3).url)
        let unchosen = await f.load(nil, at: fixedNow)
        #expect(unchosen.status == .needsData(.noTarget))
        #expect(unchosen.siteName == "Targets")
        #expect(unchosen.deepLinkURL == DeepLinkRoute.overview(profileID: f.profile.id).url)

        // Another site's target is not this site's; a widget without a chosen site shows the first target.
        try f.targets.save([SiteTarget(siteID: 4, monthlyVisits: 400)], profileID: f.profile.id)
        #expect(await f.load(at: fixedNow).status == .needsData(.noTarget))
        #expect(await f.methods().isEmpty)
        let first = await f.load(nil, at: fixedNow)
        #expect(first.siteID == 4)
        #expect(first.siteName == "Blog")
        #expect(first.progress?.isReached == true)
        #expect(await f.methods() == ["VisitsSummary.get"])

        // It asks again when the target is there, and says so again when it is removed.
        try f.targets.save([SiteTarget(siteID: 3, monthlyVisits: 400)], profileID: f.profile.id)
        #expect(await f.load(at: fixedNow).status == .live)
        try f.targets.removeAll(for: f.profile.id)
        #expect(await f.load(at: fixedNow).status == .needsData(.noTarget))

        // The timeline of a widget without a target has one entry.
        #expect(none.timeline(now: fixedNow).entries.map(\.data) == [none])
    }

    @Test func targetWidgetDoesNotTakeAnUnreadableFileForNoTarget() async throws {
        let f = try targetFixture()
        defer { f.container.cleanup() }
        let file = f.container.url.appendingPathComponent("targets-\(f.profile.id.uuidString).json")
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        let entry = await f.load(at: fixedNow)
        #expect(entry.status == .needsData(.unreachable))
        #expect(await f.methods().isEmpty)
    }

    @Test func targetWidgetKeepsTheMonthWhenTheServerIsNotReached() async throws {
        let days = TargetDays(Self.decemberDays)
        let f = try targetFixture(days)
        defer { f.container.cleanup() }
        try f.targets.save([SiteTarget(siteID: 3, monthlyVisits: 10_000)], profileID: f.profile.id)

        // Nothing cached and no answer.
        days.value = nil
        #expect(await f.load(at: fixedNow).status == .needsData(.unreachable))

        days.value = Self.decemberDays
        #expect(await f.load(at: fixedNow).status == .live)
        days.value = nil
        let stale = await f.load(at: fixedNow.addingTimeInterval(3600))
        #expect(stale.status == .stale)
        #expect(stale.progress?.visits == 5100)
        #expect(stale.fetchedAt == fixedNow)

        // Without a token that is what's wrong, unless there is a month to show.
        try f.tokens.deleteToken(for: f.profile.id)
        #expect(await f.load(at: fixedNow.addingTimeInterval(3600)).status == .stale)
        #expect(await f.load(4, at: fixedNow).status == .needsData(.noTarget))
        try f.targets.save([SiteTarget(siteID: 4, monthlyVisits: 5)], profileID: f.profile.id)
        #expect(await f.load(4, at: fixedNow).status == .needsData(.missingToken))
    }

    @Test func targetWidgetShowsTheTargetAloneWhenTheServerGivesNoVisits() async throws {
        let days = TargetDays(#"{"result":"error","message":"The plugin VisitsSummary is not enabled. You can activate the plugin on Settings > Plugins page in Matomo."}"#)
        let f = try targetFixture(days)
        defer { f.container.cleanup() }
        try f.targets.save([SiteTarget(siteID: 3, monthlyVisits: 10_000)], profileID: f.profile.id)

        let entry = await f.load(at: fixedNow)
        #expect(entry.status == .live)
        #expect(entry.progress == nil)
        #expect(entry.target == 10_000)
        #expect(await f.methods() == ["VisitsSummary.get", "SitesManager.getSitesWithAtLeastViewAccess"])
        // Not asked again for three hours.
        _ = await f.load(at: fixedNow.addingTimeInterval(3600))
        #expect(await f.methods().count == 2)

        days.value = Self.decemberDays
        let later = await f.load(at: fixedNow.addingTimeInterval(3 * 3600 + 1))
        #expect(later.progress?.visits == 5100)
    }

    @Test func targetWidgetTimelineAndDemo() throws {
        let demo = WidgetDataLoader.demoTargetEntry(now: fixedNow)
        #expect(demo.status == .demo)
        #expect(demo.siteID == DemoDataProvider.sites[0].id)
        #expect(demo.target == DemoDataProvider.target(siteID: demo.siteID)?.monthlyVisits)
        #expect(try #require(demo.progress).visits > 0)
        #expect(demo == WidgetDataLoader.demoTargetEntry(now: fixedNow))
        // Demo Mode's other sites have no target.
        let other = WidgetDataLoader.demoTargetEntry(siteID: DemoDataProvider.sites[1].id, now: fixedNow)
        #expect(other.status == .needsData(.noTarget))
        #expect(other.siteName == DemoDataProvider.sites[1].name)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let live = TargetWidgetEntryData(
            profileID: UUID(), siteID: 3, siteName: "Shop", target: 10_000,
            progress: TargetProgress(target: 10_000, visits: 5100, monthKey: "2025-12", forecast: 9300, daysLeft: 14),
            fetchedAt: fixedNow, status: .live, deepLinkURL: DeepLinkRoute.site(profileID: UUID(), siteID: 3).url
        )
        // From midnight on the month to date is yesterday's.
        let timeline = live.timeline(now: fixedNow, calendar: calendar)
        #expect(timeline.entries.map(\.date) == [fixedNow, fixedNow.addingTimeInterval(12 * 3600)])
        #expect(timeline.entries.map(\.data.status) == [.live, .stale])
        #expect(timeline.entries.last?.data.progress == live.progress)
        #expect(timeline.reload == fixedNow.addingTimeInterval(1800))
        #expect(demo.timeline(now: fixedNow, calendar: calendar).entries.count == 1)
    }

    @Test func targetRefreshTargetRoundTrips() {
        let id = UUID()
        let target = WidgetRefreshTarget.target(profileID: id, siteID: 12)
        #expect(target.parameters == "target|\(id.uuidString)|12")
        #expect(WidgetRefreshTarget(parameters: target.parameters) == target)
        #expect(WidgetRefreshTarget(parameters: "target|\(id.uuidString)|-") == nil)
        #expect(WidgetRefreshTarget(parameters: "target|\(id.uuidString)|1|1") == nil)
        #expect(WidgetRefreshTarget(parameters: "target|nonsense|1") == nil)
        // The ones placed widgets carry stay as they were.
        #expect(WidgetRefreshTarget.goals(profileID: id, siteID: 12).parameters == "goals|\(id.uuidString)|12")
        #expect(WidgetRefreshTarget.live(profileID: id, siteID: 12).parameters == "live|\(id.uuidString)|12")
    }
}

/// Thread-safe log of request queries for transports that run off the test's task.
final class RequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var queries: [[String: String]] = []

    func append(_ query: [String: String]) {
        lock.lock(); defer { lock.unlock() }
        queries.append(query)
    }

    var all: [[String: String]] {
        lock.lock(); defer { lock.unlock() }
        return queries
    }
}
