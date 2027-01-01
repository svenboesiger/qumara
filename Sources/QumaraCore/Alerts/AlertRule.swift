import Foundation

/// A local traffic alert (M5.4). Measured against the site's usual level; fires at
/// most once per day. Goal alerts instead fire whenever a check finds new conversions. Stored on the
/// device only (`alerts.json` in the App Group container).
public struct AlertRule: Codable, Sendable, Identifiable, Equatable, Hashable {
    public enum Kind: Codable, Sendable, Equatable, Hashable {
        /// Visits rise at least `percent` above the usual level (today so far, or the completed previous day).
        case spike(percent: Int)
        /// The completed previous day falls at least `percent` below the usual level.
        case drop(percent: Int)
        /// No visits on the completed previous day, or none today by noon.
        case noTraffic
        /// More visits today than on any of the last 28 complete days.
        case record
        /// New conversions today, for one goal or (`nil`) all goals of the rule's site.
        case goalConversions(goalID: Int?)
        /// A website sends visits today that the rule has not seen before (`ReferrerAlertState`).
        case newReferrer
        /// Far more views of the 404 page today than usual.
        case notFound
        /// Pages took far longer to load yesterday than usual.
        case slowPages

        /// The threshold of a spike or drop; nil for kinds without one.
        public var percent: Int? {
            switch self {
            case let .spike(percent), let .drop(percent): percent
            case .noTraffic, .record, .goalConversions, .newReferrer, .notFound, .slowPages: nil
            }
        }

        /// The kinds that are about one site and ask for a report of their own instead of the daily visits or revenue.
        public var needsSite: Bool {
            switch self {
            case .goalConversions, .newReferrer, .notFound, .slowPages: true
            case .spike, .drop, .noTraffic, .record: false
            }
        }

        public var isSpike: Bool {
            if case .spike = self { return true }
            return false
        }
    }

    public typealias Metric = SiteMetric

    public static let defaultPercent = 50

    public var id: UUID
    public var profileID: UUID
    /// nil: every site of the server (fires once per day for the first site that qualifies).
    /// A rule whose kind `needsSite` always has one.
    public var siteID: Int?
    public var kind: Kind
    /// Day key (`yyyy-MM-dd`, in the site's time zone when known) of the last notification.
    /// Not used by goal rules, which have a `GoalAlertState`, nor by new-referrer rules (`ReferrerAlertState`).
    public var lastFiredDay: String?
    /// The goal's name when the rule was created, for its notifications; nil for all goals.
    public var goalName: String?
    /// What a spike or drop measures; nil (also in files written before 1.2) means visits.
    public var metric: Metric?

    /// `metric` where it applies: the other kinds are about visits or conversions.
    public var measuredMetric: Metric {
        kind.percent != nil ? metric ?? .visits : .visits
    }

    public init(
        id: UUID = UUID(), profileID: UUID, siteID: Int?, kind: Kind, lastFiredDay: String? = nil, goalName: String? = nil,
        metric: Metric? = nil
    ) {
        self.id = id
        self.profileID = profileID
        self.siteID = siteID
        self.kind = kind
        self.lastFiredDay = lastFiredDay
        self.goalName = goalName
        self.metric = metric
    }
}

/// The conversions a goal rule has already seen on a day, so that only new ones are reported.
public struct GoalAlertState: Codable, Sendable, Equatable {
    public let dayKey: String
    public let count: Int

    public init(dayKey: String, count: Int) {
        self.dayKey = dayKey
        self.count = count
    }
}

/// The websites a new-referrer rule has seen, so that each is announced once. A rule without one has not run yet.
public struct ReferrerAlertState: Codable, Sendable, Equatable {
    /// Lower-cased labels, each once, the one seen last at the end.
    public var known: [String]
    /// Websites first seen with too few visits to announce, with the site's day (`yyyy-MM-dd`) they were first seen
    /// on. While that day lasts they can still be announced; after it they are known. nil for none, and in files
    /// written before the field existed.
    public var pending: [String: String]?

    public init(known: [String], pending: [String: String]? = nil) {
        self.known = known
        self.pending = pending
    }
}

/// A notification to post, built on the device from a firing rule.
public struct AlertNotification: Sendable, Equatable {
    public let identifier: String
    public let title: String
    public let body: String
    public let deepLinkURL: URL
}

/// Reads and writes alert rules, the cached daily history and the weekly summary's settings in the App
/// Group container.
public struct AlertStore: Sendable {
    private let containerURL: URL

    /// Held for every load-change-save of the rules and of the weekly summary, by whichever store (settings screen, refresher).
    private static let lock = NSRecursiveLock()

    public init(containerURL: URL) {
        self.containerURL = containerURL
    }

    private var rulesURL: URL { containerURL.appendingPathComponent("alerts.json") }
    private var damagedRulesURL: URL { containerURL.appendingPathComponent("alerts-unreadable.json") }

