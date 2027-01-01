import Foundation
import Testing
@testable import UjelangCore

/// Matomo locks an address out after too many requests with a refused token, so all widgets of a server stop together.
@Suite("Token Refusal")
struct TokenRefusalTests {
    private let now = Date(timeIntervalSince1970: 1_765_972_800) // 2025-12-17T12:00:00Z

    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private static func failure(_ message: String) -> String {
        #"{"result":"error","message":"\#(message)"}"#
    }

    enum Mode: Sendable, CaseIterable {
        case working, authentication
        /// Matomo 4: like a missing permission, and an empty site list.
        case permission
        case serverError, unreachable, notFound
    }

    private final class Server: @unchecked Sendable {
        var mode = Mode.working
        /// The sites the token can see, busiest first.
        var sites = [3]
        /// What the overview lists when that is something else.
        var overviewSites: [Int]?
        var goals = #"{"1":{"idgoal":"1","name":"Signup"}}"#
        var conversions = 14
        /// Of "You can't access this resource": 200, or 401 with newer versions of Matomo.
        var accessStatus = 200
        var onRequest: @Sendable (String) -> Void = { _ in }

        func transport() -> MockHTTPTransport {
            MockHTTPTransport { [self] request in
                let query = queryDictionary(from: request.url)
                let method = query["method"] ?? ""
                onRequest(method)
                if mode == .working, let site = query["idSite"].flatMap(Int.init), !sites.contains(site) {
                    return (Data(failure("You can't access this resource as it requires 'view' access for the website id = \(site).").utf8), accessStatus)
                }
                switch mode {
                case .authentication:
                    return (Data(failure("Unable to authenticate with the provided token.").utf8), 200)
                case .permission where method == "SitesManager.getSitesWithAtLeastViewAccess":
                    return (Data("[]".utf8), 200)
                case .permission:
                    return (Data(failure("You can't access this resource as it requires 'view' access for the website id = 3.").utf8), accessStatus)
                case .serverError:
                    return (Data("Internal error".utf8), 500)
                case .notFound:
                    return (Data("Not found".utf8), 404)
                case .unreachable:
                    throw URLError(.notConnectedToInternet)
                case .working:
                    break
                }
                let body = switch method {
                case "Goals.get": #"{"nb_conversions":\#(conversions)}"#
                case "Goals.getGoals": goals
                case "Live.getCounters": #"[{"visits":9,"actions":30,"visitors":7}]"#
                case "MultiSites.getAll":
                    "[" + (overviewSites ?? sites).map {
                        #"{"idsite":"\#($0)","label":"Site","main_url":"","nb_visits":9,"nb_pageviews":1,"nb_actions":1}"#
                    }.joined(separator: ",") + "]"
                case "SitesManager.getSitesWithAtLeastViewAccess":
                    "[" + sites.map { #"{"idsite":"\#($0)","name":"Site","main_url":""}"# }.joined(separator: ",") + "]"
                case "VisitsSummary.get": #"{"2025-12-16":{"nb_visits":8},"2025-12-17":{"nb_visits":9}}"#
                default: "[]"
                }
                return (Data(body.utf8), 200)
            }
        }
    }

    private struct Fixture {
        let container: TempContainer
        let registry: ProfileRegistry
        let cache: SnapshotCache
        let tokens: InMemoryTokenStore
        let profile: ServerProfile
        let server: Server
        let transport: MockHTTPTransport
        let loader: WidgetDataLoader

        func requests() async -> Int { await transport.recordedRequests().count }

        func goals(_ now: Date, _ policy: WidgetLoadPolicy = .cacheIfFresh, site: Int? = 3) async -> GoalsWidgetEntryData {
            await loader.loadGoalsEntry(pinnedProfileID: profile.id, pinnedSiteID: site, policy: policy, now: now)
        }

        func live(_ now: Date, _ policy: WidgetLoadPolicy = .cacheIfFresh, site: Int? = 3) async -> LiveWidgetEntryData {
            await loader.loadLiveEntry(pinnedProfileID: profile.id, pinnedSiteID: site, policy: policy, now: now)
        }

        func site(
            _ now: Date, _ policy: WidgetLoadPolicy = .cacheIfFresh, site: Int? = 3, pages: Bool = true
        ) async -> SiteWidgetEntryData {
            await loader.loadSiteEntry(pinnedProfileID: profile.id, pinnedSiteID: site, includeTopPages: pages, policy: policy, now: now)
        }

        func topSites(
            _ now: Date, _ policy: WidgetLoadPolicy = .cacheIfFresh, period: WidgetPeriod? = nil
        ) async -> TopSitesWidgetEntryData {
            await loader.loadTopSitesEntry(pinnedProfileID: profile.id, periodOverride: period, policy: policy, now: now)
        }

        func statuses(_ now: Date, _ policy: WidgetLoadPolicy = .cacheIfFresh) async -> [WidgetEntryStatus] {
            [await goals(now, policy).status, await live(now, policy).status, await site(now, policy).status, await topSites(now, policy).status]
        }

        func methods(from start: Int = 0) async -> [String] {
            await transport.recordedRequests().dropFirst(start).compactMap { queryDictionary(from: $0.url)["method"] }
        }

        func pausedAt(_ siteID: Int = 3) -> Date? { cache.loadSiteRefusal(for: profile.id, siteID: siteID) }

        var refusedAt: Date? { cache.loadTokenRefusal(for: profile.id) }
    }

