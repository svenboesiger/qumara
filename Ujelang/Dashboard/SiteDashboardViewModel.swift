import Foundation
import Observation
import UjelangCore

/// Observable state and cache-first loading logic for a single Matomo site dashboard.
@MainActor
@Observable
final class SiteDashboardViewModel {
    let appState: AppState
    let screenLoad = ScreenLoad()

    private(set) var profileID: UUID
    private(set) var site: MatomoSite
    private(set) var availableSites: [MatomoSite] = []
    /// The preset or custom range on screen.
    var range: DashboardRange {
        didSet {
            if let preset = range.preset, range != oldValue {
                appState.defaults?.set(preset.rawValue, forKey: RememberedPeriods.dashboardKey)
            }
        }
    }
    /// The selected preset; `nil` while a custom range is shown. Setting it selects that preset.
    var preset: DatePreset? {
        get { range.preset }
        set {
            if let newValue {
                range = .preset(newValue)
            }
        }
    }
    /// The visits of each hour of Today or Yesterday, with what they were asked for.
    struct DayHours {
        let profileID: UUID
        let siteID: Int
        let range: DashboardRange
        let segment: String?
        let rows: [HourRow]
    }

    private(set) var hours: DayHours?
    /// The trend chart's metric; kept in memory for the screen's lifetime only.
    var chartMetric: ChartMetric = .visits
    /// Segment chosen per site, in memory only (never saved, never used by widgets).
    private var segmentsBySite: [Int: SavedSegment] = [:]
    /// The site's saved segments (`SegmentEditor.getAll`); `nil` until loaded, empty hides the filter chip.
    private(set) var availableSegments: [SavedSegment]?
    @ObservationIgnored
    private var segmentsSiteID: Int?

    /// The segment the dashboard and its reports are filtered by; `nil` for all visits.
    var selectedSegment: SavedSegment? {
        get { segmentsBySite[site.id] }
        set { segmentsBySite[site.id] = newValue }
    }

    /// The selected segment's definition, as sent to Matomo and used in cache keys.
    var segmentDefinition: String? {
        selectedSegment?.definition
    }

    /// `true` when a segment is selected and Matomo returned no visits for it: on servers that don't
    /// archive segments in the browser, a segment that isn't pre-processed comes back empty.
    var isSegmentEmpty: Bool {
        guard selectedSegment != nil, let snapshot, snapshot.segment == segmentDefinition else {
            return false
        }
        return snapshot.summary.visits == 0 && snapshot.sparkline.allSatisfy { $0.visits == 0 }
    }
    private(set) var snapshot: SiteDashboardSnapshot?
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
    /// `true` when the last failure was the transport policy refusing the server URL: retrying cannot help.
    private(set) var isTransportBlocked: Bool = false
    /// `true` when the server came from another device and its token hasn't: it can be typed in as well.
    private(set) var isWaitingForToken = false
    /// `true` after a load that found no token, or whose token or visits the server refused: until a load succeeds,
    /// nothing more is asked of the server, also not by the Ask screen. A server that can't be reached refuses nothing.
    private(set) var isAccessRefused = false
    /// Visitors in the last 30 minutes (`Live.getCounters`) while polling for "today"; `nil` hides the pill.
    /// Held in memory only, never cached.
    private(set) var liveVisitors: Int?
    /// Goals card data, loaded after the dashboard so it never delays it. `nil` or no goals hides the card.
    private(set) var goals: GoalsSnapshot?
    /// Ecommerce card data, only ever loaded for a shop. Use `visibleEcommerce` to show it.
    private var ecommerce: EcommerceSnapshot?
    /// AI traffic card data, loaded after the dashboard. Belongs to one site, range and segment; use
    /// `visibleAIAssistants` to show it.
    private(set) var aiAssistants: AIAssistantsViewModel?
    /// "What changed" card data. Belongs to one site, range and segment; use `visibleMovers` to show it.
    private var movers: MoversViewModel?
    /// The monthly visits target of the site on screen, as stored; `nil` hides its card. Changed by `setTarget` and
    /// `removeTarget` only.
    private(set) var target: SiteTarget?
    /// The days the target is measured against; use `targetProgress` to show them.
    private var targetDays: TargetDays?
    /// The year the "Year in Review" card is about; `nil` hides it: out of season, or hidden for this site and year.
    private(set) var yearInReviewCard: Int?
    /// The sites whose card was hidden in Demo Mode. Never saved.
    private var demoSitesWithoutYearCard: Set<Int> = []
    /// What Demo Mode's targets were changed to on this screen, by site; `.some(nil)` is a removed one. Never saved.
    private var demoTargets: [Int: SiteTarget?] = [:]

    private struct TargetDays {
        let profileID: UUID
        let siteID: Int
        /// `MatomoAPIClient.targetDays`: the last 31 days, today last.
        let days: [SparklinePoint]
        let fetchedAt: Date
    }

    /// How long the month's days are shown before a load asks for them again; a pull to refresh always asks.
    static let targetRefreshInterval: TimeInterval = 5 * 60

    private struct ServerReports {
        let profileID: UUID
        let siteID: Int
        /// `AppState.reportListRevisions` of the server when this was read.
        let revision: Int?
        let descriptors: [BreakdownDescriptor]
        /// The reports of the campaign plugin; none on a server without it.
        var campaigns: [BreakdownDescriptor] = []
    }

    /// The newest custom dimensions and campaign reports and the site they belong to; use `serverDescriptors` and
    /// `campaignDescriptors` to show them.
    private var serverReports: ServerReports?

    static let livePollInterval: Duration = .seconds(30)

    @ObservationIgnored
    private let liveSleep: @Sendable (Duration) async throws -> Void