    /// The rules this version can read; one it cannot read does not hide the others.
    public func loadRules() -> [AlertRule] {
        (try? readEntries())?.compactMap(\.rule) ?? []
    }

    /// Replaces the rules. Entries of the file that this version cannot read are kept, and a file that
    /// cannot be read at all is never lost: a read error throws, a damaged file is copied aside first.
    /// To change the stored rules use `updateRules`, which can't overwrite someone else's change.
    public func saveRules(_ rules: [AlertRule]) throws {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        let existing: [Entry]
        do {
            existing = try readEntries()
        } catch is DamagedFile {
            try? FileManager.default.removeItem(at: damagedRulesURL)
            try FileManager.default.copyItem(at: rulesURL, to: damagedRulesURL)
            existing = []
        }
        try write(rules.map { try Entry(rule: $0) } + existing.filter { $0.rule == nil })
        // The goal and referrer states of deleted rules go with them.
        let kept = Set(rules.map(\.id))
        for case let id? in existing.map(\.rule?.id) where !kept.contains(id) {
            try? FileManager.default.removeItem(at: goalStateURL(ruleID: id))
            try? FileManager.default.removeItem(at: referrerStateURL(ruleID: id))
        }
    }

    /// Loads the rules, applies `change` and saves them if they changed, as one step. Throws without
    /// calling `change` when the file cannot be read.
    public func updateRules(_ change: (inout [AlertRule]) throws -> Void) throws {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        let before: [AlertRule]
        do {
            before = try readEntries().compactMap(\.rule)
        } catch is DamagedFile {
            before = []
        }
        var rules = before
        try change(&rules)
        if rules != before {
            try saveRules(rules)
        }
    }

    /// One element of `alerts.json`; `rule` is nil when this version cannot read it.
    private struct Entry {
        let data: Data
        let rule: AlertRule?
        let profileID: String?

        init(rule: AlertRule) throws {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            data = try encoder.encode(rule)
            self.rule = rule
            profileID = rule.profileID.uuidString
        }

