import Foundation
import Observation
import UjelangCore

/// Which sites the overview shows. Not stored: every launch starts with all of them.
enum SiteFilter: Hashable, Sendable {
    case all
    case favourites
    case group(UUID)
}

/// The stored groups can't be read now, so nothing was added to them.
struct SiteGroupNotStored: Error {}

/// Observable state and cache-first loading logic for the cross-site overview screen.
@MainActor
@Observable
final class OverviewViewModel {
    let appState: AppState
    let screenLoad = ScreenLoad()

    var period: OverviewPeriod {
        didSet {
            if period != oldValue {
                appState.defaults?.set(period.rawValue, forKey: RememberedPeriods.overviewKey)
            }
        }
    }
    var searchText: String = ""
    private(set) var snapshot: OverviewSnapshot? {
        didSet {
            refreshCurrencies()
            resetFilterForAnotherServer()
        }
    }
    private(set) var isLoading: Bool = false
    private(set) var isShowingStaleData: Bool = false
    private(set) var errorMessage: String? {
        didSet {
            if errorMessage == nil {
                isTransportBlocked = false
                isWaitingForToken = false
            }
        }
    }
    /// `true` when the last failure was the transport policy refusing the server URL (for example a LAN
    /// address over plain HTTP): retrying cannot help, so the UI offers to edit the server instead.
    private(set) var isTransportBlocked: Bool = false
    /// `true` when the server came from another device and its token hasn't: it can be typed in as well.
    private(set) var isWaitingForToken = false
    /// Inline sparkline points per site ID, rebuilt once per `load()` off the main actor (never during rendering).
    private(set) var sparklines: [Int: [SparklinePoint]] = [:]
    /// Currency code per site ID, from the cached site list: the overview's rows don't carry it.
    private var currencies: [Int: String] = [:]

    private var chosenFilter: SiteFilter = .all
    /// The server the filter was chosen for.
    @ObservationIgnored
    private var filteredProfileID: UUID?

    @ObservationIgnored
    private let nowProvider: @Sendable () -> Date

    @ObservationIgnored
    private var loadGeneration: UInt = 0

    /// Where the snapshot on screen came from: a server can get another address.
    @ObservationIgnored
    private var snapshotAddress: URL?

    init(
        appState: AppState,
        period: OverviewPeriod = .today,
        snapshot: OverviewSnapshot? = nil,
        nowProvider: @escaping @Sendable () -> Date = Date.init
    ) {
        self.appState = appState
        self.period = period
        self.snapshot = snapshot
        self.filteredProfileID = snapshot?.profileID
        self.nowProvider = nowProvider
        if let snapshot {
            self.sparklines = Self.buildSparklines(
                siteIDs: snapshot.sites.map(\.id),
                period: period,
                isDemoMode: appState.isDemoMode,
                profileID: snapshot.profileID,
                cache: appState.snapshotCache,
                now: nowProvider()
            )
            refreshCurrencies()
        }
    }

    /// Name of the server on screen, shown as a quiet line under the title.
    var serverName: String? {
        if appState.isDemoMode {
            return String(localized: "Demo · Sample Data")
        }
        return appState.effectiveProfile?.name
    }

    var isSearchEnabled: Bool {
        (snapshot?.sites.count ?? 0) > 5
    }

    // MARK: - Favourites, groups and order

    /// The server on screen; while another one loads, still the one whose sites are shown.
    private var profileID: UUID? {
        snapshot?.profileID ?? appState.effectiveProfile?.id
    }

    var preferences: SitePreferences {
        profileID.map(appState.sitePreferences(of:)) ?? SitePreferences()
    }

    /// Whether there is anything to filter by: a group, or a favourite among the listed sites. While the sites
    /// load, every favourite counts, so that the chips don't come and go.
    var showsFilters: Bool {
        let preferences = preferences
        guard preferences.groups.isEmpty else { return true }
        guard let sites = snapshot?.sites else { return !preferences.favourites.isEmpty }
        return sites.contains { preferences.favourites.contains($0.id) }
    }

    /// `.all` when the chosen group is gone, or the last listed favourite of a server without groups.
    var filter: SiteFilter {
        get {
            let exists = switch chosenFilter {
            case .all: true
            case .favourites: showsFilters
            case let .group(id): preferences.groups.contains { $0.id == id }
            }
            return exists ? chosenFilter : .all
        }
        set { chosenFilter = newValue }
    }

