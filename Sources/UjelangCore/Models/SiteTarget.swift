import Foundation

/// How many visits a site should get in a calendar month. Set on the device; nothing about it is sent to the server.
public struct SiteTarget: Codable, Sendable, Equatable, Identifiable {
    /// The smallest and the largest target.
    public static let allowedVisits = 1...1_000_000_000

    public var id: Int { siteID }
    public let siteID: Int
    /// Within `allowedVisits`.
    public var monthlyVisits: Int
    /// Whether a notification says when the target is reached.
    public var notifies: Bool
    /// The month ("2027-01") a "reached" notification was posted for, so that it comes once per month.
    public var reachedMonth: String?

    /// A number outside `allowedVisits` becomes the nearest one inside.
    public init(siteID: Int, monthlyVisits: Int, notifies: Bool = true, reachedMonth: String? = nil) {
        self.siteID = siteID
        self.monthlyVisits = min(max(monthlyVisits, Self.allowedVisits.lowerBound), Self.allowedVisits.upperBound)
        self.notifies = notifies
        self.reachedMonth = reachedMonth
    }

    public static func isValid(monthlyVisits: Int) -> Bool {
        allowedVisits.contains(monthlyVisits)
    }

    private enum CodingKeys: String, CodingKey {
        case siteID, monthlyVisits, notifies, reachedMonth
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        siteID = try container.decode(Int.self, forKey: .siteID)
        monthlyVisits = try container.decode(Int.self, forKey: .monthlyVisits)
        guard Self.isValid(monthlyVisits: monthlyVisits) else {
            throw DecodingError.dataCorruptedError(
                forKey: .monthlyVisits, in: container, debugDescription: "A target is between 1 and 1,000,000,000 visits."
            )
        }
        notifies = try container.decodeIfPresent(Bool.self, forKey: .notifies) ?? true
        reachedMonth = try? container.decodeIfPresent(String.self, forKey: .reachedMonth)
    }
}

/// `targets-<profileUUID>.json` in the shared container: the targets of one server's sites, one per site at most.
/// They stay on the device (no iCloud sync) and go with their server.
///
/// Only the app writes the file: the dashboard, deleting a server, and the alert check, which runs in the app's
/// process on iOS and on the Mac. The widgets read it and never write, so the lock of one process is enough; a
/// reader in another process sees the file as it was before a write or after it, never a part of it, because
/// every write replaces the file in one step.
public struct TargetStore: Sendable {
    private let containerURL: URL

    /// Held for every load-change-save and for removing the file, by whichever store (dashboard, refresher).
    private static let lock = NSLock()

    static let writingOptions: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]

    public init(containerURL: URL) {
        self.containerURL = containerURL
    }

    private func fileURL(profileID: UUID) -> URL {
        containerURL.appendingPathComponent("targets-\(profileID.uuidString).json")
    }

    /// The targets this version can read; none when there is no file, or it can't be read. Whoever has to tell
    /// those two apart uses `read`.
    public func load(profileID: UUID) -> [SiteTarget] {
        (try? read(profileID: profileID)) ?? []
    }

    /// Replaces the server's targets. To change the stored ones use `update`, which can't overwrite someone else's
    /// change.
    public func save(_ targets: [SiteTarget], profileID: UUID) throws {
        try FileManager.default.createDirectory(at: containerURL, withIntermediateDirectories: true)
        // The alert check and the widgets read it in the background, after the first unlock.
        try JSONEncoder().encode(Self.onePerSite(targets)).write(
            to: fileURL(profileID: profileID), options: Self.writingOptions
        )
    }

    /// Loads the targets, applies `change` and saves them if they changed, as one step. A file that is no list
    /// counts as empty; one that can't be read now is left alone, and this throws without calling `change`.
    public func update(profileID: UUID, _ change: (inout [SiteTarget]) -> Void) throws {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        let before: [SiteTarget]
        do {
            before = try read(profileID: profileID)
        } catch is DamagedFile {
            before = []
        }
        var targets = before
        change(&targets)
        targets = Self.onePerSite(targets)
        if targets != before {
            try save(targets, profileID: profileID)
        }
    }

    /// Removes the server's file; nothing happens when there is none. It waits for an `update` that is under way,
    /// which would otherwise write the file again after it was removed.
    public func removeAll(for profileID: UUID) throws {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        do {
            try FileManager.default.removeItem(at: fileURL(profileID: profileID))
        } catch CocoaError.fileNoSuchFile {
            // Removed already.
        }
    }

    /// The file was read but is no list of targets.
    public struct DamagedFile: Error {}

    /// An entry that does not decode is dropped, the others stay.
    private struct Entry: Decodable {
        let target: SiteTarget?

        init(from decoder: Decoder) throws {
            target = try? SiteTarget(from: decoder)
        }
    }

    /// The stored targets; none when there is no file. Throws `DamagedFile` for a file that is no list, and the read
    /// error for one that can't be read now: neither means that the server has no targets.
    public func read(profileID: UUID) throws -> [SiteTarget] {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL(profileID: profileID))
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
        guard let entries = try? JSONDecoder().decode([Entry].self, from: data) else {
            throw DamagedFile()
        }
        return Self.onePerSite(entries.compactMap(\.target))
    }

    /// The first target of each site, in their order.
    private static func onePerSite(_ targets: [SiteTarget]) -> [SiteTarget] {
        var seen = Set<Int>()
        return targets.filter { seen.insert($0.siteID).inserted }
    }
}

