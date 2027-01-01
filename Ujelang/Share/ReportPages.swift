import SwiftUI
import UjelangCore
import UjelangDesign

/// One page of the report at its paper size: header, the page's content, footer. Drawn with fixed point sizes in the
/// light scheme, without shadows or blur, so every text and line stays a text and a line in the PDF.
struct ReportPageView: View {
    let content: ReportContent
    let page: ReportPage
    /// Counted from 1.
    let pageNumber: Int
    let pageCount: Int
    let size: CGSize

    static let margin: CGFloat = 44

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ReportHeader(content: content)
                .padding(.bottom, 22)

            switch page {
            case .overview:
                ReportOverview(content: content)
            case .lists:
                ReportLists(content: content)
            case .goalsAndChanges:
                ReportGoalsAndChanges(content: content)
            }

            Spacer(minLength: 0)

            ReportFooter(content: content, pageNumber: pageNumber, pageCount: pageCount)
        }
        .padding(Self.margin)
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .background(Color.white)
    }
}

// MARK: - Type and lines

private enum ReportStyle {
    static let ink = SwissTheme.inkPrimary
    static let secondary = SwissTheme.inkSecondary
    static let muted = SwissTheme.inkMuted
    static let line = SwissTheme.border

    static func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }
}

private struct ReportRule: View {
    var color = ReportStyle.line

    var body: some View {
        Rectangle().fill(color).frame(height: 0.75)
    }
}

/// "TOP PAGES" over a section.
private struct ReportSectionTitle: View {
    let title: String
    var trailing: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: title.uppercased())
                    .font(ReportStyle.font(9, .semibold))
                    .tracking(0.8)
                    .foregroundStyle(ReportStyle.ink)
                Spacer(minLength: 8)
                if let trailing {
                    Text(verbatim: trailing)
                        .font(ReportStyle.font(8.5))
                        .foregroundStyle(ReportStyle.muted)
                }
            }
            .lineLimit(1)
            ReportRule(color: ReportStyle.ink)
        }
    }
}

// MARK: - Header and footer

private struct ReportHeader: View {
    let content: ReportContent

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                Text(verbatim: String(content.siteName.trimmingCharacters(in: .whitespaces).prefix(1)).uppercased())
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.white)
                    .frame(width: 30, height: 30)
                    .background(SwissSiteAccent.color(for: content.siteID), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: content.siteName)
                        .font(ReportStyle.font(16, .semibold))
                        .foregroundStyle(ReportStyle.ink)
                    if !content.host.isEmpty {
                        Text(verbatim: content.host)
                            .font(ReportStyle.font(9.5))
                            .foregroundStyle(ReportStyle.muted)
                    }
                }
                .lineLimit(1)

                Spacer(minLength: 12)

                VStack(alignment: .trailing, spacing: 1) {
                    Text(verbatim: content.rangeTitle)
                        .font(ReportStyle.font(11, .semibold))
                        .foregroundStyle(ReportStyle.ink)
                    if let segmentName = content.segmentName {
                        Text("Segment: \(segmentName)")
                            .font(ReportStyle.font(9.5))
                            .foregroundStyle(SwissTheme.indigo)
                    }
                }
                .lineLimit(1)
            }
            ReportRule()
        }
    }
}

