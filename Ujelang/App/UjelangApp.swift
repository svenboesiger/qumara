import SwiftUI
import UjelangCore
import UserNotifications
import WatchConnectivity

@main
struct UjelangApp: App {
    private enum RootSheet: String, Identifiable {
        case addServer
        case settings

        var id: String { rawValue }
    }

    @Environment(\.scenePhase) private var scenePhase
    @State private var appState: AppState
    @State private var models: ScreenModels
    @State private var commands = AppCommandCenter()
    @State private var sheets = ScreenSheets()
    @State private var activeSheet: RootSheet?
    @State private var latchedShowWelcome: Bool?
    @State private var overviewRefreshNonce: UInt = 0

    // Made once: a new one with each body would subscribe anew, and what is on its way to the main queue would be lost.
    private static let cloudChanges = NotificationCenter.default
        .publisher(for: NSUbiquitousKeyValueStore.didChangeExternallyNotification)
        .map(UbiquitousKeyValueStore.Change.init)
        .receive(on: DispatchQueue.main)
    private static let dayChanges = NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: DispatchQueue.main)

    init() {
        let appState = AppState()
        if WCSession.isSupported() {
            // Here, not in a view: the Watch can ask while the app is in the background.
            appState.connectWatch(WCSession.default).start()
        }
        appState.ratingPrompt = RatingPrompt(defaults: appState.defaults)
        _appState = State(initialValue: appState)
        _models = State(initialValue: ScreenModels(appState: appState))
        BackgroundAlerts.afterCheck = { appState.syncSearchIndex() }
        // Taps on traffic alert notifications open the site (M5.4).
        UNUserNotificationCenter.current().delegate = NotificationRouter.shared
        #if targetEnvironment(macCatalyst)
        MacSupport.start()
        appState.onChange = { MacSupport.alertsChanged() }
        #endif
    }

    private var shouldDisplayWelcome: Bool {
        if activeSheet != nil, let latchedShowWelcome {
            return latchedShowWelcome
        }
        return appState.shouldShowWelcome
    }

    var body: some Scene {
        WindowGroup {
            RootNavigationView(
                appState: appState,
                models: models,
                commands: commands,
                sheets: sheets,
                showsWelcome: shouldDisplayWelcome,
                overviewRefreshNonce: overviewRefreshNonce,
                onPresentSettings: { presentSheet(.settings) },
                onPresentAddServer: { presentSheet(.addServer) }
            )
            .environment(appState)
            .modifier(RatingPromptModifier(appState: appState) { Self.isPresentingSheet })
            .sheet(item: $activeSheet) { sheet in
                switch sheet {
                case .addServer:
                    NavigationStack {
                        ServerFormView()
                    }
                    .environment(appState)
                case .settings:
                    NavigationStack {
                        SettingsView()
                    }
                    .environment(appState)
                }
            }
            .onChange(of: activeSheet) { oldValue, newValue in
                if oldValue != nil && newValue == nil {
                    latchedShowWelcome = nil
                    overviewRefreshNonce &+= 1
                }
            }
            .onChange(of: commands.request) { _, request in
                // Not over another sheet, wherever that was opened.
                if request?.command == .showSettings, !Self.isPresentingSheet {
                    presentSheet(.settings)
                }
            }
            .onChange(of: shouldDisplayWelcome) { _, isWelcome in
                if isWelcome {
                    // The next server's overview starts anew.
                    models = ScreenModels(appState: appState)
                }
            }
            // `initial` covers a cold launch. The servers are loaded by then, see `AppState.init`.
            .onChange(of: scenePhase, initial: true) { oldPhase, phase in
                appState.activityChanged(isActive: phase == .active)
                if phase == .active {
                    // First: the link may lead to a server from another device.
                    appState.syncWithCloud()
                    // The Control Center button (N2.7).
                    openPendingRoute()
                } else if phase == .background, oldPhase != phase {
                    // Queue the next alert check, or cancel it in Demo Mode / without rules.
                    BackgroundAlerts.scheduleIfNeeded()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: PendingRouteStore.didSave)) { _ in
                openPendingRoute()
            }
            .onReceive(Self.cloudChanges) { change in
                appState.cloudChanged(change)
            }
            .onReceive(Self.dayChanges) { _ in
                appState.dayChanged()
            }
            #if targetEnvironment(macCatalyst)
            // The app stays open behind others, often for days.
            .onReceive(NotificationCenter.default.publisher(for: MacSupport.didResignActive)) { _ in
                appState.activityChanged(isActive: false)
            }
            .onReceive(NotificationCenter.default.publisher(for: MacSupport.didBecomeActive)) { _ in
                if appState.activityChanged(isActive: true) {
                    appState.syncWithCloud()
                    openPendingRoute()
                }
            }
            #endif
            .onOpenURL { url in
                openDeepLink(url)
            }
            // A site found in Spotlight (P1.5).
            .onContinueUserActivity(CoreSpotlightIndex.activityType) { activity in
                if appState.handleSpotlightActivity(activity) {
                    closeSheets()
                }
            }
            // "Open Site" from Siri or Shortcuts (M5.3); `initial` covers a cold launch.
            .onChange(of: IntentRouter.shared.pendingURL, initial: true) { _, _ in
                if let url = IntentRouter.shared.take() {
                    openDeepLink(url)
                }
            }
        }
        .commands {
            AppCommands(center: commands, isEnabled: !shouldDisplayWelcome)
        }
        .alertRefreshTask()
    }

    private static var isPresentingSheet: Bool {
        UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow?.rootViewController?.presentedViewController }
            .isEmpty == false
    }

    private func openDeepLink(_ url: URL) {
        if appState.handleDeepLink(url) {
            closeSheets()
        }
    }

    private func openPendingRoute() {
        if appState.openPendingRoute() {
            closeSheets()
        }
    }

    /// Only for a link that opened something: a dead one must not take what someone typed.
    private func closeSheets() {
        sheets.closeAll()
        activeSheet = nil
        latchedShowWelcome = nil
    }

    private func presentSheet(_ sheet: RootSheet) {
        if latchedShowWelcome == nil {
            latchedShowWelcome = appState.shouldShowWelcome
        }
        activeSheet = sheet
    }
}
