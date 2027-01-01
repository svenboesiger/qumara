import Foundation
import Testing
@testable import UjelangCore

@Suite("Storage & Demo Provider")
struct StorageAndDemoTests {
    @Test func profileRegistryAndSnapshotCacheRoundTripAndCascadeDelete() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let registry = ProfileRegistry(containerURL: dir)
        let cache = SnapshotCache(containerURL: dir)
        let tokens = InMemoryTokenStore()
        let p1 = ServerProfile(
            id: UUID(),
            name: "Main",
            baseURL: URL(string: "https://a.example")!,
            authStyle: .postBody,
            allowInsecureHTTP: false,
            createdAt: Date()
        )

        try tokens.save(token: "secret", for: p1.id)
        let afterAdd = try registry.upsert(p1, activate: true)
        #expect(afterAdd.profiles == [p1])
        #expect(afterAdd.activeProfileID == p1.id)
        #expect(afterAdd.isDemoMode == false)

        try cache.saveSites([MatomoSite(id: 1, name: "Blog", mainURL: "https://blog.example")], for: p1.id)
        #expect(cache.loadSites(for: p1.id).count == 1)

        let afterDelete = try registry.deleteProfile(id: p1.id, tokenStore: tokens, snapshotCache: cache)
        #expect(afterDelete.profiles.isEmpty)
        #expect(afterDelete.activeProfileID == nil)
        #expect(try tokens.loadToken(for: p1.id) == nil)
        #expect(cache.loadSites(for: p1.id).isEmpty)
    }

    @Test func corruptCacheAndRegistryFilesRecoverGracefully() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("snapshots-v2"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let pid = UUID()
        try Data("{not valid json".utf8).write(to: dir.appendingPathComponent("profiles.json"))
        try Data("<<<corrupt>>>".utf8).write(to: dir.appendingPathComponent("snapshots-v2/overview-\(pid.uuidString)-today.json"))

        let registry = ProfileRegistry(containerURL: dir)
        let cache = SnapshotCache(containerURL: dir)
        #expect(registry.load() == ProfileRegistryState(profiles: [], activeProfileID: nil, isDemoMode: false))
        #expect(cache.loadOverview(profileID: pid, period: .today) == nil)

        // The undecodable registry is moved aside with its original bytes, not overwritten by the next save.
        let quarantined = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasPrefix("profiles.corrupt-") && $0.hasSuffix(".json") }
        #expect(quarantined.count == 1)
        if let name = quarantined.first {
            #expect((try? Data(contentsOf: dir.appendingPathComponent(name))) == Data("{not valid json".utf8))
        }
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("profiles.json").path) == false)
        #expect(registry.lastLoadError?.contains("profiles.corrupt-") == true)

        try registry.setDemoMode(true)
        #expect(registry.load().isDemoMode)
        let stillQuarantined = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasPrefix("profiles.corrupt-") }
        #expect(stillQuarantined.count == 1)

        // Only the newest three quarantined copies are kept.
        for attempt in 0..<4 {
            try Data("broken \(attempt)".utf8).write(to: dir.appendingPathComponent("profiles.json"))
            _ = registry.load()
        }
        let kept = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasPrefix("profiles.corrupt-") }
        #expect(kept.count == ProfileRegistry.quarantineLimit)
    }

    @Test func deleteProfileRemovesProfileEvenWhenTokenDeleteThrows() throws {
        struct FailingTokenStore: TokenStore {
            struct DeleteFailed: Error {}
            func save(token: String, for profileID: UUID) throws {}
            func loadToken(for profileID: UUID) throws -> String? { nil }
            func deleteToken(for profileID: UUID) throws { throw DeleteFailed() }
        }

        let container = makeTempContainer()
        defer { container.cleanup() }
        let registry = ProfileRegistry(containerURL: container.url)
        let cache = SnapshotCache(containerURL: container.url)
        let keep = makeProfile(name: "Keep")
        let remove = makeProfile(name: "Remove")
        try registry.upsert(keep, activate: false)
        try registry.upsert(remove, activate: true)
        try cache.saveSites([MatomoSite(id: 1, name: "A", mainURL: "https://a.example.com")], for: remove.id)

        let state = try registry.deleteProfile(id: remove.id, tokenStore: FailingTokenStore(), snapshotCache: cache)
        #expect(state.profiles.map(\.id) == [keep.id])
        #expect(state.activeProfileID == keep.id)
        #expect(registry.load().profiles.map(\.id) == [keep.id])
        #expect(cache.loadSites(for: remove.id).isEmpty)
    }

    @Test func legacySnapshotsDirectoryIsPurged() throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        let legacy = container.url.appendingPathComponent("snapshots", isDirectory: true)
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        let pid = UUID()
        try Data("{}".utf8).write(to: legacy.appendingPathComponent("dashboard-\(pid.uuidString)-3-today.json"))

        let cache = SnapshotCache(containerURL: container.url)
        let overview = OverviewSnapshot(profileID: pid, period: .today, sites: [], fetchedAt: Date(timeIntervalSince1970: 0))
        try cache.saveOverview(overview)

        cache.purgeLegacyDirectories()
        #expect(FileManager.default.fileExists(atPath: legacy.path) == false)
        #expect(cache.snapshotsDirectoryURL.lastPathComponent == "snapshots-v\(SnapshotCache.schemaVersion)")
        #expect(cache.loadOverview(profileID: pid, period: .today) == overview)

        // A second call (every launch) is a no-op.
        cache.purgeLegacyDirectories()
        #expect(cache.loadOverview(profileID: pid, period: .today) == overview)
    }

    @Test func widgetSiteSnapshotRoundTripsAndIsDeletedWithProfile() throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        let cache = SnapshotCache(containerURL: container.url)
        let pid = UUID()
        let snapshot = WidgetSiteSnapshot(
            profileID: pid,
            siteID: 4,
            siteName: "Shop",
            visitsToday: 12,
            previousVisits: nil,
            sparkline: [SparklinePoint(dateKey: "2025-12-17", visits: 12)],
            topPages: nil,
            fetchedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        try cache.saveWidgetSite(snapshot)
        #expect(cache.loadWidgetSite(profileID: pid, siteID: 4) == snapshot)
        #expect(cache.loadWidgetSite(profileID: pid, siteID: 5) == nil)
        cache.deleteAll(for: pid)
        #expect(cache.loadWidgetSite(profileID: pid, siteID: 4) == nil)
    }

    @Test func demoProviderPopulatesThreeSitesAcrossAllPresets() {
        #expect(DemoDataProvider.sites.count == 3)
        #expect(DemoDataProvider.sites.map(\.name) == ["Alpenblog", "Kestrel Docs", "Atelier Nord"])
        let today = DemoDataProvider.overviewSnapshot(period: .today)
        #expect(today.sites.count == 3)
        for site in DemoDataProvider.sites {
            for preset in DatePreset.allCases {
                let snap = DemoDataProvider.dashboardSnapshot(siteID: site.id, preset: preset)
                #expect(snap.summary.visits > 0)
                #expect(!snap.sparkline.isEmpty)
                #expect(!snap.topPages.isEmpty)
                #expect(!snap.topReferrers.isEmpty)
                #expect(!snap.topCountries.isEmpty)
                #expect(snap.topCountries.allSatisfy { $0.code != nil })
            }
        }
    }

    @Test func profileRegistryUpsertUpdateDemoModeAndFallbackOnDelete() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let registry = ProfileRegistry(containerURL: dir)
        let cache = SnapshotCache(containerURL: dir)
        let tokens = InMemoryTokenStore()

        let p1 = ServerProfile(
            id: UUID(),
            name: "Alpha",
            baseURL: URL(string: "https://alpha.example")!,
            authStyle: .postBody,
            allowInsecureHTTP: false,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000.125)
        )
        let p2 = ServerProfile(
            id: UUID(),
            name: "Beta",
            baseURL: URL(string: "https://beta.example")!,
            authStyle: .header,
            allowInsecureHTTP: false,
            createdAt: Date(timeIntervalSince1970: 1_700_000_100.5)
        )

        _ = try registry.setDemoMode(true)
        #expect(registry.load().isDemoMode == true)

        _ = try registry.upsert(p1, activate: true)
        #expect(registry.load().isDemoMode == false)
        #expect(registry.load().activeProfileID == p1.id)

        _ = try registry.upsert(p2, activate: false)
        #expect(registry.load().activeProfileID == p1.id)
        #expect(registry.load().profiles == [p1, p2])

        let p1Updated = ServerProfile(
            id: p1.id,
            name: "Alpha Renamed",
            baseURL: p1.baseURL,
            authStyle: .header,
            allowInsecureHTTP: false,
            createdAt: p1.createdAt
        )
        _ = try registry.upsert(p1Updated, activate: false)
        let reloaded = ProfileRegistry(containerURL: dir).load()
        #expect(reloaded.profiles == [p1Updated, p2])

        _ = try registry.setActiveProfile(id: p2.id)
        #expect(registry.load().activeProfileID == p2.id)

        _ = try registry.setActiveProfile(id: nil)
        #expect(registry.load().activeProfileID == nil)

        _ = try registry.setActiveProfile(id: p1.id)
        try tokens.save(token: "tok-1", for: p1.id)
        try tokens.save(token: "tok-2", for: p2.id)
        try cache.saveSites([MatomoSite(id: 1, name: "S1", mainURL: "https://s1.example")], for: p1.id)
        try cache.saveSites([MatomoSite(id: 2, name: "S2", mainURL: "https://s2.example")], for: p2.id)

        let afterDeleteP1 = try registry.deleteProfile(id: p1.id, tokenStore: tokens, snapshotCache: cache)
        #expect(afterDeleteP1.profiles == [p2])
        #expect(afterDeleteP1.activeProfileID == p2.id)
        #expect(try tokens.loadToken(for: p1.id) == nil)
        #expect(try tokens.loadToken(for: p2.id) == "tok-2")
        #expect(cache.loadSites(for: p1.id).isEmpty)
        #expect(cache.loadSites(for: p2.id).count == 1)
    }

    @Test func snapshotCacheOverviewDashboardAndScopedDeleteAll() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let cache = SnapshotCache(containerURL: dir)
        let p1 = UUID()
        let p2 = UUID()

        // deleteAll before directory exists must be a no-op
        cache.deleteAll(for: p1)

        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let overview1 = OverviewSnapshot(
            profileID: p1,
            period: .yesterday,
            sites: [
                SiteOverviewItem(id: 1, label: "One", mainURL: "https://one.example", visits: 10, previousVisits: 8, pageviews: 25, actions: 30),
            ],
            fetchedAt: now
        )
        let overview2 = OverviewSnapshot(
            profileID: p2,
            period: .yesterday,
            sites: [
                SiteOverviewItem(id: 2, label: "Two", mainURL: "https://two.example", visits: 50, previousVisits: 40, pageviews: 100, actions: 120),
            ],
            fetchedAt: now
        )
        let dashboard1 = SiteDashboardSnapshot(
            profileID: p1,
            siteID: 1,
            preset: .last30,
            summary: VisitsSummary(visits: 300, uniqueVisitors: 220, actions: 800, pageviews: 700, bounceRate: FlexiblePercent(42.5)),
            actionsSummary: ActionsSummary(pageviews: 700, uniquePageviews: 550),
            sparkline: [SparklinePoint(dateKey: "2023-11-14", visits: 12)],
            topPages: [RankedRow(id: "/home", label: "/home", value: 120)],
            topReferrers: [RankedRow(id: "Direct Entry", label: "Direct Entry", value: 90)],
            topCountries: [RankedRow(id: "ch:Switzerland", label: "Switzerland", value: 80, code: "ch")],
            fetchedAt: now
        )

        try cache.saveOverview(overview1)
        try cache.saveOverview(overview2)
        try cache.saveDashboard(dashboard1)

        #expect(cache.loadOverview(profileID: p1, period: .yesterday) == overview1)
        #expect(cache.loadOverview(profileID: p1, period: .today) == nil)
        #expect(cache.loadDashboard(profileID: p1, siteID: 1, preset: .last30) == dashboard1)
        #expect(cache.loadDashboard(profileID: p1, siteID: 1, preset: .today) == nil)

        cache.deleteAll(for: p1)
        #expect(cache.loadOverview(profileID: p1, period: .yesterday) == nil)
        #expect(cache.loadDashboard(profileID: p1, siteID: 1, preset: .last30) == nil)
        #expect(cache.loadOverview(profileID: p2, period: .yesterday) == overview2)
    }

    @Test func demoProviderDeterminismSparklineLengthsAndTrendVariety() {
        let fixedNow = Date(timeIntervalSince1970: 1_734_480_000) // 2024-12-18T00:00:00Z
        let overviewA = DemoDataProvider.overviewSnapshot(period: .today, now: fixedNow)
        let overviewB = DemoDataProvider.overviewSnapshot(period: .today, now: fixedNow)
        #expect(overviewA == overviewB)
        #expect(overviewA.profileID == DemoDataProvider.demoProfileID)
        #expect(DemoDataProvider.demoProfile.id == DemoDataProvider.demoProfileID)

        let directions = overviewA.sites.map { MetricFormatter.trend(current: $0.visits, previous: $0.previousVisits).direction }
        #expect(directions.contains(.up))
        #expect(directions.contains(.down))
        #expect(directions.contains(.flat))

        let dashA = DemoDataProvider.dashboardSnapshot(siteID: 1, preset: .last7, now: fixedNow)
        let dashB = DemoDataProvider.dashboardSnapshot(siteID: 1, preset: .last7, now: fixedNow)
        #expect(dashA == dashB)

        #expect(DemoDataProvider.dashboardSnapshot(siteID: 1, preset: .today, now: fixedNow).sparkline.count == 7)
        #expect(DemoDataProvider.dashboardSnapshot(siteID: 1, preset: .yesterday, now: fixedNow).sparkline.count == 7)
        #expect(DemoDataProvider.dashboardSnapshot(siteID: 1, preset: .last7, now: fixedNow).sparkline.count == 7)
        #expect(DemoDataProvider.dashboardSnapshot(siteID: 1, preset: .last30, now: fixedNow).sparkline.count == 30)
        #expect(DemoDataProvider.dashboardSnapshot(siteID: 1, preset: .month, now: fixedNow).sparkline.count == 30)
        #expect(DemoDataProvider.dashboardSnapshot(siteID: 1, preset: .year, now: fixedNow).sparkline.count == 12)

        let yearSparkline = DemoDataProvider.dashboardSnapshot(siteID: 1, preset: .year, now: fixedNow).sparkline
        #expect(yearSparkline.last?.dateKey == "2024-12")
        let todaySparkline = DemoDataProvider.dashboardSnapshot(siteID: 1, preset: .today, now: fixedNow).sparkline
        #expect(todaySparkline.last?.dateKey == "2024-12-18")
    }

    @Test func profileRegistryDefaultWidgetPeriodAndBackwardsCompatibleDecoding() throws {
        let legacyJSON = #"{"profiles":[],"activeProfileID":null,"isDemoMode":true}"#
        let decodedLegacy = try JSONDecoder().decode(ProfileRegistryState.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.isDemoMode == true)
        #expect(decodedLegacy.defaultWidgetPeriod == .day)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let registry = ProfileRegistry(containerURL: dir)
        #expect(registry.load().defaultWidgetPeriod == .day)

        let updated = try registry.setDefaultWidgetPeriod(.month)
        #expect(updated.defaultWidgetPeriod == .month)
        #expect(registry.load().defaultWidgetPeriod == .month)
    }

    @Test func demoProviderRollingAndCalendarOverviewAreDeterministicAndRanked() throws {
        let fixedNow = Date(timeIntervalSince1970: 1_734_480_000)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = SnapshotCache(containerURL: dir)
        let pid = UUID()

        for period in [OverviewPeriod.last7, .last30, .week, .month] {
            let first = DemoDataProvider.overviewSnapshot(period: period, now: fixedNow)
            let second = DemoDataProvider.overviewSnapshot(period: period, now: fixedNow)
            #expect(first == second)
            #expect(first.period == period)
            #expect(first.sites.count == 3)
            #expect(first.sites[0].visits >= first.sites[1].visits)
            #expect(first.sites[1].visits >= first.sites[2].visits)
            #expect(first.sites.allSatisfy { $0.previousVisits > 0 })
        }

        let last7Snap = OverviewSnapshot(
            profileID: pid,
            period: .last7,
            sites: DemoDataProvider.overviewSnapshot(period: .last7, now: fixedNow).sites,
            fetchedAt: fixedNow
        )
        let last30Snap = OverviewSnapshot(
            profileID: pid,
            period: .last30,
            sites: DemoDataProvider.overviewSnapshot(period: .last30, now: fixedNow).sites,
            fetchedAt: fixedNow
        )
        try cache.saveOverview(last7Snap)
        try cache.saveOverview(last30Snap)
        #expect(cache.loadOverview(profileID: pid, period: .last7) == last7Snap)
        #expect(cache.loadOverview(profileID: pid, period: .last30) == last30Snap)
        #expect(cache.loadOverview(profileID: pid, period: .week) == nil)
    }
}
