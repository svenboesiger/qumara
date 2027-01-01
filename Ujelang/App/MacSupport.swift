#if targetEnvironment(macCatalyst)
import SwiftUI
import UIKit
import UjelangCore

/// What the Mac needs beside the iPad's app: a smallest window, and alert checks while the app is open.
@MainActor
enum MacSupport {
    static let minimumWindowSize = CGSize(width: 900, height: 600)

    /// Switching between apps changes AppKit's state, not always UIKit's.
    static let didBecomeActive = Notification.Name("NSApplicationDidBecomeActiveNotification")
    static let didResignActive = Notification.Name("NSApplicationDidResignActiveNotification")

    private static let alertChecks = OpenAppAlertChecks(
        isNeeded: { BackgroundRefresher.shared().shouldSchedule() },
        check: { await BackgroundAlerts.check(refresher: .shared()) },
        lastCheck: LastAlertCheck(containerURL: UjelangIdentifiers.sharedContainerURL()),
        keepRunning: { isNeeded in
            if let activity { ProcessInfo.processInfo.endActivity(activity) }
            // With its window hidden, macOS slows an app's timers down (App Nap), and it may end one without a window.
            // The Mac itself may still sleep.
            activity = isNeeded
                ? ProcessInfo.processInfo.beginActivity(
                    options: .userInitiatedAllowingIdleSystemSleep, reason: "Checks traffic alerts every 30 minutes"
                )
                : nil
        }
    )

    private static var activity: (any NSObjectProtocol)?

    /// Once, at launch. Not tied to a window: the app stays open when its window is closed.
    static func start() {
        let center = NotificationCenter.default
        center.addObserver(forName: UIScene.willConnectNotification, object: nil, queue: .main) { notification in
            let scene = notification.object as? UIWindowScene
            MainActor.assumeIsolated {
                scene?.sizeRestrictions?.minimumSize = minimumWindowSize
            }
        }
        for name in [UIApplication.didBecomeActiveNotification, didBecomeActive] {
            center.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task { @MainActor in await alertChecks.checkIfDue() }
            }
        }
        Task { await alertChecks.run() }
    }

    static func alertsChanged() {
        alertChecks.needsChanged()
    }

    static func alertsTurnedOn() {
        Task { await alertChecks.turnedOn() }
    }
}

extension BackgroundAlerts {
    /// Nothing to schedule; the app only needs to know whether to keep running.
    @MainActor
    static func scheduleIfNeeded() {
        MacSupport.alertsChanged()
    }

    @MainActor
    static func turnedOn() {
        MacSupport.alertsTurnedOn()
    }
}

extension Scene {
    /// The Mac has no background refresh.
    func alertRefreshTask() -> some Scene { self }
}
#endif
