import Foundation
import Observation
import UjelangCore
import WidgetKit

/// Application-wide state coordinator for profiles, Demo Mode, deep-link routing, and redacted diagnostics.
@MainActor
@Observable
final class AppState {
    var profiles: [ServerProfile] = []
    var activeProfileID: UUID?
    var isDemoMode: Bool = false
    var defaultWidgetPeriod: WidgetPeriod = .day
    /// Everything opened from the overview, for every layout: a site, then its reports.
    var navigationPath: [AppRoute] = []
    var lastRedactedDiagnostic: String?
    /// Bumped when the app comes back after `foregroundRefreshThreshold` or on another day, and when the day changes
    /// while it is in use; part of the load key of every screen with numbers, so those on screen reload.
    private(set) var foregroundRefreshNonce: UInt = 0

    /// Time in the background, or behind other apps, after which coming back reloads the visible screen.
    static let foregroundRefreshThreshold: TimeInterval = 5 * 60

    @ObservationIgnored
    private var isActive = false
    @ObservationIgnored
    private var leftAt: Date?
    /// When the app was last known to be in use; the numbers on screen are of that day.
    @ObservationIgnored
    private var usedAt: Date?

    /// The site list requests of this launch, one per server at most until it is edited, whether they succeeded or
    /// not.
    @ObservationIgnored
    private var siteListChecks: [UUID: Task<Void, Never>] = [:]

    /// The server-described reports, shared by the dashboard's cards.
    @ObservationIgnored
    private lazy var reportListLoader = ReportListLoader(snapshotCache: snapshotCache, apiClient: apiClient)

    /// Bumped when a server's address or token changes: report lists in memory from before are another server's.
    private(set) var reportListRevisions: [UUID: Int] = [:]

    let profileRegistry: ProfileRegistry
    let snapshotCache: SnapshotCache
    let tokenStore: any TokenStore
    let apiClient: MatomoAPIClient
    let widgetDiagnosticsLog: WidgetDiagnosticsLog
    /// Writes the Ask screen's summary and answers on this device.
    let assistant: any StatsAssistant
    /// The system's search, which lists the sites by name. Everything that uses it is in `SpotlightIndexer.swift`,
    /// and only that file changes the three properties below.
    let searchIndex: any SearchIndexing
    /// "Show sites in Spotlight", see `setSpotlight`. On until someone turns it off.
    var isSpotlightEnabled: Bool
    /// Where the switch and the list of what was indexed are kept; without it they hold until the app is closed.
    @ObservationIgnored
    let defaults: UserDefaults?
    @ObservationIgnored
    var spotlight = SpotlightState()
    /// Local traffic alerts (M5.4), stored in the App Group container.
    let alertStore: AlertStore
    /// Favourites, site groups and the overview's order per server, Demo Mode included; as in the files of
    /// `sitePreferencesStore`. Changed by `updateSitePreferences` only. A server whose file can't be read now has
    /// no entry.
    private var sitePreferences: [UUID: SitePreferences] = [:]
    private let sitePreferencesStore: SitePreferencesStore
    /// The tracking links last copied or shared. They belong to no server: deleting one leaves them, and they are
    /// not synced.
    let campaignLinkStore: CampaignLinkStore
    /// The monthly visits targets of each server's sites. They stay on this device and go with their server.
    let targetStore: TargetStore
    /// Which sites the wall display shows, per server. They stay on this device and go with their server.
    private let wallSettingsStore: WallSettingsStore
    /// Where the dashboard's "Year in Review" card was hidden. Stays on this device and goes with its server.
    let yearInReviewCardStore: YearInReviewCardStore
    private let pendingRouteStore: PendingRouteStore

    /// "Sync servers with iCloud", see `setCloudSync`.
    private(set) var isCloudSyncEnabled = false
    /// Whether "Remove from iCloud" has something to remove, as far as this device knows.
    private(set) var hasCloudCopy = false
    enum CloudNotice {
        /// Nothing moves until the system names the account again.
        case unknownAccount
        /// The system names one now, but named none when sync was turned on: it could be anybody's.
        case newAccount
        /// Sync was turned off for it.
        case otherAccount
        /// Sync was turned off because the account changed, and there is none now.
        case signedOut
        /// Sync is off, and the copy that this device made is in another account's iCloud.
        case copyElsewhere
    }
    /// Why sync doesn't work or was turned off, for Settings.
    private(set) var cloudNotice: CloudNotice?
    private let cloudStore: any CloudKeyValueStore
    private let cloudAccount: any CloudAccount
    private let cloudSync: ProfileSyncEngine

    /// When a link was last opened: it goes before a control tapped in the same moment.
    @ObservationIgnored
    private var deepLinkOpenedAt: Date?

    @ObservationIgnored
    private let reloadWidgets: @Sendable () -> Void

    @ObservationIgnored
    private var watchLink: PhoneWatchLink?

    /// Called when servers, tokens, favourites or Demo Mode changed: on the Mac, whether there are alerts to check may
    /// have changed with them.
    @ObservationIgnored
    var onChange: (() -> Void)?

