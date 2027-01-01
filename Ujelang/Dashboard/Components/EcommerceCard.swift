import SwiftUI
import UjelangCore
import UjelangDesign

/// Dashboard card of a shop: revenue, orders, average order value and conversion rate.
struct EcommerceCard: View {
    let summary: EcommerceSummary
    let currencyCode: String?
    let destination: SiteDestination

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SwissAdaptiveStack(spacing: 9, columnSpacing: 6) {
                HStack(spacing: 9) {
                    SwissIconBadge(
                        systemImage: "cart.fill",
                        tint: SwissTheme.cobalt,
                        background: SwissTheme.cobaltTint,
                        size: 26,
                        iconScale: 0.48
                    )
                    SwissKicker(String(localized: "Ecommerce"))
                        .accessibilityAddTraits(.isHeader)
                }
                Spacer(minLength: 0)
                RouteLink(route: .ecommerce(destination), mark: .text) {
                    Text("Products →")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(SwissTheme.cobalt)
                }
                .buttonStyle(.plain)
            }
            EcommerceTiles(summary: summary, currencyCode: currencyCode)
        }
    }
}

/// The shop's four numbers, on the dashboard card and on the ecommerce screen.
struct EcommerceTiles: View {
    let summary: EcommerceSummary
    let currencyCode: String?

    private var items: [KPIMetricItem] {
        [
            KPIMetricItem(
                title: String(localized: "Revenue"),
                value: GoalSummary.formatRevenue(summary.revenue, currencyCode: currencyCode),
                systemImage: "banknote",
                iconTint: SwissTheme.indigo
            ),
            KPIMetricItem(
                title: String(localized: "Orders"),
                value: MetricFormatter.integer(summary.orders),
                systemImage: "cart.fill",
                iconTint: SwissTheme.cobalt
            ),
            KPIMetricItem(
                title: String(localized: "Avg. Order Value"),
                // Without orders Matomo says 0, which would read as a very small order.
                value: summary.averageOrderValue.flatMap {
                    summary.orders > 0 ? GoalSummary.formatRevenue($0, currencyCode: currencyCode) : nil
                } ?? MetricFormatter.notAvailable,
                systemImage: "basket.fill",
                iconTint: SwissTheme.positive
            ),
            KPIMetricItem(
                title: String(localized: "Conv. Rate"),
                value: MetricFormatter.percent(summary.conversionRate?.numericValue),
                systemImage: "percent",
                iconTint: SwissTheme.cyan
            ),
        ]
    }

    var body: some View {
        // Amounts are long: two columns, one at the largest text sizes.
        SwissMetricTableCard(items: items, regularColumnCount: 2, accessibilityColumnCount: 1, titleLineLimit: 2)
    }
}
