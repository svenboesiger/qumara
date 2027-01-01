import Foundation
import Testing
@testable import UjelangCore

/// N3.3: the server list and the site preferences in the user's own iCloud.
@Suite("Profile sync")
struct ProfileSyncTests {
    private let start = Date(timeIntervalSince1970: 1_766_000_000)

    private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    private func synced(_ profile: ServerProfile, _ modified: TimeInterval, deleted: TimeInterval? = nil) -> SyncedProfile {
        SyncedProfile(profile: profile, modifiedAt: at(modified), deletedAt: deleted.map(at))
    }

    /// One device: its own folder, and the iCloud it shares with others.
    private struct Device {
        let container = makeTempContainer()
        let registry: ProfileRegistry
        let preferences: SitePreferencesStore
        let engine: ProfileSyncEngine
        let cloud: InMemoryCloudKeyValueStore

        init(
            _ cloud: InMemoryCloudKeyValueStore, isSyncing: Bool = true, account: any CloudAccount = InMemoryCloudAccount()
        ) throws {
            self.cloud = cloud
            registry = ProfileRegistry(containerURL: container.url)
            preferences = SitePreferencesStore(containerURL: container.url)
            engine = ProfileSyncEngine(
                registry: registry, preferences: preferences, cloud: cloud,
                metaURL: container.url.appendingPathComponent("sync-meta.json"), account: account
            )
            if isSyncing { try registry.setCloudSync(true, account: account.identity) }
        }

        var names: [String] { registry.load().profiles.map(\.name) }

        @discardableResult
        func sync(_ now: Date, isAnnounced: Bool = false) throws -> Bool {
            let changed = try engine.pull(now: now, isAnnounced: isAnnounced)
            try engine.push(now: now)
            return changed
        }

        func delete(_ profile: ServerProfile, _ now: Date) throws {
            try registry.deleteProfile(id: profile.id, tokenStore: InMemoryTokenStore(), snapshotCache: SnapshotCache(containerURL: container.url))
            try engine.recordDeletion(of: profile.id, now: now)
            try engine.push(now: now)
        }
    }

    /// The server list as iCloud holds it.
    private func entries(_ cloud: InMemoryCloudKeyValueStore) throws -> [[String: Any]] {
        let data = try #require(cloud.data(forKey: "profiles.v1"))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
    }

    private func renamed(_ profile: ServerProfile, _ name: String, url: String? = nil) -> ServerProfile {
        makeProfile(id: profile.id, name: name, baseURL: url.flatMap(URL.init(string:)) ?? profile.baseURL)
    }

    // MARK: - Merging

    @Test func mergeKeepsNewerEditPerProfile() {
        let (a, b, c) = (makeProfile(name: "A"), makeProfile(name: "B"), makeProfile(name: "C"))
        let (newA, newB) = (renamed(a, "A2"), renamed(b, "B2"))
        let result = ProfileSyncMerger.merge(
            local: [synced(newA, 10), synced(b, 1)], remote: [synced(a, 5), synced(newB, 20), synced(c, 3)], now: at(30)
        )
        #expect(Set(result.merged.map(\.profile)) == [newA, newB, c])
        #expect(result.localChanged && result.remoteChanged)

        let same = ProfileSyncMerger.merge(local: result.merged, remote: result.merged.reversed(), now: at(31))
        #expect(!same.localChanged && !same.remoteChanged)
        #expect(same.merged == result.merged, "the order doesn't depend on the side")
    }

    @Test func mergeDeletionBeatsOlderEditAndLosesToNewerEdit() {
        let a = makeProfile(name: "A")
        let deleted = synced(a, 1, deleted: 10)
        for (edit, wins) in [(synced(a, 5), false), (synced(a, 10), true), (synced(a, 15), true)] {
            for (local, remote) in [(edit, deleted), (deleted, edit)] {
                let merged = ProfileSyncMerger.merge(local: [local], remote: [remote], now: at(20)).merged
                #expect(merged == [wins ? edit : deleted])
            }
        }
    }

    @Test func mergeDropsTombstonesAfter30Days() {
        let a = makeProfile()
        let tombstone = synced(a, 0, deleted: 0)
        let day: TimeInterval = 86400
        #expect(ProfileSyncMerger.merge(local: [], remote: [tombstone], now: at(29 * day)).merged == [tombstone])
        let late = ProfileSyncMerger.merge(local: [synced(a, -5)], remote: [tombstone], now: at(30 * day))
        #expect(late.merged.isEmpty, "it still ends the older server")
        #expect(late.localChanged && late.remoteChanged)
    }

    // MARK: - Devices

    // MARK: - Clocks

    @Test func aDeletionCountsFromTheTimeItWasFirstSeen() throws {
        let a = makeProfile(name: "A")
        let old = synced(a, -90 * 86400, deleted: -90 * 86400)
        #expect(ProfileSyncMerger.merge(local: [], remote: [old], now: at(0)).merged.isEmpty)
        #expect(ProfileSyncMerger.merge(local: [], remote: [old], now: at(0), firstSeen: [a.id: at(-29 * 86400)]).merged == [old])
        #expect(ProfileSyncMerger.merge(local: [], remote: [old], now: at(0), firstSeen: [a.id: at(-31 * 86400)]).merged.isEmpty)
    }

    /// The device that deletes has a clock that is years behind.
    @Test func aDeletionByAWrongClockReachesTheOthersAndGoesAfterAMonth() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let (one, two) = (try Device(cloud), try Device(cloud))
        defer { one.container.cleanup(); two.container.cleanup() }
        let years = -9 * 365 * 86400.0
        let a = makeProfile(name: "A")
        let aged = ServerProfile(
            id: a.id, name: "A", baseURL: a.baseURL, authStyle: .postBody, allowInsecureHTTP: false, createdAt: at(years - 10)
        )
        try one.registry.upsert(aged, activate: true)
        try one.sync(at(years))
        try two.sync(at(0))
        #expect(two.names == ["A"])
        try one.delete(aged, at(years + 5))

