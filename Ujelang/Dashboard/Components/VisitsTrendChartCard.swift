import Charts
import SwiftUI
import UjelangCore
import UjelangDesign

/// Interactive Swift Charts trend card with Swiss editorial hero header, dashed gridlines, and scrub tooltip.
struct VisitsTrendChartCard: View {
    /// Upper-case period label ("TODAY"); the kicker reads "<METRIC> · <period>".
    let periodKicker: String
    /// The period's value of `metric` (from the summary, not the chart buckets); `nil` when not reported.
    let heroValue: Double?
    let delta: TrendDelta?
    let points: [SparklinePoint]
    let windowTitle: String
    let availableMetrics: [ChartMetric]
    @Binding var metric: ChartMetric
    /// Visitors in the last 30 minutes; `nil` hides the real-time pill.
    let liveVisitors: Int?
    /// Names an unusual comparison window ("vs previous month (full)") under the delta.
    let comparisonCaption: String?
    /// Matomo annotations; each annotated bucket gets a dashed rule and a dot, and its note in the tooltip.
    let annotations: [ChartAnnotation]
    /// Upper-case name of what the points count when it is none of the chart metrics ("PAGEVIEWS" of one page,
    /// in the points' visits); `nil` names the metric.
    let seriesKicker: String?
    /// Its name for the chart's marks, which VoiceOver and the audio graph read ("Pageviews").
    let seriesTitle: String?

    /// What the marks count.
    private var valueTitle: String {
        seriesTitle ?? metric.title
    }

    @State private var selectedDate: Date?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The upper half of a folded iPhone is filled by this card.
    @Environment(\.fillsHeight) private var fillsHeight
    @Environment(\.hasFold) private var hasFold

    /// Beside the fold the window's total takes only its own width: with half of the card each, German numbers and
    /// labels next to it are cut off. Larger text needs its half.
    private var givesHeroTheRest: Bool { hasFold && dynamicTypeSize <= .xLarge }

    private var chartHeight: (min: CGFloat, max: CGFloat) { fillsHeight ? (110, .infinity) : (196, 196) }

    init(
        periodKicker: String,
        heroValue: Double?,
        delta: TrendDelta? = nil,
        points: [SparklinePoint],
        windowTitle: String,
        liveVisitors: Int? = nil,
        comparisonCaption: String? = nil,
        metric: Binding<ChartMetric> = .constant(.visits),
        availableMetrics: [ChartMetric] = [.visits],
        annotations: [ChartAnnotation] = [],
        seriesKicker: String? = nil,
        seriesTitle: String? = nil
    ) {
        self.seriesKicker = seriesKicker
        self.seriesTitle = seriesTitle
        self.annotations = annotations
        self.periodKicker = periodKicker
        self.heroValue = heroValue
        self.delta = delta
        self.points = points
        self.windowTitle = windowTitle
        self.liveVisitors = liveVisitors
        self.comparisonCaption = comparisonCaption
        self._metric = metric
        self.availableMetrics = availableMetrics
        _chartSeries = State(initialValue: ChartSeries(points: points, metric: metric.wrappedValue, annotations: annotations))
    }

    /// Parsed once per `points`/`metric` change, not on every body pass (scrubbing re-renders often).
    @State private var chartSeries: ChartSeries

    private var total: Double {
        chartSeries.points.reduce(0) { $0 + $1.value }
    }

    private var selectedPoint: ChartPoint? {
        guard let selectedDate else {
            return nil
        }
        return chartSeries.points.min { lhs, rhs in
            abs(lhs.date.timeIntervalSince(selectedDate)) < abs(rhs.date.timeIntervalSince(selectedDate))
        }
    }

    private var peakPoint: ChartPoint? {
        chartSeries.points.max { $0.value < $1.value }
    }

    private var average: Double {
        guard !chartSeries.points.isEmpty else { return 0 }
        return total / Double(chartSeries.points.count)
    }

    private var heroText: String {
        if let selectedPoint {
            return metric.format(selectedPoint.value)
        }
        return heroValue.map { metric.format($0) } ?? MetricFormatter.notAvailable
    }

    /// "1,311/d" for additive metrics, the plain mean otherwise.
    private var averageText: String {
        let formatted = metric.format(average)
        guard metric.isAdditive else {
            return formatted
        }
        return chartSeries.isMonthly ? String(localized: "\(formatted)/mo") : String(localized: "\(formatted)/d")
    }

