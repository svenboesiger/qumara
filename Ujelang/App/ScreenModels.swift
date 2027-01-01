import Foundation
import UjelangCore

/// The models behind the overview and the screens of `AppState.navigationPath`, one per screen. They are kept
/// here and not in the views, so that every layout shows the same instance.
@MainActor
final class ScreenModels {
    let appState: AppState
    let overview: OverviewViewModel

    /// A dashboard stays the same while its site is switched, and keeps its range.
    private enum Screen: Hashable {
        case dashboard(profileID: UUID)
        case other(AppRoute)

        init(_ route: AppRoute) {
            self = if case let .site(destination) = route { .dashboard(profileID: destination.profileID) } else { .other(route) }
        }
    }

    private let nowProvider: @Sendable () -> Date
    private var models: [Screen: AnyObject] = [:]
    /// How many views show each screen now: two for a moment when the layout changes.
    private var visibleViews: [Screen: Int] = [:]
    private var layout: (current: AppLayout, generation: UInt)?
    /// What the two halves show now; empty in the other layouts.
    private(set) var panes: [Pane] = []
    private var isStacked = false
    private var impliedDestination: SiteDestination?

    init(appState: AppState, nowProvider: @escaping @Sendable () -> Date = Date.init) {
        self.appState = appState
        self.nowProvider = nowProvider
        overview = OverviewViewModel(appState: appState, period: RememberedPeriods.overview(in: appState.defaults), nowProvider: nowProvider)
    }

    // MARK: - Models

    func dashboard(for destination: SiteDestination) -> SiteDashboardViewModel {
        let route = AppRoute.site(destination)
        let preset = RememberedPeriods.dashboard(in: appState.defaults)
        return model(for: route) {
            SiteDashboardViewModel(appState: appState, destination: destination, preset: preset, nowProvider: nowProvider)
        } ?? SiteDashboardViewModel(appState: appState, destination: destination, preset: preset, nowProvider: nowProvider)
    }

    /// `nil` when neither the app nor the site's server has a report with this ID.
    func report(for route: AppRoute) -> BreakdownViewModel? {
        guard case let .report(_, descriptorID) = route else { return nil }
        return screen(for: route) { dashboard in
            dashboard.reportDescriptor(id: descriptorID).map(dashboard.makeBreakdownViewModel(for:))
        }
    }

    func goals(for route: AppRoute) -> GoalsViewModel? {
        screen(for: route) { $0.makeGoalsViewModel() }
    }

    func ecommerce(for route: AppRoute) -> EcommerceViewModel? {
        screen(for: route) { $0.makeEcommerceViewModel() }
    }

    func visitorLog(for route: AppRoute) -> VisitorLogViewModel? {
        screen(for: route) { $0.makeVisitorLogViewModel() }
    }

    func bestTimes(for route: AppRoute) -> BestTimesViewModel? {
        screen(for: route) { $0.makeBestTimesViewModel() }
    }

    func pageSpeed(for route: AppRoute) -> PageSpeedViewModel? {
        screen(for: route) { $0.makePageSpeedViewModel() }
    }

    func visitorMap(for route: AppRoute) -> VisitorMapViewModel? {
        screen(for: route) { $0.makeVisitorMapViewModel() }
    }

    /// What the shares in a report refer to: the dashboard's visits for the report's range and segment. The report keeps
    /// them, as the dashboard beside it may show another range by now.
    /// `nil` for AI agents and chatbots, which are not part of the site's visits.
    func visitsTotal(for report: BreakdownViewModel) -> Int? {
        guard report.descriptor.group != .ai else { return nil }
        let destination = SiteDestination(profileID: report.profileID, site: report.site)
        if let snapshot = dashboard(for: destination).snapshot,
           snapshot.siteID == report.site.id, snapshot.range == report.range, snapshot.segment == report.segment
        {
            report.visitsTotal = snapshot.summary.visits
        }
        return report.visitsTotal
    }

    /// A screen opened from the dashboard takes over its range and segment, once.
    private func screen<Model: AnyObject>(for route: AppRoute, make: (SiteDashboardViewModel) -> Model?) -> Model? {
        model(for: route) {
            let dashboard = dashboard(for: route.destination)
            // Until `pathChanged()` has moved the dashboard to the route's site.
            return dashboard.site.id == route.destination.site.id ? make(dashboard) : nil
        }
    }

