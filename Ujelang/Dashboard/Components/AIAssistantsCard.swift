import SwiftUI
import UjelangCore
import UjelangDesign

/// Dashboard card: what AI agents and AI chatbots did on the site, the lists behind it, and the visits
/// people made from AI assistants. Shown only when the server offers at least one such report.
struct AIAssistantsCard: View {
    let viewModel: AIAssistantsViewModel
    let destination: SiteDestination

    private static let referralsID = "referrers.ai"

    private var items: [KPIMetricItem] {
        // No icons: the server decides which numbers these are.
        viewModel.tiles.map { tile in
            KPIMetricItem(
                id: tile.id,
                title: tile.title,
                value: tile.isPercent
                    ? MetricFormatter.percent(tile.value)
                    : tile.value.formatted(.number.precision(.fractionLength(0...2)))
            )
        }
    }

    private var rows: [BreakdownDescriptor] {
        viewModel.descriptors + [BreakdownCatalog.descriptor(id: Self.referralsID)].compactMap { $0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                SwissIconBadge(
                    systemImage: "sparkles",
                    tint: SwissTheme.indigo,
                    background: SwissTheme.indigoTint,
                    size: 26,
                    iconScale: 0.48
                )
                SwissKicker(String(localized: "AI Traffic"))
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            if !items.isEmpty {
                // Server names are longer than the app's own: fewer columns, and titles may wrap.
                SwissMetricTableCard(items: items, regularColumnCount: 2, accessibilityColumnCount: 1, titleLineLimit: 3)
            }

            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, descriptor in
                    if index > 0 {
                        Rectangle().fill(SwissTheme.divider).frame(height: 1)
                    }
                    RouteLink(route: .report(destination, descriptorID: descriptor.id)) {
                        ReportRowLabel(descriptor: descriptor)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .swissCard(cornerRadius: 16)
        }
    }
}
