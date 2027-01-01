import Foundation

/// One page, website or country whose count changed against the window before.
public struct Mover: Codable, Sendable, Equatable, Identifiable {
    /// The country code when there is one, otherwise the label.
    public let id: String
    public let label: String
    public let code: String?
    public let current: Int
    public let previous: Int

    public init(id: String, label: String, code: String?, current: Int, previous: Int) {
        self.id = id
        self.label = label
        self.code = code
        self.current = current
        self.previous = previous
    }

    public var change: Int { current - previous }

    /// Change in percent (0–100 scale); `nil` when there was nothing before (shown as "new").
    public var percent: Double? {
        previous == 0 ? nil : Double(change) * 100 / Double(previous)
    }
}

/// The rows a report's current rows are compared with.
public enum MoversBaseline: Sendable {
    /// Rows of the window before.
    case window([RankedRow])
    /// Rows of the current window and the one before together: previous = doubled − current.
    case doubled([RankedRow])
}

public enum MoversCalculator {
    /// The labels that gained and lost the most, by absolute change.
    ///
    /// Reports are cut at `rowLimit` rows, and Matomo itself folds what is beyond its own cap into a summary
    /// row. A label missing from such a list has an unknown value and is left out; only in a complete list
    /// does missing mean 0. An empty baseline is a missing answer (e.g. a segment not processed for that
    /// window) and gives no movers, not a list of newcomers.
    /// - Parameters:
    ///   - minimumVolume: labels whose larger value is below this are ignored.
    ///   - limit: most risers, and most fallers, returned.
    ///   - rowLimit: the row limit both reports were requested with (default: nothing was cut off).
    public static func movers(
        current: [RankedRow],
        baseline: MoversBaseline,
        minimumVolume: Int = 10,
        limit: Int = 3,
        rowLimit: Int = .max
    ) -> (risers: [Mover], fallers: [Mover]) {
        let now = Report(current, rowLimit: rowLimit)
        let before: Report
        let isDoubled: Bool
        switch baseline {
        case let .window(rows):
            (before, isDoubled) = (Report(rows, rowLimit: rowLimit), false)
        case let .doubled(rows):
            (before, isDoubled) = (Report(rows, rowLimit: rowLimit), true)
        }
        guard !before.entries.isEmpty else {
            return ([], [])
        }

        let movers = Set(now.entries.keys).union(before.entries.keys).compactMap { key -> Mover? in
            let currentEntry = now.entries[key]
            let baselineEntry = before.entries[key]
            // Rows sharing a label are added up, so the side with fewer of them must be complete.
            let currentCount = currentEntry?.count ?? 0
            let baselineCount = baselineEntry?.count ?? 0
            if currentCount < baselineCount, !now.isComplete { return nil }
            if baselineCount < currentCount, !before.isComplete { return nil }
            guard let shown = currentEntry ?? baselineEntry else {
                return nil
            }
            let currentValue = currentEntry?.value ?? 0
            let baselineValue = baselineEntry?.value ?? 0
            // The doubled window contains the current one: a smaller value there means the two answers don't
            // fit together, and the window before is unknown.
            if isDoubled, baselineValue < currentValue { return nil }
            let previousValue = isDoubled ? baselineValue - currentValue : baselineValue
            guard max(currentValue, previousValue) >= minimumVolume else {
                return nil
            }
            return Mover(id: key, label: shown.label, code: shown.code, current: currentValue, previous: previousValue)
        }
        .sorted { abs($0.change) == abs($1.change) ? $0.id < $1.id : abs($0.change) > abs($1.change) }

        return (
            Array(movers.filter { $0.change > 0 }.prefix(limit)),
            Array(movers.filter { $0.change < 0 }.prefix(limit))
        )
    }

    private struct Report {
        struct Entry {
            let label: String
            let code: String?
            var value: Int
            var count: Int
        }

        private(set) var entries: [String: Entry] = [:]
        /// `true` when no row is missing.
        let isComplete: Bool

        init(_ rows: [RankedRow], rowLimit: Int) {
            isComplete = rows.count < rowLimit && !rows.contains(where: \.isSummaryRow)
            for row in rows where !row.isSummaryRow {
                // Not the row id: it can carry a "#n" suffix that depends on the order of the list.
                let code = (row.code?.isEmpty ?? true) ? nil : row.code
                let key = code?.lowercased() ?? row.label
                entries[key, default: Entry(label: row.label, code: code, value: 0, count: 0)].value += row.value
                entries[key]?.count += 1
            }
        }
    }
}

/// The cached "What changed" card (`movers-<profile>-<site>-<range>.json`).
public struct MoversSnapshot: Codable, Sendable, Equatable {
    /// The reports the card compares, in display order.
    public static let reportIDs = ["pages.urls", "referrers.websites", "audience.country"]

    public struct Section: Codable, Sendable, Equatable {
        public let risers: [Mover]
        public let fallers: [Mover]

        public init(risers: [Mover], fallers: [Mover]) {
            self.risers = risers
            self.fallers = fallers
        }

        public var isEmpty: Bool { risers.isEmpty && fallers.isEmpty }
    }

    public let profileID: UUID
    public let siteID: Int
    public let range: DashboardRange
    public let segment: String?
    /// By `BreakdownDescriptor.id`; a report that could not be loaded has no entry.
    public let sections: [String: Section]
    public let fetchedAt: Date
    /// `true` when a report got no answer in that load; `nil` otherwise.
    public let isPartial: Bool?

    public init(
        profileID: UUID, siteID: Int, range: DashboardRange, segment: String?, sections: [String: Section], fetchedAt: Date,
        isPartial: Bool = false
    ) {
        self.isPartial = isPartial ? true : nil
        self.profileID = profileID
        self.siteID = siteID
        self.range = range
        self.segment = (segment?.isEmpty ?? true) ? nil : segment
        self.sections = sections
        self.fetchedAt = fetchedAt
    }

    public var hasMovers: Bool { sections.values.contains { !$0.isEmpty } }
}
