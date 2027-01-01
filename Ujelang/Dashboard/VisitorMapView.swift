import SwiftUI
import UjelangCore
import UjelangDesign

/// "Map": where the site's visits come from. The countries of the dashboard's range in five shades, or the visitors
/// of the last 30 minutes as dots, and under the map the same countries as a list, which is also what VoiceOver
/// reads. The map is drawn from outlines in the app; nothing is asked of a map service.
struct VisitorMapView: View {
    typealias Mode = VisitorMapViewModel.Mode

    /// A country with its figure, as the list shows it.
    struct Entry: Identifiable, Equatable {
        /// Lower-case, as Matomo sends it.
        let code: String
        let name: String
        let count: Int

        var id: String { code }
    }

    @Bindable var viewModel: VisitorMapViewModel
    @Environment(\.layoutGeneration) private var layoutGeneration
    @Environment(\.paneLinks) private var paneLinks
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The country that was tapped, on the map or in the list.
    @State private var tapped: String?

    /// Live visitors are asked for while the period is on screen and the app is active.
    private var isPolling: Bool {
        viewModel.shouldPollLive && scenePhase == .active
    }

    var body: some View {
        let mode = viewModel.shownMode
        let entries = Self.entries(counts: viewModel.counts(for: mode), label: viewModel.label(for:), locale: locale)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // The dashboard beside it may show another range by now.
                if paneLinks != nil, mode == .period {
                    SwissKicker(viewModel.range.kickerLabel(locale: locale))
                }
                if viewModel.status == .unavailable || (viewModel.rows.isEmpty && viewModel.status != .loaded) {
                    stateView
                        .padding(.top, 24)
                } else {
                    if viewModel.isNowAvailable {
                        modePicker
                    }
                    if case let .failed(message) = viewModel.status {
                        failure(message)
                    }
                    mapCard(entries, mode: mode)
                    if !entries.isEmpty {
                        listCard(entries, mode: mode)
                    }
                    footnote(mode)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .frame(maxWidth: horizontalSizeClass == .regular ? 860 : .infinity)
            .frame(maxWidth: .infinity)
        }
        .background(SwissTheme.canvas.ignoresSafeArea())
        .navigationTitle("Map")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(SwissTheme.canvas, for: .navigationBar)
        .overlay(alignment: .top) {
            if viewModel.status == .loading, !viewModel.rows.isEmpty {
                ProgressView()
                    .padding(8)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.top, 4)
            }
        }
        .task(id: viewModel.appState.foregroundRefreshNonce) {
            await viewModel.screenLoad.run(viewModel.appState.foregroundRefreshNonce, in: layoutGeneration) { await viewModel.load() }
        }
        .task(id: isPolling) {
            if isPolling {
                await viewModel.pollLive()
            }
        }
        .refreshable {
            await viewModel.screenLoad.refresh { await viewModel.load() }
        }
    }

    // MARK: - Texts

    /// The country's name in the app's language, the same in both modes: the system's for the locale, else the
    /// server's own from the period's report (which is in the language of the token's user), else the code.
    static func countryName(_ code: String, label: String?, locale: Locale) -> String {
        locale.localizedString(forRegionCode: code.uppercased()) ?? label ?? code.uppercased()
    }

    /// The countries with a figure, most first, then by name.
    static func entries(counts: [String: Int], label: (String) -> String?, locale: Locale) -> [Entry] {
        counts.filter { $0.value > 0 }
            .map { Entry(code: $0.key, name: countryName($0.key, label: label($0.key), locale: locale), count: $0.value) }
            .sorted { $0.count == $1.count ? $0.name.localizedStandardCompare($1.name) == .orderedAscending : $0.count > $1.count }
    }

    /// What VoiceOver reads for the map: "Visits from 14 countries, most from Switzerland".
    static func summary(_ entries: [Entry], mode: Mode) -> String {
        guard let first = entries.first else {
            return mode == .period
                ? String(localized: "No visits were recorded for this period.")
                : String(localized: "No visitors in the last 30 minutes")
        }
        switch (mode, entries.count) {
        case (.period, 1):
            return String(localized: "Visits from one country: \(first.name)", comment: "Summary of the visitor map when all visits are from one country")
        case (.period, let count):
            return String(
                localized: "Visits from \(count) countries, most from \(first.name)",
                comment: "Summary of the visitor map: number of countries, at least 2, and the country with the most visits"
            )
        case (.now, 1):
            return String(
                localized: "Visitors from one country in the last 30 minutes: \(first.name)",
                comment: "Summary of the live visitor map when all visitors are from one country"
            )
        case (.now, let count):
            return String(
                localized: "Visitors from \(count) countries in the last 30 minutes, most from \(first.name)",
                comment: "Summary of the live visitor map: number of countries, at least 2, and the country with the most visitors"
            )
        }
    }

    /// "Switzerland, 120 visits", as VoiceOver reads a line of the list.
    static func sentence(_ entry: Entry, mode: Mode) -> String {
        let figure = MetricFormatter.integer(entry.count)
        switch (mode, entry.count) {
        case (.period, ...0):
            return String(localized: "\(entry.name), no visits", comment: "A country on the visitor map without visits")
        case (.period, 1):
            return String(localized: "\(entry.name), 1 visit", comment: "A country on the visitor map with exactly one visit")
        case (.period, _):
            return String(localized: "\(entry.name), \(figure) visits", comment: "A country on the visitor map and its visits, e.g. Switzerland, 120 visits")
        case (.now, ...0):
            return String(localized: "\(entry.name), no visitors", comment: "A country on the live visitor map without visitors")
        case (.now, 1):
            return String(localized: "\(entry.name), 1 visitor", comment: "A country on the live visitor map with exactly one visitor")
        case (.now, _):
            return String(localized: "\(entry.name), \(figure) visitors", comment: "A country on the live visitor map and its visitors")
        }
    }

    /// The country the line under the map names: the one that was tapped, and the one with the most visits until then.
    static func namedCountry(tapped: String?, entries: [Entry]) -> String? {
        tapped ?? entries.first?.code
    }

    /// The country the map outlines: only one that was tapped. The country with the most visits has the darkest
    /// shade already, and an outline by default would hide it where the country is small.
    static func outlinedCountry(tapped: String?) -> String? {
        tapped
    }

    // MARK: - Mode

    private var modePicker: some View {
        Picker("Period", selection: $viewModel.mode) {
            Text("Period").tag(Mode.period)
            Text("Now").tag(Mode.now)
        }
        .pickerStyle(.segmented)
    }

    // MARK: - Map

    private func mapCard(_ entries: [Entry], mode: Mode) -> some View {
        let counts = viewModel.counts(for: mode)
        let maximum = entries.first?.count ?? 0
        let named: Entry? = Self.namedCountry(tapped: tapped, entries: entries).map { code in
            Entry(code: code, name: Self.countryName(code, label: viewModel.label(for: code), locale: locale), count: counts[code] ?? 0)
        }
        return VStack(alignment: .leading, spacing: 12) {
            SwissKicker(mode == .period ? String(localized: "Visits by Country") : String(localized: "Visitors in the Last 30 Minutes"))
            WorldMapCanvas(
                shades: mode == .period ? counts.mapValues { CountryCounts.shade(value: $0, maximum: maximum, steps: WorldMapCanvas.shadeCount) } : [:],
                dots: mode == .now ? counts : [:],
                selected: Self.outlinedCountry(tapped: tapped),
                onSelect: { tapped = $0 }
            )
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isImage)
            .accessibilityLabel(Text(verbatim: Self.summary(entries, mode: mode)))

            if mode == .period {
                HStack(spacing: 4) {
                    Text("Fewer")
                    ForEach(0...WorldMapCanvas.shadeCount, id: \.self) { shade in
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(WorldMapCanvas.color(shade: shade))
                            .frame(width: 12, height: 12)
                    }
                    Text("More")
                }
                .font(.caption2)
                .foregroundStyle(SwissTheme.inkSecondary)
                // Part of the drawing: it stays as small as the map.
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .accessibilityHidden(true)
            }

            Rectangle().fill(SwissTheme.divider).frame(height: 1)
            if let named {
                entryRow(named, mode: mode)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: Self.sentence(named, mode: mode)))
                    // The countries are in the list; this line follows the finger.
                    .accessibilityHidden(tapped == nil)
            } else {
                Text(verbatim: Self.summary(entries, mode: mode))
                    .font(.subheadline)
                    .foregroundStyle(SwissTheme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if mode == .now, viewModel.isLiveOutdated {
                Label("Couldn't update. Showing the last answer.", systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(SwissTheme.inkSecondary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .swissCard(cornerRadius: 16)
    }

    // MARK: - List

    private func listCard(_ entries: [Entry], mode: Mode) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SwissKicker(String(localized: "Country"))
                Spacer()
                SwissKicker(mode == .period ? String(localized: "Visits") : String(localized: "Visitors"))
            }
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    if index > 0 {
                        Rectangle().fill(SwissTheme.divider).frame(height: 1)
                    }
                    // A button: VoiceOver says that the line can be chosen, and the keyboard and the pointer reach it.
                    Button {
                        tapped = entry.code
                    } label: {
                        entryRow(entry, mode: mode)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: Self.sentence(entry, mode: mode)))
                    .accessibilityHint(Text("Shows the country on the map."))
                    .accessibilityAddTraits(tapped == entry.code ? .isSelected : [])
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .swissCard(cornerRadius: 16)
    }

    /// Flag and country, and the figure on the right; at the accessibility text sizes the figure goes under the
    /// name, so that the name has the row's width and breaks between words. The caller gives the row its VoiceOver
    /// text ("Switzerland, 120 visits").
    @ViewBuilder
    private func entryRow(_ entry: Entry, mode: Mode) -> some View {
        let name = HStack(alignment: .firstTextBaseline, spacing: 8) {
            if let flag = MetricFormatter.flagEmoji(countryCode: entry.code) {
                Text(verbatim: flag)
            }
            Text(verbatim: entry.name)
                .foregroundStyle(SwissTheme.inkPrimary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        let figure = Text(verbatim: MetricFormatter.integer(entry.count))
            .fontWeight(.semibold)
            .monospacedDigit()
            .foregroundStyle(SwissTheme.inkPrimary)
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 2) {
                    name
                    figure
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    name
                    Spacer(minLength: 8)
                    figure
                }
            }
        }
        .font(.subheadline)
    }

    // MARK: - Footnote and states

    private func footnote(_ mode: Mode) -> some View {
        Group {
            switch mode {
            case .period:
                Text("Tap a country to see its visits. Countries too small for this map are in the list.")
            case .now:
                Text("Visits whose last action was in the last 30 minutes, updated every 30 seconds. Nothing of this is saved.")
            }
        }
        .font(.footnote)
        .foregroundStyle(SwissTheme.inkSecondary)
        .padding(.horizontal, 4)
    }

    private var retryButton: some View {
        Button("Retry") {
            Task { await viewModel.screenLoad.refresh { await viewModel.load() } }
        }
        .disabled(viewModel.status == .loading)
    }

    /// Above a map that was loaded earlier.
    private func failure(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundStyle(SwissTheme.inkSecondary)
            if viewModel.isShowingCachedRows, let cachedAt = viewModel.fetchedAt {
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
