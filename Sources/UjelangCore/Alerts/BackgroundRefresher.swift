import Foundation

/// Result of one background refresh pass.
public struct BackgroundRefreshResult: Sendable, Equatable {
    /// True when today's overview was fetched and cached.
    public let refreshed: Bool
    public let notifications: [AlertNotification]

    public static let nothing = BackgroundRefreshResult(refreshed: false, notifications: [])
}

/// One background refresh pass (M5.4): fetches today's overview for the active server, caches it for the
/// app and widgets, evaluates that server's alert rules and returns the notifications to post. Then the other saved
/// servers that have alert rules get the same, one after the other, as far as the time allows. After that it
/// looks whether a monthly target of the active server was reached. Beside all that it asks every saved server for
/// its weekly summary when that is due. Everything stays on the device; Demo Mode never runs it.
public struct BackgroundRefresher: Sendable {
    public static let taskIdentifier = "com.mejatto.ujelang.refresh"
    /// iOS decides when the task actually runs; this is only the earliest time asked for.
    public static let minimumInterval: TimeInterval = 30 * 60
    /// Cap for rules that cover every site, to keep a background pass short.
    public static let maximumSitesPerRule = 10
    /// Today, the 28 complete days a record needs, and two more.
    static let historyRequestDays = 31

    /// All requests of a pass together must end by then; iOS allows a refresh task about 30 seconds.
    var timeLimit: Duration = .seconds(20)
    var maximumConcurrentRequests = 4
    /// Returns when the deadline has passed, or when it is cancelled. Tests replace this to end a pass at a
    /// chosen moment instead of after a real time, which a busy machine can overrun.
    var waitForDeadline: @Sendable (ContinuousClock.Instant) async -> Void = {
        try? await Task.sleep(until: $0, clock: .continuous)
    }
    /// Called after a request's answer was taken in. For tests.
    var onAnswer: @Sendable (Request) async -> Void = { _ in }

    private let profileRegistry: ProfileRegistry
    private let snapshotCache: SnapshotCache
    private let tokenStore: any TokenStore
    private let alertStore: AlertStore
    private let targetStore: TargetStore
    private let apiClient: MatomoAPIClient
    private let calendar: Calendar

    public init(
        profileRegistry: ProfileRegistry,
        snapshotCache: SnapshotCache,
        tokenStore: any TokenStore,
        alertStore: AlertStore,
        targetStore: TargetStore? = nil,
        apiClient: MatomoAPIClient = MatomoAPIClient(),
        calendar: Calendar = .current
    ) {
        self.profileRegistry = profileRegistry
        self.snapshotCache = snapshotCache
        self.tokenStore = tokenStore
        self.alertStore = alertStore
        // Beside the servers, where the app keeps them.
        self.targetStore = targetStore ?? TargetStore(containerURL: profileRegistry.containerURL)
        self.apiClient = apiClient
        self.calendar = calendar
    }

    /// Builds a refresher on the shared App Group storage and Keychain Access Group.
    public static func shared(teamPrefix: String = UjelangIdentifiers.teamPrefix()) -> BackgroundRefresher {
        let containerURL = UjelangIdentifiers.sharedContainerURL()
        return BackgroundRefresher(
            profileRegistry: ProfileRegistry(containerURL: containerURL),
            snapshotCache: SnapshotCache(containerURL: containerURL),
            tokenStore: KeychainTokenStore.shared(containerURL: containerURL, teamPrefix: teamPrefix),
            alertStore: AlertStore(containerURL: containerURL),
            apiClient: MatomoAPIClient(transport: URLSessionTransport.matomo(requestTimeout: 10, resourceTimeout: 20))
        )
    }

    /// Background work is only scheduled for a live server that has alert rules or a monthly target with its
    /// notification on, or for the weekly summary.
    public func shouldSchedule() -> Bool {
        guard let profile = activeLiveProfile() else { return false }
        return alertStore.loadDigest().isEnabled || !serversWithRules(besides: nil).isEmpty
            || mayHaveTargetToAnnounce(profileID: profile.id)
    }

    /// The saved servers that have alert rules, without `profile`. A server that was deleted has none: its rules
    /// went with it, and one whose file is still there is not asked.
    private func serversWithRules(besides profile: ServerProfile?) -> [ServerProfile] {
        let withRules = Set(alertStore.loadRules().map(\.profileID))
        return profileRegistry.load().profiles.filter { $0.id != profile?.id && withRules.contains($0.id) }
    }

