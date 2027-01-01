import Foundation

/// What a widget's refresh button reloads (M5.2). Carried through `RefreshWidgetIntent` as one string
/// parameter so the intent stays small and stable.
public enum WidgetRefreshTarget: Equatable, Sendable {
    case site(profileID: UUID, siteID: Int?, includeTopPages: Bool)
    case topSites(profileID: UUID, period: WidgetPeriod)
    case goals(profileID: UUID, siteID: Int)
    case live(profileID: UUID, siteID: Int)
    case target(profileID: UUID, siteID: Int)

    /// Compact form for an intent parameter, for example `site|<uuid>|7|1` or `top|<uuid>|week`.
    public var parameters: String {
        switch self {
        case let .site(profileID, siteID, includeTopPages):
            "site|\(profileID.uuidString)|\(siteID.map(String.init) ?? "-")|\(includeTopPages ? 1 : 0)"
        case let .topSites(profileID, period):
            "top|\(profileID.uuidString)|\(period.rawValue)"
        case let .goals(profileID, siteID):
            "goals|\(profileID.uuidString)|\(siteID)"
        case let .live(profileID, siteID):
            "live|\(profileID.uuidString)|\(siteID)"
        case let .target(profileID, siteID):
            "target|\(profileID.uuidString)|\(siteID)"
        }
    }

    public init?(parameters: String) {
        let parts = parameters.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 3, let profileID = UUID(uuidString: parts[1]) else { return nil }
        switch parts[0] {
        case "site" where parts.count == 4:
            let siteID = parts[2] == "-" ? nil : Int(parts[2])
            if parts[2] != "-", siteID == nil { return nil }
            self = .site(profileID: profileID, siteID: siteID, includeTopPages: parts[3] == "1")
        case "top" where parts.count == 3:
            guard let period = WidgetPeriod(rawValue: parts[2]) else { return nil }
            self = .topSites(profileID: profileID, period: period)
        case "goals" where parts.count == 3:
            guard let siteID = Int(parts[2]) else { return nil }
            self = .goals(profileID: profileID, siteID: siteID)
        case "live" where parts.count == 3:
            guard let siteID = Int(parts[2]) else { return nil }
            self = .live(profileID: profileID, siteID: siteID)
        case "target" where parts.count == 3:
            guard let siteID = Int(parts[2]) else { return nil }
            self = .target(profileID: profileID, siteID: siteID)
        default:
            return nil
        }
    }
}

/// The entry a refresh produced.
public enum WidgetRefreshResult: Sendable, Equatable {
    case site(SiteWidgetEntryData)
    case topSites(TopSitesWidgetEntryData)
    case goals(GoalsWidgetEntryData)
    case live(LiveWidgetEntryData)
    case target(TargetWidgetEntryData)
}

extension WidgetDataLoader {
    /// Fetches fresh numbers for one widget, ignoring a fresh cache, and stores them so the timeline that
    /// WidgetKit requests afterwards is served from the cache. Demo targets never touch the network.
    @discardableResult
    public func refresh(_ target: WidgetRefreshTarget, now: Date = Date()) async -> WidgetRefreshResult {
        switch target {
        case let .site(profileID, siteID, includeTopPages):
            .site(await loadSiteEntry(
                pinnedProfileID: profileID,
                pinnedSiteID: siteID,
                includeTopPages: includeTopPages,
                policy: .forceNetwork,
                now: now
            ))
        case let .topSites(profileID, period):
            .topSites(await loadTopSitesEntry(
                pinnedProfileID: profileID,
                periodOverride: period,
                policy: .forceNetwork,
                now: now
            ))
        case let .goals(profileID, siteID):
            .goals(await loadGoalsEntry(
                pinnedProfileID: profileID, pinnedSiteID: siteID, policy: .forceNetwork, now: now
            ))
        case let .live(profileID, siteID):
            .live(await loadLiveEntry(
                pinnedProfileID: profileID, pinnedSiteID: siteID, policy: .forceNetwork, now: now
            ))
        case let .target(profileID, siteID):
            .target(await loadTargetEntry(
                pinnedProfileID: profileID, pinnedSiteID: siteID, policy: .forceNetwork, now: now
            ))
        }
    }
}
