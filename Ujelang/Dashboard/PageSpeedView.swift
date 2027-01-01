import Charts
import SwiftUI
import UjelangCore
import UjelangDesign

/// "Page Speed": the average load time of the dashboard's range, one bar of its six phases with a legend, the last
/// 30 days, and the slowest of the most viewed pages. A slow page with an address opens its detail.
struct PageSpeedView: View {
    let viewModel: PageSpeedViewModel
    @Environment(\.layoutGeneration) private var layoutGeneration
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(ScreenSheets.self) private var sheets: ScreenSheets?
    @State private var pageDetail: PageDetailViewModel?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let speed = viewModel.speed {
                    if case let .failed(message) = viewModel.status {
                        failure(message)
                    }
                    if speed.hasData {
                        headline(speed)
                        if !speed.phases.isEmpty {
                            phasesCard(speed.phases)
                        }
                        trend
                        pages
                    } else {
                        ContentUnavailableView(
                            "No timing data for this period",
                            systemImage: "speedometer",
                            description: Text("Matomo measures load times in the visitors' browsers. None were recorded for this period.")
                        )
                        .padding(.top, 24)
                    }
                } else {
                    stateView
                        .padding(.top, 24)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .frame(maxWidth: horizontalSizeClass == .regular ? 860 : .infinity)
            .frame(maxWidth: .infinity)
        }
        .background(SwissTheme.canvas.ignoresSafeArea())
        .navigationTitle("Page Speed")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(SwissTheme.canvas, for: .navigationBar)
        .overlay(alignment: .top) {
            if viewModel.status == .loading, viewModel.speed != nil {
                ProgressView()
                    .padding(8)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.top, 4)
            }
        }
        .task(id: viewModel.appState.foregroundRefreshNonce) {
            await viewModel.screenLoad.run(viewModel.appState.foregroundRefreshNonce, in: layoutGeneration) { await viewModel.load() }
        }
        .refreshable {
            await viewModel.screenLoad.refresh { await viewModel.load() }
        }
        .sheet(item: $pageDetail) { viewModel in
            PageDetailSheet(viewModel: viewModel)
        }
        .onChange(of: sheets?.closings) {
            pageDetail = nil
        }
    }

    // MARK: - Texts

    /// Seconds with two decimals: "1.24 s".
    static func secondsText(_ seconds: Double, locale: Locale = .current) -> String {
        let number = seconds.formatted(.number.precision(.fractionLength(2)).locale(locale))
        return String(localized: "\(number) s", comment: "A duration in seconds with decimals, e.g. 0.82 s")
    }

    // MARK: - Headline

    private func headline(_ speed: PageSpeed) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                SwissIconBadge(systemImage: "speedometer", tint: SwissTheme.cobalt, background: SwissTheme.cobaltTint, size: 22, iconScale: 0.5)
                    .accessibilityHidden(true)
                SwissKicker("\(String(localized: "Average Load Time")) · \(viewModel.range.kickerLabel(locale: locale))")
            }
            Text(verbatim: Self.secondsText(speed.total ?? 0, locale: locale))
                .swissFont(size: 32, weight: .bold)
                .tracking(-0.7)
                .monospacedDigit()
                .foregroundStyle(SwissTheme.inkPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .swissCard(cornerRadius: 16)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Phases

    /// One colour for each of the six phases, in Matomo's order; the legend names them.
    private static let phaseColors: [Color] = [
        SwissTheme.cyan, SwissTheme.cobalt, SwissTheme.indigo, SwissTheme.warning, SwissTheme.mint, SwissTheme.neutral,
    ]

    /// The colour of a phase by its name, so that a phase keeps its colour when another is missing.
    private static func color(of name: String) -> Color {
        let all = PageSpeed(network: 1, server: 1, transfer: 1, domProcessing: 1, domCompletion: 1, onLoad: 1).phases.map(\.name)
        return phaseColors[all.firstIndex(of: name) ?? phaseColors.count - 1]
    }

    private func phasesCard(_ phases: [(name: String, seconds: Double)]) -> some View {
        let sum = phases.reduce(0) { $0 + $1.seconds }
        return VStack(alignment: .leading, spacing: 12) {
            SwissKicker(String(localized: "Load Time by Phase"))
            GeometryReader { proxy in
                let gap: CGFloat = 2
                let width = max(0, proxy.size.width - gap * CGFloat(phases.count - 1))
                HStack(spacing: gap) {
                    ForEach(phases, id: \.name) { phase in
                        Rectangle()
                            .fill(Self.color(of: phase.name))
                            .frame(width: sum > 0 ? width * phase.seconds / sum : 0)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            }
            .frame(height: 14)
            .accessibilityHidden(true)

            VStack(spacing: 8) {
                ForEach(phases, id: \.name) { phase in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(Self.color(of: phase.name))
                            .frame(width: 10, height: 10)
                            .accessibilityHidden(true)
                        Text(verbatim: phase.name)
                            .foregroundStyle(SwissTheme.inkPrimary)
                        Spacer(minLength: 8)
                        Text(verbatim: Self.secondsText(phase.seconds, locale: locale))
                            .fontWeight(.semibold)
                            .monospacedDigit()
                            .foregroundStyle(SwissTheme.inkPrimary)
                    }
                    .font(.subheadline)
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .swissCard(cornerRadius: 16)
    }

    // MARK: - Trend

    /// A day of the trend that has timing data.
    struct TrendPoint: Identifiable, Equatable {
        let id: String
        let date: Date
        let seconds: Double
        /// Days that follow each other without a gap share a run, and with it a line.
        let run: Int
    }

    /// The days with timing data, oldest first. A day without data, or with a date that can't be read, ends a run:
    /// the line has a gap there instead of crossing it.
    static func trendPoints(_ days: [PageSpeedDay], calendar: Calendar = .current) -> [TrendPoint] {
        var points: [TrendPoint] = []
        var run = 0
        var isOpen = false
        for day in days {
            guard let seconds = day.seconds, seconds > 0, let stamp = DayStamp(matomoString: day.dateKey) else {
                if isOpen {
                    run += 1
                    isOpen = false
                }
                continue
            }
            points.append(TrendPoint(id: day.dateKey, date: stamp.date(in: calendar), seconds: seconds, run: run))
            isOpen = true
        }
        return points
    }

    /// Not shown: it only tells the lines of the chart apart.
    private static let runLabel = "run"

    @ViewBuilder
    private var trend: some View {
        if case let .failed(message) = viewModel.historyStatus {
            failure(message)
        }
        let points = Self.trendPoints(viewModel.history)
        if !points.isEmpty {
            trendCard(points)
        } else {
            switch viewModel.historyStatus {
            case .loading:
                loading
            case .loaded:
                note("No load times were recorded in the last 30 days.")
            case .unavailable:
                note("This Matomo server doesn't offer this report, or your token can't read it.")
            case .idle, .failed:
                EmptyView()
            }
        }
    }

    private func trendCard(_ points: [TrendPoint]) -> some View {
        let title = String(localized: "Load Time")
        // A day between two gaps has no line: it is drawn as a dot.
        let alone = points.filter { point in points.filter { $0.run == point.run }.count == 1 }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                SwissIconBadge(systemImage: "chart.xyaxis.line", tint: SwissTheme.cobalt, background: SwissTheme.cobaltTint, size: 22, iconScale: 0.5)
                    .accessibilityHidden(true)
                SwissKicker("\(title) · \(String(localized: "LAST 30 DAYS"))")
            }
            Chart {
                ForEach(points) { point in
                    LineMark(
                        x: .value("Date", point.date),
                        y: .value(title, point.seconds),
                        series: .value(Self.runLabel, point.run)
                    )
                    .interpolationMethod(.monotone)
                    .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                    .foregroundStyle(SwissTheme.cobalt)
                }
                ForEach(alone) { point in
                    PointMark(x: .value("Date", point.date), y: .value(title, point.seconds))
                        .symbolSize(28)
                        .foregroundStyle(SwissTheme.cobalt)
                }
            }
            .chartYScale(domain: .automatic(includesZero: true))
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) { value in
                    AxisGridLine().foregroundStyle(.clear)
                    AxisValueLabel {
                        if let date = value.as(Date.self) {
                            Text(verbatim: date.formatted(.dateTime.month(.abbreviated).day().locale(locale)))
                                .swissFont(size: 10.5, weight: .medium)
                                .foregroundStyle(SwissTheme.inkMuted)
                        }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.75, dash: [3, 3]))
                        .foregroundStyle(SwissTheme.border)
                    AxisValueLabel {
                        if let number = value.as(Double.self) {
                            Text(verbatim: number.formatted(.number.precision(.fractionLength(0...1)).locale(locale)))
                                .swissFont(size: 10.5, weight: .medium)
                                .monospacedDigit()
                                .foregroundStyle(SwissTheme.inkMuted)
                        }
                    }
                }
            }
            .frame(height: 180)
            // Axis labels share a fixed plot height and width; past xxLarge they overlap.
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)

            Text("Average load time per day, in seconds. Days without timing data are left out.")
                .font(.footnote)
                .foregroundStyle(SwissTheme.inkSecondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .swissCard(cornerRadius: 16)
    }

    // MARK: - Slowest pages

    @ViewBuilder
    private var pages: some View {
        if case let .failed(message) = viewModel.pagesStatus {
            failure(message)
        }
        if !viewModel.slowest.isEmpty {
            pagesCard(viewModel.slowest)
        } else {
            switch viewModel.pagesStatus {
            case .loading:
                loading
            case .loaded:
                note("No page with at least \(PageSpeedRanking.minimumHits) pageviews has a load time in this period.")
            case .unavailable:
                note("This Matomo server doesn't offer this report, or your token can't read it.")
            case .idle, .failed:
                EmptyView()
            }
        }
    }

    private func pagesCard(_ rows: [PageSpeedRow]) -> some View {
        let slowest = max(rows.map(\.seconds).max() ?? 0, 0.001)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                SwissKicker(String(localized: "Slowest Pages"))
                Spacer()
                SwissKicker(String(localized: "Load Time"))
            }
            ForEach(rows) { row in
                if let detail = viewModel.makePageDetail(for: row) {
                    Button {
                        pageDetail = detail
                    } label: {
                        pageRow(row, slowest: slowest).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(Text("Shows this page's figures, its trend, and where its visitors came from and went next."))
                } else {
                    pageRow(row, slowest: slowest)
                }
            }
            Text("Among the \(PageSpeedViewModel.pageLimit) most viewed pages, with at least \(PageSpeedRanking.minimumHits) pageviews.")
                .font(.footnote)
                .foregroundStyle(SwissTheme.inkSecondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .swissCard(cornerRadius: 16)
    }

    /// The page, its load time, and its pageviews below. VoiceOver reads the three as one.
    private func pageRow(_ row: PageSpeedRow, slowest: Double) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: row.label.isEmpty ? String(localized: "(Unknown)") : row.label)
                    .foregroundStyle(SwissTheme.inkPrimary)
                    // Large text leaves room for a few letters on one line.
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                Text(verbatim: Self.secondsText(row.seconds, locale: locale))
                    .fontWeight(.semibold)
                    .monospacedDigit()
                    .foregroundStyle(SwissTheme.inkPrimary)
            }
            .font(.subheadline)
            SwissProgressTrack(fraction: row.seconds / slowest, height: 4)
            Text("\(MetricFormatter.integer(row.hits)) pageviews", comment: "How often a page was viewed, e.g. 1,204 pageviews")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(SwissTheme.inkSecondary)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - States

    private var retryButton: some View {
        Button("Retry") {
            Task { await viewModel.screenLoad.refresh { await viewModel.load() } }
        }
        .disabled(viewModel.isLoading)
    }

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

    /// Above what was loaded earlier, or in place of a part.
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

    @ViewBuilder
    private var stateView: some View {
        switch viewModel.status {
        case .idle, .loading, .loaded:
            ProgressView("Loading…")
                .frame(maxWidth: .infinity)
        case .unavailable:
            ReportUnavailableView()
        case let .failed(message):
            ContentUnavailableView {
                Label("Couldn't Load", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                retryButton
                    .buttonStyle(.borderedProminent)
            }
        }
    }
}