/// How far a site is towards its target in the month of the newest day the server sent.
public struct TargetProgress: Codable, Sendable, Equatable {
    public let target: Int
    /// The visits of the month to date, today included.
    public let visits: Int
    /// "2027-01".
    public let monthKey: String
    /// Where the month ends at the pace of its complete days: their visits ÷ their number × the days of the month.
    /// `nil` on the 1st, which has no complete day yet.
    public let forecast: Int?
    /// The day of the month whose running total first met the target; `nil` while it is not reached.
    public let reachedDay: Int?
    /// The days of the month after today, 0 on its last day; `nil` in a value stored before this was counted.
    public let daysLeft: Int?

    public init(target: Int, visits: Int, monthKey: String, forecast: Int?, reachedDay: Int? = nil, daysLeft: Int? = nil) {
        self.target = target
        self.visits = visits
        self.monthKey = monthKey
        self.forecast = forecast
        self.reachedDay = reachedDay
        self.daysLeft = daysLeft
    }

    /// Where the month stands, as the card and the widget say it.
    public enum Status: Sendable, Equatable {
        /// The month ends at or above the target at the pace so far; the forecast, rounded.
        case onTrack(Int)
        /// It ends below; the forecast, rounded.
        case behind(Int)
        /// The day of the month the target was met.
        case reached(Int)
    }

    /// `nil` on the 1st, before there is a pace to go by.
    public var status: Status? {
        if isReached, let reachedDay {
            return .reached(reachedDay)
        }
        guard let forecast, let isOnTrack else {
            return nil
        }
        let rounded = Self.rounded(forecast)
        return isOnTrack ? .onTrack(rounded) : .behind(rounded)
    }

    /// Visits ÷ target, not capped: 1.2 is a fifth above the target.
    public var fraction: Double {
        target > 0 ? Double(visits) / Double(target) : 0
    }

    public var isReached: Bool {
        visits >= target
    }

    /// Whether the month ends at or above the target at the pace so far; `nil` without a forecast.
    public var isOnTrack: Bool? {
        forecast.map { $0 >= target }
    }

    /// - Parameter days: day buckets as the server sent them, today last. Only the days of the newest bucket's
    ///   month count, so the site's own "today" decides which month it is, not the device's. A key that is no day
    ///   is skipped. A day the server sent without a figure arrives here as 0 (`targetDays`): it can only make
    ///   the visits and the forecast too low, so the target is never called reached before it is.
    /// - Returns: `nil` without a day, and for a target below 1.
    public static func make(target: Int, days: [SparklinePoint]) -> TargetProgress? {
        let stamped = days.compactMap { point in
            DayStamp(matomoString: point.dateKey).map { (day: $0, visits: point.visits) }
        }
        guard target > 0, let today = stamped.map(\.day).max() else {
            return nil
        }
        let month = stamped
            .filter { $0.day.year == today.year && $0.day.month == today.month }
            .sorted { $0.day < $1.day }

        var total = 0
        var reachedDay: Int?
        for bucket in month {
            total += bucket.visits
            if reachedDay == nil, total >= target {
                reachedDay = bucket.day.day
            }
        }

        let complete = month.filter { $0.day < today }
        var forecast: Int?
        if !complete.isEmpty {
            let pace = Double(complete.reduce(0) { $0 + $1.visits }) / Double(complete.count)
            forecast = Int((pace * Double(daysInMonth(of: today))).rounded())
        }
        return TargetProgress(
            target: target, visits: total, monthKey: String(format: "%04d-%02d", today.year, today.month),
            forecast: forecast, reachedDay: reachedDay, daysLeft: daysInMonth(of: today) - today.day
        )
    }

    /// "19th", "19.": a day of the month as the language counts.
    public static func ordinal(_ day: Int, locale: Locale) -> String {
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .ordinal
        return formatter.string(from: NSNumber(value: day)) ?? String(day)
    }

    /// A forecast as it is shown ("about 11,300"): three significant digits.
    public static func rounded(_ forecast: Int) -> Int {
        var step = 1
        while forecast / step >= 1000 {
            step *= 10
        }
        return Int((Double(forecast) / Double(step)).rounded()) * step
    }

    private static func daysInMonth(of day: DayStamp) -> Int {
        let first = DayStamp(year: day.year, month: day.month, day: 1)
        let next = day.month == 12
            ? DayStamp(year: day.year + 1, month: 1, day: 1)
            : DayStamp(year: day.year, month: day.month + 1, day: 1)
        return first.days(to: next)
    }
}

/// The target widget's own cache (`widget-target-<profile>-<site>.json`): the days a target is measured against.
/// The target itself is read from `TargetStore` each time, so a changed one shows without a request.
public struct WidgetTargetSnapshot: Codable, Sendable, Equatable {
    public let profileID: UUID
    public let siteID: Int
    /// `MatomoAPIClient.targetDays`: the last 31 days, today last. Empty when there never were any.
    public let days: [SparklinePoint]
    public let fetchedAt: Date
    /// The server doesn't give the visits: plugin off, or no permission. The days are older ones.
    public let isUnavailable: Bool?
    /// When the server last refused the report; the days and `fetchedAt` stay those of the answer before.
    public let refusedAt: Date?

    public init(
        profileID: UUID, siteID: Int, days: [SparklinePoint], fetchedAt: Date, isUnavailable: Bool? = nil, refusedAt: Date? = nil
    ) {
        self.profileID = profileID
        self.siteID = siteID
        self.days = days
        self.fetchedAt = fetchedAt
        self.isUnavailable = isUnavailable
        self.refusedAt = refusedAt
    }
}
