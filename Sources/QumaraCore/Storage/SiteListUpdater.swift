import Foundation

/// When the cached site list is asked for again, and how the answer goes into it. The background pass and the
/// app share this, and the age they keep.
public struct SiteListUpdater: Sendable {
    private let snapshotCache: SnapshotCache
    private let alertStore: AlertStore
    private let calendar: Calendar

    public init(snapshotCache: SnapshotCache, alertStore: AlertStore, calendar: Calendar = .current) {
        self.snapshotCache = snapshotCache
        self.alertStore = alertStore
        self.calendar = Self.gregorian(calendar)
    }

    /// `true` when the cached list doesn't say of every site whether it is a shop (written before 1.2, or from
    /// the overview), or when it is a week old: a site can become a shop.
    public func needsShopFlags(profileID: UUID, now: Date) -> Bool {
        let cached = snapshotCache.loadSites(for: profileID)
        let isIncomplete = cached.isEmpty || cached.contains { $0.isEcommerce == nil }
        let before = alertStore.loadRunState(profileID: profileID)
        var runState = before
        let isOld = Self.isOld(isIncomplete: isIncomplete, runState: &runState, now: now, calendar: calendar)
        if runState != before {
            try? alertStore.saveRunState(runState, profileID: profileID)
        }
        return isIncomplete || isOld
    }

    /// Puts an answer into the cached list and starts its week.
    public func save(_ listed: [MatomoSite], profileID: UUID, now: Date) throws {
        guard !listed.isEmpty else { return }
        try snapshotCache.saveSites(Self.merge(listed, into: snapshotCache.loadSites(for: profileID)), for: profileID)
        var runState = alertStore.loadRunState(profileID: profileID)
        let today = AlertEvaluator.dayKey(now, calendar: calendar)
        runState.siteListDay = today
        runState.siteListAnsweredDay = today
        try alertStore.saveRunState(runState, profileID: profileID)
    }

    /// Whether the list is a week old. The week of a complete list whose age isn't known starts now.
    static func isOld(isIncomplete: Bool, runState: inout AlertStore.RunState, now: Date, calendar: Calendar) -> Bool {
        let today = AlertEvaluator.dayKey(now, calendar: calendar)
        if !isIncomplete, runState.siteListAnsweredDay == nil {
            runState.siteListAnsweredDay = today
        }
        // Day keys sort by time. A day in the future means that the clock was set back.
        let weekAgo = AlertEvaluator.dayKey(calendar.date(byAdding: .day, value: -7, to: now) ?? now, calendar: calendar)
        return runState.siteListAnsweredDay.map { $0 <= weekAgo || $0 > today } ?? true
    }

    /// The cached order (by visits) stays, the listed values win: a site's zone can change in Matomo.
    static func merge(_ listed: [MatomoSite], into cached: [MatomoSite]) -> [MatomoSite] {
        let byID = Dictionary(listed.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let known = Set(cached.map(\.id))
        return cached.map { byID[$0.id]?.filled(from: $0) ?? $0 } + listed.filter { !known.contains($0.id) }
    }

    /// The device's time zone in Matomo's calendar; the device may show Buddhist or Japanese years.
    static func gregorian(_ calendar: Calendar) -> Calendar {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        return gregorian
    }
}
