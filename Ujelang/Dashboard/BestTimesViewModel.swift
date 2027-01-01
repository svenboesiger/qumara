import Foundation
import Observation
import UjelangCore

/// "Best Times": the average visits of every hour of every weekday over the last 28 complete days, whatever range
/// the dashboard shows, so that the grid holds four of each weekday and stays the same all day. One request; its
/// answer is reused for 24 hours, and an older copy stays on screen when the server can't be asked.
@MainActor
@Observable
final class BestTimesViewModel {
    typealias Status = BreakdownViewModel.Status

    /// Days in the grid: four of every weekday.
    static let days = 28

    let appState: AppState
    let screenLoad = ScreenLoad()
    let profileID: UUID
    let site: MatomoSite
    /// Segment definition the visits are filtered by; `nil` for all visits.
    let segment: String?

    /// `nil` until something is loaded, and for a server that doesn't have the report.
    private(set) var heatmap: HourlyHeatmap?
    private(set) var status: Status = .idle
    /// `true` while a cached grid is shown because asking the server failed.
    private(set) var isShowingCachedCopy = false

    @ObservationIgnored
    private let nowProvider: @Sendable () -> Date
    /// The newest load; an older one still running changes nothing.
    @ObservationIgnored
    private var generation: UInt = 0

    init(
        appState: AppState, profileID: UUID, site: MatomoSite, segment: String? = nil,
        nowProvider: @escaping @Sendable () -> Date = Date.init
    ) {
        self.appState = appState
        self.profileID = profileID
        self.site = site
        self.segment = (segment?.isEmpty ?? true) ? nil : segment
        self.nowProvider = nowProvider
    }

    /// - Parameter forceRefresh: asks the server even when the cached grid is younger than 24 hours.
    func load(forceRefresh: Bool = false) async {
        generation &+= 1
        let generation = generation
        if profileID == DemoDataProvider.demoProfileID || appState.isDemoMode {
            let now = nowProvider()
            show(HourlyHeatmap.make(
                days: DemoDataProvider.hourlyVisits(siteID: site.id, days: Self.days, segment: segment, now: now), fetchedAt: now
            ))
            return
        }

        let cache = appState.snapshotCache
        if !forceRefresh, let fresh = cache.loadBestTimes(profileID: profileID, siteID: site.id, segment: segment, now: nowProvider()) {
            show(fresh)
            return
        }
        // Until the answer is there, and when there is none.
        if heatmap == nil {
            heatmap = cache.loadStaleBestTimes(profileID: profileID, siteID: site.id, segment: segment)
        }
        guard let profile = appState.profiles.first(where: { $0.id == profileID }) else {
            return fail(String(localized: "Server profile not found."))
        }
        let token = (try? appState.tokenStore.loadToken(for: profile))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !token.isEmpty else {
            return fail(appState.missingTokenMessage(for: profile))
        }

        status = .loading
        do {
            let days = try await appState.ask(profile, token: token) { [site, segment] in
                try await $0.hourlyVisits(profile: profile, token: token, siteID: site.id, days: Self.days, segment: segment)
            }
            guard generation == self.generation else {
                return
            }
            try Task.checkCancellation()
            let fresh = HourlyHeatmap.make(days: days, fetchedAt: nowProvider())
            show(fresh)
            try? cache.saveBestTimes(fresh, profileID: profileID, siteID: site.id, segment: segment)
        } catch {
            guard generation == self.generation else {
                return
            }
            if error is CancellationError || Task.isCancelled {
                // The screen closed, or the server was edited: what was on screen stays as it was.
                if status == .loading { status = heatmap == nil ? .idle : .loaded }
            } else if BreakdownCatalog.isUnavailable(error) {
                // Not an error banner: this one report does not exist on this server. Its copy goes, too, or the
                // next time the screen opens it would show the grid again.
                cache.deleteBestTimes(profileID: profileID, siteID: site.id, segment: segment)
                heatmap = nil
                status = .unavailable
                isShowingCachedCopy = false
            } else {
                fail(appState.recordRedactedFailure(error, profile: profile, token: token))
            }
        }
    }

    private func show(_ heatmap: HourlyHeatmap) {
        self.heatmap = heatmap
        status = .loaded
        isShowingCachedCopy = false
    }

    private func fail(_ message: String) {
        status = .failed(message)
        isShowingCachedCopy = heatmap != nil
    }
}
