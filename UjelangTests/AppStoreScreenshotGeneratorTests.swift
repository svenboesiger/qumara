import SwiftUI
import UIKit
import UjelangCore
import UjelangDesign
import WidgetKit
import XCTest
@testable import Ujelang

/// Generates deterministic App Store screenshots (iPhone 6.9" and iPad 13") from the bundled sample data when
/// `UJELANG_GENERATE_SCREENSHOTS=1` is set in the test runner environment. The language follows the test
/// process, so each language is its own run (see `scripts/screenshots.sh`).
///
/// The iPad pictures with the sidebar are made by a test of their own on the iPad simulator, as the sidebar is only
/// drawn right there; everything else is made on the iPhone one.
@MainActor
final class AppStoreScreenshotGeneratorTests: XCTestCase {
    nonisolated private static let fixedNow = ISO8601DateFormatter().date(from: "2026-12-17T12:00:00Z")!

    /// The app version the images are for. The sets of earlier versions stay beside it.
    nonisolated private static let version = "1.4"
    private static let isGerman = Bundle.main.preferredLocalizations.first == "de"
    private static let locale = Locale(identifier: isGerman ? "de_DE" : "en_US")

    /// The pictures are drawn in UTC, see `render`.
    private static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    private static let outputRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("docs/app-store/screenshots/\(version)/\(isGerman ? "de" : "en")")

    private struct DeviceSpec {
        let folder: String
        let logicalSize: CGSize
        let scale: CGFloat
        let safeTop: CGFloat
        let safeBottom: CGFloat
        let isPad: Bool
    }

    private static let iPhone = DeviceSpec(
        folder: "iphone-6.9",
        logicalSize: CGSize(width: 440, height: 956),
        scale: 3.0,
        safeTop: 59,
        safeBottom: 34,
        isPad: false
    )
    private static let iPad = DeviceSpec(
        folder: "ipad-13",
        logicalSize: CGSize(width: 1032, height: 1376),
        scale: 2.0,
        safeTop: 24,
        safeBottom: 20,
        isPad: true
    )

