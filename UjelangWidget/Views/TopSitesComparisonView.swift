import SwiftUI
import UjelangCore
import UjelangDesign
import WidgetKit

extension TopSitesWidgetView {
    static var background: LinearGradient {
        LinearGradient(colors: [SwissTheme.comparisonTop, SwissTheme.comparisonBottom], startPoint: .top, endPoint: .bottom)
    }
}

/// Top Sites in the medium size: the total on the left, a bar per site on the right.
struct TopSitesComparisonView: View {
    let entry: TopSitesWidgetEntryData
    let sites: [SiteOverviewItem]

    private var total: VisitsComparison { VisitsComparison(total: sites) }
    /// One scale for all rows, so that their bars compare.
    private var scale: Int { sites.map { VisitsComparison($0).extent }.max() ?? 0 }

    var body: some View {
        HStack(spacing: 10) {
            totalColumn
                .frame(width: 86, alignment: .leading)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(ComparisonText.spoken(entry, total: total))
            siteColumn
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var totalColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            ComparisonPeriodLabel(entry: entry)
            ComparisonTotal(comparison: total, size: 52)
            Spacer(minLength: 2)
            HStack(spacing: 5) {
                ComparisonTime(entry: entry)
                WidgetStatusTag(isDemo: entry.isDemo, isStale: false)
            }
        }
    }

    private var siteColumn: some View {
        VStack(alignment: .leading, spacing: sites.count < 3 ? 20 : 0) {
            ForEach(Array(sites.enumerated()), id: \.element.id) { index, site in
                if index > 0, sites.count >= 3 {
                    Spacer(minLength: 2)
                }
                Link(destination: DeepLinkRoute.site(profileID: entry.profileID, siteID: site.id).url) {
                    row(site)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func row(_ site: SiteOverviewItem) -> some View {
        let comparison = VisitsComparison(site)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(site.label)
                    .font(.system(size: 12.5, weight: .medium))
                    .modifier(ComparisonInk(.primary))
                    .truncationMode(.tail)
                    // Names of different length keep one size.
                    .minimumScaleFactor(1)
                Spacer(minLength: 2)
                if let change = comparison.change {
                    Text(ComparisonText.change(change))
                        .font(.system(size: 11, weight: .semibold))
                        .modifier(ComparisonInk(.change(change)))
                        .fixedSize()
                }
                Text(MetricFormatter.integer(site.visits))
                    .font(.system(size: 13.5, weight: .semibold))
                    .modifier(ComparisonInk(.primary))
                    .fixedSize()
            }
            .monospacedDigit()
            .lineLimit(1)
            ComparisonBar(comparison: comparison, scale: scale, height: 5)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ComparisonText.spoken(site.label, comparison))
    }
}

/// Top Sites in the small size: the total of the same sites, with one bar.
struct TopSitesTotalView: View {
    let entry: TopSitesWidgetEntryData
    let sites: [SiteOverviewItem]

    @Environment(\.widgetRefreshButton) private var refreshButton

    private var total: VisitsComparison { VisitsComparison(total: sites) }

    var body: some View {
        ViewThatFits(in: .vertical) {
            content(size: 52, padding: 16)
            content(size: 40, padding: 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func content(size: CGFloat, padding: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 4) {
                        ComparisonPeriodLabel(entry: entry)
                        Spacer(minLength: 4)
                        Text("\(sites.count) sites")
                            .font(.system(size: 12))
                            .modifier(ComparisonInk(.secondary))
                            .lineLimit(1)
                    }
                    ComparisonPeriodLabel(entry: entry)
                }
                ComparisonTotal(comparison: total, size: size)
                Spacer(minLength: 3)
                ComparisonBar(comparison: total, scale: total.extent, height: 7)
                Spacer(minLength: 3)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(ComparisonText.spoken(entry, total: total))

            HStack(spacing: 5) {
                ComparisonTime(entry: entry)
                    .accessibilityHidden(true)
                Spacer(minLength: 2)
                WidgetStatusTag(isDemo: entry.isDemo, isStale: false)
                    .accessibilityHidden(true)
                refreshButton
            }
        }
        .padding(padding)
    }
}

// MARK: - Parts

private struct ComparisonPeriodLabel: View {
    let entry: TopSitesWidgetEntryData

    var body: some View {
        HStack(spacing: 3) {
            if entry.scope == .favourites {
                Image(systemName: "star.fill")
                    .font(.system(size: 9))
            }
            Text(entry.period.displayTitle)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .modifier(ComparisonInk(.secondary))
    }
}

/// The number, "visits", and what it was before.
private struct ComparisonTotal: View {
    let comparison: VisitsComparison
    let size: CGFloat

    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(MetricFormatter.compactInteger(comparison.current))
                .font(.system(size: size, weight: .semibold))
                .tracking(-size * 0.03)
                .modifier(ComparisonInk(.primary))
                .lineLimit(1)
                .minimumScaleFactor(0.35)
                .fixedSize(horizontal: false, vertical: true)
                // Digits have no descenders: less than the line's height is enough.
                .frame(height: size * 0.9)
            Text(comparison.current == 1 ? "visit" : "visits")
                .font(.system(size: 13, weight: .medium))
                .modifier(ComparisonInk(.primary))
                .fixedSize()
            if let change = comparison.change, let previous = comparison.previous {
                let before = Text(MetricFormatter.compactInteger(previous))
                let signed = Text(ComparisonText.change(change)).fontWeight(.semibold)
                ViewThatFits(in: .horizontal) {
                    Text("\(signed.foregroundStyle(ComparisonInk.Role.change(change).color(in: renderingMode))) from \(before)")
                        .fixedSize()
                    VStack(alignment: .leading, spacing: 0) {
                        signed.modifier(ComparisonInk(.change(change)))
                        Text("from \(before)")
                    }
                }
                .font(.system(size: 12))
                .monospacedDigit()
                .modifier(ComparisonInk(.secondary))
                .lineLimit(1)
            }
        }
    }
}

private struct ComparisonTime: View {
    let entry: TopSitesWidgetEntryData

