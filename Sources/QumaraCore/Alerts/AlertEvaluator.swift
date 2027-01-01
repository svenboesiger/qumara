import Foundation

/// A rule that qualified, with the numbers for its notification.
public struct AlertFiring: Sendable, Equatable {
    public let ruleID: UUID
    public let siteID: Int
    public let siteName: String
    public let kind: AlertRule.Kind
    /// The day the numbers belong to (`yyyy-MM-dd`): today for an in-day spike, otherwise yesterday.
    public let dayKey: String
    public let isToday: Bool
    /// Visits, or revenue in whole currency units when `metric` says so; `usualLevel` likewise.
    public let visits: Int
    public let usualLevel: Int
    /// Record alerts: the most visits on one of the last 28 complete days.
    public let previousBest: Int?
    /// Goal alerts: conversions since the last check, and all of today's.
    public let newConversions: Int?
    public let totalConversions: Int?
    public let goalName: String?
    public let metric: SiteMetric
    /// The site's currency for revenue, when known.
    public let currencyCode: String?
    /// New referrer: the websites the notification names, the busiest first, separated by commas. `visits` are those
    /// of all new websites together.
    public let detail: String?
    /// New referrer: how many new websites there are, those in `detail` included.
    public let websiteCount: Int?
    /// New referrer: how many new websites there are beyond those in `detail`; nil for none.
    public var unnamedCount: Int? {
        websiteCount.flatMap { $0 > AlertEvaluator.namedReferrers ? $0 - AlertEvaluator.namedReferrers : nil }
    }
    /// Slow pages: yesterday's average load time and the usual one, in seconds.
    public let seconds: Double?
    public let usualSeconds: Double?

    init(
        ruleID: UUID, siteID: Int, siteName: String, kind: AlertRule.Kind, dayKey: String, isToday: Bool,
        visits: Int = 0, usualLevel: Int = 0, previousBest: Int? = nil,
        newConversions: Int? = nil, totalConversions: Int? = nil, goalName: String? = nil,
        metric: SiteMetric = .visits, currencyCode: String? = nil,
        detail: String? = nil, websiteCount: Int? = nil, seconds: Double? = nil, usualSeconds: Double? = nil
    ) {
        self.ruleID = ruleID
        self.siteID = siteID
        self.siteName = siteName
        self.kind = kind
        self.dayKey = dayKey
        self.isToday = isToday
        self.visits = visits
        self.usualLevel = usualLevel
        self.previousBest = previousBest
        self.newConversions = newConversions
        self.totalConversions = totalConversions
        self.goalName = goalName
        self.metric = metric
        self.currencyCode = currencyCode
        self.detail = detail
        self.websiteCount = websiteCount
        self.seconds = seconds
        self.usualSeconds = usualSeconds
    }

    /// Rounded distance from the usual level, in percent (always positive).
    public var percentChange: Int {
        guard usualLevel > 0 else { return 0 }
        return Int((abs(Double(visits - usualLevel)) / Double(usualLevel) * 100).rounded())
    }