    private static func skipUnlessRequested(on idiom: UIUserInterfaceIdiom) throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["UJELANG_GENERATE_SCREENSHOTS"] == "1",
            "Set UJELANG_GENERATE_SCREENSHOTS=1 to regenerate App Store screenshots."
        )
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == idiom, "Made on the other simulator, see scripts/screenshots.sh")
    }

    private func makeDemoAppState(in dir: URL) -> AppState {
        let appState = AppState(
            profileRegistry: ProfileRegistry(containerURL: dir),
            snapshotCache: SnapshotCache(containerURL: dir),
            tokenStore: InMemoryTokenStore(),
            apiClient: MatomoAPIClient(),
            sitePreferencesStore: SitePreferencesStore(containerURL: dir),
            assistant: StubAssistant(), searchIndex: RecordingSearchIndex(), defaults: nil,
            reloadWidgets: {},
            appVersionProvider: { Self.version }
        )
        appState.enterDemoMode()
        return appState
    }

    // MARK: - iPad with the sidebar

    /// The screens that the app shows beside its sidebar, drawn by the app's own root view.
    func testGenerateSidebarScreenshotsIfRequested() async throws {
        try Self.skipUnlessRequested(on: .pad)
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ujelang-appstore-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let appState = makeDemoAppState(in: dir)
        let folder = Self.outputRoot.appendingPathComponent(Self.iPad.folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let site = SiteDestination(profileID: DemoDataProvider.demoProfileID, site: DemoDataProvider.sites[0])

        /// Every picture starts with new models. `load` gets them, and the site's dashboard with its range set.
        func save(
            _ name: String, path: [AppRoute], preset: DatePreset = .today, scrolledBy offset: CGFloat = 0,
            phase: ScenePhase = .active,
            load: (ScreenModels, SiteDashboardViewModel) async throws -> Void = { _, _ in }
        ) async throws {
            appState.navigationPath = path
            defer { appState.navigationPath = [] }
            let models = ScreenModels(appState: appState, nowProvider: { Self.fixedNow })
            await models.overview.load()
            if !path.isEmpty {
                let dashboard = models.dashboard(for: site)
                dashboard.range = .preset(preset)
                await dashboard.loadAll()
                dashboard.hideYearInReviewCard()
                try await load(models, dashboard)
            }
            let root = RootNavigationView(appState: appState, models: models, commands: AppCommandCenter(), sheets: ScreenSheets())
            try await render(
                root.environment(appState).environment(\.scenePhase, phase), device: Self.iPad, scrolledBy: offset,
                to: folder.appendingPathComponent("\(name).png")
            )
        }

        try await save("01-overview", path: [])
        // With the live visitor count, like the iPhone's picture.
        try await save("02-dashboard", path: [.site(site)])
        // The whole card is in the picture without scrolling.
        try await save("03-what-changed", path: [.site(site)], preset: .last7, load: { _, dashboard in
            XCTAssertNotNil(dashboard.visibleMovers)
        })
        // The first visit has every identifier, the third several steps and a goal.
        let visits = DemoDataProvider.visitLog(siteID: site.site.id, range: .preset(.today), now: Self.fixedNow)
        try await save("04-visitor-log", path: [.site(site), .visitorLog(site)], load: { models, _ in
            let log = try XCTUnwrap(models.visitorLog(for: .visitorLog(site)))
            await log.load()
            for visit in [visits[0], visits[2]] { log.toggle(visit.id) }
        })
        try await save("05-ai-traffic", path: [.site(site)], scrolledBy: 985, load: { _, dashboard in
            XCTAssertNotNil(dashboard.visibleAIAssistants)
        })
        // The countries of the last 7 days on the map, with their list below it.
        try await save("09-map", path: [.site(site), .visitorMap(site)], preset: .last7, load: { models, _ in
            try await XCTUnwrap(models.visitorMap(for: .visitorMap(site))).load()
        })
    }

    // MARK: - iPhone, and the iPad screens without the sidebar

    func testGenerateAppStoreScreenshotsIfRequested() async throws {
        try Self.skipUnlessRequested(on: .phone)
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ujelang-appstore-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let appState = makeDemoAppState(in: dir)
        let alertsAppState = try makeAlertsAppState(in: dir.appendingPathComponent("alerts"))

        for device in [Self.iPhone, Self.iPad] {
            let folder = Self.outputRoot.appendingPathComponent(device.folder)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            func save(_ name: String, scrolledBy offset: CGFloat = 0, phase: ScenePhase = .active, _ view: some View) async throws {
                try await render(view.environment(\.scenePhase, phase), device: device, scrolledBy: offset, to: folder.appendingPathComponent("\(name).png"))
            }

            if !device.isPad {
                let overview = OverviewViewModel(appState: appState, period: .today, nowProvider: { Self.fixedNow })
                await overview.load()
                try await save("01-overview", NavigationStack { OverviewView(viewModel: overview) }.environment(appState))

                let today = await dashboard(appState, preset: .today)
                // With the live visitor count: its German text is no longer cut off.
                try await save("02-dashboard", NavigationStack { SiteDashboardView(viewModel: today) }.environment(appState))

                // Scrolled so that the card is whole, below the key figures.
                let week = await dashboard(appState, preset: .last7)
                XCTAssertNotNil(week.visibleMovers)
                try await save(
                    "03-what-changed",
                    scrolledBy: 478,
                    NavigationStack { SiteDashboardView(viewModel: week) }.environment(appState)
                )

                // The first visit has every identifier, the third several steps and a goal.
                let visits = DemoDataProvider.visitLog(siteID: DemoDataProvider.sites[0].id, range: .preset(.today), now: Self.fixedNow)
                let log = today.makeVisitorLogViewModel()
                await log.load()
                for visit in [visits[0], visits[2]] { log.toggle(visit.id) }
                try await save(
                    "04-visitor-log",
                    NavigationStack { VisitorLogView(viewModel: log) }
                        .environment(appState)
                )

                XCTAssertNotNil(today.visibleAIAssistants)
                try await save(
                    "05-ai-traffic",
                    scrolledBy: 1490,
                    NavigationStack { SiteDashboardView(viewModel: today) }.environment(appState)
                )
            }

            let alerts = AlertsSettingsViewModel(appState: alertsAppState, authorizer: StubAuthorizer(), onRulesChanged: {})
            try await save("06-alerts", NavigationStack { AlertsSettingsView(model: alerts) })

            try await save(
                "07-widgets",
                WidgetShowcaseCanvas(
                    siteEntry: WidgetDataLoader.demoSiteEntry(includeTopPages: true, now: Self.fixedNow),
                    topSitesEntry: WidgetDataLoader.demoTopSitesEntry(now: Self.fixedNow),
                    isPad: device.isPad,
                    isGerman: Self.isGerman
                )
            )

            try await save(
                "08-welcome",
                NavigationStack { WelcomeView().toolbar(.hidden, for: .navigationBar) }.environment(appState)
            )

            if !device.isPad {
                // The countries of the last 7 days on the map, with their list below it.
                let map = VisitorMapViewModel(
                    appState: appState, profileID: DemoDataProvider.demoProfileID, site: DemoDataProvider.sites[0],
                    range: .preset(.last7), nowProvider: { Self.fixedNow }
                )
                await map.load()
                try await save("09-map", NavigationStack { VisitorMapView(viewModel: map) }.environment(appState))
            }

            // The wall display with its first site, upright like the other pictures. Its clock stands still, and it
            // is dark whatever the window is set to.
            let wall = WallDisplayViewModel(
                appState: appState, profileID: DemoDataProvider.demoProfileID, settings: WallSettings(),
                idleTimer: RecordingIdleTimer(), calendar: Self.utcCalendar, nowProvider: { Self.fixedNow },
                sleep: { _ in throw CancellationError() }
            )
            await wall.run()
            try await save("10-wall", WallDisplayView(model: wall))
        }
    }

    private func dashboard(_ appState: AppState, preset: DatePreset) async -> SiteDashboardViewModel {
        let model = SiteDashboardViewModel(
            appState: appState,
            destination: SiteDestination(profileID: DemoDataProvider.demoProfileID, site: DemoDataProvider.sites[0]),
            preset: preset,
            nowProvider: { Self.fixedNow }
        )
        await model.loadAll()
        // Only there from 15 December to 31 January; the pictures stay in the store longer.
        model.hideYearInReviewCard()
        return model
    }

    /// Alerts can't be set up in Demo Mode, so this screen gets a made-up server with the sample sites, one alert
    /// of every kind and the weekly summary. Nothing connects to it.
    private func makeAlertsAppState(in dir: URL) throws -> AppState {
        let registry = ProfileRegistry(containerURL: dir)
        let cache = SnapshotCache(containerURL: dir)
        let store = AlertStore(containerURL: dir)
        let profile = ServerProfile(
            id: UUID(),
            name: "Alpenblog Server",
            baseURL: URL(string: "https://stats.example.com")!,
            authStyle: .postBody,
            allowInsecureHTTP: false,
            createdAt: Self.fixedNow
        )
        _ = try registry.upsert(profile, activate: true)
        try cache.saveSites(DemoDataProvider.sites, for: profile.id)
        let sites = DemoDataProvider.sites
        try store.saveRules([
            AlertRule(profileID: profile.id, siteID: sites[0].id, kind: .spike(percent: 50)),
            AlertRule(profileID: profile.id, siteID: nil, kind: .drop(percent: 40)),
            AlertRule(profileID: profile.id, siteID: nil, kind: .noTraffic),
            AlertRule(profileID: profile.id, siteID: sites[1].id, kind: .record),
            AlertRule(profileID: profile.id, siteID: sites[0].id, kind: .goalConversions(goalID: 2), goalName: "Newsletter"),
        ])
        try store.updateDigest { $0.isEnabled = true }
        return AppState(
            profileRegistry: registry,
            snapshotCache: cache,
            tokenStore: InMemoryTokenStore(),
            alertStore: store,
            sitePreferencesStore: SitePreferencesStore(containerURL: dir),
            assistant: StubAssistant(), searchIndex: RecordingSearchIndex(), defaults: nil,
            reloadWidgets: {},
            appVersionProvider: { Self.version }
        )
    }

    /// Draws the view in a window of the device's size, so that a screen can be scrolled before it is captured,
    /// and saves it as an opaque 8-bit sRGB PNG.
    private func render(
        _ view: some View, device: DeviceSpec, scrolledBy offset: CGFloat, to url: URL
    ) async throws {
        var image = try await draw(view, device: device, scrolledBy: offset, name: url.lastPathComponent)
        if UIDevice.current.userInterfaceIdiom == .pad {
            // Traces stay in a window however long it is open, mostly in the first one after the launch.
            for _ in 0 ..< 4 where Self.hasTracesBesideTheSidebar(image) {
                image = try await draw(view, device: device, scrolledBy: offset, name: url.lastPathComponent)
            }
            XCTAssertFalse(Self.hasTracesBesideTheSidebar(image), "traces beside the sidebar in \(url.lastPathComponent)")
        }
        try XCTUnwrap(image.pngData()).write(to: url, options: .atomic)
    }

    private func draw(
        _ view: some View, device: DeviceSpec, scrolledBy offset: CGFloat, name: String
    ) async throws -> UIImage {
        let hasSidebar = UIDevice.current.userInterfaceIdiom == .pad
        // The sidebar's glass needs a while to settle.
        let settling = Duration.seconds(hasSidebar ? 4 : 1.5)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let frame = CGRect(origin: .zero, size: device.logicalSize)
        let window = UIWindow(windowScene: scene)
        window.frame = frame
        window.overrideUserInterfaceStyle = .light
        window.traitOverrides.preferredContentSizeCategory = .large
        window.traitOverrides.displayScale = device.scale
        window.traitOverrides.horizontalSizeClass = device.isPad ? .regular : .compact
        window.traitOverrides.verticalSizeClass = .regular

        let controller = UIHostingController(
            rootView: view
                .environment(\.locale, Self.locale)
                .environment(\.timeZone, TimeZone(secondsFromGMT: 0)!)
        )
        window.rootViewController = controller
        if hasSidebar {
            // Not key: the simulator's keyboard would put a focus ring on the selected site.
            window.isHidden = false
        } else {
            window.makeKeyAndVisible()
        }
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        window.layoutIfNeeded()
        // The simulator's own safe area is replaced by the one of the device in the picture.
        let own = window.safeAreaInsets
        controller.additionalSafeAreaInsets = UIEdgeInsets(
            top: device.safeTop - own.top, left: 0, bottom: device.safeBottom - own.bottom, right: 0
        )
        try await Task.sleep(for: settling)

        if offset > 0 {
            let scrollView = try XCTUnwrap(Self.tallestScrollView(in: window), "nothing to scroll for \(name)")
            let top = -scrollView.adjustedContentInset.top
            let bottom = scrollView.contentSize.height + scrollView.adjustedContentInset.bottom - scrollView.bounds.height
            scrollView.showsVerticalScrollIndicator = false
            scrollView.contentOffset.y = min(top + offset, bottom)
            try await Task.sleep(for: hasSidebar ? settling : .seconds(1))
        }

        let format = UIGraphicsImageRendererFormat()
        format.scale = device.scale
        format.opaque = true
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: device.logicalSize, format: format).image { context in
            UIColor(SwissTheme.canvas).setFill()
            context.fill(frame)
            window.drawHierarchy(in: frame, afterScreenUpdates: true)
        }
    }

    /// The sidebar's glass can show faint copies of the cards beside it. The gap between the two has soft shadows only: a clean one changes by at most
    /// 4 of 255 levels from one point to the next.
    private static func hasTracesBesideTheSidebar(_ image: UIImage) -> Bool {
        let gap = CGRect(x: 354, y: 60, width: 8, height: 1250)
        let width = Int(gap.width), height = Int(gap.height)
        var levels = [UInt8](repeating: 0, count: width * height)
        let isDrawn = levels.withUnsafeMutableBytes { buffer in
            guard let picture = image.cgImage?.cropping(to: gap.applying(CGAffineTransform(scaleX: image.scale, y: image.scale))),
                  let context = CGContext(
                      data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
                  )
            else { return false }
            context.interpolationQuality = .none
            context.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return !isDrawn || (width ..< levels.count).contains { abs(Int(levels[$0]) - Int(levels[$0 - width])) > 4 }
    }

    /// Without lists: the sidebar is one, and its content may be the taller one.
    private static func tallestScrollView(in view: UIView) -> UIScrollView? {
        var found = view.subviews.compactMap { tallestScrollView(in: $0) }
        if let scrollView = view as? UIScrollView, !(view is UICollectionView) { found.append(scrollView) }
        return found.max { $0.contentSize.height < $1.contentSize.height }
    }
}

