import Foundation

/// The user's own iCloud key-value store, or a stand-in for tests. It never gets a token.
public protocol CloudKeyValueStore: Sendable {
    func data(forKey: String) -> Data?
    /// `nil` removes the key.
    func set(_ data: Data?, forKey: String)
}

/// Thread-safe `CloudKeyValueStore` for tests.
public final class InMemoryCloudKeyValueStore: CloudKeyValueStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]

    public init() {}

    public var keys: [String] {
        lock.withLock { values.keys.sorted() }
    }

    public func data(forKey key: String) -> Data? {
        lock.withLock { values[key] }
    }

    public func set(_ data: Data?, forKey key: String) {
        lock.withLock { values[key] = data }
    }
}

/// One server as iCloud holds it, without its token. A deleted one stays for a while, so that other devices delete
/// it too.
public struct SyncedProfile: Codable, Sendable, Equatable {
    public let profile: ServerProfile
    public let modifiedAt: Date
    public let deletedAt: Date?

    public init(profile: ServerProfile, modifiedAt: Date, deletedAt: Date? = nil) {
        self.profile = profile
        self.modifiedAt = modifiedAt
        self.deletedAt = deletedAt
    }

    /// When this was decided, the edit or the deletion.
    fileprivate var decidedAt: Date { deletedAt ?? modifiedAt }
}

public enum ProfileSyncMerger {
    public static let tombstoneLifetimeDays = 30

    /// Last writer wins per profile ID; a deletion newer than the other side's change wins.
    /// - Parameter firstSeen: when this device first saw a deletion. The one that deleted may have a clock that is far
    ///   behind.
    public static func merge(
        local: [SyncedProfile], remote: [SyncedProfile], now: Date, firstSeen: [UUID: Date] = [:]
    ) -> (merged: [SyncedProfile], localChanged: Bool, remoteChanged: Bool) {
        var winners: [UUID: SyncedProfile] = [:]
        // `remote` last: at the same time it wins, on every device.
        for record in local + remote {
            winners[record.profile.id] = winners[record.profile.id].map { winner($0, record) } ?? record
        }
        let merged = winners.values
            .filter { !isExpired($0, now: now) || firstSeen[$0.profile.id].map { $0 > oldest(now) } ?? false }
            .sorted { $0.profile.id.uuidString < $1.profile.id.uuidString }
        func differs(_ side: [SyncedProfile]) -> Bool {
            side.sorted { $0.profile.id.uuidString < $1.profile.id.uuidString } != merged
        }
        return (merged, differs(local), differs(remote))
    }

    private static func oldest(_ now: Date) -> Date {
        now.addingTimeInterval(-TimeInterval(tombstoneLifetimeDays) * 86400)
    }

    /// Whether it is an old deletion by its own time.
    static func isExpired(_ record: SyncedProfile, now: Date) -> Bool {
        record.deletedAt.map { isExpired($0, now: now) } ?? false
    }

    static func isExpired(_ deletedAt: Date, now: Date) -> Bool {
        deletedAt <= oldest(now)
    }

    private static func winner(_ first: SyncedProfile, _ second: SyncedProfile) -> SyncedProfile {
        if first.decidedAt != second.decidedAt {
            return first.decidedAt > second.decidedAt ? first : second
        }
        return second.deletedAt != nil ? first : second
    }
}

public enum ProfileSyncError: Error, LocalizedError, Equatable {
    /// More than iCloud's key-value store safely takes.
    case tooLarge
    /// Not the one that sync was turned on with.
    case accountChanged
    /// It can't be told now whether it is the one that sync was turned on with.
    case accountUnknown

    public var errorDescription: String? {
        switch self {
        case .tooLarge:
            String(localized: "The servers, favourites and groups are too large for iCloud and were not synced.", bundle: .module)
        case .accountChanged:
            String(localized: "The Apple Account changed, so syncing servers with iCloud was turned off.", bundle: .module)
        case .accountUnknown:
            String(localized: "The Apple Account is unknown right now, so nothing was synced with iCloud.", bundle: .module)
        }
    }
}

