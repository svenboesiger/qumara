import Foundation
import Testing
@testable import UjelangCore

/// N2.7: the link the Control Center button leaves for the app.
@Suite("Pending Route")
struct PendingRouteStoreTests {
    private let now = Date(timeIntervalSince1970: 1_765_972_800)
    private let route = DeepLinkRoute.site(profileID: UUID(), siteID: 7)

    @Test func pendingRouteIsConsumedOnceAndExpiresAfterAMinute() throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        let store = PendingRouteStore(containerURL: container.url)
        #expect(store.take(now: now) == nil, "nothing saved yet")

        try store.save(url: route.url, now: now)
        #expect(FileManager.default.fileExists(atPath: container.url.appendingPathComponent("pending-route.json").path))
        #expect(PendingRouteStore(containerURL: container.url).take(now: now.addingTimeInterval(59))?.route == route)
        #expect(store.take(now: now.addingTimeInterval(59)) == nil)

        // Too old, or from the future after a clock change: gone, not kept for later.
        for age in [60.0, 3600, -1] {
            try store.save(url: route.url, now: now)
            #expect(store.take(now: now.addingTimeInterval(age)) == nil)
            #expect(store.take(now: now) == nil, "age \(age)")
        }

        // The newest one counts.
        let overview = DeepLinkRoute.overview(profileID: UUID())
        try store.save(url: route.url, now: now)
        try store.save(url: overview.url, now: now.addingTimeInterval(1))
        let taken = store.take(now: now.addingTimeInterval(2))
        #expect(taken?.route == overview)
        #expect(taken?.savedAt == now.addingTimeInterval(1))
    }

    @Test(arguments: [
        "https://example.com/site/1", "qumara://settings", "qumara://site/not-a-uuid/1", "javascript:alert(1)", "file:///etc/hosts",
    ])
    func onlyLinksOfTheAppAreTaken(link: String) throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        let store = PendingRouteStore(containerURL: container.url)
        try store.save(url: #require(URL(string: link)), now: now)
        #expect(store.take(now: now) == nil)
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
    }

    @Test func aCorruptFileIsRemoved() throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        let store = PendingRouteStore(containerURL: container.url)
        try store.save(url: route.url, now: now) // creates the directory
        for content in ["", "{", #"{"url":"qumara://overview"}"#, "[]"] {
            try Data(content.utf8).write(to: store.fileURL)
            #expect(store.take(now: now) == nil)
            #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
        }
    }

    @Test func discardingLeavesNothing() throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        let store = PendingRouteStore(containerURL: container.url)
        store.discard()
        try store.save(url: route.url, now: now)
        store.discard()
        #expect(store.take(now: now) == nil)
    }

    /// Activation can fire twice, from two threads at worst.
    @Test func onlyOneOfManyTakersGetsTheRoute() async throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        let store = PendingRouteStore(containerURL: container.url)
        let now = now
        for _ in 0 ..< 20 {
            try store.save(url: route.url, now: now)
            let taken = await withTaskGroup(of: Bool.self) { group in
                for _ in 0 ..< 8 { group.addTask { store.take(now: now) != nil } }
                return await group.reduce(0) { $0 + ($1 ? 1 : 0) }
            }
            #expect(taken == 1)
        }
    }

    @Test func withoutASiteTheOverviewOfTheShownServerOpens() {
        let (first, second) = (makeProfile(name: "A"), makeProfile(name: "B"))
        func route(_ state: ProfileRegistryState) -> DeepLinkRoute? { state.overviewRoute }
        #expect(route(ProfileRegistryState(profiles: [first, second], activeProfileID: second.id)) == .overview(profileID: second.id))
        #expect(route(ProfileRegistryState(profiles: [first], activeProfileID: UUID())) == .overview(profileID: first.id))
        #expect(
            route(ProfileRegistryState(profiles: [first], activeProfileID: first.id, isDemoMode: true))
                == .overview(profileID: DemoDataProvider.demoProfileID)
        )
        // The welcome screen stays; Demo Mode doesn't start on its own.
        #expect(route(ProfileRegistryState()) == nil)
    }
}
