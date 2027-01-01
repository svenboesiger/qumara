import Foundation

/// Answer to "how many visits did a site have?" for Siri and Shortcuts (M5.3): the value the action
/// returns plus a spoken/shown dialog. Built from the same caches and fetches the widgets use.
public struct SiteVisitsAnswer: Sendable, Equatable {
    public enum Status: Sendable, Equatable {
        case live
        case stale
        case demo
        case needsData(WidgetNoDataReason)
        case siteNotFound
    }

    public let profileID: UUID
    public let siteID: Int
    public let siteName: String
    public let period: WidgetPeriod
    public let visits: Int
    public let delta: TrendDelta
    public let fetchedAt: Date?
    public let status: Status

    public init(
        profileID: UUID,
        siteID: Int,
        siteName: String,
        period: WidgetPeriod,
        visits: Int,
        delta: TrendDelta,
        fetchedAt: Date?,
        status: Status
    ) {
        self.profileID = profileID
        self.siteID = siteID
        self.siteName = siteName
        self.period = period
        self.visits = visits
        self.delta = delta
        self.fetchedAt = fetchedAt
        self.status = status
    }

    /// The number the Shortcuts action returns; nil when there is nothing to report.
    public var value: Int? {
        switch status {
        case .live, .stale, .demo: visits
        case .needsData, .siteNotFound: nil
        }
    }

    public var deepLinkURL: URL {
        DeepLinkRoute.site(profileID: profileID, siteID: siteID).url
    }

    /// One or two sentences for Siri to speak and Shortcuts to show.
    public func dialog(locale: Locale = .autoupdatingCurrent, timeZone: TimeZone = .autoupdatingCurrent) -> String {
        switch status {
        case let .needsData(reason):
            return Self.message(for: reason)
        case .siteNotFound:
            return String(localized: "\(siteName) is no longer available on this server.", bundle: .module)
        case .live, .stale, .demo:
            break
        }
        let number = MetricFormatter.integer(visits, locale: locale)
        let change = delta.accessibilityText
        let sentence = switch period {
        case .day: String(localized: "Visits to \(siteName) today: \(number), \(change).", bundle: .module)
        case .week: String(localized: "Visits to \(siteName) this week: \(number), \(change).", bundle: .module)
        case .month: String(localized: "Visits to \(siteName) this month: \(number), \(change).", bundle: .module)
        case .last7: String(localized: "Visits to \(siteName) in the last 7 days: \(number), \(change).", bundle: .module)
        case .last30: String(localized: "Visits to \(siteName) in the last 30 days: \(number), \(change).", bundle: .module)
        }
        switch status {
        case .demo:
            return String(localized: "Demo data.", bundle: .module) + " " + sentence
        case .stale:
            guard let fetchedAt else { return sentence }
            let time = fetchedAt.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, timeZone: timeZone))
            return sentence + " " + String(localized: "These numbers are from \(time); Qumara couldn't reach your server.", bundle: .module)
        default:
            return sentence
        }
    }

    public static func message(for reason: WidgetNoDataReason) -> String {
        switch reason {
        case .missingToken:
            String(localized: "Qumara has no token for this server. Open Qumara to sign in again.", bundle: .module)
        // Visits are always offered: `.unavailable` is only for the live widget, `.noTarget` for the target widget.
        case .unreachable, .unavailable, .noTarget:
            String(localized: "Qumara couldn't reach your Matomo server. Try again later.", bundle: .module)
        case .noSites:
            String(localized: "This server has no sites for your token.", bundle: .module)
        }
    }
}
