import Foundation
import UjelangCore

/// The app's part of the user's own iCloud (`NSUbiquitousKeyValueStore`). `AppState` uses it only while sync is on, or
/// to remove the copy it made.
struct UbiquitousKeyValueStore: CloudKeyValueStore {
    /// Why the system says that something changed.
    enum Change {
        /// Another device's change has arrived: iCloud's answer.
        case content
        /// The first load, which is still in progress, or a reason this version doesn't know. No answer yet.
        case initial
        case tooLarge
        /// Another Apple Account, or none.
        case account

        init(_ notification: Notification) {
            switch notification.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int {
            case NSUbiquitousKeyValueStoreQuotaViolationChange: self = .tooLarge
            case NSUbiquitousKeyValueStoreAccountChange: self = .account
            case NSUbiquitousKeyValueStoreServerChange: self = .content
            default: self = .initial
            }
        }
    }

    func data(forKey key: String) -> Data? {
        NSUbiquitousKeyValueStore.default.data(forKey: key)
    }

    func set(_ data: Data?, forKey key: String) {
        if let data {
            NSUbiquitousKeyValueStore.default.set(data, forKey: key)
        } else {
            NSUbiquitousKeyValueStore.default.removeObject(forKey: key)
        }
    }

    /// Without it, changes of other devices are not announced.
    func start() {
        NSUbiquitousKeyValueStore.default.synchronize()
    }
}

/// The Apple Account that iCloud Drive uses. iCloud's key-value store itself doesn't say whose it is.
struct UbiquityAccount: CloudAccount {
    var identity: Data? {
        FileManager.default.ubiquityIdentityToken.flatMap {
            try? NSKeyedArchiver.archivedData(withRootObject: $0, requiringSecureCoding: false)
        }
    }

    /// The tokens are compared, as Apple asks for, and not their archives.
    func matches(_ identity: Data?) -> Bool {
        let current = FileManager.default.ubiquityIdentityToken
        guard let identity, let current else { return identity == nil && current == nil }
        guard let archive = try? NSKeyedUnarchiver(forReadingFrom: identity) else { return false }
        archive.requiresSecureCoding = false
        return current.isEqual(archive.decodeObject(forKey: NSKeyedArchiveRootObjectKey))
    }
}
