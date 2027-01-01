import Foundation

/// One calendar year of a site in a few figures, for the "Year in Review" card. Only totals and top lists: nothing
/// about single visitors, and no unique visitors, which Matomo doesn't count over a year.
///
/// Whatever a server doesn't have is `nil` or empty, and the card leaves it out.
public struct YearInReview: Codable, Sendable, Equatable {
    public struct BusiestDay: Codable, Sendable, Equatable {
        public let day: DayStamp
        public let visits: Int

        public init(day: DayStamp, visits: Int) {
            self.day = day
            self.visits = visits
        }
    }

    public struct Month: Sendable, Equatable {
        /// 1 to 12.
        public let month: Int
        public let visits: Int

        public init(month: Int, visits: Int) {
            self.month = month
            self.visits = visits
        }
    }

    /// Rows in each of the two lists.
    public static let rowLimit = 3

    public let siteID: Int
    public let year: Int
    /// The day the figures were read, in the site's time zone.
    public let asOf: DayStamp
    public let visits: Int
    /// The visits of the year before; while the year is running, only those of the same days. `nil` when there were none.
    public let previousVisits: Int?
    public let pageviews: Int?
    /// January to December, a month that hasn't begun as `nil`; empty when the server didn't give them.
    public let months: [Int?]
    public let busiestDay: BusiestDay?
    /// By pageviews.
    public let topPages: [RankedRow]
    /// Websites, search engines, social networks and AI assistants together by visits; the referrer types instead when
    /// the server doesn't have those lists.
    public let topSources: [RankedRow]
    public let topCountry: RankedRow?
    /// 0 to 1.
    public let phoneShare: Double?
    /// Both only for a shop.
    public let orders: Int?
    public let revenue: Double?
    /// Of the years that were asked for, those with visits, oldest first.
    public let yearsWithVisits: [Int]
    /// A part is missing because its request failed, not because the server doesn't have it: worth asking again.
    public let hasGaps: Bool
    public let fetchedAt: Date

    public init(
        siteID: Int, year: Int, asOf: DayStamp, visits: Int, previousVisits: Int? = nil, pageviews: Int? = nil,
        months: [Int?] = [], busiestDay: BusiestDay? = nil, topPages: [RankedRow] = [], topSources: [RankedRow] = [],
        topCountry: RankedRow? = nil, phoneShare: Double? = nil, orders: Int? = nil, revenue: Double? = nil,
        yearsWithVisits: [Int] = [], hasGaps: Bool = false, fetchedAt: Date
    ) {
        self.siteID = siteID
        self.year = year
        self.asOf = asOf
        self.visits = visits
        self.previousVisits = previousVisits
        self.pageviews = pageviews
        self.months = months
        self.busiestDay = busiestDay
        self.topPages = topPages
        self.topSources = topSources
        self.topCountry = topCountry
        self.phoneShare = phoneShare
        self.orders = orders
        self.revenue = revenue
        self.yearsWithVisits = yearsWithVisits
        self.hasGaps = hasGaps
        self.fetchedAt = fetchedAt
    }

    /// The figures end before the year does.
    public var isSoFar: Bool {
        Self.isSoFar(year: year, today: asOf)
    }

    /// The month with the most visits, the first of equal ones; `nil` without visits.
    public var bestMonth: Month? {
        var best: Month?
        for (index, visits) in months.enumerated() {
            if let visits, visits > best?.visits ?? 0 {
                best = Month(month: index + 1, visits: visits)
            }
        }
        return best
    }

    /// The change against the year before, `nil` when that had no visits.
    public func change(locale: Locale = .autoupdatingCurrent) -> TrendDelta? {
        guard let previousVisits, previousVisits > 0 else {
            return nil
        }
        return MetricFormatter.trend(current: visits, previous: previousVisits, locale: locale)
    }

    // MARK: - Which year

    /// The year to open with: in December the running one, in the other months the one before.
    public static func defaultYear(today: DayStamp) -> Int {
        today.month == 12 ? today.year : today.year - 1
    }

    /// The years that can be chosen, oldest first.
    public static func offeredYears(today: DayStamp) -> [Int] {
        [today.year - 1, today.year]
    }

    /// Whether the dashboard points to the review: from 15 December to 31 January.
    public static func isSeason(today: DayStamp) -> Bool {
        today.month == 1 || (today.month == 12 && today.day >= 15)
    }

    /// Whether `year` is still running at `today`; its last day counts as its end.
    public static func isSoFar(year: Int, today: DayStamp) -> Bool {
        today < DayStamp(year: year, month: 12, day: 31)
    }

    /// The same date a year earlier; 28 February for a leap day.
    static func sameDayAYearBefore(_ day: DayStamp) -> DayStamp {
        let isLeapDay = day.month == 2 && day.day == 29
        return DayStamp(year: day.year - 1, month: day.month, day: isLeapDay ? 28 : day.day)
    }

    // MARK: - From the reports