    /// `post` gets each notification as soon as it is marked as sent: iOS may end the task before the rest of
    /// the pass is done. The result only lists them.
    public func run(
        now: Date = Date(), post: @Sendable (AlertNotification) async -> Void = { _ in }
    ) async -> BackgroundRefreshResult {
        let deadline = ContinuousClock.now + timeLimit
        // The weekly summaries have requests of their own beside the alerts', so that neither has to wait
        // for the other; together they stay within the limit.
        let digests = dueDigests(now: now)
        let digestLimit = digests.isEmpty ? 0 : max(1, min(digests.count, maximumConcurrentRequests / 2))
        async let digestAnswers = digestAnswers(digests, now: now, limit: digestLimit, deadline: deadline)
        let limit = max(1, maximumConcurrentRequests - digestLimit)
        var alerts = BackgroundRefreshResult.nothing
        if let active = activeLiveProfile() {
            alerts = await runAlerts(of: active, now: now, limit: limit, deadline: deadline)
            for notification in alerts.notifications {
                await post(notification)
            }
            // The other servers' rules, each after the one before: together they stay within the limit, and a
            // server that takes all the time only holds up those after it.
            for server in serversWithRules(besides: active) where ContinuousClock.now < deadline {
                let others = await runAlerts(of: server, now: now, limit: limit, deadline: deadline)
                for notification in others.notifications {
                    await post(notification)
                }
                alerts = BackgroundRefreshResult(refreshed: alerts.refreshed, notifications: alerts.notifications + others.notifications)
            }
        }
        // After the alerts' requests, in what is left of the time, and only of a server that answered just now.
        var targets: [AlertNotification] = []
        if alerts.refreshed {
            targets = await runTargets(now: now, limit: max(1, maximumConcurrentRequests - digestLimit), deadline: deadline)
        }
        for notification in targets {
            await post(notification)
        }
        let summaries = commit(await digestAnswers, now: now)
        for notification in summaries {
            await post(notification)
        }
        return BackgroundRefreshResult(
            refreshed: alerts.refreshed, notifications: alerts.notifications + targets + summaries
        )
    }