    /// The group chosen as filter.
    var filteredGroup: SiteGroup? {
        guard case let .group(id) = filter else { return nil }
        return preferences.groups.first { $0.id == id }
    }

    /// The server's sites by name, for choosing the members of a group.
    var sitesByName: [SiteOverviewItem] {
        SitePreferences(sort: .name).ordered(snapshot?.sites ?? [], group: nil, favouritesOnly: false)
    }

    /// How many sites of the group the server has.
    func siteCount(of group: SiteGroup) -> Int {
        preferences.filtered(snapshot?.sites ?? [], group: group.id, favouritesOnly: false).count
    }

    func isFavourite(_ siteID: Int) -> Bool {
        preferences.favourites.contains(siteID)
    }

    func toggleFavourite(_ siteID: Int) {
        change { $0.toggleFavourite(siteID) }
    }

    func setSort(_ sort: SiteSort) {
        change { $0.sort = sort }
    }

    /// Throws `SiteGroupNameError`, or `SiteGroupNotStored` when there is no new group to open.
    @discardableResult
    func addGroup(named name: String) throws -> UUID {
        guard let id = try change({ try $0.addGroup(named: name) }), preferences.groups.contains(where: { $0.id == id }) else {
            throw SiteGroupNotStored()
        }
        return id
    }

    /// Throws `SiteGroupNameError`.
    func renameGroup(_ id: UUID, to name: String) throws {
        try change { try $0.renameGroup(id, to: name) }
    }

    func deleteGroup(_ id: UUID) {
        change { $0.deleteGroup(id) }
    }

    func setSite(_ siteID: Int, inGroup id: UUID, isIncluded: Bool) {
        change { $0.setSite(siteID, inGroup: id, isIncluded: isIncluded) }
    }

    @discardableResult
    private func change<Result>(_ change: (inout SitePreferences) throws -> Result) rethrows -> Result? {
        guard let profileID else { return nil }
        let result = try appState.updateSitePreferences(of: profileID, change)
        // A filter that fell back to all sites must not return with the next favourite.
        chosenFilter = filter
        return result
    }

    private func resetFilterForAnotherServer() {
        guard let shown = snapshot?.profileID, shown != filteredProfileID else { return }
        if filteredProfileID != nil {
            chosenFilter = .all
        }
        filteredProfileID = shown
    }

    // MARK: - Shown sites

    /// The sites on screen, in their order.
    var filteredSites: [SiteOverviewItem] {
        preferences.ordered(shownSites, group: nil, favouritesOnly: false)
    }

