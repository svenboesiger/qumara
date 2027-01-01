import Foundation
import Testing
@testable import UjelangCore

extension TokenStore {
    /// A Bool, so that no failure prints a token.
    fileprivate func holds(_ token: String?, for profile: ServerProfile) throws -> Bool { try loadToken(for: profile) == token }
}

extension TokenItem {
    fileprivate func holds(_ token: String) -> Bool { self.token == token }
}

/// N3.3: which token a device reads, moves and keeps. The Keychain is a stand-in.
@Suite("Token sync")
struct TokenSyncTests {
    private struct Device {
        let container = makeTempContainer()
        let registry: ProfileRegistry
        let items: InMemoryTokenItems
        let store: KeychainTokenStore

        init(sharing other: InMemoryTokenItems? = nil, isSyncing: Bool = false, _ profile: ServerProfile) throws {
            registry = ProfileRegistry(containerURL: container.url)
            items = InMemoryTokenItems(sharing: other)
            store = KeychainTokenStore(items: items, containerURL: container.url)
            try registry.upsert(profile, activate: true)
            if isSyncing { try registry.setCloudSync(true) }
        }

        func own(_ id: UUID) throws -> TokenItem? { try items.item(for: id, isSynced: false) }
        func synced(_ id: UUID) throws -> TokenItem? { try items.item(for: id, isSynced: true) }
    }

