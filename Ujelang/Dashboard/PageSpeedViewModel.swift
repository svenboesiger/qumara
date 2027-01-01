import Foundation
import Observation
import UjelangCore

/// "Page Speed": the average load time of the dashboard's range with its six phases, the last 30 days, and the
/// slowest of the most viewed pages. The average is asked for first: Matomo counts every refused request against
/// the user, so a refused token, or a server without the report, costs one request. A period without timing data
/// asks for nothing more either. Then the trend and the pages load side by side, and each fails on its own.
/// Nothing is kept on disk.
@MainActor
@Observable
final class PageSpeedViewModel {
    typealias Status = BreakdownViewModel.Status

    /// Days in the trend, today included.
    static let trendDays = 30
    /// The most viewed pages the slowest are picked from.
    static let pageLimit = 100

    let appState: AppState
    let screenLoad = ScreenLoad()
    let profileID: UUID
    let site: MatomoSite
    let range: DashboardRange
    /// Segment definition everything is filtered by; `nil` for all visits.
    let segment: String?

    /// `nil` until loaded, and for a server that doesn't have the report.
    private(set) var speed: PageSpeed?
    /// The average and with it the screen: `.unavailable` when the server doesn't have the report.
    private(set) var status: Status = .idle
    /// Oldest first; a day without timing data has no seconds.
    private(set) var history: [PageSpeedDay] = []
    private(set) var historyStatus: Status = .idle
    /// Slowest first, among the most viewed pages with enough views.
    private(set) var slowest: [PageSpeedRow] = []
    private(set) var pagesStatus: Status = .idle

    @ObservationIgnored
    private let nowProvider: @Sendable () -> Date
    /// The newest load; an older one still running asks for nothing more and changes nothing.
    @ObservationIgnored
    private var generation: UInt = 0

    init(
        appState: AppState, profileID: UUID, site: MatomoSite, range: DashboardRange, segment: String? = nil,
        nowProvider: @escaping @Sendable () -> Date = Date.init
    ) {
        self.appState = appState
        self.profileID = profileID
        self.site = site
        self.range = range
        self.segment = (segment?.isEmpty ?? true) ? nil : segment
        self.nowProvider = nowProvider
    }

    /// The server answered, and has no timing data for the period.
    var hasNoTimingData: Bool {
        speed?.hasData == false
    }

    var isLoading: Bool {
        [status, historyStatus, pagesStatus].contains(.loading)
    }

    /// The detail of a slow page, for the site, range and segment of this report; `nil` for a row without an address.
    func makePageDetail(for row: PageSpeedRow) -> PageDetailViewModel? {
        let page = row.rankedRow
        guard page.pageURL != nil else {
            return nil
        }
        return PageDetailViewModel(
            appState: appState, profileID: profileID, site: site, range: range, segment: segment, row: page,
            nowProvider: nowProvider
        )
    }

    private enum Part: Sendable {
        case history, pages
    }

    private enum Answer: Sendable {
        case history([PageSpeedDay])
        case pages([PageSpeedRow])
    }

    func load() async {
        generation &+= 1
        let generation = generation
        if profileID == DemoDataProvider.demoProfileID || appState.isDemoMode {
            let demo = DemoDataProvider.pageSpeed(siteID: site.id, range: range, segment: segment, now: nowProvider())
            show(demo.speed)
            show(.history(demo.history))
            show(.pages(demo.rows))
            return
        }
        guard let profile = appState.profiles.first(where: { $0.id == profileID }) else {
            return fail(String(localized: "Server profile not found."))
        }
        let token = (try? appState.tokenStore.loadToken(for: profile))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !token.isEmpty else {
            return fail(appState.missingTokenMessage(for: profile))
        }

        let before = (status, historyStatus, pagesStatus)
        (status, historyStatus, pagesStatus) = (.loading, .loading, .loading)
        let appState = appState
        let siteID = site.id
        let segment = segment
        let query = range.summaryQuery

        // The average alone; the other two follow its answer, unless it says to stop.
        let speed: PageSpeed
        do {
            speed = try await appState.ask(profile, token: token) {
                try await $0.pageSpeed(
                    profile: profile, token: token, siteID: siteID, period: query.period, date: query.date, segment: segment
                )
            }
            guard generation == self.generation else {
                return
            }
            try Task.checkCancellation()
        } catch {
            guard generation == self.generation else {
                return
            }
            if error is CancellationError || Task.isCancelled {
                // The screen closed, or the server was edited: what was on screen stays as it was.
                (status, historyStatus, pagesStatus) = before
            } else if BreakdownCatalog.isUnavailable(error) {
                // Not an error banner: this one report does not exist on this server.
                clear()
                status = .unavailable
            } else {
                fail(appState.recordRedactedFailure(error, profile: profile, token: token))
            }
            return
        }
        show(speed)
        guard speed.hasData else {
            return
        }

        await withTaskGroup(of: (Part, Result<Answer, any Error>).self) { group in
            for part in [Part.history, .pages] {
                group.addTask {
                    do {
                        return (part, .success(try await appState.ask(profile, token: token) { client in
                            switch part {
                            case .history:
                                return .history(try await client.pageSpeedHistory(
                                    profile: profile, token: token, siteID: siteID, days: Self.trendDays, segment: segment
                                ))
                            case .pages:
                                return .pages(try await client.pageSpeedRows(
                                    profile: profile, token: token, siteID: siteID, period: query.period, date: query.date,
                                    segment: segment, limit: Self.pageLimit
                                ))
                            }
                        }))
                    } catch {
                        return (part, .failure(error))
                    }
                }
            }
            for await (part, result) in group {
                guard generation == self.generation else {
                    group.cancelAll()
                    continue
                }
                switch result {
                case let .success(answer):
                    show(answer)
                case let .failure(error):
                    if error is CancellationError || Task.isCancelled {
                        set(part == .history ? before.1 : before.2, for: part)
                    } else if BreakdownCatalog.isUnavailable(error) {
                        set(.unavailable, for: part)
                    } else {
                        set(.failed(appState.recordRedactedFailure(error, profile: profile, token: token)), for: part)
                    }
                }
            }
        }
    }

    /// The average; a period without timing data has no trend and no pages to ask for.
    private func show(_ speed: PageSpeed) {
        self.speed = speed
        status = .loaded
        if !speed.hasData {
            history = []
            slowest = []
            (historyStatus, pagesStatus) = (.loaded, .loaded)
        }
    }

    private func show(_ answer: Answer) {
        switch answer {
        case let .history(days):
            history = days
            historyStatus = .loaded
        case let .pages(rows):
            slowest = PageSpeedRanking.slowest(rows)
            pagesStatus = .loaded
        }
    }

    /// What was on screen stays there while it loads again or after a failure; a report the server doesn't have
    /// has nothing to show.
    private func set(_ status: Status, for part: Part) {
        switch part {
        case .history:
            historyStatus = status
            if status == .unavailable { history = [] }
        case .pages:
            pagesStatus = status
            if status == .unavailable { slowest = [] }
        }
    }

    private func clear() {
        speed = nil
        history = []
        slowest = []
        (historyStatus, pagesStatus) = (.idle, .idle)
    }

    /// One reason for all three: no token, a refused one, no network. What an earlier load brought stays on screen.
    private func fail(_ message: String) {
        (status, historyStatus, pagesStatus) = (.failed(message), .idle, .idle)
    }
}
