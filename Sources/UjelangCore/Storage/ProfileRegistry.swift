import Foundation

/// Persisted profile registry state shared between the main app and WidgetKit extension.
public struct ProfileRegistryState: Codable, Sendable, Equatable {
    public var profiles: [ServerProfile]
    public var activeProfileID: UUID?
    public var isDemoMode: Bool
    public var defaultWidgetPeriod: WidgetPeriod
    /// "Sync servers with iCloud". Off until the user turns it on, on each device.
    public var isCloudSyncEnabled: Bool
    /// `CloudAccount.identity` when sync was turned on, the last time.
    public var cloudAccount: Data?
    /// Servers that are gone from the list while something of them may still be there: token, caches, alert rules.
    public var removedProfileIDs: [UUID]
    /// Those of them that were deleted while syncing, so on every device, and when.
    public var removedWhileSyncing: [UUID: Date]
    /// Since when it is unknown what iCloud has: it had no server list then, or sync was turned on with another account,
    /// and it has not answered since. A list that is there now may be this device's own. `distantPast` when it did answer, without a list. See `noteCloudList`.
    var cloudListMissingSince: Date?

    public init(
        profiles: [ServerProfile] = [],
        activeProfileID: UUID? = nil,
        isDemoMode: Bool = false,
        defaultWidgetPeriod: WidgetPeriod = .day,
        isCloudSyncEnabled: Bool = false,
        cloudAccount: Data? = nil,
        removedProfileIDs: [UUID] = [],
        removedWhileSyncing: [UUID: Date] = [:]
    ) {
        self.profiles = profiles
        self.activeProfileID = activeProfileID
        self.isDemoMode = isDemoMode
        self.defaultWidgetPeriod = defaultWidgetPeriod
        self.isCloudSyncEnabled = isCloudSyncEnabled
        self.cloudAccount = cloudAccount
        self.removedProfileIDs = removedProfileIDs
        self.removedWhileSyncing = removedWhileSyncing
    }

    private enum CodingKeys: String, CodingKey {
        case profiles
        case activeProfileID
        case isDemoMode
        case defaultWidgetPeriod
        case isCloudSyncEnabled
        case cloudAccount
        case removedProfileIDs
        case removedWhileSyncing
        case cloudListMissingSince
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.profiles = try container.decodeIfPresent([ServerProfile].self, forKey: .profiles) ?? []
        self.activeProfileID = try container.decodeIfPresent(UUID.self, forKey: .activeProfileID)
        self.isDemoMode = try container.decodeIfPresent(Bool.self, forKey: .isDemoMode) ?? false
        self.defaultWidgetPeriod = try container.decodeIfPresent(WidgetPeriod.self, forKey: .defaultWidgetPeriod) ?? .day
        self.isCloudSyncEnabled = try container.decodeIfPresent(Bool.self, forKey: .isCloudSyncEnabled) ?? false
        self.cloudAccount = try container.decodeIfPresent(Data.self, forKey: .cloudAccount)
        self.removedProfileIDs = try container.decodeIfPresent([UUID].self, forKey: .removedProfileIDs) ?? []
        self.removedWhileSyncing = try container.decodeIfPresent([UUID: Date].self, forKey: .removedWhileSyncing) ?? [:]
        self.cloudListMissingSince = try container.decodeIfPresent(Date.self, forKey: .cloudListMissingSince)
    }

    /// Whether what iCloud holds now can be taken for all it has. Without a word from it, a day has to do.
    func knowsCloudList(isThere: Bool, now: Date) -> Bool {
        cloudListMissingSince.map { now.timeIntervalSince($0) >= 86400 } ?? isThere
    }

    /// Replaces the servers and notes which ones went.
    fileprivate mutating func setProfiles(_ profiles: [ServerProfile], deletedAt: [UUID: Date] = [:]) {
        let present = Set(profiles.map(\.id))
        let gone = self.profiles.map(\.id).filter { !present.contains($0) && !removedProfileIDs.contains($0) }
        removedProfileIDs = removedProfileIDs.filter { !present.contains($0) } + gone
        removedWhileSyncing = removedWhileSyncing.filter { !present.contains($0.key) }
        if isCloudSyncEnabled {
            for id in gone { removedWhileSyncing[id] = deletedAt[id] ?? Date() }
        }
        self.profiles = profiles
        if let activeProfileID, !present.contains(activeProfileID) {
            self.activeProfileID = profiles.first?.id
        }
    }
}

/// Thread-safe, atomic JSON persistence for configured Matomo server profiles.
public final class ProfileRegistry: @unchecked Sendable {
    public let containerURL: URL
    private let fileURL: URL
    private let lock = NSLock()
    private var lastLoadErrorUnlocked: String?

    /// How many quarantined `profiles.corrupt-<unix time>.json` files are kept (newest first).
    public static let quarantineLimit = 3
    static let quarantinePrefix = "profiles.corrupt-"

