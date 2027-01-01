import SwiftUI
import UjelangCore
import UjelangDesign

/// Dashboard card of a site with a monthly target: how far the calendar month is, and where it is heading. It
/// means this month whatever range the dashboard shows.
struct TargetCard: View {
    /// The line under the figures; the widget says the same.
    typealias Status = TargetProgress.Status

    let target: SiteTarget
    /// `nil` until the month's visits are there, and when the server doesn't give them.
    let progress: TargetProgress?

    @Environment(\.locale) private var locale

    /// `nil` on the 1st, before there is a pace to go by.
    static func status(of progress: TargetProgress) -> Status? {
        progress.status
    }

    /// "19th", "19.": a day of the month as the language counts.
    static func ordinal(_ day: Int, locale: Locale) -> String {
        TargetProgress.ordinal(day, locale: locale)
    }

    /// How much of the ring is drawn: full at the target, never more.
    static func ringFraction(of progress: TargetProgress?) -> Double {
        min(max(progress?.fraction ?? 0, 0), 1)
    }

    private var figures: String {
        let goal = MetricFormatter.integer(target.monthlyVisits, locale: locale)
        guard let progress else {
            return String(localized: "Target: \(goal) visits")
        }
        return String(localized: "\(MetricFormatter.integer(progress.visits, locale: locale)) of \(goal) visits this month")
    }

    private var statusText: String? {
        switch progress.flatMap(Self.status) {
        case let .onTrack(forecast)?:
            String(localized: "On track for about \(MetricFormatter.integer(forecast, locale: locale))")
        case let .behind(forecast)?:
            String(localized: "Heading for about \(MetricFormatter.integer(forecast, locale: locale))")
        case let .reached(day)?:
            String(localized: "Reached on the \(Self.ordinal(day, locale: locale))")
        case nil:
            nil
        }
    }

    private var tint: Color {
        progress?.isReached == true ? SwissTheme.positive : SwissTheme.cobalt
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                SwissIconBadge(
                    systemImage: "target",
                    tint: SwissTheme.cobalt,
                    background: SwissTheme.cobaltTint,
                    size: 26,
                    iconScale: 0.48
                )
                SwissKicker(String(localized: "This Month"))
                    .accessibilityAddTraits(.isHeader)
            }

            SwissAdaptiveStack(spacing: 14, columnSpacing: 12) {
                ring
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: figures)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(SwissTheme.inkPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let statusText {
                        Text(verbatim: statusText)
                            .font(.footnote)
                            .foregroundStyle(progress?.isReached == true ? SwissTheme.positive : SwissTheme.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .combine)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .swissCard(cornerRadius: 16)
    }

    /// Decoration: the figures next to it say the same.
    private var ring: some View {
        ZStack {
            Circle()
                .stroke(SwissTheme.surfaceSubtle, lineWidth: 7)
            Circle()
                .trim(from: 0, to: Self.ringFraction(of: progress))
                .stroke(tint, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                .rotationEffect(.degrees(-90))
            if progress?.isReached == true {
                Image(systemName: "checkmark")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(tint)
            }
        }
        .frame(width: 52, height: 52)
        .padding(3.5)
        .accessibilityHidden(true)
    }
}
