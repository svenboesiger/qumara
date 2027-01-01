import SwiftUI
import UjelangCore
import UjelangDesign
import WidgetKit

/// Pure SwiftUI widget view for `TargetWidget` in `.systemSmall` (ring, figures, forecast line) and
/// `.accessoryCircular` (ring with the percentage): how far the calendar month is towards the site's target.
struct TargetWidgetView: View {
    let entry: TargetWidgetEntryData
    /// The date of the timeline entry.
    let now: Date
    private let familyOverride: WidgetFamily?

    @Environment(\.widgetFamily) private var environmentFamily
    @Environment(\.locale) private var locale
    @Environment(\.timeZone) private var timeZone

    init(entry: TargetWidgetEntryData, now: Date, familyOverride: WidgetFamily? = nil) {
        self.entry = entry
        self.now = now
        self.familyOverride = familyOverride
    }

    /// How much of the ring is drawn: full at the target, never more.
    static func ringFraction(of progress: TargetProgress?) -> Double {
        min(max(progress?.fraction ?? 0, 0), 1)
    }

    /// "64%": rounded down, so that it says 100 only at the target; no more than three digits.
    static func percentText(of progress: TargetProgress, locale: Locale) -> String {
        let percent = min(max((progress.fraction * 100).rounded(.down), 0), 999)
        return (percent / 100).formatted(.percent.precision(.fractionLength(0)).locale(locale))
    }

    private var numberTime: WidgetNumberTime {
        WidgetNumberTime(fetchedAt: entry.fetchedAt, now: now, locale: locale, timeZone: timeZone)
    }

    private var isReached: Bool {
        entry.progress?.isReached == true
    }

    private var targetText: String {
        targetText(locale: locale)
    }

    private func targetText(locale: Locale) -> String {
        MetricFormatter.integer(entry.target ?? 0, locale: locale)
    }

    /// A figure beside the ring: in full up to six digits, shorter from a million on ("1.2M").
    static func figure(_ value: Int, locale: Locale) -> String {
        value < 1_000_000 ? MetricFormatter.integer(value, locale: locale) : MetricFormatter.compactInteger(value, locale: locale)
    }

    /// The line under the figures, as on the dashboard's card; `nil` on the 1st.
    private func statusText(locale: Locale) -> String? {
        switch entry.progress?.status {
        case let .onTrack(forecast)?:
            String(localized: "On track for about \(MetricFormatter.integer(forecast, locale: locale))")
        case let .behind(forecast)?:
            String(localized: "Heading for about \(MetricFormatter.integer(forecast, locale: locale))")
        case let .reached(day)?:
            String(localized: "Reached on the \(TargetProgress.ordinal(day, locale: locale))")
        case nil:
            nil
        }
    }

    var body: some View {
        switch familyOverride ?? environmentFamily {
        case .accessoryCircular:
            accessoryCircularView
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
            } else if let progress = entry.progress {
                figures(progress)
            } else {
                // The server doesn't give the month's visits.
                Spacer(minLength: 4)
                Text("Target: \(targetText) visits")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(SwissTheme.inkSecondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                WidgetRefreshRow()
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText(time: numberTime))
    }

    @ViewBuilder
    private func figures(_ progress: TargetProgress) -> some View {
        HStack(spacing: 9) {
            ring(progress, lineWidth: 6)
                .frame(width: 42, height: 42)
                .padding(3)

            VStack(alignment: .leading, spacing: 1) {
                Text(Self.figure(progress.visits, locale: locale))
                    .font(.system(size: 22, weight: .bold))
                    .tracking(-0.4)
                    .monospacedDigit()
                    .foregroundStyle(SwissTheme.inkPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .widgetAccentable()
                Text("of \(Self.figure(entry.target ?? 0, locale: locale)) visits")
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(SwissTheme.inkSecondary)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.top, 2)
        // Its height is the ring's: the column doesn't offer it less, which would shrink the figures.
        .fixedSize(horizontal: false, vertical: true)

        Spacer(minLength: 2)

        if let statusText = statusText(locale: locale) {
            Text(statusText)
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(isReached ? SwissTheme.positive : SwissTheme.inkSecondary)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .fixedSize(horizontal: false, vertical: true)
        }

        WidgetTimestampFooter(
            fetchedAt: entry.fetchedAt, isStale: entry.isStale, staleSymbolName: numberTime.isToday ? "wifi.slash" : "clock",
            // A month to date of another day comes with that day; its time adds little and takes a second line.
            text: numberTime.isToday ? nil : numberTime.day
        )
    }

    /// Decoration: the figures next to it say the same.
    private func ring(_ progress: TargetProgress?, lineWidth: CGFloat) -> some View {
        let tint = isReached ? SwissTheme.positive : SwissTheme.cobalt
        return ZStack {
            Circle()
                .stroke(SwissTheme.surfaceSubtle, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: Self.ringFraction(of: progress))
                .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .widgetAccentable()
            if isReached {
                Image(systemName: "checkmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(tint)
                    .widgetAccentable()
            }
        }
        .accessibilityHidden(true)
    }

    private var accessoryCircularView: some View {
        ZStack {
            AccessoryWidgetBackground()
            if let progress = entry.progress, entry.status.noDataReason == nil {
                Circle()
                    .stroke(.primary.opacity(0.25), lineWidth: 5)
                    .padding(2.5)
                Circle()
                    .trim(from: 0, to: Self.ringFraction(of: progress))
                    .stroke(.primary, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(2.5)
                    .widgetAccentable()
                VStack(spacing: 0) {
                    if entry.isDemo {
                        Text("DEMO")
                            .font(.system(size: 7.5, weight: .bold))
                    } else if entry.isStale {
                        Image(systemName: numberTime.isToday ? "wifi.slash" : "clock")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    Text(Self.percentText(of: progress, locale: locale))
                        .font(.system(size: 15, weight: .bold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.55)
                }
                .padding(.horizontal, 11)
            } else {
                VStack(spacing: 0) {
                    Image(systemName: "target")
                        .font(.system(size: 16, weight: .semibold))
                    Text("Open")
                        .font(.system(size: 10, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .padding(5)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText(time: numberTime))
    }

    /// Not private for the tests, which can't read what VoiceOver says from an image. The numbers are written as
    /// `time` writes its own.
    func accessibilityText(time: WidgetNumberTime) -> String {
        if let reason = entry.status.noDataReason {
            return "\(entry.siteName): \(WidgetNoDataView.message(for: reason))"
        }
        let targetText = targetText(locale: time.locale)
        guard let progress = entry.progress else {
            return "\(entry.siteName): " + String(localized: "Target: \(targetText) visits")
        }
        let visits = MetricFormatter.integer(progress.visits, locale: time.locale)
        var parts = [String(localized: "\(entry.siteName): \(visits) of \(targetText) visits this month")]
        if let statusText = statusText(locale: time.locale) {
            parts.append(statusText)
        }
        if entry.isStale {
            parts.append(String(localized: "as of \(time.text)"))
        }
        let numbers = parts.joined(separator: ", ")
        if entry.isStale {
            return String(localized: "Older number. \(numbers)")
        }
        return entry.isDemo ? String(localized: "Demo data. \(numbers)") : numbers
    }
}
