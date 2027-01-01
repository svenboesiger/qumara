import Foundation

/// One report row's daily values over the last 30 days (`API.getRowEvolution`). Never cached.
public struct RowEvolution: Decodable, Sendable, Equatable {
    /// One point per day; `visits` holds the requested column's value (0 on days without the row).
    public let points: [SparklinePoint]

    public init(points: [SparklinePoint]) {
        self.points = points
    }

    public var total: Int {
        points.reduce(0) { $0 + $1.visits }
    }

    /// Decodes `{"reportData": {"<day>": [row] | row | []}, "metadata": …}`, also without the
    /// `reportData` wrapper. `column` is the row field to read (e.g. `nb_visits`).
    public static func decode(_ data: Data, column: String) throws -> RowEvolution {
        let decoder = JSONDecoder()
        decoder.userInfo[.rankedRowValueColumn] = column
        return try decoder.decode(RowEvolution.self, from: data)
    }

    public init(from decoder: Decoder) throws {
        if let list = try? decoder.singleValueContainer().decode([Ignored].self) {
            guard list.isEmpty else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unexpected list"))
            }
            self.init(points: [])
            return
        }
        let top = try decoder.container(keyedBy: AnyCodingKey.self)
        let days = top.contains(AnyCodingKey("reportData"))
            ? try top.nestedContainer(keyedBy: AnyCodingKey.self, forKey: AnyCodingKey("reportData"))
            : top
        var points: [SparklinePoint] = []
        for key in days.allKeys where Self.isDayKey(key.stringValue) {
            let value: Int
            if let rows = try? days.decode([RowValue].self, forKey: key) {
                value = rows.first?.value ?? 0
            } else if let row = try? days.decode(RowValue.self, forKey: key) {
                value = row.value
            } else {
                value = 0
            }
            points.append(SparklinePoint(dateKey: key.stringValue, visits: value))
        }
        self.init(points: points.sorted { $0.dateKey < $1.dateKey })
    }

    private static func isDayKey(_ key: String) -> Bool {
        key.count >= 10 && DayStamp(matomoString: String(key.prefix(10))) != nil
    }

    private struct Ignored: Decodable {
        init(from decoder: Decoder) throws {}
    }

    private struct RowValue: Decodable {
        let value: Int

        init(from decoder: Decoder) throws {
            let column = decoder.userInfo[.rankedRowValueColumn] as? String ?? "nb_visits"
            let container = try decoder.container(keyedBy: AnyCodingKey.self)
            // Also takes decimals; a number too large for an Int counts as none.
            value = (try? container.decodeIfPresent(FlexibleInt.self, forKey: AnyCodingKey(column)))??.value
                ?? 0
        }
    }
}
