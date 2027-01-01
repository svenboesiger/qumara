import Foundation
import Observation
import UjelangCore

/// The goals screen: one `Goals.get` per goal, loaded when the screen opens, at most four at a time.
@MainActor
@Observable
final class GoalsViewModel {
    static let maxConcurrentRequests = 4

    let appState: AppState
    let screenLoad = ScreenLoad()
    let profileID: UUID
    let site: MatomoSite
    let snapshot: GoalsSnapshot

    private(set) var summaries: [Int: GoalSummary] = [:]
    private(set) var failedGoalIDs: Set<Int> = []
    private(set) var isLoading = false
    /// Shown above the goals when the server has no token here (yet).
    private(set) var message: String?

    @ObservationIgnored
    private let nowProvider: @Sendable () -> Date

    init(appState: AppState, profileID: UUID, site: MatomoSite, snapshot: GoalsSnapshot, nowProvider: @escaping @Sendable () -> Date = Date.init) {
        self.appState = appState
        self.profileID = profileID
        self.site = site
        self.snapshot = snapshot
        self.nowProvider = nowProvider
    }

    var goals: [MatomoGoal] { snapshot.goals }

    func load() async {
        let range = snapshot.range
        if profileID == DemoDataProvider.demoProfileID || appState.isDemoMode {
            for goal in goals {
                summaries[goal.id] = DemoDataProvider.goalSummary(
                    siteID: site.id, goalID: goal.id, range: range, segment: snapshot.segment, now: nowProvider()
                )
            }
            return
        }
        guard let profile = appState.profiles.first(where: { $0.id == profileID }) else {
            failedGoalIDs = Set(goals.map(\.id))
            return
        }
        guard let token = (try? appState.tokenStore.loadToken(for: profile))?
            .trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty
        else {
            message = appState.missingTokenMessage(for: profile)
            failedGoalIDs = Set(goals.map(\.id))
            return
        }

        message = nil
        isLoading = true
        failedGoalIDs = []
        let appState = appState
        let siteID = site.id
        let query = range.summaryQuery
        let pending = goals.map(\.id)
        let segment = snapshot.segment

        await withTaskGroup(of: (Int, Result<GoalSummary, any Error>).self) { group in
            var waiting = pending[...]
            func addNext() {
                guard let goalID = waiting.popFirst() else {
                    return
                }
                group.addTask {
                    do {
                        return (goalID, .success(try await appState.ask(profile, token: token) {
                            try await $0.goalSummary(
                                profile: profile, token: token, siteID: siteID,
                                period: query.period, date: query.date, goalID: goalID, segment: segment
                            )
                        }))
                    } catch {
                        return (goalID, .failure(error))
                    }
                }
            }
            // After a refusal one request finds out whether the token works again.
            for _ in 0..<(appState.snapshotCache.hasTokenRefusal(for: profileID) ? 1 : Self.maxConcurrentRequests) {
                addNext()
            }
            var refusals = 0
            for await (goalID, result) in group {
                switch result {
                case let .success(summary):
                    summaries[goalID] = summary
                    refusals = 0
                case let .failure(error):
                    guard !Task.isCancelled else { break }
                    failedGoalIDs.insert(goalID)
                    // Matomo locks an address after 20 refused requests, and a site can have more goals than that. One
                    // goal may be gone; Matomo 4 answers a refused token like that, too, but for every goal. An edited
                    // server (`CancellationError`) has nothing more to say here.
                    refusals += BreakdownCatalog.isUnavailable(error) ? 1 : 0
                    if error is CancellationError || (error as? MatomoError)?.refusesTokenForEveryReport == true
                        || refusals >= Self.maxConcurrentRequests {
                        failedGoalIDs.formUnion(waiting)
                        waiting = []
                    }
                }
                addNext()
            }
        }
        isLoading = false
    }
}
