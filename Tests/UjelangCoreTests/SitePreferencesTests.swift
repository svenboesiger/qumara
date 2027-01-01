import Foundation
import Testing
@testable import UjelangCore

/// N2.3: favourites, site groups and the overview's order.
@Suite("Site preferences")
struct SitePreferencesTests {
    /// 2025-12-17T15:00:00Z
    private let now = Date(timeIntervalSince1970: 1_765_983_600)

    private func site(_ id: Int, _ label: String = "", visits: Int = 0, previous: Int = 0) -> SiteOverviewItem {
        SiteOverviewItem(id: id, label: label, mainURL: "", visits: visits, previousVisits: previous, pageviews: 0, actions: 0)
    }

    // MARK: - Order and filters

    @Test func orderedPutsFavouritesFirstThenSort() {
        let sites = [
            site(1, "delta", visits: 40, previous: 50), site(2, "Alpha 10", visits: 30, previous: 10),
            site(3, "alpha 9", visits: 20, previous: 20), site(4, "Bravo", visits: 10, previous: 0),
            site(5, "Echo", visits: 0, previous: 0),
        ]
        func ids(_ sort: SiteSort, _ favourites: [Int] = [], only: Bool = false) -> [Int] {
            SitePreferences(favourites: favourites, sort: sort).ordered(sites.reversed(), group: nil, favouritesOnly: only).map(\.id)
        }
        #expect(ids(.visits) == [1, 2, 3, 4, 5])
        #expect(ids(.name) == [3, 2, 4, 1, 5], "numbers and capitals as in Finder")
        #expect(ids(.change) == [4, 2, 5, 3, 1], "new sites lead, then the percentage on the card")
        #expect(ids(.visits, [3, 5]) == [3, 5, 1, 2, 4])
        #expect(ids(.name, [5, 1]) == [1, 5, 3, 2, 4], "the order they were chosen in doesn't matter")
        #expect(ids(.visits, [5, 3, 99], only: true) == [3, 5])
        #expect(ids(.visits, [], only: true).isEmpty)
    }

    @Test func sitesThatCompareEqualKeepTheServersOrder() {
        let sites = [3, 1, 2].map { site($0, "Same", visits: 5, previous: 5) }
        for sort in SiteSort.allCases {
            #expect(SitePreferences(sort: sort).ordered(sites, group: nil, favouritesOnly: false).map(\.id) == [3, 1, 2])
        }
    }

    @Test func groupFilterDropsUnknownSites() {
        let group = SiteGroup(id: UUID(), name: "Clients", siteIDs: [2, 99, 1])
        let preferences = SitePreferences(favourites: [2], groups: [group])
        let sites = [site(1, visits: 9), site(2, visits: 5), site(3, visits: 7)]
        #expect(preferences.ordered(sites, group: group.id, favouritesOnly: false).map(\.id) == [2, 1])
        #expect(preferences.ordered(sites, group: group.id, favouritesOnly: true).map(\.id) == [2])
        // A group deleted meanwhile filters nothing.
        #expect(preferences.ordered(sites, group: UUID(), favouritesOnly: false).map(\.id) == [2, 1, 3])
    }

    // MARK: - Changes

    @Test func favouritesToggle() {
        var preferences = SitePreferences()
        preferences.toggleFavourite(3)
        preferences.toggleFavourite(1)
        #expect(preferences.favourites == [3, 1])
        preferences.toggleFavourite(3)
        #expect(preferences.favourites == [1])
    }

