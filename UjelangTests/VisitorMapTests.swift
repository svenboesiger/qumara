import Foundation
import SwiftUI
import UjelangCore
import XCTest
@testable import Ujelang

/// The visitor map: the Countries report for the period, the last 30 minutes for "Now", and what stays off the disk.
final class VisitorMapTests: XCTestCase {
    private static let site = MatomoSite(id: 3, name: "Blog", mainURL: "https://stats.example.com")
    nonisolated private static let now = Date(timeIntervalSince1970: 1_798_200_000)
    private static let countriesMethod = "UserCountry.getCountry"
    private static let liveMethod = "Live.getLastVisitsDetails"
    private static let countries = #"""
    [{"label":"Switzerland","nb_visits":120,"code":"ch"},{"label":"Germany","nb_visits":"40","code":"de"},
     {"label":"Unknown","nb_visits":9,"code":"xx"},{"label":"Others","nb_visits":7}]
    """#
    /// Whole visits, as a server sends them that doesn't honour `showColumns`: two of the last 30 minutes from
    /// Switzerland, one from Austria, one from Germany that is older.
    private static let visits = #"""
    [{"idVisit":"8841","visitIp":"203.0.113.7","visitorId":"a1b2c3d4e5f60718","userId":"anna@example.com","countryCode":"ch",
      "city":"Bern","lastActionTimestamp":1798199990,"actionDetails":[{"type":"action","url":"https://example.com/secret"}]},
     {"idVisit":"8840","visitIp":"203.0.113.8","visitorId":"0011223344556677","countryCode":"ch","lastActionTimestamp":"1798198900"},
     {"idVisit":"8839","visitIp":"203.0.113.9","countryCode":"at","lastActionTimestamp":1798199000},
     {"idVisit":"8838","visitIp":"203.0.113.10","countryCode":"de","lastActionTimestamp":1798190000}]
    """#
    private static let secrets = [
        "203.0.113", "a1b2c3d4e5f60718", "0011223344556677", "anna@example.com", "8841", "Bern", "secret", "lastActionTimestamp",
    ]

    /// Answers the two requests of the map, and counts them.
    private final class Server: @unchecked Sendable {
        let requests = RequestRecorder()
        let live: (body: String, status: Int)

        init(live: (body: String, status: Int) = (VisitorMapTests.visits, 200)) {
            self.live = live
        }

        var transport: ConcurrentMockTransport {
            ConcurrentMockTransport { [self] request in
                let url = request.url?.absoluteString ?? ""
                requests.record(url)
                if url.contains(VisitorMapTests.liveMethod) {
                    return (Data(live.body.utf8), live.status)
                }
                return (Data(VisitorMapTests.countries.utf8), 200)
            }
        }

        func count(of method: String) -> Int {
            requests.urls.filter { $0.contains(method) }.count
        }
    }

    /// Pauses that end at once; the second one ends the polling.
    private final class Pauses: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [Duration] = []
        var all: [Duration] { lock.withLock { stored } }

        func pause(_ duration: Duration) throws {
            let count = lock.withLock {
                stored.append(duration)
                return stored.count
            }
            if count >= 2 {
                throw CancellationError()
            }
        }
    }

    @MainActor
    private func makeModel(
        _ harness: NavigationHarness, segment: String? = nil, pauses: Pauses = Pauses()
    ) throws -> VisitorMapViewModel {
        let server = try harness.saveServer(sites: [Self.site])
        return VisitorMapViewModel(
            appState: harness.appState, profileID: server.id, site: Self.site, range: .preset(.last7), segment: segment,
            nowProvider: { Self.now }, liveSleep: { try pauses.pause($0) }
        )
    }

    /// Every file below the harness's folder, with its content.
    @MainActor
    private func files(of harness: NavigationHarness) -> [String: Data] {
        guard let found = FileManager.default.enumerator(at: harness.folder, includingPropertiesForKeys: [.isRegularFileKey]) else {
            return [:]
        }
        var files: [String: Data] = [:]
        for case let url as URL in found {
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true, let data = try? Data(contentsOf: url) {
                files[url.lastPathComponent] = data
            }
        }
        return files
    }

    // MARK: - Period

    @MainActor
    func testMapLoadsTheCountriesOfThePeriodAndKeepsThem() async throws {
        let server = Server()
        let harness = NavigationHarness(transport: server.transport)
        defer { harness.cleanup() }
        let model = try makeModel(harness, segment: "browserCode==FF")
        XCTAssertEqual(model.status, .idle)
        XCTAssertFalse(model.isNowAvailable)

        await model.load()
        XCTAssertEqual(model.status, .loaded)
        XCTAssertFalse(model.isShowingCachedRows)
        XCTAssertEqual(model.periodCounts, ["ch": 120, "de": 40], "no unknown country, no summary row")
        XCTAssertEqual(model.label(for: "ch"), "Switzerland")
        XCTAssertNil(model.label(for: "fr"))
        XCTAssertEqual(model.counts(for: .period), ["ch": 120, "de": 40])

        XCTAssertEqual(server.requests.urls.count, 1, "the period asks for the countries and nothing live")
        let url = try XCTUnwrap(server.requests.urls.first)
        for part in [Self.countriesMethod, "idSite=3", "period=range", "date=last7", "filter_limit=250", "segment=browserCode%3D%3DFF"] {
            XCTAssertTrue(url.contains(part), "\(part): \(url)")
        }

        // Kept like any report, for its range and segment: the next time the map is there before the answer.
        let again = VisitorMapViewModel(
            appState: harness.appState, profileID: model.profileID, site: Self.site, range: .preset(.last7),
            segment: "browserCode==FF", nowProvider: { Self.now }
        )
        try harness.appState.tokenStore.deleteToken(for: model.profileID)
        await again.load()
        XCTAssertEqual(again.periodCounts, ["ch": 120, "de": 40])
        XCTAssertTrue(again.isShowingCachedRows)
        guard case .failed = again.status else {
            return XCTFail("expected a failure without a token, got \(again.status)")
        }
        XCTAssertEqual(server.requests.urls.count, 1, "without a token nothing is sent")
        let other = VisitorMapViewModel(
            appState: harness.appState, profileID: model.profileID, site: Self.site, range: .preset(.last30),
            segment: "browserCode==FF", nowProvider: { Self.now }
        )
        await other.load()
        XCTAssertEqual(other.periodCounts, [:], "another range has no copy")
    }

    @MainActor
    func testMapIsUnavailableWhenTheServerHasNoCountries() async throws {
        let requests = RequestRecorder()
        let harness = NavigationHarness(transport: ConcurrentMockTransport { request in
            requests.record(request.url?.absoluteString ?? "")
            return (Data(#"{"result":"error","message":"The plugin UserCountry is not enabled."}"#.utf8), 200)
        })
        defer { harness.cleanup() }
        let model = try makeModel(harness)
        await model.load()
        XCTAssertEqual(model.status, .unavailable)
        XCTAssertEqual(model.periodCounts, [:])
        XCTAssertFalse(model.shouldPollLive, "nothing live is asked of a server that refused the map")
        XCTAssertEqual(requests.urls.count, 1)
        XCTAssertFalse(harness.appState.snapshotCache.hasTokenRefusal(for: model.profileID))
    }

    @MainActor
    func testMapAsksNothingLiveAfterARefusedToken() async throws {
        let requests = RequestRecorder()
        let harness = NavigationHarness(transport: ConcurrentMockTransport { request in
            requests.record(request.url?.absoluteString ?? "")
            return (Data(#"{"result":"error","message":"Unable to authenticate with the provided token."}"#.utf8), 401)
        })
        defer { harness.cleanup() }
        let model = try makeModel(harness)
        await model.load()
        guard case .failed = model.status else {
            return XCTFail("a refused token is no missing report: \(model.status)")
        }
        XCTAssertFalse(model.shouldPollLive)
        XCTAssertTrue(harness.appState.snapshotCache.hasTokenRefusal(for: model.profileID))
        XCTAssertEqual(requests.urls.count, 1)

        // And when the token is refused only later, while the map is open, the polling ends with that answer.
        await model.pollLive()
        XCTAssertEqual(requests.urls.count, 2)
        XCTAssertFalse(model.isNowAvailable)
    }

    // MARK: - Now

    @MainActor
    func testMapHidesNowWhenLiveIsRefused() async throws {
        let refusals: [(body: String, status: Int)] = [
            (#"{"result":"error","message":"The plugin Live is not enabled."}"#, 200),
            (#"{"result":"error","message":"You can't access this resource as it requires a 'view' access for the website id = 3."}"#, 200),
            ("Forbidden", 403),
        ]
        for refusal in refusals {
            let server = Server(live: refusal)
            let harness = NavigationHarness(transport: server.transport)
            defer { harness.cleanup() }
            let pauses = Pauses()
            let model = try makeModel(harness, pauses: pauses)
            await model.load()
            XCTAssertTrue(model.shouldPollLive)
            model.mode = .now

            await model.pollLive()
            XCTAssertFalse(model.isNowAvailable, refusal.body)
            XCTAssertEqual(model.shownMode, .period, "the period stays on screen: \(refusal.body)")
            XCTAssertNil(model.liveCounts, refusal.body)
            XCTAssertFalse(model.isLiveOutdated, refusal.body)
            // The map of the period is untouched, and nothing is asked a second time.
            XCTAssertEqual(model.status, .loaded, refusal.body)
            XCTAssertEqual(model.counts(for: model.shownMode), ["ch": 120, "de": 40], refusal.body)
            XCTAssertEqual(server.count(of: Self.liveMethod), 1, refusal.body)
            XCTAssertTrue(pauses.all.isEmpty, "no second try: \(refusal.body)")
            XCTAssertFalse(harness.appState.snapshotCache.hasTokenRefusal(for: model.profileID), "no refused token: \(refusal.body)")
        }
    }

    @MainActor
    func testMapWritesNoCacheForNow() async throws {
        let server = Server()
        let harness = NavigationHarness(transport: server.transport)
        defer { harness.cleanup() }
        let pauses = Pauses()
        let model = try makeModel(harness, segment: "browserCode==FF", pauses: pauses)
        await model.load()
        let before = files(of: harness)
        XCTAssertTrue(before.keys.contains { $0.hasPrefix("breakdown-") }, "the period's countries are kept: \(before.keys.sorted())")

        // Two answers, 30 seconds apart; the second pause ends the test's polling.
        await model.pollLive()
        XCTAssertEqual(pauses.all, [.seconds(30), .seconds(30)])
        XCTAssertEqual(server.count(of: Self.liveMethod), 2)
        XCTAssertTrue(model.isNowAvailable)
        XCTAssertEqual(model.liveCounts, ["ch": 2, "at": 1], "the last 30 minutes only")
        XCTAssertFalse(model.isLiveOutdated)
        XCTAssertEqual(model.shownMode, .period, "the mode is the user's choice")
        model.mode = .now
        XCTAssertEqual(model.shownMode, .now)
        XCTAssertEqual(model.counts(for: .now), ["ch": 2, "at": 1])
        XCTAssertEqual(model.counts(for: .period), ["ch": 120, "de": 40])

        let url = try XCTUnwrap(server.requests.urls.first { $0.contains(Self.liveMethod) })
        for part in [
            "idSite=3", "period=day", "date=today", "doNotFetchActions=1", "showColumns=countryCode,lastActionTimestamp",
            "filter_limit=500", "segment=browserCode%3D%3DFF",
        ] {
            XCTAssertTrue(url.removingPercentEncoding?.contains(part.removingPercentEncoding ?? part) == true, "\(part): \(url)")
        }

        // Nothing of "Now" is on disk: no new file, no changed file, and nothing of a visit in any of them.
        let after = files(of: harness)
        XCTAssertEqual(after.keys.sorted(), before.keys.sorted())
        XCTAssertEqual(after, before)
        for (name, data) in after {
            let text = String(decoding: data, as: UTF8.self)
            for secret in Self.secrets {
                XCTAssertFalse(text.contains(secret), "\(secret) in \(name)")
            }
        }
        // Nor in what the model holds, as far as it can be printed.
        var dump = ""
        Swift.dump(model.liveCounts, to: &dump)
        for secret in Self.secrets {
            XCTAssertFalse(dump.contains(secret), secret)
        }

        // A map opened again starts without "Now" until the server has answered.
        let again = VisitorMapViewModel(
            appState: harness.appState, profileID: model.profileID, site: Self.site, range: .preset(.last7),
            segment: "browserCode==FF", nowProvider: { Self.now }
        )
        XCTAssertNil(again.liveCounts)
        XCTAssertFalse(again.isNowAvailable)
    }

    @MainActor
    func testMapKeepsNowThroughAFailedRefreshAndSaysSo() async throws {
        let fails = RequestRecorder()
        let harness = NavigationHarness(transport: ConcurrentMockTransport { request in
            let url = request.url?.absoluteString ?? ""
            if url.contains(Self.liveMethod) {
                if !fails.urls.isEmpty {
                    throw URLError(.notConnectedToInternet)
                }
                fails.record(url)
                return (Data(Self.visits.utf8), 200)
            }
            return (Data(Self.countries.utf8), 200)
        })
        defer { harness.cleanup() }
        let model = try makeModel(harness)
        await model.load()
        await model.pollLive()
        XCTAssertEqual(model.liveCounts, ["ch": 2, "at": 1], "what was on screen stays")
        XCTAssertTrue(model.isLiveOutdated)
        XCTAssertTrue(model.isNowAvailable)
    }

    /// The period's refresh failed, so nothing live is asked for either: the counts of "Now" are old, and say so.
    @MainActor
    func testMapMarksNowAsOutdatedWhenThePeriodFails() async throws {
        let isOffline = RequestRecorder()
        let harness = NavigationHarness(transport: ConcurrentMockTransport { request in
            if !isOffline.urls.isEmpty {
                throw URLError(.notConnectedToInternet)
            }
            let url = request.url?.absoluteString ?? ""
            return (Data((url.contains(Self.liveMethod) ? Self.visits : Self.countries).utf8), 200)
        })
        defer { harness.cleanup() }
        let model = try makeModel(harness)
        await model.load()
        await model.pollLive()
        XCTAssertEqual(model.liveCounts, ["ch": 2, "at": 1])
        XCTAssertFalse(model.isLiveOutdated)

        isOffline.record("offline")
        await model.load()
        guard case .failed = model.status else {
            return XCTFail("expected a failure, got \(model.status)")
        }
        XCTAssertFalse(model.shouldPollLive)
        XCTAssertTrue(model.isNowAvailable, "what was on screen stays")
        XCTAssertEqual(model.liveCounts, ["ch": 2, "at": 1])
        XCTAssertTrue(model.isLiveOutdated, "and is marked as not current")

        // Without live counts there is nothing to mark.
        let other = VisitorMapViewModel(
            appState: harness.appState, profileID: model.profileID, site: Self.site, range: .preset(.last30), nowProvider: { Self.now }
        )
        await other.load()
        XCTAssertFalse(other.isLiveOutdated)
    }

    // MARK: - Demo Mode and the dashboard

    @MainActor
    func testMapInDemoModeNeedsNoNetwork() async throws {
        let requests = RequestRecorder()
        let harness = NavigationHarness(transport: ConcurrentMockTransport { request in
            requests.record(request.url?.absoluteString ?? "")
            throw URLError(.notConnectedToInternet)
        })
        defer { harness.cleanup() }
        harness.appState.enterDemoMode()
        let site = DemoDataProvider.sites[0]
        let destination = SiteDestination(profileID: DemoDataProvider.demoProfileID, site: site)
        let dashboard = SiteDashboardViewModel(appState: harness.appState, destination: destination, nowProvider: { Self.now })
        let model = dashboard.makeVisitorMapViewModel()
        XCTAssertEqual(model.site, site)
        XCTAssertEqual(model.range, dashboard.range)
        XCTAssertNil(model.segment)

        await model.load()
        await model.pollLive()
        XCTAssertEqual(model.status, .loaded)
        XCTAssertEqual(model.periodCounts.count, 14)
        XCTAssertTrue(model.isNowAvailable)
        XCTAssertEqual(model.liveCounts, DemoDataProvider.liveCountries(siteID: site.id))
        XCTAssertTrue(requests.urls.isEmpty)
        XCTAssertTrue(files(of: harness).keys.allSatisfy { !$0.hasPrefix("breakdown-") }, "Demo Mode keeps nothing")

        // The screen is a route like the other reports, with a model of its own that lives while it is open.
        let models = ScreenModels(appState: harness.appState, nowProvider: { Self.now })
        harness.appState.navigationPath = [.site(destination), .visitorMap(destination)]
        models.pathChanged()
        let screen = try XCTUnwrap(models.visitorMap(for: .visitorMap(destination)))
        XCTAssertTrue(screen === models.visitorMap(for: .visitorMap(destination)))
        XCTAssertEqual(AppRoute.visitorMap(destination).destination, destination)
    }

    // MARK: - Texts

    @MainActor
    func testMapSummaryNamesTheCountriesAndTheLargest() {
        let english = Locale(identifier: "en_US")
        XCTAssertEqual(
            VisitorMapView.entries(counts: ["de": 40, "ch": 120, "at": 40], label: { $0 == "ch" ? "Schweiz" : nil }, locale: english),
            [
                VisitorMapView.Entry(code: "ch", name: "Switzerland", count: 120),
                VisitorMapView.Entry(code: "at", name: "Austria", count: 40),
                VisitorMapView.Entry(code: "de", name: "Germany", count: 40),
            ],
            "most visits first, then by name, in the app's language"
        )
        XCTAssertEqual(VisitorMapView.countryName("ch", label: "Switzerland", locale: Locale(identifier: "de_CH")), "Schweiz")
        XCTAssertEqual(VisitorMapView.countryName("q1", label: "Kosovo", locale: english), "Kosovo", "the server's name for a code the system doesn't know")
        XCTAssertEqual(VisitorMapView.countryName("q1", label: nil, locale: english), "Q1")
        guard Bundle.main.preferredLocalizations.first == "en" else {
            return
        }
        let entries = VisitorMapView.entries(counts: ["de": 40, "ch": 120], label: { _ in nil }, locale: english)
        XCTAssertEqual(VisitorMapView.summary(entries, mode: .period), "Visits from 2 countries, most from Switzerland")
        XCTAssertEqual(VisitorMapView.summary(Array(entries.prefix(1)), mode: .period), "Visits from one country: Switzerland")
        XCTAssertEqual(VisitorMapView.summary([], mode: .period), "No visits were recorded for this period.")
        XCTAssertEqual(VisitorMapView.summary(entries, mode: .now), "Visitors from 2 countries in the last 30 minutes, most from Switzerland")
        XCTAssertEqual(VisitorMapView.summary(Array(entries.prefix(1)), mode: .now), "Visitors from one country in the last 30 minutes: Switzerland")
        XCTAssertEqual(VisitorMapView.summary([], mode: .now), "No visitors in the last 30 minutes")
        XCTAssertEqual(VisitorMapView.sentence(entries[0], mode: .period), "Switzerland, 120 visits")
        XCTAssertEqual(VisitorMapView.sentence(VisitorMapView.Entry(code: "ch", name: "Switzerland", count: 1), mode: .now), "Switzerland, 1 visitor")
    }

    @MainActor
    func testMapOutlinesACountryOnlyAfterATap() {
        let entries = [
            VisitorMapView.Entry(code: "ch", name: "Switzerland", count: 120), VisitorMapView.Entry(code: "de", name: "Germany", count: 40),
        ]
        // Until a tap the line under the map names the country with the most visits, and the map outlines none.
        XCTAssertEqual(VisitorMapView.namedCountry(tapped: nil, entries: entries), "ch")
        XCTAssertNil(VisitorMapView.outlinedCountry(tapped: nil))
        XCTAssertEqual(VisitorMapView.namedCountry(tapped: "fr", entries: entries), "fr")
        XCTAssertEqual(VisitorMapView.outlinedCountry(tapped: "fr"), "fr")
        XCTAssertNil(VisitorMapView.namedCountry(tapped: nil, entries: []))
    }

    @MainActor
    func testMapOutlineLeavesASmallCountrysFillVisible() throws {
        let layout = WorldMapLayout(map: .bundled)
        let size = CGSize(width: 326, height: 326 / layout.aspectRatio)
        let shapes = layout.shapes(in: size)
        // Switzerland is a few points wide on a phone: its outline is a ring around it that touches none of it.
        let small = try XCTUnwrap(shapes.first { $0.code == "ch" }).path.boundingRect
        XCTAssertLessThan(small.width, 8)
        let ring = try XCTUnwrap(layout.outline(of: "ch", in: size))
        let hole = ring.boundingRect.insetBy(dx: WorldMapLayout.outlineWidth, dy: WorldMapLayout.outlineWidth)
        XCTAssertTrue(hole.contains(small), "\(hole) around \(small)")
        XCTAssertGreaterThanOrEqual(ring.boundingRect.width, small.width + 6)
        // A large country is outlined along its border.
        let large = try XCTUnwrap(shapes.first { $0.code == "br" }).path
        XCTAssertEqual(layout.outline(of: "br", in: size)?.boundingRect, large.boundingRect)
        XCTAssertNil(layout.outline(of: "sg", in: size))
        XCTAssertNil(layout.outline(of: "", in: size))
    }

    @MainActor
    func testMapOutlineCirclesTheLargestPartOfACountryOfIslands() throws {
        let layout = WorldMapLayout(map: .bundled)
        let size = CGSize(width: 326, height: 326 / layout.aspectRatio)
        // Fiji lies on both sides of the 180th meridian: its parts are at the two ends of the map, and a ring
        // around all of them would be larger than the map.
        let fiji = try XCTUnwrap(layout.shapes(in: size).first { $0.code == "fj" }).path.boundingRect
        XCTAssertGreaterThan(fiji.width, 300)
        let ring = try XCTUnwrap(layout.outline(of: "fj", in: size)).boundingRect
        XCTAssertLessThan(ring.width, 16, "a ring around the largest island, to be seen on the map")
        XCTAssertGreaterThanOrEqual(ring.width, 6)
        XCTAssertLessThan(ring.height, 16)
        let centre = try XCTUnwrap(layout.dotCentre(of: "fj", in: size))
        XCTAssertTrue(ring.insetBy(dx: 2, dy: 2).contains(centre), "around the place of the country's dot: \(ring), \(centre)")
        XCTAssertTrue(CGRect(origin: .zero, size: size).contains(ring), "\(ring) on the map")

        // Japan with its islands is narrow and high: the ring goes around the largest of them, not around all.
        let japan = try XCTUnwrap(layout.shapes(in: size).first { $0.code == "jp" }).path.boundingRect
        let around = try XCTUnwrap(layout.outline(of: "jp", in: size)).boundingRect
        let aroundAll = hypot(japan.width, japan.height) + 2 * WorldMapLayout.ringMargin
        XCTAssertLessThan(around.width, aroundAll - 3, "\(around) around the largest part of \(japan)")
        XCTAssertLessThan(around.height, aroundAll - 3, "\(around) around the largest part of \(japan)")
        XCTAssertTrue(around.contains(try XCTUnwrap(layout.dotCentre(of: "jp", in: size))))
    }

    @MainActor
    func testMapOutlineOfANarrowCountryIsNoLargeCircle() throws {
        let layout = WorldMapLayout(map: .bundled)
        let size = CGSize(width: 326, height: 326 / layout.aspectRatio)
        // Mongolia is wide and low, Colombia and Myanmar are narrow and high: each in one piece, lower or narrower
        // than a border can show. A circle around the whole of one covers its neighbours.
        for code in ["mn", "co", "mm"] {
            let country = try XCTUnwrap(layout.shapes(in: size).first { $0.code == code }).path.boundingRect
            XCTAssertLessThan(min(country.width, country.height), WorldMapLayout.smallestOutlinedSide, code)
            let outline = try XCTUnwrap(layout.outline(of: code, in: size))
            let ring = outline.boundingRect
            // As wide and as high as the country and a margin, not its diagonal both ways.
            XCTAssertEqual(ring.width, country.width + 2 * WorldMapLayout.ringMargin, accuracy: 0.01, code)
            XCTAssertEqual(ring.height, country.height + 2 * WorldMapLayout.ringMargin, accuracy: 0.01, code)
            // The line keeps its distance from all of the country, also where the ring is round.
            let free = country.insetBy(dx: -1, dy: -1)
            for corner in [CGPoint(x: free.minX, y: free.minY), CGPoint(x: free.maxX, y: free.minY), CGPoint(x: free.minX, y: free.maxY), CGPoint(x: free.maxX, y: free.maxY)] {
                XCTAssertTrue(outline.contains(corner), "\(code): \(corner) inside \(ring)")
            }
        }
        // A country about as wide as high still gets a circle.
        let small = try XCTUnwrap(layout.shapes(in: size).first { $0.code == "lu" } ?? layout.shapes(in: size).first { $0.code == "ch" })
        let circle = try XCTUnwrap(layout.outline(of: small.code, in: size))
        let bounds = circle.boundingRect
        XCTAssertFalse(circle.contains(CGPoint(x: bounds.minX + 1, y: bounds.minY + 1)), "round at its corners")
    }

    // MARK: - Drawing

    @MainActor
    func testMapLayoutFitsTheWorldAndFindsACountryUnderAPoint() throws {
        let layout = WorldMapLayout(map: .bundled)
        XCTAssertGreaterThan(layout.aspectRatio, 2)
        XCTAssertLessThan(layout.aspectRatio, 2.6, "without Antarctica the map is flatter than the whole projection")
        let size = CGSize(width: 400, height: 400 / layout.aspectRatio)
        let shapes = layout.shapes(in: size)
        XCTAssertEqual(shapes.count, WorldMap.bundled.countries.count)
        let bounds = shapes.reduce(CGRect.null) { $0.union($1.path.boundingRect) }
        XCTAssertGreaterThanOrEqual(bounds.minX, -0.5)
        XCTAssertLessThanOrEqual(bounds.maxX, size.width + 0.5)
        XCTAssertGreaterThanOrEqual(bounds.minY, -0.5)
        XCTAssertLessThanOrEqual(bounds.maxY, size.height + 0.5)
        XCTAssertGreaterThan(bounds.width, size.width * 0.95)
        XCTAssertGreaterThan(bounds.height, size.height * 0.95)

        // North is up and east is right.
        let bern = layout.point(MapPoint(lon: 7.45, lat: 46.95), in: size)
        let sydney = layout.point(MapPoint(lon: 151.2, lat: -33.9), in: size)
        XCTAssertLessThan(bern.x, sydney.x)
        XCTAssertLessThan(bern.y, sydney.y)
        XCTAssertEqual(layout.code(at: bern, in: size), "ch")
        XCTAssertEqual(layout.code(at: sydney, in: size), "au")
        XCTAssertEqual(layout.code(at: layout.point(MapPoint(lon: 28.2, lat: -29.6), in: size), in: size), "ls", "Lesotho, in South Africa's hole")
        XCTAssertNil(layout.code(at: layout.point(MapPoint(lon: -30, lat: 0), in: size), in: size), "the Atlantic")
        XCTAssertNil(layout.code(at: layout.point(MapPoint(lon: 46, lat: 10), in: size), in: size), "a territory without a code is land and no country")
        // A dot is found before the land under it, and a little beyond its edge.
        let centre = try XCTUnwrap(layout.dotCentre(of: "ch", in: size))
        XCTAssertEqual(layout.code(at: CGPoint(x: centre.x + 9, y: centre.y), in: size, dots: ["ch": 4]), "ch")
        XCTAssertNil(layout.dotCentre(of: "sg", in: size), "too small for the map's scale")

        XCTAssertLessThan(WorldMapLayout.dotRadius(count: 1, width: 400), WorldMapLayout.dotRadius(count: 10, width: 400))
        XCTAssertEqual(WorldMapLayout.dotRadius(count: 100_000, width: 400), WorldMapLayout.dotRadius(count: 1_000_000, width: 400), "a dot has a largest size")
    }
}
