import CoreSpotlight
import UjelangCore

/// The system's search as the app uses it. Each call says whether it was carried out.
protocol SearchIndexing: Sendable {
    /// Writes a server's entries and takes away the stale ones, named by their identifiers.
    func replace(domain: String, with entries: [SpotlightEntry], removing stale: [String]) async -> Bool
    func remove(domain: String) async -> Bool
    func removeAll() async -> Bool
}

/// Spotlight on this device. A device without it has nothing to change.
struct CoreSpotlightIndex: SearchIndexing {
    /// What the system hands the app when someone opens an entry.
    static let activityType = CSSearchableItemActionType

    /// The new entries first: when that fails, the old ones are still there.
    func replace(domain: String, with entries: [SpotlightEntry], removing stale: [String]) async -> Bool {
        await attempt { index in
            try await index.indexSearchableItems(entries.map(Self.item))
            if !stale.isEmpty {
                try await index.deleteSearchableItems(withIdentifiers: stale)
            }
        }
    }

    func remove(domain: String) async -> Bool {
        await attempt { try await $0.deleteSearchableItems(withDomainIdentifiers: [domain]) }
    }

    func removeAll() async -> Bool {
        await attempt { try await $0.deleteAllSearchableItems() }
    }

    private func attempt(_ change: (CSSearchableIndex) async throws -> Void) async -> Bool {
        guard CSSearchableIndex.isIndexingAvailable() else { return true }
        do {
            try await change(CSSearchableIndex.default())
            return true
        } catch {
            return false
        }
    }

    static func item(for entry: SpotlightEntry) -> CSSearchableItem {
        let attributes = CSSearchableItemAttributeSet(contentType: .item)
        attributes.title = entry.title
        attributes.contentDescription = entry.subtitle
        attributes.keywords = entry.keywords
        let item = CSSearchableItem(uniqueIdentifier: entry.id, domainIdentifier: entry.domain, attributeSet: attributes)
        // The system would drop it after a month.
        item.expirationDate = .distantFuture
        return item
    }
}

/// What `AppState` knows about the search index.
struct SpotlightState {
    /// The last change: the next one waits for it, so that they arrive in order.
    var work: Task<Void, Never>?
    /// What was written per server in this launch: a list that didn't change isn't written again.
    var indexed: [UUID: [SpotlightEntry]] = [:]
    /// What is on its way to the index.
    var pending: [UUID: [SpotlightEntry]] = [:]
    /// The domains whose removal is on its way.
    var removing: Set<String> = []
    var isRemovingAll = false
    /// The site IDs per domain that the index may hold, kept across launches: what to take away when a list got
    /// shorter, a server is gone or the switch goes off, and what to try again when that failed.
    var sites: [String: [Int]] = [:]
}

private struct SearchIndexIssue: LocalizedError {
    var errorDescription: String? { String(localized: "Spotlight could not be updated. Qumara tries again later.") }
}

extension AppState {
    static let spotlightEnabledKey = "spotlightEnabled"
    static let spotlightSitesKey = "spotlightSites"

    /// At launch, and again when the app's files could not be read then.
    func readSpotlightSettings() {
        isSpotlightEnabled = defaults?.object(forKey: Self.spotlightEnabledKey) as? Bool ?? true
        let saved = defaults?.dictionary(forKey: Self.spotlightSitesKey) as? [String: [Int]] ?? [:]
        spotlight.sites.merge(saved) { Array(Set($0 + $1)).sorted() }
    }

    /// Off: nothing of the app is in the system's search. On: every server's saved sites are.
    func setSpotlight(_ enabled: Bool) {
        guard enabled != isSpotlightEnabled else { return }
        isSpotlightEnabled = enabled
        defaults?.set(enabled, forKey: Self.spotlightEnabledKey)
        syncSearchIndex()
    }