    var body: some View {
        Group {
            if entry.isStale {
                Text("Offline, \(entry.fetchedAt, format: .dateTime.hour().minute())")
                    .modifier(ComparisonInk(.loss))
            } else {
                Text(entry.fetchedAt, format: .dateTime.hour().minute())
                    .modifier(ComparisonInk(.secondary))
            }
        }
        .font(.system(size: 11))
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.7)
    }
}

/// What both periods share, then the gain filled or the loss outlined.
private struct ComparisonBar: View {
    let comparison: VisitsComparison
    let scale: Int
    let height: CGFloat

    @Environment(\.widgetRenderingMode) private var renderingMode

    private var isTinted: Bool { renderingMode != .fullColor }

    var body: some View {
        GeometryReader { geometry in
            let widths = comparison.barWidths(in: geometry.size.width, scale: scale)
            let shape = RoundedRectangle(cornerRadius: 2, style: .continuous)
            HStack(spacing: VisitsComparison.segmentGap) {
                if widths.base > 0 {
                    shape
                        .fill(isTinted ? Color.white.opacity(0.55) : SwissTheme.comparisonBase)
                        .frame(width: widths.base)
                }
                if widths.change > 0 {
                    if comparison.gain > 0 {
                        shape
                            .fill(isTinted ? Color.white : SwissTheme.comparisonGain)
                            .frame(width: widths.change)
                    } else {
                        shape
                            .strokeBorder(isTinted ? Color.white : SwissTheme.comparisonLoss, lineWidth: 1)
                            .frame(width: widths.change)
                    }
                }
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// A text's color, or white where the system tints the widget.
private struct ComparisonInk: ViewModifier {
    enum Role {
        case primary, secondary, gain, loss

        static func change(_ change: Int) -> Role {
            change > 0 ? .gain : change < 0 ? .loss : .secondary
        }

        func color(in mode: WidgetRenderingMode) -> Color {
            guard mode == .fullColor else { return .white.opacity(self == .secondary ? 0.75 : 1) }
            return switch self {
            case .primary: SwissTheme.inkPrimary
            case .secondary: SwissTheme.comparisonSecondary
            case .gain: SwissTheme.comparisonGainText
            case .loss: SwissTheme.comparisonLossText
            }
        }
    }

    let role: Role

    @Environment(\.widgetRenderingMode) private var renderingMode

    init(_ role: Role) {
        self.role = role
    }

    func body(content: Content) -> some View {
        content.foregroundStyle(role.color(in: renderingMode))
    }
}

enum ComparisonText {
    /// `+36`, `-7`, `±0`.
    static func change(_ change: Int) -> String {
        guard change != 0 else { return "±0" }
        let sign = change > 0 ? "+" : "-"
        return sign + MetricFormatter.compactInteger(abs(change))
    }

    /// VoiceOver: name, visits, change and the visits before, in words instead of signs.
    static func spoken(_ name: String, _ comparison: VisitsComparison) -> String {
        let visits = String(localized: "\(comparison.current) visits")
        guard let change = comparison.change, let previous = comparison.previous else {
            return String(localized: "\(name), \(visits)")
        }
        let amount = MetricFormatter.integer(abs(change))
        let before = MetricFormatter.integer(previous)
        if change > 0 {
            return String(localized: "\(name), \(visits), \(amount) more than the period before (\(before))")
        }
        if change < 0 {
            return String(localized: "\(name), \(visits), \(amount) fewer than the period before (\(before))")
        }
        return String(localized: "\(name), \(visits), as many as the period before")
    }

    static func spoken(_ entry: TopSitesWidgetEntryData, total: VisitsComparison) -> String {
        let title = entry.scope == .favourites ? String(localized: "Favourites") : String(localized: "Top Sites")
        let numbers = spoken("\(title), \(entry.period.displayTitle)", total)
        let time = entry.fetchedAt.formatted(date: .omitted, time: .shortened)
        let text = String(localized: "\(numbers), as of \(time)")
        if entry.isDemo { return String(localized: "Demo data. \(text)") }
        return entry.isStale ? String(localized: "Older number. \(text)") : text
    }
}
