import SwiftUI
import UjelangCore
import UjelangDesign

/// Single metric cell descriptor displayed inside `SwissMetricTableCard`.
struct KPIMetricItem: Identifiable {
    let id: String
    let title: String
    let value: String
    /// Change against the comparison window; shown small under the value.
    let delta: TrendDelta?
    let valueColor: Color?
    let systemImage: String?
    let iconTint: Color?

    /// - Parameter id: only needed when two cells of a table may have the same title.
    init(
        id: String? = nil,
        title: String,
        value: String,
        delta: TrendDelta? = nil,
        valueColor: Color? = nil,
        systemImage: String? = nil,
        iconTint: Color? = nil
    ) {
        self.id = id ?? title
        self.title = title
        self.value = value
        self.delta = delta
        self.valueColor = valueColor
        self.systemImage = systemImage
        self.iconTint = iconTint
    }
}

/// Unified Swiss Precision 3-column × 2-row metric table divided internally by crisp 1px hairlines.
struct SwissMetricTableCard: View {
    let items: [KPIMetricItem]
    var regularColumnCount = 3
    var accessibilityColumnCount = 2
    var titleLineLimit = 1
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.hasFold) private var hasFold

    /// `regularColumnCount` columns normally; fewer at accessibility text sizes, where values would not fit.
    private var columnCount: Int {
        dynamicTypeSize.isAccessibilitySize ? accessibilityColumnCount : regularColumnCount
    }

    private var rows: [[KPIMetricItem]] {
        stride(from: 0, to: items.count, by: columnCount).map { startIndex in
            Array(items[startIndex ..< min(startIndex + columnCount, items.count)])
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, rowItems in
                if rowIndex > 0 {
                    Rectangle()
                        .fill(SwissTheme.divider)
                        .frame(height: 1)
                }

                HStack(spacing: 0) {
                    ForEach(Array(rowItems.enumerated()), id: \.element.id) { colIndex, item in
                        if colIndex > 0 {
                            Rectangle()
                                .fill(SwissTheme.divider)
                                .frame(width: 1)
                        }

                        metricCell(item)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .swissCard(cornerRadius: 16)
    }

    private func metricCell(_ item: KPIMetricItem) -> some View {
        let isUnavailable = item.value == MetricFormatter.notAvailable
        let resolvedColor: Color = isUnavailable
            ? SwissTheme.inkMuted
            : (item.valueColor ?? SwissTheme.inkPrimary)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                if let systemImage = item.systemImage {
                    let tint = item.iconTint ?? SwissTheme.cobalt
                    SwissIconBadge(
                        systemImage: systemImage,
                        tint: tint,
                        background: tint.opacity(0.12),
                        size: 18,
                        iconScale: 0.50
                    )
                }

                Text(item.title.uppercased())
                    .swissFont(size: 9.5, weight: .semibold)
                    .tracking(0.45)
                    .foregroundStyle(SwissTheme.inkMuted)
                    // Titles that carry a soft hyphen (long German terms such as "Seitenansichten")
                    // may wrap at it; all others stay on one line and scale down as before.
                    // Beside the fold "Actions / Visit" doesn't fit one line even then.
                    .lineLimit(max(titleLineLimit, item.title.contains("\u{00AD}") || hasFold && item.title.contains(" / ") ? 2 : 1))
                    .minimumScaleFactor(0.75)
            }

            Text(item.value)
                .swissFont(size: 19, weight: .bold)
                .monospacedDigit()
                .foregroundStyle(resolvedColor)
                .lineLimit(1)
                .minimumScaleFactor(0.75)

            if let delta = item.delta, !isUnavailable {
                Text(delta.formatted)
                    .swissFont(size: 10.5, weight: .semibold)
                    .monospacedDigit()
                    .foregroundStyle(SwissDeltaStyle(direction: delta.direction).foreground)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 13)
        // Cells in a row share its height; keep titles aligned when only some show a delta.
        .frame(maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.title): \(isUnavailable ? String(localized: "not available") : item.value)")
        .accessibilityValue(item.delta.map { Text($0.accessibilityText) } ?? Text(verbatim: ""))
    }
}
