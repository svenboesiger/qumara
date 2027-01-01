import Foundation

/// The visits of one hour of a day (`VisitTime.getVisitInformationPerServerTime`), in the website's time zone.
/// Matomo labels the hour "13" or "13h" depending on its version and the request.
public struct HourRow: Decodable, Sendable, Equatable {
    /// 0…23 as the server sent it; an answer may hold anything.
    public let hour: Int
    public let visits: Int

    public init(hour: Int, visits: Int) {
        self.hour = hour
        self.visits = visits
    }

    private enum CodingKeys: String, CodingKey {
        case label
        case visits = "nb_visits"
    }

    /// The hour is the first run of digits in the label, wherever it stands ("13", "13h", "Hour 13"). Fails for a
    /// label without one; visits the server leaves out, or sends unreadable, are 0.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let label = ((try? container.decodeIfPresent(FlexibleString.self, forKey: .label)) ?? nil)?.value ?? ""
        func isDigit(_ character: Character) -> Bool { character.isASCII && character.isNumber }
        let digits = label.drop { !isDigit($0) }.prefix(while: isDigit)
        guard let hour = Int(digits) else {
            throw DecodingError.dataCorruptedError(forKey: .label, in: container, debugDescription: "Expected an hour")
        }
        self.init(hour: hour, visits: ((try? container.decodeIfPresent(FlexibleInt.self, forKey: .visits)) ?? nil)?.value ?? 0)
    }
}

/// The answer of `VisitTime.getVisitInformationPerServerTime` for several days: the hours of each day by its date.
/// PHP sends an empty list or object as `[]` and a list with gaps as an object. A row that can't be read is left
/// out, but a day with rows of which none can be read fails the answer: the server labels its hours in a way the
/// app doesn't know, and that must not look like a site without visits.
struct HourlyVisitsAnswer: Decodable {
    let days: [String: [HourRow]]

    init(from decoder: Decoder) throws {
        guard let container = try? decoder.container(keyedBy: AnyCodingKey.self) else {
            guard decoder.isEmptyUnkeyedArray else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Expected the days by date"))
            }
            days = [:]
            return
        }
        var days: [String: [HourRow]] = [:]
        for key in container.allKeys {
            // A day that is no list ("none") is a day without rows.
            let rows = try ((try? container.decode(DayHours.self, forKey: key)) ?? DayHours(entries: [])).readable(
                codingPath: container.codingPath + [key]
            )
            days[key.stringValue] = rows
        }
        self.days = days
    }
}

/// The hours of one day as the server lists them: a list, or an object by position where PHP's list has gaps.
struct DayHours: Decodable {
    private let entries: [LossyHourRow]

    fileprivate init(entries: [LossyHourRow]) {
        self.entries = entries
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let list = try? container.decode([LossyHourRow].self) {
            entries = list
        } else {
            let keyed = try container.decode([String: LossyHourRow].self)
            entries = keyed.sorted { $0.key.compare($1.key, options: .numeric) == .orderedAscending }.map(\.value)
        }
    }

    /// The rows that can be read. Fails when there are rows and none can be read: the server labels its hours in a
    /// way the app doesn't know, and that must not look like a day without visits.
    func readable(codingPath: [any CodingKey]) throws -> [HourRow] {
        let rows = entries.compactMap(\.row)
        guard rows.isEmpty == entries.isEmpty else {
            throw DecodingError.dataCorrupted(.init(codingPath: codingPath, debugDescription: "No row of the day has an hour that can be read"))
        }
        return rows
    }

    fileprivate struct LossyHourRow: Decodable {
        let row: HourRow?

        init(from decoder: Decoder) throws {
            row = try? HourRow(from: decoder)
        }
    }
}

/// The answer of `VisitTime.getVisitInformationPerServerTime` for one day: its hours.
struct TodayHoursAnswer: Decodable {
    let rows: [HourRow]

    init(from decoder: Decoder) throws {
        rows = try DayHours(from: decoder).readable(codingPath: decoder.codingPath)
    }
}

/// Average visits for every hour of every weekday, from the hours of single days.
public struct HourlyHeatmap: Codable, Sendable, Equatable {
    /// One hour of one weekday. `weekday` 0 is Monday.
    public struct Slot: Codable, Sendable, Equatable {
        public let weekday: Int, hour: Int
        public let value: Double

        public init(weekday: Int, hour: Int, value: Double) {
            self.weekday = weekday
            self.hour = hour
            self.value = value
        }
    }

    public static let weekdayCount = 7
    public static let hourCount = 24

    /// `[weekday, 0 = Monday … 6 = Sunday][hour 0…23]`: average visits per day of that weekday.
    public let cells: [[Double]]
    /// Days of each weekday that went in.
    public let dayCounts: [Int]
    public let fetchedAt: Date

    /// Seven weekdays of 24 hours each; a file may hold anything.
    var isWellFormed: Bool {
        cells.count == Self.weekdayCount && cells.allSatisfy { $0.count == Self.hourCount } && dayCounts.count == Self.weekdayCount
    }

    /// The average of one hour; 0 outside the grid.
    public func value(weekday: Int, hour: Int) -> Double {
        guard cells.indices.contains(weekday), cells[weekday].indices.contains(hour) else {
            return 0
        }
        return cells[weekday][hour]
    }

    /// The hours with visits, busiest first; ties by weekday, then hour.
    private var ranked: [Slot] {
        cells.enumerated()
            .flatMap { weekday, hours in hours.enumerated().map { Slot(weekday: weekday, hour: $0.offset, value: $0.element) } }
            .filter { $0.value > 0 }
            .sorted { ($1.value, $0.weekday, $0.hour) < ($0.value, $1.weekday, $1.hour) }
    }

    /// The busiest hour of the week; `nil` when every cell is 0.
    public var peak: Slot? {
        ranked.first
    }

    /// The five busiest hours, fewer when fewer have visits.
    public var busiest: [Slot] {
        Array(ranked.prefix(5))
    }

    /// The highest average; 0 when every cell is 0. For drawing all cells, ask once and divide by it.
    public var peakValue: Double {
        cells.joined().max() ?? 0
    }

    /// 0…1 of the peak.
    public func intensity(weekday: Int, hour: Int) -> Double {
        let peakValue = peakValue
        return peakValue > 0 ? value(weekday: weekday, hour: hour) / peakValue : 0
    }

    /// - Parameter days: the hours of single days by "yyyy-MM-dd". Other keys and hours outside 0…23 are ignored; a
    ///   day without rows is a day without visits.
    public static func make(days: [String: [HourRow]], fetchedAt: Date) -> HourlyHeatmap {
        var sums = Array(repeating: Array(repeating: 0, count: hourCount), count: weekdayCount)
        var dayCounts = Array(repeating: 0, count: weekdayCount)
        for (key, rows) in days {
            guard let weekday = DayStamp(matomoString: key)?.weekdayIndex else {
                continue
            }
            dayCounts[weekday] += 1
            for row in rows where (0..<hourCount).contains(row.hour) {
                sums[weekday][row.hour] += max(0, row.visits)
            }
        }
        let cells = zip(sums, dayCounts).map { hours, count in
            hours.map { count > 0 ? Double($0) / Double(count) : 0 }
        }
        return HourlyHeatmap(cells: cells, dayCounts: dayCounts, fetchedAt: fetchedAt)
    }
}
