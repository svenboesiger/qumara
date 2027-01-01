import SwiftUI
import UjelangCore
import UjelangDesign

/// Preview card showing top 5 breakdown rows with icon badges, rank numerals, share percentages, and progress bars.
struct RankedListCard: View {
    @Environment(\.platformTexts) private var texts
    let title: String
    let systemImage: String
    let valueHeader: String
    let rows: [RankedRow]
    let showsCountryFlags: Bool
    let accentColor: Color
    let accentTint: Color
    /// `true` when this section's request failed in the latest fetch.
    let isUnavailable: Bool
    /// The period total the share percentages are relative to (`nil`: the sum of the listed rows).
    let total: Int?
    /// Opens the full list.
    let route: AppRoute
    /// Opens a page row's detail; `nil` leaves the rows plain. Only rows with an address can be tapped.
    let onSelect: ((RankedRow) -> Void)?

    init(
        title: String,
        systemImage: String,
        valueHeader: String,
        rows: [RankedRow],
        showsCountryFlags: Bool,
        accentColor: Color = SwissTheme.cobalt,
        accentTint: Color = SwissTheme.cobaltTint,
        isUnavailable: Bool = false,
        total: Int? = nil,
        route: AppRoute,
        onSelect: ((RankedRow) -> Void)? = nil
    ) {
        self.onSelect = onSelect
        self.title = title
        self.systemImage = systemImage
        self.valueHeader = valueHeader
        self.rows = rows
        self.showsCountryFlags = showsCountryFlags
        self.accentColor = accentColor
        self.accentTint = accentTint
        self.isUnavailable = isUnavailable
        self.total = total
        self.route = route
    }

    private var previewRows: [RankedRow] {
        Array(rows.prefix(5))
    }

    private var maxValue: Int {
        max(rows.map(\.value).max() ?? 0, 1)
    }

    private var totalValue: Int {
        // Rows are only the top of the list, so their sum overstates each share; never go below it though.
        max(total ?? 0, rows.reduce(0) { $0 + $1.value })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 9) {
                SwissIconBadge(
                    systemImage: systemImage,
                    tint: accentColor,
                    background: accentTint,
                    size: 26,
                    iconScale: 0.48
                )

                SwissKicker(title)

                Spacer()

                if !rows.isEmpty {
                    RouteLink(route: route, mark: .text) {
                        Text("See All →")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(accentColor)
                    }
                    .buttonStyle(.plain)
                }
            }

            if previewRows.isEmpty {
                Text(isUnavailable ? texts.loadFailed : "No data recorded for this period.")
                    .font(.footnote)
                    .foregroundStyle(SwissTheme.inkSecondary)
                    .padding(.vertical, 6)
            } else {
                VStack(spacing: 12) {
                    ForEach(Array(previewRows.enumerated()), id: \.element.id) { index, row in
                        let bar = RankedRowBarView(
                            row: row,
                            maxValue: maxValue,
                            showsCountryFlag: showsCountryFlags,
                            rank: index + 1,
                            totalValue: totalValue,
                            barTint: accentColor
                        )
                        if let onSelect, row.pageURL != nil {
                            Button {
                                onSelect(row)
                            } label: {
                                bar.contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint(Text("Shows this page's figures, its trend, and where its visitors came from and went next."))
                        } else {
                            bar
                        }
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .swissCard(cornerRadius: 16)
    }
}

/// Shared Swiss underline-progress row reused across `RankedListCard` and `BreakdownListView`.
struct RankedRowBarView: View {
    let row: RankedRow
    let maxValue: Int
    let showsCountryFlag: Bool
    let rank: Int?
    let totalValue: Int?
    let barTint: Color?

    init(
        row: RankedRow,
        maxValue: Int,
        showsCountryFlag: Bool,
        rank: Int? = nil,
        totalValue: Int? = nil,
        barTint: Color? = nil
    ) {
        self.row = row
        self.maxValue = maxValue
        self.showsCountryFlag = showsCountryFlag
        self.rank = rank
        self.totalValue = totalValue
        self.barTint = barTint
    }

    private var fillFraction: CGFloat {
        guard maxValue > 0, row.value > 0 else {
            return 0
        }
        return min(1, max(0, CGFloat(row.value) / CGFloat(maxValue)))
    }

    private var sharePercent: Int? {
        guard let totalValue, totalValue > 0, row.value > 0 else {
            return nil
        }
        return Int((Double(row.value) / Double(totalValue) * 100).rounded())
    }

    private var displayLabel: String {
        let base = row.label.isEmpty ? String(localized: "(Unknown)") : row.label
        guard showsCountryFlag,
              let code = row.code,
              let flag = MetricFormatter.flagEmoji(countryCode: code)
        else {
            return base
        }
        return "\(flag) \(base)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if let rank, !showsCountryFlag {
                    Text("\(rank)")
                        .swissFont(size: 10.5, weight: .bold)
                        .monospacedDigit()
                        .foregroundStyle(SwissTheme.inkSecondary)
                        .frame(width: 19, height: 19)
                        .background(
                            SwissTheme.surfaceSubtle,
                            in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                        )
                        .accessibilityHidden(true)
                }

                Text(displayLabel)
                    .font(.subheadline)
                    .foregroundStyle(SwissTheme.inkPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 8)

                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(MetricFormatter.integer(row.value))
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(SwissTheme.inkPrimary)

                    if let sharePercent {
                        Text("\(sharePercent)%")
                            .swissFont(size: 10.5, weight: .medium)
                            .monospacedDigit()
                            .foregroundStyle(SwissTheme.inkMuted)
                    }
                }
            }

            SwissProgressTrack(fraction: fillFraction, height: 4, tint: barTint)
        }
        .accessibilityElement(children: .combine)
    }
}