    private func model<Model: AnyObject>(for route: AppRoute, make: () -> Model?) -> Model? {
        let screen = Screen(route)
        if let model = models[screen] as? Model {
            return model
        }
        let model = make()
        // A closed screen may be drawn once more; nothing is kept for it.
        if openScreens.contains(screen) {
            models[screen] = model
        }
        return model
    }

    /// Loads what is on screen again, like pulling it down.
    func refresh(in layout: AppLayout) async {
        if layout == .panes {
            // The dashboard brings the rows of its top lists.
            let dashboardIsVisible = panes.contains { if case .route(.site) = $0 { true } else { false } }
            let routes = panes.compactMap(\.route).filter {
                if case .topList = $0 { !dashboardIsVisible } else { true }
            }
            async let sites: Void = refreshOverview(if: panes.contains(.overview))
            async let first: Void = refresh(routes.first)
            async let second: Void = refresh(routes.dropFirst().first)
            _ = await (sites, first, second)
            return
        }
        let route = appState.navigationPath.last
        async let sites: Void = refreshOverview(if: layout == .split || route == nil)
        async let detail: Void = refresh(route)
        _ = await (sites, detail)
    }

    /// What was on screen when the server form opened. Saving closes the open site and may select another server.
    struct FormContext {
        let server: ServerProfile
        let activeServer: ServerProfile?
        let selectedSite: SiteDestination?
        /// The site beside the overview while none was selected.
        var impliedSite: SiteDestination?
        /// Beside it, in a layout with two halves.
        var showedOverview = false
    }

    /// Call when the server form has closed, saved or not. The overview loads again by itself when the active server
    /// has changed (`OverviewLoadKey`) or when it reappears, but doesn't see a new token.
    func serverFormClosed(_ context: FormContext, in layout: AppLayout) async {
        let isOverviewOnScreen = layout == .split || context.selectedSite == nil || context.showedOverview && layout == .panes
        let isSameServer = appState.effectiveProfile == context.activeServer
        async let sites: Void = refreshOverview(if: isOverviewOnScreen && isSameServer)
        // Another site than before loads by itself when it takes the place of the closed one.
        if let shown = appState.selectedDestination ?? impliedSite, shown.profileID == context.server.id,
           let before = context.selectedSite ?? context.impliedSite,
           shown.profileID == before.profileID, shown.site.id == before.site.id
        {
            await dashboard(for: shown).loadAll(forceRefresh: true)
        }
        await sites
    }

    private func refreshOverview(if isOnScreen: Bool) async {
        if isOnScreen {
            await overview.load(forceRefresh: true)
        }
    }

    private func refresh(_ route: AppRoute?) async {
        switch route {
        case let .site(destination), let .topList(destination, _): await dashboard(for: destination).refresh()
        case let .report(destination, id): await report(for: .report(destination, descriptorID: id))?.load()
        case let .goals(destination): await goals(for: .goals(destination))?.load()
        case let .ecommerce(destination): await ecommerce(for: .ecommerce(destination))?.refresh()
        case let .visitorLog(destination): await visitorLog(for: .visitorLog(destination))?.load()
        case let .bestTimes(destination): await bestTimes(for: .bestTimes(destination))?.load(forceRefresh: true)
        case let .pageSpeed(destination): await pageSpeed(for: .pageSpeed(destination))?.load()
        case let .visitorMap(destination): await visitorMap(for: .visitorMap(destination))?.load()
        case nil: break
        }
    }

    // MARK: - Lifetime

    /// Call with the layout being drawn. A number, as the views of a layout that comes back are new ones, too.
    func layoutGeneration(for current: AppLayout) -> UInt {
        if layout?.current != current {
            layout = (current, (layout?.generation ?? 0) &+ 1)
        }
        if current != .panes {
            panes = []
        }
        return layout?.generation ?? 0
    }

    /// Call with the halves being drawn. The overview loads when it comes back after a report, as in the other
    /// layouts, but not when only the fold has turned. All other screens start anew when they come back.
    func arrange(_ new: [Pane], isStacked: Bool) {
        if !panes.isEmpty, !panes.contains(.overview), new.contains(.overview), isStacked == self.isStacked {
            overview.screenLoad.forget()
        }
        panes = new
        self.isStacked = isStacked
    }