    private func at(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: 1_766_000_000 + seconds) }
    private func item(_ token: String, _ url: String?, _ seconds: TimeInterval) -> TokenItem {
        TokenItem(token: token, origin: url.flatMap(URL.init(string:))?.serverOrigin, savedAt: at(seconds))
    }
    private let x = "https://x.example.com"
    private let y = "https://y.example.com"
    private func server(_ url: String, id: UUID = UUID()) -> ServerProfile {
        makeProfile(id: id, name: "S", baseURL: URL(string: url)!)
    }

    @Test func anItemNeverPrintsItsToken() {
        let secret = item("secret", x, 0)
        var dumped = ""
        dump(secret, to: &dumped)
        for text in ["\(secret)", String(reflecting: secret), String(describing: [secret]), dumped] {
            #expect(!text.contains("secret"))
        }
    }

    @Test func aTokenKeepsTheTimeItWasSavedWhenItMoves() throws {
        let profile = server(x)
        let device = try Device(profile)
        defer { device.container.cleanup() }
        try device.items.write(item("t", x, 0), for: profile.id, isSynced: false)
        try device.registry.setCloudSync(true)
        try device.store.moveToken(for: profile, addressDate: nil)
        #expect(try device.own(profile.id) == nil)
        #expect(try device.synced(profile.id)?.savedAt == at(0))
        #expect(device.store.tokenDate(for: profile.id) == at(0))
        try device.registry.setCloudSync(false)
        try device.store.moveToken(for: profile, addressDate: nil)
        #expect(try device.own(profile.id)?.savedAt == at(0))
        #expect(try device.synced(profile.id) != nil)
    }

    /// The copy made when sync was turned off is no newer than its original. Writing it back would be a change for
    /// iCloud Keychain, which could beat a newer token that is still on its way.
    @Test func aCopyIsNotWrittenBack() throws {
        let profile = server(x)
        let device = try Device(profile)
        defer { device.container.cleanup() }
        for isSynced in [false, true] { try device.items.write(item("t", x, 0), for: profile.id, isSynced: isSynced) }
        try device.registry.setCloudSync(true)
        let writes = device.items.syncedWrites
        try device.store.moveToken(for: profile, addressDate: nil)
        #expect(device.items.syncedWrites == writes)
        #expect(try device.own(profile.id) == nil)
        #expect(try device.store.holds("t", for: profile))
    }

    @Test func ofTwoTokensForTheAddressTheNewerStays() throws {
        for ownIsNewer in [true, false] {
            let profile = server(x)
            let device = try Device(isSyncing: true, profile)
            defer { device.container.cleanup() }
            try device.items.write(item("own", x, ownIsNewer ? 9 : 1), for: profile.id, isSynced: false)
            try device.items.write(item("synced", x, 5), for: profile.id, isSynced: true)
            try device.store.moveToken(for: profile, addressDate: at(100))
            #expect(try device.own(profile.id) == nil)
            #expect(try device.store.holds(ownIsNewer ? "own" : "synced", for: profile))
        }
    }

    @Test func aTokenForTheAddressNeverGivesWayToOneForAnother() throws {
        // The address was decided after the other token was saved: it is the one that counts, everywhere.
        let profile = server(x)
        let device = try Device(isSyncing: true, profile)
        defer { device.container.cleanup() }
        func reset() throws {
            try device.items.write(item("for-x", x, 1), for: profile.id, isSynced: false)
            try device.items.write(item("for-y", y, 5), for: profile.id, isSynced: true)
        }
        try reset()
        try device.store.moveToken(for: profile, addressDate: at(8))
        #expect(try device.synced(profile.id)?.holds("for-x") == true)
        #expect(try device.own(profile.id) == nil)

        // Before: a newer address is on its way, and needs its token.
        for date in [at(3), nil] {
            try reset()
            try device.store.moveToken(for: profile, addressDate: date)
            #expect(try device.synced(profile.id)?.holds("for-y") == true)
            #expect(try device.store.holds("for-x", for: profile))
        }
        // It arrives.
        let moved = server(y, id: profile.id)
        try device.registry.upsert(moved, activate: true)
        try device.store.moveToken(for: moved, addressDate: at(5))
        #expect(try device.own(profile.id) == nil)
        #expect(try device.store.holds("for-y", for: moved))

        // Neither fits: both stay, and none is used.
        try reset()
        let third = server("https://z.example.com", id: profile.id)
        try device.registry.upsert(third, activate: true)
        try device.store.moveToken(for: third, addressDate: at(9))
        #expect(try device.own(profile.id) != nil && device.synced(profile.id) != nil)
        #expect(try device.store.holds(nil, for: third))
    }

    @Test func aTokenIsReadForTheAddressOfTheRequest() throws {
        let (old, id) = (server(x), UUID())
        let profile = server(x, id: id)
        let moved = server(y, id: id)
        let device = try Device(isSyncing: true, profile)
        defer { device.container.cleanup() }
        try device.store.save(token: "for-x", for: profile)
        #expect(try device.store.holds("for-x", for: profile))
        #expect(try device.store.holds(nil, for: old))
        // The list on disk is ahead of the profile a screen holds.
        try device.registry.upsert(moved, activate: true)
        try device.store.save(token: "for-y", for: moved)
        #expect(try device.store.holds(nil, for: profile))
        #expect(try device.store.holds("for-y", for: moved))

        let memory = InMemoryTokenStore()
        try memory.save(token: "for-y", for: moved)
        #expect(try memory.holds(nil, for: profile))
        #expect(try memory.holds("for-y", for: moved))
        try memory.save(token: "any", for: id)
        #expect(try memory.holds("any", for: profile))
    }

    /// Widgets and the background pass read the list and the token one after the other, too.
    @Test func widgetsAndAlertsSendNoTokenToAnotherAddress() async throws {
        let profile = server(x)
        let device = try Device(isSyncing: true, profile)
        defer { device.container.cleanup() }
        try device.items.write(item("for-y", y, 0), for: profile.id, isSynced: true)
        let memory = InMemoryTokenStore()
        try memory.save(token: "for-y", for: server(y, id: profile.id))
        let transport = MockHTTPTransport { _ in (Data("[]".utf8), 200) }
        let client = MatomoAPIClient(transport: transport)
        let cache = SnapshotCache(containerURL: device.container.url)
        let alerts = AlertStore(containerURL: device.container.url)
        try alerts.saveRules([AlertRule(profileID: profile.id, siteID: nil, kind: .noTraffic)])
        for tokens in [device.store, memory] as [any TokenStore] {
            let loader = WidgetDataLoader(profileRegistry: device.registry, snapshotCache: cache, tokenStore: tokens, apiClient: client)
            _ = await loader.loadSiteEntry(pinnedProfileID: profile.id, pinnedSiteID: 7, includeTopPages: true, now: at(0))
            let refresher = BackgroundRefresher(
                profileRegistry: device.registry, snapshotCache: cache, tokenStore: tokens, alertStore: alerts, apiClient: client
            )
            #expect(await refresher.run(now: at(0)).refreshed == false)
        }
        #expect(await transport.recordedRequests().isEmpty)
    }

    /// 1.1 saved no address with a token.
    @Test func aTokenOf11GetsTheAddressItWasUsedFor() throws {
        let profile = server(x)
        let device = try Device(profile)
        defer { device.container.cleanup() }
        try device.items.write(item("old", nil, 0), for: profile.id, isSynced: false)
        #expect(try device.store.holds("old", for: profile))
        try device.store.bindToken(to: profile)
        #expect(try device.own(profile.id) == item("old", x, 0))
        #expect(try device.store.holds(nil, for: server(y, id: profile.id)))
        // The first one counts.
        try device.store.bindToken(to: server(y, id: profile.id))
        #expect(try device.own(profile.id)?.origin == profile.baseURL.serverOrigin)

        // One from iCloud without an address could be for any.
        try device.items.write(item("unknown", nil, 0), for: profile.id, isSynced: true)
        try device.items.delete(profile.id, isSynced: false)
        #expect(try device.store.holds(nil, for: profile))
    }

    @Test func aServerThatStaysHereKeepsItsTokenHere() throws {
        let profile = server("https://name:word@x.example.com")
        let device = try Device(isSyncing: true, profile)
        defer { device.container.cleanup() }
        for save in [
            { try device.store.save(token: "t", for: profile) }, { try device.store.save(token: "t", for: profile.id) },
        ] {
            try save()
            try device.store.moveToken(for: profile, addressDate: at(9))
            #expect(try device.synced(profile.id) == nil)
            #expect(try device.store.holds("t", for: profile))
            try device.items.delete(profile.id, isSynced: false)
        }
        // It synced before the password came into its address: the others keep their token.
        try device.items.write(item("s", x, 0), for: profile.id, isSynced: true)
        try device.store.moveToken(for: profile, addressDate: at(9))
        #expect(try device.own(profile.id)?.holds("s") == true)
        #expect(try device.synced(profile.id)?.holds("s") == true)
    }

    /// Whatever step fails, in either direction: the token can be read, by the app and by its widgets.
    @Test func aSwitchThatFailsHalfWayLosesNoToken() throws {
        for turnsOn in [true, false] {
            for (action, isSynced) in [
                (InMemoryTokenItems.Action.read, false), (.read, true), (.write, false), (.write, true),
                (.delete, false), (.delete, true),
            ] {
                let profile = server(x)
                let device = try Device(isSyncing: !turnsOn, profile)
                defer { device.container.cleanup() }
                try device.store.save(token: "t", for: profile)
                let date = device.store.tokenDate(for: profile.id)
                try device.registry.setCloudSync(turnsOn)
                device.items.fail(action, isSynced: isSynced)
                try? device.store.moveToken(for: profile, addressDate: at(9))
                device.items.fail(nil)
                #expect(try device.store.holds("t", for: profile), "\(turnsOn) \(action) \(isSynced)")
                // The next time it goes through.
                try device.store.moveToken(for: profile, addressDate: at(9))
                #expect(try device.store.holds("t", for: profile))
                #expect(device.store.tokenDate(for: profile.id) == date)
                #expect(try (device.own(profile.id) == nil) == turnsOn)
            }
        }
        // A write that says it worked and didn't.
        let profile = server(x)
        let device = try Device(profile)
        defer { device.container.cleanup() }
        try device.store.save(token: "t", for: profile)
        try device.registry.setCloudSync(true)
        device.items.losesSyncedWrites = true
        #expect(throws: TokenStoreError.unexpectedData) { try device.store.moveToken(for: profile, addressDate: nil) }
        #expect(try device.store.holds("t", for: profile))
    }

    @Test func deletingATokenLeavesTheOneInICloud() throws {
        for isSyncing in [false, true] {
            let profile = server(x)
            let device = try Device(isSyncing: isSyncing, profile)
            defer { device.container.cleanup() }
            for isSynced in [false, true] { try device.items.write(item("t", x, 0), for: profile.id, isSynced: isSynced) }
            try device.registry.deleteProfile(
                id: profile.id, tokenStore: device.store, snapshotCache: SnapshotCache(containerURL: device.container.url)
            )
            #expect(try device.own(profile.id) == nil)
            #expect(try device.synced(profile.id) != nil)
            try device.store.removeSyncedToken(for: profile.id)
            #expect(try device.own(profile.id) == nil && device.synced(profile.id) == nil)
        }
    }

    /// While the account isn't certain.
    @Test func aTokenCanBeSavedOnThisDeviceOnly() throws {
        let profile = server(x)
        let device = try Device(isSyncing: true, profile)
        defer { device.container.cleanup() }
        try device.items.write(item("theirs", x, 0), for: profile.id, isSynced: true)
        try device.store.saveHere(token: "t", for: profile)
        #expect(try device.synced(profile.id)?.holds("theirs") == true)
        #expect(try device.store.holds("t", for: profile))
        try device.store.moveToken(for: profile, addressDate: nil)
        #expect(try device.synced(profile.id)?.holds("t") == true)
    }

    @Test func aNewTokenIsNewerThanTheOneItReplaces() throws {
        let profile = server(x)
        let device = try Device(profile)
        defer { device.container.cleanup() }
        let future = Date().addingTimeInterval(86400)
        try device.items.write(TokenItem(token: "a", origin: profile.baseURL.serverOrigin, savedAt: future), for: profile.id, isSynced: true)
        try device.store.save(token: "b", for: profile)
        #expect(try #require(try device.own(profile.id)).savedAt > future)
        try device.registry.setCloudSync(true)
        try device.store.moveToken(for: profile, addressDate: nil)
        #expect(try device.store.holds("b", for: profile))
    }

    @Test func theTokensInICloudCanGoAndEachDeviceKeepsItsOwn() throws {
        let profile = server(x)
        let one = try Device(isSyncing: true, profile)
        let two = try Device(sharing: one.items, isSyncing: true, profile)
        defer { one.container.cleanup(); two.container.cleanup() }
        try one.store.save(token: "t", for: profile)
        #expect(try two.store.holds("t", for: profile))
        #expect(one.store.hasSyncedToken(for: profile.id))
        try one.registry.setCloudSync(false)
        one.items.fail(.write, isSynced: false)
        #expect(throws: (any Error).self) { try one.store.removeSyncedToken(for: profile.id) }
        #expect(one.store.hasSyncedToken(for: profile.id), "not before there is a copy here")
        one.items.fail(nil)
        try one.store.removeSyncedToken(for: profile.id)
        #expect(!one.store.hasSyncedToken(for: profile.id))
        #expect(try one.store.holds("t", for: profile))
        #expect(try two.store.holds(nil, for: profile))
        try one.store.removeSyncedToken(for: UUID())
    }
}