    @Test func groupNamesAreTrimmedNotEmptyAndNotRepeated() throws {
        var preferences = SitePreferences()
        let clients = try preferences.addGroup(named: "  Clients \n")
        #expect(preferences.groups == [SiteGroup(id: clients, name: "Clients", siteIDs: [])])
        #expect(throws: SiteGroupNameError.empty) { try preferences.addGroup(named: " \n ") }
        #expect(throws: SiteGroupNameError.taken) { try preferences.addGroup(named: "clients ") }
        let own = try preferences.addGroup(named: "Own")
        #expect(throws: SiteGroupNameError.taken) { try preferences.renameGroup(own, to: "CLIENTS") }
        #expect(throws: SiteGroupNameError.empty) { try preferences.renameGroup(own, to: "") }
        // Its own name is not a repeated one.
        try preferences.renameGroup(clients, to: "CLIENTS")
        #expect(preferences.groups.map(\.name) == ["CLIENTS", "Own"])

        preferences.setSite(4, inGroup: own, isIncluded: true)
        preferences.setSite(4, inGroup: own, isIncluded: true)
        preferences.setSite(7, inGroup: own, isIncluded: true)
        #expect(preferences.groups[1].siteIDs == [4, 7])
        preferences.setSite(4, inGroup: own, isIncluded: false)
        #expect(preferences.groups[1].siteIDs == [7])
        preferences.deleteGroup(clients)
        #expect(preferences.groups.map(\.id) == [own])
    }

    /// A token with fewer rights lists fewer sites for a while; nothing chosen may get lost over it.
    @Test func hiddenSitesStayStoredAndShowAgain() {
        let group = SiteGroup(name: "Clients", siteIDs: [1, 2])
        let preferences = SitePreferences(favourites: [2], groups: [group])
        #expect(preferences.ordered([site(1), site(3)], group: group.id, favouritesOnly: false).map(\.id) == [1])
        #expect(preferences.ordered([site(1), site(3)], group: nil, favouritesOnly: true).isEmpty)
        #expect(preferences.ordered([site(1), site(2), site(3)], group: group.id, favouritesOnly: false).map(\.id) == [2, 1])
    }

    @Test func groupNameErrorsAreKnownBeforeSaving() {
        let (one, two) = (SiteGroup(name: "Clients"), SiteGroup(name: "Own"))
        let preferences = SitePreferences(groups: [one, two])
        #expect(preferences.nameError("Own", for: one.id) == .taken)
        #expect(preferences.nameError(" ", for: one.id) == .empty)
        #expect(preferences.nameError("clients", for: one.id) == nil)
        #expect(preferences.nameError("Clients", for: nil) == .taken)
    }

    // MARK: - Storage

    @Test func preferencesRoundTripAndMissingFileIsDefault() throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        let store = SitePreferencesStore(containerURL: container.url)
        let (one, two) = (UUID(), UUID())
        #expect(store.load(profileID: one) == SitePreferences())
        let preferences = SitePreferences(
            favourites: [3, 1], groups: [SiteGroup(id: UUID(), name: "Clients", siteIDs: [1])], sort: .change
        )
        try store.save(preferences, profileID: one)
        #expect(store.load(profileID: one) == preferences)
        #expect(store.load(profileID: two) == SitePreferences(), "each server has its own")
        #expect(FileManager.default.fileExists(atPath: container.url.appendingPathComponent("site-prefs-\(one.uuidString).json").path))

