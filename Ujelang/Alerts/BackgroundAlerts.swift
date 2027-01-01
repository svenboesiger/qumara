import Foundation
import UjelangCore
import UserNotifications
import WidgetKit

/// Asks for and checks notification permission; abstracted for tests.
protocol NotificationAuthorizing: Sendable {
    func requestAuthorization() async -> Bool
    func isDenied() async -> Bool
}

struct SystemNotificationAuthorizer: NotificationAuthorizing {
    func requestAuthorization() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    func isDenied() async -> Bool {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
    }
}

/// Alert checks and local notifications (M5.4). What starts a check is in `BackgroundAlertTask.swift` (iOS) and
/// `MacSupport.swift`; nothing leaves the device except the usual Matomo requests to the user's own server.
enum BackgroundAlerts {
    /// Runs after every check, which may have saved a site list: Spotlight follows it (P1.5).
    @MainActor static var afterCheck: (@MainActor () -> Void)?

    static func check(refresher: BackgroundRefresher) async {
        let result = await refresher.run(post: post)
        if result.refreshed {
            WidgetCenter.shared.reloadAllTimelines()
        }
        await MainActor.run { afterCheck?() }
    }

    static func post(_ notification: AlertNotification) async {
        let content = UNMutableNotificationContent()
        content.title = notification.title
        content.body = notification.body
        content.sound = .default
        content.threadIdentifier = "traffic-alerts"
        content.userInfo = [NotificationRouter.deepLinkKey: notification.deepLinkURL.absoluteString]
        let request = UNNotificationRequest(identifier: notification.identifier, content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
    }
}

/// Opens the site or server a tapped notification is about, and shows notifications in the foreground.
final class NotificationRouter: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = NotificationRouter()
    static let deepLinkKey = "qumaraDeepLink"

    /// Not the `async` variant: that one replies to the system from a background thread, and UIKit then ends the app
    /// ("Call must be made on main thread").
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let url = (response.notification.request.content.userInfo[Self.deepLinkKey] as? String).flatMap(URL.init(string:))
        nonisolated(unsafe) let reply = completionHandler
        DispatchQueue.main.async {
            if let url {
                IntentRouter.shared.open(url)
            }
            reply()
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}