    @ObservationIgnored
    private let nowProvider: @Sendable () -> Date

    @ObservationIgnored
    private var loadGeneration: UInt = 0

    /// The cards still loading after a pull to refresh.
    @ObservationIgnored
    private var optionalCards: Task<Void, Never>?
    /// Changes with every load and when the screen closes; the optional cards only follow their own load.
    @ObservationIgnored
    private var optionalCardsGeneration: UInt = 0

    init(
        appState: AppState,
        profileID: UUID,
        site: MatomoSite,
        preset: DatePreset = .today,
        range: DashboardRange? = nil,
        snapshot: SiteDashboardSnapshot? = nil,
        nowProvider: @escaping @Sendable () -> Date = Date.init,
        liveSleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.appState = appState
        self.liveSleep = liveSleep
        self.profileID = profileID
        self.site = site
        self.range = range ?? .preset(preset)
        self.snapshot = snapshot
        self.nowProvider = nowProvider
        refreshAvailableSites()
        readTarget()
        readYearInReviewCard()
    }

    convenience init(
        appState: AppState,
        destination: SiteDestination,
        preset: DatePreset = .today,
        range: DashboardRange? = nil,
        snapshot: SiteDashboardSnapshot? = nil,
        nowProvider: @escaping @Sendable () -> Date = Date.init,
        liveSleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.init(
            appState: appState,
            profileID: destination.profileID,
            site: destination.site,
            preset: preset,
            range: range,
            snapshot: snapshot,
            nowProvider: nowProvider,
            liveSleep: liveSleep
        )
    }

    var effectivePageviews: (label: String, value: Int)? {
        snapshot?.effectivePageviews
    }

    var isDemoProfile: Bool {
        profileID == DemoDataProvider.demoProfileID || appState.isDemoMode
    }

    func selectSite(_ destinationSite: MatomoSite) {
        let newSite = Self.withListedValues(destinationSite, from: availableSites)
        guard newSite != site else {
            return
        }
        let siteIDChanged = newSite.id != site.id
        site = newSite
        if !availableSites.contains(where: { $0.id == newSite.id }) {
            availableSites.append(newSite)
        }
        if siteIDChanged {
            availableSegments = nil
            loadGeneration &+= 1
            snapshot = nil
            goals = nil
            ecommerce = nil
            isLoading = false
            errorMessage = nil
            isShowingStaleData = false
            isAccessRefused = false
            liveVisitors = nil
            readTarget()
            readYearInReviewCard()
        }
    }

    func syncDestination(_ destination: SiteDestination) {
        if destination.profileID != profileID {
            loadGeneration &+= 1
            profileID = destination.profileID
            site = destination.site
            segmentsBySite = [:]
            availableSegments = nil
            snapshot = nil
            goals = nil
            ecommerce = nil
            isLoading = false
            errorMessage = nil
            isShowingStaleData = false
            isAccessRefused = false
            liveVisitors = nil
            refreshAvailableSites()
            readTarget()
            readYearInReviewCard()
        } else {
            selectSite(destination.site)
        }
    }

    private func refreshAvailableSites() {
        let baseSites: [MatomoSite] = isDemoProfile
            ? DemoDataProvider.sites
            : appState.snapshotCache.loadSites(for: profileID)

        let merged = baseSites.contains(where: { $0.id == site.id })
            ? baseSites
            : baseSites + [site]

        if availableSites != merged {
            availableSites = merged
        }
        let known = Self.withListedValues(site, from: merged)
        if known != site {
            site = known
        }
    }

    /// `site` with the currency, time zone and shop flag of the site list. The overview opens a site without
    /// them, and the list may be newer than what the screen was opened with.
    private static func withListedValues(_ site: MatomoSite, from sites: [MatomoSite]) -> MatomoSite {
        MatomoSite(id: site.id, name: site.name, mainURL: site.mainURL)
            .filled(from: sites.first { $0.id == site.id })
            .filled(from: site)
    }

    /// How `load()` ended.
    enum LoadOutcome {
        case loaded
        /// The dashboard could not be loaded, but the server answers and accepts the token.
        case failed
        /// The token is missing or refused, the visits are refused, or the server can't be reached: asking for more is pointless, and
        /// Matomo locks an address out after too many refused requests.
        case blocked
        /// Cancelled, or replaced by a newer load.
        case superseded
    }

    /// Everything the screen shows, for every way it loads: the dashboard first, then the optional cards, so
    /// they never delay it.
    func loadAll(forceRefresh: Bool = false) async {
        cancelOptionalCards()
        let generation = optionalCardsGeneration
        let outcome = await load(forceRefresh: forceRefresh)
        noteForRating(outcome)
        guard generation == optionalCardsGeneration else {
            return
        }
        await loadOptionalCards(after: outcome, forceRefresh: forceRefresh)
    }

    /// Pull to refresh: ends when the dashboard is there. The optional cards follow in a task of their own,
    /// until `cancelOptionalCards()` or the next load.
    func refresh() async {
        cancelOptionalCards()
        let generation = optionalCardsGeneration
        let outcome = await load(forceRefresh: true)
        noteForRating(outcome)
        guard !Task.isCancelled, outcome != .superseded, generation == optionalCardsGeneration else {
            return
        }
        optionalCards = Task {
            await loadOptionalCards(after: outcome, forceRefresh: true)
            if generation == optionalCardsGeneration {
                optionalCards = nil
            }
        }
    }

    private func noteForRating(_ outcome: LoadOutcome) {
        if !isDemoProfile, outcome != .superseded {
            appState.ratingPrompt?.dashboardLoaded(outcome == .loaded)
        }
    }

