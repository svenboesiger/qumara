import Observation
import SwiftUI
import UjelangCore
import UjelangDesign

/// Loads one row's last 30 days when its sheet opens. Never cached.
@MainActor
@Observable
final class RowEvolutionViewModel: Identifiable {
    enum Status: Equatable {
        case loading
        case loaded
        case unavailable
        case failed(String)
    }

    let appState: AppState
    let profileID: UUID
    let site: MatomoSite
    let descriptor: BreakdownDescriptor
    let row: RankedRow
    let segment: String?

    private(set) var evolution: RowEvolution?
    private(set) var status: Status = .loading

    @ObservationIgnored
    private let nowProvider: @Sendable () -> Date

    init(
        appState: AppState,
        profileID: UUID,
        site: MatomoSite,
        descriptor: BreakdownDescriptor,
        row: RankedRow,
        segment: String?,
        nowProvider: @escaping @Sendable () -> Date = Date.init
    ) {
        self.appState = appState
        self.profileID = profileID
        self.site = site
        self.descriptor = descriptor
        self.row = row
        self.segment = segment
        self.nowProvider = nowProvider
    }

    /// Country rows are archived under their ISO code; Matomo puts the translated name in later, so the
    /// row is looked up by code.
    var requestLabel: String {
        if descriptor.labelStyle == .country, let code = row.code, !code.isEmpty {
            return code
        }
        return row.label
    }

    func load() async {
        await load(isSecondTry: false)
    }

    private func load(isSecondTry: Bool) async {
        if profileID == DemoDataProvider.demoProfileID || appState.isDemoMode {
            evolution = DemoDataProvider.rowEvolution(
                descriptorID: descriptor.id, label: row.label, siteID: site.id, segment: segment, now: nowProvider()
            )
            status = .loaded
            return
        }
        guard let profile = appState.profiles.first(where: { $0.id == profileID }),
              let token = (try? appState.tokenStore.loadToken(for: profile))?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty
        else {
            status = .failed(String(localized: "Server profile not found."))
            return
        }
        status = .loading
        do {
            evolution = try await appState.ask(profile, token: token) { [descriptor, requestLabel, site, segment] in
                try await $0.rowEvolution(
                    descriptor, label: requestLabel, profile: profile, token: token, siteID: site.id, segment: segment
                )
            }
            status = .loaded
        } catch where Task.isCancelled {
            return
        } catch is CancellationError where !isSecondTry {
            // The server was edited meanwhile; the sheet is still open.
            await load(isSecondTry: true)
        } catch {
            let error = error is CancellationError ? MatomoError.networkError(detail: URLError(.cancelled).localizedDescription) : error
            status = BreakdownCatalog.isUnavailable(error)
                ? .unavailable
                : .failed(appState.recordRedactedFailure(error, profile: profile, token: token))
        }
    }
}

/// Sheet with one row's daily trend, reusing the dashboard's trend card.
struct RowEvolutionSheet: View {
    @State var viewModel: RowEvolutionViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(viewModel.descriptor.title)
                        .font(.subheadline)
                        .foregroundStyle(SwissTheme.inkSecondary)
                    content
                }
                .padding(16)
            }
            .background(SwissTheme.canvas.ignoresSafeArea())
            .navigationTitle(Text(verbatim: viewModel.row.label))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .task {
            await viewModel.load()
        }
    }

    @ViewBuilder
    private var content: some View {
        switch viewModel.status {
        case .loading:
            ProgressView("Loading…")
                .frame(maxWidth: .infinity)
                .padding(.vertical, 48)
        case .unavailable:
            ContentUnavailableView(
                "Not Available on This Server",
                systemImage: "puzzlepiece.extension",
                description: Text("This Matomo server can't show a trend for this row.")
            )
        case let .failed(message):
            ContentUnavailableView("Couldn't Load", systemImage: "exclamationmark.triangle", description: Text(message))
        case .loaded:
            if let evolution = viewModel.evolution, evolution.points.count >= 2 {
                VisitsTrendChartCard(
                    periodKicker: String(localized: "LAST 30 DAYS"),
                    heroValue: Double(evolution.total),
                    delta: nil,
                    points: evolution.points,
                    windowTitle: String(localized: "Last 30 Days")
                )
            } else {
                ContentUnavailableView(
                    "No Data",
                    systemImage: "chart.xyaxis.line",
                    description: Text("No visits were recorded for this row in the last 30 days.")
                )
            }
        }
    }
}
