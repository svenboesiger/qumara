import Foundation
import Testing
@testable import UjelangCore

extension TokenStore {
    /// A Bool, so that no failure prints a token.
    fileprivate func holds(_ token: String?, for profile: ServerProfile) throws -> Bool { try loadToken(for: profile) == token }
}

/// N4.2: what the iPhone hands to the Watch, and what the Watch makes of it. The Keychain is a stand-in.
@Suite("Watch sync payload")
struct WatchSyncPayloadTests {
    /// The files and tokens of one device.
    private struct Device {
        let container = makeTempContainer()
        let registry: ProfileRegistry
        let items = InMemoryTokenItems()
        let tokens: KeychainTokenStore
        let preferences: SitePreferencesStore
        let cache: SnapshotCache

        init(isWatch: Bool = false) {
            registry = ProfileRegistry(containerURL: container.url)
            tokens = isWatch
                ? .watch(items: items, containerURL: container.url)
                : KeychainTokenStore(items: items, containerURL: container.url)
            preferences = SitePreferencesStore(containerURL: container.url)
            cache = SnapshotCache(containerURL: container.url)
        }

        func add(_ profile: ServerProfile, token: String?) throws {
            if let token { try tokens.save(token: token, for: profile) }
            try registry.upsert(profile, activate: true)
        }

        func payload(_ seconds: TimeInterval = 0, after last: WatchSyncPayload? = nil) throws -> WatchSyncPayload? {
            try WatchSyncPayload(registry: registry, tokenStore: tokens, preferences: preferences, last: last, sentAt: at(seconds))
        }

        @discardableResult
        func apply(_ payload: WatchSyncPayload) throws -> Bool {
            try payload.apply(registry: registry, tokenStore: tokens, preferences: preferences)
        }
    }

