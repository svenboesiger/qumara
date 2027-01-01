import SwiftUI
import UjelangCore
import XCTest
@testable import Ujelang

/// Routes and the screens' models: what a route opens, and how long the model behind it lives.
@MainActor
final class NavigationTests: XCTestCase {
    private let demo = DemoDataProvider.demoProfileID

    private func demoSite(_ index: Int) -> SiteDestination {
        SiteDestination(profileID: demo, site: DemoDataProvider.sites[index])
    }

    func testRouteToSetsPathAndSelection() throws {
        let harness = NavigationHarness()
        defer { harness.cleanup() }
        let appState = harness.appState
        XCTAssertNil(appState.selectedDestination)

        appState.handleDeepLink(DeepLinkRoute.site(profileID: demo, siteID: DemoDataProvider.sites[1].id).url)
        XCTAssertEqual(appState.navigationPath, [.site(demoSite(1))])
        XCTAssertEqual(appState.selectedDestination, demoSite(1))

        // A report on top belongs to the selected site; the next link replaces both.
        appState.navigationPath.append(.goals(demoSite(1)))
        XCTAssertEqual(appState.selectedDestination, demoSite(1))
        appState.handleDeepLink(DeepLinkRoute.site(profileID: demo, siteID: DemoDataProvider.sites[0].id).url)
        XCTAssertEqual(appState.navigationPath, [.site(demoSite(0))])
        XCTAssertEqual(appState.selectedDestination, demoSite(0))

        appState.handleDeepLink(DeepLinkRoute.overview(profileID: demo).url)
        XCTAssertNil(appState.selectedDestination)
    }

    func testSwitchingTheSiteReplacesItsReports() {
        let harness = NavigationHarness()
        defer { harness.cleanup() }
        harness.appState.navigationPath = [.site(demoSite(0)), .report(demoSite(0), descriptorID: "devices.type")]
        harness.appState.switchSelectedSite(to: demoSite(1))
        XCTAssertEqual(harness.appState.navigationPath, [.site(demoSite(1))])

        // Without a site on screen there is nothing to switch.
        harness.appState.navigationPath = []
        harness.appState.switchSelectedSite(to: demoSite(1))
        XCTAssertEqual(harness.appState.navigationPath, [])
    }

    func testDeletingAServerRemovesItsRoutes() throws {
        let harness = NavigationHarness()
        defer { harness.cleanup() }
        let server = try harness.saveServer()
        let shop = SiteDestination(profileID: server.id, site: MatomoSite(id: 3, name: "Shop", mainURL: ""))
        harness.appState.navigationPath = [.site(shop), .topList(shop, .pages), .report(shop, descriptorID: "devices.type")]
        try harness.appState.deleteProfile(server.id)
        XCTAssertEqual(harness.appState.navigationPath, [])
    }

    /// Built-in, AI and custom dimension reports are found by ID; one the server doesn't list (any more) isn't.
    func testReportRoutesFindTheirReportByID() async throws {
        let harness = NavigationHarness()
        defer { harness.cleanup() }
        harness.appState.enterDemoMode()
        let site = demoSite(0)
        harness.appState.navigationPath = [.site(site)]
        let models = ScreenModels(appState: harness.appState)
        let dashboard = models.dashboard(for: site)
        let custom = try XCTUnwrap(DemoDataProvider.customDimensions(siteID: site.site.id).first)
        XCTAssertNil(models.report(for: .report(site, descriptorID: custom.id)), "not loaded yet")

        await dashboard.loadAll()
        let ai = try XCTUnwrap(dashboard.visibleAIAssistants?.descriptors.first)
        let visits = try XCTUnwrap(dashboard.snapshot).summary.visits
        for (id, total) in [("devices.type", visits), (custom.id, visits), (ai.id, nil)] {
            let route = AppRoute.report(site, descriptorID: id)
            harness.appState.navigationPath = [.site(site), route]
            let model = try XCTUnwrap(models.report(for: route), id)
            XCTAssertEqual(model.descriptor.id, id)
            XCTAssertEqual(models.visitsTotal(for: model), total, "agents and chatbots are no visits of the site: \(id)")
        }
        XCTAssertNil(models.report(for: .report(site, descriptorID: "dyn.CustomDimensions.getCustomDimension.99")))
        XCTAssertNil(models.report(for: .report(demoSite(1), descriptorID: "devices.type")), "another site than the dashboard's")
    }

