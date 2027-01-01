import Foundation

/// Supported date/period presets for the per-site dashboard.
public enum DatePreset: String, Codable, Sendable, CaseIterable {
    case today
    case yesterday
    case last7
    case last30
    case month
    case year

    /// Matomo `(period, date)` query parameters for summary KPIs and breakdown lists.
    public var summaryQuery: (period: String, date: String) {
        switch self {
        case .today: ("day", "today")
        case .yesterday: ("day", "yesterday")
        case .last7: ("range", "last7")
        case .last30: ("range", "last30")
        case .month: ("month", "today")
        case .year: ("year", "today")
        }
    }

    /// Matomo `(period, date)` query covering the current window plus the equally long window before it
    /// (`last7` → `last14`, `last30` → `last60`). The previous window is `doubled − current`, so Matomo
    /// resolves the dates in the site's own time zone and the device never computes a date.
    /// `nil` for presets compared another way (today/yesterday via the day sparkline; month/year not yet).
    public var doubledRangeQuery: (period: String, date: String)? {
        switch self {
        case .last7: ("range", "last14")
        case .last30: ("range", "last60")
        case .today, .yesterday, .month, .year: nil
        }
    }

    /// Spoken name of the preset for VoiceOver (the picker shows "Yest", "7D", …).
    public var accessibilityTitle: String {
        switch self {
        case .today: String(localized: "Today", bundle: .module)
        case .yesterday: String(localized: "Yesterday", bundle: .module)
        case .last7: String(localized: "Last 7 Days", bundle: .module)
        case .last30: String(localized: "Last 30 Days", bundle: .module)
        case .month: String(localized: "This Month", bundle: .module)
        case .year: String(localized: "This Year", bundle: .module)
        }
    }

    /// Label in the dashboard's preset picker.
    public var shortLabel: String {
        switch self {
        case .today: String(localized: "Today", bundle: .module)
        case .yesterday: String(localized: "Yest", bundle: .module, comment: "Short for Yesterday in the period picker")
        case .last7: String(localized: "7D", bundle: .module, comment: "Last 7 days, period picker")
        case .last30: String(localized: "30D", bundle: .module, comment: "Last 30 days, period picker")
        case .month: String(localized: "Mo", bundle: .module, comment: "This month, period picker")
        case .year: String(localized: "Yr", bundle: .module, comment: "This year, period picker")
        }
    }

    /// Upper-case period label in the dashboard's hero card kicker.
    public var kickerLabel: String {
        switch self {
        case .today: String(localized: "TODAY", bundle: .module)
        case .yesterday: String(localized: "YESTERDAY", bundle: .module)
        case .last7: String(localized: "LAST 7D", bundle: .module)
        case .last30: String(localized: "LAST 30D", bundle: .module)
        case .month: String(localized: "MONTH", bundle: .module)
        case .year: String(localized: "YEAR", bundle: .module)
        }
    }

    /// The window the dashboard's trend chart covers.
    public var windowDescription: String {
        switch self {
        case .today, .yesterday, .last7: String(localized: "Last 7 Days", bundle: .module)
        case .last30, .month: String(localized: "Last 30 Days", bundle: .module)
        case .year: String(localized: "Last 12 Months", bundle: .module)
        }
    }

    /// Matomo `(period, date)` query parameters for the visits trend sparkline.
    public var sparklineQuery: (period: String, date: String) {
        switch self {
        case .today, .yesterday, .last7: ("day", "last7")
        case .last30, .month: ("day", "last30")
        case .year: ("month", "last12")
        }
    }
}

/// Supported periods for the cross-site overview screen and Top Sites widget.
public enum OverviewPeriod: String, Codable, Sendable, CaseIterable {
    case today
    case yesterday
    case last7
    case last30
    case week
    case month

    /// Matomo `(period, date)` query parameters for `MultiSites.getAll`.
    public var matomoQuery: (period: String, date: String) {
        switch self {
        case .today: ("day", "today")
        case .yesterday: ("day", "yesterday")
        case .last7: ("range", "last7")
        case .last30: ("range", "last30")
        case .week: ("week", "today")
        case .month: ("month", "today")
        }
    }

    /// Matomo `(period, date)` query covering the current rolling window plus the one before it
    /// (`last7` → `last14`, `last30` → `last60`); the prior window is `doubled − current`, evaluated by
    /// Matomo in each site's own time zone. Standard periods return `nil`: `MultiSites.getAll` with
    /// `enhanced=1` reports `previous_nb_visits` for them natively.
    public var doubledRangeQuery: (period: String, date: String)? {
        switch self {
        case .last7: ("range", "last14")
        case .last30: ("range", "last60")
        case .today, .yesterday, .week, .month: nil
        }
    }

    public var shortLabel: String {
        switch self {
        case .today: String(localized: "Today", bundle: .module)
        case .yesterday: String(localized: "Yest", bundle: .module)
        case .last7: String(localized: "7D", bundle: .module)
        case .last30: String(localized: "30D", bundle: .module)
        case .week: String(localized: "Wk", bundle: .module)
        case .month: String(localized: "Mo", bundle: .module)
        }
    }

    public var kickerLabel: String {
        switch self {
        case .today: String(localized: "TODAY", bundle: .module)
        case .yesterday: String(localized: "YESTERDAY", bundle: .module)
        case .last7: String(localized: "LAST 7 DAYS", bundle: .module)
        case .last30: String(localized: "LAST 30 DAYS", bundle: .module)
        case .week: String(localized: "THIS WEEK", bundle: .module)
        case .month: String(localized: "THIS MONTH", bundle: .module)
        }
    }

    public var accessibilityTitle: String {
        switch self {
        case .today: String(localized: "Today", bundle: .module)
        case .yesterday: String(localized: "Yesterday", bundle: .module)
        case .last7: String(localized: "Last 7 Days", bundle: .module)
        case .last30: String(localized: "Last 30 Days", bundle: .module)
        case .week: String(localized: "This Week", bundle: .module)
        case .month: String(localized: "This Month", bundle: .module)
        }
    }
}

/// Selectable reporting period for the Top Sites widget (shared app default and Edit Widget override).
public enum WidgetPeriod: String, Codable, Sendable, CaseIterable, Hashable {
    case day
    case week
    case month
    // Appended after the original three: raw values are stored in placed widgets and settings.
    case last7
    case last30

    public var overviewPeriod: OverviewPeriod {
        switch self {
        case .day: .today
        case .week: .week
        case .month: .month
        case .last7: .last7
        case .last30: .last30
        }
    }

    public var displayTitle: String {
        switch self {
        case .day: String(localized: "1 Day", bundle: .module)
        case .week: String(localized: "1 Week", bundle: .module)
        case .month: String(localized: "1 Month", bundle: .module)
        case .last7: String(localized: "Last 7 Days", bundle: .module)
        case .last30: String(localized: "Last 30 Days", bundle: .module)
        }
    }

    public var shortBadge: String {
        switch self {
        case .day: String(localized: "1D", bundle: .module)
        case .week: String(localized: "1W", bundle: .module)
        case .month: String(localized: "1M", bundle: .module)
        case .last7: String(localized: "7D", bundle: .module)
        case .last30: String(localized: "30D", bundle: .module)
        }
    }

    public var mediumHeaderLabel: String {
        switch self {
        case .day: String(localized: "TODAY", bundle: .module)
        case .week: String(localized: "1 WEEK", bundle: .module)
        case .month: String(localized: "1 MONTH", bundle: .module)
        case .last7: String(localized: "LAST 7 DAYS", bundle: .module)
        case .last30: String(localized: "LAST 30 DAYS", bundle: .module)
        }
    }
}
