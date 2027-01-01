import Foundation
import Observation
import UjelangCore

/// The visits log of one site for the dashboard's range and segment, 25 visits at a time.
///
/// Visits contain personal data (IP address, visitor ID, user ID). They live in this object only: nothing
/// is cached, exported or passed on, `ScreenModels` calls `clear()` to drop them when the screen closes, and failures reach the
/// screen and the diagnostics only through `VisitLogPrivacy`.
@MainActor
@Observable
final class VisitorLogViewModel {
    enum Status: Equatable {
        case idle
        case loading
        case loaded
        /// The server answered but cannot serve the log (Live plugin or visits log off, no permission).
        case unavailable
        case failed(String)
    }

    static let pageSize = 25

    let appState: AppState
    let screenLoad = ScreenLoad()
    let profileID: UUID
    let site: MatomoSite
    let range: DashboardRange
    /// The dashboard's segment; `nil` for all visits.
    let segment: String?

    private(set) var entries: [VisitLogEntry] = []
    private(set) var status: Status = .idle
    /// Limits the log to one visitor. Never leaves this screen: it is not the dashboard's segment.
    private(set) var filter: VisitLogFilter?
    private(set) var isLoadingMore = false
    /// `true` while the server's last page was full.
    private(set) var canLoadMore = false
    private(set) var loadMoreError: String?
    /// The visits whose rows show their details.
    private(set) var expandedVisits: Set<String> = []
    private var selectedVisitID: String?

    @ObservationIgnored
    private let nowProvider: @Sendable () -> Date
    /// Visits the server has sent so far, including repeated and unreadable ones: the next page's offset.
    @ObservationIgnored
    private var serverOffset = 0
    /// What `status` was before the running load; a cancelled load goes back to it.
    @ObservationIgnored
    private var statusBeforeLoad: Status = .idle
    /// Raised by everything that makes a running request's answer obsolete.
    @ObservationIgnored
    private var generation: UInt = 0
    @ObservationIgnored
    private var isClosed = false
    /// The one request in flight.
    @ObservationIgnored
    private var request: Task<VisitLogPage, Error>?

    init(
        appState: AppState,
        profileID: UUID,
        site: MatomoSite,
        range: DashboardRange,
        segment: String? = nil,
        nowProvider: @escaping @Sendable () -> Date = Date.init
    ) {
        self.appState = appState
        self.profileID = profileID
        self.site = site
        self.range = range
        self.segment = (segment?.isEmpty ?? true) ? nil : segment
        self.nowProvider = nowProvider
    }

    var now: Date { nowProvider() }

    private var isDemoProfile: Bool {
        profileID == DemoDataProvider.demoProfileID || appState.isDemoMode
    }

    /// The visit next to the list, in a layout with two halves: the one chosen there or expanded last. Only here:
    /// never in the navigation path, a file or the diagnostics.
    var selectedVisit: VisitLogEntry? {
        entries.first { $0.id == selectedVisitID }
    }

    /// A tap on a row of the list that shows the details in the row itself.
    func toggle(_ visit: String) {
        if expandedVisits.remove(visit) == nil {
            expandedVisits.insert(visit)
            selectedVisitID = visit
        } else if selectedVisitID == visit {
            selectedVisitID = nil
        }
    }

    /// A tap on a row of the list with the details next to it. Without that half it is the one expanded row.
    func select(_ visit: String) {
        expandedVisits = [visit]
        selectedVisitID = visit
    }

    /// Shows one visitor's visits, or everyone's again with `nil`. The caller loads afterwards.
    func show(only filter: VisitLogFilter?) {
        reset()
        self.filter = filter
    }

    /// Called when the screen appears, also after it was closed.
    func open() {
        isClosed = false
    }

    /// Drops every visit and the filter, and loads nothing more; called when the screen closes.
    func clear() {
        isClosed = true
        reset()
        filter = nil
        expandedVisits = []
        selectedVisitID = nil
    }

    private func reset() {
        abandonRequest()
        entries = []
        status = .idle
        canLoadMore = false
        loadMoreError = nil
        serverOffset = 0
    }

    private func abandonRequest() {
        generation &+= 1
        request?.cancel()
        request = nil
        isLoadingMore = false
    }

