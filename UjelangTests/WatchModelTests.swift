import UjelangCore
import XCTest

/// N4.3: how often the Watch's screens ask a server, and what they keep. The server is a stand-in.
@MainActor
final class WatchModelTests: XCTestCase {
    private final class Server: HTTPTransport, @unchecked Sendable {
        enum Mode { case working, refused, down }

        private let lock = NSLock()
        private var _mode = Mode.working
        private var _hasLive = true
        private var _methods: [String] = []
        private var _delay = Duration.zero

        var mode: Mode {
            get { lock.withLock { _mode } }
            set { lock.withLock { _mode = newValue } }
        }
        var hasLive: Bool {
            get { lock.withLock { _hasLive } }
            set { lock.withLock { _hasLive = newValue } }
        }
        var delay: Duration {
            get { lock.withLock { _delay } }
            set { lock.withLock { _delay = newValue } }
        }
        /// What was asked since the last look.
        func takeMethods() -> [String] {
            lock.withLock {
                defer { _methods = [] }
                return _methods.sorted()
            }
        }

        func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let method = items.first { $0.name == "method" }?.value ?? ""
            lock.withLock { _methods.append(method) }
            if delay > .zero { try await Task.sleep(for: delay) }
            let body: String
            switch mode {
            case .down: throw URLError(.notConnectedToInternet)
            case .refused: body = #"{"result":"error","message":"Unable to authenticate with the provided token."}"#
            case .working:
                body = switch method {
                case "MultiSites.getAll":
                    #"[{"idsite":"1","label":"One","main_url":"","nb_visits":9,"previous_nb_visits":8,"nb_pageviews":31,"nb_actions":40},"#
                        + #"{"idsite":"2","label":"Two","main_url":"","nb_visits":5,"previous_nb_visits":8,"nb_pageviews":7,"nb_actions":9}]"#
                case "SitesManager.getSitesWithAtLeastViewAccess":
                    #"[{"idsite":"1","name":"One","main_url":""},{"idsite":"2","name":"Two","main_url":""}]"#
                case "Live.getCounters":
                    hasLive ? #"[{"visits":3,"actions":4,"visitors":3}]"# : #"{"result":"error","message":"The plugin Live is not enabled."}"#
                default: #"{"2026-12-16":{"nb_visits":8},"2026-12-17":{"nb_visits":9}}"#
                }
            }
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }

    private let start = ISO8601DateFormatter().date(from: "2026-12-17T12:00:00Z")!
    private let server = Server()
    private let tokens = InMemoryTokenStore()
    private var folder: URL!
    private var clock: Date!
    /// What the link to the iPhone has.
    private var known: [ServerProfile] = []
    private var profile: ServerProfile!
    private var model: WatchModel!

    private var route: WatchSiteRoute { WatchSiteRoute(profileID: profile.id, siteID: 1) }
    /// The list, and the hours of yesterday its change badges are measured against.
    private let listMethods = ["MultiSites.getAll", "VisitTime.getVisitInformationPerServerTime"]
    private let loadSiteMethods = ["MultiSites.getAll", "VisitTime.getVisitInformationPerServerTime", "VisitsSummary.get"]

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("qumara-watch-model-\(UUID().uuidString)")
        clock = start
        profile = ServerProfile(
            id: UUID(), name: "A", baseURL: URL(string: "https://stats.example.com")!, authStyle: .postBody, allowInsecureHTTP: false,
            createdAt: start
        )
        known = [profile]
        try registry.upsert(profile, activate: true)
        try tokens.save(token: "token", for: profile)
        model = makeModel()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private var registry: ProfileRegistry { ProfileRegistry(containerURL: folder) }

    private func makeModel() -> WatchModel {
        WatchModel(servers: { [unowned self] in known }, preferences: SitePreferencesStore(containerURL: folder), now: { [unowned self] in clock }) { window in
            WidgetDataLoader(
                profileRegistry: registry, snapshotCache: SnapshotCache(containerURL: folder), tokenStore: tokens,
                apiClient: MatomoAPIClient(transport: server), freshnessWindow: window
            )
        }
    }

    private func wait(_ seconds: TimeInterval) { clock = clock.addingTimeInterval(seconds) }

    func testTheListPutsFavouritesFirstAndAsksOncePerMinute() async throws {
        try SitePreferencesStore(containerURL: folder).save(SitePreferences(favourites: [2]), profileID: profile.id)
        await model.refreshSites()
        XCTAssertEqual(model.sites?.favourites.map(\.id), [2])
        XCTAssertEqual(model.sites?.others.map(\.id), [1])
        XCTAssertNil(model.sites?.problem)
        XCTAssertEqual(server.takeMethods(), listMethods)
        for _ in 0..<5 {
            wait(11)
            await model.refreshSites()
        }
        XCTAssertEqual(server.takeMethods(), [])
        wait(5)
        await model.refreshSites()
        XCTAssertEqual(server.takeMethods(), listMethods)
    }