    /// Counts the days on which a dashboard loaded. Set by the app itself; tests and previews have none.
    @ObservationIgnored
    var ratingPrompt: RatingPrompt?

    @ObservationIgnored
    private let appVersionProvider: @Sendable () -> String

    @ObservationIgnored
    private var lastDiagnosticHost: String?

    @ObservationIgnored
    private var lastDiagnosticAuthStyle: AuthStyle?

    /// The site on screen, also below one of its reports.
    var selectedDestination: SiteDestination? {
        navigationPath.selectedSiteIndex.map { navigationPath[$0].destination }
    }

    /// How often someone went back to an earlier screen. A saved server or a link shortens the path as well, but is no
    /// way back, see `RatingPromptModifier`.
    private(set) var waysBack: UInt = 0

    /// `navigationPath` for the screens themselves, where a shorter one means that someone went back.
    var shownPath: [AppRoute] {
        get { navigationPath }
        set {
            if RatingPrompt.isGoingBack(from: navigationPath, to: newValue) {
                waysBack &+= 1
            }
            navigationPath = newValue
        }
    }

    /// The path below the selected site, for a layout that shows the sites next to it. Changed by its screens only.
    var openReports: [AppRoute] {
        get { navigationPath.selectedSiteIndex.map { Array(navigationPath[($0 + 1)...]) } ?? [] }
        set {
            guard let index = navigationPath.selectedSiteIndex, newValue != openReports else {
                return
            }
            shownPath = Array(navigationPath[...index]) + newValue
        }
    }

    /// Opens a site from the sidebar. The one that is selected already goes back to its dashboard.
    func showSite(_ destination: SiteDestination) {
        if let selectedDestination, selectedDestination.profileID == destination.profileID,
           selectedDestination.site.id == destination.site.id
        {
            openReports = []
        } else {
            navigationPath = [.site(destination)]
        }
    }

    var shouldShowWelcome: Bool {
        profiles.isEmpty && !isDemoMode
    }

    var effectiveProfile: ServerProfile? {
        if isDemoMode {
            return DemoDataProvider.demoProfile
        }
        if let activeProfileID,
           let active = profiles.first(where: { $0.id == activeProfileID })
        {
            return active
        }
        return profiles.first
    }

    init(
        profileRegistry: ProfileRegistry? = nil,
        snapshotCache: SnapshotCache? = nil,
        tokenStore: (any TokenStore)? = nil,
        apiClient: MatomoAPIClient = MatomoAPIClient(),
        widgetDiagnosticsLog: WidgetDiagnosticsLog? = nil,
        alertStore: AlertStore? = nil,
        sitePreferencesStore: SitePreferencesStore? = nil,
        campaignLinkStore: CampaignLinkStore? = nil,
        targetStore: TargetStore? = nil,
        wallSettingsStore: WallSettingsStore? = nil,
        pendingRouteStore: PendingRouteStore? = nil,
        cloudStore: any CloudKeyValueStore = UbiquitousKeyValueStore(),
        cloudAccount: any CloudAccount = UbiquityAccount(),
        assistant: (any StatsAssistant)? = nil,
        searchIndex: (any SearchIndexing)? = nil,
        defaults: UserDefaults? = UserDefaults(suiteName: UjelangIdentifiers.appGroupID),
        reloadWidgets: @escaping @Sendable () -> Void = {
            WidgetCenter.shared.reloadAllTimelines()
        },
        appVersionProvider: @escaping @Sendable () -> String = {
            let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
            let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
            return "\(short) (\(build))"
        }
    ) {
        let containerURL = UjelangIdentifiers.sharedContainerURL()
        let profileRegistry = profileRegistry ?? ProfileRegistry(containerURL: containerURL)
        self.profileRegistry = profileRegistry
        self.snapshotCache = snapshotCache ?? SnapshotCache(containerURL: containerURL)
        self.tokenStore = tokenStore ?? KeychainTokenStore.shared(containerURL: containerURL)
        self.apiClient = apiClient
        self.widgetDiagnosticsLog = widgetDiagnosticsLog ?? WidgetDiagnosticsLog(containerURL: containerURL)
        self.alertStore = alertStore ?? AlertStore(containerURL: containerURL)
        let sitePreferencesStore = sitePreferencesStore ?? SitePreferencesStore(containerURL: containerURL)
        self.sitePreferencesStore = sitePreferencesStore
        // Next to the list of servers, so that a state on a folder of its own keeps its links there, too.
        self.campaignLinkStore = campaignLinkStore ?? CampaignLinkStore(containerURL: profileRegistry.containerURL)
        self.targetStore = targetStore ?? TargetStore(containerURL: profileRegistry.containerURL)
        self.wallSettingsStore = wallSettingsStore ?? WallSettingsStore(containerURL: profileRegistry.containerURL)
        yearInReviewCardStore = YearInReviewCardStore(containerURL: profileRegistry.containerURL)
        self.cloudStore = cloudStore
        self.cloudAccount = cloudAccount
        self.assistant = assistant ?? AssistantFactory.make()
        self.searchIndex = searchIndex ?? CoreSpotlightIndex()
        self.defaults = defaults
        isSpotlightEnabled = true
        cloudSync = ProfileSyncEngine(
            registry: profileRegistry, preferences: sitePreferencesStore, cloud: cloudStore,
            metaURL: profileRegistry.containerURL.appendingPathComponent("sync-meta.json"), account: cloudAccount
        )
        self.pendingRouteStore = pendingRouteStore ?? PendingRouteStore(containerURL: containerURL)
        self.reloadWidgets = reloadWidgets
        self.appVersionProvider = appVersionProvider

        // Old cache directories may hold hybrid dashboard files written by earlier widget builds.
        self.snapshotCache.purgeLegacyDirectories()
        applyRegistryState(self.profileRegistry.load())
        hasCloudCopy = cloudSync.hasCloudCopy
        if let registryError = self.profileRegistry.lastLoadError {
            recordDiagnostic(error: StorageIssue(errorDescription: registryError), host: nil, authStyle: nil)
        }
        updateCloudNotice()
        // The app was closed while a server was being removed. iCloud hasn't been asked yet.
        finishRemovals(isExchanged: false)
        readSpotlightSettings()
        syncSearchIndex()
    }

