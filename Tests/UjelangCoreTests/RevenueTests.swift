import Foundation
import Testing
@testable import UjelangCore

/// N2.2: a site's total revenue (goals and orders) in the overview, the site widget and alerts.
@Suite("Revenue")
struct RevenueTests {
    /// 2025-12-17T15:00:00Z
    private let now = Date(timeIntervalSince1970: 1_765_983_600)
    private let en = Locale(identifier: "en_US")

    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private func key(_ daysAgo: Int) -> String {
        AlertEvaluator.dayKey(Self.utc.date(byAdding: .day, value: -daysAgo, to: now)!, calendar: Self.utc)
    }

    // MARK: - Overview

    @Test func overviewItemDecodesOptionalRevenue() throws {
        func revenue(_ field: String) throws -> Double? {
            let json = #"{"idsite":"1","label":"Shop","nb_visits":5\#(field)}"#
            return try JSONDecoder().decode(SiteOverviewItem.self, from: Data(json.utf8)).revenue
        }
        #expect(try revenue(#","revenue":287.6"#) == 287.6)
        #expect(try revenue(#","revenue":"287.6""#) == 287.6)
        #expect(try revenue(#","revenue":0"#) == 0)
        #expect(try revenue("") == nil)
        #expect(try revenue(#","revenue":null"#) == nil)
        #expect(try revenue(#","revenue":"$ 5""#) == nil)
        // Through the cache, known and unknown.
        for value in [12.5, nil] {
            let item = SiteOverviewItem(id: 1, label: "Shop", mainURL: "", visits: 1, previousVisits: 1, pageviews: 1, actions: 1, revenue: value)
            #expect(try JSONDecoder().decode(SiteOverviewItem.self, from: JSONEncoder().encode(item)) == item)
        }
    }

    @Test func overviewCacheWrittenBy10StillDecodes() throws {
        let json = #"{"fetchedAt":787665600,"period":"today","profileID":"0B6F0B5E-6C0F-4B53-9E0C-1D3C7C1D2A10","sites":[{"idsite":1,"label":"Shop","main_url":"https://shop.example.com","nb_actions":4,"nb_pageviews":3,"nb_visits":2,"previous_nb_visits":1}]}"#
        let snapshot = try JSONDecoder().decode(OverviewSnapshot.self, from: Data(json.utf8))
        #expect(snapshot.sites.first?.visits == 2)
        #expect(snapshot.sites.first?.revenue == nil)
    }