    func testOpeningASiteAgainAndAgainAsksNoMoreThanItsLimits() async {
        await model.refreshSite(route)
        await model.refreshLive(route)
        XCTAssertEqual(model.content(of: route)?.site.pageviewsToday, 31)
        XCTAssertEqual(model.content(of: route)?.live?.visitors, 3)
        XCTAssertEqual(server.takeMethods(), ["Live.getCounters"] + loadSiteMethods)
        wait(29)
        await model.refreshSite(route)
        await model.refreshLive(route)
        XCTAssertEqual(server.takeMethods(), [])
        wait(1)
        await model.refreshSite(route)
        await model.refreshLive(route)
        XCTAssertEqual(server.takeMethods(), ["Live.getCounters"], "every 30 seconds")
        wait(30)
        await model.refreshSite(route)
        XCTAssertEqual(server.takeMethods(), loadSiteMethods, "every minute")
        // The app was started again: the numbers are in the cache.
        let restarted = makeModel()
        await restarted.refreshSite(route)
        XCTAssertEqual(restarted.content(of: route)?.site.visitsToday, 9)
        XCTAssertEqual(server.takeMethods(), [])
    }

    func testAServerThatDoesNotAnswerIsNotAskedMoreOften() async {
        await model.refreshSite(route)
        _ = server.takeMethods()
        server.mode = .down
        wait(60)
        await model.refreshSite(route)
        XCTAssertFalse(server.takeMethods().isEmpty)
        XCTAssertEqual(model.content(of: route)?.problem, .connection)
        XCTAssertEqual(model.content(of: route)?.site.visitsToday, 9, "the old number")
        XCTAssertEqual(model.content(of: route)?.site.fetchedAt, start)
        wait(59)
        await model.refreshSite(route)
        XCTAssertEqual(server.takeMethods(), [])
        XCTAssertEqual(model.content(of: route)?.problem, .connection)
        server.mode = .working
        wait(1)
        await model.refreshSite(route)
        XCTAssertNil(model.content(of: route)?.problem)
    }

    /// An hour on both screens, with every screen refreshing as fast as it may.
    func testARefusedTokenIsNotSentAgain() async {
        server.mode = .refused
        await model.refreshSites()
        XCTAssertEqual(server.takeMethods().count, 1)
        XCTAssertEqual(model.sites?.problem, .token)
        for _ in 0..<119 {
            await model.refreshSites()
            await model.refreshSite(route)
            await model.refreshLive(route)
            wait(30)
        }
        XCTAssertEqual(server.takeMethods(), [])
        XCTAssertEqual(model.content(of: route)?.problem, .token)
        // The loader's own limit: one request per hour finds out whether the server takes it again.
        wait(30)
        await model.refreshSites()
        await model.refreshSite(route)
        await model.refreshLive(route)
        XCTAssertEqual(server.takeMethods(), ["SitesManager.getSitesWithAtLeastViewAccess"])
    }

    func testATokenRefusedByTheLiveCounterIsNamed() async {
        await model.refreshSite(route)
        server.mode = .refused
        await model.refreshLive(route)
        XCTAssertEqual(model.content(of: route)?.problem, .token)
        XCTAssertEqual(model.content(of: route)?.site.visitsToday, 9)
        XCTAssertNil(model.content(of: route)?.live)
    }

    func testAServerWithoutLiveDataIsAskedOnce() async {
        server.hasLive = false
        await model.refreshSite(route)
        _ = server.takeMethods()
        await model.refreshLive(route)
        XCTAssertEqual(server.takeMethods(), ["Live.getCounters", "SitesManager.getSitesWithAtLeastViewAccess"])
        XCTAssertNil(model.content(of: route)?.live)
        XCTAssertNil(model.content(of: route)?.problem, "nothing is wrong")
        for _ in 0..<10 {
            wait(30)
            await model.refreshLive(route)
        }
        XCTAssertEqual(server.takeMethods(), [])
    }

    func testWhatTheIPhoneSendsStartsOver() async throws {
        model.path = [route]
        await model.refreshSites()
        await model.refreshSite(route)
        _ = server.takeMethods()

        // Another token for the same server: the site stays open and is asked for at once.
        model.startOver(servers: [profile], isDemoMode: false)
        XCTAssertNil(model.sites)
        XCTAssertNil(model.content(of: route))
        XCTAssertEqual(model.path, [route])
        wait(61)
        await model.refreshSite(route)
        XCTAssertEqual(server.takeMethods(), loadSiteMethods)

        // The server is gone, and an answer that is still on its way isn't shown.
        server.delay = .milliseconds(200)
        wait(61)
        let late = Task { await self.model.refreshSites() }
        try await Task.sleep(for: .milliseconds(50))
        model.startOver(servers: [], isDemoMode: false)
        XCTAssertEqual(model.path, [])
        await late.value
        XCTAssertNil(model.sites)
    }

