import SwiftUI
import UjelangCore
import UjelangDesign

/// A catalog report opened from "More reports": loads when it appears, never with the dashboard.
struct LazyBreakdownView: View {
    @Environment(\.layoutGeneration) private var layoutGeneration
    let viewModel: BreakdownViewModel
    /// The dashboard's visit total, for share percentages of visit-based reports.
    let visitsTotal: Int?

    private var descriptor: BreakdownDescriptor { viewModel.descriptor }

    private var listState: BreakdownListState {
        switch viewModel.status {
        case .idle, .loading: .loading
        case .loaded: .ready
        case .unavailable: .unavailable
        case let .failed(message): .failed(message)
        }
    }

    var body: some View {
        BreakdownListView(
            title: descriptor.title,
            valueHeader: descriptor.valueHeader.uppercased(),
            rows: viewModel.rows,
            showsCountryFlags: descriptor.labelStyle == .country,
            total: descriptor.sortColumn == "nb_visits" ? visitsTotal : nil,
            export: BreakdownExport(
                siteName: viewModel.site.name,
                siteID: viewModel.site.id,
                host: viewModel.site.displayHost,
                range: viewModel.range,
                reportName: descriptor.title,
                itemHeader: descriptor.itemHeader,
                segmentName: viewModel.segmentName
            ),
            state: listState,
            itemHeader: descriptor.itemHeader.uppercased(),
            makeRowEvolution: descriptor.supportsRowEvolution ? { viewModel.makeRowEvolution(for: $0) } : nil,
            makePageDetail: BreakdownCatalog.pageListIDs.contains(descriptor.id) ? { viewModel.makePageDetail(for: $0) } : nil,
            makeCampaignLinkBuilder: descriptor.listsCampaigns ? { viewModel.makeCampaignLinkBuilder() } : nil
        )
        .task(id: viewModel.appState.foregroundRefreshNonce) {
            await viewModel.screenLoad.run(viewModel.appState.foregroundRefreshNonce, in: layoutGeneration) { await viewModel.load() }
        }
        .refreshable {
            await viewModel.screenLoad.refresh { await viewModel.load() }
        }
    }
}
