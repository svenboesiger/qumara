import UjelangCore
import WatchConnectivity
import XCTest
@testable import Ujelang

/// N4.2: when the iPhone sends something to the Watch, and what. The session is a stand-in.
@MainActor
final class WatchLinkTests: XCTestCase {
    private final class FakeSession: WatchSession {
        var canSend = true
        var failure: Error?
        private(set) var applicationContext: [String: Any] = [:]
        private(set) var attempts = 0

        func updateApplicationContext(_ context: [String: Any]) throws {
            attempts += 1
            if let failure { throw failure }
            applicationContext = context
        }

        var sent: WatchSyncPayload? { WatchSyncPayload(applicationContext: applicationContext) }
    }

    private var folder: URL!
    private var session: FakeSession!
    private var appState: AppState!
    private var link: PhoneWatchLink!
    private let tokens = InMemoryTokenItems()

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ujelang-watch-\(UUID().uuidString)")
        session = FakeSession()
        appState = AppState(
            profileRegistry: ProfileRegistry(containerURL: folder),
            snapshotCache: SnapshotCache(containerURL: folder),
            tokenStore: KeychainTokenStore(items: tokens, containerURL: folder),
            widgetDiagnosticsLog: WidgetDiagnosticsLog(containerURL: folder),
            alertStore: AlertStore(containerURL: folder),
            sitePreferencesStore: SitePreferencesStore(containerURL: folder),
            pendingRouteStore: PendingRouteStore(containerURL: folder),
            cloudStore: InMemoryCloudKeyValueStore(),
            cloudAccount: InMemoryCloudAccount(Data("one".utf8)),
            assistant: StubAssistant(), searchIndex: RecordingSearchIndex(), defaults: nil,
            reloadWidgets: {}
        )
        link = appState.connectWatch(session)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func server(_ name: String, id: UUID = UUID(), url: String = "https://stats.example.com") -> ServerProfile {
        ServerProfile(
            id: id, name: name, baseURL: URL(string: url)!, authStyle: .postBody, allowInsecureHTTP: false,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
    }

    /// Bools, so that no failure prints a token.
    private func sent(_ token: String, for id: UUID) -> Bool { session.sent?.tokens[id] == token }
    private func neverMentions(_ token: String) -> Bool {
        !String(decoding: session.applicationContext["payload"] as? Data ?? Data(), as: UTF8.self).contains(token)
    }

    func testEveryChangeIsSent() throws {
        let a = server("A"), b = server("B", url: "https://b.example.com")
        try appState.saveProfile(a, token: "token-a", discoveredSites: [])
        XCTAssertEqual(session.sent?.profiles, [a])
        XCTAssertTrue(sent("token-a", for: a.id))

        try appState.saveProfile(a, token: "token-new", discoveredSites: [])
        XCTAssertTrue(sent("token-new", for: a.id))
        XCTAssertTrue(neverMentions("token-a"))

        try appState.saveProfile(b, token: "token-b", discoveredSites: [])
        XCTAssertEqual(session.sent?.activeProfileID, b.id)
        appState.selectProfile(a.id)
        XCTAssertEqual(session.sent?.activeProfileID, a.id)

        appState.updateSitePreferences(of: a.id) { $0.toggleFavourite(4) }
        XCTAssertEqual(session.sent?.favourites[a.id], [4])

        appState.enterDemoMode()
        XCTAssertEqual(session.sent?.isDemoMode, true)
        appState.exitDemoMode()
        XCTAssertEqual(session.sent?.isDemoMode, false)
    }

    func testALinkThatChangesServerOrDemoModeIsSent() throws {
        let a = server("A"), b = server("B", url: "https://b.example.com")
        try appState.saveProfile(a, token: "token-a", discoveredSites: [])
        try appState.saveProfile(b, token: "token-b", discoveredSites: [])
        appState.handleDeepLink(DeepLinkRoute.site(profileID: a.id, siteID: 1).url)
        XCTAssertEqual(session.sent?.activeProfileID, a.id)
        appState.handleDeepLink(DeepLinkRoute.overview(profileID: DemoDataProvider.demoProfileID).url)
        XCTAssertEqual(session.sent?.isDemoMode, true)
        appState.handleDeepLink(DeepLinkRoute.overview(profileID: b.id).url)
        XCTAssertEqual(session.sent?.isDemoMode, false)
        XCTAssertEqual(session.sent?.activeProfileID, b.id)
    }

    func testADeletionIsSentAlthoughATokenCannotBeRead() throws {
        let a = server("A"), b = server("B", url: "https://b.example.com")
        try appState.saveProfile(a, token: "token-a", discoveredSites: [])
        try appState.saveProfile(b, token: "token-b", discoveredSites: [])
        tokens.fail(.read)
        try appState.deleteProfile(a.id)
        XCTAssertEqual(session.sent?.profiles, [b])
        XCTAssertTrue(sent("token-b", for: b.id))
        XCTAssertTrue(neverMentions("token-a"))
    }

    func testADeletedServersTokenDoesNotStayQueued() throws {
        let a = server("A")
        try appState.saveProfile(a, token: "token-a", discoveredSites: [])
        try appState.deleteProfile(a.id)
        XCTAssertEqual(session.sent?.profiles, [])
        XCTAssertTrue(neverMentions("token-a"))
    }

    func testAServerFromAnotherDeviceIsSentWithItsToken() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let shared = InMemoryTokenItems()
        func device(_ name: String) -> AppState {
            let url = folder.appendingPathComponent(name)
            return AppState(
                profileRegistry: ProfileRegistry(containerURL: url), snapshotCache: SnapshotCache(containerURL: url),
                tokenStore: KeychainTokenStore(items: InMemoryTokenItems(sharing: shared), containerURL: url),
                widgetDiagnosticsLog: WidgetDiagnosticsLog(containerURL: url), alertStore: AlertStore(containerURL: url),
                sitePreferencesStore: SitePreferencesStore(containerURL: url), pendingRouteStore: PendingRouteStore(containerURL: url),
                cloudStore: cloud, cloudAccount: InMemoryCloudAccount(Data("one".utf8)), assistant: StubAssistant(), searchIndex: RecordingSearchIndex(), defaults: nil, reloadWidgets: {}
            )
        }
        let other = device("other"), phone = device("phone")
        _ = phone.connectWatch(session)
        phone.setCloudSync(true)
        other.setCloudSync(true)
        let a = server("A")
        try other.saveProfile(a, token: "token-a", discoveredSites: [])
        phone.syncWithCloud()
        XCTAssertEqual(session.sent?.profiles, [a])
        XCTAssertTrue(sent("token-a", for: a.id))
        try other.deleteProfile(a.id)
        phone.syncWithCloud()
        XCTAssertEqual(session.sent?.profiles, [])
        XCTAssertTrue(neverMentions("token-a"))
    }

