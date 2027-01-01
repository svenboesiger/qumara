import SwiftUI
import UjelangCore
import UjelangDesign

/// The app below its sheets: Welcome, or the overview with everything opened from it. A window of regular width and
/// height has the sites in a sidebar, a large iPhone in landscape doesn't; `AppState.navigationPath` and
/// `ScreenModels` are the same in both layouts, so changing between them keeps what is on screen and loads nothing again.
struct RootNavigationView: View {
    @Bindable var appState: AppState
    let models: ScreenModels
    let commands: AppCommandCenter
    /// Without a default: that would be a new, empty one with each new body of the app, and close the sheet.
    let sheets: ScreenSheets
    var showsWelcome = false
    var overviewRefreshNonce: UInt = 0
    var onPresentSettings: () -> Void = {}
    var onPresentAddServer: () -> Void = {}

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var columnVisibility = NavigationSplitViewVisibility.all
    @State private var isSearchingSites = false
    @State private var formContext: ScreenModels.FormContext?
    @State private var windowWidth: CGFloat = .infinity
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.simulatedFold) private var simulatedFold
    @State private var foldReading = FoldReading()
    /// The row of the first half that opened the second one.
    @State private var openedRow: PaneLinks.Opened?
    /// How often a tap on the open report's row has opened it anew.
    @State private var reopenings: UInt = 0

    private static let sidebarWidth: CGFloat = 340

    private var reading: FoldReading { simulatedFold ?? foldReading }
    private var fold: Fold? { reading.fold ?? assumedFold }

    /// The system names the fold only a while after the start, and the whole width would jump into halves then. Only
    /// an open folding iPhone is regular in both directions.
    private var assumedFold: Fold? {
        guard #available(iOS 27.1, *), simulatedFold == nil, UIDevice.current.userInterfaceIdiom == .phone,
              horizontalSizeClass == .regular, verticalSizeClass == .regular else { return nil }
        return .assumed(in: foldReading.size)
    }

    private var foldLayout: FoldLayout {
        FoldLayout(size: reading.size, fold: fold, isAccessibilitySize: dynamicTypeSize.isAccessibilitySize)
    }

    private var layout: AppLayout {
        if fold != nil {
            return foldLayout == .single || showsWelcome ? .stack : .panes
        }
        // A folding iPhone has the size of an iPad for a moment before its fold is known.
        let hasSidebar = UIDevice.current.userInterfaceIdiom != .phone
            && horizontalSizeClass == .regular && verticalSizeClass == .regular && !showsWelcome
        return hasSidebar ? .split : .stack
    }

    /// Beside the sidebar a narrow window, such as half an iPad, leaves the width of a phone. Taken from the window
    /// and not from the detail, so that the detail's content can't change its own arrangement.
    private var detailSizeClass: UserInterfaceSizeClass {
        columnVisibility != .detailOnly && windowWidth - Self.sidebarWidth < 600 ? .compact : .regular
    }

    var body: some View {
        // First: what the halves show depends on the layout.
        let layoutGeneration = models.layoutGeneration(for: layout)
        Group {
            switch layout {
            case .stack: stack
            case .split: split
            case .panes: panes
            }
        }
        .onGeometryChange(for: FoldReading.self, of: FoldReading.init) { foldReading = $0 }
        .environment(\.hasFold, fold != nil)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { windowWidth = $0 }
        .environment(sheets)
        .environment(\.layoutGeneration, layoutGeneration)
        .onChange(of: appState.navigationPath) {
            models.pathChanged()
        }
        .onChange(of: models.impliedSite) {
            models.pathChanged()
        }
        .sheet(item: Bindable(sheets).current, content: sheetContent)
        .onChange(of: sheets.current) { old, new in
            if case let .editServer(server) = new {
                formContext = .init(
                    server: server, activeServer: appState.effectiveProfile, selectedSite: appState.selectedDestination,
                    impliedSite: models.impliedSite, showedOverview: layout == .panes && models.panes.contains(.overview)
                )
            } else if case .editServer = old, let context = formContext {
                formContext = nil
                Task { await models.serverFormClosed(context, in: layout) }
            }
        }
        .onChange(of: appState.selectedDestination) {
            // A link may open another site underneath.
            switch sheets.current {
            case .dateRange, .target: sheets.current = nil
            case .siteGroups, .editServer, nil: break
            }
        }
        .onChange(of: layout, initial: true) {
            commands.canSearchSites = layout == .split
        }
        .onChange(of: commands.request) { _, request in
            switch request?.command {
            case .refresh:
                Task { await models.refresh(in: layout) }
            case .searchSites:
                columnVisibility = .all
                isSearchingSites = true
            case .showSettings, nil:
                break
            }
        }
    }

    /// The widget, the alert check and, for a "reached" notification that was turned on, the permission follow.
    private func targetChanged(_ dashboard: SiteDashboardViewModel, from old: SiteTarget?) {
        let new = dashboard.target
        let isDemo = dashboard.isDemoProfile
        Task { await TargetNotifications().targetChanged(from: old, to: new, isDemo: isDemo) }
    }

    @ViewBuilder
    private func sheetContent(_ sheet: ScreenSheets.Sheet) -> some View {
        switch sheet {
        case let .dateRange(destination):
            DateRangeSheet(range: models.dashboard(for: destination).range, today: DayStamp(date: Date())) {
                models.dashboard(for: destination).range = $0
            }
        case let .target(destination):
            let shown = models.dashboard(for: destination)
            TargetSheet(site: shown.site, existing: shown.target) { target in
                let dashboard = models.dashboard(for: destination)
                let old = dashboard.target
                guard dashboard.setTarget(target) else { return false }
                Task { await dashboard.loadTargetProgress() }
                targetChanged(dashboard, from: old)
                return true
            } onRemove: {
                let dashboard = models.dashboard(for: destination)
                let old = dashboard.target
                guard dashboard.removeTarget() else { return false }
                targetChanged(dashboard, from: old)
                return true
            }
        case .siteGroups:
            SiteGroupsSheet(viewModel: models.overview)
        case let .editServer(server):
            NavigationStack {
                ServerFormView(existingProfile: server)
            }
            .environment(appState)
        }
    }

    private var stack: some View {
        NavigationStack(path: $appState.shownPath) {
            Group {
                if showsWelcome {
                    WelcomeView(onConnectServer: onPresentAddServer)
                        .toolbar(.hidden, for: .navigationBar)
                } else {
                    OverviewView(
                        viewModel: models.overview,
                        refreshNonce: overviewRefreshNonce,
                        onPresentSettings: onPresentSettings,
                        onPresentAddServer: onPresentAddServer
                    )
                }
            }
            .navigationDestination(for: AppRoute.self) { route in
                RouteView(route: route, models: models)
            }
        }
    }

    private var panes: some View {
        let shown = Pane.shown(
            for: appState.navigationPath, implied: models.impliedSite, isStacked: foldLayout.isStacked
        )
        return TwoPaneView(
            panes: shown,
            foldLayout: foldLayout,
            reopenings: reopenings,
            links: PaneLinks(shown: shown.last?.route, opened: openedRow) { route, row in
                if appState.navigationPath.last == route, models.closeIfOutdated(route) {
                    reopenings &+= 1
                }
                openedRow = .init(route: route, row: row)
                appState.navigationPath = Pane.path(opening: route)
            },
            models: models,
            onBack: { appState.shownPath = appState.navigationPath.dropLast() }
        ) {
            OverviewView(
                viewModel: models.overview,
                refreshNonce: overviewRefreshNonce,
                onPresentSettings: onPresentSettings,
                onPresentAddServer: onPresentAddServer
            )
        }
    }

    private var split: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SiteSidebarView(
                viewModel: models.overview, isSearching: $isSearchingSites, onPresentSettings: onPresentSettings
            )
            .navigationSplitViewColumnWidth(min: 300, ideal: Self.sidebarWidth, max: 380)
        } detail: {
            NavigationStack(path: $appState.openReports) {
                Group {
                    if let selected = appState.selectedDestination {
                        RouteView(route: .site(selected), models: models)
                    } else {
                        OverviewView(viewModel: models.overview, content: .totals, onPresentAddServer: onPresentAddServer)
                    }
                }
                .environment(\.horizontalSizeClass, detailSizeClass)
                .navigationDestination(for: AppRoute.self) { route in
                    RouteView(route: route, models: models)
                        .environment(\.horizontalSizeClass, detailSizeClass)
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        // For both columns: the sidebar may be hidden, and the totals are only there while no site is selected.
        .loadsOverview(models.overview, refreshNonce: overviewRefreshNonce)
    }
}

/// The screen of one route.
struct RouteView: View {
    let route: AppRoute
    let models: ScreenModels
    /// Another number is another screen, though the route is the same.
    var opening: UInt = 0

    private struct Opening: Hashable {
        let route: AppRoute
        let number: UInt
    }

    /// Switching the site keeps the dashboard on screen; everything else is a new screen.
    private var identity: AnyHashable {
        if case let .site(destination) = route { destination.profileID } else { Opening(route: route, number: opening) }
    }

    var body: some View {
        screen
            .onAppear { models.appeared(route) }
            .onDisappear { models.disappeared(route) }
            .id(identity)
    }

    @ViewBuilder
    private var screen: some View {
        switch route {
        case let .site(destination):
            SiteDashboardView(viewModel: models.dashboard(for: destination))
        case .report:
            if let model = models.report(for: route) {
                LazyBreakdownView(viewModel: model, visitsTotal: models.visitsTotal(for: model))
            } else {
                unavailable
            }
        case let .topList(destination, list):
            TopListView(dashboard: models.dashboard(for: destination), list: list)
        case .goals:
            if let model = models.goals(for: route) {
                GoalsView(viewModel: model)
            } else {
                unavailable
            }
        case .ecommerce:
            if let model = models.ecommerce(for: route) {
                EcommerceView(viewModel: model)
            } else {
                unavailable
            }
        case .visitorLog:
            if let model = models.visitorLog(for: route) {
                VisitorLogView(viewModel: model)
            } else {
                unavailable
            }
        case .bestTimes:
            if let model = models.bestTimes(for: route) {
                BestTimesView(viewModel: model)
            } else {
                unavailable
            }
        case .pageSpeed:
            if let model = models.pageSpeed(for: route) {
                PageSpeedView(viewModel: model)
            } else {
                unavailable
            }
        case .visitorMap:
            if let model = models.visitorMap(for: route) {
                VisitorMapView(viewModel: model)
            } else {
                unavailable
            }
        }
    }

    private var unavailable: some View {
        ReportUnavailableView()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(SwissTheme.canvas.ignoresSafeArea())
    }
}
