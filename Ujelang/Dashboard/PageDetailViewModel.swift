import Foundation
import Observation
import UjelangCore

/// One page of a pages list: its figures for the range, its last 30 days, and where its visitors came from and went
/// next. The figures are asked for first: Matomo counts every refused request against the user, so a refused token
/// costs one request. Then the trend and the transitions load side by side. Each part fails on its own. Nothing
/// is cached: a file per page would never be cleaned up.
@MainActor
@Observable
final class PageDetailViewModel: Identifiable {
    typealias Status = BreakdownViewModel.Status

    let appState: AppState
    let screenLoad = ScreenLoad()
    let profileID: UUID
    let site: MatomoSite
    let range: DashboardRange
    /// Segment definition the figures and transitions are filtered by; `nil` for all visits.
    let segment: String?
    let row: RankedRow
    /// The page's address, as the server sent it.
    let url: String

    /// `nil` once loaded: the server has no row for the page in this period.
    private(set) var metrics: PageMetrics?
    private(set) var metricsStatus: Status = .idle
    /// The page's pageviews per day, in the points' `visits`.
    private(set) var trend: [SparklinePoint] = []
    private(set) var trendStatus: Status = .idle
    private(set) var transitions: PageTransitions?
    /// `.unavailable` also when the server knows nothing for the period (it has deleted its raw log, or limits it).
    private(set) var transitionsStatus: Status = .idle
    /// The server couldn't be reached and there is nothing to show.
    private(set) var isOffline = false

    @ObservationIgnored
    private let nowProvider: @Sendable () -> Date
    /// The newest load; an older one still running asks for nothing more and changes nothing.
    @ObservationIgnored
    private var generation: UInt = 0

    init(
        appState: AppState, profileID: UUID, site: MatomoSite, range: DashboardRange, segment: String?, row: RankedRow,
        nowProvider: @escaping @Sendable () -> Date = Date.init
    ) {
        self.appState = appState
        self.profileID = profileID
        self.site = site
        self.range = range
        self.segment = (segment?.isEmpty ?? true) ? nil : segment
        self.row = row
        url = row.pageURL ?? row.id
        self.nowProvider = nowProvider
    }

    /// The address without its scheme, as the screen's title.
    var title: String {
        guard let end = url.range(of: "://")?.upperBound else {
            return url
        }
        return String(url[end...])
    }

    /// Something of an earlier load is on screen.
    var hasContent: Bool {
        metrics != nil || !trend.isEmpty || transitions != nil
    }

    /// The message when all three parts failed for the same reason (a refused token, no token, no network), to say
    /// it once. What an earlier load brought stays on screen below it.
    var commonFailure: String? {
        guard case let .failed(message) = metricsStatus, trendStatus == metricsStatus, transitionsStatus == metricsStatus else {
            return nil
        }
        return message
    }

    var isLoading: Bool {
        [metricsStatus, trendStatus, transitionsStatus].contains(.loading)
    }

    private enum Section: CaseIterable, Sendable {
        case metrics, trend, transitions
    }

    private enum Answer: Sendable {
        case metrics(PageMetrics?)
        case trend([SparklinePoint])
        case transitions(PageTransitions)
    }

    func load() async {
        await load(isSecondTry: false)
    }