/// Exchanges the server list and the site preferences with iCloud while `ProfileRegistryState.isCloudSyncEnabled`.
/// When each of them was changed here is kept in `sync-meta.json`. Tokens are not its business: they travel through
/// iCloud Keychain, see `KeychainTokenStore`.
///
/// The app calls it, on one thread.
public struct ProfileSyncEngine: Sendable {
    /// iCloud allows 1 MB for all keys together.
    public static let sizeLimit = 800_000
    static let profilesKey = "profiles.v1"

    static func preferencesKey(_ profileID: UUID) -> String {
        "siteprefs.v1.\(profileID.uuidString)"
    }

    private let registry: ProfileRegistry
    private let preferences: SitePreferencesStore
    private let cloud: any CloudKeyValueStore
    private let metaURL: URL
    private let account: any CloudAccount

    public init(
        registry: ProfileRegistry, preferences: SitePreferencesStore, cloud: any CloudKeyValueStore, metaURL: URL,
        account: any CloudAccount
    ) {
        self.registry = registry
        self.preferences = preferences
        self.cloud = cloud
        self.metaURL = metaURL
        self.account = account
    }

    // MARK: - Account

    public enum AccountState: Sendable {
        case same
        /// The system names none, or named none when sync was turned on. Nobody's data may move on a guess.
        case unknown
        case other
    }

    /// Whether iCloud is still the one that sync was turned on with. The account can change while the app is closed, and
    /// nothing announces it then. `same` for a list that can't be read: it says nothing about accounts.
    public var accountState: AccountState {
        registry.loadSaved().map(accountState) ?? .same
    }

    private func accountState(_ state: ProfileRegistryState) -> AccountState {
        if account.matches(state.cloudAccount) { return .same }
        return state.cloudAccount == nil || account.identity == nil ? .unknown : .other
    }

    private func checkAccount(_ state: ProfileRegistryState) throws {
        switch accountState(state) {
        case .same: break
        case .unknown: throw ProfileSyncError.accountUnknown
        case .other: throw ProfileSyncError.accountChanged
        }
    }

    /// Whether another account was the reason that sync was turned off the last time.
    public var wasStoppedByAccount: Bool {
        (try? openMeta(isSyncing: false))?.wasStoppedByAccount ?? false
    }

    // MARK: - Both directions

    /// Call after every change to servers or preferences. While sync is off it only notes when they were changed, and
    /// that only on a device that has synced before.
    public func push(now: Date) throws {
        let state = registry.load()
        guard var meta = try openMeta(isSyncing: state.isCloudSyncEnabled) else { return }
        note(state, in: &meta, now: now)
        try save(meta)
        guard state.isCloudSyncEnabled else { return }
        try checkAccount(state)

        let remote = remoteProfiles()
        try registry.noteCloudList(isThere: remote.isThere, isAnnounced: false, now: now)
        noteRemovals(state, in: &meta, unreadable: remote.unreadable)
        let merged = merge(state, &meta, with: remote, now: now)
        let known = Set(remote.readable.map(\.profile.id))
        // An old deletion that another device removed already doesn't go back: the two would never agree.
        let records = merged.filter { known.contains($0.profile.id) || !ProfileSyncMerger.isExpired($0, now: now) }
        let list = try encodeList(records, unreadable: remote.unreadable)
        let isListChanged = remote.readable.sorted { $0.profile.id.uuidString < $1.profile.id.uuidString } != records
        var changes: [(key: String, data: Data?)] = isListChanged ? [(Self.profilesKey, list)] : []
        var size = list.count
        for record in merged {
            let key = Self.preferencesKey(record.profile.id)
            var stored = cloud.data(forKey: key)
            if record.deletedAt != nil {
                if stored != nil { changes.append((key, nil)) }
                continue
            }
            // What this version can't read stays.
            if let local = localPreferences(of: record.profile.id, meta),
               stored == nil || remotePreferences(of: record.profile.id).map({ $0.modifiedAt < local.modifiedAt }) ?? false
            {
                stored = try Self.encoder.encode(local)
                changes.append((key, stored))
            }
            size += stored?.count ?? 0
        }
        guard size <= Self.sizeLimit else {
            throw ProfileSyncError.tooLarge
        }
        guard !changes.isEmpty else { return }
        meta.hasCloudCopy = true
        meta.inCloud = (meta.inCloud ?? []).union(records.filter { $0.deletedAt == nil }.map(\.profile.id.uuidString))
        try save(meta)
        for change in changes {
            cloud.set(change.data, forKey: change.key)
        }
    }