    private static func at(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: 1_766_000_000 + seconds) }

    private func server(_ name: String, id: UUID = UUID(), url: String = "https://x.example.com") -> ServerProfile {
        makeProfile(id: id, name: name, baseURL: URL(string: url)!)
    }

    private func payload(
        _ profiles: [ServerProfile], tokens: [UUID: String] = [:], favourites: [UUID: [Int]] = [:], active: UUID? = nil,
        isDemoMode: Bool = false, _ seconds: TimeInterval = 0
    ) -> WatchSyncPayload {
        WatchSyncPayload(
            profiles: profiles, activeProfileID: active, isDemoMode: isDemoMode, tokens: tokens, favourites: favourites,
            sentAt: Self.at(seconds)
        )
    }

    // MARK: - The payload

    @Test func payloadRoundTripsThroughApplicationContext() throws {
        let a = server("A"), b = server("B", url: "https://y.example.com/matomo/")
        let sent = payload([a, b], tokens: [a.id: "secret-a", b.id: "secret-b"], favourites: [a.id: [3, 1]], active: b.id, isDemoMode: true)
        let context = try sent.applicationContext()
        #expect(Array(context.keys) == ["payload"])
        #expect(context["payload"] is Data)
        #expect(PropertyListSerialization.propertyList(context, isValidFor: .binary))
        let isSame = WatchSyncPayload(applicationContext: context) == sent
        #expect(isSame)
    }

    @Test func aDamagedOrMissingPayloadIsNone() throws {
        let intact = try #require(try payload([server("A")]).applicationContext()["payload"] as? Data)
        for context: [String: Any] in [[:], ["payload": "text"], ["payload": Data()], ["payload": intact.dropLast(5)]] {
            let isNone = WatchSyncPayload(applicationContext: context) == nil
            #expect(isNone)
        }
    }

    @Test func payloadDescriptionRedactsTokens() throws {
        let profile = server("A", url: "https://user:password@x.example.com")
        let sent = payload([profile], tokens: [profile.id: "secret"])
        var dumped = ""
        dump(sent, to: &dumped)
        for text in [String(describing: sent), String(reflecting: sent), "\([sent])", dumped] {
            let isClean = !text.contains("secret") && !text.contains("password")
            #expect(isClean)
        }
    }

    @Test func onlyTheTimeOfSendingDoesNotMakeAnotherPayload() {
        let a = server("A")
        let first = payload([a], tokens: [a.id: "one"], 0)
        #expect(first.hasSameContent(as: payload([a], tokens: [a.id: "one"], 9)))
        #expect(!first.hasSameContent(as: payload([a], tokens: [a.id: "two"], 0)))
        #expect(!first.hasSameContent(as: payload([], 0)))
    }

    // MARK: - On the iPhone

    @Test func thePhoneSendsServersTokensAndFavourites() throws {
        let phone = Device()
        defer { phone.container.cleanup() }
        let a = server("A"), b = server("B", url: "https://y.example.com")
        try phone.add(a, token: "a")
        try phone.add(b, token: nil)
        try phone.preferences.save(SitePreferences(favourites: [7, 2], sort: .name), profileID: a.id)
        let sent = try #require(try phone.payload())
        #expect(sent.profiles == [a, b])
        #expect(sent.activeProfileID == b.id)
        #expect(!sent.isDemoMode)
        let hasOnlyA = sent.tokens == [a.id: "a"]
        #expect(hasOnlyA)
        #expect(sent.tokenOrigins == [a.id: "https://x.example.com:443"])
        #expect(sent.favourites[a.id] == [7, 2])
    }

    @Test func thePhoneNeverSendsATokenForAnotherAddress() throws {
        let phone = Device()
        defer { phone.container.cleanup() }
        let old = server("A")
        try phone.add(old, token: "a")
        try phone.registry.upsert(server("A", id: old.id, url: "https://y.example.com"), activate: true)
        let hasNone = try #require(try phone.payload()).tokens.isEmpty
        #expect(hasNone)
    }

    /// Before the first unlock, after a damaged file, or on a phone that never had a server.
    @Test func aServerListThatCannotBeReadSendsNothing() throws {
        let phone = Device()
        defer { phone.container.cleanup() }
        #expect(try phone.payload() == nil)
        try phone.add(server("A"), token: "a")
        let file = phone.container.url.appendingPathComponent("profiles.json")
        try Data("damaged".utf8).write(to: file)
        #expect(try phone.payload() == nil)
        #expect(FileManager.default.fileExists(atPath: file.path), "only looked at")
    }

    @Test func anEmptiedServerListIsSent() throws {
        let phone = Device()
        defer { phone.container.cleanup() }
        let a = server("A")
        try phone.add(a, token: "a")
        try phone.registry.deleteProfile(id: a.id, tokenStore: phone.tokens, snapshotCache: phone.cache)
        let sent = try #require(try phone.payload())
        #expect(sent.profiles.isEmpty)
        let hasNone = sent.tokens.isEmpty
        #expect(hasNone)
    }

    @Test func aTokenThatCannotBeReadSendsNothing() throws {
        let phone = Device()
        defer { phone.container.cleanup() }
        try phone.add(server("A"), token: "a")
        let last = try #require(try phone.payload())
        try phone.add(server("B"), token: "b")
        phone.items.fail(.read)
        #expect(throws: TokenStoreError.self) { try phone.payload() }
        #expect(throws: TokenStoreError.self, "nothing was deleted") { try phone.payload(1, after: last) }
    }

    @Test func aDeletionIsSentAlthoughATokenCannotBeRead() throws {
        let phone = Device(), watch = Device(isWatch: true)
        defer { phone.container.cleanup(); watch.container.cleanup() }
        let gone = server("Gone"), same = server("Same"), moved = server("Moved"), new = server("New")
        for (profile, token) in [(gone, "gone"), (same, "same"), (moved, "moved")] { try phone.add(profile, token: token) }
        let last = try #require(try phone.payload())
        try watch.apply(last)

        try phone.registry.deleteProfile(id: gone.id, tokenStore: phone.tokens, snapshotCache: phone.cache)
        let movedNow = server("Moved", id: moved.id, url: "https://y.example.com")
        try phone.add(movedNow, token: "moved-new")
        try phone.add(new, token: "new")
        phone.items.fail(.read)
        let sent = try #require(try phone.payload(1, after: last))
        #expect(sent.profiles == [same, movedNow, new])
        let takesTheLast = sent.tokens == [same.id: "same"]
        #expect(takesTheLast)
        #expect(sent.unreadableTokens == [moved.id, new.id])

        // The Watch has the new token already: it isn't told that there is none.
        try watch.tokens.save(token: "new", for: new)
        try watch.apply(sent)
        #expect(try watch.items.item(for: gone.id, isSynced: false) == nil)
        #expect(try watch.tokens.holds("same", for: same))
        #expect(try watch.tokens.holds("new", for: new))
        #expect(try watch.tokens.holds(nil, for: movedNow), "never the one for the old address")
        #expect(try watch.items.item(for: moved.id, isSynced: false) != nil, "kept as it is")

        #expect(throws: TokenStoreError.self, "the deletion is through") { try phone.payload(2, after: sent) }
        phone.items.fail(nil)
        let complete = try #require(try phone.payload(2, after: sent))
        #expect(complete.unreadableTokens.isEmpty)
        #expect(!complete.hasSameContent(as: sent))
        try watch.apply(complete)
        #expect(try watch.tokens.holds("moved-new", for: movedNow))
    }

    // MARK: - On the Watch

    @Test func applyStoresWhatThePhoneHas() throws {
        let watch = Device(isWatch: true)
        defer { watch.container.cleanup() }
        let a = server("A"), b = server("B", url: "https://y.example.com")
        try watch.apply(payload([a, b], tokens: [a.id: "a", b.id: "b"], favourites: [b.id: [4]], active: b.id))
        #expect(watch.registry.load().profiles == [a, b])
        #expect(watch.registry.load().activeProfileID == b.id)
        #expect(try watch.tokens.holds("a", for: a))
        #expect(try watch.tokens.holds("b", for: b))
        #expect(watch.preferences.load(profileID: b.id).favourites == [4])
    }

    @Test func applyRemovesServersAndTokensMissingFromPayload() throws {
        let watch = Device(isWatch: true)
        defer { watch.container.cleanup() }
        let a = server("A"), b = server("B"), c = server("C")
        try watch.apply(payload(
            [a, b, c], tokens: [a.id: "a", b.id: "b", c.id: "c"], favourites: [a.id: [1], b.id: [2]], active: a.id, 0
        ))
        try watch.cache.saveSites([MatomoSite(id: 1, name: "S", mainURL: "")], for: a.id)
        // A is gone; C is still there, without its token.
        try watch.apply(payload([b, c], tokens: [b.id: "b"], favourites: [b.id: [2]], active: b.id, 1))
        #expect(watch.registry.load().profiles == [b, c])
        #expect(watch.registry.load().activeProfileID == b.id)
        #expect(watch.registry.load().removedProfileIDs.isEmpty)
        #expect(try watch.items.item(for: a.id, isSynced: false) == nil)
        #expect(try watch.items.item(for: c.id, isSynced: false) == nil)
        #expect(try watch.tokens.holds("b", for: b))
        #expect(watch.cache.loadSites(for: a.id).isEmpty)
        #expect(watch.preferences.load(profileID: a.id).favourites.isEmpty)

        try watch.apply(payload([], 2))
        #expect(watch.registry.load().profiles.isEmpty)
        #expect(watch.registry.load().activeProfileID == nil)
        #expect(try watch.items.item(for: b.id, isSynced: false) == nil)
    }

    /// After a new installation or a damaged list, the Watch's Keychain can have tokens its list doesn't know.
    @Test func applyRemovesTokensOfServersTheWatchDoesNotKnow() throws {
        let watch = Device(isWatch: true)
        defer { watch.container.cleanup() }
        let a = server("A"), stranger = server("Stranger")
        try watch.tokens.save(token: "stranger", for: stranger)
        try watch.tokens.save(token: "a", for: a)
        #expect(try watch.apply(payload([a], tokens: [a.id: "a"], 0)))
        #expect(try watch.items.item(for: stranger.id, isSynced: false) == nil)
        #expect(try watch.tokens.holds("a", for: a))

        try watch.tokens.save(token: "stranger", for: stranger)
        watch.items.fail(.delete)
        #expect(throws: TokenStoreError.self) { try watch.apply(payload([a], tokens: [a.id: "a"], 1)) }
        watch.items.fail(nil)
        try watch.apply(payload([a], tokens: [a.id: "a"], 1))
        #expect(try watch.items.item(for: stranger.id, isSynced: false) == nil)
    }

    /// Each unknown server is cleaned up on its own, and its token goes last: as long as that is there, the next payload
    /// finds the rest.
    @Test func aFailedCleanUpOfUnknownServersIsFinishedLater() throws {
        let watch = Device(isWatch: true)
        defer { watch.container.cleanup() }
        let strangers = [server("One"), server("Two")]
        for stranger in strangers {
            try watch.tokens.save(token: "stranger", for: stranger)
            try watch.cache.saveSites([MatomoSite(id: 1, name: "S", mainURL: "")], for: stranger.id)
            try watch.preferences.save(SitePreferences(favourites: [1]), profileID: stranger.id)
        }
        func isClean(_ stranger: ServerProfile) -> Bool {
            watch.cache.loadSites(for: stranger.id).isEmpty && watch.preferences.open(profileID: stranger.id) == .missing
        }
        func hasToken(_ stranger: ServerProfile) throws -> Bool { try watch.items.item(for: stranger.id, isSynced: false) != nil }

        watch.items.fail(.delete, for: strangers[0].id)
        #expect(throws: TokenStoreError.self) { try watch.apply(payload([], 0)) }
        #expect(strangers.allSatisfy(isClean))
        #expect(try strangers.map(hasToken) == [true, false])
        watch.items.fail(nil)
        #expect(try watch.apply(payload([], 0)))
        #expect(try strangers.map(hasToken) == [false, false])
    }

    /// Only the Watch's list comes from elsewhere as a whole.
    @Test func otherStoresNeverRemoveTokensTheyDoNotKnow() throws {
        let phone = Device()
        defer { phone.container.cleanup() }
        let stranger = server("Stranger")
        try phone.tokens.save(token: "stranger", for: stranger)
        #expect(try phone.tokens.unknownProfileIDs(known: []).isEmpty)
        #expect(try phone.tokens.holds("stranger", for: stranger))
    }

    @Test func applySaysWhetherSomethingChanged() throws {
        let watch = Device(isWatch: true)
        defer { watch.container.cleanup() }
        let a = server("A"), b = server("B")
        #expect(try watch.apply(payload([a, b], tokens: [a.id: "a"], favourites: [a.id: [1]], active: a.id, 1)))
        let saved = try watch.items.item(for: a.id, isSynced: false)?.savedAt
        // The same, later, at once and earlier.
        for seconds in [2, 2, 0] {
            #expect(try !watch.apply(payload([a, b], tokens: [a.id: "a"], favourites: [a.id: [1]], active: a.id, TimeInterval(seconds))))
        }
        #expect(try watch.items.item(for: a.id, isSynced: false)?.savedAt == saved, "not written again")
        #expect(try watch.apply(payload([a, b], tokens: [a.id: "a2"], favourites: [a.id: [1]], active: a.id, 3)))
        #expect(try watch.apply(payload([a, b], tokens: [a.id: "a2"], favourites: [a.id: [2]], active: a.id, 4)))
        #expect(try watch.apply(payload([a, b], tokens: [a.id: "a2"], favourites: [a.id: [2]], active: b.id, 5)))
        #expect(try watch.apply(payload([a, b], favourites: [a.id: [2]], active: b.id, 6)))
        #expect(try watch.apply(payload([a, b], favourites: [a.id: [2]], active: b.id, isDemoMode: true, 7)))
        #expect(try watch.apply(payload([a], favourites: [a.id: [2]], active: a.id, isDemoMode: true, 8)))
        #expect(try !watch.apply(payload([a], favourites: [a.id: [2]], active: a.id, isDemoMode: true, 9)))
    }

    @Test func anOlderPayloadChangesNothing() throws {
        let watch = Device(isWatch: true)
        defer { watch.container.cleanup() }
        let a = server("A")
        try watch.apply(payload([a], tokens: [a.id: "new"], 10))
        try watch.apply(payload([], 5))
        try watch.apply(payload([a], tokens: [a.id: "old"], 9))
        try watch.apply(payload([], 10))
        #expect(watch.registry.load().profiles == [a])
        #expect(try watch.tokens.holds("new", for: a))
    }

    @Test func aTokenForAnotherAddressIsNotStored() throws {
        let watch = Device(isWatch: true)
        defer { watch.container.cleanup() }
        let a = server("A")
        let json = try #require(try payload([a], tokens: [a.id: "a"]).applicationContext()["payload"] as? Data)
        let changed = String(decoding: json, as: UTF8.self)
            .replacingOccurrences(of: "https:\\/\\/x.example.com:443", with: "https:\\/\\/y.example.com:443")
        let received = try #require(WatchSyncPayload(applicationContext: ["payload": Data(changed.utf8)]))
        #expect(received.tokenOrigins == [a.id: "https://y.example.com:443"])
        try watch.apply(received)
        #expect(watch.registry.load().profiles == [a])
        #expect(try watch.items.item(for: a.id, isSynced: false) == nil)
    }

    @Test func aNewAddressForgetsTheOldNumbersAndANewTokenItsRefusal() throws {
        let watch = Device(isWatch: true)
        defer { watch.container.cleanup() }
        let a = server("A"), b = server("B")
        try watch.apply(payload([a, b], tokens: [a.id: "a", b.id: "b"], 0))
        for id in [a.id, b.id] {
            try watch.cache.saveSites([MatomoSite(id: 1, name: "S", mainURL: "")], for: id)
            watch.cache.saveTokenRefusal(for: id, at: Self.at(0))
        }
        try watch.apply(payload([a, b], tokens: [a.id: "a", b.id: "b"], 1))
        #expect(watch.cache.loadTokenRefusal(for: b.id) != nil, "the same token stays refused")

        let moved = server("A", id: a.id, url: "https://y.example.com")
        try watch.apply(payload([moved, b], tokens: [a.id: "a2", b.id: "b2"], 2))
        #expect(watch.cache.loadSites(for: a.id).isEmpty)
        #expect(watch.cache.loadTokenRefusal(for: a.id) == nil)
        #expect(watch.cache.loadSites(for: b.id).count == 1)
        #expect(watch.cache.loadTokenRefusal(for: b.id) == nil)
        #expect(try watch.tokens.holds("a2", for: moved))
    }

    @Test func whatFailsIsDoneWithTheSamePayloadLater() throws {
        let watch = Device(isWatch: true)
        defer { watch.container.cleanup() }
        let a = server("A"), b = server("B")
        try watch.apply(payload([a], tokens: [a.id: "a"], 0))
        let next = payload([b], tokens: [b.id: "b"], 1)
        watch.items.fail(.delete)
        #expect(throws: TokenStoreError.self) { try watch.apply(next) }
        #expect(watch.registry.load().profiles == [b])
        #expect(try watch.tokens.holds("b", for: b), "the rest is done")
        watch.items.fail(nil)
        try watch.apply(next)
        #expect(try watch.items.item(for: a.id, isSynced: false) == nil)
        #expect(watch.registry.load().removedProfileIDs.isEmpty)

        let changed = payload([b], tokens: [b.id: "b2"], 2)
        watch.cache.saveTokenRefusal(for: b.id, at: Self.at(1))
        watch.items.fail(.write)
        #expect(throws: TokenStoreError.self) { try watch.apply(changed) }
        #expect(watch.cache.loadTokenRefusal(for: b.id) != nil, "the Watch still has the refused token")
        watch.items.fail(nil)
        try watch.apply(changed)
        #expect(try watch.tokens.holds("b2", for: b))
        #expect(watch.cache.loadTokenRefusal(for: b.id) == nil)
    }

    @Test func favouritesThePhoneCouldNotReadStay() throws {
        let watch = Device(isWatch: true)
        defer { watch.container.cleanup() }
        let a = server("A")
        try watch.apply(payload([a], favourites: [a.id: [1]], 0))
        try watch.apply(payload([a], 1))
        #expect(watch.preferences.load(profileID: a.id).favourites == [1])
        try watch.apply(payload([a], favourites: [a.id: []], 2))
        #expect(watch.preferences.load(profileID: a.id).favourites.isEmpty)
    }

    // MARK: - Demo Mode

    @Test func demoModeFollowsThePhone() throws {
        let watch = Device(isWatch: true)
        defer { watch.container.cleanup() }
        try watch.apply(payload([], isDemoMode: true, 0))
        #expect(watch.registry.load().isDemoMode)
        try watch.apply(payload([], 1))
        #expect(!watch.registry.load().isDemoMode)
    }

    @Test func theWatchsOwnDemoEndsWithTheFirstServer() throws {
        let watch = Device(isWatch: true)
        defer { watch.container.cleanup() }
        try watch.registry.setDemoMode(true)
        try watch.apply(payload([], 0))
        #expect(watch.registry.load().isDemoMode, "nothing to show instead")
        try watch.apply(payload([server("A")], 1))
        #expect(!watch.registry.load().isDemoMode)
    }

    // MARK: - What the Watch app has in memory

    /// Started in the background before the first unlock, the app can't read its list. Then the iPhone sends what the
    /// Watch has already.
    @Test func whatIsOnTheWatchIsReadAgainWithEveryPayload() throws {
        let watch = Device(isWatch: true)
        defer { watch.container.cleanup() }
        let a = server("A")
        let file = watch.container.url.appendingPathComponent("profiles.json")
        let hidden = watch.container.url.appendingPathComponent("hidden.json")
        let sent = payload([a], tokens: [a.id: "a"], active: a.id, 1)
        try watch.apply(sent)
        try FileManager.default.moveItem(at: file, to: hidden)
        var receiver = WatchSyncReceiver(registry: watch.registry, tokenStore: watch.tokens, preferences: watch.preferences)
        func take(_ payload: WatchSyncPayload?) -> Bool { receiver.take(payload) }
        #expect(receiver.servers.isEmpty)
        try FileManager.default.moveItem(at: hidden, to: file)

        #expect(take(sent), "nothing new in the files, but in memory")
        #expect(receiver.servers == [a])
        #expect(!take(sent))
        #expect(!take(nil))
        #expect(!take(payload([a], tokens: [a.id: "a"], active: a.id, 2)), "the same, sent again")
        #expect(take(payload([a], tokens: [a.id: "b"], active: a.id, 3)), "a new token")

        // Not readable for a while: what is in memory stays.
        try FileManager.default.moveItem(at: file, to: hidden)
        #expect(!take(nil))
        #expect(receiver.servers == [a])
    }

    @Test func aFileThatCanBeReadAgainIsAChangeWithoutAPayload() throws {
        let watch = Device(isWatch: true)
        defer { watch.container.cleanup() }
        var receiver = WatchSyncReceiver(registry: watch.registry, tokenStore: watch.tokens, preferences: watch.preferences)
        func take(_ payload: WatchSyncPayload?) -> Bool { receiver.take(payload) }
        try watch.apply(payload([server("A")], 1))
        #expect(take(nil))
        #expect(receiver.servers.count == 1)
    }

    @Test func theDemoButtonWorksWithoutAPhone() throws {
        let watch = Device(isWatch: true)
        defer { watch.container.cleanup() }
        var receiver = WatchSyncReceiver(registry: watch.registry, tokenStore: watch.tokens, preferences: watch.preferences)
        let hasStarted = receiver.startDemoMode()
        #expect(hasStarted)
        #expect(receiver.isDemoMode)
        #expect(watch.registry.load().isDemoMode, "the complications show it, too")
        let hasEnded = receiver.take(payload([server("A")]))
        #expect(hasEnded)
        #expect(!receiver.isDemoMode)
    }

    // MARK: - The Watch's question

    @Test func theWatchAsksUntilItHasAnAnswer() throws {
        var question = WatchSyncQuestion()
        func asks(isReachable: Bool = true) -> Bool { question.ask(isReachable: isReachable) }
        #expect(!asks(isReachable: false))
        #expect(asks())
        #expect(!asks(), "one at a time")
        question.failed()
        #expect(asks(), "the iPhone came back")
        // It has no server list, or sent something else.
        question.answered(WatchSyncPayload(applicationContext: [:]))
        #expect(asks())
        question.answered(payload([]))
        #expect(!asks())
        question.failed()
        #expect(!asks())
    }
}
