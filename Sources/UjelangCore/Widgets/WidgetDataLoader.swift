import Foundation

/// Why a widget for a live (non-demo) profile has nothing to show yet.
public enum WidgetNoDataReason: String, Sendable, Equatable {
    /// No token in the shared Keychain for the profile.
    case missingToken
    /// The server could not be reached (or answered with an error) and nothing is cached.
    case unreachable
    /// The token works but no site could be found for it.
    case noSites
    /// The server answered, but doesn't offer live data: plugin off, or no permission.
    case unavailable
    /// The target widget's site has no monthly target. Nothing is wrong with the server.
    case noTarget
}

/// Where a widget entry's numbers come from.
public enum WidgetEntryStatus: Sendable, Equatable {
    /// Fresh data: fetched now, or cached within the freshness window.
    case live
    /// Cached data shown because a refresh failed.
    case stale
    /// Deterministic sample data (Demo Mode, or no server configured at all).
    case demo
    /// A live profile without any data yet. Never shows Demo data in its place.
    case needsData(WidgetNoDataReason)

    public var isStale: Bool { self == .stale }
    public var isDemo: Bool { self == .demo }

    public var noDataReason: WidgetNoDataReason? {
        if case let .needsData(reason) = self {
            return reason
        }
        return nil
    }
}

/// How much a widget load may rely on the network.
public enum WidgetLoadPolicy: Sendable, Equatable {
    /// Never touch the network (widget gallery snapshots).
    case cacheOnly
    /// Serve cached data younger than the freshness window, otherwise fetch (timelines).
    case cacheIfFresh
    /// Always fetch.
    case forceNetwork
}

/// Immutable view-model payload for single-site WidgetKit timelines (`SiteKPIWidget`, `SiteDetailWidget`).
public struct SiteWidgetEntryData: Sendable, Equatable {
    public let profileID: UUID
    public let siteID: Int
    public let siteName: String
    public let visitsToday: Int
    public let delta: TrendDelta
    public let sparkline: [SparklinePoint]
    public let topPages: [RankedRow]
    public let fetchedAt: Date
    public let status: WidgetEntryStatus
    public let deepLinkURL: URL
    /// The site's total revenue today; `nil` when the server didn't say.
    public let revenueToday: Double?
    /// The site's currency from the cached site list, when known.
    public let currencyCode: String?
    /// `nil` when unknown. Only the Watch shows it.
    public let pageviewsToday: Int?

    public var isStale: Bool { status.isStale }
    public var isDemo: Bool { status.isDemo }

    /// The revenue to show for the widget's setting; `nil` means visits, also when there is no figure. Widgets
    /// placed before 1.2 have no setting.
    public func shownRevenue(for metric: SiteMetric?) -> Double? {
        metric == .revenue ? revenueToday : nil
    }

    public init(
        profileID: UUID,
        siteID: Int,
        siteName: String,
        visitsToday: Int,
        delta: TrendDelta,
        sparkline: [SparklinePoint],
        topPages: [RankedRow],
        fetchedAt: Date,
        status: WidgetEntryStatus,
        deepLinkURL: URL,
        revenueToday: Double? = nil,
        currencyCode: String? = nil,
        pageviewsToday: Int? = nil
    ) {
        self.profileID = profileID
        self.siteID = siteID
        self.siteName = siteName
        self.visitsToday = visitsToday
        self.delta = delta
        self.sparkline = sparkline
        self.topPages = topPages
        self.fetchedAt = fetchedAt
        self.status = status
        self.deepLinkURL = deepLinkURL
        self.revenueToday = revenueToday
        self.currencyCode = currencyCode
        self.pageviewsToday = pageviewsToday
    }

    /// For the Watch's complications, which show the number's time. Asks again as the iPhone's widget does. At midnight
    /// the number stops being today's, even when the Watch leaves the complication alone.
    public func timeline(now: Date, calendar: Calendar = .current) -> WidgetTimeline<SiteWidgetEntryData> {
        var entries = [WidgetTimeline<SiteWidgetEntryData>.Entry(date: now, data: self)]
        if status == .live || status == .stale, let midnight = calendar.nextMidnight(after: now) {
            entries.append(.init(date: midnight, data: SiteWidgetEntryData(
                profileID: profileID, siteID: siteID, siteName: siteName, visitsToday: visitsToday, delta: delta, sparkline: sparkline,
                topPages: topPages, fetchedAt: fetchedAt, status: .stale, deepLinkURL: deepLinkURL, revenueToday: revenueToday,
                currencyCode: currencyCode, pageviewsToday: pageviewsToday
            )))
        }
        return WidgetTimeline(entries: entries, reload: now.addingTimeInterval(status == .live || isDemo ? 1800 : 900))
    }
}

/// Which sites the Top Sites widget ranks.
public enum TopSitesScope: String, Sendable, Equatable {
    case all, favourites
}

/// Immutable view-model payload for multi-site WidgetKit timelines (`TopSitesWidget`).
public struct TopSitesWidgetEntryData: Sendable, Equatable {
    public let profileID: UUID
    public let profileName: String
    public let period: WidgetPeriod
    public let sites: [SiteOverviewItem]
    public let fetchedAt: Date
    public let status: WidgetEntryStatus
    public let deepLinkURL: URL
    public let scope: TopSitesScope
    /// The widget is to show favourites, but none were chosen in the app yet, or none of them is a listed site.
    public let lacksFavourites: Bool

    public var isStale: Bool { status.isStale }
    public var isDemo: Bool { status.isDemo }

    public init(
        profileID: UUID,
        profileName: String,
        period: WidgetPeriod = .day,
        sites: [SiteOverviewItem],
        fetchedAt: Date,
        status: WidgetEntryStatus,
        deepLinkURL: URL,
        scope: TopSitesScope = .all,
        lacksFavourites: Bool = false
    ) {
        self.profileID = profileID
        self.profileName = profileName
        self.period = period
        self.sites = sites
        self.fetchedAt = fetchedAt
        self.status = status
        self.deepLinkURL = deepLinkURL
        self.scope = scope
        self.lacksFavourites = lacksFavourites
    }
}

/// Immutable view-model payload for the goals widget: today's conversions of all goals of a site.
public struct GoalsWidgetEntryData: Sendable, Equatable {
    public let profileID: UUID
    public let siteID: Int
    public let siteName: String
    public let conversionsToday: Int
    public let conversionRate: Double?
    public let revenue: Double?
    public let currencyCode: String?
    public let fetchedAt: Date
    public let status: WidgetEntryStatus
    public let deepLinkURL: URL
    /// `false` when there is nothing to count: the site has no goals, or the server doesn't offer them.
    public let hasGoals: Bool

    public var isStale: Bool { status.isStale }
    public var isDemo: Bool { status.isDemo }

    /// The revenue to show: only an amount above 0 in a known currency.
    public var shownRevenue: Double? {
        guard let revenue, revenue > 0, let currencyCode, !currencyCode.isEmpty else { return nil }
        return revenue
    }

    public init(
        profileID: UUID, siteID: Int, siteName: String, conversionsToday: Int, conversionRate: Double?, revenue: Double?,
        currencyCode: String?, fetchedAt: Date, status: WidgetEntryStatus, deepLinkURL: URL, hasGoals: Bool = true
    ) {
        self.profileID = profileID
        self.siteID = siteID
        self.siteName = siteName
        self.conversionsToday = conversionsToday
        self.conversionRate = conversionRate
        self.revenue = revenue
        self.currencyCode = currencyCode
        self.fetchedAt = fetchedAt
        self.status = status
        self.deepLinkURL = deepLinkURL
        self.hasGoals = hasGoals
    }

    /// Asks again after half an hour, sooner when the number is old. At midnight it stops being today's, even when
    /// iOS leaves the widget alone.
    public func timeline(now: Date, calendar: Calendar = .current) -> WidgetTimeline<GoalsWidgetEntryData> {
        var entries = [WidgetTimeline<GoalsWidgetEntryData>.Entry(date: now, data: self)]
        if hasGoals, status == .live || status == .stale, let midnight = calendar.nextMidnight(after: now) {
            entries.append(.init(date: midnight, data: GoalsWidgetEntryData(
                profileID: profileID, siteID: siteID, siteName: siteName, conversionsToday: conversionsToday,
                conversionRate: conversionRate, revenue: revenue, currencyCode: currencyCode, fetchedAt: fetchedAt, status: .stale,
                deepLinkURL: deepLinkURL
            )))
        }
        return WidgetTimeline(entries: entries, reload: now.addingTimeInterval(status == .live || isDemo ? 1800 : 900))
    }
}

/// Immutable view-model payload for the live visitors widget: visitors in the 30 minutes before `fetchedAt`.
public struct LiveWidgetEntryData: Sendable, Equatable {
    public let profileID: UUID
    public let siteID: Int
    public let siteName: String
    public let visitors: Int
    public let fetchedAt: Date
    public let status: WidgetEntryStatus
    public let deepLinkURL: URL

    public var isStale: Bool { status.isStale }
    public var isDemo: Bool { status.isDemo }

    public init(
        profileID: UUID, siteID: Int, siteName: String, visitors: Int, fetchedAt: Date, status: WidgetEntryStatus, deepLinkURL: URL
    ) {
        self.profileID = profileID
        self.siteID = siteID
        self.siteName = siteName
        self.visitors = visitors
        self.fetchedAt = fetchedAt
        self.status = status
        self.deepLinkURL = deepLinkURL
    }

    /// Asks again after 15 minutes, which iOS may stretch. The number turns stale on its own when it is older
    /// than the window by then, and needs its date from midnight on. A server without live data is left alone until
    /// it is worth asking again.
    public func timeline(now: Date, calendar: Calendar = .current) -> WidgetTimeline<LiveWidgetEntryData> {
        var reload = now.addingTimeInterval(15 * 60)
        if status == .needsData(.unavailable) {
            reload = max(reload, fetchedAt.addingTimeInterval(WidgetDataLoader.unavailableRetryInterval))
        }
        guard status == .live || status == .stale else {
            return WidgetTimeline(entries: [.init(date: now, data: self)], reload: reload)
        }
        let end = status == .live ? max(now, fetchedAt.addingTimeInterval(WidgetDataLoader.defaultFreshnessWindow)) : now
        let dates = Set([now, end] + [calendar.nextMidnight(after: now)].compactMap { $0 })
        return WidgetTimeline(
            entries: dates.sorted().map { .init(date: $0, data: $0 >= end && end > now ? stale : self) }, reload: reload
        )
    }

    private var stale: LiveWidgetEntryData {
        LiveWidgetEntryData(
            profileID: profileID, siteID: siteID, siteName: siteName, visitors: visitors, fetchedAt: fetchedAt, status: .stale,
            deepLinkURL: deepLinkURL
        )
    }
}

/// Immutable view-model payload for the target widget: how far a site's calendar month is towards its target.
public struct TargetWidgetEntryData: Sendable, Equatable {
    /// The widget's kind, for the app to reload it when a target changes.
    public static let widgetKind = "com.mejatto.ujelang.widget.target"

    public let profileID: UUID
    public let siteID: Int
    public let siteName: String
    /// The monthly visits target; `nil` when the site has none.
    public let target: Int?
    /// `nil` without a target, and when the server doesn't give the month's visits: then the target stands alone.
    public let progress: TargetProgress?
    public let fetchedAt: Date
    public let status: WidgetEntryStatus
    public let deepLinkURL: URL

    public var isStale: Bool { status.isStale }
    public var isDemo: Bool { status.isDemo }

    public init(
        profileID: UUID, siteID: Int, siteName: String, target: Int?, progress: TargetProgress?, fetchedAt: Date,
        status: WidgetEntryStatus, deepLinkURL: URL
    ) {
        self.profileID = profileID
        self.siteID = siteID
        self.siteName = siteName
        self.target = target
        self.progress = progress
        self.fetchedAt = fetchedAt
        self.status = status
        self.deepLinkURL = deepLinkURL
    }

    /// Asks again after half an hour, sooner when the month is an older one. From midnight on it is yesterday's,
    /// even when iOS leaves the widget alone.
    public func timeline(now: Date, calendar: Calendar = .current) -> WidgetTimeline<TargetWidgetEntryData> {
        var entries = [WidgetTimeline<TargetWidgetEntryData>.Entry(date: now, data: self)]
        if progress != nil, status == .live || status == .stale, let midnight = calendar.nextMidnight(after: now) {
            entries.append(.init(date: midnight, data: TargetWidgetEntryData(
                profileID: profileID, siteID: siteID, siteName: siteName, target: target, progress: progress,
                fetchedAt: fetchedAt, status: .stale, deepLinkURL: deepLinkURL
            )))
        }
        // Setting a target in the app reloads the widget, so one without a target need not look often.
        let isSettled = status == .live || isDemo || status == .needsData(.noTarget)
        return WidgetTimeline(entries: entries, reload: now.addingTimeInterval(isSettled ? 1800 : 900))
    }
}