    /// Takes over what other devices changed. Returns true when local data changed: the caller compares the servers
    /// before and after, and cleans up after deleted and edited ones.
    /// - Parameters:
    ///   - heldIDs: servers that don't get another address now; the next time will do.
    ///   - isAnnounced: whether iCloud has just said that it delivered a change.
    @discardableResult
    public func pull(now: Date, keepingAddressOf heldIDs: Set<UUID> = [], isAnnounced: Bool = false) throws -> Bool {
        let state = registry.load()
        guard state.isCloudSyncEnabled else { return false }
        try checkAccount(state)
        guard var meta = try openMeta(isSyncing: true) else { return false }
        note(state, in: &meta, now: now)

        let remote = remoteProfiles()
        try registry.noteCloudList(isThere: remote.isThere, isAnnounced: isAnnounced, now: now)
        let unreadable = Set(remote.unreadable.compactMap(Self.profileID))
        noteRemovals(state, in: &meta, unreadable: remote.unreadable)
        let merged = merge(state, &meta, with: remote, now: now)
        var live = Dictionary(
            uniqueKeysWithValues: merged.filter { $0.deletedAt == nil }.map { ($0.profile.id, $0.profile) }
        )
        // Servers that stay as they are here, with what is known of them.
        var kept = meta.profiles.filter { UUID(uuidString: $0.key).map(unreadable.contains) ?? false }
        var profiles = state.profiles.compactMap { profile -> ServerProfile? in
            let winner = live.removeValue(forKey: profile.id)
            // One that stays on this device doesn't follow the others, nor does one whose record a newer version wrote.
            guard let copy = Self.cloudCopy(of: profile), !unreadable.contains(profile.id) else { return profile }
            if let winner, heldIDs.contains(profile.id), winner.baseURL.serverOrigin != profile.baseURL.serverOrigin {
                kept[profile.id.uuidString] = meta.profiles[profile.id.uuidString]
                return profile
            }
            return winner == copy ? profile : winner
        }
        profiles += live.values.sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
        var hasChanged = profiles != state.profiles
        if hasChanged {
            let deletions = merged.compactMap { record in record.deletedAt.map { (record.profile.id, $0) } }
            try registry.replaceProfiles(profiles, deletedAt: Dictionary(uniqueKeysWithValues: deletions))
        }
        meta.profiles = Dictionary(uniqueKeysWithValues: merged.map { ($0.profile.id.uuidString, $0) })
            .merging(kept) { $1 }
        meta.hasCloudCopy = meta.hasCloudCopy || cloud.data(forKey: Self.profilesKey) != nil
        meta.inCloud = Set(
            remote.readable.filter { $0.deletedAt == nil }.map(\.profile.id.uuidString) + unreadable.map(\.uuidString)
        )
        meta.wasStoppedByAccount = nil
        // Another device deleted the others.
        let remaining = Set(profiles.map(\.id.uuidString))
        meta.preferences = meta.preferences.filter { remaining.contains($0.key) }
        meta.tokenDates = meta.tokenDates.filter { remaining.contains($0.key) }

        for profile in profiles where Self.cloudCopy(of: profile) != nil {
            guard let remote = remotePreferences(of: profile.id) else { continue }
            let stored: SitePreferences?
            switch preferences.open(profileID: profile.id) {
            case let .loaded(value), let .repaired(value): stored = value
            case .missing, .damaged: stored = nil
            case .unreadable: continue
            }
            let id = profile.id.uuidString
            if stored != nil, let local = meta.preferences[id], local.modifiedAt > remote.modifiedAt { continue }
            if stored != remote.preferences {
                try preferences.save(remote.preferences, profileID: profile.id)
                hasChanged = true
            }
            meta.preferences[id] = remote
        }
        try save(meta)
        return hasChanged
    }

    /// Call after a server was deleted here, before `push`. While sync is off the other devices keep it, and this one
    /// gets it back when sync is turned on again. The same goes for one whose record a newer version wrote. While the
    /// account is unknown nothing is recorded: the next exchange does it, see `noteRemovals`.
    public func recordDeletion(of profileID: UUID, now: Date) throws {
        let state = registry.load()
        guard !state.isCloudSyncEnabled || accountState(state) == .same,
              var meta = try openMeta(isSyncing: state.isCloudSyncEnabled)
        else { return }
        let isEverywhere = state.isCloudSyncEnabled && !remoteProfiles().unreadable.compactMap(Self.profileID).contains(profileID)
        Self.noteDeletion(of: profileID, at: isEverywhere ? now : nil, in: &meta)
        try save(meta)
    }

