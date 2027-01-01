import Foundation

/// What the iPhone hands to the Watch over WatchConnectivity: the servers with their tokens, the favourites and Demo
/// Mode. No numbers, visitor data or alerts. The only place outside the Keychain that holds tokens: never write it to a
/// file or a log.
public struct WatchSyncPayload: Codable, Sendable, Equatable {
    public let profiles: [ServerProfile]
    public let activeProfileID: UUID?
    public let isDemoMode: Bool
    public let tokens: [UUID: String]
    /// The `serverOrigin` each token is for.
    public let tokenOrigins: [UUID: String]
    /// Servers whose token the iPhone couldn't read: it may have one, and the Watch keeps its own.
    public let unreadableTokens: Set<UUID>
    /// Demo Mode's included. A server without an entry: they could not be read.
    public let favourites: [UUID: [Int]]
    public let sentAt: Date

    /// What the Watch asks the iPhone with.
    public static let request = ["request": "sync"]
    private static let contextKey = "payload"

    /// - Parameter tokens: each for the address its server has in `profiles`.
    public init(
        profiles: [ServerProfile], activeProfileID: UUID?, isDemoMode: Bool, tokens: [UUID: String],
        unreadableTokens: Set<UUID> = [], favourites: [UUID: [Int]], sentAt: Date
    ) {
        self.profiles = profiles
        self.activeProfileID = activeProfileID
        self.isDemoMode = isDemoMode
        self.tokens = tokens
        tokenOrigins = Dictionary(
            profiles.filter { tokens[$0.id] != nil }.map { ($0.id, $0.baseURL.serverOrigin) }, uniquingKeysWith: { first, _ in first }
        )
        self.unreadableTokens = unreadableTokens
        self.favourites = favourites
        self.sentAt = sentAt
    }

    /// What the iPhone has now. `nil` when it has no server list or can't read it: that is not an empty list, and the
    /// Watch keeps what it has. Throws when a token can't be read, for the same reason, unless a server of `last` was
    /// deleted: that must not wait. The token is then the one of `last`, or in `unreadableTokens`.
    /// - Parameter last: what was sent before.
    public init?(
        registry: ProfileRegistry, tokenStore: any TokenStore, preferences: SitePreferencesStore, last: WatchSyncPayload?,
        sentAt: Date
    ) throws {
        guard let state = registry.loadSaved() else { return nil }
        let present = Set(state.profiles.map(\.id))
        let hasDeletion = last?.profiles.contains { !present.contains($0.id) } ?? false
        var tokens: [UUID: String] = [:]
        var unreadable: Set<UUID> = []
        for profile in state.profiles {
            do {
                tokens[profile.id] = try tokenStore.loadToken(for: profile)
            } catch {
                guard hasDeletion else { throw error }
                if let token = last?.usableToken(for: profile) {
                    tokens[profile.id] = token
                } else {
                    unreadable.insert(profile.id)
                }
            }
        }
        var favourites: [UUID: [Int]] = [:]
        for id in state.profiles.map(\.id) + [DemoDataProvider.demoProfileID] {
            switch preferences.open(profileID: id) {
            case let .loaded(preferences), let .repaired(preferences): favourites[id] = preferences.favourites
            case .missing, .damaged: favourites[id] = []
            case .unreadable: break
            }
        }
        self.init(
            profiles: state.profiles, activeProfileID: state.activeProfileID, isDemoMode: state.isDemoMode, tokens: tokens,
            unreadableTokens: unreadable, favourites: favourites, sentAt: sentAt
        )
    }

    /// `nil` for anything that isn't an intact payload.
    public init?(applicationContext: [String: Any]) {
        guard let data = applicationContext[Self.contextKey] as? Data,
              let payload = try? JSONDecoder().decode(WatchSyncPayload.self, from: data)
        else {
            return nil
        }
        self = payload
    }

    public func applicationContext() throws -> [String: Any] {
        [Self.contextKey: try JSONEncoder().encode(self)]
    }

    /// Whether only the time of sending differs, if anything.
    public func hasSameContent(as other: WatchSyncPayload) -> Bool {
        profiles == other.profiles && activeProfileID == other.activeProfileID && isDemoMode == other.isDemoMode
            && tokens == other.tokens && tokenOrigins == other.tokenOrigins && unreadableTokens == other.unreadableTokens
            && favourites == other.favourites
    }

    // MARK: - On the Watch

