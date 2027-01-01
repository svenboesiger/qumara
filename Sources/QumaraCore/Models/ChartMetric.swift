import Foundation

/// The metric the dashboard's trend chart plots. All come from the same `VisitsSummary.get` series,
/// so switching costs no request.
public enum ChartMetric: String, CaseIterable, Codable, Sendable {
    case visits
    case uniqueVisitors
    case actions
    case bounceRate
    case avgTime

    public func value(of point: SparklinePoint) -> Double? {
        switch self {
        case .visits: Double(point.visits)
        case .uniqueVisitors: point.uniqueVisitors.map(Double.init)
        case .actions: point.actions.map(Double.init)
        case .bounceRate: point.bounceRate
        case .avgTime: point.avgTimeOnSiteSeconds.map(Double.init)
        }
    }

    public func value(of summary: VisitsSummary) -> Double? {
        switch self {
        case .visits: Double(summary.visits)
        case .uniqueVisitors: summary.uniqueVisitors.map(Double.init)
        case .actions: summary.actions.map(Double.init)
        case .bounceRate: summary.bounceRate?.numericValue
        case .avgTime: summary.avgTimeOnSiteSeconds.map(Double.init)
        }
    }

    /// `true` when bucket values add up to the period total (visits, actions). Unique visitors do not:
    /// the same person counts once per day but once per range.
    public var isAdditive: Bool {
        switch self {
        case .visits, .actions: true
        case .uniqueVisitors, .bounceRate, .avgTime: false
        }
    }

    /// `false` for bounce rate, where a rise is bad news.
    public var higherIsBetter: Bool {
        self != .bounceRate
    }

    public var title: String {
        switch self {
        case .visits: String(localized: "Visits", bundle: .module)
        case .uniqueVisitors: String(localized: "Unique Visitors", bundle: .module)
        case .actions: String(localized: "Actions", bundle: .module)
        case .bounceRate: String(localized: "Bounce Rate", bundle: .module)
        case .avgTime: String(localized: "Avg. Time on Site", bundle: .module)
        }
    }

    /// Upper-case name in the trend card's kicker.
    public var kickerTitle: String {
        switch self {
        case .visits: String(localized: "VISITS", bundle: .module)
        case .uniqueVisitors: String(localized: "UNIQUE VISITORS", bundle: .module)
        case .actions: String(localized: "ACTIONS", bundle: .module)
        case .bounceRate: String(localized: "BOUNCE RATE", bundle: .module)
        case .avgTime: String(localized: "AVG. TIME", bundle: .module)
        }
    }

    public func format(_ value: Double, locale: Locale = .autoupdatingCurrent) -> String {
        switch self {
        case .visits, .uniqueVisitors, .actions:
            MetricFormatter.integer(Int(value.rounded()), locale: locale)
        case .bounceRate:
            MetricFormatter.percent(value, locale: locale)
        case .avgTime:
            MetricFormatter.duration(seconds: Int(value.rounded()), locale: locale)
        }
    }

    /// Visits, plus every metric with at least one reported value in `points`
    /// (`nb_uniq_visitors` is missing for some period types).
    public static func available(in points: [SparklinePoint]) -> [ChartMetric] {
        allCases.filter { metric in
            metric == .visits || points.contains { metric.value(of: $0) != nil }
        }
    }
}