/// What WidgetKit shows from now on, and when it should ask again.
public struct WidgetTimeline<Content: Sendable & Equatable>: Sendable, Equatable {
    public struct Entry: Sendable, Equatable {
        public let date: Date
        public let data: Content
    }

    public let entries: [Entry]
    public let reload: Date
}

private extension Calendar {
    func nextMidnight(after date: Date) -> Date? {
        self.date(byAdding: .day, value: 1, to: startOfDay(for: date)).map { startOfDay(for: $0) }
    }
}

/// Entity-first WidgetKit data loader shared between the extension and `UjelangCoreTests`.
///
/// Widgets write only their own `widget-*` snapshots plus complete `overview-*`/`sites-*` results;
/// the app's `dashboard-*` snapshots are read-only here.
public struct WidgetDataLoader: Sendable {
    /// Default age below which cached data is served without a network request.
    public static let defaultFreshnessWindow: TimeInterval = 300

    /// Top pages kept for site widgets: the medium family shows 3, the large family 5.
    public static let topPagesLimit = 5

    /// Sites in the Top Sites widget.
    public static let topSitesLimit = 4

    /// How long a server that doesn't offer a report (plugin off, no permission) isn't asked for it again.
    public static let unavailableRetryInterval: TimeInterval = 3 * 60 * 60

    /// How soon a tap on the refresh button asks again for something the server doesn't offer or have.
    static let refusedTapInterval: TimeInterval = 60

    /// How long the widgets, Siri and the background pass send nothing to a server that refused its token. Matomo locks an address out after too
    /// many requests with a refused token.
    static let tokenRetryInterval: TimeInterval = 60 * 60
    /// The same for a tap on the refresh button.
    static let tokenTapInterval: TimeInterval = 15 * 60

    /// How long the answer to whether a site has goals is reused.
    static let goalsCheckLifetime: TimeInterval = 24 * 60 * 60

    private let profileRegistry: ProfileRegistry
    private let snapshotCache: SnapshotCache
    private let tokenStore: any TokenStore
    private let apiClient: MatomoAPIClient
    private let freshnessWindow: TimeInterval
    private let calendar: Calendar
    private let diagnosticsLog: WidgetDiagnosticsLog?
    private let sitePreferences: SitePreferencesStore?
    /// Read only: the widgets never write a target.
    private let targetStore: TargetStore

    public init(
        profileRegistry: ProfileRegistry,
        snapshotCache: SnapshotCache,
        tokenStore: any TokenStore,
        apiClient: MatomoAPIClient = MatomoAPIClient(),
        freshnessWindow: TimeInterval = WidgetDataLoader.defaultFreshnessWindow,
        calendar: Calendar = .current,
        diagnosticsLog: WidgetDiagnosticsLog? = nil,
        sitePreferences: SitePreferencesStore? = nil,
        targetStore: TargetStore? = nil
    ) {
        self.profileRegistry = profileRegistry
        self.snapshotCache = snapshotCache
        self.tokenStore = tokenStore
        self.apiClient = apiClient
        self.freshnessWindow = freshnessWindow
        self.calendar = calendar
        self.diagnosticsLog = diagnosticsLog
        self.sitePreferences = sitePreferences
        self.targetStore = targetStore ?? TargetStore(containerURL: profileRegistry.containerURL)
    }

    /// Builds a loader connected to the shared App Group storage and Keychain Access Group.
    public static func shared(
        teamPrefix: String = UjelangIdentifiers.teamPrefix(), freshnessWindow: TimeInterval = defaultFreshnessWindow
    ) -> WidgetDataLoader {
        let containerURL = UjelangIdentifiers.sharedContainerURL()
        return WidgetDataLoader(
            profileRegistry: ProfileRegistry(containerURL: containerURL),
            snapshotCache: SnapshotCache(containerURL: containerURL),
            tokenStore: KeychainTokenStore.shared(containerURL: containerURL, teamPrefix: teamPrefix),
            // Widgets have a small time budget: fail fast and fall back to the cache.
            apiClient: MatomoAPIClient(transport: URLSessionTransport.matomo(requestTimeout: 8, resourceTimeout: 15)),
            freshnessWindow: freshnessWindow,
            diagnosticsLog: WidgetDiagnosticsLog(containerURL: containerURL),
            sitePreferences: SitePreferencesStore(containerURL: containerURL)
        )
    }

    /// Builds a deterministic Demo Mode entry for a single site.
    public static func demoSiteEntry(
        siteID: Int = DemoDataProvider.sites[0].id,
        includeTopPages: Bool,
        now: Date = Date()
    ) -> SiteWidgetEntryData {
        let resolvedSite = DemoDataProvider.sites.first(where: { $0.id == siteID }) ?? DemoDataProvider.sites[0]
        let overview = DemoDataProvider.overviewSnapshot(period: .today, now: now)
        let dashboard = DemoDataProvider.dashboardSnapshot(siteID: resolvedSite.id, preset: .today, now: now)
        let overviewItem = overview.sites.first(where: { $0.id == resolvedSite.id }) ?? overview.sites[0]

        return SiteWidgetEntryData(
            profileID: DemoDataProvider.demoProfileID,
            siteID: resolvedSite.id,
            siteName: resolvedSite.name,
            visitsToday: overviewItem.visits,
            delta: MetricFormatter.trend(current: overviewItem.visits, previous: overviewItem.comparableVisits),
            sparkline: dashboard.sparkline,
            topPages: includeTopPages ? Array(dashboard.topPages.prefix(Self.topPagesLimit)) : [],
            fetchedAt: now,
            status: .demo,
            deepLinkURL: DeepLinkRoute.site(profileID: DemoDataProvider.demoProfileID, siteID: resolvedSite.id).url,
            revenueToday: overviewItem.revenue,
            currencyCode: resolvedSite.currency,
            pageviewsToday: overviewItem.pageviews
        )
    }

    /// Builds a deterministic Demo Mode entry for the top sites overview widget.
    public static func demoTopSitesEntry(
        period: WidgetPeriod = .day,
        scope: TopSitesScope = .all,
        preferences: SitePreferences = SitePreferences(),
        limit: Int = topSitesLimit,
        now: Date = Date()
    ) -> TopSitesWidgetEntryData {
        let overview = DemoDataProvider.overviewSnapshot(period: period.overviewPeriod, now: now)
        let sites = topSites(overview.sites, scope: scope, preferences: preferences, limit: limit)
        return TopSitesWidgetEntryData(
            profileID: DemoDataProvider.demoProfileID,
            profileName: DemoDataProvider.demoProfile.name,
            period: period,
            sites: sites,
            fetchedAt: now,
            status: .demo,
            deepLinkURL: DeepLinkRoute.overview(profileID: DemoDataProvider.demoProfileID).url,
            scope: scope,
            lacksFavourites: scope == .favourites && sites.isEmpty
        )
    }

    /// The widget's sites, busiest first. `sites` are all of the server's, so a favourite far down the list
    /// is found, too.
    private static func topSites(
        _ sites: [SiteOverviewItem], scope: TopSitesScope, preferences: SitePreferences, limit: Int
    ) -> [SiteOverviewItem] {
        Array(preferences.filtered(sites, group: nil, favouritesOnly: scope == .favourites).prefix(limit))
    }

    private func preferences(for scope: TopSitesScope, profileID: UUID) -> SitePreferences {
        scope == .all ? SitePreferences() : sitePreferences?.load(profileID: profileID) ?? SitePreferences()
    }

    /// Loads widget timeline data for a single site following entity-first precedence.
    public func loadSiteEntry(
        pinnedProfileID: UUID?,
        pinnedSiteID: Int?,
        includeTopPages: Bool,
        policy: WidgetLoadPolicy = .cacheIfFresh,
        now: Date = Date()
    ) async -> SiteWidgetEntryData {
        switch resolveTarget(pinnedProfileID: pinnedProfileID, pinnedSiteID: pinnedSiteID) {
        case let .demo(siteID):
            return Self.demoSiteEntry(
                siteID: siteID ?? DemoDataProvider.sites[0].id,
                includeTopPages: includeTopPages,
                now: now
            )
        case let .live(profile, siteID):
            guard await mayAsk(profile, siteID: siteID, kind: "site", policy: policy, now: now) else {
                return cachedOrNoDataSiteEntry(
                    profile: profile, requestedSiteID: siteID, includeTopPages: includeTopPages, reason: .unreachable, now: now
                )
            }
            if policy != .forceNetwork,
               let fresh = freshSiteEntry(
                   profile: profile,
                   requestedSiteID: siteID,
                   includeTopPages: includeTopPages,
                   now: now
               )
            {
                return fresh
            }
            if policy == .cacheOnly {
                return cachedOrNoDataSiteEntry(
                    profile: profile,
                    requestedSiteID: siteID,
                    includeTopPages: includeTopPages,
                    reason: hasToken(for: profile) ? .unreachable : .missingToken,
                    now: now
                )
            }
            return await loadLiveSiteEntry(
                profile: profile,
                requestedSiteID: siteID,
                includeTopPages: includeTopPages,
                now: now
            )
        }
    }

    /// Loads the busiest sites of a server profile following entity-first precedence, as many as the widget shows
    /// unless `limit` says otherwise.
    public func loadTopSitesEntry(
        pinnedProfileID: UUID?,
        periodOverride: WidgetPeriod? = nil,
        scope: TopSitesScope = .all,
        limit: Int = topSitesLimit,
        policy: WidgetLoadPolicy = .cacheIfFresh,
        now: Date = Date()
    ) async -> TopSitesWidgetEntryData {
        let effectivePeriod = periodOverride ?? profileRegistry.load().defaultWidgetPeriod
        switch resolveTarget(pinnedProfileID: pinnedProfileID, pinnedSiteID: nil) {
        case .demo:
            return Self.demoTopSitesEntry(
                period: effectivePeriod,
                scope: scope,
                preferences: preferences(for: scope, profileID: DemoDataProvider.demoProfileID),
                limit: limit,
                now: now
            )
        case let .live(profile, _):
            guard await mayAsk(profile, siteID: nil, kind: "topSites", policy: policy, now: now) else {
                return cachedOrNoDataTopSitesEntry(profile: profile, period: effectivePeriod, scope: scope, limit: limit, reason: .unreachable)
            }
            if policy != .forceNetwork,
               let cached = snapshotCache.loadOverview(profileID: profile.id, period: effectivePeriod.overviewPeriod),
               isFresh(cached.fetchedAt, now: now)
            {
                return topSitesEntry(profile: profile, period: effectivePeriod, scope: scope, limit: limit, snapshot: cached, status: .live)
            }
            if policy == .cacheOnly {
                return cachedOrNoDataTopSitesEntry(
                    profile: profile,
                    period: effectivePeriod,
                    scope: scope,
                    limit: limit,
                    reason: hasToken(for: profile) ? .unreachable : .missingToken
                )
            }
            return await loadLiveTopSitesEntry(
                profile: profile,
                period: effectivePeriod,
                scope: scope,
                limit: limit,
                now: now
            )
        }
    }

    // MARK: - Private Resolution & Fetching

    private enum TargetResolution {
        case demo(siteID: Int?)
        case live(profile: ServerProfile, siteID: Int?)
    }

    private func resolveTarget(pinnedProfileID: UUID?, pinnedSiteID: Int?) -> TargetResolution {
        let state = profileRegistry.load()

        if let pinnedProfileID {
            if pinnedProfileID == DemoDataProvider.demoProfileID {
                return .demo(siteID: pinnedSiteID)
            }
            if let pinnedProfile = state.profiles.first(where: { $0.id == pinnedProfileID }) {
                return .live(profile: pinnedProfile, siteID: pinnedSiteID)
            }
            // Pinned profile was deleted: fall back via unconfigured rule without retaining stale siteID.
            return resolveUnconfigured(state: state)
        }

        return resolveUnconfigured(state: state)
    }

    private func resolveUnconfigured(state: ProfileRegistryState) -> TargetResolution {
        if state.isDemoMode {
            return .demo(siteID: nil)
        }
        if let activeID = state.activeProfileID,
           let activeProfile = state.profiles.first(where: { $0.id == activeID })
        {
            return .live(profile: activeProfile, siteID: nil)
        }
        if let firstProfile = state.profiles.first {
            return .live(profile: firstProfile, siteID: nil)
        }
        return .demo(siteID: nil)
    }

    /// Notes a refresh that fell back to cached or no data in `widget-diagnostics.json` (redacted).
    private func recordFailure(kind: String, profile: ServerProfile, error: Error, token: String, now: Date) {
        let detail = (error as? MatomoError)?.diagnosticDescription ?? String(describing: error)
        recordFailure(kind: kind, profile: profile, detail: detail, knownTokens: [token], now: now)
    }

    private func recordFailure(
        kind: String,
        profile: ServerProfile,
        detail: String,
        knownTokens: [String] = [],
        now: Date
    ) {
        diagnosticsLog?.record(
            WidgetDiagnosticEntry(
                kind: kind,
                profileHost: profile.baseURL.host(percentEncoded: false) ?? "unknown",
                redactedError: detail,
                at: now
            ),
            knownTokens: knownTokens
        )
    }