    /// Loads the first page. Replaces any request still running, `loadMore` included; the visits on screen
    /// stay until the answer is there. Does nothing once the screen is closed: a refresh may still have been
    /// waiting for its turn.
    func load() async {
        guard !isClosed else {
            return
        }
        abandonRequest()
        loadMoreError = nil
        if isDemoProfile {
            let visits = demoVisits
            entries = Array(visits.prefix(Self.pageSize))
            serverOffset = entries.count
            canLoadMore = visits.count > serverOffset
            status = .loaded
            return
        }
        let generation = generation
        // A load that replaces a running one keeps what that one had noted.
        if status != .loading {
            statusBeforeLoad = status
        }
        status = .loading
        do {
            let page = try await fetchPage(offset: 0)
            guard generation == self.generation else {
                return
            }
            entries = []
            append(page.entries)
            serverOffset = page.serverCount
            canLoadMore = page.serverCount >= Self.pageSize
            status = .loaded
        } catch {
            guard generation == self.generation else {
                return
            }
            if error is CancellationError || Task.isCancelled {
                status = statusBeforeLoad
            } else if BreakdownCatalog.isUnavailable(error) {
                entries = []
                canLoadMore = false
                status = .unavailable
            } else {
                status = .failed(failureMessage(error))
            }
        }
    }

    /// Appends the next page. Does nothing while a request runs or when the last page was short.
    func loadMore() async {
        guard canLoadMore, !isLoadingMore, status != .loading else {
            return
        }
        loadMoreError = nil
        if isDemoProfile {
            let visits = demoVisits
            append(Array(visits.dropFirst(serverOffset).prefix(Self.pageSize)))
            serverOffset = min(visits.count, serverOffset + Self.pageSize)
            canLoadMore = visits.count > serverOffset
            return
        }
        let generation = generation
        isLoadingMore = true
        do {
            let page = try await fetchPage(offset: serverOffset)
            guard generation == self.generation else {
                return
            }
            append(page.entries)
            serverOffset += page.serverCount
            canLoadMore = page.serverCount >= Self.pageSize
            isLoadingMore = false
            // An earlier refresh may have failed; its message is outdated now.
            status = .loaded
        } catch {
            guard generation == self.generation else {
                return
            }
            isLoadingMore = false
            if error is CancellationError || Task.isCancelled {
                return
            }
            loadMoreError = BreakdownCatalog.isUnavailable(error)
                ? String(localized: "Not Available on This Server")
                : failureMessage(error)
        }
    }

    /// New visits push older ones down while the log is read, so a page can repeat visits already shown.
    private func append(_ visits: [VisitLogEntry]) {
        var known = Set(entries.map(\.id))
        entries += visits.filter { known.insert($0.id).inserted }
    }

    private var demoVisits: [VisitLogEntry] {
        let visits = DemoDataProvider.visitLog(siteID: site.id, range: range, segment: segment, now: nowProvider())
        guard let filter else {
            return visits
        }
        return visits.filter { $0.visitorID == filter.visitorID }
    }

    private func fetchPage(offset: Int) async throws -> VisitLogPage {
        guard let profile = appState.profiles.first(where: { $0.id == profileID }) else {
            throw VisitorLogError.profileNotFound
        }
        guard let token = storedToken(for: profile) else {
            throw MatomoError.missingCredentials
        }
        let appState = appState
        let query = range.summaryQuery
        let siteID = site.id
        let segment = filter?.segment(combinedWith: segment) ?? segment
        let task = Task {
            try await appState.ask(profile, token: token) {
                try await $0.visitLogPage(
                    profile: profile, token: token, siteID: siteID, period: query.period, date: query.date,
                    segment: segment, limit: Self.pageSize, offset: offset
                )
            }
        }
        request = task
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func storedToken(for profile: ServerProfile) -> String? {
        let token = (try? appState.tokenStore.loadToken(for: profile))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return token?.isEmpty == false ? token : nil
    }

    /// Records the failure for the diagnostics and returns the text to show, both without any server text.
    /// The client drops it already; doing it here too keeps the screen safe if that ever changes.
    private func failureMessage(_ error: Error) -> String {
        guard let error = error as? MatomoError,
              let profile = appState.profiles.first(where: { $0.id == profileID })
        else {
            return String(localized: "Server profile not found.")
        }
        let clean = VisitLogPrivacy.sanitized(error)
        let message = appState.recordRedactedFailure(clean, profile: profile, token: storedToken(for: profile))
        return clean.refusesTokenForEveryReport
            ? String(localized: "The server refused the access token. Check the server settings.")
            : message
    }
}

private enum VisitorLogError: Error {
    case profileNotFound
}