    /// The last payload that was applied completely. In `watch-sync.json`, without any of its content.
    private struct Applied: Codable {
        let sentAt: Date
        let isDemoMode: Bool
    }

    /// Stores profiles and tokens on the Watch; removes servers and tokens that are no longer in the payload. One that
    /// is not newer than the last does nothing. When something fails, the rest is done, and the same payload can be
    /// applied again. Returns whether something changed.
    @discardableResult
    public func apply(registry: ProfileRegistry, tokenStore: any TokenStore, preferences: SitePreferencesStore) throws -> Bool {
        let appliedURL = registry.containerURL.appendingPathComponent("watch-sync.json")
        let last = (try? Data(contentsOf: appliedURL)).flatMap { try? JSONDecoder().decode(Applied.self, from: $0) }
        if let last, sentAt <= last.sentAt { return false }

        let cache = SnapshotCache(containerURL: registry.containerURL)
        let before = registry.load()
        let withOtherToken = profiles.filter {
            !unreadableTokens.contains($0.id) && (try? tokenStore.loadToken(for: $0)) != usableToken(for: $0)
        }
        for profile in profiles {
            guard let known = before.profiles.first(where: { $0.id == profile.id }), known.baseURL != profile.baseURL else { continue }
            // Site numbers of the old address mean nothing at the new one.
            cache.deleteAll(for: profile.id)
        }

        // Demo Mode chosen on the Watch lasts until there is a server to show.
        let isOwnDemo = before.isDemoMode && last?.isDemoMode != true
        try registry.replaceProfiles(
            profiles, activeProfileID: activeProfileID, isDemoMode: isDemoMode || isOwnDemo && profiles.isEmpty
        )

        let after = registry.load()
        var hasChanged = !withOtherToken.isEmpty || after.profiles != before.profiles
            || after.activeProfileID != before.activeProfileID || after.isDemoMode != before.isDemoMode

        var failure: Error?
        func attempt(_ work: () throws -> Void) {
            do { try work() } catch { failure = failure ?? error }
        }
        for profile in profiles where !unreadableTokens.contains(profile.id) {
            attempt {
                if let token = usableToken(for: profile) {
                    if withOtherToken.contains(profile) { try tokenStore.save(token: token, for: profile) }
                } else {
                    // Also one for another address.
                    try tokenStore.deleteToken(for: profile.id)
                }
                // Only now: with the old token still there, the Watch would send a refused one again.
                if withOtherToken.contains(profile) { cache.deleteReportMetadata(for: profile.id) }
            }
        }
        for id in after.removedProfileIDs {
            cache.deleteAll(for: id)
            attempt {
                try tokenStore.deleteToken(for: id)
                try preferences.removeAll(for: id)
                try registry.finishRemoval(of: id)
            }
        }
        // Tokens the Watch's own list doesn't know: Qumara was installed again, or the list was damaged.
        var unknown: [UUID] = []
        attempt { unknown = try tokenStore.unknownProfileIDs(known: Set(profiles.map(\.id))) }
        for id in unknown {
            hasChanged = true
            cache.deleteAll(for: id)
            attempt {
                try preferences.removeAll(for: id)
                // Last: without the token, the next payload would no longer find the server.
                try tokenStore.deleteToken(for: id)
            }
        }
        for id in profiles.map(\.id) + [DemoDataProvider.demoProfileID] {
            guard let chosen = favourites[id] else { continue }
            attempt {
                var stored = preferences.load(profileID: id)
                guard stored.favourites != chosen else { return }
                hasChanged = true
                stored.favourites = chosen
                try preferences.save(stored, profileID: id)
            }
        }
        if let failure { throw failure }
        try JSONEncoder().encode(Applied(sentAt: sentAt, isDemoMode: isDemoMode)).write(to: appliedURL, options: .atomic)
        return hasChanged
    }

    /// Never one for another address than the server's.
    private func usableToken(for profile: ServerProfile) -> String? {
        tokenOrigins[profile.id] == profile.baseURL.serverOrigin ? tokens[profile.id] : nil
    }
}

/// Leaves tokens and addresses out, whoever prints the payload.
extension WatchSyncPayload: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        "WatchSyncPayload(servers: \(profiles.count), tokens: \(tokens.count), isDemoMode: \(isDemoMode), sentAt: \(sentAt))"
    }

    public var debugDescription: String { description }

    public var customMirror: Mirror {
        Mirror(self, children: ["servers": profiles.count, "tokens": tokens.count, "isDemoMode": isDemoMode, "sentAt": sentAt])
    }
}