    private func storedToken(for profile: ServerProfile) -> String? {
        let token = (try? tokenStore.loadToken(for: profile))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let token, !token.isEmpty else {
            return nil
        }
        return token
    }

    private func hasToken(for profile: ServerProfile) -> Bool {
        storedToken(for: profile) != nil
    }

    /// `true` when `date` is at most `freshnessWindow` old and on the same calendar day as `now`.
    private func isFresh(_ date: Date, now: Date) -> Bool {
        let age = now.timeIntervalSince(date)
        return age >= 0 && age < freshnessWindow && calendar.isDate(date, inSameDayAs: now)
    }

    private func isSameDay(_ date: Date, now: Date) -> Bool {
        calendar.isDate(date, inSameDayAs: now)
    }

    /// Cache-only fast path: (a) the widget's own snapshot is fresh, or (b) the app just fetched today's
    /// overview, combined with a same-day sparkline whose last point is patched to the overview's visits.
    private func freshSiteEntry(
        profile: ServerProfile,
        requestedSiteID: Int?,
        includeTopPages: Bool,
        now: Date
    ) -> SiteWidgetEntryData? {
        let overview = snapshotCache.loadOverview(profileID: profile.id, period: .today)
        guard let siteID = requestedSiteID
            ?? cachedSiteID(profileID: profile.id, now: now)
        else {
            return nil
        }
        let widgetSnapshot = snapshotCache.loadWidgetSite(profileID: profile.id, siteID: siteID)

        // (a) The widget's own snapshot.
        if let widgetSnapshot,
           isFresh(widgetSnapshot.fetchedAt, now: now),
           !includeTopPages || widgetSnapshot.topPages != nil
        {
            return siteEntry(profile: profile, from: widgetSnapshot, includeTopPages: includeTopPages, status: .live)
        }

        // (b) The app's fresh overview plus a same-day sparkline (and top pages when needed).
        guard let overview,
              isFresh(overview.fetchedAt, now: now),
              let item = overview.sites.first(where: { $0.id == siteID })
        else {
            return nil
        }
        let sameDayWidget = widgetSnapshot.flatMap { isSameDay($0.fetchedAt, now: now) ? $0 : nil }
        let sameDayDashboard = snapshotCache.loadDashboard(profileID: profile.id, siteID: siteID, preset: .today)
            .flatMap { isSameDay($0.fetchedAt, now: now) ? $0 : nil }

        guard let baseSparkline = sameDayWidget?.sparkline ?? sameDayDashboard?.sparkline,
              !baseSparkline.isEmpty
        else {
            return nil
        }
        var topPages: [RankedRow] = []
        if includeTopPages {
            guard let pages = sameDayWidget?.topPages ?? sameDayDashboard?.topPages else {
                return nil
            }
            topPages = Array(pages.prefix(Self.topPagesLimit))
        }

        var sparkline = baseSparkline
        let last = sparkline[sparkline.count - 1]
        sparkline[sparkline.count - 1] = SparklinePoint(id: last.id, dateKey: last.dateKey, visits: item.visits)

        return SiteWidgetEntryData(
            profileID: profile.id,
            siteID: siteID,
            siteName: item.label,
            visitsToday: item.visits,
            delta: MetricFormatter.trend(current: item.visits, previous: item.comparableVisits),
            sparkline: sparkline,
            topPages: topPages,
            fetchedAt: overview.fetchedAt,
            status: .live,
            deepLinkURL: DeepLinkRoute.site(profileID: profile.id, siteID: siteID).url,
            revenueToday: item.revenue,
            currencyCode: currencyCode(profileID: profile.id, siteID: siteID),
            pageviewsToday: item.pageviews
        )
    }

    private func siteEntry(
        profile: ServerProfile,
        from snapshot: WidgetSiteSnapshot,
        includeTopPages: Bool,
        status: WidgetEntryStatus
    ) -> SiteWidgetEntryData {
        let delta: TrendDelta = if let previous = snapshot.previousVisits {
            MetricFormatter.trend(current: snapshot.visitsToday, previous: previous)
        } else {
            resolveDelta(siteItem: nil, sparkline: snapshot.sparkline)
        }
        return SiteWidgetEntryData(
            profileID: profile.id,
            siteID: snapshot.siteID,
            siteName: snapshot.siteName,
            visitsToday: snapshot.visitsToday,
            delta: delta,
            sparkline: snapshot.sparkline,
            topPages: includeTopPages ? Array((snapshot.topPages ?? []).prefix(Self.topPagesLimit)) : [],
            fetchedAt: snapshot.fetchedAt,
            status: status,
            deepLinkURL: DeepLinkRoute.site(profileID: profile.id, siteID: snapshot.siteID).url,
            revenueToday: snapshot.revenueToday,
            currencyCode: currencyCode(profileID: profile.id, siteID: snapshot.siteID),
            pageviewsToday: snapshot.pageviewsToday
        )
    }

    private func currencyCode(profileID: UUID, siteID: Int) -> String? {
        snapshotCache.loadSites(for: profileID).first(where: { $0.id == siteID })?.currency
    }

    private func topSitesEntry(
        profile: ServerProfile,
        period: WidgetPeriod,
        scope: TopSitesScope,
        limit: Int,
        snapshot: OverviewSnapshot,
        status: WidgetEntryStatus
    ) -> TopSitesWidgetEntryData {
        let sites = Self.topSites(
            snapshot.sites, scope: scope, preferences: preferences(for: scope, profileID: profile.id), limit: limit
        )
        return TopSitesWidgetEntryData(
            profileID: profile.id,
            profileName: profile.name,
            period: period,
            sites: sites,
            fetchedAt: snapshot.fetchedAt,
            status: status,
            deepLinkURL: DeepLinkRoute.overview(profileID: profile.id).url,
            scope: scope,
            lacksFavourites: scope == .favourites && sites.isEmpty
        )
    }

    private func loadLiveSiteEntry(
        profile: ServerProfile,
        requestedSiteID: Int?,
        includeTopPages: Bool,
        now: Date
    ) async -> SiteWidgetEntryData {
        guard let token = storedToken(for: profile) else {
            recordFailure(kind: "site", profile: profile, detail: "No token in the shared Keychain.", now: now)
            return cachedOrNoDataSiteEntry(
                profile: profile,
                requestedSiteID: requestedSiteID,
                includeTopPages: includeTopPages,
                reason: .missingToken,
                now: now
            )
        }

        do {
            let overviewSites: [SiteOverviewItem]
            let (targetSiteID, sparkline, fetchedTopPages): SiteReports

            if let requestedSiteID {
                async let overviewTask = apiClient.topSitesOverview(
                    profile: profile, token: token, period: .today, toDate: .exact, now: now, timeZones: siteTimeZones(profile)
                )
                async let reportsTask = siteReports(
                    profile: profile, token: token, siteID: requestedSiteID, includeTopPages: includeTopPages
                )
                overviewSites = try await overviewTask
                (targetSiteID, sparkline, fetchedTopPages) = try await reportsTask
            } else {
                overviewSites = try await apiClient.topSitesOverview(
                    profile: profile, token: token, period: .today, toDate: .exact, now: now, timeZones: siteTimeZones(profile)
                )
                let discoveredSiteID = if let openSiteID = openSiteID(in: overviewSites, profileID: profile.id, now: now) {
                    openSiteID
                } else {
                    try await firstListedSiteID(profile: profile, token: token, now: now)
                }
                guard let discoveredSiteID else {
                    recordFailure(kind: "site", profile: profile, detail: "No site found for this token.", now: now)
                    return cachedOrNoDataSiteEntry(
                        profile: profile,
                        requestedSiteID: nil,
                        includeTopPages: includeTopPages,
                        reason: .noSites,
                        now: now
                    )
                }
                (targetSiteID, sparkline, fetchedTopPages) = try await askForSite(
                    discoveredSiteID, isChosen: false, overview: overviewSites, profile: profile, token: token, now: now
                ) { siteID in
                    do {
                        return try await siteReports(
                            profile: profile, token: token, siteID: siteID, includeTopPages: includeTopPages
                        )
                    } catch where Self.mayRefuseToken(error) && (error as? MatomoError)?.refusesTokenForEveryReport != true {
                        try await confirmAccess(
                            to: siteID, isChosen: false, profile: profile, token: token, after: error, now: now
                        )
                        // The token is fine and sees the site: no need to ask for the list again.
                        throw UnconfirmedAccess(cause: error)
                    }
                }
            }

            guard profileRegistry.isUnchanged(profile, token: token, in: tokenStore) else { throw ServerChanged() }
            let overviewSnapshot = OverviewSnapshot(
                profileID: profile.id,
                period: .today,
                sites: overviewSites,
                fetchedAt: now
            )
            snapshotCache.saveOverviewUnlessItLostAllSites(overviewSnapshot)
            mergeSitesCache(from: overviewSites, profileID: profile.id)

            let siteItem = overviewSites.first(where: { $0.id == targetSiteID })
            let previousWidgetSnapshot = snapshotCache.loadWidgetSite(profileID: profile.id, siteID: targetSiteID)
            // The app's dashboard cache is read, never written, by widgets.
            let cachedDashboard = snapshotCache.loadDashboard(
                profileID: profile.id,
                siteID: targetSiteID,
                preset: .today
            )

            let cachedSiteMeta = snapshotCache.loadSites(for: profile.id).first(where: { $0.id == targetSiteID })
            let siteName = siteItem?.label ?? cachedSiteMeta?.name ?? previousWidgetSnapshot?.siteName ?? String(localized: "Site \(targetSiteID)", bundle: .module)
            let visitsToday = siteItem?.visits ?? sparkline.last?.visits ?? 0
            let delta = resolveDelta(siteItem: siteItem, sparkline: sparkline)
            // Older top pages are reused only from the same day; yesterday's list is not "today".
            let sameDayPreviousPages = previousWidgetSnapshot.flatMap { isSameDay($0.fetchedAt, now: now) ? $0.topPages : nil }
            let knownTopPages = fetchedTopPages ?? sameDayPreviousPages
            let sameDayDashboardPages = cachedDashboard.flatMap { isSameDay($0.fetchedAt, now: now) ? $0.topPages : nil }
            let resolvedTopPages: [RankedRow] = includeTopPages
                ? Array((knownTopPages ?? sameDayDashboardPages ?? []).prefix(Self.topPagesLimit))
                : []

            try? snapshotCache.saveWidgetSite(
                WidgetSiteSnapshot(
                    profileID: profile.id,
                    siteID: targetSiteID,
                    siteName: siteName,
                    visitsToday: visitsToday,
                    previousVisits: siteItem?.comparableVisits,
                    sparkline: sparkline,
                    topPages: knownTopPages,
                    fetchedAt: now,
                    revenueToday: siteItem?.revenue,
                    pageviewsToday: siteItem?.pageviews
                )
            )

            return SiteWidgetEntryData(
                profileID: profile.id,
                siteID: targetSiteID,
                siteName: siteName,
                visitsToday: visitsToday,
                delta: delta,
                sparkline: sparkline,
                topPages: resolvedTopPages,
                fetchedAt: now,
                status: .live,
                deepLinkURL: DeepLinkRoute.site(profileID: profile.id, siteID: targetSiteID).url,
                revenueToday: siteItem?.revenue,
                currencyCode: cachedSiteMeta?.currency,
                pageviewsToday: siteItem?.pageviews
            )
        } catch {
            await noteFailure(error, kind: "site", profile: profile, token: token, siteID: requestedSiteID, now: now)
            return cachedOrNoDataSiteEntry(
                profile: profile,
                requestedSiteID: requestedSiteID,
                includeTopPages: includeTopPages,
                reason: .unreachable,
                now: now
            )
        }
    }

    private typealias SiteReports = (siteID: Int, sparkline: [SparklinePoint], topPages: [RankedRow]?)

    private func siteReports(
        profile: ServerProfile, token: String, siteID: Int, includeTopPages: Bool
    ) async throws -> SiteReports {
        async let sparkline = apiClient.visitsSparkline(
            profile: profile, token: token, siteID: siteID, period: "day", date: "last7"
        )
        async let topPages: [RankedRow]? = includeTopPages
            ? (try? await apiClient.topPages(
                profile: profile, token: token, siteID: siteID, period: "day", date: "today", limit: Self.topPagesLimit
            ))
            : nil
        return try await (siteID, sparkline, topPages)
    }

    /// `nil` when the token has no site and never had one. Without the sites it had before, the server refuses it.
    private func firstListedSiteID(profile: ServerProfile, token: String, now: Date) async throws -> Int? {
        let listedSites = try await apiClient.listSites(profile: profile, token: token)
        guard profileRegistry.isUnchanged(profile, token: token, in: tokenStore) else { throw ServerChanged() }
        guard !listedSites.isEmpty else {
            guard knowsSites(of: profile.id, period: .today) else { return nil }
            markTokenRefused(profile, token: token, now: now)
            throw UnconfirmedAccess(cause: nil)
        }
        try? snapshotCache.saveSites(listedSites, for: profile.id)
        return listedSites.first?.id
    }

