import Foundation
import Observation
import UjelangCore

/// The visitor map. "Period": the Countries report for the dashboard's range and segment, kept like any report.
/// "Now": the countries of the visits whose last action was in the last 30 minutes, asked for every 30 seconds while
/// the screen is open, held in memory as counts and never written anywhere. Only counts by country get here: the
/// live request reads the country and the time of a visit and nothing else (`LiveCountryVisit`).
@MainActor
@Observable
final class VisitorMapViewModel {
    typealias Status = BreakdownViewModel.Status

    enum Mode: Hashable, Sendable {
        case period
        case now
    }

    /// More than Matomo knows countries, so no country is folded into "Others".
    static let countryLimit = 250
    /// The cache file's report: the map's own, apart from a Countries list with fewer rows.
    static let cacheID = "audience.country.map"
    static let liveInterval: Duration = .seconds(30)

    let appState: AppState
    let screenLoad = ScreenLoad()
    let profileID: UUID
    let site: MatomoSite
    let range: DashboardRange
    /// Segment definition both modes are filtered by; `nil` for all visits.
    let segment: String?

    /// What the user chose; `shownMode` is what the screen can show.
    var mode: Mode = .period

    /// The Countries report of the period.
    private(set) var rows: [RankedRow] = []
    /// The period, and with it the screen: `.unavailable` when the server has no Countries report.
    private(set) var status: Status = .idle
    /// `true` while cached rows are shown because asking the server failed.
    private(set) var isShowingCachedRows = false
    /// When the rows on screen were the server's answer.
    private(set) var fetchedAt: Date?
    /// Visits of the last 30 minutes by country; `nil` until the server has answered, and when it refuses.
    private(set) var liveCounts: [String: Int]?
    /// The newest live request failed; the counts are those of the answer before.
    private(set) var isLiveOutdated = false

    @ObservationIgnored
    private let nowProvider: @Sendable () -> Date
    @ObservationIgnored
    private let liveSleep: @Sendable (Duration) async throws -> Void
    /// The newest load; an older one still running changes nothing.
    @ObservationIgnored
    private var generation: UInt = 0

    init(
        appState: AppState, profileID: UUID, site: MatomoSite, range: DashboardRange, segment: String? = nil,
        nowProvider: @escaping @Sendable () -> Date = Date.init,
        liveSleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.appState = appState
        self.profileID = profileID
        self.site = site
        self.range = range
        self.segment = (segment?.isEmpty ?? true) ? nil : segment
        self.nowProvider = nowProvider
        self.liveSleep = liveSleep
    }

    private var isDemoProfile: Bool {
        profileID == DemoDataProvider.demoProfileID || appState.isDemoMode
    }

    // MARK: - What the screen shows

    /// "Now" is offered once the server has answered the live request, and no longer when it refuses.
    var isNowAvailable: Bool {
        liveCounts != nil
    }

    var shownMode: Mode {
        isNowAvailable ? mode : .period
    }

    /// Visits of the period by lower-case country code, without the unknown country and the summary row.
    var periodCounts: [String: Int] {
        CountryCounts.make(rows: rows)
    }

    func counts(for mode: Mode) -> [String: Int] {
        switch mode {
        case .period: periodCounts
        case .now: liveCounts ?? [:]
        }
    }

    /// The country's name as the server sent it with the period's report, in the language of the token's user.
    func label(for code: String) -> String? {
        rows.first { !$0.isSummaryRow && $0.code?.lowercased() == code && !$0.label.isEmpty }?.label
    }

    /// Live visitors are asked for only after the server has answered the period: a refused token, or a server that
    /// can't be reached, is not asked a second question every 30 seconds.
    var shouldPollLive: Bool {
        status == .loaded
    }

    // MARK: - Period

