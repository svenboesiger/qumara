import SwiftUI
import UjelangCore
import UjelangDesign
import WidgetKit

/// Pure SwiftUI widget view for `SiteKPIWidget` across `.systemSmall`, `.accessoryCircular`,
/// `.accessoryRectangular`, and `.accessoryInline`, and for the Watch also `.accessoryCorner`.
struct SiteKPIWidgetView: View {
    let entry: SiteWidgetEntryData
    private let metric: SiteMetric
    /// The date of the timeline entry, on the Watch only: there every size shows the number's time. A Watch may leave
    /// a complication alone for hours.
    private let now: Date?
    private let familyOverride: WidgetFamily?

    @Environment(\.widgetFamily) private var environmentFamily
    @Environment(\.locale) private var locale
    @Environment(\.timeZone) private var timeZone

    init(entry: SiteWidgetEntryData, metric: SiteMetric = .visits, now: Date? = nil, familyOverride: WidgetFamily? = nil) {
        self.entry = entry
        self.metric = metric
        self.now = now
        self.familyOverride = familyOverride
    }

    private var family: WidgetFamily {
        familyOverride ?? environmentFamily
    }

    /// The amount to show instead of visits; `nil` when visits are chosen or the server names no revenue.
    /// Long amounts go without decimals to stay readable.
    private var revenueText: String? {
        entry.shownRevenue(for: metric).map {
            GoalSummary.formatRevenue($0, currencyCode: entry.currencyCode, wholeUnits: abs($0) >= 10_000)
        }
    }

    /// `nil` where the time isn't shown: on the iPhone, and without a number.
    private var numberTime: WidgetNumberTime? {
        guard let now, entry.status.noDataReason == nil else { return nil }
        return WidgetNumberTime(fetchedAt: entry.fetchedAt, now: now, locale: locale, timeZone: timeZone)
    }

    /// On the Watch the number can also be old because the day is over.
    private var staleSymbolName: String { now == nil ? "wifi.slash" : "clock" }

    private var visitsText: String {
        String(localized: "\(entry.visitsToday) visits")
    }

    var body: some View {
        switch family {
        case .accessoryRectangular:
            accessoryRectangularView
        case .accessoryInline:
            accessoryInlineView
        case .accessoryCircular:
            accessoryCircularView
        #if os(watchOS)
        case .accessoryCorner:
            accessoryCornerView
        #endif
        default:
            systemSmallView
        }
    }

