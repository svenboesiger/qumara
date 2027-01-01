import UjelangCore
import XCTest

/// Exercises the real Keychain in the hosted test app with a private service name and no access group.
/// The shared access group needs signed entitlements and is covered by a manual device check
/// (docs/development.md, "Checks that need a device").
final class KeychainTokenStoreTests: XCTestCase {
    private var store: KeychainTokenStore!
    private var profileIDs: [UUID] = []

    override func setUp() {
        super.setUp()
        store = KeychainTokenStore(service: "com.mejatto.ujelang.tests.\(UUID().uuidString)", accessGroup: nil)
        profileIDs = [UUID(), UUID()]
    }

    override func tearDown() {
        // Both forms.
        let all = KeychainTokenStore(service: store.service, synchronizable: true)
        for id in profileIDs {
            try? all.deleteToken(for: id)
            try? all.removeSyncedToken(for: id)
        }
        store = nil
        super.tearDown()
    }

    /// An unsigned host app (`CODE_SIGNING_ALLOWED=NO`) has no Keychain entitlement at all
    /// (`errSecMissingEntitlement`), so there is nothing to test. CI signs ad hoc and runs these tests.
    private func skipIfKeychainUnavailable() throws {
        do {
            _ = try store.loadToken(for: UUID())
        } catch TokenStoreError.unhandledStatus(let status) where status == errSecMissingEntitlement {
            throw XCTSkip("Keychain is unavailable in an unsigned test host (errSecMissingEntitlement). Run with ad-hoc signing.")
        }
    }

    func testSaveOverwriteLoadAndDelete() throws {
        try skipIfKeychainUnavailable()
        let first = profileIDs[0]
        let second = profileIDs[1]

        try store.save(token: "token-one", for: first)
        XCTAssertEqual(try store.loadToken(for: first), "token-one")

        try store.save(token: "token-two+/=&", for: first)
        XCTAssertEqual(try store.loadToken(for: first), "token-two+/=&", "save must overwrite the existing item")

        try store.save(token: "other", for: second)
        XCTAssertEqual(try store.loadToken(for: second), "other")
        XCTAssertEqual(try store.loadToken(for: first), "token-two+/=&", "items are keyed by profile ID")

        try store.deleteToken(for: first)
        XCTAssertNil(try store.loadToken(for: first))
        XCTAssertEqual(try store.loadToken(for: second), "other")
    }

    func testLoadMissingReturnsNilAndDeleteMissingDoesNotThrow() throws {
        try skipIfKeychainUnavailable()
        let missing = profileIDs[0]
        XCTAssertNil(try store.loadToken(for: missing))
        XCTAssertNoThrow(try store.deleteToken(for: missing))
    }

    // MARK: - N4.2 The Watch's tokens

    func testTheWatchsTokenStaysOnTheWatch() throws {
        try skipIfKeychainUnavailable()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let watch = KeychainTokenStore.watch(service: store.service, accessGroup: nil, containerURL: folder)
        let id = profileIDs[0]
        func accessibility() throws -> String? {
            var found: CFTypeRef?
            SecItemCopyMatching([
                kSecClass: kSecClassGenericPassword, kSecAttrService: store.service, kSecAttrAccount: id.uuidString,
                kSecAttrSynchronizable: kSecAttrSynchronizableAny, kSecReturnAttributes: true,
            ] as CFDictionary, &found)
            return try XCTUnwrap(found as? [String: Any])[kSecAttrAccessible as String] as? String
        }
        // A new item, and one that was there with the wider access.
        for (token, isNew) in [("one", true), ("two", false)] {
            if !isNew {
                try watch.deleteToken(for: id)
                try store.save(token: "before", for: id)
                XCTAssertEqual(try accessibility(), kSecAttrAccessibleAfterFirstUnlock as String)
            }
            try watch.save(token: token, for: id)
            XCTAssertTrue(try watch.loadToken(for: id) == token)
            XCTAssertTrue(try store.loadToken(for: id) == token, "the widget loader's store reads it, too")
            XCTAssertEqual(try accessibility(), kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
            XCTAssertEqual(forms(of: id), [false])
        }
        try watch.deleteToken(for: id)
        XCTAssertNil(try store.loadToken(for: id))
    }

    // MARK: - N3.3 Tokens in iCloud Keychain

    /// Which forms there are: only asks for the items' presence.
    private func forms(of id: UUID) -> [Bool] {
        [false, true].filter { isSynced in
            SecItemCopyMatching([
                kSecClass: kSecClassGenericPassword, kSecAttrService: store.service, kSecAttrAccount: id.uuidString,
                kSecAttrSynchronizable: isSynced,
            ] as CFDictionary, nil) == errSecSuccess
        }
    }

    /// A store as the app and its widgets have it: on a container with this one server.
    private func followingStore(_ server: ServerProfile, isSyncing: Bool) throws -> (store: KeychainTokenStore, registry: ProfileRegistry) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ujelang-keychain-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let registry = ProfileRegistry(containerURL: folder)
        try registry.upsert(server, activate: true)
        try registry.setCloudSync(isSyncing)
        return (KeychainTokenStore(service: store.service, accessGroup: nil, containerURL: folder), registry)
    }

