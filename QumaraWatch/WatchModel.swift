import Foundation
import Observation
import UjelangCore

/// A site's screen.
struct WatchSiteRoute: Hashable, Sendable {
    let profileID: UUID
    let siteID: Int
}

/// What a screen loads, as the identity of its loading: SwiftUI starts it anew when this changes.
struct WatchLoading: Hashable {
    /// `nil` for the list. Part of it, as a tap on another site's complication changes nothing else.
    let route: WatchSiteRoute?
    /// Only the screen in front loads, and only while the app is active.
    let isOn: Bool
    let generation: Int
}

/// What the Watch's screens show and when they load. Everything goes through the widget loader, so its cache, its limits
/// for a refused token and Demo Mode hold here, too. It never uses `forceNetwork`, which would ask with a refused token
/// again.
@MainActor
@Observable
final class WatchModel {
    static let refreshInterval: TimeInterval = 60
    static let liveInterval: TimeInterval = 30

    var path: [WatchSiteRoute] = [] {
        didSet {
            var opened: [WatchSiteRoute: URL] = [:]
            for route in path {
                opened[route] = addresses[route] ?? servers().first { $0.id == route.profileID }?.baseURL
            }
            addresses = opened
        }
    }
    private(set) var sites: WatchSitesContent?
    /// Counts the changes of servers: screens load again.
    private(set) var generation = 0

    private var siteEntries: [WatchSiteRoute: SiteWidgetEntryData] = [:]
    private var liveEntries: [WatchSiteRoute: LiveWidgetEntryData] = [:]
    private var problems: [WatchSiteRoute: WatchProblem] = [:]

    private enum Request: Hashable, Sendable {
        case sites
        case site(WatchSiteRoute)
        case live(WatchSiteRoute)
    }

    @ObservationIgnored private let loader: WidgetDataLoader
    @ObservationIgnored private let liveLoader: WidgetDataLoader
    @ObservationIgnored private let preferences: SitePreferencesStore
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private var limit = WatchRefreshLimit<Request>()
    @ObservationIgnored private var running: [Request: Task<Void, Never>] = [:]
    @ObservationIgnored private var hasNewNumbers = false
    /// The address each open site's server had when the site was opened.
    @ObservationIgnored private var addresses: [WatchSiteRoute: URL] = [:]
    @ObservationIgnored private let servers: @MainActor () -> [ServerProfile]

    /// - Parameters:
    ///   - servers: the ones the Watch has now.
    ///   - loader: one that takes cached numbers up to this age for fresh.
    init(
        servers: @escaping @MainActor () -> [ServerProfile], preferences: SitePreferencesStore, now: @escaping @MainActor () -> Date = { Date() },
        loader: (TimeInterval) -> WidgetDataLoader
    ) {
        self.servers = servers
        self.preferences = preferences
        self.now = now
        self.loader = loader(Self.refreshInterval)
        liveLoader = loader(Self.liveInterval)
    }

    func content(of route: WatchSiteRoute) -> WatchSiteContent? {
        siteEntries[route].map { WatchSiteContent(site: $0, live: liveEntries[route], problem: problems[route]) }
    }

    // MARK: - Navigation

    /// A complication was tapped. A server that is gone leads to the list.
    func open(_ url: URL, servers: [ServerProfile]) {
        guard let route = DeepLinkRoute(url: url) else { return }
        if case let .site(profileID, siteID) = route,
           // A complication can show a demo site next to real ones.
           profileID == DemoDataProvider.demoProfileID || servers.contains(where: { $0.id == profileID })
        {
            path = [WatchSiteRoute(profileID: profileID, siteID: siteID)]
        } else {
            path = []
        }
    }

    /// The iPhone sent other servers, tokens or favourites, or Demo Mode began: nothing loaded before counts any more.
    func startOver(servers: [ServerProfile], isDemoMode: Bool) {
        generation += 1
        sites = nil
        siteEntries = [:]
        liveEntries = [:]
        problems = [:]
        limit.reset()
        running = [:]
        path = path.filter { route in
            if route.profileID == DemoDataProvider.demoProfileID { return isDemoMode }
            guard let server = servers.first(where: { $0.id == route.profileID }) else { return false }
            // At a new address the same number is another site.
            return addresses[route] ?? server.baseURL == server.baseURL
        }
    }

    // MARK: - Loading

    /// - Parameter route: `nil` for the list.
    func loading(of route: WatchSiteRoute?, isActive: Bool) -> WatchLoading {
        WatchLoading(route: route, isOn: isActive && path.last == route, generation: generation)
    }

