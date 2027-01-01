import CoreSpotlight
import UjelangCore
import XCTest
@testable import Ujelang

/// Stands in for the system's search in every test: notes what it is told, and what it would hold after that.
final class RecordingSearchIndex: SearchIndexing, @unchecked Sendable {
    enum Call: Equatable {
        case replace(domain: String, entries: [SpotlightEntry], stale: [String])
        case remove(domain: String)
        case removeAll

        var isReplace: Bool {
            if case .replace = self { true } else { false }
        }
    }

    private let lock = NSLock()
    private var _calls: [Call] = []
    private var _failed: [Call] = []
    private var _failures = 0

    /// The calls that were carried out.
    var calls: [Call] { lock.withLock { _calls } }
    /// The calls that were refused, see `failures`.
    var failed: [Call] { lock.withLock { _failed } }
    /// How many of the next calls fail.
    var failures: Int {
        get { lock.withLock { _failures } }
        set { lock.withLock { _failures = newValue } }
    }

    /// The entries per domain after every call that was carried out.
    var entries: [String: [SpotlightEntry]] {
        calls.reduce(into: [:]) { held, call in
            switch call {
            case let .replace(domain, entries, stale):
                let gone = Set(stale + entries.map(\.id))
                let kept = (held[domain] ?? []).filter { !gone.contains($0.id) } + entries
                held[domain] = kept.isEmpty ? nil : kept
            case let .remove(domain): held[domain] = nil
            case .removeAll: held = [:]
            }
        }
    }

    private func note(_ call: Call) -> Bool {
        lock.withLock {
            if _failures > 0 {
                _failures -= 1
                _failed.append(call)
                return false
            }
            _calls.append(call)
            return true
        }
    }

    func replace(domain: String, with entries: [SpotlightEntry], removing stale: [String]) async -> Bool {
        note(.replace(domain: domain, entries: entries, stale: stale))
    }

    func remove(domain: String) async -> Bool {
        note(.remove(domain: domain))
    }

    func removeAll() async -> Bool {
        note(.removeAll)
    }
}

/// P1.5: the sites in Spotlight follow the saved site lists, go with their server, and can be turned off.
@MainActor
final class SpotlightTests: XCTestCase {
    private var folder: URL!
    private var index: RecordingSearchIndex!
    private var defaults: UserDefaults!
    private var suite: String!
    private var appState: AppState!
    private let tokens = InMemoryTokenStore()