    private func server(_ url: String = "https://a.example.com") -> ServerProfile {
        ServerProfile(
            id: profileIDs[0], name: "A", baseURL: URL(string: url)!, authStyle: .postBody, allowInsecureHTTP: false,
            createdAt: Date(timeIntervalSince1970: 0)
        )
    }

    func testTheSwitchMovesATokenAndEveryStoreReadsBothForms() throws {
        try skipIfKeychainUnavailable()
        let server = server()
        let (following, registry) = try followingStore(server, isSyncing: false)
        // As 1.1 saved it: without an address.
        try store.save(token: "first", for: server.id)
        XCTAssertEqual(forms(of: server.id), [false])

        try registry.setCloudSync(true)
        XCTAssertTrue(try following.loadToken(for: server.id) == "first", "before it is moved")
        let date = following.tokenDate(for: server.id)
        try following.moveToken(for: server, addressDate: nil)
        XCTAssertEqual(forms(of: server.id), [true])
        XCTAssertTrue(try following.loadToken(for: server.id) == "first")
        XCTAssertNotNil(date)
        XCTAssertEqual(following.tokenDate(for: server.id), date, "not the time of the move")
        XCTAssertTrue(try store.loadToken(for: server.id) == "first", "whatever form a store saves")
        try following.save(token: "second", for: server)
        XCTAssertEqual(forms(of: server.id), [true])

        // Off: a copy of its own. Changing or deleting that leaves the other devices alone.
        try registry.setCloudSync(false)
        try following.moveToken(for: server, addressDate: nil)
        XCTAssertEqual(forms(of: server.id), [false, true])
        try following.save(token: "third", for: server)
        XCTAssertTrue(try following.loadToken(for: server.id) == "third")
        try following.deleteToken(for: server.id)
        XCTAssertEqual(forms(of: server.id), [true])

        try registry.setCloudSync(true)
        XCTAssertTrue(try following.loadToken(for: server.id) == "second")
        try following.deleteToken(for: server.id)
        XCTAssertEqual(forms(of: server.id), [true], "that one goes only when the deletion is certain")
        try store.removeSyncedToken(for: server.id)
        XCTAssertEqual(forms(of: server.id), [])
        XCTAssertNoThrow(try following.moveToken(for: server, addressDate: nil), "nothing to move")
    }

    /// What an item says about its token.
    private struct Saved: Encodable {
        let origin: String
        let savedAt: Date
    }

    /// A move that stopped half way, or a token changed on another device while sync was off here.
    func testOfTwoFormsTheNewerTokenStays() async throws {
        try skipIfKeychainUnavailable()
        let server = server()
        let (following, _) = try followingStore(server, isSyncing: true)
        let synced = KeychainTokenStore(service: store.service, synchronizable: true)
        for ownIsNewer in [true, false] {
            // Saving the synced form removes the other one, so an older one of this device is made first and changed never.
            if ownIsNewer {
                try synced.save(token: "synced", for: server)
                try await Task.sleep(for: .milliseconds(1100))
                try store.save(token: "own", for: server)
            } else {
                try store.save(token: "own", for: server)
                try await Task.sleep(for: .milliseconds(1100))
                let status = SecItemAdd([
                    kSecClass: kSecClassGenericPassword, kSecAttrService: store.service, kSecAttrAccount: server.id.uuidString,
                    kSecAttrSynchronizable: true, kSecValueData: Data("synced".utf8),
                    kSecAttrGeneric: try JSONEncoder().encode(Saved(origin: server.baseURL.serverOrigin, savedAt: Date())),
                ] as CFDictionary, nil)
                XCTAssertEqual(status, errSecSuccess)
            }
            XCTAssertEqual(forms(of: server.id), [false, true])
            try following.moveToken(for: server, addressDate: nil)
            XCTAssertEqual(forms(of: server.id), [true])
            XCTAssertTrue(try following.loadToken(for: server.id) == (ownIsNewer ? "own" : "synced"))
            try store.removeSyncedToken(for: server.id)
        }
    }

    /// Address and token of a server edited elsewhere arrive one after the other, in any order.
    func testATokenIsOnlyReadForTheAddressItWasSavedFor() throws {
        try skipIfKeychainUnavailable()
        let (old, new) = (server(), server("https://b.example.com/matomo"))
        let (following, registry) = try followingStore(old, isSyncing: true)
        try following.save(token: "old", for: old)
        let date = following.tokenDate(for: old.id)
        XCTAssertNotNil(date)
        try registry.upsert(new, activate: true)
        XCTAssertTrue(try following.loadToken(for: new.id) == nil)
        XCTAssertTrue(try following.loadToken(for: new) == nil)
        XCTAssertTrue(try following.loadToken(for: old) == "old")
        XCTAssertNil(following.tokenDate(for: new.id))
        try following.save(token: "new", for: new)
        XCTAssertTrue(try following.loadToken(for: new.id) == "new")
        try registry.upsert(old, activate: true)
        XCTAssertTrue(try following.loadToken(for: old.id) == nil, "the token came first")
        // Another path on the same server is no other address.
        try registry.upsert(server("https://B.example.com:443/other"), activate: true)
        XCTAssertTrue(try following.loadToken(for: new.id) == "new")
    }
}
