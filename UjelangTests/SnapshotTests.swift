import SnapshotTesting
import SwiftUI
import UjelangCore
import UjelangDesign
import WidgetKit
import XCTest
@testable import Ujelang

@MainActor
final class SnapshotTests: XCTestCase {
    override func setUp() {
        super.setUp()
        if ProcessInfo.processInfo.environment["UJELANG_RECORD_SNAPSHOTS"] == "1" {
            isRecording = true
        }
    }

    nonisolated private static let fixedNow = ISO8601DateFormatter().date(from: "2026-12-17T12:00:00Z")!
    private static let snapshotLocale = Locale(identifier: "en_US")
    private static let snapshotTimeZone = TimeZone(secondsFromGMT: 0)!
    static let lightTraits = UITraitCollection { mutableTraits in
        mutableTraits.userInterfaceStyle = .light
        mutableTraits.preferredContentSizeCategory = .large
    }
    private static let darkTraits = UITraitCollection { mutableTraits in
        mutableTraits.userInterfaceStyle = .dark
        mutableTraits.preferredContentSizeCategory = .large
    }
    private static let accessibilityXXLTraits = UITraitCollection { mutableTraits in
        mutableTraits.userInterfaceStyle = .light
        mutableTraits.preferredContentSizeCategory = .accessibilityExtraExtraLarge
    }

    // MARK: - App Screens

    func testWelcomeView() {
        let harness = makeDemoHarness(enterDemo: false)
        defer { harness.cleanup() }

        let view = NavigationStack {
            WelcomeView()
                .toolbar(.hidden, for: .navigationBar)
        }
        .environment(harness.appState)
        .environment(\.locale, Self.snapshotLocale)
        .environment(\.timeZone, Self.snapshotTimeZone)

        assertSnapshot(
            of: view,
            as: .storedImage(
                drawHierarchyInKeyWindow: true,
                precision: 0.99,
                perceptualPrecision: 0.98,
                layout: .device(config: .iPhone13),
                traits: Self.lightTraits
            )
        )
    }

    /// iCloud sync is on, and no server has arrived.
    func testWelcomeViewWaitingForICloud() {
        let harness = makeDemoHarness(enterDemo: false, cloudAccount: InMemoryCloudAccount(Data("one".utf8)))
        defer { harness.cleanup() }
        harness.appState.setCloudSync(true)
        let view = NavigationStack { WelcomeView().toolbar(.hidden, for: .navigationBar) }
            .environment(harness.appState)
            .environment(\.locale, Self.snapshotLocale)
        assertSnapshot(of: view, as: Self.screenStrategy(traits: Self.lightTraits, layout: .device(config: .iPhone13)))
    }

    /// Sync ended before a server was here: nothing says that servers are still there.
    func testWelcomeViewSignedOutOfICloud() {
        let account = InMemoryCloudAccount(Data("one".utf8))
        let harness = makeDemoHarness(enterDemo: false, cloudAccount: account)
        defer { harness.cleanup() }
        harness.appState.setCloudSync(true)
        account.identity = nil
        harness.appState.syncWithCloud()
        account.identity = Data("two".utf8)
        harness.appState.syncWithCloud()
        XCTAssertEqual(harness.appState.cloudNotice, .otherAccount)
        let view = NavigationStack { WelcomeView().toolbar(.hidden, for: .navigationBar) }
            .environment(harness.appState)
            .environment(\.locale, Self.snapshotLocale)
        assertSnapshot(of: view, as: Self.screenStrategy(traits: Self.lightTraits, layout: .device(config: .iPhone13)))
    }

    /// German Welcome screen (longer texts than English) on tall iPhones (6.3" and 6.9"), where the content
    /// is shorter than the screen and the tagline used to be cut off, at the narrowest width iOS lays out
    /// for (320 pt, an iPhone SE with Display Zoom), and at an accessibility text size. Runs in the German
    /// pass, see `testOverviewViewDemoModeGerman`.
    func testWelcomeViewGerman() throws {
        try XCTSkipUnless(
            Bundle.main.preferredLocalizations.first == "de",
            "German pass only: run with -testLanguage de -testRegion CH"
        )
        let harness = makeDemoHarness(enterDemo: false)
        defer { harness.cleanup() }

        let view = NavigationStack {
            WelcomeView()
                .toolbar(.hidden, for: .navigationBar)
        }
        .environment(harness.appState)
        .environment(\.locale, Locale(identifier: "de_CH"))

        let tallSafeArea = UIEdgeInsets(top: 59, left: 0, bottom: 34, right: 0)
        let sizes: [(name: String, config: ViewImageConfig)] = [
            ("6.3-inch", ViewImageConfig(safeArea: tallSafeArea, size: CGSize(width: 402, height: 874), traits: Self.lightTraits)),
            ("6.9-inch", ViewImageConfig(safeArea: tallSafeArea, size: CGSize(width: 440, height: 956), traits: Self.lightTraits)),
            ("narrow", .iPhoneSe),
        ]
        for (name, config) in sizes {
            assertSnapshot(
                of: view,
                as: Self.screenStrategy(traits: Self.lightTraits, layout: .device(config: config)),
                named: name
            )
        }
        assertSnapshot(of: view, as: Self.screenStrategy(traits: Self.accessibilityXXLTraits), named: "ax")
        harness.appState.setCloudSync(true)
        assertSnapshot(of: view, as: Self.screenStrategy(traits: Self.lightTraits, layout: .device(config: sizes[0].config)), named: "waiting")
    }

    /// German Overview. Needs the whole test process in German (SwiftUI and `String(localized:)` both
    /// resolve against the process language), so it runs in its own pass and is skipped in the English one:
    /// `xcodebuild test -testLanguage de -testRegion CH -only-testing:UjelangTests/SnapshotTests/testOverviewViewDemoModeGerman`
    /// (CI runs this as its own step).
    func testOverviewViewDemoModeGerman() async throws {
        try XCTSkipUnless(
            Bundle.main.preferredLocalizations.first == "de",
            "German pass only: run with -testLanguage de -testRegion CH"
        )
        let harness = makeDemoHarness(enterDemo: true)
        defer { harness.cleanup() }

        let viewModel = OverviewViewModel(
            appState: harness.appState,
            period: .today,
            snapshot: DemoDataProvider.overviewSnapshot(period: .today, now: Self.fixedNow),
            nowProvider: { Self.fixedNow }
        )
        await viewModel.load()

        let view = NavigationStack {
            OverviewView(viewModel: viewModel)
        }
        .environment(harness.appState)
        .environment(\.locale, Locale(identifier: "de_CH"))
        .environment(\.timeZone, Self.snapshotTimeZone)

        assertSnapshot(
            of: view,
            as: .storedImage(
                drawHierarchyInKeyWindow: true,
                precision: 0.99,
                perceptualPrecision: 0.98,
                layout: .device(config: .iPhone13),
                traits: Self.lightTraits
            )
        )
    }

    func testOverviewViewDemoMode() async {
        let harness = makeDemoHarness(enterDemo: true)
        defer { harness.cleanup() }

        let viewModel = OverviewViewModel(
            appState: harness.appState,
            period: .today,
            snapshot: DemoDataProvider.overviewSnapshot(period: .today, now: Self.fixedNow),
            nowProvider: { Self.fixedNow }
        )
        await viewModel.load()

        let view = NavigationStack {
            OverviewView(viewModel: viewModel)
        }
        .environment(harness.appState)
        .environment(\.locale, Self.snapshotLocale)
        .environment(\.timeZone, Self.snapshotTimeZone)

        assertSnapshot(
            of: view,
            as: .storedImage(
                drawHierarchyInKeyWindow: true,
                precision: 0.99,
                perceptualPrecision: 0.98,
                layout: .device(config: .iPhone13),
                traits: Self.lightTraits
            )
        )
    }

    func testSiteDashboardViewDemoMode() async {
        let harness = makeDemoHarness(enterDemo: true)
        defer { harness.cleanup() }

        let site = DemoDataProvider.sites[0]
        let viewModel = SiteDashboardViewModel(
            appState: harness.appState,
            destination: SiteDestination(profileID: DemoDataProvider.demoProfileID, site: site),
            preset: .today,
            snapshot: DemoDataProvider.dashboardSnapshot(
                siteID: site.id,
                preset: .today,
                now: Self.fixedNow
            ),
            nowProvider: { Self.fixedNow }
        )
        await viewModel.load()
        // Sets the real-time pill now, so the image does not depend on when `.task` runs.
        await viewModel.pollLiveVisitors()
        await viewModel.loadGoals()
        await viewModel.loadEcommerce()
        await viewModel.loadSegments()
        await viewModel.loadMovers()
        await viewModel.loadAIAssistants()

        let view = NavigationStack {
            SiteDashboardView(viewModel: viewModel)
        }
        .environment(harness.appState)
        .environment(\.locale, Self.snapshotLocale)
        .environment(\.timeZone, Self.snapshotTimeZone)

        assertSnapshot(
            of: view,
            as: .storedImage(
                drawHierarchyInKeyWindow: true,
                precision: 0.99,
                perceptualPrecision: 0.98,
                layout: .device(config: .iPhone13),
                traits: Self.lightTraits
            )
        )
    }

    func testSiteDashboardViewIPad() async {
        let harness = makeDemoHarness(enterDemo: true)
        defer { harness.cleanup() }

        let site = DemoDataProvider.sites[0]
        let viewModel = SiteDashboardViewModel(
            appState: harness.appState,
            destination: SiteDestination(profileID: DemoDataProvider.demoProfileID, site: site),
            preset: .today,
            snapshot: DemoDataProvider.dashboardSnapshot(
                siteID: site.id,
                preset: .today,
                now: Self.fixedNow
            ),
            nowProvider: { Self.fixedNow }
        )
        await viewModel.load()
        // Sets the real-time pill now, so the image does not depend on when `.task` runs.
        await viewModel.pollLiveVisitors()
        await viewModel.loadGoals()
        await viewModel.loadEcommerce()
        await viewModel.loadSegments()
        await viewModel.loadMovers()
        await viewModel.loadAIAssistants()

        let view = NavigationStack {
            SiteDashboardView(viewModel: viewModel)
        }
        .environment(harness.appState)
        .environment(\.locale, Self.snapshotLocale)
        .environment(\.timeZone, Self.snapshotTimeZone)

        assertSnapshot(
            of: view,
            as: .storedImage(
                drawHierarchyInKeyWindow: true,
                precision: 0.99,
                perceptualPrecision: 0.98,
                layout: .device(config: .iPadPro11(.portrait)),
                traits: Self.lightTraits
            )
        )
    }

    // MARK: - Appearance, Dynamic Type and State Variants

    /// N2.2: revenue in the hero and on the shop's card, with 30 days' amounts.
    func testOverviewDemoWithRevenue() async {
        let harness = makeDemoHarness(enterDemo: true)
        defer { harness.cleanup() }
        let viewModel = OverviewViewModel(appState: harness.appState, period: .last30, nowProvider: { Self.fixedNow })
        await viewModel.load()
        let view = NavigationStack { OverviewView(viewModel: viewModel) }
            .environment(harness.appState)
            .environment(\.locale, Self.snapshotLocale)
            .environment(\.timeZone, Self.snapshotTimeZone)
        assertSnapshot(of: view, as: Self.screenStrategy(traits: Self.lightTraits), named: "light")
        assertSnapshot(of: view, as: Self.screenStrategy(traits: Self.darkTraits), named: "dark")
        // Tall enough for the shop's card.
        let tall = SwiftUISnapshotLayout.fixed(width: 390, height: 1900)
        assertSnapshot(of: view, as: Self.screenStrategy(traits: Self.accessibilityXXLTraits, layout: tall), named: "ax")
    }

    /// Demo Mode with one favourite, a group of two sites and an empty one.
    private func makeGroupedOverview(names: [String] = ["Clients", "Own projects"]) async throws -> (viewModel: OverviewViewModel, groups: [UUID], cleanup: () -> Void) {
        let harness = makeDemoHarness(enterDemo: true)
        let viewModel = OverviewViewModel(appState: harness.appState, period: .today, nowProvider: { Self.fixedNow })
        await viewModel.load()
        let ids = DemoDataProvider.sites.map(\.id)
        viewModel.toggleFavourite(ids[2])
        let groups = try names.map { try viewModel.addGroup(named: $0) }
        viewModel.setSite(ids[0], inGroup: groups[0], isIncluded: true)
        viewModel.setSite(ids[2], inGroup: groups[0], isIncluded: true)
        return (viewModel, groups, harness.cleanup)
    }

    private func overviewScreen(_ viewModel: OverviewViewModel, locale: Locale = snapshotLocale) -> some View {
        NavigationStack { OverviewView(viewModel: viewModel) }
            .environment(viewModel.appState)
            .environment(\.locale, locale)
            .environment(\.timeZone, Self.snapshotTimeZone)
    }

    /// N2.3: star, chips and the hero for each filter.
    func testOverviewWithFavouritesAndGroups() async throws {
        let (viewModel, groups, cleanup) = try await makeGroupedOverview()
        defer { cleanup() }
        let view = overviewScreen(viewModel)
        assertSnapshot(of: view, as: Self.screenStrategy(traits: Self.lightTraits), named: "all")
        assertSnapshot(of: view, as: Self.screenStrategy(traits: Self.darkTraits), named: "all-dark")
        let tall = SwiftUISnapshotLayout.fixed(width: 390, height: 1900)
        assertSnapshot(of: view, as: Self.screenStrategy(traits: Self.accessibilityXXLTraits, layout: tall), named: "ax")
        viewModel.filter = .group(groups[0])
        assertSnapshot(of: view, as: Self.screenStrategy(traits: Self.lightTraits), named: "group")
        viewModel.filter = .group(groups[1])
        assertSnapshot(of: view, as: Self.screenStrategy(traits: Self.lightTraits), named: "empty-group")
        viewModel.toggleFavourite(DemoDataProvider.sites[2].id)
        viewModel.filter = .favourites
        assertSnapshot(of: view, as: Self.screenStrategy(traits: Self.lightTraits), named: "no-favourites")
    }

    private func groupsSheet(_ viewModel: OverviewViewModel, path: [UUID] = [], locale: Locale = snapshotLocale) -> some View {
        SiteGroupsSheet(viewModel: viewModel, path: path).environment(\.locale, locale)
    }

    func testSiteGroupsSheet() async throws {
        let (viewModel, groups, cleanup) = try await makeGroupedOverview()
        defer { cleanup() }
        for (name, traits) in [("light", Self.lightTraits), ("dark", Self.darkTraits), ("ax", Self.accessibilityXXLTraits)] {
            assertSnapshot(of: groupsSheet(viewModel), as: Self.screenStrategy(traits: traits), named: "list-\(name)")
            assertSnapshot(of: groupsSheet(viewModel, path: [groups[0]]), as: Self.screenStrategy(traits: traits), named: "group-\(name)")
        }
        groups.forEach(viewModel.deleteGroup)
        assertSnapshot(of: groupsSheet(viewModel), as: Self.screenStrategy(traits: Self.lightTraits), named: "none")
    }

    /// Runs in the German pass, see `testOverviewViewDemoModeGerman`.
    func testFavouritesAndGroupsGerman() async throws {
        try XCTSkipUnless(
            Bundle.main.preferredLocalizations.first == "de",
            "German pass only: run with -testLanguage de -testRegion CH"
        )
        let german = Locale(identifier: "de_CH")
        let (viewModel, groups, cleanup) = try await makeGroupedOverview(names: ["Kunden", "Eigene Projekte"])
        defer { cleanup() }
        viewModel.filter = .favourites
        assertSnapshot(of: overviewScreen(viewModel, locale: german), as: Self.screenStrategy(traits: Self.lightTraits), named: "favourites")
        viewModel.filter = .group(groups[1])
        assertSnapshot(of: overviewScreen(viewModel, locale: german), as: Self.screenStrategy(traits: Self.lightTraits), named: "empty-group")
        assertSnapshot(of: groupsSheet(viewModel, locale: german), as: Self.screenStrategy(traits: Self.lightTraits), named: "list")
        assertSnapshot(of: groupsSheet(viewModel, path: [groups[0]], locale: german), as: Self.screenStrategy(traits: Self.lightTraits), named: "group")
    }

    func testOverviewViewDemoModeDark() async {
        await assertDemoOverviewSnapshot(traits: Self.darkTraits)
    }

    func testOverviewViewDemoModeAccessibilityXXL() async {
        await assertDemoOverviewSnapshot(traits: Self.accessibilityXXLTraits)
    }

    func testSiteDashboardViewDemoModeDark() async {
        await assertDemoDashboardSnapshot(traits: Self.darkTraits)
    }

    func testSiteDashboardViewBounceRateMetric() async {
        await assertDemoDashboardSnapshot(traits: Self.lightTraits) { viewModel in
            viewModel.chartMetric = .bounceRate
        }
    }

    /// Custom range: kicker shows the dates, the window its length, deltas name the comparison window,
    /// and the calendar button is selected.
    func testSiteDashboardViewCustomRange() async throws {
        let range = try XCTUnwrap(DashboardRange.custom(
            from: DayStamp(year: 2026, month: 12, day: 1),
            to: DayStamp(year: 2026, month: 12, day: 14),
            today: DayStamp(year: 2026, month: 12, day: 17)
        ))
        await assertDemoDashboardSnapshot(traits: Self.lightTraits) { viewModel in
            viewModel.range = range
        }
    }

    func testSiteDashboardViewDemoModeAccessibilityXXL() async {
        await assertDemoDashboardSnapshot(traits: Self.accessibilityXXLTraits)
    }

    /// A live server whose token is missing: the cached overview stays visible under the stale banner.
    func testOverviewViewStaleBanner() async throws {
        let harness = makeDemoHarness(enterDemo: false)
        defer { harness.cleanup() }
        let profile = try saveTokenlessLiveProfile(in: harness.appState)
        let demo = DemoDataProvider.overviewSnapshot(period: .today, now: Self.fixedNow)
        try harness.appState.snapshotCache.saveOverview(
            OverviewSnapshot(
                profileID: profile.id,
                period: .today,
                sites: demo.sites,
                fetchedAt: Self.staleFetchDate()
            )
        )

        let viewModel = OverviewViewModel(
            appState: harness.appState,
            period: .today,
            nowProvider: { Self.fixedNow }
        )
        await viewModel.load()
        XCTAssertTrue(viewModel.isShowingStaleData)

        let view = NavigationStack {
            OverviewView(viewModel: viewModel)
        }
        .environment(harness.appState)
        .environment(\.locale, Self.snapshotLocale)
        .environment(\.timeZone, Self.snapshotTimeZone)

        assertSnapshot(of: view, as: Self.screenStrategy(traits: Self.lightTraits))
    }

    /// The cached dashboard's referrers request had failed: that card says so; the token is missing,
    /// so the stale banner shows above.
    func testSiteDashboardViewStaleWithIncompleteSection() async throws {
        let harness = makeDemoHarness(enterDemo: false)
        defer { harness.cleanup() }
        let profile = try saveTokenlessLiveProfile(in: harness.appState)
        let site = DemoDataProvider.sites[0]
        let demo = DemoDataProvider.dashboardSnapshot(siteID: site.id, preset: .today, now: Self.fixedNow)
        try harness.appState.snapshotCache.saveDashboard(
            SiteDashboardSnapshot(
                profileID: profile.id,
                siteID: site.id,
                preset: .today,
                summary: demo.summary,
                actionsSummary: demo.actionsSummary,
                sparkline: demo.sparkline,
                topPages: demo.topPages,
                topReferrers: [],
                topCountries: demo.topCountries,
                fetchedAt: Self.staleFetchDate(),
                incompleteSections: [.referrers],
                previousSummary: demo.previousSummary
            )
        )

        let viewModel = SiteDashboardViewModel(
            appState: harness.appState,
            destination: SiteDestination(profileID: profile.id, site: site),
            preset: .today,
            nowProvider: { Self.fixedNow }
        )
        await viewModel.load()
        // Sets the real-time pill now, so the image does not depend on when `.task` runs.
        await viewModel.pollLiveVisitors()
        await viewModel.loadGoals()
        await viewModel.loadEcommerce()
        await viewModel.loadSegments()
        await viewModel.loadMovers()
        await viewModel.loadAIAssistants()
        XCTAssertTrue(viewModel.isShowingStaleData)
        XCTAssertEqual(viewModel.snapshot?.incompleteSections, [.referrers])

        let view = NavigationStack {
            SiteDashboardView(viewModel: viewModel)
        }
        .environment(harness.appState)
        .environment(\.locale, Self.snapshotLocale)
        .environment(\.timeZone, Self.snapshotTimeZone)

        // Tall enough to include the Top Referrers card below the fold.
        assertSnapshot(
            of: view,
            as: Self.screenStrategy(traits: Self.lightTraits, layout: .fixed(width: 390, height: 1500))
        )
    }

    // MARK: - Catalog reports

    func testReportsCatalogCardDark() {
        let harness = makeDemoHarness(enterDemo: true)
        defer { harness.cleanup() }
        let dashboard = SiteDashboardViewModel(
            appState: harness.appState,
            destination: SiteDestination(profileID: DemoDataProvider.demoProfileID, site: DemoDataProvider.sites[0])
        )
        let view = NavigationStack {
            ScrollView {
                ReportsCatalogCard(
                    destination: Self.destination(of: dashboard)
                )
                    .padding(16)
            }
            .background(SwissTheme.canvas)
        }
        .environment(\.locale, Self.snapshotLocale)

        assertSnapshot(of: view, as: Self.screenStrategy(traits: Self.darkTraits))
    }