/// "Qumara · Alpenblog · Last 7 days · Segment: Mobile            Page 2 of 3 · Dec 17, 2026"
///
/// A report made from an older copy of the dashboard says from when its figures are:
/// "Page 2 of 3 · Figures from Dec 17, 2026 · Created Dec 25, 2026". The two dates take the room of the segment,
/// which the header of every page names in full.
private struct ReportFooter: View {
    let content: ReportContent
    let pageNumber: Int
    let pageCount: Int
    @Environment(\.locale) private var locale
    @Environment(\.timeZone) private var timeZone

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        calendar.timeZone = timeZone
        return calendar
    }

    private var source: String {
        var parts = [content.siteName, content.rangeTitle]
        if let segmentName = content.segmentName, content.figuresDate(calendar: calendar) == nil {
            parts.append(String(localized: "Segment: \(segmentName)"))
        }
        return parts.joined(separator: " · ")
    }

    private func day(_ date: Date) -> String {
        date.formatted(
            Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale, calendar: calendar, timeZone: timeZone)
        )
    }

    /// The page, then the report's date; with older figures their date and the report's, each named.
    private var pageAndDates: String {
        let page = String(localized: "Page \(pageNumber) of \(pageCount)", comment: "Footer of a PDF report page, e.g. Page 2 of 3")
        let created = day(content.createdAt)
        guard let figuresDate = content.figuresDate(calendar: calendar) else {
            return [page, created].joined(separator: " · ")
        }
        return [
            page,
            String(localized: "Figures from \(day(figuresDate))", comment: "Footer of a PDF report made from older figures, e.g. Figures from Dec 17, 2026"),
            String(localized: "Created \(created)", comment: "Footer of a PDF report made from older figures: the day the report was made, e.g. Created Dec 25, 2026"),
        ].joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ReportRule()
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: "Qumara")
                    .font(ReportStyle.font(8.5, .bold))
                    .foregroundStyle(SwissTheme.cobalt)
                // A long site name loses its end, never the middle of the line: "Alpenblog · Last 7 Da…ent: Mobile".
                Text(verbatim: source)
                    .truncationMode(.tail)
                Spacer(minLength: 12)
                Text(verbatim: pageAndDates)
                    .fixedSize()
            }
            .font(ReportStyle.font(8.5))
            .foregroundStyle(ReportStyle.muted)
            .lineLimit(1)
        }
    }
}

// MARK: - Overview

private struct ReportOverview: View {
    let content: ReportContent

    private var snapshot: SiteDashboardSnapshot { content.snapshot }

    private var delta: TrendDelta? {
        snapshot.previousSummary.map { MetricFormatter.trend(current: snapshot.summary.visits, previous: $0.visits) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: String(localized: "\(ChartMetric.visits.kickerTitle) · \(snapshot.range.kickerLabel())"))
                    .font(ReportStyle.font(9, .semibold))
                    .tracking(0.8)
                    .foregroundStyle(ReportStyle.muted)
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(verbatim: MetricFormatter.integer(snapshot.summary.visits))
                        .font(ReportStyle.font(34, .bold))
                        .tracking(-0.7)
                        .foregroundStyle(ReportStyle.ink)
                    if let delta {
                        Text(verbatim: delta.formatted)
                            .font(ReportStyle.font(12, .semibold))
                            .foregroundStyle(SwissDeltaStyle(direction: delta.direction).foreground)
                    }
                    if delta != nil, let caption = snapshot.range.comparisonCaption {
                        Text(verbatim: caption)
                            .font(ReportStyle.font(9.5))
                            .foregroundStyle(ReportStyle.muted)
                    }
                }
                .monospacedDigit()
                .lineLimit(1)
            }

            if snapshot.sparkline.count >= 2 {
                ReportTrendChart(points: snapshot.sparkline)
                    .frame(height: 150)
            }

            ReportFigureGrid(items: DashboardMetricItems.items(for: snapshot), columns: 3)

            if !content.summaryFacts.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    ReportSectionTitle(title: String(localized: "Summary"))
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(content.summaryFacts) { fact in
                            Text(verbatim: fact.text)
                                .font(ReportStyle.font(11))
                                .foregroundStyle(ReportStyle.ink)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
    }
}

/// The visits of the chart's buckets as a line over a zero baseline, with the highest value and the first and
/// last bucket named. Paths only: a chart view would become a picture in the PDF.
private struct ReportTrendChart: View {
    let points: [SparklinePoint]

    private var highest: Int {
        max(points.map(\.visits).max() ?? 0, 1)
    }

    /// The first and the last bucket as the dashboard's chart names them; a bucket that can't be read has no name.
    private func axisLabel(_ point: SparklinePoint?) -> String {
        guard let point, let (date, isMonthly) = ChartDateFormatting.parse(dateKey: point.dateKey) else {
            return ""
        }
        return ChartDateFormatting.axisLabel(for: date, isMonthly: isMonthly)
    }

