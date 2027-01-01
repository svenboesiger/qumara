import Foundation
import Observation
import UjelangCore

/// The dashboard's "What changed" card: the pages, websites and countries that gained or lost the most
/// against the window before, for one site, range and segment. Each report is asked for twice (this window and
/// the one it is compared with) and compared on the device. Failures are silent.
@MainActor
@Observable
final class MoversViewModel {
    /// Rows asked for per report. A label beyond them has an unknown value and never shows as a mover.
    static let rowLimit = 100
    /// How long a complete answer is reused before the server is asked again.
    static let freshness: TimeInterval = 5 * 60

    /// One report with at least one mover.
    struct Section: Identifiable {
        let descriptor: BreakdownDescriptor
        let movers: MoversSnapshot.Section
        var id: String { descriptor.id }
        var allRows: [Mover] { movers.risers + movers.fallers }
        /// The collapsed card: the top riser and the top faller, or the top two when there is only one kind.
        var previewRows: [Mover] {
            movers.risers.isEmpty || movers.fallers.isEmpty
                ? Array(allRows.prefix(2))
                : [movers.risers[0], movers.fallers[0]]
        }
    }

    let appState: AppState
    let profileID: UUID
    let site: MatomoSite
    let range: DashboardRange
    /// Segment definition the numbers are filtered by; `nil` for all visits.
    let segment: String?

    private(set) var snapshot: MoversSnapshot?

    private enum Outcome {
        case loaded(MoversSnapshot.Section)
        /// The server answered but cannot serve the report.
        case refused
        case failed
    }

    @ObservationIgnored
    private let nowProvider: @Sendable () -> Date
    @ObservationIgnored
    private var loadGeneration: UInt = 0
    /// The newest load whose answer is on screen.
    @ObservationIgnored
    private var answeredGeneration: UInt = 0

    /// Shows the cached card at once; `load()` asks the server.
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
        if !isDemoProfile {
            snapshot = appState.snapshotCache.loadMovers(profileID: profileID, siteID: site.id, range: range, segment: segment)
        }
    }

    private var isDemoProfile: Bool {
        profileID == DemoDataProvider.demoProfileID || appState.isDemoMode
    }

    /// Reports in which something moved enough, in display order.
    var sections: [Section] {
        MoversSnapshot.reportIDs.compactMap { id in
            guard let movers = snapshot?.sections[id], !movers.isEmpty,
                  let descriptor = BreakdownCatalog.descriptor(id: id)
            else {
                return nil
            }
            return Section(descriptor: descriptor, movers: movers)
        }
    }

    /// Every report was answered less than five minutes ago, today (a clock set back counts as old).
    private var isFresh: Bool {
        guard let snapshot, snapshot.isPartial != true else {
            return false
        }
        let now = nowProvider()
        return (0..<Self.freshness).contains(now.timeIntervalSince(snapshot.fetchedAt))
            && Calendar.current.isDate(snapshot.fetchedAt, inSameDayAs: now)
    }

    /// - Parameter forceRefresh: asks the server even when the numbers are fresh.
    func load(forceRefresh: Bool = false) async {
        guard !Task.isCancelled, let baseline = range.moversBaselineQuery else {
            return
        }
        loadGeneration &+= 1
        let generation = loadGeneration
        if isDemoProfile {
            snapshot = DemoDataProvider.movers(siteID: site.id, range: range, segment: segment, now: nowProvider())
            return
        }
        guard forceRefresh || !isFresh else {
            return
        }
        guard let profile = appState.profiles.first(where: { $0.id == profileID }),
              let token = (try? appState.tokenStore.loadToken(for: profile))?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty
        else {
            return
        }

        let outcomes = await fetch(baseline: baseline, profile: profile, token: token)
        // The newest usable answer wins, whatever order they arrive in. A server edited in the meantime has other
        // numbers, a deleted one took its files with it.
        guard !Task.isCancelled, generation > answeredGeneration, appState.isUnchanged(profile, token: token) else {
            return
        }
        var loaded: [String: MoversSnapshot.Section] = [:]
        var refused: Set<String> = []
        var hasFailure = false
        for (id, outcome) in outcomes {
            switch outcome {
            case let .loaded(section): loaded[id] = section
            case .refused: refused.insert(id)
            case .failed: hasFailure = true
            }
        }
        if !loaded.isEmpty {
            // A report that failed is left out, so numbers of different ages never stand side by side.
            show(loaded, fetchedAt: nowProvider(), isPartial: hasFailure)
        } else if !refused.isEmpty {
            // With a failure, sections of the last good load remain and keep their age.
            show(
                (snapshot?.sections ?? [:]).filter { !refused.contains($0.key) },
                fetchedAt: (hasFailure ? snapshot?.fetchedAt : nil) ?? nowProvider(),
                isPartial: hasFailure
            )
        } else {
            // Offline: no answer at all, so what is on screen stays.
            return
        }
        answeredGeneration = generation
    }

    private func show(_ sections: [String: MoversSnapshot.Section], fetchedAt: Date, isPartial: Bool) {
        let fresh = MoversSnapshot(
            profileID: profileID, siteID: site.id, range: range, segment: segment, sections: sections, fetchedAt: fetchedAt,
            isPartial: isPartial
        )
        snapshot = fresh
        try? appState.snapshotCache.saveMovers(fresh)
    }

    /// One outcome per report; a failing report never affects the others.
    private func fetch(
        baseline: (period: String, date: String, isDoubled: Bool), profile: ServerProfile, token: String
    ) async -> [String: Outcome] {
        let appState = appState
        let siteID = site.id
        let query = range.summaryQuery
        let segment = segment
        let limit = Self.rowLimit
        return await withTaskGroup(of: (String, Outcome).self) { group in
            for descriptor in MoversSnapshot.reportIDs.compactMap(BreakdownCatalog.descriptor(id:)) {
                group.addTask {
                    do {
                        let (currentRows, baselineRows) = try await appState.ask(profile, token: token) { client in
                            async let current = client.breakdown(
                                descriptor, profile: profile, token: token, siteID: siteID,
                                period: query.period, date: query.date, segment: segment, limit: limit
                            )
                            async let before = client.breakdown(
                                descriptor, profile: profile, token: token, siteID: siteID,
                                period: baseline.period, date: baseline.date, segment: segment, limit: limit
                            )
                            return try await (current, before)
                        }
                        let movers = MoversCalculator.movers(
                            current: currentRows,
                            baseline: baseline.isDoubled ? .doubled(baselineRows) : .window(baselineRows),
                            rowLimit: limit
                        )
                        return (descriptor.id, .loaded(.init(risers: movers.risers, fallers: movers.fallers)))
                    } catch {
                        return (descriptor.id, BreakdownCatalog.isUnavailable(error) ? .refused : .failed)
                    }
                }
            }
            var outcomes: [String: Outcome] = [:]
            for await (id, outcome) in group {
                outcomes[id] = outcome
            }
            return outcomes
        }
    }
}