    private func load(isSecondTry: Bool) async {
        generation &+= 1
        let generation = generation
        if profileID == DemoDataProvider.demoProfileID || appState.isDemoMode {
            let demo = DemoDataProvider.pageDetail(url: url, siteID: site.id, range: range, segment: segment, now: nowProvider())
            show(.metrics(demo.metrics))
            show(.trend(demo.trend))
            show(.transitions(demo.transitions))
            return
        }
        isOffline = false
        guard let profile = appState.profiles.first(where: { $0.id == profileID }) else {
            return fail(Section.allCases, String(localized: "Server profile not found."))
        }
        let token = (try? appState.tokenStore.loadToken(for: profile))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !token.isEmpty else {
            return fail(Section.allCases, appState.missingTokenMessage(for: profile))
        }

        for section in Section.allCases {
            set(.loading, for: section)
        }
        let appState = appState
        let url = url
        let siteID = site.id
        let segment = segment
        let query = range.summaryQuery
        var waiting = Section.allCases[...]
        var open = Set(Section.allCases)
        /// Why nothing more is asked: the token was refused, or the server can't be reached.
        var stop: (message: String, isOffline: Bool)?
        var serverChanged = false

        await withTaskGroup(of: (Section, Result<Answer, any Error>).self) { group in
            func askNext() {
                guard let section = waiting.popFirst() else {
                    return
                }
                group.addTask {
                    do {
                        return (section, .success(try await appState.ask(profile, token: token) { client in
                            switch section {
                            case .metrics:
                                return .metrics(try await client.pageMetrics(
                                    url: url, profile: profile, token: token, siteID: siteID,
                                    period: query.period, date: query.date, segment: segment
                                ))
                            case .trend:
                                return .trend(try await client.pageTrend(
                                    url: url, profile: profile, token: token, siteID: siteID, segment: segment
                                ))
                            case .transitions:
                                return .transitions(try await client.pageTransitions(
                                    url: url, profile: profile, token: token, siteID: siteID,
                                    period: query.period, date: query.date, segment: segment
                                ))
                            }
                        }))
                    } catch {
                        return (section, .failure(error))
                    }
                }
            }
            // The figures alone; the other two follow their answer, unless it says to stop.
            askNext()
            for await (section, result) in group {
                guard generation == self.generation else {
                    waiting = []
                    group.cancelAll()
                    continue
                }
                switch result {
                case let .success(answer):
                    open.remove(section)
                    show(answer)
                case let .failure(error):
                    guard !Task.isCancelled, !serverChanged else {
                        break
                    }
                    if error is CancellationError {
                        // The server was edited meanwhile: its answers are no longer wanted. After a stop it is
                        // the request this load cancelled itself, and the part gets the stop's message.
                        serverChanged = stop == nil
                    } else if let matomoError = error as? MatomoError, matomoError.stopsFurtherRequests {
                        if stop == nil {
                            let isOffline = if case .networkError = matomoError { true } else { false }
                            stop = (appState.recordRedactedFailure(error, profile: profile, token: token), isOffline)
                        }
                    } else {
                        // Also after a stop: this part has an answer of its own.
                        open.remove(section)
                        set(
                            BreakdownCatalog.isUnavailable(error)
                                ? .unavailable
                                : .failed(appState.recordRedactedFailure(error, profile: profile, token: token)),
                            for: section
                        )
                    }
                    if stop != nil || serverChanged {
                        waiting = []
                        group.cancelAll()
                    }
                }
                while !waiting.isEmpty {
                    askNext()
                }
            }
        }

        guard generation == self.generation else {
            return
        }
        if Task.isCancelled {
            // The screen closed, or loads again.
            for section in open {
                set(.idle, for: section)
            }
        } else if serverChanged {
            if isSecondTry {
                fail(Array(open), MatomoError.networkError(detail: URLError(.cancelled).localizedDescription).localizedDescription)
            } else {
                // The sheet is still open: once more, with the server as it is now.
                await load(isSecondTry: true)
            }
        } else if let stop {
            fail(Array(open), stop.message)
            isOffline = stop.isOffline && !hasContent
        } else if let metrics, metrics.pageviews > 0, metrics.avgLoadTimeSeconds == nil {
            // Last and on its own: a long list for one number. Without it the figures stay as they are.
            let seconds = try? await appState.ask(profile, token: token) { client in
                try await client.pageLoadTime(
                    url: url, profile: profile, token: token, siteID: siteID,
                    period: query.period, date: query.date, segment: segment
                )
            }
            if let seconds, generation == self.generation {
                self.metrics = metrics.withLoadTime(seconds)
            }
        }
    }

    private func show(_ answer: Answer) {
        switch answer {
        case let .metrics(value):
            metrics = value
            metricsStatus = .loaded
        case let .trend(points):
            trend = points
            trendStatus = .loaded
        case let .transitions(value):
            transitions = value.isEmpty ? nil : value
            transitionsStatus = value.isEmpty ? .unavailable : .loaded
        }
    }

    private func fail(_ sections: [Section], _ message: String) {
        for section in sections {
            set(.failed(message), for: section)
        }
    }

    /// What was on screen stays there while it loads again or after a failure; a report the server doesn't have
    /// has nothing to show.
    private func set(_ status: Status, for section: Section) {
        switch section {
        case .metrics:
            metricsStatus = status
            if status == .unavailable { metrics = nil }
        case .trend:
            trendStatus = status
            if status == .unavailable { trend = [] }
        case .transitions:
            transitionsStatus = status
            if status == .unavailable { transitions = nil }
        }
    }
}

extension SiteDashboardViewModel {
    /// The detail of a row of the pages card or its full list, for the site, range and segment on screen; `nil` for a
    /// row without an address.
    func makePageDetail(for row: RankedRow) -> PageDetailViewModel? {
        BreakdownCatalog.descriptor(id: TopList.pages.descriptorID).flatMap { makeBreakdownViewModel(for: $0).makePageDetail(for: row) }
    }
}
