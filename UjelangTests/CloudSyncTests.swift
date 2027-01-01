import UjelangCore
import XCTest
@testable import Ujelang

/// N3.3: what the app does with servers, preferences and tokens that come from the user's other devices.
@MainActor
final class CloudSyncTests: XCTestCase {
    /// What was sent, without printing it: tokens are compared here only.
    private final class Requests: @unchecked Sendable {
        private let lock = NSLock()
        private var sent: [(host: String?, body: String)] = []
        /// Runs while a request waits for its answer.
        var onRequest: (@Sendable () async -> Void)?

        func add(_ request: URLRequest) {
            let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self) + (request.value(forHTTPHeaderField: "Authorization") ?? "")
            lock.withLock { sent.append((request.url?.host(), body)) }
        }

        var count: Int { lock.withLock { sent.count } }
        func hosts(with token: String) -> Set<String?> { lock.withLock { Set(sent.filter { $0.body.contains(token) }.map(\.host)) } }
    }

    /// The app on one device. iCloud and iCloud Keychain are stand-ins; a token "arrives" by being saved here, or, with
    /// `items`, by being in the iCloud Keychain that devices share.
    @MainActor
    private final class Device {
        let folder: URL
        let tokens = InMemoryTokenStore()
        let items: InMemoryTokenItems?
        let account: InMemoryCloudAccount
        let requests = Requests()
        let index = RecordingSearchIndex()
        let appState: AppState
        private(set) var reloads = 0

        init(
            _ cloud: InMemoryCloudKeyValueStore, isSyncing: Bool = true, items: InMemoryTokenItems? = nil,
            account: InMemoryCloudAccount = InMemoryCloudAccount(Data("one".utf8)), folder: URL? = nil
        ) throws {
            final class Counter: @unchecked Sendable { var reload: () -> Void = {} }
            let counter = Counter()
            let requests = requests
            let transport = ConcurrentMockTransport { request in
                requests.add(request)
                await requests.onRequest?()
                return (Data(#"[{"idsite":"1","name":"Shop","label":"Shop","main_url":"https://shop.example.com","nb_visits":5,"previous_nb_visits":4,"nb_pageviews":9,"nb_actions":9}]"#.utf8), 200)
            }
            let folder = folder ?? FileManager.default.temporaryDirectory.appendingPathComponent("ujelang-sync-\(UUID().uuidString)")
            self.folder = folder
            self.items = items
            self.account = account
            appState = AppState(
                profileRegistry: ProfileRegistry(containerURL: folder),
                snapshotCache: SnapshotCache(containerURL: folder),
                tokenStore: items.map { KeychainTokenStore(items: $0, containerURL: folder) } ?? tokens,
                apiClient: MatomoAPIClient(transport: transport),
                widgetDiagnosticsLog: WidgetDiagnosticsLog(containerURL: folder),
                alertStore: AlertStore(containerURL: folder),
                sitePreferencesStore: SitePreferencesStore(containerURL: folder),
                pendingRouteStore: PendingRouteStore(containerURL: folder),
                cloudStore: cloud,
                cloudAccount: account,
                assistant: StubAssistant(), searchIndex: index, defaults: nil,
                reloadWidgets: { counter.reload() }
            )
            counter.reload = { [unowned self] in MainActor.assumeIsolated { self.reloads += 1 } }
            if isSyncing { appState.setCloudSync(true) }
        }

        func holds(_ token: String, for profile: ServerProfile) -> Bool {
            (try? appState.tokenStore.loadToken(for: profile)) == token
        }

        func refusalMarker(_ id: UUID) -> URL {
            folder.appendingPathComponent("snapshots-v2/token-refused-\(id.uuidString).json")
        }

        func cleanup() { try? FileManager.default.removeItem(at: folder) }
    }

    private let site = MatomoSite(id: 1, name: "Shop", mainURL: "https://shop.example.com")
    private static let token = "0123456789abcdef0123456789abcdef"

    private func server(_ name: String = "Server", id: UUID = UUID(), url: String = "https://stats.example.com") -> ServerProfile {
        ServerProfile(
            id: id, name: name, baseURL: URL(string: url)!, authStyle: .postBody, allowInsecureHTTP: false,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
    }

    /// Two devices that both have the server, the second without its token.
    private func pair(_ cloud: InMemoryCloudKeyValueStore) throws -> (one: Device, two: Device, server: ServerProfile) {
        let (one, two) = (try Device(cloud), try Device(cloud))
        let server = server()
        try one.appState.saveProfile(server, token: Self.token, discoveredSites: [site])
        two.appState.syncWithCloud()
        XCTAssertEqual(two.appState.profiles, [server])
        return (one, two, server)
    }

    func testSyncedProfileWithoutTokenShowsWaitingState() async throws {
        let (one, two, server) = try pair(InMemoryCloudKeyValueStore())
        defer { one.cleanup(); two.cleanup() }
        let waiting = String(localized: "Waiting for iCloud Keychain. You can also enter the token here.")
        let overview = OverviewViewModel(appState: two.appState)
        await overview.load()
        XCTAssertEqual(overview.errorMessage, waiting)
        XCTAssertTrue(overview.isWaitingForToken)
        let dashboard = SiteDashboardViewModel(appState: two.appState, profileID: server.id, site: site)
        await dashboard.load()
        XCTAssertEqual(dashboard.errorMessage, waiting)
        XCTAssertTrue(dashboard.isWaitingForToken)

        // The token arrives: the screens load again by themselves.
        let key = OverviewLoadKey(appState: two.appState, period: .today)
        two.appState.syncWithCloud()
        XCTAssertEqual(OverviewLoadKey(appState: two.appState, period: .today), key)
        try two.tokens.save(token: Self.token, for: server)
        two.appState.syncWithCloud()
        XCTAssertNotEqual(OverviewLoadKey(appState: two.appState, period: .today), key)
        await overview.load()
        XCTAssertNil(overview.errorMessage)
        XCTAssertFalse(overview.isWaitingForToken)
        XCTAssertEqual(overview.filteredSites.map(\.label), ["Shop"])

        // Without sync nothing is on its way.
        try two.tokens.deleteToken(for: server.id)
        two.appState.setCloudSync(false)
        await overview.load(forceRefresh: true)
        XCTAssertEqual(overview.errorMessage, MatomoError.missingCredentials.errorDescription)
        XCTAssertFalse(overview.isWaitingForToken)
    }

    /// P1.5: Spotlight follows what other devices did to the servers.
    func testSpotlightFollowsServersChangedOnOtherDevices() async throws {
        let (one, two, server) = try pair(InMemoryCloudKeyValueStore())
        defer { one.cleanup(); two.cleanup() }
        func held() async -> [String: [SpotlightEntry]] {
            await two.appState.searchIndexSettled()
            return two.index.entries
        }
        // The server arrived without sites: nothing to list yet. The overview's answer brings them.
        var entries = await held()
        XCTAssertEqual(entries, [:])
        try two.tokens.save(token: Self.token, for: server)
        two.appState.syncWithCloud()
        await OverviewViewModel(appState: two.appState).load()
        await two.appState.checkSiteList(of: server.id, now: Date())?.value
        entries = await held()
        XCTAssertEqual(entries, [server.id.uuidString: SpotlightEntries.make(profile: server, sites: [site])])

        // Renamed on the other device.
        let renamed = self.server("Agency", id: server.id)
        try one.appState.saveProfile(renamed, token: "", discoveredSites: [site])
        two.appState.syncWithCloud()
        entries = await held()
        XCTAssertEqual(entries, [server.id.uuidString: SpotlightEntries.make(profile: renamed, sites: [site])])

        // Moved to another address there: the sites of the old one are forgotten, and not listed.
        let moved = self.server("Agency", id: server.id, url: "https://new.example.com")
        try one.appState.saveProfile(moved, token: Self.token, discoveredSites: [site])
        two.appState.syncWithCloud()
        entries = await held()
        XCTAssertEqual(entries, [:])
        try two.tokens.save(token: Self.token, for: moved)
        two.appState.syncWithCloud()
        await OverviewViewModel(appState: two.appState).load()
        await two.appState.checkSiteList(of: server.id, now: Date())?.value
        entries = await held()
        XCTAssertEqual(entries[server.id.uuidString]?.map(\.title), ["Shop"])

        // Deleted there.
        try one.appState.deleteProfile(server.id)
        two.appState.syncWithCloud()
        entries = await held()
        XCTAssertEqual(entries, [:])
        XCTAssertEqual(two.index.calls.last, .remove(domain: server.id.uuidString))
    }

    /// The switch on the Welcome screen: the servers of another device arrive, now or later, and it leads back.
    func testANewDeviceGetsItsServersFromTheWelcomeScreen() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let new = try Device(cloud, isSyncing: false)
        defer { new.cleanup() }
        XCTAssertTrue(new.appState.shouldShowWelcome)
        new.appState.setCloudSync(true)
        XCTAssertTrue(new.appState.isCloudSyncEnabled)
        XCTAssertNil(new.appState.cloudNotice)
        XCTAssertTrue(new.appState.shouldShowWelcome, "nothing has arrived yet")
        new.appState.setCloudSync(false)
        XCTAssertFalse(new.appState.isCloudSyncEnabled)
        XCTAssertTrue(new.appState.shouldShowWelcome)

        new.appState.setCloudSync(true)
        let old = try Device(cloud)
        defer { old.cleanup() }
        let server = server()
        try old.appState.saveProfile(server, token: Self.token, discoveredSites: [site])
        new.appState.syncWithCloud()
        XCTAssertEqual(new.appState.profiles, [server])
        XCTAssertFalse(new.appState.shouldShowWelcome)
    }

    /// Goals and the shop say what they wait for, too.
    func testGoalsAndShopShowTheWaitingState() async throws {
        let (one, two, server) = try pair(InMemoryCloudKeyValueStore())
        defer { one.cleanup(); two.cleanup() }
        let waiting = String(localized: "Waiting for iCloud Keychain. You can also enter the token here.")
        let goals = GoalsViewModel(
            appState: two.appState, profileID: server.id, site: site,
            snapshot: GoalsSnapshot(
                profileID: server.id, siteID: 1, range: .preset(.today), goals: [MatomoGoal(id: 1, name: "Signup")], overall: nil,
                fetchedAt: Date()
            )
        )
        await goals.load()
        XCTAssertEqual(goals.message, waiting)
        let shop = EcommerceViewModel(appState: two.appState, site: site, snapshot: EcommerceSnapshot(
            profileID: server.id, siteID: 1, range: .preset(.today), summary: EcommerceSummary(orders: 1, revenue: 2), products: [:],
            fetchedAt: Date()
        ))
        await shop.refresh()
        XCTAssertEqual(shop.summaryMessage, waiting)
        await shop.loadProducts(.name)
        XCTAssertEqual(shop.list(.name).status, .failed(waiting))
        XCTAssertEqual(two.requests.count, 0)
    }

    func testAServerWaitingForItsTokenHasNoneToKeep() {
        let form = ServerFormViewModel(existingProfile: server())
        let keeps = form.tokenPlaceholder
        form.isTokenMissing = true
        XCTAssertNotEqual(form.tokenPlaceholder, keeps)
    }

    func testAServerDeletedElsewhereClosesItsDashboardAndTakesItsDataAlong() throws {
        let (one, two, server) = try pair(InMemoryCloudKeyValueStore())
        defer { one.cleanup(); two.cleanup() }
        let other = self.server("Other", url: "https://other.example.com")
        try two.appState.saveProfile(other, token: "other-token", discoveredSites: [site])
        try two.tokens.save(token: Self.token, for: server)
        two.appState.syncWithCloud()
        two.appState.selectProfile(server.id)
        try two.appState.snapshotCache.saveSites([site], for: server.id)
        try two.appState.alertStore.saveRules([
            AlertRule(profileID: server.id, siteID: nil, kind: .noTraffic), AlertRule(profileID: other.id, siteID: nil, kind: .noTraffic),
        ])
        two.appState.updateSitePreferences(of: server.id) { $0.toggleFavourite(1) }
        let destination = SiteDestination(profileID: server.id, site: site)
        two.appState.navigationPath = [.site(destination), .goals(destination)]
        let reloads = two.reloads

        one.appState.syncWithCloud()
        XCTAssertEqual(one.appState.profiles.map(\.id), [server.id, other.id])
        XCTAssertEqual(one.appState.sitePreferences(of: server.id).favourites, [1])
        try one.appState.deleteProfile(server.id)
        two.appState.syncWithCloud()

        XCTAssertEqual(two.appState.profiles, [other])
        XCTAssertEqual(two.appState.activeProfileID, other.id)
        XCTAssertEqual(two.appState.navigationPath, [])
        XCTAssertNil(two.appState.lastRedactedDiagnostic)
        XCTAssertTrue(try two.tokens.loadToken(for: server.id) == nil)
        XCTAssertEqual(two.appState.snapshotCache.loadSites(for: server.id), [])
        XCTAssertEqual(two.appState.alertStore.loadRules().map(\.profileID), [other.id])
        XCTAssertEqual(two.appState.sitePreferences(of: server.id), SitePreferences())
        XCTAssertEqual(two.reloads, reloads + 1)
        let left = try FileManager.default.subpathsOfDirectory(atPath: two.folder.path).filter { $0.contains(server.id.uuidString) }
        XCTAssertEqual(left, [])
    }

    func testAnAddressOrTokenChangedElsewhereForgetsWhatTheServerSaid() throws {
        let (one, two, server) = try pair(InMemoryCloudKeyValueStore())
        defer { one.cleanup(); two.cleanup() }
        try two.tokens.save(token: Self.token, for: server)
        two.appState.syncWithCloud()
        func prepare() throws {
            try two.appState.snapshotCache.saveSites([site], for: server.id)
            try Data(#"{"refusedAt":1}"#.utf8).write(to: two.refusalMarker(server.id))
            two.appState.navigationPath = [.site(SiteDestination(profileID: server.id, site: site))]
        }
        func isRefused() -> Bool { FileManager.default.fileExists(atPath: two.refusalMarker(server.id).path) }

        // Only the name: everything stays.
        try prepare()
        var revision = two.appState.reportListRevisions[server.id]
        try one.appState.saveProfile(self.server("New name", id: server.id), token: "", discoveredSites: [site])
        two.appState.syncWithCloud()
        XCTAssertEqual(two.appState.profiles.map(\.name), ["New name"])
        XCTAssertTrue(isRefused())
        XCTAssertEqual(two.appState.reportListRevisions[server.id], revision)
        XCTAssertEqual(two.appState.navigationPath.count, 1)

        // The token.
        try two.tokens.save(token: "another-token", for: server)
        two.appState.syncWithCloud()
        XCTAssertFalse(isRefused())
        XCTAssertNotEqual(two.appState.reportListRevisions[server.id], revision)
        XCTAssertEqual(two.appState.snapshotCache.loadSites(for: server.id), [site])
        XCTAssertEqual(two.appState.navigationPath.count, 1)

        // The address.
        try prepare()
        revision = two.appState.reportListRevisions[server.id]
        let moved = self.server("New name", id: server.id, url: "https://new.example.com")
        try one.appState.saveProfile(moved, token: "new-token", discoveredSites: [site])
        two.appState.syncWithCloud()
        XCTAssertEqual(two.appState.profiles, [moved])
        XCTAssertFalse(isRefused())
        XCTAssertNotEqual(two.appState.reportListRevisions[server.id], revision)
        XCTAssertEqual(two.appState.snapshotCache.loadSites(for: server.id), [])
        XCTAssertEqual(two.appState.navigationPath, [])
    }

    func testChangesGoOutOnlyWhileSyncIsOnAndNeverWithAToken() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let device = try Device(cloud, isSyncing: false)
        defer { device.cleanup() }
        XCTAssertFalse(device.appState.isCloudSyncEnabled)
        let server = server()
        try device.appState.saveProfile(server, token: Self.token, discoveredSites: [site])
        device.appState.updateSitePreferences(of: server.id) { $0.toggleFavourite(1) }
        device.appState.syncWithCloud()
        XCTAssertEqual(cloud.keys, [])
        XCTAssertFalse(device.appState.hasCloudCopy)

        device.appState.setCloudSync(true)
        XCTAssertTrue(ProfileRegistry(containerURL: device.folder).load().isCloudSyncEnabled)
        XCTAssertEqual(cloud.keys, ["profiles.v1", "siteprefs.v1.\(server.id.uuidString)"])
        let before = cloud.data(forKey: cloud.keys[1])
        device.appState.updateSitePreferences(of: server.id) { $0.toggleFavourite(2) }
        XCTAssertNotEqual(cloud.data(forKey: cloud.keys[1]), before)
        let stored = cloud.keys.compactMap { cloud.data(forKey: $0) }
        let files = try FileManager.default.subpathsOfDirectory(atPath: device.folder.path)
            .compactMap { try? Data(contentsOf: device.folder.appendingPathComponent($0)) }
        // Not compared directly: a failure would print it.
        let leaks = (stored + files).filter { $0.range(of: Data(Self.token.utf8)) != nil }.count
        XCTAssertEqual(leaks, 0)

        device.appState.setCloudSync(false)
        let copy = cloud.data(forKey: "profiles.v1")
        try device.appState.deleteProfile(server.id)
        XCTAssertEqual(cloud.data(forKey: "profiles.v1"), copy, "the copy stays until it is removed")
        XCTAssertTrue(device.appState.hasCloudCopy)
        device.appState.removeFromCloud()
        XCTAssertEqual(cloud.keys, [])
        XCTAssertFalse(device.appState.hasCloudCopy)
    }

    /// An empty list because of a damaged file is no deletion: tokens would go on every device.
    func testAServerListThatCannotBeReadDeletesNothing() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let device = try Device(cloud)
        defer { device.cleanup() }
        let server = server()
        try device.appState.saveProfile(server, token: Self.token, discoveredSites: [site])
        let copy = cloud.data(forKey: "profiles.v1")
        try Data("broken".utf8).write(to: device.folder.appendingPathComponent("profiles.json"))
        device.appState.syncWithCloud()
        XCTAssertTrue(try device.tokens.loadToken(for: server.id) == Self.token)
        XCTAssertEqual(device.appState.snapshotCache.loadSites(for: server.id), [site])
        XCTAssertEqual(cloud.data(forKey: "profiles.v1"), copy)
    }

    /// Nor is it another account: turning sync off then would save the empty list.
    func testAServerListThatIsLockedStaysAsItIs() throws {
        let device = try Device(InMemoryCloudKeyValueStore())
        defer { device.cleanup() }
        try device.appState.saveProfile(server(), token: Self.token, discoveredSites: [site])
        let file = device.folder.appendingPathComponent("profiles.json")
        let list = try Data(contentsOf: file)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        device.appState.syncWithCloud()
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        XCTAssertTrue(try Data(contentsOf: file) == list)
        XCTAssertNil(device.appState.lastRedactedDiagnostic)
        XCTAssertTrue(device.appState.isCloudSyncEnabled)
    }

    func testRemovingTheCopyTurnsSyncOffAndKeepsEveryServer() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let (one, two, server) = try pair(cloud)
        defer { one.cleanup(); two.cleanup() }
        one.appState.removeFromCloud()
        XCTAssertFalse(one.appState.isCloudSyncEnabled)
        XCTAssertEqual(cloud.keys, [])
        two.appState.setCloudSync(false)
        XCTAssertEqual([one, two].map(\.appState.profiles), [[server], [server]])
    }

    /// The servers were meant for the iCloud they were in.
    func testAnotherAppleAccountTurnsSyncOff() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let device = try Device(cloud)
        defer { device.cleanup() }
        try device.appState.saveProfile(server(), token: Self.token, discoveredSites: [site])
        let copy = cloud.data(forKey: "profiles.v1")
        device.appState.cloudChanged(.tooLarge)
        XCTAssertEqual(device.appState.lastRedactedDiagnostic, ProfileSyncError.tooLarge.errorDescription)
        XCTAssertTrue(device.appState.isCloudSyncEnabled)
        device.appState.cloudChanged(.account)
        XCTAssertFalse(device.appState.isCloudSyncEnabled)
        XCTAssertEqual(device.appState.profiles.count, 1)
        XCTAssertEqual(cloud.data(forKey: "profiles.v1"), copy)
        device.appState.cloudChanged(.content)
        XCTAssertFalse(device.appState.isCloudSyncEnabled)

        let reasons = [
            NSUbiquitousKeyValueStoreAccountChange, NSUbiquitousKeyValueStoreQuotaViolationChange,
            NSUbiquitousKeyValueStoreServerChange, NSUbiquitousKeyValueStoreInitialSyncChange,
            99, nil,
        ].map { reason in
            UbiquitousKeyValueStore.Change(Notification(
                name: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                userInfo: reason.map { [NSUbiquitousKeyValueStoreChangeReasonKey: $0] }
            ))
        }
        XCTAssertEqual(reasons, [.account, .tooLarge, .content, .initial, .initial, .initial])
    }

    // MARK: - Tokens of several devices

    /// B, whose sync is off, still has the old address and its token, and renames the server later: its record wins.
    func testTheTokenOfTheAddressThatWinsStays() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let itemsA = InMemoryTokenItems()
        let a = try Device(cloud, items: itemsA)
        let b = try Device(cloud, items: InMemoryTokenItems(sharing: itemsA))
        defer { a.cleanup(); b.cleanup() }
        let old = server(url: "https://x.example.com")
        try a.appState.saveProfile(old, token: "token-x", discoveredSites: [site])
        b.appState.syncWithCloud()
        b.appState.setCloudSync(false)
        XCTAssertTrue(b.holds("token-x", for: old))

        let moved = server(id: old.id, url: "https://y.example.com")
        try a.appState.saveProfile(moved, token: "token-y", discoveredSites: [site])
        let renamed = server("Renamed", id: old.id, url: "https://x.example.com")
        try b.appState.saveProfile(renamed, token: "", discoveredSites: [site])
        b.appState.setCloudSync(true)
        a.appState.syncWithCloud()
        for device in [a, b] {
            XCTAssertEqual(device.appState.profiles, [renamed])
            XCTAssertTrue(device.holds("token-x", for: renamed))
        }
    }

    /// The same without the rename: A's address wins, and only its token is of use.
    func testAnAddressAndTokenChangedWhileSyncWasOffArrive() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let itemsA = InMemoryTokenItems()
        let a = try Device(cloud, items: itemsA)
        let b = try Device(cloud, items: InMemoryTokenItems(sharing: itemsA))
        defer { a.cleanup(); b.cleanup() }
        let old = server(url: "https://x.example.com")
        try a.appState.saveProfile(old, token: "token-x", discoveredSites: [site])
        b.appState.syncWithCloud()
        b.appState.setCloudSync(false)
        let moved = server(id: old.id, url: "https://y.example.com")
        // The token gets there before the list.
        let list = cloud.data(forKey: "profiles.v1")
        try a.appState.saveProfile(moved, token: "token-y", discoveredSites: [site])
        let newList = cloud.data(forKey: "profiles.v1")
        cloud.set(list, forKey: "profiles.v1")
        b.appState.setCloudSync(true)
        XCTAssertTrue(b.holds("token-x", for: old))
        cloud.set(newList, forKey: "profiles.v1")
        b.appState.syncWithCloud()
        a.appState.syncWithCloud()
        for device in [a, b] {
            XCTAssertEqual(device.appState.profiles, [moved])
            XCTAssertTrue(device.holds("token-y", for: moved))
        }
    }

    func testANewerTokenSurvivesTurningSyncOffAndOn() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let (itemsA, itemsB) = (InMemoryTokenItems(), InMemoryTokenItems())
        let a = try Device(cloud, items: itemsA)
        let b = try Device(cloud, items: itemsB)
        defer { a.cleanup(); b.cleanup() }
        let server = server()
        try a.appState.saveProfile(server, token: "first", discoveredSites: [site])
        // iCloud Keychain brings it: the two are apart here, so that it can take its time.
        try itemsB.write(try XCTUnwrap(itemsA.item(for: server.id, isSynced: true)), for: server.id, isSynced: true)
        b.appState.syncWithCloud()
        try a.appState.saveProfile(server, token: "second", discoveredSites: [site])

        let writes = itemsB.syncedWrites
        b.appState.setCloudSync(false)
        b.appState.setCloudSync(true)
        XCTAssertTrue(b.holds("first", for: server))
        XCTAssertEqual(itemsB.syncedWrites, writes, "a write would be newer than A's token for iCloud Keychain")

        b.appState.setCloudSync(false)
        try itemsB.write(try XCTUnwrap(itemsA.item(for: server.id, isSynced: true)), for: server.id, isSynced: true)
        b.appState.setCloudSync(true)
        XCTAssertTrue(b.holds("second", for: server))
        XCTAssertTrue(a.holds("second", for: server))
    }

    /// The token of 1.1 has no address. While it can't get one, the server keeps its own.
    func testAnAddressIsNotTakenOverBeforeTheTokenHasOne() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let itemsB = InMemoryTokenItems()
        let a = try Device(cloud)
        let b = try Device(cloud, isSyncing: false, items: itemsB)
        defer { a.cleanup(); b.cleanup() }
        let old = server(url: "https://x.example.com")
        try b.appState.saveProfile(old, token: "token-x", discoveredSites: [site])
        let saved = try XCTUnwrap(itemsB.item(for: old.id, isSynced: false))
        try itemsB.write(TokenItem(token: saved.token, origin: nil, savedAt: saved.savedAt), for: old.id, isSynced: false)
        let moved = server(id: old.id, url: "https://y.example.com")
        try a.appState.saveProfile(moved, token: "token-y", discoveredSites: [site])
        a.appState.updateSitePreferences(of: moved.id) { $0.toggleFavourite(1) }
        try a.appState.saveProfile(server("S", id: old.id, url: "https://y.example.com"), token: "", discoveredSites: [site])

        itemsB.fail(.write, isSynced: false)
        b.appState.setCloudSync(true)
        XCTAssertEqual(b.appState.profiles, [old])
        itemsB.fail(nil)
        b.appState.syncWithCloud()
        XCTAssertEqual(b.appState.profiles.map(\.baseURL), [moved.baseURL])
        XCTAssertFalse(b.holds("token-x", for: b.appState.profiles[0]))
        XCTAssertTrue(try b.appState.tokenStore.loadToken(for: old.id) == nil)
    }

    func testAScreenNeverSendsATokenToAnotherAddress() async throws {
        let cloud = InMemoryCloudKeyValueStore()
        let device = try Device(cloud)
        defer { device.cleanup() }
        let old = server(url: "https://x.example.com")
        try device.appState.saveProfile(old, token: "token-x", discoveredSites: [site])
        // The token for the new address is here, the address not yet.
        try device.tokens.save(token: "token-y", for: server(id: old.id, url: "https://y.example.com"))
        let appState = device.appState
        await OverviewViewModel(appState: appState).load()
        let dashboard = SiteDashboardViewModel(appState: appState, profileID: old.id, site: site)
        await dashboard.load()
        _ = await dashboard.refreshLiveVisitors()
        await VisitorLogViewModel(
            appState: appState, profileID: old.id, site: site, range: .preset(.today)
        ).load()
        await appState.checkSiteList(of: old.id, now: Date())?.value
        XCTAssertEqual(device.requests.count, 0)
        XCTAssertThrowsError(try appState.saveProfile(old, token: "", discoveredSites: [site]))

        let form = ServerFormViewModel(existingProfile: old)
        let saved = await form.testAndSave(into: appState)
        XCTAssertFalse(saved)
        XCTAssertEqual(device.requests.count, 0)
    }

    // MARK: - A form that is open meanwhile

    func testAFormAsksForTheTokenAgainWhenTheServerChangedElsewhere() async throws {
        let cloud = InMemoryCloudKeyValueStore()
        let (one, two, server) = try pair(cloud)
        defer { one.cleanup(); two.cleanup() }
        try two.tokens.save(token: Self.token, for: server)
        let form = ServerFormViewModel(existingProfile: server)
        form.nameText = "Mine"
        XCTAssertFalse(form.checkForChanges(in: two.appState))
        XCTAssertNil(form.changeNotice)

        let moved = self.server("Theirs", id: server.id, url: "https://new.example.com")
        try one.appState.saveProfile(moved, token: "new-token", discoveredSites: [site])
        two.appState.syncWithCloud()
        try two.tokens.save(token: "new-token", for: moved)
        form.tokenText = "typed-before"
        let first = await form.testAndSave(into: two.appState)
        XCTAssertFalse(first)
        XCTAssertEqual(two.requests.count, 0)
        XCTAssertTrue(form.changeNotice?.contains("new.example.com") == true)
        XCTAssertTrue(form.tokenText.isEmpty)
        XCTAssertFalse(form.canSave)
        XCTAssertEqual(two.appState.profiles, [moved], "nothing is overwritten")
        // Not with what is stored either.
        form.urlText = moved.baseURL.absoluteString
        XCTAssertFalse(form.canSave)
        let second = await form.testAndSave(into: two.appState)
        XCTAssertFalse(second)
        XCTAssertEqual(two.requests.count, 0)

        form.tokenText = "typed"
        XCTAssertTrue(form.canSave)
        let third = await form.testAndSave(into: two.appState)
        XCTAssertTrue(third)
        XCTAssertEqual(two.appState.profiles.map(\.name), ["Mine"])
        XCTAssertEqual(two.requests.hosts(with: "typed"), ["new.example.com"])
        XCTAssertNil(form.changeNotice)
    }

    func testAChangeDuringTheTestIsNotOverwritten() async throws {
        let cloud = InMemoryCloudKeyValueStore()
        let (one, two, server) = try pair(cloud)
        defer { one.cleanup(); two.cleanup() }
        try two.tokens.save(token: Self.token, for: server)
        let form = ServerFormViewModel(existingProfile: server)
        form.nameText = "Mine"
        let moved = self.server("Theirs", id: server.id, url: "https://new.example.com")
        let (sender, receiver, site) = (one.appState, two.appState, site)
        two.requests.onRequest = {
            await MainActor.run {
                try? sender.saveProfile(moved, token: "new-token", discoveredSites: [site])
                receiver.syncWithCloud()
            }
        }
        let saved = await form.testAndSave(into: two.appState)
        XCTAssertFalse(saved)
        XCTAssertEqual(two.appState.profiles, [moved])
        XCTAssertNotNil(form.changeNotice)

        // And one deleted meanwhile doesn't come back by itself.
        two.requests.onRequest = nil
        let second = ServerFormViewModel(existingProfile: moved)
        try one.appState.deleteProfile(server.id)
        two.appState.syncWithCloud()
        XCTAssertTrue(second.checkForChanges(in: two.appState))
        XCTAssertFalse(second.canSave)
        XCTAssertNotEqual(second.changeNotice, form.changeNotice)
        XCTAssertEqual(two.appState.profiles, [])
    }

    // MARK: - Account

    /// Another account's iCloud with a server of its own, and this device's app as it starts with that account.
    private func relaunch(_ first: Device, _ identity: Data?) throws -> (app: Device, theirs: InMemoryCloudKeyValueStore, copy: Data?) {
        let theirs = InMemoryCloudKeyValueStore()
        let other = try Device(theirs)
        defer { other.cleanup() }
        try other.appState.saveProfile(server("Theirs"), token: "their-token", discoveredSites: [site])
        let app = try Device(theirs, isSyncing: false, items: first.items, account: InMemoryCloudAccount(identity), folder: first.folder)
        return (app, theirs, theirs.data(forKey: "profiles.v1"))
    }

    private var works: [(AppState, ServerProfile) throws -> Void] {
        [
            { app, _ in app.syncWithCloud() },
            { app, server in app.updateSitePreferences(of: server.id) { $0.toggleFavourite(1) } },
        ]
    }

    func testAnAccountChangedWhileTheAppWasClosedTurnsSyncOff() throws {
        for work in works {
            let first = try Device(InMemoryCloudKeyValueStore())
            defer { first.cleanup() }
            let server = server()
            try first.appState.saveProfile(server, token: Self.token, discoveredSites: [site])
            let (again, theirs, copy) = try relaunch(first, Data("two".utf8))
            XCTAssertTrue(again.appState.isCloudSyncEnabled)
            try work(again.appState, server)
            XCTAssertFalse(again.appState.isCloudSyncEnabled)
            XCTAssertEqual(again.appState.profiles, [server])
            XCTAssertEqual(theirs.data(forKey: "profiles.v1"), copy)
            XCTAssertEqual(again.appState.lastRedactedDiagnostic, ProfileSyncError.accountChanged.errorDescription)
            XCTAssertFalse(again.appState.hasCloudCopy, "it is not in this iCloud")
            XCTAssertEqual(again.appState.cloudNotice, .otherAccount)
            // Still so at the next launch, until sync is turned on again.
            let later = try Device(theirs, isSyncing: false, account: again.account, folder: first.folder)
            XCTAssertEqual(later.appState.cloudNotice, .otherAccount)
            later.appState.setCloudSync(true)
            XCTAssertNil(later.appState.cloudNotice)
            XCTAssertTrue(later.appState.isCloudSyncEnabled)
        }
    }

    /// iCloud Drive is off, or the system doesn't know yet: that is not another account.
    func testAnAccountThatIsUnknownForNowOnlyPauses() throws {
        for work in works {
            let first = try Device(InMemoryCloudKeyValueStore())
            defer { first.cleanup() }
            let server = server()
            try first.appState.saveProfile(server, token: Self.token, discoveredSites: [site])
            let (again, theirs, copy) = try relaunch(first, nil)
            XCTAssertEqual(again.appState.cloudNotice, .unknownAccount)
            try work(again.appState, server)
            XCTAssertTrue(again.appState.isCloudSyncEnabled)
            XCTAssertTrue(again.appState.hasCloudCopy)
            XCTAssertEqual(again.appState.profiles, [server])
            XCTAssertEqual(theirs.data(forKey: "profiles.v1"), copy)
            XCTAssertFalse(again.appState.canRemoveCloudCopy)
            again.appState.removeFromCloud()
            XCTAssertEqual(theirs.data(forKey: "profiles.v1"), copy)
            XCTAssertTrue(again.appState.isCloudSyncEnabled && again.appState.hasCloudCopy, "nothing was removed")
            XCTAssertEqual(again.appState.cloudNotice, .unknownAccount)

            again.account.identity = Data("one".utf8)
            again.appState.syncWithCloud()
            XCTAssertNil(again.appState.cloudNotice)
            XCTAssertTrue(again.appState.canRemoveCloudCopy)
            XCTAssertEqual(Set(again.appState.profiles.map(\.name)), ["Server", "Theirs"])
        }
    }

    /// Without an account when sync was turned on there is nothing to compare with.
    func testAnAccountThatAppearsLaterPausesUntilSyncIsTurnedOffAndOn() throws {
        let device = try Device(InMemoryCloudKeyValueStore(), account: InMemoryCloudAccount(nil))
        defer { device.cleanup() }
        let app = device.appState
        try app.saveProfile(server(), token: Self.token, discoveredSites: [site])
        device.account.identity = Data("one".utf8)
        app.syncWithCloud()
        XCTAssertEqual(app.cloudNotice, .newAccount)
        XCTAssertFalse(app.canRemoveCloudCopy)
        app.setCloudSync(false)
        XCTAssertFalse(app.canRemoveCloudCopy)
        app.setCloudSync(true)
        XCTAssertNil(app.cloudNotice)
        XCTAssertTrue(app.canRemoveCloudCopy)
    }

    /// With sync off only the copy matters, and it can be removed as soon as the account is known again.
    func testWithSyncOffAnUnknownAccountOnlyKeepsTheCopy() throws {
        let device = try Device(InMemoryCloudKeyValueStore())
        defer { device.cleanup() }
        let app = device.appState
        try app.saveProfile(server(), token: Self.token, discoveredSites: [site])
        app.setCloudSync(false)
        XCTAssertNil(app.cloudNotice)
        device.account.identity = nil
        app.syncWithCloud()
        XCTAssertEqual(app.cloudNotice, .unknownAccount)
        XCTAssertFalse(app.canRemoveCloudCopy)
        device.account.identity = Data("one".utf8)
        app.syncWithCloud()
        XCTAssertNil(app.cloudNotice)
        XCTAssertTrue(app.canRemoveCloudCopy)
    }

    func testSettingsSaysPausedOnlyWhileSyncIsOn() {
        let notices: [AppState.CloudNotice?] = [nil, .unknownAccount, .newAccount]
        let (on, off) = (notices.map { SettingsView.cloudText(isOn: true, notice: $0, hasServers: true) }, notices.map { SettingsView.cloudText(isOn: false, notice: $0, hasServers: true) })
        let stopped = SettingsView.cloudText(isOn: false, notice: .otherAccount, hasServers: true)
        let signedOut = SettingsView.cloudText(isOn: false, notice: .signedOut, hasServers: true)
        let elsewhere = SettingsView.cloudText(isOn: false, notice: .copyElsewhere, hasServers: true)
        let all = on + off + [stopped, signedOut, elsewhere]
        XCTAssertEqual(Set(all).count, 9)
        XCTAssertEqual(all.map { $0.hasPrefix("Paused") }, [false, true, true] + Array(repeating: false, count: 6))
        XCTAssertTrue(signedOut.contains("Sign in, then turn sync on"))
        XCTAssertTrue(on[2].contains("Turn sync off and on again"))
        XCTAssertFalse(stopped.contains("another"), "it can also be none")
        for (notice, text) in [(AppState.CloudNotice.otherAccount, stopped), (.signedOut, signedOut)] {
            XCTAssertTrue(text.contains("Your servers are still here. "))
            XCTAssertEqual(
                SettingsView.cloudText(isOn: false, notice: notice, hasServers: false),
                text.replacingOccurrences(of: "Your servers are still here. ", with: "")
            )
        }
    }

    func testATokenIsNotSavedToAnotherAccountsKeychain() throws {
        for identity in [Data("two".utf8), nil] {
            let items = InMemoryTokenItems()
            let first = try Device(InMemoryCloudKeyValueStore(), items: items)
            defer { first.cleanup() }
            let server = server()
            try first.appState.saveProfile(server, token: Self.token, discoveredSites: [site])
            let (again, _, _) = try relaunch(first, identity)
            let writes = items.syncedWrites
            try again.appState.saveProfile(server, token: "new-token", discoveredSites: [site])
            XCTAssertEqual(items.syncedWrites, writes)
            XCTAssertTrue(again.holds("new-token", for: server))
            XCTAssertEqual(again.appState.isCloudSyncEnabled, identity == nil)
            guard identity == nil else { continue }
            again.account.identity = Data("one".utf8)
            again.appState.syncWithCloud()
            XCTAssertTrue(try items.item(for: server.id, isSynced: true)?.token == "new-token")
            XCTAssertTrue(try items.item(for: server.id, isSynced: false) == nil)
        }
    }

    /// Sync was off already: "Remove from iCloud" is not for the other account's copy.
    func testRemovingLeavesTheCopyOfAnotherAccountAlone() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let device = try Device(cloud)
        defer { device.cleanup() }
        try device.appState.saveProfile(server(), token: Self.token, discoveredSites: [site])
        device.appState.setCloudSync(false)
        let copy = cloud.data(forKey: "profiles.v1")
        device.account.identity = Data("two".utf8)
        device.appState.syncWithCloud()
        XCTAssertEqual(device.appState.cloudNotice, .copyElsewhere)
        XCTAssertFalse(device.appState.canRemoveCloudCopy)
        device.appState.removeFromCloud()
        XCTAssertEqual(cloud.data(forKey: "profiles.v1"), copy)
        // Its own account is back.
        device.account.identity = Data("one".utf8)
        device.appState.syncWithCloud()
        XCTAssertNil(device.appState.cloudNotice)
        XCTAssertTrue(device.appState.hasCloudCopy && device.appState.canRemoveCloudCopy)
        device.appState.removeFromCloud()
        XCTAssertEqual(cloud.keys, [])
    }

    /// Signed out: there is no current account whose iCloud could be used.
    func testSettingsAsksToSignInWhenNobodyIs() throws {
        let device = try Device(InMemoryCloudKeyValueStore())
        defer { device.cleanup() }
        let app = device.appState
        device.account.identity = nil
        app.cloudChanged(.account)
        XCTAssertFalse(app.isCloudSyncEnabled)
        XCTAssertEqual(app.cloudNotice, .signedOut)
        device.account.identity = Data("two".utf8)
        app.syncWithCloud()
        XCTAssertEqual(app.cloudNotice, .otherAccount)
    }

    func testWithoutAnIdentityFromTheStartSyncGoesOn() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let device = try Device(cloud, account: InMemoryCloudAccount(nil))
        defer { device.cleanup() }
        try device.appState.saveProfile(server(), token: Self.token, discoveredSites: [site])
        device.appState.syncWithCloud()
        XCTAssertTrue(device.appState.isCloudSyncEnabled)
        XCTAssertNil(device.appState.lastRedactedDiagnostic)
    }

    // MARK: - Removing

    func testRemovingCanTakeTheTokensAlong() throws {
        for deletesTokens in [false, true] {
            let cloud = InMemoryCloudKeyValueStore()
            let itemsA = InMemoryTokenItems()
            let a = try Device(cloud, items: itemsA)
            let b = try Device(cloud, items: InMemoryTokenItems(sharing: itemsA))
            defer { a.cleanup(); b.cleanup() }
            let (server, other) = (server(), self.server("Other"))
            for profile in [server, other] {
                try a.appState.saveProfile(profile, token: Self.token, discoveredSites: [site])
            }
            b.appState.syncWithCloud()
            // Gone here, but not there.
            a.appState.setCloudSync(false)
            try a.appState.deleteProfile(other.id)
            a.appState.removeFromCloud(deletingTokens: deletesTokens)
            XCTAssertEqual(cloud.keys, [])
            XCTAssertTrue(a.holds(Self.token, for: server))
            for profile in [server, other] {
                XCTAssertEqual(b.holds(Self.token, for: profile), !deletesTokens)
                XCTAssertEqual(try itemsA.item(for: profile.id, isSynced: true) == nil, deletesTokens)
            }
            XCTAssertEqual(a.appState.deletionReach(of: server), deletesTokens ? .thisDevice : .tokenStays)
        }
    }

    func testTheDeleteDialogSaysWhatStaysInICloud() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let device = try Device(cloud, isSyncing: false, items: InMemoryTokenItems())
        defer { device.cleanup() }
        let app = device.appState
        let (server, local) = (server(), self.server("Local", url: "https://me:secret@stats.example.com"))
        for profile in [server, local] { try app.saveProfile(profile, token: Self.token, discoveredSites: [site]) }
        XCTAssertEqual(app.deletionReach(of: server), .thisDevice)
        app.setCloudSync(true)
        XCTAssertEqual(app.deletionReach(of: server), .everywhere)
        XCTAssertEqual(app.deletionReach(of: local), .thisDevice)
        // Paused: nobody is told now.
        device.account.identity = nil
        XCTAssertEqual(app.deletionReach(of: server), .paused)
        XCTAssertEqual(app.deletionReach(of: local), .thisDevice)
        // Deleting would turn sync off first.
        device.account.identity = Data("two".utf8)
        XCTAssertEqual(app.deletionReach(of: server), .syncIsOff)
        device.account.identity = Data("one".utf8)
        app.setCloudSync(false)
        XCTAssertEqual(app.deletionReach(of: server), .syncIsOff)
        // Added since: nobody else has it.
        let new = self.server("New")
        try app.saveProfile(new, token: Self.token, discoveredSites: [site])
        XCTAssertTrue(app.hasCloudCopy)
        XCTAssertEqual(app.deletionReach(of: new), .thisDevice)
        // The list is gone from iCloud, the token isn't.
        app.removeFromCloud()
        XCTAssertEqual(app.deletionReach(of: server), .tokenStays)
        device.items?.fail(.read, isSynced: true)
        XCTAssertEqual(app.deletionReach(of: server), .thisDevice, "not without knowing")
        device.items?.fail(nil)
        try app.deleteProfile(server.id)
        XCTAssertNotNil(try device.items?.item(for: server.id, isSynced: true))
        let texts = [AppState.DeletionReach.everywhere, .paused, .syncIsOff, .tokenStays, .thisDevice].map {
            SettingsView.deletionText(for: server, reach: $0)
        }
        XCTAssertEqual(Set(texts).count, 5)
        XCTAssertTrue(texts.allSatisfy { $0.contains(server.name) })
    }

    // MARK: - Interrupted deletions, with two devices that share a Keychain

    private func sharingPair(_ cloud: InMemoryCloudKeyValueStore) throws -> (a: Device, b: Device, items: InMemoryTokenItems, server: ServerProfile) {
        let items = InMemoryTokenItems()
        let a = try Device(cloud, items: items)
        let b = try Device(cloud, items: InMemoryTokenItems(sharing: items))
        let server = server()
        try a.appState.saveProfile(server, token: Self.token, discoveredSites: [site])
        for device in [a, b] { device.appState.cloudChanged(.content) }
        XCTAssertTrue(b.holds(Self.token, for: server))
        return (a, b, items, server)
    }

    /// A saved the new list and was closed before the deletion was noted.
    func testADeletionThatWasNotNotedTakesNoTokenUntilItIs() throws {
        for editsElsewhere in [false, true] {
            let cloud = InMemoryCloudKeyValueStore()
            let (a, b, items, server) = try sharingPair(cloud)
            defer { a.cleanup(); b.cleanup() }
            _ = try ProfileRegistry(containerURL: a.folder).deleteProfile(
                id: server.id, tokenStore: InMemoryTokenStore(), snapshotCache: SnapshotCache(containerURL: a.folder)
            )
            if editsElsewhere {
                try b.appState.saveProfile(self.server("Edited", id: server.id), token: "", discoveredSites: [site])
            }
            let again = try Device(cloud, isSyncing: false, items: items, folder: a.folder)
            XCTAssertNotNil(try items.item(for: server.id, isSynced: true), "nobody has been told yet")
            XCTAssertTrue(b.holds(Self.token, for: server))
            again.appState.syncWithCloud()
            b.appState.syncWithCloud()
            for device in [again, b] {
                XCTAssertEqual(device.appState.profiles.map(\.name), editsElsewhere ? ["Edited"] : [])
                XCTAssertEqual(device.holds(Self.token, for: server), editsElsewhere)
                XCTAssertEqual(ProfileRegistry(containerURL: device.folder).load().removedProfileIDs, [])
            }
        }
    }

    /// The note can't be written now: the token stays until it can.
    func testADeletionThatCannotBeNotedIsTriedAgain() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let (a, b, items, server) = try sharingPair(cloud)
        defer { a.cleanup(); b.cleanup() }
        let meta = a.folder.appendingPathComponent("sync-meta.json")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: meta.path)
        try a.appState.deleteProfile(server.id)
        XCTAssertEqual(a.appState.profiles, [])
        XCTAssertNotNil(a.appState.lastRedactedDiagnostic)
        XCTAssertNotNil(try items.item(for: server.id, isSynced: true))
        XCTAssertEqual(ProfileRegistry(containerURL: a.folder).load().removedProfileIDs, [server.id])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: meta.path)
        a.appState.syncWithCloud()
        b.appState.syncWithCloud()
        XCTAssertEqual(a.appState.profiles + b.appState.profiles, [])
        XCTAssertNil(try items.item(for: server.id, isSynced: true))
        XCTAssertEqual(ProfileRegistry(containerURL: a.folder).load().removedProfileIDs, [])
    }

    /// While sync is paused the others keep the server and its token, as the dialog says, and lose them afterwards.
    func testADeletionWhilePausedReachesTheOthersLater() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let (a, b, items, server) = try sharingPair(cloud)
        defer { a.cleanup(); b.cleanup() }
        a.account.identity = nil
        XCTAssertEqual(a.appState.deletionReach(of: server), .paused)
        try a.appState.deleteProfile(server.id)
        b.appState.syncWithCloud()
        XCTAssertEqual(b.appState.profiles, [server])
        XCTAssertTrue(b.holds(Self.token, for: server))
        a.account.identity = Data("one".utf8)
        a.appState.syncWithCloud()
        b.appState.syncWithCloud()
        XCTAssertEqual(b.appState.profiles, [])
        XCTAssertNil(try items.item(for: server.id, isSynced: true))
    }

    /// The deletion is recorded here, but iCloud doesn't have it: too much to send, or closed before it was sent.
    func testADeletionThatDidNotGoOutTakesNoTokenUntilItDoes() throws {
        for isTooLarge in [true, false] {
            let cloud = InMemoryCloudKeyValueStore()
            let (a, b, items, server) = try sharingPair(cloud)
            defer { a.cleanup(); b.cleanup() }
            let big = self.server("Big")
            try a.appState.saveProfile(big, token: Self.token, discoveredSites: [site])
            if isTooLarge {
                let name = String(repeating: "x", count: ProfileSyncEngine.sizeLimit)
                a.appState.updateSitePreferences(of: big.id) { $0.groups = [SiteGroup(name: name)] }
                try a.appState.deleteProfile(server.id)
                XCTAssertEqual(a.appState.lastRedactedDiagnostic, ProfileSyncError.tooLarge.errorDescription)
            } else {
                let registry = ProfileRegistry(containerURL: a.folder)
                _ = try registry.deleteProfile(id: server.id, tokenStore: InMemoryTokenStore(), snapshotCache: SnapshotCache(containerURL: a.folder))
                try ProfileSyncEngine(
                    registry: registry, preferences: SitePreferencesStore(containerURL: a.folder), cloud: cloud,
                    metaURL: a.folder.appendingPathComponent("sync-meta.json"), account: a.account
                ).recordDeletion(of: server.id, now: Date())
            }
            let again = try Device(cloud, isSyncing: false, items: items, folder: a.folder)
            b.appState.syncWithCloud()
            XCTAssertTrue(b.appState.profiles.contains(server))
            XCTAssertTrue(b.holds(Self.token, for: server))
            XCTAssertEqual(ProfileRegistry(containerURL: a.folder).load().removedProfileIDs, [server.id])

            if isTooLarge { again.appState.updateSitePreferences(of: big.id) { $0.groups = [] } }
            again.appState.syncWithCloud()
            XCTAssertNil(try items.item(for: server.id, isSynced: true))
            XCTAssertEqual(ProfileRegistry(containerURL: a.folder).load().removedProfileIDs, [], "in the same pass")
            b.appState.syncWithCloud()
            XCTAssertEqual(b.appState.profiles.map(\.name), ["Big"])
        }
    }

    /// A's iCloud data is not there yet when it deletes the server. What comes then decides, or the next day.
    func testADeletionBeforeICloudHasDeliveredTakesNoToken() throws {
        enum Next: CaseIterable { case edited, unchanged, nothing }
        for next in Next.allCases {
            let cloud = InMemoryCloudKeyValueStore()
            let (a, b, items, server) = try sharingPair(cloud)
            defer { a.cleanup(); b.cleanup() }
            func isPending() -> Bool { ProfileRegistry(containerURL: a.folder).load().removedProfileIDs == [server.id] }
            let late = InMemoryCloudKeyValueStore()
            let empty = try Device(late, isSyncing: false, items: items, folder: a.folder)
            empty.appState.syncWithCloud()
            try empty.appState.deleteProfile(server.id)
            empty.appState.syncWithCloud()
            XCTAssertTrue(isPending())
            XCTAssertTrue(b.holds(Self.token, for: server))

            if next == .edited {
                try b.appState.saveProfile(self.server("Edited", id: server.id), token: "", discoveredSites: [site])
            }
            // Starting decides nothing.
            let again = try Device(late, isSyncing: false, items: items, folder: a.folder)
            XCTAssertTrue(isPending())
            XCTAssertTrue(b.holds(Self.token, for: server))
            if next == .nothing {
                again.appState.syncWithCloud(now: Date().addingTimeInterval(86400 + 60))
            } else {
                late.set(cloud.data(forKey: "profiles.v1"), forKey: "profiles.v1")
                again.appState.cloudChanged(.content)
            }
            XCTAssertFalse(isPending())
            XCTAssertEqual(again.appState.profiles.map(\.name), next == .edited ? ["Edited"] : [])
            XCTAssertEqual(try items.item(for: server.id, isSynced: true) != nil, next == .edited)
            XCTAssertEqual(again.holds(Self.token, for: server), next == .edited)
        }
    }

    /// The first load is still in progress then: what this device sent itself is not iCloud's answer.
    func testTheStartOfTheFirstLoadIsNoAnswer() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let (a, b, items, server) = try sharingPair(cloud)
        defer { a.cleanup(); b.cleanup() }
        let late = InMemoryCloudKeyValueStore()
        let empty = try Device(late, isSyncing: false, items: items, folder: a.folder)
        empty.appState.syncWithCloud()
        try empty.appState.deleteProfile(server.id)
        empty.appState.cloudChanged(.initial)
        XCTAssertEqual(ProfileRegistry(containerURL: a.folder).load().removedProfileIDs, [server.id])
        XCTAssertTrue(b.holds(Self.token, for: server))

        try b.appState.saveProfile(self.server("Edited", id: server.id), token: "", discoveredSites: [site])
        late.set(cloud.data(forKey: "profiles.v1"), forKey: "profiles.v1")
        empty.appState.cloudChanged(.content)
        XCTAssertEqual(empty.appState.profiles.map(\.name), ["Edited"])
        XCTAssertTrue(empty.holds(Self.token, for: server) && b.holds(Self.token, for: server))
        XCTAssertEqual(ProfileRegistry(containerURL: a.folder).load().removedProfileIDs, [])
    }

    /// Settled when the app was closed. Starting it still doesn't touch iCloud Keychain: what iCloud has now comes later.
    func testStartingFinishesNoSyncedRemoval() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let (a, b, items, server) = try sharingPair(cloud)
        defer { a.cleanup(); b.cleanup() }
        items.fail(.delete, isSynced: true)
        try a.appState.deleteProfile(server.id)
        items.fail(nil)
        let again = try Device(cloud, isSyncing: false, items: items, folder: a.folder)
        XCTAssertNotNil(try items.item(for: server.id, isSynced: true))
        again.appState.syncWithCloud()
        XCTAssertNil(try items.item(for: server.id, isSynced: true))
        XCTAssertEqual(ProfileRegistry(containerURL: a.folder).load().removedProfileIDs, [])
    }

    /// iCloud Keychain refused for more than a month, and iCloud has forgotten the deletion.
    func testAnExpiredDeletionStillTakesItsToken() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let (a, b, items, server) = try sharingPair(cloud)
        defer { a.cleanup(); b.cleanup() }
        items.fail(.delete, isSynced: true)
        try a.appState.deleteProfile(server.id)
        a.appState.syncWithCloud(now: Date().addingTimeInterval(31 * 86400))
        XCTAssertFalse(String(decoding: cloud.data(forKey: "profiles.v1") ?? Data(), as: UTF8.self).contains(server.id.uuidString))
        XCTAssertNotNil(try items.item(for: server.id, isSynced: true))
        items.fail(nil)
        a.appState.syncWithCloud(now: Date().addingTimeInterval(32 * 86400))
        XCTAssertNil(try items.item(for: server.id, isSynced: true))
        XCTAssertEqual(ProfileRegistry(containerURL: a.folder).load().removedProfileIDs, [])
    }

    /// Deleted on A only. Its cleanup fails, and goes on when sync is on again and iCloud hasn't answered yet.
    func testADeletionWithSyncOffNeverTakesTheSyncedToken() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let (a, b, items, server) = try sharingPair(cloud)
        defer { a.cleanup(); b.cleanup() }
        a.appState.setCloudSync(false)
        items.fail(.delete, isSynced: false)
        try a.appState.deleteProfile(server.id)
        XCTAssertEqual(ProfileRegistry(containerURL: a.folder).load().removedProfileIDs, [server.id])
        items.fail(nil)
        _ = try ProfileRegistry(containerURL: a.folder).setCloudSync(true, account: a.account.identity)

        let late = InMemoryCloudKeyValueStore()
        let again = try Device(late, isSyncing: false, items: items, folder: a.folder)
        again.appState.syncWithCloud()
        XCTAssertEqual(ProfileRegistry(containerURL: a.folder).load().removedProfileIDs, [])
        XCTAssertNil(try items.item(for: server.id, isSynced: false))
        XCTAssertTrue(b.holds(Self.token, for: server))
        late.set(cloud.data(forKey: "profiles.v1"), forKey: "profiles.v1")
        again.appState.syncWithCloud()
        XCTAssertEqual(again.appState.profiles, [server])
        XCTAssertTrue(again.holds(Self.token, for: server))
    }

    func testAServerOfANewerVersionKeepsItsTokenElsewhere() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let (a, b, items, server) = try sharingPair(cloud)
        defer { a.cleanup(); b.cleanup() }
        let list = try XCTUnwrap(cloud.data(forKey: "profiles.v1"))
        let text = String(decoding: list, as: UTF8.self).replacingOccurrences(of: "\"\(server.authStyle.rawValue)\"", with: "\"passkey\"")
        XCTAssertTrue(text.contains("passkey"))
        cloud.set(Data(text.utf8), forKey: "profiles.v1")
        XCTAssertEqual(a.appState.deletionReach(of: server), .thisDevice)
        try a.appState.deleteProfile(server.id)
        a.appState.syncWithCloud()
        XCTAssertEqual(a.appState.profiles, [])
        XCTAssertNotNil(try items.item(for: server.id, isSynced: true))
        XCTAssertEqual(ProfileRegistry(containerURL: a.folder).load().removedProfileIDs, [])
        XCTAssertTrue(b.holds(Self.token, for: server))
    }

    /// The app was closed between the new list and the rest.
    func testAnInterruptedRemovalIsFinishedAtTheNextLaunch() throws {
        let items = InMemoryTokenItems()
        let first = try Device(InMemoryCloudKeyValueStore(), isSyncing: false, items: items)
        defer { first.cleanup() }
        let (gone, kept) = (server(), server("Kept"))
        for profile in [kept, gone] {
            try first.appState.saveProfile(profile, token: Self.token, discoveredSites: [site])
            first.appState.updateSitePreferences(of: profile.id) { $0.toggleFavourite(1) }
        }
        try first.appState.alertStore.saveRules([gone, kept].map { AlertRule(profileID: $0.id, siteID: nil, kind: .noTraffic) })
        var state = ProfileRegistry(containerURL: first.folder).load()
        state.profiles = [kept]
        state.removedProfileIDs = [gone.id]
        try ProfileRegistry(containerURL: first.folder).save(state)

        // Not while the Keychain is closed, but the next time.
        items.fail(.delete, isSynced: false)
        let closed = try Device(InMemoryCloudKeyValueStore(), isSyncing: false, items: items, folder: first.folder)
        XCTAssertNotNil(closed.appState.lastRedactedDiagnostic)
        XCTAssertEqual(ProfileRegistry(containerURL: first.folder).load().removedProfileIDs, [gone.id])
        items.fail(nil)
        let again = try Device(InMemoryCloudKeyValueStore(), isSyncing: false, items: items, folder: first.folder)
        XCTAssertNil(again.appState.lastRedactedDiagnostic)
        XCTAssertNil(try items.item(for: gone.id, isSynced: false))
        XCTAssertEqual(again.appState.alertStore.loadRules().map(\.profileID), [kept.id])
        let left = try FileManager.default.subpathsOfDirectory(atPath: first.folder.path).filter { $0.contains(gone.id.uuidString) }
        XCTAssertEqual(left, [])
        XCTAssertEqual(ProfileRegistry(containerURL: first.folder).load().removedProfileIDs, [])
        XCTAssertTrue(again.holds(Self.token, for: kept))
        XCTAssertEqual(again.appState.sitePreferences(of: kept.id).favourites, [1])
    }

    func testARemovalThatFailsIsReported() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let itemsA = InMemoryTokenItems()
        let a = try Device(cloud, items: itemsA)
        let itemsB = InMemoryTokenItems(sharing: itemsA)
        let b = try Device(cloud, items: itemsB)
        defer { a.cleanup(); b.cleanup() }
        let server = server()
        try a.appState.saveProfile(server, token: Self.token, discoveredSites: [site])
        for device in [a, b] { device.appState.cloudChanged(.content) }
        try a.appState.deleteProfile(server.id)
        XCTAssertNil(b.appState.lastRedactedDiagnostic)
        itemsB.fail(.delete, isSynced: true)
        b.appState.syncWithCloud()
        XCTAssertEqual(b.appState.profiles, [])
        XCTAssertNotNil(b.appState.lastRedactedDiagnostic)
        itemsB.fail(nil)
        b.appState.syncWithCloud()
        XCTAssertEqual(ProfileRegistry(containerURL: b.folder).load().removedProfileIDs, [])
    }
}