    public func notification(profileID: UUID, locale: Locale = .autoupdatingCurrent) -> AlertNotification {
        func text(_ value: Int) -> String {
            switch metric {
            case .visits: MetricFormatter.integer(value, locale: locale)
            case .revenue: GoalSummary.formatRevenue(Double(value), currencyCode: currencyCode, wholeUnits: true, locale: locale)
            }
        }
        let visitsText = text(visits)
        let usualText = text(usualLevel)
        let percentText = (Double(percentChange) / 100).formatted(.percent.precision(.fractionLength(0)).locale(locale))
        var identifier = "alert-\(ruleID.uuidString)-\(siteID)-\(dayKey)"
        let title: String
        let body: String
        switch kind {
        case .spike where metric == .revenue:
            title = String(localized: "Revenue spike: \(siteName)", bundle: .module)
            body = isToday
                ? String(localized: "Today so far: \(visitsText) revenue, \(percentText) above the usual \(usualText) a day.", bundle: .module)
                : String(localized: "Yesterday: \(visitsText) revenue, \(percentText) above the usual \(usualText) a day.", bundle: .module)
        case .drop where metric == .revenue:
            title = String(localized: "Revenue drop: \(siteName)", bundle: .module)
            body = String(localized: "Yesterday: \(visitsText) revenue, \(percentText) below the usual \(usualText) a day.", bundle: .module)
        case .spike:
            title = String(localized: "Traffic spike: \(siteName)", bundle: .module)
            body = isToday
                ? String(localized: "Today so far: \(visitsText) visits, \(percentText) above the usual \(usualText) a day.", bundle: .module)
                : String(localized: "Yesterday: \(visitsText) visits, \(percentText) above the usual \(usualText) a day.", bundle: .module)
        case .drop:
            title = String(localized: "Traffic drop: \(siteName)", bundle: .module)
            body = String(localized: "Yesterday: \(visitsText) visits, \(percentText) below the usual \(usualText) a day.", bundle: .module)
        case .noTraffic:
            title = String(localized: "No traffic: \(siteName)", bundle: .module)
            body = isToday
                ? String(localized: "No visits today so far. Usual: \(usualText) a day.", bundle: .module)
                : String(localized: "No visits yesterday. Usual: \(usualText) a day.", bundle: .module)
        case .record:
            let bestText = MetricFormatter.integer(previousBest ?? 0, locale: locale)
            title = String(localized: "Record day: \(siteName)", bundle: .module)
            body = String(
                localized: "Today so far: \(visitsText) visits, more than on any of the last 28 days (previous best: \(bestText)).",
                bundle: .module
            )
        case .goalConversions:
            let total = totalConversions ?? 0
            let totalText = MetricFormatter.integer(total, locale: locale)
            title = if let goalName, !goalName.isEmpty {
                String(localized: "Goal \(goalName): \(siteName)", bundle: .module)
            } else {
                String(localized: "Conversions: \(siteName)", bundle: .module)
            }
            body = String(localized: "\(newConversions ?? 0) new conversions today (\(totalText) in total)", bundle: .module)
            // Several on one day stand side by side instead of replacing each other.
            identifier += "-\(total)"
        case .newReferrer:
            let names = detail ?? ""
            title = String(localized: "New referrer: \(siteName)", bundle: .module)
            body = if let unnamedCount, unnamedCount > 0 {
                String(localized: "\(names) and \(unnamedCount) more together sent \(visitsText) visits today.", bundle: .module)
            } else if (websiteCount ?? 1) > 1 {
                String(localized: "\(names) together sent \(visitsText) visits today.", bundle: .module)
            } else {
                String(localized: "\(names) sent \(visitsText) visits today.", bundle: .module)
            }
            // Like the conversions: other websites later that day get a notification of their own.
            identifier += "-\(names)"
        case .notFound:
            title = String(localized: "Pages not found: \(siteName)", bundle: .module)
            body = String(localized: "\(visitsText) pages not found today, usually \(usualText) a day.", bundle: .module)
        case .slowPages:
            func secondsText(_ value: Double?) -> String {
                let number = (value ?? 0).formatted(.number.precision(.fractionLength(1)).locale(locale))
                return String(localized: "\(number) s", bundle: .module, comment: "A duration in seconds with one decimal, e.g. 3.4 s")
            }
            title = String(localized: "Slow pages: \(siteName)", bundle: .module)
            body = String(
                localized: "Pages took \(secondsText(seconds)) on average yesterday, usually \(secondsText(usualSeconds)).",
                bundle: .module
            )
        }
        return AlertNotification(
            identifier: identifier,
            title: title,
            body: body,
            deepLinkURL: DeepLinkRoute.site(profileID: profileID, siteID: siteID).url
        )
    }
}

/// Pure rule evaluation (M5.4). The usual level is the median of the last 14 complete
/// days; at least 7 days of history and a usual level of 50 visits (or 1 currency unit) are required; a drop is judged on the
/// completed previous day; a spike also during the day; each rule fires at most once per day.
public enum AlertEvaluator {
    public static let historyDays = 14
    public static let minimumHistoryDays = 7
    public static let minimumUsualLevel = 50
    /// For revenue, in whole currency units.
    public static let minimumUsualRevenue = 1
    /// Complete days a record is measured against; all of them must be known.
    public static let recordHistoryDays = 28
    /// From this hour on, at the site and on the device, a day without visits so far counts as no traffic.
    public static let noTrafficHour = 12

