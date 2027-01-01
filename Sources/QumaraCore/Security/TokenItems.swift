import Foundation
import Security

/// A token as the Keychain holds it.
public struct TokenItem: Sendable, Equatable {
    public let token: String
    /// The `serverOrigin` it was saved for; `nil` for one saved before 1.2.
    public let origin: String?
    /// When the user entered it. A copy has the time of its original.
    public let savedAt: Date

    public init(token: String, origin: String?, savedAt: Date) {
        self.token = token
        self.origin = origin
        self.savedAt = savedAt
    }
}

/// Leaves the token out, whoever prints the item.
extension TokenItem: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "TokenItem(origin: \(origin ?? "unknown"), savedAt: \(savedAt))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["origin": origin as Any, "savedAt": savedAt]) }
}

/// Where `KeychainTokenStore` keeps its items: for each server one of this device, and one that iCloud Keychain brings
/// to the user's other devices (`isSynced`).
public protocol TokenItems: Sendable {
    func item(for profileID: UUID, isSynced: Bool) throws -> TokenItem?
    func write(_ item: TokenItem, for profileID: UUID, isSynced: Bool) throws
    /// Does nothing when there is none.
    func delete(_ profileID: UUID, isSynced: Bool) throws
    /// The servers that have an item of this device. Never reads a token.
    func ownProfileIDs() throws -> [UUID]
}

struct KeychainItems: TokenItems {
    let service: String
    let accessGroup: String?
    /// One of the `kSecAttrAccessible` values, for every item written.
    var accessibility = kSecAttrAccessibleAfterFirstUnlock as String

    /// In `kSecAttrGeneric`.
    private struct Origin: Codable {
        let origin: String?
        let savedAt: Date
    }

    func item(for profileID: UUID, isSynced: Bool) throws -> TokenItem? {
        var query = baseQuery(for: profileID, isSynced: isSynced)
        query[kSecReturnData as String] = true
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw TokenStoreError.unhandledStatus(status)
        }
        guard let attributes = result as? [String: Any], let data = attributes[kSecValueData as String] as? Data,
              let token = String(data: data, encoding: .utf8)
        else {
            throw TokenStoreError.unexpectedData
        }
        let origin = (attributes[kSecAttrGeneric as String] as? Data).flatMap { try? JSONDecoder().decode(Origin.self, from: $0) }
        return TokenItem(
            token: token, origin: origin?.origin,
            savedAt: origin?.savedAt ?? attributes[kSecAttrModificationDate as String] as? Date ?? .distantPast
        )
    }

    func write(_ item: TokenItem, for profileID: UUID, isSynced: Bool) throws {
        guard let data = item.token.data(using: .utf8) else {
            throw TokenStoreError.invalidTokenEncoding
        }
        let query = baseQuery(for: profileID, isSynced: isSynced)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrGeneric as String: try JSONEncoder().encode(Origin(origin: item.origin, savedAt: item.savedAt)),
            kSecAttrAccessible as String: accessibility,
        ]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw TokenStoreError.unhandledStatus(status)
        }
    }

    func delete(_ profileID: UUID, isSynced: Bool) throws {
        let status = SecItemDelete(baseQuery(for: profileID, isSynced: isSynced) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw TokenStoreError.unhandledStatus(status)
        }
    }

    func ownProfileIDs() throws -> [UUID] {
        var query = baseQuery(isSynced: false)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return []
        }
        guard status == errSecSuccess else {
            throw TokenStoreError.unhandledStatus(status)
        }
        guard let items = result as? [[String: Any]] else {
            throw TokenStoreError.unexpectedData
        }
        return items.compactMap { ($0[kSecAttrAccount as String] as? String).flatMap(UUID.init) }
    }

    private func baseQuery(for profileID: UUID, isSynced: Bool) -> [String: Any] {
        baseQuery(isSynced: isSynced).merging([kSecAttrAccount as String: profileID.uuidString]) { _, new in new }
    }

    private func baseQuery(isSynced: Bool) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: isSynced,
        ]
        if let accessGroup, !accessGroup.isEmpty {
            query[kSecAttrAccessGroup as String] = accessGroup
        }
        return query
    }
}

/// Thread-safe `TokenItems` for tests. Devices that share one have the same iCloud Keychain.
public final class InMemoryTokenItems: TokenItems, @unchecked Sendable {
    public enum Action: Sendable { case read, write, delete }

    private final class Items: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [UUID: TokenItem] = [:]
        private var writeCount = 0

        subscript(id: UUID) -> TokenItem? {
            get { lock.withLock { items[id] } }
            set {
                lock.withLock {
                    items[id] = newValue
                    if newValue != nil { writeCount += 1 }
                }
            }
        }

        var ids: [UUID] { lock.withLock { Array(items.keys) } }
        var writes: Int { lock.withLock { writeCount } }
    }

    private let own = Items()
    private let synced: Items
    private let lock = NSLock()
    private var failure: (action: Action, isSynced: Bool, profileID: UUID?)?
    private var losesWrites = false

    public init(sharing other: InMemoryTokenItems? = nil) {
        synced = other?.synced ?? Items()
    }

    /// How often something was written to iCloud Keychain.
    public var syncedWrites: Int { synced.writes }

    public var losesSyncedWrites: Bool {
        get { lock.withLock { losesWrites } }
        set { lock.withLock { losesWrites = newValue } }
    }

    /// Lets the action fail from now on, for one server or for all; `nil` for none.
    public func fail(_ action: Action?, isSynced: Bool = false, for profileID: UUID? = nil) {
        lock.withLock { failure = action.map { ($0, isSynced, profileID) } }
    }

    private func check(_ action: Action, _ isSynced: Bool, _ profileID: UUID? = nil) throws {
        if let failure = lock.withLock({ failure }), (failure.action, failure.isSynced) == (action, isSynced),
           failure.profileID == nil || failure.profileID == profileID
        {
            throw TokenStoreError.unhandledStatus(errSecInteractionNotAllowed)
        }
    }

    public func item(for profileID: UUID, isSynced: Bool) throws -> TokenItem? {
        try check(.read, isSynced, profileID)
        return (isSynced ? synced : own)[profileID]
    }

    public func write(_ item: TokenItem, for profileID: UUID, isSynced: Bool) throws {
        try check(.write, isSynced, profileID)
        if isSynced, losesSyncedWrites { return }
        (isSynced ? synced : own)[profileID] = item
    }

    public func delete(_ profileID: UUID, isSynced: Bool) throws {
        try check(.delete, isSynced, profileID)
        (isSynced ? synced : own)[profileID] = nil
    }

    public func ownProfileIDs() throws -> [UUID] {
        try check(.read, false)
        return own.ids
    }
}
