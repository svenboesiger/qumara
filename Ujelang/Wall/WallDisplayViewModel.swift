import Foundation
import Observation
import UIKit
import UjelangCore

/// What keeps the screen on while the wall display shows: `UIApplication` in the app.
@MainActor
protocol IdleTimerControlling: AnyObject {
    var isIdleTimerDisabled: Bool { get set }
}

extension UIApplication: IdleTimerControlling {}

/// The wall display: the sites of one server in turn, each with its visitors of the last 30 minutes, today's visits,
/// today's visits by hour and the three most viewed pages of today. Totals only: nothing here asks about, holds or
/// shows a single visit.
///
/// `run()` does all the asking, for as long as the screen shows and the app is in the foreground. Once a second it
/// looks at what is due: the list of sites with today's visits every five minutes, the hours and pages of a site
/// every five minutes, and the live visitors of the site on screen every 30 seconds. A site is asked about five
/// seconds before its turn, so that it shows with its numbers, and not at all while others show. Nothing is cached:
/// every number is of today or of the last half hour.
///
/// - A refused token or a missing one stops the wall for good: nothing more is sent, and the screen may sleep. So
///   does a refused list of sites before any site shows, and the second refusal in a row while sites show: one
///   refusal may pass (one 403 of a firewall, one error while Matomo restarts), and the list is asked for again
///   30 seconds later, with nothing else in between.
/// - Matomo 4 answers a refused token like a missing permission, so one site's "no" to a report does not tell the
///   two apart: the list of sites is asked for at once, and no site is asked about until it answers. When it
///   answers well, only that report of that site is missing; when it refuses, the above applies. A token that was
///   taken away costs a handful of requests, not three for every site.
/// - A server that can't be reached is tried once every 30 seconds; the numbers stay and get their time.
/// - A server without live visitors for a site is asked for them again after half an hour; until then the site's
///   large number is today's visits. The same goes for the hours and the pages, without which the site shows.
/// - The screen stays on while sites show or are about to, not while there is only a message to read.
@MainActor
@Observable
final class WallDisplayViewModel {
    enum Status: Equatable {
        /// Nothing to show yet.
        case loading
        case showing
        /// There are no sites to show, and why; the server is asked again.
        case failed(String)
        /// The server refused the token or the list of sites, or there is no token: nothing is asked any more.
        case stopped(String)
    }

    /// What the screen shows of one site at one moment.
    struct Page: Equatable {
        enum Headline: Equatable {
            /// Visitors in the last 30 minutes.
            case live
            /// Today's visits, for a server that gives no live visitors.
            case visits
        }

        /// With today's visits and yesterday's.
        let site: SiteOverviewItem
        /// The site's place among the `count` sites that take turns.
        let index: Int
        let count: Int
        let headline: Headline
        let number: Int
        /// When the server gave `number`, if that is longer ago than it should be: two minutes for the live visitors,
        /// two minutes more than the five between two answers for today's visits.
        let asOf: Date?
        /// Today's visits by hour until now; `nil` when the server doesn't have them, or hasn't answered yet.
        let hours: [HourRow]?
        /// Today's most viewed pages, three at most.
        let pages: [RankedRow]
    }

    /// What is known about one site, beyond its row in the list of sites.
    private struct Board {
        var live: Int?
        var liveAt: Date?
        var liveAskedAt: Date?
        /// When the server said it doesn't give live visitors for this site: plugin off, or no permission.
        var liveRefusedAt: Date?
        var hours: [HourRow]?
        var noHoursAt: Date?
        var pages: [RankedRow] = []
        var noPagesAt: Date?
        var detailAskedAt: Date?
    }

    /// The sites that take turns, and when the first of them showed first.
    private struct Rotation {
        var siteIDs: [Int]
        var startedAt: Date
    }

    private struct Server {
        let profile: ServerProfile
        let token: String
    }

