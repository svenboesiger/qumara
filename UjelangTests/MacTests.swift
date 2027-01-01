import SnapshotTesting
import SwiftUI
import UjelangCore
import UjelangDesign
import XCTest
@testable import Ujelang

/// What only the Mac version does. It has no tests of its own, so its parts are built for iOS, too, and run here.
@MainActor
final class MacTests: XCTestCase {
    /// A clock that stands still until the checks wait, and then jumps to the end of the wait.
    private final class Clock {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        var waits: [TimeInterval] = []
    }

    func testChecksRunOnActivationAtMostEveryHalfHour() async {
        let clock = Clock()
        let start = clock.now
        var isNeeded = false
        var checks: [TimeInterval] = []
        let sut = OpenAppAlertChecks(
            isNeeded: { isNeeded },
            check: { checks.append(clock.now.timeIntervalSince(start)) },
            now: { clock.now }
        )

        // Demo Mode, no alerts: nothing runs, and nothing counts as a check.
        await sut.checkIfDue()
        XCTAssertEqual(checks, [])
        isNeeded = true
        await sut.checkIfDue()
        XCTAssertEqual(checks, [0])

        // Coming back to the app again and again doesn't ask the server each time.
        for minute in [1.0, 10, 29] {
            clock.now = start + minute * 60
            await sut.checkIfDue()
        }
        XCTAssertEqual(checks, [0])
        clock.now = start + 30 * 60
        await sut.checkIfDue()
        XCTAssertEqual(checks, [0, 1800])

        // The Mac's clock was set back.
        clock.now = start
        await sut.checkIfDue()
        XCTAssertEqual(checks, [0, 1800, 0])
    }

    func testChecksGoOnWhileTheAppIsOpen() async {
        let clock = Clock()
        let start = clock.now
        var checks: [TimeInterval] = []
        var sut: OpenAppAlertChecks?
        sut = OpenAppAlertChecks(
            isNeeded: { true },
            check: { checks.append(clock.now.timeIntervalSince(start) / 60) },
            now: { clock.now },
            sleep: { seconds in
                clock.waits.append(seconds / 60)
                if clock.waits.count == 2 {
                    // Activated early in the wait: nothing to do. Then late, by a wait that overran.
                    clock.now += 600
                    await sut?.checkIfDue()
                    clock.now += 1500
                    await sut?.checkIfDue()
                    return
                }
                if clock.waits.count == 4 { throw CancellationError() }
                clock.now += seconds
            }
        )
        await sut?.run()
        XCTAssertEqual(checks, [0, 30, 65, 95])
        // Always until half an hour after the last check, not after the last look at the clock.
        XCTAssertEqual(clock.waits, [30, 30, 30, 30])
        sut = nil
    }

    func testChecksDoNotOverlap() async {
        var running = 0
        var most = 0
        var count = 0
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        let sut = OpenAppAlertChecks(
            isNeeded: { true },
            check: {
                count += 1
                running += 1
                most = max(most, running)
                now += 3600
                try? await Task.sleep(for: .milliseconds(50))
                running -= 1
            },
            now: { now }
        )
        async let first: Void = sut.checkIfDue()
        async let second: Void = sut.checkIfDue()
        _ = await (first, second)
        XCTAssertEqual(most, 1)
        XCTAssertEqual(count, 1)
    }