    /// - Parameter date: `nil` for a deletion that is no other device's business.
    private static func noteDeletion(of profileID: UUID, at date: Date?, in meta: inout Meta) {
        let id = profileID.uuidString
        let previous = meta.profiles.removeValue(forKey: id)
        if let date {
            let date = Self.date(date, after: previous?.modifiedAt)
            // Name and address are none of iCloud's business any more.
            let profile = ServerProfile(
                id: profileID, name: "", baseURL: URL(string: "about:blank")!, authStyle: .postBody,
                allowInsecureHTTP: false, createdAt: .distantPast
            )
            meta.profiles[id] = SyncedProfile(profile: profile, modifiedAt: date, deletedAt: date)
        }
        meta.preferences[id] = nil
        meta.tokenDates[id] = nil
        meta.inCloud?.remove(id)
    }

    /// Records the deletions that were interrupted after the list was saved. Otherwise the servers would come back.
    private func noteRemovals(_ state: ProfileRegistryState, in meta: inout Meta, unreadable: [[String: Any]]) {
        let unreadable = Set(unreadable.compactMap(Self.profileID))
        for (id, date) in state.removedWhileSyncing where meta.profiles[id.uuidString]?.deletedAt == nil {
            Self.noteDeletion(of: id, at: unreadable.contains(id) ? nil : date, in: &meta)
        }
    }

    public enum DeletionState: Sendable {
        /// iCloud no longer has the server: every device will delete it.
        case settled
        /// Other devices keep the server.
        case local
        /// Not recorded or not sent yet, or the server was edited elsewhere since and will come back, or it isn't known
        /// yet what iCloud has.
        case open
    }

    /// How far the deletion of a server is that was deleted while syncing. Its token in iCloud Keychain is every
    /// device's.
    public func deletionState(of profileID: UUID, now: Date = Date()) throws -> DeletionState {
        let state = registry.load()
        guard state.isCloudSyncEnabled, accountState(state) == .same, let meta = try openMeta(isSyncing: true) else { return .open }
        let remote = remoteProfiles()
        if remote.unreadable.compactMap(Self.profileID).contains(profileID) { return .local }
        let inCloud = remote.readable.filter { $0.profile.id == profileID }
        if inCloud.contains(where: { $0.deletedAt == nil }) { return .open }
        guard state.knowsCloudList(isThere: remote.isThere, now: now) else { return .open }
        if !inCloud.isEmpty { return .settled }
        // So old that its record is not kept in iCloud. `deletionsSeen` only shows that there was an exchange since; what
        // iCloud had to say is decided above.
        guard let date = state.removedWhileSyncing[profileID], meta.deletionsSeen?[profileID.uuidString] != nil else { return .open }
        return ProfileSyncMerger.isExpired(date, now: now) ? .settled : .open
    }

    // MARK: - The copy in iCloud

    /// Whether this device has seen or made one. Doesn't ask iCloud.
    public var hasCloudCopy: Bool {
        (try? openMeta(isSyncing: false))?.hasCloudCopy ?? false
    }

    public enum CloudPlace: Sendable {
        case none
        /// It is in iCloud, or was when this device last looked.
        case known
        /// A newer version of the app wrote it.
        case newerVersion
    }

    /// Asks iCloud only while syncing.
    public func cloudPlace(of profileID: UUID) -> CloudPlace {
        let state = registry.load()
        if state.isCloudSyncEnabled, accountState(state) == .same,
           remoteProfiles().unreadable.compactMap(Self.profileID).contains(profileID)
        {
            return .newerVersion
        }
        let known = (try? openMeta(isSyncing: false))?.inCloud ?? []
        return known.contains(profileID.uuidString) ? .known : .none
    }

