import SwiftUI
import UjelangCore
import UjelangDesign

/// "Best Times": when the site is busiest. The busiest hour as a sentence, a grid of the week's hours in five shades,
/// and the five busiest hours as a list, which is also what VoiceOver reads.
struct BestTimesView: View {
    let viewModel: BestTimesViewModel
    @Environment(\.layoutGeneration) private var layoutGeneration
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.locale) private var locale
    /// The hour that was tapped; the busiest one until then.
    @State private var tapped: HourlyHeatmap.Slot?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let heatmap = viewModel.heatmap {
                    if case let .failed(message) = viewModel.status {
                        failure(message, cachedAt: viewModel.isShowingCachedCopy ? heatmap.fetchedAt : nil)
                    }
                    if let peak = heatmap.peak {
                        peakCard(peak)
                        gridCard(heatmap, peak: peak)
                        busiestCard(heatmap.busiest)
                    } else {
                        ContentUnavailableView("No visits in the last 28 days", systemImage: "clock")
                            .padding(.top, 24)
                    }
                    footnote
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
        .navigationTitle("Best Times")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(SwissTheme.canvas, for: .navigationBar)
        .overlay(alignment: .top) {
            if viewModel.status == .loading, viewModel.heatmap != nil {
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
            await viewModel.screenLoad.refresh { await viewModel.load(forceRefresh: true) }
        }
    }

    // MARK: - Texts

    /// The rows of the grid, as indexes of `HourlyHeatmap.cells` (0 = Monday), starting with the locale's first day
    /// of the week.
    static func weekdayOrder(for locale: Locale) -> [Int] {
        let days: [Locale.Weekday] = [.monday, .tuesday, .wednesday, .thursday, .friday, .saturday, .sunday]
        let first = days.firstIndex(of: locale.firstDayOfWeek) ?? 0
        return days.indices.map { (first + $0) % days.count }
    }

    /// The name of a weekday of `HourlyHeatmap.cells` (0 = Monday) in the locale's language.
    static func weekdayName(_ weekday: Int, short: Bool = false, locale: Locale) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        // The calendar's names start with Sunday.
        let names = short ? calendar.shortStandaloneWeekdaySymbols : calendar.standaloneWeekdaySymbols
        return names[(weekday + 1) % names.count]
    }

    /// An hour as the span it covers, on the 24-hour clock of Matomo's own report: "10 to 11".
    static func hourSpan(_ hour: Int) -> String {
        String(localized: "\(hour) to \(hour + 1)", comment: "An hour of the day as a span on the 24-hour clock, e.g. 10 to 11")
    }

    /// An average as a number: whole from 10 on, with one decimal below.
    static func figure(_ value: Double) -> String {
        if value >= 9.95 {
            return MetricFormatter.integer(Int(value.rounded()))
        }
        if value > 0, value < 0.05 {
            return "<" + 0.1.formatted(.number.precision(.fractionLength(1)))
        }
        return value.formatted(.number.precision(.fractionLength(0...1)))
    }

    /// "about 42 visits".
    static func visitsText(_ value: Double) -> String {
        let figure = figure(value)
        return figure == "1"
            ? String(localized: "about \(figure) visit", comment: "An average of exactly one visit in an hour")
            : String(localized: "about \(figure) visits", comment: "Average visits in an hour, e.g. about 42 visits")
    }

    /// "Busiest: Tuesday, 10 to 11, about 42 visits".
    static func peakSentence(_ peak: HourlyHeatmap.Slot, locale: Locale) -> String {
        String(
            localized: "Busiest: \(weekdayName(peak.weekday, locale: locale)), \(hourSpan(peak.hour)), \(visitsText(peak.value))",
            comment: "The busiest hour of the week: weekday, hour span, average visits"
        )
    }

    /// "Tuesday, 10 to 11".
    static func slotTitle(_ slot: HourlyHeatmap.Slot, locale: Locale) -> String {
        String(
            localized: "\(weekdayName(slot.weekday, locale: locale)), \(hourSpan(slot.hour))",
            comment: "An hour of the week: weekday, hour span, e.g. Tuesday, 10 to 11"
        )
    }

    /// "Tuesday, 10 to 11, about 42 visits", as VoiceOver reads a line of the list.
    static func slotSentence(_ slot: HourlyHeatmap.Slot, locale: Locale) -> String {
        String(
            localized: "\(weekdayName(slot.weekday, locale: locale)), \(hourSpan(slot.hour)), \(visitsText(slot.value))",
            comment: "An hour of the week with its figure: weekday, hour span, average visits"
        )
    }

    // MARK: - Peak

    private func peakCard(_ peak: HourlyHeatmap.Slot) -> some View {
        HStack(alignment: .top, spacing: 12) {
            SwissIconBadge(systemImage: "clock.fill", tint: SwissTheme.cobalt, background: SwissTheme.cobaltTint, size: 30, iconScale: 0.48)
                .accessibilityHidden(true)
            Text(verbatim: Self.peakSentence(peak, locale: locale))
                .font(.headline)
                .foregroundStyle(SwissTheme.inkPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .swissCard(cornerRadius: 16)
    }

    // MARK: - Grid

    /// Shades of the accent colour, lightest first; an hour without visits has none.
    static let shadeCount = 5
    private static let hourMarks = [0, 6, 12, 18]

    /// 0 for an hour without visits, else 1…5 by its share of the peak.
    static func shade(of value: Double, peak: Double) -> Int {
        guard value > 0, peak > 0 else {
            return 0
        }
        let intensity = value / peak
        return min(shadeCount, max(1, Int((intensity * Double(shadeCount)).rounded(.up))))
    }

    private static func color(shade: Int) -> Color {
        shade == 0 ? SwissTheme.surfaceSubtle : SwissTheme.cobalt.opacity(0.1 + 0.9 * Double(shade) / Double(shadeCount))
    }

    private func gridCard(_ heatmap: HourlyHeatmap, peak: HourlyHeatmap.Slot) -> some View {
        // With the figure of the grid on screen, which may be newer than the tap.
        let selected = tapped.map { HourlyHeatmap.Slot(weekday: $0.weekday, hour: $0.hour, value: heatmap.value(weekday: $0.weekday, hour: $0.hour)) } ?? peak
        return VStack(alignment: .leading, spacing: 12) {
            SwissKicker(String(localized: "Visits by Weekday and Hour"))
            VStack(spacing: 2) {
                gridRow(label: "") { hour in
                    // Only to give the row its height; the marks hang over the hours after them.
                    Text(verbatim: "0")
                        .hidden()
                        .frame(maxWidth: .infinity)
                        .overlay(alignment: .leading) {
                            if Self.hourMarks.contains(hour) {
                                Text(verbatim: "\(hour)").fixedSize()
                            }
                        }
                }
                ForEach(Self.weekdayOrder(for: locale), id: \.self) { weekday in
                    gridRow(label: Self.weekdayName(weekday, short: true, locale: locale)) { hour in
                        let isSelected = selected.weekday == weekday && selected.hour == hour
                        // At least a square, and as high as the weekday's name.
                        Color.clear
                            .aspectRatio(1, contentMode: .fit)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(
                                Self.color(shade: Self.shade(of: heatmap.value(weekday: weekday, hour: hour), peak: peak.value)),
                                in: RoundedRectangle(cornerRadius: 2, style: .continuous)
                            )
                            .overlay {
                                if isSelected {
                                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                                        .strokeBorder(SwissTheme.inkPrimary, lineWidth: 1.5)
                                }
                            }
                            .contentShape(Rectangle())
                            .onTapGesture {
                                tapped = HourlyHeatmap.Slot(weekday: weekday, hour: hour, value: heatmap.value(weekday: weekday, hour: hour))
                            }
                    }
                }
            }
            .gridMarks()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: Self.peakSentence(peak, locale: locale)))

            HStack(spacing: 4) {
                Text("Fewer")
                ForEach(0...Self.shadeCount, id: \.self) { shade in
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(Self.color(shade: shade))
                        .frame(width: 12, height: 12)
                }
                Text("More")
            }
            .gridMarks()
            .accessibilityHidden(true)

            Rectangle().fill(SwissTheme.divider).frame(height: 1)
            slotRow(selected)
                // The busiest hours are in the list; this line follows the finger.
                .accessibilityHidden(tapped == nil)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .swissCard(cornerRadius: 16)
    }

    /// One line of the grid: the weekday, then a column for each hour.
    private func gridRow(label: String, @ViewBuilder cell: @escaping (Int) -> some View) -> some View {
        HStack(spacing: 6) {
            // The widest name gives every row the same first column.
            ZStack(alignment: .leading) {
                ForEach(0..<HourlyHeatmap.weekdayCount, id: \.self) { weekday in
                    Text(verbatim: Self.weekdayName(weekday, short: true, locale: locale)).hidden()
                }
                Text(verbatim: label)
            }
            .lineLimit(1)
            .fixedSize()
            HStack(spacing: 2) {
                ForEach(0..<HourlyHeatmap.hourCount, id: \.self) { hour in
                    cell(hour)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Busiest hours

    private func busiestCard(_ slots: [HourlyHeatmap.Slot]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SwissKicker(String(localized: "Busiest Hours"))
                Spacer()
                SwissKicker(String(localized: "Average Visits"))
            }
            ForEach(Array(slots.enumerated()), id: \.offset) { index, slot in
                if index > 0 {
                    Rectangle().fill(SwissTheme.divider).frame(height: 1)
                }
                slotRow(slot)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .swissCard(cornerRadius: 16)
    }

    /// Weekday and hour, and the average on the right. VoiceOver reads "Tuesday, 10 to 11, about 42 visits".
    private func slotRow(_ slot: HourlyHeatmap.Slot) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(verbatim: Self.slotTitle(slot, locale: locale))
                .foregroundStyle(SwissTheme.inkPrimary)
            Spacer(minLength: 8)
            Text(verbatim: Self.figure(slot.value))
                .fontWeight(.semibold)
                .monospacedDigit()
                .foregroundStyle(SwissTheme.inkPrimary)
        }
        .font(.subheadline)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: Self.slotSentence(slot, locale: locale)))
    }

    // MARK: - Footnote and states

    /// The zone as the server names it ("Europe/Zurich", "UTC+2"); without it when the site list doesn't say.
    private var footnote: some View {
        Group {
            if let zone = viewModel.site.timezone, !zone.isEmpty {
                Text("Last 28 days, in the website's time zone (\(zone)).")
            } else {
                Text("Last 28 days, in the website's time zone.")
            }
        }
        .font(.footnote)
        .foregroundStyle(SwissTheme.inkSecondary)
        .padding(.horizontal, 4)
    }

    private var retryButton: some View {
        Button("Retry") {
            Task { await viewModel.screenLoad.refresh { await viewModel.load(forceRefresh: true) } }
        }
        .disabled(viewModel.status == .loading)
    }

    /// Above a grid that was loaded earlier, with the age of that copy.
    private func failure(_ message: String, cachedAt: Date?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundStyle(SwissTheme.inkSecondary)
            if let cachedAt {
                Text("Showing figures cached \(Text(cachedAt, style: .relative)) ago")
                    .font(.footnote)
                    .foregroundStyle(SwissTheme.inkSecondary)
            }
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

private extension View {
    /// The small print of the grid. A drawing: its marks stay small enough for 24 columns at every text size; the
    /// list below it is for reading.
    func gridMarks() -> some View {
        font(.caption2)
            .foregroundStyle(SwissTheme.inkSecondary)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}
