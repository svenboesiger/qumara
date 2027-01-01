import Foundation
import Security

/// Errors raised by `TokenStore` implementations when persisting or reading credentials.
public enum TokenStoreError: Error, Equatable, Sendable {
    case invalidTokenEncoding
    case unexpectedData
    case unhandledStatus(OSStatus)
}

/// Persists and retrieves Matomo `token_auth` secrets keyed by server profile ID.
public protocol TokenStore: Sendable {
    func save(token: String, for profileID: UUID) throws
    func loadToken(for profileID: UUID) throws -> String?
    /// Only this device's own; see `removeSyncedToken`.
    func deleteToken(for profileID: UUID) throws

    /// Saves the token together with the address it is for.
    func save(token: String, for profile: ServerProfile) throws
    /// The same, but not to iCloud Keychain, whatever the sync setting says. `moveToken` makes up for it.
    func saveHere(token: String, for profile: ServerProfile) throws
    /// The token for a request to this server, as the caller has it: never one that was saved for another address.
    /// The server can be edited here or on another device while a screen is open.
    func loadToken(for profile: ServerProfile) throws -> String?
    /// Gives a token saved before 1.2 the address it was used for. Call it while `profile` still has that address.
    func bindToken(to profile: ServerProfile) throws
    /// Gives the token the form that `ProfileRegistryState.isCloudSyncEnabled` asks for. It can be read all the while.
    /// Call it when the server's address is settled.
    /// - Parameter addressDate: when the server was last changed, on whichever device; `nil` if unknown.
    func moveToken(for profile: ServerProfile, addressDate: Date?) throws
    /// When the token that `loadToken` returns was saved, here or on another device.
    func tokenDate(for profileID: UUID) -> Date?
    /// Whether iCloud Keychain has a token of the server. `false` when that can't be found out.
    func hasSyncedToken(for profileID: UUID) -> Bool
    /// Deletes the token in iCloud Keychain, so for every device. This one keeps one of its own as long as it has the
    /// server. Turn sync off first, or be certain that the server is deleted everywhere.
    func removeSyncedToken(for profileID: UUID) throws
    /// The servers that have a token here and are not among the `known` ones. Only the Watch's store says so
    /// (`KeychainTokenStore.watch`): its servers all come from the iPhone, so what is left of others can go.
    func unknownProfileIDs(known: Set<UUID>) throws -> [UUID]
}

extension TokenStore {
    public func save(token: String, for profile: ServerProfile) throws { try save(token: token, for: profile.id) }
    public func saveHere(token: String, for profile: ServerProfile) throws { try save(token: token, for: profile) }
    public func loadToken(for profile: ServerProfile) throws -> String? { try loadToken(for: profile.id) }
    public func bindToken(to profile: ServerProfile) throws {}
    public func moveToken(for profile: ServerProfile, addressDate: Date?) throws {}
    public func tokenDate(for profileID: UUID) -> Date? { nil }
    public func hasSyncedToken(for profileID: UUID) -> Bool { false }
    public func removeSyncedToken(for profileID: UUID) throws {}
    public func unknownProfileIDs(known: Set<UUID>) throws -> [UUID] { [] }
}

extension URL {
    /// Scheme, host and port. A token may only be sent to the origin it was saved for.
    public var serverOrigin: String {
        let scheme = scheme?.lowercased() ?? ""
        let port = port ?? (scheme == "https" ? 443 : scheme == "http" ? 80 : nil)
        return "\(scheme)://\(host(percentEncoded: false)?.lowercased() ?? ""):\(port.map(String.init) ?? "")"
    }
}

extension ServerProfile {
    /// Whether the server and its token may go to iCloud. One with a user name or password in its address stays on this
    /// device.
    public var canSync: Bool { baseURL.hasNoCredentials }
}

extension URL {
    fileprivate var hasNoCredentials: Bool {
        guard let parts = URLComponents(url: self, resolvingAgainstBaseURL: false) else { return false }
        return parts.user == nil && parts.password == nil
    }
}