    func enterDemoMode() {
        applyDemoMode(true)
        navigationPath = []
        announceChange()
    }

    func exitDemoMode() {
        applyDemoMode(false)
        navigationPath = []
        announceChange()
    }

    /// Call whenever the app starts or stops being the one in use. On the Mac two sources say so, UIKit and AppKit, and
    /// not always both: the second notice of the same change does nothing. Returns `true` when this activation
    /// triggered a reload.
    @discardableResult
    func activityChanged(isActive: Bool, now: Date = Date()) -> Bool {
        self.isActive = isActive
        guard isActive else {
            leftAt = leftAt ?? now
            return false
        }
        readServersAgainIfMissing()
        // In case the last change didn't get through.
        watchLink?.send()
        // A widget or an alert check may have saved a site list since, and a change to the index may have failed.
        syncSearchIndex()
        defer {
            leftAt = nil
            usedAt = now
        }
        guard let leftAt, now.timeIntervalSince(leftAt) > Self.foregroundRefreshThreshold || !isSameDay(leftAt, now) else {
            return false
        }
        foregroundRefreshNonce &+= 1
        return true
    }

    /// Call at `NSCalendarDayChanged`: today's numbers on screen are yesterday's now. An app that isn't in use reloads
    /// when it is again.
    func dayChanged(now: Date = Date()) {
        guard isActive, let usedAt, !isSameDay(usedAt, now) else { return }
        self.usedAt = now
        foregroundRefreshNonce &+= 1
    }

    private func isSameDay(_ one: Date, _ other: Date) -> Bool {
        Calendar.current.isDate(one, inSameDayAs: other)
    }

    /// The app can be launched before the device was first unlocked, when its files can't be read.
    private func readServersAgainIfMissing() {
        guard profiles.isEmpty, let saved = profileRegistry.loadSaved(), !saved.profiles.isEmpty else { return }
        applyRegistryState(saved)
        hasCloudCopy = cloudSync.hasCloudCopy
        updateCloudNotice()
        finishRemovals(isExchanged: false)
        // The switch couldn't be read then, either.
        readSpotlightSettings()
        syncSearchIndex()
        announceChange()
    }

    /// From now on the Watch hears of every change to servers, tokens, favourites and Demo Mode.
    @discardableResult
    func connectWatch(_ session: any WatchSession) -> PhoneWatchLink {
        let link = PhoneWatchLink(
            session: session,
            payload: { [weak self, profileRegistry, tokenStore, sitePreferencesStore] date, last in
                self?.openAllSitePreferences()
                return try WatchSyncPayload(
                    registry: profileRegistry, tokenStore: tokenStore, preferences: sitePreferencesStore, last: last, sentAt: date
                )
            },
            onError: { [weak self] in self?.recordDiagnostic(error: $0, host: nil, authStyle: nil) }
        )
        watchLink = link
        return link
    }

    /// Servers, tokens, favourites or Demo Mode changed: for the widgets, the Watch and the Mac's alert checks.
    private func announceChange() {
        reloadWidgets()
        watchLink?.send()
        onChange?()
    }

    /// Asks for the site list when the cached one lacks a shop flag or is a week old, at most once per launch and
    /// server, and again after an edit. Call it only after the server has answered with this token. A failure is
    /// silent. Returns the request of this launch, running or done; `nil` when there was no need for one.
    @discardableResult
    func checkSiteList(of profileID: UUID, now: Date) -> Task<Void, Never>? {
        if let check = siteListChecks[profileID] {
            return check
        }
        let updater = SiteListUpdater(snapshotCache: snapshotCache, alertStore: alertStore)
        guard !isDemoMode,
              let profile = profiles.first(where: { $0.id == profileID }),
              let token = (try? tokenStore.loadToken(for: profile))?.trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty,
              updater.needsShopFlags(profileID: profileID, now: now)
        else {
            return nil
        }
        // A task of its own: the screen that asked may close before the answer.
        let check = Task {
            guard let listed = try? await ask(profile, token: token, ofAllSites: true, { try await $0.listSites(profile: profile, token: token) }) else {
                return
            }
            try? updater.save(listed, profileID: profileID, now: now)
            sitesSaved(for: profileID)
        }
        siteListChecks[profileID] = check
        return check
    }