    /// One server's overview and alert rules.
    private func runAlerts(
        of profile: ServerProfile, now: Date, limit: Int, deadline: ContinuousClock.Instant
    ) async -> BackgroundRefreshResult {
        guard let token = (try? tokenStore.loadToken(for: profile)) ?? nil, !token.isEmpty else {
            return .nothing
        }

        guard let sites = await answer(by: deadline, of: {
            try await ask(profile, token: token, ofAllSites: true, now: now) {
                try await apiClient.topSitesOverview(
                    profile: profile, token: token, period: .today, toDate: .estimated, now: now,
                    timeZones: snapshotCache.loadSites(for: profile.id).timeZonesByID
                )
            }
        }) else {
            return .nothing
        }
        // Deleting a server removes its files; nothing may bring them back after that.
        guard profileRegistry.isUnchanged(profile, token: token, in: tokenStore) else { return .nothing }
        snapshotCache.saveOverviewUnlessItLostAllSites(
            OverviewSnapshot(profileID: profile.id, period: .today, sites: sites, fetchedAt: now)
        )

        let rules = alertStore.loadRules().filter { $0.profileID == profile.id }
        guard !rules.isEmpty else {
            return BackgroundRefreshResult(refreshed: true, notifications: [])
        }

        let before = alertStore.loadRunState(profileID: profile.id)
        var runState = before
        let siteList = await siteListWithZones(profile: profile, token: token, now: now, deadline: deadline, runState: &runState)
        let days = SiteDays(siteList: siteList, device: gregorianCalendar, now: now)

        // 1. What the rules need: from the caches, or as requests.
        let work = rules.map { rule in
            (rule: rule, sites: rule.kind.needsSite ? [] : candidates(for: rule, in: sites, days: days, profileID: profile.id))
        }
        var histories: [Request: [SparklinePoint]] = [:]
        var requests: [Request] = []
        for item in work {
            if case let .goalConversions(goalID) = item.rule.kind, let siteID = item.rule.siteID {
                requests.append(.conversions(siteID: siteID, goalID: goalID))
            }
            let metric = item.rule.measuredMetric
            for site in item.sites {
                let request = Request.history(siteID: site.id, metric: metric)
                guard histories[request] == nil else { continue }
                let cached = alertStore.loadHistory(profileID: profile.id, siteID: site.id, metric: metric)
                guard let cached, cached.dayKey == days.todayKey(site.id) else {
                    requests.append(request)
                    continue
                }
                // The 15 days that 1.0 cached are replaced, and only used when that fails.
                histories[request] = cached.points
                if cached.days != Self.historyRequestDays {
                    requests.append(request)
                }
            }
        }
        requests += reportRequests(for: rules, days: days)

        // 2. The requests, as far as the time allows.
        let ordered = Self.ordered(requests, first: runState.skipped ?? [])
        let (answers, skipped) = await collect(ordered, by: deadline, limit: limit) { request in
            try await ask(profile, token: token, now: now) {
                switch request {
                case .history(let siteID, .visits):
                    .history(try await apiClient.alertHistory(
                        profile: profile, token: token, siteID: siteID, days: Self.historyRequestDays
                    ))
                case .history(let siteID, .revenue):
                    .history(try await apiClient.alertRevenueHistory(
                        profile: profile, token: token, siteID: siteID, days: Self.historyRequestDays
                    ))
                case let .conversions(siteID, goalID):
                    .conversions(try await apiClient.alertConversions(profile: profile, token: token, siteID: siteID, goalID: goalID))
                case let .referrersToday(siteID):
                    .referrers(try await apiClient.alertReferrers(
                        profile: profile, token: token, siteID: siteID, period: "day", date: "today", limit: Self.referrersTodayLimit
                    ))
                case let .referrersSeed(siteID):
                    .referrers(try await apiClient.alertReferrers(
                        profile: profile, token: token, siteID: siteID, period: "range", date: "last\(Self.referrersSeedDays)",
                        limit: Self.referrersSeedLimit
                    ))
                case let .notFound(siteID):
                    .history(try await apiClient.alertNotFoundHistory(profile: profile, token: token, siteID: siteID))
                case let .pageSpeed(siteID):
                    .pageSpeed(try await apiClient.pageSpeedHistory(
                        profile: profile, token: token, siteID: siteID, days: Self.pageSpeedRequestDays
                    ))
                case .digest, .target:
                    throw CancellationError() // Never among these, see `digestAnswers` and `runTargets`.
                }
            }
        }
        guard profileRegistry.isUnchanged(profile, token: token, in: tokenStore) else { return .nothing }
        runState.skipped = skipped.isEmpty ? nil : skipped.map(\.key)
        if runState != before {
            try? alertStore.saveRunState(runState, profileID: profile.id)
        }
        for case let (.history(siteID, metric), .history(points)) in answers {
            histories[.history(siteID: siteID, metric: metric)] = points
            try? alertStore.saveHistory(
                AlertStore.History(dayKey: days.todayKey(siteID), points: points, days: Self.historyRequestDays),
                profileID: profile.id, siteID: siteID, metric: metric
            )
        }

        // 3. The rules, on what arrived.
        var fired: [Fired] = []
        var goalStates: [UUID: GoalAlertState] = [:]
        // A rule for one site need not find it among the busiest.
        func siteName(_ siteID: Int) -> String {
            sites.first(where: { $0.id == siteID })?.label
                ?? siteList.first(where: { $0.id == siteID })?.name
                ?? String(localized: "Site \(siteID)", bundle: .module)
        }
        for (rule, candidates) in work {
            if case let .goalConversions(goalID) = rule.kind, let siteID = rule.siteID {
                guard case let .conversions(count)? = answers[.conversions(siteID: siteID, goalID: goalID)] else { continue }
                let result = AlertEvaluator.evaluateGoal(
                    rule: rule,
                    siteID: siteID,
                    siteName: siteName(siteID),
                    conversionsToday: count,
                    state: alertStore.loadGoalState(ruleID: rule.id),
                    todayKey: days.todayKey(siteID)
                )
                goalStates[rule.id] = result.state
                if let firing = result.firing {
                    fired.append(Fired(ruleID: rule.id, day: days.todayKey(siteID), notification: firing.notification(profileID: profile.id)))
                }
                continue
            }
            let metric = rule.measuredMetric
            for site in candidates {
                guard let history = histories[.history(siteID: site.id, metric: metric)] else { continue }
                let today = switch metric {
                case .visits: site.reportsVisits ? site.visits : nil
                case .revenue: AlertRevenueSeries.wholeUnits(site.revenue)
                }
                if let firing = AlertEvaluator.evaluate(
                    rule: rule,
                    siteID: site.id,
                    siteName: site.label,
                    history: history,
                    todayVisits: today,
                    now: now,
                    calendar: days.calendar(site.id),
                    deviceCalendar: calendar,
                    currencyCode: siteList.first(where: { $0.id == site.id })?.currency
                ) {
                    fired.append(Fired(ruleID: rule.id, day: days.todayKey(site.id), notification: firing.notification(profileID: profile.id)))
                    break
                }
            }
        }

        let reports = judgeReportRules(rules, answers: answers, days: days, profileID: profile.id, siteName: siteName)
        fired += reports.fired

        return BackgroundRefreshResult(
            refreshed: true, notifications: commit(fired, goalStates: goalStates, referrerStates: reports.referrerStates)
        )
    }

    // MARK: - New referrer, 404 spike, slow pages

    /// Today's referring websites a new-referrer rule looks at, and those of the time before that its first run learns.
    static let referrersTodayLimit = 50
    static let referrersSeedLimit = 500
    static let referrersSeedDays = 30
    /// Today, yesterday and the 14 days it is measured against.
    static let pageSpeedRequestDays = AlertEvaluator.historyDays + 2

