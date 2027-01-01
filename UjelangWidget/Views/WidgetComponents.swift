import Charts
import SwiftUI
import UjelangCore
import UjelangDesign

/// Compact delta pill badge styled with Swiss Precision tokens for Home Screen widgets.
struct WidgetDeltaBadge: View {
    let delta: TrendDelta

    var body: some View {
        let style = SwissDeltaStyle(direction: delta.direction)
        Text(delta.formatted)
            .font(.system(size: 10.5, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(style.foreground)
            .padding(.horizontal, 6)
            .padding(.vertical, 2.5)
            .background(style.background, in: Capsule())
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel(delta.accessibilityText)
    }
}

/// Compact uppercase indicator pill marking Demo Mode or stale cached snapshots inside widgets.
struct WidgetStatusTag: View {
    let isDemo: Bool
    let isStale: Bool

    var body: some View {
        if isDemo {
            Text("DEMO")
                .font(.system(size: 9, weight: .bold))
                .tracking(0.5)
                .foregroundStyle(SwissTheme.cobalt)
                .padding(.horizontal, 5.5)
                .padding(.vertical, 2)
                .background(SwissTheme.cobaltTint, in: Capsule())
                .fixedSize()
        } else if isStale {
            Text("CACHED")
                .font(.system(size: 9, weight: .bold))
                .tracking(0.5)
                .foregroundStyle(SwissTheme.warning)
                .padding(.horizontal, 5.5)
                .padding(.vertical, 2)
                .background(SwissTheme.warningTint, in: Capsule())
                .fixedSize()
        }
    }
}

/// Explains why a widget for a live server has nothing to show yet. Never replaced by Demo data.
struct WidgetNoDataView: View {
    let reason: WidgetNoDataReason
    var compact: Bool = false

    static func message(for reason: WidgetNoDataReason) -> String {
        switch reason {
        case .missingToken:
            String(localized: "Token missing. Open Qumara.")
        case .unreachable:
            String(localized: "No data yet. Open Qumara to refresh.")
        case .noSites:
            String(localized: "No sites for this token. Open Qumara.")
        case .unavailable:
            String(localized: "Live data is not available on this server")
        case .noTarget:
            String(localized: "Set a target in Qumara")
        }
    }

    private var symbolName: String {
        switch reason {
        case .missingToken: "key.slash"
        case .unreachable: "arrow.clockwise.circle"
        case .noSites: "globe"
        case .unavailable: "person.2.slash"
        case .noTarget: "target"
        }
    }

    var body: some View {
        WidgetHintView(symbolName: symbolName, message: Self.message(for: reason), compact: compact)
    }
}

/// The Top Sites widget set to favourites while there are none.
struct WidgetNoFavouritesView: View {
    var compact: Bool = false

    static func message(isMac: Bool) -> String {
        isMac
            ? String(localized: "No favourites yet. Right-click a site in Qumara to add it.")
            : String(localized: "No favourites yet. Touch and hold a site in Qumara to add it.")
    }

    static var message: String {
        #if targetEnvironment(macCatalyst)
        message(isMac: true)
        #else
        message(isMac: false)
        #endif
    }

    var body: some View {
        WidgetHintView(symbolName: "star", message: Self.message, compact: compact)
    }
}

/// The goals widget for a site without goals.
struct WidgetNoGoalsView: View {
    static var message: String {
        String(localized: "No goals")
    }

    var body: some View {
        WidgetHintView(symbolName: "target", message: Self.message, compact: false)
    }
}

private struct WidgetHintView: View {
    let symbolName: String
    let message: String
    let compact: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 3 : 6) {
            Image(systemName: symbolName)
                .font(.system(size: compact ? 12 : 16, weight: .semibold))
                .foregroundStyle(SwissTheme.cobalt)
                .accessibilityHidden(true)
            Text(message)
                .font(.system(size: compact ? 11 : 12.5, weight: .medium))
                .foregroundStyle(SwissTheme.inkSecondary)
                .lineLimit(3)
                .minimumScaleFactor(0.85)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Non-interactive Swift Charts mini sparkline (`LineMark` + `AreaMark`) styled in precision cobalt.
struct WidgetSparklineView: View {
    let points: [SparklinePoint]

    private var yDomain: ClosedRange<Double> {
        let values = points.map { Double($0.visits) }
        guard let minVal = values.min(), let maxVal = values.max() else {
            return 0 ... 1
        }
        if minVal == maxVal {
            let padding = max(minVal * 0.25, 1)
            return max(0, minVal - padding) ... (maxVal + padding)
        }
        let span = maxVal - minVal
        return max(0, minVal - span * 0.22) ... (maxVal + span * 0.14)
    }

    var body: some View {
        if points.isEmpty {
            HStack(spacing: 4) {
                Image(systemName: "chart.xyaxis.line")
                    .font(.caption2)
                Text("No trend data")
                    .font(.caption2)
            }
            .foregroundStyle(SwissTheme.inkMuted)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        } else {
            Chart {
                ForEach(Array(points.enumerated()), id: \.offset) { index, point in
                    AreaMark(
                        x: .value("Day", index),
                        yStart: .value("Baseline", yDomain.lowerBound),
                        yEnd: .value("Visits", Double(point.visits))
                    )
                    .interpolationMethod(.monotone)
                    .foregroundStyle(
                        LinearGradient(
                            stops: [
                                .init(color: SwissTheme.cobalt.opacity(0.22), location: 0),
                                .init(color: SwissTheme.cyan.opacity(0.06), location: 0.65),
                                .init(color: SwissTheme.cyan.opacity(0.0), location: 1),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                    LineMark(
                        x: .value("Day", index),
                        y: .value("Visits", Double(point.visits))
                    )
                    .interpolationMethod(.monotone)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    .foregroundStyle(SwissTheme.brandAccentGradient)

                    if points.count == 1 || index == points.count - 1 {
                        PointMark(
                            x: .value("Day", index),
                            y: .value("Visits", Double(point.visits))
                        )
                        .symbolSize(points.count == 1 ? 26 : 18)
                        .foregroundStyle(SwissTheme.mint)
                    }
                }
            }
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .chartLegend(.hidden)
            .chartYScale(domain: yDomain)
            .chartXScale(domain: 0 ... (Double(max(points.count - 1, 1)) + 0.18))
            .chartPlotStyle { plotArea in
                plotArea.padding(.horizontal, 1).clipped()
            }
            .clipped()
            .widgetAccentable()
        }
    }
}

/// Shared timestamp footer for Home Screen widget cards. When the widget supplies a refresh button
/// (`widgetRefreshButton`, M5.2) it sits at the trailing edge.
struct WidgetTimestampFooter: View {
    let fetchedAt: Date
    let isStale: Bool
    /// Says why the number is old: by default, the server couldn't be reached.
    var staleSymbolName = "wifi.slash"
    /// Shown instead of the time, and of "Cached" before it.
    var text: String?

    @Environment(\.widgetRefreshButton) private var refreshButton

    var body: some View {
        HStack(spacing: 4) {
            if isStale {
                Image(systemName: staleSymbolName)
                    .font(.system(size: 9, weight: .medium))
                if text == nil {
                    Text("Cached")
                    Text("·")
                }
            }
            if let text {
                Text(text)
                    .monospacedDigit()
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(fetchedAt, format: .dateTime.hour().minute())
                    .monospacedDigit()
                    .fixedSize()
            }
            if let refreshButton {
                Spacer(minLength: 4)
                refreshButton
            }
        }
        .font(.system(size: 10, weight: .medium))
        .foregroundStyle(isStale ? SwissTheme.warning : SwissTheme.inkMuted)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
    }
}

/// The refresh button alone, for a widget that has no number and so no timestamp footer.
struct WidgetRefreshRow: View {
    @Environment(\.widgetRefreshButton) private var refreshButton

    var body: some View {
        if let refreshButton {
            refreshButton
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
}

/// When a widget's number is from, in words. A number of another day always comes with its date.
struct WidgetNumberTime {
    let fetchedAt: Date
    /// When the widget is shown: a timeline entry's date, which can be long after the number.
    let now: Date
    let locale: Locale
    let timeZone: TimeZone

    private var style: Date.FormatStyle {
        Date.FormatStyle(locale: locale, timeZone: timeZone)
    }

    var isToday: Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.isDate(fetchedAt, inSameDayAs: now)
    }

    var time: String {
        fetchedAt.formatted(style.hour().minute())
    }

    /// Doesn't break across lines.
    var day: String {
        plainDay.replacing(" ", with: "\u{00A0}")
    }

    private var plainDay: String {
        fetchedAt.formatted(style.month(.abbreviated).day())
    }

    /// The time, after the date when that isn't today.
    var text: String {
        isToday
            ? time
            : fetchedAt.formatted(style.month(.abbreviated).day().hour().minute()).replacing(plainDay, with: day)
    }
}

/// The refresh symbol inside the widget's refresh button. The button itself (`Button(intent:)`) is built
/// by the widget configuration, so these views stay free of App Intents and render in snapshot tests.
struct WidgetRefreshGlyph: View {
    var body: some View {
        Image(systemName: "arrow.clockwise")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(SwissTheme.cobalt)
            .frame(width: 22, height: 22)
            .background(SwissTheme.cobaltTint, in: Circle())
            .contentShape(Circle())
            .accessibilityLabel(Text("Refresh"))
    }
}

private struct WidgetRefreshButtonKey: EnvironmentKey {
    static var defaultValue: AnyView? { nil }
}

extension EnvironmentValues {
    /// Refresh control for the timestamp footer; nil hides it.
    var widgetRefreshButton: AnyView? {
        get { self[WidgetRefreshButtonKey.self] }
        set { self[WidgetRefreshButtonKey.self] = newValue }
    }
}

extension View {
    /// Widgets use fixed point sizes sized to their families: cap Dynamic Type at xxLarge (system text
    /// styles inside still grow up to there) and let text shrink a little before it truncates.
    func widgetTextLimits() -> some View {
        dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .minimumScaleFactor(0.8)
    }
}
