import SwiftUI
import UjelangCore
import UjelangDesign

/// Ranked cross-site analytics overview screen for the active Matomo profile or Demo Mode.
struct OverviewView: View {
    @Environment(\.platformTexts) private var texts
    enum Content {
        case everything
        /// Totals only: the sidebar next to it has the sites and everything that chooses among them.
        case totals
    }

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Bindable private var viewModel: OverviewViewModel
    @State private var isPresentingSettings = false
    @State private var isPresentingAddServer = false
    @Environment(ScreenSheets.self) private var sheets: ScreenSheets?
    @State private var sheetDismissNonce: UInt = 0

    private let content: Content
    private let externalRefreshNonce: UInt
    private let onPresentSettings: (() -> Void)?
    private let onPresentAddServer: (() -> Void)?

    init(
        viewModel: OverviewViewModel,
        content: Content = .everything,
        refreshNonce: UInt = 0,
        onPresentSettings: (() -> Void)? = nil,
        onPresentAddServer: (() -> Void)? = nil
    ) {
        self.viewModel = viewModel
        self.content = content
        self.externalRefreshNonce = refreshNonce
        self.onPresentSettings = onPresentSettings
        self.onPresentAddServer = onPresentAddServer
    }

    private var appState: AppState {
        viewModel.appState
    }

    @ViewBuilder
    var body: some View {
        switch content {
        case .everything:
            screen
                .toolbar(.hidden, for: .navigationBar)
                .loadsOverview(viewModel, refreshNonce: sheetDismissNonce &+ externalRefreshNonce)
                .onChange(of: viewModel.isSearchEnabled, initial: true) { _, enabled in
                    if !enabled && !viewModel.searchText.isEmpty {
                        viewModel.searchText = ""
                    }
                }
        case .totals:
            screen
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(SwissTheme.canvas, for: .navigationBar)
        }
    }

    private var screen: some View {
        scrollContent
            .background(SwissTheme.canvas.ignoresSafeArea())
            .navigationTitle("Overview")
            .sheet(isPresented: $isPresentingSettings) {
                NavigationStack {
                    SettingsView()
                }
                .environment(appState)
            }
            .sheet(isPresented: $isPresentingAddServer) {
                NavigationStack {
                    ServerFormView()
                }
                .environment(appState)
            }
            .onChange(of: isPresentingSettings) { wasPresenting, isPresenting in
                if wasPresenting && !isPresenting {
                    sheetDismissNonce &+= 1
                }
            }
            .onChange(of: isPresentingAddServer) { wasPresenting, isPresenting in
                if wasPresenting && !isPresenting {
                    sheetDismissNonce &+= 1
                }
            }
    }

    private var scrollContent: some View {
        ScrollView {
            LazyVStack(spacing: 14) {
                if content == .everything {
                    editorialHeaderRow

                    OverviewPeriodPicker(period: $viewModel.period)

                    if viewModel.showsFilters {
                        SiteFilterChips(groups: viewModel.preferences.groups, selection: $viewModel.filter)
                    }
                }

                if !appState.isDemoMode, !viewModel.isShowingStaleData,
                   RefreshStatusLabel.isVisible(fetchedAt: viewModel.snapshot?.fetchedAt, isLoading: viewModel.isLoading)
                {
                    RefreshStatusLabel(fetchedAt: viewModel.snapshot?.fetchedAt, isLoading: viewModel.isLoading)
                }

                if content == .everything, viewModel.isSearchEnabled {
                    inlineSearchBar
                }

                if appState.isDemoMode {
                    DemoModeBanner {
                        if let onPresentAddServer {
                            onPresentAddServer()
                        } else {
                            isPresentingAddServer = true
                        }
                    }
                }

                if viewModel.isShowingStaleData, let snapshot = viewModel.snapshot {
                    StaleDataBanner(
                        fetchedAt: snapshot.fetchedAt,
                        errorMessage: viewModel.errorMessage,
                        onEditServer: editServerAction
                    ) {
                        Task {
                            await viewModel.load(forceRefresh: true)
                        }
                    }
                }

                contentBody
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 24)
            .frame(maxWidth: horizontalSizeClass == .regular ? 860 : .infinity)
            .frame(maxWidth: .infinity)
        }
        .refreshable {
            await viewModel.screenLoad.refresh { await viewModel.load(forceRefresh: true) }
        }
    }