        try store.save(preferences, profileID: two)
        try store.removeAll(for: one)
        try store.removeAll(for: one)
        #expect(store.load(profileID: one) == SitePreferences())
        #expect(store.load(profileID: two) == preferences)
    }

    @Test func corruptPreferencesFileFallsBackToDefault() throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        let store = SitePreferencesStore(containerURL: container.url)
        let id = UUID()
        try store.save(SitePreferences(favourites: [1]), profileID: id)
        let file = container.url.appendingPathComponent("site-prefs-\(id.uuidString).json")
        try Data("{\"favourites\":[1,".utf8).write(to: file)
        #expect(store.load(profileID: id) == SitePreferences())
        // Missing fields and an order of a later version don't cost the favourites.
        try Data(#"{"favourites":[7],"sort":"revenue"}"#.utf8).write(to: file)
        #expect(store.load(profileID: id) == SitePreferences(favourites: [7]))
    }

    @Test func missingUnreadableAndDamagedFilesAreToldApart() throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        let store = SitePreferencesStore(containerURL: container.url)
        let id = UUID()
        let file = container.url.appendingPathComponent("site-prefs-\(id.uuidString).json")
        let copy = container.url.appendingPathComponent("site-prefs-\(id.uuidString).corrupt")
        #expect(store.open(profileID: id) == .missing)
        try store.save(SitePreferences(favourites: [1]), profileID: id)
        #expect(store.open(profileID: id) == .loaded(SitePreferences(favourites: [1])))

        // No permission, as on a locked device: the file stays as it is.
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        #expect(store.open(profileID: id) == .unreadable)
        #expect(store.load(profileID: id) == SitePreferences())
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        #expect(store.open(profileID: id) == .loaded(SitePreferences(favourites: [1])))

        // Damaged: kept aside, only the newest copy.
        for text in ["{\"favourites\":[1,", "nonsense"] {
            try Data(text.utf8).write(to: file)
            #expect(store.load(profileID: id) == SitePreferences())
            #expect(FileManager.default.fileExists(atPath: file.path), "only reading moves nothing")
            #expect(store.open(profileID: id) == .damaged)
            #expect(try Data(contentsOf: copy) == Data(text.utf8))
            #expect(store.open(profileID: id) == .missing)
        }
        try store.save(SitePreferences(favourites: [5]), profileID: id)
        #expect(try Data(contentsOf: copy) == Data("nonsense".utf8))
        try store.removeAll(for: id)
        #expect(try FileManager.default.contentsOfDirectory(atPath: container.url.path).isEmpty)
    }

    @Test func oneMalformedGroupCostsOnlyThatGroup() throws {
        let id = UUID()
        let json = #"{"favourites":[7],"groups":[{"id":"no-uuid","name":"Broken","siteIDs":[1]},null,{"id":"\#(id.uuidString)","name":"Clients","siteIDs":[2]}],"sort":"name"}"#
        let preferences = try JSONDecoder().decode(SitePreferences.self, from: Data(json.utf8))
        #expect(preferences == SitePreferences(favourites: [7], groups: [SiteGroup(id: id, name: "Clients", siteIDs: [2])], sort: .name))
    }

    /// What is dropped is kept aside once, and the file is clean after that.
    @Test func aMalformedGroupIsKeptAsideAndReportedOnce() throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        let store = SitePreferencesStore(containerURL: container.url)
        let id = UUID(), group = UUID()
        let file = container.url.appendingPathComponent("site-prefs-\(id.uuidString).json")
        let copy = container.url.appendingPathComponent("site-prefs-\(id.uuidString).corrupt")
        let original = Data(#"{"favourites":[7],"groups":[{"id":"no-uuid","name":"Broken","siteIDs":[1]},{"id":"\#(group.uuidString)","name":"Clients","siteIDs":[2]}],"sort":"name"}"#.utf8)
        try FileManager.default.createDirectory(at: container.url, withIntermediateDirectories: true)
        try original.write(to: file)
        let rest = SitePreferences(favourites: [7], groups: [SiteGroup(id: group, name: "Clients", siteIDs: [2])], sort: .name)
        #expect(store.load(profileID: id) == rest)
        #expect(try Data(contentsOf: file) == original, "only reading changes nothing")
        #expect(store.open(profileID: id) == .repaired(rest))
        #expect(try Data(contentsOf: copy) == original)
        #expect(store.open(profileID: id) == .loaded(rest))
        #expect(try Data(contentsOf: copy) == original)

        // An order of a later version is no damage.
        try Data(#"{"favourites":[7],"sort":"revenue"}"#.utf8).write(to: file)
        #expect(store.open(profileID: id) == .loaded(SitePreferences(favourites: [7])))
    }

    /// Without a copy nothing may be saved over the file.
    @Test func aMalformedGroupThatCannotBeKeptAsideStaysInTheFile() throws {
        let container = makeTempContainer()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: container.url.path)
            container.cleanup()
        }
        let store = SitePreferencesStore(containerURL: container.url)
        let id = UUID()
        try store.save(SitePreferences(), profileID: id)
        let file = container.url.appendingPathComponent("site-prefs-\(id.uuidString).json")
        let original = Data(#"{"favourites":[7],"groups":[null]}"#.utf8)
        try original.write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: container.url.path)
        #expect(store.open(profileID: id) == .unreadable)
        #expect(try Data(contentsOf: file) == original)
        #expect(store.load(profileID: id).favourites == [7])
    }

    // MARK: - Top Sites widget

    private struct Fixture {
        let container: TempContainer
        let registry: ProfileRegistry
        let store: SitePreferencesStore
        let profile: ServerProfile
        let transport: MockHTTPTransport
        let loader: WidgetDataLoader

        func top(_ scope: TopSitesScope, policy: WidgetLoadPolicy = .cacheIfFresh, now: Date) async -> TopSitesWidgetEntryData {
            await loader.loadTopSitesEntry(pinnedProfileID: profile.id, periodOverride: .day, scope: scope, policy: policy, now: now)
        }
    }

    /// Ten sites, busiest first.
    private func fixture() throws -> Fixture {
        let rows = (1 ... 10).map { #"{"idsite":\#($0),"label":"Site \#($0)","nb_visits":\#(100 - $0),"previous_nb_visits":50}"# }
        let transport = MockHTTPTransport { _ in (Data("[\(rows.joined(separator: ","))]".utf8), 200) }
        let container = makeTempContainer()
        let registry = ProfileRegistry(containerURL: container.url)
        let tokens = InMemoryTokenStore()
        let profile = makeProfile(name: "Stats", baseURL: URL(string: "https://stats.example.com")!)
        try tokens.save(token: "tok", for: profile.id)
        _ = try registry.upsert(profile, activate: true)
        let store = SitePreferencesStore(containerURL: container.url)
        return Fixture(
            container: container, registry: registry, store: store, profile: profile, transport: transport,
            loader: WidgetDataLoader(
                profileRegistry: registry, snapshotCache: SnapshotCache(containerURL: container.url), tokenStore: tokens,
                apiClient: MatomoAPIClient(transport: transport), sitePreferences: store
            )
        )
    }

    @Test func topSitesFavouritesAreChosenFromAllSites() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        try f.store.save(SitePreferences(favourites: [10, 7, 99], sort: .name), profileID: f.profile.id)
        let fetched = await f.top(.favourites, now: now)
        #expect(fetched.sites.map(\.id) == [7, 10], "ranked by visits, outside the usual top 4")
        #expect(fetched.scope == .favourites)
        #expect(fetched.lacksFavourites == false)
        // Fresh and old cache.
        #expect(await f.top(.favourites, policy: .cacheOnly, now: now.addingTimeInterval(60)).sites.map(\.id) == [7, 10])
        let stale = await f.top(.favourites, policy: .cacheOnly, now: now.addingTimeInterval(3600))
        #expect(stale.status == .stale)
        #expect(stale.sites.map(\.id) == [7, 10])
        // The other scope is untouched, from the same cache.
        #expect(await f.top(.all, now: now).sites.map(\.id) == [1, 2, 3, 4])
        // The overview, and yesterday's hours for the change up to this time of day.
        #expect(await f.transport.recordedRequests().count == 2)

        try f.store.save(SitePreferences(favourites: Array(1 ... 9)), profileID: f.profile.id)
        #expect(await f.top(.favourites, now: now).sites.map(\.id) == [1, 2, 3, 4])
    }

    @Test func topSitesWithoutFavouritesSaysSo() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        let none = await f.top(.favourites, now: now)
        #expect(none.status == .live)
        #expect(none.sites.isEmpty)
        #expect(none.lacksFavourites)
        #expect(await f.top(.all, now: now).lacksFavourites == false)
        // Favourites the token can't see now are no help either.
        try f.store.save(SitePreferences(favourites: [99]), profileID: f.profile.id)
        #expect(await f.top(.favourites, now: now).lacksFavourites)
    }

    /// Demo favourites are the demo server's own, and the other way round.
    @Test func demoFavouritesStayApart() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        try f.store.save(SitePreferences(favourites: [2]), profileID: f.profile.id)
        func demo() async -> TopSitesWidgetEntryData {
            await f.loader.loadTopSitesEntry(pinnedProfileID: DemoDataProvider.demoProfileID, periodOverride: .day, scope: .favourites, now: now)
        }
        #expect(await demo().lacksFavourites)
        try f.store.save(SitePreferences(favourites: [3]), profileID: DemoDataProvider.demoProfileID)
        #expect(await demo().sites.map(\.id) == [3])
        #expect(await demo().isDemo)
        #expect(await f.top(.favourites, now: now).sites.map(\.id) == [2])
    }
}