    /// N2.4: the server's custom dimensions after the built-in groups. Their names are free text.
    func testReportsCatalogCardCustomDimensions() throws {
        let harness = makeDemoHarness(enterDemo: true)
        defer { harness.cleanup() }
        let site = DemoDataProvider.sites[0]
        let dashboard = SiteDashboardViewModel(
            appState: harness.appState,
            destination: SiteDestination(profileID: DemoDataProvider.demoProfileID, site: site)
        )
        let longName = "Customer lifetime segment as agreed with marketing and the regional sales teams in spring 2026"
        let odd = ServerReportCatalog.descriptors(
            from: [("Membership", "7"), (longName, "8")].map { name, id in
                ReportMetadata(
                    module: "CustomDimensions", action: "getCustomDimension", name: name, dimension: name,
                    metrics: ["nb_visits": "Unique Actions"], parameters: ["idDimension": id]
                )
            },
            modules: ServerReportCatalog.customDimensionModules, group: .custom
        )
        let card = NavigationStack {
            ScrollView {
                ReportsCatalogCard(
                    destination: Self.destination(of: dashboard),
                    extraGroups: [(.custom, DemoDataProvider.customDimensions(siteID: site.id) + odd)]
                )
                .padding(16)
            }
            .background(SwissTheme.canvas)
        }
        .environment(\.locale, Self.snapshotLocale)
        assertSnapshot(
            of: card, as: Self.screenStrategy(traits: Self.lightTraits, layout: .fixed(width: 390, height: 1700)), named: "light"
        )
        // The end of the card: the whole of it is too tall for one image at this text size.
        assertSnapshot(
            of: card.defaultScrollAnchor(.bottom),
            as: Self.screenStrategy(traits: Self.accessibilityXXLTraits, layout: .fixed(width: 390, height: 1500)), named: "ax"
        )

        let long = try XCTUnwrap(odd.last)
        let list = NavigationStack {
            BreakdownListView(
                title: long.title,
                valueHeader: long.valueHeader.uppercased(),
                rows: DemoDataProvider.breakdownRows(
                    descriptorID: "dyn.CustomDimensions.getCustomDimension.2", siteID: site.id, range: .preset(.today), now: Self.fixedNow
                ),
                showsCountryFlags: false,
                total: 1_420,
                export: BreakdownExport(siteName: site.name, siteID: site.id, host: site.displayHost, range: .preset(.today), reportName: long.title, itemHeader: long.itemHeader),
                itemHeader: long.itemHeader.uppercased()
            )
        }
        .environment(\.locale, Self.snapshotLocale)
        assertSnapshot(of: list, as: Self.screenStrategy(traits: Self.lightTraits), named: "list")
    }

    func testCatalogReportDemoRows() throws {
        let descriptor = try XCTUnwrap(BreakdownCatalog.descriptor(id: "devices.type"))
        let site = DemoDataProvider.sites[0]
        let view = NavigationStack {
            BreakdownListView(
                title: descriptor.title,
                valueHeader: descriptor.valueHeader.uppercased(),
                rows: DemoDataProvider.breakdownRows(descriptorID: descriptor.id, siteID: site.id, range: .preset(.today), now: Self.fixedNow),
                showsCountryFlags: false,
                total: 1_420,
                export: BreakdownExport(siteName: site.name, siteID: site.id, host: site.displayHost, range: .preset(.today), reportName: descriptor.title, itemHeader: descriptor.itemHeader),
                itemHeader: descriptor.itemHeader.uppercased()
            )
        }
        .environment(\.locale, Self.snapshotLocale)

        assertSnapshot(of: view, as: Self.screenStrategy(traits: Self.lightTraits))
    }

    func testCatalogReportUnavailableAccessibilityXXL() throws {
        let descriptor = try XCTUnwrap(BreakdownCatalog.descriptor(id: "events.category"))
        let view = NavigationStack {
            BreakdownListView(
                title: descriptor.title,
                valueHeader: descriptor.valueHeader.uppercased(),
                rows: [],
                showsCountryFlags: false,
                state: .unavailable,
                itemHeader: descriptor.itemHeader.uppercased()
            )
        }
        .environment(\.locale, Self.snapshotLocale)

        assertSnapshot(of: view, as: Self.screenStrategy(traits: Self.accessibilityXXLTraits))
    }

    // MARK: - Segments

    private func segmentedDashboard(_ pick: ([SavedSegment]) -> SavedSegment?) async -> (some View, () -> Void) {
        let harness = makeDemoHarness(enterDemo: true)
        let site = DemoDataProvider.sites[0]
        let viewModel = SiteDashboardViewModel(
            appState: harness.appState,
            destination: SiteDestination(profileID: DemoDataProvider.demoProfileID, site: site),
            preset: .last7,
            nowProvider: { Self.fixedNow }
        )
        await viewModel.loadSegments()
        viewModel.selectedSegment = pick(viewModel.availableSegments ?? [])
        await viewModel.load()
        await viewModel.loadGoals()
        await viewModel.loadEcommerce()
        await viewModel.loadMovers()
        await viewModel.loadAIAssistants()
        let view = NavigationStack {
            SiteDashboardView(viewModel: viewModel)
        }
        .environment(harness.appState)
        .environment(\.locale, Self.snapshotLocale)
        .environment(\.timeZone, Self.snapshotTimeZone)
        return (view, harness.cleanup)
    }

    func testSiteDashboardViewWithSegment() async {
        let (view, cleanup) = await segmentedDashboard { $0.first }
        defer { cleanup() }
        assertSnapshot(of: view, as: Self.screenStrategy(traits: Self.lightTraits))
    }

    func testSiteDashboardViewEmptySegmentDarkAccessibility() async {
        let (view, cleanup) = await segmentedDashboard { $0.first { !$0.isPreProcessed } }
        defer { cleanup() }
        assertSnapshot(of: view, as: Self.screenStrategy(traits: Self.darkTraits), named: "dark")
        assertSnapshot(of: view, as: Self.screenStrategy(traits: Self.accessibilityXXLTraits), named: "ax")
    }

    // MARK: - Row evolution

    func testRowEvolutionSheetDemo() async throws {
        let harness = makeDemoHarness(enterDemo: true)
        defer { harness.cleanup() }
        let site = DemoDataProvider.sites[0]
        let viewModel = RowEvolutionViewModel(
            appState: harness.appState,
            profileID: DemoDataProvider.demoProfileID,
            site: site,
            descriptor: try XCTUnwrap(BreakdownCatalog.descriptor(id: "devices.browser")),
            row: RankedRow(id: "Safari", label: "Safari", value: 580),
            segment: nil,
            nowProvider: { Self.fixedNow }
        )
        await viewModel.load()
        let view = RowEvolutionSheet(viewModel: viewModel)
            .environment(harness.appState)
            .environment(\.locale, Self.snapshotLocale)
            .environment(\.timeZone, Self.snapshotTimeZone)
        assertSnapshot(of: view, as: Self.screenStrategy(traits: Self.lightTraits), named: "light")
        assertSnapshot(of: view, as: Self.screenStrategy(traits: Self.darkTraits), named: "dark")
    }

    // MARK: - Page detail

    /// The sheet of a page row, loaded; the German pass draws `testPageDetailDemoGerman`.
    private func demoPageDetail(locale: Locale) async throws -> (view: AnyView, cleanup: () -> Void) {
        let harness = makeDemoHarness(enterDemo: true)
        let dashboard = SiteDashboardViewModel(
            appState: harness.appState,
            destination: SiteDestination(profileID: DemoDataProvider.demoProfileID, site: DemoDataProvider.sites[0]),
            nowProvider: { Self.fixedNow }
        )
        dashboard.range = .preset(.last7)
        let rows = DemoDataProvider.breakdownRows(descriptorID: "pages.urls", siteID: 1, range: .preset(.last7), now: Self.fixedNow)
        let viewModel = try XCTUnwrap(dashboard.makePageDetail(for: try XCTUnwrap(rows.dropFirst().first)))
        await viewModel.load()
        let view = PageDetailSheet(viewModel: viewModel)
            .environment(harness.appState)
            .environment(\.locale, locale)
            .environment(\.timeZone, Self.snapshotTimeZone)
        return (AnyView(view), harness.cleanup)
    }

    func testPageDetailDemo() async throws {
        let (view, cleanup) = try await demoPageDetail(locale: Self.snapshotLocale)
        defer { cleanup() }
        let whole = SwiftUISnapshotLayout.fixed(width: 390, height: 1800)
        assertSnapshot(of: view, as: Self.screenStrategy(traits: Self.lightTraits, layout: whole), named: "light")
        assertSnapshot(of: view, as: Self.screenStrategy(traits: Self.darkTraits, layout: whole), named: "dark")
        assertSnapshot(
            of: view,
            as: Self.screenStrategy(traits: Self.accessibilityXXLTraits, layout: .fixed(width: 390, height: 2700)),
            named: "ax"
        )
    }

    /// Runs in the German pass, see `testOverviewViewDemoModeGerman`.
    func testPageDetailDemoGerman() async throws {
        try XCTSkipUnless(
            Bundle.main.preferredLocalizations.first == "de",
            "German pass only: run with -testLanguage de -testRegion CH"
        )
        let (view, cleanup) = try await demoPageDetail(locale: Locale(identifier: "de_CH"))
        defer { cleanup() }
        assertSnapshot(
            of: view, as: Self.screenStrategy(traits: Self.lightTraits, layout: .fixed(width: 390, height: 1800)), named: "light"
        )
        assertSnapshot(
            of: view,
            as: Self.screenStrategy(traits: Self.accessibilityXXLTraits, layout: .fixed(width: 390, height: 2700)),
            named: "ax"
        )
    }

    // MARK: - Best times

    /// "Best Times" of the demo's first site, loaded; the German pass draws `testBestTimesDemoGerman`. The demo's sites
    /// have no time zone, so the site here is given one for the footnote.
    private func demoBestTimes(locale: Locale) async -> (view: AnyView, cleanup: () -> Void) {
        let harness = makeDemoHarness(enterDemo: true)
        let demo = DemoDataProvider.sites[0]
        let viewModel = BestTimesViewModel(
            appState: harness.appState, profileID: DemoDataProvider.demoProfileID,
            site: MatomoSite(id: demo.id, name: demo.name, mainURL: demo.mainURL, timezone: "Europe/Zurich"),
            nowProvider: { Self.fixedNow }
        )
        await viewModel.load()
        let view = NavigationStack { BestTimesView(viewModel: viewModel) }
            .environment(harness.appState)
            .environment(\.locale, locale)
            .environment(\.timeZone, Self.snapshotTimeZone)
        return (AnyView(view), harness.cleanup)
    }

    /// In the United States the week starts on Sunday ("light", "dark", "ax"), in the United Kingdom on Monday.
    func testBestTimesDemo() async throws {
        let (view, cleanup) = await demoBestTimes(locale: Self.snapshotLocale)
        defer { cleanup() }
        assertSnapshot(of: view, as: Self.screenStrategy(traits: Self.lightTraits), named: "light")
        assertSnapshot(of: view, as: Self.screenStrategy(traits: Self.darkTraits), named: "dark")
        assertSnapshot(
            of: view,
            as: Self.screenStrategy(traits: Self.accessibilityXXLTraits, layout: .fixed(width: 390, height: 2100)),
            named: "ax"
        )
        let (british, cleanupBritish) = await demoBestTimes(locale: Locale(identifier: "en_GB"))
        defer { cleanupBritish() }
        assertSnapshot(of: british, as: Self.screenStrategy(traits: Self.lightTraits), named: "monday-first")
    }

    /// Runs in the German pass, see `testOverviewViewDemoModeGerman`. The week starts on Monday.
    func testBestTimesDemoGerman() async throws {
        try XCTSkipUnless(
            Bundle.main.preferredLocalizations.first == "de",
            "German pass only: run with -testLanguage de -testRegion CH"
        )
        let (view, cleanup) = await demoBestTimes(locale: Locale(identifier: "de_CH"))
        defer { cleanup() }
        assertSnapshot(of: view, as: Self.screenStrategy(traits: Self.lightTraits), named: "light")
        assertSnapshot(
            of: view,
            as: Self.screenStrategy(traits: Self.accessibilityXXLTraits, layout: .fixed(width: 390, height: 2100)),
            named: "ax"
        )
    }

    // MARK: - Visitor map

    /// The map of the demo's first site for the last 7 days, loaded, in one of its two modes; the German pass draws
    /// `testVisitorMapDemoGerman`.
    private func demoVisitorMap(mode: VisitorMapViewModel.Mode, locale: Locale) async -> (view: AnyView, cleanup: () -> Void) {
        let harness = makeDemoHarness(enterDemo: true)
        let viewModel = VisitorMapViewModel(
            appState: harness.appState, profileID: DemoDataProvider.demoProfileID, site: DemoDataProvider.sites[0],
            range: .preset(.last7), nowProvider: { Self.fixedNow }
        )
        await viewModel.load()
        viewModel.mode = mode
        let view = NavigationStack { VisitorMapView(viewModel: viewModel) }
            .environment(harness.appState)
            .environment(\.locale, locale)
            .environment(\.timeZone, Self.snapshotTimeZone)
        return (AnyView(view), harness.cleanup)
    }

    func testVisitorMapDemo() async throws {
        let whole = SwiftUISnapshotLayout.fixed(width: 390, height: 1150)
        let (period, cleanupPeriod) = await demoVisitorMap(mode: .period, locale: Self.snapshotLocale)
        defer { cleanupPeriod() }
        assertSnapshot(of: period, as: Self.screenStrategy(traits: Self.lightTraits, layout: whole), named: "period-light")
        assertSnapshot(of: period, as: Self.screenStrategy(traits: Self.darkTraits, layout: whole), named: "period-dark")
        assertSnapshot(
            of: period, as: Self.screenStrategy(traits: Self.lightTraits, layout: .device(config: .iPadPro11(.portrait))),
            named: "period-ipad"
        )
        assertSnapshot(
            of: period,
            as: Self.screenStrategy(traits: Self.accessibilityXXLTraits, layout: .fixed(width: 390, height: 2700)),
            named: "period-ax"
        )

        let (now, cleanupNow) = await demoVisitorMap(mode: .now, locale: Self.snapshotLocale)
        defer { cleanupNow() }
        assertSnapshot(of: now, as: Self.screenStrategy(traits: Self.lightTraits), named: "now-light")
        assertSnapshot(of: now, as: Self.screenStrategy(traits: Self.darkTraits), named: "now-dark")
        assertSnapshot(
            of: now, as: Self.screenStrategy(traits: Self.lightTraits, layout: .device(config: .iPadPro11(.portrait))), named: "now-ipad"
        )
        assertSnapshot(
            of: now,
            as: Self.screenStrategy(traits: Self.accessibilityXXLTraits, layout: .fixed(width: 390, height: 2000)),
            named: "now-ax"
        )
    }

    /// The map alone, as wide as on a phone, after a tap: a small country (Switzerland) is circled and keeps its shade,
    /// a large one (Brazil) is outlined along its border, on the map with dots the chosen dot has the outline, and a
    /// country of islands (Fiji) is circled at its largest.
    func testVisitorMapOutlines() {
        func canvas(_ map: WorldMapCanvas) -> some View {
            map.frame(width: 326).padding(16).frame(maxWidth: .infinity, maxHeight: .infinity).background(SwissTheme.surface)
        }
        let shades = ["ch": 5, "de": 4, "at": 3, "fr": 3, "us": 2, "br": 1]
        assertSnapshot(of: canvas(WorldMapCanvas(shades: shades, selected: "ch")), as: Self.screenStrategy(traits: Self.lightTraits, layout: .fixed(width: 358, height: 190)), named: "small")
        assertSnapshot(of: canvas(WorldMapCanvas(shades: shades, selected: "ch")), as: Self.screenStrategy(traits: Self.darkTraits, layout: .fixed(width: 358, height: 190)), named: "small-dark")
        assertSnapshot(of: canvas(WorldMapCanvas(shades: shades, selected: "br")), as: Self.screenStrategy(traits: Self.lightTraits, layout: .fixed(width: 358, height: 190)), named: "large")
        assertSnapshot(
            of: canvas(WorldMapCanvas(dots: ["ch": 5, "us": 2, "br": 1], selected: "us")), as: Self.screenStrategy(traits: Self.lightTraits, layout: .fixed(width: 358, height: 190)),
            named: "dot"
        )
        // Fiji's islands are at both ends of the map: the ring is around the largest, where its dot would be.
        assertSnapshot(
            of: canvas(WorldMapCanvas(shades: ["fj": 5, "jp": 4, "au": 2], selected: "fj")), as: Self.screenStrategy(traits: Self.lightTraits, layout: .fixed(width: 358, height: 190)),
            named: "islands"
        )
    }

    /// Runs in the German pass, see `testOverviewViewDemoModeGerman`.
    func testVisitorMapDemoGerman() async throws {
        try XCTSkipUnless(
            Bundle.main.preferredLocalizations.first == "de",
            "German pass only: run with -testLanguage de -testRegion CH"
        )
        let (period, cleanupPeriod) = await demoVisitorMap(mode: .period, locale: Locale(identifier: "de_CH"))
        defer { cleanupPeriod() }
        assertSnapshot(
            of: period, as: Self.screenStrategy(traits: Self.lightTraits, layout: .fixed(width: 390, height: 1150)), named: "period-light"
        )
        assertSnapshot(
            of: period,
            as: Self.screenStrategy(traits: Self.accessibilityXXLTraits, layout: .fixed(width: 390, height: 2700)),
            named: "period-ax"
        )
        let (now, cleanupNow) = await demoVisitorMap(mode: .now, locale: Locale(identifier: "de_CH"))
        defer { cleanupNow() }
        assertSnapshot(of: now, as: Self.screenStrategy(traits: Self.lightTraits), named: "now-light")
        assertSnapshot(
            of: now,
            as: Self.screenStrategy(traits: Self.accessibilityXXLTraits, layout: .fixed(width: 390, height: 2000)),
            named: "now-ax"
        )
    }

    // MARK: - Wall display

    /// A clock that stands still until it is set.
    private final class WallClock: @unchecked Sendable {
        private let lock = NSLock()
        private var date = SnapshotTests.fixedNow
        var now: Date {
            get { lock.withLock { date } }
            set { lock.withLock { date = newValue } }
        }
    }

