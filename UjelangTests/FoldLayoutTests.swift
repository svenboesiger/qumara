import SnapshotTesting
import SwiftUI
import UjelangCore
import XCTest
@testable import Ujelang

/// Folds and opens the iPhone Duo for the tests: a simulator has no fold, and the test simulators run an iOS
/// without the interface that reports one. Sizes as measured on the iPhone Duo.
@MainActor
@Observable
final class FoldSimulator {
    enum Pose: CaseIterable {
        case closed, openLandscape, halfOpenLandscape, openPortrait, onTable

        var size: CGSize {
            switch self {
            case .closed: CGSize(width: 466, height: 678)
            case .openLandscape, .halfOpenLandscape: CGSize(width: 951, height: 669)
            case .openPortrait, .onTable: CGSize(width: 669, height: 951)
            }
        }

        var fold: Fold? {
            switch self {
            case .closed: nil
            case .openLandscape: Fold(frame: CGRect(x: 455.5, y: 0, width: 40, height: 669), isActive: false)
            case .halfOpenLandscape: Fold(frame: CGRect(x: 455.5, y: 0, width: 40, height: 669), isActive: true)
            case .openPortrait: Fold(frame: CGRect(x: 0, y: 455.5, width: 669, height: 40), isActive: false)
            case .onTable: Fold(frame: CGRect(x: 0, y: 455.5, width: 669, height: 40), isActive: true)
            }
        }
    }

    var pose = Pose.closed
}

extension FoldSimulator.Pose {
    var reading: FoldReading { FoldReading(size: size, fold: fold) }
}

struct FoldSimulatorView<Content: View>: View {
    let simulator: FoldSimulator
    let content: Content

    var body: some View {
        content.environment(\.simulatedFold, simulator.pose.reading)
    }
}

/// The two-pane layout of the iPhone Duo.
@MainActor
final class FoldLayoutTests: XCTestCase {
    private let demo = DemoDataProvider.demoProfileID
    nonisolated private static let fixedNow = ISO8601DateFormatter().date(from: "2026-12-17T12:00:00Z")!

    override func setUp() async throws {
        if ProcessInfo.processInfo.environment["UJELANG_RECORD_SNAPSHOTS"] == "1" {
            isRecording = true
        }
    }

    override func tearDown() async throws {
        AccessibilityTree.setOn(false)
    }

    private func layout(_ pose: FoldSimulator.Pose, isAccessibilitySize: Bool = false) -> FoldLayout {
        FoldLayout(size: pose.size, fold: pose.fold, isAccessibilitySize: isAccessibilitySize)
    }

    private func demoSite(_ index: Int) -> SiteDestination {
        SiteDestination(profileID: demo, site: DemoDataProvider.sites[index])
    }

    // MARK: - Dividing the window

    func testFoldLayoutIsSingleWithoutFold() {
        XCTAssertEqual(layout(.closed), .single)
        XCTAssertEqual(FoldLayout(size: CGSize(width: 1376, height: 1032), fold: nil), .single)
    }

    func testFoldLayoutSideBySideForVerticalFold() {
        XCTAssertEqual(layout(.openLandscape), .sideBySide(first: 455.5, gap: 40))
        XCTAssertEqual(layout(.halfOpenLandscape), .sideBySide(first: 455.5, gap: 40))
    }

    func testFoldLayoutStackedForHorizontalFold() {
        XCTAssertEqual(layout(.onTable), .stacked(first: 455.5, gap: 40))
        XCTAssertEqual(layout(.openPortrait), .single, "flat, the page goes on across the crease")
    }

    /// Before the system names the fold: the same halves, so that nothing moves once it does.
    func testTheAssumedFoldIsWhereTheRealOneIs() {
        for pose in [FoldSimulator.Pose.openLandscape, .openPortrait] {
            XCTAssertEqual(Fold.assumed(in: pose.size), pose.fold, "\(pose)")
        }
        XCTAssertNil(Fold.assumed(in: .zero))
    }

    func testFoldLayoutKeepsFoldFrameFree() throws {
        for pose in [FoldSimulator.Pose.openLandscape, .halfOpenLandscape, .onTable] {
            let fold = try XCTUnwrap(pose.fold).frame
            let halves: [CGRect]
            switch layout(pose) {
            case .single:
                return XCTFail("\(pose)")
            case let .sideBySide(first, gap):
                halves = [
                    CGRect(x: 0, y: 0, width: first, height: pose.size.height),
                    CGRect(x: first + gap, y: 0, width: pose.size.width - first - gap, height: pose.size.height),
                ]
            case let .stacked(first, gap):
                halves = [
                    CGRect(x: 0, y: 0, width: pose.size.width, height: first),
                    CGRect(x: 0, y: first + gap, width: pose.size.width, height: pose.size.height - first - gap),
                ]
            }
            for half in halves {
                XCTAssertTrue(half.intersection(fold).isEmpty, "\(pose): \(half)")
            }
        }
    }

    func testFoldLayoutIsSingleWhereAHalfIsTooSmall() {
        XCTAssertEqual(layout(.openLandscape, isAccessibilitySize: true), .single)
        XCTAssertEqual(layout(.onTable, isAccessibilitySize: true), .single)
        let atTheEdge = Fold(frame: CGRect(x: 700, y: 0, width: 40, height: 669), isActive: true)
        XCTAssertEqual(FoldLayout(size: CGSize(width: 951, height: 669), fold: atTheEdge), .single)
    }

    // MARK: - What the halves show

    func testOpeningShowsLastTwoRoutes() {
        let site = demoSite(0), other = demoSite(1)
        let report = AppRoute.report(site, descriptorID: "devices.type"), log = AppRoute.visitorLog(site)
        func shown(_ path: [AppRoute], isStacked: Bool = false) -> [Pane] {
            Pane.shown(for: path, implied: other, isStacked: isStacked)
        }
        for isStacked in [false, true] {
            XCTAssertEqual(shown([], isStacked: isStacked), [.overview, .route(.site(other))])
            XCTAssertEqual(shown([.site(site), report], isStacked: isStacked), [.route(.site(site)), .route(report)])
            XCTAssertEqual(shown([.site(site), log], isStacked: isStacked), [.route(log), .visit(log)])
        }
        XCTAssertEqual(shown([.site(site)]), [.overview, .route(.site(site))])
        XCTAssertEqual(shown([.site(site)], isStacked: true), [.route(.site(site))], "one dashboard on both halves")
        XCTAssertEqual(Pane.shown(for: [], implied: nil, isStacked: false), [.overview, .empty])
    }