    public init(containerURL: URL) {
        self.containerURL = containerURL
        self.fileURL = containerURL.appendingPathComponent("profiles.json")
    }

    /// Set when the last load found an undecodable `profiles.json`. The file was moved aside to
    /// `profiles.corrupt-<unix time>.json` (so the next save cannot destroy it), and the state was reset.
    public var lastLoadError: String? {
        lock.withLock { lastLoadErrorUnlocked }
    }

    /// Loads the saved registry state, returning an empty default if the file is missing or corrupt
    /// (a corrupt file is quarantined first, see `lastLoadError`).
    public func load() -> ProfileRegistryState {
        lock.withLock {
            loadUnlocked()
        }
    }

    /// The saved state, or `nil` when there is none or it can't be read now. Only looks at the file. An empty
    /// list was saved as one: usually the user deleted the last server, but it can also be the first save (Demo Mode)
    /// after a damaged list was moved aside.
    public func loadSaved() -> ProfileRegistryState? {
        lock.withLock {
            (try? Data(contentsOf: fileURL)).flatMap { try? JSONDecoder().decode(ProfileRegistryState.self, from: $0) }
        }
    }

    /// Whether an answer may be saved and shown: the server still exists with the address and token that were asked. It
    /// can be edited or deleted while a request runs; the answer is another server's then, and deleted files must not
    /// come back.
    public func isUnchanged(_ profile: ServerProfile, token: String, in tokenStore: any TokenStore) -> Bool {
        func trimmed(_ token: String?) -> String? { token?.trimmingCharacters(in: .whitespacesAndNewlines) }
        return load().profiles.contains { $0.id == profile.id && $0.baseURL == profile.baseURL }
            && trimmed(try? tokenStore.loadToken(for: profile)) == trimmed(token)
    }

    /// Atomically persists the registry state, creating parent directories if needed.
    public func save(_ state: ProfileRegistryState) throws {
        try lock.withLock {
            try saveUnlocked(state)
        }
    }

    /// Inserts or updates a profile and optionally makes it the active profile.
    @discardableResult
    public func upsert(_ profile: ServerProfile, activate: Bool) throws -> ProfileRegistryState {
        try lock.withLock {
            var state = loadUnlocked()
            if let existingIndex = state.profiles.firstIndex(where: { $0.id == profile.id }) {
                state.profiles[existingIndex] = profile
            } else {
                state.setProfiles(state.profiles + [profile])
            }
            if activate {
                state.activeProfileID = profile.id
                state.isDemoMode = false
            }
            try saveUnlocked(state)
            return state
        }
    }

    /// Deletes a profile along with this device's Keychain token and cached snapshots. Call `finishRemoval` when all of
    /// it is gone.
    @discardableResult
    public func deleteProfile(
        id: UUID,
        tokenStore: any TokenStore,
        snapshotCache: SnapshotCache
    ) throws -> ProfileRegistryState {
        try lock.withLock {
            // Registry first: once it is saved the profile is gone, whatever happens to its token or cache.
            var state = loadUnlocked()
            state.setProfiles(state.profiles.filter { $0.id != id })
            try saveUnlocked(state)

            // A failing token delete must not block removing the profile; the orphaned item is harmless
            // (it is keyed by this profile's UUID, which is never reused).
            try? tokenStore.deleteToken(for: id)
            snapshotCache.deleteAll(for: id)
            return state
        }
    }

    /// Updates the active profile ID (exiting demo mode when activating a configured profile).
    @discardableResult
    public func setActiveProfile(id: UUID?) throws -> ProfileRegistryState {
        try lock.withLock {
            var state = loadUnlocked()
            if let id, state.profiles.contains(where: { $0.id == id }) {
                state.activeProfileID = id
                state.isDemoMode = false
            } else {
                state.activeProfileID = nil
            }
            try saveUnlocked(state)
            return state
        }
    }

    /// Enables or disables deterministic demo mode.
    @discardableResult
    public func setDemoMode(_ enabled: Bool) throws -> ProfileRegistryState {
        try lock.withLock {
            var state = loadUnlocked()
            state.isDemoMode = enabled
            try saveUnlocked(state)
            return state
        }
    }

    /// Updates the default reporting period for Top Sites widgets when not overridden per widget.
    @discardableResult
    public func setDefaultWidgetPeriod(_ period: WidgetPeriod) throws -> ProfileRegistryState {
        try lock.withLock {
            var state = loadUnlocked()
            state.defaultWidgetPeriod = period
            try saveUnlocked(state)
            return state
        }
    }

    @discardableResult
    public func finishRemoval(of id: UUID) throws -> ProfileRegistryState {
        try lock.withLock {
            var state = loadUnlocked()
            guard state.removedProfileIDs.contains(id) else { return state }
            state.removedProfileIDs.removeAll { $0 == id }
            state.removedWhileSyncing[id] = nil
            try saveUnlocked(state)
            return state
        }
    }