    /// The reports the site's server describes, at most one request per site and day unless `forceRefresh`.
    func reportList(
        profile: ServerProfile, token: String, siteID: Int, forceRefresh: Bool, now: @escaping @Sendable () -> Date
    ) async -> ReportListLoader.Answer? {
        await reportListLoader.reports(
            profile: profile, token: token, siteID: siteID, forceRefresh: forceRefresh, now: now,
            isCurrent: { [weak self] in self?.isUnchanged(profile, token: token) == true }
        )
    }

    /// Every request of a screen goes through here. When the server was edited or deleted meanwhile, its answer and its
    /// failure are the old server's: it throws `CancellationError`, and nothing may be shown or saved. A refused token
    /// is remembered for the widgets, Siri and the background checks, until any answer shows that the token works again.
    /// The screens themselves always ask: someone opened them.
    /// - Parameter ofAllSites: the request isn't about one site. Its answer can be an empty list, which proves nothing:
    ///   saving the list decides, see `SnapshotCache`.
    func ask<Answer: Sendable>(
        _ profile: ServerProfile, token: String, ofAllSites: Bool = false, _ request: @Sendable (MatomoAPIClient) async throws -> Answer
    ) async throws -> Answer {
        let result: Result<Answer, any Error>
        do {
            result = .success(try await request(apiClient))
        } catch {
            result = .failure(error)
        }
        guard isUnchanged(profile, token: token) else { throw CancellationError() }
        switch result {
        case let .failure(error):
            snapshotCache.noteTokenRefusal(error, for: profile.id, ofAllSites: ofAllSites)
        case .success where !ofAllSites:
            snapshotCache.clearTokenRefusal(for: profile.id)
        case .success:
            break
        }
        return try result.get()
    }

    /// See `ProfileRegistry.isUnchanged`.
    func isUnchanged(_ profile: ServerProfile, token: String) -> Bool {
        profileRegistry.isUnchanged(profile, token: token, in: tokenStore)
    }

    /// - Parameter token: without spaces around it.
    private func isStoredToken(_ token: String, of profile: ServerProfile) -> Bool {
        (try? tokenStore.loadToken(for: profile))?.trimmingCharacters(in: .whitespacesAndNewlines) == token
    }

    func refreshWidgets() {
        reloadWidgets()
    }

    func setDefaultWidgetPeriod(_ period: WidgetPeriod) {
        if let state = try? profileRegistry.setDefaultWidgetPeriod(period) {
            applyRegistryState(state)
        } else {
            defaultWidgetPeriod = period
        }
        reloadWidgets()
    }

    func selectProfile(_ id: UUID) {
        guard profiles.contains(where: { $0.id == id }) else {
            return
        }
        applyActiveProfile(id)
        navigationPath = []
        announceChange()
    }

    func saveProfile(
        _ profile: ServerProfile,
        token: String,
        discoveredSites: [MatomoSite]
    ) throws {
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let previous = profiles.first { $0.id == profile.id }
        let previousToken = previous.flatMap { try? tokenStore.loadToken(for: $0) }
        let isOtherToken = !trimmedToken.isEmpty && !isStoredToken(trimmedToken, of: profile)
        // iCloud Keychain may be another account's by now.
        let isShared = canExchange()
        func save(_ token: String, for profile: ServerProfile) throws {
            if isShared {
                try tokenStore.save(token: token, for: profile)
            } else {
                try tokenStore.saveHere(token: token, for: profile)
            }
        }
        if !trimmedToken.isEmpty {
            try save(trimmedToken, for: profile)
        } else if try tokenStore.loadToken(for: profile) == nil {
            throw MatomoError.missingCredentials
        }

        let state: ProfileRegistryState
        do {
            state = try profileRegistry.upsert(profile, activate: true)
        } catch {
            // The server stays as it was, with the token it had.
            if !trimmedToken.isEmpty {
                report {
                    if let previous, let previousToken {
                        try save(previousToken, for: previous)
                    } else {
                        if previous == nil { try tokenStore.removeSyncedToken(for: profile.id) }
                        try tokenStore.deleteToken(for: profile.id)
                    }
                }
            }
            throw error
        }
        // The server is saved; caches that can't be written don't change that.
        if previous?.baseURL != profile.baseURL {
            forgetAddress(of: profile.id)
        } else if isOtherToken {
            forgetReports(of: profile.id)
        }
        siteListChecks[profile.id] = nil
        report { try snapshotCache.saveSites(discoveredSites, for: profile.id) }
        applyRegistryState(state)
        // Also for a new name, or an address whose sites are other ones.
        sitesSaved(for: profile.id)
        navigationPath = []
        noteTokenDates(of: [profile])
        pushToCloud()
        announceChange()
    }

    /// What the server said about its reports, for a server whose address or token changed.
    private func forgetReports(of profileID: UUID) {
        snapshotCache.deleteReportMetadata(for: profileID)
        reportListRevisions[profileID, default: 0] += 1
        siteListChecks[profileID] = nil
    }