    /// Something the server did not answer as asked.
    private struct Failure {
        /// What went wrong, to tell one failure from another without making its text.
        let kind: String
        /// The text to show. Making it notes the failure for the diagnostics, so it is made only to be shown.
        let message: () -> String
    }

    private enum Outcome<Answer> {
        case answer(Answer)
        /// The server doesn't have the report, or refuses it.
        case unavailable(Failure)
        /// An answer that can't be used; the next one may be.
        case failed(Failure)
        /// Nothing more for now: the task was cancelled, the wall stopped, or the server can't be reached.
        case halt
    }

    static let tick: Duration = .seconds(1)
    /// How long before its turn a site is asked about.
    static let prefetchSeconds: TimeInterval = 5
    static let closeButtonSeconds: TimeInterval = 5
    static let pageLimit = 3
    /// How many refusals of the list of sites in a row stop a wall that shows sites.
    static let sitesRefusalLimit = 2
    /// How many kinds of failure the wall remembers the text of.
    static let failureKindLimit = 16

    let appState: AppState
    let profileID: UUID
    let settings: WallSettings

    private(set) var status: Status = .loading
    /// The newest row of every site that takes turns, or will.
    private var items: [Int: SiteOverviewItem] = [:]
    /// When the server gave today's visits.
    private var summaryAt: Date?
    private var boards: [Int: Board] = [:]
    private var current: Rotation?
    /// Other sites, or another order, from the moment the rotation next starts with its first site: the site on
    /// screen keeps its 20 seconds.
    private var next: Rotation?
    private var closeButtonUntil: Date?

    @ObservationIgnored
    private var summaryAskedAt: Date?
    /// Nothing is asked before this: the server could not be reached.
    @ObservationIgnored
    private var retryAt: Date?
    /// How often in a row the server has refused the list of sites while sites show.
    @ObservationIgnored
    private var sitesRefusals = 0
    /// The token is in doubt, after a site's "no" to a report or a first refused list of sites: the list is asked
    /// for at this time, and no site is asked about until it answers.
    @ObservationIgnored
    private var confirmSitesAt: Date?
    /// The kind of failure the message on screen is about.
    @ObservationIgnored
    private var shownFailure: String?
    /// The text of every kind of failure shown so far: each is noted for the diagnostics once, not at every try.
    @ObservationIgnored
    private var failureTexts: [String: String] = [:]
    /// What the idle timer was before the wall turned it off; `nil` while the wall doesn't hold it.
    @ObservationIgnored
    private var idleTimerBefore: Bool?
    /// The run that holds the idle timer.
    @ObservationIgnored
    private var holder: UInt?
    @ObservationIgnored
    private var runs: UInt = 0
    @ObservationIgnored
    private let idleTimer: any IdleTimerControlling
    /// For the hour of the day in Demo Mode. A server knows its websites' hours itself.
    @ObservationIgnored
    private let calendar: Calendar
    @ObservationIgnored
    private let nowProvider: @Sendable () -> Date
    @ObservationIgnored
    private let sleep: @Sendable (Duration) async throws -> Void

    init(
        appState: AppState, profileID: UUID, settings: WallSettings, idleTimer: any IdleTimerControlling = UIApplication.shared,
        calendar: Calendar = .current, nowProvider: @escaping @Sendable () -> Date = Date.init,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.appState = appState
        self.profileID = profileID
        self.settings = settings
        self.idleTimer = idleTimer
        self.calendar = calendar
        self.nowProvider = nowProvider
        self.sleep = sleep
    }

    private var isDemoProfile: Bool {
        profileID == DemoDataProvider.demoProfileID || appState.isDemoMode
    }

    private var isStopped: Bool {
        if case .stopped = status { return true }
        return false
    }

    /// The wall's clock, for the screen to draw by.
    func now() -> Date {
        nowProvider()
    }

    // MARK: - What the screen shows