    func follow(_ loading: WatchLoading) async {
        guard loading.isOn else { return }
        if let route = loading.route { await followSite(route) } else { await followSites() }
    }

    /// Runs as long as the list is visible and the app active.
    func followSites() async {
        while !Task.isCancelled {
            await refreshSites()
            try? await Task.sleep(for: .seconds(Self.refreshInterval))
        }
    }

    /// Runs as long as the site's screen is visible and the app active. One request after the other: a token that was
    /// refused must not be sent with the next one.
    func followSite(_ route: WatchSiteRoute) async {
        while !Task.isCancelled {
            await refreshSite(route)
            guard !Task.isCancelled else { return }
            await refreshLive(route)
            try? await Task.sleep(for: .seconds(Self.liveInterval))
        }
    }

    func refreshSites() async {
        await once(.sites) { [self] generation in
            if sites == nil {
                let cached = await loadSites(.cacheOnly)
                if generation == self.generation, cached.status.noDataReason == nil { show(cached, problem: nil) }
            }
            guard generation == self.generation, limit.mayAsk(.sites, every: Self.refreshInterval, now: now()) else { return }
            let entry = await loadSites(.cacheIfFresh)
            guard generation == self.generation else { return }
            show(entry, problem: loader.watchProblem(profileID: entry.profileID, siteID: nil, status: entry.status))
        }
    }

    private func loadSites(_ policy: WidgetLoadPolicy) async -> TopSitesWidgetEntryData {
        await loader.loadTopSitesEntry(pinnedProfileID: nil, periodOverride: .day, limit: .max, policy: policy, now: now())
    }

    private func show(_ entry: TopSitesWidgetEntryData, problem: WatchProblem?) {
        let content = WatchSitesContent(
            entry: entry, favourites: preferences.load(profileID: entry.profileID).favourites, problem: problem
        )
        if entry.status == .live, content != sites { hasNewNumbers = true }
        sites = content
    }

    func refreshSite(_ route: WatchSiteRoute) async {
        await once(.site(route)) { [self] generation in
            if siteEntries[route] == nil {
                let cached = await loadSite(route, .cacheOnly)
                if generation == self.generation, cached.status.noDataReason == nil { show(cached, on: route, problem: nil) }
            }
            guard generation == self.generation, limit.mayAsk(.site(route), every: Self.refreshInterval, now: now()) else { return }
            let entry = await loadSite(route, .cacheIfFresh)
            guard generation == self.generation else { return }
            show(entry, on: route, problem: loader.watchProblem(profileID: route.profileID, siteID: route.siteID, status: entry.status))
        }
    }

    private func loadSite(_ route: WatchSiteRoute, _ policy: WidgetLoadPolicy) async -> SiteWidgetEntryData {
        await loader.loadSiteEntry(
            pinnedProfileID: route.profileID, pinnedSiteID: route.siteID, includeTopPages: false, policy: policy, now: now()
        )
    }

    private func show(_ entry: SiteWidgetEntryData, on route: WatchSiteRoute, problem: WatchProblem?) {
        // For a server that is gone the loader answers with another one.
        guard entry.profileID == route.profileID else { return }
        if entry.status == .live, entry != siteEntries[route] { hasNewNumbers = true }
        siteEntries[route] = entry
        problems[route] = problem
    }

    func refreshLive(_ route: WatchSiteRoute) async {
        await once(.live(route)) { [self] generation in
            guard generation == self.generation, limit.mayAsk(.live(route), every: Self.liveInterval, now: now()) else { return }
            let entry = await liveLoader.loadLiveEntry(
                pinnedProfileID: route.profileID, pinnedSiteID: route.siteID, policy: .cacheIfFresh, now: now()
            )
            guard generation == self.generation, entry.profileID == route.profileID else { return }
            liveEntries[route] = entry
            // This request can be the one that is refused. A failed one only makes the counter old.
            switch loader.watchProblem(profileID: route.profileID, siteID: route.siteID, status: entry.status) {
            case .token: problems[route] = .token
            case .site: problems[route] = .site
            case .noSites, .connection, nil: break
            }
        }
    }

    /// Lets a request finish when its screen goes away, so that it is not asked again, and joins one that is running.
    private func once(_ request: Request, _ work: @escaping @MainActor (_ generation: Int) async -> Void) async {
        if let task = running[request] { return await task.value }
        let generation = generation
        let task = Task { await work(generation) }
        running[request] = task
        await task.value
        if running[request] == task { running[request] = nil }
    }

    // MARK: - Complications

    /// Whether the complications have something to take from the cache. Asking resets it.
    func takeNewNumbers() -> Bool {
        defer { hasNewNumbers = false }
        return hasNewNumbers
    }
}