    func testScreensKeepRangeAndSegmentOfTheDashboard() async throws {
        let harness = NavigationHarness()
        defer { harness.cleanup() }
        harness.appState.enterDemoMode()
        let site = demoSite(0)
        let models = ScreenModels(appState: harness.appState)
        harness.appState.navigationPath = [.site(site)]
        let dashboard = models.dashboard(for: site)
        dashboard.range = .preset(.last7)
        await dashboard.loadSegments()
        dashboard.selectedSegment = try XCTUnwrap(dashboard.availableSegments?.first)
        await dashboard.loadAll()
        let segment = try XCTUnwrap(dashboard.segmentDefinition)

        harness.appState.navigationPath += [
            .report(site, descriptorID: "devices.type"), .goals(site), .ecommerce(site), .visitorLog(site),
        ]
        let report = try XCTUnwrap(models.report(for: .report(site, descriptorID: "devices.type")))
        XCTAssertEqual(report.range, .preset(.last7))
        XCTAssertEqual(report.segment, segment)
        let log = try XCTUnwrap(models.visitorLog(for: .visitorLog(site)))
        XCTAssertEqual(log.range, .preset(.last7))
        XCTAssertEqual(log.segment, segment)
        let goals = try XCTUnwrap(models.goals(for: .goals(site)))
        XCTAssertEqual(goals.snapshot.range, .preset(.last7))
        XCTAssertEqual(goals.snapshot.segment, segment)
        let shop = try XCTUnwrap(models.ecommerce(for: .ecommerce(site)))
        XCTAssertEqual(shop.snapshot.range, .preset(.last7))
        XCTAssertEqual(shop.snapshot.segment, segment)
    }

    /// One instance per open screen; it goes when the screen is neither in the path nor visible, in whichever
    /// order that happens. The visitor log drops its visits then.
    func testModelsLiveAsLongAsTheirScreen() async throws {
        let harness = NavigationHarness()
        defer { harness.cleanup() }
        harness.appState.enterDemoMode()
        let site = demoSite(0)
        let models = ScreenModels(appState: harness.appState)
        for pathChangesFirst in [true, false] {
            let route = AppRoute.visitorLog(site)
            harness.appState.navigationPath = [.site(site), route]
            models.pathChanged()
            let dashboard = models.dashboard(for: site)
            let log = try XCTUnwrap(models.visitorLog(for: route))
            models.appeared(route)
            await log.load()
            XCTAssertTrue(models.visitorLog(for: route) === log)

            // The layout changes: another view shows the same screen, before or after the first one is gone.
            models.appeared(route)
            models.disappeared(route)
            models.disappeared(route)
            models.appeared(route)
            XCTAssertTrue(models.visitorLog(for: route) === log)
            XCTAssertFalse(log.entries.isEmpty)

            func leavePath() {
                harness.appState.navigationPath = [.site(site)]
                models.pathChanged()
            }
            if pathChangesFirst {
                leavePath()
                XCTAssertFalse(log.entries.isEmpty, "still visible while it slides out")
                models.disappeared(route)
            } else {
                models.disappeared(route)
                leavePath()
            }
            XCTAssertTrue(log.entries.isEmpty)
            await log.load()
            XCTAssertTrue(log.entries.isEmpty, "closed: a late refresh loads nothing")
            XCTAssertTrue(models.dashboard(for: site) === dashboard, "still in the path")

            harness.appState.navigationPath = []
            models.pathChanged()
            harness.appState.navigationPath = [.site(site)]
            XCTAssertFalse(models.dashboard(for: site) === dashboard, "opened again, it starts anew")
        }
    }