        init(json: Any) throws {
            data = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys, .fragmentsAllowed])
            rule = try? JSONDecoder().decode(AlertRule.self, from: data)
            profileID = (json as? [String: Any])?["profileID"] as? String
        }
    }

    /// `alerts.json` was read but is not a list.
    private struct DamagedFile: Error {}

    private func readEntries() throws -> [Entry] {
        let data: Data
        do {
            data = try Data(contentsOf: rulesURL)
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
        guard let list = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { throw DamagedFile() }
        return try list.map { try Entry(json: $0) }
    }

    private func write(_ entries: [Entry]) throws {
        try FileManager.default.createDirectory(at: containerURL, withIntermediateDirectories: true)
        let data = Data("[".utf8) + Data(entries.map(\.data).joined(separator: Data(",".utf8))) + Data("]".utf8)
        try data.write(to: rulesURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    // MARK: - Goal state

    private func goalStateURL(ruleID: UUID) -> URL {
        containerURL.appendingPathComponent("alert-goal-\(ruleID.uuidString).json")
    }

    public func loadGoalState(ruleID: UUID) -> GoalAlertState? {
        guard let data = try? Data(contentsOf: goalStateURL(ruleID: ruleID)) else { return nil }
        return try? JSONDecoder().decode(GoalAlertState.self, from: data)
    }

    public func saveGoalState(_ state: GoalAlertState, ruleID: UUID) throws {
        try FileManager.default.createDirectory(at: containerURL, withIntermediateDirectories: true)
        try JSONEncoder().encode(state).write(
            to: goalStateURL(ruleID: ruleID),
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
    }

    // MARK: - Referrer state

    private func referrerStateURL(ruleID: UUID) -> URL {
        containerURL.appendingPathComponent("alert-referrers-\(ruleID.uuidString).json")
    }

    /// nil when the rule has not run yet, or its file can't be read: the next run learns again.
    public func loadReferrerState(ruleID: UUID) -> ReferrerAlertState? {
        guard let data = try? Data(contentsOf: referrerStateURL(ruleID: ruleID)) else { return nil }
        return try? JSONDecoder().decode(ReferrerAlertState.self, from: data)
    }

    public func saveReferrerState(_ state: ReferrerAlertState, ruleID: UUID) throws {
        try FileManager.default.createDirectory(at: containerURL, withIntermediateDirectories: true)
        try JSONEncoder().encode(state).write(
            to: referrerStateURL(ruleID: ruleID),
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
    }

    // MARK: - Weekly summary

    private var digestURL: URL { containerURL.appendingPathComponent("digest.json") }

    /// The weekly summary's settings; off when there are none or they are unreadable.
    public func loadDigest() -> DigestSettings {
        (try? readDigest()) ?? DigestSettings()
    }

    /// Loads the settings, applies `change` and saves them if they changed, as one step. Throws without
    /// calling `change` when the file exists but cannot be read; a damaged one is replaced.
    public func updateDigest(_ change: (inout DigestSettings) throws -> Void) throws {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        let before = try readDigest()
        var settings = before
        try change(&settings)
        guard settings != before else { return }
        try FileManager.default.createDirectory(at: containerURL, withIntermediateDirectories: true)
        try JSONEncoder().encode(settings).write(
            to: digestURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
    }

    private func readDigest() throws -> DigestSettings {
        let data: Data
        do {
            data = try Data(contentsOf: digestURL)
        } catch CocoaError.fileReadNoSuchFile {
            return DigestSettings()
        }
        return (try? JSONDecoder().decode(DigestSettings.self, from: data)) ?? DigestSettings()
    }

    // MARK: - Run state

    /// What a background run leaves for the next one. Optional fields only; losing it does no harm.
    struct RunState: Codable, Equatable {
        /// Requests (`BackgroundRefresher.Request.key`) that got no answer in time, most urgent first.
        var skipped: [String]?
        /// Device day on which the site list was last asked for.
        var siteListDay: String?
        /// Device day since when the cached site list counts as up to date; nil in files written by 1.0.
        var siteListAnsweredDay: String?
    }

    private func runStateURL(profileID: UUID) -> URL {
        containerURL.appendingPathComponent("alert-run-\(profileID.uuidString).json")
    }

    func loadRunState(profileID: UUID) -> RunState {
        guard let data = try? Data(contentsOf: runStateURL(profileID: profileID)) else { return RunState() }
        return (try? JSONDecoder().decode(RunState.self, from: data)) ?? RunState()
    }

    func saveRunState(_ state: RunState, profileID: UUID) throws {
        try FileManager.default.createDirectory(at: containerURL, withIntermediateDirectories: true)
        try JSONEncoder().encode(state).write(
            to: runStateURL(profileID: profileID),
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
    }

    // MARK: - History

    /// Daily visits or revenue (`period=day&date=last31`) fetched once per day per site. Revenue is in whole
    /// currency units and takes the place of the points' `visits`.
    public struct History: Codable, Sendable, Equatable {
        public let dayKey: String
        public let points: [SparklinePoint]
        /// How many days were asked for; nil in files written by 1.0, which asked for 15.
        public let days: Int?

        public init(dayKey: String, points: [SparklinePoint], days: Int? = nil) {
            self.dayKey = dayKey
            self.points = points
            self.days = days
        }
    }

    private func historyURL(profileID: UUID, siteID: Int, metric: SiteMetric) -> URL {
        let suffix = metric == .visits ? "" : "-\(metric.rawValue)"
        return containerURL.appendingPathComponent("alert-history-\(profileID.uuidString)-\(siteID)\(suffix).json")
    }

    public func loadHistory(profileID: UUID, siteID: Int, metric: SiteMetric = .visits) -> History? {
        guard let data = try? Data(contentsOf: historyURL(profileID: profileID, siteID: siteID, metric: metric)) else { return nil }
        return try? JSONDecoder().decode(History.self, from: data)
    }

    public func saveHistory(_ history: History, profileID: UUID, siteID: Int, metric: SiteMetric = .visits) throws {
        try FileManager.default.createDirectory(at: containerURL, withIntermediateDirectories: true)
        try JSONEncoder().encode(history).write(
            to: historyURL(profileID: profileID, siteID: siteID, metric: metric),
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
    }

    /// Removes the rules, goal and referrer states, cached history and weekly summary state of a profile (when the server is deleted).
    public func removeAll(for profileID: UUID) throws {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        removeHistory(for: profileID)
        try? updateDigest { $0.remove(profileID: profileID) }

        let entries: [Entry]
        do {
            entries = try readEntries()
        } catch is DamagedFile {
            return
        }
        let kept = entries.filter { $0.profileID != profileID.uuidString }
        guard kept.count < entries.count else { return }
        try write(kept)
    }

    /// Removes what was counted for a profile's rules, whose server has another address now. The rules stay.
    public func removeHistory(for profileID: UUID) {
        let prefix = "alert-history-\(profileID.uuidString)-"
        let files = (try? FileManager.default.contentsOfDirectory(atPath: containerURL.path)) ?? []
        let outdated = files.filter { $0.hasPrefix(prefix) }.map(containerURL.appendingPathComponent)
            + loadRules().filter { $0.profileID == profileID }.flatMap { [goalStateURL(ruleID: $0.id), referrerStateURL(ruleID: $0.id)] }
            + [runStateURL(profileID: profileID)]
        for url in outdated {
            try? FileManager.default.removeItem(at: url)
        }
    }
}
