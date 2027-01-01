import SwiftUI
import UjelangCore
import UjelangDesign

/// Dashboard card: conversions, conversion rate and revenue for all goals together.
/// Shown only for sites with goals.
struct GoalsCard: View {
    let goalCount: Int
    let summary: GoalSummary
    let currencyCode: String?
    let destination: SiteDestination

    private var items: [KPIMetricItem] {
        var items = [
            KPIMetricItem(
                title: String(localized: "Conversions"),
                value: summary.conversions.formatted(),
                systemImage: "flag.checkered",
                iconTint: SwissTheme.positive
            ),
            KPIMetricItem(
                title: String(localized: "Conv. Rate"),
                value: summary.conversionRate.map { MetricFormatter.percent($0.numericValue) } ?? "–",
                systemImage: "percent",
                iconTint: SwissTheme.cobalt
            ),
        ]
        if let revenue = summary.revenue, revenue > 0 {
            items.append(KPIMetricItem(
                title: String(localized: "Revenue"),
                value: GoalSummary.formatRevenue(revenue, currencyCode: currencyCode),
                systemImage: "banknote",
                iconTint: SwissTheme.indigo
            ))
        }
        return items
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                SwissIconBadge(
                    systemImage: "flag.checkered",
                    tint: SwissTheme.positive,
                    background: SwissTheme.positiveTint,
                    size: 26,
                    iconScale: 0.48
                )
                SwissKicker(String(localized: "Goals"))
                Spacer()
                RouteLink(route: .goals(destination), mark: .text) {
                    Text("\(goalCount) Goals →")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(SwissTheme.positive)
                }
                .buttonStyle(.plain)
            }
            SwissMetricTableCard(items: items)
        }
    }
}

/// Every goal of the site with its conversions for the dashboard's range.
struct GoalsView: View {
    @Environment(\.platformTexts) private var texts
    let viewModel: GoalsViewModel
    @Environment(\.layoutGeneration) private var layoutGeneration
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                SwissKicker(viewModel.snapshot.range.kickerLabel())
                if let message = viewModel.message {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(SwissTheme.inkSecondary)
                }
                ForEach(viewModel.goals) { goal in
                    goalRow(goal)
                }
            }
            .padding(16)
            .frame(maxWidth: horizontalSizeClass == .regular ? 860 : .infinity)
            .frame(maxWidth: .infinity)
        }
        .background(SwissTheme.canvas.ignoresSafeArea())
        .navigationTitle(Text("Goals"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(SwissTheme.canvas, for: .navigationBar)
        .task(id: viewModel.appState.foregroundRefreshNonce) {
            await viewModel.screenLoad.run(viewModel.appState.foregroundRefreshNonce, in: layoutGeneration) { await viewModel.load() }
        }
        .refreshable {
            await viewModel.screenLoad.refresh { await viewModel.load() }
        }
    }

    private func goalRow(_ goal: MatomoGoal) -> some View {
        let summary = viewModel.summaries[goal.id]
        return VStack(alignment: .leading, spacing: 8) {
            Text(goal.name.isEmpty ? String(localized: "Goal \(goal.id)") : goal.name)
                .font(.headline)
                .foregroundStyle(SwissTheme.inkPrimary)
            if let summary {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 18) { figures(summary) }
                    VStack(alignment: .leading, spacing: 6) { figures(summary) }
                }
            } else if viewModel.failedGoalIDs.contains(goal.id) {
                Label(texts.loadFailed, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(SwissTheme.inkSecondary)
            } else {
                ProgressView()
                    .accessibilityLabel(Text("Loading…"))
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .swissCard(cornerRadius: 16)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func figures(_ summary: GoalSummary) -> some View {
        figure(String(localized: "Conversions"), summary.conversions.formatted())
        if let rate = summary.conversionRate {
            figure(String(localized: "Conv. Rate"), MetricFormatter.percent(rate.numericValue))
        }
        if let revenue = summary.revenue, revenue > 0 {
            figure(String(localized: "Revenue"), GoalSummary.formatRevenue(revenue, currencyCode: viewModel.site.currency))
        }
    }

    private func figure(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            SwissKicker(title.uppercased())
            Text(value)
                .font(.title3.weight(.semibold).monospacedDigit())
                .foregroundStyle(SwissTheme.inkPrimary)
        }
    }
}