private struct WidgetShowcaseCanvas: View {
    let siteEntry: SiteWidgetEntryData
    let topSitesEntry: TopSitesWidgetEntryData
    let isPad: Bool
    let isGerman: Bool

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 235.0 / 255.0, green: 240.0 / 255.0, blue: 248.0 / 255.0),
                    Color(red: 246.0 / 255.0, green: 247.0 / 255.0, blue: 249.0 / 255.0),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            RadialGradient(
                colors: [
                    SwissTheme.cobalt.opacity(0.10),
                    Color.clear,
                ],
                center: .topLeading,
                startRadius: 20,
                endRadius: 340
            )
            .ignoresSafeArea()

            RadialGradient(
                colors: [
                    SwissTheme.mint.opacity(0.10),
                    Color.clear,
                ],
                center: .bottomTrailing,
                startRadius: 20,
                endRadius: 340
            )
            .ignoresSafeArea()

            VStack {
                HStack {
                    Spacer()
                    SwissDotMatrixMotif(dotSize: 7, spacing: 5, onDark: false)
                        .opacity(0.32)
                        .padding(.top, isPad ? 36 : 24)
                        .padding(.trailing, isPad ? 40 : 24)
                }
                Spacer()
            }

            VStack(spacing: isPad ? 32 : 22) {
                VStack(spacing: 8) {
                    SwissKicker("QUMARA · WIDGETKIT", size: 11, tracking: 1.0)
                    Text(verbatim: isGerman ? "Widgets auf einen Blick" : "Home & Lock Screen Widgets")
                        .font(isPad ? .largeTitle.bold() : .title2.bold())
                        .tracking(-0.4)
                        .foregroundStyle(SwissTheme.inkPrimary)
                    Text(verbatim: isGerman ? "Deine Zahlen in jeder Widget-Größe, auch offline" : "Live & offline snapshots across all widget sizes")
                        .font(isPad ? .title3 : .subheadline)
                        .foregroundStyle(SwissTheme.inkSecondary)
                }
                .padding(.top, isPad ? 48 : 24)

                if isPad {
                    HStack(spacing: 24) {
                        widgetCard(width: 170, height: 170) {
                            SiteKPIWidgetView(entry: siteEntry, familyOverride: .systemSmall)
                        }
                        widgetCard(width: 364, height: 170) {
                            TopSitesWidgetView(entry: topSitesEntry)
                        }
                    }

                    HStack(spacing: 24) {
                        widgetCard(width: 364, height: 170) {
                            SiteDetailWidgetView(entry: siteEntry)
                        }
                        VStack(spacing: 16) {
                            widgetCard(width: 184, height: 80) {
                                SiteKPIWidgetView(entry: siteEntry, familyOverride: .accessoryRectangular)
                                    .padding(10)
                            }
                            widgetCard(width: 240, height: 36) {
                                SiteKPIWidgetView(entry: siteEntry, familyOverride: .accessoryInline)
                                    .padding(.horizontal, 12)
                            }
                        }
                    }
                } else {
                    widgetCard(width: 364, height: 170) {
                        SiteDetailWidgetView(entry: siteEntry)
                    }

                    widgetCard(width: 364, height: 170) {
                        TopSitesWidgetView(entry: topSitesEntry)
                    }

                    HStack(spacing: 16) {
                        widgetCard(width: 170, height: 170) {
                            SiteKPIWidgetView(entry: siteEntry, familyOverride: .systemSmall)
                        }

                        widgetCard(width: 178, height: 92) {
                            SiteKPIWidgetView(entry: siteEntry, familyOverride: .accessoryRectangular)
                                .padding(10)
                        }
                    }

                    widgetCard(width: 260, height: 36) {
                        SiteKPIWidgetView(entry: siteEntry, familyOverride: .accessoryInline)
                            .padding(.horizontal, 14)
                    }
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 24)
        }
    }

    @ViewBuilder
    private func widgetCard<Content: View>(
        width: CGFloat,
        height: CGFloat,
        @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .frame(width: width, height: height)
            .background(SwissTheme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(SwissTheme.border, lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.06), radius: 14, y: 6)
    }
}
