import Foundation
import Observation
import UjelangCore

/// The kinds the "New Alert" form offers.
enum AlertKindOption: CaseIterable, Hashable {
    case spike, drop, noTraffic, record, goalConversions, newReferrer, notFound, slowPages

    var title: String {
        switch self {
        case .spike: String(localized: "Spike")
        case .drop: String(localized: "Drop")
        case .noTraffic: String(localized: "No traffic")
        case .record: String(localized: "Record day")
        case .goalConversions: String(localized: "Goal conversions")
        case .newReferrer: String(localized: "New referrer")
        case .notFound: String(localized: "Pages not found (404)")
        case .slowPages: String(localized: "Slow pages")
        }
    }

    /// These are about one site: "All sites" is not offered.
    var needsSite: Bool {
        switch self {
        case .goalConversions, .newReferrer, .notFound, .slowPages: true
        case .spike, .drop, .noTraffic, .record: false
        }
    }

    /// What the alert watches and what the site needs for it, shown under the form. The numbers are
    /// `AlertEvaluator`'s.
    var hint: String? {
        switch self {
        case .newReferrer:
            String(localized: "Notifies you once about each website that hasn't sent visits before and sends at least 5 on one day. The first check only learns the websites of the last 30 days.")
        case .notFound:
            String(localized: "Notifies you when at least 10 pages were not found today, and at least 3 times as many as usual. Needs 404 tracking as in Matomo's guide.")
        case .slowPages:
            String(localized: "Notifies you when pages took at least 1 second to load on average yesterday, and at least 1.5 times as long as usual. Needs page speed data for 7 of the 14 days before.")
        case .spike, .drop, .noTraffic, .record, .goalConversions:
            nil
        }
    }
}

/// State behind the Alerts settings screen (M5.4). Rules belong to the active live server; Demo Mode has
/// none. Notification permission is requested when the first rule is created, never earlier.
@MainActor
@Observable
final class AlertsSettingsViewModel {
    let profile: ServerProfile?
    private(set) var rules: [AlertRule] = []
    private(set) var sites: [MatomoSite] = []
    private(set) var notificationsDenied = false
    /// The weekly summary, for all servers.
    private(set) var digest = DigestSettings()
    private(set) var digestSaveFailed = false
    var lastError: String?

    /// The goals of the site chosen for a new goal alert.
    enum GoalsState: Equatable {
        case loading
        case loaded([MatomoGoal])
        /// The server answered, but has no goals to offer (plugin off, no permission).
        case unavailable
        case failed
    }

    // The "New Alert" form.
    var newKind: AlertKindOption = .spike
    var newSiteID: Int? {
        didSet {
            guard newSiteID != oldValue else { return }
            newGoalID = nil
            goalsState = .loading
        }
    }
    /// What a new spike or drop alert measures.
    var newMetric: SiteMetric = .visits
    /// nil: any goal.
    var newGoalID: Int?
    var goalsState: GoalsState = .loading

    @ObservationIgnored private let appState: AppState
    @ObservationIgnored private let store: AlertStore
    @ObservationIgnored private let authorizer: any NotificationAuthorizing
    @ObservationIgnored private let onRulesChanged: () -> Void
    @ObservationIgnored private let onTurnedOn: () -> Void
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private let now: () -> Date

