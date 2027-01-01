import Foundation

private let posixLocale = Locale(identifier: "en_US_POSIX")

/// Decodes an integer from a JSON Int, finite Double, or numeric String.
public struct FlexibleInt: Codable, Sendable, Equatable, Hashable {
    public let value: Int

    public init(_ value: Int) {
        self.value = value
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let intValue = try? container.decode(Int.self) {
            self.value = intValue
            return
        }
        if let doubleValue = try? container.decode(Double.self),
           let converted = Self.exactTruncatedInt(from: doubleValue)
        {
            self.value = converted
            return
        }
        if let stringValue = try? container.decode(String.self) {
            let trimmed = stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if let intValue = Int(trimmed) {
                self.value = intValue
                return
            }
            if let doubleValue = Double(trimmed),
               let converted = Self.exactTruncatedInt(from: doubleValue)
            {
                self.value = converted
                return
            }
        }
        throw DecodingError.dataCorruptedError(
            in: container,
            debugDescription: "Expected integer, number, or numeric string"
        )
    }

    private static func exactTruncatedInt(from doubleValue: Double) -> Int? {
        guard doubleValue.isFinite,
              doubleValue >= Double(Int.min),
              // One above Int.max; older Apple Watches have a 32-bit Int.
              doubleValue < -Double(Int.min)
        else {
            return nil
        }
        return Int(doubleValue)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }
}

/// Decodes a finite Double from a JSON Double, Int, or numeric String.
public struct FlexibleDouble: Codable, Sendable, Equatable, Hashable {
    public let value: Double

    public init(_ value: Double) {
        self.value = value
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let doubleValue = try? container.decode(Double.self), doubleValue.isFinite {
            self.value = doubleValue
            return
        }
        if let intValue = try? container.decode(Int.self) {
            self.value = Double(intValue)
            return
        }
        if let stringValue = try? container.decode(String.self) {
            let trimmed = stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if let doubleValue = Double(trimmed), doubleValue.isFinite {
                self.value = doubleValue
                return
            }
        }
        throw DecodingError.dataCorruptedError(
            in: container,
            debugDescription: "Expected double, integer, or numeric string"
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }
}

/// Decodes Matomo percentage values (`"48%"`, `48.2`, `0`, `""`, or `null`) into a numeric value and display string.
public struct FlexiblePercent: Codable, Sendable, Equatable, Hashable {
    public static let unavailable = FlexiblePercent(numericValue: nil, display: "n/a")

    public let numericValue: Double?
    public let display: String

    public init(numericValue: Double?, display: String) {
        self.numericValue = numericValue
        self.display = display
    }

    public init(_ value: Double?) {
        guard let value, value.isFinite else {
            self = .unavailable
            return
        }
        self.numericValue = value
        self.display = Self.formatPercent(value)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .unavailable
            return
        }
        if let doubleValue = try? container.decode(Double.self) {
            self = FlexiblePercent(doubleValue)
            return
        }
        if let intValue = try? container.decode(Int.self) {
            self = FlexiblePercent(Double(intValue))
            return
        }
        if let stringValue = try? container.decode(String.self) {
            let trimmed = stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.caseInsensitiveCompare("n/a") == .orderedSame {
                self = .unavailable
                return
            }
            if trimmed.hasSuffix("%") {
                let rawNumber = String(trimmed.dropLast()).trimmingCharacters(in: .whitespaces)
                if let parsed = Double(rawNumber), parsed.isFinite {
                    self = FlexiblePercent(numericValue: parsed, display: trimmed)
                    return
                }
            }
            if let parsed = Double(trimmed), parsed.isFinite {
                self = FlexiblePercent(parsed)
                return
            }
        }
        throw DecodingError.dataCorruptedError(
            in: container,
            debugDescription: "Expected percentage string, number, or null"
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(display)
    }

    private static func formatPercent(_ value: Double) -> String {
        String(format: "%.1f%%", locale: posixLocale, value)
    }
}

/// Decodes a Matomo date-keyed series where empty buckets may be serialized as `{}` or PHP `[]`.
public struct FlexibleDateSeries: Codable, Sendable, Equatable {
    public let points: [SparklinePoint]

    public init(points: [SparklinePoint]) {
        self.points = points
    }

    private struct DynamicKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }

        init?(stringValue: String) {
            self.stringValue = stringValue
        }

        init?(intValue: Int) {
            nil
        }
    }

    private struct Bucket: Decodable {
        let summary: VisitsSummary

        init(from decoder: Decoder) throws {
            // PHP serializes empty associative arrays as JSON `[]`.
            if decoder.isEmptyUnkeyedArray {
                self.summary = VisitsSummary(visits: 0)
                return
            }
            self.summary = try VisitsSummary(from: decoder)
        }
    }

    public init(from decoder: Decoder) throws {
        if decoder.isEmptyUnkeyedArray {
            self.points = []
            return
        }
        let container = try decoder.container(keyedBy: DynamicKey.self)
        var decodedPoints: [SparklinePoint] = []
        decodedPoints.reserveCapacity(container.allKeys.count)
        for key in container.allKeys {
            let summary = try container.decode(Bucket.self, forKey: key).summary
            decodedPoints.append(
                SparklinePoint(
                    id: key.stringValue,
                    dateKey: key.stringValue,
                    visits: summary.visits,
                    uniqueVisitors: summary.uniqueVisitors,
                    actions: summary.actions,
                    bounceRate: summary.bounceRate?.numericValue,
                    avgTimeOnSiteSeconds: summary.avgTimeOnSiteSeconds
                )
            )
        }
        self.points = decodedPoints.sorted { $0.dateKey < $1.dateKey }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: DynamicKey.self)
        for point in points {
            if let key = DynamicKey(stringValue: point.dateKey) {
                try container.encode(point.summary, forKey: key)
            }
        }
    }
}

extension Decoder {
    /// Returns `true` when the decoder holds an empty JSON array `[]` (PHP's empty associative array).
    var isEmptyUnkeyedArray: Bool {
        (try? unkeyedContainer())?.isAtEnd == true
    }
}

/// Decodes text from a JSON String, number or Bool (Matomo returns numeric labels, such as a
/// page named "404" or a year, as JSON numbers in some reports).
public struct FlexibleString: Codable, Sendable, Equatable, Hashable {
    public let value: String

    public init(_ value: String) {
        self.value = value
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let stringValue = try? container.decode(String.self) {
            self.value = stringValue
            return
        }
        if let intValue = try? container.decode(Int.self) {
            self.value = String(intValue)
            return
        }
        if let doubleValue = try? container.decode(Double.self), doubleValue.isFinite {
            self.value = doubleValue.formatted(.number.locale(posixLocale).grouping(.never))
            return
        }
        if let boolValue = try? container.decode(Bool.self) {
            self.value = boolValue ? "true" : "false"
            return
        }
        throw DecodingError.dataCorruptedError(
            in: container,
            debugDescription: "Expected string, number, or bool"
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }
}
