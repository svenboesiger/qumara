import SwiftUI
import UIKit
import UjelangCore

/// The sentences that differ on the Mac: a mouse instead of a finger, and on the Alerts screen who shows notifications
/// and when checks run.
struct PlatformTexts: Sendable {
    let isMac: Bool

    static var current: PlatformTexts {
        #if targetEnvironment(macCatalyst)
        PlatformTexts(isMac: true)
        #else
        PlatformTexts(isMac: false)
        #endif
    }

    // MARK: - Mouse or finger

    var addFavourite: LocalizedStringKey {
        isMac ? "Right-click a site to add it to your favourites." : "Touch and hold a site to add it to your favourites."
    }

    var loadFailed: LocalizedStringKey {
        isMac ? "Couldn't load. Press ⌘R to retry." : "Couldn't load. Pull to retry."
    }

    /// A link opens in the Mac's own browser, which need not be Safari.
    var openPage: LocalizedStringKey {
        isMac ? "Open in Browser" : "Open in Safari"
    }

    var chooseServer: LocalizedStringKey {
        isMac ? "Click a server to show it on the Overview." : "Tap a server to show it on the Overview."
    }

    /// Below "Show sites in Spotlight".
    var spotlightFootnote: LocalizedStringKey {
        isMac ? "Only names are listed, on this Mac." : "Only names are listed, on this device."
    }

    /// Below "Start" in the wall display's sheet.
    var wallHint: LocalizedStringKey {
        isMac
            ? "Each site shows for \(WallRotation.pageSeconds) seconds. The screen stays on while the wall display is open. Click it, or press Escape, to close it."
            : "Each site shows for \(WallRotation.pageSeconds) seconds. The screen stays on while the wall display is open, so keep the device on power. Tap the screen to show the Close button."
    }

    /// Where Apple Intelligence is turned on.
    var turnOnAppleIntelligence: String {
        isMac
            ? String(localized: "Turn on Apple Intelligence in System Settings to ask questions.")
            : String(localized: "Turn on Apple Intelligence in Settings to ask questions.")
    }

    // MARK: - Alerts

    var notificationsDenied: LocalizedStringKey {
        isMac
            ? "Your settings are saved, but macOS won't show alerts or the weekly summary until you allow notifications for Qumara."
            : "Your settings are saved, but iOS won't show alerts or the weekly summary until you allow notifications for Qumara."
    }

    var openSettings: LocalizedStringKey {
        isMac ? "Open System Settings" : "Open iOS Settings"
    }

    /// Where notifications are allowed. On the Mac the app's own settings link leads nowhere.
    var settingsURL: URL? {
        isMac
            ? URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")
            : URL(string: UIApplication.openSettingsURLString)
    }

    var firstAlert: LocalizedStringKey {
        isMac
            ? "When you add your first alert, macOS asks whether Qumara may send you notifications."
            : "When you add your first alert, iOS asks whether Qumara may send you notifications."
    }

    var summaryDenied: LocalizedStringKey {
        isMac
            ? "macOS won't show it until you allow notifications for Qumara."
            : "iOS won't show it until you allow notifications for Qumara."
    }

    var weeklySummary: LocalizedStringKey {
        isMac
            ? "Last week's visits for each of your servers, with the top site and the biggest rise and fall. It comes with the first check after the chosen time; if no check runs within 3 days or before the week ends, that summary is left out."
            : "Last week's visits for each of your servers, with the top site and the biggest rise and fall. iOS decides the exact time; if no check runs within 3 days or before the week ends, that summary is left out."
    }

    var checks: LocalizedStringKey {
        isMac
            ? "On the Mac, Qumara checks every 30 minutes while it is open, and when you open it after a longer break. There are no checks while Qumara is closed or the Mac is asleep. Checks talk only to your own Matomo server; rules and notifications stay on this Mac, with no push server."
            : "iOS decides when background checks run, so alerts are approximate and can arrive late. Checks talk only to your own Matomo server; rules and notifications stay on this device, with no push server."
    }
}

private struct PlatformTextsKey: EnvironmentKey {
    static let defaultValue = PlatformTexts.current
}

extension EnvironmentValues {
    /// Replaced in tests, which run on iOS.
    var platformTexts: PlatformTexts {
        get { self[PlatformTextsKey.self] }
        set { self[PlatformTextsKey.self] = newValue }
    }
}
