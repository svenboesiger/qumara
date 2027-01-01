import Foundation
import Testing
@testable import UjelangCore

/// M5.4: the background refresh pass (refresh today's overview, evaluate local alerts).
@Suite("Background Refresher")
struct BackgroundRefresherTests {
    /// 2025-12-17T15:00:00Z
    private let now = Date(timeIntervalSince1970: 1_765_983_600)

    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private func dailySeries(_ visits: Int) -> String {
        let days = (1 ... 14).map { offset -> String in
            let date = Self.utc.date(byAdding: .day, value: -offset, to: now)!
            return "\"\(AlertEvaluator.dayKey(date, calendar: Self.utc))\":{\"nb_visits\":\(visits)}"
        }
        return "{" + (days + [#""2025-12-17":{"nb_visits":10}"#]).joined(separator: ",") + "}"
    }

    private func makeTransport(todayVisits: Int = 900, usual: Int = 400, fail: Bool = false) -> MockHTTPTransport {
        let series = dailySeries(usual)
        return MockHTTPTransport { request in
            if fail { throw URLError(.timedOut) }
            let query = queryDictionary(from: request.url)
            switch query["method"] {
            case "MultiSites.getAll":
                return (Data(#"[{"idsite":"3","label":"Shop","main_url":"https://shop.example.com","nb_visits":\#(todayVisits),"previous_nb_visits":400,"nb_pageviews":1,"nb_actions":1}]"#.utf8), 200)
            case "VisitsSummary.get":
                #expect(query["period"] == "day")
                #expect(query["date"] == "last31")
                return (Data(series.utf8), 200)
            default:
                return (Data("[]".utf8), 200)
            }
        }
    }

    private struct Fixture {
        let container: TempContainer
        let registry: ProfileRegistry
        let cache: SnapshotCache
        let store: AlertStore
        let tokens: InMemoryTokenStore
        let profile: ServerProfile
        let refresher: BackgroundRefresher
    }

    private static func listed(_ zone: String?) -> [MatomoSite] {
        ([3, 4] + Array(10 ..< 25) + [98, 99]).map {
            MatomoSite(id: $0, name: "Site \($0)", mainURL: "https://s\($0).example.com", timezone: zone)
        }
    }

    private func fixture(
        _ transport: any HTTPTransport,
        sites: [MatomoSite] = listed("UTC"),
        calendar: Calendar = utc
    ) throws -> Fixture {
        let container = makeTempContainer()
        let registry = ProfileRegistry(containerURL: container.url)
        let cache = SnapshotCache(containerURL: container.url)
        let tokens = InMemoryTokenStore()
        let store = AlertStore(containerURL: container.url)
        let profile = makeProfile(name: "Alerts", baseURL: URL(string: "https://alerts.example.com")!)
        try tokens.save(token: "alert-tok", for: profile.id)
        _ = try registry.upsert(profile, activate: true)
        try cache.saveSites(sites, for: profile.id)
        let refresher = BackgroundRefresher(
            profileRegistry: registry,
            snapshotCache: cache,
            tokenStore: tokens,
            alertStore: store,
            apiClient: MatomoAPIClient(transport: transport),
            calendar: calendar
        )
        return Fixture(container: container, registry: registry, cache: cache, store: store, tokens: tokens, profile: profile, refresher: refresher)
    }

    private func methods(_ transport: MockHTTPTransport) async -> [String] {
        await transport.recordedRequests().compactMap { queryDictionary(from: $0.url)["method"] }
    }

    @Test func spikeFiresOncePerDayAndHistoryIsFetchedOncePerDay() async throws {
        let transport = makeTransport()
        let f = try fixture(transport)
        defer { f.container.cleanup() }
        let rule = AlertRule(profileID: f.profile.id, siteID: 3, kind: .spike(percent: 50))
        try f.store.saveRules([rule])

        let first = await f.refresher.run(now: now)
        #expect(first.refreshed)
        #expect(first.notifications.count == 1)
        #expect(first.notifications.first?.title.contains("Shop") == true)
        #expect(first.notifications.first?.deepLinkURL == DeepLinkRoute.site(profileID: f.profile.id, siteID: 3).url)
        #expect(f.store.loadRules().first?.lastFiredDay == "2025-12-17")
        #expect(f.cache.loadOverview(profileID: f.profile.id, period: .today)?.sites.first?.visits == 900)
        #expect(await methods(transport) == ["MultiSites.getAll", "VisitsSummary.get"])

        let second = await f.refresher.run(now: now.addingTimeInterval(1800))
        #expect(second.notifications.isEmpty)
        // Only today's overview again: the daily history is cached for the day.
        #expect(await methods(transport) == ["MultiSites.getAll", "VisitsSummary.get", "MultiSites.getAll"])
    }

    @Test func noRulesMeansOnlyTheOverviewRefresh() async throws {
        let transport = makeTransport()
        let f = try fixture(transport)
        defer { f.container.cleanup() }
        let result = await f.refresher.run(now: now)
        #expect(result.refreshed)
        #expect(result.notifications.isEmpty)
        #expect(await methods(transport) == ["MultiSites.getAll"])
    }

    @Test func rulesForAllSitesAndOtherServers() async throws {
        let transport = makeTransport(todayVisits: 401)
        let f = try fixture(transport)
        defer { f.container.cleanup() }
        let other = AlertRule(profileID: UUID(), siteID: 3, kind: .spike(percent: 10))
        let allSites = AlertRule(profileID: f.profile.id, siteID: nil, kind: .spike(percent: 50))
        try f.store.saveRules([other, allSites])
        let result = await f.refresher.run(now: now)
        #expect(result.notifications.isEmpty) // 401 is not 50% above 400
        // Rules of other servers are kept untouched.
        #expect(f.store.loadRules() == [other, allSites])
    }

    /// A rule belongs to its server, whichever one is selected in the app.
    @Test func theOtherSavedServersAreCheckedToo() async throws {
        let transport = makeTransport()
        let f = try fixture(transport)
        defer { f.container.cleanup() }
        let second = makeProfile(name: "Second", baseURL: URL(string: "https://second.example.com")!)
        let idle = makeProfile(name: "Idle", baseURL: URL(string: "https://idle.example.com")!)
        for server in [second, idle] {
            try f.tokens.save(token: "tok", for: server.id)
            _ = try f.registry.upsert(server, activate: false)
        }
        try f.cache.saveSites(Self.listed("UTC"), for: second.id)
        try f.store.saveRules([AlertRule(profileID: second.id, siteID: 3, kind: .spike(percent: 50))])
        #expect(f.refresher.shouldSchedule(), "the selected server has no rule, another one has")

        let result = await f.refresher.run(now: now)
        #expect(result.refreshed)
        #expect(result.notifications.map(\.deepLinkURL) == [DeepLinkRoute.site(profileID: second.id, siteID: 3).url])
        // The selected server's overview, then the one with a rule; a server without rules is not asked.
        let hosts = await transport.recordedRequests().compactMap { $0.url?.host() }
        #expect(hosts == ["alerts.example.com", "second.example.com", "second.example.com"])
        #expect(f.cache.loadOverview(profileID: second.id, period: .today)?.sites.first?.visits == 900)
        #expect(await f.refresher.run(now: now.addingTimeInterval(1800)).notifications.isEmpty, "once a day")
    }

    @Test func demoModeAndFailuresPostNothing() async throws {
        let transport = makeTransport()
        let f = try fixture(transport)
        defer { f.container.cleanup() }
        try f.store.saveRules([AlertRule(profileID: f.profile.id, siteID: 3, kind: .spike(percent: 50))])
        _ = try f.registry.setDemoMode(true)
        let demo = await f.refresher.run(now: now)
        #expect(demo.refreshed == false)
        #expect(demo.notifications.isEmpty)
        #expect(await transport.recordedRequests().isEmpty)

        let failing = makeTransport(fail: true)
        let g = try fixture(failing)
        defer { g.container.cleanup() }
        try g.store.saveRules([AlertRule(profileID: g.profile.id, siteID: 3, kind: .spike(percent: 50))])
        let failed = await g.refresher.run(now: now)
        #expect(failed.refreshed == false)
        #expect(failed.notifications.isEmpty)
        #expect(g.store.loadRules().first?.lastFiredDay == nil)
    }

    @Test func shouldScheduleOnlyForLiveServersWithRules() throws {
        let f = try fixture(makeTransport())
        defer { f.container.cleanup() }
        #expect(f.refresher.shouldSchedule() == false)
        try f.store.saveRules([AlertRule(profileID: f.profile.id, siteID: 3, kind: .drop(percent: 50))])
        #expect(f.refresher.shouldSchedule())
        _ = try f.registry.setDemoMode(true)
        #expect(f.refresher.shouldSchedule() == false)
    }

    // MARK: - N1.3 More alert types

    /// A server whose answers a test can change between runs.
    private final class Server: @unchecked Sendable {
        private let lock = NSLock()
        private var _conversions: Int?
        private var _overview = ""
        private var _series = ""
        private var _historyFails = false
        private var _onGoals: (@Sendable () -> Void)?
        var conversions: Int? { get { lock.withLock { _conversions } } set { lock.withLock { _conversions = newValue } } }
        var overview: String { get { lock.withLock { _overview } } set { lock.withLock { _overview = newValue } } }
        var series: String { get { lock.withLock { _series } } set { lock.withLock { _series = newValue } } }
        var historyFails: Bool { get { lock.withLock { _historyFails } } set { lock.withLock { _historyFails = newValue } } }

        var onGoals: (@Sendable () -> Void)? { get { lock.withLock { _onGoals } } set { lock.withLock { _onGoals = newValue } } }

        func transport() -> MockHTTPTransport {
            MockHTTPTransport { [self] request in
                switch queryDictionary(from: request.url)["method"] {
                case "MultiSites.getAll": return (Data(overview.utf8), 200)
                case "VisitsSummary.get":
                    if historyFails { throw URLError(.timedOut) }
                    return (Data(series.utf8), 200)
                case "Goals.get":
                    onGoals?()
                    guard let conversions else { throw URLError(.timedOut) }
                    return (Data(#"{"nb_conversions":"\#(conversions)"}"#.utf8), 200)
                default: return (Data("[]".utf8), 200)
                }
            }
        }
    }

    private func site(_ id: Int, visits: Int?, previous: Int = 400) -> String {
        let visitsField = visits.map { #""nb_visits":\#($0),"# } ?? ""
        return #"{"idsite":"\#(id)","label":"Site \#(id)","main_url":"https://s\#(id).example.com",\#(visitsField)"previous_nb_visits":\#(previous)}"#
    }

    private func series(days: Int, visits: Int, empty: Set<Int> = []) -> String {
        "{" + (1 ... days).map { offset -> String in
            let key = AlertEvaluator.dayKey(Self.utc.date(byAdding: .day, value: -offset, to: now)!, calendar: Self.utc)
            return "\"\(key)\":" + (empty.contains(offset) ? "[]" : "{\"nb_visits\":\(visits)}")
        }.joined(separator: ",") + "}"
    }

    private func queries(_ transport: MockHTTPTransport, method: String) async -> [[String: String]] {
        await transport.recordedRequests().map { queryDictionary(from: $0.url) }.filter { $0["method"] == method }
    }

    @Test func refresherRequestsLast31() async throws {
        let server = Server()
        server.overview = "[\(site(3, visits: 900))]"
        server.series = series(days: 30, visits: 400)
        let transport = server.transport()
        let f = try fixture(transport)
        defer { f.container.cleanup() }
        try f.store.saveRules([AlertRule(profileID: f.profile.id, siteID: 3, kind: .record)])
        let result = await f.refresher.run(now: now)
        #expect(result.notifications.count == 1)
        let history = await queries(transport, method: "VisitsSummary.get")
        #expect(history.map { $0["date"] } == ["last31"])
        #expect(history.first?["period"] == "day")
        #expect(await f.refresher.run(now: now.addingTimeInterval(1800)).notifications.isEmpty)
        #expect(await queries(transport, method: "VisitsSummary.get").count == 1)
    }

    /// 1.0 cached 15 days under the same day key; after an update they are not a record's 28 days.
    @Test func shortHistoryCachedBy10IsReloaded() async throws {
        let server = Server()
        server.overview = "[\(site(3, visits: 900))]"
        server.series = series(days: 30, visits: 1000)
        server.historyFails = true
        let transport = server.transport()
        let f = try fixture(transport)
        defer { f.container.cleanup() }
        let points = (1 ... 14).map { offset -> String in
            let key = AlertEvaluator.dayKey(Self.utc.date(byAdding: .day, value: -offset, to: now)!, calendar: Self.utc)
            return #"{"id":"\#(key)","visits":400,"dateKey":"\#(key)"}"#
        }.joined(separator: ",")
        try Data(#"{"dayKey":"2025-12-17","points":[\#(points)]}"#.utf8)
            .write(to: f.container.url.appendingPathComponent("alert-history-\(f.profile.id.uuidString)-3.json"))
        let record = AlertRule(profileID: f.profile.id, siteID: 3, kind: .record)
        try f.store.saveRules([record])

        // The reload fails: no record from 14 days. A spike rule can still use them.
        #expect(await f.refresher.run(now: now).notifications.isEmpty)
        try f.store.saveRules([record, AlertRule(profileID: f.profile.id, siteID: 3, kind: .spike(percent: 50))])
        #expect(await f.refresher.run(now: now).notifications.count == 1)

        // The reload works: 900 is no record against 1000, and the long history is now cached.
        server.historyFails = false
        #expect(await f.refresher.run(now: now).notifications.isEmpty)
        #expect(f.store.loadHistory(profileID: f.profile.id, siteID: 3)?.points.count == 30)
    }

    @Test func noTrafficNeedsAZeroFromTheServer() async throws {
        let server = Server()
        server.series = series(days: 30, visits: 400)
        let f = try fixture(server.transport())
        defer { f.container.cleanup() }
        try f.store.saveRules([AlertRule(profileID: f.profile.id, siteID: 3, kind: .noTraffic)])

        server.overview = "[\(site(4, visits: 0))]" // the site is missing
        #expect(await f.refresher.run(now: now).notifications.isEmpty)
        server.overview = "[\(site(3, visits: nil))]" // no number
        #expect(await f.refresher.run(now: now).notifications.isEmpty)
        server.overview = "[\(site(3, visits: 0))]"
        #expect(await f.refresher.run(now: now).notifications.count == 1)
        #expect(await f.refresher.run(now: now.addingTimeInterval(1800)).notifications.isEmpty)
    }

    @Test func anEmptyBucketYesterdayIsNoTraffic() async throws {
        let server = Server()
        server.overview = "[\(site(3, visits: 7))]"
        server.series = series(days: 30, visits: 400, empty: [1])
        let f = try fixture(server.transport())
        defer { f.container.cleanup() }
        try f.store.saveRules([AlertRule(profileID: f.profile.id, siteID: 3, kind: .noTraffic)])
        #expect(await f.refresher.run(now: now).notifications.first?.identifier.hasSuffix("2025-12-16") == true)
    }

    /// The overview is sorted by today's visits, so a site without any is at the very end.
    @Test func noTrafficForAllSitesFindsASilentSiteBeyondTheFirstTen() async throws {
        let server = Server()
        let busy = (10 ..< 25).map { site($0, visits: 500) }
        server.overview = "[" + (busy + [site(98, visits: 0, previous: 0), site(99, visits: 0, previous: 300)]).joined(separator: ",") + "]"
        server.series = series(days: 30, visits: 400)
        let transport = server.transport()
        let f = try fixture(transport)
        defer { f.container.cleanup() }
        try f.store.saveRules([AlertRule(profileID: f.profile.id, siteID: nil, kind: .noTraffic)])
        let result = await f.refresher.run(now: now)
        #expect(result.notifications.first?.title.contains("Site 99") == true)
        #expect(await queries(transport, method: "VisitsSummary.get").count <= BackgroundRefresher.maximumSitesPerRule)
    }

    @Test func goalRulesReportNewConversionsOnce() async throws {
        let server = Server()
        // The goal's site is far down the list.
        server.overview = "[" + ((10 ..< 25).map { site($0, visits: 500) } + [site(3, visits: 2)]).joined(separator: ",") + "]"
        server.conversions = 2
        let transport = server.transport()
        let f = try fixture(transport)
        defer { f.container.cleanup() }
        let rule = AlertRule(profileID: f.profile.id, siteID: 3, kind: .goalConversions(goalID: 7))
        try f.store.saveRules([rule])

        #expect(await f.refresher.run(now: now).notifications.count == 1)
        let request = try #require(await queries(transport, method: "Goals.get").first)
        #expect(request["idSite"] == "3")
        #expect(request["idGoal"] == "7")
        #expect(request["period"] == "day")
        #expect(request["date"] == "today")
        #expect(await queries(transport, method: "VisitsSummary.get").isEmpty)
        #expect(await f.refresher.run(now: now).notifications.isEmpty)

        // A failed request leaves the state alone.
        server.conversions = nil
        #expect(await f.refresher.run(now: now).notifications.isEmpty)
        #expect(f.store.loadGoalState(ruleID: rule.id) == GoalAlertState(dayKey: "2025-12-17", count: 2))

        // Fewer: stored silently. More again: reported, also a second time on the same day.
        server.conversions = 1
        #expect(await f.refresher.run(now: now).notifications.isEmpty)
        #expect(f.store.loadGoalState(ruleID: rule.id)?.count == 1)
        server.conversions = 3
        #expect(await f.refresher.run(now: now).notifications.count == 1)
        #expect(f.store.loadRules() == [rule], "lastFiredDay is not used")
    }

    @Test func goalRulesForTheSameGoalShareOneRequest() async throws {
        let server = Server()
        server.overview = "[\(site(3, visits: 2))]"
        let transport = server.transport()
        let f = try fixture(transport)
        defer { f.container.cleanup() }
        try f.store.saveRules([7, 7, nil].map { AlertRule(profileID: f.profile.id, siteID: 3, kind: .goalConversions(goalID: $0)) })
        // Failing, then answering: one request per goal and run either way.
        #expect(await f.refresher.run(now: now).notifications.isEmpty)
        #expect(await queries(transport, method: "Goals.get").count == 2)
        server.conversions = 1
        #expect(await f.refresher.run(now: now).notifications.count == 3)
        let goals = await queries(transport, method: "Goals.get")
        #expect(goals.count == 4)
        #expect(goals.filter { $0["idGoal"] == "7" }.count == 2)
    }

    @Test func rulesChangedDuringARunAreKept() async throws {
        let server = Server()
        server.overview = "[\(site(3, visits: 900))]"
        server.series = series(days: 30, visits: 400)
        server.conversions = 4
        let f = try fixture(server.transport())
        defer { f.container.cleanup() }
        let spike = AlertRule(profileID: f.profile.id, siteID: 3, kind: .spike(percent: 50))
        let goal = AlertRule(profileID: f.profile.id, siteID: 3, kind: .goalConversions(goalID: nil))
        let added = AlertRule(profileID: f.profile.id, siteID: 3, kind: .drop(percent: 50))
        try f.store.saveRules([spike, goal])
        // While the run waits for the server, the user deletes the goal rule and adds another one.
        let store = f.store
        server.onGoals = { try? store.saveRules([spike, added]) }

        let result = await f.refresher.run(now: now)
        #expect(result.notifications.map(\.title) == ["Traffic spike: Site 3"], "Nothing for the deleted rule")
        #expect(f.store.loadRules().map(\.id) == [spike.id, added.id])
        #expect(f.store.loadRules().first?.lastFiredDay == "2025-12-17")
        #expect(f.store.loadGoalState(ruleID: goal.id) == nil)
    }

    // MARK: - N1.3 fix round 1

    /// Answers like `Server`, but asynchronously, so that a request can hang until it is cancelled.
    private actor SlowTransport: HTTPTransport {
        private let answers: MockHTTPTransport
        private var hanging: @Sendable ([String: String]) -> Bool
        private(set) var queries: [[String: String]] = []

        init(_ answers: MockHTTPTransport, hanging: @escaping @Sendable ([String: String]) -> Bool) {
            self.answers = answers
            self.hanging = hanging
        }

        func recover() {
            hanging = { _ in false }
            queries = []
        }

        func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let query = queryDictionary(from: request.url)
            queries.append(query)
            if hanging(query) {
                try await Task.sleep(for: .seconds(60))
            }
            return try await answers.data(for: request)
        }
    }

    /// A deadline that passes once so many requests were answered, whatever the machine's speed.
    private actor DeadlineAfterAnswers {
        private let count: Int
        private var answered = 0
        private(set) var deadlines: [ContinuousClock.Instant] = []

        init(_ count: Int) {
            self.count = count
        }

        func takeAnswer() {
            answered += 1
        }

        func wait(for deadline: ContinuousClock.Instant) async {
            deadlines.append(deadline)
            while answered < count, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
    }

    private static let zurich: Calendar = {
        var calendar = utc
        calendar.timeZone = TimeZone(identifier: "Europe/Zurich")!
        return calendar
    }()

    private func date(_ iso: String) throws -> Date {
        try #require(ISO8601DateFormatter().date(from: iso))
    }

    @Test func aMissingConversionCountIsNotZero() async throws {
        let answer = Server()
        answer.overview = "[\(site(3, visits: 2))]"
        let transport = MockHTTPTransport { request in
            queryDictionary(from: request.url)["method"] == "Goals.get"
                ? (Data(answer.series.utf8), 200) : (Data(answer.overview.utf8), 200)
        }
        let f = try fixture(transport)
        defer { f.container.cleanup() }
        let rule = AlertRule(profileID: f.profile.id, siteID: 3, kind: .goalConversions(goalID: nil))
        try f.store.saveRules([rule])
        var notifications = 0
        for body in [#"{"nb_conversions":5}"#, "{}", #"{"nb_conversions":null}"#, #"{"nb_conversions":"5"}"#] {
            answer.series = body
            notifications += await f.refresher.run(now: now).notifications.count
            #expect(f.store.loadGoalState(ruleID: rule.id)?.count == 5)
        }
        #expect(notifications == 1)
        // `[]` is Matomo's way to say none.
        answer.series = "[]"
        #expect(await f.refresher.run(now: now).notifications.isEmpty)
        #expect(f.store.loadGoalState(ruleID: rule.id)?.count == 0)
    }

    @Test func aDayWithoutAVisitCountIsUnknown() async throws {
        let server = Server()
        server.overview = "[\(site(3, visits: 7))]"
        server.series = series(days: 30, visits: 400, empty: [1]).replacingOccurrences(of: "[]", with: #"{"nb_actions":3}"#)
        let f = try fixture(server.transport())
        defer { f.container.cleanup() }
        try f.store.saveRules([.noTraffic, .drop(percent: 50)].map { AlertRule(profileID: f.profile.id, siteID: 3, kind: $0) })
        #expect(await f.refresher.run(now: now).notifications.isEmpty)
        #expect(f.store.loadHistory(profileID: f.profile.id, siteID: 3)?.points.count == 29)
    }

    @Test func aHangingRequestStopsNoOtherRuleAndGoesFirstNextTime() async throws {
        let server = Server()
        server.overview = "[\(site(3, visits: 900))]"
        server.series = series(days: 30, visits: 400)
        server.conversions = 2
        let transport = SlowTransport(server.transport()) { $0["idGoal"] == "9" }
        let f = try fixture(transport)
        defer { f.container.cleanup() }
        var refresher = f.refresher
        let timeLimit = Duration.milliseconds(400)
        refresher.timeLimit = timeLimit
        // The time is up as soon as every rule but the hanging one has its answer.
        let deadline = DeadlineAfterAnswers(3)
        refresher.waitForDeadline = { await deadline.wait(for: $0) }
        refresher.onAnswer = { _ in await deadline.takeAnswer() }
        let kinds: [AlertRule.Kind] = [
            .goalConversions(goalID: 7), .goalConversions(goalID: 9), .goalConversions(goalID: 8), .spike(percent: 50),
        ]
        let rules = kinds.map { AlertRule(profileID: f.profile.id, siteID: 3, kind: $0) }
        try f.store.saveRules(rules)

        let clock = ContinuousClock()
        let start = clock.now
        let first = await refresher.run(now: now)
        #expect(clock.now - start < .seconds(10))
        let deadlines = await deadline.deadlines
        #expect(!deadlines.isEmpty)
        #expect(deadlines.allSatisfy { $0 >= start + timeLimit && $0 <= clock.now + timeLimit })
        #expect(first.refreshed)
        #expect(first.notifications.count == 3)
        #expect(f.store.loadGoalState(ruleID: rules[1].id) == nil)

        await transport.recover()
        refresher.timeLimit = .seconds(20)
        refresher.waitForDeadline = f.refresher.waitForDeadline
        refresher.maximumConcurrentRequests = 1
        #expect(await refresher.run(now: now).notifications.count == 1)
        #expect(await transport.queries.compactMap { $0["idGoal"] } == ["9", "7", "8"])
        // Served: back to the usual order.
        await transport.recover()
        _ = await refresher.run(now: now)
        #expect(await transport.queries.compactMap { $0["idGoal"] } == ["7", "9", "8"])
    }

    /// Requests that never got a turn go before the one that used up the time, so it can't starve them.
    @Test func requestsThatNeverStartedGoBeforeTheOneThatHung() async throws {
        let server = Server()
        server.overview = "[\(site(3, visits: 900))]"
        server.conversions = 2
        let transport = SlowTransport(server.transport()) { $0["idGoal"] == "1" }
        let f = try fixture(transport)
        defer { f.container.cleanup() }
        var refresher = f.refresher
        // The time runs out once the hanging request was sent; nothing is answered before.
        refresher.waitForDeadline = { _ in
            while await !transport.queries.contains(where: { $0["idGoal"] == "1" }), !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        refresher.maximumConcurrentRequests = 1
        try f.store.saveRules([1, 2, 3].map { AlertRule(profileID: f.profile.id, siteID: 3, kind: .goalConversions(goalID: $0)) })
        #expect(await refresher.run(now: now).notifications.isEmpty)
        #expect(await transport.queries.compactMap { $0["idGoal"] } == ["1"])
        await transport.recover()
        refresher.waitForDeadline = f.refresher.waitForDeadline
        #expect(await refresher.run(now: now).notifications.count == 3)
        #expect(await transport.queries.compactMap { $0["idGoal"] } == ["2", "3", "1"])
    }

    /// iOS ends the task early: what was running counts as skipped, not as answered.
    @Test func aCancelledRunKeepsItsRequestsForTheNextOne() async throws {
        let server = Server()
        server.overview = "[\(site(3, visits: 900))]"
        server.conversions = 2
        let transport = SlowTransport(server.transport()) { $0["idGoal"] != nil }
        let f = try fixture(transport)
        defer { f.container.cleanup() }
        try f.store.saveRules([1, 2, 3, 4, 5, 6].map { AlertRule(profileID: f.profile.id, siteID: 3, kind: .goalConversions(goalID: $0)) })
        let refresher = f.refresher
        let now = now
        let run = Task { await refresher.run(now: now) }
        while await transport.queries.filter({ $0["idGoal"] != nil }).count < 4 {
            try await Task.sleep(for: .milliseconds(5))
        }
        run.cancel()
        #expect(await run.value.notifications.isEmpty)
        let skipped = f.store.loadRunState(profileID: f.profile.id).skipped ?? []
        #expect(Set(skipped) == Set((1 ... 6).map { "goal-3-\($0)" }))
    }

    @Test func aHangingOverviewEndsAtTheTimeLimit() async throws {
        let f = try fixture(SlowTransport(Server().transport()) { _ in true })
        defer { f.container.cleanup() }
        var refresher = f.refresher
        refresher.timeLimit = .milliseconds(200)
        #expect(await refresher.run(now: now) == .nothing)
    }

    @Test func aUTCSiteOnAZurichPhoneRepeatsNoGoalAlertAroundMidnight() async throws {
        let server = Server()
        server.overview = "[\(site(3, visits: 2))]"
        server.conversions = 12
        let f = try fixture(server.transport(), calendar: Self.zurich)
        defer { f.container.cleanup() }
        let rule = AlertRule(profileID: f.profile.id, siteID: 3, kind: .goalConversions(goalID: nil))
        try f.store.saveRules([rule])
        #expect(await f.refresher.run(now: try date("2025-12-16T22:30:00Z")).notifications.count == 1)
        // 00:30 in Zurich, still 16 December for the site.
        #expect(await f.refresher.run(now: try date("2025-12-16T23:30:00Z")).notifications.isEmpty)
        #expect(f.store.loadGoalState(ruleID: rule.id) == GoalAlertState(dayKey: "2025-12-16", count: 12))
        // The site's new day starts from 0.
        server.conversions = 1
        #expect(await f.refresher.run(now: try date("2025-12-17T00:30:00Z")).notifications.count == 1)
    }

    @Test func aSiteWestOfThePhoneHasNoFalseQuietYesterday() async throws {
        let server = Server()
        server.overview = "[\(site(3, visits: 0))]"
        // 16 December has no visits yet: in Los Angeles that day is still running.
        server.series = series(days: 30, visits: 400, empty: [1])
        let f = try fixture(server.transport(), sites: Self.listed("America/Los_Angeles"), calendar: Self.zurich)
        defer { f.container.cleanup() }
        try f.store.saveRules([AlertRule(profileID: f.profile.id, siteID: 3, kind: .noTraffic)])
        // 00:30 on the 17th in Zurich, 15:30 on the 16th at the site: noon has passed only there.
        #expect(await f.refresher.run(now: try date("2025-12-16T23:30:00Z")).notifications.isEmpty)
        #expect(f.store.loadHistory(profileID: f.profile.id, siteID: 3)?.dayKey == "2025-12-16")
        // 13:00 in Zurich, 04:00 on the 17th at the site: yesterday is over there now and was silent.
        let next = await f.refresher.run(now: try date("2025-12-17T12:00:00Z")).notifications
        #expect(next.first?.identifier.hasSuffix("2025-12-16") == true)
        #expect(f.store.loadRules().first?.lastFiredDay == "2025-12-17")
    }

    @Test func aSiteListWithoutZonesIsRefreshedOncePerDay() async throws {
        let server = Server()
        server.overview = "[\(site(3, visits: 2))]"
        let list = Server()
        list.series = "broken"
        let transport = MockHTTPTransport { request in
            switch queryDictionary(from: request.url)["method"] {
            case "SitesManager.getSitesWithAtLeastViewAccess": (Data(list.series.utf8), 200)
            case "Goals.get": (Data(#"{"nb_conversions":12}"#.utf8), 200)
            default: (Data(server.overview.utf8), 200)
            }
        }
        let f = try fixture(transport, sites: Self.listed(nil), calendar: Self.zurich)
        defer { f.container.cleanup() }
        func lists() async -> Int { await queries(transport, method: "SitesManager.getSitesWithAtLeastViewAccess").count }

        // Without rules nobody needs the zones.
        _ = await f.refresher.run(now: now)
        #expect(await lists() == 0)
        try f.store.saveRules([AlertRule(profileID: f.profile.id, siteID: 3, kind: .goalConversions(goalID: nil))])
        // A failure is no error, and isn't repeated the same day.
        #expect(await f.refresher.run(now: now).notifications.count == 1)
        _ = await f.refresher.run(now: now)
        #expect(await lists() == 1)

        list.series = #"[{"idsite":"3","name":"Shop","main_url":"https://shop.example.com","currency":"CHF","timezone":"UTC"}]"#
        _ = await f.refresher.run(now: now.addingTimeInterval(86_400))
        #expect(await lists() == 2)
        let cached = f.cache.loadSites(for: f.profile.id)
        #expect(cached.first?.timezone == "UTC")
        #expect(cached.count == Self.listed(nil).count)
    }

    /// Someone can change a site's zone in Matomo. The list is asked for again about once a week.
    @Test func aCompleteSiteListIsRefreshedAboutWeeklyAndTheListedValuesWin() async throws {
        let list = Server()
        list.series = "broken"
        let transport = MockHTTPTransport { [overview = "[\(site(3, visits: 2))]"] request in
            queryDictionary(from: request.url)["method"] == "SitesManager.getSitesWithAtLeastViewAccess"
                ? (Data(list.series.utf8), 200) : (Data(overview.utf8), 200)
        }
        let f = try fixture(transport)
        defer { f.container.cleanup() }
        try f.store.saveRules([AlertRule(profileID: f.profile.id, siteID: 3, kind: .goalConversions(goalID: nil))])
        func lists() async -> Int { await queries(transport, method: "SitesManager.getSitesWithAtLeastViewAccess").count }
        func run(day: Int) async { _ = await f.refresher.run(now: now.addingTimeInterval(Double(day) * 86_400)) }

        for day in 0 ... 6 { await run(day: day) }
        #expect(await lists() == 0, "complete and new enough")
        await run(day: 7)
        await run(day: 7)
        #expect(await lists() == 1, "asked once; the answer was unusable")
        #expect(f.cache.loadSites(for: f.profile.id).first?.timezone == "UTC")

        list.series = #"[{"idsite":3,"name":"New name","main_url":"https://new.example.com","currency":"EUR","timezone":"Europe/Zurich"}]"#
        await run(day: 8)
        #expect(await lists() == 2, "a failure is repeated the next day, not the next week")
        #expect(f.cache.loadSites(for: f.profile.id).first
            == MatomoSite(id: 3, name: "New name", mainURL: "https://new.example.com", currency: "EUR", timezone: "Europe/Zurich"))
        #expect(f.cache.loadSites(for: f.profile.id).count == Self.listed("UTC").count)
        for day in 9 ... 14 { await run(day: day) }
        #expect(await lists() == 2)
        await run(day: 15)
        #expect(await lists() == 3)
    }

    /// Deleting a server removes its files; a pass that is still waiting for it must not bring them back.
    @Test func aServerDeletedDuringARunLeavesNoFiles() async throws {
        for deletingRequest in ["MultiSites.getAll", "SitesManager.getSitesWithAtLeastViewAccess", "VisitsSummary.get", "Goals.get"] {
            final class Hook: @unchecked Sendable { var action: (() -> Void)? }
            let hook = Hook()
            let answers = Server()
            answers.overview = "[\(site(3, visits: 900))]"
            answers.series = series(days: 30, visits: 400)
            answers.conversions = 2
            let inner = answers.transport()
            struct Transport: HTTPTransport {
                let inner: MockHTTPTransport, hook: Hook, method: String
                func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                    let method = queryDictionary(from: request.url)["method"]
                    if method == self.method { hook.action?() }
                    if method == "SitesManager.getSitesWithAtLeastViewAccess" {
                        let body = #"[{"idsite":3,"name":"Shop","main_url":"https://shop.example.com","timezone":"UTC"}]"#
                        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                    }
                    return try await inner.data(for: request)
                }
            }
            let f = try fixture(Transport(inner: inner, hook: hook, method: deletingRequest), sites: Self.listed(nil))
            defer { f.container.cleanup() }
            try f.store.saveRules([.spike(percent: 50), .goalConversions(goalID: nil)].map { AlertRule(profileID: f.profile.id, siteID: 3, kind: $0) })
            hook.action = { [registry = f.registry, cache = f.cache, store = f.store, id = f.profile.id] in
                _ = try? registry.deleteProfile(id: id, tokenStore: InMemoryTokenStore(), snapshotCache: cache)
                try? store.removeAll(for: id)
            }
            let result = await f.refresher.run(now: now)
            #expect(result.notifications.isEmpty, "\(deletingRequest)")
            let files = FileManager.default.enumerator(atPath: f.container.url.path)?.compactMap { $0 as? String } ?? []
            #expect(files.filter { $0.contains(f.profile.id.uuidString) } == [], "\(deletingRequest)")
        }
    }

    /// What the old address or token answered is not the edited server's; the next pass asks that one.
    @Test(arguments: ["address", "token", "name"])
    func aServerEditedDuringARunGetsNoAnswersOfTheOldOne(change: String) async throws {
        for editingRequest in ["MultiSites.getAll", "SitesManager.getSitesWithAtLeastViewAccess", "VisitsSummary.get", "Goals.get"] {
            final class Hook: @unchecked Sendable { var action: (() -> Void)? }
            let hook = Hook()
            let transport = MockHTTPTransport { [overview = "[\(site(3, visits: 900))]", history = series(days: 30, visits: 400)] request in
                let method = queryDictionary(from: request.url)["method"]
                if method == editingRequest { hook.action?() }
                return switch method {
                case "MultiSites.getAll": (Data(overview.utf8), 200)
                case "VisitsSummary.get": (Data(history.utf8), 200)
                case "Goals.get": (Data(#"{"nb_conversions":4}"#.utf8), 200)
                default: (Data(#"[{"idsite":3,"name":"Old","main_url":"https://old.example.com","timezone":"UTC"}]"#.utf8), 200)
                }
            }
            let f = try fixture(transport, sites: Self.listed(nil))
            defer { f.container.cleanup() }
            let goal = AlertRule(profileID: f.profile.id, siteID: 3, kind: .goalConversions(goalID: nil))
            try f.store.saveRules([AlertRule(profileID: f.profile.id, siteID: 3, kind: .spike(percent: 50)), goal])
            hook.action = { [registry = f.registry, tokens = f.tokens, old = f.profile] in
                if change == "token" {
                    try? tokens.save(token: "new-tok", for: old.id)
                } else {
                    _ = try? registry.upsert(ServerProfile(
                        id: old.id, name: change == "name" ? "Renamed" : old.name,
                        baseURL: change == "address" ? URL(string: "https://moved.example.com")! : old.baseURL,
                        authStyle: old.authStyle, allowInsecureHTTP: old.allowInsecureHTTP, createdAt: old.createdAt
                    ), activate: true)
                }
            }
            let isKept = change == "name"
            let result = await f.refresher.run(now: now)
            #expect(result.notifications.count == (isKept ? 2 : 0), "\(editingRequest)")
            #expect((f.store.loadGoalState(ruleID: goal.id) != nil) == isKept, "\(editingRequest)")
            #expect((f.store.loadHistory(profileID: f.profile.id, siteID: 3, metric: .visits) != nil) == isKept, "\(editingRequest)")
            if editingRequest == "MultiSites.getAll" {
                #expect((f.cache.loadOverview(profileID: f.profile.id, period: .today) != nil) == isKept)
            }
            if editingRequest == "SitesManager.getSitesWithAtLeastViewAccess" {
                #expect(f.cache.loadSites(for: f.profile.id).first?.name == (isKept ? "Old" : "Site 3"))
            }
        }
    }

    /// An empty answer is no proof that the sites are gone: the widgets go on with those they know.
    @Test func anEmptyOverviewDoesNotReplaceAGoodOne() async throws {
        let server = Server()
        server.overview = "[\(site(3, visits: 900))]"
        let f = try fixture(server.transport())
        defer { f.container.cleanup() }
        _ = await f.refresher.run(now: now)
        server.overview = "[]"
        _ = await f.refresher.run(now: now.addingTimeInterval(3600))
        let cached = try #require(f.cache.loadOverview(profileID: f.profile.id, period: .today))
        #expect(cached.sites.map(\.id) == [3])
        #expect(cached.fetchedAt == now)
    }

    /// Matomo's days are Gregorian, whatever calendar the device shows.
    @Test func alertsWorkOnADeviceWithABuddhistOrJapaneseCalendar() async throws {
        for identifier in [Calendar.Identifier.buddhist, .japanese] {
            var calendar = Calendar(identifier: identifier)
            calendar.timeZone = Self.utc.timeZone
            for zone in ["UTC", nil] {
                let f = try fixture(makeTransport(), sites: Self.listed(zone), calendar: calendar)
                defer { f.container.cleanup() }
                try f.store.saveRules([AlertRule(profileID: f.profile.id, siteID: 3, kind: .spike(percent: 50))])
                #expect(await f.refresher.run(now: now).notifications.count == 1, "\(identifier) \(zone ?? "no zone")")
                #expect(f.store.loadRules().first?.lastFiredDay == "2025-12-17")
                #expect(await f.refresher.run(now: now).notifications.isEmpty)
            }
        }
    }

    @Test func aFailedWritePostsNothingUntilItIsStored() async throws {
        let server = Server()
        server.overview = "[\(site(3, visits: 900))]"
        server.series = series(days: 30, visits: 400)
        server.conversions = 4
        let f = try fixture(server.transport())
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.container.url.path)
            f.container.cleanup()
        }
        try f.store.saveRules([.spike(percent: 50), .goalConversions(goalID: nil)].map { AlertRule(profileID: f.profile.id, siteID: 3, kind: $0) })
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: f.container.url.path)
        #expect(await f.refresher.run(now: now).notifications.isEmpty)
        #expect(await f.refresher.run(now: now).notifications.isEmpty)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.container.url.path)
        #expect(await f.refresher.run(now: now).notifications.count == 2)
        #expect(await f.refresher.run(now: now).notifications.isEmpty)
    }

    /// Sites silent on both days look alike in the overview; a known usual level puts the bigger first.
    @Test func silentSitesWithAKnownUsualLevelComeFirst() async throws {
        let server = Server()
        let silent = (10 ..< 25).map { site($0, visits: 0, previous: 0) } + [site(99, visits: 0, previous: 0)]
        server.overview = "[" + silent.joined(separator: ",") + "]"
        server.series = series(days: 30, visits: 10)
        let f = try fixture(server.transport())
        defer { f.container.cleanup() }
        let points = (1 ... 30).map { offset in
            SparklinePoint(dateKey: AlertEvaluator.dayKey(Self.utc.date(byAdding: .day, value: -offset, to: now)!, calendar: Self.utc), visits: 400)
        }
        try f.store.saveHistory(.init(dayKey: "2025-12-17", points: points, days: 31), profileID: f.profile.id, siteID: 99)
        try f.store.saveRules([AlertRule(profileID: f.profile.id, siteID: nil, kind: .noTraffic)])
        #expect(await f.refresher.run(now: now).notifications.first?.title.contains("Site 99") == true)
    }

    // MARK: - P2.4 New referrer, 404 spike, slow pages

    /// A server for the three kinds, whose answers a test can change between runs. `nil`: the request fails.
    private final class WatchedServer: @unchecked Sendable {
        private let lock = NSLock()
        private var answers: [String: String] = [:]

        /// By method, with ":range" for the 30 days of the websites.
        subscript(_ name: String) -> String? {
            get { lock.withLock { answers[name] } }
            set { lock.withLock { answers[name] = newValue } }
        }

        func transport() -> MockHTTPTransport {
            MockHTTPTransport { [self] request in
                let query = queryDictionary(from: request.url)
                let method = query["method"] ?? ""
                let name = method == "Referrers.getWebsites" && query["period"] == "range" ? method + ":range" : method
                guard let answer = self[name] else { throw URLError(.timedOut) }
                return (Data(answer.utf8), 200)
            }
        }
    }

    private func websites(_ rows: [(String, Int)]) -> String {
        "[" + rows.map { #"{"label":"\#($0.0)","nb_visits":\#($0.1)}"# }.joined(separator: ",") + "]"
    }

    /// One value for each day up to `last` (today, 2025-12-17, unless given), oldest first.
    private func byDay(_ values: [String], until last: Date? = nil) -> String {
        "{" + values.reversed().enumerated().map { offset, value in
            let key = AlertEvaluator.dayKey(Self.utc.date(byAdding: .day, value: -offset, to: last ?? now)!, calendar: Self.utc)
            return "\"\(key)\":\(value)"
        }.reversed().joined(separator: ",") + "}"
    }

    private func notFoundDays(usual: Int, today: Int) -> String {
        byDay(Array(repeating: #"[{"label":" 404","nb_hits":\#(usual)}]"#, count: 14) + [#"[{"label":" 404","nb_hits":\#(today)}]"#])
    }

    private func speedDays(usual: Double, yesterday: Double) -> String {
        byDay((Array(repeating: usual, count: 14) + [yesterday, 1]).map { #"{"avg_page_load_time":\#($0)}"# })
    }

    private func watchedRules(_ f: Fixture) -> [AlertRule] {
        [AlertRule.Kind.newReferrer, .notFound, .slowPages].map { AlertRule(profileID: f.profile.id, siteID: 3, kind: $0) }
    }

    @Test func newKindsAskForTheirReportsAndFireOnce() async throws {
        let server = WatchedServer()
        server["MultiSites.getAll"] = "[\(site(3, visits: 900))]"
        server["Referrers.getWebsites"] = websites([("example.org", 40)])
        server["Referrers.getWebsites:range"] = websites([("example.org", 900), ("blog.example.com", 12)])
        server["Actions.getPageTitles"] = notFoundDays(usual: 4, today: 37)
        server["PagePerformance.get"] = speedDays(usual: 1.9, yesterday: 3.4)
        let transport = server.transport()
        let f = try fixture(transport)
        defer { f.container.cleanup() }
        let rules = watchedRules(f)
        try f.store.saveRules(rules)
        // One at a time, so that the order can be told.
        var refresher = f.refresher
        refresher.maximumConcurrentRequests = 1

        // The first run learns the websites; the other two need no first run.
        let first = await refresher.run(now: now)
        #expect(first.notifications.map(\.title) == ["Pages not found: Site 3", "Slow pages: Site 3"])
        #expect(first.notifications.map(\.body) == [
            "37 pages not found today, usually 4 a day.", "Pages took 3.4 s on average yesterday, usually 1.9 s.",
        ])
        #expect(first.notifications.allSatisfy { $0.deepLinkURL == DeepLinkRoute.site(profileID: f.profile.id, siteID: 3).url })
        #expect(f.store.loadReferrerState(ruleID: rules[0].id) == ReferrerAlertState(known: ["blog.example.com", "example.org"]))
        #expect(f.store.loadRules().map(\.lastFiredDay) == [nil, "2025-12-17", "2025-12-17"])
        #expect(await methods(transport) == [
            "MultiSites.getAll", "Referrers.getWebsites", "Referrers.getWebsites", "Actions.getPageTitles", "PagePerformance.get",
        ])
        let today = try #require(await queries(transport, method: "Referrers.getWebsites").first)
        #expect(today["period"] == "day")
        #expect(today["date"] == "today")
        #expect(today["filter_limit"] == "50")
        let seed = try #require(await queries(transport, method: "Referrers.getWebsites").last)
        #expect(seed["period"] == "range")
        #expect(seed["date"] == "last30")
        #expect(seed["filter_limit"] == "500")
        #expect(await queries(transport, method: "Actions.getPageTitles").first?["date"] == "last15")
        #expect(await queries(transport, method: "PagePerformance.get").first?["date"] == "last16")
        #expect(await queries(transport, method: "VisitsSummary.get").isEmpty, "None of the three needs the daily visits")

        // A website that was not there before, and one that is too small to tell.
        server["Referrers.getWebsites"] = websites([("news.ycombinator.com", 48), ("example.org", 41), ("tiny.example", 2)])
        let second = await refresher.run(now: now.addingTimeInterval(1800))
        #expect(second.notifications.map(\.title) == ["New referrer: Site 3"])
        #expect(second.notifications.first?.body == "news.ycombinator.com sent 48 visits today.")
        #expect(f.store.loadRules().first?.lastFiredDay == nil, "lastFiredDay is not used")
        // The 30 days are asked for once, and a rule that fired today asks for nothing more that day.
        #expect(await methods(transport).dropFirst(5) == ["MultiSites.getAll", "Referrers.getWebsites"])

        // The same rows again: nothing, twice over.
        for _ in 0 ..< 2 {
            #expect(await refresher.run(now: now.addingTimeInterval(3600)).notifications.isEmpty)
        }
        // The small one was only noted; when it grows the same day it is announced, once.
        #expect(f.store.loadReferrerState(ruleID: rules[0].id)?.pending == ["tiny.example": "2025-12-17"])
        server["Referrers.getWebsites"] = websites([("tiny.example", 300), ("news.ycombinator.com", 48)])
        let grown = await refresher.run(now: now.addingTimeInterval(7200))
        #expect(grown.notifications.map(\.body) == ["tiny.example sent 300 visits today."])
        #expect(await refresher.run(now: now.addingTimeInterval(9000)).notifications.isEmpty)
        #expect(f.store.loadReferrerState(ruleID: rules[0].id)?.pending == nil)
        // The next day a rule can fire again. Yesterday's pages were fast.
        let tomorrow = now.addingTimeInterval(86_400)
        server["Actions.getPageTitles"] = byDay(Array(repeating: "[]", count: 14) + [#"[{"label":"404","nb_hits":"12"}]"#], until: tomorrow)
        let next = await refresher.run(now: tomorrow)
        #expect(next.notifications.map(\.body) == ["12 pages not found today, usually 1 a day."])
        #expect(f.store.loadRules().map(\.lastFiredDay) == [nil, "2025-12-18", "2025-12-17"])
    }

    @Test func refresherSkipsNewRequestsWhenOutOfTimeAndTakesThemFirstNextRun() async throws {
        let server = WatchedServer()
        server["MultiSites.getAll"] = "[\(site(3, visits: 900))]"
        server["VisitsSummary.get"] = series(days: 30, visits: 400)
        server["Referrers.getWebsites"] = websites([("example.org", 40)])
        server["Referrers.getWebsites:range"] = websites([("example.org", 900)])
        server["Actions.getPageTitles"] = notFoundDays(usual: 4, today: 37)
        server["PagePerformance.get"] = speedDays(usual: 1.9, yesterday: 3.4)
        let transport = SlowTransport(server.transport()) { $0["method"] == "VisitsSummary.get" }
        let f = try fixture(transport)
        defer { f.container.cleanup() }
        var refresher = f.refresher
        refresher.maximumConcurrentRequests = 1
        // The time runs out while the daily visits hang; nothing of the new kinds was sent by then.
        refresher.waitForDeadline = { _ in
            while await !transport.queries.contains(where: { $0["method"] == "VisitsSummary.get" }), !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        let rules = [AlertRule(profileID: f.profile.id, siteID: 3, kind: .spike(percent: 50))] + watchedRules(f)
        try f.store.saveRules(rules)

        let first = await refresher.run(now: now)
        #expect(first.refreshed)
        #expect(first.notifications.isEmpty)
        #expect(await transport.queries.compactMap { $0["method"] } == ["MultiSites.getAll", "VisitsSummary.get"])
        #expect(f.store.loadRunState(profileID: f.profile.id).skipped == ["ref-3", "refseed-3", "404-3", "speed-3", "history-3"])
        // Nothing was judged without an answer.
        #expect(f.store.loadReferrerState(ruleID: rules[1].id) == nil)
        #expect(f.store.loadRules() == rules)

        await transport.recover()
        refresher.waitForDeadline = f.refresher.waitForDeadline
        let second = await refresher.run(now: now)
        #expect(second.notifications.map(\.title) == ["Traffic spike: Site 3", "Pages not found: Site 3", "Slow pages: Site 3"])
        #expect(await transport.queries.compactMap { $0["method"] } == [
            "MultiSites.getAll", "Referrers.getWebsites", "Referrers.getWebsites", "Actions.getPageTitles", "PagePerformance.get",
            "VisitsSummary.get",
        ])
        #expect(await transport.queries.filter { $0["method"] == "Referrers.getWebsites" }.map { $0["period"] } == ["day", "range"])
        #expect(f.store.loadReferrerState(ruleID: rules[1].id) == ReferrerAlertState(known: ["example.org"]))
        #expect(f.store.loadRunState(profileID: f.profile.id).skipped == nil)
    }

    @Test func refresherLeavesRuleAloneWhenItsAnswerIsMissing() async throws {
        let server = WatchedServer()
        server["MultiSites.getAll"] = "[\(site(3, visits: 900))]"
        // Today's websites arrive, the 30 days don't; the other two reports fail.
        server["Referrers.getWebsites"] = websites([("news.ycombinator.com", 48)])
        let transport = server.transport()
        let f = try fixture(transport)
        defer { f.container.cleanup() }
        let rules = watchedRules(f)
        try f.store.saveRules(rules)

        #expect(await f.refresher.run(now: now).notifications.isEmpty)
        // Learning today's websites alone would announce every regular one tomorrow.
        #expect(f.store.loadReferrerState(ruleID: rules[0].id) == nil)
        #expect(f.store.loadRules() == rules)

        // A server without the plugin, and an answer that is no list of days: still left alone.
        server["Referrers.getWebsites:range"] = websites([("example.org", 900)])
        server["Actions.getPageTitles"] = #"{"result":"error","message":"The plugin Actions is not enabled."}"#
        server["PagePerformance.get"] = #""soon""#
        #expect(await f.refresher.run(now: now).notifications.isEmpty)
        #expect(f.store.loadReferrerState(ruleID: rules[0].id) == ReferrerAlertState(known: ["example.org", "news.ycombinator.com"]))
        #expect(f.store.loadRules() == rules)

        // The websites of today fail: what is known stays as it is.
        server["Referrers.getWebsites"] = nil
        server["Actions.getPageTitles"] = notFoundDays(usual: 4, today: 37)
        let third = await f.refresher.run(now: now)
        #expect(third.notifications.map(\.title) == ["Pages not found: Site 3"])
        #expect(f.store.loadReferrerState(ruleID: rules[0].id)?.known.count == 2)
        #expect(f.store.loadRules().map(\.lastFiredDay) == [nil, "2025-12-17", nil])
        // The 30 days are not asked for again once the rule has learnt.
        #expect(await queries(transport, method: "Referrers.getWebsites").filter { $0["period"] == "range" }.count == 2)
    }

    /// A rule deleted while the run waits gets no state file back, and no notification.
    @Test func aReferrerRuleDeletedDuringARunLeavesNoState() async throws {
        let server = WatchedServer()
        server["MultiSites.getAll"] = "[\(site(3, visits: 900))]"
        server["Referrers.getWebsites"] = websites([("news.ycombinator.com", 48)])
        let f = try fixture(server.transport())
        defer { f.container.cleanup() }
        let rule = AlertRule(profileID: f.profile.id, siteID: 3, kind: .newReferrer)
        try f.store.saveRules([rule])
        try f.store.saveReferrerState(ReferrerAlertState(known: ["example.org"]), ruleID: rule.id)
        var refresher = f.refresher
        let store = f.store
        refresher.onAnswer = { _ in try? store.saveRules([]) }
        #expect(await refresher.run(now: now).notifications.isEmpty)
        #expect(f.store.loadReferrerState(ruleID: rule.id) == nil)
    }

    /// After a refused token nothing more is asked, as for the other kinds.
    @Test func aRefusedTokenStopsTheNewRequests() async throws {
        let overview = "[\(site(3, visits: 900))]"
        let transport = MockHTTPTransport { request in
            queryDictionary(from: request.url)["method"] == "MultiSites.getAll"
                ? (Data(overview.utf8), 200)
                : (Data(#"{"result":"error","message":"Unable to authenticate with the provided token. It is either invalid, expired or is required to be sent as a POST parameter."}"#.utf8), 200)
        }
        let f = try fixture(transport)
        defer { f.container.cleanup() }
        var refresher = f.refresher
        refresher.maximumConcurrentRequests = 1
        try f.store.saveRules(watchedRules(f))
        #expect(await refresher.run(now: now).notifications.isEmpty)
        // One refusal; the three behind it were not sent and wait for the next run.
        #expect(await methods(transport) == ["MultiSites.getAll", "Referrers.getWebsites"])
        #expect(f.store.loadRunState(profileID: f.profile.id).skipped == ["refseed-3", "404-3", "speed-3"])
        #expect(await refresher.run(now: now.addingTimeInterval(600)).notifications.isEmpty)
        #expect(await methods(transport).count == 2)
    }

    // MARK: - Monthly target (P2.6)

    /// What the server answers for the month's days; replaced between runs.
    private final class TargetServer: @unchecked Sendable {
        private let lock = NSLock()
        private var answer: String
        private var hook: @Sendable () -> Void = {}

        init(days: String) {
            answer = days
        }

        var days: String {
            get { lock.withLock { answer } }
            set { lock.withLock { answer = newValue } }
        }

        /// Runs before the days are answered.
        var onDays: @Sendable () -> Void {
            get { lock.withLock { hook } }
            set { lock.withLock { hook = newValue } }
        }

        func transport(overview: String) -> MockHTTPTransport {
            MockHTTPTransport { [self] request in
                let query = queryDictionary(from: request.url)
                switch query["method"] {
                case "MultiSites.getAll":
                    return (Data(overview.utf8), 200)
                case "VisitsSummary.get":
                    #expect(query["period"] == "day")
                    #expect(query["date"] == "last31")
                    onDays()
                    return (Data(days.utf8), 200)
                default:
                    return (Data("[]".utf8), 200)
                }
            }
        }
    }

    /// The days of a month from the 1st, in order; `nil` is a day the server sent without a figure.
    private func monthDays(_ month: String, _ visits: [Int?]) -> String {
        let buckets = visits.enumerated().map { offset, count in
            let day = String(format: "%02d", offset + 1)
            return "\"\(month)-\(day)\":" + (count.map { "{\"nb_visits\":\($0)}" } ?? "[]")
        }
        return "{" + buckets.joined(separator: ",") + "}"
    }

    /// Seventeen days of December 2025 with 300 visits each: 5,100 on the 17th.
    private var december: String {
        monthDays("2025-12", Array(repeating: 300, count: 17))
    }

    private func targetFixture(_ server: TargetServer) throws -> (fixture: Fixture, transport: MockHTTPTransport, targets: TargetStore) {
        let transport = server.transport(overview: "[\(site(3, visits: 300)),\(site(4, visits: 20))]")
        let f = try fixture(transport)
        return (f, transport, TargetStore(containerURL: f.container.url))
    }

    @Test func targetReachedIsPostedOncePerMonth() async throws {
        let (f, transport, targets) = try targetFixture(TargetServer(days: december))
        defer { f.container.cleanup() }
        try targets.save(
            [SiteTarget(siteID: 3, monthlyVisits: 5000), SiteTarget(siteID: 4, monthlyVisits: 6000)], profileID: f.profile.id
        )

        let posted = PostedNotifications()
        let first = await f.refresher.run(now: now) { await posted.append($0) }
        let expected = AlertNotification(
            identifier: "target-\(f.profile.id.uuidString)-3-2025-12",
            title: "Target reached: Site 3",
            body: "5,100 visits this month, with 14 days to go.",
            deepLinkURL: DeepLinkRoute.site(profileID: f.profile.id, siteID: 3).url
        )
        #expect(first.notifications == [expected])
        #expect(await posted.all == [expected])
        #expect(targets.load(profileID: f.profile.id).map(\.reachedMonth) == ["2025-12", nil])
        // No rules: the overview, then the days of each target that is still to be reached.
        #expect(await methods(transport) == ["MultiSites.getAll", "VisitsSummary.get", "VisitsSummary.get"])

        // iOS runs the task again, and once more the next day: the reached target is not asked for again.
        for later: TimeInterval in [600, 86_400] {
            let again = await f.refresher.run(now: now.addingTimeInterval(later))
            #expect(again.notifications.isEmpty)
        }
        #expect(await methods(transport).filter { $0 == "VisitsSummary.get" }.count == 4)
        #expect(await queries(transport, method: "VisitsSummary.get").suffix(2).map { $0["idSite"] } == ["4", "4"])
    }

    @Test func targetReachedRespectsTheSwitch() async throws {
        let (f, transport, targets) = try targetFixture(TargetServer(days: december))
        defer { f.container.cleanup() }
        let silent = SiteTarget(siteID: 3, monthlyVisits: 5000, notifies: false)
        try targets.save([silent], profileID: f.profile.id)

        let result = await f.refresher.run(now: now)
        #expect(result.refreshed)
        #expect(result.notifications.isEmpty)
        #expect(await methods(transport) == ["MultiSites.getAll"])
        #expect(targets.load(profileID: f.profile.id) == [silent])
        #expect(!f.refresher.shouldSchedule())
    }

    @Test func targetReachedStartsAgainNextMonth() async throws {
        let server = TargetServer(days: december)
        let (f, transport, targets) = try targetFixture(server)
        defer { f.container.cleanup() }
        try targets.save([SiteTarget(siteID: 3, monthlyVisits: 5000)], profileID: f.profile.id)
        #expect(await f.refresher.run(now: now).notifications.count == 1)

        // The 6th of January on the device, but the website is still in December (a clock that is ahead): asked,
        // and the month the server names was announced already.
        let january = now.addingTimeInterval(20 * 24 * 3600)
        #expect(await f.refresher.run(now: january).notifications.isEmpty)
        #expect(await methods(transport).filter { $0 == "VisitsSummary.get" }.count == 2)

        // January, below the target: nothing, and December stays noted.
        server.days = String(monthDays("2025-12", Array(repeating: 900, count: 31)).dropLast()) + ","
            + String(monthDays("2026-01", Array(repeating: 800, count: 6)).dropFirst())
        #expect(await f.refresher.run(now: january).notifications.isEmpty)
        #expect(targets.load(profileID: f.profile.id).first?.reachedMonth == "2025-12")

        // January, reached on its last day.
        server.days = monthDays("2026-01", Array(repeating: 200, count: 31))
        let last = now.addingTimeInterval(45 * 24 * 3600)
        let reached = await f.refresher.run(now: last)
        #expect(reached.notifications.map(\.identifier) == ["target-\(f.profile.id.uuidString)-3-2026-01"])
        #expect(reached.notifications.first?.body == "6,200 visits this month.")
        #expect(targets.load(profileID: f.profile.id).first?.reachedMonth == "2026-01")
        #expect(await f.refresher.run(now: last.addingTimeInterval(600)).notifications.isEmpty)
    }

    @Test func refresherSchedulesForATargetWithoutRules() throws {
        let (f, _, targets) = try targetFixture(TargetServer(days: december))
        defer { f.container.cleanup() }
        #expect(!f.refresher.shouldSchedule())

        // Another server's target is not this one's.
        try targets.save([SiteTarget(siteID: 3, monthlyVisits: 5000)], profileID: UUID())
        #expect(!f.refresher.shouldSchedule())

        try targets.save([SiteTarget(siteID: 3, monthlyVisits: 5000, notifies: false)], profileID: f.profile.id)
        #expect(!f.refresher.shouldSchedule())

        // A target that was announced this month is wanted again next month.
        try targets.save([SiteTarget(siteID: 3, monthlyVisits: 5000, reachedMonth: "2025-12")], profileID: f.profile.id)
        #expect(f.refresher.shouldSchedule())

        _ = try f.registry.setDemoMode(true)
        #expect(!f.refresher.shouldSchedule())
    }

    @Test func aRaisedTargetIsAnnouncedAgainInTheSameMonth() async throws {
        let (f, _, targets) = try targetFixture(TargetServer(days: december))
        defer { f.container.cleanup() }
        try targets.save([SiteTarget(siteID: 3, monthlyVisits: 4000)], profileID: f.profile.id)
        #expect(await f.refresher.run(now: now).notifications.count == 1)

        // Only the switch is touched: the number is the same, and so is the month it was announced for.
        try targets.update(profileID: f.profile.id) { $0[0].notifies = false }
        try targets.update(profileID: f.profile.id) { $0[0].notifies = true }
        #expect(await f.refresher.run(now: now.addingTimeInterval(600)).notifications.isEmpty)

        // The dashboard forgets the month when the number changes (`setTarget`): a raised target that is reached
        // as well is announced again.
        try targets.save([SiteTarget(siteID: 3, monthlyVisits: 5000)], profileID: f.profile.id)
        let raised = await f.refresher.run(now: now.addingTimeInterval(1200))
        #expect(raised.notifications.map(\.body) == ["5,100 visits this month, with 14 days to go."])
        #expect(await f.refresher.run(now: now.addingTimeInterval(1800)).notifications.isEmpty)

        // One that is raised beyond the month's visits waits.
        try targets.save([SiteTarget(siteID: 3, monthlyVisits: 9000)], profileID: f.profile.id)
        #expect(await f.refresher.run(now: now.addingTimeInterval(2400)).notifications.isEmpty)
        #expect(targets.load(profileID: f.profile.id).first?.reachedMonth == nil)
    }

    @Test func aDayWithoutAFigureNeverMakesATargetReached() async throws {
        // 16 days of 300 are 4,800; the 17th has no figure yet.
        let server = TargetServer(days: monthDays("2025-12", Array(repeating: 300, count: 16) + [nil]))
        let (f, _, targets) = try targetFixture(server)
        defer { f.container.cleanup() }
        try targets.save([SiteTarget(siteID: 3, monthlyVisits: 5000)], profileID: f.profile.id)
        #expect(await f.refresher.run(now: now).notifications.isEmpty)
        #expect(targets.load(profileID: f.profile.id).first?.reachedMonth == nil)

        // Days in the middle without a figure only lower the sum.
        server.days = monthDays("2025-12", [nil, nil] + Array(repeating: 300, count: 15))
        #expect(await f.refresher.run(now: now.addingTimeInterval(600)).notifications.isEmpty)

        // An answer without a day, and one that is no report.
        for answer in ["[]", "{}", #"{"result":"error","message":"The plugin VisitsSummary is not enabled."}"#] {
            server.days = answer
            #expect(await f.refresher.run(now: now.addingTimeInterval(900)).notifications.isEmpty, "\(answer)")
        }
        #expect(targets.load(profileID: f.profile.id).first?.reachedMonth == nil)

        server.days = december
        #expect(await f.refresher.run(now: now.addingTimeInterval(1200)).notifications.count == 1)
    }

    @Test func aTargetsFileThatCannotBeReadIsLeftAlone() async throws {
        let (f, transport, targets) = try targetFixture(TargetServer(days: december))
        defer { f.container.cleanup() }
        let file = f.container.url.appendingPathComponent("targets-\(f.profile.id.uuidString).json")

        // Reading a folder fails, as reading a file does that is still locked.
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        #expect(throws: (any Error).self) { try targets.read(profileID: f.profile.id) }
        #expect(targets.load(profileID: f.profile.id).isEmpty)
        // It may hold a target: the check stays scheduled.
        #expect(f.refresher.shouldSchedule())
        let unreadable = await f.refresher.run(now: now)
        #expect(unreadable.refreshed)
        #expect(unreadable.notifications.isEmpty)
        #expect(await methods(transport) == ["MultiSites.getAll"])
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: file.path, isDirectory: &isDirectory) && isDirectory.boolValue)
        try FileManager.default.removeItem(at: file)

        // A file that is no list of targets is not rewritten either, and holds nothing to wait for.
        try Data("nonsense".utf8).write(to: file)
        #expect(throws: TargetStore.DamagedFile.self) { try targets.read(profileID: f.profile.id) }
        #expect(!f.refresher.shouldSchedule())
        #expect(await f.refresher.run(now: now).notifications.isEmpty)
        #expect(try Data(contentsOf: file) == Data("nonsense".utf8))
        #expect(await methods(transport) == ["MultiSites.getAll", "MultiSites.getAll"])
    }

    @Test func aTargetChangedOrAServerDeletedDuringTheCheckIsNotAnnounced() async throws {
        let server = TargetServer(days: december)
        let (f, _, targets) = try targetFixture(server)
        defer { f.container.cleanup() }
        let file = f.container.url.appendingPathComponent("targets-\(f.profile.id.uuidString).json")
        let profileID = f.profile.id

        // Raised while the days were on their way: the answer is judged against a number that is gone.
        try targets.save([SiteTarget(siteID: 3, monthlyVisits: 5000)], profileID: profileID)
        server.onDays = { try? targets.save([SiteTarget(siteID: 3, monthlyVisits: 9000)], profileID: profileID) }
        #expect(await f.refresher.run(now: now).notifications.isEmpty)
        #expect(targets.load(profileID: profileID) == [SiteTarget(siteID: 3, monthlyVisits: 9000)])

        // Switched off meanwhile.
        try targets.save([SiteTarget(siteID: 3, monthlyVisits: 5000)], profileID: profileID)
        server.onDays = { try? targets.update(profileID: profileID) { $0[0].notifies = false } }
        #expect(await f.refresher.run(now: now.addingTimeInterval(600)).notifications.isEmpty)
        #expect(targets.load(profileID: profileID).first?.reachedMonth == nil)

        // The server deleted meanwhile: its file does not come back.
        try targets.save([SiteTarget(siteID: 3, monthlyVisits: 5000)], profileID: profileID)
        server.onDays = { [registry = f.registry, cache = f.cache] in
            _ = try? registry.deleteProfile(id: profileID, tokenStore: InMemoryTokenStore(), snapshotCache: cache)
            try? targets.removeAll(for: profileID)
        }
        #expect(await f.refresher.run(now: now.addingTimeInterval(1200)).notifications.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func aRefusedTokenStopsTheTargetRequests() async throws {
        let overview = "[\(site(3, visits: 900))]"
        let transport = MockHTTPTransport { request in
            queryDictionary(from: request.url)["method"] == "MultiSites.getAll"
                ? (Data(overview.utf8), 200)
                : (Data(#"{"result":"error","message":"Unable to authenticate with the provided token. It is either invalid, expired or is required to be sent as a POST parameter."}"#.utf8), 200)
        }
        let f = try fixture(transport)
        defer { f.container.cleanup() }
        var refresher = f.refresher
        refresher.maximumConcurrentRequests = 1
        let targets = TargetStore(containerURL: f.container.url)
        let stored = [3, 4, 10].map { SiteTarget(siteID: $0, monthlyVisits: 50) }
        try targets.save(stored, profileID: f.profile.id)

        #expect(await refresher.run(now: now).notifications.isEmpty)
        // One refusal; the two behind it were not sent.
        #expect(await methods(transport) == ["MultiSites.getAll", "VisitsSummary.get"])
        #expect(await refresher.run(now: now.addingTimeInterval(600)).notifications.isEmpty)
        #expect(await methods(transport).count == 2)
        #expect(targets.load(profileID: f.profile.id) == stored)
    }

    @Test func targetsWaitBehindTheAlertRequestsAndWithoutAnOverview() async throws {
        let (f, transport, targets) = try targetFixture(TargetServer(days: december))
        defer { f.container.cleanup() }
        try targets.save([SiteTarget(siteID: 4, monthlyVisits: 5000)], profileID: f.profile.id)
        try f.store.saveRules([AlertRule(profileID: f.profile.id, siteID: 3, kind: .spike(percent: 50))])

        let result = await f.refresher.run(now: now)
        #expect(result.notifications.map(\.identifier) == ["target-\(f.profile.id.uuidString)-4-2025-12"])
        #expect(await queries(transport, method: "VisitsSummary.get").map { $0["idSite"] } == ["3", "4"])

        // Without an answer to the overview nothing more is asked.
        let failing = try fixture(makeTransport(fail: true))
        defer { failing.container.cleanup() }
        try TargetStore(containerURL: failing.container.url).save(
            [SiteTarget(siteID: 3, monthlyVisits: 50)], profileID: failing.profile.id
        )
        #expect(await failing.refresher.run(now: now) == .nothing)
    }
}

/// What a run handed to `post`, in order.
private actor PostedNotifications {
    private(set) var all: [AlertNotification] = []

    func append(_ notification: AlertNotification) {
        all.append(notification)
    }
}