    /// Gives up the cards a pull to refresh is still loading, and those that would follow a load still
    /// running; called when the screen closes, too.
    func cancelOptionalCards() {
        optionalCardsGeneration &+= 1
        if let optionalCards {
            optionalCards.cancel()
            // Another layout's view must load them after all.
            screenLoad.forget()
        }
        optionalCards = nil
    }

    /// Goals, ecommerce, segments, What Changed, AI traffic and custom dimensions; the last three can be slow and
    /// load side by side.
    private func loadOptionalCards(after outcome: LoadOutcome, forceRefresh: Bool) async {
        // A newer load brings its own cards.
        guard !Task.isCancelled, outcome != .superseded else {
            return
        }
        // Above the other cards, so its cached copy doesn't wait for their requests.
        showCachedMovers()
        showCachedServerDescriptors()
        // The alert check may have noted since that the target was reached.
        readTarget()
        readYearInReviewCard()
        guard outcome != .blocked else {
            showCachedGoals()
            showCachedEcommerce()
            currentAIAssistants().showCachedReports()
            return
        }
        let siteListCheck = outcome == .loaded && !isDemoProfile
            ? appState.checkSiteList(of: profileID, now: nowProvider())
            : nil
        // High on the screen and one request: next to the cards below, not after them.
        async let targetProgress: Void = loadTargetProgress(forceRefresh: forceRefresh)
        async let hours: Void = loadHours()
        await loadGoals()
        guard !Task.isCancelled else {
            return
        }
        await loadEcommerce()
        guard !Task.isCancelled else {
            return
        }
        await loadSegments()
        async let movers: Void = loadMovers(forceRefresh: forceRefresh)
        async let aiAssistants: Void = loadAIAssistants(forceRefresh: forceRefresh)
        async let customDimensions: Void = loadServerDescriptors(forceRefresh: forceRefresh)
        async let shop: Void = showNewShop(after: siteListCheck)
        _ = await (movers, aiAssistants, customDimensions, shop, targetProgress, hours)
    }

    /// Brings the ecommerce card when the site list of `check` says that the site is a shop, which the screen
    /// didn't know so far.
    private func showNewShop(after check: Task<Void, Never>?) async {
        guard let check, site.isEcommerce != true else {
            return
        }
        await check.value
        guard !Task.isCancelled else {
            return
        }
        refreshAvailableSites()
        if site.isEcommerce == true {
            await loadEcommerce()
        }
    }

    /// - Parameter forceRefresh: `true` for pull-to-refresh and retry: the snapshot already on screen stays
    ///   (it is not swapped for the cache copy) while the network request runs.
    @discardableResult
    func load(forceRefresh: Bool = false) async -> LoadOutcome {
        if isDemoProfile {
            loadGeneration &+= 1
            refreshAvailableSites()
            snapshot = DemoDataProvider.dashboardSnapshot(
                siteID: site.id,
                range: range,
                segment: segmentDefinition,
                now: nowProvider()
            )
            isLoading = false
            isShowingStaleData = false
            isAccessRefused = false
            errorMessage = nil
            return .loaded
        }

        guard let profile = appState.profiles.first(where: { $0.id == profileID }) else {
            loadGeneration &+= 1
            snapshot = nil
            isLoading = false
            isShowingStaleData = false
            errorMessage = String(localized: "Server profile not found.")
            return .blocked
        }

        loadGeneration &+= 1
        let generation = loadGeneration
        let targetSiteID = site.id
        let targetRange = range
        let targetSegment = segmentDefinition

        if snapshot?.profileID != profileID
            || snapshot?.siteID != targetSiteID
            || snapshot?.range != targetRange
            || snapshot?.segment != targetSegment
        {
            snapshot = nil
        }
        errorMessage = nil
        isShowingStaleData = false

        let cachedBeforeFetch = appState.snapshotCache.loadDashboard(
            profileID: profileID,
            siteID: targetSiteID,
            range: targetRange,
            segment: targetSegment
        )
        if let cachedBeforeFetch, !(forceRefresh && snapshot != nil) {
            snapshot = cachedBeforeFetch
        }
        // A "today" snapshot fetched on an earlier day is yesterday's numbers: flag it until fresh data arrives.
        if targetRange == .preset(.today), let shown = snapshot,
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
            isAccessRefused = true
            isLoading = false
            return .blocked
        }

        isLoading = true