    /// Turn sync off first, or the next `push` brings it back. Returns the servers that were in it or are here.
    @discardableResult
    public func removeCloudCopy() throws -> [UUID] {
        try checkAccount(registry.load())
        var meta = try openMeta(isSyncing: true) ?? Meta()
        let remote = remoteProfiles()
        let ids = Set(remote.readable.map(\.profile.id) + remote.unreadable.compactMap(Self.profileID))
            .union(meta.profiles.keys.compactMap(UUID.init(uuidString:)))
            .union(registry.load().profiles.map(\.id))
        for id in ids {
            cloud.set(nil, forKey: Self.preferencesKey(id))
        }
        cloud.set(nil, forKey: Self.profilesKey)
        meta.hasCloudCopy = false
        meta.inCloud = nil
        try save(meta)
        return ids.sorted { $0.uuidString < $1.uuidString }
    }

    /// Call when sync was turned off because iCloud is another account's now: the copy can't be removed from here.
    public func noteOtherAccount() throws {
        var meta = try openMeta(isSyncing: true) ?? Meta()
        meta.hasCloudCopy = false
        meta.inCloud = nil
        meta.wasStoppedByAccount = true
        try save(meta)
    }

    // MARK: - Tokens

    /// When the server as it is here was last changed, on whichever device; `nil` when unknown.
    public func changeDate(of profileID: UUID) -> Date? {
        (try? openMeta(isSyncing: false))?.profiles[profileID.uuidString]?.modifiedAt
    }

    /// Notes when the server's token was saved, by whichever device. Returns whether that differs from the last time.
    public func noteTokenDate(_ date: Date?, for profileID: UUID) throws -> Bool {
        guard var meta = try openMeta(isSyncing: true), meta.tokenDates[profileID.uuidString] != date else { return false }
        meta.tokenDates[profileID.uuidString] = date
        try save(meta)
        return true
    }

    // MARK: - Meta file

    private struct SyncedPreferences: Codable {
        let preferences: SitePreferences
        let modifiedAt: Date
    }

    /// Keyed by profile ID.
    private struct Meta: Codable {
        var profiles: [String: SyncedProfile] = [:]
        var preferences: [String: SyncedPreferences] = [:]
        var tokenDates: [String: Date] = [:]
        var hasCloudCopy = false
        /// When this device first saw a deletion.
        var deletionsSeen: [String: Date]?
        /// The servers that iCloud has, as far as this device knows.
        var inCloud: Set<String>?
        var wasStoppedByAccount: Bool?
    }

    /// `nil` when there is none and sync is off. A damaged one starts anew: the times of all changes are unknown then.
    /// Throws when it can't be read now.
    private func openMeta(isSyncing: Bool) throws -> Meta? {
        let data: Data
        do {
            data = try Data(contentsOf: metaURL)
        } catch CocoaError.fileReadNoSuchFile {
            return isSyncing ? Meta() : nil
        }
        return (try? JSONDecoder().decode(Meta.self, from: data)) ?? Meta()
    }

