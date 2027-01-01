import Foundation

/// Direction of a period-over-period metric change.
public enum TrendDirection: Equatable, Sendable {
    case up
    case down
    case flat
    case new
}

/// Formatted period-over-period metric delta.
public struct TrendDelta: Equatable, Sendable {
    public let direction: TrendDirection
    public let formatted: String

    public init(direction: TrendDirection, formatted: String) {
        self.direction = direction
        self.formatted = formatted
    }

    /// What VoiceOver reads instead of the glyphs: "up 12.4 percent", "down 3.0 percent", "new", "no change".
    public var accessibilityText: String {
        let number = formatted
            .replacingOccurrences(of: "▲", with: "")
            .replacingOccurrences(of: "▼", with: "")
            .replacingOccurrences(of: "%", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{00A0}\u{202F}")))
        switch direction {
        case .up: return String(localized: "up \(number) percent", bundle: .module)
        case .down: return String(localized: "down \(number) percent", bundle: .module)
        case .new: return String(localized: "new", bundle: .module)
        case .flat: return String(localized: "no change", bundle: .module)
        }
    }
}

/// Formatting helpers for Matomo KPIs, deltas, durations, and ISO country flags.
public enum MetricFormatter: Sendable {
    private static let excludedCountryCodes: Set<String> = ["XX", "ZZ", "AA"]

    /// Computes and formats the percentage delta between current and previous counts
    /// (`▲ 12.4%`, `▼ 3.0%`, `– 0%`, `▲ new`); the number follows `locale`, the glyphs stay.
    public static func trend(current: Int, previous: Int, locale: Locale = .autoupdatingCurrent) -> TrendDelta {
        let zero = percentString(0, fractionDigits: 0, locale: locale)
        if previous <= 0 {
            if current > 0 {
                return TrendDelta(direction: .new, formatted: "▲ " + String(localized: "new", bundle: .module))
            }
            return TrendDelta(direction: .flat, formatted: "– \(zero)")
        }

        if current == previous {
            return TrendDelta(direction: .flat, formatted: "– \(zero)")
        }

        let change = (Double(current - previous) / Double(previous)) * 100.0
        let formattedPct = percentString(abs(change), fractionDigits: 1, locale: locale)
        if current > previous {
            return TrendDelta(direction: .up, formatted: "▲ \(formattedPct)")
        }
        return TrendDelta(direction: .down, formatted: "▼ \(formattedPct)")
    }

    /// Formats a duration in seconds as `45s`, `3m 42s`, or `1h 1m 5s` (units per `locale`).
    public static func duration(seconds: Int, locale: Locale = .autoupdatingCurrent) -> String {
        Duration.seconds(max(0, seconds)).formatted(
            .units(allowed: [.hours, .minutes, .seconds], width: .narrow).locale(locale)
        )
    }

    /// Formats an optional numeric percentage (`48.2` → `"48.2%"`) or `"n/a"`.
    public static func percent(_ value: Double?, locale: Locale = .autoupdatingCurrent) -> String {
        guard let value, value.isFinite else {
            return notAvailable
        }
        return percentString(value, fractionDigits: 1, locale: locale)
    }

    /// A change with its sign: `+1,312`, `-312`.
    public static func signedInteger(_ value: Int, locale: Locale = .autoupdatingCurrent) -> String {
        value.formatted(.number.sign(strategy: .always(includingZero: false)).locale(locale))
    }

    /// A change in percent (0–100 scale) with its sign: `+48%`, `-33%`; one decimal below 10%.
    public static func signedPercent(_ value: Double, locale: Locale = .autoupdatingCurrent) -> String {
        (value / 100).formatted(
            .percent
                .precision(.fractionLength(abs(value) < 10 ? 1 : 0))
                .sign(strategy: .always(includingZero: false))
                .locale(locale)
        )
    }

    /// A mover's relative change: `+48%`, or "new" when there was nothing before.
    public static func moverChange(_ mover: Mover, locale: Locale = .autoupdatingCurrent) -> String {
        mover.percent.map { signedPercent($0, locale: locale) } ?? String(localized: "new", bundle: .module)
    }

    /// Placeholder for a metric the server did not report.
    public static var notAvailable: String {
        String(localized: "n/a", bundle: .module)
    }

    /// Formats an integer with localized grouping separators.
    public static func integer(_ value: Int, locale: Locale = .autoupdatingCurrent) -> String {
        value.formatted(.number.locale(locale))
    }

    /// Formats an integer compactly for space-constrained widgets (`1,420`, `36.8K`, `128K`, `1.2M` in
    /// English; languages without a short form for thousands keep the full number).
    public static func compactInteger(_ value: Int, locale: Locale = .autoupdatingCurrent) -> String {
        let magnitude = abs(value)
        if magnitude < 10_000 {
            return integer(value, locale: locale)
        }
        let digits: ClosedRange<Int> = (100_000 ..< 1_000_000).contains(magnitude) ? 0 ... 0 : 0 ... 1
        return value.formatted(
            .number.notation(.compactName).precision(.fractionLength(digits)).locale(locale)
        )
    }

    /// `value` percent (0–100 scale) with `fractionDigits` decimals, e.g. `12.4%` or `12,4 %`.
    private static func percentString(_ value: Double, fractionDigits: Int, locale: Locale) -> String {
        (value / 100).formatted(
            .percent.precision(.fractionLength(fractionDigits)).locale(locale)
        )
    }

    /// Converts a valid 2-letter ISO 3166-1 alpha-2 country code into a flag emoji.
    public static func flagEmoji(countryCode: String) -> String? {
        let normalized = countryCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let scalars = Array(normalized.unicodeScalars)
        guard scalars.count == 2,
              scalars.allSatisfy({ $0.value >= 65 && $0.value <= 90 }),
              !excludedCountryCodes.contains(normalized)
        else {
            return nil
        }

        let base: UInt32 = 0x1F1E6
        var result = String.UnicodeScalarView()
        for scalar in scalars {
            guard let regional = UnicodeScalar(base + (scalar.value - 65)) else {
                return nil
            }
            result.append(regional)
        }
        return String(result)
    }
}
