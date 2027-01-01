import Foundation
import UjelangCore
import SwiftUI
import UserNotifications
import XCTest
@testable import Ujelang

final class AppStateAndRoutingTests: XCTestCase {
    @MainActor
    func testShouldShowWelcomeWhenEmptyAndClearsInDemoMode() {
        let harness = makeHarness()
        defer { harness.cleanup() }

        XCTAssertTrue(harness.appState.shouldShowWelcome)
        XCTAssertNil(harness.appState.effectiveProfile)
        XCTAssertFalse(harness.appState.isDemoMode)

        harness.appState.enterDemoMode()

        XCTAssertTrue(harness.appState.isDemoMode)
        XCTAssertFalse(harness.appState.shouldShowWelcome)
        XCTAssertEqual(harness.appState.effectiveProfile, DemoDataProvider.demoProfile)
        XCTAssertEqual(harness.reloadCount(), 1)

        harness.appState.exitDemoMode()

        XCTAssertFalse(harness.appState.isDemoMode)
        XCTAssertTrue(harness.appState.shouldShowWelcome)
        XCTAssertNil(harness.appState.effectiveProfile)
        XCTAssertEqual(harness.reloadCount(), 2)
    }

    @MainActor
    func testSaveSelectAndDeleteProfileLifecycle() throws {
        let harness = makeHarness()
        defer { harness.cleanup() }

        let p1 = ServerProfile(
            id: UUID(),
            name: "Primary",
            baseURL: URL(string: "https://one.example.com")!,
            authStyle: .postBody,
            allowInsecureHTTP: false,
            createdAt: Date(timeIntervalSince1970: 1_700_000_100)
        )
        let p2 = ServerProfile(
            id: UUID(),
            name: "Secondary",
            baseURL: URL(string: "https://two.example.com")!,
            authStyle: .header,
            allowInsecureHTTP: false,
            createdAt: Date(timeIntervalSince1970: 1_700_000_200)
        )
        let sites1 = [MatomoSite(id: 7, name: "Main Blog", mainURL: "https://blog.example.com")]
        let sites2 = [MatomoSite(id: 12, name: "Docs", mainURL: "https://docs.example.com")]

        harness.appState.enterDemoMode()
        try harness.appState.saveProfile(p1, token: "token-one", discoveredSites: sites1)

        XCTAssertFalse(harness.appState.isDemoMode)
        XCTAssertFalse(harness.appState.shouldShowWelcome)
        XCTAssertEqual(harness.appState.profiles, [p1])
        XCTAssertEqual(harness.appState.activeProfileID, p1.id)
        XCTAssertEqual(harness.appState.effectiveProfile, p1)
        XCTAssertEqual(try harness.tokenStore.loadToken(for: p1.id), "token-one")
        XCTAssertEqual(harness.snapshotCache.loadSites(for: p1.id), sites1)

        try harness.appState.saveProfile(p2, token: "token-two", discoveredSites: sites2)
        XCTAssertEqual(harness.appState.activeProfileID, p2.id)

        harness.appState.selectProfile(p1.id)
        XCTAssertEqual(harness.appState.activeProfileID, p1.id)
        XCTAssertEqual(harness.appState.effectiveProfile, p1)

        // Unknown profile ID should be ignored cleanly.
        harness.appState.selectProfile(UUID())
        XCTAssertEqual(harness.appState.activeProfileID, p1.id)

        // Deleting active profile falls back to remaining profile and purges token & cache.
        try harness.appState.deleteProfile(p1.id)
        XCTAssertEqual(harness.appState.profiles, [p2])
        XCTAssertEqual(harness.appState.activeProfileID, p2.id)
        XCTAssertNil(try harness.tokenStore.loadToken(for: p1.id))
        XCTAssertTrue(harness.snapshotCache.loadSites(for: p1.id).isEmpty)

        // Deleting final profile returns to welcome eligibility.
        try harness.appState.deleteProfile(p2.id)
        XCTAssertTrue(harness.appState.profiles.isEmpty)
        XCTAssertNil(harness.appState.activeProfileID)
        XCTAssertTrue(harness.appState.shouldShowWelcome)
    }

    /// Switching servers lives in Settings: a row tap changes the active profile, reloads widgets, closes
    /// Settings and changes the Overview's load key, so the Overview loads the other server's sites.
    @MainActor
    func testSelectingServerInSettingsSwitchesOverviewAndReloadsWidgets() async throws {
        let transport = MockFormHTTPTransport { request in
            let isFirst = request.url?.host == "one.example.com"
            let json = #"[{"idsite":"1","label":"\#(isFirst ? "Blog" : "Docs")","main_url":"https://site.example.com","nb_visits":\#(isFirst ? 100 : 200),"previous_nb_visits":90,"nb_pageviews":300,"nb_actions":310}]"#
            return (Data(json.utf8), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }

        let servers = ["one", "two"].map { name in
            ServerProfile(
                id: UUID(),
                name: "Server \(name)",
                baseURL: URL(string: "https://\(name).example.com")!,
                authStyle: .postBody,
                allowInsecureHTTP: false,
                createdAt: Date(timeIntervalSince1970: 1_700_000_100)
            )
        }
        for server in servers {
            try harness.appState.saveProfile(server, token: "tok-\(server.name)", discoveredSites: [])
        }
        let viewModel = OverviewViewModel(appState: harness.appState, period: .today)
        await viewModel.load()
        XCTAssertEqual(viewModel.serverName, "Server two")
        XCTAssertEqual(viewModel.filteredSites.map(\.label), ["Docs"])

        let keyBefore = OverviewLoadKey(appState: harness.appState, period: .today)
        XCTAssertEqual(keyBefore, OverviewLoadKey(appState: harness.appState, period: .today))
        let reloadsBefore = harness.reloadCount()
        var dismissCount = 0
        SettingsView.selectServer(servers[0].id, in: harness.appState) { dismissCount += 1 }

        XCTAssertEqual(harness.appState.effectiveProfile, servers[0])
        XCTAssertEqual(harness.registry.load().activeProfileID, servers[0].id)
        XCTAssertEqual(harness.reloadCount(), reloadsBefore + 1)
        XCTAssertEqual(dismissCount, 1)
        XCTAssertNotEqual(OverviewLoadKey(appState: harness.appState, period: .today), keyBefore)

        await viewModel.load()
        XCTAssertEqual(viewModel.serverName, "Server one")
        XCTAssertEqual(viewModel.filteredSites.map(\.label), ["Blog"])

        // From Demo Mode, picking a server leaves Demo Mode, even when that server was active before.
        harness.appState.enterDemoMode()
        XCTAssertEqual(viewModel.serverName, "Demo · Sample Data")
        SettingsView.selectServer(servers[0].id, in: harness.appState) {}
        XCTAssertFalse(harness.appState.isDemoMode)
        XCTAssertEqual(viewModel.serverName, "Server one")
    }

    @MainActor
    func testHandleDeepLinksForDemoLiveAndInvalidURLs() throws {
        let harness = makeHarness()
        defer { harness.cleanup() }

        let liveProfile = ServerProfile(
            id: UUID(),
            name: "Production",
            baseURL: URL(string: "https://stats.example.com")!,
            authStyle: .postBody,
            allowInsecureHTTP: false,
            createdAt: Date(timeIntervalSince1970: 1_700_000_300)
        )
        let cachedSite = MatomoSite(id: 5, name: "Shop", mainURL: "https://shop.example.com")
        try harness.appState.saveProfile(liveProfile, token: "live-tok", discoveredSites: [cachedSite])

        // Deep link to Demo Mode site 1 enters Demo Mode and pushes Alpenblog.
        let demoSiteURL = URL(string: "qumara://site/\(DemoDataProvider.demoProfileID.uuidString)/1")!
        harness.appState.handleDeepLink(demoSiteURL)

        XCTAssertTrue(harness.appState.isDemoMode)
        XCTAssertEqual(harness.appState.effectiveProfile, DemoDataProvider.demoProfile)
        XCTAssertEqual(
            harness.appState.navigationPath,
            [.site(SiteDestination(profileID: DemoDataProvider.demoProfileID, site: DemoDataProvider.sites[0]))]
        )

        // Deep link to live cached site exits Demo Mode, selects live profile, and pushes site 5.
        let liveSiteURL = URL(string: "qumara://site/\(liveProfile.id.uuidString)/5")!
        harness.appState.handleDeepLink(liveSiteURL)

        XCTAssertFalse(harness.appState.isDemoMode)
        XCTAssertEqual(harness.appState.activeProfileID, liveProfile.id)
        XCTAssertEqual(
            harness.appState.navigationPath,
            [.site(SiteDestination(profileID: liveProfile.id, site: cachedSite))]
        )

        // Routing within the already active profile changes nothing widgets depend on: no reload.
        let reloadsBeforeSameProfile = harness.reloadCount()
        harness.appState.handleDeepLink(liveSiteURL)
        XCTAssertEqual(harness.reloadCount(), reloadsBeforeSameProfile)

        // A site that is gone leads to the overview, for every kind of link. An empty list says nothing about it.
        let uncachedSiteURL = URL(string: "qumara://site/\(liveProfile.id.uuidString)/99")!
        XCTAssertTrue(harness.appState.handleDeepLink(uncachedSiteURL))
        XCTAssertEqual(harness.appState.navigationPath, [])
        try harness.snapshotCache.saveSites([], for: liveProfile.id)
        XCTAssertTrue(harness.appState.handleDeepLink(uncachedSiteURL))
        XCTAssertEqual(
            harness.appState.navigationPath,
            [.site(SiteDestination(
                profileID: liveProfile.id,
                site: MatomoSite(id: 99, name: "Site 99", mainURL: "")
            ))]
        )

        // Deep link to overview clears navigation path.
        let overviewURL = URL(string: "qumara://overview/\(liveProfile.id.uuidString)")!
        harness.appState.handleDeepLink(overviewURL)
        XCTAssertTrue(harness.appState.navigationPath.isEmpty)
        XCTAssertEqual(harness.reloadCount(), reloadsBeforeSameProfile, "same profile, no Demo Mode change: no reload")

        // Invalid and unknown URLs are ignored without mutating state, and say so: no form closes for them.
        XCTAssertFalse(harness.appState.handleDeepLink(URL(string: "https://example.com/site/1")!))
        XCTAssertFalse(harness.appState.handleDeepLink(URL(string: "qumara://site/not-a-uuid/1")!))
        XCTAssertFalse(harness.appState.handleDeepLink(URL(string: "qumara://site/\(UUID().uuidString)/1")!))
        XCTAssertFalse(harness.appState.handleDeepLink(URL(string: "qumara://overview/\(UUID().uuidString)")!))

        XCTAssertFalse(harness.appState.isDemoMode)
        XCTAssertEqual(harness.appState.activeProfileID, liveProfile.id)
        XCTAssertTrue(harness.appState.navigationPath.isEmpty)
    }

    @MainActor
    func testFormattedDiagnosticsIncludesVersionHostAuthStyleAndRedactsTokens() throws {
        let harness = makeHarness(appVersion: "1.0 (42)")
        defer { harness.cleanup() }

        let rawToken = "secret+tok/abc=1&z"
        let profile = ServerProfile(
            id: UUID(),
            name: "Analytics",
            baseURL: URL(string: "https://analytics.example.org")!,
            authStyle: .header,
            allowInsecureHTTP: false,
            createdAt: Date(timeIntervalSince1970: 1_700_000_400)
        )
        try harness.appState.saveProfile(profile, token: rawToken, discoveredSites: [])

        let leakyError = NSError(
            domain: "UjelangTest",
            code: 401,
            userInfo: [
                NSLocalizedDescriptionKey:
                    "Request failed at https://analytics.example.org/index.php?token_auth=queryTok99 " +
                    "Authorization: Bearer bearerTok88 raw=\(rawToken)"
            ]
        )

        harness.appState.recordDiagnostic(
            error: leakyError,
            host: "analytics.example.org",
            authStyle: .header
        )

        let diagnostic = try XCTUnwrap(harness.appState.lastRedactedDiagnostic)
        XCTAssertFalse(diagnostic.contains(rawToken))
        XCTAssertFalse(diagnostic.contains("queryTok99"))
        XCTAssertFalse(diagnostic.contains("bearerTok88"))
        XCTAssertTrue(diagnostic.contains("[REDACTED]"))

        let report = harness.appState.formattedDiagnostics()
        XCTAssertTrue(report.contains("1.0 (42)"))
        XCTAssertTrue(report.contains("analytics.example.org"))
        XCTAssertTrue(report.contains("header"))
        XCTAssertTrue(report.contains("[REDACTED]"))
        XCTAssertFalse(report.contains(rawToken))
        XCTAssertFalse(report.contains("queryTok99"))
        XCTAssertFalse(report.contains("bearerTok88"))
    }

    @MainActor
    func testAppStatePersistsAcrossReinitialization() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let registry = ProfileRegistry(containerURL: dir)
        let cache = SnapshotCache(containerURL: dir)
        let tokenStore = InMemoryTokenStore()
        let profile = ServerProfile(
            id: UUID(),
            name: "Studio",
            baseURL: URL(string: "https://studio.example.net")!,
            authStyle: .postBody,
            allowInsecureHTTP: false,
            createdAt: Date(timeIntervalSince1970: 1_700_000_500)
        )

        let first = AppState(
            profileRegistry: registry,
            snapshotCache: cache,
            tokenStore: tokenStore,
            apiClient: MatomoAPIClient(),
            assistant: StubAssistant(), searchIndex: RecordingSearchIndex(), defaults: nil,
            reloadWidgets: {}
        )
        try first.saveProfile(profile, token: "persist-tok", discoveredSites: [])

        let reloaded = AppState(
            profileRegistry: registry,
            snapshotCache: cache,
            tokenStore: tokenStore,
            apiClient: MatomoAPIClient(),
            assistant: StubAssistant(), searchIndex: RecordingSearchIndex(), defaults: nil,
            reloadWidgets: {}
        )

        XCTAssertEqual(reloaded.profiles, [profile])
        XCTAssertEqual(reloaded.activeProfileID, profile.id)
        XCTAssertFalse(reloaded.isDemoMode)
        XCTAssertFalse(reloaded.shouldShowWelcome)
    }

    @MainActor
    func testSetDefaultWidgetPeriodPersistsAndReloadsWidgets() {
        let harness = makeHarness()
        defer { harness.cleanup() }

        XCTAssertEqual(harness.appState.defaultWidgetPeriod, .day)
        harness.appState.setDefaultWidgetPeriod(.week)
        XCTAssertEqual(harness.appState.defaultWidgetPeriod, .week)
        XCTAssertEqual(harness.registry.load().defaultWidgetPeriod, .week)
        XCTAssertEqual(harness.reloadCount(), 1)

        let reloaded = AppState(
            profileRegistry: harness.registry,
            snapshotCache: harness.snapshotCache,
            tokenStore: harness.tokenStore,
            apiClient: MatomoAPIClient(),
            assistant: StubAssistant(), searchIndex: RecordingSearchIndex(), defaults: nil,
            reloadWidgets: {}
        )
        XCTAssertEqual(reloaded.defaultWidgetPeriod, .week)
    }

    @MainActor
    func testOverviewViewModelSwitchesBetweenDayWeekAndMonth() async throws {
        // Demo mode checks
        let demoHarness = makeHarness()
        defer { demoHarness.cleanup() }
        demoHarness.appState.enterDemoMode()

        let fixedNow = Date(timeIntervalSince1970: 1_765_972_800)
        let demoVM = OverviewViewModel(appState: demoHarness.appState, nowProvider: { fixedNow })

        demoVM.period = .today
        await demoVM.load()
        XCTAssertEqual(demoVM.snapshot?.period, .today)
        let todayTotal = demoVM.totalVisits
        XCTAssertEqual(demoVM.sparkline(for: DemoDataProvider.sites[0].id).count, 7)

        demoVM.period = .yesterday
        await demoVM.load()
        XCTAssertEqual(demoVM.snapshot?.period, .yesterday)

        demoVM.period = .last7
        await demoVM.load()
        XCTAssertEqual(demoVM.snapshot?.period, .last7)
        let last7Total = demoVM.totalVisits
        XCTAssertGreaterThan(last7Total, todayTotal)
        XCTAssertEqual(demoVM.sparkline(for: DemoDataProvider.sites[0].id).count, 7)

        demoVM.period = .last30
        await demoVM.load()
        XCTAssertEqual(demoVM.snapshot?.period, .last30)
        let last30Total = demoVM.totalVisits
        XCTAssertGreaterThan(last30Total, last7Total)
        XCTAssertEqual(demoVM.sparkline(for: DemoDataProvider.sites[0].id).count, 30)

        demoVM.period = .week
        await demoVM.load()
        XCTAssertEqual(demoVM.snapshot?.period, .week)
        let weekTotal = demoVM.totalVisits
        XCTAssertGreaterThan(weekTotal, todayTotal)
        XCTAssertEqual(demoVM.sparkline(for: DemoDataProvider.sites[0].id).count, 7)

        demoVM.period = .month
        await demoVM.load()
        XCTAssertEqual(demoVM.snapshot?.period, .month)
        let monthTotal = demoVM.totalVisits
        XCTAssertGreaterThan(monthTotal, weekTotal)
        XCTAssertEqual(demoVM.sparkline(for: DemoDataProvider.sites[0].id).count, 30)

        // Live mode check: switching to .week queries period=week&date=today, caches under .week, and reloads widgets.
        // Switching to .last7 fetches current last7 and the doubled last14 window; previousVisits = last14 − last7.
        final class QueryRecorder: @unchecked Sendable {
            private let lock = NSLock()
            private var queries: [String] = []
            func record(_ q: String) {
                lock.withLock { queries.append(q) }
            }
            func contains(_ needle: String) -> Bool {
                lock.withLock { queries.contains { $0.contains(needle) } }
            }
        }
        let requestedQueries = QueryRecorder()
        let transport = MockFormHTTPTransport { request in
            let urlStr = request.url?.absoluteString ?? ""
            let body = request.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            requestedQueries.record("\(urlStr) \(body)")
            if urlStr.contains("date=last7") || body.contains("date=last7") {
                let json = #"[{"idsite":"10","label":"Rolling Site","main_url":"https://rolling.example.com","nb_visits":5100,"previous_nb_visits":0,"nb_pageviews":12000,"nb_actions":13000}]"#
                return (Data(json.utf8), 200)
            }
            if urlStr.contains("date=last14") || body.contains("date=last14") {
                let json = #"[{"idsite":"10","label":"Rolling Site","main_url":"https://rolling.example.com","nb_visits":9400,"nb_pageviews":22000,"nb_actions":23500}]"#
                return (Data(json.utf8), 200)
            }
            let json = #"[{"idsite":"10","label":"Week Site","main_url":"https://week.example.com","nb_visits":5100,"previous_nb_visits":4800,"nb_pageviews":12000,"nb_actions":13000}]"#
            return (Data(json.utf8), 200)
        }
        let liveHarness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { liveHarness.cleanup() }

        let profile = ServerProfile(
            id: UUID(),
            name: "Live Server",
            baseURL: URL(string: "https://stats.example.com")!,
            authStyle: .postBody,
            allowInsecureHTTP: false,
            createdAt: fixedNow
        )
        try liveHarness.appState.saveProfile(profile, token: "live-tok", discoveredSites: [])
        let reloadsBefore = liveHarness.reloadCount()

        let liveVM = OverviewViewModel(
            appState: liveHarness.appState,
            period: .week,
            nowProvider: { fixedNow }
        )
        await liveVM.load()

        XCTAssertTrue(requestedQueries.contains("period=week"))
        XCTAssertEqual(liveVM.snapshot?.period, .week)
        XCTAssertEqual(liveHarness.snapshotCache.loadOverview(profileID: profile.id, period: .week)?.sites.first?.visits, 5100)
        XCTAssertEqual(liveHarness.reloadCount(), reloadsBefore + 1)

        liveVM.period = .last7
        await liveVM.load()

        XCTAssertTrue(requestedQueries.contains("date=last7"))
        XCTAssertTrue(requestedQueries.contains("date=last14"))
        XCTAssertEqual(liveVM.snapshot?.period, .last7)
        XCTAssertEqual(liveHarness.snapshotCache.loadOverview(profileID: profile.id, period: .last7)?.sites.first?.previousVisits, 4300)
    }

    @MainActor
    func testSaveProfileMissingTokenThrowsAndEditPreservesExistingToken() throws {
        let harness = makeHarness()
        defer { harness.cleanup() }

        let profile = ServerProfile(
            id: UUID(),
            name: "Edge",
            baseURL: URL(string: "https://edge.example.com")!,
            authStyle: .postBody,
            allowInsecureHTTP: false,
            createdAt: Date(timeIntervalSince1970: 1_700_000_600)
        )

        XCTAssertThrowsError(
            try harness.appState.saveProfile(profile, token: "   ", discoveredSites: [])
        ) { error in
            XCTAssertEqual(error as? MatomoError, .missingCredentials)
        }
        XCTAssertTrue(harness.appState.profiles.isEmpty)

        try harness.appState.saveProfile(profile, token: "kept-secret", discoveredSites: [])

        let updatedProfile = ServerProfile(
            id: profile.id,
            name: "Edge Renamed",
            baseURL: profile.baseURL,
            authStyle: .header,
            allowInsecureHTTP: false,
            createdAt: profile.createdAt
        )
        // Blank token on existing profile preserves stored token.
        try harness.appState.saveProfile(updatedProfile, token: "", discoveredSites: [])

        XCTAssertEqual(harness.appState.profiles, [updatedProfile])
        XCTAssertEqual(try harness.tokenStore.loadToken(for: profile.id), "kept-secret")

        // Deleting a profile also removes its destinations from navigationPath.
        let site = MatomoSite(id: 3, name: "Docs", mainURL: "https://docs.edge.example.com")
        harness.appState.navigationPath = [.site(SiteDestination(profileID: profile.id, site: site))]
        try harness.appState.deleteProfile(profile.id)
        XCTAssertTrue(harness.appState.navigationPath.isEmpty)
    }

    @MainActor
    func testDemoOverviewDeepLinkAndDefaultDiagnosticsWithoutErrors() throws {
        let harness = makeHarness(appVersion: "1.0 (9)")
        defer { harness.cleanup() }

        let baselineDiagnostics = harness.appState.formattedDiagnostics()
        XCTAssertTrue(baselineDiagnostics.contains("1.0 (9)"))
        XCTAssertTrue(baselineDiagnostics.contains("Host: none"))
        XCTAssertTrue(baselineDiagnostics.contains("Auth Style: none"))
        XCTAssertTrue(baselineDiagnostics.contains("Last Error: None"))

        let demoOverviewURL = URL(string: "qumara://overview/\(DemoDataProvider.demoProfileID.uuidString)")!
        harness.appState.navigationPath = [
            .site(SiteDestination(profileID: DemoDataProvider.demoProfileID, site: DemoDataProvider.sites[0])),
        ]
        harness.appState.handleDeepLink(demoOverviewURL)

        XCTAssertTrue(harness.appState.isDemoMode)
        XCTAssertTrue(harness.appState.navigationPath.isEmpty)

        // Percent-encoded token leakage is redacted as well.
        let rawToken = "abc+123/xyz=99&ok"
        let encodedToken = "abc%2B123%2Fxyz%3D99%26ok"
        let profile = ServerProfile(
            id: UUID(),
            name: "Main",
            baseURL: URL(string: "https://main.example.com")!,
            authStyle: .postBody,
            allowInsecureHTTP: false,
            createdAt: Date(timeIntervalSince1970: 1_700_000_700)
        )
        try harness.appState.saveProfile(profile, token: rawToken, discoveredSites: [])
        let encodedErr = NSError(
            domain: "UjelangTest",
            code: 500,
            userInfo: [NSLocalizedDescriptionKey: "Failed with body token=\(encodedToken)"]
        )
        harness.appState.recordDiagnostic(error: encodedErr, host: "main.example.com", authStyle: .postBody)
        let report = harness.appState.formattedDiagnostics()
        XCTAssertFalse(report.contains(rawToken))
        XCTAssertFalse(report.contains(encodedToken))
        XCTAssertTrue(report.contains("[REDACTED]"))
    }

    // MARK: - Custom ranges