    /// For a server whose address changed, here or on another device: sites, numbers and what the alerts counted at the
    /// old one mean nothing at the new one. Favourites, groups and the alerts themselves stay.
    private func forgetAddress(of profileID: UUID) {
        snapshotCache.deleteAll(for: profileID)
        alertStore.removeHistory(for: profileID)
        forgetReports(of: profileID)
        navigationPath.removeAll { $0.destination.profileID == profileID }
    }

    func deleteProfile(_ id: UUID) throws {
        // Whether it is deleted on every device depends on it.
        _ = canExchange()
        try removeProfile(id)
        report { try cloudSync.recordDeletion(of: id, now: Date()) }
        pushToCloud()
        finishRemovals()
        announceChange()
    }

    /// Also for a server deleted on another device.
    private func removeProfile(_ id: UUID) throws {
        let host = profiles.first { $0.id == id }?.baseURL.host(percentEncoded: false)
        let state = try profileRegistry.deleteProfile(
            id: id,
            tokenStore: tokenStore,
            snapshotCache: snapshotCache
        )
        applyRegistryState(state)
        navigationPath.removeAll { $0.destination.profileID == id }
        sitePreferences[id] = nil
        siteListChecks[id] = nil
        removeFromSearchIndex(id)
        // The log knows servers by their host only, which another one may share.
        if let host, !state.profiles.contains(where: { $0.baseURL.host(percentEncoded: false) == host }) {
            widgetDiagnosticsLog.removeEntries(host: host)
        }
    }

    /// Removes what is left of servers that are no longer in the list: token, caches, alert rules, preferences, targets,
    /// the wall display's sites, hidden cards. What fails is tried again at the next launch or sync. The token in iCloud Keychain
    /// goes only with a server that is certainly deleted on every device.
    /// - Parameter isExchanged: `false` leaves everything that depends on iCloud for later.
    private func finishRemovals(now: Date = Date(), isExchanged: Bool = true) {
        let state = profileRegistry.load()
        for id in state.removedProfileIDs {
            snapshotCache.deleteAll(for: id)
            let failures = [
                Result { try tokenStore.deleteToken(for: id) },
                Result { try alertStore.removeAll(for: id) },
                Result { try sitePreferencesStore.removeAll(for: id) },
                Result { try targetStore.removeAll(for: id) },
                Result { try wallSettingsStore.removeAll(for: id) },
                Result { try yearInReviewCardStore.removeAll(for: id) },
            ]
            report {
                for failure in failures { try failure.get() }
                if state.removedWhileSyncing[id] != nil {
                    guard isExchanged else { return }
                    switch try cloudSync.deletionState(of: id, now: now) {
                    case .settled: try tokenStore.removeSyncedToken(for: id)
                    case .local: break
                    case .open: return
                    }
                }
                try profileRegistry.finishRemoval(of: id)
            }
        }
    }

    func sitePreferences(of profileID: UUID) -> SitePreferences {
        sitePreferences[profileID] ?? sitePreferencesStore.load(profileID: profileID)
    }

    /// Before anything else reads the files: whoever opens a damaged one first repairs it, and only this says so.
    private func openAllSitePreferences() {
        for id in profiles.map(\.id) + [DemoDataProvider.demoProfileID] {
            openSitePreferences(of: id)
        }
    }

    /// Reads the server's file unless that was done. `false`: it can't be read now, so nothing may be saved over it.
    @discardableResult
    private func openSitePreferences(of profileID: UUID) -> Bool {
        guard sitePreferences[profileID] == nil else { return true }
        switch sitePreferencesStore.open(profileID: profileID) {
        case let .loaded(preferences):
            sitePreferences[profileID] = preferences
        case let .repaired(preferences):
            sitePreferences[profileID] = preferences
            let text = String(localized: "Some saved groups could not be read and were removed. A copy was kept.")
            recordDiagnostic(error: StorageIssue(errorDescription: text), host: nil, authStyle: nil)
        case .missing:
            sitePreferences[profileID] = SitePreferences()
        case .damaged:
            sitePreferences[profileID] = SitePreferences()
            let text = String(localized: "The saved favourites and groups could not be read and were reset. A copy was kept.")
            recordDiagnostic(error: StorageIssue(errorDescription: text), host: nil, authStyle: nil)
        case .unreadable:
            return false
        }
        return true
    }

    /// The one way favourites, groups and the order change. Widgets reload when the favourites did. A change
    /// that can't be stored still holds until the app is closed; while the stored ones can't be read, nothing
    /// changes.
    func updateSitePreferences<Result>(
        of profileID: UUID, _ change: (inout SitePreferences) throws -> Result
    ) rethrows -> Result {
        // A server deleted in the meantime took its file with it.
        let isKnown = profileID == DemoDataProvider.demoProfileID || profiles.contains { $0.id == profileID }
        let isOpen = isKnown && openSitePreferences(of: profileID)
        let before = sitePreferences(of: profileID)
        var preferences = before
        let result = try change(&preferences)
        guard preferences != before, isKnown else {
            return result
        }
        guard isOpen else {
            let text = String(localized: "The saved favourites and groups can't be read right now.")
            recordDiagnostic(error: StorageIssue(errorDescription: text), host: nil, authStyle: nil)
            return result
        }
        sitePreferences[profileID] = preferences
        do {
            try sitePreferencesStore.save(preferences, profileID: profileID)
        } catch {
            recordDiagnostic(error: error, host: nil, authStyle: nil)
        }
        pushToCloud()
        if preferences.favourites != before.favourites {
            announceChange()
        }
        return result
    }