    private func loadLiveTopSitesEntry(
        profile: ServerProfile,
        period: WidgetPeriod,
        scope: TopSitesScope,
        limit: Int,
        now: Date
    ) async -> TopSitesWidgetEntryData {
        guard let token = storedToken(for: profile) else {
            recordFailure(kind: "topSites", profile: profile, detail: "No token in the shared Keychain.", now: now)
            return cachedOrNoDataTopSitesEntry(profile: profile, period: period, scope: scope, limit: limit, reason: .missingToken)
        }

        do {
            let overviewPeriod = period.overviewPeriod
            let sites = try await apiClient.topSitesOverview(
                profile: profile,
                token: token,
                period: overviewPeriod,
                toDate: .exact,
                now: now,
                timeZones: siteTimeZones(profile)
            )
            guard profileRegistry.isUnchanged(profile, token: token, in: tokenStore) else { throw ServerChanged() }
            let snapshot = OverviewSnapshot(
                profileID: profile.id,
                period: overviewPeriod,
                sites: sites,
                fetchedAt: now
            )
            if sites.isEmpty, knowsSites(of: profile.id, period: overviewPeriod) {
                // Matomo 4 answers a refused token like this, too; the site list tells.
                try await confirmAccess(
                    to: nil, profile: profile, token: token, after: MatomoError.noAccessibleSites, now: now
                )
                recordFailure(kind: "topSites", profile: profile, detail: "The overview was empty, the site list is not.", now: now)
            }
            guard snapshotCache.saveOverviewUnlessItLostAllSites(snapshot) else {
                return cachedOrNoDataTopSitesEntry(profile: profile, period: period, scope: scope, limit: limit, reason: .noSites)
            }
            mergeSitesCache(from: sites, profileID: profile.id)

            return topSitesEntry(profile: profile, period: period, scope: scope, limit: limit, snapshot: snapshot, status: .live)
        } catch {
            await noteFailure(error, kind: "topSites", profile: profile, token: token, siteID: nil, now: now)
            return cachedOrNoDataTopSitesEntry(profile: profile, period: period, scope: scope, limit: limit, reason: .unreachable)
        }
    }

    /// Whether the token has seen a site before.
    private func knowsSites(of profileID: UUID, period: OverviewPeriod) -> Bool {
        !snapshotCache.loadSites(for: profileID).isEmpty
            || [period, .today].contains { snapshotCache.loadOverview(profileID: profileID, period: $0)?.sites.isEmpty == false }
    }

    /// Serves any cached data as `.stale`; with nothing cached, returns a `.needsData` entry for the
    /// profile. Never returns Demo data for a live profile.
    private func cachedOrNoDataSiteEntry(
        profile: ServerProfile,
        requestedSiteID: Int?,
        includeTopPages: Bool,
        reason: WidgetNoDataReason,
        now: Date
    ) -> SiteWidgetEntryData {
        let cachedOverview = snapshotCache.loadOverview(profileID: profile.id, period: .today)
        let cachedSites = snapshotCache.loadSites(for: profile.id)

        guard let fallbackSiteID = requestedSiteID
            ?? cachedSiteID(profileID: profile.id, now: now)
        else {
            return noDataSiteEntry(profile: profile, siteID: nil, siteName: nil, reason: reason)
        }

        let cachedSiteOverview = cachedOverview?.sites.first(where: { $0.id == fallbackSiteID })
        let cachedDashboard = snapshotCache.loadDashboard(
            profileID: profile.id,
            siteID: fallbackSiteID,
            preset: .today
        )

        if let widgetSnapshot = snapshotCache.loadWidgetSite(profileID: profile.id, siteID: fallbackSiteID) {
            let topPages = widgetSnapshot.topPages ?? cachedDashboard?.topPages ?? []
            // Visits come from whichever source is newer: the widget's own snapshot or the app's overview.
            let newerOverview = cachedSiteOverview.flatMap { item in
                (cachedOverview?.fetchedAt ?? .distantPast) > widgetSnapshot.fetchedAt ? item : nil
            }
            let visitsToday = newerOverview?.visits ?? widgetSnapshot.visitsToday
            let delta: TrendDelta = if let newerOverview {
                MetricFormatter.trend(current: newerOverview.visits, previous: newerOverview.comparableVisits)
            } else if let previous = widgetSnapshot.previousVisits {
                MetricFormatter.trend(current: widgetSnapshot.visitsToday, previous: previous)
            } else {
                resolveDelta(siteItem: nil, sparkline: widgetSnapshot.sparkline)
            }
            let fetchedAt = if newerOverview != nil, let overviewDate = cachedOverview?.fetchedAt {
                overviewDate
            } else {
                widgetSnapshot.fetchedAt
            }
            return SiteWidgetEntryData(
                profileID: profile.id,
                siteID: fallbackSiteID,
                siteName: newerOverview?.label ?? widgetSnapshot.siteName,
                visitsToday: visitsToday,
                delta: delta,
                sparkline: widgetSnapshot.sparkline,
                topPages: includeTopPages ? Array(topPages.prefix(Self.topPagesLimit)) : [],
                fetchedAt: fetchedAt,
                status: .stale,
                deepLinkURL: DeepLinkRoute.site(profileID: profile.id, siteID: fallbackSiteID).url,
                revenueToday: newerOverview != nil ? newerOverview?.revenue : widgetSnapshot.revenueToday,
                currencyCode: cachedSites.first(where: { $0.id == fallbackSiteID })?.currency,
                pageviewsToday: newerOverview != nil ? newerOverview?.pageviews : widgetSnapshot.pageviewsToday
            )
        }

        let siteName = cachedSiteOverview?.label
            ?? cachedSites.first(where: { $0.id == fallbackSiteID })?.name

        guard cachedSiteOverview != nil || cachedDashboard != nil else {
            return noDataSiteEntry(profile: profile, siteID: fallbackSiteID, siteName: siteName, reason: reason)
        }

        let visitsToday = cachedSiteOverview?.visits ?? cachedDashboard?.summary.visits ?? 0
        let sparkline = cachedDashboard?.sparkline ?? []
        let delta = resolveDelta(siteItem: cachedSiteOverview, sparkline: sparkline)
        let topPages = includeTopPages ? Array((cachedDashboard?.topPages ?? []).prefix(Self.topPagesLimit)) : []

        let cachedTimestamp: Date
        if let overviewDate = cachedOverview?.fetchedAt, let dashboardDate = cachedDashboard?.fetchedAt {
            cachedTimestamp = max(overviewDate, dashboardDate)
        } else {
            cachedTimestamp = cachedDashboard?.fetchedAt ?? cachedOverview?.fetchedAt ?? .distantPast
        }

        return SiteWidgetEntryData(
            profileID: profile.id,
            siteID: fallbackSiteID,
            siteName: siteName ?? String(localized: "Site \(fallbackSiteID)", bundle: .module),
            visitsToday: visitsToday,
            delta: delta,
            sparkline: sparkline,
            topPages: topPages,
            fetchedAt: cachedTimestamp,
            status: .stale,
            deepLinkURL: DeepLinkRoute.site(profileID: profile.id, siteID: fallbackSiteID).url,
            revenueToday: cachedSiteOverview?.revenue,
            currencyCode: cachedSites.first(where: { $0.id == fallbackSiteID })?.currency,
            pageviewsToday: cachedSiteOverview?.pageviews
        )
    }

    private func noDataSiteEntry(
        profile: ServerProfile,
        siteID: Int?,
        siteName: String?,
        reason: WidgetNoDataReason
    ) -> SiteWidgetEntryData {
        SiteWidgetEntryData(
            profileID: profile.id,
            siteID: siteID ?? 0,
            siteName: siteName ?? profile.name,
            visitsToday: 0,
            delta: MetricFormatter.trend(current: 0, previous: 0),
            sparkline: [],
            topPages: [],
            fetchedAt: .distantPast,
            status: .needsData(reason),
            deepLinkURL: DeepLinkRoute.overview(profileID: profile.id).url
        )
    }

    private func cachedOrNoDataTopSitesEntry(
        profile: ServerProfile,
        period: WidgetPeriod,
        scope: TopSitesScope,
        limit: Int,
        reason: WidgetNoDataReason
    ) -> TopSitesWidgetEntryData {
        if let cached = snapshotCache.loadOverview(profileID: profile.id, period: period.overviewPeriod) {
            return topSitesEntry(profile: profile, period: period, scope: scope, limit: limit, snapshot: cached, status: .stale)
        }
        return TopSitesWidgetEntryData(
            profileID: profile.id,
            profileName: profile.name,
            period: period,
            sites: [],
            fetchedAt: .distantPast,
            status: .needsData(reason),
            deepLinkURL: DeepLinkRoute.overview(profileID: profile.id).url,
            scope: scope
        )
    }

    private func resolveDelta(siteItem: SiteOverviewItem?, sparkline: [SparklinePoint]) -> TrendDelta {
        if let siteItem {
            return MetricFormatter.trend(current: siteItem.visits, previous: siteItem.comparableVisits)
        }
        if sparkline.count >= 2 {
            return MetricFormatter.trend(
                current: sparkline[sparkline.count - 1].visits,
                previous: sparkline[sparkline.count - 2].visits
            )
        }
        return MetricFormatter.trend(current: 0, previous: 0)
    }

    private func mergeSitesCache(from overviewSites: [SiteOverviewItem], profileID: UUID) {
        guard !overviewSites.isEmpty else {
            return
        }
        var existing = snapshotCache.loadSites(for: profileID)
        let incoming = overviewSites.map { MatomoSite(id: $0.id, name: $0.label, mainURL: $0.mainURL) }

        if existing.isEmpty {
            try? snapshotCache.saveOverviewSites(incoming, for: profileID)
            return
        }

        var changed = false
        for site in incoming {
            if let index = existing.firstIndex(where: { $0.id == site.id }) {
                let filled = site.filled(from: existing[index])
                if existing[index] != filled {
                    existing[index] = filled
                    changed = true
                }
            } else {
                existing.append(site)
                changed = true
            }
        }
        if changed {
            try? snapshotCache.saveOverviewSites(existing, for: profileID)
        }
    }
}

// MARK: - Goals (N2.5)

extension WidgetDataLoader {
    /// Builds a deterministic Demo Mode entry for the goals widget.
    public static func demoGoalsEntry(
        siteID: Int = DemoDataProvider.sites[0].id, now: Date = Date()
    ) -> GoalsWidgetEntryData {
        let site = DemoDataProvider.sites.first(where: { $0.id == siteID }) ?? DemoDataProvider.sites[0]
        let overall = DemoDataProvider.goalsSnapshot(siteID: site.id, range: .preset(.today), now: now).overall
        return GoalsWidgetEntryData(
            profileID: DemoDataProvider.demoProfileID,
            siteID: site.id,
            siteName: site.name,
            conversionsToday: overall?.conversions ?? 0,
            conversionRate: overall?.conversionRate?.numericValue,
            revenue: overall?.revenue,
            currencyCode: site.currency,
            fetchedAt: now,
            status: .demo,
            deepLinkURL: DeepLinkRoute.site(profileID: DemoDataProvider.demoProfileID, siteID: site.id).url,
            hasGoals: overall != nil
        )
    }

    /// Loads the goals widget's data. Usually one request (`Goals.get`); whether a site without conversions has
    /// goals at all is asked once per day.
    public func loadGoalsEntry(
        pinnedProfileID: UUID?,
        pinnedSiteID: Int?,
        policy: WidgetLoadPolicy = .cacheIfFresh,
        now: Date = Date()
    ) async -> GoalsWidgetEntryData {
        switch resolveTarget(pinnedProfileID: pinnedProfileID, pinnedSiteID: pinnedSiteID) {
        case let .demo(siteID):
            return Self.demoGoalsEntry(siteID: siteID ?? DemoDataProvider.sites[0].id, now: now)
        case let .live(profile, requestedSiteID):
            let knownSiteID = requestedSiteID ?? cachedSiteID(profileID: profile.id, now: now)
            let storedToken = storedToken(for: profile)
            guard await mayAsk(profile, siteID: requestedSiteID, kind: "goals", policy: policy, now: now) else {
                return cachedOrNoDataGoalsEntry(profile: profile, siteID: knownSiteID, reason: .unreachable)
            }
            if let knownSiteID, let cached = cachedGoals(profileID: profile.id, siteID: knownSiteID),
               // Without a token that is what's wrong, whatever the server said before.
               storedToken != nil || !lacksGoals(cached),
               isCurrent(cached, policy: policy, now: now)
            {
                let isRefused = cached.refusedAt != nil && cached.isUnavailable != true
                return goalsEntry(profile: profile, from: cached, status: isRefused ? .stale : .live)
            }
            guard let token = storedToken else {
                if policy != .cacheOnly {
                    recordFailure(kind: "goals", profile: profile, detail: "No token in the shared Keychain.", now: now)
                }
                return cachedOrNoDataGoalsEntry(profile: profile, siteID: knownSiteID, reason: .missingToken)
            }
            if policy == .cacheOnly {
                return cachedOrNoDataGoalsEntry(profile: profile, siteID: knownSiteID, reason: .unreachable)
            }
            do {
                let discoveredSiteID = if let knownSiteID {
                    knownSiteID
                } else {
                    try await discoverSiteID(profile: profile, token: token, now: now)
                }
                guard let siteID = discoveredSiteID else {
                    recordFailure(kind: "goals", profile: profile, detail: "No site found for this token.", now: now)
                    return cachedOrNoDataGoalsEntry(profile: profile, siteID: nil, reason: .noSites)
                }
                let snapshot = try await askForSite(
                    siteID, isChosen: requestedSiteID != nil, profile: profile, token: token, now: now
                ) {
                    try await fetchGoals(
                        profile: profile, token: token, siteID: $0, isChosen: requestedSiteID != nil,
                        isTap: policy == .forceNetwork, now: now
                    )
                }
                guard profileRegistry.isUnchanged(profile, token: token, in: tokenStore) else { throw ServerChanged() }
                try? snapshotCache.saveWidgetGoals(snapshot)
                let keepsNumber = snapshot.refusedAt != nil && snapshot.isUnavailable != true
                return goalsEntry(profile: profile, from: snapshot, status: keepsNumber ? .stale : .live)
            } catch {
                await noteFailure(error, kind: "goals", profile: profile, token: token, siteID: requestedSiteID, now: now)
                return cachedOrNoDataGoalsEntry(profile: profile, siteID: knownSiteID, reason: .unreachable)
            }
        }
    }