    /// The window of a Mac app behind another one stays "active" as a scene, but not in its traits.
    func testVisitorLogIsCoveredBehindOtherWindows() async throws {
        let harness = NavigationHarness()
        defer { harness.cleanup() }
        harness.appState.enterDemoMode()
        let dashboard = SiteDashboardViewModel(
            appState: harness.appState,
            destination: SiteDestination(profileID: DemoDataProvider.demoProfileID, site: DemoDataProvider.sites[0])
        )
        let log = dashboard.makeVisitorLogViewModel()
        await log.load()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(
            rootView: NavigationStack { VisitorLogView(viewModel: log) }
                .environment(harness.appState)
                .environment(\.scenePhase, .active)
        )
        window.rootViewController = host
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        // The colours of a strip above the middle: only the background when covered (and the bitmap's empty row ends).
        func colours() async throws -> Set<[UInt8]> {
            try await Task.sleep(for: .milliseconds(400))
            let strip = CGRect(x: 0, y: window.bounds.height * 0.25, width: window.bounds.width, height: 80)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.preferredRange = .standard
            let image = UIGraphicsImageRenderer(bounds: strip, format: format).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            let data = try XCTUnwrap(image.cgImage?.dataProvider?.data as Data?)
            return Set(stride(from: 0, to: data.count - 3, by: 4).map { data[$0 ..< $0 + 3].map { $0 } })
        }
        let open = try await colours()
        XCTAssertGreaterThan(open.count, 10)
        host.traitOverrides.activeAppearance = .inactive
        let covered = try await colours()
        XCTAssertLessThanOrEqual(covered.count, 2, "\(covered)")
        host.traitOverrides.activeAppearance = .active
        let reopened = try await colours()
        XCTAssertGreaterThan(reopened.count, 10)
    }

    /// A mouse can't swipe: rows that can be deleted have a menu, too.
    func testRowsThatCanBeDeletedHaveAMenu() async throws {
        let harness = NavigationHarness()
        defer { harness.cleanup() }
        let server = try harness.saveServer()
        try harness.appState.alertStore.saveRules([AlertRule(profileID: server.id, siteID: nil, kind: .spike(percent: 50))])
        let overview = OverviewViewModel(appState: harness.appState)
        _ = try overview.addGroup(named: "Kunden")
        let alerts = AlertsSettingsViewModel(appState: harness.appState, authorizer: DeniedAuthorizer(), onRulesChanged: {})
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        // How many rows of the first list have a menu at that height (0 top, 1 bottom) of the row.
        func menus(_ screen: some View, at height: CGFloat = 0.5) async throws -> Int {
            let window = UIWindow(windowScene: scene)
            window.rootViewController = UIHostingController(rootView: screen.environment(harness.appState))
            window.isHidden = false
            defer {
                window.isHidden = true
                window.rootViewController = nil
            }
            try await Task.sleep(for: .milliseconds(500))
            // A list answers for its rows. Other views with a menu are pickers.
            func lists(in view: UIView) -> [UICollectionView] {
                ((view as? UICollectionView).map { [$0] } ?? []) + view.subviews.flatMap(lists)
            }
            // A part of a row can have a menu of its own.
            func menus(in view: UIView) -> [UIContextMenuInteraction] {
                view.interactions.compactMap { $0 as? UIContextMenuInteraction } + view.subviews.flatMap(menus)
            }
            let list = try XCTUnwrap(lists(in: window).first)
            let ofTheList = list.interactions.compactMap { $0 as? UIContextMenuInteraction }
            return list.visibleCells.filter { cell in
                (ofTheList + menus(in: cell)).contains { menu in
                    // A text field has one that UIKit alone may ask.
                    guard let view = menu.view, !(view is UIButton), !(view is any UITextInput),
                          let delegate = menu.delegate, !"\(type(of: delegate))".contains("Text")
                    else { return false }
                    let row = CGPoint(x: cell.bounds.midX, y: cell.bounds.height * height)
                    let point = cell.convert(row, to: view)
                    return view.bounds.contains(point)
                        && delegate.contextMenuInteraction(menu, configurationForMenuAtLocation: point) != nil
                }
            }.count
        }
        let settings = try await menus(NavigationStack { SettingsView() })
        XCTAssertEqual(settings, 1, "server")
        for (isMac, count) in [(true, 1), (false, 0)] {
            let screen = NavigationStack { AlertsSettingsView(model: alerts) }.environment(\.platformTexts, PlatformTexts(isMac: isMac))
            let rules = try await menus(screen, at: 0.75)
            XCTAssertEqual(rules, count, isMac ? "alert" : "holding the stepper with a finger must keep counting")
        }
        let groups = try await menus(SiteGroupsSheet(viewModel: overview))
        XCTAssertEqual(groups, 1, "group")
    }

