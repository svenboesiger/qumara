import Foundation
import UjelangCore

/// What the model's tools may read: reports of the dashboard's own site, range and segment, as short texts.
protocol StatsLookup: Sendable {
    /// The top rows of one report of `AssistantPrompts.lookupReportIDs`, as "1. /pricing: 312" lines.
    func topRows(reportID: String, limit: Int) async throws -> String
    /// "2026-12-18: 412" lines from the points of the dashboard's trend chart: days, weeks or months, and often
    /// more of them than the period on screen.
    func dailyVisits() async -> String
}

/// The lookup of one dashboard. A report comes from the cache when it holds it for the range and segment and is less
/// than an hour old, otherwise from the server (and then into the cache, like the report's own screen); in Demo Mode
/// from the sample data. An older copy is never an answer: its figures would pass as this period's.
struct DashboardStatsLookup: StatsLookup {
    static let unknownReport = "Unknown report."
    static let notAvailable = "Not available on this server."
    /// The server could not be reached.
    static let notAvailableNow = "Not available right now."
    static let noRows = "No data for this period."
    /// How old a cached report may be.
    static let maximumCacheAge: TimeInterval = 60 * 60

    let appState: AppState
    let profileID: UUID
    let site: MatomoSite
    let range: DashboardRange
    /// Segment definition the dashboard is filtered by; `nil` for all visits.
    let segment: String?
    /// The chart points of the dashboard's snapshot.
    let chartPoints: [SparklinePoint]
    private let nowProvider: @Sendable () -> Date

    init(
        appState: AppState,
        profileID: UUID,
        site: MatomoSite,
        range: DashboardRange,
        segment: String?,
        chartPoints: [SparklinePoint],
        nowProvider: @escaping @Sendable () -> Date = Date.init
    ) {
        self.appState = appState
        self.profileID = profileID
        self.site = site
        self.range = range
        self.segment = (segment?.isEmpty ?? true) ? nil : segment
        self.chartPoints = chartPoints
        self.nowProvider = nowProvider
    }

    /// Throws what the request threw, unless the server only can't serve this report or can't be reached.
    func topRows(reportID: String, limit: Int) async throws -> String {
        guard AssistantPrompts.lookupReportIDs.contains(reportID), let descriptor = BreakdownCatalog.descriptor(id: reportID) else {
            return Self.unknownReport
        }
        let rows: [RankedRow]
        do {
            rows = try await self.rows(of: descriptor)
        } catch where BreakdownCatalog.isUnavailable(error) {
            return Self.notAvailable
        } catch MatomoError.networkError {
            return Self.notAvailableNow
        }
        let text = AssistantPrompts.lookupText(rows: rows, limit: limit)
        return text.isEmpty ? Self.noRows : text
    }

    func dailyVisits() async -> String {
        let text = AssistantPrompts.dailyVisitsText(points: chartPoints)
        return text.isEmpty ? Self.noRows : text
    }

    @MainActor
    private func rows(of descriptor: BreakdownDescriptor) async throws -> [RankedRow] {
        if profileID == DemoDataProvider.demoProfileID || appState.isDemoMode {
            return DemoDataProvider.breakdownRows(
                descriptorID: descriptor.id, siteID: site.id, range: range, segment: segment, now: nowProvider()
            )
        }
        let cache = appState.snapshotCache
        if let cached = cache.loadBreakdown(
            profileID: profileID, siteID: site.id, range: range, descriptorID: descriptor.id, segment: segment
        ), nowProvider().timeIntervalSince(cached.fetchedAt) < Self.maximumCacheAge {
            return cached.rows
        }
        guard let profile = appState.profiles.first(where: { $0.id == profileID }) else {
            throw MatomoError.missingCredentials
        }
        let token = (try? appState.tokenStore.loadToken(for: profile))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !token.isEmpty else {
            throw MatomoError.missingCredentials
        }
        let query = range.summaryQuery
        let fresh = try await appState.ask(profile, token: token) { [site, segment] in
            try await $0.breakdown(
                descriptor, profile: profile, token: token, siteID: site.id,
                period: query.period, date: query.date, segment: segment
            )
        }
        try Task.checkCancellation()
        try? cache.saveBreakdown(BreakdownSnapshot(
            profileID: profileID, siteID: site.id, range: range, descriptorID: descriptor.id, rows: fresh,
            fetchedAt: nowProvider(), segment: segment
        ))
        return fresh
    }
}