    private func rotation(at now: Date) -> Rotation? {
        if let next, now >= next.startedAt {
            return next
        }
        return current
    }

    private func siteID(at now: Date) -> Int? {
        guard let rotation = rotation(at: now), !rotation.siteIDs.isEmpty else {
            return nil
        }
        return rotation.siteIDs[WallRotation.index(startedAt: rotation.startedAt, now: now, count: rotation.siteIDs.count)]
    }

    /// The site that shows at `now`; `nil` while there is none to show.
    func page(at now: Date) -> Page? {
        guard status == .showing, let rotation = rotation(at: now), !rotation.siteIDs.isEmpty else {
            return nil
        }
        let index = WallRotation.index(startedAt: rotation.startedAt, now: now, count: rotation.siteIDs.count)
        guard let site = items[rotation.siteIDs[index]] else {
            return nil
        }
        let board = boards[site.id] ?? Board()
        let headline: Page.Headline
        let number: Int
        let answeredAt: Date?
        // Old is what should have been replaced by now: each number against how often it is asked for.
        let limit: Int
        if let live = board.live {
            (headline, number, answeredAt, limit) = (.live, live, board.liveAt, WallRotation.staleSeconds)
        } else {
            (headline, number, answeredAt) = (.visits, site.visits, summaryAt)
            limit = WallRotation.summaryRefreshSeconds + WallRotation.staleSeconds
        }
        let isOld = !isDemoProfile && answeredAt.map { now.timeIntervalSince($0) > TimeInterval(limit) } == true
        return Page(
            site: site, index: index, count: rotation.siteIDs.count, headline: headline, number: number,
            asOf: isOld ? answeredAt : nil, hours: board.hours, pages: board.pages
        )
    }

    // MARK: - Close button

    /// A tap anywhere shows the close button for five seconds.
    func tapped() {
        closeButtonUntil = nowProvider().addingTimeInterval(Self.closeButtonSeconds)
    }

    func isCloseButtonVisible(at now: Date) -> Bool {
        closeButtonUntil.map { now < $0 } ?? false
    }

    // MARK: - Screen stays on

    /// Keeps the screen on for this run. Said again at every look, so that a wall that still runs after the screen
    /// was let go (the app was inactive for a moment, another screen changed the setting) gets it back.
    private func holdIdleTimer(for run: UInt) {
        holder = run
        if idleTimerBefore == nil {
            idleTimerBefore = idleTimer.isIdleTimerDisabled
        }
        if !idleTimer.isIdleTimerDisabled {
            idleTimer.isIdleTimerDisabled = true
        }
    }

    /// The screen stays on for sites that show or are about to. A message alone may let it sleep.
    private func keepScreenOn(for run: UInt) {
        if case .failed = status {
            releaseIdleTimer()
        } else {
            holdIdleTimer(for: run)
        }
    }

    /// Lets the screen sleep again as it did before the wall: call it at once when the wall is left, whether it is
    /// closed or the app leaves the foreground. The run that ends does the same when it gets to it; the second
    /// call does nothing.
    func releaseIdleTimer() {
        holder = nil
        guard let before = idleTimerBefore else {
            return
        }
        idleTimerBefore = nil
        idleTimer.isIdleTimerDisabled = before
    }

    // MARK: - Asking

    /// Shows the wall and keeps it current until the calling task is cancelled, or the server refuses the token. The
    /// screen runs it while it is visible and the app is in the foreground, and stays on for as long as it runs.
    func run() async {
        guard !isStopped else {
            return
        }
        runs &+= 1
        let run = runs
        keepScreenOn(for: run)
        defer {
            // Not when a newer run holds it: this one was cancelled and only now got to its end.
            if holder == run {
                releaseIdleTimer()
            }
        }
        while !Task.isCancelled {
            await step()
            if isStopped || Task.isCancelled {
                return
            }
            keepScreenOn(for: run)
            do {
                try await sleep(Self.tick)
            } catch {
                return
            }
        }
    }