    func testTheLastCheckIsRememberedAfterQuitting() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ujelang-mac-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let clock = Clock()
        let start = clock.now
        var checks: [TimeInterval] = []
        func open() -> OpenAppAlertChecks {
            OpenAppAlertChecks(
                isNeeded: { true }, check: { checks.append(clock.now.timeIntervalSince(start) / 60) },
                lastCheck: LastAlertCheck(containerURL: folder), now: { clock.now }
            )
        }
        await open().checkIfDue()
        clock.now += 300
        await open().checkIfDue()
        XCTAssertEqual(checks, [0])
        clock.now += 1500
        await open().checkIfDue()
        XCTAssertEqual(checks, [0, 30])
        // A damaged file is no last check.
        try Data("x".utf8).write(to: folder.appendingPathComponent("last-alert-check.json"))
        await open().checkIfDue()
        XCTAssertEqual(checks, [0, 30, 30])
    }

    func testTurningAlertsOnChecksSoon() async {
        let clock = Clock()
        let start = clock.now
        var checks: [TimeInterval] = []
        var isNeeded = true
        let sut = OpenAppAlertChecks(
            isNeeded: { isNeeded },
            check: { checks.append(clock.now.timeIntervalSince(start)) },
            now: { clock.now },
            sleep: { clock.waits.append($0); clock.now += $0 }
        )
        await sut.turnedOn()
        XCTAssertEqual(checks, [0])
        // The weekly summary ten seconds after the first alert: not another request at once, but not half an hour later.
        clock.now += 10
        await sut.turnedOn()
        XCTAssertEqual(checks, [0, 60])
        XCTAssertEqual(clock.waits, [50])
        clock.now += 600
        await sut.turnedOn()
        XCTAssertEqual(checks, [0, 60, 660])
        // Turned off again in the meantime.
        isNeeded = false
        clock.now += 600
        await sut.turnedOn()
        XCTAssertEqual(checks, [0, 60, 660])
    }

    /// Only with something to check may the app keep the Mac from slowing it down.
    func testTheAppIsKeptRunningOnlyForAlerts() async {
        var isNeeded = false
        var states: [Bool] = []
        let sut = OpenAppAlertChecks(isNeeded: { isNeeded }, check: {}, keepRunning: { states.append($0) })
        await sut.checkIfDue()
        isNeeded = true
        await sut.turnedOn()
        isNeeded = false
        sut.needsChanged()
        XCTAssertEqual(states, [false, true, false])
    }

    /// Alerts are checked for every saved server, and Demo Mode pauses them.
    func testSwitchingTheServerOrDemoModeUpdatesWhetherTheAppIsKeptRunning() throws {
        let harness = NavigationHarness()
        defer { harness.cleanup() }
        let quiet = try harness.saveServer()
        let watched = try harness.saveServer()
        let appState = harness.appState
        try appState.alertStore.saveRules([AlertRule(profileID: watched.id, siteID: nil, kind: .noTraffic)])
        let refresher = BackgroundRefresher(
            profileRegistry: appState.profileRegistry, snapshotCache: appState.snapshotCache, tokenStore: appState.tokenStore,
            alertStore: appState.alertStore, apiClient: appState.apiClient
        )
        var states: [Bool] = []
        let checks = OpenAppAlertChecks(isNeeded: { refresher.shouldSchedule() }, check: {}, keepRunning: { states.append($0) })
        checks.needsChanged()
        XCTAssertEqual(states, [true])
        appState.onChange = { checks.needsChanged() }
        // The rules of every saved server are checked, so the one on show makes no difference.
        appState.selectProfile(quiet.id)
        XCTAssertEqual(states, [true])
        appState.selectProfile(watched.id)
        XCTAssertEqual(states, [true])
        appState.enterDemoMode()
        XCTAssertEqual(states, [true, false])
        appState.exitDemoMode()
        XCTAssertEqual(states, [true, false, true])
        try appState.deleteProfile(watched.id)
        XCTAssertEqual(states, [true, false, true, false])
    }

    /// The first alert and the summary say so when they are turned on; another alert doesn't.
    func testTheAlertsScreenTellsWhenAlertsAreTurnedOn() async throws {
        let harness = NavigationHarness()
        defer { harness.cleanup() }
        _ = try harness.saveServer()
        var turnedOn = 0
        let model = AlertsSettingsViewModel(
            appState: harness.appState, authorizer: DeniedAuthorizer(), onRulesChanged: {}, onTurnedOn: { turnedOn += 1 }
        )
        await model.addRule(siteID: nil, kind: .noTraffic)
        XCTAssertEqual(turnedOn, 1)
        await model.addRule(siteID: nil, kind: .record)
        XCTAssertEqual(turnedOn, 1)
        await model.setDigestEnabled(true)
        XCTAssertEqual(turnedOn, 2)
        await model.setDigestEnabled(false)
        XCTAssertEqual(turnedOn, 2)
    }

    /// No sentence of the Mac app names a finger. English here, German in the catalog.
    func testMacTextsAreAboutMouseAndKeyboard() throws {
        let mac = PlatformTexts(isMac: true)
        let phone = PlatformTexts(isMac: false)
        XCTAssertEqual(mac.addFavourite, "Right-click a site to add it to your favourites.")
        XCTAssertEqual(phone.addFavourite, "Touch and hold a site to add it to your favourites.")
        XCTAssertEqual(mac.loadFailed, "Couldn't load. Press ⌘R to retry.")
        XCTAssertEqual(phone.loadFailed, "Couldn't load. Pull to retry.")
        XCTAssertEqual(mac.chooseServer, "Click a server to show it on the Overview.")
        XCTAssertEqual(phone.chooseServer, "Tap a server to show it on the Overview.")
        XCTAssertTrue(WidgetNoFavouritesView.message(isMac: true).contains("Right-click"))
        XCTAssertTrue(WidgetNoFavouritesView.message(isMac: false).contains("Touch and hold"))
        let path = try XCTUnwrap(Bundle.main.path(forResource: "de", ofType: "lproj"))
        let german = try XCTUnwrap(Bundle(path: path))
        for key in [
            "Right-click a site to add it to your favourites.", "Couldn't load. Press ⌘R to retry.",
            "Click a server to show it on the Overview.",
        ] {
            XCTAssertNotEqual(german.localizedString(forKey: key, value: key, table: nil), key)
        }
    }

    func testAlertsScreenOnTheMac() async throws {
        try await assertAlertsScreen(locale: Locale(identifier: "en_US"))
    }

    /// Runs in the German pass, see `SnapshotTests.testOverviewViewDemoModeGerman`.
    func testAlertsScreenOnTheMacGerman() async throws {
        try XCTSkipUnless(
            Bundle.main.preferredLocalizations.first == "de",
            "German pass only: run with -testLanguage de -testRegion CH"
        )
        try await assertAlertsScreen(locale: Locale(identifier: "de_CH"))
    }

    private func assertAlertsScreen(locale: Locale, testName: String = #function) async throws {
        let harness = NavigationHarness()
        defer { harness.cleanup() }
        _ = try harness.saveServer()
        try harness.appState.alertStore.updateDigest { $0.isEnabled = true }
        let model = AlertsSettingsViewModel(appState: harness.appState, authorizer: DeniedAuthorizer(), onRulesChanged: {})
        await model.refreshPermissionState()
        let screen = NavigationStack { AlertsSettingsView(model: model) }
            .environment(\.platformTexts, PlatformTexts(isMac: true))
            .environment(\.locale, locale)
        assertSnapshot(
            of: screen,
            as: SnapshotTests.screenStrategy(traits: SnapshotTests.lightTraits, layout: .fixed(width: 700, height: 1600)),
            named: "denied", testName: testName
        )
    }
}

private struct DeniedAuthorizer: NotificationAuthorizing {
    func requestAuthorization() async -> Bool { false }
    func isDenied() async -> Bool { true }
}