    /// SwiftUI starts loading again when this value changes. A tap on another site's complication changes nothing else.
    func testAnotherSiteOnScreenLoadsAnew() {
        let other = WatchSiteRoute(profileID: profile.id, siteID: 2)
        model.path = [route]
        let first = model.loading(of: route, isActive: true)
        XCTAssertTrue(first.isOn)
        XCTAssertEqual(first, model.loading(of: route, isActive: true))
        XCTAssertNotEqual(first, model.loading(of: route, isActive: false))
        XCTAssertFalse(model.loading(of: route, isActive: false).isOn)
        XCTAssertFalse(model.loading(of: nil, isActive: true).isOn, "the list is behind the site")

        model.open(DeepLinkRoute.site(profileID: profile.id, siteID: 2).url, servers: [profile])
        let second = model.loading(of: other, isActive: true)
        XCTAssertTrue(second.isOn)
        XCTAssertNotEqual(first, second)
        XCTAssertFalse(model.loading(of: route, isActive: true).isOn)

        model.startOver(servers: [profile], isDemoMode: false)
        XCTAssertNotEqual(second, model.loading(of: other, isActive: true), "other servers or tokens")
        model.path = []
        XCTAssertTrue(model.loading(of: nil, isActive: true).isOn)
    }

    func testOnlyTheScreenInFrontLoads() async {
        model.path = [route]
        await model.follow(model.loading(of: nil, isActive: true))
        await model.follow(model.loading(of: route, isActive: false))
        XCTAssertEqual(server.takeMethods(), [])
    }

    /// Site 1 of the new address is another site.
    func testASiteOfAServerWithANewAddressIsClosed() throws {
        model.path = [route]
        model.startOver(servers: [profile], isDemoMode: false)
        XCTAssertEqual(model.path, [route])
        let moved = ServerProfile(
            id: profile.id, name: "A", baseURL: URL(string: "https://other.example.com")!, authStyle: .postBody, allowInsecureHTTP: false,
            createdAt: start
        )
        known = [moved]
        model.startOver(servers: known, isDemoMode: false)
        XCTAssertEqual(model.path, [])
        model.path = [route]
        model.startOver(servers: [moved], isDemoMode: false)
        XCTAssertEqual(model.path, [route], "the address is known now")
    }

    /// Started in the background, the app takes a payload before there is a view to call `startOver`.
    func testASiteOpenedAfterAnUnseenChangeOfAddressStaysOpen() {
        known = [ServerProfile(
            id: profile.id, name: "A", baseURL: URL(string: "https://other.example.com")!, authStyle: .postBody, allowInsecureHTTP: false,
            createdAt: start
        )]
        model.open(DeepLinkRoute.site(profileID: profile.id, siteID: 1).url, servers: known)
        model.startOver(servers: known, isDemoMode: false)
        XCTAssertEqual(model.path, [route])
    }

    /// Closing a screen cancels its task. The request goes on, or the next visit would find a used limit and no answer.
    func testARequestSurvivesItsScreen() async throws {
        server.delay = .milliseconds(200)
        let screen = Task { await self.model.followSite(self.route) }
        try await Task.sleep(for: .milliseconds(50))
        screen.cancel()
        await screen.value
        XCTAssertEqual(model.content(of: route)?.site.visitsToday, 9)
        XCTAssertNil(model.content(of: route)?.problem)
        XCTAssertEqual(server.takeMethods(), loadSiteMethods, "and no live counter any more")
    }

    func testTwoVisitsAtOnceShareARequest() async {
        server.delay = .milliseconds(50)
        let one = Task { await self.model.refreshSites() }
        let two = Task { await self.model.refreshSites() }
        await one.value
        await two.value
        XCTAssertEqual(server.takeMethods(), listMethods)
    }

    func testDemoModeNeverAsks() async throws {
        try registry.setDemoMode(true)
        await model.refreshSites()
        XCTAssertEqual(model.sites?.isDemo, true)
        let demo = WatchSiteRoute(profileID: DemoDataProvider.demoProfileID, siteID: 2)
        await model.refreshSite(demo)
        await model.refreshLive(demo)
        XCTAssertEqual(model.content(of: demo)?.site.siteID, 2)
        XCTAssertNotNil(model.content(of: demo)?.live)
        XCTAssertEqual(server.takeMethods(), [])
    }

    func testAComplicationOpensItsSite() {
        model.open(DeepLinkRoute.site(profileID: profile.id, siteID: 1).url, servers: [profile])
        XCTAssertEqual(model.path, [route])
        model.open(DeepLinkRoute.site(profileID: UUID(), siteID: 1).url, servers: [profile])
        XCTAssertEqual(model.path, [], "a server that is gone")
        model.open(DeepLinkRoute.site(profileID: DemoDataProvider.demoProfileID, siteID: 2).url, servers: [])
        XCTAssertEqual(model.path.map(\.siteID), [2])
        model.open(DeepLinkRoute.overview(profileID: profile.id).url, servers: [profile])
        XCTAssertEqual(model.path, [])
    }

    func testComplicationsAreToldOncePerNewNumber() async {
        XCTAssertFalse(model.takeNewNumbers())
        await model.refreshSites()
        XCTAssertTrue(model.takeNewNumbers())
        XCTAssertFalse(model.takeNewNumbers())
        server.mode = .down
        wait(60)
        await model.refreshSites()
        XCTAssertFalse(model.takeNewNumbers())
    }
}
