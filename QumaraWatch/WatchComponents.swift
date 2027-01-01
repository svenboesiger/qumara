import SwiftUI
import UjelangCore
import UjelangDesign

extension WatchProblem {
    var message: String {
        switch self {
        case .token: String(localized: "Check the token on your iPhone.")
        case .site: String(localized: "This site is no longer available.")
        case .noSites: String(localized: "No sites for this token. Check the token on your iPhone.")
        case .connection: String(localized: "No answer from the server.")
        }
    }

    fileprivate var symbolName: String {
        switch self {
        case .token: "key.slash"
        case .site, .noSites: "globe"
        case .connection: "wifi.slash"
        }
    }
}

/// Why there are no fresh numbers.
struct WatchProblemLabel: View {
    let problem: WatchProblem

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: problem.symbolName)
                .accessibilityHidden(true)
            Text(problem.message)
                .fixedSize(horizontal: false, vertical: true)
        }
        .swissFont(size: 13, weight: .medium)
        .foregroundStyle(SwissTheme.warning)
        .accessibilityElement(children: .combine)
    }
}

/// A number and its change: side by side, or below each other where that doesn't fit.
struct WatchVisits: View {
    let visits: Int
    let delta: TrendDelta
    let size: CGFloat
    let deltaSize: CGFloat

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 6) { parts }
            VStack(alignment: .leading, spacing: 0) { parts }
        }
        .monospacedDigit()
    }

    @ViewBuilder
    private var parts: some View {
        Text(MetricFormatter.integer(visits))
            .swissFont(size: size, weight: .bold)
            .foregroundStyle(SwissTheme.inkPrimary)
            .lineLimit(1)
            // A number is never cut off, also in the largest text.
            .minimumScaleFactor(0.3)
            // The label has the plural and is read without the thousands separator.
            .accessibilityLabel(Text("\(visits) visits"))
        Text(delta.formatted)
            .swissFont(size: deltaSize, weight: .semibold)
            .foregroundStyle(SwissDeltaStyle(direction: delta.direction).foreground)
            .lineLimit(1)
            .minimumScaleFactor(0.3)
            .accessibilityLabel(delta.accessibilityText)
    }
}

/// When the numbers are from, if that isn't just now, or that they are made up. The list has the time above its numbers and
/// the rest below, a site's screen has both below.
struct WatchNumbersFooter: View {
    /// `nil` for fresh numbers.
    let time: WidgetNumberTime?
    let isDemo: Bool

    var body: some View {
        if isDemo {
            Text("Demo · Sample Data")
        } else if let time {
            Text("As of \(time.text)")
        }
    }
}
