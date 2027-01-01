import SwiftUI
import UjelangCore
import UjelangDesign

/// Sheet with one page's detail, opened from a row of a pages list like the trend of other reports' rows.
struct PageDetailSheet: View {
    @State var viewModel: PageDetailViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.layoutGeneration) private var layoutGeneration

    var body: some View {
        NavigationStack {
            PageDetailView(viewModel: viewModel)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
        // Here and not in the screen itself: when the sheet opens, and again when the app comes back.
        .task(id: viewModel.appState.foregroundRefreshNonce) {
            await viewModel.screenLoad.run(viewModel.appState.foregroundRefreshNonce, in: layoutGeneration) { await viewModel.load() }
        }
    }
}

/// A page's address, its figures for the dashboard's range, its last 30 days, and where its visitors came from and
/// went next. Each part shows its own state.
struct PageDetailView: View {
    let viewModel: PageDetailViewModel
    @Environment(\.platformTexts) private var texts
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                address
                if viewModel.isOffline {
                    offline
                } else {
                    // One reason for all three is said once; what an earlier load brought stays below it.
                    if let message = viewModel.commonFailure {
                        failure(message)
                    }
                    if viewModel.commonFailure == nil || viewModel.hasContent {
                        figures
                        trend
                        transitions
                    }
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .frame(maxWidth: horizontalSizeClass == .regular ? 860 : .infinity)
            .frame(maxWidth: .infinity)
        }
        .background(SwissTheme.canvas.ignoresSafeArea())
        .navigationTitle(Text(verbatim: viewModel.row.label.isEmpty ? viewModel.title : viewModel.row.label))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(SwissTheme.canvas, for: .navigationBar)
        .refreshable {
            await viewModel.screenLoad.refresh { await viewModel.load() }
        }
    }

    // MARK: - Address

    private var address: some View {
        VStack(alignment: .leading, spacing: 8) {
            SwissKicker(String(localized: "Page"))
            Text(verbatim: viewModel.url)
                .font(.subheadline)
                .foregroundStyle(SwissTheme.inkPrimary)
                .lineLimit(4)
                .truncationMode(.middle)
                .textSelection(.enabled)
            if let link = URL(string: viewModel.url) {
                Link(destination: link) {
                    Label(texts.openPage, systemImage: "safari")
                        .font(.footnote.weight(.semibold))
                }
                .foregroundStyle(SwissTheme.cobalt)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .swissCard(cornerRadius: 16)
    }

    private var offline: some View {
        ContentUnavailableView {
            Label("Offline", systemImage: "wifi.slash")
        } description: {
            Text("Qumara couldn't reach your Matomo server. A page's detail is not kept on this device.")
        } actions: {
            retryButton
                .buttonStyle(.borderedProminent)
        }
        .padding(.top, 12)
    }

    private var retryButton: some View {
        Button("Retry") {
            Task { await viewModel.screenLoad.refresh { await viewModel.load() } }
        }
        .disabled(viewModel.isLoading)
    }

    // MARK: - Figures

    @ViewBuilder
    private var figures: some View {
        SwissKicker(viewModel.range.kickerLabel())
            .padding(.top, 4)
        if case let .failed(message) = viewModel.metricsStatus, viewModel.commonFailure == nil {
            failure(message)
        }
        if let metrics = viewModel.metrics {
            SwissMetricTableCard(items: Self.mainItems(for: metrics), regularColumnCount: 2)
            let more = Self.moreItems(for: metrics)
            if !more.isEmpty {
                SwissMetricTableCard(items: more, regularColumnCount: more.count, accessibilityColumnCount: 1)
            }
        } else {
            switch viewModel.metricsStatus {
            case .idle, .loading:
                loading
            case .loaded:
                note("No pageviews were recorded for this page in this period.")
            case .unavailable:
                note("This Matomo server doesn't offer this report, or your token can't read it.")
            case .failed:
                EmptyView()
            }
        }
    }

    /// Pageviews, entries, exits and bounce rate: always four, "n/a" for what the server left out.
    static func mainItems(for metrics: PageMetrics) -> [KPIMetricItem] {
        func count(_ value: Int?) -> String {
            value.map { MetricFormatter.integer($0) } ?? MetricFormatter.notAvailable
        }
        return [
            KPIMetricItem(
                title: String(localized: "Pageviews"), value: count(metrics.pageviews),
                systemImage: "eye.fill", iconTint: SwissTheme.cyan
            ),
            KPIMetricItem(
                title: String(localized: "Entrances"), value: count(metrics.entries),
                systemImage: "arrow.down.right.circle.fill", iconTint: SwissTheme.positive
            ),
            KPIMetricItem(
                title: String(localized: "Exits"), value: count(metrics.exits),
                systemImage: "arrow.up.right.circle.fill", iconTint: SwissTheme.indigo
            ),
            KPIMetricItem(
                title: String(localized: "Bounce Rate"),
                value: metrics.bounceRate?.numericValue.map { MetricFormatter.percent($0) } ?? MetricFormatter.notAvailable,
                systemImage: "arrow.uturn.left.circle.fill", iconTint: SwissTheme.warning
            ),
        ]
    }

    /// Exit rate, time on page and load time, each only when the server reports it.
    static func moreItems(for metrics: PageMetrics) -> [KPIMetricItem] {
        var items: [KPIMetricItem] = []
        if let exitRate = metrics.exitRate?.numericValue {
            items.append(KPIMetricItem(title: String(localized: "Exit Rate"), value: MetricFormatter.percent(exitRate)))
        }
        if let seconds = metrics.avgTimeOnPageSeconds {
            items.append(KPIMetricItem(title: String(localized: "Time on Page"), value: MetricFormatter.duration(seconds: seconds)))
        }
        if let seconds = metrics.avgLoadTimeSeconds, seconds.isFinite, seconds > 0 {
            let number = seconds.formatted(.number.precision(.fractionLength(2)))
            items.append(KPIMetricItem(
                title: String(localized: "Load Time"),
                value: String(localized: "\(number) s", comment: "A duration in seconds with decimals, e.g. 0.82 s")
            ))
        }
        return items
    }

    // MARK: - Trend

    @ViewBuilder
    private var trend: some View {
        if case let .failed(message) = viewModel.trendStatus, viewModel.commonFailure == nil {
            failure(message)
        }
        if viewModel.trend.count >= 2 {
            VisitsTrendChartCard(
                periodKicker: String(localized: "LAST 30 DAYS"),
                heroValue: Double(viewModel.trend.reduce(0) { $0 + $1.visits }),
                points: viewModel.trend,
                windowTitle: String(localized: "Last 30 Days"),
                seriesKicker: String(localized: "PAGEVIEWS"),
                seriesTitle: String(localized: "Pageviews")
            )
        } else {
            switch viewModel.trendStatus {
            case .idle, .loading:
                loading
            case .loaded:
                note("No pageviews were recorded for this page in the last 30 days.")
            case .unavailable:
                note("This Matomo server doesn't offer this report, or your token can't read it.")
            case .failed:
                EmptyView()
            }
        }
    }

    // MARK: - Transitions

    @ViewBuilder
    private var transitions: some View {
        if case let .failed(message) = viewModel.transitionsStatus, viewModel.commonFailure == nil {
            failure(message)
        }
        if let transitions = viewModel.transitions {
            flowCard(
                String(localized: "Came From"), systemImage: "arrow.down.right",
                groups: [
                    (String(localized: "Channels"), transitions.referrers.map { RankedRow(id: $0.id, label: $0.channelTitle, value: $0.count) }),
                    (String(localized: "Previous Pages"), Self.rows(transitions.previousPages)),
                ],
                footer: transitions.searchesBefore > 0
                    ? String(localized: "Site search: \(MetricFormatter.integer(transitions.searchesBefore))") : nil
            )
            flowCard(
                String(localized: "Went Next"), systemImage: "arrow.up.right",
                groups: [
                    (String(localized: "Next Pages"), Self.rows(transitions.followingPages)),
                    (String(localized: "Outlinks"), Self.rows(transitions.outlinks)),
                    (String(localized: "Downloads"), Self.rows(transitions.downloads)),
                ],
                footer: transitions.exits > 0
                    ? String(localized: "Left the site: \(MetricFormatter.integer(transitions.exits))") : nil
            )
        } else {
            switch viewModel.transitionsStatus {
            case .idle, .loading:
                loading
            case .loaded, .unavailable:
                ContentUnavailableView(
                    "Not Available for This Period",
                    systemImage: "arrow.triangle.swap",
                    description: Text("Matomo reads where visitors came from and went next from its visits log. This server has none for this page and period, or doesn't offer the report.")
                )
            case .failed:
                EmptyView()
            }
        }
    }

    private static func rows(_ flows: [PageFlow]) -> [RankedRow] {
        flows.map { RankedRow(id: $0.id, label: $0.label, value: $0.count) }
    }

    private func flowCard(
        _ title: String, systemImage: String, groups: [(title: String, rows: [RankedRow])], footer: String?
    ) -> some View {
        let shown = groups.filter { !$0.rows.isEmpty }
        let maxValue = max(shown.flatMap(\.rows).map(\.value).max() ?? 0, 1)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 9) {
                SwissIconBadge(systemImage: systemImage, tint: SwissTheme.cobalt, background: SwissTheme.cobaltTint, size: 26, iconScale: 0.48)
                SwissKicker(title)
            }
            ForEach(shown, id: \.title) { group in
                VStack(alignment: .leading, spacing: 10) {
                    Text(group.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(SwissTheme.inkSecondary)
                    ForEach(group.rows) { row in
                        RankedRowBarView(row: row, maxValue: maxValue, showsCountryFlag: false)
                    }
                }
            }
            if let footer {
                if !shown.isEmpty {
                    Rectangle()
                        .fill(SwissTheme.divider)
                        .frame(height: 1)
                }
                Text(footer)
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(SwissTheme.inkPrimary)
            }
            if shown.isEmpty, footer == nil {
                Text("Nothing recorded for this period.")
                    .font(.footnote)
                    .foregroundStyle(SwissTheme.inkSecondary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .swissCard(cornerRadius: 16)
    }

    // MARK: - States

    private var loading: some View {
        ProgressView()
            .frame(maxWidth: .infinity)
            .padding(.vertical, 28)
            .swissCard(cornerRadius: 16)
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(SwissTheme.inkSecondary)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .swissCard(cornerRadius: 16)
    }

    private func failure(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundStyle(SwissTheme.inkSecondary)
            retryButton
                .font(.footnote.weight(.semibold))
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .swissCard(cornerRadius: 16)
    }
}