    var body: some View {
        VStack(spacing: 5) {
            HStack(alignment: .top, spacing: 6) {
                VStack(alignment: .trailing) {
                    Text(verbatim: MetricFormatter.compactInteger(highest))
                    Spacer(minLength: 0)
                    Text(verbatim: MetricFormatter.integer(0))
                }
                .frame(width: 34, alignment: .trailing)

                GeometryReader { proxy in
                    let size = proxy.size
                    ZStack {
                        Path { path in
                            for fraction in [0, 0.5, 1] as [CGFloat] {
                                path.move(to: CGPoint(x: 0, y: size.height * fraction))
                                path.addLine(to: CGPoint(x: size.width, y: size.height * fraction))
                            }
                        }
                        .stroke(ReportStyle.line, lineWidth: 0.5)

                        line(in: size, closed: true)
                            .fill(SwissTheme.cobalt.opacity(0.08))
                        line(in: size, closed: false)
                            .stroke(SwissTheme.cobalt, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                    }
                }
            }
            HStack {
                Text(verbatim: axisLabel(points.first))
                Spacer(minLength: 8)
                Text(verbatim: axisLabel(points.last))
            }
            .padding(.leading, 40)
        }
        .font(ReportStyle.font(8.5))
        .monospacedDigit()
        .foregroundStyle(ReportStyle.muted)
        .lineLimit(1)
    }

    private func line(in size: CGSize, closed: Bool) -> Path {
        Path { path in
            let step = size.width / CGFloat(max(points.count - 1, 1))
            for (index, point) in points.enumerated() {
                let position = CGPoint(
                    x: CGFloat(index) * step,
                    y: size.height * (1 - CGFloat(max(point.visits, 0)) / CGFloat(highest))
                )
                if index == 0 {
                    path.move(to: position)
                } else {
                    path.addLine(to: position)
                }
            }
            if closed {
                path.addLine(to: CGPoint(x: size.width, y: size.height))
                path.addLine(to: CGPoint(x: 0, y: size.height))
                path.closeSubpath()
            }
        }
    }
}

/// Figures in cells divided by hairlines: the dashboard's key figures, and the goals' conversions.
private struct ReportFigureGrid: View {
    let items: [KPIMetricItem]
    let columns: Int

    private var rows: [[KPIMetricItem]] {
        stride(from: 0, to: items.count, by: columns).map { Array(items[$0 ..< min($0 + columns, items.count)]) }
    }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, row in
                if rowIndex > 0 {
                    ReportRule()
                }
                HStack(spacing: 0) {
                    ForEach(0 ..< columns, id: \.self) { column in
                        if column > 0 {
                            Rectangle().fill(ReportStyle.line).frame(width: 0.75)
                        }
                        cell(column < row.count ? row[column] : nil)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .overlay(Rectangle().strokeBorder(ReportStyle.line, lineWidth: 0.75))
    }

    private func cell(_ item: KPIMetricItem?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: (item?.title ?? "").uppercased())
                .font(ReportStyle.font(8, .semibold))
                .tracking(0.6)
                .foregroundStyle(ReportStyle.muted)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: item?.value ?? "")
                    .font(ReportStyle.font(16, .semibold))
                    .foregroundStyle(ReportStyle.ink)
                if let delta = item?.delta {
                    Text(verbatim: delta.formatted)
                        .font(ReportStyle.font(8.5, .semibold))
                        .foregroundStyle(SwissDeltaStyle(direction: delta.direction).foreground)
                }
            }
            .monospacedDigit()
        }
        .lineLimit(1)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Lists

private struct ReportLists: View {
    let content: ReportContent

    var body: some View {
        let lists = content.lists
        let pages = lists.first { $0.kind == .pages }
        let others = lists.filter { $0.kind != .pages }
        VStack(alignment: .leading, spacing: 26) {
            if let pages {
                ReportListSection(list: pages)
            }
            if !others.isEmpty {
                HStack(alignment: .top, spacing: 24) {
                    ForEach(others) { list in
                        ReportListSection(list: list)
                    }
                }
            }
        }
    }
}

private struct ReportListSection: View {
    let list: ReportContent.List

    private var topList: TopList {
        switch list.kind {
        case .pages: .pages
        case .referrers: .referrers
        case .countries: .countries
        }
    }

    private func label(of row: RankedRow) -> String {
        let base = row.label.isEmpty ? String(localized: "(Unknown)") : row.label
        guard list.kind == .countries, let code = row.code, let flag = MetricFormatter.flagEmoji(countryCode: code) else {
            return base
        }
        return "\(flag) \(base)"
    }