        do {
            // A failed breakdown request keeps the cached rows instead of overwriting them with an empty list.
            let wasRefused = appState.snapshotCache.hasTokenRefusal(for: profileID)
            let targetTimeZone = site.timeZone ?? .current
            let fresh = try await appState.ask(profile, token: token) {
                try await $0.fetchSiteDashboard(
                    profile: profile, token: token, siteID: targetSiteID, range: targetRange, segment: targetSegment,
                    summaryFirst: wasRefused, timeZone: targetTimeZone
                )
            }
            .fillingIncompleteSections(from: cachedBeforeFetch)
            try Task.checkCancellation()

            guard generation == loadGeneration,
                  site.id == targetSiteID,
                  range == targetRange,
                  segmentDefinition == targetSegment
            else {
                return .superseded
            }

            // The file name follows `fresh.segment`, so a segmented result never lands in the unsegmented file.
            try? appState.snapshotCache.saveDashboard(fresh)
            refreshAvailableSites()
            // Widgets read today's dashboard cache; reload them only when the numbers actually changed.
            if targetRange == .preset(.today), targetSegment == nil, !fresh.hasSameData(as: cachedBeforeFetch) {
                appState.refreshWidgets()
            }
            snapshot = fresh
            isShowingStaleData = false
            isAccessRefused = false
            errorMessage = nil
            isLoading = false
            return .loaded
        } catch is CancellationError {
            if generation == loadGeneration {
                isLoading = false
            }
            return .superseded
        } catch where Task.isCancelled {
            if generation == loadGeneration {
                isLoading = false
            }
            return .superseded
        } catch {
            guard generation == loadGeneration,
                  site.id == targetSiteID,
                  range == targetRange,
                  segmentDefinition == targetSegment
            else {
                return .superseded
            }

            errorMessage = appState.recordRedactedFailure(error, profile: profile, token: token)
            if case .insecureTransportBlocked = error as? MatomoError {
                isTransportBlocked = true
            }
            isShowingStaleData = (snapshot != nil)
            isLoading = false
            // Only a required report (visits) or a refused token gets here. Matomo 4 answers a refused token
            // like a missing permission, in the server's language: without visits, nothing else is worth asking.
            let isRefused = BreakdownCatalog.isUnavailable(error) || (error as? MatomoError)?.stopsFurtherRequests == true
            if case .networkError = error as? MatomoError {
                // Not reached is not refused; what was refused before stays refused.
            } else {
                isAccessRefused = isRefused
            }
            return isRefused ? .blocked : .failed
        }
    }

    // MARK: - Goals

    /// Loads the goals card after the dashboard: the cached copy first, then `Goals.getGoals` and, for a
    /// site with goals, `Goals.get` for all goals together. Failures are silent: the card keeps the cached
    /// copy or stays hidden, and a server without the Goals plugin simply shows no card.
    func loadGoals() async {
        let targetSiteID = site.id
        let targetRange = range
        let targetSegment = segmentDefinition
        if isDemoProfile {
            goals = DemoDataProvider.goalsSnapshot(siteID: targetSiteID, range: targetRange, segment: targetSegment, now: nowProvider())
            return
        }
        showCachedGoals()
        guard let profile = appState.profiles.first(where: { $0.id == profileID }),
              let token = (try? appState.tokenStore.loadToken(for: profile))?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty
        else {
            return
        }
        let query = targetRange.summaryQuery
        do {
            let (list, overall) = try await appState.ask(profile, token: token) { client in
                let list = try await client.goals(profile: profile, token: token, siteID: targetSiteID)
                let overall = list.isEmpty ? nil : try await client.goalSummary(
                    profile: profile, token: token, siteID: targetSiteID, period: query.period, date: query.date,
                    segment: targetSegment
                )
                return (list, overall)
            }
            try Task.checkCancellation()
            guard site.id == targetSiteID, range == targetRange, segmentDefinition == targetSegment else {
                return
            }
            let fresh = GoalsSnapshot(
                profileID: profileID, siteID: targetSiteID, range: targetRange,
                goals: list, overall: overall, fetchedAt: nowProvider(), segment: targetSegment
            )
            goals = fresh
            try? appState.snapshotCache.saveGoals(fresh)
        } catch {
            if BreakdownCatalog.isUnavailable(error), site.id == targetSiteID, range == targetRange,
               segmentDefinition == targetSegment
            {
                // Goals plugin off or no permission: no card, and nothing stale is kept.
                goals = nil
            }
        }
    }

    /// Shows the cached card for what is on screen, without a request.
    private func showCachedGoals() {
        if goals?.siteID != site.id || goals?.range != range || goals?.profileID != profileID || goals?.segment != segmentDefinition {
            goals = appState.snapshotCache.loadGoals(profileID: profileID, siteID: site.id, range: range, segment: segmentDefinition)
        }
    }

    func makeGoalsViewModel() -> GoalsViewModel? {
        guard let goals, !goals.goals.isEmpty else {
            return nil
        }
        return GoalsViewModel(appState: appState, profileID: profileID, site: site, snapshot: goals, nowProvider: nowProvider)
    }

    // MARK: - Ecommerce

    /// Loads the ecommerce card after the dashboard, for shops only: the cached copy first, then `Goals.get`
    /// for orders and abandoned carts. Failures are silent, like those of the goals card.
    func loadEcommerce() async {
        guard site.isEcommerce == true else {
            ecommerce = nil
            return
        }
        let targetProfileID = profileID
        let targetSiteID = site.id
        let siteCalendar = site.calendar
        let targetRange = range
        let targetSegment = segmentDefinition
        if isDemoProfile {
            ecommerce = DemoDataProvider.ecommerceSnapshot(
                siteID: targetSiteID, range: targetRange, segment: targetSegment, now: nowProvider()
            )
            return
        }
        showCachedEcommerce()
        guard let profile = appState.profiles.first(where: { $0.id == targetProfileID }),
              let token = (try? appState.tokenStore.loadToken(for: profile))?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty
        else {
            return
        }
        func isOnScreen() -> Bool {
            profileID == targetProfileID && site.id == targetSiteID && range == targetRange && segmentDefinition == targetSegment
        }
        let query = targetRange.summaryQuery
        do {
            let summary = try await appState.ask(profile, token: token) {
                try await $0.ecommerceSummary(
                    profile: profile, token: token, siteID: targetSiteID, period: query.period, date: query.date,
                    segment: targetSegment
                )
            }
            try Task.checkCancellation()
            guard isOnScreen() else {
                return
            }
            let fresh = EcommerceSnapshot(
                profileID: targetProfileID, siteID: targetSiteID, range: targetRange, segment: targetSegment,
                summary: summary, fetchedAt: nowProvider()
            )
            ecommerce = fresh
            try? appState.snapshotCache.saveEcommerce(fresh, calendar: siteCalendar)
        } catch {
            if BreakdownCatalog.isUnavailable(error), isOnScreen() {
                ecommerce = nil
            }
        }
    }

    /// Shows the cached card for what is on screen, without a request.
    private func showCachedEcommerce() {
        guard site.isEcommerce == true, visibleEcommerce == nil else {
            return
        }
        ecommerce = appState.snapshotCache.loadEcommerce(
            profileID: profileID, siteID: site.id, range: range, segment: segmentDefinition
        )
    }

    /// The card's data, only for a shop and only when it belongs to what is on screen.
    var visibleEcommerce: EcommerceSnapshot? {
        guard site.isEcommerce == true, let ecommerce, ecommerce.siteID == site.id, ecommerce.range == range,
              ecommerce.segment == segmentDefinition, ecommerce.profileID == profileID || isDemoProfile
        else {
            return nil
        }
        return ecommerce
    }

    func makeEcommerceViewModel() -> EcommerceViewModel? {
        visibleEcommerce.map { EcommerceViewModel(appState: appState, site: site, snapshot: $0, nowProvider: nowProvider) }
    }

    // MARK: - AI traffic

    /// Loads the AI traffic card after the dashboard. Each site, range and segment has its own model, so a
    /// slow answer for what was shown before never reaches the card on screen.
    /// - Parameter forceRefresh: asks the server again which AI reports it has.
    func loadAIAssistants(forceRefresh: Bool = false) async {
        await currentAIAssistants().load(forceRefresh: forceRefresh)
    }

    private func currentAIAssistants() -> AIAssistantsViewModel {
        if let aiAssistants, isCurrent(aiAssistants) {
            return aiAssistants
        }
        let model = AIAssistantsViewModel(
            appState: appState, profileID: profileID, site: site, range: range, segment: segmentDefinition,
            nowProvider: nowProvider
        )
        aiAssistants = model
        return model
    }

    /// The card's data, only when it belongs to what is on screen and there is something to show.
    var visibleAIAssistants: AIAssistantsViewModel? {
        guard let aiAssistants, isCurrent(aiAssistants), aiAssistants.hasContent else {
            return nil
        }
        return aiAssistants
    }

    private func isCurrent(_ model: AIAssistantsViewModel) -> Bool {
        model.profileID == profileID && model.site.id == site.id && model.range == range && model.segment == segmentDefinition
    }

    // MARK: - What changed

    /// Loads the "What changed" card after the dashboard: the cached copy first, then the network. One model per
    /// site, range and segment, so a slow answer for what was shown before never reaches the card on screen.
    /// - Parameter forceRefresh: asks the server even when the numbers are under five minutes old.
    func loadMovers(forceRefresh: Bool = false) async {
        await currentMovers()?.load(forceRefresh: forceRefresh)
    }

    /// Shows the cached card for what is on screen, without a request.
    func showCachedMovers() {
        _ = currentMovers()
    }

    /// The card's data, only when it belongs to what is on screen and something moved enough. A card from an
    /// earlier day than the key figures is left out, unless the screen says itself that it is out of date.
    var visibleMovers: MoversViewModel? {
        guard let movers, isCurrent(movers), !movers.sections.isEmpty else {
            return nil
        }
        if !isShowingStaleData, let snapshot, let fetchedAt = movers.snapshot?.fetchedAt,
           fetchedAt < Calendar.current.startOfDay(for: snapshot.fetchedAt)
        {
            return nil
        }
        return movers
    }

    /// `nil` for ranges that have no fair window to compare with (today, month, year).
    private func currentMovers() -> MoversViewModel? {
        guard range.moversBaselineQuery != nil else {
            movers = nil
            return nil
        }
        if let movers, isCurrent(movers) {
            return movers
        }
        let model = MoversViewModel(
            appState: appState, profileID: profileID, site: site, range: range, segment: segmentDefinition,
            nowProvider: nowProvider
        )
        movers = model
        return model
    }

    private func isCurrent(_ model: MoversViewModel) -> Bool {
        model.profileID == profileID && model.site.id == site.id && model.range == range && model.segment == segmentDefinition
    }

    // MARK: - Visits by hour

    /// The hours of the day on screen; `nil` for a longer period, while they load and when the server has none.
    var visibleHours: [HourRow]? {
        guard let hours, hours.profileID == profileID, hours.siteID == site.id, hours.range == range,
              hours.segment == segmentDefinition, hours.rows.contains(where: { $0.visits > 0 })
        else {
            return nil
        }
        return hours.rows
    }

    /// One request, for Today and Yesterday only. Today's hours end with the current one in the website's time zone.
    func loadHours() async {
        guard let preset, preset == .today || preset == .yesterday else {
            hours = nil
            return
        }
        let key = (profileID: profileID, siteID: site.id, range: range, segment: segmentDefinition)
        let lastHour = preset == .today ? site.calendar.component(.hour, from: nowProvider()) : 23
        func show(_ rows: [HourRow]) {
            guard !Task.isCancelled, profileID == key.profileID, site.id == key.siteID, range == key.range,
                  segmentDefinition == key.segment
            else {
                return
            }
            hours = DayHours(
                profileID: key.profileID, siteID: key.siteID, range: key.range, segment: key.segment,
                rows: rows.filter { (0...lastHour).contains($0.hour) }.sorted { $0.hour < $1.hour }
            )
        }
        if isDemoProfile {
            show(DemoDataProvider.dayByHour(visits: snapshot?.summary.visits ?? 0, lastHour: lastHour))
            return
        }
        guard !isAccessRefused,
              let profile = appState.profiles.first(where: { $0.id == key.profileID }),
              let token = (try? appState.tokenStore.loadToken(for: profile))?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty
        else {
            return
        }
        let date = preset == .today ? "today" : "yesterday"
        if let rows = try? await appState.ask(profile, token: token, {
            try await $0.hoursOfDay(profile: profile, token: token, siteID: key.siteID, date: date, segment: key.segment)
        }) {
            show(rows)
        }
    }

    // MARK: - Monthly target

    /// How far the month is towards the target; `nil` without a target, until the month's days are there, and when
    /// the server doesn't give them. The same for every range and segment: it always means this month, all visits.
    var targetProgress: TargetProgress? {
        guard let target, let targetDays, targetDays.profileID == profileID, targetDays.siteID == site.id else {
            return nil
        }
        return TargetProgress.make(target: target.monthlyVisits, days: targetDays.days)
    }

    /// Reads the target of the site on screen, without a request.
    private func readTarget() {
        let stored: SiteTarget?
        if isDemoProfile {
            if let changed = demoTargets[site.id] {
                stored = changed
            } else {
                stored = DemoDataProvider.target(siteID: site.id)
            }
        } else {
            stored = appState.targetStore.load(profileID: profileID).first { $0.siteID == site.id }
        }
        if stored != target {
            target = stored
        }
    }

    /// Sets or changes the target of the site on screen. The month it was announced for stays with it until its
    /// number changes. In Demo Mode it holds while the screen is open.
    /// - Returns: `false` for another site's target, and when it could not be saved.
    @discardableResult
    func setTarget(_ newTarget: SiteTarget) -> Bool {
        let siteID = site.id
        guard newTarget.siteID == siteID else {
            return false
        }
        var saved = newTarget
        if isDemoProfile {
            saved.reachedMonth = nil
            demoTargets[siteID] = .some(saved)
            target = saved
            return true
        }
        do {
            try appState.targetStore.update(profileID: profileID) { targets in
                let index = targets.firstIndex { $0.siteID == siteID }
                let old = index.map { targets[$0] }
                saved.reachedMonth = old?.monthlyVisits == saved.monthlyVisits ? old?.reachedMonth : nil
                if let index {
                    targets[index] = saved
                } else {
                    targets.append(saved)
                }
            }
        } catch {
            appState.recordDiagnostic(error: error, host: nil, authStyle: nil)
            return false
        }
        target = saved
        return true
    }

    /// Removes the target of the site on screen, and with it the card.
    /// - Returns: `false` when the change could not be saved.
    @discardableResult
    func removeTarget() -> Bool {
        let siteID = site.id
        if isDemoProfile {
            demoTargets[siteID] = .some(nil)
            target = nil
            return true
        }
        do {
            try appState.targetStore.update(profileID: profileID) { targets in
                targets.removeAll { $0.siteID == siteID }
            }
        } catch {
            appState.recordDiagnostic(error: error, host: nil, authStyle: nil)
            return false
        }
        target = nil
        return true
    }

    /// Loads the days the target is measured against, only for a site with a target: `VisitsSummary.get` for the
    /// last 31 days. Failures are silent: the card keeps what it shows, and shows the target alone on a server
    /// that doesn't give the visits. Nothing is asked while the server refuses the token.
    /// - Parameter forceRefresh: asks the server even when the days are under five minutes old.
    func loadTargetProgress(forceRefresh: Bool = false) async {
        guard target != nil else {
            return
        }
        let targetProfileID = profileID
        let targetSiteID = site.id
        if isDemoProfile {
            targetDays = TargetDays(
                profileID: targetProfileID, siteID: targetSiteID,
                days: DemoDataProvider.targetDays(siteID: targetSiteID, now: nowProvider()), fetchedAt: nowProvider()
            )
            return
        }
        if !forceRefresh, let targetDays, targetDays.profileID == targetProfileID, targetDays.siteID == targetSiteID,
           (0..<Self.targetRefreshInterval).contains(nowProvider().timeIntervalSince(targetDays.fetchedAt))
        {
            return
        }
        guard !isAccessRefused,
              let profile = appState.profiles.first(where: { $0.id == targetProfileID }),
              let token = (try? appState.tokenStore.loadToken(for: profile))?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty
        else {
            return
        }
        func isOnScreen() -> Bool {
            profileID == targetProfileID && site.id == targetSiteID
        }
        do {
            let days = try await appState.ask(profile, token: token) {
                try await $0.targetDays(profile: profile, token: token, siteID: targetSiteID)
            }
            guard !Task.isCancelled, isOnScreen() else {
                return
            }
            targetDays = TargetDays(profileID: targetProfileID, siteID: targetSiteID, days: days, fetchedAt: nowProvider())
        } catch {
            if BreakdownCatalog.isUnavailable(error), isOnScreen() {
                targetDays = nil
            }
        }
    }

    // MARK: - Year in review

    /// Whether the card shows for the site on screen, without a request.
    private func readYearInReviewCard() {
        let today = DayStamp(date: nowProvider(), calendar: site.calendar)
        let year = YearInReview.defaultYear(today: today)
        let isHidden = isDemoProfile
            ? demoSitesWithoutYearCard.contains(site.id)
            : appState.yearInReviewCardStore.isHidden(siteID: site.id, year: year, profileID: profileID)
        let shown = YearInReview.isSeason(today: today) && !isHidden ? year : nil
        if shown != yearInReviewCard {
            yearInReviewCard = shown
        }
    }

    /// Hides the card for this site and year. In Demo Mode it stays hidden while the screen is open.
    func hideYearInReviewCard() {
        guard let year = yearInReviewCard else {
            return
        }
        if isDemoProfile {
            demoSitesWithoutYearCard.insert(site.id)
        } else {
            do {
                try appState.yearInReviewCardStore.hide(siteID: site.id, year: year, profileID: profileID)
            } catch {
                // Hidden for now; it is back the next time the site is opened.
                appState.recordDiagnostic(error: error, host: nil, authStyle: nil)
            }
        }
        yearInReviewCard = nil
    }

    /// The sheet for the site on screen: always all visits, whatever range and segment the dashboard shows.
    func makeYearInReviewViewModel() -> YearInReviewViewModel {
        YearInReviewViewModel(appState: appState, profileID: profileID, site: site, nowProvider: nowProvider)
    }

    // MARK: - Summary and questions

    /// What is on screen as plain sentences, for the summary card and the Ask screen; `nil` without a snapshot.
    /// Made from the snapshot, the "What changed" card and the goals card, so it follows each of them.
    var briefing: SiteBriefing? {
        guard let snapshot else {
            return nil
        }
        return SiteBriefing.make(
            siteName: site.name,
            rangeTitle: range.title(),
            segmentName: snapshot.segment == nil ? nil : selectedSegment?.name,
            snapshot: snapshot,
            movers: visibleMovers?.snapshot,
            goals: goals,
            locale: .current
        )
    }

    /// Whether questions can be asked on this device, read anew each time: Apple Intelligence can be turned on
    /// while the app is open.
    var assistantAvailability: AssistantAvailability {
        appState.assistant.availability
    }

    /// The Ask screen for what is on screen; `nil` without a snapshot, without the on-device model, and while the
    /// server refuses the token: the model's lookups would ask it again.
    func makeAskViewModel() -> AskViewModel? {
        guard let snapshot, let briefing, assistantAvailability == .available, !isAccessRefused else {
            return nil
        }
        return AskViewModel(
            assistant: appState.assistant,
            briefing: briefing,
            lookup: DashboardStatsLookup(
                appState: appState, profileID: profileID, site: site, range: range, segment: segmentDefinition,
                chartPoints: snapshot.sparkline, nowProvider: nowProvider
            ),
            suggestions: AskViewModel.suggestions(
                visitsChanged: briefing.hasVisitsChange,
                hasMovers: briefing.facts.contains { $0.topic == .movers }
            )
        )
    }

    // MARK: - Report

    /// The PDF report of what is on screen: the dashboard's figures, the goals and the "What changed" card as they
    /// are shown, and the briefing made from them. Nothing is requested for it; `nil` without a snapshot.
    func makeReportContent() -> ReportContent? {
        guard let snapshot, let briefing else {
            return nil
        }
        return ReportContent(
            siteName: site.name,
            host: site.displayHost,
            rangeTitle: range.title(),
            siteID: site.id,
            snapshot: snapshot,
            // As the goals card: only for a site that has goals.
            goals: goals.flatMap { $0.goals.isEmpty ? nil : $0 },
            movers: visibleMovers?.snapshot,
            briefing: briefing,
            segmentName: snapshot.segment == nil ? nil : selectedSegment?.name,
            currencyCode: site.currency,
            createdAt: nowProvider()
        )
    }

    // MARK: - Segments

    /// Loads the site's saved segments once per site, after the dashboard. Failures hide the chip.
    func loadSegments() async {
        let targetSiteID = site.id
        guard segmentsSiteID != targetSiteID || availableSegments == nil else {
            return
        }
        if isDemoProfile {
            availableSegments = DemoDataProvider.savedSegments(siteID: targetSiteID)
            segmentsSiteID = targetSiteID
            return
        }
        guard let profile = appState.profiles.first(where: { $0.id == profileID }),
              let token = (try? appState.tokenStore.loadToken(for: profile))?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty
        else {
            return
        }
        do {
            let segments = try await appState.ask(profile, token: token) {
                try await $0.savedSegments(profile: profile, token: token, siteID: targetSiteID)
            }
            guard site.id == targetSiteID else {
                return
            }
            availableSegments = segments
            segmentsSiteID = targetSiteID
        } catch {
            if BreakdownCatalog.isUnavailable(error), site.id == targetSiteID {
                availableSegments = []
                segmentsSiteID = targetSiteID
            }
        }
    }

    // MARK: - Custom dimensions

    /// The site's custom dimensions, as its server describes them; empty when it has none or didn't say. The same
    /// for every range and segment.
    var serverDescriptors: [BreakdownDescriptor] {
        hasCurrentServerReports ? serverReports?.descriptors ?? [] : []
    }

    /// The campaign reports the site's server describes (by name, keyword, source, medium…); empty when it doesn't
    /// have the plugin or didn't say. Demo Mode has some for its first site. The app's own Campaigns list doesn't depend on them.
    var campaignDescriptors: [BreakdownDescriptor] {
        hasCurrentServerReports ? serverReports?.campaigns ?? [] : []
    }

    /// What "More Reports" shows after the app's own groups: the campaign reports, then the custom dimensions.
    var serverReportGroups: [(group: BreakdownDescriptor.Group, descriptors: [BreakdownDescriptor])] {
        [(.campaigns, campaignDescriptors), (.custom, serverDescriptors)]
    }

    /// Whether `serverReports` belongs to the site on screen and its server wasn't edited since.
    private var hasCurrentServerReports: Bool {
        guard let serverReports else { return false }
        return serverReports.profileID == profileID && serverReports.siteID == site.id
            && serverReports.revision == appState.reportListRevisions[profileID]
    }

    /// Loads the custom dimensions and the campaign reports after the dashboard, from the report list the AI traffic card uses, too.
    /// Failures are silent and leave what is shown.
    /// - Parameter forceRefresh: asks the server for its report list even when the cached one is recent.
    func loadServerDescriptors(forceRefresh: Bool = false) async {
        let targetProfileID = profileID
        let targetSiteID = site.id
        if isDemoProfile {
            serverReports = ServerReports(
                profileID: targetProfileID, siteID: targetSiteID, revision: appState.reportListRevisions[targetProfileID],
                descriptors: DemoDataProvider.customDimensions(siteID: targetSiteID),
                campaigns: DemoDataProvider.campaignReports(siteID: targetSiteID)
            )
            return
        }
        showCachedServerDescriptors()
        guard let profile = appState.profiles.first(where: { $0.id == targetProfileID }),
              let token = (try? appState.tokenStore.loadToken(for: profile))?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty,
              // An older copy is on screen already.
              case let .current(reports)? = await appState.reportList(
                  profile: profile, token: token, siteID: targetSiteID, forceRefresh: forceRefresh, now: nowProvider
              ),
              profileID == targetProfileID, site.id == targetSiteID
        else {
            return
        }
        show(reports)
    }

    /// Shows the custom dimensions and campaign reports of the cached report list, whatever its age, without a request.
    private func showCachedServerDescriptors() {
        guard !isDemoProfile, !hasCurrentServerReports,
              let cached = appState.snapshotCache.loadStaleReportMetadata(profileID: profileID, siteID: site.id)
        else {
            return
        }
        show(cached.reports)
    }

    private func show(_ reports: [ReportMetadata]) {
        serverReports = ServerReports(
            profileID: profileID, siteID: site.id, revision: appState.reportListRevisions[profileID],
            descriptors: ServerReportCatalog.descriptors(
                from: reports, modules: ServerReportCatalog.customDimensionModules, group: .custom
            ),
            campaigns: ServerReportCatalog.descriptors(
                from: reports, modules: ServerReportCatalog.campaignModules, group: .campaigns
            )
        )
    }

    // MARK: - Catalog reports

    /// The report with this ID: of the app's catalog, else one of those the server described for what is on screen.
    func reportDescriptor(id: String) -> BreakdownDescriptor? {
        BreakdownCatalog.descriptor(id: id)
            ?? visibleAIAssistants?.descriptors.first { $0.id == id }
            ?? serverDescriptors.first { $0.id == id }
            ?? campaignDescriptors.first { $0.id == id }
    }

    /// A lazily loading report for the site, range and segment on screen.
    func makeBreakdownViewModel(for descriptor: BreakdownDescriptor) -> BreakdownViewModel {
        BreakdownViewModel(
            appState: appState,
            profileID: profileID,
            site: site,
            range: range,
            descriptor: descriptor,
            segment: segmentDefinition,
            segmentName: selectedSegment?.name,
            nowProvider: nowProvider
        )
    }

    /// The visits log for the site, range and segment on screen. Never cached; its visitor filter stays in it.
    func makeVisitorLogViewModel() -> VisitorLogViewModel {
        VisitorLogViewModel(
            appState: appState,
            profileID: profileID,
            site: site,
            range: range,
            segment: segmentDefinition,
            nowProvider: nowProvider
        )
    }

    /// "Best Times" for the site and segment on screen. Its window is always the last 28 days, not the range.
    func makeBestTimesViewModel() -> BestTimesViewModel {
        BestTimesViewModel(
            appState: appState, profileID: profileID, site: site, segment: segmentDefinition, nowProvider: nowProvider
        )
    }

    /// "Page Speed" for the site, range and segment on screen. Never cached.
    func makePageSpeedViewModel() -> PageSpeedViewModel {
        PageSpeedViewModel(
            appState: appState, profileID: profileID, site: site, range: range, segment: segmentDefinition,
            nowProvider: nowProvider
        )
    }

    /// The visitor map for the site, range and segment on screen. Its live visitors are never cached.
    func makeVisitorMapViewModel() -> VisitorMapViewModel {
        VisitorMapViewModel(
            appState: appState, profileID: profileID, site: site, range: range, segment: segmentDefinition,
            nowProvider: nowProvider
        )
    }

    // MARK: - Real-time visitors

    /// Polls `Live.getCounters` every 30 s until the calling task is cancelled. The dashboard runs it in
    /// a `.task` keyed on visibility, scene phase, site and range, so it stops when the screen goes away,
    /// the app leaves the foreground, or the range is not "today". Demo Mode shows a fixed value.
    func pollLiveVisitors() async {
        guard preset == .today else {
            liveVisitors = nil
            return
        }
        if isDemoProfile {
            let share = DemoDataProvider.segmentShare(segmentDefinition)
            liveVisitors = Int((Double(DemoDataProvider.liveVisitors(siteID: site.id)) * share).rounded())
            return
        }
        while !Task.isCancelled {
            guard await refreshLiveVisitors() else {
                return
            }
            do {
                try await liveSleep(Self.livePollInterval)
            } catch {
                return
            }
        }
    }

    /// One `Live.getCounters` request. Any failure hides the pill. Returns `false` when polling should
    /// stop: no profile or token, or Matomo refused the call (Live plugin disabled, no permission), which
    /// will not change while the screen is open. Network errors keep polling.
    @discardableResult
    func refreshLiveVisitors() async -> Bool {
        guard let profile = appState.profiles.first(where: { $0.id == profileID }),
              let token = (try? appState.tokenStore.loadToken(for: profile))?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty
        else {
            liveVisitors = nil
            return false
        }
        let siteID = site.id
        let segment = segmentDefinition
        do {
            let counters = try await appState.ask(profile, token: token) {
                try await $0.liveCounters(profile: profile, token: token, siteID: siteID, segment: segment)
            }
            guard !Task.isCancelled, site.id == siteID, preset == .today else {
                return true
            }
            liveVisitors = counters.activeVisitors
            return true
        } catch {
            if !Task.isCancelled {
                liveVisitors = nil
            }
            switch error as? MatomoError {
            case let matomoError? where matomoError.isAuthenticationFailure:
                // A refused token stays refused: stop instead of asking every 30 seconds.
                return false
            case .networkError?, nil:
                return true
            case .httpError(let statusCode, _)? where statusCode >= 500:
                return true
            default:
                return false
            }
        }
    }

    /// Hides the pill when polling stops for good (the range changed).
    func clearLiveVisitors() {
        liveVisitors = nil
    }
}