    private func isDue(_ askedAt: Date?, every seconds: Int, now: Date) -> Bool {
        askedAt.map { now.timeIntervalSince($0) >= TimeInterval(seconds) } ?? true
    }

    /// Asks for what is due at this moment, the most general first; a server that can't be reached ends the step.
    private func step() async {
        let now = nowProvider()
        defer {
            if current != nil, status != .showing, !isStopped {
                status = .showing
            }
        }
        startNextRotation(now: now)
        if isDemoProfile {
            return showDemo(now: now)
        }
        guard let profile = appState.profiles.first(where: { $0.id == profileID }) else {
            return stop(String(localized: "Server profile not found."))
        }
        if let retryAt {
            guard now >= retryAt else {
                return
            }
            self.retryAt = nil
        }
        // The token is read from the Keychain when something is due, not once a second.
        var server: Server?
        if confirmSitesAt.map({ now >= $0 }) ?? isDue(summaryAskedAt, every: WallRotation.summaryRefreshSeconds, now: now) {
            server = server ?? self.server(of: profile)
            guard let server, await refreshSites(server, now: now) else {
                return
            }
        }
        // While the token is in doubt, only the list of sites is asked for.
        guard confirmSitesAt == nil else {
            return
        }
        // The site on screen, then the one whose turn is next.
        var asked: Set<Int> = []
        for moment in [now, now.addingTimeInterval(Self.prefetchSeconds)] {
            guard let siteID = siteID(at: moment), asked.insert(siteID).inserted, isDue(siteID: siteID, now: now) else {
                continue
            }
            server = server ?? self.server(of: profile)
            guard let server, await refresh(siteID: siteID, server, now: now) else {
                return
            }
        }
    }

    /// The server with its token as the Keychain has it now. Without a token the wall stops.
    private func server(of profile: ServerProfile) -> Server? {
        let token = (try? appState.tokenStore.loadToken(for: profile))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !token.isEmpty else {
            stop(appState.missingTokenMessage(for: profile))
            return nil
        }
        return Server(profile: profile, token: token)
    }

    /// A "no" of the server for one report of one site is kept for half an hour, then it is asked again: a plugin
    /// can be turned on, a permission given, and one odd answer is not the server's last word.
    private func remembers(_ refusedAt: Date?, now: Date) -> Bool {
        refusedAt.map { now.timeIntervalSince($0) < TimeInterval(WallRotation.unavailableRetrySeconds) } ?? false
    }

    private func isDue(siteID: Int, now: Date) -> Bool {
        let board = boards[siteID] ?? Board()
        return isDue(board.detailAskedAt, every: WallRotation.summaryRefreshSeconds, now: now)
            || (!remembers(board.liveRefusedAt, now: now) && isDue(board.liveAskedAt, every: WallRotation.liveRefreshSeconds, now: now))
    }

    /// One request, through `AppState.ask`. Sorts its failure: see `Outcome`.
    private func ask<Answer: Sendable>(
        _ server: Server, ofAllSites: Bool = false, _ request: @Sendable (MatomoAPIClient) async throws -> Answer
    ) async -> Outcome<Answer> {
        do {
            let answer = try await appState.ask(server.profile, token: server.token, ofAllSites: ofAllSites, request)
            return Task.isCancelled ? .halt : .answer(answer)
        } catch {
            if error is CancellationError || Task.isCancelled {
                // The screen closed, or the server was edited: the next step reads the server anew.
                return .halt
            }
            // Noted for the diagnostics only where the wall shows it: a report this server doesn't have is no failure.
            let failure = Failure(kind: Self.kind(of: error)) { [appState] in
                appState.recordRedactedFailure(error, profile: server.profile, token: server.token)
            }
            guard let matomoError = error as? MatomoError else {
                tryAgainLater(failure)
                return .halt
            }
            // A 401 about one site (no access to it, a proxy, a plugin) says nothing about the other sites.
            if ofAllSites ? matomoError.isAuthenticationFailure : matomoError.refusesTokenForEveryReport {
                // A refused token stays refused: stop instead of asking every 30 seconds.
                stop(failure.message())
                return .halt
            }
            switch matomoError {
            case .missingCredentials, .insecureTransportBlocked:
                stop(failure.message())
                return .halt
            case .networkError:
                tryAgainLater(failure)
                return .halt
            case let .httpError(statusCode, _) where statusCode >= 500 || statusCode == 408 || statusCode == 429:
                tryAgainLater(failure)
                return .halt
            default:
                return BreakdownCatalog.isUnavailable(error) ? .unavailable(failure) : .failed(failure)
            }
        }
    }