/// Thread-safe in-memory `TokenStore` for tests and ephemeral sessions.
public final class InMemoryTokenStore: TokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [UUID: TokenItem] = [:]

    public init() {}

    public func save(token: String, for profileID: UUID) throws {
        lock.withLock { items[profileID] = TokenItem(token: token, origin: nil, savedAt: Date()) }
    }

    public func save(token: String, for profile: ServerProfile) throws {
        lock.withLock {
            items[profile.id] = TokenItem(token: token, origin: profile.baseURL.serverOrigin, savedAt: Date())
        }
    }

    public func loadToken(for profileID: UUID) throws -> String? {
        lock.withLock { items[profileID]?.token }
    }

    public func loadToken(for profile: ServerProfile) throws -> String? {
        lock.withLock { items[profile.id].flatMap { $0.fits(profile.baseURL.serverOrigin) ? $0.token : nil } }
    }

    public func deleteToken(for profileID: UUID) throws {
        lock.withLock { items[profileID] = nil }
    }

    public func tokenDate(for profileID: UUID) -> Date? {
        lock.withLock { items[profileID]?.savedAt }
    }
}

extension TokenItem {
    /// One without an address was saved on this device before 1.2, for the address its server has here.
    fileprivate func fits(_ origin: String) -> Bool { self.origin == nil || self.origin == origin }
}

/// Keychain-backed `TokenStore` sharing credentials across the app and WidgetKit extension.
///
/// A token has one of two forms: an item of this device, or one that iCloud Keychain brings to the user's other
/// devices. Reading finds both, the device's own first. Saving uses the form the sync setting asks for.
public struct KeychainTokenStore: TokenStore {
    public let service: String
    private let items: any TokenItems
    private let isSyncing: @Sendable () -> Bool
    private let address: @Sendable (UUID) -> URL?
    private var isWatch = false

    public init(service: String = UjelangIdentifiers.keychainService, accessGroup: String? = nil, synchronizable: Bool = false) {
        self.service = service
        items = KeychainItems(service: service, accessGroup: accessGroup)
        isSyncing = { synchronizable }
        address = { _ in nil }
    }

    /// Follows the servers in the container: the form is the one the sync setting asks for, and a token that was saved
    /// for another address than its server has now is not returned. With sync, address and token arrive separately.
    public init(service: String, accessGroup: String?, containerURL: URL) {
        self.init(service: service, items: KeychainItems(service: service, accessGroup: accessGroup), containerURL: containerURL)
    }

    /// The same on a stand-in for the Keychain, for tests.
    public init(items: any TokenItems, containerURL: URL) {
        self.init(service: "", items: items, containerURL: containerURL)
    }

    private init(service: String, items: any TokenItems, containerURL: URL) {
        self.service = service
        self.items = items
        // Not the caller's: that one deletes tokens while it holds its lock.
        let registry = ProfileRegistry(containerURL: containerURL)
        isSyncing = { registry.load().isCloudSyncEnabled }
        address = { id in registry.load().profiles.first { $0.id == id }?.baseURL }
    }

    /// The tokens of the app, its widgets and the background pass.
    public static func shared(
        containerURL: URL = UjelangIdentifiers.sharedContainerURL(), teamPrefix: String = UjelangIdentifiers.teamPrefix()
    ) -> KeychainTokenStore {
        KeychainTokenStore(
            service: UjelangIdentifiers.keychainService,
            accessGroup: UjelangIdentifiers.keychainAccessGroup(teamPrefix: teamPrefix),
            containerURL: containerURL
        )
    }

    /// For the Watch app, which stores what the iPhone sent: items that never leave this Watch, not even in a backup.
    /// The widget loader reads the same items through `shared`.
    public static func watch(
        service: String = UjelangIdentifiers.keychainService,
        accessGroup: String? = UjelangIdentifiers.keychainAccessGroup(teamPrefix: UjelangIdentifiers.teamPrefix()),
        containerURL: URL = UjelangIdentifiers.sharedContainerURL()
    ) -> KeychainTokenStore {
        let items = KeychainItems(
            service: service, accessGroup: accessGroup,
            accessibility: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String
        )
        return watch(service: service, items: items, containerURL: containerURL)
    }

    /// The same on a stand-in for the Keychain, for tests.
    static func watch(service: String = "", items: any TokenItems, containerURL: URL) -> KeychainTokenStore {
        var store = KeychainTokenStore(service: service, items: items, containerURL: containerURL)
        store.isWatch = true
        return store
    }

    public func save(token: String, for profileID: UUID) throws {
        let url = address(profileID)
        try save(token: token, for: profileID, url: url, isSynced: isSyncing() && url?.hasNoCredentials != false)
    }

    public func save(token: String, for profile: ServerProfile) throws {
        try save(token: token, for: profile.id, url: profile.baseURL, isSynced: isSyncing() && profile.canSync)
    }

    public func saveHere(token: String, for profile: ServerProfile) throws {
        try save(token: token, for: profile.id, url: profile.baseURL, isSynced: false)
    }