    /// - Parameter account: `CloudAccount.identity` now. Turning sync off keeps the one from before.
    @discardableResult
    public func setCloudSync(_ enabled: Bool, account: Data? = nil, now: Date = Date()) throws -> ProfileRegistryState {
        try lock.withLock {
            var state = loadUnlocked()
            state.isCloudSyncEnabled = enabled
            if enabled {
                // Maybe another iCloud, and what is there may still be the list of the one before: the wait starts (anew).
                if state.cloudAccount == nil || state.cloudAccount != account || state.cloudListMissingSince != nil {
                    state.cloudListMissingSince = now
                }
                state.cloudAccount = account
            }
            try saveUnlocked(state)
            return state
        }
    }

    /// Call at every exchange, before anything is written to iCloud.
    /// - Parameters:
    ///   - isThere: whether iCloud holds a server list.
    ///   - isAnnounced: whether iCloud has just said that it delivered a change.
    func noteCloudList(isThere: Bool, isAnnounced: Bool, now: Date) throws {
        try lock.withLock {
            var state = loadUnlocked()
            // Not over a list that can't be read now.
            guard state.isCloudSyncEnabled else { return }
            let before = state.cloudListMissingSince
            // A date in the future: the clock was ahead.
            state.cloudListMissingSince = before.map { min($0, now) } ?? (isThere ? nil : now)
            if isAnnounced, state.cloudListMissingSince != nil { state.cloudListMissingSince = .distantPast }
            if isThere, state.knowsCloudList(isThere: true, now: now) { state.cloudListMissingSince = nil }
            if state.cloudListMissingSince != before { try saveUnlocked(state) }
        }
    }

    /// The servers after a sync with iCloud. A new one is never made the active one; when that is gone, the first is.
    /// - Parameter deletedAt: when the ones that go were deleted, on whichever device.
    func replaceProfiles(_ profiles: [ServerProfile], deletedAt: [UUID: Date]) throws {
        try lock.withLock {
            var state = loadUnlocked()
            // Not over a list that can't be read now.
            guard state.isCloudSyncEnabled else { return }
            state.setProfiles(profiles, deletedAt: deletedAt)
            try saveUnlocked(state)
        }
    }

    /// The servers as the iPhone sent them to the Watch.
    func replaceProfiles(_ profiles: [ServerProfile], activeProfileID: UUID?, isDemoMode: Bool) throws {
        try lock.withLock {
            // Not over a list that can't be read now: nobody would know which tokens to remove.
            if FileManager.default.fileExists(atPath: fileURL.path) { _ = try Data(contentsOf: fileURL) }
            var state = loadUnlocked()
            state.setProfiles(profiles)
            state.activeProfileID = profiles.contains { $0.id == activeProfileID } ? activeProfileID : profiles.first?.id
            state.isDemoMode = isDemoMode
            try saveUnlocked(state)
        }
    }

    private func loadUnlocked() -> ProfileRegistryState {
        guard let data = try? Data(contentsOf: fileURL) else {
            return ProfileRegistryState()
        }
        do {
            return try JSONDecoder().decode(ProfileRegistryState.self, from: data)
        } catch {
            quarantineUnlocked()
            return ProfileRegistryState()
        }
    }

    /// Moves an undecodable registry aside and prunes old quarantined copies.
    private func quarantineUnlocked() {
        let fileManager = FileManager.default
        let stamp = Int(Date().timeIntervalSince1970)
        var target = containerURL.appendingPathComponent("\(Self.quarantinePrefix)\(stamp).json")
        var suffix = 1
        while fileManager.fileExists(atPath: target.path) {
            target = containerURL.appendingPathComponent("\(Self.quarantinePrefix)\(stamp)-\(suffix).json")
            suffix += 1
        }

        do {
            try fileManager.moveItem(at: fileURL, to: target)
            lastLoadErrorUnlocked = String(
                localized: "The saved server list could not be read and was reset. A copy was kept as \(target.lastPathComponent).",
                bundle: .module
            )
        } catch {
            lastLoadErrorUnlocked = String(localized: "The saved server list could not be read and was reset.", bundle: .module)
        }

        let quarantined = ((try? fileManager.contentsOfDirectory(
            at: containerURL,
            includingPropertiesForKeys: [.creationDateKey]
        )) ?? [])
            .filter { $0.lastPathComponent.hasPrefix(Self.quarantinePrefix) }
            .sorted { lhs, rhs in
                let lhsDate = (try? lhs.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                let rhsDate = (try? rhs.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                if lhsDate != rhsDate {
                    return lhsDate > rhsDate
                }
                return lhs.lastPathComponent > rhs.lastPathComponent
            }
        for stale in quarantined.dropFirst(Self.quarantineLimit) {
            try? fileManager.removeItem(at: stale)
        }
    }

    private func saveUnlocked(_ state: ProfileRegistryState) throws {
        try FileManager.default.createDirectory(at: containerURL, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(state)
        try data.write(to: fileURL, options: .atomic)
    }
}