    private func stop(_ message: String) {
        status = .stopped(message)
    }

    /// What tells one failure from another: the error as it is, but not what differs with every answer: the wording
    /// of an answer that can't be read, the page that comes with an HTTP status, the detail of a lost connection.
    private static func kind(of error: any Error) -> String {
        switch error as? MatomoError {
        case .decodingError?:
            return "decodingError"
        case let .httpError(statusCode, _)?:
            return "httpError \(statusCode)"
        case .networkError?:
            return "networkError"
        case let matomoError?:
            return String(describing: matomoError)
        case nil:
            let error = error as NSError
            return "\(error.domain) \(error.code)"
        }
    }

    /// The server can't be reached: it is asked again in 30 seconds, and not for everything that is due at once.
    private func tryAgainLater(_ failure: Failure) {
        retryAt = nowProvider().addingTimeInterval(TimeInterval(WallRotation.liveRefreshSeconds))
        showFailure(failure)
    }

    /// Says why there are no sites to show, while there are none: always the failure of the last try. Its text is
    /// made, and with it noted for the diagnostics, once for each kind of failure, not at every try that fails.
    private func showFailure(_ failure: Failure) {
        guard current == nil else {
            return
        }
        if case .failed = status, shownFailure == failure.kind {
            return
        }
        if failureTexts[failure.kind] == nil {
            // A server that words every failure anew must not fill the memory of a wall that waits for days.
            if failureTexts.count >= Self.failureKindLimit {
                failureTexts.removeAll()
            }
            failureTexts[failure.kind] = failure.message()
        }
        shownFailure = failure.kind
        status = .failed(failureTexts[failure.kind] ?? "")
    }

    // MARK: - The sites

    /// Today's visits of all sites, and yesterday's: one request for the whole wall. Returns `false` when nothing
    /// more should be asked in this step.
    private func refreshSites(_ server: Server, now: Date) async -> Bool {
        let before = summaryAskedAt
        summaryAskedAt = now
        let outcome = await ask(server, ofAllSites: true) {
            try await $0.sitesOverview(profile: server.profile, token: server.token, period: "day", date: "today")
        }
        switch outcome {
        case let .answer(all) where all.isEmpty && confirmSitesAt != nil:
            // No site at all, while the token is in doubt: that is a refusal, too.
            return refuseSites(Failure(kind: "no sites") { String(localized: "This server lists no sites.") }, now: now)
        case let .answer(all):
            sitesRefusals = 0
            confirmSitesAt = nil
            show(all, now: now)
        case .halt:
            summaryAskedAt = before
            return false
        case let .unavailable(failure):
            return refuseSites(failure, now: now)
        case let .failed(failure):
            // An answer that can't be read is no refusal. Asked again in five minutes; what is on screen stays. While
            // the token is in doubt it settles nothing: asked again in 30 seconds, and no site until then.
            sitesRefusals = 0
            if confirmSitesAt != nil {
                confirmSitesAt = now.addingTimeInterval(TimeInterval(WallRotation.liveRefreshSeconds))
            }
            showFailure(failure)
        }
        return current != nil
    }

