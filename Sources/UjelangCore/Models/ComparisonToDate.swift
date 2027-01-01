import Foundation

/// How far a day has run: the hour that is running and the part of it that is over.
///
/// A period that is still running (today, this week, the last 7 days, …) is compared with the period before
/// only up to the same point; otherwise every morning reads as a drop against a whole day.
public struct DayProgress: Sendable, Equatable {
    /// 0…23, the hour that is running.
    public let hour: Int
    /// 0…1, the part of the running hour that is over.
    public let fraction: Double

    public init(hour: Int, fraction: Double) {
        self.hour = min(23, max(0, hour))
        self.fraction = min(1, max(0, fraction))
    }

    /// The time of day of `now` in `timeZone` (the website's, where it is known).
    public init(now: Date, timeZone: TimeZone) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.hour, .minute, .second], from: now)
        self.init(
            hour: parts.hour ?? 0,
            fraction: (Double(parts.minute ?? 0) * 60 + Double(parts.second ?? 0)) / 3600
        )
    }

    /// 0…1, the part of the day that is over.
    public var dayFraction: Double {
        (Double(hour) + fraction) / 24
    }

    /// The visits of a day's `hours` that came after this point of the day. The running hour counts by the part
    /// of it that is still to come, as if its visits were spread evenly.
    public func visitsAfter(in hours: [HourRow]) -> Double {
        hours.reduce(0) { sum, row in
            if row.hour > hour {
                sum + Double(row.visits)
            } else if row.hour == hour {
                sum + Double(row.visits) * (1 - fraction)
            } else {
                sum
            }
        }
    }

    /// The visits of the comparison window up to this point of its last day.
    /// - Parameters:
    ///   - whole: the visits of the whole window, its last day included.
    ///   - days: the days in the window (1 for a single day).
    ///   - lastDayHours: the hours of the window's last day; `nil` when the server didn't say. Then the rest of
    ///     that day is estimated from the window's daily average and the time of day.
    public func visitsToDate(whole: Int, days: Int, lastDayHours: [HourRow]?) -> Int {
        let rest: Double = if let lastDayHours {
            visitsAfter(in: lastDayHours)
        } else {
            (1 - dayFraction) * Double(whole) / Double(max(1, days))
        }
        return min(whole, max(0, Int((Double(whole) - rest).rounded())))
    }

    /// `previous` cut at this point of its last day: visits as `visitsToDate`, the other counts in the same
    /// proportion (an estimate: the hours only tell visits). Rates stay as they are; unique visitors can't be
    /// split and are left out.
    public func summaryToDate(_ previous: VisitsSummary, days: Int, lastDayHours: [HourRow]?) -> VisitsSummary {
        let visits = visitsToDate(whole: previous.visits, days: days, lastDayHours: lastDayHours)
        let share = previous.visits > 0 ? Double(visits) / Double(previous.visits) : 1
        func cut(_ value: Int?) -> Int? {
            value.map { Int((Double($0) * share).rounded()) }
        }
        return VisitsSummary(
            visits: visits,
            actions: cut(previous.actions),
            pageviews: cut(previous.pageviews),
            uniquePageviews: cut(previous.uniquePageviews),
            actionsPerVisit: previous.actionsPerVisit,
            avgTimeOnSiteSeconds: previous.avgTimeOnSiteSeconds,
            bounceRate: previous.bounceRate
        )
    }
}

/// A period that includes today, and so is not over.
public enum RunningPeriod: Sendable, Equatable {
    case day
    /// Monday to Sunday, as Matomo counts weeks.
    case week
    case month
    case year
    /// The last `days` days, today included.
    case rolling(days: Int)
}

/// The part of the period before that a running period is compared with: from `start` to `lastDay`, the day
/// that corresponds to today.
public struct PreviousToDate: Sendable, Equatable {
    public let start: DayStamp
    public let lastDay: DayStamp
    /// `false` when today lies past the period before's end (the 31st against a 30-day month, 29 February
    /// against a common year): then the whole of `lastDay` counts.
    public let cutsLastDay: Bool

    public init(start: DayStamp, lastDay: DayStamp, cutsLastDay: Bool = true) {
        self.start = start
        self.lastDay = lastDay
        self.cutsLastDay = cutsLastDay
    }

    public init(period: RunningPeriod, today: DayStamp) {
        switch period {
        case .day:
            self.init(start: today.adding(days: -1), lastDay: today.adding(days: -1))
        case .week:
            self.init(start: today.adding(days: -today.weekdayIndex - 7), lastDay: today.adding(days: -7))
        case let .rolling(days):
            let days = max(1, days)
            self.init(start: today.adding(days: 1 - 2 * days), lastDay: today.adding(days: -days))
        case .month:
            let start = today.month == 1
                ? DayStamp(year: today.year - 1, month: 12, day: 1)
                : DayStamp(year: today.year, month: today.month - 1, day: 1)
            let length = start.days(to: DayStamp(year: today.year, month: today.month, day: 1))
            self.init(
                start: start,
                lastDay: DayStamp(year: start.year, month: start.month, day: min(today.day, length)),
                cutsLastDay: today.day <= length
            )
        case .year:
            let start = DayStamp(year: today.year - 1, month: 1, day: 1)
            let sameDay = DayStamp(matomoString: DayStamp(year: today.year - 1, month: today.month, day: today.day).matomoString)
            self.init(
                start: start,
                // Only 29 February has no counterpart.
                lastDay: sameDay ?? DayStamp(year: today.year - 1, month: today.month, day: today.day - 1),
                cutsLastDay: sameDay != nil
            )
        }
    }

    /// The days from `start` to `lastDay`, both included.
    public var dayCount: Int {
        start.days(to: lastDay) + 1
    }

    /// Matomo's `date` for the whole window ("2026-11-01,2026-11-14").
    public var dateParameter: String {
        "\(start.matomoString),\(lastDay.matomoString)"
    }
}