    /// - Parameter isTap: someone wants to know now, so "no goals" is asked again whatever its age.
    private func fetchGoals(
        profile: ServerProfile, token: String, siteID: Int, isChosen: Bool, isTap: Bool, now: Date
    ) async throws -> WidgetGoalsSnapshot {
        let summary: GoalSummary
        do {
            summary = try await apiClient.goalSummary(profile: profile, token: token, siteID: siteID, period: "day", date: "today")
        } catch where BreakdownCatalog.isUnavailable(error) {
            try await confirmAccess(
                to: siteID, isChosen: isChosen, profile: profile, token: token, after: error, now: now
            )
            recordFailure(kind: "goals", profile: profile, error: error, token: token, now: now)
            let previous = cachedGoals(profileID: profile.id, siteID: siteID)
            // One passing error doesn't replace today's number; the second in a row does.
            let keepsNumber = previous.map { $0.refusedAt == nil && !lacksGoals($0) && isSameDay($0.fetchedAt, now: now) } ?? false
            return (previous ?? WidgetGoalsSnapshot(profileID: profile.id, siteID: siteID, conversionsToday: 0, fetchedAt: now))
                .refused(at: now, isUnavailable: !keepsNumber)
        }

        var hasGoals: Bool?
        var checkedAt: Date?
        if summary.conversions > 0 || isShop(profileID: profile.id, siteID: siteID) {
            (hasGoals, checkedAt) = (true, now)
        } else {
            let known = cachedGoals(profileID: profile.id, siteID: siteID)
            (hasGoals, checkedAt) = (known?.hasGoals, known?.goalsCheckedAt)
            if hasGoals == nil || (isTap && hasGoals == false) || !Self.isWithin(Self.goalsCheckLifetime, of: checkedAt, now: now),
               let goals = try? await apiClient.goals(profile: profile, token: token, siteID: siteID)
            {
                (hasGoals, checkedAt) = (!goals.isEmpty, now)
            }
        }
        return WidgetGoalsSnapshot(
            profileID: profile.id,
            siteID: siteID,
            conversionsToday: summary.conversions,
            conversionRate: summary.conversionRate?.numericValue,
            revenue: summary.revenue,
            fetchedAt: now,
            hasGoals: hasGoals,
            goalsCheckedAt: checkedAt
        )
    }

    /// The widget's own snapshot or the dashboard's goals for today, whichever is newer.
    private func cachedGoals(profileID: UUID, siteID: Int) -> WidgetGoalsSnapshot? {
        let own = snapshotCache.loadWidgetGoals(profileID: profileID, siteID: siteID)
        guard let app = snapshotCache.loadGoals(profileID: profileID, siteID: siteID, range: .preset(.today)),
              app.fetchedAt > own.map({ $0.refusedAt ?? $0.fetchedAt }) ?? .distantPast,
              // Without goals the dashboard doesn't ask for conversions, but a shop has orders.
              app.overall != nil || !isShop(profileID: profileID, siteID: siteID)
        else {
            return own
        }
        return WidgetGoalsSnapshot(
            profileID: profileID,
            siteID: siteID,
            conversionsToday: app.overall?.conversions ?? 0,
            conversionRate: app.overall?.conversionRate?.numericValue,
            revenue: app.overall?.revenue,
            fetchedAt: app.fetchedAt,
            hasGoals: !app.goals.isEmpty,
            goalsCheckedAt: app.fetchedAt
        )
    }

    private func lacksGoals(_ snapshot: WidgetGoalsSnapshot) -> Bool {
        snapshot.isUnavailable == true
            || (snapshot.hasGoals == false && !isShop(profileID: snapshot.profileID, siteID: snapshot.siteID))
    }

    /// Whether the snapshot can be shown without a request.
    private func isCurrent(_ snapshot: WidgetGoalsSnapshot, policy: WidgetLoadPolicy, now: Date) -> Bool {
        if policy == .forceNetwork {
            return (snapshot.refusedAt != nil || lacksGoals(snapshot))
                && Self.isWithin(Self.refusedTapInterval, of: snapshot.refusedAt ?? snapshot.fetchedAt, now: now)
        }
        if let refusedAt = snapshot.refusedAt {
            return isWithinRetryInterval(refusedAt, isUnavailable: snapshot.isUnavailable == true, now: now)
        }
        if lacksGoals(snapshot) {
            return Self.isWithin(Self.goalsCheckLifetime, of: snapshot.goalsCheckedAt, now: now)
        }
        return isFresh(snapshot.fetchedAt, now: now)
    }

    private func goalsEntry(
        profile: ServerProfile, from snapshot: WidgetGoalsSnapshot, status: WidgetEntryStatus
    ) -> GoalsWidgetEntryData {
        GoalsWidgetEntryData(
            profileID: profile.id,
            siteID: snapshot.siteID,
            siteName: cachedSiteName(profileID: profile.id, siteID: snapshot.siteID),
            conversionsToday: snapshot.conversionsToday,
            conversionRate: snapshot.conversionRate,
            revenue: snapshot.revenue,
            currencyCode: currencyCode(profileID: profile.id, siteID: snapshot.siteID),
            fetchedAt: snapshot.fetchedAt,
            status: status,
            deepLinkURL: DeepLinkRoute.site(profileID: profile.id, siteID: snapshot.siteID).url,
            hasGoals: !lacksGoals(snapshot)
        )
    }

    private func cachedOrNoDataGoalsEntry(
        profile: ServerProfile, siteID: Int?, reason: WidgetNoDataReason
    ) -> GoalsWidgetEntryData {
        // "No goals" doesn't explain a missing token or a server that doesn't answer.
        if let siteID, let cached = cachedGoals(profileID: profile.id, siteID: siteID), !lacksGoals(cached) {
            return goalsEntry(profile: profile, from: cached, status: .stale)
        }
        return GoalsWidgetEntryData(
            profileID: profile.id,
            siteID: siteID ?? 0,
            siteName: siteID.map { cachedSiteName(profileID: profile.id, siteID: $0) } ?? profile.name,
            conversionsToday: 0,
            conversionRate: nil,
            revenue: nil,
            currencyCode: nil,
            fetchedAt: .distantPast,
            status: .needsData(reason),
            deepLinkURL: DeepLinkRoute.overview(profileID: profile.id).url
        )
    }

}

// MARK: - Live visitors (N2.6)

extension WidgetDataLoader {
    /// Builds a deterministic Demo Mode entry for the live visitors widget.
    public static func demoLiveEntry(
        siteID: Int = DemoDataProvider.sites[0].id, now: Date = Date()
    ) -> LiveWidgetEntryData {
        let site = DemoDataProvider.sites.first(where: { $0.id == siteID }) ?? DemoDataProvider.sites[0]
        return LiveWidgetEntryData(
            profileID: DemoDataProvider.demoProfileID,
            siteID: site.id,
            siteName: site.name,
            visitors: DemoDataProvider.liveVisitors(siteID: site.id),
            fetchedAt: now,
            status: .demo,
            deepLinkURL: DeepLinkRoute.site(profileID: DemoDataProvider.demoProfileID, siteID: site.id).url
        )
    }

    /// Loads the live visitors widget's data with one request (`Live.getCounters`, 30 minutes). A number is live
    /// for the freshness window only, whatever the calendar day.
    public func loadLiveEntry(
        pinnedProfileID: UUID?,
        pinnedSiteID: Int?,
        policy: WidgetLoadPolicy = .cacheIfFresh,
        now: Date = Date()
    ) async -> LiveWidgetEntryData {
        switch resolveTarget(pinnedProfileID: pinnedProfileID, pinnedSiteID: pinnedSiteID) {
        case let .demo(siteID):
            return Self.demoLiveEntry(siteID: siteID ?? DemoDataProvider.sites[0].id, now: now)
        case let .live(profile, requestedSiteID):
            let token = storedToken(for: profile)
            let knownSiteID = requestedSiteID ?? cachedSiteID(profileID: profile.id, now: now)
            let cached = knownSiteID.flatMap { snapshotCache.loadWidgetLive(profileID: profile.id, siteID: $0) }
            let mayAsk = await mayAsk(profile, siteID: requestedSiteID, kind: "live", policy: policy, now: now)
            if mayAsk, let cached, isCurrent(cached, policy: policy, now: now), token != nil || cached.isUnavailable != true {
                return liveEntry(profile: profile, from: cached)
            }
            func fallback(_ reason: WidgetNoDataReason) -> LiveWidgetEntryData {
                if let cached, cached.visitors != nil, cached.isUnavailable != true {
                    return liveEntry(profile: profile, from: cached, isStale: true)
                }
                return LiveWidgetEntryData(
                    profileID: profile.id,
                    siteID: knownSiteID ?? 0,
                    siteName: knownSiteID.map { cachedSiteName(profileID: profile.id, siteID: $0) } ?? profile.name,
                    visitors: 0,
                    fetchedAt: .distantPast,
                    status: .needsData(reason),
                    deepLinkURL: DeepLinkRoute.overview(profileID: profile.id).url
                )
            }
            guard let token else {
                if policy != .cacheOnly {
                    recordFailure(kind: "live", profile: profile, detail: "No token in the shared Keychain.", now: now)
                }
                return fallback(.missingToken)
            }
            if policy == .cacheOnly || !mayAsk {
                return fallback(.unreachable)
            }
            do {
                let discoveredSiteID = if let knownSiteID {
                    knownSiteID
                } else {
                    try await discoverSiteID(profile: profile, token: token, now: now)
                }
                guard let siteID = discoveredSiteID else {
                    recordFailure(kind: "live", profile: profile, detail: "No site found for this token.", now: now)
                    return fallback(.noSites)
                }
                let snapshot = try await askForSite(
                    siteID, isChosen: requestedSiteID != nil, profile: profile, token: token, now: now
                ) {
                    try await fetchLive(profile: profile, token: token, siteID: $0, isChosen: requestedSiteID != nil, now: now)
                }
                guard profileRegistry.isUnchanged(profile, token: token, in: tokenStore) else { throw ServerChanged() }
                try? snapshotCache.saveWidgetLive(snapshot)
                return liveEntry(profile: profile, from: snapshot)
            } catch {
                await noteFailure(error, kind: "live", profile: profile, token: token, siteID: requestedSiteID, now: now)
                return fallback(.unreachable)
            }
        }
    }

    private func fetchLive(
        profile: ServerProfile, token: String, siteID: Int, isChosen: Bool, now: Date
    ) async throws -> WidgetLiveSnapshot {
        do {
            let counters = try await apiClient.liveCounters(profile: profile, token: token, siteID: siteID)
            return WidgetLiveSnapshot(profileID: profile.id, siteID: siteID, visitors: counters.activeVisitors, fetchedAt: now)
        } catch where BreakdownCatalog.isUnavailable(error) {
            try await confirmAccess(
                to: siteID, isChosen: isChosen, profile: profile, token: token, after: error, now: now
            )
            recordFailure(kind: "live", profile: profile, error: error, token: token, now: now)
            let previous = snapshotCache.loadWidgetLive(profileID: profile.id, siteID: siteID)
            // One passing error doesn't replace today's number; the second in a row does.
            let keepsNumber = previous.map {
                $0.refusedAt == nil && $0.visitors != nil && isSameDay($0.fetchedAt, now: now)
            } ?? false
            return WidgetLiveSnapshot(
                profileID: profile.id, siteID: siteID, visitors: previous?.visitors, fetchedAt: previous?.fetchedAt ?? now,
                isUnavailable: keepsNumber ? nil : true, refusedAt: now
            )
        }
    }