    /// The server refused the list of sites. As on the dashboard: Matomo 4 answers a refused token like a missing
    /// permission, in the server's language. Before any site shows, that stops the wall: without the list nothing
    /// else is worth asking. While sites show, one refusal may pass (a firewall, Matomo restarting): the sites stay,
    /// nothing is asked about them, and the list is asked for again in 30 seconds. The second in a row stops the
    /// wall, so that a refused wall neither asks on nor holds the screen for ever. Always returns `false`: nothing
    /// more is asked in this step.
    private func refuseSites(_ failure: Failure, now: Date) -> Bool {
        sitesRefusals += 1
        if current == nil || sitesRefusals >= Self.sitesRefusalLimit {
            stop(failure.message())
        } else {
            confirmSitesAt = now.addingTimeInterval(TimeInterval(WallRotation.liveRefreshSeconds))
        }
        return false
    }

    /// A site's "no" to one report may be the server's "no" to the token: the list of sites, which tells the two
    /// apart, is asked for at the next look, and no site is asked about until it answers. Always returns `false`:
    /// nothing more is asked in this step.
    private func doubtToken(now: Date) -> Bool {
        confirmSitesAt = now
        return false
    }

    private func show(_ all: [SiteOverviewItem], now: Date) {
        let siteIDs = WallRotation.sites(
            all: all, favourites: appState.sitePreferences(of: profileID).favourites, settings: settings
        ).map(\.id)
        guard !siteIDs.isEmpty else {
            // An empty list proves nothing while sites show. It is no failure of the server: nothing is noted.
            showFailure(Failure(kind: "no sites") { String(localized: "This server lists no sites.") })
            return
        }
        // A site the server no longer lists keeps its last row until its turns are over.
        for item in all {
            items[item.id] = item
        }
        summaryAt = nowProvider()
        guard let current else {
            self.current = Rotation(siteIDs: siteIDs, startedAt: now)
            return
        }
        if siteIDs == current.siteIDs {
            next = nil
        } else if next?.siteIDs != siteIDs {
            next = Rotation(siteIDs: siteIDs, startedAt: Self.nextStart(of: current, after: now))
        }
    }

    /// When the rotation next starts with its first site, after `now`.
    private static func nextStart(of rotation: Rotation, after now: Date) -> Date {
        let round = TimeInterval(WallRotation.pageSeconds * max(1, rotation.siteIDs.count))
        let rounds = (max(0, now.timeIntervalSince(rotation.startedAt)) / round).rounded(.down) + 1
        return rotation.startedAt.addingTimeInterval(rounds * round)
    }

    /// Makes the waiting sites the ones that take turns, once their time has come, and forgets the others.
    private func startNextRotation(now: Date) {
        guard let next, now >= next.startedAt else {
            return
        }
        current = next
        self.next = nil
        let shown = Set(next.siteIDs)
        items = items.filter { shown.contains($0.key) }
        boards = boards.filter { shown.contains($0.key) }
    }

    // MARK: - One site

    /// The hours and pages of a site when they are five minutes old, and its live visitors when they are 30 seconds
    /// old. Returns `false` when nothing more should be asked in this step: the server can't be reached, or it said
    /// "no" to a report, which is kept for that report, and the list of sites is to say what the "no" was about.
    private func refresh(siteID: Int, _ server: Server, now: Date) async -> Bool {
        let board = boards[siteID] ?? Board()
        if isDue(board.detailAskedAt, every: WallRotation.summaryRefreshSeconds, now: now) {
            boards[siteID, default: Board()].detailAskedAt = now
            guard await refreshHours(siteID: siteID, server, now: now), await refreshPages(siteID: siteID, server, now: now) else {
                boards[siteID]?.detailAskedAt = board.detailAskedAt
                return false
            }
        }
        if !remembers(board.liveRefusedAt, now: now), isDue(board.liveAskedAt, every: WallRotation.liveRefreshSeconds, now: now) {
            boards[siteID, default: Board()].liveAskedAt = now
            guard await refreshLive(siteID: siteID, server, now: now) else {
                boards[siteID]?.liveAskedAt = board.liveAskedAt
                return false
            }
        }
        return true
    }