    private func fixture(listsSite: Bool = true) throws -> Fixture {
        let container = makeTempContainer()
        let registry = ProfileRegistry(containerURL: container.url)
        let cache = SnapshotCache(containerURL: container.url)
        let tokens = InMemoryTokenStore()
        let profile = makeProfile(name: "Refused", baseURL: URL(string: "https://refused.example.com")!)
        try tokens.save(token: "secret-tok", for: profile.id)
        _ = try registry.upsert(profile, activate: true)
        if listsSite {
            try cache.saveSites([MatomoSite(id: 3, name: "Shop", mainURL: "")], for: profile.id)
        }
        let server = Server()
        let transport = server.transport()
        return Fixture(
            container: container, registry: registry, cache: cache, tokens: tokens, profile: profile, server: server, transport: transport,
            loader: WidgetDataLoader(
                profileRegistry: registry, snapshotCache: cache, tokenStore: tokens,
                apiClient: MatomoAPIClient(transport: transport), calendar: Self.utc,
                diagnosticsLog: WidgetDiagnosticsLog(containerURL: container.url)
            )
        )
    }

    private func minutes(_ count: Double) -> Date { now.addingTimeInterval(count * 60) }

    /// Three widgets, a reload every 15 minutes and five taps. WidgetKit may reload them all at once.
    /// `nil`: Matomo 4's other answer, an empty overview and an empty site list.
    /// `pages`: the medium and large site widgets ask for the top pages, too.
    @Test(arguments: [Mode.authentication, .permission, nil], [
        (true, 3, true), (false, 3, true), (true, nil, true), (false, nil, true),
        (true, 3, false), (false, 3, false), (true, nil, false), (false, nil, false),
    ])
    func anHourWithARefusedTokenStaysBelowTenRequests(
        mode: Mode?, _ widgets: (atOnce: Bool, site: Int?, pages: Bool)
    ) async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        let (atOnce, chosen, pages) = widgets
        if let mode { f.server.mode = mode } else { f.server.sites = [] }
        for minute in 0 ... 60 {
            let date = minutes(Double(minute))
            if minute.isMultiple(of: 15) {
                if atOnce {
                    async let goals = f.goals(date, site: chosen)
                    async let live = f.live(date, site: chosen)
                    async let site = f.site(date, site: chosen, pages: pages)
                    _ = await (goals, live, site)
                } else {
                    _ = await (f.goals(date, site: chosen), f.live(date, site: chosen), f.site(date, site: chosen, pages: pages))
                }
            }
            switch minute {
            case 5, 20, 50: _ = await f.goals(date, .forceNetwork, site: chosen)
            case 17: _ = await f.live(date, .forceNetwork, site: chosen)
            case 35: _ = await f.site(date, .forceNetwork, site: chosen, pages: pages)
            default: break
            }
        }
        let count = await f.requests()
        #expect(count >= 2, "taps do ask")
        #expect(count < 10, "\(String(describing: mode)), \(widgets): \(count)")
    }

    @Test(arguments: [Mode.authentication, .permission], 0 ..< 4)
    func oneRefusalStopsAllWidgetsOfTheServer(mode: Mode, first: Int) async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        f.server.mode = mode
        switch first {
        case 0: _ = await f.goals(now)
        case 1: _ = await f.live(now)
        case 2: _ = await f.site(now)
        default: _ = await f.topSites(now)
        }
        #expect(f.refusedAt == now)
        let count = await f.requests()
        for minute in [1.0, 15, 59] {
            #expect(await f.statuses(minutes(minute)) == Array(repeating: .needsData(.unreachable), count: 4))
        }
        #expect(await f.statuses(minutes(14), .forceNetwork) == Array(repeating: .needsData(.unreachable), count: 4))
        #expect(await f.requests() == count)

        // A tap is one request, and the wait starts anew.
        _ = await f.topSites(minutes(15), .forceNetwork)
        #expect(await f.requests() == count + 1)
        _ = await f.statuses(minutes(74))
        #expect(await f.requests() == count + 1)
        // Then a reload tries once for all.
        _ = await f.statuses(minutes(75))
        #expect(await f.requests() == count + 2)