    private func save(token: String, for profileID: UUID, url: URL?, isSynced: Bool) throws {
        // A clock that is behind must not make it older than what it replaces.
        let previous = [false, true].compactMap { try? items.item(for: profileID, isSynced: $0)?.savedAt }.max()
        let date = previous.map { max(Date(), $0.addingTimeInterval(0.001)) } ?? Date()
        try items.write(TokenItem(token: token, origin: url?.serverOrigin, savedAt: date), for: profileID, isSynced: isSynced)
        if isSynced {
            // An old one of this device would be read first.
            try items.delete(profileID, isSynced: false)
        }
        // The synced item stays when sync is off here: other devices use it.
    }

    public func loadToken(for profileID: UUID) throws -> String? {
        try usableItem(for: profileID, origin: address(profileID)?.serverOrigin)?.token
    }

    public func loadToken(for profile: ServerProfile) throws -> String? {
        try usableItem(for: profile.id, origin: profile.baseURL.serverOrigin)?.token
    }

    public func tokenDate(for profileID: UUID) -> Date? {
        (try? usableItem(for: profileID, origin: address(profileID)?.serverOrigin))?.savedAt
    }

    public func deleteToken(for profileID: UUID) throws {
        try items.delete(profileID, isSynced: false)
    }

    public func bindToken(to profile: ServerProfile) throws {
        guard let own = try items.item(for: profile.id, isSynced: false), own.origin == nil else { return }
        let bound = TokenItem(token: own.token, origin: profile.baseURL.serverOrigin, savedAt: own.savedAt)
        try items.write(bound, for: profile.id, isSynced: false)
    }

    /// The new form is written and read back before the old one goes, and a token for the server's address never gives
    /// way to one for another.
    public func moveToken(for profile: ServerProfile, addressDate: Date?) throws {
        let origin = profile.baseURL.serverOrigin
        guard isSyncing(), profile.canSync else {
            return try copySyncedToken(for: profile.id, origin: origin)
        }
        guard let own = try items.item(for: profile.id, isSynced: false) else { return }
        let synced = try items.item(for: profile.id, isSynced: true)
        let isSyncedUsable = synced?.origin == origin
        guard own.fits(origin) else {
            if isSyncedUsable { try items.delete(profile.id, isSynced: false) }
            return
        }
        if let synced {
            if isSyncedUsable, synced.savedAt >= own.savedAt {
                // Writing the same again would be a change for iCloud Keychain, newer than one that is on its way.
                return try items.delete(profile.id, isSynced: false)
            }
            // A token for another address that is newer than the server as known here: its new address is on its way.
            if !isSyncedUsable, synced.savedAt >= addressDate ?? .distantPast { return }
        }
        let moved = TokenItem(token: own.token, origin: origin, savedAt: own.savedAt)
        try items.write(moved, for: profile.id, isSynced: true)
        guard try items.item(for: profile.id, isSynced: true)?.token == own.token else {
            throw TokenStoreError.unexpectedData
        }
        try items.delete(profile.id, isSynced: false)
    }

    /// For a server that doesn't sync here: a token of its own, unless it has a newer one.
    private func copySyncedToken(for profileID: UUID, origin: String) throws {
        guard let synced = try items.item(for: profileID, isSynced: true), synced.origin == origin else { return }
        if let own = try items.item(for: profileID, isSynced: false), own.fits(origin), own.savedAt >= synced.savedAt { return }
        try items.write(synced, for: profileID, isSynced: false)
    }

    public func hasSyncedToken(for profileID: UUID) -> Bool {
        (try? items.item(for: profileID, isSynced: true)) != nil
    }

    public func removeSyncedToken(for profileID: UUID) throws {
        if let origin = address(profileID)?.serverOrigin {
            try copySyncedToken(for: profileID, origin: origin)
        }
        try items.delete(profileID, isSynced: true)
    }

    public func unknownProfileIDs(known: Set<UUID>) throws -> [UUID] {
        isWatch ? try items.ownProfileIDs().filter { !known.contains($0) } : []
    }

    /// The device's own first. One from iCloud Keychain without an address could be for any.
    private func usableItem(for profileID: UUID, origin: String?) throws -> TokenItem? {
        if let own = try items.item(for: profileID, isSynced: false), origin.map(own.fits) ?? true {
            return own
        }
        return try items.item(for: profileID, isSynced: true).flatMap { origin == nil || $0.origin == origin ? $0 : nil }
    }
}