    private func refreshHours(siteID: Int, _ server: Server, now: Date) async -> Bool {
        guard !remembers(boards[siteID]?.noHoursAt, now: now) else {
            return true
        }
        let outcome = await ask(server) {
            try await $0.todayByHour(profile: server.profile, token: server.token, siteID: siteID)
        }
        switch outcome {
        case let .answer(rows):
            boards[siteID]?.hours = rows.filter { (0..<HourlyHeatmap.hourCount).contains($0.hour) }
            boards[siteID]?.noHoursAt = nil
        case .unavailable:
            // This server has no such report: the site shows without its hours.
            boards[siteID]?.hours = nil
            boards[siteID]?.noHoursAt = now
            return doubtToken(now: now)
        case .failed:
            break
        case .halt:
            return false
        }
        return true
    }

    private func refreshPages(siteID: Int, _ server: Server, now: Date) async -> Bool {
        guard !remembers(boards[siteID]?.noPagesAt, now: now) else {
            return true
        }
        let outcome = await ask(server) {
            try await $0.topPages(
                profile: server.profile, token: server.token, siteID: siteID, period: "day", date: "today", limit: Self.pageLimit
            )
        }
        switch outcome {
        case let .answer(rows):
            boards[siteID]?.pages = Array(rows.filter { !$0.isSummaryRow }.prefix(Self.pageLimit))
            boards[siteID]?.noPagesAt = nil
        case .unavailable:
            boards[siteID]?.pages = []
            boards[siteID]?.noPagesAt = now
            return doubtToken(now: now)
        case .failed:
            break
        case .halt:
            return false
        }
        return true
    }

    /// `Live.getCounters` for the last 30 minutes: one number, nothing about a visit. A server that refuses is not
    /// asked again for this site for half an hour; its large number is today's visits until it answers. An answer
    /// that can't be read is no refusal: the last number stays and gets its time, and the next answer may be good.
    private func refreshLive(siteID: Int, _ server: Server, now: Date) async -> Bool {
        let outcome = await ask(server) {
            try await $0.liveCounters(profile: server.profile, token: server.token, siteID: siteID, lastMinutes: 30)
        }
        switch outcome {
        case let .answer(counters):
            boards[siteID]?.live = counters.activeVisitors
            boards[siteID]?.liveAt = nowProvider()
            boards[siteID]?.liveRefusedAt = nil
        case .unavailable:
            boards[siteID]?.live = nil
            boards[siteID]?.liveAt = nil
            boards[siteID]?.liveRefusedAt = now
            return doubtToken(now: now)
        case .failed:
            break
        case .halt:
            return false
        }
        return true
    }

    // MARK: - Demo Mode

    /// The demo's sites with fixed numbers, made anew every five minutes so that the hours follow the clock. Nothing
    /// is asked.
    private func showDemo(now: Date) {
        guard isDue(summaryAskedAt, every: WallRotation.summaryRefreshSeconds, now: now) else {
            return
        }
        summaryAskedAt = now
        show(DemoDataProvider.overviewSnapshot(period: .today, now: now).sites, now: now)
        for siteID in Set((current?.siteIDs ?? []) + (next?.siteIDs ?? [])) {
            let pages = DemoDataProvider.dashboardSnapshot(siteID: siteID, range: .preset(.today), now: now).topPages
            boards[siteID] = Board(
                live: DemoDataProvider.liveVisitors(siteID: siteID), liveAt: now,
                hours: DemoDataProvider.todayByHour(siteID: siteID, now: now, calendar: calendar),
                pages: Array(pages.filter { !$0.isSummaryRow }.prefix(Self.pageLimit))
            )
        }
    }
}