    private var systemSmallView: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Circle()
                    .fill(SwissSiteAccent.color(for: entry.siteID))
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)

                SwissKicker(entry.siteName, size: 9.5, tracking: 0.5)
                    .minimumScaleFactor(0.85)

                Spacer(minLength: 4)

                WidgetStatusTag(isDemo: entry.isDemo, isStale: entry.isStale)
            }

            if let reason = entry.status.noDataReason {
                Spacer(minLength: 4)
                WidgetNoDataView(reason: reason)
                Spacer(minLength: 0)
            } else {
                kpiStack
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        accessibilityText(time: numberTime)
    }

    /// Not private for the tests, which can't read what VoiceOver says from an image.
    func accessibilityText(time: WidgetNumberTime?) -> String {
        guard let time, !entry.isDemo else { return plainAccessibilityText }
        // "today" would be wrong.
        guard time.isToday else {
            return String(localized: "Older number. \(entry.siteName): \(revenueText ?? visitsText), as of \(time.text)")
        }
        return String(localized: "\(plainAccessibilityText), as of \(time.text)")
    }

    private var plainAccessibilityText: String {
        if let reason = entry.status.noDataReason {
            return "\(entry.siteName): \(WidgetNoDataView.message(for: reason))"
        }
        let numbers = if let revenueText {
            String(localized: "\(entry.siteName): \(revenueText) revenue today, \(visitsText), \(entry.delta.accessibilityText)")
        } else {
            String(
                localized: "\(entry.siteName): \(MetricFormatter.integer(entry.visitsToday)) visits today, \(entry.delta.accessibilityText)"
            )
        }
        return entry.isDemo ? String(localized: "Demo data. \(numbers)") : numbers
    }

    @ViewBuilder
    private var kpiStack: some View {
        if let revenueText {
            revenueStack(revenueText)
        } else {
            visitsStack
        }
    }

    /// The change and the 7-day trend are about visits: the change stands beside the visits here, and the
    /// trend is left out.
    @ViewBuilder
    private func revenueStack(_ revenueText: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(revenueText)
                .font(.system(size: 28, weight: .bold))
                .tracking(-0.5)
                .monospacedDigit()
                .foregroundStyle(SwissTheme.inkPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .widgetAccentable()
            Text("Revenue today")
                .font(.system(size: 11))
                .foregroundStyle(SwissTheme.inkSecondary)
                .lineLimit(1)
        }

        Spacer(minLength: 2)

        // The longer German text doesn't fit beside the change on the smallest iPhones.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 5) { visitsAndChange }
            VStack(alignment: .leading, spacing: 2) { visitsAndChange }
        }

        WidgetTimestampFooter(fetchedAt: entry.fetchedAt, isStale: entry.isStale)
    }

    @ViewBuilder
    private var visitsAndChange: some View {
        Text(visitsText)
            .font(.system(size: 11, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(SwissTheme.inkSecondary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
        WidgetDeltaBadge(delta: entry.delta)
    }

    @ViewBuilder
    private var visitsStack: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(MetricFormatter.integer(entry.visitsToday))
                .font(.system(size: 28, weight: .bold))
                .tracking(-0.5)
                .monospacedDigit()
                .foregroundStyle(SwissTheme.inkPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .widgetAccentable()

            HStack(spacing: 5) {
                WidgetDeltaBadge(delta: entry.delta)
                Text("today")
                    .font(.system(size: 11))
                    .foregroundStyle(SwissTheme.inkSecondary)
                    .lineLimit(1)
            }
        }

        Spacer(minLength: 2)

        WidgetSparklineView(points: entry.sparkline)
            .frame(minHeight: 20, maxHeight: 36)

        WidgetTimestampFooter(fetchedAt: entry.fetchedAt, isStale: entry.isStale)
    }

    private var accessoryRectangularView: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(entry.siteName)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)

                Spacer(minLength: 4)

                if entry.isDemo {
                    Text("DEMO")
                        .font(.system(size: 9, weight: .bold))
                } else if entry.isStale {
                    Image(systemName: staleSymbolName)
                        .font(.caption2)
                }
            }

            if let reason = entry.status.noDataReason {
                Text(WidgetNoDataView.message(for: reason))
                    .font(.caption2)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
            } else {
                rectangularValues
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    @ViewBuilder
    private var rectangularValues: some View {
        if let revenueText {
            Text(revenueText)
                .font(.title3.weight(.bold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .widgetAccentable()

            rectangularCaption(today: Text("Revenue today"), otherDay: Text("Revenue"))
        } else {
            rectangularVisits
        }
    }

    @ViewBuilder
    private var rectangularVisits: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(MetricFormatter.integer(entry.visitsToday))
                .font(.title3.weight(.bold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .widgetAccentable()

            Text(entry.delta.formatted)
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
        }

        rectangularCaption(today: Text("Visits today"), otherDay: Text("Visits"))
    }

    @ViewBuilder
    private func rectangularCaption(today: Text, otherDay: Text) -> some View {
        Group {
            if let numberTime {
                Text("\(numberTime.isToday ? today : otherDay) · \(numberTime.text)")
                    .minimumScaleFactor(0.7)
            } else {
                today
            }
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    /// Lock Screen / StandBy circle: compact visits with the trend arrow (M5.2), or compact revenue with its currency.
    private var accessoryCircularView: some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 0) {
                if entry.status.noDataReason != nil {
                    Image(systemName: "chart.xyaxis.line")
                        .font(.system(size: 16, weight: .semibold))
                    Text("Open")
                        .font(.system(size: 10, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                } else {
                    if let numberTime, !numberTime.isToday, !entry.isDemo {
                        // No room for the symbol as well.
                        Text(numberTime.day)
                            .font(.system(size: 9, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    } else {
                        Image(systemName: circularSymbolName)
                            .font(.system(size: 11, weight: .bold))
                    }
                    Text(MetricFormatter.compactInteger(circularRevenue ?? entry.visitsToday))
                        .font(.system(size: 16, weight: .bold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.55)
                        .widgetAccentable()
                    Text(circularCaption)
                        .font(.system(size: 8, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            .padding(5)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var circularSymbolName: String {
        if entry.isStale, now != nil { return staleSymbolName }
        return circularRevenue == nil ? circularArrowSymbol : "banknote"
    }

    private var circularRevenue: Int? {
        entry.shownRevenue(for: metric).flatMap { Int(exactly: $0.rounded()) }
    }

    private var circularCaption: String {
        if entry.isDemo { return String(localized: "DEMO") }
        if let numberTime { return numberTime.time }
        guard circularRevenue != nil else { return String(localized: "today") }
        return entry.currencyCode ?? String(localized: "Revenue")
    }

    private var circularArrowSymbol: String {
        switch entry.delta.direction {
        case .up: "arrow.up.right"
        case .down: "arrow.down.right"
        case .flat: "arrow.right"
        case .new: "sparkle"
        }
    }

    @ViewBuilder
    private var accessoryInlineView: some View {
        let label = Label(inlineText, systemImage: revenueText == nil ? "chart.xyaxis.line" : "banknote")
            .font(.subheadline)
            .minimumScaleFactor(0.75)
            .allowsTightening(true)
            .lineLimit(1)
        if now == nil {
            label
        } else {
            label.accessibilityLabel(accessibilityText)
        }
    }

    #if os(watchOS)
    /// The number in the corner of the face, with its time and the site along the edge.
    private var accessoryCornerView: some View {
        cornerNumber
            .widgetCurvesContent()
            .widgetLabel {
                Text(cornerText(time: numberTime))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityText)
    }
    #endif

    /// Not private for the snapshots: iOS has no corners.
    @ViewBuilder
    var cornerNumber: some View {
        if entry.status.noDataReason != nil {
            Image(systemName: "chart.xyaxis.line")
                .font(.system(size: 20, weight: .semibold))
        } else {
            Text(MetricFormatter.compactInteger(circularRevenue ?? entry.visitsToday))
                .font(.system(size: 22, weight: .bold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .widgetAccentable()
        }
    }

    /// The site's name comes last: when the line is too long, the time stays.
    func cornerText(time: WidgetNumberTime?) -> String {
        guard let time else { return inlineText }
        return "\(entry.isDemo ? String(localized: "DEMO") : time.text) · \(entry.siteName)"
    }

    private var inlineText: String {
        if entry.status.noDataReason != nil {
            return String(localized: "\(entry.siteName): open Qumara")
        }
        let demoPrefix = entry.isDemo ? String(localized: "DEMO") + " · " : ""
        if let numberTime {
            // As in the corner. Without the change, and without the time of another day: they would push the name out.
            let time = entry.isDemo ? "" : "\(numberTime.isToday ? numberTime.time : numberTime.day) · "
            return "\(demoPrefix)\(revenueText ?? MetricFormatter.integer(entry.visitsToday)) · \(time)\(entry.siteName)"
        }
        if let revenueText {
            return "\(demoPrefix)\(entry.siteName) \(revenueText)"
        }
        return "\(demoPrefix)\(entry.siteName) \(MetricFormatter.integer(entry.visitsToday)) \(entry.delta.formatted)"
    }
}
