import Foundation
import UjelangCore

/// Navigation destination for drilling into a specific Matomo site dashboard.
struct SiteDestination: Hashable, Sendable {
    let profileID: UUID
    let site: MatomoSite
}

/// One screen of the navigation path: only which site and which report, never rows, visits or visitors.
/// `ScreenModels` has the data.
enum AppRoute: Hashable, Sendable {
    case site(SiteDestination)
    /// A report of the app's catalog, or one the site's server describes.
    case report(SiteDestination, descriptorID: String)
    /// The full list behind one of the dashboard's own cards.
    case topList(SiteDestination, TopList)
    case goals(SiteDestination)
    case ecommerce(SiteDestination)
    case visitorLog(SiteDestination)
    /// "Best Times": the hours of the week, always for the last 28 days.
    case bestTimes(SiteDestination)
    /// "Page Speed": load times for the dashboard's range and segment.
    case pageSpeed(SiteDestination)
    /// "Map": the countries of the dashboard's range and segment, and of the last 30 minutes.
    case visitorMap(SiteDestination)

    var destination: SiteDestination {
        switch self {
        case let .site(destination), let .report(destination, _), let .topList(destination, _),
             let .goals(destination), let .ecommerce(destination), let .visitorLog(destination),
             let .bestTimes(destination), let .pageSpeed(destination), let .visitorMap(destination):
            destination
        }
    }
}

extension [AppRoute] {
    /// Where the site on screen stands; the routes after it are its reports.
    var selectedSiteIndex: Int? {
        lastIndex { if case .site = $0 { true } else { false } }
    }
}