    /// The sites the wall display shows for a server; the default until some are chosen.
    func wallSettings(of profileID: UUID) -> WallSettings {
        wallSettingsStore.load(profileID: profileID)
    }

    /// A choice that can't be stored still starts the wall with it.
    func setWallSettings(_ settings: WallSettings, of profileID: UUID) {
        guard settings != wallSettings(of: profileID) else { return }
        report { try wallSettingsStore.save(settings, profileID: profileID) }
    }

    /// Puts another site in the place of the one on screen. Reports of the old one close.
    func switchSelectedSite(to destination: SiteDestination) {
        guard let index = navigationPath.selectedSiteIndex else {
            return
        }
        navigationPath.replaceSubrange(index..., with: [.site(destination)])
    }

    /// Returns whether something was opened, see `open`.
    @discardableResult
    func handleDeepLink(_ url: URL, now: Date = Date()) -> Bool {
        readServersAgainIfMissing()
        guard let route = DeepLinkRoute(url: url), open(route) else {
            return false
        }
        pendingRouteStore.discard()
        deepLinkOpenedAt = now
        return true
    }

    /// Opens the link a control left for the app, once. Returns whether something was opened, see `open`.
    @discardableResult
    func openPendingRoute(now: Date = Date()) -> Bool {
        readServersAgainIfMissing()
        guard let pending = pendingRouteStore.take(now: now) else {
            return false
        }
        if let deepLinkOpenedAt, abs(pending.savedAt.timeIntervalSince(deepLinkOpenedAt)) < 2 {
            return false
        }
        return open(pending.route)
    }

    /// Every kind of link ends here. A site that isn't listed any more opens its server's overview; a deleted server
    /// leaves the app as it is, and `false` says so.
    private func open(_ route: DeepLinkRoute) -> Bool {
        switch route {
        case let .overview(profileID): routeTo(profileID: profileID, siteID: nil)
        case let .site(profileID, siteID): routeTo(profileID: profileID, siteID: siteID)
        }
    }

    func recordDiagnostic(error: Error, host: String?, authStyle: AuthStyle?) {
        let knownTokens = collectKnownTokens()
        let rawError = (error as? MatomoError)?.diagnosticDescription
            ?? (error as? LocalizedError)?.errorDescription
            ?? error.localizedDescription
        lastRedactedDiagnostic = TokenRedactor.redact(rawError, knownTokens: knownTokens)
        lastDiagnosticHost = host.map { TokenRedactor.redact($0, knownTokens: knownTokens) }
        lastDiagnosticAuthStyle = authStyle
    }

    func formattedDiagnostics() -> String {
        let knownTokens = collectKnownTokens()
        let resolvedHost = lastDiagnosticHost ?? effectiveProfile?.baseURL.host ?? "none"
        let resolvedAuth = (lastDiagnosticAuthStyle ?? effectiveProfile?.authStyle)?.rawValue ?? "none"
        let mode = isDemoMode ? "Demo Mode" : "Live"
        let errorText = lastRedactedDiagnostic ?? "None"

        let report = [
            "App: Qumara \(appVersionProvider())",
            "Mode: \(mode)",
            "Host: \(resolvedHost)",
            "Auth Style: \(resolvedAuth)",
            "Last Error: \(errorText)",
            "Widget: \(widgetDiagnosticLine())",
        ].joined(separator: "\n")

        return TokenRedactor.redact(report, knownTokens: knownTokens)
    }

    // MARK: - iCloud

    /// On: the servers here and in iCloud become one list, and the tokens move to iCloud Keychain. Off: everything
    /// stays here, and the copy in iCloud stays as it is.
    func setCloudSync(_ enabled: Bool, now: Date = Date()) {
        guard enabled != isCloudSyncEnabled else { return }
        do {
            applyRegistryState(try profileRegistry.setCloudSync(enabled, account: cloudAccount.identity, now: now))
        } catch {
            recordDiagnostic(error: error, host: nil, authStyle: nil)
            return
        }
        updateCloudNotice()
        guard enabled else { return moveTokens() }
        noteTokenDates(of: profiles)
        syncWithCloud(now: now)
    }

