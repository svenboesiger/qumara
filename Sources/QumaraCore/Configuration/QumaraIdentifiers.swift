import Foundation

/// Canonical bundle, App Group, Keychain, and URL scheme identifiers for Qumara.
///
/// "ujelang" was the code name of the app. It stays in these values: installed apps find their servers, tokens,
/// widgets and settings by them, and the bundle identifier of a published app can't change.
public enum QumaraIdentifiers: Sendable {
    public static let appBundleID = "com.mejatto.ujelang"
    public static let widgetBundleID = "com.mejatto.ujelang.widget"
    public static let testsBundleID = "com.mejatto.ujelang.tests"
    #if os(watchOS)
    // The Watch keeps its own files and tokens; they have to match QumaraWatch's entitlements.
    public static let appGroupID = "group.com.mejatto.ujelang.watch"
    public static let sharedKeychainGroupSuffix = "com.mejatto.ujelang.watch.shared"
    #else
    public static let appGroupID = "group.com.mejatto.ujelang"
    public static let sharedKeychainGroupSuffix = "com.mejatto.ujelang.shared"
    #endif
    public static let keychainService = "com.mejatto.ujelang.tokens"
    public static let urlScheme = "qumara"

    /// Team prefix the app and widget were signed with when the Info.plist does not say
    /// (unit tests, ad-hoc signing).
    public static let defaultTeamPrefix = "K22H79HM8T"
    /// Info.plist key holding `$(AppIdentifierPrefix)` in both targets.
    public static let teamPrefixInfoKey = "QumaraAppIdentifierPrefix"

    /// The signing team prefix from `bundle`'s Info.plist (`QumaraAppIdentifierPrefix`, without the trailing
    /// dot), or `defaultTeamPrefix` when the key is missing, empty or unexpanded.
    public static func teamPrefix(bundle: Bundle = .main) -> String {
        teamPrefix(infoValue: bundle.object(forInfoDictionaryKey: teamPrefixInfoKey) as? String)
    }

    static func teamPrefix(infoValue: String?) -> String {
        let trimmed = (infoValue ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !trimmed.isEmpty, !trimmed.contains("$") else {
            return defaultTeamPrefix
        }
        return trimmed
    }

    /// The shared App Group container, falling back to Application Support/Qumara where the App Group
    /// is unavailable (unit tests).
    public static func sharedContainerURL(fileManager: FileManager = .default) -> URL {
        if let groupURL = fileManager.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) {
            return groupURL
        }
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        return appSupport.appendingPathComponent("Qumara", isDirectory: true)
    }

    /// Builds the shared Keychain Access Group identifier from a team prefix.
    public static func keychainAccessGroup(teamPrefix: String) -> String {
        let trimmed = teamPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return sharedKeychainGroupSuffix
        }
        let normalizedPrefix = trimmed.hasSuffix(".") ? trimmed : "\(trimmed)."
        return "\(normalizedPrefix)\(sharedKeychainGroupSuffix)"
    }
}