    private func share(of row: RankedRow) -> String {
        guard list.total > 0 else {
            return ""
        }
        return MetricFormatter.percent(Double(row.value) / Double(list.total) * 100)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ReportSectionTitle(title: topList.title, trailing: topList.valueHeader)
                .padding(.bottom, 2)
            ForEach(Array(list.rows.enumerated()), id: \.offset) { index, row in
                if index > 0 {
                    ReportRule(color: SwissTheme.divider)
                }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: MetricFormatter.integer(index + 1))
                        .foregroundStyle(ReportStyle.muted)
                        .frame(width: 14, alignment: .trailing)
                    Text(verbatim: label(of: row))
                        .foregroundStyle(ReportStyle.ink)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(verbatim: MetricFormatter.integer(row.value))
                        .fontWeight(.semibold)
                        .foregroundStyle(ReportStyle.ink)
                    Text(verbatim: share(of: row))
                        .foregroundStyle(ReportStyle.muted)
                        .frame(width: 42, alignment: .trailing)
                }
                .font(ReportStyle.font(10))
                .monospacedDigit()
                .lineLimit(1)
                .padding(.vertical, 5)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

// MARK: - Goals and changes

private struct ReportGoalsAndChanges: View {
    let content: ReportContent

    private func goalItems(_ summary: GoalSummary) -> [KPIMetricItem] {
        var items = [
            KPIMetricItem(title: String(localized: "Conversions"), value: MetricFormatter.integer(summary.conversions)),
            KPIMetricItem(
                title: String(localized: "Conv. Rate"),
                value: summary.conversionRate.map { MetricFormatter.percent($0.numericValue) } ?? "–"
            ),
        ]
        if let revenue = summary.revenue, revenue > 0 {
            items.append(KPIMetricItem(
                title: String(localized: "Revenue"),
                value: GoalSummary.formatRevenue(revenue, currencyCode: content.currencyCode)
            ))
        }
        return items
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            if let summary = content.goalSummary {
                VStack(alignment: .leading, spacing: 10) {
                    ReportSectionTitle(title: String(localized: "Goals"))
                    ReportFigureGrid(items: goalItems(summary), columns: 3)
                }
            }

            let changes = content.changes
            if !changes.isEmpty {
                VStack(alignment: .leading, spacing: 16) {
                    ReportSectionTitle(
                        title: String(localized: "What Changed"), trailing: content.snapshot.range.moversCaption
                    )
                    ForEach(changes) { section in
                        ReportChangesSection(section: section)
                    }
                }
            }
        }
    }
}

/// "/pricing    1,204 → 1,516    +312    +26%"
private struct ReportChangesSection: View {
    let section: ReportContent.Changes

    private var descriptor: BreakdownDescriptor? {
        BreakdownCatalog.descriptor(id: section.reportID)
    }

    private func label(of mover: Mover) -> String {
        let base = mover.label.isEmpty ? String(localized: "(Unknown)") : mover.label
        guard descriptor?.labelStyle == .country, let code = mover.code, let flag = MetricFormatter.flagEmoji(countryCode: code)
        else {
            return base
        }
        return "\(flag) \(base)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: descriptor?.title ?? section.reportID)
                    .font(ReportStyle.font(10.5, .semibold))
                    .foregroundStyle(ReportStyle.ink)
                Spacer(minLength: 8)
                Text(verbatim: descriptor?.valueHeader ?? "")
                    .font(ReportStyle.font(8.5))
                    .foregroundStyle(ReportStyle.muted)
            }
            .lineLimit(1)
            .padding(.bottom, 3)

            ForEach(Array((section.risers + section.fallers).enumerated()), id: \.offset) { index, mover in
                if index > 0 {
                    ReportRule(color: SwissTheme.divider)
                }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: label(of: mover))
                        .foregroundStyle(ReportStyle.ink)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(verbatim: "\(MetricFormatter.integer(mover.previous)) → \(MetricFormatter.integer(mover.current))")
                        .foregroundStyle(ReportStyle.secondary)
                    Text(verbatim: MetricFormatter.signedInteger(mover.change))
                        .fontWeight(.semibold)
                        .foregroundStyle(SwissDeltaStyle(direction: mover.change > 0 ? .up : .down).foreground)
                        .frame(width: 56, alignment: .trailing)
                    Text(verbatim: MetricFormatter.moverChange(mover))
                        .foregroundStyle(ReportStyle.muted)
                        .frame(width: 44, alignment: .trailing)
                }
                .font(ReportStyle.font(10))
                .monospacedDigit()
                .lineLimit(1)
                // Three reports with six rows each must fit on Letter under the goals.
                .padding(.vertical, 3.5)
            }
        }
    }
}
