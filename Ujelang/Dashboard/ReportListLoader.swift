import Foundation
import UjelangCore

/// The reports a site's server describes (`API.getReportMetadata`), for everything on the dashboard that needs
/// them: asked for once per site and day, also when two cards ask at the same moment.
@MainActor
final class ReportListLoader {
    enum Answer {
        case current([ReportMetadata])
        /// An older copy, used because asking the server failed.
        case fallback([ReportMetadata])
    }

    private struct Key: Hashable {
        let profile: ServerProfile
        let token: String
        let siteID: Int
    }

    private let snapshotCache: SnapshotCache
    private let apiClient: MatomoAPIClient
    private var requests: [Key: Task<[ReportMetadata]?, Never>] = [:]

    init(snapshotCache: SnapshotCache, apiClient: MatomoAPIClient) {
        self.snapshotCache = snapshotCache
        self.apiClient = apiClient
    }

    /// The cached list for 24 hours unless `forceRefresh`, then a new one; the cached copy, whatever its age, when
    /// asking failed. `nil` when there is nothing to show, or the server was edited or deleted in the meantime. A
    /// cancelled caller starts no request.
    /// - Parameter isCurrent: whether the server is still set up as it was asked, token included.
    func reports(
        profile: ServerProfile, token: String, siteID: Int, forceRefresh: Bool, now: @escaping @Sendable () -> Date,
        isCurrent: @escaping @MainActor () -> Bool
    ) async -> Answer? {
        if !forceRefresh, let cached = snapshotCache.loadReportMetadata(profileID: profile.id, siteID: siteID, now: now()) {
            return .current(cached.reports)
        }
        let key = Key(profile: profile, token: token, siteID: siteID)
        if requests[key] == nil, Task.isCancelled {
            return nil
        }
        let request = requests[key] ?? Task {
            // A task of its own: whoever asked first may be gone before the others have their answer.
            defer { requests[key] = nil }
            let reports: [ReportMetadata]
            do {
                reports = try await apiClient.reportMetadata(profile: profile, token: token, siteID: siteID)
            } catch {
                if isCurrent() { snapshotCache.noteTokenRefusal(error, for: profile.id) }
                return nil
            }
            // An empty list is no answer worth keeping for a day.
            if !reports.isEmpty, isCurrent() {
                try? snapshotCache.saveReportMetadata(
                    ReportMetadataSnapshot(reports: reports, fetchedAt: now()), profileID: profile.id, siteID: siteID
                )
            }
            return reports
        }
        requests[key] = request
        let reports = await request.value
        guard isCurrent() else {
            return nil
        }
        if let reports {
            return .current(reports)
        }
        return snapshotCache.loadStaleReportMetadata(profileID: profile.id, siteID: siteID).map { .fallback($0.reports) }
    }
}
