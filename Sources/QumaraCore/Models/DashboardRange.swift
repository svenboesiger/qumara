import Foundation

/// A calendar day with no time zone. Created from the user's local calendar; all arithmetic runs on a
/// fixed UTC Gregorian calendar, so adding days never crosses a daylight-saving or zone boundary.
public struct DayStamp: Codable, Sendable, Hashable, Comparable {
    public let year: Int
    public let month: Int
    public let day: Int

    public init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    /// The calendar day of `date` in `calendar` (the user's time zone by default).
    public init(date: Date, calendar: Calendar = .current) {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        self.init(year: components.year ?? 1970, month: components.month ?? 1, day: components.day ?? 1)
    }

    /// Parses "yyyy-MM-dd"; `nil` for anything else, including days that do not exist.
    public init?(matomoString: String) {
        let parts = matomoString.split(separator: "-").map { Int($0) }
        guard parts.count == 3, let year = parts[0], let month = parts[1], let day = parts[2] else {
            return nil
        }
        let candidate = DayStamp(year: year, month: month, day: day)
        guard let date = candidate.utcDate, DayStamp(date: date, calendar: Self.utcCalendar) == candidate else {
            return nil
        }
        self = candidate
    }

    /// "yyyy-MM-dd", as Matomo's `date` parameter expects.
    public var matomoString: String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }

    public func adding(days: Int) -> DayStamp {
        guard let date = utcDate, let moved = Self.utcCalendar.date(byAdding: .day, value: days, to: date) else {
            return self
        }
        return DayStamp(date: moved, calendar: Self.utcCalendar)
    }

    /// Whole days from `self` to `other` (negative when `other` is earlier).
    public func days(to other: DayStamp) -> Int {
        guard let start = utcDate, let end = other.utcDate else {
            return 0
        }
        return Self.utcCalendar.dateComponents([.day], from: start, to: end).day ?? 0
    }

    /// The day of the week on the fixed UTC calendar: 0 = Monday … 6 = Sunday.
    public var weekdayIndex: Int {
        guard let date = utcDate else {
            return 0
        }
        // The calendar counts from Sunday = 1.
        return (Self.utcCalendar.component(.weekday, from: date) + 5) % 7
    }

    /// Midnight of this day in `calendar`, for date pickers and display.
    public func date(in calendar: Calendar = .current) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day)) ?? Date(timeIntervalSince1970: 0)
    }

    public static func < (lhs: DayStamp, rhs: DayStamp) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }

    private var utcDate: Date? {
        Self.utcCalendar.date(from: DateComponents(year: year, month: month, day: day))
    }

    private static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
}

/// How the dashboard finds the window it compares against. No case computes a date on the device
/// except `.range`, whose dates are derived from the custom range's own day stamps.
public enum DashboardComparison: Sendable, Equatable {
    /// Today/yesterday: the day before, read from the day sparkline.
    case dayBefore
    /// Rolling ranges: a doubled window; the previous one is `doubled − current` (additive fields only).
    case doubledRange(period: String, date: String)
    /// Month/year: `period=month|year&date=last2`, first bucket (the whole previous month or year).
    case firstBucket(period: String, date: String)
    /// Custom ranges: the equally long range ending the day before the start.
    case range(period: String, date: String)
}

/// What the dashboard shows: a preset, or a custom range of whole days chosen in the date sheet.
public enum DashboardRange: Codable, Sendable, Hashable {
    case preset(DatePreset)
    case custom(start: DayStamp, end: DayStamp)

    /// Longest custom range, in days (inclusive).
    public static let maxCustomDays = 366
    /// Longest custom range charted with day buckets; longer ones use weeks.
    public static let maxDailyBuckets = 92

    /// A custom range when `start ≤ end ≤ today` and it spans at most `maxCustomDays`; otherwise `nil`.
    public static func custom(from start: DayStamp, to end: DayStamp, today: DayStamp) -> DashboardRange? {
        guard start <= end, end <= today, start.days(to: end) + 1 <= maxCustomDays else {
            return nil
        }
        return .custom(start: start, end: end)
    }

    public var preset: DatePreset? {
        if case let .preset(preset) = self {
            return preset
        }
        return nil
    }

    /// Days covered by a custom range (inclusive); `nil` for presets.
    public var dayCount: Int? {
        guard case let .custom(start, end) = self else {
            return nil
        }
        return start.days(to: end) + 1
    }

    private var customDateParameter: String? {
        guard case let .custom(start, end) = self else {
            return nil
        }
        return "\(start.matomoString),\(end.matomoString)"
    }

    /// Matomo `(period, date)` for summary KPIs and breakdown lists.
    public var summaryQuery: (period: String, date: String) {
        switch self {
        case let .preset(preset): preset.summaryQuery
        case .custom: ("range", customDateParameter ?? "")
        }
    }

    /// Matomo `(period, date)` for the trend chart: the range itself, in days up to 92 days, else weeks.
    public var sparklineQuery: (period: String, date: String) {
        switch self {
        case let .preset(preset):
            preset.sparklineQuery
        case .custom:
            ((dayCount ?? 0) <= Self.maxDailyBuckets ? "day" : "week", customDateParameter ?? "")
        }
    }