    /// The wall display with a clock that stands still, after its first look at what is due.
    private func wall(
        appState: AppState, profileID: UUID, settings: WallSettings = WallSettings(), clock: WallClock, locale: Locale
    ) async -> (model: WallDisplayViewModel, view: AnyView) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = Self.snapshotTimeZone
        let model = WallDisplayViewModel(
            appState: appState, profileID: profileID, settings: settings, idleTimer: RecordingIdleTimer(), calendar: calendar,
            nowProvider: { clock.now }, sleep: { _ in throw CancellationError() }
        )
        await model.run()
        let view = WallDisplayView(model: model)
            .environment(\.locale, locale)
            .environment(\.timeZone, Self.snapshotTimeZone)
        return (model, AnyView(view))
    }

    private static let phoneLandscape = SwiftUISnapshotLayout.fixed(width: 874, height: 402)
    private static let macWindow = SwiftUISnapshotLayout.fixed(width: 1280, height: 800)

    /// The demo's sites on the wall: the first one on a phone held either way, on an iPad and in a Mac's window, and
    /// the second one 20 seconds later. Drawn with light traits: the wall is dark whatever the device is set to. The
    /// German pass draws `testWallDisplayDemoGerman`.
    func testWallDisplayDemo() async throws {
        let harness = makeDemoHarness(enterDemo: true)
        defer { harness.cleanup() }
        let clock = WallClock()
        let (model, view) = await wall(
            appState: harness.appState, profileID: DemoDataProvider.demoProfileID, clock: clock, locale: Self.snapshotLocale
        )
        XCTAssertEqual(model.page(at: clock.now)?.index, 0)
        assertSnapshot(of: view, as: Self.screenStrategy(traits: Self.lightTraits, layout: Self.phoneLandscape), named: "phone-landscape")
        assertSnapshot(of: view, as: Self.screenStrategy(traits: Self.lightTraits), named: "phone-portrait")
        assertSnapshot(
            of: view, as: Self.screenStrategy(traits: Self.lightTraits, layout: .device(config: .iPadPro12_9(.landscape))),
            named: "ipad-landscape"
        )
        assertSnapshot(
            of: view, as: Self.screenStrategy(traits: Self.lightTraits, layout: .device(config: .iPadPro12_9(.portrait))),
            named: "ipad-portrait"
        )
        assertSnapshot(of: view, as: Self.screenStrategy(traits: Self.lightTraits, layout: Self.macWindow), named: "mac")

        clock.now = Self.fixedNow.addingTimeInterval(20)
        XCTAssertEqual(model.page(at: clock.now)?.index, 1)
        assertSnapshot(of: view, as: Self.screenStrategy(traits: Self.lightTraits, layout: Self.phoneLandscape), named: "second-site")
        // A tap shows the close button.
        model.tapped()
        assertSnapshot(of: view, as: Self.screenStrategy(traits: Self.lightTraits, layout: Self.phoneLandscape), named: "close-button")
    }

    func testWallDisplayDemoGerman() async throws {
        try XCTSkipUnless(
            Bundle.main.preferredLocalizations.first == "de",
            "German pass only: run with -testLanguage de -testRegion CH"
        )
        let harness = makeDemoHarness(enterDemo: true)
        defer { harness.cleanup() }
        let clock = WallClock()
        let (_, view) = await wall(
            appState: harness.appState, profileID: DemoDataProvider.demoProfileID, clock: clock, locale: Locale(identifier: "de_CH")
        )
        assertSnapshot(of: view, as: Self.screenStrategy(traits: Self.lightTraits, layout: Self.phoneLandscape), named: "phone-landscape")
        assertSnapshot(of: view, as: Self.screenStrategy(traits: Self.lightTraits), named: "phone-portrait")
        assertSnapshot(
            of: view, as: Self.screenStrategy(traits: Self.lightTraits, layout: .device(config: .iPadPro12_9(.landscape))),
            named: "ipad-landscape"
        )
    }

    /// What a server makes of the wall: a number that is older than two minutes, a site without live visitors, hours
    /// or pages, and a refused token.
    func testWallDisplayStates() async throws {
        final class Answers: @unchecked Sendable {
            private let lock = NSLock()
            private var down = false
            var isDown: Bool {
                get { lock.withLock { down } }
                set { lock.withLock { down = newValue } }
            }
        }
        let sites = #"[{"idsite":2,"label":"Alpenblog","nb_visits":"1480","previous_nb_visits":"1210"}]"#
        let hours = "[" + (0...11).map { #"{"label":"\#($0)h","nb_visits":\#($0 * $0 + 4)}"# }.joined(separator: ",") + "]"
        let pages = #"[{"label":"/touren/saentis-im-winter","nb_hits":412},{"label":"/","nb_hits":230},{"label":"/huetten","nb_hits":96}]"#
        let pluginOff = #"{"result":"error","message":"The plugin is not enabled."}"#

        // Live visitors, then no connection for three minutes.
        let answers = Answers()
        let old = NavigationHarness(transport: ConcurrentMockTransport { request in
            if answers.isDown { throw URLError(.notConnectedToInternet) }
            let url = request.url?.absoluteString ?? ""
            let body = url.contains("MultiSites") ? sites : url.contains("Live.") ? #"[{"visits":31,"visitors":27}]"#
                : url.contains("VisitTime") ? hours : pages
            return (Data(body.utf8), 200)
        })
        defer { old.cleanup() }
        let clock = WallClock()
        let (_, oldView) = await wall(
            appState: old.appState, profileID: try old.saveServer().id, clock: clock, locale: Self.snapshotLocale
        )
        answers.isDown = true
        clock.now = Self.fixedNow.addingTimeInterval(180)
        assertSnapshot(of: oldView, as: Self.screenStrategy(traits: Self.lightTraits, layout: Self.phoneLandscape), named: "old")

        // A server with the list of sites and nothing else: today's visits are the large number.
        let bare = NavigationHarness(transport: ConcurrentMockTransport { request in
            (Data(((request.url?.absoluteString ?? "").contains("MultiSites") ? sites : pluginOff).utf8), 200)
        })
        defer { bare.cleanup() }
        let (_, bareView) = await wall(
            appState: bare.appState, profileID: try bare.saveServer().id, clock: WallClock(), locale: Self.snapshotLocale
        )
        assertSnapshot(of: bareView, as: Self.screenStrategy(traits: Self.lightTraits, layout: Self.phoneLandscape), named: "visits-only")

        // A refused token: the wall says so and has stopped.
        let refused = NavigationHarness(transport: ConcurrentMockTransport { _ in
            (Data(#"{"result":"error","message":"Unable to authenticate: the credentials are invalid or expired."}"#.utf8), 200)
        })
        defer { refused.cleanup() }
        let (model, refusedView) = await wall(
            appState: refused.appState, profileID: try refused.saveServer().id, clock: WallClock(), locale: Self.snapshotLocale
        )
        guard case .stopped = model.status else {
            return XCTFail("expected the wall to stop, got \(model.status)")
        }
        assertSnapshot(of: refusedView, as: Self.screenStrategy(traits: Self.lightTraits, layout: Self.phoneLandscape), named: "stopped")
    }

    /// "Wall Display" in Settings: the busiest sites, and sites chosen in an order.
    private func wallSetup(scope: WallSettings.Scope, locale: Locale) -> (view: AnyView, cleanup: () -> Void) {
        let harness = makeDemoHarness(enterDemo: true)
        let ids = DemoDataProvider.sites.map(\.id)
        let sheet = WallSetupSheet(
            profileID: DemoDataProvider.demoProfileID, sites: DemoDataProvider.sites,
            settings: WallSettings(scope: scope, chosenSiteIDs: Array(ids.reversed().prefix(2)))
        )
        return (AnyView(sheet.environment(harness.appState).environment(\.locale, locale)), harness.cleanup)
    }

    func testWallSetupSheet() {
        let (top, cleanupTop) = wallSetup(scope: .top, locale: Self.snapshotLocale)
        defer { cleanupTop() }
        assertSnapshot(of: top, as: Self.screenStrategy(traits: Self.lightTraits), named: "top")
        let (chosen, cleanupChosen) = wallSetup(scope: .chosen, locale: Self.snapshotLocale)
        defer { cleanupChosen() }
        assertSnapshot(of: chosen, as: Self.screenStrategy(traits: Self.lightTraits), named: "chosen")
        assertSnapshot(of: chosen, as: Self.screenStrategy(traits: Self.darkTraits), named: "chosen-dark")
        assertSnapshot(
            of: chosen.environment(\.platformTexts, PlatformTexts(isMac: true)),
            as: Self.screenStrategy(traits: Self.lightTraits), named: "chosen-mac"
        )
    }

    /// Where the wall display starts: its row in Settings, which is below what the other pictures of Settings show.
    func testSettingsViewWallEntry() {
        let harness = makeDemoHarness(enterDemo: true)
        defer { harness.cleanup() }
        let screen = NavigationStack { SettingsView() }
            .environment(harness.appState)
            .environment(\.locale, Self.snapshotLocale)
        assertSnapshot(of: screen, as: Self.screenStrategy(traits: Self.lightTraits, layout: .fixed(width: 390, height: 1150)))
    }

    func testWallSetupSheetGerman() throws {
        try XCTSkipUnless(
            Bundle.main.preferredLocalizations.first == "de",
            "German pass only: run with -testLanguage de -testRegion CH"
        )
        let (chosen, cleanup) = wallSetup(scope: .chosen, locale: Locale(identifier: "de_CH"))
        defer { cleanup() }
        assertSnapshot(of: chosen, as: Self.screenStrategy(traits: Self.lightTraits), named: "chosen")
        assertSnapshot(of: chosen, as: Self.screenStrategy(traits: Self.accessibilityXXLTraits, layout: .fixed(width: 390, height: 1500)), named: "chosen-ax")

        // Where it starts: its row in Settings, as in `testSettingsViewWallEntry`. Ends above the version number.
        let harness = makeDemoHarness(enterDemo: true)
        defer { harness.cleanup() }
        let settings = NavigationStack { SettingsView() }
            .environment(harness.appState)
            .environment(\.locale, Locale(identifier: "de_CH"))
        assertSnapshot(
            of: settings, as: Self.screenStrategy(traits: Self.lightTraits, layout: .fixed(width: 390, height: 1250)),
            named: "settings-entry"
        )
    }

    // MARK: - Page speed

    /// "Page Speed" of the demo's first site for the last 7 days, loaded; the German pass draws `testPageSpeedDemoGerman`.
    private func demoPageSpeed(locale: Locale) async -> (view: AnyView, cleanup: () -> Void) {
        let harness = makeDemoHarness(enterDemo: true)
        let viewModel = PageSpeedViewModel(
            appState: harness.appState, profileID: DemoDataProvider.demoProfileID, site: DemoDataProvider.sites[0],
            range: .preset(.last7), nowProvider: { Self.fixedNow }
        )
        await viewModel.load()
        let view = NavigationStack { PageSpeedView(viewModel: viewModel) }
            .environment(harness.appState)
            .environment(\.locale, locale)
            .environment(\.timeZone, Self.snapshotTimeZone)
        return (AnyView(view), harness.cleanup)
    }

    func testPageSpeedDemo() async throws {
        let (view, cleanup) = await demoPageSpeed(locale: Self.snapshotLocale)
        defer { cleanup() }
        let whole = SwiftUISnapshotLayout.fixed(width: 390, height: 1250)
        assertSnapshot(of: view, as: Self.screenStrategy(traits: Self.lightTraits, layout: whole), named: "light")
        assertSnapshot(of: view, as: Self.screenStrategy(traits: Self.darkTraits, layout: whole), named: "dark")
        assertSnapshot(
            of: view,
            as: Self.screenStrategy(traits: Self.accessibilityXXLTraits, layout: .fixed(width: 390, height: 2700)),
            named: "ax"
        )
    }

    /// Runs in the German pass, see `testOverviewViewDemoModeGerman`.
    func testPageSpeedDemoGerman() async throws {
        try XCTSkipUnless(
            Bundle.main.preferredLocalizations.first == "de",
            "German pass only: run with -testLanguage de -testRegion CH"
        )
        let (view, cleanup) = await demoPageSpeed(locale: Locale(identifier: "de_CH"))
        defer { cleanup() }
        assertSnapshot(
            of: view, as: Self.screenStrategy(traits: Self.lightTraits, layout: .fixed(width: 390, height: 1250)), named: "light"
        )
        assertSnapshot(
            of: view,
            as: Self.screenStrategy(traits: Self.accessibilityXXLTraits, layout: .fixed(width: 390, height: 2700)),
            named: "ax"
        )
        let (states, cleanupStates) = try await pageSpeedStates(locale: Locale(identifier: "de_CH"))
        defer { cleanupStates() }
        for (name, state) in states {
            assertSnapshot(of: state, as: Self.screenStrategy(traits: Self.lightTraits), named: name)
        }
    }

    /// "Page Speed" on a server that has no timing data for the period, on one without the report, and on one that
    /// fails. The German pass draws them in `testPageSpeedDemoGerman`.
    private func pageSpeedStates(locale: Locale) async throws -> (views: [(name: String, view: AnyView)], cleanup: () -> Void) {
        let answers: [(name: String, body: String, status: Int)] = [
            ("no-data", "[]", 200),
            ("unavailable", #"{"result":"error","message":"The plugin PagePerformance is not enabled."}"#, 200),
            ("failed", "Internal Server Error", 500),
        ]
        let site = MatomoSite(id: 3, name: "Blog", mainURL: "https://stats.example.com")
        var views: [(name: String, view: AnyView)] = []
        var cleanups: [() -> Void] = []
        for answer in answers {
            let harness = NavigationHarness(transport: ConcurrentMockTransport { _ in (Data(answer.body.utf8), answer.status) })
            cleanups.append(harness.cleanup)
            let server = try harness.saveServer(sites: [site])
            let viewModel = PageSpeedViewModel(
                appState: harness.appState, profileID: server.id, site: site, range: .preset(.last7), nowProvider: { Self.fixedNow }
            )
            // Loaded as a layout before this one did, so the screen draws the answer and doesn't ask again while it is drawn.
            await viewModel.screenLoad.run(harness.appState.foregroundRefreshNonce, in: 1) { await viewModel.load() }
            let view = NavigationStack { PageSpeedView(viewModel: viewModel) }
                .environment(harness.appState)
                .environment(\.locale, locale)
                .environment(\.timeZone, Self.snapshotTimeZone)
            views.append((answer.name, AnyView(view)))
        }
        return (views, { cleanups.forEach { $0() } })
    }

    func testPageSpeedStates() async throws {
        let (views, cleanup) = try await pageSpeedStates(locale: Self.snapshotLocale)
        defer { cleanup() }
        for (name, view) in views {
            assertSnapshot(of: view, as: Self.screenStrategy(traits: Self.lightTraits), named: name)
        }
        assertSnapshot(of: views[0].view, as: Self.screenStrategy(traits: Self.accessibilityXXLTraits), named: "no-data-ax")
    }

    // MARK: - Tracking link

    /// The tracking-link builder for the demo's first site: as it opens, or filled in with two links made before.
    /// The German pass draws `testCampaignLinkBuilderGerman`.
    private func campaignLinkBuilder(filled: Bool, locale: Locale) throws -> (view: AnyView, cleanup: () -> Void) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ujelang-snapshots-\(UUID().uuidString)")
        let store = CampaignLinkStore(containerURL: dir)
        let page = DemoDataProvider.sites[0].mainURL
        if filled {
            try store.add(CampaignLink(
                page: page + "/wandern/saentis", name: "bergsommer", source: "instagram", medium: "social", style: .google,
                createdAt: Self.fixedNow - 86_400
            ))
            try store.add(CampaignLink(page: page, name: "newsletter-dezember", medium: "email", createdAt: Self.fixedNow - 3_600))
        }
        let model = CampaignLinkBuilderModel(store: store, page: page, nowProvider: { Self.fixedNow }, writeToPasteboard: { _ in })
        if filled {
            model.name = "Frühling 2027"
            model.source = "newsletter"
            model.medium = "email"
        }
        let view = NavigationStack { CampaignLinkBuilderView(model: model) }
            .environment(\.locale, locale)
        return (AnyView(view), { try? FileManager.default.removeItem(at: dir) })
    }

    /// The builder as Demo Mode opens it from the Campaigns list, with the demo's sample links under "Recent".
    private func demoCampaignLinkBuilder(locale: Locale) throws -> (view: AnyView, cleanup: () -> Void) {
        let harness = makeDemoHarness(enterDemo: true)
        let dashboard = SiteDashboardViewModel(
            appState: harness.appState,
            destination: SiteDestination(profileID: DemoDataProvider.demoProfileID, site: DemoDataProvider.sites[0]),
            nowProvider: { Self.fixedNow }
        )
        let campaigns = try XCTUnwrap(BreakdownCatalog.descriptor(id: "referrers.campaigns"))
        let model = try XCTUnwrap(dashboard.makeBreakdownViewModel(for: campaigns).makeCampaignLinkBuilder())
        XCTAssertFalse(model.recent.isEmpty)
        let view = NavigationStack { CampaignLinkBuilderView(model: model) }
            .environment(\.locale, locale)
        return (AnyView(view), harness.cleanup)
    }

    func testCampaignLinkBuilder() throws {
        let (demo, cleanupDemo) = try demoCampaignLinkBuilder(locale: Self.snapshotLocale)
        defer { cleanupDemo() }
        assertSnapshot(
            of: demo, as: Self.screenStrategy(traits: Self.lightTraits, layout: .fixed(width: 390, height: 1500)), named: "demo"
        )
        let (empty, cleanupEmpty) = try campaignLinkBuilder(filled: false, locale: Self.snapshotLocale)
        defer { cleanupEmpty() }
        let (filled, cleanup) = try campaignLinkBuilder(filled: true, locale: Self.snapshotLocale)
        defer { cleanup() }
        let whole = SwiftUISnapshotLayout.fixed(width: 390, height: 1500)
        assertSnapshot(of: empty, as: Self.screenStrategy(traits: Self.lightTraits, layout: whole), named: "empty")
        assertSnapshot(of: filled, as: Self.screenStrategy(traits: Self.lightTraits, layout: whole), named: "filled")
        assertSnapshot(of: filled, as: Self.screenStrategy(traits: Self.darkTraits, layout: whole), named: "filled-dark")
        assertSnapshot(
            of: filled,
            as: Self.screenStrategy(traits: Self.accessibilityXXLTraits, layout: .fixed(width: 390, height: 2700)),
            named: "filled-ax"
        )
    }

    /// One of the demo's campaign reports, as its screen shows it, with the button for the tracking link.
    private func demoCampaignReport(locale: Locale) async throws -> (view: AnyView, cleanup: () -> Void) {
        let harness = makeDemoHarness(enterDemo: true)
        let site = DemoDataProvider.sites[0]
        let dashboard = SiteDashboardViewModel(
            appState: harness.appState, destination: SiteDestination(profileID: DemoDataProvider.demoProfileID, site: site),
            nowProvider: { Self.fixedNow }
        )
        await dashboard.loadServerDescriptors()
        let descriptor = try XCTUnwrap(dashboard.campaignDescriptors.first { $0.apiAction == "getSource" })
        let report = dashboard.makeBreakdownViewModel(for: descriptor)
        await report.load()
        XCTAssertEqual(report.status, .loaded)
        let view = NavigationStack { LazyBreakdownView(viewModel: report, visitsTotal: nil) }
            .environment(harness.appState)
            .environment(\.locale, locale)
        return (AnyView(view), harness.cleanup)
    }

    func testCampaignReportDemo() async throws {
        let (view, cleanup) = try await demoCampaignReport(locale: Self.snapshotLocale)
        defer { cleanup() }
        assertSnapshot(of: view, as: Self.screenStrategy(traits: Self.lightTraits), named: "light")
        assertSnapshot(of: view, as: Self.screenStrategy(traits: Self.accessibilityXXLTraits), named: "ax")
    }

    /// Runs in the German pass, see `testOverviewViewDemoModeGerman`.
    func testCampaignLinkBuilderGerman() throws {
        try XCTSkipUnless(
            Bundle.main.preferredLocalizations.first == "de",
            "German pass only: run with -testLanguage de -testRegion CH"
        )
        let whole = SwiftUISnapshotLayout.fixed(width: 390, height: 1500)
        let (empty, cleanupEmpty) = try campaignLinkBuilder(filled: false, locale: Locale(identifier: "de_CH"))
        defer { cleanupEmpty() }
        assertSnapshot(of: empty, as: Self.screenStrategy(traits: Self.lightTraits, layout: whole), named: "empty")
        let (filled, cleanup) = try campaignLinkBuilder(filled: true, locale: Locale(identifier: "de_CH"))
        defer { cleanup() }
        assertSnapshot(of: filled, as: Self.screenStrategy(traits: Self.lightTraits, layout: whole), named: "filled")
        let (demo, cleanupDemo) = try demoCampaignLinkBuilder(locale: Locale(identifier: "de_CH"))
        defer { cleanupDemo() }
        assertSnapshot(of: demo, as: Self.screenStrategy(traits: Self.lightTraits, layout: whole), named: "demo")
    }

    /// Runs in the German pass, see `testOverviewViewDemoModeGerman`.
    func testCampaignReportDemoGerman() async throws {
        try XCTSkipUnless(
            Bundle.main.preferredLocalizations.first == "de",
            "German pass only: run with -testLanguage de -testRegion CH"
        )
        let (view, cleanup) = try await demoCampaignReport(locale: Locale(identifier: "de_CH"))
        defer { cleanup() }
        assertSnapshot(of: view, as: Self.screenStrategy(traits: Self.lightTraits), named: "light")
    }

    // MARK: - Goals

    func testGoalsCardAndScreenDemo() async throws {
        let harness = makeDemoHarness(enterDemo: true)
        defer { harness.cleanup() }
        let site = DemoDataProvider.sites[0]
        let dashboard = SiteDashboardViewModel(
            appState: harness.appState,
            destination: SiteDestination(profileID: DemoDataProvider.demoProfileID, site: site),
            nowProvider: { Self.fixedNow }
        )
        await dashboard.loadGoals()
        let goals = try XCTUnwrap(dashboard.goals)
        let overall = try XCTUnwrap(goals.overall)

        let card = ScrollView {
            GoalsCard(goalCount: goals.goals.count, summary: overall, currencyCode: site.currency, destination: Self.destination(of: dashboard))
                .padding(16)
        }
        .background(SwissTheme.canvas)
        .environment(\.locale, Self.snapshotLocale)
        assertSnapshot(of: NavigationStack { card }, as: Self.screenStrategy(traits: Self.lightTraits), named: "card")

        let screenModel = try XCTUnwrap(dashboard.makeGoalsViewModel())
        await screenModel.load()
        let screen = NavigationStack { GoalsView(viewModel: screenModel) }
            .environment(harness.appState)
            .environment(\.locale, Self.snapshotLocale)
            .environment(\.timeZone, Self.snapshotTimeZone)
        assertSnapshot(of: screen, as: Self.screenStrategy(traits: Self.darkTraits), named: "screen-dark")
        assertSnapshot(of: screen, as: Self.screenStrategy(traits: Self.accessibilityXXLTraits), named: "screen-ax")
    }

    // MARK: - Ecommerce

    func testEcommerceViewDemo() async throws {
        let harness = makeDemoHarness(enterDemo: true)
        defer { harness.cleanup() }
        let site = DemoDataProvider.sites[0]
        let dashboard = SiteDashboardViewModel(
            appState: harness.appState,
            destination: SiteDestination(profileID: DemoDataProvider.demoProfileID, site: site),
            preset: .last7,
            nowProvider: { Self.fixedNow }
        )
        await dashboard.loadEcommerce()
        let summary = try XCTUnwrap(dashboard.visibleEcommerce).summary
        let card = NavigationStack {
            ScrollView {
                EcommerceCard(summary: summary, currencyCode: site.currency, destination: Self.destination(of: dashboard))
                    .padding(16)
            }
            .background(SwissTheme.canvas)
        }
        .environment(\.locale, Self.snapshotLocale)
        assertSnapshot(of: card, as: Self.screenStrategy(traits: Self.lightTraits), named: "card")
        assertSnapshot(of: card, as: Self.screenStrategy(traits: Self.accessibilityXXLTraits), named: "card-ax")

        let model = try XCTUnwrap(dashboard.makeEcommerceViewModel())
        await model.loadProducts(.name)
        let screen = NavigationStack { EcommerceView(viewModel: model) }
            .environment(harness.appState)
            .environment(\.locale, Self.snapshotLocale)
            .environment(\.timeZone, Self.snapshotTimeZone)
        assertSnapshot(of: screen, as: Self.screenStrategy(traits: Self.lightTraits), named: "screen")
        assertSnapshot(of: screen, as: Self.screenStrategy(traits: Self.darkTraits), named: "screen-dark")
        assertSnapshot(
            of: screen,
            as: Self.screenStrategy(traits: Self.accessibilityXXLTraits, layout: .fixed(width: 390, height: 1900)),
            named: "screen-ax"
        )
    }

    // MARK: - AI traffic

    func testDashboardAICardDemo() async throws {
        let harness = makeDemoHarness(enterDemo: true)
        defer { harness.cleanup() }
        let dashboard = SiteDashboardViewModel(
            appState: harness.appState,
            destination: SiteDestination(profileID: DemoDataProvider.demoProfileID, site: DemoDataProvider.sites[0]),
            nowProvider: { Self.fixedNow }
        )
        await dashboard.load()
        await dashboard.pollLiveVisitors()
        await dashboard.loadGoals()
        await dashboard.loadEcommerce()
        await dashboard.loadSegments()
        await dashboard.loadAIAssistants()
        let model = try XCTUnwrap(dashboard.visibleAIAssistants)

        let card = NavigationStack {
            ScrollView {
                AIAssistantsCard(viewModel: model, destination: Self.destination(of: dashboard))
                    .padding(16)
            }
            .background(SwissTheme.canvas)
        }
        .environment(\.locale, Self.snapshotLocale)
        assertSnapshot(of: card, as: Self.screenStrategy(traits: Self.lightTraits), named: "light")
        assertSnapshot(of: card, as: Self.screenStrategy(traits: Self.darkTraits), named: "dark")
        assertSnapshot(of: card, as: Self.screenStrategy(traits: Self.accessibilityXXLTraits), named: "ax")

        // Whole dashboard: the card sits between Goals and More Reports.
        let screen = NavigationStack { SiteDashboardView(viewModel: dashboard) }
            .environment(harness.appState)
            .environment(\.locale, Self.snapshotLocale)
            .environment(\.timeZone, Self.snapshotTimeZone)
        assertSnapshot(
            of: screen,
            as: Self.screenStrategy(traits: Self.lightTraits, layout: .fixed(width: 390, height: 2600)),
            named: "dashboard"
        )
    }

    // MARK: - What changed

    func testWhatChangedCardDemo() async throws {
        let harness = makeDemoHarness(enterDemo: true)
        defer { harness.cleanup() }
        let dashboard = SiteDashboardViewModel(
            appState: harness.appState,
            destination: SiteDestination(profileID: DemoDataProvider.demoProfileID, site: DemoDataProvider.sites[0]),
            preset: .last7,
            nowProvider: { Self.fixedNow }
        )
        await dashboard.loadAll()
        let model = try XCTUnwrap(dashboard.visibleMovers)

        let card = NavigationStack {
            ScrollView {
                WhatChangedCard(viewModel: model, destination: Self.destination(of: dashboard))
                    .padding(16)
            }
            .background(SwissTheme.canvas)
        }
        .environment(\.locale, Self.snapshotLocale)
        assertSnapshot(of: card, as: Self.screenStrategy(traits: Self.lightTraits), named: "light")
        assertSnapshot(of: card, as: Self.screenStrategy(traits: Self.darkTraits), named: "dark")
        assertSnapshot(
            of: card,
            as: Self.screenStrategy(traits: Self.accessibilityXXLTraits, layout: .fixed(width: 390, height: 1500)),
            named: "ax"
        )

        let expanded = NavigationStack {
            ScrollView {
                WhatChangedCard(
                    viewModel: model, destination: Self.destination(of: dashboard), isExpanded: true
                )
                .padding(16)
            }
            .background(SwissTheme.canvas)
        }
        .environment(\.locale, Self.snapshotLocale)
        assertSnapshot(of: expanded, as: Self.screenStrategy(traits: Self.lightTraits), named: "expanded")

        // Whole dashboard: the card sits below the metric table.
        let screen = NavigationStack { SiteDashboardView(viewModel: dashboard) }
            .environment(harness.appState)
            .environment(\.locale, Self.snapshotLocale)
            .environment(\.timeZone, Self.snapshotTimeZone)
        assertSnapshot(
            of: screen,
            as: Self.screenStrategy(traits: Self.lightTraits, layout: .fixed(width: 390, height: 1800)),
            named: "dashboard"
        )
        assertSnapshot(
            of: screen, as: Self.screenStrategy(traits: Self.lightTraits, layout: .device(config: .iPadPro11(.portrait))), named: "ipad"
        )
    }

    // MARK: - Summary card and Ask

    /// The demo dashboard of the last 7 days with its cards loaded, and the app state it belongs to.
    private func summaryDashboard(
        assistant: any StatsAssistant = StubAssistant()
    ) async -> (dashboard: SiteDashboardViewModel, appState: AppState, cleanup: () -> Void) {
        let harness = makeDemoHarness(enterDemo: true, assistant: assistant)
        let dashboard = SiteDashboardViewModel(
            appState: harness.appState,
            destination: SiteDestination(profileID: DemoDataProvider.demoProfileID, site: DemoDataProvider.sites[0]),
            preset: .last7,
            nowProvider: { Self.fixedNow }
        )
        await dashboard.loadAll()
        return (dashboard, harness.appState, harness.cleanup)
    }

    private func summaryCard(_ briefing: SiteBriefing, _ availability: AssistantAvailability, locale: Locale) -> some View {
        NavigationStack {
            ScrollView {
                SummaryCard(briefing: briefing, availability: availability) {}
                    .padding(16)
            }
            .background(SwissTheme.canvas)
        }
        .environment(\.locale, locale)
    }

    /// The Ask sheet with the model's summary, one answer, and one answer with a figure the reports don't hold.
    private func askSheet(
        summary: String, answers: [String], questions: [String], locale: Locale
    ) async throws -> (view: AnyView, cleanup: () -> Void) {
        let assistant = ScriptedAssistant(summary: summary, answers: answers)
        let (dashboard, appState, cleanup) = await summaryDashboard(assistant: assistant)
        let viewModel = try XCTUnwrap(dashboard.makeAskViewModel())
        await viewModel.loadSummary()
        for question in questions {
            await viewModel.ask(question)
        }
        XCTAssertEqual(viewModel.entries.map(\.unsupportedFigures.count), [0, 1])
        let view = AskSheet(viewModel: viewModel)
            .environment(appState)
            .environment(\.scenePhase, .active)
            .environment(\.locale, locale)
            .environment(\.timeZone, Self.snapshotTimeZone)
        return (AnyView(view), cleanup)
    }

    func testSummaryCardDemo() async throws {
        let (dashboard, _, cleanup) = await summaryDashboard()
        defer { cleanup() }
        let briefing = try XCTUnwrap(dashboard.briefing)
        let small = SwiftUISnapshotLayout.fixed(width: 390, height: 360)
        let available = summaryCard(briefing, .available, locale: Self.snapshotLocale)
        assertSnapshot(of: available, as: Self.screenStrategy(traits: Self.lightTraits, layout: small), named: "available")
        assertSnapshot(of: available, as: Self.screenStrategy(traits: Self.darkTraits, layout: small), named: "available-dark")
        assertSnapshot(
            of: available,
            as: Self.screenStrategy(traits: Self.accessibilityXXLTraits, layout: .fixed(width: 390, height: 900)),
            named: "available-ax"
        )
        assertSnapshot(
            of: summaryCard(briefing, .turnedOff, locale: Self.snapshotLocale),
            as: Self.screenStrategy(traits: Self.lightTraits, layout: small), named: "turned-off"
        )
        assertSnapshot(
            of: summaryCard(briefing, .deviceNotEligible, locale: Self.snapshotLocale),
            as: Self.screenStrategy(traits: Self.lightTraits, layout: small), named: "not-eligible"
        )
    }

    func testAskViewDemo() async throws {
        let (view, cleanup) = try await askSheet(
            summary: "Visits rose this week, mostly through search engines. The pricing page gained the most readers.",
            answers: [
                "Most visitors came from search engines, followed by people who typed the address.",
                "You had about 4,200 visits, most of them on Tuesday.",
            ],
            questions: ["Where do visitors come from?", "How many visits were there?"],
            locale: Self.snapshotLocale
        )
        defer { cleanup() }
        let whole = SwiftUISnapshotLayout.fixed(width: 390, height: 1100)
        assertSnapshot(of: view, as: Self.screenStrategy(traits: Self.lightTraits, layout: whole), named: "light")
        assertSnapshot(of: view, as: Self.screenStrategy(traits: Self.darkTraits, layout: whole), named: "dark")
        assertSnapshot(
            of: view,
            as: Self.screenStrategy(traits: Self.accessibilityXXLTraits, layout: .fixed(width: 390, height: 2700)),
            named: "ax"
        )
    }

    /// Runs in the German pass, see `testOverviewViewDemoModeGerman`.
    func testSummaryCardDemoGerman() async throws {
        try XCTSkipUnless(
            Bundle.main.preferredLocalizations.first == "de",
            "German pass only: run with -testLanguage de -testRegion CH"
        )
        let german = Locale(identifier: "de_CH")
        let (dashboard, _, cleanup) = await summaryDashboard()
        defer { cleanup() }
        let briefing = try XCTUnwrap(dashboard.briefing)
        let small = SwiftUISnapshotLayout.fixed(width: 390, height: 360)
        for (availability, name) in [
            (AssistantAvailability.available, "available"), (.turnedOff, "turned-off"), (.notReady, "not-ready"),
            (.languageNotSupported, "language"), (.deviceNotEligible, "not-eligible"),
        ] {
            assertSnapshot(
                of: summaryCard(briefing, availability, locale: german),
                as: Self.screenStrategy(traits: Self.lightTraits, layout: small), named: name
            )
        }
        assertSnapshot(
            of: summaryCard(briefing, .turnedOff, locale: german),
            as: Self.screenStrategy(traits: Self.accessibilityXXLTraits, layout: .fixed(width: 390, height: 1100)),
            named: "turned-off-ax"
        )

        let (ask, askCleanup) = try await askSheet(
            summary: "Die Besuche sind diese Woche gestiegen, vor allem über Suchmaschinen. Die Preisseite hat am meisten Leser gewonnen.",
            answers: [
                "Die meisten Besucher kamen über Suchmaschinen, danach folgen direkte Zugriffe.",
                "Du hattest etwa 4'200 Besuche, die meisten am Dienstag.",
            ],
            questions: ["Woher kommen die Besucher?", "Wie viele Besuche gab es?"],
            locale: german
        )
        defer { askCleanup() }
        assertSnapshot(
            of: ask, as: Self.screenStrategy(traits: Self.lightTraits, layout: .fixed(width: 390, height: 1100)), named: "ask"
        )
    }

    // MARK: - PDF report

    /// The pages of a report's PDF as pictures: what is shared, not the views it was made from.
    private func reportPageImages(_ content: ReportContent, locale: Locale) throws -> [UIImage] {
        let data = try XCTUnwrap(ReportRenderer.pdf(content, locale: locale, timeZone: Self.snapshotTimeZone))
        let document = try XCTUnwrap(CGPDFDocument(try XCTUnwrap(CGDataProvider(data: data as CFData))))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        format.preferredRange = .standard
        return try (1...document.numberOfPages).map { number in
            let page = try XCTUnwrap(document.page(at: number))
            let box = page.getBoxRect(.mediaBox)
            let image = UIGraphicsImageRenderer(size: box.size, format: format).image { context in
                UIColor.white.setFill()
                context.fill(box)
                // A PDF page's origin is at the bottom left.
                context.cgContext.translateBy(x: 0, y: box.height)
                context.cgContext.scaleBy(x: 1, y: -1)
                context.cgContext.drawPDFPage(page)
            }
            // Compared as stored, see `storedImage`.
            return try XCTUnwrap(UIImage(data: try XCTUnwrap(image.pngData()), scale: image.scale))
        }
    }

    private func reportOptionsSheet(_ content: ReportContent, locale: Locale) -> some View {
        ReportOptionsSheet(content: content)
            .environment(\.locale, locale)
    }

    /// The report of the demo's first site on Letter, page by page, and the sheet with its switches.
    /// The German pass draws `testReportPagesDemoGerman`.
    func testReportPagesDemo() async throws {
        let (dashboard, _, cleanup) = await summaryDashboard()
        defer { cleanup() }
        let content = try XCTUnwrap(dashboard.makeReportContent())
        let pages = ReportRenderer.pages(for: content)
        XCTAssertEqual(pages, [.overview, .lists, .goalsAndChanges])
        let images = try reportPageImages(content, locale: Self.snapshotLocale)
        XCTAssertEqual(images.map(\.size), pages.map { _ in CGSize(width: 612, height: 792) })
        for (image, name) in zip(images, ["overview", "lists", "goals-and-changes"]) {
            assertSnapshot(of: image, as: .image(precision: 0.99, perceptualPrecision: 0.98), named: name)
        }

        let sheet = reportOptionsSheet(content, locale: Self.snapshotLocale)
        let layout = SwiftUISnapshotLayout.fixed(width: 390, height: 640)
        assertSnapshot(of: sheet, as: Self.screenStrategy(traits: Self.lightTraits, layout: layout), named: "options")
        assertSnapshot(of: sheet, as: Self.screenStrategy(traits: Self.darkTraits, layout: layout), named: "options-dark")
        assertSnapshot(
            of: sheet,
            as: Self.screenStrategy(traits: Self.accessibilityXXLTraits, layout: .fixed(width: 390, height: 1500)),
            named: "options-ax"
        )
    }

    /// A report with everything it can hold, on Letter, the shorter paper: ten rows per list, long labels, goals,
    /// three risers and three fallers per report, a segment, and figures older than the report.
    func testReportPagesFull() throws {
        var content = ReportTests.fullContent()
        content.createdAt = content.snapshot.fetchedAt.addingTimeInterval(8 * 24 * 3600)
        let images = try reportPageImages(content, locale: Self.snapshotLocale)
        XCTAssertEqual(images.map(\.size), Array(repeating: CGSize(width: 612, height: 792), count: 3))
        for (image, name) in zip(images, ["overview", "lists", "goals-and-changes"]) {
            assertSnapshot(of: image, as: .image(precision: 0.99, perceptualPrecision: 0.98), named: name)
        }
    }

    /// Runs in the German pass, see `testOverviewViewDemoModeGerman`. On A4.
    func testReportPagesDemoGerman() async throws {
        try XCTSkipUnless(
            Bundle.main.preferredLocalizations.first == "de",
            "German pass only: run with -testLanguage de -testRegion CH"
        )
        let german = Locale(identifier: "de_CH")
        let (dashboard, _, cleanup) = await summaryDashboard()
        defer { cleanup() }
        let content = try XCTUnwrap(dashboard.makeReportContent())
        let images = try reportPageImages(content, locale: german)
        XCTAssertEqual(images.map(\.size), Array(repeating: CGSize(width: 595, height: 842), count: 3))
        for (image, name) in zip(images, ["overview", "lists", "goals-and-changes"]) {
            assertSnapshot(of: image, as: .image(precision: 0.99, perceptualPrecision: 0.98), named: name)
        }
        assertSnapshot(
            of: reportOptionsSheet(content, locale: german),
            as: Self.screenStrategy(traits: Self.lightTraits, layout: .fixed(width: 390, height: 640)), named: "options"
        )
        assertSnapshot(
            of: reportOptionsSheet(content, locale: german),
            as: Self.screenStrategy(traits: Self.accessibilityXXLTraits, layout: .fixed(width: 390, height: 1700)),
            named: "options-ax"
        )
    }

    /// Runs in the German pass, see `testOverviewViewDemoModeGerman`. The first page of the report with everything
    /// it can hold on A4, the narrower paper: a segment, and figures older than the report, whose two dates the
    /// footer shows whole while the header names the segment.
    func testReportPagesFullGerman() throws {
        try XCTSkipUnless(
            Bundle.main.preferredLocalizations.first == "de",
            "German pass only: run with -testLanguage de -testRegion CH"
        )
        var content = ReportTests.fullContent()
        content.createdAt = content.snapshot.fetchedAt.addingTimeInterval(8 * 24 * 3600)
        let images = try reportPageImages(content, locale: Locale(identifier: "de_CH"))
        XCTAssertEqual(images.map(\.size), Array(repeating: CGSize(width: 595, height: 842), count: 3))
        assertSnapshot(of: images[0], as: .image(precision: 0.99, perceptualPrecision: 0.98), named: "overview")
    }

    // MARK: - Monthly target

    /// The card of Demo Mode's first site as it is (on track), with a target it will miss, with one it has reached,
    /// and before the month's visits are there.
    private func targetCards(locale: Locale) async throws -> (view: AnyView, cleanup: () -> Void) {
        let harness = makeDemoHarness(enterDemo: true)
        let dashboard = SiteDashboardViewModel(
            appState: harness.appState,
            destination: SiteDestination(profileID: DemoDataProvider.demoProfileID, site: DemoDataProvider.sites[0]),
            preset: .last7,
            nowProvider: { Self.fixedNow }
        )
        await dashboard.loadAll()
        let siteID = DemoDataProvider.sites[0].id
        let target = try XCTUnwrap(dashboard.target)
        let progress = try XCTUnwrap(dashboard.targetProgress)
        XCTAssertEqual(TargetCard.status(of: progress), .onTrack(TargetProgress.rounded(try XCTUnwrap(progress.forecast))))
        let days = DemoDataProvider.targetDays(siteID: siteID, now: Self.fixedNow)
        let behind = try XCTUnwrap(TargetProgress.make(target: 60_000, days: days))
        XCTAssertEqual(behind.isOnTrack, false)
        let reached = try XCTUnwrap(TargetProgress.make(target: 12_000, days: days))
        XCTAssertTrue(reached.isReached)
        let view = NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    TargetCard(target: target, progress: progress)
                    TargetCard(target: SiteTarget(siteID: siteID, monthlyVisits: behind.target), progress: behind)
                    TargetCard(target: SiteTarget(siteID: siteID, monthlyVisits: reached.target), progress: reached)
                    TargetCard(target: target, progress: nil)
                }
                .padding(16)
            }
            .background(SwissTheme.canvas)
        }
        .environment(\.locale, locale)
        return (AnyView(view), harness.cleanup)
    }

    /// The sheet behind "Monthly target…": for a site without a target, and for one that has a target while
    /// notifications are turned off for Qumara.
    private func targetSheets(locale: Locale) -> (new: AnyView, existing: AnyView) {
        let site = DemoDataProvider.sites[0]
        let new = TargetSheet(site: site, existing: nil, authorizer: StubAuthorizer(), onSave: { _ in true }, onRemove: { true })
            .environment(\.locale, locale)
        let existing = TargetSheet(
            site: site, existing: SiteTarget(siteID: site.id, monthlyVisits: 35_000),
            authorizer: StubAuthorizer(granted: false, denied: true), onSave: { _ in true }, onRemove: { true }
        )
        .environment(\.locale, locale)
        return (AnyView(new), AnyView(existing))
    }

    func testTargetSheet() {
        let (new, existing) = targetSheets(locale: Self.snapshotLocale)
        assertSnapshot(of: new, as: Self.screenStrategy(traits: Self.lightTraits), named: "new")
        assertSnapshot(of: existing, as: Self.screenStrategy(traits: Self.lightTraits), named: "existing")
        assertSnapshot(of: existing, as: Self.screenStrategy(traits: Self.darkTraits), named: "existing-dark")
        assertSnapshot(of: existing, as: Self.screenStrategy(traits: Self.accessibilityXXLTraits), named: "existing-ax")
    }

    func testTargetCardDemo() async throws {
        let (view, cleanup) = try await targetCards(locale: Self.snapshotLocale)
        defer { cleanup() }
        let layout = SwiftUISnapshotLayout.fixed(width: 390, height: 600)
        assertSnapshot(of: view, as: Self.screenStrategy(traits: Self.lightTraits, layout: layout), named: "light")
        assertSnapshot(of: view, as: Self.screenStrategy(traits: Self.darkTraits, layout: layout), named: "dark")
        assertSnapshot(
            of: view,
            as: Self.screenStrategy(traits: Self.accessibilityXXLTraits, layout: .fixed(width: 390, height: 1700)),
            named: "ax"
        )
    }

    /// Runs in the German pass, see `testOverviewViewDemoModeGerman`.
    func testTargetCardDemoGerman() async throws {
        try XCTSkipUnless(
            Bundle.main.preferredLocalizations.first == "de",
            "German pass only: run with -testLanguage de -testRegion CH"
        )
        let (view, cleanup) = try await targetCards(locale: Locale(identifier: "de_CH"))
        defer { cleanup() }
        assertSnapshot(
            of: view, as: Self.screenStrategy(traits: Self.lightTraits, layout: .fixed(width: 390, height: 600)), named: "light"
        )
        assertSnapshot(
            of: view,
            as: Self.screenStrategy(traits: Self.accessibilityXXLTraits, layout: .fixed(width: 390, height: 1700)),
            named: "ax"
        )
        let (_, sheet) = targetSheets(locale: Locale(identifier: "de_CH"))
        assertSnapshot(of: sheet, as: Self.screenStrategy(traits: Self.lightTraits), named: "sheet")
    }

    // MARK: - Visitor log

    func testVisitorLogDemo() async throws {
        let harness = makeDemoHarness(enterDemo: true)
        defer { harness.cleanup() }
        let dashboard = SiteDashboardViewModel(
            appState: harness.appState,
            destination: SiteDestination(profileID: DemoDataProvider.demoProfileID, site: DemoDataProvider.sites[0]),
            nowProvider: { Self.fixedNow }
        )
        // A model per image: the screen clears its model when it closes.
        func screen(
            expanded: Set<String> = [], only filter: VisitLogFilter? = nil, phase: ScenePhase = .active
        ) async -> some View {
            let log = dashboard.makeVisitorLogViewModel()
            log.show(only: filter)
            await log.load()
            for visit in expanded { log.toggle(visit) }
            return NavigationStack { VisitorLogView(viewModel: log) }
                .environment(harness.appState)
                .environment(\.scenePhase, phase)
                .environment(\.locale, Self.snapshotLocale)
                .environment(\.timeZone, Self.snapshotTimeZone)
        }
        let visits = DemoDataProvider.visitLog(siteID: 1, range: .preset(.today), now: Self.fixedNow)
        let filter = try XCTUnwrap(visits[0].visitorID.flatMap(VisitLogFilter.init(visitorID:)))
        // The third visit has no user ID, several steps and a goal.
        let two: Set<String> = [visits[0].id, visits[2].id]
        let light = await screen(expanded: two)
        assertSnapshot(of: light, as: Self.screenStrategy(traits: Self.lightTraits), named: "light")
        let dark = await screen(expanded: two)
        assertSnapshot(of: dark, as: Self.screenStrategy(traits: Self.darkTraits), named: "dark")
        let large = await screen(expanded: [visits[0].id])
        assertSnapshot(of: large, as: Self.screenStrategy(traits: Self.accessibilityXXLTraits), named: "ax")
        let filtered = await screen(only: filter)
        assertSnapshot(of: filtered, as: Self.screenStrategy(traits: Self.lightTraits), named: "filtered")
        // What iOS photographs for the app switcher.
        let covered = await screen(expanded: two, phase: .inactive)
        assertSnapshot(of: covered, as: Self.screenStrategy(traits: Self.lightTraits), named: "covered")
    }

    // MARK: - German dashboard and visitor log

    /// The cards added in 1.1 and 1.2, alone and in the whole dashboard. Runs in the German pass, see
    /// `testOverviewViewDemoModeGerman`.
    func testDashboardCardsGerman() async throws {
        try XCTSkipUnless(
            Bundle.main.preferredLocalizations.first == "de",
            "German pass only: run with -testLanguage de -testRegion CH"
        )
        let harness = makeDemoHarness(enterDemo: true)
        defer { harness.cleanup() }
        let dashboard = SiteDashboardViewModel(
            appState: harness.appState,
            destination: SiteDestination(profileID: DemoDataProvider.demoProfileID, site: DemoDataProvider.sites[0]),
            preset: .last7,
            nowProvider: { Self.fixedNow }
        )
        await dashboard.loadAll()
        let movers = try XCTUnwrap(dashboard.visibleMovers)
        let ai = try XCTUnwrap(dashboard.visibleAIAssistants)
        let visits = try XCTUnwrap(dashboard.snapshot).summary.visits

        func card(_ content: some View) -> some View {
            NavigationStack {
                ScrollView { content.padding(16) }
                    .background(SwissTheme.canvas)
            }
            .environment(\.locale, Locale(identifier: "de_CH"))
        }
        let moversCard = card(
            WhatChangedCard(viewModel: movers, destination: Self.destination(of: dashboard))
        )
        let aiCard = card(
            AIAssistantsCard(viewModel: ai, destination: Self.destination(of: dashboard))
        )
        let large = SwiftUISnapshotLayout.fixed(width: 390, height: 1700)
        assertSnapshot(of: moversCard, as: Self.screenStrategy(traits: Self.lightTraits), named: "what-changed")
        assertSnapshot(of: moversCard, as: Self.screenStrategy(traits: Self.accessibilityXXLTraits, layout: large), named: "what-changed-ax")
        assertSnapshot(of: aiCard, as: Self.screenStrategy(traits: Self.lightTraits), named: "ai")
        assertSnapshot(of: aiCard, as: Self.screenStrategy(traits: Self.accessibilityXXLTraits, layout: large), named: "ai-ax")

        let reportsCard = card(ReportsCatalogCard(
            destination: Self.destination(of: dashboard),
            extraGroups: [(.custom, dashboard.serverDescriptors)]
        ))
        assertSnapshot(
            of: reportsCard,
            as: Self.screenStrategy(traits: Self.lightTraits, layout: .fixed(width: 390, height: 1500)),
            named: "more-reports"
        )

        let shop = try XCTUnwrap(dashboard.makeEcommerceViewModel())
        await shop.loadProducts(.name)
        let shopScreen = NavigationStack { EcommerceView(viewModel: shop) }
            .environment(harness.appState)
            .environment(\.locale, Locale(identifier: "de_CH"))
            .environment(\.timeZone, Self.snapshotTimeZone)
        assertSnapshot(of: shopScreen, as: Self.screenStrategy(traits: Self.lightTraits), named: "ecommerce")
        assertSnapshot(
            of: shopScreen,
            as: Self.screenStrategy(traits: Self.accessibilityXXLTraits, layout: .fixed(width: 390, height: 1900)),
            named: "ecommerce-ax"
        )

        let screen = NavigationStack { SiteDashboardView(viewModel: dashboard) }
            .environment(harness.appState)
            .environment(\.locale, Locale(identifier: "de_CH"))
            .environment(\.timeZone, Self.snapshotTimeZone)
        assertSnapshot(
            of: screen,
            as: Self.screenStrategy(traits: Self.lightTraits, layout: .fixed(width: 390, height: 2700)),
            named: "dashboard"
        )
        assertSnapshot(
            of: screen, as: Self.screenStrategy(traits: Self.lightTraits, layout: .device(config: .iPadPro11(.portrait))), named: "ipad"
        )
    }

    /// Runs in the German pass, see `testOverviewViewDemoModeGerman`.
    func testVisitorLogGerman() async throws {
        try XCTSkipUnless(
            Bundle.main.preferredLocalizations.first == "de",
            "German pass only: run with -testLanguage de -testRegion CH"
        )
        let harness = makeDemoHarness(enterDemo: true)
        defer { harness.cleanup() }
        let dashboard = SiteDashboardViewModel(
            appState: harness.appState,
            destination: SiteDestination(profileID: DemoDataProvider.demoProfileID, site: DemoDataProvider.sites[0]),
            nowProvider: { Self.fixedNow }
        )
        let visits = DemoDataProvider.visitLog(siteID: 1, range: .preset(.today), now: Self.fixedNow)
        // A model per image: the screen clears its model when it closes.
        for (name, traits) in [("light", Self.lightTraits), ("ax", Self.accessibilityXXLTraits)] {
            let log = dashboard.makeVisitorLogViewModel()
            await log.load()
            for visit in [visits[0], visits[2]] { log.toggle(visit.id) }
            let screen = NavigationStack { VisitorLogView(viewModel: log) }
                .environment(harness.appState)
                .environment(\.scenePhase, .active)
                .environment(\.locale, Locale(identifier: "de_CH"))
                .environment(\.timeZone, Self.snapshotTimeZone)
            assertSnapshot(of: screen, as: Self.screenStrategy(traits: traits), named: name)
        }
    }

    // MARK: - Settings

    /// Runs in the German pass, see `testOverviewViewDemoModeGerman`.
    func testSettingsViewGerman() throws {
        try XCTSkipUnless(
            Bundle.main.preferredLocalizations.first == "de",
            "German pass only: run with -testLanguage de -testRegion CH"
        )
        let harness = try makeAlertsAppState()
        defer { harness.cleanup() }
        let screen = NavigationStack { SettingsView() }
            .environment(harness.appState)
            .environment(\.locale, Locale(identifier: "de_CH"))
        // Ends above the version number, which changes with every build.
        assertSnapshot(
            of: screen, as: Self.screenStrategy(traits: Self.lightTraits, layout: .fixed(width: 390, height: 860)), named: "light"
        )

        // Why sync does nothing, see `testSettingsViewSaysWhySyncStopped`.
        let account = InMemoryCloudAccount(Data("one".utf8))
        let synced = makeDemoHarness(enterDemo: false, cloudAccount: account)
        defer { synced.cleanup() }
        synced.appState.setCloudSync(true)
        let stopped = NavigationStack { SettingsView() }
            .environment(synced.appState)
            .environment(\.locale, Locale(identifier: "de_CH"))
        for (name, identity) in [("other", Data("two".utf8)), ("signed-out", nil)] {
            account.identity = identity
            synced.appState.syncWithCloud()
            assertSnapshot(of: stopped, as: Self.screenStrategy(traits: Self.lightTraits), named: name)
        }
        synced.appState.setCloudSync(true)
        account.identity = Data("two".utf8)
        synced.appState.syncWithCloud()
        assertSnapshot(of: stopped, as: Self.screenStrategy(traits: Self.lightTraits), named: "new")
    }

    func testSettingsViewTwoServers() throws {
        let harness = makeDemoHarness(enterDemo: false)
        defer { harness.cleanup() }
        for (name, host) in [("Mejatto Analytics", "stats.example.com"), ("Alpenblog Server", "matomo.alpenblog.ch")] {
            let profile = ServerProfile(
                id: UUID(),
                name: name,
                baseURL: URL(string: "https://\(host)")!,
                authStyle: .postBody,
                allowInsecureHTTP: false,
                createdAt: Self.fixedNow
            )
            try harness.appState.saveProfile(profile, token: "snapshot-token", discoveredSites: [])
        }
        let screen = NavigationStack { SettingsView() }
            .environment(harness.appState)
            .environment(\.locale, Self.snapshotLocale)
        assertSnapshot(of: screen, as: Self.screenStrategy(traits: Self.lightTraits), named: "light")
        assertSnapshot(of: screen, as: Self.screenStrategy(traits: Self.darkTraits), named: "dark")
        assertSnapshot(of: screen, as: Self.screenStrategy(traits: Self.accessibilityXXLTraits), named: "ax")
        harness.appState.setCloudSync(true)
        assertSnapshot(of: screen, as: Self.screenStrategy(traits: Self.lightTraits), named: "sync")
        // Tall enough for the section below the servers.
        assertSnapshot(
            of: screen,
            as: Self.screenStrategy(traits: Self.accessibilityXXLTraits, layout: .fixed(width: 390, height: 2600)), named: "sync-ax"
        )
    }

    /// Why sync does nothing, and why the copy can't be removed: the account isn't known now, or it is another one.
    func testSettingsViewSaysWhySyncStopped() throws {
        let account = InMemoryCloudAccount(Data("one".utf8))
        let harness = makeDemoHarness(enterDemo: false, cloudAccount: account)
        defer { harness.cleanup() }
        harness.appState.setCloudSync(true)
        let screen = NavigationStack { SettingsView() }
            .environment(harness.appState)
            .environment(\.locale, Self.snapshotLocale)
        let test = #function
        func check(_ name: String, _ identity: Data?) {
            account.identity = identity
            harness.appState.syncWithCloud()
            assertSnapshot(of: screen, as: Self.screenStrategy(traits: Self.lightTraits), named: name, testName: test)
        }
        check("unknown", nil)
        check("other", Data("two".utf8))
        check("signed-out", nil)
        // Turned on without an account, and there is one now.
        account.identity = nil
        harness.appState.setCloudSync(true)
        check("new", Data("two".utf8))
        // Off, with a server that is still in iCloud.
        harness.appState.setCloudSync(false)
        harness.appState.setCloudSync(true)
        let server = ServerProfile(
            id: UUID(uuidString: "00000000-0000-0000-0000-0000000000CC")!, name: "Mejatto Analytics",
            baseURL: URL(string: "https://stats.example.com")!, authStyle: .postBody, allowInsecureHTTP: false,
            createdAt: Self.fixedNow
        )
        try harness.appState.saveProfile(server, token: "snapshot-token", discoveredSites: [])
        harness.appState.setCloudSync(false)
        check("copy", nil)
        check("copy-elsewhere", Data("three".utf8))
        XCTAssertTrue(harness.appState.hasCloudCopy)
    }

    /// A server from another device whose token hasn't arrived, and a form that was open while the server changed.
    func testAServerFromICloud() async throws {
        let harness = makeDemoHarness(enterDemo: false)
        defer { harness.cleanup() }
        let appState = harness.appState
        func server(_ name: String, _ host: String) -> ServerProfile {
            ServerProfile(
                id: UUID(uuidString: "00000000-0000-0000-0000-0000000000CC")!, name: name, baseURL: URL(string: "https://\(host)")!,
                authStyle: .postBody, allowInsecureHTTP: false, createdAt: Self.fixedNow
            )
        }
        let profile = server("Mejatto Analytics", "stats.example.com")
        try appState.saveProfile(profile, token: "snapshot-token", discoveredSites: [])
        try appState.tokenStore.deleteToken(for: profile.id)
        appState.setCloudSync(true)
        let viewModel = OverviewViewModel(appState: appState, nowProvider: { Self.fixedNow })
        await viewModel.load()
        XCTAssertTrue(viewModel.isWaitingForToken)
        let overview = NavigationStack { OverviewView(viewModel: viewModel) }
            .environment(appState)
            .environment(\.locale, Self.snapshotLocale)
        assertSnapshot(of: overview, as: Self.screenStrategy(traits: Self.lightTraits), named: "waiting")
        // With the button, which has to be scrolled to.
        assertSnapshot(
            of: overview,
            as: Self.screenStrategy(traits: Self.accessibilityXXLTraits, layout: .fixed(width: 390, height: 1200)), named: "waiting-ax"
        )

        let form = NavigationStack { ServerFormView(existingProfile: server("Old Name", "old.example.com")) }
            .environment(appState)
            .environment(\.locale, Self.snapshotLocale)
        assertSnapshot(of: form, as: Self.screenStrategy(traits: Self.lightTraits), named: "form-changed")
    }

    // MARK: - Alerts (M5.4)

    /// A live server with two sites and one rule of every kind.
    private func makeAlertsAppState() throws -> (appState: AppState, cleanup: () -> Void) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ujelang-alerts-\(UUID().uuidString)")
        let registry = ProfileRegistry(containerURL: dir)
        let cache = SnapshotCache(containerURL: dir)
        let store = AlertStore(containerURL: dir)
        let profile = ServerProfile(
            id: UUID(uuidString: "00000000-0000-0000-0000-0000000000BB")!,
            name: "Mejatto Analytics",
            baseURL: URL(string: "https://stats.example.com")!,
            authStyle: .postBody,
            allowInsecureHTTP: false,
            createdAt: Self.fixedNow
        )
        _ = try registry.upsert(profile, activate: true)
        try cache.saveSites(
            [MatomoSite(id: 1, name: "Alpenblog", mainURL: "https://alpenblog.ch"), MatomoSite(id: 2, name: "Kestrel Docs", mainURL: "https://docs.kestrel.dev")],
            for: profile.id
        )
        try store.saveRules([
            AlertRule(profileID: profile.id, siteID: 1, kind: .spike(percent: 50)),
            AlertRule(profileID: profile.id, siteID: nil, kind: .drop(percent: 40)),
            AlertRule(profileID: profile.id, siteID: nil, kind: .noTraffic),
            AlertRule(profileID: profile.id, siteID: 2, kind: .record),
            AlertRule(profileID: profile.id, siteID: 1, kind: .goalConversions(goalID: 2), goalName: "Newsletter"),
        ])
        let appState = AppState(
            profileRegistry: registry,
            snapshotCache: cache,
            tokenStore: InMemoryTokenStore(),
            alertStore: store,
            sitePreferencesStore: SitePreferencesStore(containerURL: dir),
            assistant: StubAssistant(), searchIndex: RecordingSearchIndex(), defaults: nil,
            reloadWidgets: {},
            appVersionProvider: { "1.0 (1)" }
        )
        return (appState, { try? FileManager.default.removeItem(at: dir) })
    }

    /// The end of the alerts screen, where the weekly summary is.
    private static let tallAlerts = SwiftUISnapshotLayout.fixed(width: 390, height: 1700)

    private func weeklySummaryScreen(_ appState: AppState, denied: Bool = false, locale: Locale) async -> some View {
        let model = AlertsSettingsViewModel(
            appState: appState, authorizer: StubAuthorizer(granted: !denied, denied: denied), onRulesChanged: {}
        )
        if denied { await model.refreshPermissionState() }
        return NavigationStack { AlertsSettingsView(model: model) }.environment(\.locale, locale)
    }

    func testAlertsWeeklySummary() async throws {
        let harness = try makeAlertsAppState()
        defer { harness.cleanup() }
        let off = await weeklySummaryScreen(harness.appState, locale: Self.snapshotLocale)
        assertSnapshot(of: off, as: Self.screenStrategy(traits: Self.lightTraits, layout: Self.tallAlerts), named: "off")
        try harness.appState.alertStore.updateDigest { $0.isEnabled = true }
        let on = await weeklySummaryScreen(harness.appState, locale: Self.snapshotLocale)
        assertSnapshot(of: on, as: Self.screenStrategy(traits: Self.lightTraits, layout: Self.tallAlerts), named: "on")
        assertSnapshot(of: on, as: Self.screenStrategy(traits: Self.darkTraits, layout: Self.tallAlerts), named: "on-dark")
        let denied = await weeklySummaryScreen(harness.appState, denied: true, locale: Self.snapshotLocale)
        assertSnapshot(of: denied, as: Self.screenStrategy(traits: Self.lightTraits, layout: Self.tallAlerts), named: "denied")
        try harness.appState.alertStore.saveRules([])
        // Above 8192 pixels (2730 pt) the image stays blank.
        let large = SwiftUISnapshotLayout.fixed(width: 390, height: 2600)
        let ax = await weeklySummaryScreen(harness.appState, locale: Self.snapshotLocale)
        assertSnapshot(of: ax, as: Self.screenStrategy(traits: Self.accessibilityXXLTraits, layout: large), named: "ax")
    }

    /// Runs in the German pass, see `testOverviewViewDemoModeGerman`.
    func testAlertsWeeklySummaryGerman() async throws {
        try XCTSkipUnless(
            Bundle.main.preferredLocalizations.first == "de",
            "German pass only: run with -testLanguage de -testRegion CH"
        )
        let harness = try makeAlertsAppState()
        defer { harness.cleanup() }
        try harness.appState.alertStore.updateDigest { $0.isEnabled = true }
        let on = await weeklySummaryScreen(harness.appState, locale: Locale(identifier: "de_CH"))
        assertSnapshot(of: on, as: Self.screenStrategy(traits: Self.lightTraits, layout: Self.tallAlerts), named: "on")
        let denied = await weeklySummaryScreen(harness.appState, denied: true, locale: Locale(identifier: "de_CH"))
        assertSnapshot(of: denied, as: Self.screenStrategy(traits: Self.lightTraits, layout: Self.tallAlerts), named: "denied")
    }

    /// The three kinds of P2.4 as rules, and the form for one of them with its hint.
    private func newKindsScreen(_ appState: AppState, locale: Locale) throws -> some View {
        guard let profile = appState.effectiveProfile else { throw XCTSkip("No server") }
        try appState.alertStore.saveRules([
            AlertRule(profileID: profile.id, siteID: 1, kind: .newReferrer),
            AlertRule(profileID: profile.id, siteID: 1, kind: .notFound),
            AlertRule(profileID: profile.id, siteID: 2, kind: .slowPages),
        ])
        let model = AlertsSettingsViewModel(appState: appState, authorizer: StubAuthorizer(), onRulesChanged: {})
        model.newKind = .notFound
        return NavigationStack { AlertsSettingsView(model: model) }.environment(\.locale, locale)
    }

    func testAlertsNewKinds() throws {
        let harness = try makeAlertsAppState()
        defer { harness.cleanup() }
        let screen = try newKindsScreen(harness.appState, locale: Self.snapshotLocale)
        let tall = SwiftUISnapshotLayout.fixed(width: 390, height: 1500)
        assertSnapshot(of: screen, as: Self.screenStrategy(traits: Self.lightTraits, layout: tall), named: "not-found-form")
        assertSnapshot(of: screen, as: Self.screenStrategy(traits: Self.darkTraits), named: "rules-dark")
        assertSnapshot(
            of: screen,
            as: Self.screenStrategy(traits: Self.accessibilityXXLTraits, layout: .fixed(width: 390, height: 2700)),
            named: "not-found-form-ax"
        )
    }

    /// Runs in the German pass, see `testOverviewViewDemoModeGerman`.
    func testAlertsNewKindsGerman() throws {
        try XCTSkipUnless(
            Bundle.main.preferredLocalizations.first == "de",
            "German pass only: run with -testLanguage de -testRegion CH"
        )
        let harness = try makeAlertsAppState()
        defer { harness.cleanup() }
        let screen = try newKindsScreen(harness.appState, locale: Locale(identifier: "de_CH"))
        let tall = SwiftUISnapshotLayout.fixed(width: 390, height: 1500)
        assertSnapshot(of: screen, as: Self.screenStrategy(traits: Self.lightTraits, layout: tall), named: "not-found-form")
    }

    @MainActor
    func testAlertsSettingsView() throws {
        let harness = try makeAlertsAppState()
        defer { harness.cleanup() }
        let model = AlertsSettingsViewModel(appState: harness.appState, authorizer: StubAuthorizer(), onRulesChanged: {})
        let screen = NavigationStack { AlertsSettingsView(model: model) }
            .environment(\.locale, Self.snapshotLocale)
        assertSnapshot(of: screen, as: Self.screenStrategy(traits: Self.lightTraits), named: "rules")
        assertSnapshot(of: screen, as: Self.screenStrategy(traits: Self.darkTraits), named: "rules-dark")
        assertSnapshot(of: screen, as: Self.screenStrategy(traits: Self.accessibilityXXLTraits), named: "rules-ax")

        // The whole form, with a goal alert being added.
        model.newKind = .goalConversions
        model.newSiteID = 1
        model.goalsState = .loaded([MatomoGoal(id: 2, name: "Newsletter")])
        let tall = SwiftUISnapshotLayout.fixed(width: 390, height: 1500)
        assertSnapshot(of: screen, as: Self.screenStrategy(traits: Self.lightTraits, layout: tall), named: "goal-form")

        // Revenue instead of visits.
        try harness.appState.alertStore.updateRules { rules in
            rules = Array(rules.prefix(2))
            for index in rules.indices { rules[index].metric = .revenue }
        }
        model.reload()
        model.newKind = .drop
        model.newMetric = .revenue
        assertSnapshot(of: screen, as: Self.screenStrategy(traits: Self.lightTraits, layout: tall), named: "revenue")

        let demo = makeDemoHarness(enterDemo: true)
        defer { demo.cleanup() }
        let demoScreen = NavigationStack {
            AlertsSettingsView(model: AlertsSettingsViewModel(appState: demo.appState, authorizer: StubAuthorizer(), onRulesChanged: {}))
        }
        .environment(\.locale, Self.snapshotLocale)
        assertSnapshot(of: demoScreen, as: Self.screenStrategy(traits: Self.lightTraits), named: "demo")
    }

    // MARK: - Share

    func testDashboardShareCard() throws {
        let site = DemoDataProvider.sites[0]
        let content = DashboardShareContent(
            siteName: site.name,
            siteID: site.id,
            host: site.displayHost,
            snapshot: DemoDataProvider.dashboardSnapshot(siteID: site.id, preset: .last7, now: Self.fixedNow)
        )
        let view = DashboardShareCard(content: content)
            .environment(\.locale, Self.snapshotLocale)
            .environment(\.timeZone, Self.snapshotTimeZone)

        assertSnapshot(
            of: view,
            as: .storedImage(
                precision: 0.99,
                perceptualPrecision: 0.98,
                layout: .sizeThatFits,
                traits: Self.lightTraits
            )
        )

        // The shared PNG has the card's fixed width at 3×, whatever the device.
        let png = try XCTUnwrap(content.renderPNG())
        let image = try XCTUnwrap(UIImage(data: png))
        XCTAssertEqual(image.size.width * image.scale, DashboardShareContent.width * 3, accuracy: 1)
    }

    /// The picture of a report list: the first ten of twelve pages, and a short list of countries of a segment.
    func testBreakdownShareCard() throws {
        let site = DemoDataProvider.sites[0]
        let snapshot = DemoDataProvider.dashboardSnapshot(siteID: site.id, preset: .last7, now: Self.fixedNow)
        let pages = BreakdownShareContent(
            siteName: site.name, host: site.displayHost, siteID: site.id,
            rangeTitle: DashboardRange.preset(.last7).title(locale: Self.snapshotLocale), title: "Top Pages",
            itemHeader: "PAGE", valueHeader: "PAGEVIEWS",
            // Twelve rows with long labels: ten of them are shown.
            rows: ReportTests.fullContent().snapshot.topPages, total: 60_000
        )
        XCTAssertEqual(pages.shownRows.count, 10)
        let countries = BreakdownShareContent(
            siteName: site.name, host: site.displayHost, siteID: site.id,
            rangeTitle: DashboardRange.preset(.last7).title(locale: Self.snapshotLocale), title: "Countries",
            itemHeader: "COUNTRY", valueHeader: "VISITS", rows: Array(snapshot.topCountries.prefix(3)),
            segmentName: "Returning readers", total: snapshot.summary.visits, showsCountryFlags: true
        )
        for (content, name) in [(pages, "pages"), (countries, "countries-segment")] {
            let view = BreakdownShareCard(content: content)
                .environment(\.locale, Self.snapshotLocale)
                .environment(\.timeZone, Self.snapshotTimeZone)
            assertSnapshot(
                of: view,
                as: .storedImage(precision: 0.99, perceptualPrecision: 0.98, layout: .sizeThatFits, traits: Self.lightTraits),
                named: name
            )
        }
    }

    /// Runs in the German pass, see `testOverviewViewDemoModeGerman`. The picture of a list of a segment, with the
    /// words the card itself writes.
    func testBreakdownShareCardGerman() throws {
        try XCTSkipUnless(
            Bundle.main.preferredLocalizations.first == "de",
            "German pass only: run with -testLanguage de -testRegion CH"
        )
        let german = Locale(identifier: "de_CH")
        let site = DemoDataProvider.sites[0]
        let snapshot = DemoDataProvider.dashboardSnapshot(siteID: site.id, preset: .last7, now: Self.fixedNow)
        let content = BreakdownShareContent(
            siteName: site.name, host: site.displayHost, siteID: site.id,
            rangeTitle: DashboardRange.preset(.last7).title(locale: german), title: "Länder",
            itemHeader: "LAND", valueHeader: "BESUCHE", rows: Array(snapshot.topCountries.prefix(3)),
            segmentName: "Wiederkehrende Leser", total: snapshot.summary.visits, showsCountryFlags: true
        )
        let view = BreakdownShareCard(content: content)
            .environment(\.locale, german)
            .environment(\.timeZone, Self.snapshotTimeZone)
        assertSnapshot(
            of: view,
            as: .storedImage(precision: 0.99, perceptualPrecision: 0.98, layout: .sizeThatFits, traits: Self.lightTraits),
            named: "countries-segment"
        )
    }

    // MARK: - Year in review

    /// The year of the demo's shop as a picture. `review` replaces its figures.
    private func yearPicture(
        _ format: YearInReviewContent.Format, isDark: Bool = false, showsSiteName: Bool = true, review: YearInReview? = nil
    ) -> YearInReviewContent {
        let site = DemoDataProvider.sites[0]
        return YearInReviewContent(
            review: review ?? DemoDataProvider.yearInReview(siteID: site.id, year: 2026, now: Self.fixedNow),
            siteName: showsSiteName ? site.name : nil, currencyCode: site.currency, format: format, isDark: isDark
        )
    }

    /// A finished year with the largest figures and the longest names a card has to hold.
    private static let largeYear = YearInReview(
        siteID: 1, year: 2025, asOf: DayStamp(year: 2026, month: 12, day: 17), visits: 1_234_567_890, previousVisits: 1_034_567_890,
        pageviews: 9_876_543_210, months: (1...12).map { $0 * 12_345_678 },
        busiestDay: .init(day: DayStamp(year: 2025, month: 9, day: 28), visits: 23_456_789),
        topPages: [
            RankedRow(id: "1", label: "/touren/berner-oberland/wanderung-schynige-platte-faulhorn-first", value: 876_543_210),
            RankedRow(id: "2", label: "/huetten/sac-packliste-fuer-mehrtagestouren", value: 654_321_098),
            RankedRow(id: "3", label: "/", value: 543_210_987),
        ],
        topSources: [
            RankedRow(id: "4", label: "nachrichten.schweizer-wanderwege.example", value: 432_109_876),
            RankedRow(id: "5", label: "Google", value: 321_098_765), RankedRow(id: "6", label: "ChatGPT", value: 210_987_654),
        ],
        topCountry: RankedRow(id: "gb:United Kingdom", label: "United Kingdom", value: 9, code: "gb"), phoneShare: 0.594,
        orders: 12_345_678, revenue: 987_654_321.5, yearsWithVisits: [2025, 2026], fetchedAt: fixedNow
    )

    private func assertYearPicture(
        _ content: YearInReviewContent, named name: String, locale: Locale, testName: String = #function, line: UInt = #line
    ) {
        assertSnapshot(
            of: YearInReviewCard(content: content).environment(\.locale, locale),
            as: .storedImage(
                precision: 0.99, perceptualPrecision: 0.98, layout: .sizeThatFits,
                traits: content.isDark ? Self.darkTraits : Self.lightTraits
            ),
            named: name, testName: testName, line: line
        )
    }

    func testYearInReviewCard() throws {
        for format in YearInReviewContent.Format.allCases {
            let name = format.rawValue
            assertYearPicture(yearPicture(format), named: name, locale: Self.snapshotLocale)
            assertYearPicture(yearPicture(format, isDark: true), named: "\(name)-dark", locale: Self.snapshotLocale)
            assertYearPicture(yearPicture(format, review: Self.largeYear), named: "\(name)-large", locale: Self.snapshotLocale)
            // Only the visits, from a server that gives nothing else, and without the site's name.
            let bare = YearInReview(
                siteID: 1, year: 2026, asOf: DayStamp(year: 2026, month: 12, day: 17), visits: 812, yearsWithVisits: [2026],
                fetchedAt: Self.fixedNow
            )
            assertYearPicture(yearPicture(format, showsSiteName: false, review: bare), named: "\(name)-bare", locale: Self.snapshotLocale)
        }
    }

    private func yearInReviewModel(appState: AppState) async -> YearInReviewViewModel {
        let model = YearInReviewViewModel(
            appState: appState, profileID: DemoDataProvider.demoProfileID, site: DemoDataProvider.sites[0],
            nowProvider: { Self.fixedNow }
        )
        await model.load()
        return model
    }

    private func yearTeaser(locale: Locale) -> some View {
        YearInReviewTeaser(year: 2026, onOpen: {}, onHide: {})
            .padding(16)
            .frame(width: 390)
            .background(SwissTheme.canvas)
            .environment(\.locale, locale)
    }

    func testYearInReviewSheet() async {
        let harness = makeDemoHarness(enterDemo: true)
        defer { harness.cleanup() }
        let model = await yearInReviewModel(appState: harness.appState)
        let sheet = YearInReviewSheet(viewModel: model).environment(\.locale, Self.snapshotLocale)
        assertSnapshot(of: sheet, as: Self.screenStrategy(traits: Self.lightTraits), named: "story")
        assertSnapshot(of: sheet, as: Self.screenStrategy(traits: Self.darkTraits), named: "story-dark")
        assertSnapshot(
            of: sheet, as: Self.screenStrategy(traits: Self.accessibilityXXLTraits, layout: .fixed(width: 390, height: 1300)), named: "story-ax"
        )
        model.format = .square
        assertSnapshot(of: sheet, as: Self.screenStrategy(traits: Self.lightTraits), named: "square")

        // `sizeThatFits` measures without the traits, so the large text needs a size of its own.
        for (traits, layout, name) in [
            (Self.lightTraits, SwiftUISnapshotLayout.sizeThatFits, "teaser"), (Self.darkTraits, .sizeThatFits, "teaser-dark"),
            (Self.accessibilityXXLTraits, .fixed(width: 390, height: 800), "teaser-ax"),
        ] {
            assertSnapshot(
                of: yearTeaser(locale: Self.snapshotLocale),
                as: .storedImage(precision: 0.99, perceptualPrecision: 0.98, layout: layout, traits: traits), named: name
            )
        }
    }

    /// Runs in the German pass, see `testOverviewViewDemoModeGerman`. Both pictures, also with large figures, the sheet
    /// and the dashboard's card.
    func testYearInReviewGerman() async throws {
        try XCTSkipUnless(
            Bundle.main.preferredLocalizations.first == "de",
            "German pass only: run with -testLanguage de -testRegion CH"
        )
        let german = Locale(identifier: "de_CH")
        for format in YearInReviewContent.Format.allCases {
            assertYearPicture(yearPicture(format), named: format.rawValue, locale: german)
            assertYearPicture(yearPicture(format, review: Self.largeYear), named: "\(format.rawValue)-large", locale: german)
        }
        let harness = makeDemoHarness(enterDemo: true)
        defer { harness.cleanup() }
        let sheet = YearInReviewSheet(viewModel: await yearInReviewModel(appState: harness.appState)).environment(\.locale, german)
        assertSnapshot(of: sheet, as: Self.screenStrategy(traits: Self.lightTraits), named: "sheet")
        assertSnapshot(
            of: yearTeaser(locale: german),
            as: .storedImage(precision: 0.99, perceptualPrecision: 0.98, layout: .sizeThatFits, traits: Self.lightTraits), named: "teaser"
        )
    }

    func testRefreshStatusLabelStates() {
        let view = VStack(spacing: 8) {
            RefreshStatusLabel(fetchedAt: Self.fixedNow, isLoading: false)
            RefreshStatusLabel(fetchedAt: Self.fixedNow, isLoading: true)
        }
        .padding()
        .background(SwissTheme.canvas)
        .environment(\.locale, Self.snapshotLocale)
        .environment(\.timeZone, Self.snapshotTimeZone)

        assertSnapshot(
            of: view,
            as: .storedImage(
                layout: .fixed(width: 320, height: 80),
                traits: Self.lightTraits
            )
        )
    }

    // MARK: - Widget Views

    private func revenueEntry(_ revenue: Double?, currency: String? = "CHF", isLive: Bool = true) -> SiteWidgetEntryData {
        let demo = WidgetDataLoader.demoSiteEntry(includeTopPages: false, now: Self.fixedNow)
        return SiteWidgetEntryData(
            profileID: demo.profileID, siteID: demo.siteID, siteName: demo.siteName, visitsToday: demo.visitsToday, delta: demo.delta,
            sparkline: demo.sparkline, topPages: [], fetchedAt: Self.fixedNow, status: isLive ? .live : .demo, deepLinkURL: demo.deepLinkURL,
            revenueToday: revenue, currencyCode: currency
        )
    }

    /// N2.2: the site widget set to revenue, in every size, with a long amount and without a figure (visits).
    func testSiteKPIWidgetSmallRevenue() {
        let sizes: [(name: String, family: WidgetFamily, size: CGSize, entry: SiteWidgetEntryData)] = [
            ("small", .systemSmall, CGSize(width: 170, height: 170), revenueEntry(108, isLive: false)),
            ("small-long", .systemSmall, CGSize(width: 141, height: 141), revenueEntry(1_234_567.8)),
            ("small-no-currency", .systemSmall, CGSize(width: 170, height: 170), revenueEntry(287.6, currency: nil)),
            ("small-unknown", .systemSmall, CGSize(width: 170, height: 170), revenueEntry(nil)),
            ("rectangular", .accessoryRectangular, CGSize(width: 172, height: 76), revenueEntry(108)),
            ("rectangular-long", .accessoryRectangular, CGSize(width: 172, height: 76), revenueEntry(1_234_567.8)),
            ("inline", .accessoryInline, CGSize(width: 260, height: 30), revenueEntry(108)),
            ("circular", .accessoryCircular, CGSize(width: 76, height: 76), revenueEntry(12_345.6)),
        ]
        for (name, family, size, entry) in sizes {
            let view = SiteKPIWidgetView(entry: entry, metric: .revenue, familyOverride: family)
                .environment(\.widgetRefreshButton, entry.isDemo ? nil : AnyView(WidgetRefreshGlyph()))
                .frame(width: size.width, height: size.height)
                .background(SwissTheme.surface)
                .environment(\.locale, Self.snapshotLocale)
                .environment(\.timeZone, Self.snapshotTimeZone)
            assertSnapshot(
                of: view, as: .storedImage(layout: .fixed(width: size.width, height: size.height), traits: Self.lightTraits), named: name
            )
        }
    }

    func testSiteKPIWidgetSmall() {
        let entry = WidgetDataLoader.demoSiteEntry(includeTopPages: false, now: Self.fixedNow)
        let view = SiteKPIWidgetView(entry: entry, familyOverride: .systemSmall)
            .frame(width: 170, height: 170)
            .background(SwissTheme.surface)
            .environment(\.locale, Self.snapshotLocale)
            .environment(\.timeZone, Self.snapshotTimeZone)

        assertSnapshot(
            of: view,
            as: .storedImage(
                layout: .fixed(width: 170, height: 170),
                traits: Self.lightTraits
            )
        )
    }

    func testSiteKPIWidgetSmallCompact() {
        let entry = WidgetDataLoader.demoSiteEntry(includeTopPages: false, now: Self.fixedNow)
        let view = SiteKPIWidgetView(entry: entry, familyOverride: .systemSmall)
            .frame(width: 141, height: 141)
            .background(SwissTheme.surface)
            .environment(\.locale, Self.snapshotLocale)
            .environment(\.timeZone, Self.snapshotTimeZone)

        assertSnapshot(
            of: view,
            as: .storedImage(
                layout: .fixed(width: 141, height: 141),
                traits: Self.lightTraits
            )
        )
    }

    func testSiteKPIWidgetLockScreenRectangular() {
        let entry = WidgetDataLoader.demoSiteEntry(includeTopPages: false, now: Self.fixedNow)
        let view = SiteKPIWidgetView(entry: entry, familyOverride: .accessoryRectangular)
            .frame(width: 172, height: 76)
            .background(Color(.systemBackground))
            .environment(\.locale, Self.snapshotLocale)
            .environment(\.timeZone, Self.snapshotTimeZone)

        assertSnapshot(
            of: view,
            as: .storedImage(
                layout: .fixed(width: 172, height: 76),
                traits: Self.lightTraits
            )
        )
    }

    func testSiteKPIWidgetLockScreenInline() {
        let entry = WidgetDataLoader.demoSiteEntry(includeTopPages: false, now: Self.fixedNow)
        let view = SiteKPIWidgetView(entry: entry, familyOverride: .accessoryInline)
            .frame(width: 200, height: 26)
            .background(Color(.systemBackground))
            .environment(\.locale, Self.snapshotLocale)
            .environment(\.timeZone, Self.snapshotTimeZone)

        assertSnapshot(
            of: view,
            as: .storedImage(
                layout: .fixed(width: 200, height: 26),
                traits: Self.lightTraits
            )
        )
    }

    func testTopSitesWidgetMedium() {
        let entry = WidgetDataLoader.demoTopSitesEntry(now: Self.fixedNow)
        let view = TopSitesWidgetView(entry: entry)
            .frame(width: 364, height: 170)
            .background(SwissTheme.surface)
            .environment(\.locale, Self.snapshotLocale)
            .environment(\.timeZone, Self.snapshotTimeZone)

        assertSnapshot(
            of: view,
            as: .storedImage(
                layout: .fixed(width: 364, height: 170),
                traits: Self.lightTraits
            )
        )
    }

    func testTopSitesWidgetSmall() {
        let entry = WidgetDataLoader.demoTopSitesEntry(period: .week, now: Self.fixedNow)
        let view = TopSitesWidgetView(entry: entry, familyOverride: .systemSmall)
            .frame(width: 170, height: 170)
            .background(SwissTheme.surface)
            .environment(\.locale, Self.snapshotLocale)
            .environment(\.timeZone, Self.snapshotTimeZone)

        assertSnapshot(
            of: view,
            as: .storedImage(
                layout: .fixed(width: 170, height: 170),
                traits: Self.lightTraits
            )
        )
    }

    private func comparisonEntry(
        _ numbers: [(label: String, visits: Int, previous: Int?)], period: WidgetPeriod = .week, status: WidgetEntryStatus = .live
    ) -> TopSitesWidgetEntryData {
        TopSitesWidgetEntryData(
            profileID: DemoDataProvider.demoProfileID, profileName: "stats.example.com", period: period,
            sites: numbers.enumerated().map { index, site in
                SiteOverviewItem(
                    id: index + 1, label: site.label, mainURL: "", visits: site.visits, previousVisits: site.previous ?? 0, pageviews: 0,
                    actions: 0, reportsPreviousVisits: site.previous != nil
                )
            },
            fetchedAt: Self.fixedNow, status: status, deepLinkURL: DeepLinkRoute.overview(profileID: DemoDataProvider.demoProfileID).url
        )
    }

    private static let comparedSites: [(label: String, visits: Int, previous: Int?)] = [
        ("Alpenblog", 38, 45), ("Nordlicht Magazine Archive", 29, 2), ("Atelier Nord", 13, 0), ("Kestrel Docs", 8, 5),
    ]
    private static let largeSites: [(label: String, visits: Int, previous: Int?)] = [
        ("International Documentation Portal", 1_234_567, 1_250_000), ("Shop", 345_678, 120_345), ("Blog", 98_765, 98_765), ("Labs", 12, 9),
    ]

    private func assertTopSites(
        _ entry: TopSitesWidgetEntryData, _ size: CGSize, isDark: Bool = false, mode: WidgetRenderingMode = .fullColor,
        locale: Locale? = nil, named name: String, testName: String = #function
    ) {
        let isSmall = size.width < 200
        let view = TopSitesWidgetView(entry: entry, familyOverride: isSmall ? .systemSmall : .systemMedium)
            .environment(\.widgetRefreshButton, entry.isDemo ? nil : AnyView(WidgetRefreshGlyph()))
            .widgetTextLimits()
            .environment(\.widgetRenderingMode, mode)
            .frame(width: size.width, height: size.height)
            .background(TopSitesWidgetView.background)
            .environment(\.locale, locale ?? Self.snapshotLocale)
            .environment(\.timeZone, Self.snapshotTimeZone)
        assertSnapshot(
            of: view,
            as: .storedImage(layout: .fixed(width: size.width, height: size.height), traits: isDark ? Self.darkTraits : Self.lightTraits),
            named: name, testName: testName
        )
    }

    private static let mediumWidget = CGSize(width: 349, height: 164)
    private static let compactMediumWidget = CGSize(width: 321, height: 148)

    /// "Then and now": the shared level of both periods, then what was gained or lost.
    func testTopSitesWidgetComparison() {
        let entry = comparisonEntry(Self.comparedSites)
        assertTopSites(entry, Self.mediumWidget, named: "medium-light")
        assertTopSites(entry, Self.mediumWidget, isDark: true, named: "medium-dark")
        assertTopSites(entry, Self.mediumWidget, isDark: true, mode: .accented, named: "medium-tinted")
        assertTopSites(entry, Self.compactMediumWidget, named: "medium-compact")
        assertTopSites(comparisonEntry(Array(Self.comparedSites.prefix(2))), Self.mediumWidget, named: "medium-two-sites")
        assertTopSites(comparisonEntry(Self.comparedSites, status: .stale), Self.mediumWidget, isDark: true, named: "medium-stale")
        assertTopSites(comparisonEntry(Self.largeSites, period: .last30), Self.mediumWidget, named: "medium-large-numbers")
        assertTopSites(
            comparisonEntry([("New", 40, nil), ("Same", 12, 12), ("Silent", 0, 0)], period: .last7), Self.mediumWidget, named: "medium-unknown"
        )

        assertTopSites(entry, Self.smallWidget, named: "small-light")
        assertTopSites(entry, Self.smallWidget, isDark: true, named: "small-dark")
        assertTopSites(entry, Self.compactWidget, isDark: true, mode: .accented, named: "small-tinted")
        assertTopSites(comparisonEntry(Self.comparedSites, status: .stale), Self.compactWidget, named: "small-stale")
        assertTopSites(comparisonEntry(Self.largeSites, period: .last30), Self.compactWidget, named: "small-large-numbers")
    }

    func testTopSitesWidgetIsSpokenInWords() {
        XCTAssertEqual(
            Self.comparedSites.map { ComparisonText.spoken($0.label, VisitsComparison(current: $0.visits, previous: $0.previous)) },
            [
                "Alpenblog, 38 visits, 7 fewer than the period before (45)",
                "Nordlicht Magazine Archive, 29 visits, 27 more than the period before (2)",
                "Atelier Nord, 13 visits, 13 more than the period before (0)",
                "Kestrel Docs, 8 visits, 3 more than the period before (5)",
            ]
        )
        XCTAssertEqual(ComparisonText.spoken("A", VisitsComparison(current: 9, previous: 9)), "A, 9 visits, as many as the period before")
        XCTAssertEqual(ComparisonText.spoken("A", VisitsComparison(current: 9, previous: nil)), "A, 9 visits")
        let stale = comparisonEntry(Self.comparedSites, status: .stale)
        XCTAssertTrue(
            ComparisonText.spoken(stale, total: VisitsComparison(total: stale.sites))
                .hasPrefix("Older number. Top Sites, 1 Week, 88 visits, 36 more than the period before (52), as of ")
        )
    }

    /// N2.3: only favourites, and the hint while there are none.
    func testTopSitesWidgetFavourites() {
        for (name, favourites) in [("chosen", [DemoDataProvider.sites[1].id, DemoDataProvider.sites[2].id]), ("none", [])] {
            let entry = WidgetDataLoader.demoTopSitesEntry(
                scope: .favourites, preferences: SitePreferences(favourites: favourites), now: Self.fixedNow
            )
            for (size, family, width, height) in [
                ("small", WidgetFamily.systemSmall, 170.0, 170.0), ("compact", .systemSmall, 141, 141), ("medium", .systemMedium, 364, 170),
            ] {
                let view = TopSitesWidgetView(entry: entry, familyOverride: family)
                    .frame(width: width, height: height)
                    .background(SwissTheme.surface)
                    .environment(\.locale, Self.snapshotLocale)
                    .environment(\.timeZone, Self.snapshotTimeZone)
                assertSnapshot(
                    of: view, as: .storedImage(layout: .fixed(width: width, height: height), traits: Self.lightTraits),
                    named: "\(name)-\(size)"
                )
            }
        }
    }

    /// A live server's name and the scope share the header.
    func testTopSitesWidgetFavouritesLive() {
        let id = UUID()
        for (name, server, period) in [("short-name", "Studio", WidgetPeriod.day), ("long-name", "Mejatto Analytics", .last30)] {
            let entry = TopSitesWidgetEntryData(
                profileID: id, profileName: server, period: period,
                sites: Array(DemoDataProvider.overviewSnapshot(period: .last30, now: Self.fixedNow).sites.prefix(2)),
                fetchedAt: Self.fixedNow, status: .stale, deepLinkURL: DeepLinkRoute.overview(profileID: id).url, scope: .favourites
            )
            let view = TopSitesWidgetView(entry: entry, familyOverride: .systemMedium)
                .frame(width: 338, height: 158)
                .background(SwissTheme.surface)
                .environment(\.locale, Self.snapshotLocale)
                .environment(\.timeZone, Self.snapshotTimeZone)
            assertSnapshot(of: view, as: .storedImage(layout: .fixed(width: 338, height: 158), traits: Self.lightTraits), named: name)
        }
    }

    func testTopSitesWidgetSmallCompact() {
        let entry = WidgetDataLoader.demoTopSitesEntry(period: .month, now: Self.fixedNow)
        let view = TopSitesWidgetView(entry: entry, familyOverride: .systemSmall)
            .frame(width: 141, height: 141)
            .background(SwissTheme.surface)
            .environment(\.locale, Self.snapshotLocale)
            .environment(\.timeZone, Self.snapshotTimeZone)

        assertSnapshot(
            of: view,
            as: .storedImage(
                layout: .fixed(width: 141, height: 141),
                traits: Self.lightTraits
            )
        )
    }

    /// Rolling 7-day window in the small Top Sites widget: "7D" badge, 7-day sums and deltas.
    func testTopSitesWidgetSmallLast7() {
        let entry = WidgetDataLoader.demoTopSitesEntry(period: .last7, now: Self.fixedNow)
        let view = TopSitesWidgetView(entry: entry, familyOverride: .systemSmall)
            .frame(width: 170, height: 170)
            .background(SwissTheme.surface)
            .environment(\.locale, Self.snapshotLocale)
            .environment(\.timeZone, Self.snapshotTimeZone)

        assertSnapshot(
            of: view,
            as: .storedImage(
                layout: .fixed(width: 170, height: 170),
                traits: Self.lightTraits
            )
        )
    }

    /// Rolling 30-day window on the smallest widget size: the wider "30D" badge still fits the header.
    func testTopSitesWidgetSmallCompactLast30() {
        let entry = WidgetDataLoader.demoTopSitesEntry(period: .last30, now: Self.fixedNow)
        let view = TopSitesWidgetView(entry: entry, familyOverride: .systemSmall)
            .frame(width: 141, height: 141)
            .background(SwissTheme.surface)
            .environment(\.locale, Self.snapshotLocale)
            .environment(\.timeZone, Self.snapshotTimeZone)

        assertSnapshot(
            of: view,
            as: .storedImage(
                layout: .fixed(width: 141, height: 141),
                traits: Self.lightTraits
            )
        )
    }

    /// M5.2: Lock Screen / StandBy circle with compact visits and the trend arrow.
    func testSiteKPIWidgetAccessoryCircular() {
        let entry = WidgetDataLoader.demoSiteEntry(includeTopPages: false, now: Self.fixedNow)
        let view = SiteKPIWidgetView(entry: entry, familyOverride: .accessoryCircular)
            .frame(width: 76, height: 76)
            .background(Color.black)
            .environment(\.colorScheme, .dark)
            .environment(\.locale, Self.snapshotLocale)
            .environment(\.timeZone, Self.snapshotTimeZone)

        assertSnapshot(
            of: view,
            as: .storedImage(
                layout: .fixed(width: 76, height: 76),
                traits: Self.darkTraits
            )
        )
    }

    /// M5.2: the refresh button in the footer of a live (non-demo) small widget.
    func testSiteKPIWidgetSmallWithRefreshButton() {
        let demo = WidgetDataLoader.demoSiteEntry(includeTopPages: false, now: Self.fixedNow)
        let entry = SiteWidgetEntryData(
            profileID: UUID(uuidString: "00000000-0000-0000-0000-0000000000AA")!,
            siteID: demo.siteID,
            siteName: demo.siteName,
            visitsToday: demo.visitsToday,
            delta: demo.delta,
            sparkline: demo.sparkline,
            topPages: [],
            fetchedAt: Self.fixedNow,
            status: .live,
            deepLinkURL: demo.deepLinkURL
        )
        let view = SiteKPIWidgetView(entry: entry, familyOverride: .systemSmall)
            .environment(\.widgetRefreshButton, AnyView(WidgetRefreshGlyph()))
            .frame(width: 170, height: 170)
            .background(SwissTheme.surface)
            .environment(\.locale, Self.snapshotLocale)
            .environment(\.timeZone, Self.snapshotTimeZone)

        assertSnapshot(
            of: view,
            as: .storedImage(
                layout: .fixed(width: 170, height: 170),
                traits: Self.lightTraits
            )
        )
    }

    /// M5.2: large Site KPI & Top Pages widget (KPI, 7-day chart, top 5 pages), light and dark.
    func testSiteDetailWidgetLarge() {
        let entry = WidgetDataLoader.demoSiteEntry(includeTopPages: true, now: Self.fixedNow)
        XCTAssertEqual(entry.topPages.count, 5)
        for (name, traits) in [("light", Self.lightTraits), ("dark", Self.darkTraits)] {
            let view = SiteDetailWidgetView(entry: entry, familyOverride: .systemLarge)
                .frame(width: 364, height: 382)
                .background(SwissTheme.surface)
                .environment(\.locale, Self.snapshotLocale)
                .environment(\.timeZone, Self.snapshotTimeZone)

            assertSnapshot(
                of: view,
                as: .storedImage(
                    layout: .fixed(width: 364, height: 382),
                    traits: traits
                ),
                named: name
            )
        }
    }

    /// M5.3: snippet shown with the Siri / Shortcuts "Get Site Visits" answer.
    func testSiteVisitsSnippet() {
        let base = SiteVisitsAnswer(
            profileID: DemoDataProvider.demoProfileID,
            siteID: 1,
            siteName: "Alpenblog",
            period: .day,
            visits: 1_420,
            delta: MetricFormatter.trend(current: 1_420, previous: 1_180, locale: Self.snapshotLocale),
            fetchedAt: Self.fixedNow,
            status: .demo
        )
        let missing = SiteVisitsAnswer(
            profileID: UUID(), siteID: 9, siteName: "Kestrel Docs", period: .week, visits: 0,
            delta: base.delta, fetchedAt: nil, status: .needsData(.unreachable)
        )
        for (name, answer, traits) in [
            ("demo", base, Self.lightTraits),
            ("dark", base, Self.darkTraits),
            ("unreachable-ax", missing, Self.accessibilityXXLTraits),
        ] {
            let view = SiteVisitsSnippetView(answer: answer)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(SwissTheme.surface)
                .environment(\.locale, Self.snapshotLocale)
                .environment(\.timeZone, Self.snapshotTimeZone)
            assertSnapshot(
                of: view,
                as: .storedImage(layout: .fixed(width: 360, height: name.hasSuffix("ax") ? 380 : 160), traits: traits),
                named: name
            )
        }
    }

    func testSiteDetailWidgetMedium() {
        let entry = WidgetDataLoader.demoSiteEntry(includeTopPages: true, now: Self.fixedNow)
        let view = SiteDetailWidgetView(entry: entry)
            .frame(width: 364, height: 170)
            .background(SwissTheme.surface)
            .environment(\.locale, Self.snapshotLocale)
            .environment(\.timeZone, Self.snapshotTimeZone)

        assertSnapshot(
            of: view,
            as: .storedImage(
                layout: .fixed(width: 364, height: 170),
                traits: Self.lightTraits
            )
        )
    }

    func testSiteDetailWidgetMediumCompact() {
        let entry = WidgetDataLoader.demoSiteEntry(includeTopPages: true, now: Self.fixedNow)
        let view = SiteDetailWidgetView(entry: entry)
            .frame(width: 292, height: 141)
            .background(SwissTheme.surface)
            .environment(\.locale, Self.snapshotLocale)
            .environment(\.timeZone, Self.snapshotTimeZone)

        assertSnapshot(
            of: view,
            as: .storedImage(
                layout: .fixed(width: 292, height: 141),
                traits: Self.lightTraits
            )
        )
    }

    func testSiteDetailWidgetMediumDemoTag() {
        let entry = WidgetDataLoader.demoSiteEntry(siteID: 2, includeTopPages: true, now: Self.fixedNow)
        XCTAssertTrue(entry.isDemo)
        let view = SiteDetailWidgetView(entry: entry)
            .frame(width: 364, height: 170)
            .background(SwissTheme.surface)
            .environment(\.locale, Self.snapshotLocale)
            .environment(\.timeZone, Self.snapshotTimeZone)

        assertSnapshot(
            of: view,
            as: .storedImage(
                layout: .fixed(width: 364, height: 170),
                traits: Self.lightTraits
            )
        )
    }

    func testTopSitesWidgetMediumNoData() {
        let profileID = UUID(uuidString: "6F0E8B2C-1D4A-4C3B-9E7F-2A5B8C9D0E1F")!
        let entry = TopSitesWidgetEntryData(
            profileID: profileID,
            profileName: "Studio Stats",
            period: .day,
            sites: [],
            fetchedAt: .distantPast,
            status: .needsData(.unreachable),
            deepLinkURL: DeepLinkRoute.overview(profileID: profileID).url
        )
        let view = TopSitesWidgetView(entry: entry, familyOverride: .systemMedium)
            .frame(width: 364, height: 170)
            .background(SwissTheme.surface)
            .environment(\.locale, Self.snapshotLocale)
            .environment(\.timeZone, Self.snapshotTimeZone)

        assertSnapshot(
            of: view,
            as: .storedImage(
                layout: .fixed(width: 364, height: 170),
                traits: Self.lightTraits
            )
        )
    }

    func testSiteKPIWidgetSmallNoData() {
        let profileID = UUID(uuidString: "6F0E8B2C-1D4A-4C3B-9E7F-2A5B8C9D0E1F")!
        let entry = SiteWidgetEntryData(
            profileID: profileID,
            siteID: 0,
            siteName: "Studio Stats",
            visitsToday: 0,
            delta: MetricFormatter.trend(current: 0, previous: 0),
            sparkline: [],
            topPages: [],
            fetchedAt: .distantPast,
            status: .needsData(.missingToken),
            deepLinkURL: DeepLinkRoute.overview(profileID: profileID).url
        )
        let view = SiteKPIWidgetView(entry: entry, familyOverride: .systemSmall)
            .frame(width: 170, height: 170)
            .background(SwissTheme.surface)
            .environment(\.locale, Self.snapshotLocale)
            .environment(\.timeZone, Self.snapshotTimeZone)

        assertSnapshot(
            of: view,
            as: .storedImage(
                layout: .fixed(width: 170, height: 170),
                traits: Self.lightTraits
            )
        )
    }

    // MARK: - Goals widget (N2.5)

    private func assertWidget<V: View>(
        _ view: V, _ size: CGSize, showsRefreshButton: Bool = false, locale: Locale? = nil, named name: String,
        testName: String = #function
    ) {
        let framed = view
            .environment(\.widgetRefreshButton, showsRefreshButton ? AnyView(WidgetRefreshGlyph()) : nil)
            .frame(width: size.width, height: size.height)
            .background(SwissTheme.surface)
            .environment(\.locale, locale ?? Self.snapshotLocale)
            .environment(\.timeZone, Self.snapshotTimeZone)
        assertSnapshot(
            of: framed, as: .storedImage(layout: .fixed(width: size.width, height: size.height), traits: Self.lightTraits),
            named: name, testName: testName
        )
    }

    private func goalsEntry(
        _ conversions: Int = 14, rate: Double? = 3.4, revenue: Double? = 108, status: WidgetEntryStatus = .live, hasGoals: Bool = true
    ) -> GoalsWidgetEntryData {
        GoalsWidgetEntryData(
            profileID: DemoDataProvider.demoProfileID, siteID: 1, siteName: "Alpenblog", conversionsToday: conversions, conversionRate: rate,
            revenue: revenue, currencyCode: "CHF", fetchedAt: Self.fixedNow, status: status,
            deepLinkURL: DeepLinkRoute.site(profileID: DemoDataProvider.demoProfileID, siteID: 1).url, hasGoals: hasGoals
        )
    }

    private static let smallWidget = CGSize(width: 170, height: 170)
    private static let compactWidget = CGSize(width: 141, height: 141)
    private static let rectangularWidget = CGSize(width: 172, height: 76)

    func testGoalsWidget() {
        let demo = WidgetDataLoader.demoGoalsEntry(now: Self.fixedNow)
        let states: [(name: String, entry: GoalsWidgetEntryData)] = [
            ("demo", demo),
            ("no-data", goalsEntry(0, status: .needsData(.unreachable))),
            ("stale", goalsEntry(status: .stale)),
            ("no-goals", goalsEntry(0, rate: nil, revenue: nil, hasGoals: false)),
            ("zero", goalsEntry(0, rate: 0, revenue: 0)),
            ("long", goalsEntry(1_234_567, rate: 12.5, revenue: 1_234_567.8)),
            ("yesterday", goalsEntry(status: .stale)),
        ]
        for (name, entry) in states {
            let now = Self.fixedNow.addingTimeInterval(name == "yesterday" ? 24 * 3600 : 0)
            assertWidget(
                GoalsWidgetView(entry: entry, now: now, familyOverride: .systemSmall), name == "long" ? Self.compactWidget : Self.smallWidget,
                showsRefreshButton: !entry.isDemo, named: "small-\(name)"
            )
            assertWidget(
                GoalsWidgetView(entry: entry, now: now, familyOverride: .accessoryRectangular), Self.rectangularWidget, named: "rectangular-\(name)"
            )
        }
    }

    // MARK: - Live visitors widget (N2.6)

    private func liveEntry(
        _ visitors: Int = 7, status: WidgetEntryStatus = .live, siteName: String = "Alpenblog"
    ) -> LiveWidgetEntryData {
        LiveWidgetEntryData(
            profileID: DemoDataProvider.demoProfileID, siteID: 1, siteName: siteName, visitors: visitors,
            fetchedAt: Self.fixedNow.addingTimeInterval(2 * 3600 + 32 * 60), status: status,
            deepLinkURL: DeepLinkRoute.site(profileID: DemoDataProvider.demoProfileID, siteID: 1).url
        )
    }

    private static let circularWidget = CGSize(width: 76, height: 76)
    private static let inlineWidget = CGSize(width: 260, height: 30)

    func testLiveVisitorsWidget() {
        let states: [(name: String, entry: LiveWidgetEntryData)] = [
            ("demo", WidgetDataLoader.demoLiveEntry(now: Self.fixedNow)),
            ("live", liveEntry()),
            ("stale", liveEntry(status: .stale)),
            ("no-data", liveEntry(0, status: .needsData(.unreachable))),
            ("unavailable", liveEntry(0, status: .needsData(.unavailable))),
            ("long", liveEntry(12_345, siteName: "Alpenblog Shop International")),
            ("yesterday", liveEntry(status: .stale)),
        ]
        for (name, entry) in states {
            let now = Self.fixedNow.addingTimeInterval(name == "yesterday" ? 24 * 3600 : 0)
            assertWidget(
                LiveVisitorsWidgetView(entry: entry, now: now, familyOverride: .systemSmall), name == "long" ? Self.compactWidget : Self.smallWidget,
                showsRefreshButton: !entry.isDemo, named: "small-\(name)"
            )
            assertWidget(LiveVisitorsWidgetView(entry: entry, now: now, familyOverride: .accessoryCircular), Self.circularWidget, named: "circular-\(name)")
            assertWidget(LiveVisitorsWidgetView(entry: entry, now: now, familyOverride: .accessoryInline), Self.inlineWidget, named: "inline-\(name)")
        }
    }

    // MARK: - Target widget (P2.6)

    /// The 19th of January: 18 days of 350 visits and 120 so far today, 6,420 in all and heading for about 10,900.
    private func targetEntry(
        _ target: Int? = 10_000, status: WidgetEntryStatus = .live, hasVisits: Bool = true, siteName: String = "Alpenblog",
        factor: Int = 1
    ) -> TargetWidgetEntryData {
        let days = (1...19).map {
            SparklinePoint(dateKey: String(format: "2027-01-%02d", $0), visits: ($0 == 19 ? 120 : 350) * factor)
        }
        return TargetWidgetEntryData(
            profileID: DemoDataProvider.demoProfileID, siteID: 1, siteName: siteName, target: target,
            progress: hasVisits ? target.flatMap { TargetProgress.make(target: $0, days: days) } : nil,
            fetchedAt: Self.fixedNow.addingTimeInterval(2 * 3600 + 32 * 60), status: status,
            deepLinkURL: DeepLinkRoute.site(profileID: DemoDataProvider.demoProfileID, siteID: 1).url
        )
    }

    private func targetStates() -> [(name: String, entry: TargetWidgetEntryData)] {
        [
            ("demo", WidgetDataLoader.demoTargetEntry(now: Self.fixedNow)),
            ("on-track", targetEntry()),
            ("behind", targetEntry(12_000)),
            ("reached", targetEntry(5000)),
            ("no-target", targetEntry(nil, status: .needsData(.noTarget))),
            ("no-data", targetEntry(nil, status: .needsData(.unreachable))),
            ("stale", targetEntry(status: .stale)),
            ("target-alone", targetEntry(hasVisits: false)),
            ("long", targetEntry(1_000_000_000, siteName: "Alpenblog Shop International", factor: 123_456)),
            ("yesterday", targetEntry(status: .stale)),
        ]
    }

    func testTargetWidget() throws {
        let states = targetStates()
        XCTAssertEqual(states[0].entry.status, .demo)
        XCTAssertEqual(try XCTUnwrap(states[1].entry.progress).status, .onTrack(10_900))
        XCTAssertEqual(try XCTUnwrap(states[2].entry.progress).status, .behind(10_900))
        XCTAssertEqual(try XCTUnwrap(states[3].entry.progress).status, .reached(15))
        for (name, entry) in states {
            let now = Self.fixedNow.addingTimeInterval(name == "yesterday" ? 24 * 3600 : 3 * 3600)
            assertWidget(
                TargetWidgetView(entry: entry, now: now, familyOverride: .systemSmall), name == "long" ? Self.compactWidget : Self.smallWidget,
                showsRefreshButton: !entry.isDemo && entry.status.noDataReason == nil, named: "small-\(name)"
            )
            assertWidget(TargetWidgetView(entry: entry, now: now, familyOverride: .accessoryCircular), Self.circularWidget, named: "circular-\(name)")
        }
    }

    /// The ring is full at the target and never before, and VoiceOver hears the figures the ring only draws.
    func testTargetWidgetSaysWhatItDraws() throws {
        let english = Self.snapshotLocale
        func progress(_ visits: Int, of target: Int) -> TargetProgress {
            TargetProgress(target: target, visits: visits, monthKey: "2027-01", forecast: nil)
        }
        XCTAssertEqual(TargetWidgetView.percentText(of: progress(6420, of: 10_000), locale: english), "64%")
        XCTAssertEqual(TargetWidgetView.percentText(of: progress(9999, of: 10_000), locale: english), "99%")
        XCTAssertEqual(TargetWidgetView.percentText(of: progress(10_000, of: 10_000), locale: english), "100%")
        XCTAssertEqual(TargetWidgetView.percentText(of: progress(0, of: 10_000), locale: english), "0%")
        XCTAssertEqual(TargetWidgetView.percentText(of: progress(5_000_000, of: 10), locale: english), "999%")
        XCTAssertEqual(TargetWidgetView.ringFraction(of: progress(9999, of: 10_000)), 0.9999)
        XCTAssertEqual(TargetWidgetView.ringFraction(of: progress(25_000, of: 10_000)), 1)
        XCTAssertEqual(TargetWidgetView.ringFraction(of: nil), 0)
        XCTAssertEqual(TargetWidgetView.figure(999_999, locale: english), "999,999")
        XCTAssertEqual(TargetWidgetView.figure(1_234_567, locale: english), "1.2M")

        func label(_ entry: TargetWidgetEntryData, daysLater: Double = 0) -> String {
            let time = WidgetNumberTime(
                fetchedAt: entry.fetchedAt, now: entry.fetchedAt.addingTimeInterval(daysLater * 24 * 3600), locale: english,
                timeZone: Self.snapshotTimeZone
            )
            return TargetWidgetView(entry: entry, now: time.now).accessibilityText(time: time)
        }
        XCTAssertEqual(label(targetEntry()), "Alpenblog: 6,420 of 10,000 visits this month, On track for about 10,900")
        XCTAssertEqual(label(targetEntry(5000)), "Alpenblog: 6,420 of 5,000 visits this month, Reached on the 15th")
        XCTAssertEqual(label(targetEntry(nil, status: .needsData(.noTarget))), "Alpenblog: Set a target in Qumara")
        XCTAssertEqual(label(targetEntry(hasVisits: false)), "Alpenblog: Target: 10,000 visits")
        let stale = targetEntry(12_000, status: .stale)
        XCTAssertTrue(label(stale).hasPrefix("Older number. Alpenblog: 6,420 of 12,000 visits this month, Heading for about 10,900, as of "))
        XCTAssertTrue(label(stale, daysLater: 1).contains("Dec"))
        XCTAssertTrue(label(WidgetDataLoader.demoTargetEntry(now: Self.fixedNow)).hasPrefix("Demo data. "))
    }

    /// VoiceOver says that a number is older, and when it is from.
    func testWidgetLabelsNameAnOlderNumber() {
        func time(_ date: Date, daysLater: Double) -> WidgetNumberTime {
            WidgetNumberTime(
                fetchedAt: date, now: date.addingTimeInterval(daysLater * 24 * 3600), locale: Self.snapshotLocale,
                timeZone: Self.snapshotTimeZone
            )
        }
        for days in [0.0, 1] {
            let goals = goalsEntry(status: .stale)
            let goalsTime = time(goals.fetchedAt, daysLater: days)
            XCTAssertEqual(
                GoalsWidgetView(entry: goals, now: goalsTime.now).accessibilityText(time: goalsTime),
                "Older number. Alpenblog, conversions \(days == 0 ? "today" : "on \(goalsTime.day)"): 14, 3.4% conversion rate, "
                    + "\(GoalSummary.formatRevenue(108, currencyCode: "CHF", wholeUnits: false)) revenue, as of \(goalsTime.time)"
            )
            let live = liveEntry(status: .stale)
            let liveTime = time(live.fetchedAt, daysLater: days)
            XCTAssertEqual(liveTime.text.contains(liveTime.day), days == 1)
            XCTAssertEqual(
                LiveVisitorsWidgetView(entry: live, now: liveTime.now).accessibilityText(time: liveTime),
                "Older number. Alpenblog, visitors in 30 minutes: 7, as of \(liveTime.text)"
            )
        }
        let live = liveEntry()
        XCTAssertFalse(
            LiveVisitorsWidgetView(entry: live, now: live.fetchedAt).accessibilityText(time: time(live.fetchedAt, daysLater: 0))
                .hasPrefix("Older")
        )
    }

    // MARK: - German widgets

    /// Runs in the German pass, see `testOverviewViewDemoModeGerman`.
    func testWidgetsGerman() throws {
        try XCTSkipUnless(
            Locale.preferredLanguages.first?.hasPrefix("de") == true,
            "German pass only: run with -testLanguage de -testRegion CH"
        )
        let restore = try EmbeddedStrings.install(from: "PlugIns/UjelangWidget.appex")
        defer { restore() }
        XCTAssertEqual(WidgetNoGoalsView.message, "Keine Ziele")
        let german = Locale(identifier: "de_CH")

        for (name, size) in [("small", Self.smallWidget), ("compact", Self.compactWidget)] {
            assertWidget(
                SiteKPIWidgetView(entry: revenueEntry(1_234_567.8), metric: .revenue, familyOverride: .systemSmall), size,
                showsRefreshButton: true, locale: german, named: "revenue-\(name)"
            )
            assertWidget(
                GoalsWidgetView(entry: goalsEntry(1234, rate: 12.5, revenue: 1_234_567.8, status: .stale), now: Self.fixedNow, familyOverride: .systemSmall), size,
                showsRefreshButton: true, locale: german, named: "goals-\(name)"
            )
        }
        assertWidget(
            SiteKPIWidgetView(entry: revenueEntry(1_234_567.8), metric: .revenue, familyOverride: .accessoryRectangular),
            Self.rectangularWidget, locale: german, named: "revenue-rectangular"
        )
        assertWidget(
            GoalsWidgetView(entry: goalsEntry(1234, rate: 12.5, revenue: 1_234_567.8), now: Self.fixedNow, familyOverride: .accessoryRectangular),
            Self.rectangularWidget, locale: german, named: "goals-rectangular"
        )
        assertWidget(
            GoalsWidgetView(
                entry: goalsEntry(1234, rate: 12.5, revenue: 1_234_567.8, status: .stale), now: Self.fixedNow.addingTimeInterval(24 * 3600),
                familyOverride: .accessoryRectangular
            ),
            Self.rectangularWidget, locale: german, named: "goals-rectangular-yesterday"
        )
        assertWidget(
            GoalsWidgetView(entry: goalsEntry(status: .needsData(.unreachable)), now: Self.fixedNow, familyOverride: .accessoryRectangular),
            Self.rectangularWidget, locale: german, named: "goals-rectangular-no-data"
        )
        for (name, entry) in [
            ("stale", liveEntry(status: .stale)), ("unavailable", liveEntry(0, status: .needsData(.unavailable))),
            ("yesterday", liveEntry(status: .stale)),
        ] {
            let now = Self.fixedNow.addingTimeInterval(name == "yesterday" ? 24 * 3600 : 0)
            assertWidget(
                LiveVisitorsWidgetView(entry: entry, now: now, familyOverride: .systemSmall), Self.compactWidget,
                showsRefreshButton: true, locale: german, named: "live-compact-\(name)"
            )
            assertWidget(
                LiveVisitorsWidgetView(entry: entry, now: now, familyOverride: .accessoryCircular), Self.circularWidget, locale: german,
                named: "live-circular-\(name)"
            )
            assertWidget(
                LiveVisitorsWidgetView(entry: entry, now: now, familyOverride: .accessoryInline), Self.inlineWidget, locale: german,
                named: "live-inline-\(name)"
            )
        }

        let compared = comparisonEntry(Self.comparedSites)
        assertTopSites(compared, Self.mediumWidget, isDark: true, locale: german, named: "top-sites-medium")
        assertTopSites(compared, Self.smallWidget, locale: german, named: "top-sites-small")
        assertTopSites(
            comparisonEntry(Self.largeSites, period: .last30, status: .stale), Self.compactMediumWidget, locale: german,
            named: "top-sites-medium-large-stale"
        )
        assertTopSites(comparisonEntry(Self.largeSites, period: .last30), Self.compactWidget, locale: german, named: "top-sites-compact-large")
        XCTAssertEqual(
            ComparisonText.spoken("Alpenblog", VisitsComparison(current: 38, previous: 45)),
            "Alpenblog, 38 Besuche, 7 weniger als im Zeitraum davor (45)"
        )

        XCTAssertEqual(WidgetNoDataView.message(for: .noTarget), "Lege in Qumara ein Monatsziel fest")
        for (name, entry) in targetStates() where ["on-track", "behind", "reached", "no-target", "target-alone", "yesterday"].contains(name) {
            let now = Self.fixedNow.addingTimeInterval(name == "yesterday" ? 24 * 3600 : 3 * 3600)
            assertWidget(
                TargetWidgetView(entry: entry, now: now, familyOverride: .systemSmall), Self.compactWidget,
                showsRefreshButton: entry.status.noDataReason == nil, locale: german, named: "target-compact-\(name)"
            )
            assertWidget(
                TargetWidgetView(entry: entry, now: now, familyOverride: .accessoryCircular), Self.circularWidget, locale: german,
                named: "target-circular-\(name)"
            )
        }
    }

    // MARK: - Helpers

    private static func destination(of dashboard: SiteDashboardViewModel) -> SiteDestination {
        SiteDestination(profileID: dashboard.profileID, site: dashboard.site)
    }

    static func screenStrategy<V: View>(
        traits: UITraitCollection,
        layout: SwiftUISnapshotLayout = .device(config: .iPhone13)
    ) -> Snapshotting<V, UIImage> {
        .storedImage(
            drawHierarchyInKeyWindow: true,
            precision: 0.99,
            perceptualPrecision: 0.98,
            layout: layout,
            traits: traits
        )
    }

    /// Two whole days before the real clock, so the banner's relative age reads "2 days" in every run
    /// (the banner's `Text(_:style: .relative)` counts from the real time, not `fixedNow`).
    private static func staleFetchDate() -> Date {
        Date().addingTimeInterval(-2 * 24 * 3600)
    }

    private func saveTokenlessLiveProfile(in appState: AppState) throws -> ServerProfile {
        let profile = ServerProfile(
            id: UUID(uuidString: "5A1E0000-0000-4000-8000-00000000BEEF")!,
            name: "Alpenblog Server",
            baseURL: URL(string: "https://matomo.alpenblog.ch")!,
            authStyle: .postBody,
            allowInsecureHTTP: false,
            createdAt: Self.fixedNow
        )
        try appState.saveProfile(profile, token: "snapshot-token", discoveredSites: DemoDataProvider.sites)
        try appState.tokenStore.deleteToken(for: profile.id)
        return profile
    }

    private func assertDemoOverviewSnapshot(
        traits: UITraitCollection,
        file: StaticString = #filePath,
        testName: String = #function,
        line: UInt = #line
    ) async {
        let harness = makeDemoHarness(enterDemo: true)
        defer { harness.cleanup() }

        let viewModel = OverviewViewModel(
            appState: harness.appState,
            period: .today,
            snapshot: DemoDataProvider.overviewSnapshot(period: .today, now: Self.fixedNow),
            nowProvider: { Self.fixedNow }
        )
        await viewModel.load()

        let view = NavigationStack {
            OverviewView(viewModel: viewModel)
        }
        .environment(harness.appState)
        .environment(\.locale, Self.snapshotLocale)
        .environment(\.timeZone, Self.snapshotTimeZone)

        assertSnapshot(of: view, as: Self.screenStrategy(traits: traits), file: file, testName: testName, line: line)
    }

    private func assertDemoDashboardSnapshot(
        traits: UITraitCollection,
        configure: (SiteDashboardViewModel) -> Void = { _ in },
        file: StaticString = #filePath,
        testName: String = #function,
        line: UInt = #line
    ) async {
        let harness = makeDemoHarness(enterDemo: true)
        defer { harness.cleanup() }

        let site = DemoDataProvider.sites[0]
        let viewModel = SiteDashboardViewModel(
            appState: harness.appState,
            destination: SiteDestination(profileID: DemoDataProvider.demoProfileID, site: site),
            preset: .today,
            snapshot: DemoDataProvider.dashboardSnapshot(siteID: site.id, preset: .today, now: Self.fixedNow),
            nowProvider: { Self.fixedNow }
        )
        configure(viewModel)
        await viewModel.load()
        // Sets the real-time pill now, so the image does not depend on when `.task` runs.
        await viewModel.pollLiveVisitors()
        await viewModel.loadGoals()
        await viewModel.loadEcommerce()
        await viewModel.loadSegments()
        await viewModel.loadMovers()
        await viewModel.loadAIAssistants()

        let view = NavigationStack {
            SiteDashboardView(viewModel: viewModel)
        }
        .environment(harness.appState)
        .environment(\.locale, Self.snapshotLocale)
        .environment(\.timeZone, Self.snapshotTimeZone)

        assertSnapshot(of: view, as: Self.screenStrategy(traits: traits), file: file, testName: testName, line: line)
    }

    private func makeDemoHarness(
        enterDemo: Bool, cloudAccount: InMemoryCloudAccount = InMemoryCloudAccount(),
        assistant: any StatsAssistant = StubAssistant()
    ) -> (appState: AppState, cleanup: () -> Void) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ujelang-snapshots-\(UUID().uuidString)")
        let registry = ProfileRegistry(containerURL: dir)
        let cache = SnapshotCache(containerURL: dir)
        let tokenStore = InMemoryTokenStore()

        let appState = AppState(
            profileRegistry: registry,
            snapshotCache: cache,
            tokenStore: tokenStore,
            apiClient: MatomoAPIClient(),
            alertStore: AlertStore(containerURL: dir),
            sitePreferencesStore: SitePreferencesStore(containerURL: dir),
            cloudStore: InMemoryCloudKeyValueStore(),
            cloudAccount: cloudAccount,
            assistant: assistant, searchIndex: RecordingSearchIndex(), defaults: nil,
            reloadWidgets: {},
            appVersionProvider: { "1.0 (1)" }
        )
        if enterDemo {
            appState.enterDemoMode()
        }

        return (
            appState: appState,
            cleanup: { try? FileManager.default.removeItem(at: dir) }
        )
    }
}

