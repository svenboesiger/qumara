import SwiftUI
import UjelangCore
import UjelangDesign

/// The iPad sidebar: period, search, filter and one row per site. Shares its model with the overview next to it.
struct SiteSidebarView: View {
    @Bindable var viewModel: OverviewViewModel
    @Binding var isSearching: Bool
    let onPresentSettings: () -> Void
    @Environment(ScreenSheets.self) private var sheets: ScreenSheets?

    private enum Row: Hashable {
        case overview
        case site(Int)
    }

    private var appState: AppState { viewModel.appState }

    /// The path decides what is selected.
    private var selection: Binding<Row?> {
        Binding {
            appState.selectedDestination.map { .site($0.site.id) } ?? .overview
        } set: { row in
            // `nil` comes when the selected row is filtered out: the site stays on screen.
            switch row {
            case nil: break
            case .overview: appState.navigationPath = []
            case let .site(id): open(id)
            }
        }
    }

    private func open(_ siteID: Int) {
        guard let profileID = viewModel.snapshot?.profileID,
              let item = viewModel.snapshot?.sites.first(where: { $0.id == siteID })
        else {
            return
        }
        let site = MatomoSite(id: item.id, name: item.label, mainURL: item.mainURL)
        appState.showSite(SiteDestination(profileID: profileID, site: site))
    }

    var body: some View {
        List(selection: selection) {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    // Which server is shown; switching happens in Settings.
                    if let serverName = viewModel.serverName {
                        Text(serverName)
                            .swissFont(size: 12, weight: .medium)
                            .foregroundStyle(SwissTheme.inkMuted)
                            .swissLineLimit()
                            .accessibilityLabel("Server: \(serverName)")
                    }
                    OverviewPeriodPicker(period: $viewModel.period)
                    if viewModel.showsFilters {
                        SiteFilterChips(groups: viewModel.preferences.groups, selection: $viewModel.filter)
                    }
                }
                .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 8, trailing: 4))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .selectionDisabled()

                Label("Overview", systemImage: "chart.bar.xaxis")
                    .swissFont(size: 15, weight: .medium)
                    .foregroundStyle(SwissTheme.inkPrimary)
                    .listRowBackground(background(of: .overview))
                    .tag(Row.overview)
            }

            if viewModel.isShowingStaleData, let snapshot = viewModel.snapshot {
                staleNotice(fetchedAt: snapshot.fetchedAt)
                    .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
                    .listRowBackground(Color.clear)
                    .selectionDisabled()
            }

            Section("Sites") {
                ForEach(viewModel.filteredSites) { item in
                    siteRow(item)
                        .listRowBackground(background(of: .site(item.id)))
                        .tag(Row.site(item.id))
                }
                if viewModel.siteCount == 0 {
                    status
                        .listRowBackground(Color.clear)
                        .selectionDisabled()
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(SwissTheme.canvas.ignoresSafeArea())
        .searchable(
            text: $viewModel.searchText, isPresented: $isSearching, placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Filter sites"
        )
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .refreshable {
            await viewModel.screenLoad.refresh { await viewModel.load(forceRefresh: true) }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            settingsButton
        }
        .navigationTitle(Text(verbatim: "Qumara"))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                SiteSortMenu(
                    sort: Binding(get: { viewModel.preferences.sort }, set: { viewModel.setSort($0) }),
                    onManageGroups: { sheets?.current = .siteGroups }
                ) {
                    Image(systemName: "arrow.up.arrow.down")
                }
                .disabled(viewModel.snapshot?.sites.isEmpty ?? true)
            }
        }
    }

    /// How old the numbers below are; the banner next to them says why, but not while a site is selected.
    private func staleNotice(fetchedAt: Date) -> some View {
        SwissAdaptiveStack(alignment: .center, spacing: 8) {
            Image(systemName: "wifi.slash")
                .foregroundStyle(SwissTheme.warning)
                .accessibilityHidden(true)
            Text("Offline — cached \(Text(fetchedAt, style: .relative)) ago")
                .foregroundStyle(SwissTheme.inkPrimary)
                .lineLimit(nil)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            if viewModel.isTransportBlocked || viewModel.isWaitingForToken, let profile = appState.effectiveProfile {
                // Asking again can't help.
                Button("Edit Server") { sheets?.current = .editServer(profile) }
                    .foregroundStyle(SwissTheme.warning)
            } else {
                Button("Retry") {
                    Task { await viewModel.load(forceRefresh: true) }
                }
                .foregroundStyle(SwissTheme.warning)
            }
        }
        .font(.footnote.weight(.semibold))
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(SwissTheme.warningTint, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(SwissTheme.warningBorder, lineWidth: 1)
        }
    }

    private func background(of row: Row) -> some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(selection.wrappedValue == row ? SwissTheme.cobaltTint : .clear)
    }

    private func siteRow(_ item: SiteOverviewItem) -> some View {
        let isFavourite = viewModel.isFavourite(item.id)
        let favouriteTitle: LocalizedStringKey = isFavourite ? "Remove from Favourites" : "Add to Favourites"
        return SwissAdaptiveStack(alignment: .center, spacing: 10) {
            SwissSiteBadge(name: item.label, siteID: item.id, size: 30)

            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(item.label)
                        .swissFont(size: 15, weight: .medium)
                        .foregroundStyle(SwissTheme.inkPrimary)
                        .swissLineLimit()
                    if isFavourite {
                        Image(systemName: "star.fill")
                            .swissFont(size: 10, weight: .semibold)
                            .foregroundStyle(SwissTheme.warning)
                            .accessibilityLabel("Favourite")
                    }
                }
                Text("\(MetricFormatter.integer(item.visits)) visits")
                    .swissFont(size: 12)
                    .monospacedDigit()
                    .foregroundStyle(SwissTheme.inkSecondary)
            }

            Spacer(minLength: 4)

            DeltaBadge(current: item.visits, previous: item.comparableVisits)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .contextMenu {
            Button(favouriteTitle, systemImage: isFavourite ? "star.slash" : "star") {
                viewModel.toggleFavourite(item.id)
            }
        }
        .accessibilityAction(named: Text(favouriteTitle)) {
            viewModel.toggleFavourite(item.id)
        }
    }

    /// Why there are no rows; the overview next to it says more while no site is selected.
    @ViewBuilder
    private var status: some View {
        if viewModel.snapshot == nil, viewModel.errorMessage == nil {
            ProgressView()
                .frame(maxWidth: .infinity)
                .accessibilityLabel(Text("Loading sites…"))
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text(viewModel.snapshot == nil ? "Could Not Load Overview" : "No Sites Found")
                    .font(.footnote)
                    .foregroundStyle(SwissTheme.inkSecondary)
                if viewModel.snapshot == nil {
                    Button("Retry") {
                        Task { await viewModel.load(forceRefresh: true) }
                    }
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.borderless)
                }
            }
        }
    }

    private var settingsButton: some View {
        Button(action: onPresentSettings) {
            Label("Settings", systemImage: "gearshape.fill")
                .swissFont(size: 15, weight: .medium)
                .foregroundStyle(SwissTheme.inkPrimary)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(.horizontal, 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(SwissTheme.canvas.ignoresSafeArea())
        .overlay(alignment: .top) {
            Rectangle().fill(SwissTheme.divider).frame(height: 1)
        }
    }
}