    /// Takes over what other devices changed, then sends what changed here. Call when the app becomes active and when
    /// iCloud announces something; `isAnnounced` only for a change that it has delivered.
    func syncWithCloud(now: Date = Date(), isAnnounced: Bool = false) {
        guard canExchange() else { return }
        (cloudStore as? UbiquitousKeyValueStore)?.start()
        let before = profiles
        // A token of 1.1 that can't get its address now would be sent to a new one.
        var withLooseToken: Set<UUID> = []
        for profile in before {
            do {
                try tokenStore.bindToken(to: profile)
            } catch {
                recordDiagnostic(error: error, host: nil, authStyle: nil)
                withLooseToken.insert(profile.id)
            }
        }
        openAllSitePreferences()
        let preferencesBefore = before.map { sitePreferencesStore.load(profileID: $0.id) }
        // Whatever fails: what was taken over until then counts.
        var isPulled = false
        report {
            try cloudSync.pull(now: now, keepingAddressOf: withLooseToken, isAnnounced: isAnnounced)
            isPulled = true
        }

        let state = profileRegistry.load()
        // A list that can't be read is empty, and sync is off in it: nobody deleted these servers.
        guard state.isCloudSyncEnabled else { return }
        for profile in before {
            guard let current = state.profiles.first(where: { $0.id == profile.id }) else {
                report { try removeProfile(profile.id) }
                continue
            }
            if current.baseURL != profile.baseURL {
                forgetAddress(of: profile.id)
            }
        }
        let withOtherPreferences = zip(before, preferencesBefore)
            .filter { sitePreferencesStore.load(profileID: $0.id) != $1 }
            .map(\.0.id)
        for id in withOtherPreferences {
            sitePreferences[id] = nil
        }
        applyRegistryState(state)
        // A server that is new here, or that another device renamed or moved: the sites of an old address are gone.
        for profile in state.profiles where !before.contains(profile) {
            sitesSaved(for: profile.id)
        }
        // Only now is it known which address each token has to fit.
        if isPulled { moveTokens() }
        let withOtherToken = noteTokenDates(of: profiles)
        for id in withOtherToken {
            forgetReports(of: id)
        }
        if !withOtherToken.isEmpty {
            // The screens that waited for the token, or were refused with the old one.
            foregroundRefreshNonce &+= 1
        }
        pushToCloud(now: now)
        // Only what iCloud has taken is certain. Also one that failed the last time.
        finishRemovals(now: now, isExchanged: isPulled)
        if state.profiles != before || !withOtherToken.isEmpty || !withOtherPreferences.isEmpty {
            announceChange()
        }
    }

    func cloudChanged(_ change: UbiquitousKeyValueStore.Change) {
        guard isCloudSyncEnabled else { return }
        switch change {
        case .content:
            syncWithCloud(isAnnounced: true)
        case .initial:
            syncWithCloud()
        case .tooLarge:
            recordDiagnostic(error: ProfileSyncError.tooLarge, host: nil, authStyle: nil)
        case .account:
            stopForOtherAccount()
        }
    }

    /// Whether sync is on, with the account it was turned on with. That can change while the app is closed: ask before
    /// every exchange. Another account turns sync off; an unknown one only pauses it.
    private func canExchange() -> Bool {
        guard isCloudSyncEnabled else {
            updateCloudNotice()
            return false
        }
        let account = cloudSync.accountState
        if account == .other { stopForOtherAccount() }
        updateCloudNotice()
        return account == .same
    }

    private func updateCloudNotice() {
        let notice: CloudNotice? = if isCloudSyncEnabled || hasCloudCopy, cloudSync.accountState == .unknown {
            cloudAccount.identity == nil ? .unknownAccount : .newAccount
        } else if !isCloudSyncEnabled, hasCloudCopy, cloudSync.accountState == .other {
            .copyElsewhere
        } else if !isCloudSyncEnabled, cloudSync.wasStoppedByAccount {
            cloudAccount.identity == nil ? .signedOut : .otherAccount
        } else {
            nil
        }
        if cloudNotice != notice { cloudNotice = notice }
    }

    /// The servers were meant for the iCloud of the account before. The copy there is out of reach.
    private func stopForOtherAccount() {
        setCloudSync(false)
        report { try cloudSync.noteOtherAccount() }
        hasCloudCopy = cloudSync.hasCloudCopy
        updateCloudNotice()
        recordDiagnostic(error: ProfileSyncError.accountChanged, host: nil, authStyle: nil)
    }

    /// Turns sync off, too: it would bring the copy back.
    /// - Parameter deletingTokens: also those in iCloud Keychain. This device keeps its own.
    func removeFromCloud(deletingTokens: Bool = false) {
        updateCloudNotice()
        guard canRemoveCloudCopy else { return }
        setCloudSync(false)
        guard !isCloudSyncEnabled else { return }
        do {
            let servers = try cloudSync.removeCloudCopy()
            for id in servers where deletingTokens {
                report { try tokenStore.removeSyncedToken(for: id) }
            }
        } catch ProfileSyncError.accountChanged {
            stopForOtherAccount()
        } catch {
            recordDiagnostic(error: error, host: nil, authStyle: nil)
        }
        hasCloudCopy = cloudSync.hasCloudCopy
    }

    /// Not while it could be anybody's, or is another account's.
    var canRemoveCloudCopy: Bool { cloudNotice == nil }

    enum DeletionReach {
        case everywhere
        case thisDevice
        /// Sync is on, but can't tell the others now.
        case paused
        /// Sync is off, and the server was in iCloud: others may still have it.
        case syncIsOff
        /// Only its token is in iCloud.
        case tokenStays
    }