    /// What the rules for a new referrer, a 404 spike and slow pages ask for. The last two fire once a day and ask
    /// for nothing more that day; a new-referrer rule asks for the 30 days before only until it has learnt them.
    private func reportRequests(for rules: [AlertRule], days: SiteDays) -> [Request] {
        rules.flatMap { rule -> [Request] in
            guard let siteID = rule.siteID else { return [] }
            let hasFiredToday = rule.lastFiredDay == days.todayKey(siteID)
            switch rule.kind {
            case .newReferrer:
                let today = Request.referrersToday(siteID: siteID)
                return alertStore.loadReferrerState(ruleID: rule.id) == nil ? [today, .referrersSeed(siteID: siteID)] : [today]
            case .notFound:
                return hasFiredToday ? [] : [.notFound(siteID: siteID)]
            case .slowPages:
                return hasFiredToday ? [] : [.pageSpeed(siteID: siteID)]
            case .spike, .drop, .noTraffic, .record, .goalConversions:
                return []
            }
        }
    }

    /// Judges those rules on the answers that arrived. A rule whose answer is missing is left alone: neither fired
    /// nor, for a new-referrer rule, taught anything. `referrerStates` are to be saved even when nothing fired.
    private func judgeReportRules(
        _ rules: [AlertRule], answers: [Request: Answer], days: SiteDays, profileID: UUID, siteName: (Int) -> String
    ) -> (fired: [Fired], referrerStates: [UUID: ReferrerAlertState]) {
        var fired: [Fired] = []
        var referrerStates: [UUID: ReferrerAlertState] = [:]
        for rule in rules {
            guard let siteID = rule.siteID else { continue }
            let todayKey = days.todayKey(siteID)
            var firing: AlertFiring?
            switch rule.kind {
            case .newReferrer:
                guard case let .referrers(today)? = answers[.referrersToday(siteID: siteID)] else { continue }
                let state = alertStore.loadReferrerState(ruleID: rule.id)
                var seed: [RankedRow] = []
                if state == nil {
                    // Without the time before, tomorrow every regular website would be new.
                    guard case let .referrers(rows)? = answers[.referrersSeed(siteID: siteID)] else { continue }
                    seed = rows
                }
                let result = AlertEvaluator.evaluateNewReferrers(
                    rule: rule, siteID: siteID, siteName: siteName(siteID), today: today, seed: seed, state: state, todayKey: todayKey
                )
                referrerStates[rule.id] = result.state
                firing = result.firing
            case .notFound:
                guard case let .history(history)? = answers[.notFound(siteID: siteID)] else { continue }
                firing = AlertEvaluator.evaluateNotFound(
                    rule: rule, siteID: siteID, siteName: siteName(siteID), history: history, todayKey: todayKey
                )
            case .slowPages:
                guard case let .pageSpeed(history)? = answers[.pageSpeed(siteID: siteID)] else { continue }
                firing = AlertEvaluator.evaluateSlowPages(
                    rule: rule, siteID: siteID, siteName: siteName(siteID), history: history, todayKey: todayKey
                )
            case .spike, .drop, .noTraffic, .record, .goalConversions:
                continue
            }
            if let firing {
                fired.append(Fired(ruleID: rule.id, day: todayKey, notification: firing.notification(profileID: profileID)))
            }
        }
        return (fired, referrerStates)
    }

    // MARK: - Monthly target reached

    /// Whether the server has a target whose "reached" notification is on. One that was announced this month counts:
    /// it is wanted again next month. A file that can't be read now may hold one; a file that is no list holds none.
    private func mayHaveTargetToAnnounce(profileID: UUID) -> Bool {
        do {
            return try targetStore.read(profileID: profileID).contains { $0.notifies }
        } catch is TargetStore.DamagedFile {
            return false
        } catch {
            return true
        }
    }