    /// The window's total for additive metrics, its mean otherwise.
    private var windowSummaryText: String {
        metric.isAdditive
            ? String(localized: "\(metric.format(total)) total")
            : String(localized: "\(metric.format(average)) average", comment: "Mean of a chart metric over the chart window")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SwissAdaptiveStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        SwissIconBadge(
                            systemImage: "chart.xyaxis.line",
                            tint: SwissTheme.cobalt,
                            background: SwissTheme.cobaltTint,
                            size: 22,
                            iconScale: 0.50
                        )

                        if let selectedPoint {
                            SwissKicker(selectedPoint.tooltipDate)
                        } else {
                            metricMenu
                        }
                    }

                    SwissAdaptiveStack(alignment: .center, spacing: 8) {
                        Text(heroText)
                            .swissFont(size: 32, weight: .bold)
                            .tracking(-0.7)
                            .monospacedDigit()
                            .foregroundStyle(selectedPoint != nil ? SwissTheme.cobalt : SwissTheme.inkPrimary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)

                        if selectedPoint == nil, let delta {
                            DeltaBadge(delta: delta)
                        }
                    }

                    if selectedPoint == nil, delta != nil, let comparisonCaption {
                        Text(comparisonCaption)
                            .font(.caption2)
                            .foregroundStyle(SwissTheme.inkMuted)
                            .swissLineLimit(2)
                    }