    /// Another site of the same server keeps the dashboard with its range; the other server gets its own.
    func testTheDashboardFollowsTheSelectedSite() throws {
        let harness = NavigationHarness()
        defer { harness.cleanup() }
        let server = try harness.saveServer()
        let models = ScreenModels(appState: harness.appState)
        harness.appState.handleDeepLink(DeepLinkRoute.site(profileID: demo, siteID: DemoDataProvider.sites[0].id).url)
        let dashboard = models.dashboard(for: demoSite(0))
        dashboard.range = .preset(.last30)

        harness.appState.handleDeepLink(DeepLinkRoute.site(profileID: demo, siteID: DemoDataProvider.sites[1].id).url)
        models.pathChanged()
        XCTAssertTrue(models.dashboard(for: demoSite(1)) === dashboard)
        XCTAssertEqual(dashboard.site.id, DemoDataProvider.sites[1].id)
        XCTAssertEqual(dashboard.range, .preset(.last30))

        let shop = SiteDestination(profileID: server.id, site: MatomoSite(id: 3, name: "Shop", mainURL: ""))
        harness.appState.navigationPath = [.site(shop)]
        models.pathChanged()
        XCTAssertFalse(models.dashboard(for: shop) === dashboard)
        XCTAssertEqual(models.dashboard(for: shop).range, .preset(.today))
    }

    /// The visitors of the last minutes belong to one site.
    func testAnotherSiteStartsWithoutLiveVisitors() async throws {
        let harness = NavigationHarness()
        defer { harness.cleanup() }
        harness.appState.enterDemoMode()
        let models = ScreenModels(appState: harness.appState)
        harness.appState.navigationPath = [.site(demoSite(0))]
        let dashboard = models.dashboard(for: demoSite(0))
        await dashboard.pollLiveVisitors()
        XCTAssertNotNil(dashboard.liveVisitors)
        harness.appState.navigationPath = [.site(demoSite(1))]
        models.pathChanged()
        XCTAssertNil(dashboard.liveVisitors)
    }

    /// The top lists show the dashboard's own rows.
    func testTopListsShowTheDashboardsRows() async throws {
        let harness = NavigationHarness()
        defer { harness.cleanup() }
        harness.appState.enterDemoMode()
        let dashboard = ScreenModels(appState: harness.appState).dashboard(for: demoSite(0))
        await dashboard.load()
        let snapshot = try XCTUnwrap(dashboard.snapshot)
        XCTAssertEqual(TopList.pages.rows(of: snapshot), snapshot.topPages)
        XCTAssertEqual(TopList.referrers.rows(of: snapshot), snapshot.topReferrers)
        XCTAssertEqual(TopList.countries.rows(of: snapshot), snapshot.topCountries)
        XCTAssertEqual(TopList.pages.total(of: snapshot), snapshot.effectivePageviews.value)
        XCTAssertEqual(TopList.countries.total(of: snapshot), snapshot.summary.visits)
        XCTAssertNil(dashboard.rowEvolutionMaker(for: .pages), "flattened labels have no trend")
        let row = try XCTUnwrap(snapshot.topCountries.first)
        XCTAssertEqual(dashboard.rowEvolutionMaker(for: .countries)?(row).descriptor.id, "audience.country")
    }