    /// Asks for the month's days of every target of the active server whose notification is on and that was not
    /// announced this month, and returns "Target reached" for those that are. Whether a target is reached, and in
    /// which month, is read from the day buckets the server sent, never from the device's clock. The clock only
    /// decides whether a target announced in the device's month is worth asking for again; a wrong clock can delay
    /// next month's notification, it cannot make one.
    ///
    /// A day the server sent without a figure counts as 0 (`targetDays`), which can only make the sum too low: a
    /// target is announced late at worst, never before it is reached.
    private func runTargets(now: Date, limit: Int, deadline: ContinuousClock.Instant) async -> [AlertNotification] {
        guard let profile = activeLiveProfile(),
              let token = (try? tokenStore.loadToken(for: profile)) ?? nil, !token.isEmpty,
              // "Could not read" is not "no targets": nothing is asked, and nothing is written.
              let stored = try? targetStore.read(profileID: profile.id)
        else {
            return []
        }
        let siteList = snapshotCache.loadSites(for: profile.id)
        let days = SiteDays(siteList: siteList, device: gregorianCalendar, now: now)
        let due = stored.filter { $0.notifies && $0.reachedMonth != String(days.todayKey($0.siteID).prefix(7)) }
        guard !due.isEmpty else { return [] }

        let (answers, _) = await collect(due.map { .target(siteID: $0.siteID) }, by: deadline, limit: limit) { request in
            guard case let .target(siteID) = request else { throw CancellationError() }
            return try await ask(profile, token: token, now: now) {
                .history(try await apiClient.targetDays(profile: profile, token: token, siteID: siteID))
            }
        }
        // Deleting a server removes its targets; nothing may bring them back after that.
        guard profileRegistry.isUnchanged(profile, token: token, in: tokenStore) else { return [] }

        let overview = snapshotCache.loadOverview(profileID: profile.id, period: .today)?.sites ?? []
        var notifications: [AlertNotification] = []
        for target in due {
            guard case let .history(points)? = answers[.target(siteID: target.siteID)],
                  let progress = TargetProgress.make(target: target.monthlyVisits, days: points),
                  progress.isReached, progress.monthKey != target.reachedMonth
            else {
                continue
            }
            // Noted on the target as it is now: the user may have changed, silenced or removed it during the
            // request. One whose month wasn't stored would be announced again by every run, so it is not posted.
            var isStored = false
            do {
                try targetStore.update(profileID: profile.id) { targets in
                    guard let index = targets.firstIndex(where: { $0.siteID == target.siteID }),
                          targets[index].notifies, targets[index].monthlyVisits == target.monthlyVisits,
                          targets[index].reachedMonth != progress.monthKey
                    else {
                        return
                    }
                    targets[index].reachedMonth = progress.monthKey
                    isStored = true
                }
            } catch {
                continue
            }
            guard isStored else { continue }
            let siteName = overview.first(where: { $0.id == target.siteID })?.label
                ?? siteList.first(where: { $0.id == target.siteID })?.name
                ?? String(localized: "Site \(target.siteID)", bundle: .module)
            notifications.append(
                Self.targetReached(progress, profileID: profile.id, siteID: target.siteID, siteName: siteName)
            )
        }
        return notifications
    }

    /// "Target reached: Alpenblog", "10,420 visits this month, with 12 days to go.": the month's visits when the
    /// check saw them, which can be more than the target. One notification per site and month.
    static func targetReached(
        _ progress: TargetProgress, profileID: UUID, siteID: Int, siteName: String, locale: Locale = .autoupdatingCurrent
    ) -> AlertNotification {
        let visits = MetricFormatter.integer(progress.visits, locale: locale)
        let body = if let daysLeft = progress.daysLeft, daysLeft > 0 {
            String(localized: "\(visits) visits this month, with \(daysLeft) days to go.", bundle: .module, locale: locale)
        } else {
            String(localized: "\(visits) visits this month.", bundle: .module, locale: locale)
        }
        return AlertNotification(
            identifier: "target-\(profileID.uuidString)-\(siteID)-\(progress.monthKey)",
            title: String(localized: "Target reached: \(siteName)", bundle: .module, locale: locale),
            body: body,
            deepLinkURL: DeepLinkRoute.site(profileID: profileID, siteID: siteID).url
        )
    }

    private struct Fired {
        let ruleID: UUID
        /// The site's today.
        let day: String
        let notification: AlertNotification
    }

    /// Stores what fired and what goal and new-referrer rules have seen, on the rules as they are now: the user may
    /// have changed or deleted some during the requests. Returns the notifications of rules that still exist
    /// and whose state was stored; one that wasn't would otherwise be posted again by every run.
    private func commit(
        _ fired: [Fired], goalStates: [UUID: GoalAlertState], referrerStates: [UUID: ReferrerAlertState]
    ) -> [AlertNotification] {
        guard !fired.isEmpty || !goalStates.isEmpty || !referrerStates.isEmpty else { return [] }
        let firedDays = Dictionary(fired.map { ($0.ruleID, $0.day) }, uniquingKeysWith: { first, _ in first })
        var stored: Set<UUID> = []
        var storedWithRules: Set<UUID> = []
        do {
            try alertStore.updateRules { rules in
                for index in rules.indices {
                    let id = rules[index].id
                    if let state = goalStates[id] {
                        if (try? alertStore.saveGoalState(state, ruleID: id)) != nil {
                            stored.insert(id)
                        }
                    } else if let state = referrerStates[id] {
                        if (try? alertStore.saveReferrerState(state, ruleID: id)) != nil {
                            stored.insert(id)
                        }
                    } else if let day = firedDays[id] {
                        rules[index].lastFiredDay = day
                        storedWithRules.insert(id)
                    }
                }
            }
            stored.formUnion(storedWithRules)
        } catch {
            // The rules file wasn't written: its rules are judged again next time.
        }
        return fired.filter { stored.contains($0.ruleID) }.map(\.notification)
    }