    /// Call after a server's site list was saved, or its name changed: the search lists what is saved now. Never the
    /// demo server, which is not among `profiles`. A list that is in the index or on its way there is not written again.
    func sitesSaved(for profileID: UUID) {
        guard isSpotlightEnabled, let profile = profiles.first(where: { $0.id == profileID }) else { return }
        let domain = profile.id.uuidString
        let sites = snapshotCache.loadSites(for: profileID)
        let entries = SpotlightEntries.make(profile: profile, sites: sites)
        if let current = spotlight.pending[profileID] ?? spotlight.indexed[profileID] {
            guard current != entries else { return }
        }
        guard !entries.isEmpty else {
            spotlight.indexed[profileID] = nil
            spotlight.pending[profileID] = nil
            return removeDomain(domain)
        }
        let ids = sites.map(\.id)
        let known = spotlight.sites[domain] ?? []
        let stale = known.filter { !ids.contains($0) }.map { "\(domain):\($0)" }
        spotlight.pending[profileID] = entries
        // Until it is known to have worked, the index may hold the old ones and the new ones.
        noteSites(Array(Set(known + ids)).sorted(), in: domain)
        updateSearchIndex({ await $0.replace(domain: domain, with: entries, removing: stale) }) { [self] isDone in
            let isLatest = spotlight.pending[profileID] == entries
            if isLatest {
                spotlight.pending[profileID] = nil
            }
            // A server deleted or a switch turned off meanwhile has its own change on the way.
            guard isDone, isLatest, isSpotlightEnabled, profiles.contains(where: { $0.id == profileID }) else { return }
            spotlight.indexed[profileID] = entries
            noteSites(Array(Set(ids)).sorted(), in: domain)
        }
    }

    /// Puts the index in step with the servers and their saved site lists: at launch, when the app becomes active,
    /// after an alert check and when the switch changes. What a widget or a check saved meanwhile is listed, what a
    /// deleted server left behind is removed, and what failed the last time is tried again.
    func syncSearchIndex() {
        guard isSpotlightEnabled else {
            spotlight.indexed = [:]
            guard !spotlight.sites.isEmpty, !spotlight.isRemovingAll else { return }
            spotlight.isRemovingAll = true
            let domains = Array(spotlight.sites.keys)
            updateSearchIndex({ await $0.removeAll() }) { [self] isDone in
                spotlight.isRemovingAll = false
                guard isDone else { return }
                spotlight.indexed = [:]
                for domain in domains where !isPending(domain) {
                    noteSites(nil, in: domain)
                }
            }
            return
        }
        let servers = Set(profiles.map(\.id.uuidString))
        // A list that can't be read now is empty, and nobody deleted its servers.
        let isListKnown = !profiles.isEmpty || profileRegistry.loadSaved() != nil
        for domain in spotlight.sites.keys where isListKnown && !servers.contains(domain) {
            removeDomain(domain)
        }
        for profile in profiles {
            sitesSaved(for: profile.id)
        }
    }

    /// For a server that was deleted, here or on another device.
    func removeFromSearchIndex(_ profileID: UUID) {
        spotlight.indexed[profileID] = nil
        spotlight.pending[profileID] = nil
        removeDomain(profileID.uuidString)
    }

    /// Returns when the search index has taken every change made so far.
    func searchIndexSettled() async {
        await spotlight.work?.value
    }

    private func removeDomain(_ domain: String) {
        guard spotlight.sites[domain] != nil, !spotlight.removing.contains(domain) else { return }
        spotlight.removing.insert(domain)
        updateSearchIndex({ await $0.remove(domain: domain) }) { [self] isDone in
            spotlight.removing.remove(domain)
            if isDone, !isPending(domain) {
                noteSites(nil, in: domain)
            }
        }
    }

    private func isPending(_ domain: String) -> Bool {
        spotlight.pending.keys.contains { $0.uuidString == domain }
    }

    private func noteSites(_ ids: [Int]?, in domain: String) {
        guard spotlight.sites[domain] != ids else { return }
        spotlight.sites[domain] = ids
        defaults?.set(spotlight.sites, forKey: Self.spotlightSitesKey)
    }

    /// A change that fails is noted for the diagnostics and made again at the next occasion, see `syncSearchIndex`.
    private func updateSearchIndex(
        _ change: @escaping @Sendable (any SearchIndexing) async -> Bool, then finish: @escaping @MainActor (Bool) -> Void
    ) {
        let previous = spotlight.work
        spotlight.work = Task { [searchIndex] in
            await previous?.value
            let isDone = await change(searchIndex)
            if !isDone {
                recordDiagnostic(error: SearchIndexIssue(), host: nil, authStyle: nil)
            }
            finish(isDone)
        }
    }

    /// Opens the site of the search entry that was tapped. Returns whether something was opened, see `handleDeepLink`.
    @discardableResult
    func handleSpotlightActivity(_ activity: NSUserActivity, now: Date = Date()) -> Bool {
        guard activity.activityType == CSSearchableItemActionType,
              let identifier = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
              let route = SpotlightEntries.route(forIdentifier: identifier)
        else {
            return false
        }
        return handleDeepLink(route.url, now: now)
    }
}