    /// What deleting the server would do, as far as this device knows.
    func deletionReach(of profile: ServerProfile) -> DeletionReach {
        let place = cloudSync.cloudPlace(of: profile.id)
        if isCloudSyncEnabled {
            guard place == .known else { return .thisDevice }
            switch cloudSync.accountState {
            case .same: return .everywhere
            case .unknown: return .paused
            // Deleting turns sync off first.
            case .other: return .syncIsOff
            }
        }
        if place != .none { return .syncIsOff }
        return tokenStore.hasSyncedToken(for: profile.id) ? .tokenStays : .thisDevice
    }

    /// The text for a server without a token.
    func missingTokenMessage(for profile: ServerProfile) -> String {
        let text = recordRedactedFailure(MatomoError.missingCredentials, profile: profile, token: nil)
        return isCloudSyncEnabled
            ? String(localized: "Waiting for iCloud Keychain. You can also enter the token here.")
            : text
    }

    private func pushToCloud(now: Date = Date()) {
        openAllSitePreferences()
        // Also when nothing may go out: the time of the change is noted.
        _ = canExchange()
        report {
            do { try cloudSync.push(now: now) } catch ProfileSyncError.accountUnknown {}
        }
        hasCloudCopy = cloudSync.hasCloudCopy
    }

    private func moveTokens() {
        for profile in profiles {
            report { try tokenStore.moveToken(for: profile, addressDate: cloudSync.changeDate(of: profile.id)) }
        }
    }

    /// Returns the servers whose token was saved since the last time, or arrived from another device.
    @discardableResult
    private func noteTokenDates(of servers: [ServerProfile]) -> [UUID] {
        guard isCloudSyncEnabled else { return [] }
        return servers.map(\.id).filter { id in
            (try? cloudSync.noteTokenDate(tokenStore.tokenDate(for: id), for: id)) ?? false
        }
    }

    private func report(_ work: () throws -> Void) {
        do {
            try work()
        } catch {
            recordDiagnostic(error: error, host: nil, authStyle: nil)
        }
    }

    // MARK: - Private Helpers

    /// Newest widget failure from `widget-diagnostics.json`, e.g.
    /// `2026-12-21T09:14:00Z topSites matomo.example.com: Network error: …`.
    private func widgetDiagnosticLine() -> String {
        guard let latest = widgetDiagnosticsLog.load().first else {
            return "None"
        }
        let time = latest.at.formatted(.iso8601)
        return "\(time) \(latest.kind) \(latest.profileHost): \(latest.redactedError)"
    }

    private func routeTo(profileID: UUID, siteID: Int?) -> Bool {
        let wasDemoMode = isDemoMode
        let previousActiveProfileID = activeProfileID
        let candidateSites: [MatomoSite]
        if profileID == DemoDataProvider.demoProfileID {
            applyDemoMode(true)
            candidateSites = DemoDataProvider.sites
        } else {
            guard profiles.contains(where: { $0.id == profileID }) else {
                return false
            }
            applyActiveProfile(profileID)
            candidateSites = snapshotCache.loadSites(for: profileID)
        }

        // An empty list says nothing: the cache may have been cleared.
        if let siteID, candidateSites.isEmpty || candidateSites.contains(where: { $0.id == siteID }) {
            let site = candidateSites.first(where: { $0.id == siteID })
                ?? MatomoSite(id: siteID, name: String(localized: "Site \(siteID)"), mainURL: "")
            navigationPath = [.site(SiteDestination(profileID: profileID, site: site))]
        } else {
            navigationPath = []
        }
        // Unconfigured widgets follow Demo Mode and the active profile; only a change to those needs a reload.
        if isDemoMode != wasDemoMode || activeProfileID != previousActiveProfileID {
            announceChange()
        }
        return true
    }

    private func applyDemoMode(_ enabled: Bool) {
        if let state = try? profileRegistry.setDemoMode(enabled) {
            applyRegistryState(state)
        } else {
            isDemoMode = enabled
        }
    }

    private func applyActiveProfile(_ profileID: UUID) {
        if let state = try? profileRegistry.setActiveProfile(id: profileID) {
            applyRegistryState(state)
        } else {
            activeProfileID = profileID
            isDemoMode = false
        }
    }

    private func applyRegistryState(_ state: ProfileRegistryState) {
        profiles = state.profiles
        isDemoMode = state.isDemoMode
        defaultWidgetPeriod = state.defaultWidgetPeriod
        isCloudSyncEnabled = state.isCloudSyncEnabled
        openAllSitePreferences()
        if let activeID = state.activeProfileID,
           state.profiles.contains(where: { $0.id == activeID })
        {
            activeProfileID = activeID
        } else {
            activeProfileID = state.profiles.first?.id
        }
    }

    private func collectKnownTokens() -> [String] {
        profiles.compactMap { profile in
            try? tokenStore.loadToken(for: profile)
        }
    }
}

/// Diagnostic for a file of the app that could not be read, such as a `profiles.json` quarantined at launch.
private struct StorageIssue: LocalizedError {
    let errorDescription: String?
}
