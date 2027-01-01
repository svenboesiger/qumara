import Foundation

/// The servers and Demo Mode as the Watch app has them in memory, and what a payload from the iPhone does to them.
public struct WatchSyncReceiver: Sendable {
    public private(set) var servers: [ServerProfile] = []
    public private(set) var isDemoMode = false

    private var activeProfileID: UUID?
    private let registry: ProfileRegistry
    private let tokenStore: any TokenStore
    private let preferences: SitePreferencesStore

    public init(registry: ProfileRegistry, tokenStore: any TokenStore, preferences: SitePreferencesStore) {
        self.registry = registry
        self.tokenStore = tokenStore
        self.preferences = preferences
        _ = read()
    }

    /// Takes over what the iPhone sent, and reads the files again in any case: at launch they may not have been readable,
    /// before the first unlock. Returns whether there is something new to show.
    /// - Parameter payload: `nil`, a damaged one, and one that isn't newer or has nothing new change nothing.
    public mutating func take(_ payload: WatchSyncPayload?) -> Bool {
        // What fails here is tried again with the next payload or at the next launch. There is nobody to tell, and the
        // rest was taken over.
        let hasApplied = payload.map {
            (try? $0.apply(registry: registry, tokenStore: tokenStore, preferences: preferences)) ?? true
        } ?? false
        return read() || hasApplied
    }

    /// Demo Mode chosen on the Watch, which works without an iPhone. It ends with the first payload that has a server.
    /// Returns whether it is on now and wasn't before.
    public mutating func startDemoMode() -> Bool {
        _ = try? registry.setDemoMode(true)
        return read()
    }

    /// Returns whether it differs from what was in memory. That stays when the file can't be read.
    private mutating func read() -> Bool {
        guard let saved = registry.loadSaved() else { return false }
        let isSame = saved.profiles == servers && saved.isDemoMode == isDemoMode && saved.activeProfileID == activeProfileID
        servers = saved.profiles
        isDemoMode = saved.isDemoMode
        activeProfileID = saved.activeProfileID
        return !isSame
    }
}