    public var comparison: DashboardComparison {
        switch self {
        case let .preset(preset):
            switch preset {
            case .today, .yesterday:
                return .dayBefore
            case .last7, .last30:
                guard let doubled = preset.doubledRangeQuery else {
                    return .dayBefore
                }
                return .doubledRange(period: doubled.period, date: doubled.date)
            case .month:
                return .firstBucket(period: "month", date: "last2")
            case .year:
                return .firstBucket(period: "year", date: "last2")
            }
        case let .custom(start, end):
            let previousEnd = start.adding(days: -1)
            let previousStart = previousEnd.adding(days: -start.days(to: end))
            return .range(period: "range", date: "\(previousStart.matomoString),\(previousEnd.matomoString)")
        }
    }

    /// Cache file suffix: one slot per preset and a single slot for whichever custom range was last loaded.
    public var cacheKey: String {
        switch self {
        case let .preset(preset): preset.rawValue
        case .custom: "custom"
        }
    }

    /// "Dec 1 – 14, 2026" / "1.–14. Dez. 2026" for custom ranges; the preset's name otherwise.
    public func title(locale: Locale = .autoupdatingCurrent) -> String {
        switch self {
        case let .preset(preset):
            return preset.accessibilityTitle
        case let .custom(start, end):
            let formatter = DateIntervalFormatter()
            var calendar = Calendar(identifier: .gregorian)
            calendar.locale = locale
            formatter.calendar = calendar
            formatter.locale = locale
            formatter.timeZone = calendar.timeZone
            formatter.dateTemplate = "dMMMy"
            return formatter.string(from: start.date(in: calendar), to: end.date(in: calendar))
        }
    }

    /// Upper-case period label for the trend card's kicker.
    public func kickerLabel(locale: Locale = .autoupdatingCurrent) -> String {
        switch self {
        case let .preset(preset): preset.kickerLabel
        case .custom: title(locale: locale).uppercased(with: locale)
        }
    }

    /// The window the trend chart covers: the preset's window, or the custom range's length.
    public var windowDescription: String {
        switch self {
        case let .preset(preset): preset.windowDescription
        case .custom: String(localized: "\(dayCount ?? 0) Days", bundle: .module, comment: "Length of a custom date range")
        }
    }

    /// Names the window the change is measured against. A range that includes today is compared with the
    /// window before up to the same time of day, and says so.
    public var comparisonCaption: String? {
        switch self {
        case .preset(.today): String(localized: "vs yesterday at this time", bundle: .module)
        case .preset(.yesterday): String(localized: "vs the day before", bundle: .module)
        case .preset(.last7): String(localized: "vs the 7 days before, same time", bundle: .module)
        case .preset(.last30): String(localized: "vs the 30 days before, same time", bundle: .module)
        case .preset(.month): String(localized: "vs last month to the same day", bundle: .module)
        case .preset(.year): String(localized: "vs last year to the same day", bundle: .module)
        case .custom: String(localized: "vs the \(dayCount ?? 0) days before", bundle: .module, comment: "Comparison window of a custom range")
        }
    }

    /// The part of the window before that this range is compared with while it is still running; `nil` for a
    /// range that ended before `today` (the website's day), which is compared with the whole window before.
    public func previousToDate(today: DayStamp) -> PreviousToDate? {
        switch self {
        case .preset(.today): PreviousToDate(period: .day, today: today)
        case .preset(.yesterday): nil
        case .preset(.last7): PreviousToDate(period: .rolling(days: 7), today: today)
        case .preset(.last30): PreviousToDate(period: .rolling(days: 30), today: today)
        case .preset(.month): PreviousToDate(period: .month, today: today)
        case .preset(.year): PreviousToDate(period: .year, today: today)
        case let .custom(start, end):
            end == today ? PreviousToDate(period: .rolling(days: start.days(to: end) + 1), today: today) : nil
        }
    }

    public var accessibilityTitle: String {
        title()
    }
}

extension DashboardRange {
    /// Matomo `(period, date)` of the rows the "What changed" card compares with. `isDoubled`: the window
    /// covers the current one too, so previous = doubled − current. `nil` for month and year, which would
    /// compare a partial period with a full one, and for single days (today, yesterday, a one-day custom range).
    public var moversBaselineQuery: (period: String, date: String, isDoubled: Bool)? {
        switch comparison {
        case let .doubledRange(period, date): (period, date, true)
        case let .range(period, date): dayCount == 1 ? nil : (period, date, false)
        case .dayBefore, .firstBucket: nil
        }
    }

    /// Names the window the card compares with ("vs the 7 days before"); `nil` where there is no card.
    public var moversCaption: String? {
        let days: Int
        switch self {
        case .preset(.last7): days = 7
        case .preset(.last30): days = 30
        case .preset: return nil
        case .custom: return moversBaselineQuery == nil ? nil : comparisonCaption
        }
        return String(localized: "vs the \(days) days before", bundle: .module, comment: "Comparison window of a custom range")
    }
}