    private var inlineSearchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .swissFont(size: 14, weight: .medium)
                .foregroundStyle(SwissTheme.inkMuted)
                .accessibilityHidden(true)

            TextField("Filter sites", text: $viewModel.searchText)
                .font(.subheadline)
                .foregroundStyle(SwissTheme.inkPrimary)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            if !viewModel.searchText.isEmpty {
                Button {
                    viewModel.searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .swissFont(size: 14)
                        .foregroundStyle(SwissTheme.inkMuted)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            SwissTheme.surface,
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(SwissTheme.border, lineWidth: 1)
        )
    }

    private var editorialHeaderRow: some View {
        HStack(alignment: .center, spacing: 10) {
            Image("BrandIcon")
                .resizable()
                .scaledToFill()
                .frame(width: 30, height: 30)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.black.opacity(0.08), lineWidth: 0.5)
                )
                .shadow(color: SwissTheme.inkPrimary.opacity(0.12), radius: 4, y: 2)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                Text("Overview")
                    .swissFont(size: 28, weight: .bold)
                    .tracking(-0.5)
                    .foregroundStyle(SwissTheme.inkPrimary)

                // Which server is shown; switching happens in Settings.
                if let serverName = viewModel.serverName {
                    Text(serverName)
                        .swissFont(size: 12, weight: .medium)
                        .foregroundStyle(SwissTheme.inkMuted)
                        .swissLineLimit()
                        .accessibilityLabel("Server: \(serverName)")
                }
            }

            Spacer(minLength: 8)

            SiteSortMenu(
                sort: Binding(get: { viewModel.preferences.sort }, set: { viewModel.setSort($0) }),
                onManageGroups: { sheets?.current = .siteGroups }
            ) {
                headerIcon("arrow.up.arrow.down")
            }
            .disabled(viewModel.snapshot?.sites.isEmpty ?? true)
            .accessibilityShowsLargeContentViewer {
                Label("Order and groups", systemImage: "arrow.up.arrow.down")
            }

            Button {
                if let onPresentSettings {
                    onPresentSettings()
                } else {
                    isPresentingSettings = true
                }
            } label: {
                headerIcon("gearshape.fill")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Settings")
            .accessibilityShowsLargeContentViewer {
                Label("Settings", systemImage: "gearshape.fill")
            }
        }
    }

    private func headerIcon(_ systemName: String) -> some View {
        Image(systemName: systemName)
            .swissFont(size: 14.5, weight: .medium)
            // The circle doesn't grow with the text.
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .foregroundStyle(SwissTheme.inkPrimary)
            .frame(width: 36, height: 36)
            .background(SwissTheme.surface, in: Circle())
            .overlay(
                Circle()
                    .strokeBorder(SwissTheme.border, lineWidth: 1)
            )
            .shadow(color: SwissTheme.cardShadow, radius: 4, y: 1)
    }

    /// Opens the server form when the active profile's URL was refused by the transport policy or its token is awaited.
    private var editServerAction: (() -> Void)? {
        guard viewModel.isTransportBlocked || viewModel.isWaitingForToken, let profile = appState.effectiveProfile else {
            return nil
        }
        return { sheets?.current = .editServer(profile) }
    }

    @ViewBuilder
    private var contentBody: some View {
        if viewModel.snapshot == nil, let errorMessage = viewModel.errorMessage {
            ContentUnavailableView {
                Label("Could Not Load Overview", systemImage: "exclamationmark.triangle")
            } description: {
                Text(errorMessage)
            } actions: {
                if let editServerAction {
                    Button("Edit Server", action: editServerAction)
                        .buttonStyle(.borderedProminent)
                } else {
                    Button("Retry") {
                        Task {
                            await viewModel.load(forceRefresh: true)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(.top, 24)
        } else if viewModel.snapshot == nil {
            VStack(spacing: 12) {
                ProgressView()
                Text("Loading sites…")
                    .font(.subheadline)
                    .foregroundStyle(SwissTheme.inkSecondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 64)
        } else if viewModel.siteCount == 0 {
            if !viewModel.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ContentUnavailableView.search(text: viewModel.searchText)
                    .padding(.top, 24)
            } else if viewModel.snapshot?.sites.isEmpty == false, viewModel.filter == .favourites {
                ContentUnavailableView {
                    Label("No Favourites", systemImage: "star")
                } description: {
                    Text(texts.addFavourite)
                } actions: {
                    Button("Show All Sites") { viewModel.filter = .all }
                        .buttonStyle(.borderedProminent)
                }
                .padding(.top, 24)
            } else if viewModel.snapshot?.sites.isEmpty == false, viewModel.filteredGroup != nil {
                ContentUnavailableView {
                    Label("No Sites in This Group", systemImage: "folder")
                } actions: {
                    Button("Manage Groups") { sheets?.current = .siteGroups }
                        .buttonStyle(.borderedProminent)
                }
                .padding(.top, 24)
            } else {
                ContentUnavailableView(
                    "No Sites Found",
                    systemImage: "chart.bar.xaxis",
                    description: Text("No accessible Matomo sites were returned for this server.")
                )
                .padding(.top, 24)
            }
        } else if let profileID = viewModel.snapshot?.profileID ?? appState.effectiveProfile?.id {
            let sites = viewModel.filteredSites
            let maxSiteVisits = max(sites.map(\.visits).max() ?? 0, 1)
            let totalVisits = viewModel.totalVisits

            aggregatedSummaryCard

            if content == .everything {
                LazyVStack(spacing: 12) {
                    ForEach(sites) { item in
                        let isFavourite = viewModel.isFavourite(item.id)
                        let favouriteTitle: LocalizedStringKey = isFavourite ? "Remove from Favourites" : "Add to Favourites"
                        let destination = SiteDestination(
                            profileID: profileID,
                            site: MatomoSite(id: item.id, name: item.label, mainURL: item.mainURL)
                        )
                        RouteLink(route: .site(destination), mark: .card) {
                            SiteOverviewCard(
                                item: item,
                                sparkline: viewModel.sparkline(for: item.id),
                                currencyCode: viewModel.currencyCode(for: item.id),
                                maxVisits: maxSiteVisits,
                                totalVisits: totalVisits,
                                isFavourite: isFavourite
                            )
                        }
                        .buttonStyle(.plain)
                        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .contextMenu {
                            Button(favouriteTitle, systemImage: isFavourite ? "star.slash" : "star") {
                                viewModel.toggleFavourite(item.id)
                            }
                        }
                        .accessibilityAction(named: Text(favouriteTitle)) {
                            viewModel.toggleFavourite(item.id)
                        }
                    }
                }
            }
        }
    }

    private var topSiteShareText: String {
        guard let share = viewModel.visitShares.map(\.fraction).max() else {
            return "—"
        }
        return share.formatted(.percent.precision(.fractionLength(0)))
    }

    /// Names what the totals below it add up.
    private var heroKicker: String {
        let period = viewModel.period.kickerLabel
        if let group = viewModel.filteredGroup {
            return "\(group.name.uppercased()) · \(period)"
        }
        return viewModel.filter == .favourites
            ? String(localized: "FAVOURITES · \(period)")
            : String(localized: "ALL SITES · \(period)")
    }

    private var aggregatedSummaryCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            SwissAdaptiveStack(alignment: .center, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "chart.bar.xaxis")
                        .swissFont(size: 11, weight: .bold)
                        .foregroundStyle(SwissTheme.mint)
                        .accessibilityHidden(true)

                    Text(heroKicker)
                        .swissFont(size: 10.5, weight: .semibold)
                        .tracking(0.8)
                        .foregroundStyle(SwissTheme.mint)
                        .swissLineLimit()
                }

                Spacer(minLength: 8)

                DeltaBadge(
                    current: viewModel.totalVisits,
                    previous: viewModel.totalPreviousVisits,
                    onDark: true
                )
            }

            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(MetricFormatter.integer(viewModel.totalVisits))
                    .swissFont(size: 36, weight: .bold)
                    .tracking(-0.8)
                    .monospacedDigit()
                    .foregroundStyle(SwissTheme.heroInkPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)

                Text("visits")
                    .swissFont(size: 15, weight: .medium)
                    .foregroundStyle(SwissTheme.heroInkSecondary)
            }

            if let revenue = viewModel.totalRevenue {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(GoalSummary.formatRevenue(revenue.amount, currencyCode: revenue.currencyCode))
                        .swissFont(size: 18, weight: .semibold)
                        .monospacedDigit()
                        .foregroundStyle(SwissTheme.heroInkPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)

                    Text("revenue")
                        .swissFont(size: 13, weight: .medium)
                        .foregroundStyle(SwissTheme.heroInkSecondary)
                }
            }

            Rectangle()
                .fill(Color.white.opacity(0.12))
                .frame(height: 1)

            SwissAdaptiveStack(spacing: 0, columnSpacing: 12) {
                heroStatColumn(
                    systemImage: "eye.fill",
                    value: MetricFormatter.integer(viewModel.totalPageviews),
                    label: String(localized: "Pageviews")
                )
                heroStatColumn(
                    systemImage: "globe",
                    value: MetricFormatter.integer(viewModel.siteCount),
                    label: viewModel.siteCount == 1 ? String(localized: "Site") : String(localized: "Sites")
                )
                heroStatColumn(
                    systemImage: "crown.fill",
                    value: topSiteShareText,
                    label: String(localized: "Top share")
                )
            }

            if !viewModel.visitShares.isEmpty {
                SwissTrafficShareBar(segments: viewModel.visitShares, height: 6, onDark: true)
            }
        }
        .padding(18)
        .overlay(alignment: .topTrailing) {
            SwissDotMatrixMotif(dotSize: 5.5, spacing: 4, onDark: true)
                .opacity(0.32)
                .padding(.top, 46)
                .padding(.trailing, 18)
                .allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .swissHeroCard(cornerRadius: 20)
        .accessibilityElement(children: .combine)
    }

    private func heroStatColumn(systemImage: String, value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .swissFont(size: 10.5, weight: .semibold)
                    .foregroundStyle(SwissTheme.heroInkMuted)
                    .accessibilityHidden(true)

                Text(value)
                    .swissFont(size: 16, weight: .semibold)
                    .monospacedDigit()
                    .foregroundStyle(SwissTheme.heroInkPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }

            Text(label)
                .font(.caption2)
                .foregroundStyle(SwissTheme.heroInkSecondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension View {
    /// Loads the overview for as long as this view is on screen: when it appears, and when `OverviewLoadKey` changes.
    func loadsOverview(_ viewModel: OverviewViewModel, refreshNonce: UInt) -> some View {
        modifier(OverviewLoading(viewModel: viewModel, refreshNonce: refreshNonce))
    }
}

private struct OverviewLoading: ViewModifier {
    let viewModel: OverviewViewModel
    let refreshNonce: UInt
    @Environment(\.layoutGeneration) private var layoutGeneration

    func body(content: Content) -> some View {
        let key = OverviewLoadKey(appState: viewModel.appState, period: viewModel.period, refreshNonce: refreshNonce)
        content.task(id: key) {
            await viewModel.screenLoad.run(key, in: layoutGeneration) { await viewModel.load() }
        }
    }
}

/// Everything that makes the Overview reload when it changes; switching servers in Settings changes `profile`.
struct OverviewLoadKey: Hashable {
    let profile: ServerProfile?
    let isDemoMode: Bool
    let period: OverviewPeriod
    let refreshNonce: UInt

    @MainActor
    init(appState: AppState, period: OverviewPeriod, refreshNonce: UInt = 0) {
        self.profile = appState.effectiveProfile
        self.isDemoMode = appState.isDemoMode
        self.period = period
        self.refreshNonce = refreshNonce &+ appState.foregroundRefreshNonce
    }
}

private struct SiteOverviewCard: View {
    let item: SiteOverviewItem
    let sparkline: [SparklinePoint]
    let currencyCode: String?
    let maxVisits: Int
    let totalVisits: Int
    let isFavourite: Bool

    private var delta: TrendDelta {
        MetricFormatter.trend(current: item.visits, previous: item.comparableVisits)
    }

    private var relativeFraction: CGFloat {
        guard maxVisits > 0, item.visits > 0 else {
            return 0
        }
        return min(1, max(0, CGFloat(item.visits) / CGFloat(maxVisits)))
    }

    private var sharePercent: Int {
        guard totalVisits > 0, item.visits > 0 else {
            return 0
        }
        return Int((Double(item.visits) / Double(totalVisits) * 100).rounded())
    }

    var body: some View {
        let accent = SwissSiteAccent.color(for: item.id)

        VStack(alignment: .leading, spacing: 13) {
            SwissAdaptiveStack(alignment: .center, spacing: 11) {
                SwissSiteBadge(name: item.label, siteID: item.id, size: 38)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(item.label)
                            .swissFont(size: 16, weight: .semibold)
                            .foregroundStyle(SwissTheme.inkPrimary)
                            .swissLineLimit()

                        if isFavourite {
                            Image(systemName: "star.fill")
                                .swissFont(size: 11, weight: .semibold)
                                .foregroundStyle(SwissTheme.warning)
                                .accessibilityLabel("Favourite")
                        }
                    }

                    if !displayHost.isEmpty {
                        Text(displayHost)
                            .font(.caption)
                            .foregroundStyle(SwissTheme.inkMuted)
                            .swissLineLimit()
                    }
                }

                Spacer(minLength: 8)

                DeltaBadge(delta: delta)
            }

            SwissAdaptiveStack(alignment: .bottom, spacing: 12) {
                SwissAdaptiveStack(spacing: 20, columnSpacing: 10) {
                    metricColumn(
                        systemImage: "person.2.fill",
                        title: String(localized: "Visits"),
                        value: MetricFormatter.integer(item.visits),
                        weight: .bold
                    )
                    metricColumn(
                        systemImage: "eye.fill",
                        title: String(localized: "Pageviews"),
                        value: MetricFormatter.integer(item.pageviews),
                        weight: .semibold
                    )
                }

                Spacer(minLength: 8)

                if !sparkline.isEmpty {
                    SwissMiniSparkline(points: sparkline, direction: delta.direction)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 5)
                        .frame(width: 104, height: 42)
                        .background(
                            SwissTheme.surfaceSubtle.opacity(0.75),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(SwissTheme.divider, lineWidth: 0.75)
                        )
                }
            }

            // A line of its own: amounts are too long to stand beside visits, pageviews and the trend.
            if let revenue = item.revenue, revenue > 0 {
                SwissAdaptiveStack(alignment: .firstTextBaseline, spacing: 7, columnSpacing: 2) {
                    Text(GoalSummary.formatRevenue(revenue, currencyCode: currencyCode))
                        .swissFont(size: 15, weight: .semibold)
                        .monospacedDigit()
                        .foregroundStyle(SwissTheme.inkPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)

                    HStack(spacing: 3.5) {
                        Image(systemName: "banknote")
                            .swissFont(size: 9, weight: .semibold)
                            .foregroundStyle(SwissTheme.inkMuted)
                            .accessibilityHidden(true)
                        Text("Revenue")
                            .swissFont(size: 11)
                            .foregroundStyle(SwissTheme.inkSecondary)
                    }
                }
            }

            HStack(spacing: 8) {
                SwissProgressTrack(fraction: relativeFraction, height: 3.5, tint: accent)

                Text("\(sharePercent)% share")
                    .swissFont(size: 10.5, weight: .medium)
                    .monospacedDigit()
                    .foregroundStyle(SwissTheme.inkMuted)
                    .fixedSize()

                Image(systemName: "chevron.right")
                    .swissFont(size: 9.5, weight: .bold)
                    .foregroundStyle(SwissTheme.inkMuted)
                    .accessibilityHidden(true)
            }
        }
        .padding(15)
        .swissCard(cornerRadius: 16)
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private var displayHost: String {
        MatomoSite.displayHost(forMainURL: item.mainURL)
    }

    private func metricColumn(
        systemImage: String,
        title: String,
        value: String,
        weight: Font.Weight
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .swissFont(size: 19, weight: weight)
                .monospacedDigit()
                .foregroundStyle(SwissTheme.inkPrimary)
                .lineLimit(1)

            HStack(spacing: 3.5) {
                Image(systemName: systemImage)
                    .swissFont(size: 9, weight: .semibold)
                    .foregroundStyle(SwissTheme.inkMuted)
                    .accessibilityHidden(true)
                Text(title)
                    .swissFont(size: 11)
                    .foregroundStyle(SwissTheme.inkSecondary)
            }
        }
    }
}