    // MARK: - Weekly summary

    private struct DueDigest {
        let profile: ServerProfile
        let token: String
    }

    private struct DigestAnswers {
        var sites: [(server: DueDigest, sites: [SiteOverviewItem])] = []
        /// nil: nothing was asked.
        var skipped: [String]?
    }

    /// Every saved server whose summary is to be sent now.
    private func dueDigests(now: Date) -> [DueDigest] {
        let settings = alertStore.loadDigest()
        guard settings.isEnabled else { return [] }
        let state = profileRegistry.load()
        guard !state.isDemoMode else { return [] }
        return state.profiles.compactMap { profile -> DueDigest? in
            guard isDue(settings, for: profile, now: now),
                  let token = (try? tokenStore.loadToken(for: profile)) ?? nil, !token.isEmpty
            else {
                return nil
            }
            return DueDigest(profile: profile, token: token)
        }
    }

    private func isDue(_ settings: DigestSettings, for profile: ServerProfile, now: Date) -> Bool {
        WeeklyDigest.isDue(
            settings: settings.settings(for: profile.id), now: now, calendar: calendar, serverAdded: profile.createdAt
        )
    }

    private func digestAnswers(
        _ due: [DueDigest], now: Date, limit: Int, deadline: ContinuousClock.Instant
    ) async -> DigestAnswers {
        guard !due.isEmpty else { return DigestAnswers() }
        let servers = Dictionary(due.map { ($0.profile.id, $0) }, uniquingKeysWith: { first, _ in first })
        let ordered = Self.ordered(due.map { .digest(profileID: $0.profile.id) }, first: alertStore.loadDigest().skipped ?? [])
        let lastWeek = WeeklyDigest.lastWeekMonday(now: now, calendar: calendar).matomoString
        let (answers, skipped) = await collect(ordered, by: deadline, limit: limit) { request in
            guard case let .digest(profileID) = request, let server = servers[profileID] else { throw CancellationError() }
            return try await ask(server.profile, token: server.token, ofAllSites: true, now: now) {
                .digest(try await apiClient.sitesOverview(
                    profile: server.profile, token: server.token, period: "week", date: lastWeek
                ))
            }
        }
        let sites = due.compactMap { server -> (server: DueDigest, sites: [SiteOverviewItem])? in
            guard case let .digest(sites)? = answers[.digest(profileID: server.profile.id)] else { return nil }
            return (server, sites)
        }
        return DigestAnswers(sites: sites, skipped: skipped.map(\.key))
    }

    /// Marks the week as sent for each server that answered, on the settings and servers as they are now, and
    /// returns their notifications; none when that can't be stored. Servers without an answer stay due, and so do
    /// those that were edited since: the answer is the old address's or token's.
    private func commit(_ answers: DigestAnswers, now: Date) -> [AlertNotification] {
        guard let skipped = answers.skipped else { return [] }
        let state = profileRegistry.load()
        let saved = state.isDemoMode ? [] : state.profiles
        let current = saved.isEmpty ? [] : answers.sites.filter { profileRegistry.isUnchanged($0.server.profile, token: $0.server.token, in: tokenStore) }
        let week = WeeklyDigest.weekKey(now, calendar: calendar)
        var notifications: [AlertNotification] = []
        do {
            try alertStore.updateDigest { settings in
                settings.skipped = skipped.isEmpty ? nil : skipped
                for (server, sites) in current {
                    let profile = server.profile
                    guard isDue(settings, for: profile, now: now),
                          let notification = WeeklyDigest.notification(
                              sites: sites, profile: profile, locale: .autoupdatingCurrent, namesServer: saved.count > 1
                          )
                    else {
                        continue
                    }
                    settings.markSent(week: week, profileID: profile.id)
                    notifications.append(notification)
                }
            }
        } catch {
            return []
        }
        return notifications
    }

    // MARK: - Requests

    /// Every request of a pass goes through here: none within an hour after the server refused its token, and a refusal
    /// is remembered for whoever asks next. `CancellationError`: nothing was sent.
    private func ask<T>(
        _ profile: ServerProfile, token: String, ofAllSites: Bool = false, now: Date, _ request: () async throws -> T
    ) async throws -> T {
        guard !WidgetDataLoader.isWithin(
            WidgetDataLoader.tokenRetryInterval, of: snapshotCache.loadTokenRefusal(for: profile.id), now: now
        ) else {
            throw CancellationError()
        }
        do {
            return try await request()
        } catch {
            if profileRegistry.isUnchanged(profile, token: token, in: tokenStore) {
                snapshotCache.noteTokenRefusal(error, for: profile.id, ofAllSites: ofAllSites, at: now)
            }
            throw error
        }
    }