    func testOnlyTheTappedRowIsMarked() {
        let site = demoSite(0)
        let report = AppRoute.report(site, descriptorID: "devices.type")
        func links(row: String?) -> PaneLinks {
            PaneLinks(shown: report, opened: .init(route: report, row: row)) { _, _ in }
        }
        XCTAssertTrue(links(row: "a").isOpen(report, row: "a"))
        XCTAssertFalse(links(row: "a").isOpen(report, row: "b"))
        XCTAssertFalse(links(row: "a").isOpen(report, row: nil))
        // Opened while the phone was closed: only the row that stands for the whole report.
        let unknown = PaneLinks(shown: report, opened: .init(route: .goals(site), row: "a")) { _, _ in }
        XCTAssertTrue(unknown.isOpen(report, row: nil))
        XCTAssertFalse(unknown.isOpen(report, row: "a"))
        // The overview's sites come without a currency.
        let listed = SiteDestination(profileID: demo, site: MatomoSite(id: site.site.id, name: "", mainURL: ""))
        XCTAssertTrue(PaneLinks(shown: .site(site), opened: nil) { _, _ in }.isOpen(.site(listed), row: nil))
    }

    // MARK: - On screen

    /// A server with one site, and what it is asked.
    private func makeServer() throws -> (NavigationHarness, RequestRecorder, SiteDestination) {
        let recorder = RequestRecorder()
        let harness = NavigationHarness(transport: ConcurrentMockTransport { request in
            let sent = IPadLayoutTests.sent(request)
            recorder.record(sent)
            return (IPadLayoutTests.answer(to: sent), 200)
        })
        let shop = MatomoSite(id: 3, name: "Shop", mainURL: "https://shop.example.com")
        return (harness, recorder, SiteDestination(profileID: try harness.saveServer(sites: [shop]).id, site: shop))
    }

    /// Until nothing more is asked.
    private func settle(_ recorder: RequestRecorder) async throws {
        var count = -1
        while count != recorder.urls.count {
            count = recorder.urls.count
            try await Task.sleep(for: .milliseconds(500))
        }
    }

    private func demoRoot(
        _ simulator: FoldSimulator
    ) throws -> (NavigationHarness, ScreenModels, HostedRoot) {
        let harness = NavigationHarness()
        harness.appState.enterDemoMode()
        let models = ScreenModels(appState: harness.appState)
        let root = try HostedRoot(appState: harness.appState, models: models, foldable: simulator)
        root.set(simulator, to: .openLandscape)
        return (harness, models, root)
    }

    func testClosingKeepsReportOnScreen() async throws {
        let simulator = FoldSimulator()
        let (harness, _, root) = try demoRoot(simulator)
        defer { root.close(); harness.cleanup() }
        let site = demoSite(0)
        let path = [AppRoute.site(site), .report(site, descriptorID: "devices.type")]
        harness.appState.navigationPath = path
        try await root.wait { Set(root.titles) == [site.site.name, "Device Types"] }
        XCTAssertEqual(root.titles, [site.site.name, "Device Types"])

        root.set(simulator, to: .closed)
        try await root.wait { root.titles == ["Device Types"] }
        XCTAssertEqual(root.titles, ["Device Types"])
        XCTAssertEqual(harness.appState.navigationPath, path)
        XCTAssertFalse(root.isSplit)
    }

    func testBackFromReportReturnsToSites() async throws {
        let simulator = FoldSimulator()
        let (harness, models, root) = try demoRoot(simulator)
        defer { root.close(); harness.cleanup() }
        let site = demoSite(0)
        harness.appState.navigationPath = [.site(site), .report(site, descriptorID: "devices.type")]
        try await root.wait { root.backButton != nil && root.titles.contains("Device Types") }
        try XCTUnwrap(root.backButton).press()
        try await root.wait { models.panes == [.overview, .route(.site(site))] }
        XCTAssertEqual(harness.appState.navigationPath, [.site(site)])
        XCTAssertEqual(models.panes, [.overview, .route(.site(site))])
        try await root.wait { !root.titles.contains("Device Types") }
        XCTAssertNil(root.backButton, "nothing stands before the sites")
    }

    func testDeepLinkFillsBothPanes() async throws {
        let simulator = FoldSimulator()
        let (harness, models, root) = try demoRoot(simulator)
        defer { root.close(); harness.cleanup() }
        // Without a selection the first site is there, but not in the path.
        try await root.wait { root.titles.contains(DemoDataProvider.sites[0].name) }
        XCTAssertEqual(models.panes, [.overview, .route(.site(try XCTUnwrap(models.impliedSite)))])
        XCTAssertEqual(harness.appState.navigationPath, [])

        harness.appState.handleDeepLink(DeepLinkRoute.site(profileID: demo, siteID: demoSite(1).site.id).url)
        try await root.wait { root.titles.contains(DemoDataProvider.sites[1].name) }
        XCTAssertEqual(models.panes, [.overview, .route(.site(demoSite(1)))])
        XCTAssertEqual(models.dashboard(for: demoSite(1)).site.id, demoSite(1).site.id)

        harness.appState.handleDeepLink(DeepLinkRoute.overview(profileID: demo).url)
        try await root.wait { root.titles.contains(DemoDataProvider.sites[0].name) }
        XCTAssertEqual(models.dashboard(for: demoSite(0)).site.id, demoSite(0).site.id)
    }

    /// The dashboard that makes room for a report is the same view: scrolled as before.
    func testTheDashboardKeepsItsPlaceWhenItMoves() async throws {
        let simulator = FoldSimulator()
        let (harness, models, root) = try demoRoot(simulator)
        defer { root.close(); harness.cleanup() }
        let site = demoSite(0)
        harness.appState.navigationPath = [.site(site)]
        try await root.wait { models.dashboard(for: site).visibleAIAssistants != nil }
        try await Task.sleep(for: .milliseconds(300))
        let scrollView = try XCTUnwrap(root.scrollViews.first { $0.convert($0.bounds, to: nil).minX > 400 })
        scrollView.setContentOffset(CGPoint(x: 0, y: 600), animated: false)

        harness.appState.navigationPath = [.site(site), .report(site, descriptorID: "devices.type")]
        try await root.wait { root.titles.contains("Device Types") && scrollView.convert(scrollView.bounds, to: nil).minX < 100 }
        XCTAssertNotNil(scrollView.window)
        XCTAssertLessThan(scrollView.convert(scrollView.bounds, to: nil).minX, 100)
        XCTAssertEqual(scrollView.contentOffset.y, 600, accuracy: 1)

        harness.appState.navigationPath = [.site(site)]
        try await root.wait { scrollView.convert(scrollView.bounds, to: nil).minX > 400 }
        XCTAssertEqual(scrollView.contentOffset.y, 600, accuracy: 1)
    }

