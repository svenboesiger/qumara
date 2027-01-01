import SwiftUI
import UjelangCore
import UjelangDesign
import WidgetKit

/// Pure SwiftUI widget view for `LiveVisitorsWidget` in `.systemSmall`, `.accessoryCircular` and
/// `.accessoryInline`. iOS limits how often a widget may refresh, so every size shows the number's time.
struct LiveVisitorsWidgetView: View {
    /// Marks an older number. Usually its time has just run out, so it isn't the "no connection" symbol.
    private static let staleSymbolName = "clock"

    let entry: LiveWidgetEntryData
    /// The date of the timeline entry.
    let now: Date
    private let familyOverride: WidgetFamily?

    @Environment(\.widgetFamily) private var environmentFamily
    @Environment(\.locale) private var locale
    @Environment(\.timeZone) private var timeZone

    init(entry: LiveWidgetEntryData, now: Date, familyOverride: WidgetFamily? = nil) {
        self.entry = entry
        self.now = now
        self.familyOverride = familyOverride
    }

    private var numberTime: WidgetNumberTime {
        WidgetNumberTime(fetchedAt: entry.fetchedAt, now: now, locale: locale, timeZone: timeZone)
    }

    /// Only an older number says "as of": it isn't live any more.
    private var timeText: String {
        entry.isStale ? String(localized: "as of \(numberTime.text)") : numberTime.text
    }

    private var isUnavailable: Bool {
        entry.status.noDataReason == .unavailable
    }

    private var symbolName: String {
        if isUnavailable { return "person.2.slash" }
        return entry.isStale ? Self.staleSymbolName : "person.2.fill"
    }

    var body: some View {
        switch familyOverride ?? environmentFamily {
        case .accessoryCircular:
            accessoryCircularView
        case .accessoryInline:
            accessoryInlineView
        default:
            systemSmallView
        }
    }

    private var systemSmallView: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                // Next to a visitor count the site's colored dot reads as "live".
                if !entry.isStale {
                    Circle()
                        .fill(SwissSiteAccent.color(for: entry.siteID))
                        .frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                }

                SwissKicker(entry.siteName, size: 9.5, tracking: 0.5)
                    .minimumScaleFactor(0.85)

                Spacer(minLength: 4)

                WidgetStatusTag(isDemo: entry.isDemo, isStale: false)
            }

            if let reason = entry.status.noDataReason {
                Spacer(minLength: 4)
                WidgetNoDataView(reason: reason)
                Spacer(minLength: 0)
                if isUnavailable {
                    WidgetRefreshRow()
                }
            } else {
                Text(MetricFormatter.integer(entry.visitors))
                    .font(.system(size: 34, weight: .bold))
                    .tracking(-0.5)
                    .monospacedDigit()
                    .foregroundStyle(SwissTheme.inkPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .widgetAccentable()
                Text(entry.isStale ? String(localized: "Visitors in 30 min") : String(localized: "Visitors in the last 30 min"))
                    .font(.system(size: 11))
                    .foregroundStyle(SwissTheme.inkSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 2)

                WidgetTimestampFooter(
                    fetchedAt: entry.fetchedAt, isStale: entry.isStale, staleSymbolName: Self.staleSymbolName, text: timeText
                )
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText(time: numberTime))
    }

    private var accessoryCircularView: some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 0) {
                if entry.isDemo {
                    Text("DEMO")
                        .font(.system(size: 8, weight: .bold))
                } else if entry.status.noDataReason == nil, !numberTime.isToday {
                    // No room for the symbol as well.
                    Text(numberTime.day)
                        .font(.system(size: 9, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                } else {
                    Image(systemName: symbolName)
                        .font(.system(size: entry.status.noDataReason == nil ? 11 : 16, weight: .semibold))
                }
                if entry.status.noDataReason == nil {
                    Text(MetricFormatter.compactInteger(entry.visitors))
                        .font(.system(size: 18, weight: .bold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.55)
                        .widgetAccentable()
                    Text(numberTime.time)
                        .font(.system(size: 9, weight: .semibold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                } else if !isUnavailable {
                    Text("Open")
                        .font(.system(size: 10, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            .padding(5)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText(time: numberTime))
    }

    private var accessoryInlineView: some View {
        Label(inlineText, systemImage: symbolName)
            .font(.subheadline)
            .minimumScaleFactor(0.75)
            .allowsTightening(true)
            .lineLimit(1)
            .accessibilityLabel(accessibilityText(time: numberTime))
    }

    /// The site's name comes last: when the line is too long, the number and its time stay.
    private var inlineText: String {
        if isUnavailable {
            return String(localized: "No live data") + " · " + entry.siteName
        }
        if entry.status.noDataReason != nil {
            return String(localized: "\(entry.siteName): open Qumara")
        }
        let demoPrefix = entry.isDemo ? String(localized: "DEMO") + " · " : ""
        return "\(demoPrefix)\(MetricFormatter.integer(entry.visitors)) · \(timeText) · \(entry.siteName)"
    }

    /// Not private for the tests, which can't read what VoiceOver says from an image.
    func accessibilityText(time: WidgetNumberTime) -> String {
        if let reason = entry.status.noDataReason {
            return "\(entry.siteName): \(WidgetNoDataView.message(for: reason))"
        }
        let visitors = MetricFormatter.integer(entry.visitors)
        if entry.isStale {
            let numbers = String(localized: "\(entry.siteName), visitors in 30 minutes: \(visitors), as of \(time.text)")
            return String(localized: "Older number. \(numbers)")
        }
        let numbers = String(localized: "\(entry.siteName), visitors in the last 30 minutes: \(visitors), as of \(time.text)")
        return entry.isDemo ? String(localized: "Demo data. \(numbers)") : numbers
    }
}