    /// Another layout's views don't load a finished screen again; everything else loads as before.
    func testScreenLoadSkipsOnlyAChangeOfLayout() async {
        let load = ScreenLoad()
        var count = 0
        func run(_ key: String, _ layout: UInt) async -> Int {
            count = 0
            await load.run(key, in: layout) { count += 1 }
            return count
        }
        var loads = [await run("a", 1), await run("a", 1)]
        XCTAssertEqual(loads, [1, 1], "each time it appears")
        // The third layout is the first one again, and the screen was hidden in the second.
        loads = [await run("a", 3), await run("a", 3)]
        XCTAssertEqual(loads, [0, 1], "a new layout, then appearing again")
        loads = [await run("b", 4)]
        XCTAssertEqual(loads, [1], "another range")
        load.forget()
        loads = [await run("b", 5)]
        XCTAssertEqual(loads, [1], "given up half-way")

        let cancelled = Task { await load.run("c", in: 5) { withUnsafeCurrentTask { $0?.cancel() } } }
        await cancelled.value
        loads = [await run("c", 6)]
        XCTAssertEqual(loads, [1], "cut short by the change")

        let half = ScreenLoad.inPane
        loads = [await run("c", half), await run("c", half), await run("d", half), await run("d", 7)]
        XCTAssertEqual(loads, [0, 0, 1, 0], "in one half of two only another range loads")
        load.forget()
        loads = [await run("d", half)]
        XCTAssertEqual(loads, [1], "back after a report")
    }

    /// A refresh that the view's end cuts short must not count, whichever of the two layouts comes first.
    func testACancelledRefreshLeavesTheScreenUnfinished() async {
        let load = ScreenLoad()
        var count = 0
        await load.run("a", in: 1) { count += 1 }
        await load.refresh { count += 1 }
        await load.run("a", in: 2) { count += 1 }
        XCTAssertEqual(count, 2, "loaded, refreshed, and nothing for the new layout")

        await load.refresh { await load.run("a", in: 3) { count += 1 } }
        XCTAssertEqual(count, 3, "the new layout while the refresh still runs")

        await Task { await load.refresh { withUnsafeCurrentTask { $0?.cancel() } } }.value
        await load.run("a", in: 4) { count += 1 }
        XCTAssertEqual(count, 4, "the new layout after the refresh was cut short")
    }

    func testTheSelectedSiteGoesBackToItsDashboard() {
        let harness = NavigationHarness()
        defer { harness.cleanup() }
        let site = demoSite(0)
        harness.appState.navigationPath = [.site(site), .goals(site)]
        // The sidebar knows less about the site than the site list.
        let listed = SiteDestination(profileID: demo, site: MatomoSite(id: site.site.id, name: site.site.name, mainURL: ""))
        harness.appState.showSite(listed)
        XCTAssertEqual(harness.appState.navigationPath, [.site(site)])
        harness.appState.showSite(demoSite(1))
        XCTAssertEqual(harness.appState.navigationPath, [.site(demoSite(1))])
    }

    func testOpenReportsAreThePathBelowTheSite() {
        let harness = NavigationHarness()
        defer { harness.cleanup() }
        let site = demoSite(0)
        harness.appState.openReports = [.goals(site)]
        XCTAssertEqual(harness.appState.navigationPath, [], "no site, no reports")
        harness.appState.navigationPath = [.site(site)]
        XCTAssertEqual(harness.appState.openReports, [])
        harness.appState.openReports = [.goals(site)]
        XCTAssertEqual(harness.appState.navigationPath, [.site(site), .goals(site)])
        harness.appState.openReports = []
        XCTAssertEqual(harness.appState.navigationPath, [.site(site)])
    }

    // MARK: - On screen