    /// One thing a pass asks the server for. Rules that need the same share it.
    enum Request: Hashable, Sendable {
        case history(siteID: Int, metric: SiteMetric)
        case conversions(siteID: Int, goalID: Int?)
        /// Last week's visits of all sites of a server.
        case digest(profileID: UUID)
        /// Today's referring websites, and those of the 30 days before for a new-referrer rule's first run.
        case referrersToday(siteID: Int)
        case referrersSeed(siteID: Int)
        /// Daily views of the 404 page.
        case notFound(siteID: Int)
        /// Daily average load time.
        case pageSpeed(siteID: Int)
        /// The days a monthly target is measured against.
        case target(siteID: Int)

        /// Stable name, stored for requests that got no turn.
        var key: String {
            switch self {
            case .history(let siteID, .visits): "history-\(siteID)"
            case .history(let siteID, .revenue): "revenue-\(siteID)"
            case let .conversions(siteID, goalID): "goal-\(siteID)-\(goalID.map(String.init) ?? "all")"
            case let .digest(profileID): profileID.uuidString
            case let .referrersToday(siteID): "ref-\(siteID)"
            case let .referrersSeed(siteID): "refseed-\(siteID)"
            case let .notFound(siteID): "404-\(siteID)"
            case let .pageSpeed(siteID): "speed-\(siteID)"
            case let .target(siteID): "target-\(siteID)"
            }
        }
    }

    enum Answer: Sendable {
        /// Daily visits or revenue, daily views of the 404 page, or the days of a monthly target.
        case history([SparklinePoint])
        case conversions(Int)
        case digest([SiteOverviewItem])
        case referrers([RankedRow])
        case pageSpeed([PageSpeedDay])
    }

    /// Without duplicates, those skipped last time first.
    private static func ordered(_ requests: [Request], first skipped: [String]) -> [Request] {
        var seen: Set<Request> = []
        let distinct = requests.filter { seen.insert($0).inserted }
        let urgent = skipped.compactMap { key in distinct.first { $0.key == key } }
        return urgent + distinct.filter { !urgent.contains($0) }
    }

    /// Runs the requests in order, a few at a time, until all are done or the deadline passes. A failed
    /// one has no answer. `skipped` are those that a refused token (`CancellationError`) or the deadline cut off:
    /// first the ones that were never sent, so that a request that hangs every time cannot keep the others waiting
    /// forever.
    private func collect(
        _ requests: [Request],
        by deadline: ContinuousClock.Instant,
        limit: Int,
        perform: @escaping @Sendable (Request) async throws -> Answer
    ) async -> (answers: [Request: Answer], skipped: [Request]) {
        guard !requests.isEmpty else { return ([:], []) }
        return await withTaskGroup(of: (request: Request, answer: Answer?, isCutOff: Bool)?.self) { group in
            var waiting = requests[...]
            var running: [Request] = []
            var cutOff: [Request] = []
            var answers: [Request: Answer] = [:]
            func startNext() {
                guard let request = waiting.popFirst() else { return }
                running.append(request)
                group.addTask {
                    do {
                        return (request, try await perform(request), false)
                    } catch {
                        return (request, nil, error is CancellationError)
                    }
                }
            }
            group.addTask {
                await waitForDeadline(deadline)
                return nil
            }
            for _ in 0 ..< limit {
                startNext()
            }
            // The timer ends the loop with nil, at the deadline or when iOS cancels the task.
            while !running.isEmpty, let done = await group.next() ?? nil {
                // Cut off by iOS, not refused by the server: it stays among the skipped.
                if done.answer == nil, Task.isCancelled { break }
                running.removeAll { $0 == done.request }
                answers[done.request] = done.answer
                if done.isCutOff { cutOff.append(done.request) }
                startNext()
                await onAnswer(done.request)
            }
            group.cancelAll()
            return (answers, cutOff + waiting + running)
        }
    }

    /// The operation's result, or nil when it fails or the deadline passes first.
    private func answer<T: Sendable>(
        by deadline: ContinuousClock.Instant,
        of operation: @escaping @Sendable () async throws -> T
    ) async -> T? {
        await withTaskGroup(of: T?.self) { group in
            group.addTask { try? await operation() }
            group.addTask {
                await waitForDeadline(deadline)
                return nil
            }
            defer { group.cancelAll() }
            return await group.next() ?? nil
        }
    }

    // MARK: - Site days

    /// The device's time zone in Matomo's calendar; the device may show Buddhist or Japanese years.
    private var gregorianCalendar: Calendar {
        SiteListUpdater.gregorian(calendar)
    }

    /// Matomo's days are the site's days. A site whose time zone isn't known gets the device's.
    private struct SiteDays {
        let zones: [Int: TimeZone]
        /// Gregorian.
        let device: Calendar
        let now: Date