    func load() async {
        generation &+= 1
        let generation = generation
        if isDemoProfile {
            rows = DemoDataProvider.mapCountries(siteID: site.id, range: range, segment: segment, now: nowProvider())
            status = .loaded
            isShowingCachedRows = false
            showDemoLive()
            return
        }

        let cache = appState.snapshotCache
        if rows.isEmpty, let cached = cache.loadBreakdown(
            profileID: profileID, siteID: site.id, range: range, descriptorID: Self.cacheID, segment: segment
        ) {
            rows = cached.rows
            fetchedAt = cached.fetchedAt
        }
        guard let profile = appState.profiles.first(where: { $0.id == profileID }) else {
            return fail(String(localized: "Server profile not found."))
        }
        let token = (try? appState.tokenStore.loadToken(for: profile))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !token.isEmpty else {
            return fail(appState.missingTokenMessage(for: profile))
        }

        let before = status
        status = .loading
        let query = range.summaryQuery
        do {
            let fresh = try await appState.ask(profile, token: token) { [site, segment] in
                try await $0.topCountries(
                    profile: profile, token: token, siteID: site.id, period: query.period, date: query.date,
                    segment: segment, limit: Self.countryLimit
                )
            }
            guard generation == self.generation else {
                return
            }
            try Task.checkCancellation()
            let now = nowProvider()
            rows = fresh
            fetchedAt = now
            status = .loaded
            isShowingCachedRows = false
            try? cache.saveBreakdown(BreakdownSnapshot(
                profileID: profileID, siteID: site.id, range: range, descriptorID: Self.cacheID, rows: fresh,
                fetchedAt: now, segment: segment
            ))
        } catch {
            guard generation == self.generation else {
                return
            }
            if error is CancellationError || Task.isCancelled {
                // The screen closed, or the server was edited: what was on screen stays as it was.
                if status == .loading { status = before == .loading ? .idle : before }
            } else if BreakdownCatalog.isUnavailable(error) {
                // Not an error banner: this server has no Countries report, so there is no map.
                rows = []
                fetchedAt = nil
                liveCounts = nil
                isLiveOutdated = false
                status = .unavailable
                isShowingCachedRows = false
            } else {
                fail(appState.recordRedactedFailure(error, profile: profile, token: token))
            }
        }
    }

    /// The live visitors are not asked for either while the period has failed (`shouldPollLive`): the counts of
    /// "Now" stay on screen and are marked as not current, until the period loads and the polling starts again.
    private func fail(_ message: String) {
        status = .failed(message)
        isShowingCachedRows = !rows.isEmpty
        isLiveOutdated = liveCounts != nil
    }

    // MARK: - Now

    private func showDemoLive() {
        liveCounts = DemoDataProvider.liveCountries(siteID: site.id, segment: segment)
        isLiveOutdated = false
    }

    /// Asks for the live visitors every 30 seconds until the calling task is cancelled, or the server refuses. The
    /// screen runs it while it is visible and the app is active. Demo Mode shows fixed counts.
    func pollLive() async {
        if isDemoProfile {
            showDemoLive()
            return
        }
        while !Task.isCancelled {
            guard await refreshLive() else {
                return
            }
            do {
                try await liveSleep(Self.liveInterval)
            } catch {
                return
            }
        }
    }

    /// One live request. Returns `false` when polling should stop: no server or token, a refused token, or a server
    /// that doesn't offer live data (plugin off, no permission), which takes "Now" off the screen. A server that
    /// can't be reached is asked again; the counts on screen stay and are marked as not current.
    private func refreshLive() async -> Bool {
        guard let profile = appState.profiles.first(where: { $0.id == profileID }),
              let token = (try? appState.tokenStore.loadToken(for: profile))?.trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty
        else {
            hideNow()
            return false
        }
        do {
            let visits = try await appState.ask(profile, token: token) { [site, segment, nowProvider] in
                try await $0.liveCountries(profile: profile, token: token, siteID: site.id, segment: segment, now: nowProvider())
            }
            guard !Task.isCancelled else {
                return false
            }
            // Counted at once: the visits themselves are not kept.
            liveCounts = LiveCountries.counts(visits, now: nowProvider())
            isLiveOutdated = false
            return true
        } catch {
            if error is CancellationError || Task.isCancelled {
                return false
            }
            switch error as? MatomoError {
            case let refused? where refused.isAuthenticationFailure:
                // A refused token stays refused: stop instead of asking every 30 seconds.
                hideNow()
                return false
            case .networkError?, nil:
                isLiveOutdated = liveCounts != nil
                return true
            case .httpError(let statusCode, _)? where statusCode >= 500:
                isLiveOutdated = liveCounts != nil
                return true
            default:
                hideNow()
                return false
            }
        }
    }

    private func hideNow() {
        liveCounts = nil
        isLiveOutdated = false
    }
}
