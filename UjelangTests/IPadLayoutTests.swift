import SnapshotTesting
import SwiftUI
import UjelangCore
import XCTest
@testable import Ujelang

/// The sidebar layout. `scripts/test.sh` runs this class alone on the iPad test simulator, and leaves it out on
/// the iPhone one.
@MainActor
final class IPadLayoutTests: XCTestCase {
    private let demo = DemoDataProvider.demoProfileID
    nonisolated private static let fixedNow = ISO8601DateFormatter().date(from: "2026-12-17T12:00:00Z")!

    override func setUp() async throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad only")
        if ProcessInfo.processInfo.environment["UJELANG_RECORD_SNAPSHOTS"] == "1" {
            isRecording = true
        }
    }

    // MARK: - One truth for both layouts

    /// Split View, Slide Over and Stage Manager change the size class at any moment: the site and the report stay,
    /// with the same models, and the server isn't asked again.
    func testSizeClassChangeKeepsSelectedSite() async throws {
        let recorder = RequestRecorder()
        let harness = NavigationHarness(transport: ConcurrentMockTransport { request in
            let sent = Self.sent(request)
            recorder.record(sent)
            return (Self.answer(to: sent), 200)
        })
        defer { harness.cleanup() }
        let shop = MatomoSite(id: 3, name: "Shop", mainURL: "https://shop.example.com")
        let server = try harness.saveServer(sites: [shop])
        let models = ScreenModels(appState: harness.appState)
        let root = try HostedRoot(appState: harness.appState, models: models)
        defer { root.close() }
        func setWidth(_ width: UIUserInterfaceSizeClass) async throws {
            root.host.traitOverrides.horizontalSizeClass = width
            try await root.wait { root.isSplit == (width == .regular) }
        }
        /// Without the visitors of the last minutes, which every new view asks for once.
        func requests() -> [String] { recorder.urls.filter { !$0.contains("Live.getCounters") } }
        func settle() async throws {
            var count = -1
            while count != recorder.urls.count {
                count = recorder.urls.count
                try await Task.sleep(for: .milliseconds(500))
            }
        }

        try await setWidth(.regular)
        XCTAssertTrue(root.isSplit)
        let destination = SiteDestination(profileID: server.id, site: shop)
        let report = AppRoute.report(destination, descriptorID: "devices.type")
        for path in [[AppRoute.site(destination)], [.site(destination), report], [.site(destination), .visitorLog(destination)], []] {
            harness.appState.navigationPath = path
            try await settle()
            let overview = models.overview
            let dashboard = models.dashboard(for: destination)
            let breakdown = models.report(for: report)
            let log = models.visitorLog(for: .visitorLog(destination))
            let visits = log?.entries.count
            recorder.reset()
            for width in [UIUserInterfaceSizeClass.compact, .regular] {
                try await setWidth(width)
                try await settle()
                XCTAssertEqual(root.isSplit, width == .regular)
                XCTAssertEqual(harness.appState.navigationPath, path)
                XCTAssertTrue(models.overview === overview)
                if !path.isEmpty {
                    XCTAssertEqual(harness.appState.selectedDestination, destination)
                    XCTAssertTrue(models.dashboard(for: destination) === dashboard)
                }
                if path.contains(report) {
                    XCTAssertTrue(models.report(for: report) === breakdown)
                    XCTAssertEqual(breakdown?.rows.map(\.label), ["Desktop"])
                }
                if path.contains(.visitorLog(destination)) {
                    XCTAssertTrue(models.visitorLog(for: .visitorLog(destination)) === log)
                    XCTAssertEqual(log?.entries.count, visits)
                }
                XCTAssertEqual(requests(), [], "\(path.count) screens, now \(width == .regular ? "regular" : "compact")")
            }
        }
    }

    /// A widget, Siri, a notification and the Control Center button: each replaces what the detail shows.
    @available(iOS 18.0, *)
    func testDeepLinkSelectsSiteInSplitLayout() async throws {
        let harness = NavigationHarness()
        defer { harness.cleanup() }
        let appState = harness.appState
        appState.enterDemoMode()
        let models = ScreenModels(appState: appState)
        let root = try HostedRoot(appState: appState, models: models)
        defer { root.close() }
        root.host.traitOverrides.horizontalSizeClass = .regular
        let sites = DemoDataProvider.sites
        func link(_ index: Int) -> URL { DeepLinkRoute.site(profileID: demo, siteID: sites[index].id).url }
        func entity(_ index: Int) -> SiteWidgetEntity {
            SiteWidgetEntity(profileID: demo, profileName: "Demo", siteID: sites[index].id, siteName: sites[index].name)
        }
        let now = Date()
        let sources: [(String, Int, () async throws -> Void)] = [
            ("widget", 1, { appState.handleDeepLink(link(1), now: now.addingTimeInterval(-60)) }),
            ("Siri", 0, {
                _ = try await OpenSiteIntent(site: entity(0)).perform()
                appState.handleDeepLink(try XCTUnwrap(IntentRouter.shared.take()), now: now.addingTimeInterval(-60))
            }),
            ("notification", 2, {
                IntentRouter.shared.open(link(2))
                appState.handleDeepLink(try XCTUnwrap(IntentRouter.shared.take()), now: now.addingTimeInterval(-60))
            }),
            ("control", 1, {
                try OpenSiteControlIntent(site: entity(1)).save(containerURL: harness.folder, now: now)
                XCTAssertTrue(appState.openPendingRoute(now: now))
            }),
        ]
        for (name, index, open) in sources {
            // Something else is open, with a report on top.
            let other = SiteDestination(profileID: demo, site: sites[(index + 1) % 3])
            appState.navigationPath = [.site(other), .report(other, descriptorID: "devices.type")]
            try await root.wait { root.titles.contains("Device Types") }
            XCTAssertTrue(root.titles.contains("Device Types"), name)

            try await open()
            XCTAssertEqual(appState.navigationPath, [.site(SiteDestination(profileID: demo, site: sites[index]))], name)
            try await root.wait { root.titles.contains(sites[index].name) }
            XCTAssertTrue(root.titles.contains(sites[index].name), "\(name): \(root.titles)")
            XCTAssertFalse(root.titles.contains("Device Types"), name)
            XCTAssertTrue(root.isSplit)
        }
        appState.handleDeepLink(DeepLinkRoute.overview(profileID: demo).url)
        try await root.wait { root.titles.contains("Overview") }
        XCTAssertTrue(root.titles.contains("Overview"), "\(root.titles)")
    }

    /// A large iPhone in landscape is as wide as an iPad, but too low for a sidebar.
    func testRegularWidthWithCompactHeightKeepsThePhoneLayout() async throws {
        let harness = NavigationHarness()
        defer { harness.cleanup() }
        harness.appState.enterDemoMode()
        let commands = AppCommandCenter()
        let root = try HostedRoot(
            appState: harness.appState, models: ScreenModels(appState: harness.appState), commands: commands
        )
        defer { root.close() }
        let site = SiteDestination(profileID: demo, site: DemoDataProvider.sites[0])
        let path = [AppRoute.site(site), .report(site, descriptorID: "devices.type")]
        harness.appState.navigationPath = path
        root.host.traitOverrides.horizontalSizeClass = .regular
        for height in [UIUserInterfaceSizeClass.compact, .regular, .compact] {
            root.host.traitOverrides.verticalSizeClass = height
            try await root.wait { root.isSplit == (height == .regular) && commands.canSearchSites == root.isSplit }
            XCTAssertEqual(root.isSplit, height == .regular)
            XCTAssertEqual(commands.canSearchSites, height == .regular)
            XCTAssertEqual(harness.appState.navigationPath, path)
        }
    }

    /// Pulled down without rows, then the window changes: the report must not wait for ever.
    func testAReportLoadsAgainWhenTheLayoutChangeEndsItsRefresh() async throws {
        let recorder = RequestRecorder()
        let harness = NavigationHarness(transport: ConcurrentMockTransport { request in
            let sent = Self.sent(request)
            if sent.contains("DevicesDetection.getType") {
                recorder.record(sent)
                switch recorder.urls.count {
                case 1: return (Data("[]".utf8), 200)
                case 2: try await Task.sleep(for: .seconds(60))
                default: break
                }
            }
            return (Self.answer(to: sent), 200)
        })
        defer { harness.cleanup() }
        let shop = MatomoSite(id: 3, name: "Shop", mainURL: "https://shop.example.com")
        let server = try harness.saveServer(sites: [shop])
        let models = ScreenModels(appState: harness.appState)
        let root = try HostedRoot(appState: harness.appState, models: models)
        defer { root.close() }
        root.host.traitOverrides.horizontalSizeClass = .regular
        let destination = SiteDestination(profileID: server.id, site: shop)
        let route = AppRoute.report(destination, descriptorID: "devices.type")
        harness.appState.navigationPath = [.site(destination), route]
        try await root.wait { models.report(for: route)?.status == .loaded }
        let report = try XCTUnwrap(models.report(for: route))
        XCTAssertEqual(report.rows, [])
        try await Task.sleep(for: .milliseconds(600))

        root.pullToRefresh()
        try await root.wait { recorder.urls.count == 2 }
        XCTAssertEqual(recorder.urls.count, 2)
        root.host.traitOverrides.horizontalSizeClass = .compact
        try await root.wait { report.status == .loaded && !report.rows.isEmpty }
        XCTAssertEqual(report.status, .loaded)
        XCTAssertEqual(report.rows.map(\.label), ["Desktop"])
    }

    /// Another site picked in the sidebar closes the visitor log, and its visits are gone.
    func testPickingASiteDropsTheVisitsOfAnOpenLog() async throws {
        let harness = NavigationHarness()
        defer { harness.cleanup() }
        harness.appState.enterDemoMode()
        let models = ScreenModels(appState: harness.appState)
        let root = try HostedRoot(appState: harness.appState, models: models)
        defer { root.close() }
        root.host.traitOverrides.horizontalSizeClass = .regular
        let site = SiteDestination(profileID: demo, site: DemoDataProvider.sites[0])
        harness.appState.navigationPath = [.site(site), .visitorLog(site)]
        try await root.wait { models.visitorLog(for: .visitorLog(site))?.entries.isEmpty == false }
        let log = try XCTUnwrap(models.visitorLog(for: .visitorLog(site)))
        XCTAssertFalse(log.entries.isEmpty)

        try await root.pickSidebarRow(section: 1, item: 1)
        try await root.wait { log.entries.isEmpty }
        XCTAssertEqual(harness.appState.navigationPath.count, 1)
        XCTAssertNotEqual(harness.appState.selectedDestination?.site.id, site.site.id)
        XCTAssertEqual(log.entries, [])
    }

    /// The selected site, tapped once more, shows its dashboard.
    func testPickingTheSelectedSiteClosesItsReport() async throws {
        let harness = NavigationHarness()
        defer { harness.cleanup() }
        harness.appState.enterDemoMode()
        let models = ScreenModels(appState: harness.appState)
        let root = try HostedRoot(appState: harness.appState, models: models)
        defer { root.close() }
        root.host.traitOverrides.horizontalSizeClass = .regular
        try await root.wait { models.overview.snapshot != nil }
        let first = try XCTUnwrap(models.overview.filteredSites.first)
        let site = SiteDestination(profileID: demo, site: try XCTUnwrap(DemoDataProvider.sites.first { $0.id == first.id }))
        harness.appState.navigationPath = [.site(site), .goals(site)]
        try await Task.sleep(for: .milliseconds(700))
        try await root.pickSidebarRow(section: 1, item: 0)
        try await root.wait { harness.appState.openReports.isEmpty }
        XCTAssertEqual(harness.appState.navigationPath, [.site(site)])
    }

    /// The sheet and what was typed into it outlive the layout below; a link to another site closes a date range.
    func testSheetsStayOpenWhenTheLayoutChanges() async throws {
        let harness = NavigationHarness()
        defer { harness.cleanup() }
        harness.appState.enterDemoMode()
        let sheets = ScreenSheets()
        let root = try HostedRoot(appState: harness.appState, models: ScreenModels(appState: harness.appState), sheets: sheets)
        defer { root.close() }
        root.host.traitOverrides.horizontalSizeClass = .regular
        let site = SiteDestination(profileID: demo, site: DemoDataProvider.sites[0])
        harness.appState.navigationPath = [.site(site)]
        try await root.wait { root.isSplit && root.titles.contains(site.site.name) }
        for sheet in [ScreenSheets.Sheet.siteGroups, .dateRange(site)] {
            sheets.current = sheet
            try await root.wait { root.host.presentedViewController != nil }
            try await Task.sleep(for: .milliseconds(700))
            let presented = try XCTUnwrap(root.host.presentedViewController)
            let field = root.textFields(in: presented.view).first
            field?.insertText("Kunden")
            for width in [UIUserInterfaceSizeClass.compact, .regular] {
                root.host.traitOverrides.horizontalSizeClass = width
                try await root.wait { root.isSplit == (width == .regular) }
                XCTAssertEqual(root.isSplit, width == .regular)
                XCTAssertTrue(root.host.presentedViewController === presented)
                XCTAssertEqual(sheets.current, sheet)
                if sheet == .siteGroups {
                    XCTAssertEqual(root.textFields(in: presented.view).first?.text, "Kunden")
                }
            }
            if sheet == .siteGroups {
                sheets.current = nil
                try await root.wait { root.host.presentedViewController == nil }
            }
        }
        harness.appState.showSite(SiteDestination(profileID: demo, site: DemoDataProvider.sites[1]))
        try await root.wait { sheets.current == nil }
        XCTAssertNil(sheets.current)
    }

    /// Saving a server may change what the overview loads by, or only the token: one request either way, in both layouts.
    func testClosingTheServerFormLoadsTheOverviewOnce() async throws {
        let recorder = RequestRecorder()
        let harness = NavigationHarness(transport: ConcurrentMockTransport { request in
            let sent = Self.sent(request)
            if sent.contains("MultiSites") { recorder.record(sent) }
            return (Self.answer(to: sent), 200)
        })
        defer { harness.cleanup() }
        let shop = MatomoSite(id: 3, name: "Shop", mainURL: "https://shop.example.com")
        var server = try harness.saveServer(sites: [shop])
        let models = ScreenModels(appState: harness.appState)
        let sheets = ScreenSheets()
        let root = try HostedRoot(appState: harness.appState, models: models, sheets: sheets)
        defer { root.close() }
        for width in [UIUserInterfaceSizeClass.regular, .compact] {
            root.host.traitOverrides.horizontalSizeClass = width
            for (path, name) in [([], "Renamed"), ([], nil), ([AppRoute.site(SiteDestination(profileID: server.id, site: shop))], nil)] {
                harness.appState.navigationPath = path
                try await Task.sleep(for: .milliseconds(1200))
                recorder.reset()
                sheets.current = .editServer(server)
                try await Task.sleep(for: .milliseconds(700))
                if let name {
                    server = ServerProfile(
                        id: server.id, name: "\(name) \(width.rawValue)", baseURL: server.baseURL, authStyle: server.authStyle,
                        allowInsecureHTTP: false, createdAt: server.createdAt
                    )
                }
                try harness.appState.saveProfile(server, token: "new \(UUID())", discoveredSites: [shop])
                sheets.current = nil
                try await Task.sleep(for: .milliseconds(1500))
                XCTAssertEqual(
                    recorder.urls.count, 1, "\(width == .regular ? "split" : "stack"), \(path.count) open, \(name ?? "token only")"
                )
            }
        }
    }

    // MARK: - Shortcuts

    /// What iPadOS lists while ⌘ is held down: with the system's own commands, each shortcut is there once.
    func testShortcutsAreInTheMenusAndCollideWithNoOther() throws {
        // Private, but only in this test: without a keyboard, UIKit doesn't build the menus by itself.
        let system = UIMenuSystem.main
        let rebuild = Selector(("_automaticallyRebuildIfNeeded")), root = Selector(("_rootMenu"))
        try XCTSkipUnless(system.responds(to: rebuild) && system.responds(to: root), "this iOS builds its menus another way")
        system.setNeedsRebuild()
        system.perform(rebuild)
        let menu = try XCTUnwrap(system.perform(root)?.takeUnretainedValue() as? UIMenu)
        func all(_ element: UIMenuElement) -> [UIKeyCommand] {
            (element as? UIMenu)?.children.flatMap(all) ?? [element as? UIKeyCommand].compactMap { $0 }
        }
        let commands = all(menu)
        for (key, title) in [(",", "Settings"), ("r", "Refresh"), ("f", "Search Sites")] {
            let titles = commands.filter { $0.input == key && $0.modifierFlags == .command }.map(\.title)
            XCTAssertEqual(titles, [title], "⌘\(key)")
        }
    }

    /// ⌘R asks for what is on screen, ⌘F puts the cursor into the sidebar's search field.
    func testCommandsReachTheScreen() async throws {
        let harness = NavigationHarness()
        defer { harness.cleanup() }
        harness.appState.enterDemoMode()
        let models = ScreenModels(appState: harness.appState)
        let commands = AppCommandCenter()
        let root = try HostedRoot(appState: harness.appState, models: models, commands: commands)
        defer { root.close() }
        root.window.makeKey()
        root.host.traitOverrides.horizontalSizeClass = .regular
        try await root.wait { root.isSplit && commands.canSearchSites && models.overview.snapshot != nil }
        XCTAssertTrue(commands.canSearchSites)
        let site = SiteDestination(profileID: demo, site: DemoDataProvider.sites[0])
        harness.appState.navigationPath = [.site(site)]
        let dashboard = models.dashboard(for: site)
        try await root.wait { dashboard.visibleAIAssistants != nil }
        let before = try XCTUnwrap(dashboard.snapshot).fetchedAt
        let overviewBefore = try XCTUnwrap(models.overview.snapshot).fetchedAt

        commands.send(.refresh)
        try await root.wait { dashboard.snapshot?.fetchedAt != before && models.overview.snapshot?.fetchedAt != overviewBefore }
        XCTAssertNotEqual(dashboard.snapshot?.fetchedAt, before)
        XCTAssertNotEqual(models.overview.snapshot?.fetchedAt, overviewBefore)

        commands.send(.searchSites)
        try await root.wait { root.isEditingText }
        XCTAssertTrue(root.isEditingText)

        root.host.traitOverrides.horizontalSizeClass = .compact
        try await root.wait { !commands.canSearchSites }
        XCTAssertFalse(commands.canSearchSites, "no sidebar, no search field")
    }

    /// Sites, reports and window sizes in quick succession: the main thread always comes back soon, so no view
    /// sends the layout round in circles.
    func testTheLayoutSettlesAfterEveryChange() async throws {
        let harness = NavigationHarness()
        defer { harness.cleanup() }
        harness.appState.enterDemoMode()
        let models = ScreenModels(appState: harness.appState)
        let root = try HostedRoot(appState: harness.appState, models: models)
        defer { root.close() }
        let sizes: [(CGSize, UIUserInterfaceSizeClass)] = [
            (CGSize(width: 1376, height: 1032), .regular), (CGSize(width: 1032, height: 1376), .regular),
            (CGSize(width: 688, height: 1032), .regular), (CGSize(width: 375, height: 1032), .compact),
            (CGSize(width: 939, height: 1032), .regular), (CGSize(width: 941, height: 1032), .regular),
        ]
        var slowest = Duration.zero
        for (size, width) in sizes {
            root.window.frame = CGRect(origin: .zero, size: size)
            root.host.traitOverrides.horizontalSizeClass = width
            for site in DemoDataProvider.sites.map({ SiteDestination(profileID: demo, site: $0) }) {
                for path in [
                    [AppRoute.site(site)], [.site(site), .report(site, descriptorID: "devices.type")], [.site(site), .goals(site)],
                    [.site(site), .visitorLog(site)], [.site(site)], [],
                ] {
                    harness.appState.navigationPath = path
                    let clock = ContinuousClock(), start = clock.now
                    root.window.layoutIfNeeded()
                    try await Task.sleep(for: .milliseconds(120))
                    root.window.layoutIfNeeded()
                    slowest = max(slowest, clock.now - start)
                }
            }
            XCTAssertEqual(root.isSplit, width == .regular, "\(size)")
        }
        XCTAssertLessThan(slowest, .seconds(3))
    }

    func testWelcomeFillsTheWindow() async throws {
        let harness = NavigationHarness()
        defer { harness.cleanup() }
        let root = try HostedRoot(appState: harness.appState, models: ScreenModels(appState: harness.appState), showsWelcome: true)
        defer { root.close() }
        root.host.traitOverrides.horizontalSizeClass = .regular
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertFalse(root.isSplit)
    }

    // MARK: - Snapshots

    private static func config(_ size: CGSize, _ width: UIUserInterfaceSizeClass) -> ViewImageConfig {
        ViewImageConfig(
            safeArea: UIEdgeInsets(top: 24, left: 0, bottom: 20, right: 0), size: size,
            traits: UITraitCollection { $0.horizontalSizeClass = width; $0.verticalSizeClass = .regular }
        )
    }

    private static let landscape = config(CGSize(width: 1376, height: 1032), .regular)
    private static let portrait = config(CGSize(width: 1032, height: 1376), .regular)
    /// Half of a 13-inch iPad, which is still a regular width; taller, to show the cards further down.
    private static let half = config(CGSize(width: 688, height: 1700), .regular)
    private static let slideOver = config(CGSize(width: 375, height: 1032), .compact)

    private func traits(_ style: UIUserInterfaceStyle, _ size: UIContentSizeCategory = .large) -> UITraitCollection {
        UITraitCollection { $0.userInterfaceStyle = style; $0.preferredContentSizeCategory = size }
    }

    private func assertRoot(
        _ appState: AppState, _ models: ScreenModels, _ config: ViewImageConfig, _ traits: UITraitCollection, named name: String,
        locale: String = "en_US", testName: String = #function, line: UInt = #line
    ) {
        let view = RootNavigationView(appState: appState, models: models, commands: AppCommandCenter(), sheets: ScreenSheets())
            .environment(appState)
            .environment(\.locale, Locale(identifier: locale))
            .environment(\.timeZone, TimeZone(secondsFromGMT: 0)!)
        assertSnapshot(
            of: view,
            as: .wait(for: 0.6, on: .storedImage(
                drawHierarchyInKeyWindow: true, precision: 0.99, perceptualPrecision: 0.98, layout: .device(config: config), traits: traits
            )),
            named: name, testName: testName, line: line
        )
    }

    private func makeDemo() async -> (NavigationHarness, ScreenModels, SiteDestination) {
        let harness = NavigationHarness()
        harness.appState.enterDemoMode()
        let models = ScreenModels(appState: harness.appState, nowProvider: { Self.fixedNow })
        await models.overview.load()
        return (harness, models, SiteDestination(profileID: demo, site: DemoDataProvider.sites[0]))
    }

    func testSidebarLayoutDemo() async throws {
        let (harness, models, site) = await makeDemo()
        defer { harness.cleanup() }
        assertRoot(harness.appState, models, Self.landscape, traits(.light), named: "overview-landscape")
        assertRoot(harness.appState, models, Self.portrait, traits(.dark), named: "overview-portrait-dark")

        harness.appState.navigationPath = [.site(site)]
        await models.dashboard(for: site).loadAll()
        assertRoot(harness.appState, models, Self.landscape, traits(.light), named: "site-landscape")
        assertRoot(harness.appState, models, Self.landscape, traits(.dark), named: "site-landscape-dark")
        assertRoot(harness.appState, models, Self.portrait, traits(.light), named: "site-portrait")
        assertRoot(harness.appState, models, Self.portrait, traits(.dark), named: "site-portrait-dark")
        assertRoot(harness.appState, models, Self.slideOver, traits(.light), named: "site-slide-over")
        assertRoot(
            harness.appState, models, Self.landscape, traits(.light, .accessibilityExtraExtraLarge), named: "site-landscape-ax"
        )

        harness.appState.navigationPath = [.site(site), .report(site, descriptorID: "devices.type")]
        await models.report(for: .report(site, descriptorID: "devices.type"))?.load()
        assertRoot(harness.appState, models, Self.landscape, traits(.light), named: "report-landscape")

        harness.appState.navigationPath = []
        assertRoot(harness.appState, models, Self.slideOver, traits(.light), named: "overview-slide-over")
    }

    /// The narrowest window with a sidebar: the dashboard beside it is as wide as a phone.
    func testSidebarLayoutHalfWidth() async throws {
        let (harness, models, site) = await makeDemo()
        defer { harness.cleanup() }
        harness.appState.navigationPath = [.site(site)]
        await models.dashboard(for: site).loadAll()
        assertRoot(harness.appState, models, Self.half, traits(.light), named: "site")
    }

    /// In the German pass, see `SnapshotTests.testOverviewViewDemoModeGerman`; with favourites and a group.
    func testSidebarLayoutGerman() async throws {
        try XCTSkipUnless(Bundle.main.preferredLocalizations.first == "de", "German pass only: run with -testLanguage de -testRegion CH")
        let (harness, models, site) = await makeDemo()
        defer { harness.cleanup() }
        models.overview.toggleFavourite(site.site.id)
        try models.overview.addGroup(named: "Kunden")
        assertRoot(harness.appState, models, Self.landscape, traits(.light), named: "overview", locale: "de_CH")
        models.overview.searchText = "xyz"
        harness.appState.navigationPath = [.site(site)]
        await models.dashboard(for: site).loadAll()
        assertRoot(harness.appState, models, Self.portrait, traits(.light), named: "site-no-match", locale: "de_CH")
    }

    /// Yesterday's numbers while the server doesn't answer: the sidebar says so beside a site, too.
    func testSidebarSaysThatItsNumbersAreOld() async throws {
        // Refused at once: an unreachable server is asked again first.
        let harness = NavigationHarness(transport: ConcurrentMockTransport { _ in
            (Data(#"{"result":"error","message":"The database is being updated."}"#.utf8), 200)
        })
        defer { harness.cleanup() }
        let shop = MatomoSite(id: 3, name: "Shop", mainURL: "https://shop.example.com")
        let server = try harness.saveServer(sites: [shop])
        // Half a minute past, as the text counts minutes.
        try harness.appState.snapshotCache.saveOverview(OverviewSnapshot(
            profileID: server.id, period: .today,
            sites: [SiteOverviewItem(id: 3, label: "Shop", mainURL: shop.mainURL, visits: 100, previousVisits: 90, pageviews: 300, actions: 310)],
            fetchedAt: Date().addingTimeInterval(-2 * 3600 - 20)
        ))
        let models = ScreenModels(appState: harness.appState)
        let site = SiteDestination(profileID: server.id, site: shop)
        harness.appState.navigationPath = [.site(site)]
        for (name, style, size) in [
            ("site", UIUserInterfaceStyle.light, UIContentSizeCategory.large), ("site-dark-ax", .dark, .accessibilityExtraExtraLarge),
        ] {
            // In a window that has loaded: the snapshot helper takes its picture before the server's answer.
            let root = try HostedRoot(appState: harness.appState, models: models)
            defer { root.close() }
            root.window.frame = CGRect(x: 0, y: 0, width: 1376, height: 1032)
            root.window.overrideUserInterfaceStyle = style
            root.host.traitOverrides.horizontalSizeClass = .regular
            root.host.traitOverrides.preferredContentSizeCategory = size
            try await root.wait { models.overview.isShowingStaleData && models.dashboard(for: site).errorMessage != nil }
            // Without the sidebar's rounded edge below, which the system doesn't draw the same each time.
            let rows = CGRect(x: 24, y: 80, width: 320, height: 860)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            func takePicture() -> UIImage {
                UIGraphicsImageRenderer(bounds: rows, format: format).image { _ in
                    root.window.drawHierarchy(in: root.window.bounds, afterScreenUpdates: true)
                }
            }
            let strategy = Snapshotting<UIImage, UIImage>.image(precision: 0.99, perceptualPrecision: 0.98)
            // A window loads again when it appears, and its numbers count as old only after the server's answer. How
            // long that takes depends on the Mac, so this waits for the expected picture.
            let reference = isRecording ? nil : try? strategy.diffing.fromData(Data(contentsOf: Self.reference(
                "testSidebarSaysThatItsNumbersAreOld.\(name)"
            )))
            var picture = takePicture()
            let clock = ContinuousClock(), end = clock.now + .seconds(reference == nil ? 3 : 20)
            while clock.now < end, reference.map({ strategy.diffing.diff($0, picture) != nil }) ?? true {
                try await Task.sleep(for: .milliseconds(100))
                picture = takePicture()
            }
            XCTAssertTrue(models.overview.isShowingStaleData)
            assertSnapshot(of: picture, as: strategy, named: name)
        }
    }

    // MARK: - Helpers

    private static func reference(_ name: String) -> URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("__Snapshots__/IPadLayoutTests/\(name).png")
    }

    nonisolated static func sent(_ request: URLRequest) -> String {
        (request.url?.absoluteString ?? "") + "&" + String(decoding: request.httpBody ?? Data(), as: UTF8.self)
    }

    nonisolated static func answer(to sent: String) -> Data {
        let json = if sent.contains("getSitesWithAtLeastViewAccess") {
            #"[{"idsite":"3","name":"Shop","main_url":"https://shop.example.com","ecommerce":"0"}]"#
        } else if sent.contains("MultiSites") {
            #"[{"idsite":"3","label":"Shop","main_url":"https://shop.example.com","nb_visits":100,"previous_nb_visits":90,"nb_pageviews":300,"nb_actions":310}]"#
        } else if sent.contains("DevicesDetection.getType") {
            #"[{"label":"Desktop","nb_visits":80}]"#
        } else if sent.contains("Live.getCounters") {
            #"[{"visits":"2","actions":"4","visitors":"2"}]"#
        } else if sent.contains("VisitsSummary.get") {
            sent.contains("period=day") && !sent.contains("date=today") ? #"{"2026-12-21":{"nb_visits":5}}"# : #"{"nb_visits":5}"#
        } else {
            "[]"
        }
        return Data(json.utf8)
    }
}