    /// Whether the snapshot can be shown without a request.
    private func isCurrent(_ snapshot: WidgetLiveSnapshot, policy: WidgetLoadPolicy, now: Date) -> Bool {
        guard let refusedAt = snapshot.refusedAt else {
            return policy != .forceNetwork && Self.isWithin(freshnessWindow, of: snapshot.fetchedAt, now: now)
        }
        return policy == .forceNetwork
            ? Self.isWithin(Self.refusedTapInterval, of: refusedAt, now: now)
            : isWithinRetryInterval(refusedAt, isUnavailable: snapshot.isUnavailable == true, now: now)
    }

    /// The time of an unavailable entry is that of the refusal: the timeline waits from there.
    private func liveEntry(profile: ServerProfile, from snapshot: WidgetLiveSnapshot, isStale: Bool = false) -> LiveWidgetEntryData {
        let isUnavailable = snapshot.isUnavailable == true
        let status: WidgetEntryStatus = if isUnavailable {
            .needsData(.unavailable)
        } else {
            isStale || snapshot.refusedAt != nil ? .stale : .live
        }
        return LiveWidgetEntryData(
            profileID: profile.id,
            siteID: snapshot.siteID,
            siteName: cachedSiteName(profileID: profile.id, siteID: snapshot.siteID),
            visitors: isUnavailable ? 0 : snapshot.visitors ?? 0,
            fetchedAt: isUnavailable ? snapshot.refusedAt ?? snapshot.fetchedAt : snapshot.fetchedAt,
            status: status,
            deepLinkURL: DeepLinkRoute.site(profileID: profile.id, siteID: snapshot.siteID).url
        )
    }
}

// MARK: - Monthly target (P2.6)

extension WidgetDataLoader {
    /// Builds a deterministic Demo Mode entry for the target widget. Demo Mode's first site has a target.
    public static func demoTargetEntry(
        siteID: Int = DemoDataProvider.sites[0].id, now: Date = Date()
    ) -> TargetWidgetEntryData {
        let site = DemoDataProvider.sites.first(where: { $0.id == siteID }) ?? DemoDataProvider.sites[0]
        let target = DemoDataProvider.target(siteID: site.id)
        return TargetWidgetEntryData(
            profileID: DemoDataProvider.demoProfileID,
            siteID: site.id,
            siteName: site.name,
            target: target?.monthlyVisits,
            progress: target.flatMap {
                TargetProgress.make(target: $0.monthlyVisits, days: DemoDataProvider.targetDays(siteID: site.id, now: now))
            },
            fetchedAt: now,
            status: target == nil ? .needsData(.noTarget) : .demo,
            deepLinkURL: DeepLinkRoute.site(profileID: DemoDataProvider.demoProfileID, siteID: site.id).url
        )
    }

    /// Loads the target widget's data: the target from the device, and with one request (`VisitsSummary.get`,
    /// the last 31 days) the days it is measured against. A widget without a chosen site shows the server's first
    /// target. Without a target nothing is asked.
    public func loadTargetEntry(
        pinnedProfileID: UUID?,
        pinnedSiteID: Int?,
        policy: WidgetLoadPolicy = .cacheIfFresh,
        now: Date = Date()
    ) async -> TargetWidgetEntryData {
        switch resolveTarget(pinnedProfileID: pinnedProfileID, pinnedSiteID: pinnedSiteID) {
        case let .demo(siteID):
            return Self.demoTargetEntry(siteID: siteID ?? DemoDataProvider.sites[0].id, now: now)
        case let .live(profile, requestedSiteID):
            func noData(_ reason: WidgetNoDataReason, siteID: Int?) -> TargetWidgetEntryData {
                TargetWidgetEntryData(
                    profileID: profile.id,
                    siteID: siteID ?? 0,
                    siteName: siteID.map { cachedSiteName(profileID: profile.id, siteID: $0) } ?? profile.name,
                    target: nil,
                    progress: nil,
                    fetchedAt: .distantPast,
                    status: .needsData(reason),
                    // A site without a target opens where one is set.
                    deepLinkURL: siteID.map { DeepLinkRoute.site(profileID: profile.id, siteID: $0).url }
                        ?? DeepLinkRoute.overview(profileID: profile.id).url
                )
            }
            let targets: [SiteTarget]
            do {
                targets = try targetStore.read(profileID: profile.id)
            } catch {
                // Not "no target": the file is there and can't be read now.
                if policy != .cacheOnly {
                    recordFailure(kind: "target", profile: profile, detail: "The targets could not be read.", now: now)
                }
                return noData(.unreachable, siteID: requestedSiteID)
            }
            let chosen = if let requestedSiteID {
                targets.first { $0.siteID == requestedSiteID }
            } else {
                targets.first
            }
            guard let target = chosen else {
                return noData(.noTarget, siteID: requestedSiteID)
            }

            let siteID = target.siteID
            let token = storedToken(for: profile)
            let cached = snapshotCache.loadWidgetTarget(profileID: profile.id, siteID: siteID)
            let mayAsk = await mayAsk(profile, siteID: requestedSiteID, kind: "target", policy: policy, now: now)
            if mayAsk, let cached, isCurrent(cached, policy: policy, now: now), token != nil || cached.isUnavailable != true {
                return targetEntry(profile: profile, target: target, from: cached)
            }
            func fallback(_ reason: WidgetNoDataReason) -> TargetWidgetEntryData {
                if let cached, !cached.days.isEmpty, cached.isUnavailable != true {
                    return targetEntry(profile: profile, target: target, from: cached, isStale: true)
                }
                return noData(reason, siteID: siteID)
            }
            guard let token else {
                if policy != .cacheOnly {
                    recordFailure(kind: "target", profile: profile, detail: "No token in the shared Keychain.", now: now)
                }
                return fallback(.missingToken)
            }
            if policy == .cacheOnly || !mayAsk {
                return fallback(.unreachable)
            }
            do {
                let snapshot = try await fetchTarget(profile: profile, token: token, siteID: siteID, now: now)
                guard profileRegistry.isUnchanged(profile, token: token, in: tokenStore) else { throw ServerChanged() }
                try? snapshotCache.saveWidgetTarget(snapshot)
                return targetEntry(profile: profile, target: target, from: snapshot)
            } catch {
                await noteFailure(error, kind: "target", profile: profile, token: token, siteID: requestedSiteID, now: now)
                return fallback(.unreachable)
            }
        }
    }

    private func fetchTarget(profile: ServerProfile, token: String, siteID: Int, now: Date) async throws -> WidgetTargetSnapshot {
        do {
            let days = try await apiClient.targetDays(profile: profile, token: token, siteID: siteID)
            return WidgetTargetSnapshot(profileID: profile.id, siteID: siteID, days: days, fetchedAt: now)
        } catch where BreakdownCatalog.isUnavailable(error) {
            // The target names its site, so no other site can take its place.
            try await confirmAccess(to: siteID, profile: profile, token: token, after: error, now: now)
            recordFailure(kind: "target", profile: profile, error: error, token: token, now: now)
            let previous = snapshotCache.loadWidgetTarget(profileID: profile.id, siteID: siteID)
            // One passing error doesn't replace today's month; the second in a row does.
            let keepsDays = previous.map {
                $0.refusedAt == nil && !$0.days.isEmpty && isSameDay($0.fetchedAt, now: now)
            } ?? false
            return WidgetTargetSnapshot(
                profileID: profile.id, siteID: siteID, days: previous?.days ?? [], fetchedAt: previous?.fetchedAt ?? now,
                isUnavailable: keepsDays ? nil : true, refusedAt: now
            )
        }
    }

    /// Whether the snapshot can be shown without a request.
    private func isCurrent(_ snapshot: WidgetTargetSnapshot, policy: WidgetLoadPolicy, now: Date) -> Bool {
        guard let refusedAt = snapshot.refusedAt else {
            return policy != .forceNetwork && isFresh(snapshot.fetchedAt, now: now)
        }
        return policy == .forceNetwork
            ? Self.isWithin(Self.refusedTapInterval, of: refusedAt, now: now)
            : isWithinRetryInterval(refusedAt, isUnavailable: snapshot.isUnavailable == true, now: now)
    }

    /// The progress is worked out here, from the target as it is now. A server that doesn't give the visits leaves
    /// the target alone; its time is that of the refusal.
    private func targetEntry(
        profile: ServerProfile, target: SiteTarget, from snapshot: WidgetTargetSnapshot, isStale: Bool = false
    ) -> TargetWidgetEntryData {
        let isUnavailable = snapshot.isUnavailable == true
        return TargetWidgetEntryData(
            profileID: profile.id,
            siteID: snapshot.siteID,
            siteName: cachedSiteName(profileID: profile.id, siteID: snapshot.siteID),
            target: target.monthlyVisits,
            progress: isUnavailable ? nil : TargetProgress.make(target: target.monthlyVisits, days: snapshot.days),
            fetchedAt: isUnavailable ? snapshot.refusedAt ?? snapshot.fetchedAt : snapshot.fetchedAt,
            status: !isUnavailable && (isStale || snapshot.refusedAt != nil) ? .stale : .live,
            deepLinkURL: DeepLinkRoute.site(profileID: profile.id, siteID: snapshot.siteID).url
        )
    }
}

// MARK: - The Watch's screens (N4.3)

extension WidgetDataLoader {
    /// What to say about an entry that was loaded just now. A refused token is named until the server has taken it
    /// again, whatever is still in the cache.
    public func watchProblem(profileID: UUID, siteID: Int?, status: WidgetEntryStatus) -> WatchProblem? {
        guard !status.isDemo, let profile = profileRegistry.load().profiles.first(where: { $0.id == profileID }) else {
            return nil
        }
        if !hasToken(for: profile) || snapshotCache.loadTokenRefusal(for: profileID) != nil { return .token }
        if let siteID, snapshotCache.loadSiteRefusal(for: profileID, siteID: siteID) != nil { return .site }
        switch status {
        case .live, .demo, .needsData(.unavailable), .needsData(.noTarget): return nil
        case .needsData(.noSites): return .noSites
        case .stale, .needsData(.unreachable), .needsData(.missingToken): return .connection
        }
    }

    /// The sites a complication can be set to, from the cache: the active server's first, and of each server the
    /// favourites, then the busiest. In Demo Mode its own.
    /// - Parameter limit: for each server.
    public func watchSiteChoices(limit: Int = 15) -> [WatchSiteChoice] {
        let state = profileRegistry.load()
        if state.isDemoMode {
            return DemoDataProvider.sites.map {
                WatchSiteChoice(profileID: DemoDataProvider.demoProfileID, siteID: $0.id, siteName: $0.name, serverName: nil)
            }
        }
        let servers = state.profiles.filter { $0.id == state.activeProfileID } + state.profiles.filter { $0.id != state.activeProfileID }
        return servers.flatMap { server in
            let busiest = snapshotCache.loadOverview(profileID: server.id, period: .today)?.sites.map { ($0.id, $0.label) }
            let sites = busiest ?? snapshotCache.loadSites(for: server.id).map { ($0.id, $0.name) }
            let favourites = Set(sitePreferences?.load(profileID: server.id).favourites ?? [])
            let ordered = sites.filter { favourites.contains($0.0) } + sites.filter { !favourites.contains($0.0) }
            return ordered.prefix(limit).map { id, name in
                WatchSiteChoice(
                    profileID: server.id, siteID: id, siteName: name, serverName: servers.count > 1 ? server.name : nil
                )
            }
        }
    }
}

// MARK: - Shared by the widgets that ask for one site only

extension WidgetDataLoader {

    /// The site a widget without a chosen one shows: the busiest known that wasn't refused in the last hour.
    private func cachedSiteID(profileID: UUID, now: Date) -> Int? {
        openSiteID(in: snapshotCache.loadOverview(profileID: profileID, period: .today)?.sites ?? [], profileID: profileID, now: now)
    }

    /// The first of `overview` that wasn't refused in the last hour, else of the cached site list.
    private func openSiteID(in overview: [SiteOverviewItem], profileID: UUID, now: Date) -> Int? {
        func isOpen(_ siteID: Int) -> Bool {
            !Self.isWithin(Self.tokenRetryInterval, of: snapshotCache.loadSiteRefusal(for: profileID, siteID: siteID), now: now)
        }
        return overview.first { isOpen($0.id) }?.id ?? snapshotCache.loadSites(for: profileID).first { isOpen($0.id) }?.id
    }

    /// The same when nothing is cached yet; `nil` when the token has no site.
    private func discoverSiteID(profile: ServerProfile, token: String, now: Date) async throws -> Int? {
        try await refreshOverview(profile: profile, token: token, now: now)
        if let siteID = cachedSiteID(profileID: profile.id, now: now) {
            return siteID
        }
        return try await firstListedSiteID(profile: profile, token: token, now: now)
    }