        init(siteList: [MatomoSite], device: Calendar, now: Date) {
            zones = Dictionary(
                siteList.compactMap { site in site.timeZone.map { (site.id, $0) } },
                uniquingKeysWith: { first, _ in first }
            )
            self.device = device
            self.now = now
        }

        func calendar(_ siteID: Int) -> Calendar {
            var calendar = device
            if let zone = zones[siteID] {
                calendar.timeZone = zone
            }
            return calendar
        }

        func todayKey(_ siteID: Int) -> String {
            AlertEvaluator.dayKey(now, calendar: calendar(siteID))
        }
    }

    /// The cached site list. When it lacks time zones (written by 1.0, or from the overview) or is a week
    /// old, it is asked for, once per day and with a small part of the time; without an answer the cached one
    /// has to do.
    private func siteListWithZones(
        profile: ServerProfile,
        token: String,
        now: Date,
        deadline: ContinuousClock.Instant,
        runState: inout AlertStore.RunState
    ) async -> [MatomoSite] {
        let cached = snapshotCache.loadSites(for: profile.id)
        let device = gregorianCalendar
        let today = AlertEvaluator.dayKey(now, calendar: device)
        let isIncomplete = cached.isEmpty || cached.contains { $0.timezone == nil }
        let isOld = SiteListUpdater.isOld(isIncomplete: isIncomplete, runState: &runState, now: now, calendar: device)
        guard isIncomplete || isOld, runState.siteListDay != today else {
            return cached
        }
        runState.siteListDay = today
        let listed = await answer(by: min(deadline, ContinuousClock.now + timeLimit / 4)) {
            try await ask(profile, token: token, ofAllSites: true, now: now) {
                try await apiClient.listSites(profile: profile, token: token)
            }
        }
        guard let listed, !listed.isEmpty else { return cached }
        runState.siteListAnsweredDay = today
        let merged = SiteListUpdater.merge(listed, into: cached)
        if profileRegistry.isUnchanged(profile, token: token, in: tokenStore) {
            try? snapshotCache.saveSites(merged, for: profile.id)
        }
        return merged
    }

    private func candidates(
        for rule: AlertRule, in sites: [SiteOverviewItem], days: SiteDays, profileID: UUID
    ) -> [SiteOverviewItem] {
        if let siteID = rule.siteID {
            return sites.filter { $0.id == siteID }
        }
        if rule.measuredMetric == .revenue {
            // The busiest sites need not be those that earn something. A shop without sales yet today is
            // ranked by its usual revenue, known from an earlier check. So is one whose row lacks revenue:
            // yesterday can still be judged.
            return Array(
                sites.enumerated().compactMap { offset, site -> (site: SiteOverviewItem, offset: Int, revenue: Double)? in
                    let usual = alertStore.loadHistory(profileID: profileID, siteID: site.id, metric: .revenue).flatMap {
                        AlertEvaluator.usualLevel(history: $0.points, metric: .revenue, now: days.now, calendar: days.calendar(site.id))
                    }
                    guard site.revenue != nil || usual != nil else { return nil }
                    return (site, offset, max(site.revenue ?? 0, Double(usual ?? 0)))
                }
                .sorted { ($0.revenue, $1.offset) > ($1.revenue, $0.offset) }
                .map(\.site)
                .prefix(Self.maximumSitesPerRule)
            )
        }
        guard rule.kind == .noTraffic else {
            return Array(sites.prefix(Self.maximumSitesPerRule))
        }
        // The overview lists the busiest sites first; a silent one is at its end. Look at sites without
        // visits today or yesterday first, those with the most visits on the other day leading. Sites
        // silent on both look alike there; a usual level known from an earlier check tells them apart.
        let silent = sites.filter { $0.visits == 0 || $0.previousVisits == 0 }
            .map { site -> (site: SiteOverviewItem, visits: Int, usual: Int) in
                let visits = max(site.visits, site.previousVisits)
                let history = visits == 0 ? alertStore.loadHistory(profileID: profileID, siteID: site.id)?.points : nil
                let usual = history.flatMap {
                    AlertEvaluator.usualLevel(history: $0, now: days.now, calendar: days.calendar(site.id))
                }
                return (site, visits, usual ?? 0)
            }
            .sorted { ($0.visits, $0.usual) > ($1.visits, $1.usual) }
            .map(\.site)
        let others = sites.filter { $0.visits != 0 && $0.previousVisits != 0 }
        return Array((silent + others).prefix(Self.maximumSitesPerRule))
    }

    private func activeLiveProfile() -> ServerProfile? {
        let state = profileRegistry.load()
        guard !state.isDemoMode else { return nil }
        if let activeID = state.activeProfileID, let active = state.profiles.first(where: { $0.id == activeID }) {
            return active
        }
        return state.profiles.first
    }
}
