import SwiftUI
import UjelangCore
import UjelangDesign

/// The three lists that come with the dashboard: a card with the first rows, and a screen with all of them.
enum TopList: Hashable, Sendable {
    case pages, referrers, countries

    var title: String {
        switch self {
        case .pages: String(localized: "Top Pages")
        case .referrers: String(localized: "Top Referrers")
        case .countries: String(localized: "Top Countries")
        }
    }

    var systemImage: String {
        switch self {
        case .pages: "doc.text.fill"
        case .referrers: "link"
        case .countries: "globe"
        }
    }

    var valueHeader: String {
        self == .pages ? String(localized: "Hits") : String(localized: "Visits")
    }

    /// Column header for the item labels in the CSV.
    var itemHeader: String {
        switch self {
        case .pages: String(localized: "Page")
        case .referrers: String(localized: "Referrer")
        case .countries: String(localized: "Country")
        }
    }

    var accentColor: Color {
        switch self {
        case .pages: SwissTheme.cobalt
        case .referrers: SwissTheme.indigo
        case .countries: SwissTheme.positive
        }
    }

    var accentTint: Color {
        switch self {
        case .pages: SwissTheme.cobaltTint
        case .referrers: SwissTheme.indigoTint
        case .countries: SwissTheme.positiveTint
        }
    }

    var section: DashboardSection {
        switch self {
        case .pages: .pages
        case .referrers: .referrers
        case .countries: .countries
        }
    }

    /// The catalog report with the same rows, for the trend of one of them.
    var descriptorID: String {
        switch self {
        case .pages: "pages.urls"
        case .referrers: "referrers.websites"
        case .countries: "audience.country"
        }
    }

    func rows(of snapshot: SiteDashboardSnapshot) -> [RankedRow] {
        switch self {
        case .pages: snapshot.topPages
        case .referrers: snapshot.topReferrers
        case .countries: snapshot.topCountries
        }
    }

    /// What the shares refer to.
    func total(of snapshot: SiteDashboardSnapshot) -> Int {
        self == .pages ? snapshot.effectivePageviews.value : snapshot.summary.visits
    }
}

extension SiteDashboardViewModel {
    /// Makes the trend sheet for a row; `nil` when the list's report has no trends.
    func rowEvolutionMaker(for list: TopList) -> ((RankedRow) -> RowEvolutionViewModel)? {
        guard let descriptor = BreakdownCatalog.descriptor(id: list.descriptorID), descriptor.supportsRowEvolution else {
            return nil
        }
        return { self.makeBreakdownViewModel(for: descriptor).makeRowEvolution(for: $0) }
    }
}

/// "See All" of a top list: the rows the dashboard has already loaded.
struct TopListView: View {
    let dashboard: SiteDashboardViewModel
    let list: TopList
    @Environment(\.paneLinks) private var paneLinks

    var body: some View {
        BreakdownListView(
            title: list.title,
            valueHeader: list.valueHeader,
            rows: dashboard.snapshot.map { Array(list.rows(of: $0).prefix(50)) } ?? [],
            showsCountryFlags: list == .countries,
            accentColor: list.accentColor,
            accentTint: list.accentTint,
            total: dashboard.snapshot.map(list.total(of:)),
            export: BreakdownExport(
                siteName: dashboard.site.name, siteID: dashboard.site.id, host: dashboard.site.displayHost,
                range: dashboard.range, reportName: list.title, itemHeader: list.itemHeader,
                segmentName: dashboard.snapshot?.segment == nil ? nil : dashboard.selectedSegment?.name
            ),
            state: dashboard.snapshot == nil && dashboard.isLoading ? .loading : .ready,
            makeRowEvolution: dashboard.rowEvolutionMaker(for: list),
            makePageDetail: list == .pages ? { dashboard.makePageDetail(for: $0) } : nil
        )
        .onChange(of: dashboard.appState.foregroundRefreshNonce) {
            // The dashboard below loads by itself only when it is on screen, as in the other half.
            guard paneLinks == nil else { return }
            Task {
                if !dashboard.isLoading { await dashboard.refresh() }
            }
        }
    }
}
