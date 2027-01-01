import Foundation
import Observation
import UjelangCore

/// Loads one catalog report when its screen opens: the cached rows first, then the network.
/// Nothing is fetched with the dashboard itself, so these reports never slow it down.
@MainActor
@Observable
final class BreakdownViewModel {
    enum Status: Equatable {
        case idle
        case loading
        case loaded
        /// The server answered but cannot serve this report (plugin off, unknown method, no permission).
        case unavailable
        case failed(String)
    }

    let appState: AppState
    let screenLoad = ScreenLoad()
    let profileID: UUID
    let site: MatomoSite
    let range: DashboardRange
    let descriptor: BreakdownDescriptor
    /// Segment definition the report is filtered by; `nil` for all visits.
    let segment: String?
    /// The segment's name for the shared image; `nil` for all visits.
    let segmentName: String?

    private(set) var rows: [RankedRow] = []
    private(set) var status: Status = .idle
    /// `true` while cached rows are shown because the refresh failed.
    private(set) var isShowingCachedRows = false

    /// The site's visits in this range and segment, once the dashboard had them, see `ScreenModels.visitsTotal(for:)`.
    @ObservationIgnored
    var visitsTotal: Int?

    @ObservationIgnored
    private let nowProvider: @Sendable () -> Date

    init(
        appState: AppState,
        profileID: UUID,
        site: MatomoSite,
        range: DashboardRange,
        descriptor: BreakdownDescriptor,
        segment: String? = nil,
        segmentName: String? = nil,
        nowProvider: @escaping @Sendable () -> Date = Date.init
    ) {
        self.segment = (segment?.isEmpty ?? true) ? nil : segment
        self.segmentName = self.segment == nil ? nil : segmentName
        self.appState = appState
        self.profileID = profileID
        self.site = site
        self.range = range
        self.descriptor = descriptor
        self.nowProvider = nowProvider
    }

    private var isDemoProfile: Bool {
        profileID == DemoDataProvider.demoProfileID || appState.isDemoMode
    }

    func makeRowEvolution(for row: RankedRow) -> RowEvolutionViewModel {
        RowEvolutionViewModel(
            appState: appState, profileID: profileID, site: site, descriptor: descriptor, row: row,
            segment: segment, nowProvider: nowProvider
        )
    }

    /// The detail of a page row, for the site, range and segment of this report; `nil` when the report doesn't list
    /// pages or the row has no address (a summary row, or a server that sends none).
    func makePageDetail(for row: RankedRow) -> PageDetailViewModel? {
        guard BreakdownCatalog.pageListIDs.contains(descriptor.id), row.pageURL != nil else {
            return nil
        }
        return PageDetailViewModel(
            appState: appState, profileID: profileID, site: site, range: range, segment: segment, row: row,
            nowProvider: nowProvider
        )
    }

    /// The tracking-link builder for this site; `nil` unless the report lists campaigns. It asks the server for
    /// nothing.
    func makeCampaignLinkBuilder() -> CampaignLinkBuilderModel? {
        guard descriptor.listsCampaigns else {
            return nil
        }
        if isDemoProfile {
            // The demo's own list, in memory: the user's links are neither shown nor changed.
            return CampaignLinkBuilderModel(
                store: nil, samples: DemoDataProvider.campaignLinks(page: site.mainURL), page: site.mainURL, nowProvider: nowProvider
            )
        }
        return CampaignLinkBuilderModel(store: appState.campaignLinkStore, page: site.mainURL, nowProvider: nowProvider)
    }

    func load() async {
        if isDemoProfile {
            rows = DemoDataProvider.breakdownRows(
                descriptorID: descriptor.id, siteID: site.id, range: range, segment: segment, now: nowProvider()
            )
            status = .loaded
            isShowingCachedRows = false
            return
        }

        let cache = appState.snapshotCache
        if let cached = cache.loadBreakdown(
            profileID: profileID, siteID: site.id, range: range, descriptorID: descriptor.id, segment: segment
        ) {
            rows = cached.rows
        }
        guard let profile = appState.profiles.first(where: { $0.id == profileID }) else {
            status = .failed(String(localized: "Server profile not found."))
            return
        }
        let token = (try? appState.tokenStore.loadToken(for: profile))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !token.isEmpty else {
            status = .failed(appState.missingTokenMessage(for: profile))
            isShowingCachedRows = !rows.isEmpty
            return
        }

        status = .loading
        let query = range.summaryQuery
        do {
            let fresh = try await appState.ask(profile, token: token) { [descriptor, site, segment] in
                try await $0.breakdown(
                    descriptor, profile: profile, token: token, siteID: site.id,
                    period: query.period, date: query.date, segment: segment
                )
            }
            try Task.checkCancellation()
            rows = fresh
            status = .loaded
            isShowingCachedRows = false
            try? cache.saveBreakdown(BreakdownSnapshot(
                profileID: profileID,
                siteID: site.id,
                range: range,
                descriptorID: descriptor.id,
                rows: fresh,
                fetchedAt: nowProvider(),
                segment: segment
            ))
        } catch is CancellationError {
            if status == .loading { status = rows.isEmpty ? .idle : .loaded }
        } catch where Task.isCancelled {
            if status == .loading { status = rows.isEmpty ? .idle : .loaded }
        } catch {
            if BreakdownCatalog.isUnavailable(error) {
                // Not an error banner: this one report does not exist on this server.
                rows = []
                status = .unavailable
                isShowingCachedRows = false
            } else {
                status = .failed(appState.recordRedactedFailure(error, profile: profile, token: token))
                isShowingCachedRows = !rows.isEmpty
            }
        }
    }
}