    func testTheSameIsNotSentTwice() throws {
        try appState.saveProfile(server("A"), token: "token-a", discoveredSites: [])
        let attempts = session.attempts
        link.send()
        appState.activityChanged(isActive: true)
        XCTAssertEqual(session.attempts, attempts)
    }

    func testWithoutAWatchNothingHappens() throws {
        session.canSend = false
        try appState.saveProfile(server("A"), token: "token-a", discoveredSites: [])
        XCTAssertEqual(session.attempts, 0)
        XCTAssertNil(appState.lastRedactedDiagnostic)
        // The Watch app was removed in between.
        session.canSend = true
        session.failure = WCError(.watchAppNotInstalled)
        link.send()
        XCTAssertNil(appState.lastRedactedDiagnostic)
    }

    func testAFailureIsReportedWithoutATokenAndMadeUpForLater() throws {
        session.failure = WCError(.payloadTooLarge)
        let a = server("A")
        try appState.saveProfile(a, token: "token-a", discoveredSites: [])
        XCTAssertNotNil(appState.lastRedactedDiagnostic)
        XCTAssertFalse(appState.formattedDiagnostics().contains("token-a"))
        session.failure = nil
        appState.activityChanged(isActive: true)
        XCTAssertTrue(sent("token-a", for: a.id))
    }

    func testATokenThatCannotBeReadKeepsWhatTheWatchHas() throws {
        try appState.saveProfile(server("A"), token: "token-a", discoveredSites: [])
        let attempts = session.attempts
        tokens.fail(.read)
        link.send()
        XCTAssertEqual(session.attempts, attempts)
        XCTAssertTrue(link.answer(to: WatchSyncPayload.request).isEmpty)
    }

    func testTheWatchGetsAnAnswerThatIsNewerThanWhatItHas() throws {
        XCTAssertTrue(link.answer(to: WatchSyncPayload.request).isEmpty, "no server list yet")
        let a = server("A")
        try appState.saveProfile(a, token: "token-a", discoveredSites: [])
        let before = try XCTUnwrap(session.sent?.sentAt)
        // Also with a clock that was put back.
        let answer = try XCTUnwrap(WatchSyncPayload(
            applicationContext: link.answer(to: WatchSyncPayload.request, now: before.addingTimeInterval(-3600))
        ))
        XCTAssertGreaterThan(answer.sentAt, before)
        XCTAssertEqual(answer.profiles, [a])
        XCTAssertTrue(answer.tokens[a.id] == "token-a")
        XCTAssertEqual(session.sent?.sentAt, answer.sentAt, "the next one has to be newer again")
        XCTAssertTrue(link.answer(to: ["request": "other"]).isEmpty)
    }
}