    nonisolated private static let overviewRows = #"[{"idsite":"1","name":"Store","label":"Store","main_url":"https://store.example.com","nb_visits":5,"previous_nb_visits":4,"nb_pageviews":9,"nb_actions":9}]"#
    private let shop = MatomoSite(id: 1, name: "Shop", mainURL: "https://shop.example.com")
    private let blog = MatomoSite(id: 2, name: "Blog", mainURL: "https://blog.example.com")

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ujelang-spotlight-\(UUID().uuidString)")
        index = RecordingSearchIndex()
        suite = "ujelang-spotlight-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        appState = makeAppState()
    }

    override func tearDown() async throws {
        BackgroundAlerts.afterCheck = nil
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }

    /// The app, launched on what the one before left.
    private var apiClient: MatomoAPIClient {
        MatomoAPIClient(transport: ConcurrentMockTransport { _ in (Data(Self.overviewRows.utf8), 200) })
    }

    private func makeAppState() -> AppState {
        AppState(
            profileRegistry: ProfileRegistry(containerURL: folder),
            snapshotCache: SnapshotCache(containerURL: folder),
            tokenStore: tokens,
            apiClient: apiClient,
            widgetDiagnosticsLog: WidgetDiagnosticsLog(containerURL: folder),
            alertStore: AlertStore(containerURL: folder),
            sitePreferencesStore: SitePreferencesStore(containerURL: folder),
            pendingRouteStore: PendingRouteStore(containerURL: folder),
            cloudStore: InMemoryCloudKeyValueStore(),
            cloudAccount: InMemoryCloudAccount(),
            assistant: StubAssistant(),
            searchIndex: index,
            defaults: defaults,
            reloadWidgets: {}
        )
    }

    private func server(_ name: String = "Studio", id: UUID = UUID(), url: String = "https://stats.example.com") -> ServerProfile {
        ServerProfile(
            id: id, name: name, baseURL: URL(string: url)!, authStyle: .postBody, allowInsecureHTTP: false,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
    }

    private func held() async -> [String: [SpotlightEntry]] {
        await appState.searchIndexSettled()
        return index.entries
    }

    func testSavingSitesReplacesTheServersEntries() async throws {
        let studio = server()
        try appState.saveProfile(studio, token: "tok", discoveredSites: [shop, blog])
        var entries = await held()
        XCTAssertEqual(entries, [studio.id.uuidString: SpotlightEntries.make(profile: studio, sites: [shop, blog])])
        XCTAssertEqual(entries[studio.id.uuidString]?.map(\.title), ["Shop", "Blog"])
        XCTAssertEqual(entries[studio.id.uuidString]?.map(\.subtitle), ["Studio", "Studio"])

        // The overview's answer is the list now: one site, with another name.
        let store = MatomoSite(id: 1, name: "Store", mainURL: "https://store.example.com")
        let overview = OverviewViewModel(appState: appState)
        await overview.load()
        await appState.checkSiteList(of: studio.id, now: Date())?.value
        entries = await held()
        XCTAssertEqual(entries, [studio.id.uuidString: SpotlightEntries.make(profile: studio, sites: [store])])

        // The same list again is not written again.
        let callCount = index.calls.count
        await overview.load(forceRefresh: true)
        entries = await held()
        XCTAssertEqual(index.calls.count, callCount)

        // A new name for the server is on every entry.
        let renamed = server("Agency", id: studio.id)
        try appState.saveProfile(renamed, token: "", discoveredSites: [store, blog])
        entries = await held()
        XCTAssertEqual(entries, [studio.id.uuidString: SpotlightEntries.make(profile: renamed, sites: [store, blog])])
        XCTAssertEqual(entries[studio.id.uuidString]?.map(\.subtitle), ["Agency", "Agency"])

        // A second server has entries of its own, and a server at a new address only its new sites.
        let other = server("Other", url: "https://other.example.com")
        try appState.saveProfile(other, token: "tok", discoveredSites: [blog])
        try appState.saveProfile(server("Agency", id: studio.id, url: "https://new.example.com"), token: "tok", discoveredSites: [])
        entries = await held()
        XCTAssertEqual(entries, [other.id.uuidString: SpotlightEntries.make(profile: other, sites: [blog])])

        // The next launch starts anew with what is saved: also what a widget saved meanwhile.
        try appState.snapshotCache.saveSites([shop], for: studio.id)
        index = RecordingSearchIndex()
        appState = makeAppState()
        entries = await held()
        XCTAssertEqual(entries, [
            studio.id.uuidString: SpotlightEntries.make(profile: appState.profiles[0], sites: [shop]),
            other.id.uuidString: SpotlightEntries.make(profile: other, sites: [blog]),
        ])
        // Nothing is taken away first: each server's entries are written over.
        XCTAssertTrue(index.calls.allSatisfy(\.isReplace))
        XCTAssertEqual(index.calls.count, 2)
    }

    /// A list that got shorter: the new entries are written, and only the one that is gone is taken away.
    func testAShorterListTakesOnlyTheStaleEntryAway() async throws {
        let studio = server()
        try appState.saveProfile(studio, token: "tok", discoveredSites: [shop, blog])
        try appState.saveProfile(studio, token: "", discoveredSites: [blog])
        var entries = await held()
        XCTAssertEqual(index.calls.last, .replace(
            domain: studio.id.uuidString, entries: SpotlightEntries.make(profile: studio, sites: [blog]),
            stale: ["\(studio.id.uuidString):1"]
        ))
        XCTAssertEqual(entries, [studio.id.uuidString: SpotlightEntries.make(profile: studio, sites: [blog])])

        // Also after a launch, which knows what the one before wrote.
        try appState.snapshotCache.saveSites([shop], for: studio.id)
        index = RecordingSearchIndex()
        appState = makeAppState()
        entries = await held()
        XCTAssertEqual(index.calls, [.replace(
            domain: studio.id.uuidString, entries: SpotlightEntries.make(profile: studio, sites: [shop]),
            stale: ["\(studio.id.uuidString):2"]
        )])
    }

    /// The widgets and the alert checks save site lists, too.
    func testListsSavedOutsideTheScreensAreListedWhenTheAppBecomesActiveAndAfterAnAlertCheck() async throws {
        let studio = server()
        try appState.saveProfile(studio, token: "tok", discoveredSites: [shop])
        _ = await held()
        try appState.snapshotCache.saveSites([shop, blog], for: studio.id)
        appState.activityChanged(isActive: true)
        var entries = await held()
        XCTAssertEqual(entries, [studio.id.uuidString: SpotlightEntries.make(profile: studio, sites: [shop, blog])])
        XCTAssertEqual(index.calls.last?.isReplace, true)

        // Nothing changed: nothing is written.
        let callCount = index.calls.count
        appState.activityChanged(isActive: false)
        appState.activityChanged(isActive: true)
        entries = await held()
        XCTAssertEqual(index.calls.count, callCount)

        // The alert check in the app, as `UjelangApp` connects it.
        BackgroundAlerts.afterCheck = { [appState] in appState?.syncSearchIndex() }
        try appState.snapshotCache.saveSites([blog], for: studio.id)
        await BackgroundAlerts.check(refresher: BackgroundRefresher(
            profileRegistry: ProfileRegistry(containerURL: folder), snapshotCache: SnapshotCache(containerURL: folder),
            tokenStore: tokens, alertStore: AlertStore(containerURL: folder), apiClient: apiClient
        ))
        entries = await held()
        XCTAssertGreaterThan(index.calls.count, callCount)
        let saved = appState.snapshotCache.loadSites(for: studio.id)
        XCTAssertFalse(saved.contains(shop))
        XCTAssertEqual(entries, [studio.id.uuidString: SpotlightEntries.make(profile: studio, sites: saved)])
    }

    /// A change the system refuses is noted and made again when the app becomes active.
    func testAChangeThatFailedIsMadeAgain() async throws {
        let studio = server()
        index.failures = 1
        try appState.saveProfile(studio, token: "tok", discoveredSites: [shop, blog])
        var entries = await held()
        XCTAssertEqual(entries, [:])
        XCTAssertEqual(index.failed.count, 1)
        XCTAssertEqual(appState.lastRedactedDiagnostic, String(localized: "Spotlight could not be updated. Qumara tries again later."))
        appState.activityChanged(isActive: true)
        entries = await held()
        XCTAssertEqual(entries, [studio.id.uuidString: SpotlightEntries.make(profile: studio, sites: [shop, blog])])

        // A shorter list that fails keeps the old entries, and the stale one is still taken away later.
        index.failures = 1
        try appState.saveProfile(studio, token: "", discoveredSites: [blog])
        entries = await held()
        XCTAssertEqual(entries[studio.id.uuidString]?.count, 2)
        appState.activityChanged(isActive: true)
        entries = await held()
        XCTAssertEqual(entries, [studio.id.uuidString: SpotlightEntries.make(profile: studio, sites: [blog])])

        // The entries of a deleted server, also at the next launch.
        index.failures = 1
        try appState.deleteProfile(studio.id)
        entries = await held()
        XCTAssertEqual(entries.count, 1)
        appState = makeAppState()
        entries = await held()
        XCTAssertEqual(entries, [:])
        XCTAssertEqual(index.calls.last, .remove(domain: studio.id.uuidString))

        // Turning the switch off.
        let other = server("Other", url: "https://other.example.com")
        try appState.saveProfile(other, token: "tok", discoveredSites: [shop])
        _ = await held()
        index.failures = 1
        appState.setSpotlight(false)
        entries = await held()
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(index.failed.last, .removeAll)
        appState.activityChanged(isActive: true)
        entries = await held()
        XCTAssertEqual(entries, [:])
        XCTAssertEqual(index.calls.last, .removeAll)
        // Done: it is not asked for again.
        let callCount = index.calls.count
        appState.activityChanged(isActive: false)
        appState.activityChanged(isActive: true)
        entries = await held()
        XCTAssertEqual(index.calls.count, callCount)
    }

    /// Launched before the first unlock the app can read neither its servers nor the switch: it stays off.
    func testASwitchThatCouldNotBeReadAtLaunchIsReadWhenTheAppIsOpened() async throws {
        let studio = server()
        try appState.saveProfile(studio, token: "tok", discoveredSites: [shop])
        _ = await held()
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey])
            .filter { try $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true }
        func setPermissions(_ permissions: Int) throws {
            for file in files {
                try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: file.path)
            }
        }
        try setPermissions(0o000)
        index = RecordingSearchIndex()
        appState = makeAppState()
        XCTAssertEqual(appState.profiles, [])
        XCTAssertTrue(appState.isSpotlightEnabled)
        var entries = await held()
        XCTAssertEqual(index.calls, [], "servers that can't be read were not deleted")

        // What the defaults say once they can be read.
        defaults.set(false, forKey: "spotlightEnabled")
        try setPermissions(0o644)
        appState.activityChanged(isActive: true)
        XCTAssertEqual(appState.profiles, [studio])
        XCTAssertFalse(appState.isSpotlightEnabled)
        entries = await held()
        XCTAssertEqual(entries, [:])
        XCTAssertFalse(index.calls.contains(where: \.isReplace))
    }

    func testDeletingServerRemovesItsEntries() async throws {
        let (studio, other) = (server(), server("Other", url: "https://other.example.com"))
        try appState.saveProfile(studio, token: "tok", discoveredSites: [shop, blog])
        try appState.saveProfile(other, token: "tok", discoveredSites: [blog])
        try appState.deleteProfile(studio.id)
        let entries = await held()
        XCTAssertEqual(entries, [other.id.uuidString: SpotlightEntries.make(profile: other, sites: [blog])])
        XCTAssertEqual(index.calls.last, .remove(domain: studio.id.uuidString))

        // A list that arrives for the deleted server brings nothing back.
        try appState.snapshotCache.saveSites([shop], for: studio.id)
        appState.sitesSaved(for: studio.id)
        let later = await held()
        XCTAssertEqual(later, entries)
    }

    func testSwitchOffRemovesEverything() async throws {
        XCTAssertTrue(appState.isSpotlightEnabled, "on until it is turned off")
        let studio = server()
        try appState.saveProfile(studio, token: "tok", discoveredSites: [shop])
        var entries = await held()
        XCTAssertFalse(entries.isEmpty)

        appState.setSpotlight(false)
        entries = await held()
        XCTAssertEqual(entries, [:])
        XCTAssertEqual(index.calls.last, .removeAll)
        XCTAssertFalse(appState.isSpotlightEnabled)
        XCTAssertEqual(defaults.object(forKey: "spotlightEnabled") as? Bool, false)

        // Nothing is listed while it is off: not a saved list, not another server, not the next launch.
        let callCount = index.calls.count
        try appState.saveProfile(studio, token: "", discoveredSites: [shop, blog])
        let other = server("Other", url: "https://other.example.com")
        try appState.saveProfile(other, token: "tok", discoveredSites: [blog])
        await OverviewViewModel(appState: appState).load()
        await appState.checkSiteList(of: other.id, now: Date())?.value
        entries = await held()
        XCTAssertEqual(index.calls.count, callCount)
        index = RecordingSearchIndex()
        appState = makeAppState()
        XCTAssertFalse(appState.isSpotlightEnabled)
        appState.activityChanged(isActive: true)
        entries = await held()
        XCTAssertEqual(index.calls, [])

        // On again: every server's saved sites are back.
        appState.setSpotlight(true)
        entries = await held()
        XCTAssertEqual(entries, [
            studio.id.uuidString: SpotlightEntries.make(profile: studio, sites: [shop, blog]),
            other.id.uuidString: SpotlightEntries.make(profile: other, sites: appState.snapshotCache.loadSites(for: other.id)),
        ])
        XCTAssertEqual(entries[other.id.uuidString]?.map(\.title), ["Store"])
        XCTAssertEqual(defaults.object(forKey: "spotlightEnabled") as? Bool, true)
    }

    func testDemoServerIsNeverIndexed() async throws {
        let demoID = DemoDataProvider.demoProfileID
        let demoTitles = Set(DemoDataProvider.sites.map(\.name))
        func assertNoDemo(_ entries: [String: [SpotlightEntry]], line: UInt = #line) {
            XCTAssertNil(entries[demoID.uuidString], line: line)
            let all = (index.calls + index.failed).flatMap { call -> [SpotlightEntry] in
                if case let .replace(_, entries, _) = call { entries } else { [] }
            }
            XCTAssertFalse(all.contains { $0.domain == demoID.uuidString || $0.id.hasPrefix(demoID.uuidString) }, line: line)
            XCTAssertFalse(all.contains { demoTitles.contains($0.title) || $0.subtitle == DemoDataProvider.demoProfile.name }, line: line)
        }
        /// Every way a site list reaches the index, with Demo Mode on and the demo's sites saved like a server's.
        func everyPath() async throws {
            appState.enterDemoMode()
            XCTAssertEqual(appState.effectiveProfile?.id, demoID)
            try appState.snapshotCache.saveSites(DemoDataProvider.sites, for: demoID)
            await OverviewViewModel(appState: appState).load()
            appState.sitesSaved(for: demoID)
            await appState.checkSiteList(of: demoID, now: Date())?.value
            XCTAssertTrue(appState.handleDeepLink(DeepLinkRoute.site(profileID: demoID, siteID: DemoDataProvider.sites[0].id).url))
            appState.activityChanged(isActive: false)
            appState.activityChanged(isActive: true)
            appState.syncSearchIndex()
            appState.setSpotlight(false)
            appState.setSpotlight(true)
            appState.syncWithCloud()
            appState = makeAppState()
            XCTAssertTrue(appState.isDemoMode)
        }

        // Without a server: nothing at all.
        try await everyPath()
        var entries = await held()
        XCTAssertEqual(entries, [:])
        XCTAssertEqual(index.calls, [])
        assertNoDemo(entries)

        // With real servers next to it: theirs, and only theirs.
        let (studio, other) = (server(), server("Other", url: "https://other.example.com"))
        try appState.saveProfile(studio, token: "tok", discoveredSites: [shop])
        try appState.saveProfile(other, token: "tok", discoveredSites: [blog])
        try await everyPath()
        entries = await held()
        XCTAssertEqual(entries, [
            studio.id.uuidString: SpotlightEntries.make(profile: studio, sites: [shop]),
            other.id.uuidString: SpotlightEntries.make(profile: other, sites: [blog]),
        ])
        assertNoDemo(entries)
        XCTAssertFalse(demoTitles.contains(shop.name) || demoTitles.contains(blog.name), "the test's own sites are not the demo's")
    }

    func testSpotlightActivityOpensTheSite() async throws {
        let studio = server()
        try appState.saveProfile(studio, token: "tok", discoveredSites: [shop, blog])
        let saved = await held()
        let entry = try XCTUnwrap(saved[studio.id.uuidString]?.last)
        func activity(_ identifier: Any?, type: String = CSSearchableItemActionType) -> NSUserActivity {
            let activity = NSUserActivity(activityType: type)
            activity.userInfo = identifier.map { [CSSearchableItemActivityIdentifier: $0] }
            return activity
        }
        XCTAssertEqual(CoreSpotlightIndex.activityType, CSSearchableItemActionType)

        // From Demo Mode, too: the entry is the real server's.
        appState.enterDemoMode()
        XCTAssertTrue(appState.handleSpotlightActivity(activity(entry.id)))
        XCTAssertFalse(appState.isDemoMode)
        XCTAssertEqual(appState.navigationPath, [.site(SiteDestination(profileID: studio.id, site: blog))])

        // Anything else leaves the app as it is.
        for other in [
            activity(nil), activity(7), activity("garbage"), activity("\(UUID().uuidString):2"),
            activity(entry.id, type: NSUserActivityTypeBrowsingWeb),
        ] {
            XCTAssertFalse(appState.handleSpotlightActivity(other))
        }
        XCTAssertEqual(appState.navigationPath, [.site(SiteDestination(profileID: studio.id, site: blog))])

        // What the system is given for an entry: the names, and no date at which it would drop it.
        let item = CoreSpotlightIndex.item(for: entry)
        XCTAssertEqual(item.uniqueIdentifier, entry.id)
        XCTAssertEqual(item.domainIdentifier, studio.id.uuidString)
        XCTAssertEqual(item.attributeSet.title, "Blog")
        XCTAssertEqual(item.attributeSet.contentDescription, "Studio")
        XCTAssertEqual(item.attributeSet.keywords, ["Blog", "blog.example.com", "Studio"])
        XCTAssertEqual(item.expirationDate, .distantFuture)
    }
}
