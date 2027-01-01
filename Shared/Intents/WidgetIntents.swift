import AppIntents
import Foundation
import UjelangCore

/// Widget-level period selector allowing users to follow the app's Settings default or override per widget.
enum TopSitesPeriodAppEnum: String, AppEnum, Sendable {
    case appDefault
    case day
    case week
    case month
    // Appended: existing raw values stay stable for widgets already placed.
    case last7
    case last30

    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "Period")
    }

    static var caseDisplayRepresentations: [TopSitesPeriodAppEnum: DisplayRepresentation] {
        [
            .appDefault: DisplayRepresentation(title: "App Setting"),
            .day: DisplayRepresentation(title: "1 Day"),
            .week: DisplayRepresentation(title: "1 Week"),
            .month: DisplayRepresentation(title: "1 Month"),
            .last7: DisplayRepresentation(title: "Last 7 Days"),
            .last30: DisplayRepresentation(title: "Last 30 Days"),
        ]
    }

    var widgetPeriodOverride: WidgetPeriod? {
        switch self {
        case .appDefault: nil
        case .day: .day
        case .week: .week
        case .month: .month
        case .last7: .last7
        case .last30: .last30
        }
    }
}

/// Which sites the Top Sites widget ranks.
enum TopSitesScopeAppEnum: String, AppEnum, Sendable {
    case all
    case favourites

    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "Sites")
    }

    static var caseDisplayRepresentations: [TopSitesScopeAppEnum: DisplayRepresentation] {
        [
            .all: DisplayRepresentation(title: "All sites"),
            .favourites: DisplayRepresentation(title: "Favourites"),
        ]
    }

    var topSitesScope: TopSitesScope {
        switch self {
        case .all: .all
        case .favourites: .favourites
        }
    }
}

/// What the site widget shows in large type.
enum SiteMetricAppEnum: String, AppEnum, Sendable {
    case visits
    case revenue

    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "Metric")
    }

    static var caseDisplayRepresentations: [SiteMetricAppEnum: DisplayRepresentation] {
        [
            .visits: DisplayRepresentation(title: "Visits"),
            .revenue: DisplayRepresentation(title: "Revenue"),
        ]
    }

    var siteMetric: SiteMetric {
        switch self {
        case .visits: .visits
        case .revenue: .revenue
        }
    }
}

/// Widget configuration intent for pinning a single Matomo site (or following global state when unset).
struct SelectSiteIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource { "Select Site" }
    static var description: IntentDescription {
        IntentDescription("Choose a Matomo site to display, or leave unset to follow the active server.")
    }

    @Parameter(title: "Site")
    var site: SiteWidgetEntity?

    // Appended in 1.2: widgets already placed don't have it and get the default.
    @Parameter(title: "Metric", default: .visits)
    var metric: SiteMetricAppEnum

    /// The medium and large widget (Site KPI & Top Pages) always shows visits, so it doesn't offer the metric.
    static var parameterSummary: some ParameterSummary {
        When(widgetFamily: .oneOf, [.systemMedium, .systemLarge]) {
            Summary {
                \.$site
            }
        } otherwise: {
            Summary {
                \.$site
                \.$metric
            }
        }
    }

    init() {}

    init(site: SiteWidgetEntity?, metric: SiteMetricAppEnum = .visits) {
        self.site = site
        self.metric = metric
    }
}

/// Like `SelectSiteIntent`, for widgets that show one fixed thing: a parameter summary can hide the metric by
/// widget size, but not by widget kind, so they have an intent without it.
struct SelectSiteOnlyIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource { "Select Site" }
    static var description: IntentDescription {
        IntentDescription("Choose a Matomo site to display, or leave unset to follow the active server.")
    }

    @Parameter(title: "Site")
    var site: SiteWidgetEntity?
}

/// Widget configuration intent for pinning a Matomo server profile and optional reporting period override.
struct SelectProfileIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource { "Select Server" }
    static var description: IntentDescription {
        IntentDescription("Choose a Matomo server and period to display, or follow your app settings.")
    }

    @Parameter(title: "Server")
    var profile: ProfileWidgetEntity?

    @Parameter(title: "Period", default: .appDefault)
    var period: TopSitesPeriodAppEnum

    // Appended in 1.2: widgets already placed don't have it and get the default.
    @Parameter(title: "Sites", default: .all)
    var scope: TopSitesScopeAppEnum

    init() {}

    init(
        profile: ProfileWidgetEntity?, period: TopSitesPeriodAppEnum = .appDefault, scope: TopSitesScopeAppEnum = .all
    ) {
        self.profile = profile
        self.period = period
        self.scope = scope
    }
}