    /// What filter and search leave, in the server's order (busiest first).
    private var shownSites: [SiteOverviewItem] {
        let sites = preferences.filtered(
            snapshot?.sites ?? [], group: filteredGroup?.id, favouritesOnly: filter == .favourites
        )
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            return sites
        }
        return sites.filter { item in
            item.label.localizedCaseInsensitiveContains(query)
                || item.mainURL.localizedCaseInsensitiveContains(query)
        }
    }

    var totalVisits: Int {
        shownSites.reduce(0) { $0 + $1.visits }
    }

    var totalPreviousVisits: Int {
        shownSites.reduce(0) { $0 + $1.comparableVisits }
    }

    var totalPageviews: Int {
        shownSites.reduce(0) { $0 + $1.pageviews }
    }

    struct Revenue: Equatable {
        let amount: Double
        let currencyCode: String?
    }

    /// Revenue of the shown sites that earned something. `nil` when none did, or when several did and their
    /// currencies differ or aren't all known.
    var totalRevenue: Revenue? {
        let earned = shownSites.compactMap { site in
            site.revenue.flatMap { $0 > 0 ? Revenue(amount: $0, currencyCode: currencies[site.id]) : nil }
        }
        guard let first = earned.first else { return nil }
        guard earned.count == 1 || (first.currencyCode != nil && earned.allSatisfy { $0.currencyCode == first.currencyCode }) else {
            return nil
        }
        return Revenue(amount: earned.reduce(0) { $0 + $1.amount }, currencyCode: first.currencyCode)
    }

    /// Each shown site's part of the visits, biggest first.
    var visitShares: [(id: Int, fraction: Double)] {
        let total = Double(totalVisits)
        guard total > 0 else { return [] }
        return shownSites.map { (id: $0.id, fraction: Double($0.visits) / total) }
    }

    func currencyCode(for siteID: Int) -> String? {
        currencies[siteID]
    }

    private func refreshCurrencies() {
        guard let snapshot else {
            currencies = [:]
            return
        }
        let sites = snapshot.profileID == DemoDataProvider.demoProfileID
            ? DemoDataProvider.sites : appState.snapshotCache.loadSites(for: snapshot.profileID)
        currencies = Dictionary(
            sites.compactMap { site in site.currency.map { (site.id, $0) } }, uniquingKeysWith: { first, _ in first }
        )
    }

    var siteCount: Int {
        shownSites.count
    }

    /// Sparkline points for an inline site card: a lookup in `sparklines`, no disk access.
    func sparkline(for siteID: Int) -> [SparklinePoint] {
        sparklines[siteID] ?? []
    }

    /// Reads (or, in Demo Mode, computes) the sparklines for every site of the current snapshot once,
    /// off the main actor, and assigns them unless a newer load started meanwhile.
    private func refreshSparklines() async {
        let generation = loadGeneration
        guard let snapshot else {
            sparklines = [:]
            return
        }
        let siteIDs = snapshot.sites.map(\.id)
        let period = period
        let isDemoMode = appState.isDemoMode
        let profileID = snapshot.profileID
        let cache = appState.snapshotCache
        let now = nowProvider()
        let built = await Task.detached(priority: .userInitiated) {
            Self.buildSparklines(
                siteIDs: siteIDs,
                period: period,
                isDemoMode: isDemoMode,
                profileID: profileID,
                cache: cache,
                now: now
            )
        }.value
        guard generation == loadGeneration else {
            return
        }
        sparklines = built
    }

    nonisolated private static func buildSparklines(
        siteIDs: [Int],
        period: OverviewPeriod,
        isDemoMode: Bool,
        profileID: UUID,
        cache: SnapshotCache,
        now: Date
    ) -> [Int: [SparklinePoint]] {
        let preferredPreset: DatePreset = switch period {
        case .last30: .last30
        case .month: .month
        case .last7: .last7
        case .today, .yesterday, .week: .today
        }
        let candidates: [DatePreset] = switch preferredPreset {
        case .last30: [.last30, .month, .today]
        case .month: [.month, .last30, .today]
        case .last7: [.last7, .today]
        default: [.today]
        }

        var result: [Int: [SparklinePoint]] = [:]
        for siteID in siteIDs {
            if isDemoMode {
                result[siteID] = DemoDataProvider.dashboardSnapshot(
                    siteID: siteID,
                    preset: preferredPreset,
                    now: now
                ).sparkline
                continue
            }
            for preset in candidates {
                if let points = cache.loadDashboard(profileID: profileID, siteID: siteID, preset: preset)?.sparkline {
                    result[siteID] = points
                    break
                }
            }
        }
        return result
    }

    func load(forceRefresh: Bool = false) async {
        await loadSnapshot(forceRefresh: forceRefresh)
        await refreshSparklines()
    }

    /// - Parameter forceRefresh: `true` for pull-to-refresh and retry: the snapshot already on screen stays
    ///   (it is not swapped for the cache copy) while the network request runs.
    private func loadSnapshot(forceRefresh: Bool) async {

        if appState.shouldShowWelcome {
            loadGeneration &+= 1
            snapshot = nil
            isLoading = false
            isShowingStaleData = false
            errorMessage = nil
            return
        }

        if appState.isDemoMode {
            loadGeneration &+= 1
            snapshot = DemoDataProvider.overviewSnapshot(period: period, now: nowProvider())
            isLoading = false
            isShowingStaleData = false
            errorMessage = nil
            return
        }

        guard let profile = appState.effectiveProfile else {
            loadGeneration &+= 1
            snapshot = nil
            isLoading = false
            isShowingStaleData = false
            errorMessage = nil
            return
        }

        loadGeneration &+= 1
        let generation = loadGeneration
        let targetProfileID = profile.id
        let targetPeriod = period

        if snapshot?.profileID != targetProfileID || snapshot?.period != targetPeriod
            || (snapshotAddress ?? profile.baseURL) != profile.baseURL
        {
            snapshot = nil
        }
        snapshotAddress = profile.baseURL
        errorMessage = nil
        isShowingStaleData = false

        let cachedBeforeFetch = appState.snapshotCache.loadOverview(profileID: targetProfileID, period: targetPeriod)
        if let cachedBeforeFetch, !(forceRefresh && snapshot != nil) {
            snapshot = cachedBeforeFetch
            await refreshSparklines()
        }
        // A "today" snapshot fetched on an earlier day is yesterday's numbers: flag it until fresh data arrives.
        if targetPeriod == .today, let shown = snapshot,
           !Calendar.current.isDate(shown.fetchedAt, inSameDayAs: nowProvider())
        {
            isShowingStaleData = true
        }

        let storedToken = (try? appState.tokenStore.loadToken(for: profile))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let token = storedToken, !token.isEmpty else {
            errorMessage = appState.missingTokenMessage(for: profile)
            isWaitingForToken = appState.isCloudSyncEnabled
            isShowingStaleData = (snapshot != nil)
            isLoading = false
            return
        }

        isLoading = true

        do {
            let zones = appState.snapshotCache.loadSites(for: profile.id).timeZonesByID
            let sites = try await appState.ask(profile, token: token, ofAllSites: true) {
                try await $0.topSitesOverview(
                    profile: profile, token: token, period: targetPeriod, toDate: .exact, timeZones: zones
                )
            }
            try Task.checkCancellation()

            guard generation == loadGeneration,
                  !appState.isDemoMode,
                  appState.effectiveProfile?.id == targetProfileID,
                  period == targetPeriod
            else {
                return
            }

            let fresh = OverviewSnapshot(
                profileID: targetProfileID,
                period: targetPeriod,
                sites: sites,
                fetchedAt: nowProvider()
            )
            try? appState.snapshotCache.saveOverview(fresh)
            if targetPeriod != .yesterday {
                let mappedSites = sites.map {
                    MatomoSite(id: $0.id, name: $0.label, mainURL: $0.mainURL)
                }
                if !mappedSites.isEmpty {
                    try? appState.snapshotCache.saveOverviewSites(mappedSites, for: targetProfileID)
                    appState.sitesSaved(for: targetProfileID)
                }
                // Widgets read these caches; reload them only when the numbers actually changed.
                if targetPeriod == .today || targetPeriod == .week || targetPeriod == .month,
                   !fresh.hasSameData(as: cachedBeforeFetch)
                {
                    appState.refreshWidgets()
                }
            }
            snapshot = fresh
            isShowingStaleData = false
            errorMessage = nil
            isLoading = false
            if let check = appState.checkSiteList(of: targetProfileID, now: nowProvider()) {
                // The list may bring currencies; the numbers don't wait for it.
                Task { [weak self] in
                    await check.value
                    self?.refreshCurrencies()
                }
            }
        } catch is CancellationError {
            // Also the old server's answer after an edit, which itself makes the screen load again.
            if generation == loadGeneration {
                isLoading = false
            }
        } catch where Task.isCancelled {
            if generation == loadGeneration {
                isLoading = false
            }
        } catch {
            guard generation == loadGeneration,
                  !appState.isDemoMode,
                  appState.effectiveProfile?.id == targetProfileID,
                  period == targetPeriod
            else {
                return
            }

            errorMessage = appState.recordRedactedFailure(error, profile: profile, token: token)
            if case .insecureTransportBlocked = error as? MatomoError {
                isTransportBlocked = true
            }
            isShowingStaleData = (snapshot != nil)
            isLoading = false
        }
    }
}

extension AppState {
    /// Redacts any secret token from `error`, logs diagnostics on `AppState`, and returns user-safe error text.
    func recordRedactedFailure(_ error: Error, profile: ServerProfile, token: String?) -> String {
        let rawDescription = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        let tokens = token.map { [$0] } ?? []
        let redacted = TokenRedactor.redact(rawDescription, knownTokens: tokens)
        let diagnosticError: Error = (redacted == rawDescription)
            ? error
            : MatomoError.networkError(detail: redacted)

        recordDiagnostic(
            error: diagnosticError,
            host: profile.baseURL.host(percentEncoded: false),
            authStyle: profile.authStyle
        )
        return redacted
    }
}