    private func save(_ meta: Meta) throws {
        try FileManager.default.createDirectory(at: metaURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.encoder.encode(meta).write(to: metaURL, options: .atomic)
    }

    /// Sorted, so that the same content is the same data.
    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    /// The time of a change made now. A clock that is behind must not make it older than what it replaces.
    private static func date(_ now: Date, after previous: Date?) -> Date {
        previous.map { max(now, $0.addingTimeInterval(0.001)) } ?? now
    }

    // MARK: - This device

    /// Finds what was changed since the last time. A change nobody saw is as old as its server, so that it loses to
    /// any that is known.
    private func note(_ state: ProfileRegistryState, in meta: inout Meta, now: Date) {
        for profile in state.profiles {
            guard let copy = Self.cloudCopy(of: profile) else { continue }
            let id = profile.id.uuidString
            let previous = meta.profiles[id]
            if previous?.profile != copy || previous?.deletedAt != nil {
                let date = previous.map { Self.date(now, after: $0.decidedAt) } ?? profile.createdAt
                meta.profiles[id] = SyncedProfile(profile: copy, modifiedAt: date)
            }
            guard case let .loaded(value) = preferences.open(profileID: profile.id) else { continue }
            if preferences.isRepaired(profileID: profile.id) {
                // Nobody chose this list, so it is no change: what is known from before stays, and iCloud's copy wins.
                if meta.preferences[id] == nil {
                    meta.preferences[id] = SyncedPreferences(preferences: value, modifiedAt: profile.createdAt)
                }
            } else if meta.preferences[id]?.preferences != value {
                let date = previous == nil ? profile.createdAt : Self.date(now, after: meta.preferences[id]?.modifiedAt)
                meta.preferences[id] = SyncedPreferences(preferences: value, modifiedAt: date)
            }
        }
    }

    /// Without the servers a newer version wrote: their records can't be compared.
    private func merge(
        _ state: ProfileRegistryState, _ meta: inout Meta,
        with remote: (readable: [SyncedProfile], unreadable: [[String: Any]], isThere: Bool), now: Date
    ) -> [SyncedProfile] {
        let unreadable = Set(remote.unreadable.compactMap(Self.profileID))
        let local = records(state, meta).filter { !unreadable.contains($0.profile.id) }
        let deleted = Set((local + remote.readable).filter { $0.deletedAt != nil }.map(\.profile.id))
        let seen = Dictionary(uniqueKeysWithValues: deleted.map { ($0, meta.deletionsSeen?[$0.uuidString] ?? now) })
        meta.deletionsSeen = Dictionary(uniqueKeysWithValues: seen.map { ($0.key.uuidString, $0.value) })
        return ProfileSyncMerger.merge(local: local, remote: remote.readable, now: now, firstSeen: seen).merged
    }

    /// The servers of this device and the ones deleted on it. One that is only missing was not deleted by anybody.
    private func records(_ state: ProfileRegistryState, _ meta: Meta) -> [SyncedProfile] {
        let present = Set(state.profiles.map(\.id.uuidString))
        return meta.profiles.filter { present.contains($0.key) || $0.value.deletedAt != nil }.map(\.value)
    }

    /// `nil` when there is no file that can be read.
    private func localPreferences(of profileID: UUID, _ meta: Meta) -> SyncedPreferences? {
        guard case .loaded = preferences.open(profileID: profileID) else { return nil }
        return meta.preferences[profileID.uuidString]
    }

    /// What iCloud may have of a server. A pasted address can hold a token in its query, which requests ignore; one
    /// with a password in it stays on this device.
    private static func cloudCopy(of profile: ServerProfile) -> ServerProfile? {
        guard profile.canSync, var parts = URLComponents(url: profile.baseURL, resolvingAgainstBaseURL: false) else {
            return nil
        }
        guard parts.query != nil || parts.fragment != nil else { return profile }
        parts.query = nil
        parts.fragment = nil
        guard let address = parts.url else { return nil }
        return ServerProfile(
            id: profile.id, name: profile.name, baseURL: address, authStyle: profile.authStyle,
            allowInsecureHTTP: profile.allowInsecureHTTP, createdAt: profile.createdAt
        )
    }

    // MARK: - iCloud

    /// Entries this version can't read stay as they are; data that isn't a list counts as none. None is not an empty list:
    /// iCloud may not have delivered it yet.
    private func remoteProfiles() -> (readable: [SyncedProfile], unreadable: [[String: Any]], isThere: Bool) {
        guard let data = cloud.data(forKey: Self.profilesKey),
              let entries = (try? JSONSerialization.jsonObject(with: data)) as? [Any]
        else {
            return ([], [], false)
        }
        var readable: [SyncedProfile] = []
        var unreadable: [[String: Any]] = []
        for case let entry as [String: Any] in entries {
            if let data = try? JSONSerialization.data(withJSONObject: entry),
               let record = try? JSONDecoder().decode(SyncedProfile.self, from: data)
            {
                if record.profile.id != DemoDataProvider.demoProfileID { readable.append(record) }
            } else {
                unreadable.append(entry)
            }
        }
        return (readable, unreadable, true)
    }

    private static func profileID(of entry: [String: Any]) -> UUID? {
        ((entry["profile"] as? [String: Any])?["id"] as? String).flatMap(UUID.init(uuidString:))
    }

    private func encodeList(_ records: [SyncedProfile], unreadable: [[String: Any]]) throws -> Data {
        let data = try Self.encoder.encode(records)
        guard !unreadable.isEmpty, let list = try JSONSerialization.jsonObject(with: data) as? [Any] else { return data }
        return try JSONSerialization.data(withJSONObject: list + unreadable, options: [.sortedKeys])
    }

    private func remotePreferences(of profileID: UUID) -> SyncedPreferences? {
        cloud.data(forKey: Self.preferencesKey(profileID)).flatMap { try? JSONDecoder().decode(SyncedPreferences.self, from: $0) }
    }
}