    init(
        appState: AppState,
        authorizer: any NotificationAuthorizing = SystemNotificationAuthorizer(),
        onRulesChanged: @escaping () -> Void = { BackgroundAlerts.scheduleIfNeeded() },
        onTurnedOn: @escaping () -> Void = { BackgroundAlerts.turnedOn() },
        calendar: Calendar = .current,
        now: @escaping () -> Date = { Date() }
    ) {
        self.appState = appState
        profile = appState.isDemoMode ? nil : appState.effectiveProfile
        store = appState.alertStore
        self.authorizer = authorizer
        self.onRulesChanged = onRulesChanged
        self.onTurnedOn = onTurnedOn
        self.calendar = calendar
        self.now = now
        if let profile {
            sites = appState.snapshotCache.loadSites(for: profile.id).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        reload()
    }

    var isAvailable: Bool { profile != nil }

    /// Demo Mode is on and there is something it keeps from running: alerts of a saved server, or the weekly summary.
    var isPausedByDemoMode: Bool {
        appState.isDemoMode && !appState.profiles.isEmpty && (!store.loadRules().isEmpty || store.loadDigest().isEnabled)
    }

    func reload() {
        digest = isAvailable ? store.loadDigest() : DigestSettings()
        guard let profile else {
            rules = []
            return
        }
        rules = store.loadRules().filter { $0.profileID == profile.id }
    }

    func siteName(for rule: AlertRule) -> String {
        guard let siteID = rule.siteID else { return String(localized: "All sites") }
        return sites.first(where: { $0.id == siteID })?.name ?? String(localized: "Site \(siteID)")
    }

    func refreshPermissionState() async {
        notificationsDenied = await authorizer.isDenied()
    }

    /// Only a spike or drop can be about revenue.
    var offersMetric: Bool { newKind == .spike || newKind == .drop }

    /// Whether the form describes a complete alert. Some kinds need a site, a goal alert one that has goals.
    var canAdd: Bool {
        guard newKind.needsSite else { return true }
        guard newSiteID != nil else { return false }
        guard newKind == .goalConversions else { return true }
        guard case let .loaded(goals) = goalsState else { return false }
        return !goals.isEmpty
    }

    /// Loads the goals of the chosen site for a goal alert, once per site.
    func loadGoals() async {
        guard newKind == .goalConversions, goalsState == .loading, let siteID = newSiteID, let profile else { return }
        guard let token = (try? appState.tokenStore.loadToken(for: profile))?
            .trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty
        else {
            goalsState = .failed
            return
        }
        let state: GoalsState
        do {
            state = .loaded(try await appState.ask(profile, token: token) {
                try await $0.goals(profile: profile, token: token, siteID: siteID)
            })
        } catch {
            state = BreakdownCatalog.isUnavailable(error) ? .unavailable : .failed
        }
        // Another site or kind was chosen meanwhile.
        guard !Task.isCancelled, newSiteID == siteID else { return }
        goalsState = state
    }

    func retryGoals() async {
        goalsState = .loading
        await loadGoals()
    }

    static func goalTitle(id: Int, name: String?) -> String {
        if let name, !name.isEmpty { return name }
        return String(localized: "Goal \(id)")
    }

    /// Adds the alert described by the form.
    func addNewRule() async {
        guard canAdd else { return }
        let percent = AlertRule.defaultPercent
        switch newKind {
        case .spike: await addRule(siteID: newSiteID, kind: .spike(percent: percent), metric: newMetric)
        case .drop: await addRule(siteID: newSiteID, kind: .drop(percent: percent), metric: newMetric)
        case .noTraffic: await addRule(siteID: newSiteID, kind: .noTraffic)
        case .record: await addRule(siteID: newSiteID, kind: .record)
        case .goalConversions:
            var name: String?
            if let newGoalID, case let .loaded(goals) = goalsState {
                name = goals.first(where: { $0.id == newGoalID }).map { Self.goalTitle(id: $0.id, name: $0.name) }
            }
            await addRule(siteID: newSiteID, kind: .goalConversions(goalID: newGoalID), goalName: name)
        case .newReferrer: await addRule(siteID: newSiteID, kind: .newReferrer)
        case .notFound: await addRule(siteID: newSiteID, kind: .notFound)
        case .slowPages: await addRule(siteID: newSiteID, kind: .slowPages)
        }
    }

    /// Adds a rule; the first rule asks for notification permission.
    func addRule(siteID: Int?, kind: AlertRule.Kind, goalName: String? = nil, metric: SiteMetric = .visits) async {
        guard let profile else { return }
        var isFirst = false
        let isFirstOfServer = rules.isEmpty
        // Visits stay unnamed, as 1.0 and 1.1 wrote them.
        let rule = AlertRule(
            profileID: profile.id, siteID: siteID, kind: kind, goalName: goalName, metric: metric == .visits ? nil : metric
        )
        do {
            try store.updateRules { rules in
                isFirst = rules.isEmpty
                rules.append(rule)
            }
        } catch {
            lastError = String(localized: "Couldn't save the alert.")
            return
        }
        reload()
        if isFirst {
            let granted = await authorizer.requestAuthorization()
            notificationsDenied = !granted
        }
        onRulesChanged()
        if isFirstOfServer { onTurnedOn() }
    }

    func updatePercent(of rule: AlertRule, to percent: Int) {
        guard rule.kind.percent != nil else { return }
        let clamped = min(max(percent, 10), 500)
        try? store.updateRules { rules in
            guard let index = rules.firstIndex(where: { $0.id == rule.id }) else { return }
            rules[index].kind = rule.kind.isSpike ? .spike(percent: clamped) : .drop(percent: min(clamped, 90))
        }
        reload()
    }

    func delete(_ rule: AlertRule) {
        try? store.updateRules { $0.removeAll { $0.id == rule.id } }
        reload()
        onRulesChanged()
    }

    // MARK: - Weekly summary

    /// Turns the summary on or off for all servers. Like the first alert, turning it on asks for permission;
    /// without it the setting stays, and the screen says that iOS won't show the summary.
    func setDigestEnabled(_ isEnabled: Bool) async {
        guard isAvailable, isEnabled != digest.isEnabled else { return }
        let saved = updateDigest { [calendar, now] settings in
            if isEnabled {
                settings.enable(now: now(), calendar: calendar)
            } else {
                settings.isEnabled = false
            }
        }
        guard saved else { return }
        if isEnabled {
            let granted = await authorizer.requestAuthorization()
            notificationsDenied = !granted
        }
        onRulesChanged()
        if isEnabled { onTurnedOn() }
    }

    func setDigestTime(weekday: Int, hour: Int) {
        guard isAvailable else { return }
        let saved = updateDigest { [calendar, now] in
            $0.reschedule(weekday: weekday, hour: hour, now: now(), calendar: calendar)
        }
        if saved { onRulesChanged() }
    }

    /// The screen then shows what is stored, so a failed save puts the controls back.
    private func updateDigest(_ change: (inout DigestSettings) -> Void) -> Bool {
        let saved = (try? store.updateDigest(change)) != nil
        digestSaveFailed = !saved
        digest = store.loadDigest()
        return saved
    }

    /// The days in the locale's order, with `Calendar` weekday numbers.
    static func weekdays(locale: Locale) -> [(id: Int, name: String)] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        let names = calendar.standaloneWeekdaySymbols
        return (0 ..< 7).map { offset in
            let index = (locale.calendar.firstWeekday - 1 + offset) % 7
            return (index + 1, names[index])
        }
    }

    /// "8 AM", "08 Uhr".
    static func hourTitle(_ hour: Int, locale: Locale) -> String {
        var style = Date.FormatStyle(locale: locale).hour()
        style.timeZone = .gmt
        return Date(timeIntervalSince1970: TimeInterval(hour * 3600)).formatted(style)
    }
}