    /// Folded, opened, put on a table, and a report beside the dashboard: the server isn't asked again.
    func testFoldingDoesNotReload() async throws {
        let recorder = RequestRecorder()
        let harness = NavigationHarness(transport: ConcurrentMockTransport { request in
            let sent = IPadLayoutTests.sent(request)
            recorder.record(sent)
            return (IPadLayoutTests.answer(to: sent), 200)
        })
        defer { harness.cleanup() }
        let shop = MatomoSite(id: 3, name: "Shop", mainURL: "https://shop.example.com")
        let server = try harness.saveServer(sites: [shop])
        let models = ScreenModels(appState: harness.appState)
        let simulator = FoldSimulator()
        let root = try HostedRoot(appState: harness.appState, models: models, foldable: simulator)
        defer { root.close() }
        root.set(simulator, to: .openLandscape)
        /// Without the visitors of the last minutes, which every new view asks for once.
        /// The map asks for them with their countries.
        var isMap = false
        func requests() -> [String] { recorder.urls.filter { !$0.contains(isMap ? "Live." : "Live.getCounters") } }
        func settle() async throws {
            var count = -1
            while count != recorder.urls.count {
                count = recorder.urls.count
                try await Task.sleep(for: .milliseconds(500))
            }
        }
        let site = SiteDestination(profileID: server.id, site: shop)
        let report = AppRoute.report(site, descriptorID: "devices.type")
        for path in [
            [], [AppRoute.site(site)], [.site(site), report], [.site(site), .visitorLog(site)], [.site(site), .bestTimes(site)],
            [.site(site), .pageSpeed(site)], [.site(site), .visitorMap(site)],
        ] {
            isMap = path.last == .visitorMap(site)
            harness.appState.navigationPath = path
            try await settle()
            let dashboard = models.dashboard(for: site), breakdown = models.report(for: report)
            let log = models.visitorLog(for: .visitorLog(site))
            for pose in [FoldSimulator.Pose.halfOpenLandscape, .closed, .openLandscape, .onTable, .openPortrait, .openLandscape] {
                recorder.reset()
                root.set(simulator, to: pose)
                try await settle()
                XCTAssertEqual(harness.appState.navigationPath, path)
                XCTAssertTrue(models.dashboard(for: site) === dashboard)
                if path.contains(report) {
                    XCTAssertTrue(models.report(for: report) === breakdown)
                }
                if path.contains(.visitorLog(site)) {
                    XCTAssertTrue(models.visitorLog(for: .visitorLog(site)) === log)
                }
                XCTAssertEqual(requests(), [], "\(path), now \(pose)")
            }
        }

        harness.appState.navigationPath = [.site(site)]
        try await settle()
        recorder.reset()
        harness.appState.navigationPath = [.site(site), report]
        try await settle()
        XCTAssertFalse(requests().isEmpty)
        XCTAssertEqual(requests().filter { !$0.contains("DevicesDetection.getType") }, [], "only the report is new")
    }

    /// ⌘R loads both halves, and a list of the dashboard's own rows only once.
    func testRefreshLoadsBothHalves() async throws {
        let recorder = RequestRecorder()
        let harness = NavigationHarness(transport: ConcurrentMockTransport { request in
            let sent = IPadLayoutTests.sent(request)
            recorder.record(sent)
            return (IPadLayoutTests.answer(to: sent), 200)
        })
        defer { harness.cleanup() }
        let shop = MatomoSite(id: 3, name: "Shop", mainURL: "https://shop.example.com")
        let site = SiteDestination(profileID: try harness.saveServer(sites: [shop]).id, site: shop)
        let models = ScreenModels(appState: harness.appState)
        _ = models.layoutGeneration(for: .panes)
        func sent(by path: [AppRoute]) async -> (overview: Bool, dashboard: Int, report: Bool) {
            harness.appState.navigationPath = path
            models.pathChanged()
            models.arrange(Pane.shown(for: path, implied: nil, isStacked: false), isStacked: false)
            recorder.reset()
            await models.refresh(in: .panes)
            let urls = recorder.urls
            return (
                urls.contains { $0.contains("MultiSites") }, urls.filter { $0.contains("Actions.getPageUrls") }.count,
                urls.contains { $0.contains("DevicesDetection.getType") }
            )
        }
        let alone = await sent(by: [.site(site)])
        XCTAssertTrue(alone.overview)
        XCTAssertGreaterThan(alone.dashboard, 0)
        let list = await sent(by: [.site(site), .topList(site, .pages)])
        XCTAssertFalse(list.overview)
        XCTAssertEqual(list.dashboard, alone.dashboard)
        let report = await sent(by: [.site(site), .report(site, descriptorID: "devices.type")])
        XCTAssertGreaterThan(report.dashboard, 0)
        XCTAssertTrue(report.report)
    }

    /// Moving to the other half is no end: a refresh still running goes on, whichever of the two views comes first.
    func testAMoveIsNoEndOfTheScreen() async {
        let harness = NavigationHarness()
        defer { harness.cleanup() }
        harness.appState.enterDemoMode()
        let site = demoSite(0), report = AppRoute.goals(demoSite(0))
        let models = ScreenModels(appState: harness.appState)
        _ = models.layoutGeneration(for: .panes)
        harness.appState.navigationPath = [.site(site)]
        models.arrange([.overview, .route(.site(site))], isStacked: false)
        let dashboard = models.dashboard(for: site)
        models.appeared(.site(site))
        await dashboard.screenLoad.run("a", in: ScreenLoad.inPane) { await dashboard.load() }
        await dashboard.refresh()

        harness.appState.navigationPath = [.site(site), report]
        models.pathChanged()
        models.arrange([.route(.site(site)), .route(report)], isStacked: false)
        models.disappeared(.site(site))
        models.appeared(.site(site))
        XCTAssertTrue(models.dashboard(for: site) === dashboard)
        await dashboard.screenLoad.run("a", in: ScreenLoad.inPane) { XCTFail("the refresh was given up") }
    }