    /// The twelve months of `year` from buckets such as "2026-03"; empty without any.
    static func months(from points: [SparklinePoint], year: Int) -> [Int?] {
        var months = [Int?](repeating: nil, count: 12)
        for point in points {
            let parts = point.dateKey.split(separator: "-").map { Int($0) }
            if parts.count == 2, parts[0] == year, let month = parts[1], (1...12).contains(month) {
                months[month - 1] = point.visits
            }
        }
        return months.contains { $0 != nil } ? months : []
    }

    /// The day of `year` with the most visits, the first of equal ones; `nil` without visits.
    static func busiestDay(in points: [SparklinePoint], year: Int) -> BusiestDay? {
        points
            .compactMap { point in DayStamp(matomoString: point.dateKey).map { BusiestDay(day: $0, visits: point.visits) } }
            .filter { $0.day.year == year && $0.visits > 0 }
            .min { ($1.visits, $0.day) < ($0.visits, $1.day) }
    }

    /// The first rows of several lists together, by value. A name that is in two lists counts with its larger value:
    /// servers before the social and AI reports had both as websites, too.
    static func topRows(from lists: [[RankedRow]]) -> [RankedRow] {
        var seen: Set<String> = []
        let named: [RankedRow] = lists.flatMap { $0 }.filter { !$0.isSummaryRow && !$0.label.isEmpty && $0.value > 0 }
        let rows = named.sorted { (first: RankedRow, second: RankedRow) -> Bool in
            first.value == second.value ? first.label < second.label : first.value > second.value
        }
            .filter { seen.insert($0.label.lowercased()).inserted }
        return Array(rows.prefix(rowLimit))
    }

    /// A row of `DevicesDetection.getType`. The label is in the language of the token's user; the segment, or the icon,
    /// names the type in every language.
    struct DeviceRow: Decodable, Sendable {
        let label: String
        let visits: Int
        private let segment: String?
        private let logo: String?

        private enum CodingKeys: String, CodingKey {
            case label, segment, logo
            case visits = "nb_visits"
        }

        init(label: String, visits: Int) {
            self.label = label
            self.visits = visits
            segment = nil
            logo = nil
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            label = try container.decodeIfPresent(FlexibleString.self, forKey: .label)?.value ?? ""
            visits = try container.decodeIfPresent(FlexibleInt.self, forKey: .visits)?.value ?? 0
            segment = try? container.decodeIfPresent(String.self, forKey: .segment)
            logo = try? container.decodeIfPresent(String.self, forKey: .logo)
        }

        private static let phoneTypes: Set<String> = ["smartphone", "feature phone", "phablet"]

        var isPhone: Bool {
            let name: String
            if let segment, let range = segment.range(of: "deviceType==") {
                name = String(segment[range.upperBound...])
            } else if let file = logo?.split(separator: "/").last {
                name = String(file.prefix { $0 != "." })
            } else {
                name = label
            }
            let words = (name.removingPercentEncoding ?? name).split { $0 == "+" || $0 == "_" || $0 == " " }
            return Self.phoneTypes.contains(words.joined(separator: " ").lowercased())
        }
    }

    /// The phones' part of all visits; `nil` without visits.
    static func phoneShare(of rows: [DeviceRow]) -> Double? {
        let total = rows.reduce(0) { $0 + $1.visits }
        guard total > 0 else {
            return nil
        }
        return Double(rows.filter(\.isPhone).reduce(0) { $0 + $1.visits }) / Double(total)
    }
}

/// `year-cards-<profileUUID>.json` in the shared container: for which sites and years the dashboard's card was hidden.
/// Only the app reads and writes it; it is not synced and goes with its server.
public struct YearInReviewCardStore: Sendable {
    private struct Hidden: Codable, Hashable {
        let siteID: Int
        let year: Int
    }

    private let containerURL: URL

    public init(containerURL: URL) {
        self.containerURL = containerURL
    }

    private func fileURL(_ profileID: UUID) -> URL {
        containerURL.appendingPathComponent("year-cards-\(profileID.uuidString).json")
    }

    /// None when there is no file, or it can't be read: then the card shows again.
    private func load(_ profileID: UUID) -> Set<Hidden> {
        guard let data = try? Data(contentsOf: fileURL(profileID)) else {
            return []
        }
        return (try? JSONDecoder().decode(Set<Hidden>.self, from: data)) ?? []
    }

    public func isHidden(siteID: Int, year: Int, profileID: UUID) -> Bool {
        load(profileID).contains(Hidden(siteID: siteID, year: year))
    }

    /// Entries of earlier years go: their card never shows again.
    public func hide(siteID: Int, year: Int, profileID: UUID) throws {
        var hidden = load(profileID).filter { $0.year >= year }
        hidden.insert(Hidden(siteID: siteID, year: year))
        try FileManager.default.createDirectory(at: containerURL, withIntermediateDirectories: true)
        try JSONEncoder().encode(hidden).write(to: fileURL(profileID), options: .atomic)
    }

    /// Removes the server's file; nothing happens when there is none.
    public func removeAll(for profileID: UUID) throws {
        do {
            try FileManager.default.removeItem(at: fileURL(profileID))
        } catch CocoaError.fileNoSuchFile {
            // Removed already.
        }
    }
}