    /// The busiest site that the server's own list has. An overview can go on listing others: they are passed over for
    /// an hour, all at once, so that no widget asks for one after the other.
    /// - Parameter overview: today's, when it was asked for just now.
    private func siteID(
        listedIn listed: [MatomoSite], overview: [SiteOverviewItem]?, profile: ServerProfile, token: String, now: Date
    ) async throws -> Int? {
        try await refreshOverview(with: overview, profile: profile, token: token, now: now)
        let visible = Set(listed.map(\.id))
        // When the answer was empty, still the one of before.
        let ranked = snapshotCache.loadOverview(profileID: profile.id, period: .today)?.sites.map(\.id) ?? []
        for siteID in ranked where !visible.contains(siteID) {
            snapshotCache.saveSiteRefusal(for: profile.id, siteID: siteID, at: now)
        }
        if let busiest = ranked.first(where: visible.contains) {
            return busiest
        }
        try? snapshotCache.saveSites(listed, for: profile.id)
        return listed.first?.id
    }

    private func refreshOverview(
        with overview: [SiteOverviewItem]? = nil, profile: ServerProfile, token: String, now: Date
    ) async throws {
        let sites = if let overview {
            overview
        } else {
            try await apiClient.topSitesOverview(
                    profile: profile, token: token, period: .today, toDate: .estimated, now: now, timeZones: siteTimeZones(profile)
                )
        }
        guard profileRegistry.isUnchanged(profile, token: token, in: tokenStore) else { throw ServerChanged() }
        snapshotCache.saveOverviewUnlessItLostAllSites(
            OverviewSnapshot(profileID: profile.id, period: .today, sites: sites, fetchedAt: now)
        )
        mergeSitesCache(from: sites, profileID: profile.id)
    }

    /// The time zones of the server's websites, from the list of sites kept on the device.
    private func siteTimeZones(_ profile: ServerProfile) -> [Int: TimeZone] {
        snapshotCache.loadSites(for: profile.id).timeZonesByID
    }

    private func cachedSiteName(profileID: UUID, siteID: Int) -> String {
        snapshotCache.loadSites(for: profileID).first(where: { $0.id == siteID })?.name
            ?? snapshotCache.loadOverview(profileID: profileID, period: .today)?.sites.first(where: { $0.id == siteID })?.label
            ?? String(localized: "Site \(siteID)", bundle: .module)
    }

    private func isShop(profileID: UUID, siteID: Int) -> Bool {
        snapshotCache.loadSites(for: profileID).first(where: { $0.id == siteID })?.isEcommerce == true
    }

    /// Asks `fetch` for a site. When nobody chose that site and it is gone, the overview is loaded once and the
    /// busiest site that the token can see takes its place.
    /// - Parameter overview: today's, when it was asked for just now.
    private func askForSite<Answer>(
        _ siteID: Int, isChosen: Bool, overview: [SiteOverviewItem]? = nil, profile: ServerProfile, token: String, now: Date,
        fetch: (Int) async throws -> Answer
    ) async throws -> Answer {
        do {
            return try await fetch(siteID)
        } catch let missing as MissingSite where !isChosen {
            guard let next = try await self.siteID(
                listedIn: missing.listed, overview: overview, profile: profile, token: token, now: now
            ) else {
                throw missing
            }
            return try await fetch(next)
        }
    }

    /// Returns when the token can still see the site (any site when `nil`), otherwise throws. Matomo 4 answers a
    /// refused token like a missing permission, in the server's language, so what one report says doesn't tell the
    /// two apart. An empty list stops the whole server; a list without the site only that site's widgets, and only
    /// when someone chose it.
    private func confirmAccess(
        to siteID: Int?, isChosen: Bool = true, profile: ServerProfile, token: String, after refusal: Error? = nil, now: Date
    ) async throws {
        let listed = try await Self.siteLists.list(profile: profile, token: token) {
            // Another widget may have found out while this one was waiting.
            if refusal != nil, isTokenRefused(profile, within: Self.tokenRetryInterval, now: now) {
                throw UnconfirmedAccess(cause: refusal)
            }
            do {
                let sites = try await apiClient.listSites(profile: profile, token: token)
                if sites.isEmpty {
                    markTokenRefused(profile, token: token, now: now)
                }
                return sites
            } catch where Self.mayRefuseToken(error) {
                markTokenRefused(profile, token: token, now: now)
                throw UnconfirmedAccess(cause: error)
            }
        }
        guard !listed.isEmpty else { throw UnconfirmedAccess(cause: refusal) }
        guard profileRegistry.isUnchanged(profile, token: token, in: tokenStore) else { throw ServerChanged() }
        snapshotCache.clearTokenRefusal(for: profile.id)
        // Checked here and not with the request, which widgets of other sites may share.
        guard let siteID else { return }
        guard listed.contains(where: { $0.id == siteID }) else {
            guard isChosen else { throw MissingSite(listed: listed) }
            snapshotCache.saveSiteRefusal(for: profile.id, siteID: siteID, at: now)
            throw UnconfirmedAccess(cause: refusal)
        }
        snapshotCache.clearSiteRefusal(for: profile.id, siteID: siteID)
    }

    /// Whether the widget may go on: always, unless the server refused its token or the site. Then nothing is sent
    /// for an hour (a tap: 15 minutes), and after that one request finds out, for a token for all widgets.
    /// - Parameter siteID: the site someone chose for the widget, if any.
    private func mayAsk(
        _ profile: ServerProfile, siteID: Int?, kind: String, policy: WidgetLoadPolicy, now: Date
    ) async -> Bool {
        let refusals = [
            snapshotCache.loadTokenRefusal(for: profile.id),
            siteID.flatMap { snapshotCache.loadSiteRefusal(for: profile.id, siteID: $0) },
        ].compactMap { $0 }
        guard !refusals.isEmpty, let token = storedToken(for: profile) else {
            return true
        }
        let interval = policy == .forceNetwork ? Self.tokenTapInterval : Self.tokenRetryInterval
        guard policy != .cacheOnly, !refusals.contains(where: { Self.isWithin(interval, of: $0, now: now) }) else {
            return false
        }
        do {
            try await confirmAccess(to: siteID, profile: profile, token: token, now: now)
            return true
        } catch {
            await noteFailure(error, kind: kind, profile: profile, token: token, siteID: siteID, now: now)
            return false
        }
    }

    /// Logs why a load failed, and remembers a refused token.
    private func noteFailure(
        _ error: Error, kind: String, profile: ServerProfile, token: String, siteID: Int?, now: Date
    ) async {
        // The answer of a server that was edited or deleted since says nothing about the one that is set up now.
        guard profileRegistry.isUnchanged(profile, token: token, in: tokenStore), !(error is ServerChanged) else { return }
        if error is UnconfirmedAccess || error is MissingSite {
            let cause = (error as? UnconfirmedAccess)?.cause ?? MatomoError.noAccessibleSites
            recordFailure(kind: kind, profile: profile, error: cause, token: token, now: now)
            return
        }
        recordFailure(kind: kind, profile: profile, error: error, token: token, now: now)
        snapshotCache.noteTokenRefusal(error, for: profile.id, at: now)
        if (error as? MatomoError)?.refusesTokenForEveryReport != true, Self.mayRefuseToken(error) {
            try? await confirmAccess(to: siteID, profile: profile, token: token, after: error, now: now)
        }
    }

    private func isTokenRefused(_ profile: ServerProfile, within interval: TimeInterval, now: Date) -> Bool {
        Self.isWithin(interval, of: snapshotCache.loadTokenRefusal(for: profile.id), now: now)
    }

    private func markTokenRefused(_ profile: ServerProfile, token: String, now: Date) {
        if profileRegistry.isUnchanged(profile, token: token, in: tokenStore) {
            snapshotCache.saveTokenRefusal(for: profile.id, at: now)
        }
    }

    /// Whether Matomo itself refused the request, so that it may count against the address. A wrong path, a server
    /// error or no answer doesn't.
    private static func mayRefuseToken(_ error: Error) -> Bool {
        switch error as? MatomoError {
        case .apiError?: true
        case let .httpError(statusCode, _)?: statusCode == 401 || statusCode == 403
        default: false
        }
    }

    private static let siteLists = SiteListRequests()

    /// After a refusal: as usual while an older number is shown, much later when the server doesn't offer the report.
    private func isWithinRetryInterval(_ refusedAt: Date, isUnavailable: Bool, now: Date) -> Bool {
        Self.isWithin(isUnavailable ? Self.unavailableRetryInterval : freshnessWindow, of: refusedAt, now: now)
    }

    /// `false` for a date in the future, after a clock change.
    static func isWithin(_ interval: TimeInterval, of date: Date?, now: Date) -> Bool {
        date.map { (0 ..< interval).contains(now.timeIntervalSince($0)) } ?? false
    }
}

/// The token can't see the site, or the server refused to say. `cause`: what it answered, if anything.
private struct UnconfirmedAccess: Error {
    let cause: Error?
}

/// The token works, but it can't see a site that nobody chose: another one can take its place.
private struct MissingSite: Error {
    /// Those it can see.
    let listed: [MatomoSite]
}

/// The server was edited or deleted while it was asked.
private struct ServerChanged: Error {}

/// Widgets that reload at the same moment and are all refused ask for the site list together, not one by one.
private actor SiteListRequests {
    private struct Key: Hashable {
        let profile: ServerProfile
        let token: String
    }

    private var running: [Key: Task<[MatomoSite], Error>] = [:]

    /// - Parameter ask: remembers a refusal before it returns, so that the next one sees it.
    func list(
        profile: ServerProfile, token: String, ask: @escaping @Sendable () async throws -> [MatomoSite]
    ) async throws -> [MatomoSite] {
        let key = Key(profile: profile, token: token)
        if let request = running[key] {
            return try await request.value
        }
        let request = Task { try await ask() }
        running[key] = request
        defer { running[key] = nil }
        return try await request.value
    }
}

// MARK: - Siri and Shortcuts (M5.3)

extension WidgetDataLoader {
    /// Visits of one site for a widget period, for the "Get Site Visits" action. Serves a fresh cached
    /// overview without a request, otherwise fetches it (and caches it for the app and widgets); on failure
    /// it answers from any cache as stale. Demo profiles never touch the network.
    public func siteVisits(
        profileID: UUID,
        siteID: Int,
        period: WidgetPeriod,
        knownName: String? = nil,
        now: Date = Date()
    ) async -> SiteVisitsAnswer {
        let overviewPeriod = period.overviewPeriod
        switch resolveTarget(pinnedProfileID: profileID, pinnedSiteID: siteID) {
        case .demo:
            let snapshot = DemoDataProvider.overviewSnapshot(period: overviewPeriod, now: now)
            return Self.answer(profileID: DemoDataProvider.demoProfileID, siteID: siteID, knownName: knownName, period: period, snapshot: snapshot, status: .demo)
        case let .live(profile, _):
            let cached = snapshotCache.loadOverview(profileID: profile.id, period: overviewPeriod)
            if let cached, isFresh(cached.fetchedAt, now: now) {
                return Self.answer(profileID: profile.id, siteID: siteID, knownName: knownName, period: period, snapshot: cached, status: .live)
            }
            func cachedAnswer(or reason: WidgetNoDataReason) -> SiteVisitsAnswer {
                if let cached {
                    return Self.answer(profileID: profile.id, siteID: siteID, knownName: knownName, period: period, snapshot: cached, status: .stale)
                }
                return Self.noAnswer(profileID: profile.id, siteID: siteID, knownName: knownName, period: period, status: .needsData(reason))
            }
            guard let token = storedToken(for: profile) else {
                return cachedAnswer(or: .missingToken)
            }
            guard await mayAsk(profile, siteID: nil, kind: "siri", policy: .cacheIfFresh, now: now) else {
                return cachedAnswer(or: .unreachable)
            }
            do {
                let sites = try await apiClient.topSitesOverview(
                    profile: profile, token: token, period: overviewPeriod, toDate: .exact, now: now, timeZones: siteTimeZones(profile)
                )
                let snapshot = OverviewSnapshot(profileID: profile.id, period: overviewPeriod, sites: sites, fetchedAt: now)
                if profileRegistry.isUnchanged(profile, token: token, in: tokenStore) {
                    snapshotCache.saveOverviewUnlessItLostAllSites(snapshot)
                    mergeSitesCache(from: sites, profileID: profile.id)
                }
                return Self.answer(profileID: profile.id, siteID: siteID, knownName: knownName, period: period, snapshot: snapshot, status: .live)
            } catch {
                await noteFailure(error, kind: "siri", profile: profile, token: token, siteID: nil, now: now)
                return cachedAnswer(or: .unreachable)
            }
        }
    }

    private static func answer(
        profileID: UUID,
        siteID: Int,
        knownName: String?,
        period: WidgetPeriod,
        snapshot: OverviewSnapshot,
        status: SiteVisitsAnswer.Status
    ) -> SiteVisitsAnswer {
        guard let item = snapshot.sites.first(where: { $0.id == siteID }) else {
            return noAnswer(profileID: profileID, siteID: siteID, knownName: knownName, period: period, status: .siteNotFound)
        }
        return SiteVisitsAnswer(
            profileID: profileID,
            siteID: siteID,
            siteName: item.label,
            period: period,
            visits: item.visits,
            delta: MetricFormatter.trend(current: item.visits, previous: item.comparableVisits),
            fetchedAt: snapshot.fetchedAt,
            status: status
        )
    }

