import CoreTransferable
import SwiftUI
import UjelangCore
import UjelangDesign
import UniformTypeIdentifiers

/// What the picture of a year shows; plain values, so it can travel into the transfer representation.
struct YearInReviewContent: Sendable {
    enum Format: String, CaseIterable, Identifiable, Sendable {
        /// 1080 × 1920 pixels, for stories.
        case story
        /// 1080 × 1080 pixels, for posts.
        case square

        var id: Self { self }

        /// In points; the picture has three pixels per point.
        var size: CGSize {
            switch self {
            case .story: CGSize(width: 360, height: 640)
            case .square: CGSize(width: 360, height: 360)
            }
        }
    }

    static let scale: CGFloat = 3

    let review: YearInReview
    /// `nil` leaves the site out of the picture and of its file name.
    let siteName: String?
    let currencyCode: String?
    var format: Format = .story
    /// The picture has the look of the app at the moment it is shared.
    var isDark = false

    /// "Your 2026 in numbers", without the site's name.
    var title: String {
        Self.title(year: review.year)
    }

    static func title(year: Int) -> String {
        String(localized: "Your \(String(year)) in numbers")
    }

    /// `Qumara-<site>-<year>.png`; the site is left out with its name.
    var fileName: String {
        guard let siteName else {
            return "Qumara-\(review.year).png"
        }
        return CSVExporter.pictureName(site: siteName, year: review.year)
    }

    @MainActor
    func renderPNG() -> Data? {
        let renderer = ImageRenderer(
            content: YearInReviewCard(content: self)
                .environment(\.colorScheme, isDark ? .dark : .light)
        )
        renderer.proposedSize = ProposedViewSize(format.size)
        renderer.scale = Self.scale
        renderer.isOpaque = true
        return renderer.uiImage?.pngData()
    }
}

/// The picture itself, always `format.size` large and with text of a fixed size: it looks the same from every device.
/// The square has the same parts with fewer rows. A part without figures is left out.
struct YearInReviewCard: View {
    let content: YearInReviewContent
    @Environment(\.locale) private var locale

