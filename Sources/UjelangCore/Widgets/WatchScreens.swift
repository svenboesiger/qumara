import Foundation

/// Why the Watch has no fresh numbers. It says so in plain words.
public enum WatchProblem: Sendable, Equatable {
    /// The server refused the token, or there is none. Only the iPhone can change that.
    case token
    /// The token can't see this site: deleted, or its permission is gone.
    case site
    /// The token can't see any site.
    case noSites
    /// The server didn't answer, or not usefully.
    case connection
}

/// The Watch's list: all favourites, then the busiest of the other sites.
public struct WatchSitesContent: Sendable, Equatable {
    /// How many sites are listed besides the favourites.
    public static let otherSitesLimit = 10

    public let profileID: UUID
    public let favourites: [SiteOverviewItem]
    public let others: [SiteOverviewItem]
    public let fetchedAt: Date
    public let isDemo: Bool
    public let problem: WatchProblem?

    /// - Parameter entry: with all sites of the server, busiest first.
    public init(entry: TopSitesWidgetEntryData, favourites: [Int], problem: WatchProblem?) {
        let chosen = Set(favourites)
        profileID = entry.profileID
        self.favourites = entry.sites.filter { chosen.contains($0.id) }
        others = Array(entry.sites.filter { !chosen.contains($0.id) }.prefix(Self.otherSitesLimit))
        fetchedAt = entry.fetchedAt
        isDemo = entry.isDemo
        self.problem = problem ?? (entry.sites.isEmpty && entry.status.noDataReason == nil ? .noSites : nil)
    }

    public var hasSites: Bool { !favourites.isEmpty || !others.isEmpty }

    /// Whether the numbers are too old to stand without their time. Without numbers there is none.
    public func showsTime(now: Date, calendar: Calendar = .current) -> Bool {
        hasSites && !isDemo && (problem != nil || isOld(fetchedAt, now: now, calendar: calendar))
    }
}

/// The Watch's screen of one site.
public struct WatchSiteContent: Sendable, Equatable {
    public let site: SiteWidgetEntryData
    /// Visitors in the last 30 minutes; `nil` when the server doesn't offer them or there is no number.
    public let live: LiveWidgetEntryData?
    public let problem: WatchProblem?

    public init(site: SiteWidgetEntryData, live: LiveWidgetEntryData?, problem: WatchProblem?) {
        self.site = site
        self.live = live.flatMap { $0.status.noDataReason == nil ? $0 : nil }
        self.problem = problem
    }

    public var hasNumbers: Bool { site.status.noDataReason == nil }

    /// Whether the numbers are too old to stand without their time. Without numbers there is none.
    public func showsTime(now: Date, calendar: Calendar = .current) -> Bool {
        hasNumbers && !site.isDemo && (problem != nil || isOld(site.fetchedAt, now: now, calendar: calendar))
    }

    /// The same for the live counter, which is asked for on its own.
    public func showsLiveTime(now: Date, calendar: Calendar = .current) -> Bool {
        guard let live, !live.isDemo else { return false }
        return live.isStale || isOld(live.fetchedAt, now: now, calendar: calendar)
    }
}

/// The same limits as in the widgets: five minutes, and never from another day.
private func isOld(_ fetchedAt: Date, now: Date, calendar: Calendar) -> Bool {
    !(0 ..< WidgetDataLoader.defaultFreshnessWindow).contains(now.timeIntervalSince(fetchedAt))
        || !calendar.isDate(fetchedAt, inSameDayAs: now)
}

/// Remembers when a screen last asked its server, whatever the answer was: opening it again and again, or a server that
/// doesn't answer, must not lead to more requests.
public struct WatchRefreshLimit<Key: Hashable & Sendable>: Sendable {
    private var asked: [Key: Date] = [:]

    public init() {}

    /// `true`: ask now.
    public mutating func mayAsk(_ key: Key, every interval: TimeInterval, now: Date) -> Bool {
        if let last = asked[key], (0 ..< interval).contains(now.timeIntervalSince(last)) { return false }
        asked[key] = now
        return true
    }

    /// For other servers or tokens.
    public mutating func reset() {
        asked = [:]
    }
}

/// A site a complication can be set to.
public struct WatchSiteChoice: Sendable, Equatable {
    public let profileID: UUID
    public let siteID: Int
    public let siteName: String
    /// Only when there are several.
    public let serverName: String?
}

extension SiteWidgetEntryData {
    /// Where a tap on a complication leads: without a number, too, to the site it was set to, whose screen loads it and
    /// says what is wrong. `deepLinkURL` is the overview then, as on the iPhone.
    public func watchURL(pinnedProfileID: UUID?, pinnedSiteID: Int?) -> URL {
        guard status.noDataReason != nil, let pinnedSiteID, pinnedProfileID == profileID else { return deepLinkURL }
        return DeepLinkRoute.site(profileID: profileID, siteID: pinnedSiteID).url
    }
}