                    if selectedPoint == nil, let liveVisitors {
                        LiveVisitorsPill(count: liveVisitors)
                    }
                }

                Spacer(minLength: 8)

                VStack(alignment: dynamicTypeSize.isAccessibilitySize ? .leading : .trailing, spacing: 4) {
                    SwissKicker(windowTitle)

                    Text(windowSummaryText)
                        .swissFont(size: 15, weight: .semibold)
                        .monospacedDigit()
                        .foregroundStyle(SwissTheme.inkPrimary)
                        .lineLimit(1)
                }
                .fixedSize(horizontal: givesHeroTheRest, vertical: false)
            }

            if chartSeries.points.isEmpty {
                ContentUnavailableView(
                    "No Trend Data",
                    systemImage: "chart.xyaxis.line",
                    description: Text("No trend points were returned for this period.")
                )
                .frame(maxWidth: .infinity)
                .frame(height: 180)
            } else {
                Chart {
                    ForEach(chartSeries.points) { point in
                        AreaMark(
                            x: .value("Date", point.date),
                            y: .value(valueTitle, point.value)
                        )
                        .interpolationMethod(.monotone)
                        .foregroundStyle(
                            LinearGradient(
                                stops: [
                                    .init(color: SwissTheme.cobalt.opacity(0.22), location: 0),
                                    .init(color: SwissTheme.cyan.opacity(0.06), location: 0.6),
                                    .init(color: SwissTheme.cyan.opacity(0.0), location: 1),
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )

                        LineMark(
                            x: .value("Date", point.date),
                            y: .value(valueTitle, point.value)
                        )
                        .interpolationMethod(.monotone)
                        .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                        .foregroundStyle(SwissTheme.brandAccentGradient)
                    }

                    // For the eye only: VoiceOver would read these marks as further values of the line.
                    ForEach(chartSeries.annotatedPoints) { point in
                        RuleMark(x: .value("Annotation", point.date))
                            .foregroundStyle(SwissTheme.warning.opacity(0.55))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))
                            .accessibilityHidden(true)
                        PointMark(
                            x: .value("Annotation", point.date),
                            y: .value(valueTitle, 0)
                        )
                        .symbol(point.annotations.contains(where: \.starred) ? .diamond : .circle)
                        .symbolSize(34)
                        .foregroundStyle(SwissTheme.warning)
                        .accessibilityHidden(true)
                    }

                    if let selectedPoint {
                        RuleMark(x: .value("Selected", selectedPoint.date))
                            .foregroundStyle(SwissTheme.inkMuted.opacity(0.55))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            .annotation(
                                position: .top,
                                spacing: 6,
                                overflowResolution: .init(x: .fit(to: .chart), y: .disabled)
                            ) {
                                scrubTooltip(for: selectedPoint)
                            }
                            .accessibilityHidden(true)

                        PointMark(
                            x: .value("Selected", selectedPoint.date),
                            y: .value(valueTitle, selectedPoint.value)
                        )
                        .symbolSize(160)
                        .foregroundStyle(SwissTheme.cobalt.opacity(0.18))
                        .accessibilityHidden(true)

                        PointMark(
                            x: .value("Selected", selectedPoint.date),
                            y: .value(valueTitle, selectedPoint.value)
                        )
                        .symbolSize(68)
                        .foregroundStyle(SwissTheme.surface)
                        .accessibilityHidden(true)

                        PointMark(
                            x: .value("Selected", selectedPoint.date),
                            y: .value(valueTitle, selectedPoint.value)
                        )
                        .symbolSize(28)
                        .foregroundStyle(SwissTheme.cobalt)
                        .accessibilityHidden(true)
                    } else if let latestPoint = chartSeries.points.last {
                        PointMark(
                            x: .value("Latest", latestPoint.date),
                            y: .value(valueTitle, latestPoint.value)
                        )
                        .symbolSize(160)
                        .foregroundStyle(SwissTheme.cobalt.opacity(0.18))
                        .accessibilityHidden(true)

                        PointMark(
                            x: .value("Latest", latestPoint.date),
                            y: .value(valueTitle, latestPoint.value)
                        )
                        .symbolSize(68)
                        .foregroundStyle(SwissTheme.surface)
                        .accessibilityHidden(true)

                        PointMark(
                            x: .value("Latest", latestPoint.date),
                            y: .value(valueTitle, latestPoint.value)
                        )
                        .symbolSize(28)
                        .foregroundStyle(SwissTheme.cobalt)
                        .accessibilityHidden(true)
                    }
                }
                .chartXSelection(value: $selectedDate)
                .chartYScale(domain: .automatic(includesZero: true))
                .chartPlotStyle { plotArea in
                    plotArea.padding(.trailing, 4)
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) { value in
                        AxisGridLine().foregroundStyle(.clear)
                        AxisValueLabel {
                            if let date = value.as(Date.self) {
                                Text(ChartDateFormatting.axisLabel(for: date, isMonthly: chartSeries.isMonthly))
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
                            if let number = value.as(Double.self) ?? value.as(Int.self).map(Double.init) {
                                Text(axisLabel(for: number))
                                    .swissFont(size: 10.5, weight: .medium)
                                    .monospacedDigit()
                                    .foregroundStyle(SwissTheme.inkMuted)
                            }
                        }
                    }
                }
                .padding(.top, selectedPoint != nil ? 32 : 8)
                .frame(minHeight: chartHeight.min, idealHeight: chartHeight.min, maxHeight: chartHeight.max)
                // Axis labels share a fixed plot height and width; past xxLarge they overlap.
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)

                if let latest = chartSeries.annotatedPoints.last, let note = latest.annotations.first {
                    annotationFootnote(point: latest, note: note)
                }

                if chartSeries.points.count >= 2, let peak = peakPoint {
                    Rectangle()
                        .fill(SwissTheme.divider)
                        .frame(height: 1)

                    SwissAdaptiveStack(spacing: 12, columnSpacing: 8) {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.up.to.line")
                                .swissFont(size: 10.5, weight: .semibold)
                                .foregroundStyle(SwissTheme.cobalt)
                                .accessibilityHidden(true)

                            Text("Peak")
                                .font(.caption)
                                .foregroundStyle(SwissTheme.inkSecondary)

                            Text(metric.format(peak.value))
                                .font(.caption.weight(.bold))
                                .monospacedDigit()
                                .fixedSize()
                                .foregroundStyle(SwissTheme.inkPrimary)

                            Text("· \(ChartDateFormatting.axisLabel(for: peak.date, isMonthly: chartSeries.isMonthly))")
                                .font(.caption)
                                .foregroundStyle(SwissTheme.inkMuted)
                        }

                        Spacer(minLength: 8)

                        HStack(spacing: 5) {
                            Image(systemName: "chart.bar.fill")
                                .swissFont(size: 10.5, weight: .semibold)
                                .foregroundStyle(SwissTheme.cyan)
                                .accessibilityHidden(true)

                            Text("Avg")
                                .font(.caption)
                                .foregroundStyle(SwissTheme.inkSecondary)

                            Text(averageText)
                                .font(.caption.weight(.bold))
                                .monospacedDigit()
                                .foregroundStyle(SwissTheme.inkPrimary)
                        }
                    }
                    .swissLineLimit(2)
                }
            }
        }
        .padding(16)
        .overlay(alignment: .top) {
            SwissTheme.brandAccentGradient
                .frame(height: 3)
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .swissCard(cornerRadius: 16)
        .onChange(of: points) { _, newPoints in
            chartSeries = ChartSeries(points: newPoints, metric: metric, annotations: annotations)
            selectedDate = nil
        }
        .onChange(of: metric) { _, newMetric in
            chartSeries = ChartSeries(points: points, metric: newMetric, annotations: annotations)
            selectedDate = nil
        }
        .onChange(of: annotations) { _, newAnnotations in
            chartSeries = ChartSeries(points: points, metric: metric, annotations: newAnnotations)
        }
    }

    /// Kicker with a menu of the metrics this series reports; a plain kicker when there is only one.
    @ViewBuilder
    private var metricMenu: some View {
        let kicker = String(localized: "\(seriesKicker ?? metric.kickerTitle) · \(periodKicker)", comment: "Trend card kicker: metric · period")
        if availableMetrics.count > 1 {
            Menu {
                Picker(selection: $metric) {
                    ForEach(availableMetrics, id: \.self) { candidate in
                        Text(candidate.title).tag(candidate)
                    }
                } label: {
                    Text("Chart Metric")
                }
            } label: {
                HStack(spacing: 3) {
                    SwissKicker(kicker)
                    Image(systemName: "chevron.down")
                        .swissFont(size: 8, weight: .bold)
                        .foregroundStyle(SwissTheme.inkMuted)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Chart Metric"))
            .accessibilityValue(Text(metric.title))
        } else {
            SwissKicker(kicker)
        }
    }

    private func axisLabel(for value: Double) -> String {
        switch metric {
        case .visits, .uniqueVisitors, .actions:
            Int(value.rounded()).formatted(.number.notation(.compactName))
        case .bounceRate:
            (value / 100).formatted(.percent.precision(.fractionLength(0)))
        case .avgTime:
            MetricFormatter.duration(seconds: Int(value.rounded()))
        }
    }

    /// The most recent note in the window, under the chart (also what VoiceOver reads, as the marks
    /// themselves are not focusable).
    private func annotationFootnote(point: ChartPoint, note: ChartAnnotation) -> some View {
        let date = ChartDateFormatting.axisLabel(for: point.date, isMonthly: chartSeries.isMonthly)
        let more = chartSeries.annotatedPoints.reduce(0) { $0 + $1.annotations.count } - 1
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: note.starred ? "star.fill" : "text.bubble.fill")
                .font(.caption2)
                .foregroundStyle(SwissTheme.warning)
                .accessibilityHidden(true)
            Text(verbatim: "\(date) · \(note.note)")
                .font(.caption)
                .foregroundStyle(SwissTheme.inkSecondary)
                .lineLimit(2)
            if more > 0 {
                Text("+\(more) more", comment: "More chart annotations than the one shown")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(SwissTheme.inkMuted)
                    .fixedSize()
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Annotation: \(date), \(note.note)"))
    }

    private func scrubTooltip(for point: ChartPoint) -> some View {
        VStack(alignment: .center, spacing: 1) {
            Text(point.tooltipDate)
                .font(.caption2)
                .foregroundStyle(SwissTheme.inkSecondary)
            Text(metric == .visits ? String(localized: "\(metric.format(point.value)) visits") : metric.format(point.value))
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(SwissTheme.inkPrimary)
            ForEach(point.annotations.prefix(2), id: \.self) { annotation in
                Label(annotation.note, systemImage: annotation.starred ? "star.fill" : "text.bubble.fill")
                    .labelStyle(.titleAndIcon)
                    .font(.caption2)
                    .foregroundStyle(SwissTheme.inkPrimary)
                    .lineLimit(2)
                    .frame(maxWidth: 200)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(SwissTheme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(SwissTheme.border, lineWidth: 1)
        )
        .shadow(color: SwissTheme.cardShadow, radius: 6, y: 2)
    }
}

/// "● 12 in the last 30 min" under the hero number.
private struct LiveVisitorsPill: View {
    let count: Int
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(SwissTheme.positive)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
            Text("\(count) in the last 30 min", comment: "Real-time visitors pill, e.g. 12 in the last 30 min")
                .swissFont(size: 11.5, weight: .semibold)
                .monospacedDigit()
                .foregroundStyle(SwissTheme.inkPrimary)
                .swissLineLimit(2)
                // Never cut: German needs more room than the column beside the period's total leaves it.
                .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: false)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(SwissTheme.positiveTint, in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(count) visitors in the last 30 minutes"))
    }
}

private struct ChartPoint: Identifiable {
    let id: String
    let date: Date
    let value: Double
    let tooltipDate: String
    var annotations: [ChartAnnotation] = []
}

@MainActor
private struct ChartSeries {
    let points: [ChartPoint]
    let isMonthly: Bool

    var annotatedPoints: [ChartPoint] {
        points.filter { !$0.annotations.isEmpty }
    }

    /// Buckets without a value for `metric` are left out rather than drawn as zero.
    init(points rawPoints: [SparklinePoint], metric: ChartMetric, annotations: [ChartAnnotation] = []) {
        let annotationsByBucket = ChartAnnotation.byBucket(annotations, in: rawPoints)
        var parsed: [ChartPoint] = []
        parsed.reserveCapacity(rawPoints.count)
        var detectedMonthly = false

        for point in rawPoints {
            if let value = metric.value(of: point),
               let (date, isMonthly) = ChartDateFormatting.parse(dateKey: point.dateKey)
            {
                if isMonthly {
                    detectedMonthly = true
                }
                let label = ChartDateFormatting.tooltipLabel(for: date, isMonthly: isMonthly)
                parsed.append(ChartPoint(
                    id: point.id, date: date, value: value, tooltipDate: label,
                    annotations: annotationsByBucket[point.id] ?? []
                ))
            }
        }

        self.points = parsed.sorted { $0.date < $1.date }
        self.isMonthly = detectedMonthly
    }
}

/// Reads the chart buckets' days and months as the server names them, and writes them for an axis. Also used by the
/// report's trend chart.
@MainActor
enum ChartDateFormatting {
    private static let posixLocale = Locale(identifier: "en_US_POSIX")

    private static let dayParser: DateFormatter = makeFormatter(format: "yyyy-MM-dd")
    private static let monthParser: DateFormatter = makeFormatter(format: "yyyy-MM")
    // Display formatters follow the user's language and region ("Dec 11" / "11. Dez.").
    private static let dayAxisFormatter: DateFormatter = makeFormatter(template: "MMMd")
    private static let monthAxisFormatter: DateFormatter = makeFormatter(template: "MMM")
    private static let dayTooltipFormatter: DateFormatter = makeFormatter(template: "yMMMd")
    private static let monthTooltipFormatter: DateFormatter = makeFormatter(template: "yMMM")

    static func parse(dateKey: String) -> (date: Date, isMonthly: Bool)? {
        let trimmed = dateKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let primaryToken = trimmed.split(separator: ",", maxSplits: 1).first.map(String.init) ?? trimmed

        if let dayDate = dayParser.date(from: primaryToken) {
            return (dayDate, false)
        }
        if let monthDate = monthParser.date(from: primaryToken) {
            return (monthDate, true)
        }
        return nil
    }

    static func axisLabel(for date: Date, isMonthly: Bool) -> String {
        (isMonthly ? monthAxisFormatter : dayAxisFormatter).string(from: date)
    }

    static func tooltipLabel(for date: Date, isMonthly: Bool) -> String {
        (isMonthly ? monthTooltipFormatter : dayTooltipFormatter).string(from: date)
    }

    private static func makeFormatter(format: String) -> DateFormatter {
        // Parse and format using Gregorian dates in TimeZone.current so AxisMarks ticks align across all timezones.
        let formatter = DateFormatter()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        formatter.calendar = calendar
        formatter.locale = posixLocale
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = format
        return formatter
    }

    private static func makeFormatter(template: String) -> DateFormatter {
        let formatter = makeFormatter(format: "")
        formatter.locale = .autoupdatingCurrent
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter
    }
}