    /// The whole app root: every kind of route opens its screen, and closing the visitor log drops its visits.
    func testRoutesOpenTheirScreens() async throws {
        let harness = NavigationHarness()
        defer { harness.cleanup() }
        harness.appState.enterDemoMode()
        let models = ScreenModels(appState: harness.appState)
        let window = try HostedRoot(appState: harness.appState, models: models)
        defer { window.close() }
        // Eight screens take each other's place, one right after the other. A path that changes in the middle of the
        // push before it can be dropped by UIKit, and the next title then never shows: so nothing is animated here,
        // and each route waits until the stack has come to rest.
        let animated = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(false)
        defer { UIView.setAnimationsEnabled(animated) }
        let site = demoSite(0)
        harness.appState.navigationPath = [.site(site)]
        let dashboard = models.dashboard(for: site)
        try await window.wait { dashboard.snapshot != nil && dashboard.goals != nil && dashboard.visibleEcommerce != nil }
        try await window.wait { window.isNavigationSettled }

        for (route, title) in [
            (AppRoute.report(site, descriptorID: "devices.type"), "Device Types"), (.topList(site, .referrers), "Top Referrers"),
            (.goals(site), "Goals"), (.ecommerce(site), "Ecommerce"), (.bestTimes(site), "Best Times"),
            (.pageSpeed(site), "Page Speed"), (.visitorMap(site), "Map"),
            (.visitorLog(site), "Visitor Log"),
        ] {
            harness.appState.navigationPath = [.site(site), route]
            try await window.wait { window.titles.contains(title) && window.isNavigationSettled }
            XCTAssertTrue(window.titles.contains(title), "\(route): \(window.titles)")
            XCTAssertTrue(window.isNavigationSettled, "\(route): the push did not end")
        }
        let log = try XCTUnwrap(models.visitorLog(for: .visitorLog(site)))
        try await window.wait { !log.entries.isEmpty }
        XCTAssertFalse(log.entries.isEmpty)
        harness.appState.navigationPath = [.site(site)]
        try await window.wait { log.entries.isEmpty }
        XCTAssertTrue(log.entries.isEmpty)
        XCTAssertEqual(log.status, .idle)
    }

    /// ⌘R twice in a row, with nothing in between: each one loads, though the command is the same.
    func testMacCommandsTriggerRefreshNonce() async throws {
        let requests = RequestRecorder()
        let harness = NavigationHarness(transport: ConcurrentMockTransport { request in
            requests.record(request.url?.absoluteString ?? "")
            throw URLError(.notConnectedToInternet)
        })
        defer { harness.cleanup() }
        _ = try harness.saveServer()
        let models = ScreenModels(appState: harness.appState)
        let commands = AppCommandCenter()
        let root = try HostedRoot(appState: harness.appState, models: models, commands: commands)
        defer { root.close() }
        func settledCount() async throws -> Int {
            var count = -1
            while count != requests.urls.count || models.overview.isLoading {
                count = requests.urls.count
                try await Task.sleep(for: .milliseconds(200))
            }
            return count
        }
        try await root.wait { !requests.urls.isEmpty }
        var before = try await settledCount()
        for number: UInt in [1, 2] {
            commands.send(.refresh)
            XCTAssertEqual(commands.request, AppCommandCenter.Request(command: .refresh, number: number))
            try await root.wait { requests.urls.count > before }
            let after = try await settledCount()
            XCTAssertGreaterThan(after, before, "refresh \(number)")
            before = after
        }
        // Settings is the scene's business: the screen doesn't load for it.
        commands.send(.showSettings)
        let after = try await settledCount()
        XCTAssertEqual(after, before)
    }

    /// Switching to another app and back, or ⌘R, gives the app a new body.
    func testASheetSurvivesANewBodyOfTheApp() async throws {
        let harness = NavigationHarness()
        defer { harness.cleanup() }
        harness.appState.enterDemoMode()
        let models = ScreenModels(appState: harness.appState)
        let commands = AppCommandCenter()
        let sheets = ScreenSheets()
        let root = try HostedRoot(appState: harness.appState, models: models, commands: commands, sheets: sheets)
        defer { root.close() }
        try await root.wait { !root.titles.isEmpty }
        sheets.current = .siteGroups
        try await root.wait { root.host.presentedViewController != nil }
        try await Task.sleep(for: .milliseconds(700))
        let presented = try XCTUnwrap(root.host.presentedViewController)
        try XCTUnwrap(root.textFields(in: presented.view).first).insertText("Kunden")
        for _ in 1...2 {
            root.rebuildAsTheAppDoes(appState: harness.appState, models: models, commands: commands, sheets: sheets)
            try await Task.sleep(for: .milliseconds(700))
            XCTAssertTrue(root.host.presentedViewController === presented)
            XCTAssertEqual(root.textFields(in: presented.view).first?.text, "Kunden")
        }
        // The screens still reach the sheet that is open.
        sheets.current = nil
        try await root.wait { root.host.presentedViewController == nil }
        XCTAssertNil(root.host.presentedViewController)
    }

