import SwiftUI
import UjelangCore
import UjelangDesign
import WidgetKit

/// Pure SwiftUI widget view for `SiteDetailWidget`: `.systemMedium` (KPI and sparkline beside the top 3
/// pages) and `.systemLarge` (KPI, 7-day chart and top 5 pages, M5.2).
struct SiteDetailWidgetView: View {
    let entry: SiteWidgetEntryData
    private let familyOverride: WidgetFamily?

    @Environment(\.widgetFamily) private var environmentFamily

    init(entry: SiteWidgetEntryData, familyOverride: WidgetFamily? = nil) {
        self.entry = entry
        self.familyOverride = familyOverride
    }

    private var isLarge: Bool {
        (familyOverride ?? environmentFamily) == .systemLarge
    }

    private var displayedPages: [RankedRow] {
        Array(entry.topPages.prefix(isLarge ? 5 : 3))
    }

    private var maxPageHits: Int {
        max(displayedPages.map(\.value).max() ?? 0, 1)
    }

    var body: some View {
        if isLarge {
            largeLayout
        } else {
            mediumLayout
        }
    }

    private var largeLayout: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 5) {
                Circle()
                    .fill(SwissSiteAccent.color(for: entry.siteID))
                    .frame(width: 7, height: 7)
                    .accessibilityHidden(true)
                SwissKicker(entry.siteName, size: 10.5, tracking: 0.7)
                Spacer(minLength: 4)
                WidgetStatusTag(isDemo: entry.isDemo, isStale: entry.isStale)
            }

            if let reason = entry.status.noDataReason {
                Spacer(minLength: 0)
                WidgetNoDataView(reason: reason)
                Spacer(minLength: 0)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(MetricFormatter.integer(entry.visitsToday))
                        .font(.system(size: 32, weight: .bold))
                        .tracking(-0.5)
                        .monospacedDigit()
                        .foregroundStyle(SwissTheme.inkPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .widgetAccentable()
                    WidgetDeltaBadge(delta: entry.delta)
                    Text("today")
                        .font(.system(size: 11))
                        .foregroundStyle(SwissTheme.inkSecondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }

                WidgetSparklineView(points: entry.sparkline)
                    .frame(minHeight: 50, maxHeight: 90)

                Rectangle()
                    .fill(SwissTheme.divider)
                    .frame(height: 1)

                rightTopPagesColumn

                WidgetTimestampFooter(fetchedAt: entry.fetchedAt, isStale: entry.isStale)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var mediumLayout: some View {
        GeometryReader { proxy in
            let availableWidth = max(proxy.size.width - 28 - 24 - 1, 1)
            HStack(alignment: .top, spacing: 12) {
                leftKPIColumn
                    .frame(width: availableWidth * 0.43)
                    .frame(maxHeight: .infinity, alignment: .topLeading)

                Rectangle()
                    .fill(SwissTheme.divider)
                    .frame(width: 1)

                rightTopPagesColumn
                    .frame(width: availableWidth * 0.57)
                    .frame(maxHeight: .infinity, alignment: .topLeading)
            }
            .padding(14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var leftKPIColumn: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Circle()
                    .fill(SwissSiteAccent.color(for: entry.siteID))
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)

                SwissKicker(entry.siteName, size: 10, tracking: 0.7)

                Spacer(minLength: 2)

                WidgetStatusTag(isDemo: entry.isDemo, isStale: entry.isStale)
            }

            if let reason = entry.status.noDataReason {
                Spacer(minLength: 4)
                WidgetNoDataView(reason: reason, compact: true)
                Spacer(minLength: 0)
            } else {
                kpiValues
            }
        }
    }

    @ViewBuilder
    private var kpiValues: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(MetricFormatter.integer(entry.visitsToday))
                .font(.system(size: 26, weight: .bold))
                .tracking(-0.5)
                .monospacedDigit()
                .foregroundStyle(SwissTheme.inkPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .widgetAccentable()

            HStack(spacing: 4) {
                WidgetDeltaBadge(delta: entry.delta)
                Text("today")
                    .font(.system(size: 10))
                    .foregroundStyle(SwissTheme.inkSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }

        Spacer(minLength: 2)

        WidgetSparklineView(points: entry.sparkline)
            .frame(minHeight: 18, maxHeight: 34)

        WidgetTimestampFooter(fetchedAt: entry.fetchedAt, isStale: entry.isStale)
    }

    private var rightTopPagesColumn: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "doc.text.fill")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(SwissTheme.cobalt)
                    .accessibilityHidden(true)

                SwissKicker(String(localized: "TOP PAGES"), size: 10, tracking: 0.7)
            }

            if entry.status.noDataReason != nil {
                Spacer(minLength: 0)
            } else if displayedPages.isEmpty {
                Spacer(minLength: 0)
                Text("No page views yet")
                    .font(.caption)
                    .foregroundStyle(SwissTheme.inkSecondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                Spacer(minLength: 0)
            } else {
                VStack(alignment: .leading, spacing: isLarge ? 8 : 9) {
                    ForEach(displayedPages) { row in
                        pageRow(row)
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func pageRow(_ row: RankedRow) -> some View {
        let fraction = min(1, max(0, CGFloat(row.value) / CGFloat(maxPageHits)))
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(row.label.isEmpty ? "/" : row.label)
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundStyle(SwissTheme.inkPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 4)

                Text(MetricFormatter.integer(row.value))
                    .font(.system(size: 11.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(SwissTheme.inkPrimary)
                    .fixedSize()
            }

            SwissProgressTrack(fraction: fraction, height: 2.5)
        }
        .accessibilityElement(children: .combine)
    }
}