        try two.sync(at(10))
        #expect(two.names == [])
        func stored() -> Data? { cloud.data(forKey: "profiles.v1") }
        #expect(try entries(cloud).count == 1, "for the other devices")
        let copy = stored()
        // Neither side undoes what the other writes: that would never end.
        try one.sync(at(years + 9))
        try two.sync(at(20))
        #expect(stored() == copy)
        try two.sync(at(29 * 86400))
        #expect(stored() == copy)
        try two.sync(at(31 * 86400))
        #expect(stored() == Data("[]".utf8))
        // A device that saw it later still knows it, but doesn't bring it back.
        let three = try Device(cloud)
        defer { three.container.cleanup() }
        cloud.set(copy, forKey: "profiles.v1")
        try three.sync(at(25 * 86400))
        try two.sync(at(32 * 86400))
        #expect(stored() == Data("[]".utf8))
        try three.sync(at(33 * 86400))
        #expect(stored() == Data("[]".utf8))
    }

    // MARK: - Account

    @Test func nothingMovesWithAnotherAccount() throws {
        for (identity, error) in [(Data("b".utf8), ProfileSyncError.accountChanged), (nil, .accountUnknown)] {
            let cloud = InMemoryCloudKeyValueStore()
            let account = InMemoryCloudAccount(Data("a".utf8))
            let device = try Device(cloud, account: account)
            defer { device.container.cleanup() }
            try device.registry.upsert(makeProfile(name: "A"), activate: true)
            try device.sync(at(0))
            let other = try Device(cloud)
            defer { other.container.cleanup() }
            try other.registry.upsert(makeProfile(name: "Theirs"), activate: true)
            try other.sync(at(1))
            let copy = cloud.data(forKey: "profiles.v1")

            account.identity = identity
            #expect(device.engine.accountState == (identity == nil ? .unknown : .other))
            #expect(throws: error) { try device.engine.pull(now: at(2)) }
            try device.registry.upsert(makeProfile(name: "New"), activate: true)
            #expect(throws: error) { try device.engine.push(now: at(3)) }
            #expect(throws: error) { try device.engine.removeCloudCopy() }
            #expect(cloud.data(forKey: "profiles.v1") == copy)
            #expect(device.names == ["A", "New"])
            account.identity = Data("a".utf8)
            try device.sync(at(4))
            #expect(device.names == ["A", "New", "Theirs"])
        }
    }

    /// Without iCloud Drive there is no identity. Unknown from the start is no change; one that appears later could be
    /// anybody's.
    @Test func anAccountThatWasNeverKnownCounts() throws {
        let account = InMemoryCloudAccount(nil)
        let device = try Device(InMemoryCloudKeyValueStore(), account: account)
        defer { device.container.cleanup() }
        try device.sync(at(0))
        account.identity = Data("a".utf8)
        #expect(device.engine.accountState == .unknown)
        #expect(throws: ProfileSyncError.accountUnknown) { try device.engine.push(now: at(1)) }
        try device.registry.setCloudSync(true, account: account.identity)
        try device.sync(at(2))
        try device.registry.setCloudSync(false)
        #expect(device.registry.load().cloudAccount == account.identity, "removing the copy needs it")
    }

    // MARK: - Two devices

    /// Its token has no address yet: it would go to the new one.
    @Test func anAddressIsNotTakenOverForATokenOfUnknownOrigin() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let (one, two) = (try Device(cloud), try Device(cloud))
        defer { one.container.cleanup(); two.container.cleanup() }
        let a = makeProfile(name: "A")
        try one.registry.upsert(a, activate: true)
        try one.sync(at(0))
        try two.sync(at(1))
        let moved = renamed(a, "A2", url: "https://new.example.com")
        try one.registry.upsert(moved, activate: true)
        try one.sync(at(5))
        let copy = cloud.data(forKey: "profiles.v1")

        #expect(try !two.engine.pull(now: at(6), keepingAddressOf: [a.id]))
        try two.engine.push(now: at(6))
        #expect(two.registry.load().profiles == [a])
        #expect(cloud.data(forKey: "profiles.v1") == copy)
        try two.sync(at(7))
        #expect(two.registry.load().profiles == [moved])
        #expect(two.engine.changeDate(of: a.id) == at(5))

        // Another name is no other address.
        try one.registry.upsert(renamed(moved, "A3", url: moved.baseURL.absoluteString), activate: true)
        try one.sync(at(8))
        try two.engine.pull(now: at(9), keepingAddressOf: [a.id])
        #expect(two.names == ["A3"])
    }

    @Test func pullAddsRemoteProfileWithoutActivatingIt() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let (one, two) = (try Device(cloud), try Device(cloud))
        defer { one.container.cleanup(); two.container.cleanup() }
        let (a, b) = (makeProfile(name: "A"), makeProfile(name: "B"))
        try one.registry.upsert(a, activate: true)
        try one.sync(at(0))
        try two.registry.upsert(b, activate: true)
        #expect(try two.sync(at(1)))
        #expect(two.registry.load().profiles == [b, a])
        #expect(two.registry.load().activeProfileID == b.id)
        #expect(try !two.sync(at(2)), "nothing new")

        let empty = try Device(cloud)
        defer { empty.container.cleanup() }
        try empty.registry.setDemoMode(true)
        #expect(try empty.engine.pull(now: at(3)))
        #expect(empty.registry.load().activeProfileID == nil && empty.registry.load().isDemoMode)
    }

    @Test func editsAndDeletionsReachTheOtherDevice() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let (one, two) = (try Device(cloud), try Device(cloud))
        defer { one.container.cleanup(); two.container.cleanup() }
        let (a, b) = (makeProfile(name: "A"), makeProfile(name: "B"))
        for profile in [a, b] { try one.registry.upsert(profile, activate: true) }
        try one.sync(at(0))
        try two.sync(at(1))
        try two.registry.upsert(renamed(a, "A2"), activate: false)
        try two.engine.push(now: at(10))
        #expect(try one.sync(at(11)))
        #expect(one.names == ["A2", "B"])

        try one.preferences.save(SitePreferences(favourites: [1]), profileID: b.id)
        try one.engine.push(now: at(12))
        try one.delete(b, at(20))
        #expect(cloud.data(forKey: ProfileSyncEngine.preferencesKey(b.id)) == nil)
        let stored = String(decoding: try #require(cloud.data(forKey: "profiles.v1")), as: UTF8.self)
        #expect(!stored.contains("\"B\""), "of a deleted server only the ID stays")
        #expect(try two.sync(at(21)))
        #expect(two.names == ["A2"])
        #expect(try !one.sync(at(22)))
        #expect(one.names == ["A2"])
    }

    /// A clock that is behind must not lose what the user did last.
    @Test func anEditCountsAsNewerThanWhatItChanged() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let (ahead, behind) = (try Device(cloud), try Device(cloud))
        defer { ahead.container.cleanup(); behind.container.cleanup() }
        let a = makeProfile(name: "A")
        try ahead.registry.upsert(a, activate: true)
        try ahead.sync(at(0))
        try ahead.registry.upsert(renamed(a, "A2"), activate: true)
        try ahead.sync(at(5000))
        try behind.sync(at(10))
        try behind.registry.upsert(renamed(a, "A3"), activate: true)
        try behind.sync(at(11))
        #expect(behind.names == ["A3"])
        try ahead.sync(at(5001))
        #expect(ahead.names == ["A3"])
        try behind.delete(a, at(12))
        try ahead.sync(at(5002))
        #expect(ahead.names.isEmpty)
    }

    @Test func anEmptyDeviceNeverWipesTheCloud() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let (one, empty) = (try Device(cloud), try Device(cloud))
        defer { one.container.cleanup(); empty.container.cleanup() }
        try one.registry.upsert(makeProfile(name: "A"), activate: true)
        try one.sync(at(0))
        let before = cloud.data(forKey: "profiles.v1")
        try empty.engine.push(now: at(1))
        #expect(cloud.data(forKey: "profiles.v1") == before)
        // An unreadable server list isn't an empty one that was meant: sync is off with it.
        try Data("broken".utf8).write(to: one.container.url.appendingPathComponent("profiles.json"))
        try one.sync(at(2))
        #expect(cloud.data(forKey: "profiles.v1") == before)
    }

    @Test func nothingLeavesTheDeviceWhileSyncIsOff() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let device = try Device(cloud, isSyncing: false)
        defer { device.container.cleanup() }
        let a = makeProfile(name: "A")
        try device.registry.upsert(a, activate: true)
        #expect(try !device.sync(at(0)))
        try device.engine.recordDeletion(of: a.id, now: at(1))
        #expect(cloud.keys.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: device.container.url.appendingPathComponent("sync-meta.json").path))
    }

    /// While sync is off, deleting a server is about this device only.
    @Test func turningSyncOnAgainMergesWhatHappenedMeanwhile() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let (one, two) = (try Device(cloud), try Device(cloud))
        defer { one.container.cleanup(); two.container.cleanup() }
        let (a, b) = (makeProfile(name: "A"), makeProfile(name: "B"))
        for profile in [a, b] { try one.registry.upsert(profile, activate: true) }
        try one.sync(at(0))
        try two.sync(at(1))

        try two.registry.setCloudSync(false)
        try two.registry.upsert(renamed(a, "early"), activate: true)
        try two.engine.push(now: at(10))
        try two.delete(b, at(11))
        try one.registry.upsert(renamed(a, "late"), activate: true)
        try one.sync(at(20))
        #expect(one.names == ["late", "B"])

        try two.registry.setCloudSync(true)
        try two.sync(at(30))
        #expect(two.names == ["late", "B"])
        #expect(try !one.sync(at(31)))
    }

    /// After a restored backup both devices have the same servers, and neither knows when they were edited.
    @Test func anUnknownEditTimeLosesToAKnownOne() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let (one, two) = (try Device(cloud), try Device(cloud))
        defer { one.container.cleanup(); two.container.cleanup() }
        let a = makeProfile(name: "A")
        try one.registry.upsert(a, activate: true)
        try one.sync(at(0))
        try one.registry.upsert(renamed(a, "A2"), activate: true)
        try one.sync(at(1))
        try two.registry.upsert(a, activate: true)
        try two.preferences.save(SitePreferences(favourites: [1]), profileID: a.id)
        try two.sync(at(100))
        #expect(two.names == ["A2"])
    }

    @Test func theSameAddressWithTwoIDsStaysTwoServers() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let (one, two) = (try Device(cloud), try Device(cloud))
        defer { one.container.cleanup(); two.container.cleanup() }
        try one.registry.upsert(makeProfile(name: "A"), activate: true)
        try two.registry.upsert(makeProfile(name: "A"), activate: true)
        try one.sync(at(0))
        try two.sync(at(1))
        #expect(two.names == ["A", "A"])
    }

    // MARK: - Preferences

    @Test func preferencesFollowTheLastWriterAndKeepUnknownSites() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let (one, two) = (try Device(cloud), try Device(cloud))
        defer { one.container.cleanup(); two.container.cleanup() }
        let a = makeProfile()
        try one.registry.upsert(a, activate: true)
        try one.preferences.save(SitePreferences(favourites: [1, 999]), profileID: a.id)
        try one.sync(at(0))
        try two.sync(at(1))
        #expect(two.preferences.load(profileID: a.id).favourites == [1, 999])

        try two.preferences.save(SitePreferences(favourites: [2, 999], sort: .name), profileID: a.id)
        try two.engine.push(now: at(10))
        #expect(try one.sync(at(11)))
        #expect(one.preferences.load(profileID: a.id) == SitePreferences(favourites: [2, 999], sort: .name))
        #expect(try !one.sync(at(12)))
    }

    @Test func damagedOrUnreadablePreferencesNeverReplaceGoodOnes() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let device = try Device(cloud)
        defer { device.container.cleanup() }
        let a = makeProfile()
        try device.registry.upsert(a, activate: true)
        let good = SitePreferences(favourites: [7])
        try device.preferences.save(good, profileID: a.id)
        try device.sync(at(0))
        let key = ProfileSyncEngine.preferencesKey(a.id)
        let before = cloud.data(forKey: key)
        let file = device.container.url.appendingPathComponent("site-prefs-\(a.id.uuidString).json")

        // A folder in its place can't be read as a file.
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        try device.sync(at(1))
        #expect(cloud.data(forKey: key) == before)
        try FileManager.default.removeItem(at: file)

        try Data("broken".utf8).write(to: file)
        #expect(try device.sync(at(2)))
        #expect(cloud.data(forKey: key) == before)
        #expect(device.preferences.load(profileID: a.id) == good, "the copy in iCloud comes back")
    }

    /// Nobody chose to remove a group that can't be read: the list without it gives way to the one in iCloud.
    @Test(arguments: [true, false], [true, false])
    func aShortenedListLosesToTheCopyInTheCloud(isOpenedBefore: Bool, isPushedFirst: Bool) throws {
        let cloud = InMemoryCloudKeyValueStore()
        let device = try Device(cloud)
        defer { device.container.cleanup() }
        let a = makeProfile()
        let key = ProfileSyncEngine.preferencesKey(a.id)
        try device.registry.upsert(a, activate: true)
        let clients = SiteGroup(name: "Clients", siteIDs: [1])
        let old = SitePreferences(favourites: [7], groups: [clients])
        try device.preferences.save(old, profileID: a.id)
        try device.sync(at(0))
        let first = cloud.data(forKey: key)
        let good = SitePreferences(favourites: [7, 8], groups: [clients, SiteGroup(name: "Partners", siteIDs: [2])])
        try device.preferences.save(good, profileID: a.id)
        try device.sync(at(1))
        let before = cloud.data(forKey: key)
        #expect(before != first)
        func damage() throws {
            let file = device.container.url.appendingPathComponent("site-prefs-\(a.id.uuidString).json")
            try Data(#"{"favourites":[7,8],"groups":[{"id":"no-uuid"}]}"#.utf8).write(to: file)
            if isOpenedBefore {
                // As the app does when it starts.
                #expect(device.preferences.open(profileID: a.id) == .repaired(SitePreferences(favourites: [7, 8])))
            }
            if isPushedFirst { try device.engine.push(now: at(2)) }
        }
        try damage()
        #expect(try device.sync(at(3)))
        #expect(device.preferences.load(profileID: a.id) == good)
        #expect(cloud.data(forKey: key) == before)

        // iCloud doesn't have the last change yet: this device still knows it.
        cloud.set(first, forKey: key)
        try damage()
        try device.sync(at(4))
        try device.sync(at(5))
        #expect(device.preferences.load(profileID: a.id) == good)
        #expect(cloud.data(forKey: key) == before)

        // What the user changes after that counts again.
        try damage()
        let chosen = SitePreferences(favourites: [9])
        try device.preferences.save(chosen, profileID: a.id)
        try device.sync(at(6))
        #expect(device.preferences.load(profileID: a.id) == chosen)
        #expect(cloud.data(forKey: key) != before)
    }

    /// Without a copy in iCloud the rest of the list is all there is.
    @Test func aShortenedListIsSentWhenTheCloudHasNone() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let (one, two) = (try Device(cloud), try Device(cloud))
        defer { one.container.cleanup(); two.container.cleanup() }
        let a = makeProfile()
        try one.registry.upsert(a, activate: true)
        try Data(#"{"favourites":[7],"groups":[null]}"#.utf8)
            .write(to: one.container.url.appendingPathComponent("site-prefs-\(a.id.uuidString).json"))
        _ = one.preferences.open(profileID: a.id)
        try one.sync(at(0))
        try two.sync(at(1))
        #expect(two.preferences.load(profileID: a.id) == SitePreferences(favourites: [7]))
    }

    // MARK: - What iCloud holds

    @Test func pushNeverWritesAToken() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let device = try Device(cloud)
        defer { device.container.cleanup() }
        let secret = "0123456789abcdef0123456789abcdef"
        let pasted = makeProfile(name: "Pasted", baseURL: URL(string: "https://a.example.com/index.php?token_auth=\(secret)#\(secret)")!)
        let password = makeProfile(name: "Password", baseURL: URL(string: "https://me:\(secret)@b.example.com/")!)
        for profile in [pasted, password] {
            try InMemoryTokenStore().save(token: secret, for: profile.id)
            try device.registry.upsert(profile, activate: true)
        }
        try device.sync(at(0))
        let stored = cloud.keys.compactMap { cloud.data(forKey: $0) }.map { String(decoding: $0, as: UTF8.self) }.joined()
        let hasSecret = stored.contains(secret)
        #expect(!hasSecret)
        #expect(stored.contains("Pasted") && !stored.contains("Password"), "an address with a password stays on the device")
        let meta = try String(contentsOf: device.container.url.appendingPathComponent("sync-meta.json"), encoding: .utf8)
        let metaHasSecret = meta.contains(secret)
        #expect(!metaHasSecret)
        #expect(try !device.sync(at(1)))
        #expect(device.registry.load().profiles == [pasted, password], "both keep working here")
    }

    @Test func aServerDeletedElsewhereLeavesNoPreferencesOrTokenDateBehind() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let (one, two) = (try Device(cloud), try Device(cloud))
        defer { one.container.cleanup(); two.container.cleanup() }
        let (gone, stays) = (makeProfile(name: "Gone"), makeProfile(name: "Stays"))
        for profile in [gone, stays] {
            try one.registry.upsert(profile, activate: true)
            try one.preferences.save(SitePreferences(favourites: [1]), profileID: profile.id)
        }
        try one.sync(at(0))
        try two.sync(at(1))
        for profile in [gone, stays] { _ = try two.engine.noteTokenDate(at(1), for: profile.id) }
        try one.delete(gone, at(5))
        try two.sync(at(6))
        #expect(two.names == ["Stays"])

        let data = try Data(contentsOf: two.container.url.appendingPathComponent("sync-meta.json"))
        let meta = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        for key in ["preferences", "tokenDates"] {
            #expect((meta[key] as? [String: Any]).map { Array($0.keys) } == [stays.id.uuidString], "\(key)")
        }
    }

    @Test func engineSurvivesCorruptCloudData() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let device = try Device(cloud)
        defer { device.container.cleanup() }
        let a = makeProfile(name: "A")
        try device.registry.upsert(a, activate: true)
        try device.preferences.save(SitePreferences(favourites: [1]), profileID: a.id)
        for bytes in ["", "{\"a\":", "{}", "[1,null]"] {
            cloud.set(Data(bytes.utf8), forKey: "profiles.v1")
            #expect(try !device.engine.pull(now: at(0)))
            #expect(device.registry.load().profiles == [a])
            try device.engine.push(now: at(1))
            let other = try Device(cloud)
            defer { other.container.cleanup() }
            try other.sync(at(2))
            #expect(other.registry.load().profiles == [a])
            #expect(other.preferences.load(profileID: a.id).favourites == [1])
        }
    }

    /// Written by a later version with, say, another way to sign in.
    @Test func preferencesThisVersionCannotReadStayInTheCloud() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let device = try Device(cloud)
        defer { device.container.cleanup() }
        let a = makeProfile(name: "A")
        try device.registry.upsert(a, activate: true)
        try device.preferences.save(SitePreferences(favourites: [1]), profileID: a.id)
        let key = ProfileSyncEngine.preferencesKey(a.id)
        for bytes in ["", "{\"a\":", #"{"preferences":{"favourites":"all"},"modifiedAt":1}"#] {
            cloud.set(Data(bytes.utf8), forKey: key)
            try device.sync(at(1))
            try device.preferences.save(SitePreferences(favourites: [1, 2]), profileID: a.id)
            try device.sync(at(2))
            #expect(cloud.data(forKey: key) == Data(bytes.utf8))
            #expect(device.preferences.load(profileID: a.id).favourites == [1, 2])
        }
        cloud.set(nil, forKey: key)
        try device.sync(at(3))
        #expect(cloud.data(forKey: key) != nil)
    }

    /// A newer version changed the server: this one keeps what it has and writes no second record.
    @Test func aServerHereThatANewerVersionChangedIsLeftAlone() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let device = try Device(cloud)
        defer { device.container.cleanup() }
        let (a, b) = (makeProfile(name: "A"), makeProfile(name: "B"))
        for profile in [a, b] { try device.registry.upsert(profile, activate: false) }
        try device.sync(at(0))
        var list = try entries(cloud)
        let original = list
        let index = try #require(list.firstIndex { (($0["profile"] as? [String: Any])?["id"] as? String) == a.id.uuidString })
        var changed = try #require(list[index]["profile"] as? [String: Any])
        changed["authStyle"] = "passkey"
        changed["id"] = a.id.uuidString.lowercased()
        list[index]["profile"] = changed
        cloud.set(try JSONSerialization.data(withJSONObject: list), forKey: "profiles.v1")

        try device.registry.upsert(renamed(a, "A2"), activate: false)
        try device.registry.upsert(renamed(b, "B2"), activate: false)
        try device.sync(at(5))
        try device.sync(at(6))
        #expect(device.names == ["A2", "B2"])
        #expect(try entries(cloud).count == 2)
        #expect(try entries(cloud).contains { ($0["profile"] as? [String: Any])?["authStyle"] as? String == "passkey" })
        #expect(device.engine.cloudPlace(of: a.id) == .newerVersion)
        #expect(device.engine.cloudPlace(of: b.id) == .known)
        try device.delete(a, at(7))
        #expect(try entries(cloud).count == 2)
        #expect(try device.engine.deletionState(of: a.id) == .local)
        try device.registry.finishRemoval(of: a.id)
        // This version can read it again: it was only deleted here.
        cloud.set(try JSONSerialization.data(withJSONObject: original), forKey: "profiles.v1")
        try device.sync(at(8))
        #expect(device.names.contains("A"))
    }

    @Test func aServerThisVersionCannotReadStaysInTheCloud() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let device = try Device(cloud)
        defer { device.container.cleanup() }
        cloud.set(Data(#"[{"profile":{"id":"\#(UUID().uuidString)","authStyle":"future"},"modifiedAt":1}]"#.utf8), forKey: "profiles.v1")
        try device.registry.upsert(makeProfile(name: "A"), activate: true)
        try device.sync(at(0))
        let stored = try #require(cloud.data(forKey: "profiles.v1"))
        let list = try #require(try JSONSerialization.jsonObject(with: stored) as? [[String: Any]])
        #expect(list.count == 2)
        #expect(list.contains { ($0["profile"] as? [String: Any])?["authStyle"] as? String == "future" })
    }

    @Test func aDamagedMetaFileCostsNoServer() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let device = try Device(cloud)
        defer { device.container.cleanup() }
        try device.registry.upsert(makeProfile(name: "A"), activate: true)
        try device.sync(at(0))
        let meta = device.container.url.appendingPathComponent("sync-meta.json")
        try Data("broken".utf8).write(to: meta)
        try device.sync(at(1))
        #expect(device.names == ["A"])
        // One that can't be read now stops the pass before anything is written.
        try FileManager.default.removeItem(at: meta)
        try FileManager.default.createDirectory(at: meta, withIntermediateDirectories: true)
        #expect(throws: (any Error).self) { try device.engine.push(now: at(2)) }
        #expect(throws: (any Error).self) { try device.engine.pull(now: at(2)) }
    }

    @Test func tooMuchForICloudIsRefused() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let device = try Device(cloud)
        defer { device.container.cleanup() }
        let a = makeProfile(name: "A")
        try device.registry.upsert(a, activate: true)
        try device.sync(at(0))
        let before = cloud.keys.map { cloud.data(forKey: $0) }
        try device.preferences.save(SitePreferences(groups: [SiteGroup(name: String(repeating: "x", count: ProfileSyncEngine.sizeLimit))]), profileID: a.id)
        #expect(throws: ProfileSyncError.tooLarge) { try device.engine.push(now: at(1)) }
        #expect(cloud.keys.map { cloud.data(forKey: $0) } == before)
    }

    @Test func removingTheCloudCopyKeepsTheServersOnEveryDevice() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let (one, two) = (try Device(cloud), try Device(cloud))
        defer { one.container.cleanup(); two.container.cleanup() }
        let a = makeProfile(name: "A")
        try one.registry.upsert(a, activate: true)
        try one.preferences.save(SitePreferences(favourites: [1]), profileID: a.id)
        #expect(!one.engine.hasCloudCopy)
        try one.sync(at(0))
        try two.sync(at(1))
        #expect(one.engine.hasCloudCopy && two.engine.hasCloudCopy)
        try one.registry.setCloudSync(false)
        try one.engine.removeCloudCopy()
        #expect(cloud.keys.isEmpty)
        #expect(!one.engine.hasCloudCopy)
        #expect(try !two.engine.pull(now: at(2)))
        #expect(one.names == ["A"] && two.names == ["A"])
    }

    // MARK: - Files and tokens

    /// The synced token may go only when every other device will hear of the deletion.
    @Test func aDeletionIsSettledWhenItsRecordWins() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let (one, two) = (try Device(cloud), try Device(cloud))
        defer { one.container.cleanup(); two.container.cleanup() }
        let a = makeProfile(name: "A")
        try one.registry.upsert(a, activate: true)
        try one.sync(Date().addingTimeInterval(-60))
        try one.sync(Date().addingTimeInterval(-55), isAnnounced: true)
        try two.sync(Date().addingTimeInterval(-50), isAnnounced: true)

        // The list was saved, and nothing else.
        func deleteOnly(_ device: Device) throws {
            try device.registry.deleteProfile(id: a.id, tokenStore: InMemoryTokenStore(), snapshotCache: SnapshotCache(containerURL: device.container.url))
        }
        try deleteOnly(one)
        #expect(one.registry.load().removedWhileSyncing[a.id] != nil)
        #expect(try one.engine.deletionState(of: a.id) == .open)
        // The next exchange makes up for it.
        try one.engine.pull(now: Date())
        #expect(one.names == [])
        #expect(try one.engine.deletionState(of: a.id) == .open, "it is recorded, but iCloud still has the server")
        try one.engine.push(now: Date())
        #expect(try one.engine.deletionState(of: a.id) == .settled)
        try two.sync(Date())
        #expect(two.names == [])
        #expect(try two.engine.deletionState(of: a.id) == .settled)

        // An edit elsewhere after the deletion wins: the server comes back, and nothing is left to remove.
        try two.registry.upsert(renamed(a, "Back"), activate: true)
        try two.sync(Date().addingTimeInterval(30))
        #expect(try one.engine.deletionState(of: a.id) == .open)
        try one.sync(Date().addingTimeInterval(31))
        #expect(one.names == ["Back"])
        #expect(one.registry.load().removedProfileIDs == [] && one.registry.load().removedWhileSyncing == [:])

        // Deleted while sync is off: never anybody else's business.
        try one.registry.setCloudSync(false)
        try deleteOnly(one)
        #expect(one.registry.load().removedProfileIDs == [a.id] && one.registry.load().removedWhileSyncing == [:])
        try one.registry.setCloudSync(true)
        try one.sync(Date().addingTimeInterval(40))
        #expect(one.names == ["Back"])
    }

    /// The deletion is recorded, but iCloud takes nothing now.
    @Test func aDeletionThatDidNotGoOutIsOpen() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let device = try Device(cloud)
        defer { device.container.cleanup() }
        let (a, big) = (makeProfile(name: "A"), makeProfile(name: "Big"))
        for profile in [a, big] { try device.registry.upsert(profile, activate: true) }
        try device.sync(at(0))
        try device.sync(at(0), isAnnounced: true)
        try device.preferences.save(SitePreferences(groups: [SiteGroup(name: String(repeating: "x", count: ProfileSyncEngine.sizeLimit))]), profileID: big.id)
        #expect(throws: ProfileSyncError.tooLarge) { try device.delete(a, at(1)) }
        #expect(try device.engine.deletionState(of: a.id, now: at(1)) == .open)
        try device.preferences.save(SitePreferences(), profileID: big.id)
        try device.engine.push(now: at(2))
        #expect(try device.engine.deletionState(of: a.id, now: at(2)) == .settled)
    }

    /// The rest of the removal failed for longer than a deletion is kept.
    @Test func anExpiredDeletionIsSettledOnceICloudWasAsked() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let device = try Device(cloud)
        defer { device.container.cleanup() }
        let a = makeProfile(name: "A")
        let now = Date()
        func days(_ days: Double) -> Date { now.addingTimeInterval(days * 86400) }
        try device.registry.upsert(a, activate: true)
        try device.sync(days(-1))
        let live = cloud.data(forKey: "profiles.v1")
        try device.registry.deleteProfile(id: a.id, tokenStore: InMemoryTokenStore(), snapshotCache: SnapshotCache(containerURL: device.container.url))
        // iCloud has nothing, but this device hasn't exchanged anything since either.
        cloud.set(nil, forKey: "profiles.v1")
        #expect(try device.engine.deletionState(of: a.id, now: days(31)) == .open)
        cloud.set(live, forKey: "profiles.v1")
        try device.sync(days(0))
        try device.sync(days(31))
        #expect(try entries(cloud).isEmpty)
        #expect(try device.engine.deletionState(of: a.id, now: days(31)) == .settled)
        #expect(try device.engine.deletionState(of: UUID(), now: days(31)) == .open, "nobody deleted that one")
        // It is still there for somebody.
        cloud.set(live, forKey: "profiles.v1")
        #expect(try device.engine.deletionState(of: a.id, now: days(31)) == .open)
    }

    // MARK: - Deletions while iCloud has delivered nothing

    private let day: TimeInterval = 86400

    /// A server that was synced long ago, on a device whose iCloud data is not there now; then it is deleted.
    private func deletedWithoutData() throws -> (device: Device, cloud: InMemoryCloudKeyValueStore, server: ServerProfile) {
        let cloud = InMemoryCloudKeyValueStore()
        let device = try Device(cloud)
        let a = makeProfile(name: "A")
        try device.registry.upsert(a, activate: true)
        try device.sync(at(-5 * day))
        try device.sync(at(-4 * day), isAnnounced: true)
        cloud.set(nil, forKey: "profiles.v1")
        try device.sync(at(0))
        try device.delete(a, at(1))
        return (device, cloud, a)
    }

    private func state(_ device: Device, _ profile: ServerProfile, _ now: Date) throws -> ProfileSyncEngine.DeletionState {
        try device.engine.deletionState(of: profile.id, now: now)
    }

    @Test func aDeletionStaysOpenUntilICloudHasDelivered() throws {
        let (device, cloud, a) = try deletedWithoutData()
        defer { device.container.cleanup() }
        #expect(try state(device, a, at(1)) == .open)
        // What is in the store now came from this device.
        #expect(try !entries(cloud).isEmpty)
        try device.sync(at(2))
        try device.sync(at(0.9 * day))
        #expect(try state(device, a, at(0.9 * day)) == .open)

        // Then the data arrives, with a later edit.
        let edited = [synced(renamed(a, "Edited"), 5)]
        cloud.set(try JSONEncoder().encode(edited), forKey: "profiles.v1")
        #expect(try state(device, a, at(2 * day)) == .open)
        try device.sync(at(2 * day), isAnnounced: true)
        #expect(device.names == ["Edited"])
        #expect(device.registry.load().removedProfileIDs == [])
    }

    @Test func aDeletionIsSettledByWhatICloudDeliversOrADayLater() throws {
        for isAnnounced in [true, false] {
            let (device, cloud, a) = try deletedWithoutData()
            defer { device.container.cleanup() }
            // Still in iCloud, unchanged: the deletion has to go there first.
            if isAnnounced { cloud.set(try JSONEncoder().encode([synced(a, -5 * day)]), forKey: "profiles.v1") }
            let later = isAnnounced ? at(60) : at(day + 60)
            try device.engine.pull(now: later, isAnnounced: isAnnounced)
            #expect(try state(device, a, later) == (isAnnounced ? .open : .settled))
            try device.engine.push(now: later)
            #expect(try state(device, a, later) == .settled)
        }
    }

    /// iCloud says that it has nothing for this app.
    @Test func aDeletionIsSettledWhenICloudHasDeliveredNoList() throws {
        let (device, cloud, a) = try deletedWithoutData()
        defer { device.container.cleanup() }
        cloud.set(nil, forKey: "profiles.v1")
        try device.sync(at(60), isAnnounced: true)
        #expect(try state(device, a, at(60)) == .settled)
    }

    /// Not even another deletion takes this device's own list for iCloud's.
    @Test func theListThisDeviceSentProvesNothing() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let device = try Device(cloud)
        defer { device.container.cleanup() }
        let (a, b) = (makeProfile(name: "A"), makeProfile(name: "B"))
        for profile in [a, b] { try device.registry.upsert(profile, activate: true) }
        try device.sync(at(0))
        try device.delete(a, at(1))
        try device.sync(at(2))
        try device.delete(b, at(3))
        for profile in [a, b] { #expect(try state(device, profile, at(3)) == .open) }

        // Nor after the notes are damaged, or sync was off for a while.
        try Data("broken".utf8).write(to: device.container.url.appendingPathComponent("sync-meta.json"))
        try device.sync(at(4))
        #expect(try state(device, a, at(4)) == .open)
        try device.registry.setCloudSync(false)
        try device.registry.setCloudSync(true, account: InMemoryCloudAccount().identity, now: at(3 * day))
        try device.sync(at(3 * day))
        #expect(try state(device, a, at(3 * day)) == .open)
        try device.sync(at(4 * day))
        for profile in [a, b] { #expect(try state(device, profile, at(4 * day)) == .settled) }
    }

    @Test func aListWithoutTheServerSettlesAfterThePush() throws {
        let cloud = InMemoryCloudKeyValueStore()
        cloud.set(Data("[]".utf8), forKey: "profiles.v1")
        let device = try Device(cloud)
        defer { device.container.cleanup() }
        let a = makeProfile(name: "A")
        try device.registry.upsert(a, activate: true)
        try device.engine.pull(now: at(0), isAnnounced: true)
        try device.registry.deleteProfile(id: a.id, tokenStore: InMemoryTokenStore(), snapshotCache: SnapshotCache(containerURL: device.container.url))
        try device.engine.recordDeletion(of: a.id, now: at(1))
        #expect(try state(device, a, at(1)) == .open, "not sent yet")
        try device.engine.push(now: at(1))
        #expect(try state(device, a, at(1)) == .settled)
    }

    /// The clock was ahead when the wait began, and is right again.
    @Test func aClockPutBackDoesNotProlongTheWait() throws {
        for hasOwnList in [true, false] {
            let (device, cloud, a) = try deletedWithoutData()
            defer { device.container.cleanup() }
            let back = at(-100 * day)
            if !hasOwnList { cloud.set(nil, forKey: "profiles.v1") }
            try device.engine.pull(now: back)
            #expect(try state(device, a, back) == .open)
            #expect(device.registry.load().cloudListMissingSince == back)
            try device.sync(back.addingTimeInterval(day))
            #expect(device.registry.load().cloudListMissingSince.map { $0 <= back } ?? true)
        }
    }

    /// The list that is there may still be the one of the account before.
    @Test func turningSyncOnWithAnotherAccountStartsTheWait() throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        let registry = ProfileRegistry(containerURL: container.url)
        let (one, two) = (Data("one".utf8), Data("two".utf8))
        func turnOn(_ account: Data?, _ now: Date) throws -> Date? {
            try registry.setCloudSync(false)
            return try registry.setCloudSync(true, account: account, now: now).cloudListMissingSince
        }
        #expect(try turnOn(nil, at(0)) == at(0))
        try registry.noteCloudList(isThere: true, isAnnounced: true, now: at(1))
        #expect(registry.load().cloudListMissingSince == nil)
        #expect(try turnOn(one, at(2)) == at(2), "there was none")
        try registry.noteCloudList(isThere: true, isAnnounced: true, now: at(3))
        #expect(try turnOn(one, at(4)) == nil, "the same one")
        #expect(try turnOn(two, at(5)) == at(5))
    }

    @Test func dataThatIsNoListProvesNothing() throws {
        let (device, cloud, a) = try deletedWithoutData()
        defer { device.container.cleanup() }
        let b = makeProfile(name: "B")
        try device.sync(at(60), isAnnounced: true)
        try device.registry.upsert(b, activate: true)
        try device.sync(at(61))
        cloud.set(Data("broken".utf8), forKey: "profiles.v1")
        try device.delete(b, at(62))
        #expect(try state(device, b, at(62)) == .open)
        #expect(try state(device, a, at(62 + day)) == .settled)
    }

    /// The same for a deletion whose record is gone after 30 days.
    @Test func anExpiredDeletionWaitsForICloudToo() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let device = try Device(cloud)
        defer { device.container.cleanup() }
        let a = makeProfile(name: "A")
        let now = Date()
        func days(_ days: Double) -> Date { now.addingTimeInterval(days * day) }
        try device.registry.upsert(a, activate: true)
        try device.sync(days(-2))
        try device.sync(days(-1), isAnnounced: true)
        try device.registry.deleteProfile(id: a.id, tokenStore: InMemoryTokenStore(), snapshotCache: SnapshotCache(containerURL: device.container.url))
        cloud.set(nil, forKey: "profiles.v1")
        try device.sync(days(40))
        #expect(try state(device, a, days(40)) == .open)
        try device.sync(days(40.5))
        #expect(try state(device, a, days(40.5)) == .open)
        try device.sync(days(41))
        #expect(try state(device, a, days(41)) == .settled)
    }

    /// What is known of each server's place in iCloud.
    @Test func eachServerKnowsWhetherItWasEverInTheCloud() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let device = try Device(cloud, isSyncing: false)
        defer { device.container.cleanup() }
        let (a, b) = (makeProfile(name: "A"), makeProfile(name: "B"))
        try device.registry.upsert(a, activate: true)
        #expect(device.engine.cloudPlace(of: a.id) == .none)
        try device.registry.setCloudSync(true)
        try device.sync(at(0))
        #expect(device.engine.cloudPlace(of: a.id) == .known)
        try device.registry.setCloudSync(false)
        try device.registry.upsert(b, activate: true)
        try device.engine.push(now: at(1))
        #expect(device.engine.cloudPlace(of: a.id) == .known)
        #expect(device.engine.cloudPlace(of: b.id) == .none)
        try device.engine.removeCloudCopy()
        #expect(device.engine.cloudPlace(of: a.id) == .none)
    }

    @Test func aRemovalIsOpenUntilItIsFinished() throws {
        let cloud = InMemoryCloudKeyValueStore()
        let (one, two) = (try Device(cloud), try Device(cloud))
        defer { one.container.cleanup(); two.container.cleanup() }
        let (a, b) = (makeProfile(name: "A"), makeProfile(name: "B"))
        for profile in [a, b] { try one.registry.upsert(profile, activate: true) }
        try one.sync(at(0))
        try two.sync(at(1))
        try one.delete(a, at(2))
        #expect(one.registry.load().removedProfileIDs == [a.id])
        // The app is closed right after the list was saved.
        try two.engine.pull(now: at(3))
        #expect(two.registry.load().removedProfileIDs == [a.id])
        #expect(try two.registry.finishRemoval(of: a.id).removedProfileIDs == [])
        // Added again before that: nothing to remove.
        try one.registry.upsert(a, activate: true)
        #expect(one.registry.load().removedProfileIDs == [])
    }

    @Test func registryStateWrittenBy10DecodesWithSyncOff() throws {
        let id = UUID()
        let json = """
        {"profiles":[{"id":"\(id.uuidString)","name":"Old","baseURL":"https://old.example.com","authStyle":"postBody",\
        "allowInsecureHTTP":false,"createdAt":700000000}],"activeProfileID":"\(id.uuidString)","isDemoMode":false,"defaultWidgetPeriod":"day"}
        """
        let state = try JSONDecoder().decode(ProfileRegistryState.self, from: Data(json.utf8))
        #expect(!state.isCloudSyncEnabled)
        #expect(state.profiles.map(\.name) == ["Old"])
    }

    @Test func aTokenDateIsNotedOnce() throws {
        let device = try Device(InMemoryCloudKeyValueStore())
        defer { device.container.cleanup() }
        let id = UUID()
        #expect(try !device.engine.noteTokenDate(nil, for: id))
        #expect(try device.engine.noteTokenDate(at(1), for: id))
        #expect(try !device.engine.noteTokenDate(at(1), for: id))
        #expect(try device.engine.noteTokenDate(at(2), for: id))
    }

    @Test func serverOriginsCompareSchemeHostAndPort() throws {
        func origin(_ text: String) throws -> String { try #require(URL(string: text)).serverOrigin }
        #expect(try origin("https://A.example.com/matomo") == origin("https://a.example.com:443/"))
        #expect(try origin("http://a.example.com") == origin("http://a.example.com:80"))
        #expect(try origin("https://a.example.com") != origin("http://a.example.com"))
        #expect(try origin("https://a.example.com") != origin("https://a.example.com:8443"))
        #expect(try !origin("https://me:secret@a.example.com").contains("secret"))
    }
}