    /// The site beside the overview while none is selected: the first one, for as long as the overview has it.
    var impliedSite: SiteDestination? {
        let kept = keptSite
        guard layout?.current == .panes, appState.navigationPath.isEmpty, let snapshot = overview.snapshot else {
            return nil
        }
        if let kept {
            return kept
        }
        impliedDestination = (overview.filteredSites.first ?? snapshot.sites.first).map {
            SiteDestination(
                profileID: snapshot.profileID, site: MatomoSite(id: $0.id, name: $0.label, mainURL: $0.mainURL)
            )
        }
        return impliedDestination
    }

    /// `impliedSite`, also while the phone is closed or shows one page: opened again, it is there as it was.
    private var keptSite: SiteDestination? {
        guard appState.navigationPath.isEmpty, let snapshot = overview.snapshot, let site = impliedDestination,
              site.profileID == snapshot.profileID, snapshot.sites.contains(where: { $0.id == site.site.id })
        else {
            impliedDestination = nil
            return nil
        }
        return site
    }

    private var openScreens: Set<Screen> {
        // A report needs the dashboard it was opened from, too.
        shownRoutes.reduce(into: Set(visibleViews.keys)) { open, route in
            open.formUnion([Screen(route), .dashboard(profileID: route.destination.profileID)])
        }
    }

    /// The path, or the site that belongs to an empty one.
    private var shownRoutes: [AppRoute] {
        (impliedSite ?? keptSite).map { [.site($0)] } ?? appState.navigationPath
    }

    /// Call when a row is tapped whose screen is open already. If that shows another range or segment than the
    /// dashboard does by now, its model is dropped, so that the screen can open anew.
    /// - Returns: whether it was dropped.
    func closeIfOutdated(_ route: AppRoute) -> Bool {
        let screen = Screen(route)
        let dashboard = dashboard(for: route.destination)
        let shown: (range: DashboardRange, segment: String?)
        switch models[screen] {
        case let model as BreakdownViewModel: shown = (model.range, model.segment)
        case let model as GoalsViewModel: shown = (model.snapshot.range, model.snapshot.segment)
        case let model as EcommerceViewModel: shown = (model.snapshot.range, model.snapshot.segment)
        case let model as VisitorLogViewModel: shown = (model.range, model.segment)
        case let model as PageSpeedViewModel: shown = (model.range, model.segment)
        case let model as VisitorMapViewModel: shown = (model.range, model.segment)
        // Always the last 28 days.
        case let model as BestTimesViewModel: shown = (dashboard.range, model.segment)
        default: return false
        }
        guard shown.range != dashboard.range || shown.segment != dashboard.segmentDefinition else {
            return false
        }
        (models[screen] as? VisitorLogViewModel)?.clear()
        models[screen] = nil
        return true
    }

    /// Call when `AppState.navigationPath` or `impliedSite` has changed.
    func pathChanged() {
        for case let .site(destination) in shownRoutes {
            (models[.dashboard(profileID: destination.profileID)] as? SiteDashboardViewModel)?.syncDestination(destination)
        }
        closeScreens()
    }

    func appeared(_ route: AppRoute) {
        visibleViews[Screen(route), default: 0] += 1
    }

    func disappeared(_ route: AppRoute) {
        let screen = Screen(route)
        let remaining = (visibleViews[screen] ?? 0) - 1
        visibleViews[screen] = remaining > 0 ? remaining : nil
        // While it moves to the other half, the old view may end before the new one begins.
        if remaining <= 0, !(layout?.current == .panes && panes.contains { $0.route.map(Screen.init) == screen }) {
            (models[screen] as? SiteDashboardViewModel)?.cancelOptionalCards()
        }
        closeScreens()
    }

    /// Drops the models of screens that are neither in the path nor visible. Which of the two ends first is up to
    /// SwiftUI.
    private func closeScreens() {
        let open = openScreens
        for (screen, model) in models where !open.contains(screen) {
            (model as? VisitorLogViewModel)?.clear()
            models[screen] = nil
        }
    }
}

/// The periods last chosen on the overview and on a site's dashboard, kept between launches. A custom range is not
/// kept: its dates would be old by the next launch.
enum RememberedPeriods {
    static let overviewKey = "overviewPeriod"
    static let dashboardKey = "dashboardPreset"

    static func overview(in defaults: UserDefaults?) -> OverviewPeriod {
        defaults?.string(forKey: overviewKey).flatMap(OverviewPeriod.init(rawValue:)) ?? .today
    }

    static func dashboard(in defaults: UserDefaults?) -> DatePreset {
        defaults?.string(forKey: dashboardKey).flatMap(DatePreset.init(rawValue:)) ?? .today
    }
}