    /// Back after a report the overview loads, as on a closed phone; turned from the table it doesn't.
    func testTheOverviewLoadsWhenItComesBack() async {
        let harness = NavigationHarness()
        defer { harness.cleanup() }
        let models = ScreenModels(appState: harness.appState)
        let site = Pane.route(.site(demoSite(0))), report = Pane.route(.goals(demoSite(0)))
        func loads(_ panes: [Pane], isStacked: Bool = false) async -> Int {
            _ = models.layoutGeneration(for: .panes)
            models.arrange(panes, isStacked: isStacked)
            var count = 0
            await models.overview.screenLoad.run("a", in: ScreenLoad.inPane) { count += 1 }
            return count
        }
        var count = await loads([.overview, site])
        XCTAssertEqual(count, 1)
        models.arrange([site, report], isStacked: false)
        count = await loads([.overview, site])
        XCTAssertEqual(count, 1)
        models.arrange([site], isStacked: true)
        count = await loads([.overview, site])
        XCTAssertEqual(count, 0)
        _ = models.layoutGeneration(for: .stack)
        XCTAssertEqual(models.panes, [])
        count = await loads([.overview, site])
        XCTAssertEqual(count, 0, "folded and opened")
    }

    /// Without a selection the first site belongs to the open phone only, but stays as it was while it is closed.
    func testTheImpliedSiteStaysWhenThePhoneCloses() async throws {
        let simulator = FoldSimulator()
        let (harness, models, root) = try demoRoot(simulator)
        defer { root.close(); harness.cleanup() }
        try await root.wait { models.impliedSite != nil }
        let site = try XCTUnwrap(models.impliedSite)
        let dashboard = models.dashboard(for: site)
        dashboard.range = .preset(.last7)
        for pose in [FoldSimulator.Pose.closed, .openPortrait] {
            root.set(simulator, to: pose)
            try await root.wait { models.panes.isEmpty }
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertNil(models.impliedSite, "\(pose)")
            XCTAssertTrue(models.dashboard(for: site) === dashboard, "a date range sheet still writes into it: \(pose)")
            root.set(simulator, to: .openLandscape)
            try await root.wait { !models.panes.isEmpty }
            XCTAssertEqual(models.impliedSite, site)
            XCTAssertTrue(models.dashboard(for: site) === dashboard)
            XCTAssertEqual(dashboard.range, .preset(.last7))
        }

        // Another site opened on the closed phone, and back: no longer the one from before.
        root.set(simulator, to: .closed)
        harness.appState.navigationPath = [.site(demoSite(1))]
        try await root.wait { root.titles.contains(DemoDataProvider.sites[1].name) }
        harness.appState.navigationPath = []
        try await root.wait { models.dashboard(for: site) !== dashboard }
        XCTAssertFalse(models.dashboard(for: site) === dashboard)
    }

    /// An open phone has the size of an iPad for a moment, until it says that it folds: no sidebar in between.
    func testOpeningNeverShowsTheSidebar() async throws {
        let (harness, recorder, site) = try makeServer()
        defer { harness.cleanup() }
        let models = ScreenModels(appState: harness.appState)
        let simulator = FoldSimulator()
        let root = try HostedRoot(appState: harness.appState, models: models, foldable: simulator)
        defer { root.close() }
        root.set(simulator, to: .closed)
        try await settle(recorder)
        root.window.frame.size = FoldSimulator.Pose.openLandscape.size
        root.host.traitOverrides.horizontalSizeClass = .regular
        root.host.traitOverrides.verticalSizeClass = .regular
        root.window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(root.isSplit)
        XCTAssertEqual(models.panes, [])

        root.set(simulator, to: .openLandscape)
        try await root.wait { !models.panes.isEmpty }
        try await settle(recorder)
        XCTAssertFalse(root.isSplit)
        XCTAssertEqual(models.impliedSite?.site.id, site.site.id)
        XCTAssertEqual(recorder.urls.filter { $0.contains("MultiSites") }.count, 1)
    }

    /// The dashboard beside a list of its rows is on screen: it loads by itself, and the list leaves it to that.
    func testAListBesideItsDashboardDoesNotLoadItTwice() async throws {
        let (harness, recorder, site) = try makeServer()
        defer { harness.cleanup() }
        let simulator = FoldSimulator()
        let root = try HostedRoot(
            appState: harness.appState, models: ScreenModels(appState: harness.appState), foldable: simulator
        )
        defer { root.close() }
        root.set(simulator, to: .openLandscape)
        var loads: [Int] = []
        for path in [[AppRoute.site(site)], [.site(site), .topList(site, .pages)]] {
            harness.appState.navigationPath = path
            try await settle(recorder)
            recorder.reset()
            harness.appState.activityChanged(isActive: false, now: Date() - 1_000)
            harness.appState.activityChanged(isActive: true)
            try await settle(recorder)
            loads.append(recorder.urls.filter { $0.contains("Actions.getPageUrls") }.count)
        }
        XCTAssertGreaterThan(loads[0], 0)
        XCTAssertEqual(loads[1], loads[0])
    }