    private var review: YearInReview { content.review }
    private var isStory: Bool { content.format == .story }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Spacer(minLength: 4)
            hero
            if !review.months.isEmpty {
                Spacer(minLength: 6)
                chart
            }
            Spacer(minLength: 4)
            // At their full height: a text may shrink for its width, but not because the card is full.
            highlights.fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            lists.fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            facts.fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            footer
        }
        .padding(.horizontal, isStory ? 26 : 20)
        .padding(.top, isStory ? 24 : 14)
        .padding(.bottom, isStory ? 18 : 11)
        .frame(width: content.format.size.width, height: content.format.size.height)
        .background(SwissTheme.surface)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(SwissTheme.brandAccentGradient)
                .frame(height: 5)
        }
        .clipped()
        .dynamicTypeSize(.large)
    }

    // MARK: - Year and visits

    private var header: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isStory, let siteName = content.siteName {
                site(siteName)
            }
            HStack(alignment: .lastTextBaseline, spacing: 8) {
                Text(verbatim: String(review.year))
                    .font(.system(size: isStory ? 66 : 42, weight: .heavy))
                    .tracking(isStory ? -2.5 : -1.5)
                    .foregroundStyle(SwissTheme.brandAccentGradient)
                    .fixedSize()
                Text(review.isSoFar ? "in numbers so far" : "in numbers")
                    .font(.system(size: isStory ? 17 : 13, weight: .semibold))
                    .foregroundStyle(SwissTheme.inkSecondary)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                if !isStory, let siteName = content.siteName {
                    Spacer(minLength: 4)
                    site(siteName)
                }
            }
        }
    }

    private func site(_ name: String) -> some View {
        HStack(spacing: 7) {
            SwissSiteBadge(name: name, siteID: review.siteID, size: isStory ? 24 : 18)
            Text(verbatim: name)
                .font(.system(size: isStory ? 15 : 12, weight: .semibold))
                .foregroundStyle(SwissTheme.inkPrimary)
                .lineLimit(isStory ? 1 : 2)
                .minimumScaleFactor(0.6)
        }
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: isStory ? 3 : 1) {
            SwissKicker(String(localized: "Visits"), size: isStory ? 11 : 9.5)
            HStack(alignment: .center, spacing: 10) {
                Text(verbatim: MetricFormatter.integer(review.visits, locale: locale))
                    .font(.system(size: isStory ? 44 : 34, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(SwissTheme.inkPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.4)
                if let change = review.change(locale: locale) {
                    VStack(alignment: .leading, spacing: 2) {
                        DeltaBadge(delta: change)
                        Text(verbatim: comparison)
                            .font(.system(size: isStory ? 10 : 8.5))
                            .foregroundStyle(SwissTheme.inkMuted)
                            .lineLimit(2)
                            .minimumScaleFactor(0.8)
                    }
                    .layoutPriority(1)
                }
            }
            if let pageviews = review.pageviews {
                Text("\(MetricFormatter.integer(pageviews, locale: locale)) pageviews")
                    .font(.system(size: isStory ? 14 : 11, weight: .medium))
                    .foregroundStyle(SwissTheme.inkSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
        }
    }

    private var comparison: String {
        let year = String(review.year - 1)
        return review.isSoFar
            ? String(
                localized: "vs. the same days of \(year)",
                comment: "Under the change of a running year's visits, e.g. vs. the same days of 2025"
            )
            : String(localized: "vs. \(year)", comment: "Under the change of a year's visits, e.g. vs. 2025")
    }

    // MARK: - Months

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        calendar.timeZone = .gmt
        return calendar
    }

    /// Twelve bars, the best month in cobalt; a month that hasn't begun is only its letter.
    private var chart: some View {
        let height: CGFloat = isStory ? 54 : 38
        let best = review.bestMonth
        let letters = calendar.veryShortStandaloneMonthSymbols
        return HStack(alignment: .bottom, spacing: 5) {
            ForEach(Array(review.months.enumerated()), id: \.offset) { index, visits in
                let isBest = best?.month == index + 1
                VStack(spacing: 3) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(isBest ? SwissTheme.cobalt : SwissTheme.cobalt.opacity(0.22))
                        .frame(height: barHeight(visits, best: best?.visits ?? 0, of: height))
                    Text(verbatim: index < letters.count ? letters[index] : "")
                        .font(.system(size: isStory ? 9.5 : 8, weight: isBest ? .bold : .medium))
                        .foregroundStyle(isBest ? SwissTheme.cobalt : SwissTheme.inkMuted)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .frame(height: height + (isStory ? 16 : 14), alignment: .bottom)
        .accessibilityHidden(true)
    }

    private func barHeight(_ visits: Int?, best: Int, of height: CGFloat) -> CGFloat {
        guard let visits, visits > 0, best > 0 else {
            return 0
        }
        return max(2, height * CGFloat(visits) / CGFloat(best))
    }

    private func dayText(_ day: DayStamp) -> String {
        var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: .gmt)
        style = isStory ? style.day().month(.wide) : style.day().month(.abbreviated)
        return day.date(in: calendar).formatted(style)
    }

    /// The best month, which the square only marks in the chart, and the busiest day.
    @ViewBuilder
    private var highlights: some View {
        VStack(alignment: .leading, spacing: 3) {
            if isStory, let best = review.bestMonth {
                let name = calendar.standaloneMonthSymbols[best.month - 1]
                highlight("Best month: \(name) with \(MetricFormatter.integer(best.visits, locale: locale)) visits", icon: "calendar")
            }
            if let busiest = review.busiestDay {
                highlight(
                    "Busiest day: \(dayText(busiest.day)) with \(MetricFormatter.integer(busiest.visits, locale: locale)) visits",
                    icon: "bolt.fill"
                )
            }
        }
    }

    private func highlight(_ text: LocalizedStringKey, icon: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: isStory ? 10 : 9, weight: .semibold))
                .foregroundStyle(SwissTheme.cobalt)
                .frame(width: 13)
                .accessibilityHidden(true)
            Text(text)
                .font(.system(size: isStory ? 12.5 : 11, weight: .medium))
                .foregroundStyle(SwissTheme.inkPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
    }

    // MARK: - Pages, referrers and facts

    @ViewBuilder
    private var lists: some View {
        if isStory {
            VStack(alignment: .leading, spacing: 8) {
                list(String(localized: "Top Pages"), rows: review.topPages)
                list(String(localized: "Top Referrers"), rows: review.topSources)
            }
        } else {
            HStack(alignment: .top, spacing: 14) {
                list(String(localized: "Top Pages"), rows: Array(review.topPages.prefix(2)))
                list(String(localized: "Top Referrers"), rows: Array(review.topSources.prefix(2)))
            }
        }
    }

    @ViewBuilder
    private func list(_ title: String, rows: [RankedRow]) -> some View {
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: isStory ? 3 : 2) {
                SwissKicker(title, size: isStory ? 10 : 8.5)
                    .minimumScaleFactor(0.7)
                ForEach(rows) { row in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        // A path gets smaller before it loses its middle: its end tells pages apart.
                        Text(verbatim: row.label)
                            .font(.system(size: isStory ? 13 : 10.5, weight: .medium))
                            .foregroundStyle(SwissTheme.inkPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .minimumScaleFactor(0.6)
                        Spacer(minLength: 0)
                        Text(verbatim: MetricFormatter.compactInteger(row.value, locale: locale))
                            .font(.system(size: isStory ? 13 : 10.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(SwissTheme.inkSecondary)
                            .fixedSize()
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    private struct Fact: Identifiable {
        let title: String
        let value: String
        var id: String { title }
    }

    private var countryText: String? {
        review.topCountry.map { country in
            guard let code = country.code, !code.isEmpty else {
                return country.label
            }
            let name = VisitorMapView.countryName(code, label: country.label, locale: locale)
            return [MetricFormatter.flagEmoji(countryCode: code), name].compactMap { $0 }.joined(separator: " ")
        }
    }

    private var factRows: [Fact] {
        [
            countryText.map { Fact(title: String(localized: "Top country"), value: $0) },
            review.phoneShare.map {
                Fact(title: String(localized: "On a phone"), value: $0.formatted(.percent.precision(.fractionLength(0)).locale(locale)))
            },
            review.orders.map { Fact(title: String(localized: "Orders"), value: MetricFormatter.integer($0, locale: locale)) },
            review.revenue.map {
                Fact(
                    title: String(localized: "Revenue"),
                    value: GoalSummary.formatRevenue($0, currencyCode: content.currencyCode, wholeUnits: true, locale: locale)
                )
            },
        ].compactMap { $0 }
    }

    /// Two in a row on the story, all in one row on the square.
    @ViewBuilder
    private var facts: some View {
        let facts = factRows
        if !facts.isEmpty {
            VStack(alignment: .leading, spacing: 7) {
                Rectangle()
                    .fill(SwissTheme.divider)
                    .frame(height: 1)
                let columns = isStory ? 2 : facts.count
                ForEach(Array(stride(from: 0, to: facts.count, by: columns)), id: \.self) { start in
                    HStack(alignment: .top, spacing: isStory ? 10 : 8) {
                        ForEach(facts[start..<min(start + columns, facts.count)]) { fact in
                            let isCountry = fact.id == facts.first?.id && review.topCountry != nil
                            // Four in a row: each takes the width it needs, but a long country's name comes first.
                            factView(fact)
                                .frame(maxWidth: isStory ? nil : (isCountry ? 92 : nil), alignment: .leading)
                                .layoutPriority(!isStory && isCountry ? 1 : 0)
                            if !isStory, fact.id != facts.last?.id || facts.count == 1 {
                                Spacer(minLength: 0)
                            }
                        }
                    }
                }
            }
        }
    }

    private func factView(_ fact: Fact) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            SwissKicker(fact.title, size: isStory ? 9.5 : 8, tracking: isStory ? 0.8 : 0.3)
                .minimumScaleFactor(0.6)
                .frame(height: isStory ? 11.5 : 10)
            Text(verbatim: fact.value)
                .font(.system(size: isStory ? 15 : 11.5, weight: .semibold))
                .foregroundStyle(SwissTheme.inkPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                // Both have the same height when they had to shrink, so a row of facts stays in line.
                .frame(height: isStory ? 19 : 15)
        }
        .frame(maxWidth: isStory ? .infinity : nil, alignment: .leading)
    }

    private var footer: some View {
        Text("Made with Qumara · qumara.com")
            .font(.system(size: isStory ? 10.5 : 9, weight: .semibold))
            .foregroundStyle(SwissTheme.cobalt)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .center)
    }
}

/// The picture as a PNG, rendered only when the share sheet asks for it.
struct YearInReviewImage: Transferable {
    let content: YearInReviewContent

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { item in
            guard let data = await item.content.renderPNG() else {
                throw CocoaError(.fileWriteUnknown)
            }
            return data
        }
        .suggestedFileName { $0.content.fileName }
    }
}