    private static func noAnswer(
        profileID: UUID,
        siteID: Int,
        knownName: String?,
        period: WidgetPeriod,
        status: SiteVisitsAnswer.Status
    ) -> SiteVisitsAnswer {
        SiteVisitsAnswer(
            profileID: profileID,
            siteID: siteID,
            siteName: knownName ?? String(localized: "Site \(siteID)", bundle: .module),
            period: period,
            visits: 0,
            delta: MetricFormatter.trend(current: 0, previous: 0),
            fetchedAt: nil,
            status: status
        )
    }
}

// MARK: - More Siri and Shortcuts answers (P1.4)

extension WidgetDataLoader {
    /// How long the app's cached dashboard answers "Summarise a site" without a request.
    static let summaryCacheLifetime: TimeInterval = 60 * 60

    private enum InsightTarget {
        case demo(MatomoSite)
        case live(ServerProfile)
    }

    /// The server and site an action was set up for. Unlike a widget, an action never falls back to another
    /// server: `nil` when the server is gone, or Demo Mode has no such site.
    private func insightTarget(profileID: UUID, siteID: Int) -> InsightTarget? {
        if profileID == DemoDataProvider.demoProfileID {
            return DemoDataProvider.sites.first { $0.id == siteID }.map(InsightTarget.demo)
        }
        return profileRegistry.load().profiles.first { $0.id == profileID }.map(InsightTarget.live)
    }

    private func insightSiteName(profileID: UUID?, siteID: Int, knownName: String?) -> String {
        profileID.flatMap { id in snapshotCache.loadSites(for: id).first { $0.id == siteID }?.name }
            ?? knownName
            ?? String(localized: "Site \(siteID)", bundle: .module)
    }

    /// Why there is no answer: the site is gone when the server's own list didn't have it.
    private func insightProblem(
        _ reason: WidgetNoDataReason, profile: ServerProfile, siteID: Int
    ) -> SiteVisitsAnswer.Status {
        snapshotCache.loadSiteRefusal(for: profile.id, siteID: siteID) != nil ? .siteNotFound : .needsData(reason)
    }

    /// Visitors of the last 30 minutes for the "Get Live Visitors" action, with the live widget's request and its
    /// reasons. The server is always asked: a number from the cache, however fresh, is not given.
    public func liveVisitors(
        profileID: UUID, siteID: Int, knownName: String? = nil, now: Date = Date()
    ) async -> LiveVisitorsAnswer {
        switch insightTarget(profileID: profileID, siteID: siteID) {
        case nil:
            let name = insightSiteName(profileID: nil, siteID: siteID, knownName: knownName)
            return LiveVisitorsAnswer(siteID: siteID, siteName: name, visitors: nil, status: .siteNotFound)
        case let .demo(site):
            return LiveVisitorsAnswer(
                siteID: siteID, siteName: site.name, visitors: DemoDataProvider.liveVisitors(siteID: siteID), status: .demo
            )
        case let .live(profile):
            let entry = await loadLiveEntry(pinnedProfileID: profile.id, pinnedSiteID: siteID, policy: .forceNetwork, now: now)
            let name = insightSiteName(profileID: profile.id, siteID: siteID, knownName: knownName)
            let status: SiteVisitsAnswer.Status
            switch entry.status {
            case .live where entry.siteID == siteID && entry.fetchedAt == now:
                return LiveVisitorsAnswer(siteID: siteID, siteName: name, visitors: entry.visitors, status: .live)
            case let .needsData(reason):
                status = insightProblem(reason, profile: profile, siteID: siteID)
            case .live, .stale, .demo:
                // An older number is all there is: it is not spoken.
                status = insightProblem(hasToken(for: profile) ? .unreachable : .missingToken, profile: profile, siteID: siteID)
            }
            return LiveVisitorsAnswer(siteID: siteID, siteName: name, visitors: nil, status: status)
        }
    }

    /// The busiest pages of a period for the "Get Top Pages" action, asked for each time.
    public func topPages(
        profileID: UUID, siteID: Int, period: WidgetPeriod, knownName: String? = nil, now: Date = Date()
    ) async -> TopPagesAnswer {
        func answer(_ pages: [RankedRow] = [], name: String, _ status: SiteVisitsAnswer.Status) -> TopPagesAnswer {
            TopPagesAnswer(siteID: siteID, siteName: name, period: period, pages: pages, status: status)
        }
        switch insightTarget(profileID: profileID, siteID: siteID) {
        case nil:
            return answer(name: insightSiteName(profileID: nil, siteID: siteID, knownName: knownName), .siteNotFound)
        case let .demo(site):
            let preset: DatePreset = switch period {
            case .day: .today
            case .week, .last7: .last7
            case .month: .month
            case .last30: .last30
            }
            let pages = DemoDataProvider.dashboardSnapshot(siteID: siteID, preset: preset, now: now).topPages
            return answer(Array(pages.prefix(Self.topPagesLimit)), name: site.name, .demo)
        case let .live(profile):
            let name = insightSiteName(profileID: profile.id, siteID: siteID, knownName: knownName)
            guard let token = storedToken(for: profile) else {
                return answer(name: name, .needsData(.missingToken))
            }
            guard await mayAsk(profile, siteID: siteID, kind: "siri", policy: .cacheIfFresh, now: now) else {
                return answer(name: name, insightProblem(.unreachable, profile: profile, siteID: siteID))
            }
            do {
                let query = period.overviewPeriod.matomoQuery
                let pages = try await apiClient.topPages(
                    profile: profile, token: token, siteID: siteID, period: query.period, date: query.date,
                    limit: Self.topPagesLimit
                )
                guard profileRegistry.isUnchanged(profile, token: token, in: tokenStore) else { throw ServerChanged() }
                return answer(pages, name: name, .live)
            } catch {
                await noteFailure(error, kind: "siri", profile: profile, token: token, siteID: siteID, now: now)
                return answer(name: name, insightProblem(.unreachable, profile: profile, siteID: siteID))
            }
        }
    }

    /// The last 7 days of a site in up to three sentences for the "Get Site Summary" action: from the dashboard
    /// the app cached less than an hour ago on the same day, otherwise from the server. An older file is not read
    /// out. No model is
    /// involved, so it answers on every device.
    /// - Parameter locale: formats the numbers; the sentences are in the app's language.
    public func siteSummary(
        profileID: UUID, siteID: Int, knownName: String? = nil, locale: Locale = .autoupdatingCurrent, now: Date = Date()
    ) async -> SiteSummaryAnswer {
        func answer(
            _ snapshot: SiteDashboardSnapshot? = nil, name: String, _ status: SiteVisitsAnswer.Status
        ) -> SiteSummaryAnswer {
            let briefing = snapshot.map {
                SiteBriefing.make(
                    siteName: name, rangeTitle: DatePreset.last7.accessibilityTitle, segmentName: nil, snapshot: $0,
                    movers: nil, goals: nil, locale: locale
                )
            }
            return SiteSummaryAnswer(
                siteID: siteID, siteName: name, sentences: briefing?.headline.map(\.text) ?? [], status: status
            )
        }
        switch insightTarget(profileID: profileID, siteID: siteID) {
        case nil:
            return answer(name: insightSiteName(profileID: nil, siteID: siteID, knownName: knownName), .siteNotFound)
        case let .demo(site):
            return answer(DemoDataProvider.dashboardSnapshot(siteID: siteID, preset: .last7, now: now), name: site.name, .demo)
        case let .live(profile):
            let name = insightSiteName(profileID: profile.id, siteID: siteID, knownName: knownName)
            // An older file is not read out.
            let (snapshot, status) = await insightDashboard(profile: profile, siteID: siteID, preset: .last7, olderCopyLifetime: nil, now: now)
            return answer(snapshot, name: name, status)
        }
    }

    /// A site's dashboard for an action: the one the app cached less than an hour ago, otherwise the server's, which
    /// is not saved (the app's dashboard files are only read here). Nothing is sent without a token, or to a server
    /// that refused it or the site in the last hour.
    ///
    /// The app's copy answers, or stands in, only when it is of the same day as `now`: "This Month" of 23:30 is
    /// last month at five past midnight, and yesterday's "last 7 days" are other days. And it never does after the
    /// server refused the token: the figures of an account that was shut out are not handed out.
    /// - Parameter olderCopyLifetime: up to which age the app's copy stands in, as `.stale`, when the server can't
    ///   be reached; `nil` for never.
    private func insightDashboard(
        profile: ServerProfile, siteID: Int, preset: DatePreset, olderCopyLifetime: TimeInterval?, now: Date
    ) async -> (snapshot: SiteDashboardSnapshot?, status: SiteVisitsAnswer.Status) {
        let cached = snapshotCache.loadDashboard(profileID: profile.id, siteID: siteID, preset: preset)
            .flatMap { isSameDay($0.fetchedAt, now: now) ? $0 : nil }
        // A refusal on file is newer than any copy: whatever the server answers well takes it away.
        if let cached, snapshotCache.loadTokenRefusal(for: profile.id) == nil,
           Self.isWithin(Self.summaryCacheLifetime, of: cached.fetchedAt, now: now)
        {
            return (cached, .live)
        }
        func olderCopy(or reason: WidgetNoDataReason) -> (SiteDashboardSnapshot?, SiteVisitsAnswer.Status) {
            let problem = insightProblem(reason, profile: profile, siteID: siteID)
            // The copy of a site the token can't see any more is not handed out, nor any after a refused token.
            if let cached, let olderCopyLifetime, problem != .siteNotFound,
               snapshotCache.loadTokenRefusal(for: profile.id) == nil,
               Self.isWithin(olderCopyLifetime, of: cached.fetchedAt, now: now)
            {
                return (cached, .stale)
            }
            return (nil, problem)
        }
        guard let token = storedToken(for: profile) else {
            return (nil, .needsData(.missingToken))
        }
        guard await mayAsk(profile, siteID: siteID, kind: "siri", policy: .cacheIfFresh, now: now) else {
            // The server refused the token or the site, and is not asked: no copy stands in for it.
            return (nil, insightProblem(.unreachable, profile: profile, siteID: siteID))
        }
        do {
            let snapshot = try await apiClient.fetchSiteDashboard(
                profile: profile, token: token, siteID: siteID, range: .preset(preset), now: now,
                timeZone: siteTimeZones(profile)[siteID] ?? .current
            )
            guard profileRegistry.isUnchanged(profile, token: token, in: tokenStore) else { throw ServerChanged() }
            return (snapshot, .live)
        } catch {
            await noteFailure(error, kind: "siri", profile: profile, token: token, siteID: siteID, now: now)
            return olderCopy(or: .unreachable)
        }
    }
}

// MARK: - The report action (P3.2)

extension WidgetDataLoader {
    /// How old the app's copy of a dashboard may be to make a report when the server gives no answer. It must also
    /// be of the same day: Matomo's "last 30 days" of the day before are other days.
    static let reportCopyLifetime: TimeInterval = 24 * 60 * 60

    /// The figures for the "Make Report" action: the dashboard of one period without a segment, from the copy the
    /// app cached less than an hour ago on the same day, otherwise from the server. When the server can't be
    /// reached, the app's copy of the same day makes the report and the answer is `.stale`; the report dates its
    /// figures. After a refused token no copy makes a report.
    /// Demo Mode answers from `DemoDataProvider`. Like the other actions it never answers for another server or site.
    public func reportSnapshot(
        profileID: UUID, siteID: Int, preset: DatePreset, knownName: String? = nil, now: Date = Date()
    ) async -> SiteReportAnswer {
        switch insightTarget(profileID: profileID, siteID: siteID) {
        case nil:
            let name = insightSiteName(profileID: nil, siteID: siteID, knownName: knownName)
            return SiteReportAnswer(
                profileID: profileID, site: MatomoSite(id: siteID, name: name, mainURL: ""), snapshot: nil, status: .siteNotFound
            )
        case let .demo(site):
            return SiteReportAnswer(
                profileID: DemoDataProvider.demoProfileID, site: site,
                snapshot: DemoDataProvider.dashboardSnapshot(siteID: siteID, preset: preset, now: now), status: .demo
            )
        case let .live(profile):
            let site = snapshotCache.loadSites(for: profile.id).first { $0.id == siteID }
                ?? MatomoSite(id: siteID, name: insightSiteName(profileID: profile.id, siteID: siteID, knownName: knownName), mainURL: "")
            let (snapshot, status) = await insightDashboard(
                profile: profile, siteID: siteID, preset: preset, olderCopyLifetime: Self.reportCopyLifetime, now: now
            )
            return SiteReportAnswer(profileID: profile.id, site: site, snapshot: snapshot, status: status)
        }
    }
}