/// Gives its answers in order, each checked against the briefing it was asked about.
private final class ScriptedAssistant: StatsAssistant, @unchecked Sendable {
    let availability = AssistantAvailability.available
    private let summary: String
    private var answers: [String]
    private let lock = NSLock()

    init(summary: String, answers: [String]) {
        self.summary = summary
        self.answers = answers
    }

    func summary(of briefing: SiteBriefing, locale: Locale) async throws -> String {
        summary
    }

    func answer(
        _ question: String, briefing: SiteBriefing, lookup: any StatsLookup, previous: AskExchange?, locale: Locale
    ) async throws -> AssistantAnswer {
        let text: String? = lock.withLock { answers.isEmpty ? nil : answers.removeFirst() }
        guard let text else {
            throw AssistantError.unavailable
        }
        return AssistantAnswer(text: text, sources: [briefing.text()])
    }
}

extension Snapshotting where Value: SwiftUI.View, Format == UIImage {
    /// `.image(...)` whose snapshot is re-encoded the way references are stored (PNG, 16-bit Display P3)
    /// before it is compared.
    ///
    /// Why: the simulator renders into an extended-range sRGB float16 bitmap, while a reference read from
    /// disk is 16-bit Display P3. When the bytes are not identical, SnapshotTesting falls back to its
    /// perceptual comparison, which runs on the raw in-memory image with color management switched off,
    /// so the two encodings of the same colors compare as different and a few anti-aliased pixels of
    /// noise turned into a failure with ~87 % "matching" pixels. Comparing the PNG round trip makes both
    /// sides the same encoding; precision thresholds are unchanged.
    static func storedImage(
        drawHierarchyInKeyWindow: Bool = false,
        precision: Float = 1,
        perceptualPrecision: Float = 1,
        layout: SwiftUISnapshotLayout = .sizeThatFits,
        traits: UITraitCollection = .init()
    ) -> Snapshotting {
        let base = Snapshotting.image(
            drawHierarchyInKeyWindow: drawHierarchyInKeyWindow,
            precision: precision,
            perceptualPrecision: perceptualPrecision,
            layout: layout,
            traits: traits
        )
        return Snapshotting(pathExtension: base.pathExtension, diffing: base.diffing) { value in
            base.snapshot(value).map { image in
                guard let data = image.pngData(), let stored = UIImage(data: data, scale: image.scale) else {
                    return image
                }
                return stored
            }
        }
    }
}