    /// Saving a server closes the open site. The first one takes its place and loads once, whichever was open.
    func testClosingTheServerFormLoadsTheDashboardOnce() async throws {
        let shop = MatomoSite(id: 3, name: "Shop", mainURL: "https://shop.example.com")
        let blog = MatomoSite(id: 4, name: "Blog", mainURL: "https://blog.example.com")
        let recorder = RequestRecorder()
        let harness = NavigationHarness(transport: ConcurrentMockTransport { request in
            let sent = IPadLayoutTests.sent(request)
            recorder.record(sent)
            // Blog comes second in the overview, which has the busiest site first.
            if sent.contains("MultiSites") {
                return (Data(#"""
                [{"idsite":"3","label":"Shop","main_url":"https://shop.example.com","nb_visits":100,"previous_nb_visits":90,"nb_pageviews":300,"nb_actions":310},
                {"idsite":"4","label":"Blog","main_url":"https://blog.example.com","nb_visits":10,"previous_nb_visits":9,"nb_pageviews":30,"nb_actions":31}]
                """#.utf8), 200)
            }
            return (IPadLayoutTests.answer(to: sent), 200)
        })
        defer { harness.cleanup() }
        let server = try harness.saveServer(sites: [shop, blog])
        let models = ScreenModels(appState: harness.appState)
        let sheets = ScreenSheets()
        let simulator = FoldSimulator()
        let root = try HostedRoot(appState: harness.appState, models: models, sheets: sheets, foldable: simulator)
        defer { root.close() }
        root.set(simulator, to: .openLandscape)
        try await settle(recorder)
        XCTAssertEqual(models.impliedSite?.site.id, shop.id)
        // What one load of the first dashboard asks for.
        recorder.reset()
        await models.dashboard(for: SiteDestination(profileID: server.id, site: shop)).loadAll(forceRefresh: true)
        try await settle(recorder)
        func loads() -> Int { recorder.urls.filter { $0.contains("VisitsSummary.get") }.count }
        let once = loads()
        XCTAssertGreaterThan(once, 0)

        for open in [nil, shop, blog] {
            let path = open.map { [AppRoute.site(SiteDestination(profileID: server.id, site: $0))] } ?? []
            harness.appState.navigationPath = path
            try await settle(recorder)
            recorder.reset()
            sheets.current = .editServer(server)
            try await Task.sleep(for: .milliseconds(700))
            try harness.appState.saveProfile(server, token: "new \(UUID())", discoveredSites: [shop, blog])
            sheets.current = nil
            try await Task.sleep(for: .milliseconds(1000))
            try await settle(recorder)
            XCTAssertEqual(harness.appState.navigationPath, [])
            XCTAssertEqual(models.impliedSite?.site.id, shop.id)
            XCTAssertEqual(loads(), once, open?.name ?? "none open")
            XCTAssertEqual(recorder.urls.filter { $0.contains("MultiSites") }.count, 1, open?.name ?? "none open")
        }
    }

    // MARK: - An open report

    /// The shares of an open report refer to its own period, whatever the dashboard beside it shows by now.
    func testAReportKeepsItsTotalWhenTheDashboardShowsAnotherPeriod() async throws {
        let (harness, models, site) = await makeDemo()
        defer { harness.cleanup() }
        let route = AppRoute.report(site, descriptorID: "devices.type")
        harness.appState.navigationPath = [.site(site), route]
        let dashboard = models.dashboard(for: site)
        let report = try XCTUnwrap(models.report(for: route))
        XCTAssertNil(models.visitsTotal(for: report), "the dashboard has nothing yet")
        await dashboard.load()
        let total = try XCTUnwrap(dashboard.snapshot).summary.visits
        XCTAssertEqual(models.visitsTotal(for: report), total)

        dashboard.range = .preset(.last7)
        await dashboard.load()
        XCTAssertNotEqual(dashboard.snapshot?.summary.visits, total)
        XCTAssertEqual(models.visitsTotal(for: report), total)
    }

    /// The row of the open report again: nothing to do, unless the dashboard shows another period by now.
    func testTheOpenReportOpensAgainWithTheDashboardsRange() async throws {
        let simulator = FoldSimulator()
        let (harness, models, root) = try demoRoot(simulator)
        defer { root.close(); harness.cleanup() }
        let site = demoSite(0)
        let route = AppRoute.report(site, descriptorID: "devices.type")
        harness.appState.navigationPath = [.site(site), route]
        try await root.wait { models.report(for: route)?.status == .loaded }
        let first = try XCTUnwrap(models.report(for: route))
        let title = try XCTUnwrap(BreakdownCatalog.descriptor(id: "devices.type")).title
        try await root.tap(title)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(models.report(for: route) === first)

        models.dashboard(for: site).range = .preset(.last7)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(models.report(for: route) === first, "only a tap changes it")
        try await root.tap(title)
        try await root.wait { models.report(for: route).map { $0 !== first && $0.status == .loaded } ?? false }
        let second = try XCTUnwrap(models.report(for: route))
        XCTAssertFalse(second === first)
        XCTAssertEqual(second.range, .preset(.last7))
        XCTAssertEqual(second.status, .loaded)
        XCTAssertEqual(harness.appState.navigationPath, [.site(site), route])
    }

    func testOnlyAnOutdatedScreenIsClosed() async throws {
        let (harness, models, site) = await makeDemo()
        defer { harness.cleanup() }
        harness.appState.navigationPath = [.site(site)]
        let dashboard = models.dashboard(for: site)
        for route in [AppRoute.report(site, descriptorID: "devices.type"), .visitorLog(site)] {
            dashboard.range = .preset(.today)
            harness.appState.navigationPath = [.site(site), route]
            _ = models.report(for: route)
            let log = models.visitorLog(for: route)
            await log?.load()
            let visit = log?.entries.first?.id
            if let log, let visit { log.select(visit) }
            XCTAssertFalse(models.closeIfOutdated(route))
            XCTAssertEqual(log?.selectedVisit?.id, visit)
            dashboard.range = .preset(.last7)
            XCTAssertTrue(models.closeIfOutdated(route))
            XCTAssertNil(log?.selectedVisit)
            XCTAssertEqual(log?.entries.count ?? 0, 0)
        }
        for (route, hasRange) in [(AppRoute.pageSpeed(site), true), (.visitorMap(site), true), (.bestTimes(site), false)] {
            dashboard.range = .preset(.today)
            harness.appState.navigationPath = [.site(site), route]
            // The keeper trusts its caller with the route's kind.
            let model: AnyObject? = switch route {
            case .pageSpeed: models.pageSpeed(for: route)
            case .visitorMap: models.visitorMap(for: route)
            default: models.bestTimes(for: route)
            }
            XCTAssertNotNil(model)
            XCTAssertFalse(models.closeIfOutdated(route))
            dashboard.range = .preset(.last7)
            XCTAssertEqual(models.closeIfOutdated(route), hasRange, "\(route)")
        }
        XCTAssertFalse(models.closeIfOutdated(.site(site)))
        XCTAssertFalse(models.closeIfOutdated(.topList(site, .pages)), "shows the dashboard's own rows")
    }

    /// A tap on a row of the dashboard, first beside the overview and then beside a report: the path has its report,
    /// the second half shows it, and the row is marked.
    func testATappedRowOpensItsReportAndIsMarked() async throws {
        let simulator = FoldSimulator()
        let (harness, models, root) = try demoRoot(simulator)
        defer { root.close(); harness.cleanup() }
        let site = demoSite(0)
        harness.appState.navigationPath = [.site(site)]
        let dashboard = models.dashboard(for: site)
        try await root.wait { dashboard.snapshot != nil }
        dashboard.range = .preset(.last7)
        // The pages: a country's row is spoken with its flag, one without a name as "(Unknown)".
        func pages() -> MoversViewModel.Section? { dashboard.visibleMovers?.sections.first { $0.id == "pages.urls" } }
        try await root.wait { pages() != nil }
        let section = try XCTUnwrap(pages())
        let rows = section.previewRows.map(\.label)
        XCTAssertGreaterThan(rows.count, 1)
        for (row, other) in [(rows[0], rows[1]), (rows[1], rows[0])] {
            try await root.wait { root.find(row) != nil }
            XCTAssertFalse(try root.element(row).accessibilityTraits.contains(.selected))
            try await root.tap(row)
            let route = AppRoute.report(site, descriptorID: section.descriptor.id)
            try await root.wait { root.titles.contains(section.descriptor.title) }
            XCTAssertEqual(harness.appState.navigationPath, [.site(site), route])
            XCTAssertEqual(models.panes, [.route(.site(site)), .route(route)])
            try await root.wait { root.isMarked(row) && !root.isMarked(other) }
            XCTAssertTrue(try root.element(row).accessibilityTraits.contains(.selected), row)
            XCTAssertFalse(try root.element(other).accessibilityTraits.contains(.selected), other)
        }
    }

    /// The marks of notes and of the selection aren't data: VoiceOver must not read "19 Dec: 1,390 to 0".
    func testTheChartsMarksAreNoData() async throws {
        let simulator = FoldSimulator()
        let (harness, models, root) = try demoRoot(simulator)
        defer { root.close(); harness.cleanup() }
        let site = demoSite(0)
        harness.appState.navigationPath = [.site(site)]
        try await root.wait { models.dashboard(for: site).snapshot?.annotations?.isEmpty == false }
        XCTAssertEqual(models.dashboard(for: site).snapshot?.annotations?.isEmpty, false)
        try await root.wait { !root.elements.isEmpty }
        let spoken = root.elements.flatMap { [$0.accessibilityLabel, $0.accessibilityValue].compactMap { $0 } }
        XCTAssertFalse(spoken.isEmpty)
        XCTAssertEqual(spoken.filter { $0.hasSuffix(" to 0") || $0.contains(" to 0,") }, [])
    }

    // MARK: - Rating

    private final class Clock {
        var now = Date(timeIntervalSince1970: 1_798_000_000)
    }

    /// Folding, opening, and a dashboard that moves to the other half are no way back; Back is.
    func testOnlyBackLeadsToTheRatingQuestion() async throws {
        let (harness, _, site) = try makeServer()
        defer { harness.cleanup() }
        let clock = Clock()
        let prompt = RatingPrompt(defaults: nil, version: "1.3") { clock.now }
        for _ in 0..<8 {
            prompt.dashboardLoaded(true)
            clock.now += 86400
        }
        XCTAssertTrue(prompt.isDue)
        harness.appState.ratingPrompt = prompt
        let models = ScreenModels(appState: harness.appState)
        let simulator = FoldSimulator()
        let root = try HostedRoot(appState: harness.appState, models: models, foldable: simulator)
        defer { root.close() }
        // Asked right before the question. Busy, so that the system never is.
        var questions = 0
        root.host.rootView = AnyView(root.host.rootView.modifier(RatingPromptModifier(appState: harness.appState) {
            questions += 1
            return true
        }))
        root.set(simulator, to: .openLandscape)
        /// Longer than the pause before a question.
        func rest() async throws { try await Task.sleep(for: .milliseconds(2000)) }
        let path = [AppRoute.site(site), .report(site, descriptorID: "devices.type")]
        harness.appState.navigationPath = [.site(site)]
        try await rest()
        harness.appState.navigationPath = path
        try await rest()
        XCTAssertEqual(models.panes, path.map { Pane.route($0) }, "the dashboard has moved")
        for pose in [FoldSimulator.Pose.closed, .openLandscape, .onTable, .openPortrait, .halfOpenLandscape] {
            root.set(simulator, to: pose)
            try await rest()
            XCTAssertEqual(harness.appState.navigationPath, path)
        }
        XCTAssertEqual(questions, 0)

        XCTAssertTrue(prompt.isDue)
        try XCTUnwrap(root.backButton).press()
        try await rest()
        XCTAssertEqual(harness.appState.navigationPath, [.site(site)])
        XCTAssertEqual(questions, 1)
    }

    // MARK: - Visitor privacy

    /// Another server beside an open log: its visits and the selected one are gone.
    func testAnotherServerDropsTheSelectedVisit() async throws {
        let simulator = FoldSimulator()
        let (harness, models, root) = try demoRoot(simulator)
        defer { root.close(); harness.cleanup() }
        let site = demoSite(0), route = AppRoute.visitorLog(demoSite(0))
        harness.appState.navigationPath = [.site(site), route]
        let log = try XCTUnwrap(models.visitorLog(for: route))
        try await root.wait { !log.entries.isEmpty && root.titles.contains("Visit") }
        log.select(try XCTUnwrap(log.entries.first).id)
        XCTAssertNotNil(log.selectedVisit)

        _ = try harness.saveServer(sites: [MatomoSite(id: 3, name: "Shop", mainURL: "https://shop.example.com")])
        try await root.wait { log.entries.isEmpty && !root.titles.contains("Visit") }
        XCTAssertEqual(harness.appState.navigationPath, [])
        XCTAssertFalse(root.titles.contains("Visit"))
        XCTAssertNil(log.selectedVisit)
        XCTAssertEqual(log.expandedVisits, [])
        XCTAssertEqual(log.entries, [])
    }

    func testSelectedVisitIsNotInNavigationPath() async throws {
        let simulator = FoldSimulator()
        let (harness, models, root) = try demoRoot(simulator)
        defer { root.close(); harness.cleanup() }
        let site = demoSite(0), route = AppRoute.visitorLog(demoSite(0))
        harness.appState.navigationPath = [.site(site), route]
        let log = try XCTUnwrap(models.visitorLog(for: route))
        try await root.wait { !log.entries.isEmpty && root.titles.contains("Visit") }
        XCTAssertEqual(Set(root.titles), ["Visitor Log", "Visit"])
        XCTAssertNil(log.selectedVisit)
        let visit = log.entries[2]
        log.select(visit.id)
        XCTAssertEqual(harness.appState.navigationPath, [.site(site), route])
        let written = String(reflecting: harness.appState.navigationPath) + String(reflecting: models.panes)
        for secret in [visit.id, visit.ipAddress, visit.visitorID].compactMap({ $0 }) {
            XCTAssertFalse(written.contains(secret))
        }

        // Closed, it is the row that is open; opened again, it is still selected.
        root.set(simulator, to: .closed)
        try await root.wait { root.titles == ["Visitor Log"] }
        XCTAssertEqual(log.expandedVisits, [visit.id])
        XCTAssertEqual(log.selectedVisit?.id, visit.id)
        root.set(simulator, to: .openLandscape)
        try await root.wait { root.titles.contains("Visit") }
        XCTAssertEqual(log.selectedVisit?.id, visit.id)

        harness.appState.navigationPath = [.site(site)]
        try await root.wait { log.entries.isEmpty }
        XCTAssertTrue(log.entries.isEmpty)
        XCTAssertNil(log.selectedVisit)
        XCTAssertEqual(log.expandedVisits, [])
    }

    func testExpandingRowsSelectsTheLastOne() async throws {
        let harness = NavigationHarness()
        defer { harness.cleanup() }
        harness.appState.enterDemoMode()
        let log = VisitorLogViewModel(
            appState: harness.appState, profileID: demo, site: demoSite(0).site, range: .preset(.today)
        )
        await log.load()
        let (one, two) = (log.entries[0].id, log.entries[1].id)
        log.toggle(one)
        log.toggle(two)
        XCTAssertEqual(log.expandedVisits, [one, two])
        XCTAssertEqual(log.selectedVisit?.id, two)
        log.toggle(two)
        XCTAssertNil(log.selectedVisit)
        XCTAssertEqual(log.expandedVisits, [one])
    }

    /// What iOS photographs for the app switcher: neither half shows a visitor.
    func testVisitDetailIsCoveredWhenInactive() async throws {
        let (harness, models, site) = await makeDemo()
        defer { harness.cleanup() }
        let route = AppRoute.visitorLog(site)
        harness.appState.navigationPath = [.site(site), route]
        let log = try XCTUnwrap(models.visitorLog(for: route))
        await log.load()
        log.select(log.entries[2].id)
        try await assertRoot(harness.appState, models, .openLandscape, .light, named: "covered", phase: .inactive)
    }

    // MARK: - Snapshots

    private func makeDemo() async -> (NavigationHarness, ScreenModels, SiteDestination) {
        let harness = NavigationHarness()
        harness.appState.enterDemoMode()
        let models = ScreenModels(appState: harness.appState, nowProvider: { Self.fixedNow })
        await models.overview.load()
        return (harness, models, demoSite(0))
    }

    /// The whole app in a window of its own, as the snapshot library ignores a safe area when it draws in a window. The
    /// bar at the outer edge of the iPhone Duo takes 84 pt of it, open in landscape and closed.
    private func assertRoot(
        _ appState: AppState, _ models: ScreenModels, _ pose: FoldSimulator.Pose, _ style: UIUserInterfaceStyle,
        named name: String, size: UIContentSizeCategory = .large, phase: ScenePhase = .active, locale: String = "en_US",
        testName: String = #function, line: UInt = #line, prepare: @MainActor (HostedRoot) async throws -> Void = { _ in }
    ) async throws {
        let simulator = FoldSimulator()
        let root = try HostedRoot(appState: appState, models: models, foldable: simulator)
        defer { root.close() }
        root.host.rootView = AnyView(FoldSimulatorView(
            simulator: simulator,
            content: RootNavigationView(appState: appState, models: models, commands: AppCommandCenter(), sheets: ScreenSheets())
                .environment(appState)
                .environment(\.scenePhase, phase)
                .environment(\.locale, Locale(identifier: locale))
                .environment(\.timeZone, TimeZone(secondsFromGMT: 0)!)
        ))
        root.window.overrideUserInterfaceStyle = style
        root.host.traitOverrides.preferredContentSizeCategory = size
        root.set(simulator, to: pose)
        root.useSafeArea(of: pose)
        try await Task.sleep(for: .milliseconds(800))
        try await prepare(root)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        format.preferredRange = .standard
        let picture = UIGraphicsImageRenderer(bounds: root.window.bounds, format: format).image { _ in
            root.window.drawHierarchy(in: root.window.bounds, afterScreenUpdates: true)
        }
        assertSnapshot(
            of: picture, as: .image(precision: 0.99, perceptualPrecision: 0.98), named: name, testName: testName, line: line
        )
    }

    /// What the pictures rely on: beside the bar the right half has 371.5 pt, the closed phone 382.
    func testTheOuterBarTakesItsWidthFromTheScreen() async throws {
        let simulator = FoldSimulator()
        let (harness, models, root) = try demoRoot(simulator)
        defer { root.close(); harness.cleanup() }
        harness.appState.navigationPath = [.site(demoSite(0))]
        let expected: [(pose: FoldSimulator.Pose, left: CGFloat, width: CGFloat)] = [(.openLandscape, 495.5, 371.5), (.closed, 0, 382)]
        for (pose, left, width) in expected {
            root.set(simulator, to: pose)
            root.useSafeArea(of: pose)
            try await root.wait { models.panes.isEmpty == (pose == .closed) }
            try await Task.sleep(for: .milliseconds(500))
            let areas = root.scrollViews.map { $0.convert($0.bounds.inset(by: $0.safeAreaInsets), to: nil) }
            XCTAssertTrue(
                areas.contains { abs($0.minX - left) < 1 && abs($0.width - width) < 1 && $0.height > 300 }, "\(pose): \(areas)"
            )
        }
    }

    private func assertAllScreens(locale: String, styles: [UIUserInterfaceStyle], testName: String = #function) async throws {
        let (harness, models, site) = await makeDemo()
        defer { harness.cleanup() }
        let appState = harness.appState
        func check(_ pose: FoldSimulator.Pose, _ name: String, prepare: @MainActor (HostedRoot) async throws -> Void = { _ in }) async throws {
            for style in styles {
                try await assertRoot(
                    appState, models, pose, style, named: style == .dark ? "\(name)-dark" : name, locale: locale,
                    testName: testName, prepare: prepare
                )
            }
        }
        appState.navigationPath = [.site(site)]
        let dashboard = models.dashboard(for: site)
        await dashboard.loadAll()
        try await check(.openLandscape, "sites")
        try await check(.closed, "closed")

        dashboard.range = .preset(.last7)
        await dashboard.loadAll()
        try await check(.onTable, "table")
        try await check(.openPortrait, "portrait")

        // Opened as with a finger, so that the row is marked, and scrolled to it.
        let section = try XCTUnwrap(dashboard.visibleMovers?.sections.first { $0.id == "pages.urls" })
        let row = try XCTUnwrap(section.previewRows.first).label
        try await check(.openLandscape, "report") { root in
            appState.navigationPath = [.site(site)]
            try await root.tap(row)
            try await root.wait { root.titles.contains(section.descriptor.title) && root.isMarked(row) }
            XCTAssertTrue(root.isMarked(row))
            XCTAssertEqual(appState.navigationPath, [.site(site), .report(site, descriptorID: section.descriptor.id)])
            let list = try XCTUnwrap(root.scrollViews.first { $0.convert($0.bounds, to: nil).minX < 100 && $0.bounds.height > 300 })
            list.contentOffset.y += try root.element(row).accessibilityFrame.minY - 200
            try await Task.sleep(for: .milliseconds(800))
        }

        let route = AppRoute.visitorLog(site)
        appState.navigationPath = [.site(site), route]
        let log = try XCTUnwrap(models.visitorLog(for: route))
        await log.load()
        log.select(log.entries[2].id)
        try await check(.openLandscape, "visits")
    }

    func testDuoLayout() async throws {
        try await assertAllScreens(locale: "en_US", styles: [.light, .dark])
    }

    /// In the German pass, see `SnapshotTests.testOverviewViewDemoModeGerman`.
    func testDuoLayoutGerman() async throws {
        try XCTSkipUnless(Bundle.main.preferredLocalizations.first == "de", "German pass only: run with -testLanguage de -testRegion CH")
        try await assertAllScreens(locale: "de_CH", styles: [.light])
    }

    func testDuoLayoutWithLargestText() async throws {
        let (harness, models, site) = await makeDemo()
        defer { harness.cleanup() }
        harness.appState.navigationPath = [.site(site)]
        await models.dashboard(for: site).loadAll()
        try await assertRoot(harness.appState, models, .openLandscape, .light, named: "site", size: .accessibilityExtraExtraLarge)
    }
}

extension HostedRoot {
    func set(_ simulator: FoldSimulator, to pose: FoldSimulator.Pose) {
        // One change, as from the system: the root follows the pose, not the window.
        simulator.pose = pose
        window.frame = CGRect(origin: .zero, size: pose.size)
        host.traitOverrides.horizontalSizeClass = pose == .closed ? .compact : .regular
        host.traitOverrides.verticalSizeClass = .regular
        window.layoutIfNeeded()
    }

    /// The simulator's own safe area is replaced by the one of the iPhone Duo.
    func useSafeArea(of pose: FoldSimulator.Pose) {
        let isUpright = pose == .openPortrait || pose == .onTable
        let own = window.safeAreaInsets
        host.additionalSafeAreaInsets = UIEdgeInsets(
            top: (isUpright ? 28 : 0) - own.top, left: -own.left, bottom: 34 - own.bottom, right: (isUpright ? 0 : 84) - own.right
        )
        window.layoutIfNeeded()
    }

    /// What VoiceOver finds, half by half.
    var elements: [NSObject] {
        AccessibilityTree.setOn(true)
        var seen: Set<ObjectIdentifier> = []
        func all(in object: NSObject) -> [NSObject] {
            guard seen.insert(ObjectIdentifier(object)).inserted else { return [] }
            if object.isAccessibilityElement { return [object] }
            let children = (object.accessibilityElements ?? []).compactMap { $0 as? NSObject }
            return (children.isEmpty ? (object as? UIView)?.subviews ?? [] : children).flatMap(all)
        }
        return all(in: window)
    }

    /// The button with this label, if it is there by now. The leading one when both halves have it: a site opened
    /// from the overview is in the second half, and moves to the first when one of its reports opens.
    func find(_ label: String) -> NSObject? {
        elements.filter { $0.accessibilityLabel == label && $0.accessibilityTraits.contains(.button) }
            .min { $0.accessibilityFrame.minX < $1.accessibilityFrame.minX }
    }

    /// The same, when it has to be there. `XCTUnwrap` fails the test even below `try?`, so wait with `find`.
    func element(_ label: String) throws -> NSObject {
        try XCTUnwrap(find(label), "no button \(label)")
    }

    func isMarked(_ label: String) -> Bool {
        find(label)?.accessibilityTraits.contains(.selected) == true
    }

    /// Presses it as VoiceOver does.
    func tap(_ label: String) async throws {
        try await wait { find(label) != nil }
        XCTAssertTrue(try element(label).accessibilityActivate(), label)
    }

    var scrollViews: [UIScrollView] {
        func all(in view: UIView) -> [UIScrollView] {
            ((view as? UIScrollView).map { [$0] } ?? []) + view.subviews.flatMap(all)
        }
        return all(in: window)
    }

    /// The first half's own; a stack brings none for its first screen.
    var backButton: UIBarButtonItem? {
        func bars(in view: UIView) -> [UINavigationBar] {
            ((view as? UINavigationBar).map { [$0] } ?? []) + view.subviews.flatMap(bars)
        }
        return bars(in: window).compactMap(\.topItem).flatMap { item in
            (item.leftBarButtonItems ?? []) + item.leadingItemGroups.flatMap(\.barButtonItems)
        }.first
    }
}

/// SwiftUI describes its views to accessibility only while something asks for it. This is the switch of a UI test; it
/// isn't public, but only used here.
enum AccessibilityTree {
    static func setOn(_ isOn: Bool) {
        guard let library = dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW),
              let symbol = dlsym(library, "_AXSSetAutomationEnabled")
        else { return }
        unsafeBitCast(symbol, to: (@convention(c) (Int32) -> Void).self)(isOn ? 1 : 0)
    }
}

extension UIBarButtonItem {
    @MainActor func press() {
        if let primaryAction {
            primaryAction.performWithSender(self, target: nil)
        } else if let action {
            UIApplication.shared.sendAction(action, to: target, from: self, for: nil)
        } else {
            (customView as? UIControl)?.sendActions(for: .primaryActionTriggered)
        }
    }
}