    @MainActor
    func testCustomRangeUsesItsOwnCacheSlotAndNeverShowsAnotherRange() async throws {
        let counter = LiveRequestCounter()
        let transport = MockFormHTTPTransport { request in
            let sent = (request.url?.absoluteString ?? "") + (request.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? "")
            if sent.contains("2026-11-01%2C2026-11-30") || sent.contains("2026-11-01,2026-11-30") {
                counter.increment()
                throw URLError(.notConnectedToInternet)
            }
            if sent.contains("VisitsSummary.get") && sent.contains("period=range") {
                return (Data(#"{"nb_visits":"1400","nb_actions":"3000"}"#.utf8), 200)
            }
            if sent.contains("VisitsSummary.get") {
                return (Data(#"{"2026-12-01":{"nb_visits":100}}"#.utf8), 200)
            }
            return (Data("[]".utf8), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let profile = ServerProfile(
            id: UUID(),
            name: "Ranges",
            baseURL: URL(string: "https://ranges.example.com")!,
            authStyle: .postBody,
            allowInsecureHTTP: false,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        try harness.appState.saveProfile(profile, token: "range-tok", discoveredSites: [])
        let site = MatomoSite(id: 4, name: "Ranges", mainURL: "https://ranges.example.com")
        let today = DayStamp(year: 2026, month: 12, day: 21)
        let december = try XCTUnwrap(DashboardRange.custom(
            from: DayStamp(year: 2026, month: 12, day: 1), to: DayStamp(year: 2026, month: 12, day: 14), today: today
        ))
        let november = try XCTUnwrap(DashboardRange.custom(
            from: DayStamp(year: 2026, month: 11, day: 1), to: DayStamp(year: 2026, month: 11, day: 30), today: today
        ))

        let vm = SiteDashboardViewModel(
            appState: harness.appState,
            destination: SiteDestination(profileID: profile.id, site: site),
            range: december
        )
        await vm.load()
        XCTAssertEqual(vm.snapshot?.range, december)
        XCTAssertEqual(vm.snapshot?.summary.visits, 1400)
        XCTAssertNil(vm.preset)
        XCTAssertEqual(harness.snapshotCache.loadDashboard(profileID: profile.id, siteID: 4, range: december)?.summary.visits, 1400)

        // Another custom range that fails to load must not show December's numbers from the shared slot.
        vm.range = november
        await vm.load()
        XCTAssertGreaterThan(counter.count, 0, "November was requested")
        XCTAssertNil(vm.snapshot)
        XCTAssertNotNil(vm.errorMessage)

        // Presets keep their own files.
        vm.preset = .last7
        XCTAssertEqual(vm.range, .preset(.last7))
        XCTAssertNil(harness.snapshotCache.loadDashboard(profileID: profile.id, siteID: 4, preset: .last7))
    }

    // MARK: - Catalog reports

    @MainActor
    private func makeReportsProfile(_ appState: AppState) throws -> ServerProfile {
        let profile = ServerProfile(
            id: UUID(),
            name: "Reports",
            baseURL: URL(string: "https://reports.example.com")!,
            authStyle: .postBody,
            allowInsecureHTTP: false,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        try appState.saveProfile(profile, token: "reports-tok", discoveredSites: [])
        return profile
    }

    @MainActor
    func testCatalogReportShowsCachedRowsFirstThenRefreshes() async throws {
        let gate = LiveRequestCounter()
        let transport = MockFormHTTPTransport { request in
            gate.increment()
            XCTAssertTrue((request.url?.absoluteString ?? "").contains("DevicesDetection.getType"))
            return (Data(#"[{"label":"Smartphone","nb_visits":"80"},{"label":"Desktop","nb_visits":"20"}]"#.utf8), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        let site = MatomoSite(id: 3, name: "Reports", mainURL: "https://reports.example.com")
        let descriptor = try XCTUnwrap(BreakdownCatalog.descriptor(id: "devices.type"))
        try harness.snapshotCache.saveBreakdown(BreakdownSnapshot(
            profileID: profile.id, siteID: 3, range: .preset(.today), descriptorID: descriptor.id,
            rows: [RankedRow(id: "Tablet", label: "Tablet", value: 5)], fetchedAt: Date(timeIntervalSince1970: 1_700_000_000)
        ))

        let dashboard = SiteDashboardViewModel(appState: harness.appState, destination: SiteDestination(profileID: profile.id, site: site))
        let vm = dashboard.makeBreakdownViewModel(for: descriptor)
        XCTAssertEqual(gate.count, 0, "nothing loads before the screen opens")

        let task = Task { await vm.load() }
        await task.value
        XCTAssertEqual(gate.count, 1)
        XCTAssertEqual(vm.status, .loaded)
        XCTAssertEqual(vm.rows.map(\.label), ["Smartphone", "Desktop"])
        XCTAssertEqual(
            harness.snapshotCache.loadBreakdown(profileID: profile.id, siteID: 3, range: .preset(.today), descriptorID: descriptor.id)?.rows.count,
            2
        )
    }

    @MainActor
    func testCatalogReportKeepsCachedRowsOfflineAndShowsUnavailableWhenThePluginIsOff() async throws {
        let transport = MockFormHTTPTransport { request in
            let url = request.url?.absoluteString ?? ""
            if url.contains("Events.getCategory") {
                return (Data(#"{"result":"error","message":"The plugin Events is not activated."}"#.utf8), 200)
            }
            throw URLError(.notConnectedToInternet)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        let site = MatomoSite(id: 3, name: "Reports", mainURL: "https://reports.example.com")
        let dashboard = SiteDashboardViewModel(appState: harness.appState, destination: SiteDestination(profileID: profile.id, site: site))

        let browsers = try XCTUnwrap(BreakdownCatalog.descriptor(id: "devices.browser"))
        try harness.snapshotCache.saveBreakdown(BreakdownSnapshot(
            profileID: profile.id, siteID: 3, range: .preset(.today), descriptorID: browsers.id,
            rows: [RankedRow(id: "Safari", label: "Safari", value: 9)], fetchedAt: Date(timeIntervalSince1970: 1_700_000_000)
        ))
        let offline = dashboard.makeBreakdownViewModel(for: browsers)
        await offline.load()
        XCTAssertEqual(offline.rows.map(\.label), ["Safari"], "cached rows stay when offline")
        XCTAssertTrue(offline.isShowingCachedRows)
        guard case .failed = offline.status else {
            return XCTFail("expected a failure, got \(offline.status)")
        }

        let events = dashboard.makeBreakdownViewModel(for: try XCTUnwrap(BreakdownCatalog.descriptor(id: "events.category")))
        await events.load()
        XCTAssertEqual(events.status, .unavailable)
        XCTAssertTrue(events.rows.isEmpty)
        XCTAssertNil(dashboard.errorMessage, "one missing report never fails the dashboard")
    }

    @MainActor
    func testCatalogReportsInDemoModeNeedNoNetwork() async throws {
        let transport = MockFormHTTPTransport { _ in
            XCTFail("Demo Mode must not hit the network")
            throw URLError(.notConnectedToInternet)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let dashboard = SiteDashboardViewModel(
            appState: harness.appState,
            destination: SiteDestination(profileID: DemoDataProvider.demoProfileID, site: DemoDataProvider.sites[0])
        )
        for descriptor in BreakdownCatalog.all {
            let vm = dashboard.makeBreakdownViewModel(for: descriptor)
            await vm.load()
            XCTAssertEqual(vm.status, .loaded, descriptor.id)
            XCTAssertFalse(vm.rows.isEmpty, descriptor.id)
        }
    }

    // MARK: - Goals

    @MainActor
    func testGoalsCardHidesForSitesWithoutGoalsAndWhenThePluginIsOff() async throws {
        let mode = GoalsMode()
        let transport = MockFormHTTPTransport { request in
            let sent = (request.url?.absoluteString ?? "") + (request.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? "")
            if sent.contains("Goals.getGoals") {
                switch mode.value {
                case 0: return (Data("[]".utf8), 200)
                case 1: return (Data(#"{"1":{"idgoal":"1","name":"Signup"}}"#.utf8), 200)
                default: return (Data(#"{"result":"error","message":"The plugin Goals is not activated."}"#.utf8), 200)
                }
            }
            if sent.contains("Goals.get") {
                return (Data(#"{"nb_conversions":"7","conversion_rate":"3.5%","revenue":"0"}"#.utf8), 200)
            }
            return (Data("[]".utf8), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        let site = MatomoSite(id: 3, name: "Reports", mainURL: "https://reports.example.com")
        let vm = SiteDashboardViewModel(appState: harness.appState, destination: SiteDestination(profileID: profile.id, site: site))

        await vm.loadGoals()
        XCTAssertEqual(vm.goals?.goals, [])
        XCTAssertNil(vm.goals?.overall, "no Goals.get for a site without goals")
        XCTAssertNil(vm.makeGoalsViewModel(), "no card")

        mode.value = 1
        await vm.loadGoals()
        XCTAssertEqual(vm.goals?.overall?.conversions, 7)
        XCTAssertNotNil(vm.makeGoalsViewModel())
        XCTAssertEqual(harness.snapshotCache.loadGoals(profileID: profile.id, siteID: 3, range: .preset(.today))?.overall?.conversions, 7)

        mode.value = 2
        await vm.loadGoals()
        XCTAssertNil(vm.goals, "plugin off: no card")
        XCTAssertNil(vm.errorMessage, "and no dashboard error")
    }

    @MainActor
    func testGoalsScreenLoadsEveryGoalWithAtMostFourRequestsInFlight() async throws {
        let tracker = InFlightTracker()
        let transport = ConcurrentMockTransport { request in
            let sent = (request.url?.absoluteString ?? "") + (request.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? "")
            let goalID = sent.components(separatedBy: "idGoal=").dropFirst().first?.prefix { $0.isNumber } ?? ""
            tracker.begin()
            try await Task.sleep(for: .milliseconds(30))
            tracker.end()
            if goalID == "5" {
                throw URLError(.timedOut)
            }
            return (Data(#"{"nb_conversions":"\#(goalID)"}"#.utf8), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        let site = MatomoSite(id: 3, name: "Reports", mainURL: "https://reports.example.com", currency: "EUR")
        let goals = (1...9).map { MatomoGoal(id: $0, name: "Goal \($0)") }
        let vm = GoalsViewModel(
            appState: harness.appState,
            profileID: profile.id,
            site: site,
            snapshot: GoalsSnapshot(profileID: profile.id, siteID: 3, range: .preset(.today), goals: goals, overall: nil, fetchedAt: Date())
        )
        await vm.load()
        XCTAssertEqual(tracker.total, 9)
        XCTAssertLessThanOrEqual(tracker.maximum, GoalsViewModel.maxConcurrentRequests)
        XCTAssertGreaterThan(tracker.maximum, 1, "requests do run in parallel")
        XCTAssertEqual(vm.summaries[3]?.conversions, 3)
        XCTAssertEqual(vm.summaries.count, 8)
        XCTAssertEqual(vm.failedGoalIDs, [5])
        XCTAssertFalse(vm.isLoading)
    }

    @MainActor
    func testGoalsInDemoModeNeedNoNetwork() async throws {
        let transport = MockFormHTTPTransport { _ in
            XCTFail("Demo Mode must not hit the network")
            throw URLError(.notConnectedToInternet)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let alpenblog = SiteDashboardViewModel(
            appState: harness.appState,
            destination: SiteDestination(profileID: DemoDataProvider.demoProfileID, site: DemoDataProvider.sites[0])
        )
        await alpenblog.loadGoals()
        let goals = try XCTUnwrap(alpenblog.makeGoalsViewModel())
        await goals.load()
        XCTAssertEqual(goals.summaries.count, goals.goals.count)

        let atelier = SiteDashboardViewModel(
            appState: harness.appState,
            destination: SiteDestination(profileID: DemoDataProvider.demoProfileID, site: DemoDataProvider.sites[2])
        )
        await atelier.loadGoals()
        XCTAssertNil(atelier.makeGoalsViewModel())
    }

    // MARK: - Ecommerce

    nonisolated private static let shopOrders = #"{"nb_conversions":"4","revenue":"1300.5","items":"12","avg_order_revenue":"325.13","conversion_rate":"4%"}"#
    nonisolated private static let shopCarts = #"{"nb_conversions":3,"revenue":75.3,"items":5}"#

    /// Dashboard and shop answers; `nil` for the caller's own.
    nonisolated private static func shopAnswer(_ sent: String) -> Data {
        if sent.contains("idGoal=ecommerceOrder") { return Data(shopOrders.utf8) }
        if sent.contains("idGoal=ecommerceAbandonedCart") { return Data(shopCarts.utf8) }
        if sent.contains("Goals.getGoals") { return Data(#"{"1":{"idgoal":"1","name":"Signup"}}"#.utf8) }
        if sent.contains("Goals.get&") { return Data(#"{"nb_conversions":"7"}"#.utf8) }
        if sent.contains("VisitsSummary.get") {
            return Data((sent.contains("last") ? #"{"2026-12-21":{"nb_visits":5}}"# : #"{"nb_visits":5}"#).utf8)
        }
        return Data("[]".utf8)
    }

    @MainActor
    private func makeShopDashboard(_ appState: AppState, _ profile: ServerProfile, isEcommerce: Bool? = true) -> SiteDashboardViewModel {
        SiteDashboardViewModel(appState: appState, destination: SiteDestination(
            profileID: profile.id,
            site: MatomoSite(id: 3, name: "Shop", mainURL: "https://shop.example.com", currency: "CHF", isEcommerce: isEcommerce)
        ))
    }

    private func shopSnapshot(
        _ profileID: UUID, products: [ProductDimension: [ProductRow]] = [:], orders: Int = 2,
        fetchedAt: Date = Date(timeIntervalSince1970: 1_700_000_000)
    ) -> EcommerceSnapshot {
        EcommerceSnapshot(
            profileID: profileID, siteID: 3, range: .preset(.today), summary: EcommerceSummary(orders: orders, revenue: 20), products: products,
            fetchedAt: fetchedAt
        )
    }

    @MainActor
    func testEcommerceCardHiddenForNonShopSite() async throws {
        let recorder = RequestRecorder()
        let transport = MockFormHTTPTransport { request in
            let sent = Self.sent(request)
            recorder.record(sent)
            return (Self.shopAnswer(sent), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        for flag in [nil, false] {
            // Even a cached copy, from when the site was a shop, stays hidden.
            try harness.snapshotCache.saveEcommerce(shopSnapshot(profile.id))
            let vm = makeShopDashboard(harness.appState, profile, isEcommerce: flag)
            await vm.loadAll()
            XCTAssertNotNil(vm.snapshot)
            XCTAssertNil(vm.visibleEcommerce)
            XCTAssertNil(vm.makeEcommerceViewModel())
            XCTAssertFalse(recorder.urls.contains { $0.contains("ecommerce") }, "no request for a site that is no shop")
        }

        let shop = makeShopDashboard(harness.appState, profile)
        await shop.loadAll()
        XCTAssertEqual(shop.visibleEcommerce?.summary.orders, 4)
        XCTAssertEqual(shop.visibleEcommerce?.summary.abandonedCarts, 3)
        XCTAssertEqual(recorder.urls.filter { $0.contains("idGoal=ecommerce") }.count, 2)
        XCTAssertFalse(recorder.urls.contains { $0.contains("getItems") }, "product lists load when opened")
        XCTAssertEqual(harness.snapshotCache.loadEcommerce(profileID: profile.id, siteID: 3, range: .preset(.today))?.summary.orders, 4)
        shop.range = .preset(.last7)
        XCTAssertNil(shop.visibleEcommerce, "not the numbers of another range")
    }

    /// The overview opens a site without currency or shop flag; the cached site list knows both.
    @MainActor
    func testDashboardOpenedFromTheOverviewKnowsTheShopAndItsCurrency() async throws {
        let harness = makeHarness()
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        try harness.snapshotCache.saveSites([
            MatomoSite(id: 3, name: "Shop", mainURL: "https://shop.example.com", currency: "CHF", isEcommerce: true),
            MatomoSite(id: 4, name: "Second", mainURL: "", currency: "EUR", isEcommerce: true),
        ], for: profile.id)
        let vm = SiteDashboardViewModel(appState: harness.appState, destination: SiteDestination(
            profileID: profile.id, site: MatomoSite(id: 3, name: "Shop", mainURL: "https://shop.example.com")
        ))
        XCTAssertEqual(vm.site.isEcommerce, true)
        XCTAssertEqual(vm.site.currency, "CHF")
        vm.syncDestination(SiteDestination(profileID: profile.id, site: MatomoSite(id: 4, name: "Second", mainURL: "")))
        XCTAssertEqual(vm.site.isEcommerce, true)
        XCTAssertEqual(vm.site.currency, "EUR")
        vm.syncDestination(SiteDestination(
            profileID: DemoDataProvider.demoProfileID, site: MatomoSite(id: 1, name: "Alpenblog", mainURL: "https://alpenblog.ch")
        ))
        XCTAssertEqual(vm.site, DemoDataProvider.sites[0])
    }

    @MainActor
    func testEcommerceUnavailableDoesNotBreakDashboard() async throws {
        let recorder = RequestRecorder()
        let transport = MockFormHTTPTransport { request in
            let sent = Self.sent(request)
            recorder.record(sent)
            if sent.contains("idGoal=ecommerce") {
                return (Data(#"{"result":"error","message":"The plugin Ecommerce is not activated."}"#.utf8), 200)
            }
            return (Self.shopAnswer(sent), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        try harness.snapshotCache.saveEcommerce(shopSnapshot(profile.id))
        let vm = makeShopDashboard(harness.appState, profile)
        await vm.loadAll()
        XCTAssertNil(vm.visibleEcommerce, "no card, and nothing stale")
        XCTAssertNil(vm.errorMessage)
        XCTAssertEqual(vm.snapshot?.summary.visits, 5)
        XCTAssertEqual(vm.goals?.overall?.conversions, 7)
        XCTAssertNotNil(vm.availableSegments)
        XCTAssertTrue(recorder.urls.contains { $0.contains("API.getReportMetadata") }, "the cards after it still load")
    }

    @MainActor
    func testEcommerceStopsWithTheDashboardAndKeepsTheCachedCard() async throws {
        let lockout = #"{"result":"error","message":"Too many failed logins. Please wait."}"#
        let failures: [(String, @Sendable () throws -> (Data, Int))] = [
            ("401", { (Data(), 401) }),
            ("lockout", { (Data(lockout.utf8), 403) }),
            ("refused visits", { (Data(#"{"result":"error","message":"You can't access this resource"}"#.utf8), 200) }),
            ("offline", { throw URLError(.notConnectedToInternet) }),
        ]
        for (name, failure) in failures {
            let recorder = RequestRecorder()
            let transport = MockFormHTTPTransport { request in
                recorder.record(Self.sent(request))
                return try failure()
            }
            let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
            defer { harness.cleanup() }
            let profile = try makeReportsProfile(harness.appState)
            try harness.snapshotCache.saveEcommerce(shopSnapshot(profile.id))
            let vm = makeShopDashboard(harness.appState, profile)
            await vm.loadAll()
            XCTAssertFalse(recorder.urls.contains { $0.contains("ecommerce") }, name)
            XCTAssertEqual(vm.visibleEcommerce?.summary.orders, 2, name)
        }

        let harness = makeHarness(apiClient: MatomoAPIClient(transport: MockFormHTTPTransport { _ in
            XCTFail("no token, no request")
            return (Data(), 500)
        }))
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        try harness.tokenStore.deleteToken(for: profile.id)
        try harness.snapshotCache.saveEcommerce(shopSnapshot(profile.id))
        let vm = makeShopDashboard(harness.appState, profile)
        await vm.loadAll()
        XCTAssertEqual(vm.visibleEcommerce?.summary.orders, 2)
    }

    @MainActor
    func testProductListsLoadOnFirstSelectionAndFailAlone() async throws {
        let recorder = RequestRecorder()
        let transport = MockFormHTTPTransport { request in
            let sent = Self.sent(request)
            recorder.record(sent)
            if sent.contains("getItemsName") { return (Data(#"[{"label":"Map","revenue":"12.5","quantity":1,"orders":1}]"#.utf8), 200) }
            if sent.contains("getItemsSku") { throw URLError(.timedOut) }
            if sent.contains("getItemsCategory") {
                return (Data(#"{"result":"error","message":"The method is not available."}"#.utf8), 200)
            }
            return (Self.shopAnswer(sent), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        let sku = ProductRow(id: "OLD", label: "OLD", revenue: 9, quantity: 1, orders: 1)
        try harness.snapshotCache.saveEcommerce(shopSnapshot(profile.id, products: [.sku: [sku], .category: [sku]], fetchedAt: Date()))
        let dashboard = makeShopDashboard(harness.appState, profile)
        await dashboard.loadEcommerce()
        let shop = try XCTUnwrap(dashboard.makeEcommerceViewModel())
        XCTAssertFalse(recorder.urls.contains { $0.contains("getItems") })

        await shop.loadProducts(.name)
        await shop.loadProducts(.name)
        XCTAssertEqual(shop.list(.name).status, .loaded)
        XCTAssertEqual(shop.list(.name).rows.map(\.label), ["Map"])
        XCTAssertEqual(recorder.urls.filter { $0.contains("getItems") }.count, 1, "loaded once")

        await shop.loadProducts(.sku)
        guard case .failed = shop.list(.sku).status else { return XCTFail("\(shop.list(.sku).status)") }
        XCTAssertEqual(shop.list(.sku).rows, [sku], "the cached list stays")
        await shop.loadProducts(.category)
        XCTAssertEqual(shop.list(.category).status, .unavailable)
        XCTAssertEqual(shop.list(.category).rows, [])
        XCTAssertEqual(shop.list(.name).status, .loaded, "the other lists don't care")
        XCTAssertNil(shop.summaryMessage)

        let cached = try XCTUnwrap(harness.snapshotCache.loadEcommerce(profileID: profile.id, siteID: 3, range: .preset(.today)))
        XCTAssertEqual(cached.summary.orders, 4)
        XCTAssertEqual(cached.products[.name]?.map(\.label), ["Map"])
        XCTAssertEqual(cached.products[.sku], [sku])

        // Pull to refresh asks for the numbers and the list on screen; the others follow when selected again.
        recorder.reset()
        shop.dimension = .name
        await shop.refresh()
        XCTAssertEqual(recorder.urls.filter { $0.contains("idGoal=ecommerce") }.count, 2)
        XCTAssertEqual(recorder.urls.filter { $0.contains("getItems") }.count, 1)
    }

    /// After a refused token the refresh asks for nothing more.
    @MainActor
    func testEcommerceRefreshStopsAfterARefusedToken() async throws {
        let recorder = RequestRecorder()
        let transport = MockFormHTTPTransport { request in
            recorder.record(Self.sent(request))
            return (Data(), 401)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        let shop = EcommerceViewModel(
            appState: harness.appState, site: MatomoSite(id: 3, name: "Shop", mainURL: ""), snapshot: shopSnapshot(profile.id)
        )
        await shop.refresh()
        XCTAssertEqual(recorder.urls.count, 1)
        XCTAssertNotNil(shop.summaryMessage)
        XCTAssertEqual(shop.snapshot.summary.orders, 2)
    }

    /// Switching the list cancels its request; selected again, it loads.
    @MainActor
    func testCancelledProductListLoadsWhenSelectedAgain() async throws {
        let calls = LiveRequestCounter()
        let transport = ConcurrentMockTransport { _ in
            calls.increment()
            if calls.count == 1 { try await Task.sleep(for: .seconds(30)) }
            return (Data(#"[{"label":"Map","revenue":1}]"#.utf8), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        let shop = EcommerceViewModel(
            appState: harness.appState, site: MatomoSite(id: 3, name: "Shop", mainURL: ""), snapshot: shopSnapshot(profile.id, fetchedAt: Date())
        )
        let first = Task { await shop.loadProducts(.name) }
        let deadline = Date().addingTimeInterval(5)
        while calls.count == 0, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        first.cancel()
        // Selected again before the cancelled request has ended.
        await shop.loadProducts(.name)
        await first.value
        XCTAssertEqual(shop.list(.name).status, .loaded)
        XCTAssertEqual(shop.list(.name).rows.count, 1)
    }

    /// Nothing can be sold where the shop's numbers are refused: no product request, and the rows stay.
    @MainActor
    func testEcommerceRefreshStopsWhenTheNumbersAreUnavailable() async throws {
        let recorder = RequestRecorder()
        let transport = MockFormHTTPTransport { request in
            let sent = Self.sent(request)
            recorder.record(sent)
            return sent.contains("getItems")
                ? (Data(#"[{"label":"Map","revenue":1}]"#.utf8), 200)
                : (Data(#"{"result":"error","message":"The plugin Goals is not activated."}"#.utf8), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        let shop = EcommerceViewModel(
            appState: harness.appState, site: MatomoSite(id: 3, name: "Shop", mainURL: ""), snapshot: shopSnapshot(profile.id, fetchedAt: Date())
        )
        await shop.loadProducts(.name)
        recorder.reset()
        await shop.refresh()
        XCTAssertEqual(recorder.urls.count, 1)
        XCTAssertFalse(recorder.urls.contains { $0.contains("getItems") })
        XCTAssertEqual(shop.list(.name).rows.map(\.label), ["Map"])
        XCTAssertNotNil(shop.summaryMessage)
    }

    /// The dashboard refreshed its card while the screen was open.
    @MainActor
    func testSavingAProductListKeepsANewerCachedSummary() async throws {
        let transport = MockFormHTTPTransport { _ in (Data(#"[{"label":"Map","revenue":1}]"#.utf8), 200) }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        let opened = Date(timeIntervalSince1970: 1_700_000_000)
        let shop = EcommerceViewModel(
            appState: harness.appState, site: MatomoSite(id: 3, name: "Shop", mainURL: ""),
            snapshot: shopSnapshot(profile.id, fetchedAt: opened), nowProvider: { opened }
        )
        let newer = opened.addingTimeInterval(60)
        try harness.snapshotCache.saveEcommerce(shopSnapshot(profile.id, orders: 9, fetchedAt: newer))
        await shop.loadProducts(.name)
        let cached = try XCTUnwrap(harness.snapshotCache.loadEcommerce(profileID: profile.id, siteID: 3, range: .preset(.today)))
        XCTAssertEqual(cached.summary.orders, 9)
        XCTAssertEqual(cached.fetchedAt, newer)
        XCTAssertEqual(cached.products[.name]?.map(\.label), ["Map"])
    }

    /// Yesterday's rows go when a refresh brings today's numbers, even when their own request then fails.
    @MainActor
    func testRefreshOnANewDayDropsYesterdaysProducts() async throws {
        let mode = GoalsMode()
        let transport = MockFormHTTPTransport { request in
            let sent = Self.sent(request)
            guard sent.contains("getItems") else { return (Self.shopAnswer(sent), 200) }
            if mode.value == 1 { throw URLError(.timedOut) }
            return (Data(#"[{"label":"Map","revenue":1}]"#.utf8), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        let opened = Date(timeIntervalSince1970: 1_700_000_000)
        let days = GoalsMode()
        let shop = EcommerceViewModel(
            appState: harness.appState, site: MatomoSite(id: 3, name: "Shop", mainURL: ""),
            snapshot: shopSnapshot(profile.id, fetchedAt: opened),
            nowProvider: { opened.addingTimeInterval(Double(days.value) * 86_400) }
        )
        await shop.loadProducts(.name)
        await shop.loadProducts(.sku)
        mode.value = 1
        days.value = 1
        await shop.refresh()
        XCTAssertEqual(shop.snapshot.summary.orders, 4)
        XCTAssertEqual(shop.list(.name).rows, [])
        XCTAssertEqual(shop.list(.sku).rows, [])
    }

    /// The screen is open past midnight: a list chosen now brings today's numbers first.
    @MainActor
    func testAProductListChosenAfterMidnightRefreshesTheNumbersFirst() async throws {
        let recorder = RequestRecorder()
        let mode = GoalsMode()
        let transport = MockFormHTTPTransport { request in
            let sent = Self.sent(request)
            recorder.record(sent)
            if sent.contains("getItems") { return (Data(#"[{"label":"Map","revenue":1}]"#.utf8), 200) }
            if mode.value == 1 { throw URLError(.timedOut) }
            return (Self.shopAnswer(sent), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        let opened = Date(timeIntervalSince1970: 1_700_000_000)
        let days = GoalsMode()
        let shop = EcommerceViewModel(
            appState: harness.appState, site: MatomoSite(id: 3, name: "Shop", mainURL: ""),
            snapshot: shopSnapshot(profile.id, fetchedAt: opened),
            nowProvider: { opened.addingTimeInterval(Double(days.value) * 86_400) }
        )
        await shop.loadProducts(.name)
        XCTAssertFalse(recorder.urls.contains { $0.contains("idGoal=ecommerce") }, "the same day")

        // Without today's numbers there are no products of today either, not even by pulling.
        days.value = 1
        mode.value = 1
        recorder.reset()
        await shop.loadProducts(.sku)
        guard case .failed = shop.list(.sku).status else { return XCTFail("\(shop.list(.sku).status)") }
        XCTAssertEqual(shop.list(.sku).rows, [])
        XCTAssertNotNil(shop.summaryMessage)
        await shop.refresh()
        XCTAssertFalse(recorder.urls.contains { $0.contains("getItems") })
        XCTAssertEqual(shop.snapshot.summary.orders, 2)
        XCTAssertEqual(shop.list(.name).rows.map(\.label), ["Map"], "yesterday's, like the numbers above")

        mode.value = 0
        recorder.reset()
        await shop.loadProducts(.sku)
        let first = try XCTUnwrap(recorder.urls.first)
        XCTAssertTrue(first.contains("idGoal=ecommerce"))
        XCTAssertEqual(shop.snapshot.summary.orders, 4)
        XCTAssertEqual(shop.list(.sku).status, .loaded)
        XCTAssertEqual(shop.list(.name).status, .idle, "yesterday's list is gone")
        XCTAssertNil(shop.summaryMessage)

        recorder.reset()
        await shop.loadProducts(.name)
        XCTAssertEqual(recorder.urls.count, 1, "the numbers are today's by now")
    }

    /// The server's day is the site's: it ends while this device's goes on, and goes on while this device's ends.
    @MainActor
    func testTheShopChangesDayAtTheSitesMidnight() async throws {
        let recorder = RequestRecorder()
        let transport = MockFormHTTPTransport { request in
            let sent = Self.sent(request)
            recorder.record(sent)
            if sent.contains("getItems") { return (Data(#"[{"label":"Map","revenue":1}]"#.utf8), 200) }
            return (Self.shopAnswer(sent), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        let here = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_800_000_000))
        // Six hours towards Greenwich, so that the offset is one that Matomo has. East of here, midnight comes earlier.
        let offset = Double(TimeZone.current.secondsFromGMT(for: here)) / 3600
        let shift: Double = offset < 0 ? 6 : -6
        let zone = offset + shift
        let site = MatomoSite(id: 3, name: "Shop", mainURL: "", timezone: "UTC\(zone < 0 ? "" : "+")\(zone)")
        XCTAssertNotNil(site.timeZone)
        for (midnight, isNewDay) in [(here, false), (here.addingTimeInterval(-shift * 3600), true)] {
            let shop = EcommerceViewModel(
                appState: harness.appState, site: site,
                snapshot: shopSnapshot(profile.id, fetchedAt: midnight.addingTimeInterval(-60)),
                nowProvider: { midnight.addingTimeInterval(60) }
            )
            recorder.reset()
            await shop.loadProducts(.name)
            XCTAssertEqual(shop.list(.name).status, .loaded)
            XCTAssertEqual(recorder.urls.contains { $0.contains("idGoal=ecommerce") }, isNewDay)
            XCTAssertEqual(shop.snapshot.summary.orders, isNewDay ? 4 : 2)
        }
    }

    /// Demo numbers depend on the day, too.
    @MainActor
    func testDemoShopChangesDayAsAWhole() async throws {
        let harness = makeHarness()
        defer { harness.cleanup() }
        harness.appState.enterDemoMode()
        let site = try XCTUnwrap(DemoDataProvider.sites.first { $0.isEcommerce == true })
        let opened = Date(timeIntervalSince1970: 1_765_983_600)
        let days = GoalsMode()
        let snapshot = try XCTUnwrap(DemoDataProvider.ecommerceSnapshot(siteID: site.id, range: .preset(.today), now: opened))
        let shop = EcommerceViewModel(
            appState: harness.appState, site: site, snapshot: snapshot,
            nowProvider: { opened.addingTimeInterval(Double(days.value) * 86_400) }
        )
        await shop.loadProducts(.name)
        days.value = 1
        await shop.loadProducts(.sku)
        XCTAssertEqual(shop.snapshot.fetchedAt, opened.addingTimeInterval(86_400))
        XCTAssertEqual(shop.list(.sku).status, .loaded)
        XCTAssertEqual(shop.list(.name).status, .idle)
    }

    // MARK: - Shop flag of the site list

    /// Answers the overview, the site list (`list`, or a failure when nil) and a shop's dashboard.
    private func siteListTransport(
        _ recorder: RequestRecorder, list: String?, blocked: Bool = false, delay: Duration = .zero
    ) -> ConcurrentMockTransport {
        ConcurrentMockTransport { request in
            let sent = Self.sent(request)
            recorder.record(sent)
            if blocked { return (Data(), 401) }
            if sent.contains("MultiSites.getAll") {
                return (Data(#"[{"idsite":3,"label":"Shop","main_url":"https://shop.example.com","nb_visits":5}]"#.utf8), 200)
            }
            if sent.contains("getSitesWithAtLeastViewAccess") {
                try await Task.sleep(for: delay)
                guard let list else { throw URLError(.timedOut) }
                return (Data(list.utf8), 200)
            }
            return (Self.shopAnswer(sent), 200)
        }
    }

    nonisolated private static let shopList = #"[{"idsite":3,"name":"Shop","main_url":"https://shop.example.com","ecommerce":1}]"#

    private func listRequests(_ recorder: RequestRecorder) -> Int {
        recorder.urls.filter { $0.contains("getSitesWithAtLeastViewAccess") }.count
    }

    @MainActor
    private func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(30)
        while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(5)) }
        return condition()
    }

    /// Time for a request that must not come.
    @MainActor private func settle() async { try? await Task.sleep(for: .milliseconds(80)) }

    @MainActor
    func testOverviewAsksForTheSiteListOnceWhenAShopFlagIsMissing() async throws {
        let recorder = RequestRecorder()
        // The second site stays without a flag, so only the once-per-launch guard ends the asking.
        let transport = siteListTransport(recorder, list: #"[{"idsite":3,"name":"Shop","main_url":"https://shop.example.com","ecommerce":1},{"idsite":4,"name":"New"}]"#)
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        // As 1.1 wrote it.
        try harness.snapshotCache.saveSites(
            [MatomoSite(id: 3, name: "Shop", mainURL: "", currency: "CHF", timezone: "UTC")], for: profile.id
        )
        let overview = OverviewViewModel(appState: harness.appState)
        await overview.load()
        let isSaved = await eventually { harness.snapshotCache.loadSites(for: profile.id).first?.isEcommerce == true }
        XCTAssertTrue(isSaved)
        let sites = harness.snapshotCache.loadSites(for: profile.id)
        XCTAssertEqual(sites.first?.currency, "CHF", "known values stay")
        XCTAssertEqual(sites.first?.timezone, "UTC")
        XCTAssertEqual(sites.map(\.id), [3, 4])
        await overview.load(forceRefresh: true)
        let dashboard = makeShopDashboard(harness.appState, profile, isEcommerce: nil)
        await dashboard.loadAll()
        await settle()
        XCTAssertEqual(listRequests(recorder), 1, "once per launch, whoever asks")
    }

    @MainActor
    func testSiteListIsAskedForAgainOnlyWhenItIsAWeekOld() async throws {
        let recorder = RequestRecorder()
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: siteListTransport(recorder, list: Self.shopList)))
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        try harness.snapshotCache.saveSites([MatomoSite(id: 3, name: "Shop", mainURL: "", isEcommerce: false)], for: profile.id)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        for day in [0, 6] {
            await OverviewViewModel(appState: harness.appState, nowProvider: { start.addingTimeInterval(Double(day) * 86_400) }).load()
            await settle()
            XCTAssertEqual(listRequests(recorder), 0, "all flags known, day \(day)")
        }
        await OverviewViewModel(appState: harness.appState, nowProvider: { start.addingTimeInterval(8 * 86_400) }).load()
        let becameAShop = await eventually { harness.snapshotCache.loadSites(for: profile.id).first?.isEcommerce == true }
        XCTAssertTrue(becameAShop)
        XCTAssertEqual(listRequests(recorder), 1)
    }

    @MainActor
    func testSiteListIsNotAskedForWhenBlockedOrInDemoMode() async throws {
        let recorder = RequestRecorder()
        let harness = makeHarness(
            apiClient: MatomoAPIClient(transport: siteListTransport(recorder, list: Self.shopList, blocked: true))
        )
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        await OverviewViewModel(appState: harness.appState).load()
        await makeShopDashboard(harness.appState, profile, isEcommerce: nil).loadAll()
        await settle()
        XCTAssertFalse(recorder.urls.isEmpty)
        XCTAssertEqual(listRequests(recorder), 0)

        recorder.reset()
        harness.appState.enterDemoMode()
        await OverviewViewModel(appState: harness.appState).load()
        await SiteDashboardViewModel(
            appState: harness.appState,
            destination: SiteDestination(profileID: DemoDataProvider.demoProfileID, site: DemoDataProvider.sites[0])
        ).loadAll()
        await settle()
        XCTAssertEqual(recorder.urls, [])
    }

    /// Opened by a link: no overview has loaded. The card appears without opening the site again, also for a
    /// site that was no shop when the old list was written.
    @MainActor
    func testOpenDashboardShowsTheCardWhenTheSiteListArrives() async throws {
        for flag in [nil, false] {
            let recorder = RequestRecorder()
            let transport = siteListTransport(recorder, list: Self.shopList, delay: .milliseconds(600))
            let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
            defer { harness.cleanup() }
            let profile = try makeReportsProfile(harness.appState)
            // The second site has no flag, which makes the list incomplete in both cases.
            try harness.snapshotCache.saveSites([
                MatomoSite(id: 3, name: "Shop", mainURL: "", currency: "CHF", isEcommerce: flag), MatomoSite(id: 4, name: "B", mainURL: ""),
            ], for: profile.id)
            let vm = makeShopDashboard(harness.appState, profile, isEcommerce: flag)
            let loading = Task { await vm.loadAll() }
            let isLoaded = await eventually { vm.snapshot != nil && self.listRequests(recorder) == 1 }
            XCTAssertTrue(isLoaded)
            XCTAssertNil(vm.visibleEcommerce)
            await loading.value
            XCTAssertEqual(vm.visibleEcommerce?.summary.orders, 4)
            XCTAssertEqual(vm.site.currency, "CHF")
            XCTAssertEqual(recorder.urls.filter { $0.contains("idGoal=ecommerceOrder") }.count, 1)
            XCTAssertEqual(listRequests(recorder), 1)
        }
    }

    /// The overview asked, and its view was left before the answer.
    @MainActor
    func testDashboardJoinsTheSiteListRequestOfTheOverview() async throws {
        let recorder = RequestRecorder()
        let transport = siteListTransport(recorder, list: Self.shopList, delay: .milliseconds(600))
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        let overview = Task { await OverviewViewModel(appState: harness.appState).load() }
        let isAsked = await eventually { self.listRequests(recorder) == 1 }
        XCTAssertTrue(isAsked)
        overview.cancel()
        let vm = makeShopDashboard(harness.appState, profile, isEcommerce: nil)
        await vm.loadAll()
        XCTAssertEqual(vm.visibleEcommerce?.summary.orders, 4)
        XCTAssertEqual(listRequests(recorder), 1)
    }

    @MainActor
    func testFailedSiteListRequestLeavesTheDashboardAlone() async throws {
        let recorder = RequestRecorder()
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: siteListTransport(recorder, list: nil)))
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        let sites = [MatomoSite(id: 3, name: "Shop", mainURL: "https://shop.example.com", currency: "CHF")]
        try harness.snapshotCache.saveSites(sites, for: profile.id)
        let vm = makeShopDashboard(harness.appState, profile, isEcommerce: nil)
        await vm.loadAll()
        await vm.loadAll(forceRefresh: true)
        XCTAssertEqual(listRequests(recorder), 1, "not repeated in this launch")
        XCTAssertNil(vm.errorMessage)
        XCTAssertNil(harness.appState.lastRedactedDiagnostic)
        XCTAssertFalse(vm.isShowingStaleData)
        XCTAssertEqual(vm.snapshot?.summary.visits, 5)
        XCTAssertNotNil(vm.goals)
        XCTAssertNil(vm.visibleEcommerce)
        XCTAssertEqual(harness.snapshotCache.loadSites(for: profile.id), sites)
    }

    /// The site list of the old address or token must not replace the one saved with the edit.
    @MainActor
    func testSiteListAskedForBeforeAServerEditIsDroppedAndAskedForAgain() async throws {
        for change in ["address", "token", "name"] {
            let recorder = RequestRecorder()
            let state = GoalsMode()  // 2: released
            let transport = ConcurrentMockTransport { request in
                recorder.record(Self.sent(request))
                while state.value != 2 { try await Task.sleep(for: .milliseconds(5)) }
                return (Data(Self.shopList.utf8), 200)
            }
            let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
            defer { harness.cleanup() }
            let profile = try makeReportsProfile(harness.appState)
            let old = try XCTUnwrap(harness.appState.checkSiteList(of: profile.id, now: Date()))
            let isAsked = await eventually { self.listRequests(recorder) == 1 }
            XCTAssertTrue(isAsked)

            let sites = [MatomoSite(id: 7, name: "New", mainURL: "https://new.example.com")]
            switch change {
            case "address":
                try harness.appState.saveProfile(edited(profile, address: "https://moved.example.com"), token: "reports-tok", discoveredSites: sites)
            case "token":
                try harness.appState.saveProfile(profile, token: "new-tok", discoveredSites: sites)
            default:
                try harness.appState.saveProfile(edited(profile, name: "Renamed"), token: "", discoveredSites: sites)
            }
            state.value = 2
            await old.value
            let ids = harness.snapshotCache.loadSites(for: profile.id).map(\.id)
            XCTAssertEqual(ids, change == "name" ? [7, 3] : [7], change)

            let again = try XCTUnwrap(harness.appState.checkSiteList(of: profile.id, now: Date()), change)
            await again.value
            XCTAssertEqual(listRequests(recorder), 2, change)
            XCTAssertEqual(harness.snapshotCache.loadSites(for: profile.id).map(\.id), [7, 3], change)
        }
    }

    @MainActor
    func testEcommerceInDemoModeNeedsNoNetwork() async throws {
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: MockFormHTTPTransport { _ in
            XCTFail("Demo Mode must not hit the network")
            throw URLError(.notConnectedToInternet)
        }))
        defer { harness.cleanup() }
        let dashboard = SiteDashboardViewModel(
            appState: harness.appState,
            destination: SiteDestination(profileID: DemoDataProvider.demoProfileID, site: DemoDataProvider.sites[0])
        )
        await dashboard.loadAll()
        let shop = try XCTUnwrap(dashboard.makeEcommerceViewModel())
        for dimension in ProductDimension.allCases {
            await shop.loadProducts(dimension)
            XCTAssertEqual(shop.list(dimension).status, .loaded)
            XCTAssertFalse(shop.list(dimension).rows.isEmpty)
        }
        await shop.refresh()
        let docs = SiteDashboardViewModel(
            appState: harness.appState,
            destination: SiteDestination(profileID: DemoDataProvider.demoProfileID, site: DemoDataProvider.sites[1])
        )
        await docs.loadAll()
        XCTAssertNil(docs.visibleEcommerce)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: harness.containerURL.appendingPathComponent("snapshots-v\(SnapshotCache.schemaVersion)").path
        ), "nothing is cached")
    }

    // MARK: - Site search and custom dimensions

    /// Built from Matomo's public source (5.x-dev): one dimension per scope, next to an AI report.
    nonisolated private static let dimensionMetadata = #"""
    [{"module":"AIAgents","action":"get","name":"AI Agents Overview","metrics":{"nb_visits_ai_agent":"AI Agent Visits"}},
     {"module":"CustomDimensions","action":"getCustomDimension","name":"Plan","dimension":"Plan",
      "metrics":{"nb_visits":"Visits","nb_actions":"Actions"},"parameters":{"idDimension":"1"}},
     {"module":"CustomDimensions","action":"getCustomDimension","name":"Author","dimension":"Author",
      "metrics":{"nb_hits":"Actions","nb_visits":"Unique Actions"},"parameters":{"idDimension":"2"}}]
    """#

    @MainActor
    private func catalogCard(_ dashboard: SiteDashboardViewModel) -> ReportsCatalogCard {
        ReportsCatalogCard(
            destination: SiteDestination(profileID: dashboard.profileID, site: dashboard.site),
            extraGroups: [(.custom, dashboard.serverDescriptors)]
        )
    }

    private static let builtInGroups: [BreakdownDescriptor.Group] = [.pages, .acquisition, .audience, .events]

    @MainActor
    func testCatalogShowsCustomDimensionGroupOnlyWhenServerHasOne() async throws {
        let recorder = RequestRecorder()
        let transport = MockFormHTTPTransport { request in
            let sent = Self.sent(request)
            recorder.record(sent)
            if sent.contains("API.getReportMetadata") {
                return (Data((sent.contains("idSites=3") ? Self.dimensionMetadata : Self.aiMetadata).utf8), 200)
            }
            return (Self.moversAnswer(sent), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let vm = makeAIDashboard(harness.appState, try makeReportsProfile(harness.appState))
        XCTAssertEqual(catalogCard(vm).groups.map(\.group), Self.builtInGroups)

        await vm.loadAll()
        let groups = catalogCard(vm).groups
        XCTAssertEqual(groups.map(\.group), Self.builtInGroups + [.custom], "after the built-in groups")
        XCTAssertEqual(groups.last?.descriptors.map(\.title), ["Plan", "Author"])
        XCTAssertEqual(groups.last?.descriptors.map(\.extraParams), [["idDimension": "1"], ["idDimension": "2"]])
        XCTAssertFalse(recorder.urls.contains { $0.contains("getCustomDimension") }, "the lists load when opened")

        // The group stays while another range loads; another site never shows it.
        vm.range = .preset(.last7)
        XCTAssertEqual(vm.serverDescriptors.count, 2)
        vm.selectSite(MatomoSite(id: 4, name: "Other", mainURL: "https://other.example.com"))
        XCTAssertEqual(vm.serverDescriptors, [])
        await vm.loadAll()
        XCTAssertEqual(catalogCard(vm).groups.map(\.group), Self.builtInGroups)
        XCTAssertNil(vm.errorMessage)
    }

    /// The AI card and the custom dimensions live on the same answer.
    @MainActor
    func testCustomDimensionsAndTheAICardShareOneMetadataRequest() async throws {
        let recorder = RequestRecorder()
        let transport = ConcurrentMockTransport { request in
            let sent = Self.sent(request)
            if sent.contains("API.getReportMetadata") {
                recorder.record(sent)
                try await Task.sleep(for: .milliseconds(50))
                return (Data(Self.dimensionMetadata.utf8), 200)
            }
            if sent.contains("AIAgents.get") { return (Data(#"{"nb_visits_ai_agent":8}"#.utf8), 200) }
            return (Self.moversAnswer(sent), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let clock = GoalsMode()  // hours since the first load
        let start = Date()
        let vm = makeAIDashboard(
            harness.appState, try makeReportsProfile(harness.appState), now: { start.addingTimeInterval(Double(clock.value) * 3_600) }
        )
        await vm.loadAll()
        XCTAssertEqual(vm.serverDescriptors.count, 2)
        XCTAssertEqual(vm.visibleAIAssistants?.tiles.map(\.value), [8])
        XCTAssertEqual(recorder.urls.count, 1, "both ask at the same moment")

        vm.range = .preset(.last7)
        clock.value = 23
        await vm.loadAll()
        XCTAssertEqual(recorder.urls.count, 1, "one request per site and day")
        clock.value = 25
        await vm.loadAll()
        XCTAssertEqual(recorder.urls.count, 2)
        await vm.loadAll(forceRefresh: true)
        XCTAssertEqual(recorder.urls.count, 3, "a pull to refresh asks once, too")
    }

    @MainActor
    func testCachedCustomDimensionsShowWithoutARequestWhenTheServerIsBlocked() async throws {
        let failures: [(String, @Sendable () throws -> (Data, Int))] = [
            ("no token", { (Data("[]".utf8), 200) }),
            ("refused token", { (Data(#"{"result":"error","message":"Unable to authenticate with the provided token."}"#.utf8), 200) }),
            ("lockout", { (Data(#"{"result":"error","message":"Too many failed logins. Please wait and try logging in again later."}"#.utf8), 403) }),
            ("refused visits", { (Data(#"{"result":"error","message":"You can't access this resource as it requires 'view' access."}"#.utf8), 200) }),
            ("unreachable", { throw URLError(.cannotConnectToHost) }),
        ]
        for (name, failure) in failures {
            let recorder = RequestRecorder()
            let transport = MockFormHTTPTransport { request in
                recorder.record(Self.sent(request))
                return try failure()
            }
            let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
            defer { harness.cleanup() }
            let profile = try makeReportsProfile(harness.appState)
            if name == "no token" { try harness.tokenStore.deleteToken(for: profile.id) }
            let reports = try JSONDecoder().decode([ReportMetadata].self, from: Data(Self.dimensionMetadata.utf8))
            try harness.snapshotCache.saveReportMetadata(
                ReportMetadataSnapshot(reports: reports, fetchedAt: Date().addingTimeInterval(-3 * 86_400)), profileID: profile.id, siteID: 3
            )
            let vm = makeAIDashboard(harness.appState, profile)
            await vm.loadAll()
            XCTAssertFalse(recorder.urls.contains { $0.contains("API.getReportMetadata") }, name)
            XCTAssertEqual(vm.serverDescriptors.map(\.title), ["Plan", "Author"], name)
        }
    }

    @MainActor
    func testFailedMetadataRequestLeavesMoreReportsAsItIs() async throws {
        let mode = GoalsMode()  // 0: times out, 1: refused, 2: answers
        let transport = MockFormHTTPTransport { request in
            let sent = Self.sent(request)
            guard sent.contains("API.getReportMetadata") else { return (Self.moversAnswer(sent), 200) }
            switch mode.value {
            case 0: throw URLError(.timedOut)
            case 1: return (Data(#"{"result":"error","message":"No permission."}"#.utf8), 200)
            default: return (Data(Self.dimensionMetadata.utf8), 200)
            }
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let vm = makeAIDashboard(harness.appState, try makeReportsProfile(harness.appState))
        for failure in [0, 1] {
            mode.value = failure
            await vm.loadAll()
            XCTAssertEqual(catalogCard(vm).groups.map(\.group), Self.builtInGroups)
            XCTAssertNil(vm.errorMessage)
            XCTAssertFalse(vm.isShowingStaleData)
        }
        mode.value = 2
        await vm.loadAll()
        XCTAssertEqual(vm.serverDescriptors.count, 2)
        mode.value = 0
        await vm.loadAll(forceRefresh: true)
        XCTAssertEqual(vm.serverDescriptors.count, 2, "a known group stays")
        XCTAssertNil(vm.errorMessage)
    }

    /// Site search off, or a dimension deactivated since the list was cached: only that entry says so.
    @MainActor
    func testRefusedCatalogEntryAffectsOnlyItself() async throws {
        let transport = MockFormHTTPTransport { request in
            let sent = Self.sent(request)
            if sent.contains("API.getReportMetadata") { return (Data(Self.dimensionMetadata.utf8), 200) }
            if sent.contains("getSiteSearchNoResultKeywords") { return (Data("[]".utf8), 200) }
            if sent.contains("getSiteSearchKeywords") || sent.contains("idDimension=1") {
                return (Data(#"{"result":"error","message":"This dimension is not active."}"#.utf8), 200)
            }
            if sent.contains("idDimension=2") { return (Data(#"[{"label":"Anna","nb_visits":3}]"#.utf8), 200) }
            return (Self.moversAnswer(sent), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let vm = makeAIDashboard(harness.appState, try makeReportsProfile(harness.appState))
        await vm.loadAll()
        func open(_ descriptor: BreakdownDescriptor?) async throws -> BreakdownViewModel {
            let report = vm.makeBreakdownViewModel(for: try XCTUnwrap(descriptor))
            await report.load()
            return report
        }
        let keywords = try await open(BreakdownCatalog.descriptor(id: "search.keywords"))
        XCTAssertEqual(keywords.status, .unavailable)
        let noResults = try await open(BreakdownCatalog.descriptor(id: "search.noresults"))
        XCTAssertEqual(noResults.status, .loaded)
        XCTAssertEqual(noResults.rows, [])
        let inactive = try await open(vm.serverDescriptors.first)
        XCTAssertEqual(inactive.status, .unavailable)
        let active = try await open(vm.serverDescriptors.last)
        XCTAssertEqual(active.rows.map(\.label), ["Anna"])
        XCTAssertNil(vm.errorMessage)
    }

    /// An answer that arrives after its server was edited or deleted, or its site left, is not used.
    @MainActor
    func testLateMetadataIsDroppedWhenItsServerOrSiteIsGone() async throws {
        for change in ["address", "token", "deleted", "site"] {
            let state = GoalsMode()  // 1: waiting, 2: released
            let transport = ConcurrentMockTransport { _ in
                state.value = 1
                while state.value != 2 { try await Task.sleep(for: .milliseconds(5)) }
                return (Data(Self.dimensionMetadata.utf8), 200)
            }
            let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
            defer { harness.cleanup() }
            let profile = try makeReportsProfile(harness.appState)
            let vm = makeAIDashboard(harness.appState, profile)
            let loading = Task { await vm.loadServerDescriptors() }
            let deadline = Date().addingTimeInterval(5)
            while state.value == 0, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
            switch change {
            case "address":
                try harness.appState.saveProfile(edited(profile, address: "https://moved.example.com"), token: "reports-tok", discoveredSites: [])
            case "token":
                try harness.appState.saveProfile(profile, token: "new-tok", discoveredSites: [])
            case "deleted":
                try harness.appState.deleteProfile(profile.id)
            default:
                vm.selectSite(MatomoSite(id: 4, name: "Other", mainURL: "https://other.example.com"))
            }
            state.value = 2
            await loading.value
            XCTAssertEqual(vm.serverDescriptors, [], change)
            let cached = harness.snapshotCache.loadStaleReportMetadata(profileID: profile.id, siteID: 3)
            XCTAssertEqual(cached != nil, change == "site", change)
        }
    }

    private func edited(_ profile: ServerProfile, name: String? = nil, address: String? = nil) -> ServerProfile {
        ServerProfile(
            id: profile.id, name: name ?? profile.name, baseURL: address.flatMap(URL.init) ?? profile.baseURL,
            authStyle: profile.authStyle, allowInsecureHTTP: profile.allowInsecureHTTP, createdAt: profile.createdAt
        )
    }

    /// The dashboard was left while its segments loaded.
    @MainActor
    func testACancelledDashboardLoadDoesNotAskForTheReportList() async throws {
        let recorder = RequestRecorder()
        let transport = ConcurrentMockTransport { request in
            let sent = Self.sent(request)
            recorder.record(sent)
            if sent.contains("SegmentEditor.getAll") { try await Task.sleep(for: .seconds(60)) }
            if sent.contains("API.getReportMetadata") { return (Data(Self.dimensionMetadata.utf8), 200) }
            return (Self.moversAnswer(sent), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let vm = makeAIDashboard(harness.appState, try makeReportsProfile(harness.appState))
        let loading = Task { await vm.loadAll() }
        let isWaiting = await eventually { recorder.urls.contains { $0.contains("SegmentEditor.getAll") } }
        XCTAssertTrue(isWaiting)
        loading.cancel()
        await loading.value
        await settle()
        XCTAssertFalse(recorder.urls.contains { $0.contains("API.getReportMetadata") })
    }

    @MainActor
    func testACancelledCallerLeavesTheSharedReportListToTheOther() async throws {
        let recorder = RequestRecorder()
        let state = GoalsMode()  // 2: released
        let transport = ConcurrentMockTransport { request in
            recorder.record(Self.sent(request))
            while state.value != 2 { try await Task.sleep(for: .milliseconds(5)) }
            return (Data(Self.dimensionMetadata.utf8), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let appState = harness.appState
        let profile = try makeReportsProfile(appState)
        func ask() -> Task<Int?, Never> {
            Task {
                let answer = await appState.reportList(
                    profile: profile, token: "reports-tok", siteID: 3, forceRefresh: false, now: Date.init
                )
                guard case let .current(reports)? = answer else { return nil }
                return reports.count
            }
        }
        let first = ask()
        let isAsked = await eventually { recorder.urls.count == 1 }
        XCTAssertTrue(isAsked)
        let second = ask()
        await settle()
        first.cancel()
        await settle()
        state.value = 2
        let count = await second.value
        XCTAssertEqual(count, 3)
        XCTAssertEqual(recorder.urls.count, 1)
        XCTAssertNotNil(harness.snapshotCache.loadStaleReportMetadata(profileID: profile.id, siteID: 3))
    }

    /// Another address or token can mean another Matomo, or other rights: its lists start anew.
    @MainActor
    func testEditingAServersAddressOrTokenDropsItsReportLists() async throws {
        for change in ["address", "token", "name", "no new token"] {
            let harness = makeHarness(apiClient: MatomoAPIClient(transport: MockFormHTTPTransport { _ in
                (Data(Self.dimensionMetadata.utf8), 200)
            }))
            defer { harness.cleanup() }
            let profile = try makeReportsProfile(harness.appState)
            let vm = makeAIDashboard(harness.appState, profile)
            await vm.loadServerDescriptors()
            XCTAssertEqual(vm.serverDescriptors.count, 2, change)
            let snapshot = try XCTUnwrap(harness.snapshotCache.loadStaleReportMetadata(profileID: profile.id, siteID: 3))
            let other = UUID()
            try harness.snapshotCache.saveReportMetadata(snapshot, profileID: profile.id, siteID: 4)
            try harness.snapshotCache.saveReportMetadata(snapshot, profileID: other, siteID: 3)
            try harness.snapshotCache.saveWidgetGoals(WidgetGoalsSnapshot(
                profileID: profile.id, siteID: 3, conversionsToday: 0, fetchedAt: Date(), isUnavailable: true
            ))

            switch change {
            case "address":
                try harness.appState.saveProfile(edited(profile, address: "https://moved.example.com"), token: "reports-tok", discoveredSites: [])
            case "token":
                try harness.appState.saveProfile(profile, token: "new-tok", discoveredSites: [])
            case "name":
                try harness.appState.saveProfile(edited(profile, name: "Renamed"), token: " reports-tok ", discoveredSites: [])
            default:
                try harness.appState.saveProfile(profile, token: "", discoveredSites: [])
            }
            let isKept = change == "name" || change == "no new token"
            XCTAssertEqual(vm.serverDescriptors.count, isKept ? 2 : 0, change)
            for siteID in [3, 4] {
                let cached = harness.snapshotCache.loadStaleReportMetadata(profileID: profile.id, siteID: siteID)
                XCTAssertEqual(cached != nil, isKept, "\(change), site \(siteID)")
            }
            XCTAssertEqual(harness.snapshotCache.loadWidgetGoals(profileID: profile.id, siteID: 3) != nil, isKept, change)
            XCTAssertNotNil(harness.snapshotCache.loadStaleReportMetadata(profileID: other, siteID: 3), change)
            await vm.loadServerDescriptors()
            XCTAssertEqual(vm.serverDescriptors.count, 2, "asked again: \(change)")
        }
    }

    @MainActor
    func testDemoModeShowsCustomDimensionsOnOneSite() async throws {
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: MockFormHTTPTransport { _ in
            XCTFail("no network in Demo Mode")
            return (Data(), 500)
        }))
        defer { harness.cleanup() }
        harness.appState.enterDemoMode()
        var counts: [Int] = []
        for site in DemoDataProvider.sites {
            let vm = SiteDashboardViewModel(
                appState: harness.appState, destination: SiteDestination(profileID: DemoDataProvider.demoProfileID, site: site)
            )
            await vm.loadAll()
            counts.append(vm.serverDescriptors.count)
            for descriptor in vm.serverDescriptors {
                let report = vm.makeBreakdownViewModel(for: descriptor)
                await report.load()
                XCTAssertFalse(report.rows.isEmpty, descriptor.id)
            }
        }
        XCTAssertEqual(counts, [2, 0, 0])
    }

    // MARK: - AI traffic

    /// What a mocked request sent: URL and body together, whatever the auth style.
    nonisolated private static func sent(_ request: URLRequest) -> String {
        (request.url?.absoluteString ?? "") + "&" + (request.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? "")
    }

    /// Built from Matomo's public source (5.x-dev), not captured from a server.
    nonisolated private static let aiMetadata = #"""
    [{"module":"Actions","action":"getPageUrls","name":"Page URLs","dimension":"Page URL","metrics":{"nb_hits":"Pageviews"}},
     {"module":"VisitsSummary","action":"get","name":"Visits Summary","metrics":{"nb_visits":"Visits"}},
     {"module":"AIAgents","action":"get","name":"AI Agents Overview",
      "metrics":{"nb_visits_ai_agent":"AI Agent Visits","nb_visits_human":"Human Visits","nb_actions_ai_agent":"AI Agent Actions",
                 "nb_actions_human":"Human Actions","max_actions_ai_agent":"Max. AI Agent Actions"},
      "processedMetrics":{"avg_time_on_site_ai_agent":"Avg. Duration of an AI Agent Visit (in sec)","bounce_rate_ai_agent":"AI Agent Bounce Rate"}},
     {"module":"BotTracking","action":"get","name":"AI Chatbots Overview",
      "metrics":{"BotTracking_AIChatbotsRequests":"Requests","BotTracking_AIChatbotsAcquiredVisits":"Acquired visits",
                 "BotTracking_AIChatbotsNotFoundRequests":"Not found requests"},
      "processedMetrics":{"BotTracking_AIChatbotsClickThroughRate":"Click-through rate"}},
     {"module":"BotTracking","action":"getMore","name":"More totals","metrics":{"requests":"More requests"}},
     {"module":"BotTracking","action":"getAIChatbotRequests","name":"AI Chatbots","dimension":"AI Chatbot Name",
      "metrics":{"document_requests":"Document requests","requests":"Requests"},"parameters":{"kind":"chat"}},
     {"module":"BotTracking","action":"getAIChatbotContentPages","name":"Pages","dimension":"Page URL","metrics":{"requests":"Requests"},
      "processedMetrics":{"avg_response_size":"Avg. response size"}}]
    """#

    nonisolated private static let agentTotals = #"""
    {"nb_visits_ai_agent":1200,"nb_visits_human":90000,"nb_actions_ai_agent":"3100","nb_actions_human":1,"max_actions_ai_agent":44,
     "avg_time_on_site_ai_agent":77,"bounce_rate_ai_agent":"48%"}
    """#

    /// Answers the AI requests of `aiMetadata` and records them.
    private func aiTransport(_ recorder: RequestRecorder, botTotals: String) -> MockFormHTTPTransport {
        MockFormHTTPTransport { request in
            let sent = Self.sent(request)
            recorder.record(sent)
            if sent.contains("API.getReportMetadata") { return (Data(Self.aiMetadata.utf8), 200) }
            if sent.contains("method=AIAgents.get") { return (Data(Self.agentTotals.utf8), 200) }
            if sent.contains("method=BotTracking.get") { return (Data(botTotals.utf8), 200) }
            return (Data("[]".utf8), 200)
        }
    }

    @MainActor
    private func makeAIDashboard(
        _ appState: AppState, _ profile: ServerProfile, now: @escaping @Sendable () -> Date = Date.init
    ) -> SiteDashboardViewModel {
        SiteDashboardViewModel(
            appState: appState,
            destination: SiteDestination(
                profileID: profile.id, site: MatomoSite(id: 3, name: "Reports", mainURL: "https://reports.example.com")
            ),
            nowProvider: now
        )
    }

    @MainActor
    func testAICardHiddenWhenServerHasNoAIReports() async throws {
        let recorder = RequestRecorder()
        let transport = MockFormHTTPTransport { request in
            recorder.record(Self.sent(request))
            return (Data(#"""
            [{"module":"Actions","action":"getPageUrls","name":"Page URLs","dimension":"Page URL","metrics":{"nb_hits":"Pageviews"}},
             {"module":"VisitsSummary","action":"get","name":"Visits Summary","metrics":{"nb_visits":"Visits"}}]
            """#.utf8), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let vm = makeAIDashboard(harness.appState, try makeReportsProfile(harness.appState))

        await vm.loadAIAssistants()
        XCTAssertNil(vm.visibleAIAssistants, "no card")
        XCTAssertEqual(vm.aiAssistants?.totals, [])
        XCTAssertEqual(vm.aiAssistants?.descriptors, [])
        XCTAssertNil(vm.errorMessage)
        XCTAssertEqual(recorder.urls.count, 1, "only the metadata request")

        await vm.loadAIAssistants()
        XCTAssertEqual(recorder.urls.count, 1, "the report list is reused for 24 hours")
    }

    @MainActor
    func testAICardShowsTotalsAndReportsFromMetadata() async throws {
        let recorder = RequestRecorder()
        let transport = aiTransport(recorder, botTotals: #"""
        {"BotTracking_AIChatbotsRequests":340,"BotTracking_AIChatbotsAcquiredVisits":"17","BotTracking_AIChatbotsNotFoundRequests":5,
         "BotTracking_AIChatbotsClickThroughRate":0.05}
        """#)
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let vm = makeAIDashboard(harness.appState, try makeReportsProfile(harness.appState))
        vm.range = .preset(.last7)

        await vm.loadAIAssistants()
        let card = try XCTUnwrap(vm.visibleAIAssistants)
        XCTAssertEqual(card.totals.count, 2)
        XCTAssertEqual(card.descriptors.map(\.title), ["AI Chatbots", "Pages"])
        XCTAssertEqual(card.descriptors.map(\.sortColumn), ["requests", "requests"])
        XCTAssertEqual(card.descriptors.first?.extraParams, ["kind": "chat"])
        // Main numbers first, then acquired visits and other counts; four at most, no human numbers, no durations.
        XCTAssertEqual(card.tiles.map(\.title), ["AI Agent Visits", "AI chatbots · Requests", "AI chatbots · Acquired visits", "AI Agent Actions"])
        XCTAssertEqual(card.tiles.map(\.value), [1_200, 340, 17, 3_100])
        XCTAssertEqual(Set(card.tiles.map(\.id)).count, 4)

        let totalsRequests = recorder.urls.filter { !$0.contains("API.getReportMetadata") }
        XCTAssertEqual(totalsRequests.count, 2, "one totals report per plugin, never more than two")
        for request in totalsRequests {
            XCTAssertTrue(request.contains("date=last7") && request.contains("period=range"), request)
        }
        XCTAssertEqual(vm.makeBreakdownViewModel(for: try XCTUnwrap(card.descriptors.first)).range, .preset(.last7))
    }

    /// "Requests" alone could be anyone's; a name that already says it stays as the server sent it.
    @MainActor
    func testAICardNamesChatbotsOnlyOnce() async throws {
        let transport = MockFormHTTPTransport { request in
            Self.sent(request).contains("API.getReportMetadata")
                ? (Data(#"""
                [{"module":"BotTracking","action":"get","name":"AI Chatbots Overview",
                  "metrics":{"BotTracking_AIChatbotsRequests":"Requests","BotTracking_AIChatbotsUniqueChatbots":"Unique chatbots"}},
                 {"module":"BotTracking","action":"getMore","name":"More","metrics":{"requests":"Requests"}}]
                """#.utf8), 200)
                : (Data(#"{"BotTracking_AIChatbotsRequests":9,"BotTracking_AIChatbotsUniqueChatbots":3,"requests":4}"#.utf8), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let vm = makeAIDashboard(harness.appState, try makeReportsProfile(harness.appState))
        await vm.loadAIAssistants()
        XCTAssertEqual(
            Set(try XCTUnwrap(vm.visibleAIAssistants).tiles.map(\.title)),
            ["AI Chatbots Overview · Requests", "AI chatbots · More · Requests", "Unique chatbots"]
        )
    }

    /// BotTracking ignores `segment`: its unfiltered numbers must not pass for filtered ones.
    @MainActor
    func testAICardLeavesChatbotReportsOutWithASegment() async throws {
        let recorder = RequestRecorder()
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: aiTransport(recorder, botTotals: "{}")))
        defer { harness.cleanup() }
        let vm = makeAIDashboard(harness.appState, try makeReportsProfile(harness.appState))
        vm.selectedSegment = SavedSegment(id: 1, name: "Swiss", definition: "countryCode==ch")
        await vm.loadAIAssistants()
        let card = try XCTUnwrap(vm.visibleAIAssistants)
        XCTAssertEqual(card.descriptors, [])
        XCTAssertEqual(card.tiles.map(\.title), ["AI Agent Visits", "AI Agent Actions", "AI Agent Bounce Rate"])
        XCTAssertEqual(card.tiles.map(\.isPercent), [false, false, true])
        XCTAssertFalse(recorder.urls.contains { $0.contains("BotTracking") })
        XCTAssertTrue(recorder.urls.contains { $0.contains("AIAgents.get") && $0.contains("countryCode") })

        // A server with only the chatbot plugin: nothing is left, so no card and no error.
        let bots = MockFormHTTPTransport { request in
            XCTAssertTrue(Self.sent(request).contains("API.getReportMetadata"))
            return (Data(#"[{"module":"BotTracking","action":"get","name":"Bots","metrics":{"requests":"Requests"}}]"#.utf8), 200)
        }
        let other = makeHarness(apiClient: MatomoAPIClient(transport: bots))
        defer { other.cleanup() }
        let botsOnly = makeAIDashboard(other.appState, try makeReportsProfile(other.appState))
        botsOnly.selectedSegment = vm.selectedSegment
        await botsOnly.loadAIAssistants()
        XCTAssertNil(botsOnly.visibleAIAssistants)
        XCTAssertNil(botsOnly.errorMessage)
    }

    @MainActor
    func testAICardShowsRawRatesAsPercentagesAndHidesWhatItCannotLabel() async throws {
        let transport = aiTransport(RequestRecorder(), botTotals: #"{"BotTracking_AIChatbotsRequests":10,"BotTracking_AIChatbotsClickThroughRate":0.1}"#)
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let vm = makeAIDashboard(harness.appState, try makeReportsProfile(harness.appState))
        await vm.loadAIAssistants()
        let tiles = try XCTUnwrap(vm.visibleAIAssistants).tiles
        let rate = try XCTUnwrap(tiles.first { $0.title == "AI chatbots · Click-through rate" })
        XCTAssertTrue(rate.isPercent)
        XCTAssertEqual(rate.value, 10, accuracy: 0.001)

        // Only a duration and people's visits: no tile can be shown, so there is no card.
        let useless = MockFormHTTPTransport { request in
            Self.sent(request).contains("API.getReportMetadata")
                ? (Data(#"[{"module":"AIAgents","action":"get","name":"A","metrics":{"nb_visits_human":"Human Visits","avg_time_on_site_ai_agent":"Avg. (in sec)"}}]"#.utf8), 200)
                : (Data(#"{"nb_visits_human":5,"avg_time_on_site_ai_agent":77}"#.utf8), 200)
        }
        let other = makeHarness(apiClient: MatomoAPIClient(transport: useless))
        defer { other.cleanup() }
        let empty = makeAIDashboard(other.appState, try makeReportsProfile(other.appState))
        await empty.loadAIAssistants()
        XCTAssertNil(empty.visibleAIAssistants)
    }

    @MainActor
    func testPullToRefreshAsksForTheReportListAgainAndKeepsTheOldOneOnFailure() async throws {
        let mode = GoalsMode()  // 0: one report, 1: refused connection, 2: server without AI reports
        let recorder = RequestRecorder()
        let transport = MockFormHTTPTransport { request in
            let sent = Self.sent(request)
            guard sent.contains("API.getReportMetadata") else { return (Data(#"{"nb_visits":8}"#.utf8), 200) }
            recorder.record(sent)
            switch mode.value {
            case 0: return (Data(#"[{"module":"AIAgents","action":"get","name":"A","metrics":{"nb_visits":"Visits"}}]"#.utf8), 200)
            case 1: throw URLError(.timedOut)
            default: return (Data(#"[{"module":"VisitsSummary","action":"get","name":"V","metrics":{"nb_visits":"Visits"}}]"#.utf8), 200)
            }
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let vm = makeAIDashboard(harness.appState, try makeReportsProfile(harness.appState))
        await vm.loadAIAssistants()
        await vm.loadAIAssistants()
        XCTAssertEqual(recorder.urls.count, 1, "normal loads reuse the list")
        mode.value = 1
        await vm.loadAIAssistants(forceRefresh: true)
        XCTAssertEqual(recorder.urls.count, 2)
        XCTAssertEqual(vm.visibleAIAssistants?.tiles.map(\.value), [8], "offline: the known list stays")
        mode.value = 2
        await vm.loadAIAssistants(forceRefresh: true)
        XCTAssertNil(vm.visibleAIAssistants, "plugin turned off: seen at once")
    }

    /// The newer of two loads for the same card fails; the older one's good answer still counts.
    @MainActor
    func testFailedOrCancelledNewerAILoadKeepsTheOlderGoodAnswer() async throws {
        let state = GoalsMode()  // 0: not asked yet, 1: first totals request waits, 2: released
        let transport = ConcurrentMockTransport { request in
            if Self.sent(request).contains("API.getReportMetadata") {
                return (Data(#"[{"module":"AIAgents","action":"get","name":"A","metrics":{"nb_visits":"Visits"}}]"#.utf8), 200)
            }
            guard state.value == 0 else { throw URLError(.timedOut) }
            state.value = 1
            while state.value != 2 { try await Task.sleep(for: .milliseconds(5)) }
            return (Data(#"{"nb_visits":7}"#.utf8), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let vm = makeAIDashboard(harness.appState, try makeReportsProfile(harness.appState))
        let older = Task { await vm.loadAIAssistants() }
        let deadline = Date().addingTimeInterval(5)
        while state.value == 0, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        await vm.loadAIAssistants()
        let cancelled = Task { await vm.loadAIAssistants() }
        cancelled.cancel()
        await cancelled.value
        state.value = 2
        await older.value
        XCTAssertEqual(vm.visibleAIAssistants?.tiles.map(\.value), [7])
    }

    /// Edit Server, retry, pull to refresh and the first load all run the same sequence.
    @MainActor
    func testLoadAllBringsGoalsSegmentsAndAITraffic() async throws {
        let transport = MockFormHTTPTransport { request in
            let sent = Self.sent(request)
            if sent.contains("API.getReportMetadata") { return (Data(Self.aiMetadata.utf8), 200) }
            if sent.contains("method=AIAgents.get") { return (Data(Self.agentTotals.utf8), 200) }
            if sent.contains("Goals.getGoals") { return (Data(#"{"1":{"idgoal":"1","name":"Signup"}}"#.utf8), 200) }
            if sent.contains("Goals.get") { return (Data(#"{"nb_conversions":"7"}"#.utf8), 200) }
            if sent.contains("VisitsSummary.get") {
                return sent.contains("last") ? (Data(#"{"2026-12-21":{"nb_visits":5}}"#.utf8), 200) : (Data(#"{"nb_visits":5}"#.utf8), 200)
            }
            return (Data("[]".utf8), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let vm = makeAIDashboard(harness.appState, try makeReportsProfile(harness.appState))
        await vm.loadAll(forceRefresh: true)
        XCTAssertEqual(vm.snapshot?.summary.visits, 5)
        XCTAssertEqual(vm.goals?.overall?.conversions, 7)
        XCTAssertNotNil(vm.availableSegments)
        XCTAssertNotNil(vm.visibleAIAssistants)
    }

    /// Matomo counts every refused request; 20 in an hour lock the user out even with the right token.
    @MainActor
    func testLoadAllStopsAfterARefusedTokenOrAnUnreachableServerAndKeepsTheCachedCards() async throws {
        let lockout = "Too many failed logins. Please wait and try logging in again later."
        // Matomo 4 answers a refused token like a missing permission.
        let matomo4 = "Matomo 4"
        func error(_ text: String) -> Data { Data(#"{"result":"error","message":"\#(text)"}"#.utf8) }
        let failures: [(String, @Sendable () throws -> (Data, Int))] = [
            ("refused token", { [body = error("Unable to authenticate with the provided token.")] in (body, 200) }),
            ("401", { (Data(), 401) }),
            (matomo4, { [body = error("You can't access this resource as it requires 'view' access for the website id = 3.")] in (body, 200) }),
            ("lockout as 403", { [body = error(lockout)] in (body, 403) }),
            ("lockout as API error", { [body = error(lockout)] in (body, 200) }),
            ("timeout", { throw URLError(.timedOut) }),
            ("offline", { throw URLError(.notConnectedToInternet) }),
            ("connection refused", { throw URLError(.cannotConnectToHost) }),
        ]
        for (name, failure) in failures {
            let recorder = RequestRecorder()
            let transport = MockFormHTTPTransport { request in
                recorder.record(Self.sent(request))
                return try failure()
            }
            let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
            defer { harness.cleanup() }
            let profile = try makeReportsProfile(harness.appState)
            let range = DashboardRange.preset(.last7)
            let now = Date()
            try harness.snapshotCache.saveDashboard(DemoDataProvider.dashboardSnapshot(siteID: 3, range: range, now: now).stored(for: profile.id))
            try harness.snapshotCache.saveGoals(GoalsSnapshot(
                profileID: profile.id, siteID: 3, range: range, goals: [MatomoGoal(id: 1, name: "Signup")], overall: nil, fetchedAt: now
            ))
            let mover = Mover(id: "/", label: "/", code: nil, current: 40, previous: 20)
            try harness.snapshotCache.saveMovers(MoversSnapshot(
                profileID: profile.id, siteID: 3, range: range, segment: nil,
                sections: ["pages.urls": .init(risers: [mover], fallers: [])], fetchedAt: now
            ))
            let reports = try JSONDecoder().decode([ReportMetadata].self, from: Data(Self.aiMetadata.utf8))
            try harness.snapshotCache.saveReportMetadata(
                ReportMetadataSnapshot(reports: reports, fetchedAt: now.addingTimeInterval(-3 * 86_400)), profileID: profile.id, siteID: 3
            )
            let vm = makeAIDashboard(harness.appState, profile)
            vm.range = range

            await vm.loadAll()
            XCTAssertFalse(recorder.urls.isEmpty, name)
            for method in ["Goals.", "SegmentEditor.", "API.getReportMetadata", "filter_limit=100", "AIAgents.", "BotTracking."] {
                XCTAssertFalse(recorder.urls.contains { $0.contains(method) }, "\(name): \(method)")
            }
            XCTAssertTrue(vm.isShowingStaleData, name)
            XCTAssertNotNil(vm.errorMessage, name)
            XCTAssertEqual(vm.goals?.goals.map(\.name), ["Signup"], name)
            XCTAssertEqual(sectionLabels(vm.visibleMovers), ["pages.urls": ["+/"]], name)
            XCTAssertEqual(vm.visibleAIAssistants?.descriptors.map(\.title), ["AI Chatbots", "Pages"], name)

            // Asked directly, the cards keep what they have, too. For one report alone, Matomo 4's answer
            // can't be told from a missing permission.
            if name == matomo4 { continue }
            await vm.loadGoals()
            await vm.loadMovers(forceRefresh: true)
            XCTAssertEqual(vm.goals?.goals.count, 1, name)
            XCTAssertNotNil(vm.visibleMovers, name)
            let report = vm.makeBreakdownViewModel(for: try XCTUnwrap(BreakdownCatalog.descriptor(id: "devices.os")))
            await report.load()
            guard case .failed = report.status else {
                XCTFail("\(name): expected a failure, got \(report.status)")
                continue
            }
        }
    }

    @MainActor
    func testLoadAllWithoutATokenShowsTheCachedCardsAndSendsNothing() async throws {
        let recorder = RequestRecorder()
        let transport = MockFormHTTPTransport { request in
            recorder.record(Self.sent(request))
            return (Data("[]".utf8), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        try harness.tokenStore.deleteToken(for: profile.id)
        try harness.snapshotCache.saveGoals(GoalsSnapshot(
            profileID: profile.id, siteID: 3, range: .preset(.today), goals: [MatomoGoal(id: 1, name: "Signup")], overall: nil, fetchedAt: Date()
        ))
        let vm = makeAIDashboard(harness.appState, profile)
        await vm.loadAll()
        XCTAssertEqual(recorder.urls, [])
        XCTAssertEqual(vm.goals?.goals.count, 1)
    }

    /// One report that fails, even the main one, says nothing about the others.
    @MainActor
    func testLoadAllGoesOnWhenOnlyAReportFails() async throws {
        // 200 stands for a refusal: an API error about a missing permission.
        for (method, status) in [("Actions.get&", 500), ("Actions.get&", 0), ("Actions.get&", 200), ("VisitsSummary.get", 500)] {
            let recorder = RequestRecorder()
            let transport = MockFormHTTPTransport { request in
                let sent = Self.sent(request)
                recorder.record(sent)
                if sent.contains("method=\(method)") {
                    if status == 0 { throw URLError(.timedOut) }
                    let refusal = #"{"result":"error","message":"You can't access this resource as it requires 'view' access."}"#
                    return (Data(status == 200 ? refusal.utf8 : "".utf8), status)
                }
                return (Self.moversAnswer(sent), 200)
            }
            let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
            defer { harness.cleanup() }
            let vm = makeAIDashboard(harness.appState, try makeReportsProfile(harness.appState))
            vm.range = .preset(.last7)
            await vm.loadAll()
            for expected in ["Goals.getGoals", "SegmentEditor.getAll", "API.getReportMetadata", "filter_limit=100"] {
                XCTAssertTrue(recorder.urls.contains { $0.contains(expected) }, "\(method) \(status): \(expected)")
            }
        }
    }

    @MainActor
    func testAICardKeepsTheOtherReportsWhenOneTotalsReportFails() async throws {
        let transport = MockFormHTTPTransport { request in
            let sent = Self.sent(request)
            if sent.contains("API.getReportMetadata") { return (Data(Self.aiMetadata.utf8), 200) }
            if sent.contains("method=AIAgents.get") {
                return (Data(#"{"result":"error","message":"No permission."}"#.utf8), 200)
            }
            return (Data(#"{"BotTracking_AIChatbotsRequests":340}"#.utf8), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let vm = makeAIDashboard(harness.appState, try makeReportsProfile(harness.appState))
        await vm.loadAIAssistants()
        let card = try XCTUnwrap(vm.visibleAIAssistants)
        XCTAssertEqual(card.tiles.map(\.title), ["AI chatbots · Requests"])
        XCTAssertEqual(card.descriptors.count, 2)
        XCTAssertNil(vm.errorMessage)
    }

    @MainActor
    func testAICardSurvivesMetadataFailure() async throws {
        let transport = MockFormHTTPTransport { request in
            let sent = Self.sent(request)
            if sent.contains("API.getReportMetadata") { throw URLError(.timedOut) }
            if sent.contains("VisitsSummary.get") {
                return sent.contains("last") ? (Data(#"{"2026-12-21":{"nb_visits":5}}"#.utf8), 200) : (Data(#"{"nb_visits":5}"#.utf8), 200)
            }
            return (Data("[]".utf8), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let vm = makeAIDashboard(harness.appState, try makeReportsProfile(harness.appState))
        await vm.load()
        await vm.loadAIAssistants()
        XCTAssertNil(vm.visibleAIAssistants, "no card")
        XCTAssertEqual(vm.snapshot?.summary.visits, 5, "the dashboard is loaded")
        XCTAssertNil(vm.errorMessage)
        XCTAssertFalse(vm.isShowingStaleData)
    }

    @MainActor
    func testAICardFallsBackToOldMetadataWhenTheRefreshFails() async throws {
        let recorder = RequestRecorder()
        let transport = MockFormHTTPTransport { request in
            let sent = Self.sent(request)
            recorder.record(sent)
            if sent.contains("API.getReportMetadata") { throw URLError(.timedOut) }
            return (Data(#"{"nb_visits":8}"#.utf8), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        try harness.snapshotCache.saveReportMetadata(
            ReportMetadataSnapshot(
                reports: [ReportMetadata(module: "AIAgents", action: "xTotals", name: "Agents", metrics: ["nb_visits": "Visits"])],
                fetchedAt: now.addingTimeInterval(-3 * 86_400)
            ),
            profileID: profile.id, siteID: 3
        )
        let vm = makeAIDashboard(harness.appState, profile, now: { now })
        await vm.loadAIAssistants()
        XCTAssertEqual(recorder.urls.filter { $0.contains("API.getReportMetadata") }.count, 1, "old metadata is refreshed first")
        XCTAssertEqual(vm.visibleAIAssistants?.tiles.map(\.value), [8])
    }

    /// A slow answer for the range, segment or site shown before must not replace the newer one.
    @MainActor
    func testSlowAIAnswerNeverReplacesTheNewerOne() async throws {
        let changes: [(String, @MainActor (SiteDashboardViewModel) -> Void)] = [
            ("range", { $0.range = .preset(.last7) }),
            ("segment", { $0.selectedSegment = SavedSegment(id: 1, name: "Swiss", definition: "countryCode==ch") }),
            ("site", { $0.selectSite(MatomoSite(id: 4, name: "Other", mainURL: "https://other.example.com")) }),
            ("nothing, a second refresh", { _ in }),
        ]
        for (name, change) in changes {
            let firstTotals = GoalsMode()  // 0: not asked yet, 1: waiting, 2: released
            let transport = ConcurrentMockTransport { request in
                let sent = Self.sent(request)
                if sent.contains("API.getReportMetadata") {
                    return (Data(#"[{"module":"AIAgents","action":"xTotals","name":"Agents","metrics":{"nb_visits":"Visits"}}]"#.utf8), 200)
                }
                guard firstTotals.value == 0 else { return (Data(#"{"nb_visits":2}"#.utf8), 200) }
                firstTotals.value = 1
                while firstTotals.value != 2 { try await Task.sleep(for: .milliseconds(5)) }
                return (Data(#"{"nb_visits":1}"#.utf8), 200)
            }
            let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
            defer { harness.cleanup() }
            let vm = makeAIDashboard(harness.appState, try makeReportsProfile(harness.appState))

            let slow = Task { await vm.loadAIAssistants() }
            let deadline = Date().addingTimeInterval(5)
            while firstTotals.value == 0, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
            change(vm)
            XCTAssertNil(vm.visibleAIAssistants, "\(name): nothing of the old view is shown")
            await vm.loadAIAssistants()
            XCTAssertEqual(vm.visibleAIAssistants?.tiles.map(\.value), [2], name)
            firstTotals.value = 2
            await slow.value
            XCTAssertEqual(vm.visibleAIAssistants?.tiles.map(\.value), [2], "\(name): the late answer is dropped")
        }
    }

    @MainActor
    func testAICardInDemoModeNeedsNoNetwork() async throws {
        let transport = MockFormHTTPTransport { _ in
            XCTFail("Demo Mode must not hit the network")
            throw URLError(.notConnectedToInternet)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        for site in DemoDataProvider.sites {
            let vm = SiteDashboardViewModel(
                appState: harness.appState, destination: SiteDestination(profileID: DemoDataProvider.demoProfileID, site: site)
            )
            await vm.loadAIAssistants()
            let card = try XCTUnwrap(vm.visibleAIAssistants)
            XCTAssertEqual(card.tiles.count, 4)
            XCTAssertEqual(card.descriptors.count, 3)
            for descriptor in card.descriptors {
                let list = vm.makeBreakdownViewModel(for: descriptor)
                await list.load()
                XCTAssertFalse(list.rows.isEmpty, descriptor.id)
            }
            let all = Dictionary(uniqueKeysWithValues: card.tiles.map { ($0.id, $0.value) })
            vm.selectedSegment = DemoDataProvider.savedSegments(siteID: site.id).first
            await vm.loadAIAssistants()
            let segmented = try XCTUnwrap(vm.visibleAIAssistants)
            XCTAssertEqual(segmented.tiles.count, 2, "chatbots cannot be filtered")
            XCTAssertEqual(segmented.descriptors, [])
            XCTAssertTrue(segmented.tiles.allSatisfy { $0.value < all[$0.id] ?? 0 }, "scaled by segment")
        }
    }

    // MARK: - What changed

    /// Answers the six requests of the card for the last 7 days; everything else is empty.
    nonisolated private static func moversAnswer(_ sent: String) -> Data {
        let isBaseline = sent.contains("date=last14")
        if sent.contains("Actions.getPageUrls") {
            return Data((isBaseline ? #"[{"label":"/pricing","nb_hits":1612},{"label":"/","nb_hits":1000}]"#
                : #"[{"label":"/pricing","nb_hits":962},{"label":"/","nb_hits":400}]"#).utf8)
        }
        if sent.contains("Referrers.getWebsites") {
            return Data((isBaseline ? #"[{"label":"example.org","nb_visits":"90"}]"# : #"[{"label":"example.org","nb_visits":"60"}]"#).utf8)
        }
        if sent.contains("UserCountry.getCountry") {
            return Data((isBaseline ? #"[{"label":"Switzerland","code":"ch","nb_visits":100}]"#
                : #"[{"label":"Switzerland","code":"ch","nb_visits":20}]"#).utf8)
        }
        if sent.contains("VisitsSummary.get") {
            return Data((sent.contains("period=day") ? #"{"2026-12-21":{"nb_visits":5}}"# : #"{"nb_visits":5}"#).utf8)
        }
        return Data("[]".utf8)
    }

    @MainActor
    private func sectionLabels(_ model: MoversViewModel?) -> [String: [String]] {
        Dictionary(uniqueKeysWithValues: (model?.sections ?? []).map { section in
            (section.id, section.movers.risers.map { "+\($0.label)" } + section.movers.fallers.map { "-\($0.label)" })
        })
    }

    @MainActor
    func testWhatChangedHiddenForToday() async throws {
        let recorder = RequestRecorder()
        let transport = MockFormHTTPTransport { request in
            recorder.record(Self.sent(request))
            return (Self.moversAnswer(Self.sent(request)), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let vm = makeAIDashboard(harness.appState, try makeReportsProfile(harness.appState))
        for preset in [DatePreset.today, .yesterday, .month, .year] {
            vm.range = .preset(preset)
            await vm.loadMovers()
            XCTAssertNil(vm.visibleMovers, "\(preset)")
        }
        XCTAssertEqual(recorder.urls, [], "nothing is asked for ranges without a fair comparison")

        vm.range = .preset(.last7)
        await vm.loadMovers()
        XCTAssertNotNil(vm.visibleMovers)
        vm.range = .preset(.today)
        XCTAssertNil(vm.visibleMovers, "hidden at once")
    }

    @MainActor
    func testWhatChangedLoadsWithTheDashboardAndIsCached() async throws {
        let recorder = RequestRecorder()
        let transport = MockFormHTTPTransport { request in
            recorder.record(Self.sent(request))
            return (Self.moversAnswer(Self.sent(request)), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        let vm = makeAIDashboard(harness.appState, profile)
        vm.range = .preset(.last7)
        vm.selectedSegment = SavedSegment(id: 1, name: "Swiss", definition: "countryCode==ch")
        await vm.loadAll()

        XCTAssertEqual(sectionLabels(vm.visibleMovers), [
            "pages.urls": ["+/pricing", "-/"], "referrers.websites": ["+example.org"], "audience.country": ["-Switzerland"],
        ])
        XCTAssertEqual(vm.visibleMovers?.sections.map(\.id), MoversSnapshot.reportIDs)
        let requests = recorder.urls.filter { $0.contains("filter_limit=100") }
        XCTAssertEqual(requests.count, 6)
        XCTAssertEqual(requests.filter { $0.contains("date=last14") }.count, 3)
        XCTAssertTrue(requests.allSatisfy { $0.contains("period=range") && $0.contains("segment=countryCode") })

        let cached = harness.snapshotCache.loadMovers(
            profileID: profile.id, siteID: 3, range: .preset(.last7), segment: "countryCode==ch"
        )
        XCTAssertEqual(cached?.sections.count, 3)
        XCTAssertNil(harness.snapshotCache.loadMovers(profileID: profile.id, siteID: 3, range: .preset(.last7)))
    }

    @MainActor
    func testWhatChangedKeepsDashboardUsableWhenBaselineFails() async throws {
        let mode = GoalsMode()  // 0: pages refused, 1: every baseline fails
        let transport = MockFormHTTPTransport { request in
            let sent = Self.sent(request)
            if sent.contains("date=last14"), sent.contains("filter_limit=100") {
                if mode.value == 1 { throw URLError(.timedOut) }
                if sent.contains("Actions.getPageUrls") { return (Data(#"{"result":"error","message":"No permission."}"#.utf8), 200) }
            }
            return (Self.moversAnswer(sent), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let vm = makeAIDashboard(harness.appState, try makeReportsProfile(harness.appState))
        vm.range = .preset(.last7)
        await vm.loadAll()
        XCTAssertEqual(Set(sectionLabels(vm.visibleMovers).keys), ["referrers.websites", "audience.country"], "only that section is gone")
        XCTAssertEqual(vm.snapshot?.summary.visits, 5)
        XCTAssertNil(vm.errorMessage)

        mode.value = 1
        let other = makeAIDashboard(harness.appState, try makeReportsProfile(harness.appState))
        other.range = .preset(.last7)
        await other.loadAll()
        XCTAssertNil(other.visibleMovers, "no card")
        XCTAssertEqual(other.snapshot?.summary.visits, 5)
        XCTAssertEqual(other.snapshot?.topPages.count, 2)
        XCTAssertNil(other.errorMessage)
        XCTAssertFalse(other.isShowingStaleData)
    }

    @MainActor
    func testWhatChangedShowsTheCacheFirstAndKeepsItOffline() async throws {
        let mode = GoalsMode()  // 0: offline, 1: refused, 2: nothing moved
        let transport = MockFormHTTPTransport { request in
            switch mode.value {
            case 0: throw URLError(.notConnectedToInternet)
            case 1: return (Data(#"{"result":"error","message":"No permission."}"#.utf8), 200)
            default: return (Data("[]".utf8), 200)
            }
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        let mover = Mover(id: "/", label: "/", code: nil, current: 40, previous: 20)
        for lastDay in [14, 15] {
            // Both custom ranges share one slot; the second one is what stays in it.
            try harness.snapshotCache.saveMovers(MoversSnapshot(
                profileID: profile.id, siteID: 3,
                range: .custom(start: DayStamp(year: 2026, month: 12, day: 1), end: DayStamp(year: 2026, month: 12, day: lastDay)),
                segment: nil, sections: ["pages.urls": .init(risers: [mover], fallers: [])], fetchedAt: Date(timeIntervalSince1970: 1)
            ))
        }
        let vm = makeAIDashboard(harness.appState, profile)
        vm.range = .custom(start: DayStamp(year: 2026, month: 12, day: 1), end: DayStamp(year: 2026, month: 12, day: 14))
        await vm.loadMovers()
        XCTAssertNil(vm.visibleMovers, "the slot holds another range")

        vm.range = .custom(start: DayStamp(year: 2026, month: 12, day: 1), end: DayStamp(year: 2026, month: 12, day: 15))
        vm.showCachedMovers()
        XCTAssertEqual(sectionLabels(vm.visibleMovers), ["pages.urls": ["+/"]], "before any request")
        await vm.loadMovers()
        XCTAssertEqual(sectionLabels(vm.visibleMovers), ["pages.urls": ["+/"]], "offline: the known card stays")
        mode.value = 1
        await vm.loadMovers()
        XCTAssertNil(vm.visibleMovers, "refused: nothing old is kept")
        XCTAssertEqual(harness.snapshotCache.loadMovers(profileID: profile.id, siteID: 3, range: vm.range)?.hasMovers, false)
        mode.value = 2
        await vm.loadMovers(forceRefresh: true)
        XCTAssertNil(vm.visibleMovers, "nothing moved enough: no card")
    }

    /// A slow answer for the range, segment or site shown before must not replace the newer one.
    @MainActor
    func testSlowWhatChangedAnswerNeverReplacesTheNewerOne() async throws {
        let changes: [(String, @MainActor (SiteDashboardViewModel) -> Void)] = [
            ("range", { $0.range = .preset(.last30) }),
            ("segment", { $0.selectedSegment = SavedSegment(id: 1, name: "Swiss", definition: "countryCode==ch") }),
            ("site", { $0.selectSite(MatomoSite(id: 4, name: "Other", mainURL: "https://other.example.com")) }),
            ("nothing, a second refresh", { _ in }),
        ]
        for (name, change) in changes {
            let slowState = GoalsMode()  // 0: not asked yet, 1: waiting, 2: released
            let transport = ConcurrentMockTransport { request in
                let sent = Self.sent(request)
                guard sent.contains("Actions.getPageUrls") else { return (Data("[]".utf8), 200) }
                let isBaseline = sent.contains("date=last14") || sent.contains("date=last60")
                if isBaseline {
                    return (Data(#"[{"label":"old","nb_hits":50},{"label":"new","nb_hits":50}]"#.utf8), 200)
                }
                guard slowState.value == 0 else { return (Data(#"[{"label":"new","nb_hits":50},{"label":"old","nb_hits":25}]"#.utf8), 200) }
                slowState.value = 1
                while slowState.value != 2 { try await Task.sleep(for: .milliseconds(5)) }
                return (Data(#"[{"label":"old","nb_hits":50},{"label":"new","nb_hits":25}]"#.utf8), 200)
            }
            let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
            defer { harness.cleanup() }
            let vm = makeAIDashboard(harness.appState, try makeReportsProfile(harness.appState))
            vm.range = .preset(.last7)

            let slow = Task { await vm.loadMovers() }
            let deadline = Date().addingTimeInterval(5)
            while slowState.value == 0, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
            change(vm)
            XCTAssertNil(vm.visibleMovers, "\(name): nothing of the old view is shown")
            await vm.loadMovers()
            XCTAssertEqual(sectionLabels(vm.visibleMovers), ["pages.urls": ["+new"]], name)
            slowState.value = 2
            await slow.value
            XCTAssertEqual(sectionLabels(vm.visibleMovers), ["pages.urls": ["+new"]], "\(name): the late answer is dropped")
        }
    }

    /// Yesterday's card says nothing true beside today's key figures, but fits a dashboard that is old itself.
    @MainActor
    func testWhatChangedFromAnEarlierDayIsNotShownBesideFreshFigures() async throws {
        let mode = GoalsMode()  // 0: only the card's requests fail, 1: offline, 2: everything answers
        let transport = MockFormHTTPTransport { request in
            let sent = Self.sent(request)
            if mode.value == 1 || (mode.value == 0 && sent.contains("filter_limit=100")) { throw URLError(.notConnectedToInternet) }
            return (Self.moversAnswer(sent), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        let range = DashboardRange.preset(.last7)
        // One minute after midnight; the card is three minutes old, but from yesterday.
        let midnight = Calendar.current.startOfDay(for: Date())
        let mover = Mover(id: "/", label: "/", code: nil, current: 40, previous: 20)
        let old = MoversSnapshot(
            profileID: profile.id, siteID: 3, range: range, segment: nil,
            sections: ["pages.urls": .init(risers: [mover], fallers: [])], fetchedAt: midnight.addingTimeInterval(-120)
        )
        try harness.snapshotCache.saveMovers(old)
        func dashboard() -> SiteDashboardViewModel {
            let vm = makeAIDashboard(harness.appState, profile, now: { midnight.addingTimeInterval(60) })
            vm.range = range
            return vm
        }
        let fresh = dashboard()
        await fresh.loadAll()
        XCTAssertNotNil(fresh.snapshot)
        XCTAssertFalse(fresh.isShowingStaleData)
        XCTAssertNil(fresh.visibleMovers, "fresh figures, yesterday's card")

        mode.value = 1
        let offline = dashboard()
        await offline.loadAll()
        XCTAssertTrue(offline.isShowingStaleData)
        XCTAssertEqual(sectionLabels(offline.visibleMovers), ["pages.urls": ["+/"]], "the whole screen is old and says so")

        mode.value = 2
        await offline.loadAll()
        XCTAssertEqual(offline.visibleMovers?.sections.count, 3, "asked again: yesterday's answer is not fresh, however young")
    }

    // MARK: - Pull to refresh

    /// The spinner goes when the key figures are there; the optional cards follow.
    @MainActor
    func testRefreshEndsWithTheDashboardAndTheOptionalCardsFollow() async throws {
        let state = GoalsMode()  // 0: the goals wait, 1: released
        let transport = ConcurrentMockTransport { request in
            let sent = Self.sent(request)
            if sent.contains("Goals.getGoals") {
                let deadline = Date().addingTimeInterval(3)
                while state.value == 0, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
            }
            return (Self.moversAnswer(sent), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let vm = makeAIDashboard(harness.appState, try makeReportsProfile(harness.appState))
        vm.range = .preset(.last7)
        let start = Date()
        await vm.refresh()
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        XCTAssertEqual(vm.snapshot?.summary.visits, 5)
        XCTAssertNil(vm.visibleMovers)
        state.value = 1
        let deadline = Date().addingTimeInterval(5)
        while vm.visibleMovers == nil, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNotNil(vm.visibleMovers)
    }

    @MainActor
    func testOptionalCardsOfARefreshStopWhenTheScreenClosesOrTheSelectionChanges() async throws {
        for closes in [true, false] {
            let recorder = RequestRecorder()
            let transport = ConcurrentMockTransport { request in
                let sent = Self.sent(request)
                recorder.record(sent)
                if sent.contains("Goals.getGoals"), recorder.urls.filter({ $0.contains("Goals.getGoals") }).count == 1 {
                    try await Task.sleep(for: .milliseconds(600))
                    recorder.record("the first goals answer arrived")
                }
                return (Self.moversAnswer(sent), 200)
            }
            let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
            defer { harness.cleanup() }
            let vm = makeAIDashboard(harness.appState, try makeReportsProfile(harness.appState))
            vm.range = .preset(.last7)
            await vm.refresh()
            let deadline = Date().addingTimeInterval(5)
            while !recorder.urls.contains(where: { $0.contains("Goals.getGoals") }), Date() < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            if closes {
                vm.cancelOptionalCards()
                recorder.reset()
                try await Task.sleep(for: .milliseconds(900))
                XCTAssertEqual(recorder.urls, [], "closed: nothing more is asked")
            } else {
                vm.range = .preset(.last30)
                await vm.loadAll()
                try await Task.sleep(for: .milliseconds(900))
                XCTAssertFalse(recorder.urls.contains("the first goals answer arrived"), "the old selection's cards are given up")
                XCTAssertNotNil(vm.visibleMovers)
            }
        }
    }

    /// The key figures were still loading when the screen closed.
    @MainActor
    func testClosingDuringARefreshNeverStartsTheOptionalCards() async throws {
        let recorder = RequestRecorder()
        let state = GoalsMode()  // 0: the dashboard waits, 1: released
        let transport = ConcurrentMockTransport { request in
            let sent = Self.sent(request)
            recorder.record(sent)
            let deadline = Date().addingTimeInterval(5)
            while state.value == 0, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
            return (Self.moversAnswer(sent), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let vm = makeAIDashboard(harness.appState, try makeReportsProfile(harness.appState))
        vm.range = .preset(.last7)
        func asksForGoals() -> Bool { recorder.urls.contains { $0.contains("Goals.getGoals") } }
        for retries in [false, true] {
            state.value = 0
            recorder.reset()
            let loading = Task { retries ? await vm.loadAll(forceRefresh: true) : await vm.refresh() }
            let deadline = Date().addingTimeInterval(5)
            while recorder.urls.isEmpty, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
            vm.cancelOptionalCards()
            state.value = 1
            await loading.value
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertNotNil(vm.snapshot)
            XCTAssertFalse(asksForGoals(), "retries: \(retries)")
        }

        // Open again.
        await vm.refresh()
        let deadline = Date().addingTimeInterval(5)
        while vm.visibleMovers == nil, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(asksForGoals())
        XCTAssertNotNil(vm.visibleMovers)
    }

    /// The two slowest cards load side by side.
    @MainActor
    func testSlowWhatChangedDoesNotHoldBackTheAICard() async throws {
        let state = GoalsMode()  // 2: movers released
        let transport = ConcurrentMockTransport { request in
            let sent = Self.sent(request)
            if sent.contains("API.getReportMetadata") { return (Data(Self.aiMetadata.utf8), 200) }
            if sent.contains("method=AIAgents.get") { return (Data(Self.agentTotals.utf8), 200) }
            if sent.contains("filter_limit=100") {
                while state.value != 2 { try await Task.sleep(for: .milliseconds(5)) }
            }
            return (Self.moversAnswer(sent), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let vm = makeAIDashboard(harness.appState, try makeReportsProfile(harness.appState))
        vm.range = .preset(.last7)
        let load = Task { await vm.loadAll() }
        let deadline = Date().addingTimeInterval(3)
        while vm.visibleAIAssistants?.tiles.isEmpty ?? true, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(vm.visibleAIAssistants?.tiles.isEmpty, false, "shown while the movers still load")
        XCTAssertNil(vm.visibleMovers)
        state.value = 2
        await load.value
        XCTAssertNotNil(vm.visibleMovers)
    }

    @MainActor
    func testWhatChangedIsReusedForFiveMinutesUnlessRefreshedOrIncomplete() async throws {
        let recorder = RequestRecorder()
        let failing = GoalsMode()  // 1: the countries time out
        let transport = MockFormHTTPTransport { request in
            let sent = Self.sent(request)
            recorder.record(sent)
            if failing.value == 1, sent.contains("UserCountry.getCountry") { throw URLError(.timedOut) }
            return (Self.moversAnswer(sent), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        let clock = GoalsMode()  // seconds since the start
        let now: @Sendable () -> Date = { Date(timeIntervalSince1970: 1_800_000_000 + Double(clock.value)) }
        let vm = makeAIDashboard(harness.appState, profile, now: now)
        vm.range = .preset(.last7)
        func requests(_ load: () async -> Void) async -> Int {
            recorder.reset()
            await load()
            return recorder.urls.count
        }

        var count = await requests { await vm.loadMovers() }
        XCTAssertEqual(count, 6)
        clock.value = 299
        count = await requests { await vm.loadMovers() }
        XCTAssertEqual(count, 0, "under five minutes old")
        let reopened = makeAIDashboard(harness.appState, profile, now: now)
        reopened.range = .preset(.last7)
        count = await requests { await reopened.loadMovers() }
        XCTAssertEqual(count, 0, "the cached card counts too")
        XCTAssertNotNil(reopened.visibleMovers)
        count = await requests { await vm.loadMovers(forceRefresh: true) }
        XCTAssertEqual(count, 6, "pull to refresh always asks")
        clock.value = 299 + 300
        count = await requests { await vm.loadMovers() }
        XCTAssertEqual(count, 6, "five minutes old")
        vm.range = .preset(.last30)
        count = await requests { await vm.loadMovers() }
        XCTAssertEqual(count, 6, "another range")

        failing.value = 1
        vm.range = .preset(.last7)
        await vm.loadMovers(forceRefresh: true)
        XCTAssertEqual(vm.visibleMovers?.sections.count, 2)
        failing.value = 0
        let afterFailure = makeAIDashboard(harness.appState, profile, now: now)
        afterFailure.range = .preset(.last7)
        count = await requests { await afterFailure.loadMovers() }
        XCTAssertEqual(count, 6, "a partly failed load is not fresh, not even from the cache")
        XCTAssertEqual(afterFailure.visibleMovers?.sections.count, 3)
        clock.value = 0
        count = await requests { await afterFailure.loadMovers() }
        XCTAssertEqual(count, 6, "a card from the future (clock change) is not fresh")
    }

    @MainActor
    func testWhatChangedPreviewShowsOneOfEachOrTwoOfAKind() throws {
        func mover(_ label: String, _ change: Int) -> Mover {
            Mover(id: label, label: label, code: nil, current: 100 + change, previous: 100)
        }
        let descriptor = try XCTUnwrap(BreakdownCatalog.descriptor(id: "pages.urls"))
        func preview(_ up: [Mover], _ down: [Mover]) -> [String] {
            MoversViewModel.Section(descriptor: descriptor, movers: .init(risers: up, fallers: down)).previewRows.map(\.label)
        }
        let up = [mover("a", 30), mover("b", 20), mover("c", 10)]
        let down = [mover("x", -30), mover("y", -20), mover("z", -10)]
        XCTAssertEqual(preview(up, down), ["a", "x"])
        XCTAssertEqual(preview(up, []), ["a", "b"])
        XCTAssertEqual(preview([], down), ["x", "y"])
        XCTAssertEqual(preview([up[0]], []), ["a"])
    }

    /// The server is deleted while its card loads: the late answer must not write its file again.
    @MainActor
    func testWhatChangedLeavesNoFileOfADeletedServer() async throws {
        let state = GoalsMode()  // 0: not asked yet, 1: waiting, 2: released
        let transport = ConcurrentMockTransport { request in
            if state.value == 0 { state.value = 1 }
            while state.value != 2 { try await Task.sleep(for: .milliseconds(5)) }
            return (Self.moversAnswer(Self.sent(request)), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        let vm = makeAIDashboard(harness.appState, profile)
        vm.range = .preset(.last7)
        let load = Task { await vm.loadMovers() }
        let deadline = Date().addingTimeInterval(5)
        while state.value == 0, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try harness.appState.deleteProfile(profile.id)
        state.value = 2
        await load.value
        XCTAssertNil(harness.snapshotCache.loadMovers(profileID: profile.id, siteID: 3, range: .preset(.last7)))
    }

    @MainActor
    func testWhatChangedInDemoModeNeedsNoNetwork() async throws {
        let transport = MockFormHTTPTransport { _ in
            XCTFail("Demo Mode must not hit the network")
            throw URLError(.notConnectedToInternet)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        for site in DemoDataProvider.sites {
            let vm = SiteDashboardViewModel(
                appState: harness.appState, destination: SiteDestination(profileID: DemoDataProvider.demoProfileID, site: site),
                range: .preset(.last30)
            )
            await vm.loadAll()
            let card = try XCTUnwrap(vm.visibleMovers)
            XCTAssertEqual(card.sections.count, 3)
            for section in card.sections {
                let list = vm.makeBreakdownViewModel(for: section.descriptor)
                await list.load()
                for mover in section.movers.risers + section.movers.fallers {
                    XCTAssertEqual(list.rows.first { $0.label == mover.label }?.value, mover.current, mover.label)
                }
            }
        }
    }

    // MARK: - Segments

    @MainActor
    func testSegmentFiltersEveryRequestAndNeverTouchesTheUnsegmentedCacheOrWidgets() async throws {
        let segment = SavedSegment(id: 4, name: "Returning", definition: "visitorType==returning;referrerKeyword=@a+b")
        let encoded = "segment=visitorType%3D%3Dreturning%3BreferrerKeyword%3D%40a%2Bb"
        let recorder = RequestRecorder()
        let transport = MockFormHTTPTransport { request in
            let url = request.url?.absoluteString ?? ""
            recorder.record(url)
            if url.contains("SegmentEditor.getAll") {
                return (Data(#"[{"idsegment":"4","name":"Returning","definition":"visitorType==returning;referrerKeyword=@a+b","enable_only_idsite":"0","auto_archive":"1"}]"#.utf8), 200)
            }
            if url.contains("VisitsSummary.get") {
                let visits = url.contains("segment=") ? 10 : 100
                if url.contains("date=last") {
                    return (Data(#"{"2026-12-20":{"nb_visits":\#(visits)},"2026-12-21":{"nb_visits":\#(visits)}}"#.utf8), 200)
                }
                return (Data(#"{"nb_visits":"\#(visits)"}"#.utf8), 200)
            }
            return (Data("[]".utf8), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        let site = MatomoSite(id: 3, name: "Reports", mainURL: "https://reports.example.com")
        let vm = SiteDashboardViewModel(appState: harness.appState, destination: SiteDestination(profileID: profile.id, site: site))

        await vm.load()
        await vm.loadSegments()
        XCTAssertEqual(vm.availableSegments, [segment])
        XCTAssertEqual(vm.snapshot?.summary.visits, 100)
        let reloadsBefore = harness.reloadCount()
        recorder.reset()

        vm.selectedSegment = segment
        await vm.load()
        XCTAssertEqual(vm.snapshot?.summary.visits, 10)
        XCTAssertEqual(vm.snapshot?.segment, segment.definition)
        let urls = recorder.urls
        XCTAssertFalse(urls.isEmpty)
        for url in urls {
            if url.contains("Annotations.getAll") {
                // Annotations belong to the site, not to a segment.
                XCTAssertFalse(url.contains("segment="), url)
            } else {
                XCTAssertTrue(url.contains(encoded), url)
            }
        }
        XCTAssertEqual(harness.reloadCount(), reloadsBefore, "widgets stay unsegmented: no reload")

        // The unsegmented file still holds the unsegmented numbers; the segment has its own.
        XCTAssertEqual(harness.snapshotCache.loadDashboard(profileID: profile.id, siteID: 3, range: .preset(.today))?.summary.visits, 100)
        XCTAssertEqual(
            harness.snapshotCache.loadDashboard(profileID: profile.id, siteID: 3, range: .preset(.today), segment: segment.definition)?.summary.visits,
            10
        )

        // Catalog reports follow the dashboard's segment.
        recorder.reset()
        let report = vm.makeBreakdownViewModel(for: try XCTUnwrap(BreakdownCatalog.descriptor(id: "devices.os")))
        await report.load()
        XCTAssertTrue(recorder.urls.allSatisfy { $0.contains(encoded) })

        // The segment is per site and in memory only.
        vm.selectSite(MatomoSite(id: 9, name: "Other", mainURL: "https://other.example.com"))
        XCTAssertNil(vm.selectedSegment)
        XCTAssertNil(vm.availableSegments)
        vm.selectSite(site)
        XCTAssertEqual(vm.selectedSegment, segment)
    }

    @MainActor
    func testEmptySegmentResultShowsTheEmptyStateNotAnError() async throws {
        let transport = MockFormHTTPTransport { request in
            let url = request.url?.absoluteString ?? ""
            if url.contains("VisitsSummary.get") {
                return (Data(url.contains("date=last") ? "[]".utf8 : #"{"nb_visits":"0"}"#.utf8), 200)
            }
            return (Data("[]".utf8), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        let vm = SiteDashboardViewModel(
            appState: harness.appState,
            destination: SiteDestination(profileID: profile.id, site: MatomoSite(id: 3, name: "R", mainURL: "https://r.example.com"))
        )
        vm.selectedSegment = SavedSegment(id: 1, name: "Not processed", definition: "browserCode==FF", isPreProcessed: false)
        await vm.load()
        XCTAssertNil(vm.errorMessage)
        XCTAssertTrue(vm.isSegmentEmpty)
        vm.selectedSegment = nil
        XCTAssertFalse(vm.isSegmentEmpty)
    }

    @MainActor
    func testSegmentsInDemoModeNeedNoNetwork() async throws {
        let transport = MockFormHTTPTransport { _ in
            XCTFail("Demo Mode must not hit the network")
            throw URLError(.notConnectedToInternet)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let vm = SiteDashboardViewModel(
            appState: harness.appState,
            destination: SiteDestination(profileID: DemoDataProvider.demoProfileID, site: DemoDataProvider.sites[0])
        )
        await vm.load()
        let all = try XCTUnwrap(vm.snapshot?.summary.visits)
        await vm.loadSegments()
        let segments = try XCTUnwrap(vm.availableSegments)
        vm.selectedSegment = segments[0]
        await vm.load()
        XCTAssertLessThan(try XCTUnwrap(vm.snapshot?.summary.visits), all)
        vm.selectedSegment = segments.first { !$0.isPreProcessed }
        await vm.load()
        XCTAssertTrue(vm.isSegmentEmpty)
    }

    // MARK: - Row evolution

    @MainActor
    func testRowEvolutionLoadsOnOpenIsNeverCachedAndHandlesRefusal() async throws {
        let mode = GoalsMode()
        let transport = MockFormHTTPTransport { request in
            let url = request.url?.absoluteString ?? ""
            XCTAssertTrue(url.contains("API.getRowEvolution"))
            if mode.value == 1 {
                return (Data(#"{"result":"error","message":"Row evolution is not available for this report."}"#.utf8), 200)
            }
            return (Data(#"{"reportData":{"2026-12-20":[{"nb_visits":"4"}],"2026-12-21":[]}}"#.utf8), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        let site = MatomoSite(id: 3, name: "Reports", mainURL: "https://reports.example.com")
        let dashboard = SiteDashboardViewModel(appState: harness.appState, destination: SiteDestination(profileID: profile.id, site: site))
        let report = dashboard.makeBreakdownViewModel(for: try XCTUnwrap(BreakdownCatalog.descriptor(id: "devices.browser")))
        let row = RankedRow(id: "Safari", label: "Safari", value: 9)

        func allFiles() -> [String] {
            (FileManager.default.enumerator(atPath: harness.containerURL.path)?.allObjects as? [String] ?? []).sorted()
        }
        let filesBefore = allFiles()
        let evolution = report.makeRowEvolution(for: row)
        XCTAssertEqual(evolution.status, .loading)
        await evolution.load()
        XCTAssertEqual(evolution.status, .loaded)
        XCTAssertEqual(evolution.evolution?.points.map(\.visits), [4, 0])
        XCTAssertEqual(allFiles(), filesBefore, "row evolution is never cached")

        let countries = dashboard.makeBreakdownViewModel(for: try XCTUnwrap(BreakdownCatalog.descriptor(id: "audience.country")))
        XCTAssertEqual(countries.makeRowEvolution(for: RankedRow(id: "ch:Switzerland", label: "Switzerland", value: 3, code: "ch")).requestLabel, "ch")
        XCTAssertEqual(evolution.requestLabel, "Safari")

        mode.value = 1
        let refused = report.makeRowEvolution(for: row)
        await refused.load()
        XCTAssertEqual(refused.status, .unavailable)
    }

    /// The server is edited while its answer is on the way: the sheet stays open and loads again.
    @MainActor
    func testRowEvolutionLoadsAgainWhenItsServerChanges() async throws {
        let requests = RequestRecorder(), answers = GoalsMode()
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: ConcurrentMockTransport { request in
            requests.record(Self.sent(request))
            while answers.value == 0 { try await Task.sleep(for: .milliseconds(5)) }
            if answers.value == 2 { throw CancellationError() }
            return (Data(#"{"reportData":{"2026-12-20":[{"nb_visits":"4"}]}}"#.utf8), 200)
        }))
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        let report = BreakdownViewModel(
            appState: harness.appState, profileID: profile.id, site: MatomoSite(id: 3, name: "Reports", mainURL: ""), range: .preset(.today),
            descriptor: try XCTUnwrap(BreakdownCatalog.descriptor(id: "devices.browser"))
        )
        let evolution = report.makeRowEvolution(for: RankedRow(id: "Safari", label: "Safari", value: 9))
        let load = Task { await evolution.load() }
        try await waitUntil { !requests.urls.isEmpty }
        try harness.appState.saveProfile(profile, token: "another-tok", discoveredSites: [])
        answers.value = 1
        await load.value
        XCTAssertEqual(evolution.status, .loaded)
        XCTAssertEqual(requests.urls.count, 2)

        answers.value = 2
        await evolution.load()
        guard case .failed = evolution.status else {
            return XCTFail("expected a failure, got \(evolution.status)")
        }
        XCTAssertEqual(requests.urls.count, 4, "once more, not forever")
    }

    // MARK: - Visitor log

    nonisolated private static let visitorValues = ["203.0.113.7", "a1b2c3d4e5f60718", "anna"]

    /// `count` visits from `first` downwards; each names the same visitor.
    nonisolated private static func visitsJSON(from first: Int, count: Int) -> Data {
        let visits = (0..<count).map { index in
            #"{"idVisit":"\#(first - index)","lastActionTimestamp":\#(1_800_000_000 - index),"actions":"1","#
                + #""visitIp":"203.0.113.7","visitorId":"a1b2c3d4e5f60718","userId":"anna","#
                + #""actionDetails":[{"type":"action","title":"Account of anna","url":"https://example.com/anna"}]}"#
        }
        return Data("[\(visits.joined(separator: ","))]".utf8)
    }

    @MainActor
    private func makeVisitorLog(
        _ appState: AppState, segment: SavedSegment? = nil
    ) throws -> (log: VisitorLogViewModel, dashboard: SiteDashboardViewModel) {
        let profile = try makeReportsProfile(appState)
        let dashboard = SiteDashboardViewModel(
            appState: appState,
            destination: SiteDestination(
                profileID: profile.id, site: MatomoSite(id: 3, name: "Reports", mainURL: "https://reports.example.com")
            )
        )
        dashboard.selectedSegment = segment
        return (dashboard.makeVisitorLogViewModel(), dashboard)
    }

    @MainActor
    func testVisitorLogShowsIdentifiersOnlyWhenPresent() throws {
        func visit(_ fields: String) throws -> VisitLogEntry {
            let json = #"{"idVisit":1,"lastActionTimestamp":1800000000\#(fields)}"#
            return try JSONDecoder().decode(VisitLogEntry.self, from: Data(json.utf8))
        }
        let full = VisitIdentifier.all(in: try visit(
            #","visitIp":"203.0.113.7","visitorId":"a1b2c3d4e5f60718","userId":"anna""#
        ))
        XCTAssertEqual(full.map(\.title), ["IP", "Visitor ID", "User ID"])
        XCTAssertEqual(full.map(\.value), Self.visitorValues)
        XCTAssertEqual(full.map { $0.filter?.visitorID }, [nil, "a1b2c3d4e5f60718", nil])

        XCTAssertEqual(VisitIdentifier.all(in: try visit(#","visitIp":"203.0.0.0","userId":"""#)).map(\.value), ["203.0.0.0"])
        XCTAssertTrue(VisitIdentifier.all(in: try visit("")).isEmpty)

        let odd = VisitIdentifier.all(in: try visit(#","visitorId":"x;userId==1""#))
        XCTAssertEqual(odd.map(\.value), ["x;userId==1"], "shown as sent")
        XCTAssertNil(odd.first?.filter, "but never put into a segment")
    }

    @MainActor
    func testDiagnosticsNeverContainVisitorIdentifiers() async throws {
        let mode = GoalsMode()
        let transport = MockFormHTTPTransport { request in
            let url = request.url!.absoluteString
            switch mode.value {
            case 0: return (Self.visitsJSON(from: 100, count: 25), 200)
            case 1: return (Data("Fatal error in \(url) for anna at 203.0.113.7".utf8), 500)
            case 2: return (Data(#"{"result":"error","message":"token_auth refused for never-seen-user"}"#.utf8), 200)
            case 3: return (Data(#"[{"visitIp":"203.0.113.7","visitorId":"a1b2c3d4e5f60718","userId":"anna"}]"#.utf8), 200)
            case 4: return (Data(#"{"result":"error","message":"Segment \#(url) is not supported"}"#.utf8), 200)
            default: throw NSError(domain: "net", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed: \(url)"])
            }
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let (log, _) = try makeVisitorLog(harness.appState)

        func assertClean(_ context: String) {
            var dumped = ""
            dump(log.entries, to: &dumped)
            dump(log.filter, to: &dumped)
            var texts = [harness.appState.formattedDiagnostics(), log.loadMoreError ?? "", dumped]
            if case let .failed(message) = log.status { texts.append(message) }
            for text in texts {
                for value in Self.visitorValues + ["never-seen-user"] {
                    XCTAssertFalse(text.contains(value), "\(context): \(text)")
                }
            }
        }
        await log.load()
        XCTAssertEqual(log.entries.count, 25)
        assertClean("loaded")
        for failure in 1...5 {
            mode.value = 0
            log.show(only: nil)
            await log.load()
            mode.value = failure
            await log.loadMore()
            XCTAssertNotNil(log.loadMoreError)
            assertClean("load more \(failure)")
            await log.load()
            XCTAssertNotEqual(log.status, .loaded)
            assertClean("refresh \(failure)")
            log.show(only: VisitLogFilter(visitorID: "a1b2c3d4e5f60718"))
            await log.load()
            XCTAssertNotEqual(log.status, .loaded)
            assertClean("filtered \(failure)")
        }
    }

    @MainActor
    func testVisitorLogPagesUntilShortPage() async throws {
        let recorder = RequestRecorder()
        let transport = MockFormHTTPTransport { request in
            let url = request.url!.absoluteString
            recorder.record(url)
            if url.contains("filter_offset=0&") || url.hasSuffix("filter_offset=0") {
                return (Self.visitsJSON(from: 100, count: 25), 200)
            }
            if url.contains("filter_offset=25") {
                // Two new visits arrived meanwhile: the page repeats 77 and 76, already on screen.
                return (Self.visitsJSON(from: 77, count: 25), 200)
            }
            return (Self.visitsJSON(from: 52, count: 4), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let (log, _) = try makeVisitorLog(harness.appState)
        XCTAssertEqual(log.status, .idle)
        XCTAssertTrue(recorder.urls.isEmpty)
        await log.loadMore()
        XCTAssertTrue(recorder.urls.isEmpty, "nothing to continue yet")

        await log.load()
        XCTAssertEqual(log.entries.count, 25)
        XCTAssertTrue(log.canLoadMore)
        await log.loadMore()
        XCTAssertEqual(log.entries.count, 48, "repeated visits are not shown twice")
        XCTAssertTrue(log.canLoadMore, "the server's page was full, even if two visits were known")
        await log.loadMore()
        XCTAssertEqual(log.entries.map(\.id), (49...100).reversed().map(String.init))
        XCTAssertFalse(log.canLoadMore)
        await log.loadMore()
        XCTAssertEqual(recorder.urls.count, 3)
        XCTAssertTrue(recorder.urls[2].contains("filter_offset=50"))
        XCTAssertTrue(recorder.urls.allSatisfy { $0.contains("filter_limit=25") && $0.contains("Live.getLastVisitsDetails") })
    }

    @MainActor
    func testVisitorLogLoadsOnePageAtATimeAndARefreshDropsLoadMore() async throws {
        let transport = ScriptedOverviewHTTPTransport()
        let recorder = RequestRecorder()
        let counted = ConcurrentMockTransport { request in
            recorder.record(request.url!.absoluteString)
            let (data, response) = try await transport.data(for: request)
            return (data, response.statusCode)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: counted))
        defer { harness.cleanup() }
        let (log, _) = try makeVisitorLog(harness.appState)
        await transport.resumeRequest(index: 0, result: .success((Self.visitsJSON(from: 100, count: 25), 200)))
        await log.load()

        let more = Task { await log.loadMore() }
        await transport.waitUntilRequestStarted(index: 1)
        XCTAssertTrue(log.isLoadingMore)
        await log.loadMore()
        XCTAssertEqual(recorder.urls.count, 2, "no second request while one runs")

        let refresh = Task { await log.load() }
        await transport.waitUntilRequestStarted(index: 2)
        XCTAssertFalse(log.isLoadingMore)
        await log.loadMore()
        XCTAssertEqual(recorder.urls.count, 3, "no loadMore during a refresh")
        await transport.resumeRequest(index: 2, result: .success((Self.visitsJSON(from: 110, count: 25), 200)))
        await refresh.value
        await transport.resumeRequest(index: 1, result: .success((Self.visitsJSON(from: 75, count: 25), 200)))
        await more.value
        XCTAssertEqual(log.entries.map(\.id), (86...110).reversed().map(String.init), "the late page is dropped")
        XCTAssertNil(log.loadMoreError)
        XCTAssertEqual(log.status, .loaded)
    }

    @MainActor
    func testVisitorLogUnavailableWhenLiveDisabled() async throws {
        let mode = GoalsMode()
        let refused = "Unable to authenticate with the provided token. It is either invalid or expired."
        let transport = MockFormHTTPTransport { _ in
            let message = mode.value == 0
                ? "Visits log is deactivated globally. A user with super user access can enable this feature in the general settings."
                : refused
            return (Data(#"{"result":"error","message":"\#(message)"}"#.utf8), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let (log, dashboard) = try makeVisitorLog(harness.appState)
        await log.load()
        XCTAssertEqual(log.status, .unavailable)
        XCTAssertFalse(log.canLoadMore)
        XCTAssertNil(dashboard.errorMessage)

        mode.value = 1
        await log.load()
        guard case let .failed(message) = log.status else {
            return XCTFail("expected a failure, got \(log.status)")
        }
        XCTAssertEqual(message, "The server refused the access token. Check the server settings.")
        let diagnostics = harness.appState.formattedDiagnostics()
        XCTAssertTrue(diagnostics.contains("Authentication refused"), diagnostics)
        XCTAssertFalse(diagnostics.contains("provided token"), diagnostics)
    }

    @MainActor
    func testVisitorLogWritesNoCacheFile() async throws {
        let recorder = RequestRecorder()
        let transport = MockFormHTTPTransport { request in
            recorder.record(queryItem("segment", of: request) ?? "")
            return (Self.visitsJSON(from: 100, count: 25), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let saved = SavedSegment(id: 1, name: "DACH", definition: "countryCode==ch,countryCode==de")
        let (log, dashboard) = try makeVisitorLog(harness.appState, segment: saved)
        func files() throws -> [String: Data] {
            var result: [String: Data] = [:]
            for case let path as String in FileManager.default.enumerator(atPath: harness.containerURL.path) ?? .init() {
                result[path] = FileManager.default.contents(atPath: harness.containerURL.appendingPathComponent(path).path) ?? Data()
            }
            return result
        }
        let before = try files()
        let reloads = harness.reloadCount()
        await log.load()
        await log.loadMore()
        log.show(only: VisitLogFilter(visitorID: "a1b2c3d4e5f60718"))
        XCTAssertTrue(log.entries.isEmpty, "the other visitors go at once")
        await log.load()
        XCTAssertEqual(recorder.urls, [
            saved.definition, saved.definition, "\(saved.definition);visitorId==a1b2c3d4e5f60718",
        ])
        XCTAssertEqual(try files(), before)
        XCTAssertEqual(harness.reloadCount(), reloads)
        XCTAssertEqual(dashboard.selectedSegment, saved, "the visitor filter never leaves the log")
        XCTAssertNil(dashboard.makeVisitorLogViewModel().filter)

        log.clear()
        XCTAssertTrue(log.entries.isEmpty)
        XCTAssertNil(log.filter)
        XCTAssertEqual(log.status, .idle)
    }

    @MainActor
    func testVisitorLogInDemoModePagesAndFiltersOffline() async throws {
        let transport = MockFormHTTPTransport { _ in
            XCTFail("Demo Mode must not hit the network")
            throw URLError(.notConnectedToInternet)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let log = SiteDashboardViewModel(
            appState: harness.appState,
            destination: SiteDestination(profileID: DemoDataProvider.demoProfileID, site: DemoDataProvider.sites[0])
        ).makeVisitorLogViewModel()
        await log.load()
        XCTAssertEqual(log.entries.count, 25)
        XCTAssertTrue(log.canLoadMore)
        await log.loadMore()
        XCTAssertEqual(log.entries.count, 30)
        XCTAssertFalse(log.canLoadMore)

        let visitorID = try XCTUnwrap(log.entries.first?.visitorID)
        log.show(only: try XCTUnwrap(VisitLogFilter(visitorID: visitorID)))
        await log.load()
        XCTAssertEqual(log.entries.count, 3)
        XCTAssertTrue(log.entries.allSatisfy { $0.visitorID == visitorID })
    }

    /// A visitor log over a scripted transport, first page (100...76) loaded unless `loaded` is false.
    @MainActor
    private func makeScriptedVisitorLog(
        loaded: Bool = true
    ) async throws -> (log: VisitorLogViewModel, transport: ScriptedOverviewHTTPTransport, cleanup: () -> Void) {
        let transport = ScriptedOverviewHTTPTransport()
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        let (log, _) = try makeVisitorLog(harness.appState)
        if loaded {
            await transport.resumeRequest(index: 0, result: .success((Self.visitsJSON(from: 100, count: 25), 200)))
            await log.load()
        }
        return (log, transport, harness.cleanup)
    }

    @MainActor
    func testVisitorLogClearedWhileLoadingStaysEmpty() async throws {
        let first = try await makeScriptedVisitorLog(loaded: false)
        defer { first.cleanup() }
        let load = Task { await first.log.load() }
        await first.transport.waitUntilRequestStarted(index: 0)
        XCTAssertEqual(first.log.status, .loading)
        first.log.clear()
        await first.transport.resumeRequest(index: 0, result: .success((Self.visitsJSON(from: 100, count: 25), 200)))
        await load.value
        XCTAssertTrue(first.log.entries.isEmpty)
        XCTAssertEqual(first.log.status, .idle)

        let second = try await makeScriptedVisitorLog()
        defer { second.cleanup() }
        let more = Task { await second.log.loadMore() }
        await second.transport.waitUntilRequestStarted(index: 1)
        second.log.clear()
        await second.transport.resumeRequest(index: 1, result: .success((Self.visitsJSON(from: 75, count: 25), 200)))
        await more.value
        XCTAssertTrue(second.log.entries.isEmpty)
        XCTAssertEqual(second.log.status, .idle)
        XCTAssertFalse(second.log.isLoadingMore)
        XCTAssertFalse(second.log.canLoadMore)
    }

    /// A pull to refresh that was waiting for its turn when the screen closed must not bring the visits back.
    @MainActor
    func testVisitorLogRefreshQueuedWhileClosingLoadsNothing() async throws {
        let recorder = RequestRecorder()
        let transport = MockFormHTTPTransport { request in
            recorder.record(Self.sent(request))
            return (Self.visitsJSON(from: 100, count: 25), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let (log, _) = try makeVisitorLog(harness.appState)
        await log.load()
        XCTAssertEqual(log.entries.count, 25)
        let queued = Task { await log.load() }
        log.clear()
        await queued.value
        XCTAssertTrue(log.entries.isEmpty)
        XCTAssertEqual(log.status, .idle)
        XCTAssertEqual(recorder.urls.count, 1)

        // The same screen again.
        log.open()
        await log.load()
        XCTAssertEqual(log.entries.count, 25)
    }

    /// The dashboard must not stack its cards lazily: with VoiceOver on, collapsing What Changed then hung the app.
    /// The hang needs an outside accessibility client, so this checks the cause: a lazy stack only estimates its
    /// height, and the estimate moves while scrolling.
    @MainActor
    func testDashboardHeightDoesNotChangeWhileScrolling() async throws {
        let harness = makeHarness()
        defer { harness.cleanup() }
        harness.appState.enterDemoMode()
        let vm = SiteDashboardViewModel(
            appState: harness.appState,
            destination: SiteDestination(profileID: DemoDataProvider.demoProfileID, site: DemoDataProvider.sites[0]),
            preset: .last7
        )
        await vm.loadAll()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(
            rootView: NavigationStack { SiteDashboardView(viewModel: vm) }.environment(harness.appState)
        )
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(800))

        func tallest(_ view: UIView) -> UIScrollView? {
            (view.subviews.compactMap(tallest) + [view as? UIScrollView].compactMap { $0 })
                .max { $0.contentSize.height < $1.contentSize.height }
        }
        let scroll = try XCTUnwrap(tallest(window))
        let height = scroll.contentSize.height
        XCTAssertGreaterThan(height, window.bounds.height * 2, "all cards are there")
        for y in stride(from: 0, to: height - window.bounds.height, by: 300) {
            scroll.contentOffset.y = y
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(scroll.contentSize.height, height, accuracy: 1, "at \(y)")
        }
    }

    @MainActor
    func testVisitorLogCancelledRefreshRestoresTheStatusBeforeIt() async throws {
        let page = Self.visitsJSON(from: 100, count: 25)
        let answers: [(Data, Int, VisitorLogViewModel.Status)] = [
            (Data("[]".utf8), 200, .loaded),
            (Data(#"{"result":"error","message":"off"}"#.utf8), 200, .unavailable),
            (Data(), 500, .failed("HTTP error 500.")),
        ]
        for (body, code, expected) in answers {
            let (log, transport, cleanup) = try await makeScriptedVisitorLog(loaded: false)
            defer { cleanup() }
            await transport.resumeRequest(index: 0, result: .success((body, code)))
            await log.load()
            XCTAssertEqual(log.status, expected)
            // The second refresh replaces the first and is then cancelled itself.
            let replaced = Task { await log.load() }
            await transport.waitUntilRequestStarted(index: 1)
            let refresh = Task { await log.load() }
            await transport.waitUntilRequestStarted(index: 2)
            XCTAssertEqual(log.status, .loading)
            refresh.cancel()
            await transport.resumeRequest(index: 1, result: .success((page, 200)))
            await transport.resumeRequest(index: 2, result: .failure(URLError(.cancelled)))
            await replaced.value
            await refresh.value
            XCTAssertEqual(log.status, expected)
            XCTAssertTrue(log.entries.isEmpty)
        }
    }

    @MainActor
    func testVisitorLogLoadMoreAfterAFailedRefreshIsLoadedAgain() async throws {
        let (log, transport, cleanup) = try await makeScriptedVisitorLog()
        defer { cleanup() }
        await transport.resumeRequest(index: 1, result: .success((Data(), 500)))
        await log.load()
        XCTAssertEqual(log.status, .failed("HTTP error 500."))
        XCTAssertEqual(log.entries.count, 25)
        await transport.resumeRequest(index: 2, result: .success((Self.visitsJSON(from: 75, count: 3), 200)))
        await log.loadMore()
        XCTAssertEqual(log.entries.count, 28)
        XCTAssertEqual(log.status, .loaded)
    }

    @MainActor
    func testVisitorLogUnknownPlaceHasNoFlag() throws {
        func label(_ fields: String) throws -> String {
            let json = #"{"idVisit":1,"lastActionTimestamp":1800000000\#(fields)}"#
            return try JSONDecoder().decode(VisitLogEntry.self, from: Data(json.utf8)).placeLabel
        }
        XCTAssertEqual(try label(#","countryCode":"xx","country":"Unknown","city":null"#), "Unknown")
        XCTAssertEqual(try label(#","countryCode":"ch","country":"Switzerland","city":"Bern""#), "🇨🇭 Bern")
        XCTAssertEqual(try label(""), "(Unknown)")
    }

    @MainActor
    func testVisitorLogCopyStaysOnThisDeviceAndExpires() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var writes: [(items: [[String: Any]], options: [UIPasteboard.OptionsKey: Any])] = []
        VisitorLogClipboard.copy("203.0.113.7", now: now) { writes.append(($0, $1)) }
        let write = try XCTUnwrap(writes.first)
        XCTAssertEqual(writes.count, 1)
        XCTAssertEqual(write.items.count, 1)
        XCTAssertEqual(write.items.first?["public.utf8-plain-text"] as? String, "203.0.113.7")
        XCTAssertEqual(write.options[.localOnly] as? Bool, true)
        XCTAssertEqual(write.options[.expirationDate] as? Date, now.addingTimeInterval(120))
    }

    // MARK: - Real-time visitors

    @MainActor
    private func makeLiveHarness(
        responseBody: String,
        statusCode: Int = 200,
        counter: LiveRequestCounter
    ) throws -> (harness: (appState: AppState, cleanup: () -> Void), profile: ServerProfile) {
        let transport = MockFormHTTPTransport { request in
            let sent = (request.url?.absoluteString ?? "") + (request.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? "")
            if sent.contains("Live.getCounters") {
                counter.increment()
                return (Data(responseBody.utf8), statusCode)
            }
            return (Data("{}".utf8), 200)
        }
        let full = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        let profile = ServerProfile(
            id: UUID(),
            name: "Live",
            baseURL: URL(string: "https://live.example.com")!,
            authStyle: .postBody,
            allowInsecureHTTP: false,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        try full.appState.saveProfile(profile, token: "live-tok", discoveredSites: [])
        return ((full.appState, full.cleanup), profile)
    }

    @MainActor
    func testLivePollingRepeatsAndStopsWhenTheScreenGoesAway() async throws {
        let counter = LiveRequestCounter()
        let (harness, profile) = try makeLiveHarness(
            responseBody: #"[{"visits":"11","actions":"30","visitors":"9"}]"#,
            counter: counter
        )
        defer { harness.cleanup() }
        let site = MatomoSite(id: 3, name: "Live Site", mainURL: "https://live.example.com")
        // The injected sleep stands in for the 30 s interval.
        let vm = SiteDashboardViewModel(
            appState: harness.appState,
            destination: SiteDestination(profileID: profile.id, site: site),
            preset: .today,
            liveSleep: { _ in try await Task.sleep(for: .milliseconds(5)) }
        )

        let polling = Task { await vm.pollLiveVisitors() }
        let deadline = Date().addingTimeInterval(5)
        while counter.count < 3, Date() < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertGreaterThanOrEqual(counter.count, 3, "polls again after each interval")
        XCTAssertEqual(vm.liveVisitors, 9)

        // Leaving the screen (or the app going inactive) cancels the `.task`: no request after that.
        polling.cancel()
        await polling.value
        let afterStop = counter.count
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(counter.count, afterStop)
    }

    @MainActor
    func testLivePollingIsOnlyForTodayAndStopsWhenMatomoRefuses() async throws {
        let counter = LiveRequestCounter()
        let (harness, profile) = try makeLiveHarness(
            responseBody: #"{"result":"error","message":"The plugin Live is not enabled."}"#,
            counter: counter
        )
        defer { harness.cleanup() }
        let site = MatomoSite(id: 3, name: "Live Site", mainURL: "https://live.example.com")
        let vm = SiteDashboardViewModel(
            appState: harness.appState,
            destination: SiteDestination(profileID: profile.id, site: site),
            preset: .last7,
            liveSleep: { _ in try await Task.sleep(for: .milliseconds(5)) }
        )

        await vm.pollLiveVisitors()
        XCTAssertEqual(counter.count, 0, "no real-time requests outside today")
        XCTAssertNil(vm.liveVisitors)

        // Plugin disabled: one request, the pill stays hidden, and polling ends by itself.
        vm.preset = .today
        await vm.pollLiveVisitors()
        XCTAssertEqual(counter.count, 1)
        XCTAssertNil(vm.liveVisitors)
    }

    @MainActor
    func testLivePollingStopsAfterOneRefusedToken() async throws {
        let counter = LiveRequestCounter()
        let (harness, profile) = try makeLiveHarness(
            responseBody: #"{"result":"error","message":"Invalid token_auth: the token has expired."}"#,
            statusCode: 403,
            counter: counter
        )
        defer { harness.cleanup() }
        let site = MatomoSite(id: 3, name: "Live Site", mainURL: "https://live.example.com")
        let vm = SiteDashboardViewModel(
            appState: harness.appState,
            destination: SiteDestination(profileID: profile.id, site: site),
            preset: .today,
            liveSleep: { _ in try await Task.sleep(for: .milliseconds(5)) }
        )

        await vm.pollLiveVisitors()
        XCTAssertEqual(counter.count, 1, "an expired token ends polling after the first answer")
        XCTAssertNil(vm.liveVisitors)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(counter.count, 1)

        // A server error (5xx) is temporary and keeps polling.
        let serverCounter = LiveRequestCounter()
        let (serverHarness, serverProfile) = try makeLiveHarness(
            responseBody: "Bad Gateway", statusCode: 502, counter: serverCounter
        )
        defer { serverHarness.cleanup() }
        let other = SiteDashboardViewModel(
            appState: serverHarness.appState,
            destination: SiteDestination(profileID: serverProfile.id, site: site),
            preset: .today,
            liveSleep: { _ in try await Task.sleep(for: .milliseconds(5)) }
        )
        let polling = Task { await other.pollLiveVisitors() }
        let deadline = Date().addingTimeInterval(5)
        while serverCounter.count < 3, Date() < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        polling.cancel()
        await polling.value
        XCTAssertGreaterThanOrEqual(serverCounter.count, 3)
    }

    @MainActor
    func testLiveVisitorsInDemoModeAreFixedAndOffline() async {
        let harness = makeHarness()
        defer { harness.cleanup() }
        harness.appState.enterDemoMode()
        let site = DemoDataProvider.sites[1]
        let vm = SiteDashboardViewModel(
            appState: harness.appState,
            destination: SiteDestination(profileID: DemoDataProvider.demoProfileID, site: site),
            preset: .today
        )
        await vm.pollLiveVisitors()
        XCTAssertEqual(vm.liveVisitors, DemoDataProvider.liveVisitors(siteID: site.id))
    }

    @MainActor
    func testDiagnosticsIncludeLatestWidgetFailureRedacted() throws {
        let harness = makeHarness()
        defer { harness.cleanup() }
        XCTAssertTrue(harness.appState.formattedDiagnostics().contains("Widget: None"))

        let token = "widgetTok9876543210fedcba"
        let profile = ServerProfile(
            id: UUID(),
            name: "Widget Host",
            baseURL: URL(string: "https://widgets.example.com")!,
            authStyle: .postBody,
            allowInsecureHTTP: false,
            createdAt: Date()
        )
        try harness.appState.saveProfile(profile, token: token, discoveredSites: [])
        let log = harness.appState.widgetDiagnosticsLog
        log.record(WidgetDiagnosticEntry(
            kind: "site",
            profileHost: "old.example.com",
            redactedError: "Older failure",
            at: Date(timeIntervalSince1970: 1_800_000_000)
        ))
        // An entry that slipped through unredacted is still cleaned by the report.
        log.record(WidgetDiagnosticEntry(
            kind: "topSites",
            profileHost: "widgets.example.com",
            redactedError: "Matomo API error: bad token \(token)",
            at: Date(timeIntervalSince1970: 1_800_000_600)
        ))

        let report = harness.appState.formattedDiagnostics()
        XCTAssertTrue(report.contains("Widget: 2027-01-15T08:10:00Z topSites widgets.example.com: Matomo API error"))
        XCTAssertFalse(report.contains(token))
        XCTAssertFalse(report.contains("Older failure"))
    }

    // MARK: - ServerFormViewModel Tests

    @MainActor
    func testServerFormRequiresOptInForLANAndTailscaleHTTPAndAllowsAfterToggle() {
        let vm = ServerFormViewModel()
        vm.urlText = "http://100.64.0.5"
        vm.tokenText = "tailscale-token"

        XCTAssertEqual(
            vm.transportValidation,
            .requiresOptInWarning(hostDescription: "Tailscale IP (100.64.0.5)")
        )
        XCTAssertTrue(vm.shouldShowInsecureHTTPToggle)
        XCTAssertFalse(vm.canSave)

        vm.allowInsecureHTTP = true

        XCTAssertEqual(vm.transportValidation, .allowed)
        XCTAssertTrue(vm.canSave)

        vm.urlText = "http://matomo.tailnet.ts.net"
        XCTAssertEqual(vm.transportValidation, .allowed)
        XCTAssertTrue(vm.canSave)

        let lan: [(url: String, description: String)] = [
            ("http://192.168.1.20", "private LAN IP (192.168.1.20)"),
            ("http://localhost:8080", "localhost"),
            ("http://nas.local", "mDNS local host (nas.local)"),
        ]
        for entry in lan {
            let lanVM = ServerFormViewModel()
            lanVM.urlText = entry.url
            lanVM.tokenText = "lan-token"

            XCTAssertEqual(lanVM.transportValidation, .requiresOptInWarning(hostDescription: entry.description), entry.url)
            XCTAssertTrue(lanVM.shouldShowInsecureHTTPToggle, entry.url)
            XCTAssertFalse(lanVM.canSave, entry.url)

            lanVM.allowInsecureHTTP = true
            XCTAssertEqual(lanVM.transportValidation, .allowed, entry.url)
            XCTAssertTrue(lanVM.shouldShowInsecureHTTPToggle, entry.url)
            XCTAssertTrue(lanVM.canSave, entry.url)
        }
    }

    @MainActor
    func testServerFormBlocksPublicHTTPEvenWithToggleAndDisablesSave() {
        for rawURL in ["http://matomo.example.com", "http://100.128.0.1", "http://8.8.8.8"] {
            let vm = ServerFormViewModel()
            vm.urlText = rawURL
            vm.tokenText = "public-token"
            vm.allowInsecureHTTP = true

            XCTAssertEqual(
                vm.transportValidation,
                .blocked(reason: "Plain HTTP is only allowed on your local network or Tailscale. Use HTTPS."),
                rawURL
            )
            XCTAssertFalse(vm.shouldShowInsecureHTTPToggle, rawURL)
            XCTAssertFalse(vm.canSave, rawURL)
        }
    }

    @MainActor
    func testExistingPublicHTTPProfileIsRefusedAndOffersEditServer() async throws {
        final class Counter: @unchecked Sendable {
            var requests = 0
        }
        let counter = Counter()
        let transport = MockFormHTTPTransport { _ in
            counter.requests += 1
            return (Data("[]".utf8), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }

        // A profile with plain HTTP to a public host (e.g. restored from an older build).
        let profile = ServerProfile(
            id: UUID(),
            name: "Public",
            baseURL: URL(string: "http://matomo.example.com")!,
            authStyle: .postBody,
            allowInsecureHTTP: true,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        try harness.appState.saveProfile(profile, token: "public-tok", discoveredSites: [])

        let vm = OverviewViewModel(appState: harness.appState, period: .today)
        await vm.load()

        XCTAssertEqual(counter.requests, 0)
        XCTAssertTrue(vm.isTransportBlocked)
        XCTAssertEqual(vm.errorMessage, "Plain HTTP is only allowed on your local network or Tailscale. Use HTTPS.")

        let dashboardVM = SiteDashboardViewModel(
            appState: harness.appState,
            profileID: profile.id,
            site: MatomoSite(id: 1, name: "Public Site", mainURL: "http://matomo.example.com")
        )
        await dashboardVM.load()
        XCTAssertEqual(counter.requests, 0)
        XCTAssertTrue(dashboardVM.isTransportBlocked)

        // Any later success or reset clears it.
        harness.appState.enterDemoMode()
        await vm.load()
        XCTAssertFalse(vm.isTransportBlocked)
    }

    @MainActor
    func testExistingLANHTTPProfileWithOptInLoadsWithoutEditServerHint() async throws {
        final class Counter: @unchecked Sendable {
            var requests = 0
        }
        let counter = Counter()
        let transport = MockFormHTTPTransport { _ in
            counter.requests += 1
            return (Data("[]".utf8), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }

        let profile = ServerProfile(
            id: UUID(),
            name: "NAS",
            baseURL: URL(string: "http://192.168.1.10")!,
            authStyle: .postBody,
            allowInsecureHTTP: true,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        try harness.appState.saveProfile(profile, token: "nas-tok", discoveredSites: [])

        let vm = OverviewViewModel(appState: harness.appState, period: .today)
        await vm.load()

        XCTAssertGreaterThan(counter.requests, 0)
        XCTAssertFalse(vm.isTransportBlocked)
    }

    @MainActor
    func testServerFormTestAndSaveAutoFillsHostResolvesAuthSavesSitesAndReloadsWidgets() async throws {
        let transport = MockFormHTTPTransport { request in
            if request.httpMethod == "POST" {
                let errorJSON = #"{"result":"error","message":"POST body auth rejected"}"#
                return (Data(errorJSON.utf8), 200)
            }
            if request.value(forHTTPHeaderField: "Authorization") == "Bearer valid-token-123" {
                let sitesJSON = #"[{"idsite":"1","name":"Main Site","main_url":"https://main.example.com"},{"idsite":"2","name":"Blog","main_url":"https://blog.example.com"}]"#
                return (Data(sitesJSON.utf8), 200)
            }
            return (Data(#"{"result":"error","message":"Unauthorized"}"#.utf8), 401)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }

        let vm = ServerFormViewModel()
        vm.urlText = "https://stats.example.com/matomo"
        vm.nameText = "   "
        vm.tokenText = "valid-token-123"
        vm.authSelection = .auto

        let saved = await vm.testAndSave(into: harness.appState)

        XCTAssertTrue(saved)
        XCTAssertEqual(vm.nameText, "stats.example.com")
        XCTAssertEqual(vm.testState, .succeeded(siteCount: 2, resolvedAuthStyle: .header))
        XCTAssertEqual(harness.appState.profiles.count, 1)

        let savedProfile = try XCTUnwrap(harness.appState.profiles.first)
        XCTAssertEqual(savedProfile.name, "stats.example.com")
        XCTAssertEqual(savedProfile.authStyle, .header)
        XCTAssertEqual(savedProfile.baseURL.absoluteString, "https://stats.example.com/matomo")
        XCTAssertEqual(try harness.tokenStore.loadToken(for: savedProfile.id), "valid-token-123")
        XCTAssertEqual(harness.snapshotCache.loadSites(for: savedProfile.id).count, 2)
        XCTAssertEqual(harness.reloadCount(), 1)
    }

    @MainActor
    func testServerFormAddsHTTPSToAnAddressWithoutScheme() async throws {
        let transport = MockFormHTTPTransport { request in
            XCTAssertEqual(request.url?.scheme, "https")
            XCTAssertEqual(request.url?.host(), "stats.example.com")
            XCTAssertEqual(request.url?.port, 8443)
            return (Data(#"[{"idsite":"1","name":"Main Site","main_url":"https://main.example.com"}]"#.utf8), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }

        let vm = ServerFormViewModel()
        vm.urlText = "  stats.example.com:8443/matomo "
        vm.tokenText = "valid-token-123"
        XCTAssertEqual(vm.transportValidation, .allowed)
        XCTAssertTrue(vm.canSave)

        let saved = await vm.testAndSave(into: harness.appState)

        XCTAssertTrue(saved)
        let savedProfile = try XCTUnwrap(harness.appState.profiles.first)
        XCTAssertEqual(savedProfile.baseURL.absoluteString, "https://stats.example.com:8443/matomo")
        XCTAssertEqual(savedProfile.name, "stats.example.com")

        // Plain HTTP is never assumed, and a typed scheme stays.
        vm.urlText = "http://192.168.1.20"
        XCTAssertEqual(vm.parsedURL?.scheme, "http")
        vm.urlText = "ftp://stats.example.com"
        XCTAssertNotEqual(vm.transportValidation, .allowed)
    }

    @MainActor
    func testServerFormTestAndSaveResolvesPostBodyWhenSupported() async throws {
        let transport = MockFormHTTPTransport { request in
            XCTAssertEqual(request.httpMethod, "POST")
            let sitesJSON = #"[{"idsite":"4","name":"Shop","main_url":"https://shop.example.com"}]"#
            return (Data(sitesJSON.utf8), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }

        let vm = ServerFormViewModel()
        vm.urlText = "https://matomo.example.org"
        vm.nameText = "My Matomo"
        vm.tokenText = "post-tok"
        vm.authSelection = .auto

        let saved = await vm.testAndSave(into: harness.appState)

        XCTAssertTrue(saved)
        XCTAssertEqual(vm.nameText, "My Matomo")
        XCTAssertEqual(vm.testState, .succeeded(siteCount: 1, resolvedAuthStyle: .postBody))
        let profile = try XCTUnwrap(harness.appState.profiles.first)
        XCTAssertEqual(profile.authStyle, .postBody)
        XCTAssertEqual(harness.reloadCount(), 1)
    }

    @MainActor
    func testServerFormRejectsZeroSitesAndDoesNotSaveProfile() async throws {
        let transport = MockFormHTTPTransport { _ in
            (Data("[]".utf8), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }

        let vm = ServerFormViewModel()
        vm.urlText = "https://empty.example.com"
        vm.tokenText = "no-view-access-token"
        vm.authSelection = .postBody

        let saved = await vm.testAndSave(into: harness.appState)

        XCTAssertFalse(saved)
        XCTAssertEqual(vm.testState, .failed("Connected, but this token cannot view any site."))
        XCTAssertTrue(harness.appState.profiles.isEmpty)
        XCTAssertNil(harness.registry.load().profiles.first)
        XCTAssertEqual(harness.reloadCount(), 0)
        XCTAssertTrue(vm.canSave, "the form stays editable; there is no way to save without a successful test")
    }

    @MainActor
    func testServerFormFailedTestAndSaveRecordsRedactedDiagnosticAndLeavesProfilesUnchanged() async throws {
        let secretToken = "super-secret-xyz"
        let transport = MockFormHTTPTransport { _ in
            let leaky = #"{"result":"error","message":"Bad token_auth=\#(secretToken) for Authorization: Bearer \#(secretToken)"}"#
            return (Data(leaky.utf8), 401)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }

        let vm = ServerFormViewModel()
        vm.urlText = "https://broken.example.com"
        vm.tokenText = secretToken
        vm.authSelection = .postBody

        let saved = await vm.testAndSave(into: harness.appState)

        XCTAssertFalse(saved)
        XCTAssertTrue(harness.appState.profiles.isEmpty)
        XCTAssertEqual(harness.reloadCount(), 0)

        let diagnostic = try XCTUnwrap(harness.appState.lastRedactedDiagnostic)
        XCTAssertFalse(diagnostic.contains(secretToken))
        XCTAssertTrue(diagnostic.contains("[REDACTED]"))

        guard case .failed(let message) = vm.testState else {
            return XCTFail("Expected .failed test state")
        }
        XCTAssertFalse(message.contains(secretToken))
        XCTAssertTrue(message.contains("[REDACTED]"))
    }

    @MainActor
    func testServerFormEditingExistingProfilePreservesTokenWhenBlank() async throws {
        let transport = MockFormHTTPTransport { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer kept-token")
            let sitesJSON = #"[{"idsite":"9","name":"Docs","main_url":"https://docs.example.com"}]"#
            return (Data(sitesJSON.utf8), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }

        let existing = ServerProfile(
            id: UUID(),
            name: "Old Name",
            baseURL: URL(string: "https://edit.example.com")!,
            authStyle: .postBody,
            allowInsecureHTTP: false,
            createdAt: Date(timeIntervalSince1970: 1_700_000_800)
        )
        try harness.appState.saveProfile(existing, token: "kept-token", discoveredSites: [])

        let vm = ServerFormViewModel(existingProfile: existing)
        XCTAssertEqual(vm.urlText, "https://edit.example.com")
        XCTAssertEqual(vm.nameText, "Old Name")
        XCTAssertEqual(vm.tokenText, "")
        XCTAssertEqual(vm.authSelection, .postBody)
        XCTAssertTrue(vm.canSave)

        vm.nameText = "New Name"
        vm.authSelection = .header

        let saved = await vm.testAndSave(into: harness.appState)

        XCTAssertTrue(saved)
        let updated = try XCTUnwrap(harness.appState.profiles.first)
        XCTAssertEqual(updated.id, existing.id)
        XCTAssertEqual(updated.name, "New Name")
        XCTAssertEqual(updated.authStyle, .header)
        XCTAssertEqual(try harness.tokenStore.loadToken(for: existing.id), "kept-token")
    }

    @MainActor
    func testServerFormChangingHostRequiresTokenReentryAndSendsNoRequest() async throws {
        final class Counter: @unchecked Sendable { var value = 0 }
        let requests = Counter()
        let transport = MockFormHTTPTransport { _ in
            requests.value += 1
            return (Data(#"[{"idsite":"1","name":"Main","main_url":"https://main.example.com"}]"#.utf8), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }

        let existing = ServerProfile(
            id: UUID(),
            name: "Origin",
            baseURL: URL(string: "https://stats.example.com/matomo")!,
            authStyle: .postBody,
            allowInsecureHTTP: false,
            createdAt: Date(timeIntervalSince1970: 1_700_000_900)
        )
        try harness.appState.saveProfile(existing, token: "origin-bound-token", discoveredSites: [])

        let vm = ServerFormViewModel(existingProfile: existing)
        XCTAssertFalse(vm.requiresTokenReentry)
        XCTAssertEqual(vm.tokenPlaceholder, "Auth Token (leave blank to keep existing)")

        for changed in ["https://evil.example.net/matomo", "http://stats.example.com/matomo", "https://stats.example.com:8443/matomo"] {
            vm.urlText = changed
            XCTAssertTrue(vm.requiresTokenReentry, changed)
        }
        vm.urlText = "https://STATS.example.com:443/matomo"
        XCTAssertFalse(vm.requiresTokenReentry, "case and the default port do not change the origin")

        vm.urlText = "https://evil.example.net/matomo"
        XCTAssertEqual(vm.tokenPlaceholder, "Auth Token (required, server address changed)")
        XCTAssertFalse(vm.canSave)

        let saved = await vm.testAndSave(into: harness.appState)
        XCTAssertFalse(saved)
        XCTAssertEqual(requests.value, 0, "the stored token must never be sent to a new origin")
        XCTAssertEqual(vm.testState, .failed(MatomoError.missingCredentials.errorDescription!))
        XCTAssertEqual(harness.appState.profiles.first?.baseURL, existing.baseURL)

        // With a newly entered token the change is allowed.
        vm.tokenText = "new-origin-token"
        XCTAssertTrue(vm.canSave)
        let savedWithToken = await vm.testAndSave(into: harness.appState)
        XCTAssertTrue(savedWithToken)
        XCTAssertEqual(requests.value, 1)
        XCTAssertEqual(try harness.tokenStore.loadToken(for: existing.id), "new-origin-token")
    }

    @MainActor
    func testServerFormChangingPathKeepsStoredToken() async throws {
        let transport = MockFormHTTPTransport { request in
            XCTAssertEqual(String(data: request.httpBody ?? Data(), encoding: .utf8), "token_auth=kept-path-token")
            return (Data(#"[{"idsite":"1","name":"Main","main_url":"https://main.example.com"}]"#.utf8), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }

        let existing = ServerProfile(
            id: UUID(),
            name: "Path",
            baseURL: URL(string: "https://stats.example.com/old")!,
            authStyle: .postBody,
            allowInsecureHTTP: false,
            createdAt: Date(timeIntervalSince1970: 1_700_000_950)
        )
        try harness.appState.saveProfile(existing, token: "kept-path-token", discoveredSites: [])

        let vm = ServerFormViewModel(existingProfile: existing)
        vm.urlText = "https://stats.example.com/new/matomo"
        XCTAssertFalse(vm.requiresTokenReentry)
        XCTAssertTrue(vm.canSave)

        let saved = await vm.testAndSave(into: harness.appState)
        XCTAssertTrue(saved)
        XCTAssertEqual(harness.appState.profiles.first?.baseURL.absoluteString, "https://stats.example.com/new/matomo")
        XCTAssertEqual(try harness.tokenStore.loadToken(for: existing.id), "kept-path-token")
    }

    @MainActor
    func testServerFormCancellingInFlightTestAndSaveDoesNotPersistProfile() async {
        let transport = GatedMockFormHTTPTransport()
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }

        let vm = ServerFormViewModel()
        vm.urlText = "https://cancelled.example.com"
        vm.tokenText = "cancel-tok"
        vm.authSelection = .postBody

        let saveTask = Task {
            await vm.testAndSave(into: harness.appState)
        }

        await transport.waitUntilRequestStarted()
        XCTAssertEqual(vm.testState, .testing)

        saveTask.cancel()
        await transport.resumeWithSuccessResponse()

        let saved = await saveTask.value
        XCTAssertFalse(saved)
        XCTAssertTrue(harness.appState.profiles.isEmpty)
        XCTAssertEqual(harness.reloadCount(), 0)
        XCTAssertNil(harness.appState.lastRedactedDiagnostic)
        XCTAssertEqual(vm.testState, .idle)
    }

    // MARK: - OverviewViewModel & SiteDashboardViewModel Tests

    @MainActor
    func testForegroundAfterThresholdReloads() {
        let harness = makeHarness()
        defer { harness.cleanup() }
        let appState = harness.appState
        let start = Date(timeIntervalSince1970: 1_800_000_000)

        // Short trip to the background: no reload.
        XCTAssertFalse(appState.activityChanged(isActive: false, now: start))
        XCTAssertFalse(appState.activityChanged(isActive: false, now: start + 100))
        XCTAssertFalse(appState.activityChanged(isActive: true, now: start + 200))
        XCTAssertEqual(appState.foregroundRefreshNonce, 0)

        // More than five minutes away: one reload, measured from the first notice.
        appState.activityChanged(isActive: false, now: start + 1_000)
        appState.activityChanged(isActive: false, now: start + 1_250)
        XCTAssertTrue(appState.activityChanged(isActive: true, now: start + 1_301))
        XCTAssertEqual(appState.foregroundRefreshNonce, 1)

        // Becoming active again without having been away does nothing, as when UIKit and AppKit both say so.
        XCTAssertFalse(appState.activityChanged(isActive: true, now: start + 1_301))
        XCTAssertFalse(appState.activityChanged(isActive: true, now: start + 5_000))
        XCTAssertEqual(appState.foregroundRefreshNonce, 1)
    }

    /// The numbers on screen are of the day they were loaded on.
    @MainActor
    func testANewDayReloadsOnceWhetherTheAppIsInUseOrComesBack() throws {
        let harness = makeHarness()
        defer { harness.cleanup() }
        let appState = harness.appState
        let midnight = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_800_000_000))
        appState.activityChanged(isActive: true, now: midnight - 100)

        // In use: at once, and not again for another notice of the same day.
        appState.dayChanged(now: midnight)
        appState.dayChanged(now: midnight + 1)
        XCTAssertEqual(appState.foregroundRefreshNonce, 1)
        appState.activityChanged(isActive: false, now: midnight + 10)
        XCTAssertFalse(appState.activityChanged(isActive: true, now: midnight + 20))
        XCTAssertEqual(appState.foregroundRefreshNonce, 1)

        // Behind another app: nothing until it is in front again, however short that was.
        let next = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1, to: midnight))
        appState.activityChanged(isActive: false, now: next - 30)
        appState.dayChanged(now: next)
        XCTAssertEqual(appState.foregroundRefreshNonce, 1)
        XCTAssertTrue(appState.activityChanged(isActive: true, now: next + 30))
        XCTAssertEqual(appState.foregroundRefreshNonce, 2)
        // The notice of the day arrives late.
        appState.dayChanged(now: next + 31)
        XCTAssertEqual(appState.foregroundRefreshNonce, 2)
    }

    /// Launched in the background before the first unlock, the app can't read its servers; opened later, it has them.
    @MainActor
    func testServersThatCouldNotBeReadAtLaunchAreThereWhenTheAppIsOpened() throws {
        let harness = makeHarness()
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        let files = try FileManager.default.contentsOfDirectory(at: harness.containerURL, includingPropertiesForKeys: [.isRegularFileKey])
            .filter { try $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true }
        func setPermissions(_ permissions: Int) throws {
            for file in files {
                try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: file.path)
            }
        }
        try setPermissions(0o000)
        let routes = PendingRouteStore(containerURL: harness.containerURL)
        // A link or a control can come before the app counts as active.
        let launches = (0 ..< 3).map { _ in
            AppState(
                profileRegistry: ProfileRegistry(containerURL: harness.containerURL), snapshotCache: harness.snapshotCache,
                tokenStore: harness.tokenStore, alertStore: AlertStore(containerURL: harness.containerURL),
                sitePreferencesStore: SitePreferencesStore(containerURL: harness.containerURL), pendingRouteStore: routes, assistant: StubAssistant(), searchIndex: RecordingSearchIndex(), defaults: nil, reloadWidgets: {}
            )
        }
        XCTAssertEqual(launches.map(\.profiles), [[], [], []])
        try setPermissions(0o644)
        let route = DeepLinkRoute.overview(profileID: profile.id)
        launches[0].activityChanged(isActive: true)
        XCTAssertTrue(launches[1].handleDeepLink(route.url))
        try routes.save(url: route.url)
        XCTAssertTrue(launches[2].openPendingRoute())
        for launched in launches {
            XCTAssertEqual(launched.profiles, [profile])
            XCTAssertEqual(launched.activeProfileID, profile.id)
            XCTAssertFalse(launched.shouldShowWelcome)
        }
    }

    // MARK: - Servers that change

    /// Everything but the list of servers can be written: the server keeps the token it had, a new one leaves none.
    @MainActor
    func testAServerThatCannotBeSavedStaysAsItWas() throws {
        let harness = makeHarness()
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        let site = MatomoSite(id: 3, name: "Shop", mainURL: "")
        try harness.snapshotCache.saveSites([site], for: profile.id)
        func setPermissions(_ permissions: Int) throws {
            try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: harness.containerURL.path)
        }
        try setPermissions(0o555)
        defer { try? setPermissions(0o755) }
        let moved = ServerProfile(
            id: profile.id, name: "Moved", baseURL: URL(string: "https://new.example.com")!,
            authStyle: .postBody, allowInsecureHTTP: false, createdAt: profile.createdAt
        )
        XCTAssertThrowsError(try harness.appState.saveProfile(moved, token: "another-tok", discoveredSites: []))
        XCTAssertEqual(harness.appState.profiles, [profile])
        XCTAssertEqual(try harness.tokenStore.loadToken(for: profile), "reports-tok")
        XCTAssertEqual(harness.snapshotCache.loadSites(for: profile.id), [site])

        let new = ServerProfile(
            id: UUID(), name: "New", baseURL: URL(string: "https://new.example.com")!,
            authStyle: .postBody, allowInsecureHTTP: false, createdAt: profile.createdAt
        )
        XCTAssertThrowsError(try harness.appState.saveProfile(new, token: "new-tok", discoveredSites: []))
        XCTAssertNil(try harness.tokenStore.loadToken(for: new))
    }

    /// The widget log names servers by their host; it goes with the last server that has it.
    @MainActor
    func testDeletingAServerRemovesItsHostFromTheWidgetLog() throws {
        let harness = makeHarness()
        defer { harness.cleanup() }
        let one = try makeReportsProfile(harness.appState), other = try makeReportsProfile(harness.appState)
        let log = WidgetDiagnosticsLog(containerURL: harness.containerURL)
        for host in ["reports.example.com", "else.example.com"] {
            log.record(WidgetDiagnosticEntry(kind: "site", profileHost: host, redactedError: "offline", at: Date()))
        }
        try harness.appState.deleteProfile(one.id)
        XCTAssertEqual(log.load().count, 2)
        try harness.appState.deleteProfile(other.id)
        XCTAssertEqual(log.load().map(\.profileHost), ["else.example.com"])
    }

    @MainActor
    func testAnotherAddressForgetsWhatTheOldOneSaid() throws {
        let harness = makeHarness()
        defer { harness.cleanup() }
        let appState = harness.appState
        let old = try makeReportsProfile(appState)
        try harness.snapshotCache.saveDashboard(SiteDashboardSnapshot(
            profileID: old.id, siteID: 3, preset: .today, summary: VisitsSummary(visits: 12), actionsSummary: nil, sparkline: [],
            topPages: [], topReferrers: [], topCountries: [], fetchedAt: Date()
        ))
        try harness.snapshotCache.saveEcommerce(shopSnapshot(old.id))
        try appState.alertStore.saveRules([AlertRule(profileID: old.id, siteID: nil, kind: .noTraffic)])
        appState.navigationPath = [.site(SiteDestination(profileID: old.id, site: MatomoSite(id: 3, name: "Shop", mainURL: "")))]
        let moved = ServerProfile(
            id: old.id, name: old.name, baseURL: URL(string: "https://new.example.com")!,
            authStyle: old.authStyle, allowInsecureHTTP: false, createdAt: old.createdAt
        )
        let sites = [MatomoSite(id: 7, name: "New", mainURL: "")]
        try appState.saveProfile(moved, token: "tok", discoveredSites: sites)
        XCTAssertNil(harness.snapshotCache.loadDashboard(profileID: old.id, siteID: 3, preset: .today))
        XCTAssertNil(harness.snapshotCache.loadEcommerce(profileID: old.id, siteID: 3, range: .preset(.today)))
        XCTAssertEqual(harness.snapshotCache.loadSites(for: old.id), sites)
        XCTAssertEqual(appState.alertStore.loadRules().map(\.profileID), [old.id])
        XCTAssertEqual(appState.navigationPath, [])
    }

    /// What each screen loads while the server gets another address or token is the old server's: it is neither shown
    /// nor saved.
    @MainActor
    func testScreensDropWhatTheOldAddressOrTokenAnswered() async throws {
        enum Change: CaseIterable { case none, token, address }
        let site = MatomoSite(id: 3, name: "Shop", mainURL: "https://shop.example.com", isEcommerce: true)
        let week = DashboardRange.preset(.last7)
        let devices = try XCTUnwrap(BreakdownCatalog.descriptor(id: "devices.type"))
        for screen in ["dashboard", "goals", "ecommerce", "movers", "report", "products"] {
            for change in Change.allCases {
                let name = "\(screen), \(change)"
                let requests = RequestRecorder(), answers = GoalsMode()
                let harness = makeHarness(apiClient: MatomoAPIClient(transport: ConcurrentMockTransport { request in
                    let sent = Self.sent(request)
                    requests.record(sent)
                    while answers.value == 0 { try await Task.sleep(for: .milliseconds(5)) }
                    if sent.contains("DevicesDetection.getType") || sent.contains("getItemsName") {
                        return (Data(#"[{"label":"Row","nb_visits":5,"revenue":1,"quantity":1,"orders":1}]"#.utf8), 200)
                    }
                    return (screen == "movers" ? Self.moversAnswer(sent) : Self.shopAnswer(sent), 200)
                }))
                defer { harness.cleanup() }
                let old = try makeReportsProfile(harness.appState)
                let dashboard = SiteDashboardViewModel(
                    appState: harness.appState, destination: SiteDestination(profileID: old.id, site: site)
                )
                let report = BreakdownViewModel(
                    appState: harness.appState, profileID: old.id, site: site, range: .preset(.today), descriptor: devices
                )
                let shop = EcommerceViewModel(appState: harness.appState, site: site, snapshot: shopSnapshot(old.id))
                if screen == "movers" { dashboard.range = week }
                let load = Task {
                    switch screen {
                    case "dashboard": await dashboard.load()
                    case "goals": await dashboard.loadGoals()
                    case "ecommerce": await dashboard.loadEcommerce()
                    case "movers": await dashboard.loadMovers()
                    case "report": await report.load()
                    default: await shop.loadProducts(.name)
                    }
                }
                try await waitUntil { !requests.urls.isEmpty }
                if change != .none {
                    let edited = ServerProfile(
                        id: old.id, name: old.name, baseURL: change == .token ? old.baseURL : URL(string: "https://new.example.com")!,
                        authStyle: old.authStyle, allowInsecureHTTP: false, createdAt: old.createdAt
                    )
                    let token = change == .token ? "another-tok" : "reports-tok"
                    try harness.appState.saveProfile(edited, token: token, discoveredSites: [site])
                }
                answers.value = 1
                await load.value
                let cache = harness.snapshotCache
                let (isSaved, isShown) = switch screen {
                case "dashboard": (cache.loadDashboard(profileID: old.id, siteID: 3, preset: .today) != nil, dashboard.snapshot != nil)
                case "goals": (cache.loadGoals(profileID: old.id, siteID: 3, range: .preset(.today)) != nil, dashboard.goals != nil)
                case "ecommerce":
                    (cache.loadEcommerce(profileID: old.id, siteID: 3, range: .preset(.today)) != nil, dashboard.visibleEcommerce != nil)
                case "movers": (cache.loadMovers(profileID: old.id, siteID: 3, range: week) != nil, dashboard.visibleMovers != nil)
                case "report":
                    (cache.loadBreakdown(profileID: old.id, siteID: 3, range: .preset(.today), descriptorID: devices.id) != nil, !report.rows.isEmpty)
                default:
                    (cache.loadEcommerce(profileID: old.id, siteID: 3, range: .preset(.today)) != nil, !shop.list(.name).rows.isEmpty)
                }
                XCTAssertEqual(isSaved, change == .none, name)
                XCTAssertEqual(isShown, change == .none, name)
                XCTAssertNil(dashboard.errorMessage, name)
                XCTAssertFalse(dashboard.isLoading, name)
            }
        }
    }

    /// Widgets, Siri and the background checks wait for an hour then; the screens themselves always ask.
    @MainActor
    func testScreensRememberARefusedToken() async throws {
        let requests = RequestRecorder()
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: MockFormHTTPTransport { request in
            requests.record(Self.sent(request))
            return (Data(), 401)
        }))
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        let dashboard = makeShopDashboard(harness.appState, profile)
        let devices = try XCTUnwrap(BreakdownCatalog.descriptor(id: "devices.type"))
        let overview = OverviewViewModel(appState: harness.appState)
        let report = dashboard.makeBreakdownViewModel(for: devices)
        let log = dashboard.makeVisitorLogViewModel()
        let shop = EcommerceViewModel(appState: harness.appState, site: dashboard.site, snapshot: shopSnapshot(profile.id))
        let loads: [(String, @MainActor () async -> Void)] = [
            ("overview", { await overview.load(forceRefresh: true) }), ("dashboard", { await dashboard.load() }),
            ("report", { await report.load() }), ("log", { await log.load() }), ("shop", { await shop.refresh() }),
        ]
        for (name, load) in loads {
            harness.snapshotCache.deleteAll(for: profile.id)
            XCTAssertFalse(harness.snapshotCache.hasTokenRefusal(for: profile.id), name)
            await load()
            XCTAssertTrue(harness.snapshotCache.hasTokenRefusal(for: profile.id), name)
        }
        // With the note, a dashboard finds out with one request.
        requests.reset()
        await dashboard.load()
        XCTAssertEqual(requests.urls.count, 1)
    }

    nonisolated private static let noAccess =
        Data(#"{"result":"error","message":"You can't access this resource as it requires 'view' access for the website id = 3"}"#.utf8)

    /// Newer versions of Matomo answer 401 for a site the token can't see. That stops nothing else of the server, unless
    /// the request was about all sites.
    @MainActor
    func testALostSiteIsNoRefusedToken() async throws {
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: MockFormHTTPTransport { _ in (Self.noAccess, 401) }))
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        let dashboard = makeShopDashboard(harness.appState, profile)
        let report = dashboard.makeBreakdownViewModel(for: try XCTUnwrap(BreakdownCatalog.descriptor(id: "devices.type")))
        let log = dashboard.makeVisitorLogViewModel()
        let shop = EcommerceViewModel(appState: harness.appState, site: dashboard.site, snapshot: shopSnapshot(profile.id))
        await dashboard.loadAll()
        XCTAssertNotNil(dashboard.errorMessage)
        _ = await harness.appState.reportList(profile: profile, token: "reports-tok", siteID: 3, forceRefresh: true, now: { Date() })
        await report.load()
        XCTAssertEqual(report.status, .unavailable)
        await log.load()
        XCTAssertEqual(log.status, .unavailable)
        await shop.refresh()
        XCTAssertFalse(harness.snapshotCache.hasTokenRefusal(for: profile.id))
        await OverviewViewModel(appState: harness.appState).load(forceRefresh: true)
        XCTAssertTrue(harness.snapshotCache.hasTokenRefusal(for: profile.id))
    }

    /// A 401 about one report after a good dashboard, and what any good answer does to an older refusal.
    @MainActor
    func testGoalsWithoutAccessLeaveTheServerAlone() async throws {
        let mode = GoalsMode()
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: MockFormHTTPTransport { request in
            let sent = Self.sent(request)
            if sent.contains("method=Goals.") {
                return mode.value == 0 ? (Self.noAccess, 401) : (Data(#"{"nb_conversions":"7"}"#.utf8), 200)
            }
            return (Self.moversAnswer(sent), 200)
        }))
        defer { harness.cleanup() }
        let cache = harness.snapshotCache
        let profile = try makeReportsProfile(harness.appState)
        let dashboard = makeAIDashboard(harness.appState, profile)
        await dashboard.loadAll()
        XCTAssertNotNil(dashboard.snapshot)
        XCTAssertNil(dashboard.errorMessage)
        XCTAssertFalse(cache.hasTokenRefusal(for: profile.id))

        // Goals save nothing, and still show that the token works again. An empty overview doesn't.
        mode.value = 1
        let goals = GoalsViewModel(
            appState: harness.appState, profileID: profile.id, site: dashboard.site,
            snapshot: GoalsSnapshot(
                profileID: profile.id, siteID: 3, range: .preset(.today), goals: [MatomoGoal(id: 1, name: "Signup")], overall: nil, fetchedAt: Date()
            )
        )
        cache.noteTokenRefusal(MatomoError.httpError(statusCode: 401, message: nil), for: profile.id)
        _ = try await harness.appState.ask(profile, token: "reports-tok", ofAllSites: true) { _ in [SiteOverviewItem]() }
        XCTAssertTrue(cache.hasTokenRefusal(for: profile.id))
        await goals.load()
        XCTAssertEqual(goals.failedGoalIDs, [])
        XCTAssertFalse(cache.hasTokenRefusal(for: profile.id))
    }

    /// A site can have more goals than Matomo allows refusals.
    @MainActor
    func testGoalsStopAskingWhenTheTokenIsRefused() async throws {
        let noAccess = #"{"result":"error","message":"You can't access this resource"}"#
        for (body, status) in [("", 401), (noAccess, 200), (noAccess, 401)] {
            let requests = RequestRecorder()
            let harness = makeHarness(apiClient: MatomoAPIClient(transport: MockFormHTTPTransport { request in
                requests.record(Self.sent(request))
                return (Data(body.utf8), status)
            }))
            defer { harness.cleanup() }
            let profile = try makeReportsProfile(harness.appState)
            let vm = GoalsViewModel(
                appState: harness.appState, profileID: profile.id, site: MatomoSite(id: 3, name: "Reports", mainURL: ""),
                snapshot: GoalsSnapshot(
                    profileID: profile.id, siteID: 3, range: .preset(.today), goals: (1...30).map { MatomoGoal(id: $0, name: "\($0)") },
                    overall: nil, fetchedAt: Date()
                )
            )
            await vm.load()
            XCTAssertLessThan(requests.urls.count, 2 * GoalsViewModel.maxConcurrentRequests)
            XCTAssertEqual(vm.failedGoalIDs.count, 30)
            XCTAssertFalse(vm.isLoading)
            XCTAssertEqual(harness.snapshotCache.hasTokenRefusal(for: profile.id), body.isEmpty)
        }
    }

    /// The shop's numbers and the list on screen load again when the app comes back, once.
    @MainActor
    func testAnOpenShopLoadsAgainOnceWhenTheAppComesBack() async throws {
        let requests = RequestRecorder()
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: MockFormHTTPTransport { request in
            requests.record(Self.sent(request))
            return (Self.shopAnswer(Self.sent(request)), 200)
        }))
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        let shop = EcommerceViewModel(
            appState: harness.appState, site: MatomoSite(id: 3, name: "Shop", mainURL: ""), snapshot: shopSnapshot(profile.id, fetchedAt: Date())
        )
        await shop.load()
        XCTAssertFalse(requests.urls.contains { $0.contains("idGoal=ecommerce") }, "the dashboard has just loaded them")
        harness.appState.activityChanged(isActive: false, now: Date() - 1_000)
        harness.appState.activityChanged(isActive: true)
        requests.reset()
        await shop.load()
        await shop.load()
        XCTAssertEqual(requests.urls.filter { $0.contains("idGoal=ecommerce") }.count, 2, "orders and carts")
        XCTAssertEqual(requests.urls.filter { $0.contains("getItems") }.count, 1)
        XCTAssertEqual(shop.snapshot.summary.orders, 4)
    }

    @MainActor
    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @MainActor
    func testTodayCacheFromYesterdayIsFlaggedStale() async throws {
        let fixedNow = Date()
        let yesterday = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -1, to: fixedNow))

        for (fetchedAt, expectStale) in [(yesterday, true), (fixedNow, false)] {
            let transport = GatedMockFormHTTPTransport()
            let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
            defer { harness.cleanup() }
            let profile = ServerProfile(
                id: UUID(),
                name: "Rollover",
                baseURL: URL(string: "https://rollover.example.com")!,
                authStyle: .postBody,
                allowInsecureHTTP: false,
                createdAt: Date(timeIntervalSince1970: 1_700_000_000)
            )
            try harness.appState.saveProfile(profile, token: "roll-tok", discoveredSites: [])
            try harness.snapshotCache.saveOverview(
                OverviewSnapshot(
                    profileID: profile.id,
                    period: .today,
                    sites: [SiteOverviewItem(id: 1, label: "Cached", mainURL: "https://rollover.example.com", visits: 9, previousVisits: 7, pageviews: 20, actions: 25)],
                    fetchedAt: fetchedAt
                )
            )

            let vm = OverviewViewModel(appState: harness.appState, period: .today, nowProvider: { fixedNow })
            let loadTask = Task { await vm.load() }
            await transport.waitUntilRequestStarted()

            XCTAssertEqual(vm.snapshot?.sites.first?.label, "Cached")
            XCTAssertEqual(vm.isShowingStaleData, expectStale, "fetchedAt \(fetchedAt)")

            await transport.resumeWithSuccessResponse()
            await loadTask.value
        }
    }

    /// The numbers on screen are the old address's: they go, also when the new one doesn't answer.
    @MainActor
    func testOverviewDropsItsNumbersWithTheAddress() async throws {
        let mode = GoalsMode()
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: MockFormHTTPTransport { _ in
            guard mode.value == 0 else { throw URLError(.timedOut) }
            return (Data(#"[{"idsite":"1","label":"Old","main_url":"https://old.example.com","nb_visits":9}]"#.utf8), 200)
        }))
        defer { harness.cleanup() }
        let old = try makeReportsProfile(harness.appState)
        let vm = OverviewViewModel(appState: harness.appState)
        await vm.load()
        XCTAssertEqual(vm.snapshot?.sites.count, 1)
        mode.value = 1
        for (host, count) in [("reports.example.com", 1), ("new.example.com", nil)] {
            let edited = ServerProfile(
                id: old.id, name: "Renamed", baseURL: host == "new.example.com" ? URL(string: "https://\(host)")! : old.baseURL,
                authStyle: old.authStyle, allowInsecureHTTP: false, createdAt: old.createdAt
            )
            try harness.appState.saveProfile(edited, token: "reports-tok", discoveredSites: [])
            await vm.load(forceRefresh: true)
            XCTAssertEqual(vm.snapshot?.sites.count, count, host)
            XCTAssertNotNil(vm.errorMessage, host)
        }
    }

    /// The server is edited while its answer, or its failure, is on the way: neither is the new server's.
    @MainActor
    func testOverviewDropsWhatTheOldAddressOrTokenAnswered() async throws {
        let answer = #"[{"idsite":"1","label":"Old","main_url":"https://old.example.com","nb_visits":9}]"#
        for changesToken in [true, false] {
            for result: Result<(Data, Int), Error> in [.success((Data(answer.utf8), 200)), .failure(URLError(.timedOut))] {
                let transport = ScriptedOverviewHTTPTransport()
                let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
                defer { harness.cleanup() }
                let old = try makeReportsProfile(harness.appState)
                let vm = OverviewViewModel(appState: harness.appState)
                let load = Task { await vm.load() }
                await transport.waitUntilRequestStarted(index: 0)
                let moved = ServerProfile(
                    id: old.id, name: old.name, baseURL: changesToken ? old.baseURL : URL(string: "https://new.example.com")!,
                    authStyle: old.authStyle, allowInsecureHTTP: false, createdAt: old.createdAt
                )
                let sites = [MatomoSite(id: 7, name: "New", mainURL: "")]
                try harness.appState.saveProfile(moved, token: changesToken ? "another-tok" : "reports-tok", discoveredSites: sites)
                await transport.resumeRequest(index: 0, result: result)
                await load.value
                XCTAssertNil(harness.snapshotCache.loadOverview(profileID: old.id, period: .today))
                XCTAssertEqual(harness.snapshotCache.loadSites(for: old.id), sites)
                XCTAssertNil(vm.snapshot)
                XCTAssertNil(vm.errorMessage)
                XCTAssertFalse(vm.isLoading)
            }
        }
    }

    @MainActor
    func testOverviewSparklinesAreLoadedOncePerLoad() async throws {
        let profile = ServerProfile(
            id: UUID(),
            name: "Spark",
            baseURL: URL(string: "https://spark.example.com")!,
            authStyle: .postBody,
            allowInsecureHTTP: false,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let transport = MockFormHTTPTransport { _ in
            let json = #"[{"idsite":"10","label":"Spark Site","main_url":"https://spark.example.com","nb_visits":12,"previous_nb_visits":10,"nb_pageviews":30,"nb_actions":40}]"#
            return (Data(json.utf8), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        try harness.appState.saveProfile(profile, token: "spark-tok", discoveredSites: [])

        let points = [
            SparklinePoint(id: "2026-12-20", dateKey: "2026-12-20", visits: 8),
            SparklinePoint(id: "2026-12-21", dateKey: "2026-12-21", visits: 12),
        ]
        try harness.snapshotCache.saveDashboard(
            SiteDashboardSnapshot(
                profileID: profile.id,
                siteID: 10,
                preset: .today,
                summary: VisitsSummary(visits: 12),
                actionsSummary: nil,
                sparkline: points,
                topPages: [],
                topReferrers: [],
                topCountries: [],
                fetchedAt: Date()
            )
        )

        let vm = OverviewViewModel(appState: harness.appState, period: .today)
        await vm.load()
        XCTAssertEqual(vm.sparkline(for: 10), points)

        // Rendering reads the dictionary built during load(), not the cache files.
        harness.snapshotCache.deleteAll(for: profile.id)
        XCTAssertNil(harness.snapshotCache.loadDashboard(profileID: profile.id, siteID: 10, preset: .today))
        XCTAssertEqual(vm.sparkline(for: 10), points)
        XCTAssertEqual(vm.sparkline(for: 99), [])

        // The next load rebuilds it from the (now empty) cache.
        await vm.load()
        XCTAssertEqual(vm.sparkline(for: 10), [])
    }

    @MainActor
    func testOverviewViewModelDemoModeLoadsImmediatelyAndSwitchesPeriods() async throws {
        let transport = MockFormHTTPTransport { _ in
            XCTFail("Demo Mode must not perform network requests")
            throw URLError(.badURL)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }

        harness.appState.enterDemoMode()

        let vm = OverviewViewModel(appState: harness.appState)
        XCTAssertEqual(vm.period, .today)
        XCTAssertNil(vm.snapshot)

        await vm.load()

        XCTAssertFalse(vm.isLoading)
        XCTAssertFalse(vm.isShowingStaleData)
        XCTAssertNil(vm.errorMessage)
        XCTAssertEqual(vm.snapshot?.period, .today)
        XCTAssertEqual(vm.snapshot?.sites.count, 3)
        XCTAssertEqual(vm.filteredSites.map(\.label), ["Alpenblog", "Kestrel Docs", "Atelier Nord"])
        XCTAssertEqual(vm.filteredSites.first?.visits, 1_420)

        vm.searchText = "kestrel"
        XCTAssertEqual(vm.filteredSites.map(\.label), ["Kestrel Docs"])
        vm.searchText = ""

        vm.period = .yesterday
        await vm.load()

        XCTAssertFalse(vm.isLoading)
        XCTAssertFalse(vm.isShowingStaleData)
        XCTAssertNil(vm.errorMessage)
        XCTAssertEqual(vm.snapshot?.period, .yesterday)
        XCTAssertEqual(vm.snapshot?.sites.count, 3)
        XCTAssertEqual(vm.filteredSites.first?.visits, 1_180)
    }

    @MainActor
    func testOverviewViewModelLiveServesCacheFirstUpdatesOnSuccessAndPreservesStaleOnError() async throws {
        let secretToken = "overview-secret-987"
        let profile = ServerProfile(
            id: UUID(),
            name: "Live Server",
            baseURL: URL(string: "https://stats.example.com")!,
            authStyle: .postBody,
            allowInsecureHTTP: false,
            createdAt: Date(timeIntervalSince1970: 1_700_001_000)
        )
        let cachedSnapshot = OverviewSnapshot(
            profileID: profile.id,
            period: .today,
            sites: [
                SiteOverviewItem(
                    id: 1,
                    label: "Cached Site",
                    mainURL: "https://cached.example.com",
                    visits: 100,
                    previousVisits: 90,
                    pageviews: 300,
                    actions: 340
                ),
            ],
            // Fetched today: a today-cache from an earlier day is flagged stale (see testTodayCacheFromYesterdayIsFlaggedStale).
            fetchedAt: Date()
        )

        let transport = ScriptedOverviewHTTPTransport()
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }

        try harness.appState.saveProfile(profile, token: secretToken, discoveredSites: [])
        try harness.snapshotCache.saveOverview(cachedSnapshot)

        let vm = OverviewViewModel(appState: harness.appState)

        let loadTask = Task {
            await vm.load()
        }
        await transport.waitUntilRequestStarted(index: 0)

        // Cached snapshot is surfaced immediately while the live fetch is in flight.
        XCTAssertTrue(vm.isLoading)
        XCTAssertFalse(vm.isShowingStaleData)
        XCTAssertEqual(vm.snapshot, cachedSnapshot)

        let liveJSON = """
        [
          {
            "idsite": "1",
            "label": "Live Site",
            "main_url": "https://live.example.com",
            "nb_visits": 250,
            "previous_nb_visits": 200,
            "nb_pageviews": 740,
            "nb_actions": 810
          }
        ]
        """
        await transport.resumeRequest(index: 0, result: .success((Data(liveJSON.utf8), 200)))
        await loadTask.value

        XCTAssertFalse(vm.isLoading)
        XCTAssertFalse(vm.isShowingStaleData)
        XCTAssertNil(vm.errorMessage)
        XCTAssertEqual(vm.snapshot?.sites.first?.label, "Live Site")
        XCTAssertEqual(vm.snapshot?.sites.first?.visits, 250)
        XCTAssertEqual(
            harness.snapshotCache.loadOverview(profileID: profile.id, period: .today)?.sites.first?.visits,
            250
        )

        // On offline/network failure, cached snapshot is preserved with isShowingStaleData = true and redacted error.
        let failTask = Task {
            await vm.load(forceRefresh: true)
        }
        await transport.waitUntilRequestStarted(index: 1)
        await transport.resumeRequest(
            index: 1,
            result: .failure(
                MatomoError.networkError(
                    detail: "Connection reset for token_auth=\(secretToken) Bearer \(secretToken)"
                )
            )
        )
        await failTask.value

        XCTAssertFalse(vm.isLoading)
        XCTAssertTrue(vm.isShowingStaleData)
        XCTAssertEqual(vm.snapshot?.sites.first?.visits, 250)
        let errorMessage = try XCTUnwrap(vm.errorMessage)
        XCTAssertFalse(errorMessage.contains(secretToken))
        XCTAssertTrue(errorMessage.contains("[REDACTED]"))
        let diagnostic = try XCTUnwrap(harness.appState.lastRedactedDiagnostic)
        XCTAssertFalse(diagnostic.contains(secretToken))
    }

    @MainActor
    func testOverviewViewModelStaleRequestGuardDiscardsOutdatedPeriodResponse() async throws {
        let profile = ServerProfile(
            id: UUID(),
            name: "Race Guard",
            baseURL: URL(string: "https://race.example.com")!,
            authStyle: .postBody,
            allowInsecureHTTP: false,
            createdAt: Date(timeIntervalSince1970: 1_700_001_200)
        )
        let transport = ScriptedOverviewHTTPTransport()
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }

        try harness.appState.saveProfile(profile, token: "race-token", discoveredSites: [])

        let vm = OverviewViewModel(appState: harness.appState)

        let todayTask = Task {
            await vm.load()
        }
        await transport.waitUntilRequestStarted(index: 0)

        vm.period = .yesterday
        let yesterdayTask = Task {
            await vm.load()
        }
        await transport.waitUntilRequestStarted(index: 1)

        let yesterdayJSON = #"[{"idsite":"1","label":"Yesterday Site","main_url":"https://y.example","nb_visits":88,"previous_nb_visits":70,"nb_pageviews":210,"nb_actions":230}]"#
        await transport.resumeRequest(index: 1, result: .success((Data(yesterdayJSON.utf8), 200)))
        await yesterdayTask.value

        XCTAssertEqual(vm.snapshot?.period, .yesterday)
        XCTAssertEqual(vm.snapshot?.sites.first?.visits, 88)

        let todayJSON = #"[{"idsite":"1","label":"Stale Today Site","main_url":"https://t.example","nb_visits":999,"previous_nb_visits":100,"nb_pageviews":2000,"nb_actions":2200}]"#
        await transport.resumeRequest(index: 0, result: .success((Data(todayJSON.utf8), 200)))
        await todayTask.value

        // The older .today response must not overwrite the newer .yesterday snapshot.
        XCTAssertEqual(vm.period, .yesterday)
        XCTAssertEqual(vm.snapshot?.period, .yesterday)
        XCTAssertEqual(vm.snapshot?.sites.first?.label, "Yesterday Site")
        XCTAssertEqual(vm.snapshot?.sites.first?.visits, 88)
        XCTAssertFalse(vm.isLoading)
    }

    @MainActor
    func testSiteDashboardViewModelCachesPerPresetFallsBackToActionsAndPreservesStaleOnError() async throws {
        let secretToken = "dash-secret-tok"
        let profile = ServerProfile(
            id: UUID(),
            name: "Analytics",
            baseURL: URL(string: "https://dash.example.com")!,
            authStyle: .postBody,
            allowInsecureHTTP: false,
            createdAt: Date(timeIntervalSince1970: 1_700_001_300)
        )
        let site = MatomoSite(id: 3, name: "Docs", mainURL: "https://docs.example.com")

        final class OfflineSwitch: @unchecked Sendable {
            var isOffline = false
        }
        let mode = OfflineSwitch()

        let transport = MockFormHTTPTransport { request in
            if mode.isOffline {
                throw MatomoError.networkError(detail: "Offline with token_auth=\(secretToken)")
            }
            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)
            let method = components?.queryItems?.first(where: { $0.name == "method" })?.value ?? ""
            let period = components?.queryItems?.first(where: { $0.name == "period" })?.value ?? ""
            let date = components?.queryItems?.first(where: { $0.name == "date" })?.value ?? ""

            switch (method, period, date) {
            case ("VisitsSummary.get", "range", "last7"):
                let json = #"{"nb_visits":420,"nb_actions":980,"nb_actions_per_visit":2.3,"avg_time_on_site":185,"bounce_rate":"39.5%"}"#
                return (Data(json.utf8), 200)
            case ("VisitsSummary.get", "range", "last14"):
                let json = #"{"nb_visits":800,"nb_actions":1900}"#
                return (Data(json.utf8), 200)
            case ("VisitsSummary.get", "day", "last7"):
                let json = #"{"2026-12-16":[],"2026-12-17":{"nb_visits":75}}"#
                return (Data(json.utf8), 200)
            case ("Actions.get", "range", "last7"):
                return (Data(#"{"result":"error","message":"Actions disabled"}"#.utf8), 500)
            case ("VisitsSummary.get", "day", "today"):
                let json = #"{"nb_visits":75,"nb_uniq_visitors":61,"nb_actions":210,"nb_actions_per_visit":2.8,"avg_time_on_site":200,"bounce_rate":41.0}"#
                return (Data(json.utf8), 200)
            case ("Actions.get", "day", "today"):
                return (Data(#"{"nb_pageviews":190,"nb_uniq_pageviews":155}"#.utf8), 200)
            case ("Actions.getPageUrls", _, _):
                return (Data(#"[{"label":"/getting-started","nb_hits":120}]"#.utf8), 200)
            case ("Referrers.getWebsites", _, _):
                return (Data(#"[{"label":"swift.org","nb_visits":55}]"#.utf8), 200)
            case ("UserCountry.getCountry", _, _):
                return (Data(#"[{"label":"Switzerland","code":"ch","nb_visits":42}]"#.utf8), 200)
            case ("Annotations.getAll", _, _):
                // M4.5: fetched with the dashboard for the chart window.
                return (Data("[]".utf8), 200)
            case ("VisitTime.getVisitInformationPerServerTime", "day", _):
                // The comparison to date and the hours card: a day whose hours are all empty takes nothing
                // off the previous period, whatever the time of day the test runs at.
                let rows = (0..<24).map { #"{"label":"\#($0)","nb_visits":0,"nb_actions":0}"# }
                return (Data("[\(rows.joined(separator: ","))]".utf8), 200)
            default:
                XCTFail("Unexpected request: \(method) \(period) \(date)")
                return (Data("{}".utf8), 404)
            }
        }

        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }

        try harness.appState.saveProfile(profile, token: secretToken, discoveredSites: [site])

        let vm = SiteDashboardViewModel(
            appState: harness.appState,
            profileID: profile.id,
            site: site,
            preset: .last7
        )
        await vm.load()

        XCTAssertFalse(vm.isLoading)
        XCTAssertFalse(vm.isShowingStaleData)
        XCTAssertNil(vm.errorMessage)
        XCTAssertEqual(vm.snapshot?.preset, .last7)
        XCTAssertNil(vm.snapshot?.actionsSummary)
        XCTAssertEqual(vm.snapshot?.effectivePageviews.label, "Actions")
        XCTAssertEqual(vm.snapshot?.effectivePageviews.value, 980)
        XCTAssertNil(vm.snapshot?.summary.uniqueVisitors)
        XCTAssertEqual(vm.snapshot?.sparkline.count, 2)
        XCTAssertEqual(vm.snapshot?.previousSummary?.visits, 380)
        XCTAssertEqual(vm.snapshot?.previousSummary?.actions, 920)
        XCTAssertEqual(
            harness.snapshotCache.loadDashboard(profileID: profile.id, siteID: site.id, preset: .last7),
            vm.snapshot
        )

        // Switching preset loads and caches independently under .today.
        vm.preset = .today
        await vm.load()

        XCTAssertEqual(vm.snapshot?.preset, .today)
        XCTAssertEqual(vm.snapshot?.effectivePageviews.label, "Pageviews")
        XCTAssertEqual(vm.snapshot?.effectivePageviews.value, 190)
        XCTAssertEqual(
            harness.snapshotCache.loadDashboard(profileID: profile.id, siteID: site.id, preset: .today)?.effectivePageviews.value,
            190
        )
        XCTAssertEqual(
            harness.snapshotCache.loadDashboard(profileID: profile.id, siteID: site.id, preset: .last7)?.effectivePageviews.label,
            "Actions"
        )

        // Going offline while switching back to .last7 preserves cached .last7 data with isShowingStaleData = true.
        mode.isOffline = true
        vm.preset = .last7
        await vm.load()

        XCTAssertFalse(vm.isLoading)
        XCTAssertTrue(vm.isShowingStaleData)
        XCTAssertEqual(vm.snapshot?.preset, .last7)
        XCTAssertEqual(vm.snapshot?.effectivePageviews.label, "Actions")
        XCTAssertEqual(vm.snapshot?.effectivePageviews.value, 980)
        let err = try XCTUnwrap(vm.errorMessage)
        XCTAssertFalse(err.contains(secretToken))
        XCTAssertTrue(err.contains("[REDACTED]"))
    }

    @MainActor
    func testDashboardKeepsCachedRowsWhenBreakdownFails() async throws {
        let profile = ServerProfile(
            id: UUID(),
            name: "Analytics",
            baseURL: URL(string: "https://dash.example.com")!,
            authStyle: .postBody,
            allowInsecureHTTP: false,
            createdAt: Date(timeIntervalSince1970: 1_700_001_300)
        )
        let site = MatomoSite(id: 3, name: "Docs", mainURL: "https://docs.example.com")

        final class FailureSwitch: @unchecked Sendable {
            var referrersFail = false
        }
        let mode = FailureSwitch()

        let transport = MockFormHTTPTransport { request in
            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)
            let method = components?.queryItems?.first(where: { $0.name == "method" })?.value ?? ""
            let period = components?.queryItems?.first(where: { $0.name == "period" })?.value ?? ""
            switch method {
            case "VisitsSummary.get" where period == "day":
                return (Data(#"{"2026-12-16":{"nb_visits":30},"2026-12-17":{"nb_visits":45}}"#.utf8), 200)
            case "VisitsSummary.get":
                return (Data(#"{"nb_visits":75,"nb_actions":210}"#.utf8), 200)
            case "Actions.get":
                return (Data(#"{"nb_pageviews":190}"#.utf8), 200)
            case "Actions.getPageUrls":
                return (Data(#"[{"label":"/getting-started","nb_hits":120}]"#.utf8), 200)
            case "Referrers.getWebsites":
                if mode.referrersFail {
                    return (Data("Internal Server Error".utf8), 500)
                }
                return (Data(#"[{"label":"swift.org","nb_visits":55}]"#.utf8), 200)
            case "UserCountry.getCountry":
                return (Data(#"[{"label":"Switzerland","code":"ch","nb_visits":42}]"#.utf8), 200)
            default:
                return (Data("[]".utf8), 200)
            }
        }

        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        try harness.appState.saveProfile(profile, token: "dash-token", discoveredSites: [site])

        let vm = SiteDashboardViewModel(appState: harness.appState, profileID: profile.id, site: site, preset: .last30)
        await vm.load()
        XCTAssertEqual(vm.snapshot?.topReferrers.map(\.label), ["swift.org"])
        XCTAssertEqual(vm.snapshot?.isIncomplete(.referrers), false)

        mode.referrersFail = true
        await vm.load()

        XCTAssertNil(vm.errorMessage)
        XCTAssertEqual(vm.snapshot?.topReferrers.map(\.label), ["swift.org"])
        XCTAssertEqual(vm.snapshot?.isIncomplete(.referrers), true)
        XCTAssertEqual(vm.snapshot?.topCountries.map(\.label), ["Switzerland"])
        let cached = try XCTUnwrap(
            harness.snapshotCache.loadDashboard(profileID: profile.id, siteID: site.id, preset: .last30)
        )
        XCTAssertEqual(cached.topReferrers.map(\.label), ["swift.org"])
        XCTAssertEqual(cached.incompleteSections, [.referrers])
    }

    @MainActor
    func testSiteDashboardViewModelDemoModeLoadsWithoutNetwork() async {
        let transport = MockFormHTTPTransport { _ in
            XCTFail("Demo Mode must not perform network requests")
            throw URLError(.badURL)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }

        harness.appState.enterDemoMode()

        let vm = SiteDashboardViewModel(
            appState: harness.appState,
            destination: SiteDestination(
                profileID: DemoDataProvider.demoProfileID,
                site: DemoDataProvider.sites[0]
            )
        )
        await vm.load()

        XCTAssertFalse(vm.isLoading)
        XCTAssertFalse(vm.isShowingStaleData)
        XCTAssertNil(vm.errorMessage)
        XCTAssertEqual(vm.snapshot?.effectivePageviews.label, "Pageviews")
        XCTAssertEqual(vm.snapshot?.sparkline.count, 7)
        XCTAssertEqual(vm.snapshot?.topCountries.allSatisfy { $0.code != nil }, true)

        vm.preset = .year
        await vm.load()
        XCTAssertEqual(vm.snapshot?.preset, .year)
        XCTAssertEqual(vm.snapshot?.sparkline.count, 12)

        // Switching sites clears prior snapshot and updates availableSites in Demo Mode.
        vm.selectSite(DemoDataProvider.sites[1])
        XCTAssertEqual(vm.site.id, DemoDataProvider.sites[1].id)
        XCTAssertNil(vm.snapshot)
        XCTAssertFalse(vm.isLoading)
        XCTAssertEqual(vm.availableSites.count, 3)

        await vm.load()
        XCTAssertEqual(vm.snapshot?.siteID, DemoDataProvider.sites[1].id)
    }

    @MainActor
    func testOverviewViewModelEnablesSearchOnlyAboveFiveSites() {
        let harness = makeHarness()
        defer { harness.cleanup() }

        let fiveSites = (1...5).map { idx in
            SiteOverviewItem(
                id: idx,
                label: "Site \(idx)",
                mainURL: "https://site\(idx).example.com",
                visits: idx * 10,
                previousVisits: idx * 8,
                pageviews: idx * 20,
                actions: idx * 25
            )
        }
        let vmFive = OverviewViewModel(
            appState: harness.appState,
            snapshot: OverviewSnapshot(
                profileID: UUID(),
                period: .today,
                sites: fiveSites,
                fetchedAt: Date()
            )
        )
        XCTAssertFalse(vmFive.isSearchEnabled)

        let sixSites = fiveSites + [
            SiteOverviewItem(
                id: 6,
                label: "Site 6",
                mainURL: "https://site6.example.com",
                visits: 60,
                previousVisits: 50,
                pageviews: 120,
                actions: 140
            ),
        ]
        let vmSix = OverviewViewModel(
            appState: harness.appState,
            snapshot: OverviewSnapshot(
                profileID: UUID(),
                period: .today,
                sites: sixSites,
                fetchedAt: Date()
            )
        )
        XCTAssertTrue(vmSix.isSearchEnabled)
    }

    @MainActor
    func testSiteDashboardViewModelCachesAvailableSitesAndSyncsDestinationProfile() async throws {
        let profileA = ServerProfile(
            id: UUID(),
            name: "Profile A",
            baseURL: URL(string: "https://a.example.com")!,
            authStyle: .postBody,
            allowInsecureHTTP: false,
            createdAt: Date(timeIntervalSince1970: 1_700_001_400)
        )
        let profileB = ServerProfile(
            id: UUID(),
            name: "Profile B",
            baseURL: URL(string: "https://b.example.com")!,
            authStyle: .postBody,
            allowInsecureHTTP: false,
            createdAt: Date(timeIntervalSince1970: 1_700_001_500)
        )
        let sitesA = [MatomoSite(id: 1, name: "Alpha", mainURL: "https://alpha.example.com")]
        let sitesB = [
            MatomoSite(id: 10, name: "Beta", mainURL: "https://beta.example.com"),
            MatomoSite(id: 11, name: "Gamma", mainURL: "https://gamma.example.com"),
        ]

        let transport = MockFormHTTPTransport { request in
            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)
            let method = components?.queryItems?.first(where: { $0.name == "method" })?.value ?? ""
            let date = components?.queryItems?.first(where: { $0.name == "date" })?.value ?? ""
            switch (method, date) {
            case ("VisitsSummary.get", "last7"):
                return (Data("[]".utf8), 200)
            case ("VisitsSummary.get", _):
                return (Data(#"{"nb_visits":50,"nb_actions":110}"#.utf8), 200)
            case ("Actions.get", _):
                return (Data(#"{"nb_pageviews":95}"#.utf8), 200)
            default:
                return (Data("[]".utf8), 200)
            }
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }

        try harness.appState.saveProfile(profileA, token: "tok-a", discoveredSites: sitesA)
        try harness.appState.saveProfile(profileB, token: "tok-b", discoveredSites: sitesB)

        let vm = SiteDashboardViewModel(
            appState: harness.appState,
            destination: SiteDestination(profileID: profileA.id, site: sitesA[0])
        )
        XCTAssertEqual(vm.availableSites, sitesA)

        // Mutating SnapshotCache on disk does not cause availableSites getter to re-read disk.
        let updatedSitesA = sitesA + [
            MatomoSite(id: 2, name: "Added On Disk", mainURL: "https://added.example.com"),
        ]
        try harness.snapshotCache.saveSites(updatedSitesA, for: profileA.id)
        XCTAssertEqual(vm.availableSites, sitesA)
        XCTAssertEqual(vm.availableSites, sitesA)

        // Switching sites within the same profile preserves cached list without disk re-read.
        let adhocSite = MatomoSite(id: 3, name: "Adhoc", mainURL: "https://adhoc.example.com")
        vm.selectSite(adhocSite)
        XCTAssertEqual(vm.availableSites, sitesA + [adhocSite])

        // Switching profile via syncDestination refreshes profileID, site, and availableSites.
        vm.syncDestination(SiteDestination(profileID: profileB.id, site: sitesB[0]))
        XCTAssertEqual(vm.profileID, profileB.id)
        XCTAssertEqual(vm.site, sitesB[0])
        XCTAssertEqual(vm.availableSites, sitesB)

        // Switching back to profileA picks up updatedSitesA cleanly.
        vm.syncDestination(SiteDestination(profileID: profileA.id, site: sitesA[0]))
        XCTAssertEqual(vm.profileID, profileA.id)
        XCTAssertEqual(vm.site, sitesA[0])
        XCTAssertEqual(vm.availableSites, updatedSitesA)

        // Live reload also refreshes availableSites from SnapshotCache.
        let reloadedSitesA = updatedSitesA + [
            MatomoSite(id: 4, name: "Post Reload", mainURL: "https://post.example.com"),
        ]
        try harness.snapshotCache.saveSites(reloadedSitesA, for: profileA.id)
        await vm.load()
        XCTAssertNil(vm.errorMessage)
        XCTAssertNotNil(vm.snapshot)
        XCTAssertEqual(vm.availableSites, reloadedSitesA)
    }

    @MainActor
    func testOverviewAndDashboardReloadWidgetsAndSyncSitesOnlyOnLiveTodayFetch() async throws {
        let profile = ServerProfile(
            id: UUID(),
            name: "Widget Sync",
            baseURL: URL(string: "https://sync.example.com")!,
            authStyle: .postBody,
            allowInsecureHTTP: false,
            createdAt: Date(timeIntervalSince1970: 1_700_001_600)
        )
        let initialSites = [
            MatomoSite(id: 1, name: "Existing Site", mainURL: "https://existing.example.com"),
        ]

        let transport = MockFormHTTPTransport { request in
            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)
            let method = components?.queryItems?.first(where: { $0.name == "method" })?.value ?? ""
            let period = components?.queryItems?.first(where: { $0.name == "period" })?.value ?? ""
            let date = components?.queryItems?.first(where: { $0.name == "date" })?.value ?? ""

            switch (method, period, date) {
            case ("MultiSites.getAll", "day", "yesterday"):
                let json = """
                [
                  {"idsite":"1","label":"Existing Site","main_url":"https://existing.example.com","nb_visits":50,"previous_nb_visits":40,"nb_pageviews":120,"nb_actions":140},
                  {"idsite":"99","label":"Yesterday Only","main_url":"https://y.example.com","nb_visits":10,"previous_nb_visits":5,"nb_pageviews":20,"nb_actions":25}
                ]
                """
                return (Data(json.utf8), 200)
            case ("MultiSites.getAll", "day", "today"):
                let json = """
                [
                  {"idsite":"1","label":"Existing Site","main_url":"https://existing.example.com","nb_visits":80,"previous_nb_visits":50,"nb_pageviews":210,"nb_actions":230},
                  {"idsite":"2","label":"Newly Added Site","main_url":"https://new.example.com","nb_visits":15,"previous_nb_visits":0,"nb_pageviews":35,"nb_actions":40}
                ]
                """
                return (Data(json.utf8), 200)
            case ("VisitsSummary.get", "day", "last7"):
                return (Data("[]".utf8), 200)
            case ("VisitsSummary.get", _, _):
                return (Data(#"{"nb_visits":80,"nb_actions":230}"#.utf8), 200)
            case ("Actions.get", _, _):
                return (Data(#"{"nb_pageviews":210}"#.utf8), 200)
            default:
                return (Data("[]".utf8), 200)
            }
        }

        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }

        try harness.appState.saveProfile(profile, token: "sync-tok", discoveredSites: initialSites)
        XCTAssertEqual(harness.reloadCount(), 1)

        // 1. Overview .yesterday load does not reload widgets or overwrite the cached site list.
        let overviewVM = OverviewViewModel(appState: harness.appState, period: .yesterday)
        await overviewVM.load()
        XCTAssertEqual(harness.reloadCount(), 1)
        XCTAssertEqual(harness.snapshotCache.loadSites(for: profile.id), initialSites)

        // 2. Overview .today load updates cached site list (for SiteWidgetEntityQuery) and reloads widgets.
        overviewVM.period = .today
        await overviewVM.load()
        XCTAssertEqual(harness.reloadCount(), 2)
        XCTAssertEqual(
            harness.snapshotCache.loadSites(for: profile.id),
            [
                MatomoSite(id: 1, name: "Existing Site", mainURL: "https://existing.example.com"),
                MatomoSite(id: 2, name: "Newly Added Site", mainURL: "https://new.example.com"),
            ]
        )

        // 2b. Reloading .today with unchanged numbers does not reload widgets again.
        await overviewVM.load()
        XCTAssertEqual(harness.reloadCount(), 2)

        // 3. SiteDashboard .last7 load does not reload widgets, while .today load does.
        let dashboardVM = SiteDashboardViewModel(
            appState: harness.appState,
            profileID: profile.id,
            site: initialSites[0],
            preset: .last7
        )
        XCTAssertEqual(dashboardVM.availableSites.map(\.id), [1, 2])
        await dashboardVM.load()
        XCTAssertEqual(harness.reloadCount(), 2)

        dashboardVM.preset = .today
        await dashboardVM.load()
        XCTAssertEqual(harness.reloadCount(), 3)

        // An identical .today dashboard does not reload widgets again.
        await dashboardVM.load()
        XCTAssertEqual(harness.reloadCount(), 3)

        // 4. Demo Mode loads do not trigger widget reloads.
        harness.appState.enterDemoMode()
        XCTAssertEqual(harness.reloadCount(), 4)
        await overviewVM.load()
        await dashboardVM.load()
        XCTAssertEqual(harness.reloadCount(), 4)
    }

    @MainActor
    func testServerFormClearsAllowInsecureHTTPForHTTPSAndDisablesSaveWhilePendingDismiss() async throws {
        let transport = MockFormHTTPTransport { _ in
            let sitesJSON = #"[{"idsite":"1","name":"Main","main_url":"https://main.example.com"}]"#
            return (Data(sitesJSON.utf8), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }

        let vm = ServerFormViewModel()
        vm.urlText = "https://secure.example.com"
        vm.tokenText = "tok-https"
        vm.allowInsecureHTTP = true

        XCTAssertTrue(vm.canSave)
        vm.isPendingDismiss = true
        XCTAssertFalse(vm.canSave)
        vm.isPendingDismiss = false
        XCTAssertTrue(vm.canSave)

        let saved = await vm.testAndSave(into: harness.appState)
        XCTAssertTrue(saved)
        let profile = try XCTUnwrap(harness.appState.profiles.first)
        XCTAssertFalse(profile.allowInsecureHTTP)
    }

    // MARK: - Helpers

    @MainActor
    private func makeHarness(
        appVersion: String = "1.0 (1)",
        apiClient: MatomoAPIClient = MatomoAPIClient()
    ) -> (
        appState: AppState,
        registry: ProfileRegistry,
        snapshotCache: SnapshotCache,
        tokenStore: InMemoryTokenStore,
        reloadCount: () -> Int,
        cleanup: () -> Void,
        containerURL: URL
    ) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let registry = ProfileRegistry(containerURL: dir)
        let snapshotCache = SnapshotCache(containerURL: dir)
        let tokenStore = InMemoryTokenStore()
        final class Counter: @unchecked Sendable {
            var value = 0
        }
        let counter = Counter()

        let appState = AppState(
            profileRegistry: registry,
            snapshotCache: snapshotCache,
            tokenStore: tokenStore,
            apiClient: apiClient,
            widgetDiagnosticsLog: WidgetDiagnosticsLog(containerURL: dir),
            alertStore: AlertStore(containerURL: dir),
            sitePreferencesStore: SitePreferencesStore(containerURL: dir),
            pendingRouteStore: PendingRouteStore(containerURL: dir),
            assistant: StubAssistant(), searchIndex: RecordingSearchIndex(), defaults: nil,
            reloadWidgets: { counter.value += 1 },
            appVersionProvider: { appVersion }
        )

        return (
            appState: appState,
            registry: registry,
            snapshotCache: snapshotCache,
            tokenStore: tokenStore,
            reloadCount: { counter.value },
            cleanup: { try? FileManager.default.removeItem(at: dir) },
            containerURL: dir
        )
    }

    // MARK: - M5.3 Siri and Shortcuts

    @MainActor
    func testOpenSiteIntentRoutesThroughTheDeepLinkOnce() async throws {
        let profileID = UUID()
        let entity = SiteWidgetEntity(profileID: profileID, profileName: "Server", siteID: 7, siteName: "Shop")
        XCTAssertTrue(OpenSiteIntent.openAppWhenRun)
        _ = try await OpenSiteIntent(site: entity).perform()

        let url = try XCTUnwrap(IntentRouter.shared.pendingURL)
        XCTAssertEqual(DeepLinkRoute(url: url), .site(profileID: profileID, siteID: 7))
        XCTAssertEqual(IntentRouter.shared.take(), url)
        XCTAssertNil(IntentRouter.shared.take())
        XCTAssertEqual(VisitsPeriodAppEnum.week.widgetPeriod, .week)
    }

    // MARK: - M5.4 Tapped notifications

    /// Called like the system does: UIKit ends the app when the reply to a tap comes off the main thread.
    @MainActor
    func testTappedNotificationOpensItsLinkAndRepliesOnTheMainThread() async throws {
        let link = DeepLinkRoute.overview(profileID: UUID()).url
        let response = try notificationResponse(userInfo: [NotificationRouter.deepLinkKey: link.absoluteString])
        let delegate: any UNUserNotificationCenterDelegate = NotificationRouter.shared
        _ = IntentRouter.shared.take()
        let opened = expectation(description: "opened")
        withObservationTracking { _ = IntentRouter.shared.pendingURL } onChange: { opened.fulfill() }

        // Several times: the thread of a reply from the background is a matter of chance.
        for _ in 0 ..< 20 {
            let replied = expectation(description: "replied")
            delegate.userNotificationCenter?(.current(), didReceive: response) {
                XCTAssertTrue(Thread.isMainThread)
                replied.fulfill()
            }
            await fulfillment(of: [replied], timeout: 5)
        }

        await fulfillment(of: [opened], timeout: 5)
        // The app under test may have taken the link already; it must not be another one.
        if let pending = IntentRouter.shared.take() {
            XCTAssertEqual(pending, link)
        }
    }

    /// The system's class has no initializer: decoded from nothing, then given the request.
    private func notificationResponse(userInfo: [String: String]) throws -> UNNotificationResponse {
        final class EmptyCoder: NSKeyedArchiver {
            override func decodeObject(forKey key: String) -> Any? { "" }
            override func decodeInt64(forKey key: String) -> Int64 { 0 }
        }
        let content = UNMutableNotificationContent()
        content.userInfo = userInfo
        let request = UNNotificationRequest(identifier: "digest", content: content, trigger: nil)
        let coder = EmptyCoder(requiringSecureCoding: false)
        defer { coder.finishEncoding() }
        let notification = try XCTUnwrap(UNNotification(coder: coder))
        notification.setValue(request, forKey: "request")
        let response = try XCTUnwrap(UNNotificationResponse(coder: coder))
        response.setValue(notification, forKey: "notification")
        return response
    }

    // MARK: - N2.7 Control Center button

    /// Also a cold start: the button saved its link before the app was launched, and the servers come from disk.
    @available(iOS 18.0, *)
    @MainActor
    func testActivationOpensPendingRoute() throws {
        let setup = makeHarness()
        defer { setup.cleanup() }
        let profile = ServerProfile(
            id: UUID(), name: "Control", baseURL: URL(string: "https://control.example.com")!,
            authStyle: .postBody, allowInsecureHTTP: false, createdAt: Date()
        )
        let shop = MatomoSite(id: 7, name: "Shop", mainURL: "https://shop.example.com")
        try setup.appState.saveProfile(profile, token: "tok", discoveredSites: [shop])
        let now = Date()
        func intent(_ siteID: Int, _ profileID: UUID) -> OpenSiteControlIntent {
            OpenSiteControlIntent(site: SiteWidgetEntity(profileID: profileID, profileName: "Control", siteID: siteID, siteName: "Shop"))
        }
        XCTAssertTrue(OpenSiteControlIntent.openAppWhenRun)
        try intent(7, profile.id).save(containerURL: setup.containerURL, now: now)

        let appState = AppState(
            profileRegistry: ProfileRegistry(containerURL: setup.containerURL),
            snapshotCache: SnapshotCache(containerURL: setup.containerURL),
            tokenStore: setup.tokenStore,
            widgetDiagnosticsLog: WidgetDiagnosticsLog(containerURL: setup.containerURL),
            alertStore: AlertStore(containerURL: setup.containerURL),
            sitePreferencesStore: SitePreferencesStore(containerURL: setup.containerURL),
            pendingRouteStore: PendingRouteStore(containerURL: setup.containerURL),
            assistant: StubAssistant(), searchIndex: RecordingSearchIndex(), defaults: nil,
            reloadWidgets: {}
        )
        let shopPath = [AppRoute.site(SiteDestination(profileID: profile.id, site: shop))]
        XCTAssertTrue(appState.openPendingRoute(now: now.addingTimeInterval(3)))
        XCTAssertEqual(appState.navigationPath, shopPath)

        // Activation fires again after going back: nothing is left.
        appState.navigationPath = []
        XCTAssertFalse(appState.openPendingRoute(now: now.addingTimeInterval(3)))
        XCTAssertEqual(appState.navigationPath, [])

        // Without a site: the overview. A site that is gone: its server's overview.
        for control in [OpenSiteControlIntent(site: nil), intent(8, profile.id)] {
            appState.navigationPath = shopPath
            try control.save(containerURL: setup.containerURL, now: now)
            XCTAssertTrue(appState.openPendingRoute(now: now))
            XCTAssertEqual(appState.navigationPath, [])
        }

        // A server that is gone: the app stays as it is.
        appState.navigationPath = shopPath
        try intent(7, UUID()).save(containerURL: setup.containerURL, now: now)
        XCTAssertFalse(appState.openPendingRoute(now: now))
        XCTAssertEqual(appState.navigationPath, shopPath)
        XCTAssertEqual(appState.activeProfileID, profile.id)
    }

    /// Whichever comes first, the link wins over a control tapped in the same moment.
    @available(iOS 18.0, *)
    @MainActor
    func testADeepLinkWinsOverAPendingRoute() throws {
        let harness = makeHarness()
        defer { harness.cleanup() }
        let demo = DemoDataProvider.demoProfileID
        let link = DeepLinkRoute.site(profileID: demo, siteID: 2).url
        let control = OpenSiteControlIntent(site: SiteWidgetEntity(profileID: demo, profileName: "Demo", siteID: 1, siteName: "One"))
        let now = Date()
        for savesFirst in [true, false] {
            if savesFirst { try control.save(containerURL: harness.containerURL, now: now) }
            harness.appState.handleDeepLink(link, now: now)
            if !savesFirst { try control.save(containerURL: harness.containerURL, now: now.addingTimeInterval(0.5)) }
            XCTAssertFalse(harness.appState.openPendingRoute(now: now.addingTimeInterval(1)))
            XCTAssertEqual(harness.appState.navigationPath.map(\.destination.site.id), [2], "saves first: \(savesFirst)")
        }
        // A later tap is a new wish.
        try control.save(containerURL: harness.containerURL, now: now.addingTimeInterval(10))
        XCTAssertTrue(harness.appState.openPendingRoute(now: now.addingTimeInterval(10)))
        XCTAssertEqual(harness.appState.navigationPath.map(\.destination.site.id), [1])
    }

    // MARK: - M5.4 Alerts

    @MainActor
    func testAlertRulesAskForPermissionOnceAndFollowTheServer() async throws {
        let harness = makeHarness()
        defer { harness.cleanup() }
        let profile = ServerProfile(
            id: UUID(), name: "Alerts", baseURL: URL(string: "https://alerts.example.com")!,
            authStyle: .postBody, allowInsecureHTTP: false, createdAt: Date()
        )
        try harness.tokenStore.save(token: "tok", for: profile.id)
        try harness.appState.saveProfile(profile, token: "tok", discoveredSites: [MatomoSite(id: 3, name: "Shop", mainURL: "https://shop.example.com")])

        let authorizer = CountingAuthorizer()
        var changes = 0
        let model = AlertsSettingsViewModel(appState: harness.appState, authorizer: authorizer, onRulesChanged: { changes += 1 })
        XCTAssertTrue(model.isAvailable)
        XCTAssertTrue(model.rules.isEmpty)
        XCTAssertEqual(authorizer.requests, 0, "No permission prompt before the first rule")

        await model.addRule(siteID: 3, kind: .spike(percent: AlertRule.defaultPercent))
        XCTAssertEqual(authorizer.requests, 1)
        await model.addRule(siteID: nil, kind: .drop(percent: 50))
        XCTAssertEqual(authorizer.requests, 1, "Only the first rule asks")
        XCTAssertEqual(model.rules.count, 2)
        XCTAssertEqual(changes, 2)
        XCTAssertEqual(model.siteName(for: model.rules[1]), String(localized: "All sites"))

        model.updatePercent(of: model.rules[1], to: 150)
        XCTAssertEqual(model.rules[1].kind, .drop(percent: 90), "A drop can't exceed 90%")
        model.updatePercent(of: model.rules[0], to: 5)
        XCTAssertEqual(model.rules[0].kind, .spike(percent: 10))

        model.delete(model.rules[0])
        XCTAssertEqual(model.rules.count, 1)
        XCTAssertEqual(changes, 3)

        // Deleting the server removes its rules.
        try harness.appState.deleteProfile(profile.id)
        XCTAssertTrue(harness.appState.alertStore.loadRules().isEmpty)
    }

    // MARK: - N2.3 Favourites and site groups

    private func overviewSite(
        _ id: Int, _ label: String, visits: Int, previous: Int = 10, revenue: Double? = nil
    ) -> SiteOverviewItem {
        SiteOverviewItem(
            id: id, label: label, mainURL: "", visits: visits, previousVisits: previous, pageviews: visits * 2, actions: visits,
            revenue: revenue
        )
    }

    /// Alpha, Beta and Gamma, busiest first; Beta sells in EUR, the others in CHF.
    @MainActor
    private func makeOverview(_ appState: AppState, _ profile: ServerProfile) throws -> OverviewViewModel {
        try appState.snapshotCache.saveSites([
            MatomoSite(id: 1, name: "Alpha", mainURL: "", currency: "CHF"), MatomoSite(id: 2, name: "Beta", mainURL: "", currency: "EUR"),
            MatomoSite(id: 3, name: "Gamma", mainURL: "", currency: "CHF"),
        ], for: profile.id)
        return OverviewViewModel(appState: appState, snapshot: OverviewSnapshot(profileID: profile.id, period: .today, sites: [
            overviewSite(1, "Alpha", visits: 100, previous: 50, revenue: 10), overviewSite(2, "Beta", visits: 40, revenue: 20),
            overviewSite(3, "Gamma", visits: 5, previous: 5, revenue: 30),
        ], fetchedAt: Date()))
    }

    @MainActor
    func testOverviewTotalsFollowGroupFilter() throws {
        let harness = makeHarness()
        defer { harness.cleanup() }
        let vm = try makeOverview(harness.appState, makeReportsProfile(harness.appState))
        XCTAssertFalse(vm.showsFilters)
        XCTAssertEqual(vm.totalVisits, 145)
        XCTAssertNil(vm.totalRevenue, "two currencies")

        let group = try vm.addGroup(named: "Clients")
        XCTAssertTrue(vm.showsFilters)
        vm.setSite(1, inGroup: group, isIncluded: true)
        vm.setSite(3, inGroup: group, isIncluded: true)
        XCTAssertEqual(vm.totalVisits, 145, "a group alone filters nothing")
        vm.filter = .group(group)
        XCTAssertEqual(vm.filteredSites.map(\.id), [1, 3])
        XCTAssertEqual(vm.totalVisits, 105)
        XCTAssertEqual(vm.totalPreviousVisits, 55)
        XCTAssertEqual(vm.totalPageviews, 210)
        XCTAssertEqual(vm.siteCount, 2)
        XCTAssertEqual(vm.totalRevenue, .init(amount: 40, currencyCode: "CHF"))

        vm.toggleFavourite(3)
        XCTAssertEqual(vm.filteredSites.map(\.id), [3, 1], "favourites lead")
        // The search narrows the filtered sites.
        vm.searchText = "a"
        XCTAssertEqual(vm.siteCount, 2)
        vm.searchText = "beta"
        XCTAssertEqual(vm.siteCount, 0)
        vm.searchText = ""
        vm.filter = .favourites
        XCTAssertEqual(vm.totalVisits, 5)
        XCTAssertEqual(vm.totalRevenue, .init(amount: 30, currencyCode: "CHF"))
    }

    /// The order is kept for the next launch, the filter is not.
    @MainActor
    func testOverviewKeepsTheOrderButNotTheFilter() throws {
        let harness = makeHarness()
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        let vm = try makeOverview(harness.appState, profile)
        vm.setSort(.change)
        XCTAssertEqual(vm.filteredSites.map(\.id), [2, 1, 3])
        vm.toggleFavourite(3)
        vm.filter = .favourites
        let next = try makeOverview(harness.appState, profile)
        XCTAssertEqual(next.filter, .all)
        XCTAssertEqual(next.filteredSites.map(\.id), [3, 2, 1])
        XCTAssertEqual(SitePreferencesStore(containerURL: harness.containerURL).load(profileID: profile.id), .init(favourites: [3], sort: .change))
    }

    @MainActor
    func testFilterFallsBackToAllWhenItsGroupIsDeleted() throws {
        let harness = makeHarness()
        defer { harness.cleanup() }
        let vm = try makeOverview(harness.appState, makeReportsProfile(harness.appState))
        let group = try vm.addGroup(named: "Clients")
        vm.filter = .group(group)
        // An empty group stays selected and shows no sites; the screen says why.
        XCTAssertEqual(vm.filteredSites.count, 0)
        XCTAssertEqual(vm.filter, .group(group))
        vm.deleteGroup(group)
        XCTAssertEqual(vm.filter, .all)
        XCTAssertEqual(vm.siteCount, 3)

        // Without favourites and groups there are no chips to leave the filter with.
        vm.toggleFavourite(1)
        vm.filter = .favourites
        vm.toggleFavourite(1)
        XCTAssertEqual(vm.filter, .all)
        vm.toggleFavourite(2)
        XCTAssertEqual(vm.siteCount, 3, "a new favourite doesn't bring the old filter back")
    }

    @MainActor
    func testGroupNamesAreCheckedInTheOverview() throws {
        let harness = makeHarness()
        defer { harness.cleanup() }
        let vm = try makeOverview(harness.appState, makeReportsProfile(harness.appState))
        let clients = try vm.addGroup(named: " Clients ")
        XCTAssertThrowsError(try vm.addGroup(named: "clients")) { XCTAssertEqual($0 as? SiteGroupNameError, .taken) }
        XCTAssertThrowsError(try vm.addGroup(named: "  ")) { XCTAssertEqual($0 as? SiteGroupNameError, .empty) }
        XCTAssertThrowsError(try vm.renameGroup(clients, to: " "))
        try vm.renameGroup(clients, to: "Customers")
        XCTAssertEqual(vm.preferences.groups.map(\.name), ["Customers"])
    }

    @MainActor
    func testDeletingProfileRemovesPreferences() throws {
        let harness = makeHarness()
        defer { harness.cleanup() }
        let (kept, deleted) = (try makeReportsProfile(harness.appState), try makeReportsProfile(harness.appState))
        for profile in [kept, deleted] {
            harness.appState.updateSitePreferences(of: profile.id) { $0.favourites = [1] }
        }
        try harness.appState.deleteProfile(deleted.id)
        let store = SitePreferencesStore(containerURL: harness.containerURL)
        XCTAssertEqual(store.load(profileID: deleted.id), SitePreferences())
        XCTAssertEqual(harness.appState.sitePreferences(of: deleted.id), SitePreferences())
        XCTAssertEqual(store.load(profileID: kept.id).favourites, [1])
        // A late change must not leave a file of a server that is gone.
        harness.appState.updateSitePreferences(of: deleted.id) { $0.favourites = [2] }
        XCTAssertEqual(store.load(profileID: deleted.id), SitePreferences())
    }

    @MainActor
    func testOnlyChangedFavouritesReloadTheWidgets() throws {
        let harness = makeHarness()
        defer { harness.cleanup() }
        let vm = try makeOverview(harness.appState, makeReportsProfile(harness.appState))
        let before = harness.reloadCount()
        vm.toggleFavourite(2)
        XCTAssertEqual(harness.reloadCount(), before + 1)
        vm.setSort(.name)
        try vm.addGroup(named: "Clients")
        XCTAssertEqual(harness.reloadCount(), before + 1)
        vm.toggleFavourite(2)
        XCTAssertEqual(harness.reloadCount(), before + 2)
    }

    /// A token with fewer rights lists fewer sites; favourites and groups wait for the others to return.
    @MainActor
    func testUnknownSitesAreHiddenButNeverForgotten() async throws {
        final class Answer: @unchecked Sendable { var body = "" }
        let answer = Answer()
        let transport = MockFormHTTPTransport { _ in (Data(answer.body.utf8), 200) }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        let vm = OverviewViewModel(appState: harness.appState)
        let (one, two) = (#"{"idsite":1,"label":"Alpha","nb_visits":9}"#, #"{"idsite":2,"label":"Beta","nb_visits":4}"#)
        let store = SitePreferencesStore(containerURL: harness.containerURL)

        harness.appState.updateSitePreferences(of: profile.id) { $0.favourites = [2] }
        answer.body = "[\(one)]"
        await vm.load()
        XCTAssertEqual(store.load(profileID: profile.id).favourites, [2])
        XCTAssertFalse(vm.showsFilters, "no favourite is listed")
        XCTAssertEqual(vm.siteCount, 1)

        let group = try vm.addGroup(named: "Clients")
        vm.setSite(2, inGroup: group, isIncluded: true)
        XCTAssertTrue(vm.showsFilters)
        vm.filter = .group(group)
        await vm.load(forceRefresh: true)
        XCTAssertEqual(vm.siteCount, 0)
        XCTAssertEqual(store.load(profileID: profile.id).groups.first?.siteIDs, [2])

        answer.body = "[\(one),\(two)]"
        await vm.load(forceRefresh: true)
        XCTAssertEqual(vm.filteredSites.map(\.id), [2])
        vm.filter = .favourites
        XCTAssertEqual(vm.filteredSites.map(\.id), [2])
    }

    /// A move to https or a new host name is the same Matomo.
    @MainActor
    func testChangingTheServerAddressKeepsPreferences() throws {
        let harness = makeHarness()
        defer { harness.cleanup() }
        let old = try makeReportsProfile(harness.appState)
        harness.appState.updateSitePreferences(of: old.id) { $0.favourites = [3] }
        let moved = ServerProfile(
            id: old.id, name: old.name, baseURL: URL(string: "https://new.example.com")!,
            authStyle: old.authStyle, allowInsecureHTTP: false, createdAt: old.createdAt
        )
        try harness.appState.saveProfile(moved, token: "tok", discoveredSites: [])
        XCTAssertEqual(harness.appState.sitePreferences(of: old.id).favourites, [3])
        XCTAssertEqual(SitePreferencesStore(containerURL: harness.containerURL).load(profileID: old.id).favourites, [3])
    }

    /// Before the first unlock the file can't be read: nothing may be saved over it, and it counts again later.
    @MainActor
    func testUnreadablePreferencesAreNeitherReplacedNorForgotten() throws {
        let harness = makeHarness()
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        harness.appState.updateSitePreferences(of: profile.id) { $0.favourites = [3] }
        let file = harness.containerURL.appendingPathComponent("site-prefs-\(profile.id.uuidString).json")
        let original = try Data(contentsOf: file)
        func setPermissions(_ value: Int) throws {
            try FileManager.default.setAttributes([.posixPermissions: value], ofItemAtPath: file.path)
        }
        try setPermissions(0)
        let relaunched = relaunch(harness.registry, harness.snapshotCache, harness.tokenStore, harness.containerURL)
        XCTAssertEqual(relaunched.sitePreferences(of: profile.id), SitePreferences())
        relaunched.updateSitePreferences(of: profile.id) { $0.toggleFavourite(8) }
        XCTAssertNotNil(relaunched.lastRedactedDiagnostic)
        try setPermissions(0o644)
        XCTAssertEqual(try Data(contentsOf: file), original)
        XCTAssertEqual(relaunched.sitePreferences(of: profile.id).favourites, [3])
        relaunched.updateSitePreferences(of: profile.id) { $0.toggleFavourite(8) }
        XCTAssertEqual(SitePreferencesStore(containerURL: harness.containerURL).load(profileID: profile.id).favourites, [3, 8])
    }

    /// No editor may open for a group that wasn't stored.
    @MainActor
    func testAGroupIsNotAddedWhileThePreferencesAreUnreadable() throws {
        let harness = makeHarness()
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        try makeOverview(harness.appState, profile).addGroup(named: "Clients")
        let file = harness.containerURL.appendingPathComponent("site-prefs-\(profile.id.uuidString).json")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        let relaunched = relaunch(harness.registry, harness.snapshotCache, harness.tokenStore, harness.containerURL)
        let vm = try makeOverview(relaunched, profile)
        XCTAssertThrowsError(try vm.addGroup(named: "Partners")) { XCTAssertTrue($0 is SiteGroupNotStored, "\($0)") }
        XCTAssertThrowsError(try vm.addGroup(named: " ")) { XCTAssertEqual($0 as? SiteGroupNameError, .empty) }
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        let partners = try vm.addGroup(named: "Partners")
        XCTAssertEqual(vm.preferences.groups.map(\.name), ["Clients", "Partners"])
        XCTAssertEqual(vm.preferences.groups.last?.id, partners)
    }

    @MainActor
    func testAMalformedGroupIsReported() throws {
        let harness = makeHarness()
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        let file = harness.containerURL.appendingPathComponent("site-prefs-\(profile.id.uuidString).json")
        try Data(#"{"favourites":[3],"groups":[{"name":"Secret client"}]}"#.utf8).write(to: file)
        let relaunched = relaunch(harness.registry, harness.snapshotCache, harness.tokenStore, harness.containerURL)
        XCTAssertEqual(relaunched.sitePreferences(of: profile.id), SitePreferences(favourites: [3]))
        XCTAssertEqual(
            relaunched.lastRedactedDiagnostic, "Some saved groups could not be read and were removed. A copy was kept."
        )
        let again = relaunch(harness.registry, harness.snapshotCache, harness.tokenStore, harness.containerURL)
        XCTAssertNil(again.lastRedactedDiagnostic, "once")
        XCTAssertEqual(again.sitePreferences(of: profile.id).favourites, [3])
    }

    /// The file couldn't be read when the app started, so sync or the Watch would be the first to open it.
    @MainActor
    func testAMalformedGroupIsReportedWhoeverNeedsTheListFirst() throws {
        final class Watch: WatchSession {
            let canSend = true
            private(set) var applicationContext: [String: Any] = [:]
            func updateApplicationContext(_ context: [String: Any]) { applicationContext = context }
        }
        for isWatch in [true, false] {
            let harness = makeHarness()
            defer { harness.cleanup() }
            let profile = try makeReportsProfile(harness.appState)
            let file = harness.containerURL.appendingPathComponent("site-prefs-\(profile.id.uuidString).json")
            try Data(#"{"favourites":[3],"groups":[{"name":"Secret client"}]}"#.utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
            let relaunched = AppState(
                profileRegistry: harness.registry, snapshotCache: harness.snapshotCache, tokenStore: harness.tokenStore,
                alertStore: AlertStore(containerURL: harness.containerURL),
                sitePreferencesStore: SitePreferencesStore(containerURL: harness.containerURL),
                cloudStore: InMemoryCloudKeyValueStore(), cloudAccount: InMemoryCloudAccount(Data([1])), assistant: StubAssistant(), searchIndex: RecordingSearchIndex(), defaults: nil, reloadWidgets: {}
            )
            XCTAssertNil(relaunched.lastRedactedDiagnostic)
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
            if isWatch {
                relaunched.connectWatch(Watch()).send()
            } else {
                relaunched.setCloudSync(true)
            }
            XCTAssertEqual(
                relaunched.lastRedactedDiagnostic, "Some saved groups could not be read and were removed. A copy was kept."
            )
        }
    }

    @MainActor
    func testDamagedPreferencesAreKeptAsideAndReported() throws {
        let harness = makeHarness()
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        let file = harness.containerURL.appendingPathComponent("site-prefs-\(profile.id.uuidString).json")
        let copy = harness.containerURL.appendingPathComponent("site-prefs-\(profile.id.uuidString).corrupt")
        let original = Data(#"{"favourites":[3],"groups":[{"name":"Secret client""#.utf8)
        try original.write(to: file)
        let relaunched = relaunch(harness.registry, harness.snapshotCache, harness.tokenStore, harness.containerURL)
        XCTAssertEqual(relaunched.sitePreferences(of: profile.id), SitePreferences())
        let diagnostic = try XCTUnwrap(relaunched.lastRedactedDiagnostic)
        XCTAssertFalse(diagnostic.contains("Secret"))
        relaunched.updateSitePreferences(of: profile.id) { $0.favourites = [5] }
        XCTAssertEqual(try Data(contentsOf: copy), original)
        XCTAssertEqual(SitePreferencesStore(containerURL: harness.containerURL).load(profileID: profile.id).favourites, [5])
        try relaunched.deleteProfile(profile.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
    }

    @MainActor
    private func relaunch(
        _ registry: ProfileRegistry, _ cache: SnapshotCache, _ tokens: InMemoryTokenStore, _ dir: URL
    ) -> AppState {
        AppState(
            profileRegistry: registry, snapshotCache: cache, tokenStore: tokens,
            alertStore: AlertStore(containerURL: dir), sitePreferencesStore: SitePreferencesStore(containerURL: dir),
            assistant: StubAssistant(), searchIndex: RecordingSearchIndex(), defaults: nil,
            reloadWidgets: {}
        )
    }

    /// The filter survives another period, but not another server.
    @MainActor
    func testFilterStaysWithItsServer() async throws {
        let transport = MockFormHTTPTransport { _ in
            (Data(#"[{"idsite":1,"label":"Alpha","nb_visits":9},{"idsite":2,"label":"Beta","nb_visits":4}]"#.utf8), 200)
        }
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        let (one, two) = (try makeReportsProfile(harness.appState), try makeReportsProfile(harness.appState))
        for profile in [one, two] {
            harness.appState.updateSitePreferences(of: profile.id) { $0.favourites = [2] }
        }
        let vm = OverviewViewModel(appState: harness.appState)
        await vm.load()
        vm.filter = .favourites
        vm.period = .week
        await vm.load()
        XCTAssertEqual(vm.filter, .favourites)
        XCTAssertEqual(vm.filteredSites.map(\.id), [2])
        harness.appState.selectProfile(one.id)
        await vm.load()
        XCTAssertEqual(vm.filter, .all)
        XCTAssertEqual(vm.siteCount, 2)
    }

    @MainActor
    func testDemoFavouritesNeverMixWithAServer() async throws {
        let harness = makeHarness()
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        harness.appState.updateSitePreferences(of: profile.id) { $0.favourites = [1] }
        harness.appState.enterDemoMode()
        let vm = OverviewViewModel(appState: harness.appState)
        await vm.load()
        XCTAssertFalse(vm.showsFilters, "the sample data starts without favourites")
        vm.toggleFavourite(DemoDataProvider.sites[2].id)
        XCTAssertEqual(vm.filteredSites.first?.id, DemoDataProvider.sites[2].id)
        let store = SitePreferencesStore(containerURL: harness.containerURL)
        XCTAssertEqual(store.load(profileID: DemoDataProvider.demoProfileID).favourites, [DemoDataProvider.sites[2].id])
        XCTAssertEqual(store.load(profileID: profile.id).favourites, [1])
    }

    /// A widget placed with 1.0 or 1.1 has no scope in its configuration: the parameter's default applies.
    @MainActor
    func testTopSitesWidgetFavouritesScope() async throws {
        XCTAssertEqual(SelectProfileIntent().scope, .all)
        XCTAssertEqual(SelectProfileIntent(profile: nil).scope.topSitesScope, .all)
        XCTAssertEqual(SelectProfileIntent(profile: nil, scope: .favourites).scope.topSitesScope, .favourites)
        XCTAssertEqual(TopSitesScopeAppEnum.allCases.map(\.rawValue), ["all", "favourites"])

        // What the app stores is what the widget reads.
        let harness = makeHarness()
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        let sites = (1 ... 9).map { overviewSite($0, "Site \($0)", visits: 100 - $0) }
        let snapshot = OverviewSnapshot(profileID: profile.id, period: .today, sites: sites, fetchedAt: Date())
        try harness.snapshotCache.saveOverview(snapshot)
        let vm = OverviewViewModel(appState: harness.appState, snapshot: snapshot)
        let loader = WidgetDataLoader(
            profileRegistry: harness.registry, snapshotCache: harness.snapshotCache, tokenStore: harness.tokenStore,
            sitePreferences: SitePreferencesStore(containerURL: harness.containerURL)
        )
        func entry(_ scope: TopSitesScopeAppEnum) async -> TopSitesWidgetEntryData {
            await loader.loadTopSitesEntry(
                pinnedProfileID: profile.id, periodOverride: .day, scope: scope.topSitesScope, policy: .cacheOnly
            )
        }
        let without = await entry(.favourites)
        XCTAssertTrue(without.lacksFavourites)
        vm.toggleFavourite(9)
        let chosen = await entry(.favourites)
        XCTAssertEqual(chosen.sites.map(\.id), [9])
        XCTAssertFalse(chosen.lacksFavourites)
        let all = await entry(.all)
        XCTAssertEqual(all.sites.map(\.id), [1, 2, 3, 4])
    }

    // MARK: - N2.2 Revenue

    @MainActor
    func testOverviewAddsUpRevenueOnlyInOneCurrency() throws {
        let harness = makeHarness()
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        func site(_ id: Int, _ revenue: Double?) -> SiteOverviewItem {
            SiteOverviewItem(id: id, label: "Site \(id)", mainURL: "", visits: 1, previousVisits: 1, pageviews: 1, actions: 1, revenue: revenue)
        }
        func total(_ rows: [SiteOverviewItem], _ currencies: [Int: String]) throws -> OverviewViewModel.Revenue? {
            try harness.snapshotCache.saveSites(
                rows.map { MatomoSite(id: $0.id, name: $0.label, mainURL: "", currency: currencies[$0.id]) }, for: profile.id
            )
            return OverviewViewModel(
                appState: harness.appState,
                snapshot: OverviewSnapshot(profileID: profile.id, period: .today, sites: rows, fetchedAt: Date())
            ).totalRevenue
        }
        XCTAssertEqual(try total([site(1, 10.5), site(2, 20)], [1: "CHF", 2: "CHF"]), .init(amount: 30.5, currencyCode: "CHF"))
        XCTAssertNil(try total([site(1, 10), site(2, 20)], [1: "CHF", 2: "EUR"]))
        XCTAssertNil(try total([site(1, 10), site(2, 20)], [1: "CHF"]), "an unknown currency is never added to others")
        XCTAssertNil(try total([site(1, 10), site(2, 20)], [:]))
        // Sites that earn nothing don't count, whatever their currency.
        XCTAssertEqual(
            try total([site(1, 10), site(2, 0), site(3, nil)], [1: "CHF", 2: "EUR"]), .init(amount: 10, currencyCode: "CHF")
        )
        XCTAssertEqual(try total([site(1, 10), site(2, 0)], [:]), .init(amount: 10, currencyCode: nil))
        XCTAssertNil(try total([site(1, 0), site(2, nil)], [1: "CHF", 2: "CHF"]))
    }

    /// The search field narrows the other totals, too.
    @MainActor
    func testOverviewRevenueFollowsTheSearch() throws {
        let harness = makeHarness()
        defer { harness.cleanup() }
        let profile = try makeReportsProfile(harness.appState)
        try harness.snapshotCache.saveSites([
            MatomoSite(id: 1, name: "Alpha", mainURL: "", currency: "CHF"), MatomoSite(id: 2, name: "Beta", mainURL: "", currency: "EUR"),
        ], for: profile.id)
        let vm = OverviewViewModel(appState: harness.appState, snapshot: OverviewSnapshot(profileID: profile.id, period: .today, sites: [
            SiteOverviewItem(id: 1, label: "Alpha", mainURL: "", visits: 1, previousVisits: 1, pageviews: 1, actions: 1, revenue: 10),
            SiteOverviewItem(id: 2, label: "Beta", mainURL: "", visits: 1, previousVisits: 1, pageviews: 1, actions: 1, revenue: 20),
        ], fetchedAt: Date()))
        XCTAssertNil(vm.totalRevenue)
        vm.searchText = "beta"
        XCTAssertEqual(vm.totalRevenue, .init(amount: 20, currencyCode: "EUR"))
    }

    @MainActor
    func testOverviewLearnsTheCurrencyWhenTheSiteListArrives() async throws {
        let recorder = RequestRecorder()
        let transport = siteListTransport(
            recorder, list: #"[{"idsite":3,"name":"Shop","main_url":"https://shop.example.com","ecommerce":1,"currency":"CHF"}]"#
        )
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        defer { harness.cleanup() }
        _ = try makeReportsProfile(harness.appState)
        let vm = OverviewViewModel(appState: harness.appState)
        await vm.load()
        let isKnown = await eventually { vm.currencyCode(for: 3) == "CHF" }
        XCTAssertTrue(isKnown)
        XCTAssertEqual(listRequests(recorder), 1, "no request of its own")
    }

    /// A widget placed with 1.0 or 1.1 has no metric in its configuration: the parameter's default applies.
    @MainActor
    func testPlacedWidgetWithoutMetricParameterShowsVisits() {
        XCTAssertEqual(SelectSiteIntent().metric, .visits)
        XCTAssertEqual(SelectSiteIntent(site: nil).metric.siteMetric, .visits)
        XCTAssertEqual(SelectSiteIntent(site: nil, metric: .revenue).metric.siteMetric, .revenue)
        XCTAssertEqual(SiteMetricAppEnum.allCases.map(\.rawValue), ["visits", "revenue"])
    }

    @MainActor
    func testRevenueAlertCanBeAddedForSpikeAndDropOnly() async throws {
        let harness = try makeAlertsHarness(transport: MockFormHTTPTransport { _ in (Data("[]".utf8), 200) })
        defer { harness.cleanup() }
        let model = harness.model
        await model.addNewRule()
        XCTAssertNil(model.rules.last?.metric, "visits are written as before")

        model.newMetric = .revenue
        XCTAssertTrue(model.offersMetric)
        model.newSiteID = 3
        await model.addNewRule()
        XCTAssertEqual(model.rules.last?.metric, .revenue)
        model.updatePercent(of: model.rules[1], to: 80)
        XCTAssertEqual(model.rules[1].kind, .spike(percent: 80))
        XCTAssertEqual(model.rules[1].metric, .revenue)

        model.newKind = .record
        XCTAssertFalse(model.offersMetric)
        await model.addNewRule()
        XCTAssertNil(model.rules.last?.metric)
    }

    // MARK: - N1.3 More alert types

    @MainActor
    private func makeAlertsHarness(
        transport: MockFormHTTPTransport
    ) throws -> (model: AlertsSettingsViewModel, appState: AppState, containerURL: URL, cleanup: () -> Void) {
        let harness = makeHarness(apiClient: MatomoAPIClient(transport: transport))
        let profile = ServerProfile(
            id: UUID(), name: "Alerts", baseURL: URL(string: "https://alerts.example.com")!,
            authStyle: .postBody, allowInsecureHTTP: false, createdAt: Date()
        )
        try harness.appState.saveProfile(profile, token: "tok", discoveredSites: [
            MatomoSite(id: 3, name: "Shop", mainURL: "https://shop.example.com"),
            MatomoSite(id: 4, name: "Blog", mainURL: "https://blog.example.com"),
        ])
        let model = AlertsSettingsViewModel(appState: harness.appState, authorizer: CountingAuthorizer(), onRulesChanged: {})
        return (model, harness.appState, harness.containerURL, harness.cleanup)
    }

    @MainActor
    func testGoalAlertNeedsASiteAndOffersItsGoals() async throws {
        let transport = MockFormHTTPTransport { _ in
            (Data(#"[{"idgoal":"1","name":"Contact"},{"idgoal":"2","name":"Newsletter"}]"#.utf8), 200)
        }
        let harness = try makeAlertsHarness(transport: transport)
        defer { harness.cleanup() }
        let model = harness.model

        model.newKind = .goalConversions
        XCTAssertFalse(model.canAdd, "A goal alert always has a site")
        await model.addNewRule()
        XCTAssertTrue(model.rules.isEmpty)

        model.newSiteID = 3
        await model.loadGoals()
        XCTAssertEqual(model.goalsState, .loaded([MatomoGoal(id: 1, name: "Contact"), MatomoGoal(id: 2, name: "Newsletter")]))
        XCTAssertNil(model.newGoalID, "Any goal comes first")
        await model.addNewRule()
        XCTAssertEqual(model.rules.last?.kind, .goalConversions(goalID: nil))
        XCTAssertNil(model.rules.last?.goalName)

        model.newGoalID = 2
        await model.addNewRule()
        XCTAssertEqual(model.rules.last?.kind, .goalConversions(goalID: 2))
        XCTAssertEqual(model.rules.last?.siteID, 3)
        XCTAssertEqual(model.rules.last?.goalName, "Newsletter")

        // Another site has other goals.
        model.newSiteID = 4
        XCTAssertNil(model.newGoalID)
        XCTAssertEqual(model.goalsState, .loading)
        XCTAssertFalse(model.canAdd)

        // Rules without a percentage are left alone.
        let rule = try XCTUnwrap(model.rules.last)
        model.updatePercent(of: rule, to: 70)
        XCTAssertEqual(model.rules.last, rule)
    }

    @MainActor
    func testGoalAlertWithoutGoalsOrWithoutAnswer() async throws {
        let none = try makeAlertsHarness(transport: MockFormHTTPTransport { _ in (Data("[]".utf8), 200) })
        defer { none.cleanup() }
        none.model.newKind = .goalConversions
        none.model.newSiteID = 3
        await none.model.loadGoals()
        XCTAssertEqual(none.model.goalsState, .loaded([]))
        XCTAssertFalse(none.model.canAdd)

        let off = try makeAlertsHarness(transport: MockFormHTTPTransport { _ in
            (Data(#"{"result":"error","message":"The plugin Goals is not enabled."}"#.utf8), 200)
        })
        defer { off.cleanup() }
        off.model.newKind = .goalConversions
        off.model.newSiteID = 3
        await off.model.loadGoals()
        XCTAssertEqual(off.model.goalsState, .unavailable)
        XCTAssertFalse(off.model.canAdd)

        let offline = try makeAlertsHarness(transport: MockFormHTTPTransport { _ in throw URLError(.notConnectedToInternet) })
        defer { offline.cleanup() }
        offline.model.newKind = .goalConversions
        offline.model.newSiteID = 3
        await offline.model.loadGoals()
        XCTAssertEqual(offline.model.goalsState, .failed)
        XCTAssertFalse(offline.model.canAdd)
        // Other kinds don't depend on the goals.
        offline.model.newKind = .noTraffic
        XCTAssertTrue(offline.model.canAdd)
        offline.model.newSiteID = nil
        await offline.model.addNewRule()
        XCTAssertEqual(offline.model.rules.map(\.kind), [.noTraffic])
        XCTAssertNil(offline.model.rules.first?.siteID)
    }

    // MARK: - P2.4 New referrer, 404 spike, slow pages

    @MainActor
    func testNewAlertKindsNeedASite() async throws {
        // Unlike a goal alert they need nothing from the server.
        let harness = try makeAlertsHarness(transport: MockFormHTTPTransport { _ in throw URLError(.notConnectedToInternet) })
        defer { harness.cleanup() }
        let model = harness.model
        XCTAssertEqual(
            AlertKindOption.allCases, [.spike, .drop, .noTraffic, .record, .goalConversions, .newReferrer, .notFound, .slowPages]
        )
        XCTAssertEqual(AlertKindOption.allCases.filter(\.needsSite), [.goalConversions, .newReferrer, .notFound, .slowPages])
        XCTAssertEqual(AlertKindOption.allCases.filter { $0.hint != nil }, [.newReferrer, .notFound, .slowPages])
        XCTAssertEqual(AlertKindOption.notFound.hint?.contains("Needs 404 tracking as in Matomo's guide."), true)

        let kinds: [(AlertKindOption, AlertRule.Kind)] = [(.newReferrer, .newReferrer), (.notFound, .notFound), (.slowPages, .slowPages)]
        for (index, (option, kind)) in kinds.enumerated() {
            model.newKind = option
            model.newSiteID = nil
            XCTAssertFalse(model.canAdd, "\(option) is about one site")
            await model.addNewRule()
            XCTAssertEqual(model.rules.count, index)

            model.newSiteID = 4
            XCTAssertTrue(model.canAdd)
            await model.addNewRule()
            let rule = try XCTUnwrap(model.rules.last)
            XCTAssertEqual(rule.kind, kind)
            XCTAssertEqual(rule.siteID, 4)
            XCTAssertNil(rule.metric)
            XCTAssertNil(rule.goalName)
            XCTAssertEqual(model.siteName(for: rule), "Blog")
            // No percentage to change.
            model.updatePercent(of: rule, to: 70)
            XCTAssertEqual(model.rules.last, rule)
        }
        XCTAssertEqual(harness.appState.alertStore.loadRules().map(\.kind), kinds.map(\.1))

        // What a new-referrer rule has learnt goes with it.
        let referrer = try XCTUnwrap(model.rules.first)
        try harness.appState.alertStore.saveReferrerState(ReferrerAlertState(known: ["example.org"]), ruleID: referrer.id)
        model.delete(referrer)
        XCTAssertNil(harness.appState.alertStore.loadReferrerState(ruleID: referrer.id))
        XCTAssertEqual(model.rules.map(\.kind), [.notFound, .slowPages])
    }

    /// A new-referrer alert is no once-a-day alert, and the list of alerts says so in both languages.
    func testAlertsFooterNamesTheAlertsThatNotifyMoreThanOnceADay() throws {
        let key = "For %@; the alerts of your other servers keep running. An alert for all sites looks at the 10 busiest, or for revenue at the 10 that earn the most. Each alert notifies you at most once a day, goal and new-referrer alerts whenever a check finds something new."
        let german = try XCTUnwrap(Bundle.main.path(forResource: "de", ofType: "lproj").flatMap(Bundle.init(path:)))
        let text = german.localizedString(forKey: key, value: "missing", table: nil)
        XCTAssertTrue(text.hasSuffix("Ziel- und Verweis-Alarme immer dann, wenn eine Prüfung Neues findet."), text)
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Ujelang/Settings/AlertsSettingsView.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(source.contains("goal and new-referrer alerts whenever a check finds something new."))
    }

    // MARK: - N1.4 Weekly summary

    @MainActor
    func testWeeklySummaryAsksForPermissionAndFollowsTheServer() async throws {
        let harness = try makeAlertsHarness(transport: MockFormHTTPTransport { _ in (Data("[]".utf8), 200) })
        defer { harness.cleanup() }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Zurich"))
        // Tuesday
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-22T10:00:00+01:00"))
        let store = harness.appState.alertStore
        let authorizer = CountingAuthorizer()
        var changes = 0
        let model = AlertsSettingsViewModel(
            appState: harness.appState, authorizer: authorizer, onRulesChanged: { changes += 1 }, calendar: calendar, now: { now }
        )
        XCTAssertFalse(model.digest.isEnabled)
        XCTAssertEqual(authorizer.requests, 0)

        await model.setDigestEnabled(true)
        XCTAssertTrue(model.digest.isEnabled)
        XCTAssertTrue(store.loadDigest().isEnabled)
        XCTAssertEqual(authorizer.requests, 1)
        XCTAssertEqual(changes, 1)
        XCTAssertFalse(WeeklyDigest.isDue(settings: store.loadDigest(), now: now, calendar: calendar), "Monday is over")

        model.setDigestTime(weekday: 6, hour: 17)
        XCTAssertEqual(store.loadDigest().weekday, 6)
        XCTAssertEqual(store.loadDigest().hour, 17)
        let friday = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-25T17:00:00+01:00"))
        XCTAssertTrue(WeeklyDigest.isDue(settings: store.loadDigest(), now: friday, calendar: calendar))

        await model.setDigestEnabled(false)
        XCTAssertFalse(store.loadDigest().isEnabled)
        XCTAssertEqual(model.digest.weekday, 6, "The time is kept")
        XCTAssertEqual(authorizer.requests, 1)
        XCTAssertEqual(changes, 3)
    }

    @MainActor
    func testWeeklySummaryWithoutPermissionOrStorage() async throws {
        let harness = try makeAlertsHarness(transport: MockFormHTTPTransport { _ in (Data("[]".utf8), 200) })
        defer { harness.cleanup() }
        let model = AlertsSettingsViewModel(
            appState: harness.appState, authorizer: StubAuthorizer(granted: false, denied: true), onRulesChanged: {}
        )
        await model.setDigestEnabled(true)
        XCTAssertTrue(model.digest.isEnabled)
        XCTAssertTrue(model.notificationsDenied, "The screen says that iOS won't show it")
        await model.setDigestEnabled(false)

        // Nothing saved: the toggle goes back to off, with a message.
        let file = harness.containerURL.appendingPathComponent("digest.json")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        await model.setDigestEnabled(true)
        XCTAssertFalse(model.digest.isEnabled)
        XCTAssertTrue(model.digestSaveFailed)
    }

    @MainActor
    func testWeeklySummaryTimesFollowTheLocale() {
        let us = Locale(identifier: "en_US"), german = Locale(identifier: "de_DE")
        XCTAssertEqual(AlertsSettingsViewModel.weekdays(locale: us).map(\.name).first, "Sunday")
        XCTAssertEqual(AlertsSettingsViewModel.weekdays(locale: german).map(\.name).first, "Montag")
        XCTAssertEqual(AlertsSettingsViewModel.weekdays(locale: german).first?.id, 2)
        XCTAssertEqual(Set(AlertsSettingsViewModel.weekdays(locale: german).map(\.id)), Set(1 ... 7))
        XCTAssertEqual(AlertsSettingsViewModel.hourTitle(8, locale: us).replacingOccurrences(of: "\u{202F}", with: " "), "8 AM")
        XCTAssertEqual(AlertsSettingsViewModel.hourTitle(17, locale: german), "17 Uhr")
    }

    @MainActor
    func testAlertsAreUnavailableInDemoMode() async {
        let harness = makeHarness()
        defer { harness.cleanup() }
        harness.appState.enterDemoMode()
        let authorizer = CountingAuthorizer()
        let model = AlertsSettingsViewModel(appState: harness.appState, authorizer: authorizer, onRulesChanged: {})
        XCTAssertFalse(model.isAvailable)
        await model.addRule(siteID: 1, kind: .spike(percent: 50))
        XCTAssertTrue(harness.appState.alertStore.loadRules().isEmpty)
        await model.setDigestEnabled(true)
        XCTAssertFalse(harness.appState.alertStore.loadDigest().isEnabled)
        XCTAssertEqual(authorizer.requests, 0)
    }
}

private actor MockFormHTTPTransport: HTTPTransport {
    typealias Handler = @Sendable (URLRequest) throws -> (Data, Int)

    private let handler: Handler

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, statusCode) = try handler(request)
        let url = request.url ?? URL(string: "https://example.com/index.php")!
        let response = HTTPURLResponse(
            url: url,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: nil
        )!
        return (data, response)
    }
}

private actor GatedMockFormHTTPTransport: HTTPTransport {
    private var didStartRequest = false
    private var startedWaiter: CheckedContinuation<Void, Never>?
    private var responseGate: CheckedContinuation<Void, Never>?

    func waitUntilRequestStarted() async {
        if didStartRequest {
            return
        }
        await withCheckedContinuation { continuation in
            startedWaiter = continuation
        }
    }

    func resumeWithSuccessResponse() {
        responseGate?.resume()
        responseGate = nil
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        didStartRequest = true
        startedWaiter?.resume()
        startedWaiter = nil

        await withCheckedContinuation { continuation in
            responseGate = continuation
        }

        let sitesJSON = #"[{"idsite":"1","name":"Cancelled Site","main_url":"https://cancelled.example.com"}]"#
        let url = request.url ?? URL(string: "https://cancelled.example.com/index.php")!
        let response = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: nil
        )!
        return (Data(sitesJSON.utf8), response)
    }
}

private actor ScriptedOverviewHTTPTransport: HTTPTransport {
    private var nextRequestIndex = 0
    private var startedWaiters: [Int: CheckedContinuation<Void, Never>] = [:]
    private var startedIndices: Set<Int> = []
    private var responseWaiters: [Int: CheckedContinuation<Result<(Data, Int), Error>, Never>] = [:]
    private var bufferedResults: [Int: Result<(Data, Int), Error>] = [:]

    func waitUntilRequestStarted(index: Int) async {
        if startedIndices.contains(index) {
            return
        }
        await withCheckedContinuation { continuation in
            startedWaiters[index] = continuation
        }
    }

    func resumeRequest(index: Int, result: Result<(Data, Int), Error>) {
        if let waiter = responseWaiters.removeValue(forKey: index) {
            waiter.resume(returning: result)
        } else {
            bufferedResults[index] = result
        }
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        // The once-per-launch site list request runs beside the scripted ones; these tests don't answer it.
        let sent = (request.url?.absoluteString ?? "") + String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        if sent.contains("getSitesWithAtLeastViewAccess") {
            throw URLError(.timedOut)
        }
        // Nor the hours of the comparison day, asked for after the overview's own answer.
        if sent.contains("getVisitInformationPerServerTime") {
            throw URLError(.timedOut)
        }
        let index = nextRequestIndex
        nextRequestIndex += 1
        startedIndices.insert(index)
        startedWaiters.removeValue(forKey: index)?.resume()

        let result: Result<(Data, Int), Error>
        if let buffered = bufferedResults.removeValue(forKey: index) {
            result = buffered
        } else {
            result = await withCheckedContinuation { continuation in
                responseWaiters[index] = continuation
            }
        }

        let (data, statusCode) = try result.get()
        let url = request.url ?? URL(string: "https://stats.example.com/index.php")!
        let response = HTTPURLResponse(
            url: url,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: nil
        )!
        return (data, response)
    }
}

/// Thread-safe request counter for the real-time polling tests.
private final class LiveRequestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func increment() { lock.lock(); value += 1; lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return value }
}

private extension SiteDashboardSnapshot {
    /// The same numbers as another server's, for a cache file.
    func stored(for profileID: UUID, fetchedAt: Date? = nil) -> SiteDashboardSnapshot {
        SiteDashboardSnapshot(
            profileID: profileID, siteID: siteID, range: range, summary: summary, actionsSummary: actionsSummary, sparkline: sparkline,
            topPages: topPages, topReferrers: topReferrers, topCountries: topCountries, fetchedAt: fetchedAt ?? self.fetchedAt,
            previousSummary: previousSummary
        )
    }
}

/// Switches the mocked `Goals.getGoals` answer between calls.
final class GoalsMode: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = 0
    var value: Int {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// Counts concurrent mocked requests.
final class InFlightTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var current = 0
    private(set) var maximum = 0
    private(set) var total = 0

    func begin() {
        lock.withLock {
            current += 1
            total += 1
            maximum = max(maximum, current)
        }
    }

    func end() {
        lock.withLock { current -= 1 }
    }
}

/// Unlike `MockFormHTTPTransport` (an actor, which runs one request at a time), lets requests overlap.
final class ConcurrentMockTransport: HTTPTransport, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) async throws -> (Data, Int)
    private let handler: Handler

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, status) = try await handler(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        return (data, response)
    }
}

/// Collects the URLs the mocked transport saw.
final class RequestRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []
    var urls: [String] { lock.withLock { stored } }
    func record(_ url: String) { lock.withLock { stored.append(url) } }
    func reset() { lock.withLock { stored = [] } }
}

/// One decoded query item of a mocked request.
private func queryItem(_ name: String, of request: URLRequest) -> String? {
    request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?
        .queryItems?.first { $0.name == name }?.value
}

/// Counts notification permission requests (M5.4).
final class CountingAuthorizer: NotificationAuthorizing, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var requests: Int { lock.withLock { count } }
    func requestAuthorization() async -> Bool {
        lock.withLock { count += 1 }
        return true
    }

    func isDenied() async -> Bool { false }
}