/// Notification permission stub for snapshots: never prompts.
struct StubAuthorizer: NotificationAuthorizing {
    var granted = true
    var denied = false
    func requestAuthorization() async -> Bool { granted }
    func isDenied() async -> Bool { denied }
}

/// The views of the widgets and of the Watch app run in the app's process here, and look their texts up in the app's
/// strings, which don't have theirs. This looks them up in the bundle inside the app that has them first.
enum EmbeddedStrings {
    private final class Forwarding: Bundle, @unchecked Sendable {}
    private typealias Lookup = @convention(c) (AnyObject, Selector, NSString, NSString?, NSString?, AnyObject?) -> AnyObject

    /// What `String(localized:)` and `Text` call, found by trying. If a later iOS uses others, the German test
    /// fails, because its texts are English then.
    private static let lookups = [
        "_localizedStringForKey:value:table:localizations:",
        "localizedStringForKey:value:table:localization:",
        "localizedAttributedStringForKey:value:table:localization:",
    ]

    /// Returns what undoes it.
    /// - Parameter path: of that bundle, inside the app.
    static func install(from path: String) throws -> () -> Void {
        let embedded = try XCTUnwrap(Bundle(url: Bundle.main.bundleURL.appendingPathComponent(path)))
        let missing = "\u{1}missing"
        for lookup in lookups.map(NSSelectorFromString) {
            let method = try XCTUnwrap(class_getInstanceMethod(Bundle.self, lookup))
            let original = unsafeBitCast(method_getImplementation(method), to: Lookup.self)
            let forward: @convention(block) (AnyObject, NSString, NSString?, NSString?, AnyObject?) -> AnyObject = { bundle, key, value, table, language in
                let text = original(embedded, lookup, key, missing as NSString, table, language)
                let isMissing = (text as? NSAttributedString)?.string == missing || text as? String == missing
                return isMissing ? original(bundle, lookup, key, value, table, language) : text
            }
            // Replaces the one of another bundle, installed before.
            class_replaceMethod(Forwarding.self, lookup, imp_implementationWithBlock(forward), method_getTypeEncoding(method))
        }
        let plain: AnyClass = try XCTUnwrap(object_getClass(Bundle.main))
        object_setClass(Bundle.main, Forwarding.self)
        return { object_setClass(Bundle.main, plain) }
    }
}