        // The token works again.
        f.server.mode = .working
        #expect(await f.goals(minutes(90), .forceNetwork).status == .live)
        #expect(f.refusedAt == nil)
        #expect(await f.statuses(minutes(90)) == Array(repeating: .live, count: 4))
    }

    // MARK: Everyone together

    private func refresher(_ f: Fixture, _ store: AlertStore) -> BackgroundRefresher {
        BackgroundRefresher(
            profileRegistry: f.registry, snapshotCache: f.cache, tokenStore: f.tokens, alertStore: store,
            apiClient: MatomoAPIClient(transport: f.transport), calendar: Self.utc
        )
    }

    /// The background pass, Siri, the overview and two sites opened by hand share one address with the widgets, and
    /// Matomo locks it after 20 refusals in an hour.
    @Test(arguments: [(Mode.authentication, 200), (.permission, 200), (.permission, 401)], [false, true])
    func anHourOfEverythingWithARefusedTokenStaysBelowTheLimit(_ answer: (mode: Mode, status: Int), isAppFirst: Bool) async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        let mode = answer.mode
        f.server.mode = mode
        f.server.accessStatus = answer.status
        let store = AlertStore(containerURL: f.container.url)
        try store.saveRules([AlertRule(profileID: f.profile.id, siteID: 3, kind: .spike(percent: 50))])
        try store.updateDigest { $0.isEnabled = true; $0.weekday = 4; $0.hour = 8 }
        let client = MatomoAPIClient(transport: f.transport)
        /// What the app's screens do when someone opens them.
        func open(_ date: Date, ofAllSites: Bool = false, _ request: () async throws -> Void) async {
            do { try await request() } catch { f.cache.noteTokenRefusal(error, for: f.profile.id, ofAllSites: ofAllSites, at: date) }
        }
        for minute in 0 ... 60 {
            let date = minutes(Double(minute))
            if minute == (isAppFirst ? 0 : 6) {
                await open(date, ofAllSites: true) { _ = try await client.topSitesOverview(profile: f.profile, token: "secret-tok", period: .today) }
            }
            if minute == (isAppFirst ? 0 : 7) || minute == 8 {
                await open(date) {
                    _ = try await client.fetchSiteDashboard(
                        profile: f.profile, token: "secret-tok", siteID: 3, range: .preset(.today),
                        summaryFirst: f.cache.hasTokenRefusal(for: f.profile.id)
                    )
                }
            }
            if minute.isMultiple(of: 30) { _ = await refresher(f, store).run(now: date) }
            if minute.isMultiple(of: 15) { _ = await f.statuses(date) }
            if minute.isMultiple(of: 20) {
                _ = await f.loader.siteVisits(profileID: f.profile.id, siteID: 3, period: .day, now: date)
            }
            if [5, 20, 35, 50].contains(minute) { _ = await f.goals(date, .forceNetwork) }
        }
        let methods = await f.methods()
        let count = methods.count
        print("Refused requests in an hour, \(mode) \(answer.status), app first \(isAppFirst): \(count)")
        #expect(count >= 4, "the app and the taps do ask")
        // Matomo 4 doesn't say that it is the token: a dashboard opened before anything else asks for all its reports.
        #expect(count <= (mode == .authentication ? 8 : 16), "\(methods)")
    }

    @Test func theBackgroundPassWaitsForAnHourAfterARefusal() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        let store = AlertStore(containerURL: f.container.url)
        try store.saveRules([AlertRule(profileID: f.profile.id, siteID: 3, kind: .spike(percent: 50))])
        try store.updateDigest { $0.isEnabled = true; $0.weekday = 4; $0.hour = 8 }
        f.server.mode = .authentication

        #expect(await refresher(f, store).run(now: now) == .nothing)
        #expect(f.refusedAt == now, "whoever asks next knows")
        let count = await f.requests()
        #expect(count <= 2)
        #expect(await refresher(f, store).run(now: minutes(59)) == .nothing)
        #expect(await f.statuses(minutes(59)) == Array(repeating: .needsData(.unreachable), count: 4))
        #expect(await f.requests() == count)

        // The summary is still due when the token works again.
        f.server.mode = .working
        let later = await refresher(f, store).run(now: minutes(60))
        #expect(later.refreshed)
        #expect(later.notifications.count == 1)
        #expect(f.refusedAt == nil)
    }

    /// One server's refusal says nothing about another's.
    @Test func aRefusedServerDoesNotHoldBackTheSummaryOfAnother() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        let other = makeProfile(name: "Other", baseURL: URL(string: "https://other.example.com")!)
        try f.tokens.save(token: "other-tok", for: other)
        try f.registry.upsert(other, activate: false)
        f.cache.saveTokenRefusal(for: f.profile.id, at: now)
        let store = AlertStore(containerURL: f.container.url)
        try store.updateDigest { $0.isEnabled = true; $0.weekday = 4; $0.hour = 8 }
        #expect(await refresher(f, store).run(now: minutes(1)).notifications.count == 1)
        #expect(await f.transport.recordedRequests().map { $0.url?.host() } == ["other.example.com"])
    }

    @Test func siriWaitsAfterARefusalAndRemembersOne() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        f.server.mode = .authentication
        func ask(_ date: Date) async -> SiteVisitsAnswer.Status {
            await f.loader.siteVisits(profileID: f.profile.id, siteID: 3, period: .day, now: date).status
        }
        #expect(await ask(now) == .needsData(.unreachable))
        #expect(f.refusedAt == now)
        #expect(await ask(minutes(59)) == .needsData(.unreachable))
        #expect(await f.requests() == 1)
        f.server.mode = .working
        #expect(await ask(minutes(60)) == .live)
        #expect(f.refusedAt == nil)
    }

    @Test func onlyARefusedTokenIsRemembered() throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        let others: [any Error] = [
            MatomoError.networkError(detail: "offline"), MatomoError.httpError(statusCode: 500, message: nil),
            MatomoError.apiError(message: "The plugin Live is not activated."), MatomoError.missingCredentials, CancellationError(),
        ]
        for error in others {
            f.cache.noteTokenRefusal(error, for: f.profile.id, at: now)
        }
        #expect(!f.cache.hasTokenRefusal(for: f.profile.id))
        f.cache.noteTokenRefusal(MatomoError.httpError(statusCode: 401, message: nil), for: f.profile.id, at: now)
        #expect(f.cache.hasTokenRefusal(for: f.profile.id))
        #expect(f.refusedAt == now)
    }

    /// Asked after the overview has answered, for the change up to this time of day.
    private let hours = "VisitTime.getVisitInformationPerServerTime"

    private static let noAccess = MatomoError.httpError(
        statusCode: 401, message: "You can't access this resource as it requires 'view' access for the website id = 3"
    )

    /// Newer versions of Matomo send 401 for a site the token can't see. Only for a request about all sites does that
    /// mean the token.
    @Test func a401ForOneSiteIsNoRefusedToken() throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        f.cache.noteTokenRefusal(Self.noAccess, for: f.profile.id, at: now)
        #expect(f.refusedAt == nil)
        f.cache.noteTokenRefusal(MatomoError.httpError(statusCode: 403, message: "no"), for: f.profile.id, ofAllSites: true, at: now)
        #expect(f.refusedAt == nil)
        f.cache.noteTokenRefusal(Self.noAccess, for: f.profile.id, ofAllSites: true, at: now)
        #expect(f.refusedAt == now)
    }

    /// The rule of a site that the token lost answers 401: the others are checked all the same.
    @Test func aRuleForALostSiteDoesNotStopTheOthers() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        f.server.accessStatus = 401
        let store = AlertStore(containerURL: f.container.url)
        let rules = [8, 3].map { AlertRule(profileID: f.profile.id, siteID: $0, kind: .goalConversions(goalID: 1)) }
        try store.saveRules(rules)
        var refresher = refresher(f, store)
        refresher.maximumConcurrentRequests = 1
        #expect(await refresher.run(now: now).refreshed)
        #expect(f.refusedAt == nil)
        #expect(store.loadGoalState(ruleID: rules[0].id) == nil)
        #expect(store.loadGoalState(ruleID: rules[1].id) != nil)
        #expect(await f.statuses(minutes(1)).allSatisfy { $0 == .live })
    }

    /// The token is refused in the middle of a pass: the rules behind that come first when it works again.
    @Test func rulesCutOffByARefusalComeFirstInTheNextPass() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        let store = AlertStore(containerURL: f.container.url)
        try store.saveRules((1 ... 4).map { AlertRule(profileID: f.profile.id, siteID: 3, kind: .goalConversions(goalID: $0)) })
        var refresher = refresher(f, store)
        refresher.maximumConcurrentRequests = 1
        let asked = Counter(0)
        f.server.onRequest = { [server = f.server] method in
            if method == "Goals.get", asked.increment() == 2 { server.mode = .authentication }
        }
        _ = await refresher.run(now: now)
        #expect(f.refusedAt == now)
        #expect(store.loadRunState(profileID: f.profile.id).skipped == ["goal-3-3", "goal-3-4"])

        f.server.onRequest = { _ in }
        f.server.mode = .working
        let count = await f.requests()
        _ = await refresher.run(now: minutes(60))
        let goals = await f.transport.recordedRequests().dropFirst(count).compactMap { queryDictionary(from: $0.url)["idGoal"] }
        #expect(goals == ["3", "4", "1", "2"])
        #expect(store.loadRunState(profileID: f.profile.id).skipped == nil)
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Int
        init(_ value: Int) { self.value = value }
        func increment() -> Int { lock.withLock { value += 1; return value } }
    }

    /// The token was refused before: one request finds out whether it still is.
    @Test func aDashboardAsksForTheVisitsAloneFirst() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        let client = MatomoAPIClient(transport: f.transport)
        f.server.mode = .authentication
        await #expect(throws: MatomoError.self) {
            try await client.fetchSiteDashboard(
                profile: f.profile, token: "secret-tok", siteID: 3, range: .preset(.last7), summaryFirst: true
            )
        }
        #expect(await f.methods() == ["VisitsSummary.get"])
    }

    // MARK: One missing site

    /// The token works, but the site a widget shows was deleted or taken from it.
    @Test(arguments: 0 ..< 3, [200, 401])
    func aMissingSitePausesOnlyItsOwnWidgets(first: Int, accessStatus: Int) async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        f.server.sites = [8]
        f.server.accessStatus = accessStatus
        let status: WidgetEntryStatus = switch first {
        case 0: await f.goals(now).status
        case 1: await f.live(now).status
        default: await f.site(now).status
        }
        #expect(status == .needsData(.unreachable))
        #expect(f.refusedAt == nil)
        #expect(f.pausedAt() == now)

        // The widgets of that site wait.
        let count = await f.requests()
        for minute in [1.0, 15, 59] {
            let statuses = await f.statuses(minutes(minute))
            #expect(statuses.dropLast() == [.needsData(.unreachable), .needsData(.unreachable), .needsData(.unreachable)])
            #expect(statuses.last == .live, "Top Sites")
            #expect(await f.goals(minutes(minute), site: 8).status == .live)
            #expect(await f.live(minutes(minute), site: 8).status == .live)
        }
        #expect(await !f.transport.recordedRequests().dropFirst(count).contains { queryDictionary(from: $0.url)["idSite"] == "3" })
        #expect(await !f.methods(from: count).contains("SitesManager.getSitesWithAtLeastViewAccess"))

        // A tap is one request; the site is back.
        let before = await f.requests()
        _ = await f.goals(minutes(60), .forceNetwork)
        #expect(await f.methods(from: before) == ["SitesManager.getSitesWithAtLeastViewAccess"])
        #expect(f.pausedAt() == minutes(60))
        f.server.sites = [8, 3]
        #expect(await f.goals(minutes(75), .forceNetwork).status == .live)
        #expect(f.pausedAt() == nil)
        #expect(await f.live(minutes(75)).status == .live)
    }

    /// A list with other sites proves that the token works.
    @Test func aMissingSiteEndsTheWaitOfTheServer() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        f.server.sites = [8]
        f.cache.saveTokenRefusal(for: f.profile.id, at: now)
        #expect(await f.goals(minutes(60)).status == .needsData(.unreachable))
        #expect(f.refusedAt == nil)
        #expect(f.pausedAt() == minutes(60))
    }

    @Test func widgetsThatShareTheSiteListEachCheckTheirOwnSite() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        f.server.sites = [8]
        f.cache.saveTokenRefusal(for: f.profile.id, at: now)
        async let three = f.goals(minutes(60), site: 3)
        async let four = f.live(minutes(60), site: 4)
        async let eight = f.goals(minutes(60), site: 8)
        #expect(await three.status == .needsData(.unreachable))
        #expect(await four.status == .needsData(.unreachable))
        #expect(await eight.status == .live)
        #expect(f.pausedAt(3) == minutes(60))
        #expect(f.pausedAt(4) == minutes(60))
        #expect(f.pausedAt(8) == nil)
        #expect(f.refusedAt == nil)
    }

    /// Nobody chose the busiest site of the last overview, so another one takes its place.
    @Test(arguments: [true, false], [200, 401])
    func aWidgetWithoutAChosenSiteMovesOnWhenItsSiteIsGone(goalsFirst: Bool, accessStatus: Int) async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        f.server.accessStatus = accessStatus
        #expect(await f.topSites(now).sites.map(\.id) == [3])
        #expect(await f.goals(now, site: nil).siteID == 3)
        #expect(await f.live(now, site: nil).siteID == 3)
        f.server.sites = [8, 9]
        let count = await f.requests()
        for step in goalsFirst ? [0, 1] : [1, 0] {
            if step == 0 {
                let goals = await f.goals(minutes(15), site: nil)
                #expect(goals.status == .live)
                #expect(goals.siteID == 8)
            } else {
                let live = await f.live(minutes(15), site: nil)
                #expect(live.status == .live)
                #expect(live.siteID == 8)
            }
        }
        #expect(f.refusedAt == nil)
        #expect(f.pausedAt() == nil)
        #expect(await f.methods(from: count).filter { $0 == "MultiSites.getAll" }.count == 1, "refreshed once")
        #expect(await f.topSites(minutes(20)).status == .live)
        #expect(await f.site(minutes(20)).status == .needsData(.unreachable), "chosen, and gone")
        #expect(await f.topSites(minutes(30)).status == .live)
        #expect(await f.goals(minutes(30), site: nil).status == .live)
    }

    /// The overview still ranks a site first that the token can't see: the next one takes its place, and stays there
    /// without asking for the first one at every reload.
    @Test(arguments: [true, false])
    func aRefusedSiteThatStillLeadsTheOverviewIsSkipped(isGoals: Bool) async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        f.server.sites = [8, 9]
        f.server.overviewSites = [3, 8, 9]
        func load(_ minute: Double, _ policy: WidgetLoadPolicy = .cacheIfFresh) async -> (site: Int, status: WidgetEntryStatus) {
            if isGoals {
                let entry = await f.goals(minutes(minute), policy, site: nil)
                return (entry.siteID, entry.status)
            }
            let entry = await f.live(minutes(minute), policy, site: nil)
            return (entry.siteID, entry.status)
        }
        #expect(await load(0) == (8, .live))
        #expect(f.refusedAt == nil)
        let count = await f.requests()
        for minute in [15.0, 30, 45] {
            #expect(await load(minute) == (8, .live))
        }
        #expect(await load(50, .forceNetwork) == (8, .live))
        #expect(await f.requests() == count + 4, "one each, for the site shown")
        // After an hour the first one gets another chance.
        f.server.sites = [3, 8, 9]
        #expect(await load(61) == (3, .live))
    }

    /// The site list says at once which sites of the overview are left, so none of the others is asked for. What the
    /// overview lists doesn't bring them back within the hour.
    @Test(arguments: [true, false])
    func severalRefusedSitesAreSkippedTogether(isGoals: Bool) async throws {
        for overview in [[3, 4, 8], [3, 4]] {
            let f = try fixture()
            defer { f.container.cleanup() }
            f.server.sites = [8]
            f.server.overviewSites = overview
            func load(_ minute: Double) async -> Int {
                isGoals ? await f.goals(minutes(minute), site: nil).siteID : await f.live(minutes(minute), site: nil).siteID
            }
            let report = isGoals ? "Goals.get" : "Live.getCounters"
            #expect(await load(0) == 8)
            #expect(await f.methods() == [
                report, "SitesManager.getSitesWithAtLeastViewAccess", "MultiSites.getAll", report,
            ], "\(overview)")
            for minute in [15.0, 30, 45] {
                #expect(await f.topSites(minutes(minute)).sites.map(\.id) == overview)
                let count = await f.requests()
                #expect(await load(minute + 1) == 8)
                #expect(await f.methods(from: count) == [report], "\(overview)")
            }
            #expect(f.pausedAt(3) == now)
            #expect(f.pausedAt(4) == now)
            #expect(f.pausedAt(8) == nil)
        }
    }

    /// The site widget has asked for the overview already when it finds out.
    @Test func theSiteWidgetSkipsRefusedSites() async throws {
        for overview in [[3, 4, 8], [3, 4]] {
            let f = try fixture()
            defer { f.container.cleanup() }
            f.server.sites = [8]
            f.server.overviewSites = overview
            let first = await f.site(now, site: nil, pages: false)
            #expect(first.siteID == 8)
            #expect(first.status == .live)
            #expect(first.visitsToday == 9)
            #expect(await f.methods() == [
                "MultiSites.getAll", hours, "VisitsSummary.get", "SitesManager.getSitesWithAtLeastViewAccess", "VisitsSummary.get",
            ], "\(overview)")
            #expect(f.pausedAt(3) == now)
            #expect(f.pausedAt(4) == now)
            #expect(f.refusedAt == nil)
            var count = await f.requests()
            #expect(await f.site(minutes(1), site: nil, pages: false).siteID == 8, "fresh")
            #expect(await f.requests() == count)
            #expect(await f.site(minutes(15), site: nil, pages: false).siteID == 8)
            #expect(await f.methods(from: count) == ["MultiSites.getAll", hours, "VisitsSummary.get"])
            count = await f.requests()
            #expect(await f.site(minutes(30), .cacheOnly, site: nil).siteID == 8)
            f.server.mode = .unreachable
            let old = await f.site(minutes(30), site: nil)
            #expect(old.siteID == 8)
            #expect(old.status == .stale)
        }
    }

    /// A report that fails although the token sees the site says nothing about the site.
    @Test func theSiteWidgetStaysWithASiteThatIsListed() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        f.server.sites = [3, 8]
        let server = f.server
        // Refused once, and there again when the list is asked for.
        f.server.onRequest = { server.sites = $0 == "VisitsSummary.get" ? [8] : [3, 8] }
        let entry = await f.site(now, site: nil, pages: false)
        #expect(entry.siteID == 3)
        #expect(entry.status == .needsData(.unreachable))
        #expect(f.pausedAt() == nil)
        #expect(f.refusedAt == nil)
        #expect(await f.methods() == ["MultiSites.getAll", hours, "VisitsSummary.get", "SitesManager.getSitesWithAtLeastViewAccess"])
    }

    /// Whatever shows that the token had sites: the list, or today's overview for a week without one.
    @Test(arguments: [true, false])
    func anEmptyOverviewOfAnotherPeriodIsConfirmedToo(hasList: Bool) async throws {
        let f = try fixture(listsSite: hasList)
        defer { f.container.cleanup() }
        if !hasList {
            try f.cache.saveOverview(OverviewSnapshot(profileID: f.profile.id, period: .today, sites: [
                SiteOverviewItem(id: 3, label: "Shop", mainURL: "", visits: 1, previousVisits: 1, pageviews: 1, actions: 1),
            ], fetchedAt: now))
        }
        f.server.sites = []
        let top = await f.topSites(now, period: .week)
        #expect(top.status == .needsData(.unreachable))
        #expect(f.refusedAt == now)
        #expect(f.loader.watchProblem(profileID: f.profile.id, siteID: nil, status: top.status) == .token)
        #expect(await f.methods() == ["MultiSites.getAll", "SitesManager.getSitesWithAtLeastViewAccess"])
        #expect(f.cache.loadOverview(profileID: f.profile.id, period: .week) == nil)
    }

    /// Every known site is paused, so no report is asked for: the empty site list alone shows the refused token.
    @Test(arguments: 0 ..< 3)
    func anEmptySiteListIsARefusedTokenWhenEverySiteIsPaused(first: Int) async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        f.cache.saveSiteRefusal(for: f.profile.id, siteID: 3, at: now)
        f.server.sites = []
        func load(_ minute: Double) async -> WidgetEntryStatus {
            switch first {
            case 0: await f.goals(minutes(minute), site: nil).status
            case 1: await f.live(minutes(minute), site: nil).status
            default: await f.site(minutes(minute), site: nil).status
            }
        }
        #expect(await load(5) == .needsData(.unreachable))
        #expect(f.refusedAt == minutes(5))
        #expect(await f.methods() == ["MultiSites.getAll", "SitesManager.getSitesWithAtLeastViewAccess"])
        #expect(await load(20) == .needsData(.unreachable))
        #expect(await f.requests() == 2, "an hour")
        #expect(WidgetDiagnosticsLog(containerURL: f.container.url).load().count == 1)
    }

    /// Nothing was ever known: the token may really have no site.
    @Test func anEmptyOverviewOfAnUnknownServerIsNotConfirmed() async throws {
        let f = try fixture(listsSite: false)
        defer { f.container.cleanup() }
        f.server.sites = []
        #expect(await f.topSites(now).status == .live)
        #expect(await f.methods() == ["MultiSites.getAll"])
        #expect(f.refusedAt == nil)
    }

    /// The overview of before stays when the new one is empty, and with it the refused sites.
    @Test func refusedSitesAreSkippedAfterAnEmptyOverview() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        f.server.overviewSites = [3, 4, 8]
        _ = await f.topSites(now)
        f.server.overviewSites = []
        f.server.sites = [8]
        #expect(await f.goals(minutes(15), site: nil).siteID == 8)
        let count = await f.requests()
        #expect(await f.goals(minutes(30), site: nil).siteID == 8)
        #expect(await f.methods(from: count) == ["Goals.get"])
    }

    /// Matomo 4 shows a refused token an empty overview and an empty site list.
    @Test func anEmptyOverviewAndSiteListAreARefusedToken() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        let log = WidgetDiagnosticsLog(containerURL: f.container.url)
        _ = await f.topSites(now)
        f.server.sites = []
        var count = await f.requests()
        let top = await f.topSites(minutes(10))
        #expect(top.status == .stale)
        #expect(top.sites.map(\.id) == [3])
        #expect(f.refusedAt == minutes(10))
        #expect(f.loader.watchProblem(profileID: f.profile.id, siteID: nil, status: top.status) == .token)
        #expect(log.load().map(\.kind) == ["topSites"])
        #expect(await f.methods(from: count) == ["MultiSites.getAll", "SitesManager.getSitesWithAtLeastViewAccess"])
        count = await f.requests()
        for minute in [11.0, 25, 40, 69] {
            _ = await f.statuses(minutes(minute))
        }
        #expect(await f.requests() == count, "an hour")
        _ = await f.statuses(minutes(70))
        #expect(await f.requests() == count + 1)

        f.server.sites = [3]
        let again = await f.topSites(minutes(90), .forceNetwork)
        #expect(again.status == .live)
        #expect(f.loader.watchProblem(profileID: f.profile.id, siteID: nil, status: again.status) == nil)
    }

    /// With sites in the list the token is fine; the older numbers and the reason in the diagnostics remain.
    @Test func anEmptyOverviewAloneIsNoRefusedToken() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        _ = await f.topSites(now)
        f.server.overviewSites = []
        let top = await f.topSites(minutes(10))
        #expect(top.status == .stale)
        #expect(f.refusedAt == nil)
        #expect(f.loader.watchProblem(profileID: f.profile.id, siteID: nil, status: top.status) == .connection)
        #expect(WidgetDiagnosticsLog(containerURL: f.container.url).load().map(\.kind) == ["topSites"])
    }

    /// When the overview knows no other site, the site list does.
    @Test func aRefusedSiteAloneInTheOverviewGivesWayToAListedOne() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        f.server.sites = [8]
        f.server.overviewSites = [3]
        let entry = await f.live(now, site: nil)
        #expect(entry.siteID == 8)
        #expect(entry.status == .live)
    }

    /// An empty answer is no proof that the sites are gone. Without good numbers it is stored as before.
    @Test func anEmptyOverviewDoesNotReplaceAGoodOne() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        f.server.overviewSites = []
        #expect(await f.topSites(now).sites.isEmpty)
        #expect(f.cache.loadOverview(profileID: f.profile.id, period: .today)?.fetchedAt == now)

        f.server.overviewSites = nil
        #expect(await f.topSites(minutes(10)).sites.map(\.id) == [3])
        let good = try #require(f.cache.loadOverview(profileID: f.profile.id, period: .today))
        f.server.overviewSites = []
        let top = await f.topSites(minutes(20))
        #expect(top.sites.map(\.id) == [3])
        #expect(top.status == .stale)
        _ = await f.site(minutes(20))
        _ = await f.loader.siteVisits(profileID: f.profile.id, siteID: 3, period: .day, now: minutes(20))
        // The site a goals widget shows by itself is gone, so it asks for the overview, too.
        f.server.sites = [8]
        #expect(await f.goals(minutes(20), site: nil).siteID == 8)
        #expect(f.cache.loadOverview(profileID: f.profile.id, period: .today) == good)
    }

    /// Not even the refreshed overview helps: one try, then the usual state.
    @Test func aWidgetWithoutAChosenSiteTriesOnlyOnce() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        try f.cache.saveOverview(OverviewSnapshot(profileID: f.profile.id, period: .today, sites: [
            SiteOverviewItem(id: 5, label: "Old", mainURL: "", visits: 1, previousVisits: 1, pageviews: 1, actions: 1),
        ], fetchedAt: now))
        f.server.sites = [8]
        let server = f.server
        // Gone again between the overview and the next question.
        f.server.onRequest = { if $0 == "Live.getCounters" { server.sites = server.sites == [8] ? [8, 0] : [9] } }
        #expect(await f.live(minutes(15), site: nil).status == .needsData(.unreachable))
        #expect(await f.methods().filter { $0 == "MultiSites.getAll" }.count == 1)
        #expect(f.refusedAt == nil)
    }

    @Test func aPausedSiteEndsWithAnAnswerForItAnEditOrTheDeletion() throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        let (id, cache) = (f.profile.id, f.cache)
        func overview(_ siteID: Int) -> OverviewSnapshot {
            OverviewSnapshot(profileID: id, period: .today, sites: [
                SiteOverviewItem(id: siteID, label: "", mainURL: "", visits: 1, previousVisits: 1, pageviews: 1, actions: 1),
            ], fetchedAt: now)
        }
        func goals(_ siteID: Int) -> WidgetGoalsSnapshot {
            WidgetGoalsSnapshot(profileID: id, siteID: siteID, conversionsToday: 1, fetchedAt: now)
        }
        let changes: [(String, Bool, () throws -> Void)] = [
            ("another site's answer", false, { try cache.saveWidgetGoals(goals(33)) }),
            ("its answer", true, { try cache.saveWidgetGoals(goals(3)) }),
            ("an overview without it", false, { try cache.saveOverview(overview(33)) }),
            // Matomo's overview can list sites that the token can't see.
            ("an overview with it", false, { try cache.saveOverview(overview(3)) }),
            // The cached list keeps sites that are gone.
            ("the site list", false, { try cache.saveSites([MatomoSite(id: 3, name: "Shop", mainURL: "")], for: id) }),
            ("an edit", true, { cache.deleteReportMetadata(for: id) }),
            ("the deletion", true, { cache.deleteAll(for: id) }),
        ]
        let other = UUID()
        cache.saveSiteRefusal(for: other, siteID: 3, at: now)
        for (name, clears, change) in changes {
            cache.saveSiteRefusal(for: id, siteID: 3, at: now)
            try change()
            #expect((f.pausedAt() == nil) == clears, "\(name)")
        }
        #expect(cache.loadSiteRefusal(for: other, siteID: 3) == now)
    }

    @Test func numbersFromBeforeAreShownAsOlder() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        #expect(await f.statuses(now) == Array(repeating: .live, count: 4))
        f.server.mode = .authentication
        _ = await f.live(minutes(2), .forceNetwork)
        // Even those of two minutes ago.
        #expect(await f.statuses(minutes(2)) == Array(repeating: .stale, count: 4))
        #expect(await f.statuses(minutes(2), .cacheOnly) == Array(repeating: .stale, count: 4))
        #expect(await f.goals(minutes(2)).conversionsToday == 14)
    }

    @Test(arguments: [Mode.authentication, .permission])
    func anOldNoGoalsAnswerIsNotShownAfterARefusal(mode: Mode) async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        f.server.conversions = 0
        f.server.goals = "[]"
        #expect(await f.goals(now).hasGoals == false)
        f.server.mode = mode
        _ = await f.site(minutes(10))
        for policy in [WidgetLoadPolicy.cacheIfFresh, .cacheOnly] {
            let entry = await f.goals(minutes(11), policy)
            #expect(entry.status == .needsData(.unreachable))
            #expect(entry.hasGoals)
        }
        // The same for "not available".
        try f.cache.saveWidgetLive(WidgetLiveSnapshot(
            profileID: f.profile.id, siteID: 3, visitors: nil, fetchedAt: now, isUnavailable: true, refusedAt: now
        ))
        f.cache.saveTokenRefusal(for: f.profile.id, at: minutes(10))
        #expect(await f.live(minutes(11)).status == .needsData(.unreachable))
    }

    @Test(arguments: [Mode.serverError, .unreachable, .notFound])
    func otherFailuresDoNotStopTheWidgets(mode: Mode) async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        f.server.mode = mode
        _ = await f.statuses(now)
        #expect(f.refusedAt == nil)
        let count = await f.requests()
        _ = await f.statuses(minutes(15))
        #expect(await f.requests() == 2 * count)
        // A tap that gets no answer leaves the wait as it is.
        f.cache.saveTokenRefusal(for: f.profile.id, at: now)
        _ = await f.goals(minutes(20), .forceNetwork)
        #expect(f.refusedAt == now)
    }

    /// Whatever the app loads is stored here, so storing it is the sign that the token works.
    @Test func successEditAndDeletionClearTheMarker() throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        let (id, cache) = (f.profile.id, f.cache)
        let item = SiteOverviewItem(id: 3, label: "Shop", mainURL: "", visits: 1, previousVisits: 1, pageviews: 1, actions: 1)
        let demo = DemoDataProvider.dashboardSnapshot(siteID: 1, range: .preset(.today), now: now)
        let dashboard = SiteDashboardSnapshot(
            profileID: id, siteID: 3, range: demo.range, summary: demo.summary, actionsSummary: nil, sparkline: [], topPages: [],
            topReferrers: [], topCountries: [], fetchedAt: now
        )
        let changes: [(String, Bool, () throws -> Void)] = [
            ("overview", true, { try cache.saveOverview(OverviewSnapshot(profileID: id, period: .today, sites: [item], fetchedAt: now)) }),
            // Matomo 4 may answer a refused token like that.
            ("empty overview", false, { try cache.saveOverview(OverviewSnapshot(profileID: id, period: .today, sites: [], fetchedAt: now)) }),
            ("dashboard", true, { try cache.saveDashboard(dashboard) }),
            ("site list", true, { try cache.saveSites([MatomoSite(id: 3, name: "Shop", mainURL: "")], for: id) }),
            ("empty site list", false, { try cache.saveSites([], for: id) }),
            ("edit", true, { cache.deleteReportMetadata(for: id) }),
            ("deletion", true, { cache.deleteAll(for: id) }),
        ]
        let other = UUID()
        cache.saveTokenRefusal(for: other, at: now)
        for (name, clears, change) in changes {
            cache.saveTokenRefusal(for: id, at: now)
            try change()
            #expect((cache.loadTokenRefusal(for: id) == nil) == clears, "\(name)")
        }
        #expect(cache.loadTokenRefusal(for: other) == now)
        cache.saveTokenRefusal(for: id, at: now)
        for file in try FileManager.default.contentsOfDirectory(at: cache.snapshotsDirectoryURL, includingPropertiesForKeys: nil) {
            #expect(try !String(contentsOf: file, encoding: .utf8).contains("secret-tok"))
        }
    }

    /// The server is edited while its answer is on the way.
    @Test func answersOfTheOldTokenAreNotKept() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        let (tokens, id) = (f.tokens, f.profile.id)
        f.server.onRequest = { _ in try? tokens.save(token: "new-tok", for: id) }
        let sites = f.cache.loadSites(for: id)
        #expect(await f.site(now).status == .needsData(.unreachable))
        try tokens.save(token: "secret-tok", for: id)
        #expect(await f.topSites(now).status == .needsData(.unreachable))
        #expect(f.cache.loadOverview(profileID: id, period: .today) == nil)
        #expect(f.cache.loadWidgetSite(profileID: id, siteID: 3) == nil)
        #expect(f.cache.loadSites(for: id) == sites)

        // Nor does the old token's refusal stop the new one.
        try tokens.save(token: "secret-tok", for: id)
        f.server.mode = .authentication
        _ = await f.site(now)
        #expect(f.refusedAt == nil)
    }

    @Test(arguments: ["MultiSites.getAll", "SitesManager.getSitesWithAtLeastViewAccess"])
    func aServerEditedWhileLookingForASiteIsNotWithoutSites(editedAt: String) async throws {
        for widget in 0 ..< 3 {
            let f = try fixture(listsSite: false)
            defer { f.container.cleanup() }
            let (tokens, id) = (f.tokens, f.profile.id)
            f.server.onRequest = { method in
                if method == editedAt { try? tokens.save(token: "new-tok", for: id) }
            }
            // An empty overview leads to the site list.
            let transport = MockHTTPTransport { [server = f.server] request in
                let method = queryDictionary(from: request.url)["method"] ?? ""
                server.onRequest(method)
                return (Data((method == "MultiSites.getAll" ? "[]" : #"[{"idsite":"3","name":"Shop","main_url":""}]"#).utf8), 200)
            }
            let loader = WidgetDataLoader(
                profileRegistry: f.registry, snapshotCache: f.cache, tokenStore: tokens,
                apiClient: MatomoAPIClient(transport: transport), calendar: Self.utc
            )
            let status: WidgetEntryStatus = switch widget {
            case 0: await loader.loadGoalsEntry(pinnedProfileID: id, pinnedSiteID: nil, now: now).status
            case 1: await loader.loadLiveEntry(pinnedProfileID: id, pinnedSiteID: nil, now: now).status
            default: await loader.loadSiteEntry(pinnedProfileID: id, pinnedSiteID: nil, includeTopPages: false, now: now).status
            }
            #expect(status == .needsData(.unreachable), "widget \(widget)")
            #expect(f.cache.loadSites(for: id).isEmpty)
        }
    }
}
