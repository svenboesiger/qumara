import Foundation
import SwiftUI
import UjelangCore
import XCTest
@testable import Ujelang

/// The wall display: what it asks the server and how often, what it shows when the server refuses or can't be
/// reached, and that the screen may sleep again when it is left.
final class WallTests: XCTestCase {
    nonisolated private static let start = Date(timeIntervalSince1970: 1_798_200_000)
    private static let sitesMethod = "MultiSites.getAll"
    private static let liveMethod = "Live.getCounters"
    private static let hoursMethod = "VisitTime.getVisitInformationPerServerTime"
    private static let pagesMethod = "Actions.getPageUrls"

    /// Three sites as the server lists them; the shop is the busiest today.
    private static let sites = #"""
    [{"idsite":1,"label":"Blog","main_url":"https://blog.example.com","nb_visits":120,"previous_nb_visits":100,"nb_pageviews":300},
     {"idsite":2,"label":"Shop","main_url":"https://shop.example.com","nb_visits":"480","previous_nb_visits":"600"},
     {"idsite":3,"label":"Docs","main_url":"https://docs.example.com","nb_visits":40,"previous_nb_visits":0}]
    """#
    private static let live = #"[{"visits":"9","actions":"31","visitors":"7"}]"#
    private static let hours = #"[{"label":"0h","nb_visits":3},{"label":"1h","nb_visits":"12"},{"label":"2h","nb_visits":5}]"#
    private static let pages = #"""
    [{"label":"/pricing","nb_hits":210,"url":"https://shop.example.com/pricing"},
     {"label":"/","nb_hits":"140","url":"https://shop.example.com/"},
     {"label":"/cart","nb_hits":90,"url":"https://shop.example.com/cart"}]
    """#
    private static let pluginOff = #"{"result":"error","message":"The plugin Live is not enabled."}"#
    private static let refusedToken = #"{"result":"error","message":"Unable to authenticate with the provided token. It is either invalid, expired or is required to be sent as a POST parameter."}"#

    /// The wall's server. Each report answers as set; `isDown` makes every request fail like a lost connection.
    private final class Server: @unchecked Sendable {
        let requests = RequestRecorder()
        private let lock = NSLock()
        private var answers: [String: (body: String, status: Int)] = [
            WallTests.sitesMethod: (WallTests.sites, 200), WallTests.liveMethod: (WallTests.live, 200),
            WallTests.hoursMethod: (WallTests.hours, 200), WallTests.pagesMethod: (WallTests.pages, 200),
        ]
        private var down = false

        var isDown: Bool {
            get { lock.withLock { down } }
            set { lock.withLock { down = newValue } }
        }

        func answer(_ method: String, _ body: String, status: Int = 200) {
            lock.withLock { answers[method] = (body, status) }
        }

        var transport: ConcurrentMockTransport {
            ConcurrentMockTransport { [self] request in
                let url = request.url?.absoluteString ?? ""
                requests.record(url)
                if isDown {
                    throw URLError(.notConnectedToInternet)
                }
                let found = lock.withLock { answers.first { url.contains($0.key) }?.value }
                guard let found else {
                    return (Data(#"{"result":"error","message":"Unknown method"}"#.utf8), 200)
                }
                return (Data(found.body.utf8), found.status)
            }
        }

        func count(of method: String, site: Int? = nil) -> Int {
            requests.urls.filter { url in
                guard url.contains(method) else { return false }
                guard let site else { return true }
                return url.contains("idSite=\(site)&") || url.hasSuffix("idSite=\(site)")
            }.count
        }
    }

    /// The wall's clock. A pause ends at once and moves the time on; the last pause that is allowed ends the run.
    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var current = WallTests.start
        private var left = 0

        var now: Date { lock.withLock { current } }

        func allow(_ pauses: Int) {
            lock.withLock { left = pauses }
        }

        func pause(_ duration: Duration) throws {
            let isLast = lock.withLock {
                current += TimeInterval(duration.components.seconds)
                left -= 1
                return left <= 0
            }
            if isLast {
                throw CancellationError()
            }
        }
    }

    private typealias IdleTimer = RecordingIdleTimer

    /// What a test does between two looks of the wall: called before each pause, with the number of the pause.
    @MainActor
    private final class Between {
        var action: ((Int) -> Void)?
        private var pauses = 0

        func pause() {
            pauses += 1
            action?(pauses)
        }
    }

    /// A token store that counts how often a token is read.
    private final class CountingTokenStore: TokenStore, @unchecked Sendable {
        private let store = InMemoryTokenStore()
        private let lock = NSLock()
        private var count = 0

        var reads: Int {
            get { lock.withLock { count } }
            set { lock.withLock { count = newValue } }
        }

        func save(token: String, for profileID: UUID) throws { try store.save(token: token, for: profileID) }
        func deleteToken(for profileID: UUID) throws { try store.deleteToken(for: profileID) }
        func loadToken(for profileID: UUID) throws -> String? {
            lock.withLock { count += 1 }
            return try store.loadToken(for: profileID)
        }
    }

    @MainActor
    private func makeModel(
        _ harness: NavigationHarness, clock: Clock, settings: WallSettings = WallSettings(), idleTimer: IdleTimer? = nil,
        between: Between? = nil
    ) throws -> WallDisplayViewModel {
        let server = try harness.saveServer(sites: [MatomoSite(id: 2, name: "Shop", mainURL: "https://shop.example.com")])
        return WallDisplayViewModel(
            appState: harness.appState, profileID: server.id, settings: settings, idleTimer: idleTimer ?? IdleTimer(),
            nowProvider: { clock.now },
            sleep: {
                await between?.pause()
                try clock.pause($0)
            }
        )
    }

    /// Runs the wall for this many seconds of its clock.
    @MainActor
    private func run(_ model: WallDisplayViewModel, _ clock: Clock, seconds: Int) async {
        clock.allow(seconds)
        await model.run()
    }

    private static let onlyShop = WallSettings(scope: .chosen, chosenSiteIDs: [2])

    // MARK: - What it shows

    @MainActor
    func testWallShowsVisitsWhenLiveIsRefused() async throws {
        let server = Server()
        server.answer(Self.liveMethod, Self.pluginOff)
        let harness = NavigationHarness(transport: server.transport)
        defer { harness.cleanup() }
        let clock = Clock()
        let model = try makeModel(harness, clock: clock, settings: Self.onlyShop)
        XCTAssertEqual(model.status, .loading)
        XCTAssertNil(model.page(at: clock.now))

        await run(model, clock, seconds: 100)
        XCTAssertEqual(model.status, .showing)
        let page = try XCTUnwrap(model.page(at: clock.now))
        XCTAssertEqual(page.site.id, 2)
        XCTAssertEqual(page.headline, .visits, "no live visitors on this server: today's visits are the large number")
        XCTAssertEqual(page.number, 480)
        XCTAssertEqual(page.count, 1)
        XCTAssertEqual(page.hours, [HourRow(hour: 0, visits: 3), HourRow(hour: 1, visits: 12), HourRow(hour: 2, visits: 5)])
        XCTAssertEqual(page.pages.map(\.label), ["/pricing", "/", "/cart"])
        XCTAssertEqual(page.pages.map(\.value), [210, 140, 90])
        // The server said no once; it is not asked every 30 seconds.
        XCTAssertEqual(server.count(of: Self.liveMethod), 1)
        // The list of sites once more, right after the "no": it says that the token still works.
        XCTAssertEqual(server.count(of: Self.sitesMethod), 2)

        // Another site of the same server is asked for itself.
        let both = Server()
        both.answer(Self.liveMethod, Self.pluginOff)
        let other = NavigationHarness(transport: both.transport)
        defer { other.cleanup() }
        let otherClock = Clock()
        let rotating = try makeModel(other, clock: otherClock, settings: WallSettings(scope: .chosen, chosenSiteIDs: [2, 1]))
        await run(rotating, otherClock, seconds: 100)
        XCTAssertEqual(both.count(of: Self.liveMethod, site: 2), 1)
        XCTAssertEqual(both.count(of: Self.liveMethod, site: 1), 1)
        XCTAssertEqual(rotating.page(at: Self.start.addingTimeInterval(25))?.headline, .visits)
        XCTAssertEqual(rotating.page(at: Self.start.addingTimeInterval(25))?.number, 120)
    }

    @MainActor
    func testWallShowsLiveVisitorsWithTodaysVisits() async throws {
        let server = Server()
        let harness = NavigationHarness(transport: server.transport)
        defer { harness.cleanup() }
        let clock = Clock()
        let model = try makeModel(harness, clock: clock, settings: Self.onlyShop)
        await run(model, clock, seconds: 5)
        let page = try XCTUnwrap(model.page(at: clock.now))
        XCTAssertEqual(page.headline, .live)
        XCTAssertEqual(page.number, 7, "unique visitors of the last 30 minutes")
        XCTAssertNil(page.asOf)
        XCTAssertEqual(page.site.visits, 480)
        XCTAssertEqual(page.site.previousVisits, 600)

        let sent = server.requests.urls
        XCTAssertEqual(sent.count, 4, "\(sent)")
        let sites = try XCTUnwrap(sent.first { $0.contains(Self.sitesMethod) })
        for part in ["period=day", "date=today"] {
            XCTAssertTrue(sites.contains(part), "\(part): \(sites)")
        }
        let live = try XCTUnwrap(sent.first { $0.contains(Self.liveMethod) })
        for part in ["idSite=2", "lastMinutes=30"] {
            XCTAssertTrue(live.contains(part), "\(part): \(live)")
        }
        let hours = try XCTUnwrap(sent.first { $0.contains(Self.hoursMethod) })
        for part in ["idSite=2", "period=day", "date=today", "hideFutureHoursWhenToday=1"] {
            XCTAssertTrue(hours.contains(part), "\(part): \(hours)")
        }
        let pages = try XCTUnwrap(sent.first { $0.contains(Self.pagesMethod) })
        for part in ["idSite=2", "period=day", "date=today", "filter_limit=3"] {
            XCTAssertTrue(pages.contains(part), "\(part): \(pages)")
        }
        // Totals only: nothing is asked about single visits, and no report is told a date made on the device.
        XCTAssertFalse(sent.contains { $0.contains("Live.getLastVisitsDetails") || $0.contains("Live.getVisitorProfile") })
        XCTAssertFalse(sent.contains { $0.contains("date=20") })
    }

    @MainActor
    func testWallHidesWhatTheServerDoesNotHave() async throws {
        let server = Server()
        server.answer(Self.hoursMethod, #"{"result":"error","message":"The plugin VisitTime is not enabled."}"#)
        let harness = NavigationHarness(transport: server.transport)
        defer { harness.cleanup() }
        let clock = Clock()
        let model = try makeModel(harness, clock: clock, settings: Self.onlyShop)
        await run(model, clock, seconds: 400)
        let page = try XCTUnwrap(model.page(at: clock.now))
        XCTAssertNil(page.hours, "no bars, and the rest of the site is there")
        XCTAssertEqual(page.pages.count, 3)
        XCTAssertEqual(page.number, 7)
        XCTAssertEqual(model.status, .showing)
        XCTAssertEqual(server.count(of: Self.hoursMethod), 1, "a report the server does not have is not asked for again")
        XCTAssertEqual(server.count(of: Self.pagesMethod), 2, "the pages again after five minutes")
    }

    @MainActor
    func testWallMarksOldNumbersWithTheirTime() async throws {
        let server = Server()
        let harness = NavigationHarness(transport: server.transport)
        defer { harness.cleanup() }
        let clock = Clock()
        let model = try makeModel(harness, clock: clock, settings: Self.onlyShop)
        await run(model, clock, seconds: 10)
        XCTAssertNil(model.page(at: clock.now)?.asOf)
        XCTAssertEqual(server.requests.urls.count, 4)

        // The network goes: the numbers stay, and the server is tried once every 30 seconds, not once a second.
        server.isDown = true
        server.requests.reset()
        await run(model, clock, seconds: 190)
        XCTAssertEqual(clock.now, Self.start.addingTimeInterval(200))
        XCTAssertEqual(server.requests.urls.count, 6, "at 30, 60, 90, 120, 150 and 180 seconds: \(server.requests.urls)")
        XCTAssertEqual(model.status, .showing)
        XCTAssertNil(model.page(at: Self.start.addingTimeInterval(120))?.asOf, "two minutes old is still current")
        let old = try XCTUnwrap(model.page(at: Self.start.addingTimeInterval(121)))
        XCTAssertEqual(old.asOf, Self.start, "older than two minutes: the time of the last answer takes the live dot's place")
        XCTAssertEqual(old.number, 7)
        XCTAssertEqual(old.headline, .live)
        XCTAssertEqual(old.pages.count, 3)

        // It comes back: the next answer is current again.
        server.isDown = false
        await run(model, clock, seconds: 40)
        XCTAssertNil(model.page(at: clock.now)?.asOf)

        // Today's visits as the large number come with the list of sites, every five minutes: between two answers
        // they are as current as the wall has them, and show no time.
        server.answer(Self.liveMethod, Self.pluginOff)
        let refused = Clock()
        let other = NavigationHarness(transport: server.transport)
        defer { other.cleanup() }
        let between = Between()
        let visits = try makeModel(other, clock: refused, settings: Self.onlyShop, between: between)
        var marked: [Int] = []
        between.action = { pause in
            let page = visits.page(at: refused.now)
            if page?.headline != .visits || page?.asOf != nil {
                marked.append(pause)
            }
        }
        server.requests.reset()
        await run(visits, refused, seconds: 310)
        XCTAssertEqual(server.count(of: Self.sitesMethod), 3, "at 0 seconds, at 1 after the server's no to the live visitors, and at 301")
        XCTAssertEqual(marked, [], "the seconds in which today's visits showed a time")
        // The network goes: two minutes after the answer that did not come, the number shows its time.
        server.isDown = true
        await run(visits, refused, seconds: 500)
        XCTAssertNil(visits.page(at: Self.start.addingTimeInterval(301 + 420))?.asOf, "expected at 601 seconds, late by two minutes")
        XCTAssertEqual(visits.page(at: Self.start.addingTimeInterval(301 + 421))?.asOf, Self.start.addingTimeInterval(301))
        server.isDown = false
        await run(visits, refused, seconds: 40)
        XCTAssertNil(visits.page(at: refused.now)?.asOf, "asked again when the server is back")
    }

    @MainActor
    func testWallAsksAgainForWhatASiteRefusedOnce() async throws {
        // The server says no to the live visitors and to the hours, once each.
        let server = Server()
        server.answer(Self.liveMethod, Self.pluginOff)
        server.answer(Self.hoursMethod, #"{"result":"error","message":"The plugin VisitTime is not enabled."}"#)
        let harness = NavigationHarness(transport: server.transport)
        defer { harness.cleanup() }
        let clock = Clock()
        let model = try makeModel(harness, clock: clock, settings: Self.onlyShop)
        await run(model, clock, seconds: 100)
        XCTAssertEqual(model.page(at: clock.now)?.headline, .visits)
        XCTAssertNil(model.page(at: clock.now)?.hours)
        server.answer(Self.liveMethod, Self.live)
        server.answer(Self.hoursMethod, Self.hours)
        // Not asked for half an hour.
        await run(model, clock, seconds: 1690)
        XCTAssertEqual(clock.now, Self.start.addingTimeInterval(1790))
        XCTAssertEqual(server.count(of: Self.liveMethod), 1)
        XCTAssertEqual(server.count(of: Self.hoursMethod), 1)
        XCTAssertEqual(model.page(at: clock.now)?.headline, .visits)
        // Then again, and the site has what the server gives now.
        await run(model, clock, seconds: 20)
        let page = try XCTUnwrap(model.page(at: clock.now))
        XCTAssertEqual(page.headline, .live, "the live visitors are back half an hour after the server's no")
        XCTAssertEqual(page.number, 7)
        XCTAssertEqual(page.hours?.count, 3)
        XCTAssertEqual(server.count(of: Self.liveMethod), 2)
        XCTAssertEqual(server.count(of: Self.hoursMethod), 2)

        // An answer about the live visitors that can't be read is no refusal: the last number stays, and the server
        // is asked again 30 seconds later.
        let odd = Server()
        let other = NavigationHarness(transport: odd.transport)
        defer { other.cleanup() }
        let otherClock = Clock()
        let reading = try makeModel(other, clock: otherClock, settings: Self.onlyShop)
        await run(reading, otherClock, seconds: 10)
        XCTAssertEqual(reading.page(at: otherClock.now)?.number, 7)
        odd.answer(Self.liveMethod, "<html>Bad gateway</html>")
        await run(reading, otherClock, seconds: 60)
        XCTAssertEqual(odd.count(of: Self.liveMethod), 3, "at 0, 30 and 60 seconds")
        let kept = try XCTUnwrap(reading.page(at: otherClock.now))
        XCTAssertEqual(kept.headline, .live)
        XCTAssertEqual(kept.number, 7)
        XCTAssertNil(kept.asOf, "70 seconds old")
        XCTAssertEqual(reading.page(at: Self.start.addingTimeInterval(121))?.asOf, Self.start, "not current: with its time")
        odd.answer(Self.liveMethod, #"[{"visits":"4","actions":"9","visitors":"3"}]"#)
        await run(reading, otherClock, seconds: 30)
        XCTAssertEqual(reading.page(at: otherClock.now)?.number, 3)
        XCTAssertNil(reading.page(at: otherClock.now)?.asOf)
    }

    // MARK: - How often it asks

    @MainActor
    func testWallAsksForTheShowingSiteAndTheNextOne() async throws {
        let server = Server()
        let harness = NavigationHarness(transport: server.transport)
        defer { harness.cleanup() }
        let clock = Clock()
        // Shop, Blog, Docs: by today's visits.
        let model = try makeModel(harness, clock: clock)

        await run(model, clock, seconds: 10)
        XCTAssertEqual(model.page(at: clock.now)?.site.id, 2)
        XCTAssertEqual(model.page(at: clock.now)?.count, 3)
        XCTAssertEqual(server.count(of: Self.liveMethod, site: 2), 1)
        XCTAssertEqual(server.count(of: Self.liveMethod), 1, "the sites that don't show are not asked about")
        XCTAssertEqual(server.count(of: Self.hoursMethod), 1)

        // Five seconds before its turn the next site is asked about, so that it shows with its numbers.
        await run(model, clock, seconds: 8)
        XCTAssertEqual(model.page(at: clock.now)?.site.id, 2)
        XCTAssertEqual(server.count(of: Self.liveMethod, site: 1), 1)
        XCTAssertEqual(server.count(of: Self.hoursMethod, site: 1), 1)
        XCTAssertEqual(server.count(of: Self.pagesMethod, site: 1), 1)
        XCTAssertEqual(model.page(at: Self.start.addingTimeInterval(20))?.site.id, 1)
        XCTAssertEqual(model.page(at: Self.start.addingTimeInterval(20))?.number, 7)

        // Ten minutes: every site once in each minute of the rotation, the list of sites and each site's hours and
        // pages every five minutes.
        await run(model, clock, seconds: 582)
        XCTAssertEqual(clock.now, Self.start.addingTimeInterval(600))
        XCTAssertEqual(server.count(of: Self.liveMethod, site: 2), 11, "at the start, and before each of its ten turns since")
        for site in 1...3 {
            if site != 2 {
                XCTAssertEqual(server.count(of: Self.liveMethod, site: site), 10, "site \(site)")
            }
            XCTAssertEqual(server.count(of: Self.hoursMethod, site: site), 2, "site \(site)")
            XCTAssertEqual(server.count(of: Self.pagesMethod, site: site), 2, "site \(site)")
        }
        XCTAssertEqual(server.count(of: Self.sitesMethod), 2)

        // One site alone is asked about every 30 seconds.
        let alone = Server()
        let other = NavigationHarness(transport: alone.transport)
        defer { other.cleanup() }
        let otherClock = Clock()
        let single = try makeModel(other, clock: otherClock, settings: Self.onlyShop)
        await run(single, otherClock, seconds: 100)
        XCTAssertEqual(alone.count(of: Self.liveMethod), 4, "at 0, 30, 60 and 90 seconds")
    }

    @MainActor
    func testWallKeepsItsOrderUntilTheRotationStartsAgain() async throws {
        let server = Server()
        let harness = NavigationHarness(transport: server.transport)
        defer { harness.cleanup() }
        let clock = Clock()
        let model = try makeModel(harness, clock: clock)
        await run(model, clock, seconds: 290)
        XCTAssertEqual((0..<3).map { model.page(at: Self.start.addingTimeInterval(Double($0) * 20))?.site.id }, [2, 1, 3])

        // By the next answer the blog is the busiest, and the docs are gone from the server.
        server.answer(Self.sitesMethod, #"""
        [{"idsite":1,"label":"Blog","nb_visits":900,"previous_nb_visits":100},{"idsite":2,"label":"Shop","nb_visits":"500","previous_nb_visits":"600"}]
        """#)
        await run(model, clock, seconds: 15)
        // 305 seconds: the shop shows since 300, and stays for its 20 seconds, with its new number.
        let showing = try XCTUnwrap(model.page(at: clock.now))
        XCTAssertEqual(showing.site.id, 2)
        XCTAssertEqual(showing.site.visits, 500)
        XCTAssertEqual(showing.count, 3)
        XCTAssertEqual(model.page(at: Self.start.addingTimeInterval(325))?.site.id, 1)
        XCTAssertEqual(model.page(at: Self.start.addingTimeInterval(345))?.site.id, 3, "until the rotation starts again")
        // From the next round on: the blog first, and two sites.
        let next = try XCTUnwrap(model.page(at: Self.start.addingTimeInterval(360)))
        XCTAssertEqual(next.site.id, 1)
        XCTAssertEqual(next.count, 2)
        XCTAssertEqual(model.page(at: Self.start.addingTimeInterval(380))?.site.id, 2)
        XCTAssertEqual(model.page(at: Self.start.addingTimeInterval(400))?.site.id, 1)
        await run(model, clock, seconds: 100)
        XCTAssertEqual(model.page(at: Self.start.addingTimeInterval(400))?.site.id, 1)
        XCTAssertEqual(model.page(at: clock.now)?.count, 2)
    }

    // MARK: - Stopping

    @MainActor
    func testWallStopsAfterRefusedToken() async throws {
        // Refused from the start.
        let server = Server()
        server.answer(Self.sitesMethod, Self.refusedToken)
        let harness = NavigationHarness(transport: server.transport)
        defer { harness.cleanup() }
        let clock = Clock()
        let idle = IdleTimer()
        let model = try makeModel(harness, clock: clock, idleTimer: idle)
        await run(model, clock, seconds: 400)
        guard case let .stopped(message) = model.status else {
            return XCTFail("expected the wall to stop, got \(model.status)")
        }
        XCTAssertTrue(message.contains("authenticate"), message)
        XCTAssertEqual(server.requests.urls.count, 1, "nothing after the refusal: \(server.requests.urls)")
        XCTAssertEqual(clock.now, Self.start, "the wall did not wait for more")
        XCTAssertNil(model.page(at: clock.now))
        XCTAssertFalse(idle.isIdleTimerDisabled, "nothing moves any more, so the screen may sleep")
        // Coming back to the app does not ask again.
        await run(model, clock, seconds: 60)
        XCTAssertEqual(server.requests.urls.count, 1)

        // Refused while the wall runs, by a live request with status 401.
        let later = Server()
        let other = NavigationHarness(transport: later.transport)
        defer { other.cleanup() }
        let otherClock = Clock()
        let running = try makeModel(other, clock: otherClock)
        await run(running, otherClock, seconds: 10)
        XCTAssertEqual(running.status, .showing)
        later.answer(Self.liveMethod, Self.refusedToken, status: 401)
        later.requests.reset()
        await run(running, otherClock, seconds: 400)
        guard case .stopped = running.status else {
            return XCTFail("expected the wall to stop, got \(running.status)")
        }
        // The next site's hours and pages, then its live visitors, which the server refuses: nothing after that.
        XCTAssertEqual(later.requests.urls.count, 3, "\(later.requests.urls)")
        XCTAssertEqual(later.count(of: Self.liveMethod), 1)
        XCTAssertTrue(later.requests.urls.last?.contains(Self.liveMethod) == true)

        // Without a token nothing is sent at all.
        let silent = Server()
        let third = NavigationHarness(transport: silent.transport)
        defer { third.cleanup() }
        let thirdClock = Clock()
        let tokenless = try makeModel(third, clock: thirdClock)
        try third.appState.tokenStore.deleteToken(for: tokenless.profileID)
        await run(tokenless, thirdClock, seconds: 100)
        guard case .stopped = tokenless.status else {
            return XCTFail("expected the wall to stop, got \(tokenless.status)")
        }
        XCTAssertTrue(silent.requests.urls.isEmpty)
    }

    @MainActor
    func testWallStopsWhenTheListOfSitesIsRefused() async throws {
        // Matomo 4 answers a refused token like a missing permission. From the start:
        let noAccess = #"{"result":"error","message":"You can't access this resource as it requires 'view' access for at least one website."}"#
        let server = Server()
        server.answer(Self.sitesMethod, noAccess)
        let harness = NavigationHarness(transport: server.transport)
        defer { harness.cleanup() }
        let clock = Clock()
        let idle = IdleTimer()
        let model = try makeModel(harness, clock: clock, idleTimer: idle)
        await run(model, clock, seconds: 700)
        guard case let .stopped(message) = model.status else {
            return XCTFail("expected the wall to stop, got \(model.status)")
        }
        XCTAssertTrue(message.contains("'view' access"), message)
        XCTAssertEqual(server.requests.urls.count, 1, "nothing after the refusal: \(server.requests.urls)")
        XCTAssertEqual(clock.now, Self.start, "the wall did not wait for more")
        XCTAssertFalse(idle.isIdleTimerDisabled)
        XCTAssertEqual(idle.changes, [true, false])

        // While sites show, twice in a row: the first refusal may pass, the second, 30 seconds later, is the
        // server's word.
        let later = Server()
        let other = NavigationHarness(transport: later.transport)
        defer { other.cleanup() }
        let otherClock = Clock()
        let otherIdle = IdleTimer()
        let running = try makeModel(other, clock: otherClock, settings: Self.onlyShop, idleTimer: otherIdle)
        await run(running, otherClock, seconds: 290)
        XCTAssertEqual(running.status, .showing)
        later.answer(Self.sitesMethod, noAccess)
        later.requests.reset()
        await run(running, otherClock, seconds: 20)
        XCTAssertEqual(running.status, .showing, "one refusal stops nothing")
        XCTAssertNotNil(running.page(at: otherClock.now))
        XCTAssertEqual(later.requests.urls.count, 1, "the list at 300 seconds, and nothing about a site after it: \(later.requests.urls)")
        await run(running, otherClock, seconds: 700)
        guard case let .stopped(second) = running.status else {
            return XCTFail("expected the wall to stop, got \(running.status)")
        }
        XCTAssertTrue(second.contains("'view' access"), second)
        XCTAssertEqual(otherClock.now, Self.start.addingTimeInterval(330), "stopped at the second refusal, 30 seconds after the first")
        XCTAssertEqual(later.requests.urls.count, 2, "two refused requests in all: \(later.requests.urls)")
        XCTAssertEqual(later.count(of: Self.sitesMethod), 2)
        XCTAssertNil(running.page(at: otherClock.now))
        XCTAssertFalse(otherIdle.isIdleTimerDisabled, "a refused wall does not hold the screen")
        XCTAssertEqual(otherIdle.changes, [true, false, true, false, true, false], "held in each of the three runs, let go after each")
        later.requests.reset()
        await run(running, otherClock, seconds: 100)
        XCTAssertTrue(later.requests.urls.isEmpty, "nothing after it: \(later.requests.urls)")
        XCTAssertFalse(otherIdle.isIdleTimerDisabled)
    }

    @MainActor
    func testWallGoesOnAfterOneRefusedListOfSites() async throws {
        // Three days on the wall; a firewall answers 403 once, or Matomo an error while it restarts, and that
        // answer is the one to the list of sites.
        let noAccess = #"{"result":"error","message":"You can't access this resource as it requires 'view' access for at least one website."}"#
        for (body, status) in [(noAccess, 200), ("Forbidden", 403)] {
            let server = Server()
            let harness = NavigationHarness(transport: server.transport)
            defer { harness.cleanup() }
            let clock = Clock()
            let idle = IdleTimer()
            let between = Between()
            let model = try makeModel(harness, clock: clock, settings: Self.onlyShop, idleTimer: idle, between: between)
            var held: [Bool] = []
            between.action = { _ in held.append(idle.isIdleTimerDisabled) }
            await run(model, clock, seconds: 290)
            XCTAssertEqual(model.status, .showing)
            harness.appState.lastRedactedDiagnostic = nil

            server.answer(Self.sitesMethod, body, status: status)
            server.requests.reset()
            await run(model, clock, seconds: 20)
            XCTAssertEqual(model.status, .showing, "HTTP \(status): one refusal stops nothing")
            // The site's hours, pages and live visitors are due, too. They wait: the refusal may be the token's.
            XCTAssertEqual(server.requests.urls.count, 1, "only the list, at 300 seconds: \(server.requests.urls)")
            XCTAssertEqual(server.count(of: Self.sitesMethod), 1)
            XCTAssertEqual(model.page(at: clock.now)?.site.visits, 480)
            XCTAssertNil(harness.appState.lastRedactedDiagnostic, "nothing is noted for a message that is not shown")

            // 30 seconds later the server answers again: the wall goes on with everything that waited.
            server.answer(Self.sitesMethod, Self.sites.replacingOccurrences(of: #""480""#, with: #""512""#))
            await run(model, clock, seconds: 30)
            XCTAssertEqual(clock.now, Self.start.addingTimeInterval(340))
            XCTAssertEqual(model.status, .showing)
            XCTAssertEqual(server.count(of: Self.sitesMethod), 2, "at 300 and at 330 seconds")
            XCTAssertEqual(server.count(of: Self.hoursMethod), 1, "asked for once the list answered")
            XCTAssertEqual(server.count(of: Self.pagesMethod), 1)
            XCTAssertEqual(server.count(of: Self.liveMethod), 1)
            let fresh = try XCTUnwrap(model.page(at: clock.now))
            XCTAssertEqual(fresh.site.visits, 512)
            XCTAssertNil(fresh.asOf)
            XCTAssertFalse(held.contains(false), "the screen stays on all the while")

            // One refusal after a good answer is the first again, not the second.
            server.answer(Self.sitesMethod, body, status: status)
            await run(model, clock, seconds: 300)
            XCTAssertEqual(model.status, .showing, "HTTP \(status): a refusal after a good answer is a first one")
            XCTAssertEqual(server.count(of: Self.sitesMethod), 3, "five minutes after the good answer, at 630 seconds")
        }
    }

    @MainActor
    func testWallAsksLittleAfterARevokedTokenOnMatomo4() async throws {
        // Matomo 4 answers a token that was taken away like a missing permission, for a site and for the list; a
        // proxy in front of it may make that a 403; and some answer the list with no site at all.
        let noSite = #"{"result":"error","message":"You can't access this resource as it requires 'view' access for the website id = 2."}"#
        let noList = #"{"result":"error","message":"You can't access this resource as it requires 'view' access for at least one website."}"#
        for (site, list, status) in [(noSite, noList, 200), ("Forbidden", "Forbidden", 403), (noSite, "[]", 200)] {
            let server = Server()
            let harness = NavigationHarness(transport: server.transport)
            defer { harness.cleanup() }
            let clock = Clock()
            let idle = IdleTimer()
            // Three sites take turns.
            let model = try makeModel(harness, clock: clock, idleTimer: idle)
            await run(model, clock, seconds: 10)
            XCTAssertEqual(model.status, .showing)

            for method in [Self.hoursMethod, Self.pagesMethod, Self.liveMethod] {
                server.answer(method, site, status: status)
            }
            server.answer(Self.sitesMethod, list, status: status)
            server.requests.reset()
            await run(model, clock, seconds: 900)
            guard case .stopped = model.status else {
                return XCTFail("HTTP \(status), list \(list.prefix(12)): expected the wall to stop, got \(model.status)")
            }
            // The hours of the site whose turn is next, at 15 seconds; the list at once, and once more 30 seconds
            // later. Not three requests for each site in turn, and the list every five minutes.
            let sent = server.requests.urls
            XCTAssertEqual(sent.count, 3, "\(sent)")
            XCTAssertTrue(sent.first?.contains(Self.hoursMethod) == true, "\(sent)")
            XCTAssertEqual(server.count(of: Self.sitesMethod), 2)
            XCTAssertEqual(clock.now, Self.start.addingTimeInterval(46), "stopped at the second refused list")
            XCTAssertFalse(idle.isIdleTimerDisabled, "a refused wall does not hold the screen")
            await run(model, clock, seconds: 100)
            XCTAssertEqual(server.requests.urls.count, 3, "nothing after it")
        }
    }

    @MainActor
    func testWallMarksOnlyTheReportThatOneSiteRefuses() async throws {
        // The server has no hours; the token is fine, as the list of sites says.
        let server = Server()
        server.answer(Self.hoursMethod, #"{"result":"error","message":"The plugin VisitTime is not enabled."}"#)
        let harness = NavigationHarness(transport: server.transport)
        defer { harness.cleanup() }
        let clock = Clock()
        let model = try makeModel(harness, clock: clock, settings: Self.onlyShop)
        await run(model, clock, seconds: 10)
        XCTAssertEqual(model.status, .showing)
        let methods = [Self.sitesMethod, Self.hoursMethod, Self.sitesMethod, Self.pagesMethod, Self.liveMethod]
        let sent = server.requests.urls
        XCTAssertEqual(sent.count, methods.count, "\(sent)")
        for (url, method) in zip(sent, methods) {
            XCTAssertTrue(url.contains(method), "expected \(method), got \(url)")
        }
        let page = try XCTUnwrap(model.page(at: clock.now))
        XCTAssertNil(page.hours)
        XCTAssertEqual(page.pages.count, 3, "the pages and the live visitors are there")
        XCTAssertEqual(page.headline, .live)
        XCTAssertEqual(page.number, 7)

        await run(model, clock, seconds: 390)
        XCTAssertEqual(model.status, .showing)
        XCTAssertEqual(server.count(of: Self.hoursMethod), 1)
        XCTAssertEqual(server.count(of: Self.sitesMethod), 3, "at 0, 1 and 301 seconds")
        XCTAssertEqual(server.count(of: Self.liveMethod), 14, "every 30 seconds from the first second on")
    }

    @MainActor
    func testWallAsksNothingAboutSitesWhileTheTokenIsInDoubt() async throws {
        // A site's report is refused, and the list of sites, which would say why, can't be read or reached.
        let server = Server()
        let harness = NavigationHarness(transport: server.transport)
        defer { harness.cleanup() }
        let clock = Clock()
        let model = try makeModel(harness, clock: clock, settings: Self.onlyShop)
        await run(model, clock, seconds: 10)
        XCTAssertEqual(model.status, .showing)

        server.answer(Self.liveMethod, "Forbidden", status: 403)
        server.answer(Self.sitesMethod, "<html>Bad gateway</html>")
        server.requests.reset()
        await run(model, clock, seconds: 100)
        XCTAssertEqual(clock.now, Self.start.addingTimeInterval(110))
        XCTAssertEqual(model.status, .showing, "an answer that can't be read is no refusal")
        XCTAssertEqual(server.count(of: Self.liveMethod), 1, "at 30 seconds")
        XCTAssertEqual(server.count(of: Self.sitesMethod), 3, "at 31, 61 and 91 seconds")
        XCTAssertEqual(server.requests.urls.count, 4, "\(server.requests.urls)")

        // Nor is a lost connection, which is tried every 30 seconds as always.
        server.isDown = true
        server.requests.reset()
        await run(model, clock, seconds: 60)
        XCTAssertEqual(model.status, .showing)
        XCTAssertEqual(server.requests.urls.count, 2, "at 121 and 151 seconds: \(server.requests.urls)")
        XCTAssertEqual(server.count(of: Self.sitesMethod), 2)

        // The list answers: the token works, and the wall asks about its sites again.
        server.isDown = false
        server.answer(Self.sitesMethod, Self.sites)
        server.requests.reset()
        await run(model, clock, seconds: 30)
        XCTAssertEqual(model.status, .showing)
        XCTAssertEqual(server.count(of: Self.sitesMethod), 1)
        XCTAssertEqual(server.count(of: Self.liveMethod), 0, "the site said no to them 30 minutes ago at most")
        XCTAssertNotNil(model.page(at: clock.now))
    }

    @MainActor
    func testWallGoesOnWhenOneSiteAnswers401() async throws {
        // Newer versions of Matomo answer 401 for a site the token can't see. That is about this site.
        let server = Server()
        server.answer(
            Self.liveMethod, #"{"result":"error","message":"You can't access this resource as it requires 'view' access for the website id = 2."}"#,
            status: 401
        )
        let harness = NavigationHarness(transport: server.transport)
        defer { harness.cleanup() }
        let clock = Clock()
        let model = try makeModel(harness, clock: clock)
        await run(model, clock, seconds: 100)
        XCTAssertEqual(model.status, .showing, "one site's 401 does not stop the wall")
        let page = try XCTUnwrap(model.page(at: Self.start))
        XCTAssertEqual(page.headline, .visits)
        XCTAssertEqual(page.number, 480)
        XCTAssertEqual(page.pages.count, 3)
        XCTAssertEqual(model.page(at: Self.start.addingTimeInterval(25))?.site.id, 1)
        XCTAssertGreaterThan(server.count(of: Self.pagesMethod, site: 3), 0, "the other sites are asked about")
    }

    @MainActor
    func testWallStopsWhenItsServerIsDeleted() async throws {
        let server = Server()
        let harness = NavigationHarness(transport: server.transport)
        defer { harness.cleanup() }
        let clock = Clock()
        let idle = IdleTimer()
        let model = try makeModel(harness, clock: clock, idleTimer: idle)
        await run(model, clock, seconds: 10)
        XCTAssertEqual(model.status, .showing)

        try harness.appState.deleteProfile(model.profileID)
        server.requests.reset()
        await run(model, clock, seconds: 100)
        XCTAssertEqual(model.status, .stopped(String(localized: "Server profile not found.")))
        XCTAssertTrue(server.requests.urls.isEmpty, "\(server.requests.urls)")
        XCTAssertEqual(clock.now, Self.start.addingTimeInterval(10), "the wall did not wait for more")
        XCTAssertNil(model.page(at: clock.now))
        XCTAssertFalse(idle.isIdleTimerDisabled)
    }

    @MainActor
    func testWallReadsTheTokenOnlyWhenItAsks() async throws {
        let server = Server()
        let tokens = CountingTokenStore()
        let harness = NavigationHarness(transport: server.transport, tokenStore: tokens)
        defer { harness.cleanup() }
        let clock = Clock()
        let model = try makeModel(harness, clock: clock, settings: Self.onlyShop)
        tokens.reads = 0
        await run(model, clock, seconds: 100)
        XCTAssertEqual(model.status, .showing)
        XCTAssertEqual(server.count(of: Self.liveMethod), 4, "at 0, 30, 60 and 90 seconds")
        // The wall reads it once for each look that asks the server; `AppState.ask` reads it after each answer, to see
        // that the server is still the one that was asked.
        XCTAssertEqual(server.requests.urls.count, 7, "\(server.requests.urls)")
        XCTAssertEqual(tokens.reads, 4 + 7, "not once a second")
    }

    @MainActor
    func testWallHoldsTheScreenAgainWhileItRuns() async throws {
        let server = Server()
        let harness = NavigationHarness(transport: server.transport)
        defer { harness.cleanup() }
        let clock = Clock()
        let idle = IdleTimer()
        let between = Between()
        let model = try makeModel(harness, clock: clock, settings: Self.onlyShop, idleTimer: idle, between: between)
        var held: [Int: Bool] = [:]
        between.action = { pause in
            // The screen is let go while the wall still runs: the app was inactive for a moment and its task went on.
            if pause == 3 {
                model.releaseIdleTimer()
            }
            held[pause] = idle.isIdleTimerDisabled
        }
        await run(model, clock, seconds: 10)
        XCTAssertEqual(held[2], true)
        XCTAssertEqual(held[3], false)
        XCTAssertEqual(held[5], true, "the wall that runs keeps the screen on, whoever let it go")
        XCTAssertEqual(idle.changes, [true, false, true, false])

        // Something else turns the idle timer on again under the wall.
        between.action = { pause in
            if pause == 3 {
                idle.isIdleTimerDisabled = false
            }
            held[pause] = idle.isIdleTimerDisabled
        }
        await run(model, clock, seconds: 10)
        XCTAssertEqual(held[5], true)
        XCTAssertFalse(idle.isIdleTimerDisabled, "what was set before the wall is put back when it ends")
    }

    @MainActor
    func testWallLetsTheScreenSleepWhileItOnlyShowsAMessage() async throws {
        // No network from the start: there is a message to read, and nothing that moves.
        let server = Server()
        server.isDown = true
        let harness = NavigationHarness(transport: server.transport)
        defer { harness.cleanup() }
        let clock = Clock()
        let idle = IdleTimer()
        let between = Between()
        let model = try makeModel(harness, clock: clock, settings: Self.onlyShop, idleTimer: idle, between: between)
        var held: [Bool] = []
        between.action = { _ in held.append(idle.isIdleTimerDisabled) }
        await run(model, clock, seconds: 10)
        guard case let .failed(message) = model.status else {
            return XCTFail("expected a message, got \(model.status)")
        }
        XCTAssertEqual(held, Array(repeating: false, count: 10), "the screen may sleep while the wall has no site to show")
        XCTAssertNotNil(harness.appState.lastRedactedDiagnostic)

        // The server is tried every 30 seconds; the failure is noted for the diagnostics once, not at every try.
        harness.appState.lastRedactedDiagnostic = nil
        await run(model, clock, seconds: 90)
        XCTAssertEqual(server.requests.urls.count, 4, "at 0, 30, 60 and 90 seconds: \(server.requests.urls)")
        XCTAssertEqual(model.status, .failed(message))
        XCTAssertNil(harness.appState.lastRedactedDiagnostic, "noted once")
        XCTAssertFalse(held.contains(true))

        // The server is there again and answers 503: that is what the wall says now, noted once for its kind.
        server.isDown = false
        server.answer(Self.sitesMethod, "Service Unavailable", status: 503)
        await run(model, clock, seconds: 70)
        guard case let .failed(busy) = model.status else {
            return XCTFail("expected a message, got \(model.status)")
        }
        XCTAssertNotEqual(busy, message, "the first message does not stay when the failure is another")
        XCTAssertTrue(busy.contains("503"), busy)
        XCTAssertEqual(harness.appState.lastRedactedDiagnostic?.contains("503"), true)
        // The connection is lost again: the first message is back, and nothing is noted a second time.
        harness.appState.lastRedactedDiagnostic = nil
        server.isDown = true
        await run(model, clock, seconds: 40)
        XCTAssertEqual(model.status, .failed(message))
        XCTAssertNil(harness.appState.lastRedactedDiagnostic, "once per kind of failure")
        server.isDown = false
        server.answer(Self.sitesMethod, "Service Unavailable", status: 503)
        await run(model, clock, seconds: 40)
        XCTAssertEqual(model.status, .failed(busy))
        XCTAssertNil(harness.appState.lastRedactedDiagnostic, "once per kind of failure")
        XCTAssertFalse(held.contains(true))
        // A page that differs with every answer is the same failure: the first text stays, and nothing is noted.
        server.answer(Self.sitesMethod, "Service Unavailable, request 4711", status: 503)
        await run(model, clock, seconds: 40)
        XCTAssertEqual(model.status, .failed(busy))
        XCTAssertNil(harness.appState.lastRedactedDiagnostic, "once per kind of failure, whatever the page says")
        server.answer(Self.sitesMethod, Self.sites)

        // The server is back: sites show, and the screen stays on.
        server.isDown = false
        held = []
        await run(model, clock, seconds: 40)
        XCTAssertEqual(model.status, .showing)
        XCTAssertEqual(held.last, true)
        XCTAssertFalse(idle.isIdleTimerDisabled, "and may sleep again when the wall ends")
    }

    @MainActor
    func testWallRestoresTheIdleTimer() async throws {
        let server = Server()
        let harness = NavigationHarness(transport: server.transport)
        defer { harness.cleanup() }

        // The screen stays on while the wall runs, and may sleep again when the run ends.
        let clock = Clock()
        let idle = IdleTimer()
        let model = try makeModel(harness, clock: clock, idleTimer: idle)
        XCTAssertFalse(idle.isIdleTimerDisabled, "not before the wall runs")
        await run(model, clock, seconds: 30)
        XCTAssertEqual(idle.changes, [true, false])
        // Coming back holds it again; leaving twice changes nothing more.
        await run(model, clock, seconds: 5)
        model.releaseIdleTimer()
        model.releaseIdleTimer()
        XCTAssertEqual(idle.changes, [true, false, true, false])

        // What was set before the wall is put back, not "off".
        let kept = IdleTimer(isIdleTimerDisabled: true)
        let other = NavigationHarness(transport: server.transport)
        defer { other.cleanup() }
        let otherClock = Clock()
        let keeping = try makeModel(other, clock: otherClock, idleTimer: kept)
        await run(keeping, otherClock, seconds: 5)
        XCTAssertTrue(kept.isIdleTimerDisabled)

        // The app leaves the foreground, or the screen is closed: the task is cancelled in the middle of a pause.
        let waiting = IdleTimer()
        let third = NavigationHarness(transport: server.transport)
        defer { third.cleanup() }
        let profile = try third.saveServer()
        let paused = WallDisplayViewModel(
            appState: third.appState, profileID: profile.id, settings: Self.onlyShop, idleTimer: waiting,
            nowProvider: { Self.start }, sleep: { _ in try await Task.sleep(for: .seconds(3600)) }
        )
        let task = Task { await paused.run() }
        for _ in 0..<2000 where paused.status != .showing {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(paused.status, .showing)
        XCTAssertTrue(waiting.isIdleTimerDisabled)
        task.cancel()
        await task.value
        XCTAssertFalse(waiting.isIdleTimerDisabled)
        XCTAssertEqual(waiting.changes, [true, false])

        // Released at once by the view, before the cancelled task gets to it.
        let direct = IdleTimer()
        let fourth = NavigationHarness(transport: server.transport)
        defer { fourth.cleanup() }
        let fourthProfile = try fourth.saveServer()
        let leaving = WallDisplayViewModel(
            appState: fourth.appState, profileID: fourthProfile.id, settings: Self.onlyShop, idleTimer: direct,
            nowProvider: { Self.start }, sleep: { _ in try await Task.sleep(for: .seconds(3600)) }
        )
        let leavingTask = Task { await leaving.run() }
        for _ in 0..<2000 where !direct.isIdleTimerDisabled {
            try await Task.sleep(for: .milliseconds(5))
        }
        leaving.releaseIdleTimer()
        XCTAssertFalse(direct.isIdleTimerDisabled)
        leavingTask.cancel()
        await leavingTask.value
        XCTAssertEqual(direct.changes, [true, false])
    }

    // MARK: - Demo Mode, settings, close button

    @MainActor
    func testWallDemoShowsTheDemoSitesAndAsksNothing() async throws {
        let server = Server()
        let harness = NavigationHarness(transport: server.transport)
        defer { harness.cleanup() }
        harness.appState.enterDemoMode()
        let clock = Clock()
        let model = WallDisplayViewModel(
            appState: harness.appState, profileID: DemoDataProvider.demoProfileID, settings: WallSettings(),
            idleTimer: IdleTimer(), nowProvider: { clock.now }, sleep: { try clock.pause($0) }
        )
        await run(model, clock, seconds: 400)
        XCTAssertTrue(server.requests.urls.isEmpty)
        XCTAssertEqual(model.status, .showing)
        let overview = DemoDataProvider.overviewSnapshot(period: .today, now: Self.start).sites
        let first = try XCTUnwrap(model.page(at: Self.start))
        XCTAssertEqual(first.site.id, overview.first?.id)
        XCTAssertEqual(first.count, overview.count)
        XCTAssertEqual(first.headline, .live)
        XCTAssertEqual(first.number, DemoDataProvider.liveVisitors(siteID: first.site.id))
        XCTAssertNil(model.page(at: clock.now)?.asOf, "the demo's numbers are never old")
        XCTAssertEqual(first.pages.count, 3)
        XCTAssertEqual(first.hours?.map(\.visits).reduce(0, +), first.site.visits)
        XCTAssertEqual(model.page(at: Self.start.addingTimeInterval(20))?.site.id, overview.dropFirst().first?.id)
    }

    @MainActor
    func testWallSettingsAreKeptPerServerAndGoWithIt() throws {
        let harness = NavigationHarness()
        defer { harness.cleanup() }
        let server = try harness.saveServer()
        XCTAssertEqual(harness.appState.wallSettings(of: server.id), WallSettings())
        let chosen = WallSettings(scope: .chosen, chosenSiteIDs: [3, 1])
        harness.appState.setWallSettings(chosen, of: server.id)
        XCTAssertEqual(harness.appState.wallSettings(of: server.id), chosen)
        XCTAssertEqual(harness.appState.wallSettings(of: DemoDataProvider.demoProfileID), WallSettings())
        let file = harness.folder.appendingPathComponent("wall-\(server.id.uuidString).json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))

        try harness.appState.deleteProfile(server.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    @MainActor
    func testWallCloseButtonShowsForFiveSecondsAfterATap() throws {
        let harness = NavigationHarness()
        defer { harness.cleanup() }
        let clock = Clock()
        let model = try makeModel(harness, clock: clock)
        XCTAssertFalse(model.isCloseButtonVisible(at: Self.start))
        model.tapped()
        XCTAssertTrue(model.isCloseButtonVisible(at: Self.start))
        XCTAssertTrue(model.isCloseButtonVisible(at: Self.start.addingTimeInterval(4.9)))
        XCTAssertFalse(model.isCloseButtonVisible(at: Self.start.addingTimeInterval(5)))
    }
}

/// Stands in for `UIApplication`: what the wall display set the idle timer to, in order.
@MainActor
final class RecordingIdleTimer: IdleTimerControlling {
    private(set) var changes: [Bool] = []
    var isIdleTimerDisabled: Bool {
        didSet { changes.append(isIdleTimerDisabled) }
    }

    init(isIdleTimerDisabled: Bool = false) {
        self.isIdleTimerDisabled = isIdleTimerDisabled
    }
}