    /// Rolling ranges build their rows anew to add the previous visits.
    @Test func rollingRangesKeepTheRevenue() async throws {
        let transport = MockHTTPTransport { request in
            let isDoubled = queryDictionary(from: request.url)["date"] == "last14"
            return (Data(#"[{"idsite":3,"label":"Shop","nb_visits":\#(isDoubled ? 90 : 50),"revenue":\#(isDoubled ? 900 : 500)}]"#.utf8), 200)
        }
        let sites = try await MatomoAPIClient(transport: transport).topSitesOverview(
            profile: makeProfile(name: "R", baseURL: URL(string: "https://r.example.com")!), token: "tok", period: .last7
        )
        #expect(sites.first?.previousVisits == 40)
        #expect(sites.first?.revenue == 500)
    }

    @Test func demoOverviewRevenueAgreesWithTheGoalsCard() {
        for (period, preset) in [(OverviewPeriod.today, DatePreset.today), (.yesterday, .yesterday), (.last7, .last7), (.last30, .last30)] {
            for item in DemoDataProvider.overviewSnapshot(period: period, now: now).sites {
                let goals = DemoDataProvider.goalsSnapshot(siteID: item.id, range: .preset(preset), now: now)
                #expect(item.revenue == goals.overall?.revenue, "\(item.label) \(period)")
            }
        }
        #expect(DemoDataProvider.overviewSnapshot(period: .today, now: now).sites.first?.revenue == 108)
    }

    // MARK: - Widget

    private struct Fixture {
        let container: TempContainer
        let cache: SnapshotCache
        let store: AlertStore
        let profile: ServerProfile
        let loader: WidgetDataLoader
        let refresher: BackgroundRefresher
    }

    private func fixture(_ transport: any HTTPTransport, currency: String? = "CHF") throws -> Fixture {
        let container = makeTempContainer()
        let registry = ProfileRegistry(containerURL: container.url)
        let cache = SnapshotCache(containerURL: container.url)
        let tokens = InMemoryTokenStore()
        let store = AlertStore(containerURL: container.url)
        let profile = makeProfile(name: "Revenue", baseURL: URL(string: "https://revenue.example.com")!)
        try tokens.save(token: "revenue-tok", for: profile.id)
        _ = try registry.upsert(profile, activate: true)
        try cache.saveSites(([3] + Array(10 ..< 30)).map {
            MatomoSite(id: $0, name: "Site \($0)", mainURL: "", currency: currency, timezone: "UTC", isEcommerce: true)
        }, for: profile.id)
        let client = MatomoAPIClient(transport: transport)
        return Fixture(
            container: container, cache: cache, store: store, profile: profile,
            loader: WidgetDataLoader(profileRegistry: registry, snapshotCache: cache, tokenStore: tokens, apiClient: client, calendar: Self.utc),
            refresher: BackgroundRefresher(
                profileRegistry: registry, snapshotCache: cache, tokenStore: tokens, alertStore: store, apiClient: client, calendar: Self.utc
            )
        )
    }

    private func entry(revenue: Double?) -> SiteWidgetEntryData {
        SiteWidgetEntryData(
            profileID: UUID(), siteID: 3, siteName: "Shop", visitsToday: 120, delta: MetricFormatter.trend(current: 120, previous: 100),
            sparkline: [], topPages: [], fetchedAt: now, status: .live, deepLinkURL: URL(string: "qumara://x")!,
            revenueToday: revenue, currencyCode: "CHF"
        )
    }

    @Test func placedWidgetWithoutMetricParameterShowsVisits() {
        #expect(entry(revenue: 80).shownRevenue(for: nil) == nil)
        #expect(entry(revenue: 80).shownRevenue(for: .visits) == nil)
        #expect(entry(revenue: 80).shownRevenue(for: .revenue) == 80)
        #expect(entry(revenue: 0).shownRevenue(for: .revenue) == 0)
        #expect(entry(revenue: nil).shownRevenue(for: .revenue) == nil, "without a figure it shows visits")
    }

    @Test func siteWidgetCarriesRevenueFromTheSameSourceAsItsVisits() async throws {
        let server = Server()
        server.overview = #"[{"idsite":3,"label":"Shop","nb_visits":120,"previous_nb_visits":100,"revenue":"80.5"}]"#
        server.visits = series(#"{"nb_visits":100}"#)
        let f = try fixture(server.transport())
        defer { f.container.cleanup() }
        func load(_ policy: WidgetLoadPolicy, after seconds: Double = 0) async -> SiteWidgetEntryData {
            await f.loader.loadSiteEntry(
                pinnedProfileID: f.profile.id, pinnedSiteID: 3, includeTopPages: false, policy: policy, now: now.addingTimeInterval(seconds)
            )
        }
        let fetched = await load(.forceNetwork)
        #expect(fetched.revenueToday == 80.5)
        #expect(fetched.currencyCode == "CHF")
        // Its own file, fresh and old.
        #expect(await load(.cacheOnly, after: 60).revenueToday == 80.5)
        let stale = await load(.cacheOnly, after: 3600)
        #expect(stale.status == .stale)
        #expect(stale.revenueToday == 80.5)
        #expect(stale.currencyCode == "CHF")

        // The app's newer overview wins, also when it knows no revenue.
        for revenue in [95.0, nil] {
            try f.cache.saveOverview(OverviewSnapshot(profileID: f.profile.id, period: .today, sites: [
                SiteOverviewItem(id: 3, label: "Shop", mainURL: "", visits: 130, previousVisits: 100, pageviews: 1, actions: 1, revenue: revenue),
            ], fetchedAt: now.addingTimeInterval(1200)))
            for delay in [1260.0, 7200.0] {
                let entry = await load(.cacheOnly, after: delay)
                #expect(entry.visitsToday == 130)
                #expect(entry.revenueToday == revenue)
            }
        }
    }

    @Test func widgetSiteFileWrittenBy11StillDecodes() throws {
        let json = #"{"fetchedAt":787665600,"previousVisits":8,"profileID":"0B6F0B5E-6C0F-4B53-9E0C-1D3C7C1D2A10","siteID":3,"siteName":"Shop","sparkline":[],"visitsToday":9}"#
        let snapshot = try JSONDecoder().decode(WidgetSiteSnapshot.self, from: Data(json.utf8))
        #expect(snapshot.visitsToday == 9)
        #expect(snapshot.revenueToday == nil)
    }

    @Test func demoWidgetHasRevenueForTheShopOnly() {
        let shop = WidgetDataLoader.demoSiteEntry(siteID: 1, includeTopPages: false, now: now)
        #expect(shop.revenueToday == 108)
        #expect(shop.currencyCode == "CHF")
        #expect(WidgetDataLoader.demoSiteEntry(siteID: 2, includeTopPages: false, now: now).revenueToday == nil)
    }

    @Test func wholeAmountsHaveNoDecimals() {
        #expect(GoalSummary.formatRevenue(1234.5, currencyCode: "EUR", wholeUnits: true, locale: en) == "€1,234")
        #expect(GoalSummary.formatRevenue(1235.5, currencyCode: nil, wholeUnits: true, locale: en) == "1,236")
    }

    // MARK: - Alerts

    private final class Server: @unchecked Sendable {
        var overview = "[]"
        var visits = "{}"
        var revenue = "{}"

        func transport() -> MockHTTPTransport {
            MockHTTPTransport { [self] request in
                switch queryDictionary(from: request.url)["method"] {
                case "MultiSites.getAll": (Data(overview.utf8), 200)
                case "VisitsSummary.get": (Data(visits.utf8), 200)
                case "Goals.get": (Data(revenue.utf8), 200)
                default: (Data("[]".utf8), 200)
                }
            }
        }
    }

    private func row(_ id: Int, visits: Int, revenue: String?) -> String {
        #"{"idsite":\#(id),"label":"Site \#(id)","nb_visits":\#(visits),"previous_nb_visits":\#(visits)\#(revenue.map { #","revenue":\#($0)"# } ?? "")}"#
    }

    /// 30 complete days; `yesterday` replaces the last one's bucket.
    private func series(_ bucket: String, yesterday: String? = nil) -> String {
        "{" + (1 ... 30).map { "\"\(key($0))\":\($0 == 1 ? yesterday ?? bucket : bucket)" }.joined(separator: ",") + "}"
    }

    private func requests(_ transport: MockHTTPTransport, _ method: String) async -> [[String: String]] {
        await transport.recordedRequests().map { queryDictionary(from: $0.url) }.filter { $0["method"] == method }
    }

    @Test func revenueSpikeUsesRevenueHistory() async throws {
        let server = Server()
        // Few visits as always: far below the 50 a visits rule needs.
        server.overview = "[\(row(3, visits: 5, revenue: "299.6"))]"
        server.visits = series(#"{"nb_visits":5}"#)
        server.revenue = series(#"{"nb_conversions":2,"revenue":"99.7"}"#)
        let transport = server.transport()
        let f = try fixture(transport)
        defer { f.container.cleanup() }
        let visitsRule = AlertRule(profileID: f.profile.id, siteID: 3, kind: .spike(percent: 50))
        let revenueRule = AlertRule(profileID: f.profile.id, siteID: 3, kind: .spike(percent: 50), metric: .revenue)
        try f.store.saveRules([visitsRule, revenueRule])

        let fired = await f.refresher.run(now: now).notifications
        #expect(fired.map(\.title) == ["Revenue spike: Site 3"])
        #expect(f.store.loadRules().map(\.lastFiredDay) == [nil, "2025-12-17"])
        let asked = await requests(transport, "Goals.get")
        #expect(asked.count == 1)
        #expect(asked.first?["period"] == "day")
        #expect(asked.first?["date"] == "last31")
        #expect(asked.first?["idGoal"] == nil, "all revenue, as in the overview")

        // Each history in its own file, asked for once a day.
        #expect(f.store.loadHistory(profileID: f.profile.id, siteID: 3)?.points.first?.visits == 5)
        #expect(f.store.loadHistory(profileID: f.profile.id, siteID: 3, metric: .revenue)?.points.first?.visits == 100)
        #expect(await f.refresher.run(now: now.addingTimeInterval(1800)).notifications.isEmpty)
        #expect(await requests(transport, "Goals.get").count == 1)
        #expect(await requests(transport, "VisitsSummary.get").count == 1)
    }

    @Test func revenueHistoryGoesWithTheServer() throws {
        let f = try fixture(Server().transport())
        defer { f.container.cleanup() }
        let history = AlertStore.History(dayKey: "2025-12-17", points: [], days: 31)
        try f.store.saveHistory(history, profileID: f.profile.id, siteID: 3, metric: .revenue)
        #expect(f.store.loadHistory(profileID: f.profile.id, siteID: 3) == nil)
        try f.store.removeAll(for: f.profile.id)
        #expect(f.store.loadHistory(profileID: f.profile.id, siteID: 3, metric: .revenue) == nil)
    }

    @Test func missingRevenueIsUnknownAndAnEmptyDayIsZero() async throws {
        let server = Server()
        let f = try fixture(server.transport())
        defer { f.container.cleanup() }
        let drop = AlertRule(profileID: f.profile.id, siteID: 3, kind: .drop(percent: 50), metric: .revenue)
        func fires(yesterday: String, today: String? = "0") async throws -> Bool {
            try f.store.removeAll(for: f.profile.id)
            try f.store.saveRules([drop])
            server.overview = "[\(row(3, visits: 900, revenue: today))]"
            server.revenue = series(#"{"revenue":100}"#, yesterday: yesterday)
            return await f.refresher.run(now: now).notifications.isEmpty == false
        }
        #expect(try await fires(yesterday: #"{"nb_conversions":0}"#) == false)
        #expect(try await fires(yesterday: #"{"revenue":"n/a"}"#) == false)
        #expect(try await fires(yesterday: #"{"revenue":51}"#) == false)
        #expect(try await fires(yesterday: #"{"revenue":0}"#))
        #expect(try await fires(yesterday: "[]"))
        #expect(try await fires(yesterday: #"{"revenue":10}"#, today: nil), "yesterday is known without today")
    }

    private func evaluate(_ days: [Int], today: Int?, kind: AlertRule.Kind, metric: SiteMetric?, currency: String? = "CHF") -> AlertFiring? {
        let points = days.enumerated().map { SparklinePoint(dateKey: key(days.count - $0.offset), visits: $0.element) }
        return AlertEvaluator.evaluate(
            rule: AlertRule(profileID: UUID(), siteID: 3, kind: kind, metric: metric), siteID: 3, siteName: "Shop",
            history: points, todayVisits: today, now: now, calendar: Self.utc, currencyCode: currency
        )
    }

    @Test func aUsualRevenueOfOneIsEnoughAndZeroIsNot() {
        func usual(_ level: Int) -> [Int] { Array(repeating: level, count: 14) }
        #expect(evaluate(usual(1), today: 2, kind: .spike(percent: 50), metric: .revenue) != nil)
        #expect(evaluate(usual(0), today: 500, kind: .spike(percent: 50), metric: .revenue) == nil)
        #expect(evaluate(usual(49), today: 500, kind: .spike(percent: 50), metric: nil) == nil)
        // The metric belongs to spike and drop only.
        #expect(evaluate(usual(10), today: 0, kind: .noTraffic, metric: .revenue) == nil)
    }

    @Test func revenueNotificationsNameTheAmount() throws {
        let days = Array(repeating: 1_240, count: 13)
        func note(_ last: Int, _ today: Int, _ kind: AlertRule.Kind, currency: String? = "EUR") throws -> AlertNotification {
            try #require(evaluate(days + [last], today: today, kind: kind, metric: .revenue, currency: currency)).notification(profileID: UUID(), locale: en)
        }
        let today = try note(1_240, 2_300, .spike(percent: 50))
        #expect(today.title == "Revenue spike: Shop")
        #expect(today.body == "Today so far: €2,300 revenue, 85% above the usual €1,240 a day.")
        #expect(try note(2_300, 0, .spike(percent: 50)).body == "Yesterday: €2,300 revenue, 85% above the usual €1,240 a day.")
        let drop = try note(400, 0, .drop(percent: 50), currency: nil)
        #expect(drop.title == "Revenue drop: Shop")
        #expect(drop.body == "Yesterday: 400 revenue, 68% below the usual 1,240 a day.")

        let path = try #require(CoreResources.bundle.path(forResource: "de", ofType: "lproj"))
        let german = try #require(Bundle(path: path))
        for key in [
            "Revenue spike: %@", "Revenue drop: %@", "Today so far: %@ revenue, %@ above the usual %@ a day.",
            "Yesterday: %@ revenue, %@ above the usual %@ a day.", "Yesterday: %@ revenue, %@ below the usual %@ a day.",
        ] {
            #expect(german.localizedString(forKey: key, value: "missing", table: nil).contains("Umsatz"), "\(key)")
        }
    }

    /// The overview lists the busiest sites first; the one that earns most can be at its end.
    @Test func revenueRuleForAllSitesLooksAtThoseThatEarnMost() async throws {
        let server = Server()
        server.revenue = series(#"{"revenue":100}"#)
        let transport = server.transport()
        let f = try fixture(transport)
        defer { f.container.cleanup() }
        let busy = (10 ..< 25).map { row($0, visits: 500, revenue: "0") }
        server.overview = "[" + (busy + [row(26, visits: 9, revenue: nil), row(27, visits: 1, revenue: "900")]).joined(separator: ",") + "]"
        try f.store.saveRules([AlertRule(profileID: f.profile.id, siteID: nil, kind: .spike(percent: 50), metric: .revenue)])
        #expect(await f.refresher.run(now: now).notifications.first?.title == "Revenue spike: Site 27")
        let asked = await requests(transport, "Goals.get").compactMap { $0["idSite"] }
        #expect(asked.count == BackgroundRefresher.maximumSitesPerRule)
        #expect(asked.contains("26") == false, "the server names no revenue for it")
    }

    /// In the morning nothing is sold yet anywhere; what a site usually earns is known from the day before.
    @Test func aDropIsFoundForAShopWithoutSalesToday() async throws {
        let server = Server()
        server.revenue = series(#"{"revenue":100}"#, yesterday: #"{"revenue":0}"#)
        let f = try fixture(server.transport())
        defer { f.container.cleanup() }
        server.overview = "[" + ((10 ..< 25).map { row($0, visits: 500, revenue: "0") } + [row(27, visits: 1, revenue: "0")]).joined(separator: ",") + "]"
        try f.store.saveHistory(
            .init(dayKey: key(1), points: (2 ... 30).map { SparklinePoint(dateKey: key($0), visits: 100) }, days: 31),
            profileID: f.profile.id, siteID: 27, metric: .revenue
        )
        try f.store.saveRules([AlertRule(profileID: f.profile.id, siteID: nil, kind: .drop(percent: 50), metric: .revenue)])
        #expect(await f.refresher.run(now: now).notifications.first?.title == "Revenue drop: Site 27")
    }

    /// A row can lack revenue although the shop's usual revenue is known; yesterday still counts.
    @Test func aDropIsFoundForAShopWhoseRowLacksRevenue() async throws {
        let server = Server()
        server.revenue = series(#"{"revenue":100}"#, yesterday: #"{"revenue":0}"#)
        let transport = server.transport()
        let f = try fixture(transport)
        defer { f.container.cleanup() }
        server.overview = "[" + ((10 ..< 25).map { row($0, visits: 500, revenue: "0") } + [26, 27].map { row($0, visits: 1, revenue: nil) }).joined(separator: ",") + "]"
        try f.store.saveHistory(
            .init(dayKey: key(1), points: (2 ... 30).map { SparklinePoint(dateKey: key($0), visits: 100) }, days: 31),
            profileID: f.profile.id, siteID: 27, metric: .revenue
        )
        try f.store.saveRules([AlertRule(profileID: f.profile.id, siteID: nil, kind: .drop(percent: 50), metric: .revenue)])
        #expect(await f.refresher.run(now: now).notifications.first?.title == "Revenue drop: Site 27")
        let asked = await requests(transport, "Goals.get").compactMap { $0["idSite"] }
        #expect(asked.contains("27"))
        #expect(asked.contains("26") == false, "neither today's nor the usual revenue is known")
    }

    @Test func rulesWithAndWithoutAMetricRoundTrip() throws {
        let f = try fixture(Server().transport())
        defer { f.container.cleanup() }
        let rules = [
            AlertRule(profileID: f.profile.id, siteID: 3, kind: .spike(percent: 50)),
            AlertRule(profileID: f.profile.id, siteID: nil, kind: .drop(percent: 40), metric: .revenue),
        ]
        try f.store.saveRules(rules)
        #expect(f.store.loadRules() == rules)
        #expect(rules.map(\.measuredMetric) == [.visits, .revenue])
    }
}