    /// A link shows its screen, whatever is in front of it; one that leads nowhere leaves a form alone. The app itself
    /// closes its sheets like this, too (`UjelangApp.closeSheets`).
    func testALinkClosesEverySheetInFrontOfItsScreen() async throws {
        let harness = NavigationHarness()
        defer { harness.cleanup() }
        let server = try harness.saveServer()
        let appState = harness.appState
        appState.enterDemoMode()
        let sheets = ScreenSheets()
        let root = try HostedRoot(appState: appState, models: ScreenModels(appState: appState), sheets: sheets)
        defer { root.close() }
        try await root.wait { !root.titles.isEmpty }
        let link = DeepLinkRoute.site(profileID: demo, siteID: DemoDataProvider.sites[1].id)
        let dead = DeepLinkRoute.site(profileID: UUID(), siteID: 1)
        let store = PendingRouteStore(containerURL: harness.folder)
        let opens: [(String, (DeepLinkRoute) throws -> Bool)] = [
            ("direct", { appState.handleDeepLink($0.url, now: Date() - 60) }),
            ("pending", { try store.save(url: $0.url); return appState.openPendingRoute() }),
        ]
        for sheet in [ScreenSheets.Sheet.siteGroups, .editServer(server), .dateRange(demoSite(0))] {
            for (name, open) in opens {
                appState.navigationPath = [.site(demoSite(0))]
                // Another site closes a date range by itself.
                try await root.wait { root.titles.contains(DemoDataProvider.sites[0].name) }
                sheets.current = sheet
                try await root.wait { root.host.presentedViewController != nil }
                XCTAssertNotNil(root.host.presentedViewController, "\(name) \(sheet.id)")

                if try open(dead) { sheets.closeAll() }
                XCTAssertEqual(sheets.current, sheet, name)
                if try open(link) { sheets.closeAll() }
                XCTAssertNil(sheets.current, name)
                try await root.wait { root.host.presentedViewController == nil }
                XCTAssertNil(root.host.presentedViewController, "\(name) \(sheet.id)")
                XCTAssertEqual(appState.navigationPath, [.site(demoSite(1))], name)
            }
        }
    }

    /// The trend of a row belongs to its list, not to `ScreenSheets.current`.
    func testALinkClosesTheTrendOfARow() async throws {
        let harness = NavigationHarness()
        defer { harness.cleanup() }
        harness.appState.enterDemoMode()
        let sheets = ScreenSheets()
        let report = SiteDashboardViewModel(appState: harness.appState, destination: demoSite(0))
            .makeBreakdownViewModel(for: try XCTUnwrap(BreakdownCatalog.descriptor(id: "devices.type")))
        let row = RankedRow(id: "Desktop", label: "Desktop", value: 3)
        let list = NavigationStack {
            BreakdownListView(
                title: "Device Types", valueHeader: "VISITS", rows: [row], showsCountryFlags: false,
                rowEvolution: report.makeRowEvolution(for: row)
            )
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: list.environment(sheets).environment(harness.appState))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        func wait(until condition: () -> Bool) async throws {
            for _ in 0..<150 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
        }
        try await wait { host.presentedViewController != nil }
        XCTAssertNotNil(host.presentedViewController)
        sheets.closeAll()
        try await wait { host.presentedViewController == nil }
        XCTAssertNil(host.presentedViewController)
    }

