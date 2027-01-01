import SwiftUI
import UjelangCore
import XCTest
@testable import Ujelang

/// Which loads count for the rating question, and which way through the screens leads to it.
@MainActor
final class RatingPromptTests: XCTestCase {
    private static let site = MatomoSite(id: 3, name: "Blog", mainURL: "https://stats.example.com")
    private static let other = MatomoSite(id: 4, name: "Shop", mainURL: "https://shop.example.com")
    private var suite: String!
    private var defaults: UserDefaults!
    private var now = ISO8601DateFormatter().date(from: "2027-01-04T12:00:00Z")!

    override func setUp() async throws {
        suite = "ujelang-rating-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    private func makePrompt(version: String = "1.3") -> RatingPrompt {
        RatingPrompt(defaults: defaults, version: version, nowProvider: { [unowned self] in now })
    }

    private func nextDay(_ count: Int = 1) {
        now = now.addingTimeInterval(Double(count) * 86400)
    }

    private func harness(answers: Bool) -> NavigationHarness {
        NavigationHarness(transport: ConcurrentMockTransport { request in
            guard answers else { throw URLError(.cannotConnectToHost) }
            let sent = (request.url?.absoluteString ?? "") + String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            let json = sent.contains("VisitsSummary.get") && !sent.contains("period=day") ? #"{"nb_visits":5}"# : "[]"
            return (Data(json.utf8), 200)
        })
    }

    func testDueAfterFiveDaysAndKeptAcrossLaunches() {
        for _ in 0..<5 {
            let prompt = makePrompt()
            XCTAssertFalse(prompt.isDue)
            prompt.dashboardLoaded(true)
            XCTAssertFalse(prompt.isDue)
            nextDay()
        }
        nextDay(2)
        let prompt = makePrompt()
        XCTAssertFalse(prompt.isDue, "nothing has loaded in this launch")
        prompt.dashboardLoaded(true)
        XCTAssertTrue(prompt.isDue)
        prompt.dashboardLoaded(false)
        XCTAssertFalse(prompt.isDue, "not right after an error")
        prompt.dashboardLoaded(true)
        prompt.noteQuestion()
        XCTAssertFalse(prompt.isDue)

        let next = makePrompt(version: "1.4")
        next.dashboardLoaded(true)
        XCTAssertFalse(next.isDue)
        XCTAssertEqual(next.state.askedVersion, "1.3")
    }

    func testOnlyOnesOwnServerCounts() async throws {
        let demo = harness(answers: true)
        defer { demo.cleanup() }
        demo.appState.enterDemoMode()
        demo.appState.ratingPrompt = makePrompt()
        let demoSite = SiteDestination(profileID: DemoDataProvider.demoProfile.id, site: DemoDataProvider.sites[0])
        await SiteDashboardViewModel(appState: demo.appState, destination: demoSite).loadAll()
        XCTAssertEqual(demo.appState.ratingPrompt?.state.dayCount, 0)

        for answers in [false, true] {
            let harness = harness(answers: answers)
            defer { harness.cleanup() }
            harness.appState.ratingPrompt = makePrompt()
            let server = try harness.saveServer(sites: [Self.site])
            let model = SiteDashboardViewModel(
                appState: harness.appState, destination: SiteDestination(profileID: server.id, site: Self.site)
            )
            await model.loadAll()
            await model.refresh()
            model.cancelOptionalCards()
            XCTAssertEqual(harness.appState.ratingPrompt?.state.dayCount, answers ? 1 : 0)
        }
    }

    /// Saving a server and a link to the site below the open report shorten the path, too.
    func testAPathShortenedByTheAppDoesNotAsk() async throws {
        let harness = harness(answers: true)
        defer { harness.cleanup() }
        let appState = harness.appState
        let server = try harness.saveServer(sites: [Self.site])
        let prompt = makePrompt()
        for _ in 0..<8 {
            prompt.dashboardLoaded(true)
            nextDay()
        }
        appState.ratingPrompt = prompt
        let root = try HostedRoot(appState: appState, models: ScreenModels(appState: appState))
        defer { root.close() }
        // Asked right before the question. Busy, so that the system never is.
        var questions = 0
        root.host.rootView = AnyView(root.host.rootView.modifier(RatingPromptModifier(appState: appState) {
            questions += 1
            return true
        }))
        /// Longer than the pause before a question.
        func rest() async throws { try await Task.sleep(for: .milliseconds(2000)) }
        let blog = SiteDestination(profileID: server.id, site: Self.site)
        func openReport() async throws {
            appState.navigationPath = [.site(blog), .report(blog, descriptorID: "devices.type")]
            try await rest()
        }

        try await openReport()
        XCTAssertTrue(appState.handleDeepLink(DeepLinkRoute.site(profileID: server.id, siteID: Self.site.id).url))
        XCTAssertEqual(appState.navigationPath.count, 1)
        try await rest()
        XCTAssertEqual(questions, 0, "a link")

        try await openReport()
        try appState.saveProfile(server, token: "new", discoveredSites: [Self.site])
        XCTAssertEqual(appState.navigationPath, [])
        try await rest()
        XCTAssertEqual(questions, 0, "a saved server")

        try await openReport()
        XCTAssertTrue(prompt.isDue)
        // What the navigation stack writes when someone goes back.
        appState.shownPath = [.site(blog)]
        try await rest()
        XCTAssertEqual(appState.navigationPath, [.site(blog)])
        XCTAssertEqual(questions, 1)
    }

    func testOnlyTheWayBackAsks() {
        let id = UUID()
        let blog = SiteDestination(profileID: id, site: Self.site)
        let shop = SiteDestination(profileID: id, site: Self.other)
        XCTAssertTrue(RatingPrompt.isGoingBack(from: [.site(blog)], to: []))
        XCTAssertTrue(RatingPrompt.isGoingBack(from: [.site(blog), .goals(blog)], to: [.site(blog)]))
        XCTAssertFalse(RatingPrompt.isGoingBack(from: [], to: [.site(blog)]))
        XCTAssertFalse(RatingPrompt.isGoingBack(from: [.site(blog)], to: [.site(blog), .goals(blog)]))
        XCTAssertFalse(RatingPrompt.isGoingBack(from: [.site(blog), .goals(blog)], to: [.site(shop)]), "another site")
        XCTAssertFalse(RatingPrompt.isGoingBack(from: [.site(blog)], to: [.site(shop)]))
    }
}
