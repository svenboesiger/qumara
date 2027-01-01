import Foundation

/// Atomic JSON cache for Matomo site lists, cross-site overviews, per-site dashboard snapshots
/// (written by the app only) and per-site widget snapshots (written by the widget extension only).
public struct SnapshotCache: Sendable {
    /// Bump when cached files change meaning; old directories are purged by `purgeLegacyDirectories()`.
    public static let schemaVersion = 2
    /// Directory names used by earlier schema versions.
    static let legacyDirectoryNames = ["snapshots"]

    private let containerURL: URL

    public init(containerURL: URL) {
        self.containerURL = containerURL
    }

    var snapshotsDirectoryURL: URL {
        containerURL.appendingPathComponent("snapshots-v\(Self.schemaVersion)", isDirectory: true)
    }

    /// Removes cache directories of earlier schema versions (v1 also holds hybrid `dashboard-*-today`
    /// files that shipped widgets wrote). Safe to call on every launch.
    public func purgeLegacyDirectories() {
        for name in Self.legacyDirectoryNames {
            let url = containerURL.appendingPathComponent(name, isDirectory: true)
            if FileManager.default.fileExists(atPath: url.path) {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    public func saveOverview(_ snapshot: OverviewSnapshot) throws {
        try writeJSON(
            snapshot,
            to: overviewURL(profileID: snapshot.profileID, period: snapshot.period)
        )
        // An empty list is no proof: Matomo may show it to anyone.
        if !snapshot.sites.isEmpty {
            clearTokenRefusal(for: snapshot.profileID)
        }
    }

    /// For the widgets and the background pass, which nobody watches: an empty answer is no proof that the sites are
    /// gone, so it doesn't replace known ones. The app, which shows the answer, stores it whatever it is. Returns
    /// whether the answer counts.
    @discardableResult
    func saveOverviewUnlessItLostAllSites(_ snapshot: OverviewSnapshot) -> Bool {
        if snapshot.sites.isEmpty,
           loadOverview(profileID: snapshot.profileID, period: snapshot.period)?.sites.isEmpty == false
        {
            return false
        }
        try? saveOverview(snapshot)
        return true
    }

    public func loadOverview(profileID: UUID, period: OverviewPeriod) -> OverviewSnapshot? {
        readJSON(OverviewSnapshot.self, from: overviewURL(profileID: profileID, period: period))
    }

    public func saveDashboard(_ snapshot: SiteDashboardSnapshot) throws {
        try writeJSON(
            snapshot,
            to: dashboardURL(
                profileID: snapshot.profileID,
                siteID: snapshot.siteID,
                cacheKey: snapshot.range.cacheKey + SegmentKey.suffix(for: snapshot.segment)
            )
        )
        clearRefusals(for: snapshot.profileID, siteID: snapshot.siteID)
    }

    /// Custom ranges share one slot per site: the file is used only when it holds exactly `range`.
    /// Each segment has its own files (`…-seg<hash>.json`); a file is used only for its own segment.
    public func loadDashboard(
        profileID: UUID,
        siteID: Int,
        range: DashboardRange,
        segment: String? = nil
    ) -> SiteDashboardSnapshot? {
        let snapshot = readJSON(
            SiteDashboardSnapshot.self,
            from: dashboardURL(profileID: profileID, siteID: siteID, cacheKey: range.cacheKey + SegmentKey.suffix(for: segment))
        )
        guard let snapshot, snapshot.range == range, snapshot.segment == normalized(segment) else {
            return nil
        }
        return snapshot
    }

    public func loadDashboard(
        profileID: UUID,
        siteID: Int,
        preset: DatePreset
    ) -> SiteDashboardSnapshot? {
        loadDashboard(profileID: profileID, siteID: siteID, range: .preset(preset))
    }

    public func saveGoals(_ snapshot: GoalsSnapshot) throws {
        try writeJSON(snapshot, to: goalsURL(
            profileID: snapshot.profileID,
            siteID: snapshot.siteID,
            cacheKey: snapshot.range.cacheKey + SegmentKey.suffix(for: snapshot.segment)
        ))
    }

    /// The cached goals card, only when it holds exactly `range` and `segment`.
    public func loadGoals(profileID: UUID, siteID: Int, range: DashboardRange, segment: String? = nil) -> GoalsSnapshot? {
        let snapshot = readJSON(GoalsSnapshot.self, from: goalsURL(
            profileID: profileID, siteID: siteID, cacheKey: range.cacheKey + SegmentKey.suffix(for: segment)
        ))
        guard let snapshot, snapshot.range == range, snapshot.segment == normalized(segment) else {
            return nil
        }
        return snapshot
    }

    /// Saves the shop's numbers. Product lists load one by one: those `snapshot` doesn't have stay in the file.
    /// - Parameter calendar: the site's (`MatomoSite.calendar`), whose midnight ends the day of the lists in the file.
    public func saveEcommerce(_ snapshot: EcommerceSnapshot, calendar: Calendar = .current) throws {
        let cached = loadEcommerce(
            profileID: snapshot.profileID, siteID: snapshot.siteID, range: snapshot.range, segment: snapshot.segment
        )
        try writeJSON(snapshot.keepingProducts(of: cached, calendar: calendar), to: ecommerceURL(
            profileID: snapshot.profileID,
            siteID: snapshot.siteID,
            cacheKey: snapshot.range.cacheKey + SegmentKey.suffix(for: snapshot.segment)
        ))
    }

    /// The cached ecommerce numbers, only when they are for exactly `range` and `segment`.
    public func loadEcommerce(
        profileID: UUID, siteID: Int, range: DashboardRange, segment: String? = nil
    ) -> EcommerceSnapshot? {
        let snapshot = readJSON(EcommerceSnapshot.self, from: ecommerceURL(
            profileID: profileID, siteID: siteID, cacheKey: range.cacheKey + SegmentKey.suffix(for: segment)
        ))
        guard let snapshot, snapshot.range == range, snapshot.segment == normalized(segment) else {
            return nil
        }
        return snapshot
    }

    public func saveMovers(_ snapshot: MoversSnapshot) throws {
        try writeJSON(snapshot, to: moversURL(
            profileID: snapshot.profileID,
            siteID: snapshot.siteID,
            cacheKey: snapshot.range.cacheKey + SegmentKey.suffix(for: snapshot.segment)
        ))
    }

    /// The cached "What changed" card, only when it holds exactly `range` and `segment`.
    public func loadMovers(profileID: UUID, siteID: Int, range: DashboardRange, segment: String? = nil) -> MoversSnapshot? {
        let snapshot = readJSON(MoversSnapshot.self, from: moversURL(
            profileID: profileID, siteID: siteID, cacheKey: range.cacheKey + SegmentKey.suffix(for: segment)
        ))
        guard let snapshot, snapshot.range == range, snapshot.segment == normalized(segment) else {
            return nil
        }
        return snapshot
    }

    /// Saves one lazily loaded report (`breakdown-<profile>-<site>-<range>-<report>.json`).
    public func saveBreakdown(_ snapshot: BreakdownSnapshot) throws {
        try writeJSON(snapshot, to: breakdownURL(
            profileID: snapshot.profileID,
            siteID: snapshot.siteID,
            cacheKey: snapshot.range.cacheKey + SegmentKey.suffix(for: snapshot.segment),
            descriptorID: snapshot.descriptorID
        ))
        clearRefusals(for: snapshot.profileID, siteID: snapshot.siteID)
    }

    /// The cached report, only when it holds exactly `range` and `descriptorID`.
    public func loadBreakdown(
        profileID: UUID,
        siteID: Int,
        range: DashboardRange,
        descriptorID: String,
        segment: String? = nil
    ) -> BreakdownSnapshot? {
        let snapshot = readJSON(BreakdownSnapshot.self, from: breakdownURL(
            profileID: profileID, siteID: siteID, cacheKey: range.cacheKey + SegmentKey.suffix(for: segment), descriptorID: descriptorID
        ))
        guard let snapshot, snapshot.range == range, snapshot.descriptorID == descriptorID,
              snapshot.segment == normalized(segment)
        else {
            return nil
        }
        return snapshot
    }

    /// How long a cached report list is reused.
    public static let reportMetadataLifetime: TimeInterval = 24 * 60 * 60

    public func saveReportMetadata(_ snapshot: ReportMetadataSnapshot, profileID: UUID, siteID: Int) throws {
        try writeJSON(snapshot, to: reportMetadataURL(profileID: profileID, siteID: siteID))
        clearRefusals(for: profileID, siteID: siteID)
    }

    /// The cached report list, only while it is younger than 24 hours at `now` (a list from the future,
    /// after a clock change, counts as expired).
    public func loadReportMetadata(profileID: UUID, siteID: Int, now: Date = Date()) -> ReportMetadataSnapshot? {
        guard let snapshot = loadStaleReportMetadata(profileID: profileID, siteID: siteID) else {
            return nil
        }
        let age = now.timeIntervalSince(snapshot.fetchedAt)
        return (0..<Self.reportMetadataLifetime).contains(age) ? snapshot : nil
    }

    /// The cached report list whatever its age: only a fallback for when asking the server again failed.
    public func loadStaleReportMetadata(profileID: UUID, siteID: Int) -> ReportMetadataSnapshot? {
        readJSON(ReportMetadataSnapshot.self, from: reportMetadataURL(profileID: profileID, siteID: siteID))
    }

    /// How long a cached "Best Times" grid is reused: it covers the last 28 complete days, whatever the range.
    public static let bestTimesLifetime: TimeInterval = 24 * 60 * 60

    /// Saves the "Best Times" grid (`besttimes-<profile>-<site>[-seg…].json`).
    public func saveBestTimes(_ heatmap: HourlyHeatmap, profileID: UUID, siteID: Int, segment: String? = nil) throws {
        try writeJSON(heatmap, to: bestTimesURL(profileID: profileID, siteID: siteID, segment: segment))
        clearRefusals(for: profileID, siteID: siteID)
    }

    /// The cached grid, only while it is younger than 24 hours at `now` (one from the future, after a clock change,
    /// counts as expired).
    public func loadBestTimes(profileID: UUID, siteID: Int, segment: String? = nil, now: Date = Date()) -> HourlyHeatmap? {
        guard let heatmap = loadStaleBestTimes(profileID: profileID, siteID: siteID, segment: segment) else {
            return nil
        }
        let age = now.timeIntervalSince(heatmap.fetchedAt)
        return (0..<Self.bestTimesLifetime).contains(age) ? heatmap : nil
    }

    /// The cached grid whatever its age: for the time a new one loads, and when asking the server failed.
    public func loadStaleBestTimes(profileID: UUID, siteID: Int, segment: String? = nil) -> HourlyHeatmap? {
        let heatmap = readJSON(HourlyHeatmap.self, from: bestTimesURL(profileID: profileID, siteID: siteID, segment: segment))
        return heatmap?.isWellFormed == true ? heatmap : nil
    }

    /// Removes the cached grid, for a server that no longer has the report.
    public func deleteBestTimes(profileID: UUID, siteID: Int, segment: String? = nil) {
        try? FileManager.default.removeItem(at: bestTimesURL(profileID: profileID, siteID: siteID, segment: segment))
    }

    /// How long a cached "Year in Review" is reused.
    public static let yearInReviewLifetime: TimeInterval = 24 * 60 * 60

    /// Saves one year of a site (`yearinreview-<profile>-<site>-<year>.json`).
    public func saveYearInReview(_ review: YearInReview, profileID: UUID) throws {
        try writeJSON(review, to: yearInReviewURL(profileID: profileID, siteID: review.siteID, year: review.year))
        clearRefusals(for: profileID, siteID: review.siteID)
    }

    /// The cached year, only while it is younger than 24 hours at `now`. A running year must also be of `today`, in the
    /// site's time zone; one that was over when it was read doesn't change with the days.
    public func loadYearInReview(profileID: UUID, siteID: Int, year: Int, today: DayStamp, now: Date = Date()) -> YearInReview? {
        guard let review = loadStaleYearInReview(profileID: profileID, siteID: siteID, year: year),
              review.asOf == today || review.asOf.year > year,
              (0..<Self.yearInReviewLifetime).contains(now.timeIntervalSince(review.fetchedAt))
        else {
            return nil
        }
        return review
    }

    /// The cached year whatever its age: only for when asking the server failed.
    public func loadStaleYearInReview(profileID: UUID, siteID: Int, year: Int) -> YearInReview? {
        readJSON(YearInReview.self, from: yearInReviewURL(profileID: profileID, siteID: siteID, year: year))
    }

    private func yearInReviewURL(profileID: UUID, siteID: Int, year: Int) -> URL {
        snapshotsDirectoryURL.appendingPathComponent("yearinreview-\(profileID.uuidString)-\(siteID)-\(year).json")
    }

    /// Saves the widget extension's own per-site snapshot. The app never writes these files.
    public func saveWidgetSite(_ snapshot: WidgetSiteSnapshot) throws {
        try writeJSON(snapshot, to: widgetSiteURL(profileID: snapshot.profileID, siteID: snapshot.siteID))
        clearRefusals(for: snapshot.profileID, siteID: snapshot.siteID)
    }

    public func loadWidgetSite(profileID: UUID, siteID: Int) -> WidgetSiteSnapshot? {
        readJSON(WidgetSiteSnapshot.self, from: widgetSiteURL(profileID: profileID, siteID: siteID))
    }

    /// Saves the goals widget's own snapshot. The app never writes these files.
    public func saveWidgetGoals(_ snapshot: WidgetGoalsSnapshot) throws {
        try writeJSON(snapshot, to: widgetGoalsURL(profileID: snapshot.profileID, siteID: snapshot.siteID))
        clearRefusals(for: snapshot.profileID, siteID: snapshot.siteID)
    }

    public func loadWidgetGoals(profileID: UUID, siteID: Int) -> WidgetGoalsSnapshot? {
        readJSON(WidgetGoalsSnapshot.self, from: widgetGoalsURL(profileID: profileID, siteID: siteID))
    }

    /// Saves the live visitors widget's own snapshot. The app never writes these files.
    public func saveWidgetLive(_ snapshot: WidgetLiveSnapshot) throws {
        try writeJSON(snapshot, to: widgetLiveURL(profileID: snapshot.profileID, siteID: snapshot.siteID))
        clearRefusals(for: snapshot.profileID, siteID: snapshot.siteID)
    }

    public func loadWidgetLive(profileID: UUID, siteID: Int) -> WidgetLiveSnapshot? {
        readJSON(WidgetLiveSnapshot.self, from: widgetLiveURL(profileID: profileID, siteID: siteID))
    }

    /// Saves the target widget's own snapshot. The app never writes these files.
    public func saveWidgetTarget(_ snapshot: WidgetTargetSnapshot) throws {
        try writeJSON(snapshot, to: widgetTargetURL(profileID: snapshot.profileID, siteID: snapshot.siteID))
        clearRefusals(for: snapshot.profileID, siteID: snapshot.siteID)
    }

    public func loadWidgetTarget(profileID: UUID, siteID: Int) -> WidgetTargetSnapshot? {
        readJSON(WidgetTargetSnapshot.self, from: widgetTargetURL(profileID: profileID, siteID: siteID))
    }

    /// Replaces the site list with the server's own (`listSites`): what it leaves out is gone.
    public func saveSites(_ sites: [MatomoSite], for profileID: UUID) throws {
        try writeJSON(sites, to: sitesURL(for: profileID))
        if !sites.isEmpty {
            clearTokenRefusal(for: profileID)
        }
    }

    /// Replaces the site list with one built from overview rows. These carry no currency, time zone or shop
    /// flag, so the cached ones stay.
    public func saveOverviewSites(_ sites: [MatomoSite], for profileID: UUID) throws {
        let cached = Dictionary(loadSites(for: profileID).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        try saveSites(sites.map { $0.filled(from: cached[$0.id]) }, for: profileID)
    }

    public func loadSites(for profileID: UUID) -> [MatomoSite] {
        readJSON([MatomoSite].self, from: sitesURL(for: profileID)) ?? []
    }

    /// Remembers it when the server refused its token, for everything that asks this server without being told to:
    /// widgets, Siri and the background pass. Other errors change nothing. Call it only while the server still has that
    /// token, see `ProfileRegistry.isUnchanged`.
    /// - Parameter ofAllSites: the request wasn't about one site, so that any 401 means the token.
    public func noteTokenRefusal(_ error: any Error, for profileID: UUID, ofAllSites: Bool = false, at date: Date = Date()) {
        guard let error = error as? MatomoError else { return }
        if ofAllSites ? error.isAuthenticationFailure : error.refusesTokenForEveryReport {
            saveTokenRefusal(for: profileID, at: date)
        }
    }

    /// Whether the last answer was a refusal, however long ago.
    public func hasTokenRefusal(for profileID: UUID) -> Bool {
        loadTokenRefusal(for: profileID) != nil
    }

    /// Only the time is kept. Saving anything a server answered (`saveOverview` and the like, in the app or a widget)
    /// forgets it again.
    func saveTokenRefusal(for profileID: UUID, at date: Date) {
        try? writeJSON(TokenRefusal(refusedAt: date), to: tokenRefusalURL(for: profileID))
    }

    func loadTokenRefusal(for profileID: UUID) -> Date? {
        readJSON(TokenRefusal.self, from: tokenRefusalURL(for: profileID))?.refusedAt
    }

    public func clearTokenRefusal(for profileID: UUID) {
        try? FileManager.default.removeItem(at: tokenRefusalURL(for: profileID))
    }

    /// The same for one site that a working token can't see (any more), as the server's site list said. Only an answer
    /// for the site ends this early: an overview can list sites that the token can't see, and the cached site list keeps
    /// ones that are gone.
    func saveSiteRefusal(for profileID: UUID, siteID: Int, at date: Date) {
        try? writeJSON(TokenRefusal(refusedAt: date), to: siteRefusalURL(for: profileID, siteID: siteID))
    }

    func loadSiteRefusal(for profileID: UUID, siteID: Int) -> Date? {
        readJSON(TokenRefusal.self, from: siteRefusalURL(for: profileID, siteID: siteID))?.refusedAt
    }

    func clearSiteRefusal(for profileID: UUID, siteID: Int) {
        try? FileManager.default.removeItem(at: siteRefusalURL(for: profileID, siteID: siteID))
    }

    /// After an answer for one site.
    private func clearRefusals(for profileID: UUID, siteID: Int) {
        clearTokenRefusal(for: profileID)
        clearSiteRefusal(for: profileID, siteID: siteID)
    }

    private func siteRefusalURL(for profileID: UUID, siteID: Int) -> URL {
        snapshotsDirectoryURL.appendingPathComponent("site-refused-\(profileID.uuidString)-\(siteID).json")
    }

    private struct TokenRefusal: Codable {
        let refusedAt: Date
    }

    private func tokenRefusalURL(for profileID: UUID) -> URL {
        snapshotsDirectoryURL.appendingPathComponent("token-refused-\(profileID.uuidString).json")
    }

    /// Removes all cached snapshot files belonging to the given profile ID.
    public func deleteAll(for profileID: UUID) {
        deleteFiles { $0.contains(profileID.uuidString) }
    }

    /// Removes what a server said about which reports it has, for a server whose address or token changed: the
    /// report lists of all its sites, the years in review, the goals, live and target widgets' answers, that a site has no goals, and that the
    /// token or a site was refused.
    public func deleteReportMetadata(for profileID: UUID) {
        let id = profileID.uuidString
        deleteFiles { name in
            if name.hasPrefix("goals-\(id)-") {
                let goals = readJSON(GoalsSnapshot.self, from: snapshotsDirectoryURL.appendingPathComponent(name))
                return goals?.goals.isEmpty == true
            }
            return name == tokenRefusalURL(for: profileID).lastPathComponent
                || ["reports-", "widget-goals-", "widget-live-", "widget-target-", "site-refused-", "yearinreview-"]
                .contains { name.hasPrefix("\($0)\(id)-") }
        }
    }

    private func deleteFiles(where isIncluded: (String) -> Bool) {
        let entries = try? FileManager.default.contentsOfDirectory(at: snapshotsDirectoryURL, includingPropertiesForKeys: nil)
        for fileURL in entries ?? [] where isIncluded(fileURL.lastPathComponent) {
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    private func overviewURL(profileID: UUID, period: OverviewPeriod) -> URL {
        snapshotsDirectoryURL.appendingPathComponent(
            "overview-\(profileID.uuidString)-\(period.rawValue).json"
        )
    }

    func dashboardURL(profileID: UUID, siteID: Int, preset: DatePreset) -> URL {
        dashboardURL(profileID: profileID, siteID: siteID, cacheKey: preset.rawValue)
    }

    /// `dashboard-<profile>-<site>-<preset>.json`, or `…-custom.json` for the single custom-range slot.
    func dashboardURL(profileID: UUID, siteID: Int, cacheKey: String) -> URL {
        snapshotsDirectoryURL.appendingPathComponent(
            "dashboard-\(profileID.uuidString)-\(siteID)-\(cacheKey).json"
        )
    }

    private func normalized(_ segment: String?) -> String? {
        (segment?.isEmpty ?? true) ? nil : segment
    }

    func goalsURL(profileID: UUID, siteID: Int, cacheKey: String) -> URL {
        snapshotsDirectoryURL.appendingPathComponent("goals-\(profileID.uuidString)-\(siteID)-\(cacheKey).json")
    }

    func ecommerceURL(profileID: UUID, siteID: Int, cacheKey: String) -> URL {
        snapshotsDirectoryURL.appendingPathComponent("ecommerce-\(profileID.uuidString)-\(siteID)-\(cacheKey).json")
    }

    func moversURL(profileID: UUID, siteID: Int, cacheKey: String) -> URL {
        snapshotsDirectoryURL.appendingPathComponent("movers-\(profileID.uuidString)-\(siteID)-\(cacheKey).json")
    }

    func breakdownURL(profileID: UUID, siteID: Int, cacheKey: String, descriptorID: String) -> URL {
        snapshotsDirectoryURL.appendingPathComponent(
            "breakdown-\(profileID.uuidString)-\(siteID)-\(cacheKey)-\(descriptorID).json"
        )
    }

    func reportMetadataURL(profileID: UUID, siteID: Int) -> URL {
        snapshotsDirectoryURL.appendingPathComponent("reports-\(profileID.uuidString)-\(siteID).json")
    }

    func bestTimesURL(profileID: UUID, siteID: Int, segment: String?) -> URL {
        snapshotsDirectoryURL.appendingPathComponent(
            "besttimes-\(profileID.uuidString)-\(siteID)\(SegmentKey.suffix(for: segment)).json"
        )
    }

    func widgetSiteURL(profileID: UUID, siteID: Int) -> URL {
        snapshotsDirectoryURL.appendingPathComponent(
            "widget-site-\(profileID.uuidString)-\(siteID).json"
        )
    }

    func widgetGoalsURL(profileID: UUID, siteID: Int) -> URL {
        snapshotsDirectoryURL.appendingPathComponent("widget-goals-\(profileID.uuidString)-\(siteID).json")
    }

    func widgetLiveURL(profileID: UUID, siteID: Int) -> URL {
        snapshotsDirectoryURL.appendingPathComponent("widget-live-\(profileID.uuidString)-\(siteID).json")
    }

    func widgetTargetURL(profileID: UUID, siteID: Int) -> URL {
        snapshotsDirectoryURL.appendingPathComponent("widget-target-\(profileID.uuidString)-\(siteID).json")
    }

    private func sitesURL(for profileID: UUID) -> URL {
        snapshotsDirectoryURL.appendingPathComponent("sites-\(profileID.uuidString).json")
    }

    private func writeJSON<T: Encodable>(_ value: T, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: snapshotsDirectoryURL,
            withIntermediateDirectories: true
        )
        let data = try JSONEncoder().encode(value)
        try data.write(to: url, options: .atomic)
    }

    private func readJSON<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else {
            return nil
        }
        return try? JSONDecoder().decode(type, from: data)
    }
}