    /// Reports, goals and the visitor log stay open while the app is away: they load again when it is back, once.
    func testOpenReportsLoadAgainOnceWhenTheAppComesBack() async throws {
        let requests = RequestRecorder()
        let harness = NavigationHarness(transport: ConcurrentMockTransport { request in
            let sent = (request.url?.absoluteString ?? "") + String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            requests.record(sent)
            if sent.contains("Goals.getGoals") { return (Data(#"{"1":{"idgoal":"1","name":"Signup"}}"#.utf8), 200) }
            if sent.contains("Goals.get") { return (Data(#"{"nb_conversions":"7"}"#.utf8), 200) }
            return (Data("[]".utf8), 200)
        })
        defer { harness.cleanup() }
        let shop = MatomoSite(id: 3, name: "Shop", mainURL: "https://shop.example.com")
        let site = SiteDestination(profileID: try harness.saveServer(sites: [shop]).id, site: shop)
        let models = ScreenModels(appState: harness.appState)
        let root = try HostedRoot(appState: harness.appState, models: models)
        defer { root.close() }
        await models.dashboard(for: site).loadGoals()
        for (route, method) in [
            (AppRoute.report(site, descriptorID: "devices.type"), "DevicesDetection.getType"), (.goals(site), "idGoal=1"),
            (.visitorLog(site), "Live.getLastVisitsDetails"),
        ] {
            func count() -> Int { requests.urls.filter { $0.contains(method) }.count }
            harness.appState.navigationPath = [.site(site), route]
            try await root.wait { count() > 0 }
            // Nothing else is on its way.
            var before = -1
            while before != requests.urls.count {
                before = requests.urls.count
                try await Task.sleep(for: .milliseconds(200))
            }
            requests.reset()
            harness.appState.activityChanged(isActive: false, now: Date() - 1_000)
            harness.appState.activityChanged(isActive: true)
            try await root.wait { count() > 0 }
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertEqual(count(), 1, method)
        }
    }
}

// MARK: - Helpers

/// An app state on a folder of its own, without network unless `apiClient` says otherwise.
@MainActor
struct NavigationHarness {
    let appState: AppState
    let folder: URL

    init(
        transport: any HTTPTransport = ConcurrentMockTransport { _ in throw URLError(.notConnectedToInternet) },
        assistant: any StatsAssistant = StubAssistant(), tokenStore: any TokenStore = InMemoryTokenStore()
    ) {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ujelang-navigation-\(UUID().uuidString)")
        appState = AppState(
            profileRegistry: ProfileRegistry(containerURL: folder),
            snapshotCache: SnapshotCache(containerURL: folder),
            tokenStore: tokenStore,
            apiClient: MatomoAPIClient(transport: transport),
            widgetDiagnosticsLog: WidgetDiagnosticsLog(containerURL: folder),
            alertStore: AlertStore(containerURL: folder),
            sitePreferencesStore: SitePreferencesStore(containerURL: folder),
            pendingRouteStore: PendingRouteStore(containerURL: folder),
            assistant: assistant, searchIndex: RecordingSearchIndex(), defaults: nil,
            reloadWidgets: {},
            appVersionProvider: { "1.0 (1)" }
        )
    }

    func saveServer(sites: [MatomoSite] = []) throws -> ServerProfile {
        let server = ServerProfile(
            id: UUID(), name: "Server", baseURL: URL(string: "https://stats.example.com")!,
            authStyle: .postBody, allowInsecureHTTP: false, createdAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        try appState.saveProfile(server, token: "tok", discoveredSites: sites)
        return server
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: folder)
    }
}

/// `RootNavigationView` in a window of its own.
@MainActor
final class HostedRoot {
    let window: UIWindow
    let host: UIHostingController<AnyView>

    init(
        appState: AppState, models: ScreenModels, commands: AppCommandCenter = AppCommandCenter(), sheets: ScreenSheets = ScreenSheets(),
        showsWelcome: Bool = false, foldable: FoldSimulator? = nil
    ) throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        host = UIHostingController(
            rootView: Self.screen(
                RootNavigationView(appState: appState, models: models, commands: commands, sheets: sheets, showsWelcome: showsWelcome),
                appState, foldable
            )
        )
        window.rootViewController = host
        window.isHidden = false
    }

    private static func screen(_ root: RootNavigationView, _ appState: AppState, _ foldable: FoldSimulator? = nil) -> AnyView {
        let view = root.environment(appState).environment(\.scenePhase, .active)
        return foldable.map { AnyView(FoldSimulatorView(simulator: $0, content: view)) } ?? AnyView(view)
    }

    /// What a new body of `UjelangApp` does, for example when the scene becomes inactive: the view is made anew, with
    /// only what the app hands over.
    func rebuildAsTheAppDoes(appState: AppState, models: ScreenModels, commands: AppCommandCenter, sheets: ScreenSheets) {
        host.rootView = Self.screen(RootNavigationView(appState: appState, models: models, commands: commands, sheets: sheets), appState)
    }

    func close() {
        window.isHidden = true
        window.rootViewController = nil
    }

    /// Whether the sites are in a sidebar.
    var isSplit: Bool {
        func find(in controller: UIViewController) -> Bool {
            controller is UISplitViewController || controller.children.contains(where: find)
        }
        return find(in: host)
    }

    /// Pulls down everything on screen that can be refreshed.
    func pullToRefresh() {
        for control in refreshControls {
            control.beginRefreshing()
            control.sendActions(for: .valueChanged)
        }
    }

    private var refreshControls: [UIRefreshControl] {
        func all(in view: UIView) -> [UIRefreshControl] {
            ((view as? UIRefreshControl).map { [$0] } ?? []) + view.subviews.flatMap(all)
        }
        return all(in: window)
    }

    /// What a tap on a row of the sidebar's list tells its delegate, whether or not the row is selected already.
    func pickSidebarRow(section: Int, item: Int) async throws {
        func lists(in view: UIView) -> [UICollectionView] {
            ((view as? UICollectionView).map { [$0] } ?? []) + view.subviews.flatMap(lists)
        }
        let list = try XCTUnwrap(lists(in: window).first { $0.numberOfSections > section })
        let path = IndexPath(item: item, section: section)
        list.selectItem(at: path, animated: false, scrollPosition: [])
        list.delegate?.collectionView?(list, didSelectItemAt: path)
        try await Task.sleep(for: .milliseconds(100))
    }

    func textFields(in view: UIView) -> [UITextField] {
        ((view as? UITextField).map { [$0] } ?? []) + view.subviews.flatMap(textFields)
    }

    var isEditingText: Bool {
        func find(in view: UIView) -> Bool {
            view is UITextField && view.isFirstResponder || view.subviews.contains(where: find)
        }
        return find(in: window)
    }

    /// Whether no navigation stack is in the middle of a push or a pop.
    var isNavigationSettled: Bool {
        func stacks(in controller: UIViewController) -> [UINavigationController] {
            ((controller as? UINavigationController).map { [$0] } ?? []) + controller.children.flatMap(stacks)
                + (controller.presentedViewController.map(stacks) ?? [])
        }
        return stacks(in: host).allSatisfy { $0.transitionCoordinator == nil }
    }

    /// Titles of the navigation bars' top items.
    var titles: [String] {
        func bars(in view: UIView) -> [UINavigationBar] {
            ((view as? UINavigationBar).map { [$0] } ?? []) + view.subviews.flatMap(bars)
        }
        return bars(in: window).compactMap { $0.topItem?.title }
    }

    func wait(until condition: () -> Bool) async throws {
        for _ in 0..<150 where !condition() {
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
