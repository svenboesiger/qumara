import SwiftUI
import UjelangCore
import UjelangDesign
import WidgetKit

/// Pure SwiftUI widget view for `GoalsWidget` in `.systemSmall` and `.accessoryRectangular`: today's
/// conversions of all goals, their rate, and revenue when there is some.
struct GoalsWidgetView: View {
    let entry: GoalsWidgetEntryData
    /// The date of the timeline entry.
    let now: Date
    private let familyOverride: WidgetFamily?

    @Environment(\.widgetFamily) private var environmentFamily
    @Environment(\.locale) private var locale
    @Environment(\.timeZone) private var timeZone

    init(entry: GoalsWidgetEntryData, now: Date, familyOverride: WidgetFamily? = nil) {
        self.entry = entry
        self.now = now
        self.familyOverride = familyOverride
    }

    /// Long amounts go without decimals to stay readable, as in the site widget.
    private var revenueText: String? {
        entry.shownRevenue.map {
            GoalSummary.formatRevenue($0, currencyCode: entry.currencyCode, wholeUnits: $0 >= 10_000)
        }
    }

    private var numberTime: WidgetNumberTime {
        WidgetNumberTime(fetchedAt: entry.fetchedAt, now: now, locale: locale, timeZone: timeZone)
    }

    /// Names the day when the number isn't today's.
    private var caption: String {
        numberTime.isToday ? String(localized: "Conversions today") : String(localized: "Conversions, \(numberTime.day)")
    }

    private var rateText: String? {
        entry.conversionRate.map { MetricFormatter.percent($0) }
    }

    var body: some View {
        switch familyOverride ?? environmentFamily {
        case .accessoryRectangular:
            accessoryRectangularView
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
            } else if !entry.hasGoals {
                Spacer(minLength: 4)
                WidgetNoGoalsView()
                Spacer(minLength: 0)
                WidgetRefreshRow()
            } else {
                conversionsStack
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText(time: numberTime))
    }

    @ViewBuilder
    private var conversionsStack: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(MetricFormatter.integer(entry.conversionsToday))
                .font(.system(size: 28, weight: .bold))
                .tracking(-0.5)
                .monospacedDigit()
                .foregroundStyle(SwissTheme.inkPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .widgetAccentable()
            Text(caption)
                .font(.system(size: 11))
                .foregroundStyle(SwissTheme.inkSecondary)
                .lineLimit(1)
        }

        Spacer(minLength: 2)

        VStack(alignment: .leading, spacing: 2) {
            if let rateText {
                Text("\(rateText) conversion rate")
            }
            if let revenueText {
                Text("\(revenueText) revenue")
            }
        }
        .font(.system(size: 11, weight: .medium))
        .monospacedDigit()
        .foregroundStyle(SwissTheme.inkSecondary)
        .lineLimit(1)
        .minimumScaleFactor(0.7)

        WidgetTimestampFooter(
            fetchedAt: entry.fetchedAt, isStale: entry.isStale, staleSymbolName: numberTime.isToday ? "wifi.slash" : "clock"
        )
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
                    Image(systemName: numberTime.isToday ? "wifi.slash" : "clock")
                        .font(.caption2)
                }
            }

            if let reason = entry.status.noDataReason {
                Text(WidgetNoDataView.message(for: reason))
                    .font(.caption2)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
            } else if !entry.hasGoals {
                Text(WidgetNoGoalsView.message)
                    .font(.caption2)
                    .lineLimit(1)
            } else {
                rectangularValues
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText(time: numberTime))
    }

    @ViewBuilder
    private var rectangularValues: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(MetricFormatter.integer(entry.conversionsToday))
                .font(.title3.weight(.bold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .widgetAccentable()

            if let rateText {
                Text(rateText)
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
            }
        }

        Text(revenueText.map { caption + " · " + $0 } ?? caption)
            .font(.caption2)
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }

    /// Not private for the tests, which can't read what VoiceOver says from an image.
    func accessibilityText(time: WidgetNumberTime) -> String {
        if let reason = entry.status.noDataReason {
            return "\(entry.siteName): \(WidgetNoDataView.message(for: reason))"
        }
        guard entry.hasGoals else {
            return "\(entry.siteName): \(WidgetNoGoalsView.message)"
        }
        let conversions = MetricFormatter.integer(entry.conversionsToday)
        var parts = [
            time.isToday
                ? String(localized: "\(entry.siteName), conversions today: \(conversions)")
                : String(localized: "\(entry.siteName), conversions on \(time.day): \(conversions)"),
        ]
        if let rateText {
            parts.append(String(localized: "\(rateText) conversion rate"))
        }
        if let revenueText {
            parts.append(String(localized: "\(revenueText) revenue"))
        }
        if entry.isStale {
            parts.append(String(localized: "as of \(time.time)"))
        }
        let numbers = parts.joined(separator: ", ")
        if entry.isStale {
            return String(localized: "Older number. \(numbers)")
        }
        return entry.isDemo ? String(localized: "Demo data. \(numbers)") : numbers
    }
}