    public static func dayKey(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// Median of up to 14 complete days before today; nil when there is too little history or the site
    /// is too small.
    public static func usualLevel(
        history: [SparklinePoint], metric: SiteMetric = .visits, now: Date, calendar: Calendar
    ) -> Int? {
        let today = dayKey(now, calendar: calendar)
        guard let start = calendar.date(byAdding: .day, value: -historyDays, to: now) else { return nil }
        let startKey = dayKey(start, calendar: calendar)
        var byDay: [String: Int] = [:]
        for point in history where point.dateKey < today && point.dateKey >= startKey {
            byDay[point.dateKey] = point.visits
        }
        guard byDay.count >= minimumHistoryDays else { return nil }
        let sorted = byDay.values.sorted()
        let middle = sorted.count / 2
        let median = sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
        return median >= (metric == .revenue ? minimumUsualRevenue : minimumUsualLevel) ? median : nil
    }

    /// `calendar` has the site's time zone: Matomo's days are the site's days. `deviceCalendar` only
    /// matters for noon. For a rule about revenue, `history` and `todayVisits` are whole currency units.
    public static func evaluate(
        rule: AlertRule,
        siteID: Int,
        siteName: String,
        history: [SparklinePoint],
        todayVisits: Int?,
        now: Date,
        calendar: Calendar,
        deviceCalendar: Calendar? = nil,
        currencyCode: String? = nil
    ) -> AlertFiring? {
        let todayKey = dayKey(now, calendar: calendar)
        // A rule for all sites may have fired for one whose day is already the next.
        let tomorrowKey = calendar.date(byAdding: .day, value: 1, to: now).map { dayKey($0, calendar: calendar) }
        guard rule.lastFiredDay != todayKey, rule.lastFiredDay == nil || rule.lastFiredDay != tomorrowKey,
              let usual = usualLevel(history: history, metric: rule.measuredMetric, now: now, calendar: calendar),
              let yesterday = calendar.date(byAdding: .day, value: -1, to: now)
        else {
            return nil
        }
        let yesterdayKey = dayKey(yesterday, calendar: calendar)
        let yesterdayVisits = history.last(where: { $0.dateKey == yesterdayKey })?.visits

        func firing(_ dayKey: String, _ visits: Int, previousBest: Int? = nil) -> AlertFiring {
            AlertFiring(
                ruleID: rule.id, siteID: siteID, siteName: siteName, kind: rule.kind,
                dayKey: dayKey, isToday: dayKey == todayKey, visits: visits, usualLevel: usual,
                previousBest: previousBest, metric: rule.measuredMetric, currencyCode: currencyCode
            )
        }

        switch rule.kind {
        case let .spike(percent):
            let threshold = Double(usual) * (1 + Double(percent) / 100)
            if let todayVisits, Double(todayVisits) >= threshold {
                return firing(todayKey, todayVisits)
            }
            // Yesterday's spike, unless a notification already went out yesterday.
            if rule.lastFiredDay != yesterdayKey, let yesterdayVisits, Double(yesterdayVisits) >= threshold {
                return firing(yesterdayKey, yesterdayVisits)
            }
            return nil
        case let .drop(percent):
            let threshold = Double(usual) * (1 - Double(percent) / 100)
            if rule.lastFiredDay != yesterdayKey, let yesterdayVisits, Double(yesterdayVisits) <= threshold {
                return firing(yesterdayKey, yesterdayVisits)
            }
            return nil
        case .noTraffic:
            let isAfternoon = [calendar, deviceCalendar ?? calendar].allSatisfy { $0.component(.hour, from: now) >= noTrafficHour }
            if todayVisits == 0, isAfternoon {
                return firing(todayKey, 0)
            }
            // Yesterday's outage, unless a notification already went out yesterday.
            if rule.lastFiredDay != yesterdayKey, yesterdayVisits == 0 {
                return firing(yesterdayKey, 0)
            }
            return nil
        case .record:
            guard let todayVisits,
                  let best = recordLevel(history: history, now: now, calendar: calendar),
                  todayVisits > best
            else {
                return nil
            }
            return firing(todayKey, todayVisits, previousBest: best)
        case .goalConversions, .newReferrer, .notFound, .slowPages:
            return nil // Judged by `evaluateGoal` and the functions below it.
        }
    }

    /// The most visits on one of the last 28 complete days; nil unless all of them are known. Matomo
    /// sends empty days for the time before a site's first visit too, so there must also be a visit on
    /// the oldest of these days or in what the history holds before it.
    static func recordLevel(history: [SparklinePoint], now: Date, calendar: Calendar) -> Int? {
        let byDay = Dictionary(history.map { ($0.dateKey, $0.visits) }, uniquingKeysWith: { _, last in last })
        var best = 0
        var oldestKey = ""
        for offset in 1 ... recordHistoryDays {
            guard let day = calendar.date(byAdding: .day, value: -offset, to: now) else { return nil }
            oldestKey = dayKey(day, calendar: calendar)
            guard let visits = byDay[oldestKey] else { return nil }
            best = max(best, visits)
        }
        return history.contains { $0.dateKey <= oldestKey && $0.visits > 0 } ? best : nil
    }

    /// Compares today's conversions with those the rule has already seen. The returned state is to be
    /// saved even when nothing fires; a lower count (Matomo re-archived the day) is stored silently.
    public static func evaluateGoal(
        rule: AlertRule,
        siteID: Int,
        siteName: String,
        conversionsToday: Int,
        state: GoalAlertState?,
        todayKey: String
    ) -> (firing: AlertFiring?, state: GoalAlertState) {
        let seen = state.flatMap { $0.dayKey == todayKey ? $0.count : nil } ?? 0
        let newState = GoalAlertState(dayKey: todayKey, count: conversionsToday)
        guard conversionsToday > seen else { return (nil, newState) }
        let firing = AlertFiring(
            ruleID: rule.id, siteID: siteID, siteName: siteName, kind: rule.kind, dayKey: todayKey, isToday: true,
            newConversions: conversionsToday - seen, totalConversions: conversionsToday, goalName: rule.goalName
        )
        return (firing, newState)
    }

    // MARK: - New referrer, 404 spike, slow pages

    /// Visits a website must send on a day to be announced.
    public static let newReferrerMinimumVisits = 5
    /// Websites a rule remembers; beyond that, those seen longest ago are forgotten.
    public static let knownReferrerLimit = 2000
    /// Websites a notification names; the others are counted.
    public static let namedReferrers = 3

    /// Announces the websites among `today` (today's referring websites) with at least 5 visits that the rule has not
    /// seen on an earlier day and has not announced. `state == nil`: the first run. It returns no firing and a state
    /// that knows `seed` (the websites of the last 30 days) and `today`. The returned state is to be saved even when
    /// nothing fires.
    ///
    /// A website first seen below 5 visits is not known yet but `pending` with `todayKey`: a later check on that day
    /// that finds it at 5 or more announces it, once. When the site's day has moved on it has sent visits before, and
    /// becomes known without an announcement.
    public static func evaluateNewReferrers(
        rule: AlertRule, siteID: Int, siteName: String, today: [RankedRow], seed: [RankedRow],
        state: ReferrerAlertState?, todayKey: String
    ) -> (firing: AlertFiring?, state: ReferrerAlertState) {
        // Matomo's row for everything beyond its limit is no website.
        func websites(_ rows: [RankedRow]) -> [(name: String, key: String, visits: Int)] {
            var seen: Set<String> = []
            return rows.compactMap { row in
                let name = row.label.trimmingCharacters(in: .whitespacesAndNewlines)
                let key = name.lowercased()
                guard !row.isSummaryRow, !key.isEmpty, seen.insert(key).inserted else { return nil }
                return (name, key, row.value)
            }
        }
        let current = websites(today)
        guard let state else {
            // The busiest of the 30 days come last, so that they are the last to be forgotten.
            let seenToday = Set(current.map(\.key))
            let before = websites(seed).reversed().map(\.key).filter { !seenToday.contains($0) }
            return (nil, ReferrerAlertState(known: Array((before + current.map(\.key)).suffix(knownReferrerLimit))))
        }

        // What waited since another day (or since a day that can't be read) has sent visits before.
        let day = DayStamp(matomoString: todayKey)
        let waiting = (state.pending ?? [:]).filter { day != nil && DayStamp(matomoString: $0.value) == day }
        let outdated = (state.pending ?? [:]).keys.filter { waiting[$0] == nil }.sorted()
        let knownBefore = Set(state.known).union(outdated)

        var pending = waiting
        var new: [(name: String, key: String, visits: Int)] = []
        for website in current where !knownBefore.contains(website.key) {
            if website.visits >= newReferrerMinimumVisits {
                pending[website.key] = nil
                new.append(website)
            } else if pending[website.key] == nil {
                pending[website.key] = todayKey
            }
        }
        // Known are those seen on an earlier day and those announced; today's come last. Known and waiting together
        // stay within the limit: those seen longest ago make room.
        let seenToday = Set(current.map(\.key))
        let known = (state.known + outdated).filter { !seenToday.contains($0) }
            + current.map(\.key).filter { pending[$0] == nil }
        if pending.count > knownReferrerLimit {
            pending = Dictionary(uniqueKeysWithValues: pending.sorted { $0.key < $1.key }.prefix(knownReferrerLimit).map { ($0.key, $0.value) })
        }
        let newState = ReferrerAlertState(
            known: Array(known.suffix(knownReferrerLimit - pending.count)), pending: pending.isEmpty ? nil : pending
        )
        guard !new.isEmpty else { return (nil, newState) }

        let busiest = new.enumerated()
            .sorted { ($0.element.visits, $1.offset) > ($1.element.visits, $0.offset) }
            .map(\.element)
        let firing = AlertFiring(
            ruleID: rule.id, siteID: siteID, siteName: siteName, kind: rule.kind, dayKey: todayKey, isToday: true,
            visits: busiest.reduce(0) { $0 + $1.visits },
            detail: busiest.prefix(namedReferrers).map(\.name).joined(separator: ", "),
            websiteCount: busiest.count
        )
        return (firing, newState)
    }

    /// Views of the 404 page a day must have to be announced, how many times the usual number, and how many earlier
    /// days must be known.
    public static let notFoundMinimumHits = 10
    public static let notFoundFactor = 3.0
    public static let notFoundMinimumDays = minimumHistoryDays

    /// `history`: 404 views per day, oldest first, today last. Fires for today, once per day, when today has at least
    /// 10 and at least 3 times the median of the up to 14 days before it, of which 7 must be known. A median below 1
    /// counts as 1, and the firing's `usualLevel` is what today was compared with.
    public static func evaluateNotFound(
        rule: AlertRule, siteID: Int, siteName: String, history: [SparklinePoint], todayKey: String
    ) -> AlertFiring? {
        guard rule.lastFiredDay != todayKey,
              let today = history.last(where: { $0.dateKey == todayKey })?.visits, today >= notFoundMinimumHits,
              case let before = days(history.map { ($0.dateKey, Double($0.visits)) }, before: todayKey),
              before.count >= notFoundMinimumDays, let median = median(before),
              case let usual = max(median, 1), Double(today) >= notFoundFactor * usual
        else {
            return nil
        }
        return AlertFiring(
            ruleID: rule.id, siteID: siteID, siteName: siteName, kind: rule.kind, dayKey: todayKey, isToday: true,
            visits: today, usualLevel: Int(usual.rounded())
        )
    }

    /// Seconds yesterday's pages must have taken on average to be announced, how many times the usual, and how many
    /// of the days before must have data.
    public static let slowPagesMinimumSeconds = 1.0
    public static let slowPagesFactor = 1.5
    public static let slowPagesMinimumDays = 7

    /// Yesterday against the median of the 14 days before it that have data. Once per day. Entries of `history` whose
    /// key is no day are left out: `PagePerformance.get` may send some.
    public static func evaluateSlowPages(
        rule: AlertRule, siteID: Int, siteName: String, history: [PageSpeedDay], todayKey: String
    ) -> AlertFiring? {
        guard rule.lastFiredDay != todayKey, let today = DayStamp(matomoString: todayKey) else { return nil }
        let yesterdayKey = today.adding(days: -1).matomoString
        let measured = history.compactMap { day -> (String, Double)? in
            guard DayStamp(matomoString: day.dateKey) != nil, let seconds = day.seconds, seconds > 0 else { return nil }
            return (day.dateKey, seconds)
        }
        let earliestKey = today.adding(days: -1 - historyDays).matomoString
        let before = days(measured, before: yesterdayKey, limit: nil).filter { $0.key >= earliestKey }.map(\.value)
        guard let yesterday = measured.last(where: { $0.0 == yesterdayKey })?.1, yesterday >= slowPagesMinimumSeconds,
              before.count >= slowPagesMinimumDays, let usual = median(before),
              yesterday >= slowPagesFactor * usual
        else {
            return nil
        }
        return AlertFiring(
            ruleID: rule.id, siteID: siteID, siteName: siteName, kind: rule.kind, dayKey: yesterdayKey, isToday: false,
            seconds: yesterday, usualSeconds: usual
        )
    }

    /// The values of the days before `dayKey`, each day once, the latest `limit` of them.
    private static func days(_ values: [(String, Double)], before dayKey: String, limit: Int? = historyDays) -> [(key: String, value: Double)] {
        let byDay = Dictionary(values.filter { $0.0 < dayKey }, uniquingKeysWith: { _, last in last })
        let sorted = byDay.sorted { $0.key < $1.key }.map { (key: $0.key, value: $0.value) }
        return limit.map { Array(sorted.suffix($0)) } ?? sorted
    }

    private static func median(_ days: [(key: String, value: Double)]) -> Double? {
        median(days.map(\.value))
    }

    /// Between the two middle values when there is no single one; nil for no values.
    private static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }
}
