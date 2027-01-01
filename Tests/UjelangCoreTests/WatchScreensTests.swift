import Foundation
import Testing
@testable import UjelangCore

/// N4.3: what the Watch's screens show, and when they may ask a server.
@Suite("Watch screens")
struct WatchScreensTests {
    private let now = Date(timeIntervalSince1970: 1_765_972_800) // 2025-12-17T12:00:00Z

    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private func site(_ id: Int, visits: Int) -> SiteOverviewItem {
        SiteOverviewItem(id: id, label: "S\(id)", mainURL: "", visits: visits, previousVisits: 1, pageviews: 2, actions: 2)
    }

    private func sitesEntry(
        _ sites: [SiteOverviewItem], status: WidgetEntryStatus = .live, age: TimeInterval = 0
    ) -> TopSitesWidgetEntryData {
        TopSitesWidgetEntryData(
            profileID: UUID(), profileName: "Server", sites: sites, fetchedAt: now.addingTimeInterval(-age), status: status,
            deepLinkURL: DeepLinkRoute.overview(profileID: UUID()).url
        )
    }

    private func siteEntry(_ status: WidgetEntryStatus = .live, age: TimeInterval = 0) -> SiteWidgetEntryData {
        SiteWidgetEntryData(
            profileID: UUID(), siteID: 3, siteName: "Shop", visitsToday: 9, delta: MetricFormatter.trend(current: 9, previous: 8),
            sparkline: [], topPages: [], fetchedAt: now.addingTimeInterval(-age), status: status,
            deepLinkURL: DeepLinkRoute.overview(profileID: UUID()).url
        )
    }

    private func liveEntry(_ status: WidgetEntryStatus, age: TimeInterval = 0) -> LiveWidgetEntryData {
        LiveWidgetEntryData(
            profileID: UUID(), siteID: 3, siteName: "Shop", visitors: 7, fetchedAt: now.addingTimeInterval(-age), status: status,
            deepLinkURL: DeepLinkRoute.overview(profileID: UUID()).url
        )
    }

    // MARK: - Sites

    @Test func watchSitesPutFavouritesFirst() {
        let sites = (1 ... 30).map { site($0, visits: 100 - $0) }
        // 99 isn't on the server any more.
        let content = WatchSitesContent(entry: sitesEntry(sites), favourites: [25, 99, 2], problem: nil)
        #expect(content.favourites.map(\.id) == [2, 25], "all of them, busiest first")
        #expect(content.others.map(\.id) == [1] + (3 ... 11), "each site once")
        #expect(content.problem == nil)
        #expect(WatchSitesContent(entry: sitesEntry(sites), favourites: [], problem: nil).favourites.isEmpty)
    }

    /// Without a number there is no time either: `fetchedAt` is the distant past then.
    @Test func withoutNumbersNoTimeIsShown() {
        func list(_ status: WidgetEntryStatus, _ problem: WatchProblem?) -> WatchSitesContent {
            WatchSitesContent(
                entry: TopSitesWidgetEntryData(
                    profileID: UUID(), profileName: "Server", sites: [], fetchedAt: .distantPast, status: status,
                    deepLinkURL: DeepLinkRoute.overview(profileID: UUID()).url
                ),
                favourites: [], problem: problem
            )
        }
        for problem in [WatchProblem.token, .connection, nil] {
            #expect(!list(.needsData(.unreachable), problem).showsTime(now: now, calendar: Self.utc), "\(String(describing: problem))")
        }
        let none = WatchSitesContent(entry: sitesEntry([], age: 3600), favourites: [], problem: nil)
        #expect(none.problem == .noSites)
        #expect(!none.showsTime(now: now, calendar: Self.utc), "the server answered, without sites")
        #expect(WatchSitesContent(entry: sitesEntry([site(1, visits: 1)]), favourites: [], problem: .token).showsTime(now: now, calendar: Self.utc))

        for reason in [WidgetNoDataReason.unreachable, .missingToken] {
            let site = WatchSiteContent(
                site: siteEntry(.needsData(reason), age: 1_000_000), live: liveEntry(.needsData(reason), age: 1_000_000), problem: .token
            )
            #expect(!site.showsTime(now: now, calendar: Self.utc))
            #expect(!site.showsLiveTime(now: now, calendar: Self.utc))
        }
    }

    @Test func aServerWithoutSitesSaysSo() {
        #expect(WatchSitesContent(entry: sitesEntry([]), favourites: [1], problem: nil).problem == .noSites)
        #expect(WatchSitesContent(entry: sitesEntry([], status: .needsData(.unreachable)), favourites: [], problem: .connection).problem == .connection)
    }

    // MARK: - One site

    @Test func watchSiteHidesLiveWhenUnavailable() {
        for reason in [WidgetNoDataReason.unavailable, .unreachable, .missingToken, .noSites] {
            #expect(WatchSiteContent(site: siteEntry(), live: liveEntry(.needsData(reason)), problem: nil).live == nil)
        }
        for status in [WidgetEntryStatus.live, .stale, .demo] {
            #expect(WatchSiteContent(site: siteEntry(), live: liveEntry(status), problem: nil).live?.visitors == 7)
        }
    }

    // MARK: - The time of a number

    @Test func aNumberThatIsNotFreshShowsItsTime() {
        func shows(_ status: WidgetEntryStatus = .live, age: TimeInterval, _ problem: WatchProblem? = nil, now: Date? = nil) -> Bool {
            WatchSiteContent(site: siteEntry(status, age: age), live: nil, problem: problem)
                .showsTime(now: now ?? self.now, calendar: Self.utc)
        }
        #expect(!shows(age: 299))
        #expect(shows(age: 300))
        #expect(shows(age: 10, .connection))
        #expect(shows(age: 10, .token))
        #expect(shows(age: -60), "the clock was put back")
        #expect(shows(age: 0, now: Date(timeIntervalSince1970: 1_766_016_000)), "yesterday's")
        #expect(!shows(.demo, age: 9999), "made up now")

        let content = WatchSitesContent(entry: sitesEntry([site(1, visits: 1)], age: 300), favourites: [], problem: nil)
        #expect(content.showsTime(now: now, calendar: Self.utc))
        #expect(!content.showsTime(now: now.addingTimeInterval(-1), calendar: Self.utc))
    }

    @Test func aLiveCounterThatIsNotLiveShowsItsTime() {
        func shows(_ status: WidgetEntryStatus, age: TimeInterval) -> Bool {
            WatchSiteContent(site: siteEntry(), live: liveEntry(status, age: age), problem: nil).showsLiveTime(now: now, calendar: Self.utc)
        }
        #expect(!shows(.live, age: 60))
        #expect(shows(.live, age: 300))
        #expect(shows(.stale, age: 60))
        #expect(!shows(.demo, age: 999))
    }

    // MARK: - How often

    @Test func aScreenAsksOnlyOncePerInterval() {
        var limit = WatchRefreshLimit<String>()
        func asks(_ key: String, _ seconds: TimeInterval) -> Bool { limit.mayAsk(key, every: 60, now: now.addingTimeInterval(seconds)) }
        #expect(asks("a", 0))
        #expect(!asks("a", 59))
        #expect(asks("b", 59))
        #expect(asks("a", 60))
        #expect(!asks("a", 61))
        #expect(asks("a", 10), "the clock was put back")
        limit.reset()
        #expect(asks("a", 11))
    }

    // MARK: - With the loader

    private final class Server: @unchecked Sendable {
        enum Mode { case working, refused, down }
        var mode = Mode.working
        var sites = Array(1 ... 6)

        func transport() -> MockHTTPTransport {
            MockHTTPTransport { [self] request in
                if mode == .down { throw URLError(.notConnectedToInternet) }
                if mode == .refused {
                    return (Data(#"{"result":"error","message":"Unable to authenticate with the provided token."}"#.utf8), 200)
                }
                let query = queryDictionary(from: request.url)
                if let id = query["idSite"].flatMap(Int.init), !sites.contains(id) {
                    return (Data(#"{"result":"error","message":"You can't access this resource."}"#.utf8), 200)
                }
                let body = switch query["method"] {
                case "MultiSites.getAll":
                    "[" + sites.map {
                        #"{"idsite":"\#($0)","label":"S\#($0)","main_url":"","nb_visits":9,"previous_nb_visits":8,"nb_pageviews":31,"nb_actions":40}"#
                    }.joined(separator: ",") + "]"
                case "SitesManager.getSitesWithAtLeastViewAccess":
                    "[" + sites.map { #"{"idsite":"\#($0)","name":"S\#($0)","main_url":""}"# }.joined(separator: ",") + "]"
                default: #"{"2025-12-16":{"nb_visits":8},"2025-12-17":{"nb_visits":9}}"#
                }
                return (Data(body.utf8), 200)
            }
        }
    }

    private struct Fixture {
        let container = makeTempContainer()
        let server = Server()
        let tokens = InMemoryTokenStore()
        let profile = makeProfile()
        let registry: ProfileRegistry
        let loader: WidgetDataLoader

        init(calendar: Calendar) throws {
            registry = ProfileRegistry(containerURL: container.url)
            try tokens.save(token: "tok", for: profile.id)
            try registry.upsert(profile, activate: true)
            loader = WidgetDataLoader(
                profileRegistry: registry, snapshotCache: SnapshotCache(containerURL: container.url), tokenStore: tokens,
                apiClient: MatomoAPIClient(transport: server.transport()), calendar: calendar
            )
        }

        func site(_ now: Date, _ policy: WidgetLoadPolicy = .cacheIfFresh, id: Int = 3) async -> SiteWidgetEntryData {
            await loader.loadSiteEntry(pinnedProfileID: profile.id, pinnedSiteID: id, includeTopPages: false, policy: policy, now: now)
        }

        func problem(_ status: WidgetEntryStatus, site siteID: Int? = 3) -> WatchProblem? {
            loader.watchProblem(profileID: profile.id, siteID: siteID, status: status)
        }
    }

    @Test func topSitesCanBeMoreThanFour() async throws {
        let f = try Fixture(calendar: Self.utc)
        defer { f.container.cleanup() }
        #expect(await f.loader.loadTopSitesEntry(pinnedProfileID: nil, periodOverride: .day, now: now).sites.count == 4)
        #expect(await f.loader.loadTopSitesEntry(pinnedProfileID: nil, periodOverride: .day, limit: 5, now: now).sites.count == 5)
        #expect(WidgetDataLoader.demoTopSitesEntry(limit: 1, now: now).sites.count == 1)
    }

    @Test func aSiteEntryHasPageviewsFromEverySource() async throws {
        let f = try Fixture(calendar: Self.utc)
        defer { f.container.cleanup() }
        #expect(await f.site(now).pageviewsToday == 31)
        #expect(await f.site(now.addingTimeInterval(10)).pageviewsToday == 31, "its own snapshot")
        _ = await f.loader.loadTopSitesEntry(pinnedProfileID: nil, periodOverride: .day, now: now.addingTimeInterval(600))
        #expect(await f.site(now.addingTimeInterval(610)).pageviewsToday == 31, "the overview")
        #expect(await f.site(now.addingTimeInterval(3000), .cacheOnly).pageviewsToday == 31, "old")
        #expect(await f.site(now.addingTimeInterval(3000), .cacheOnly, id: 5).pageviewsToday == 31, "only in the overview")
        #expect(WidgetDataLoader.demoSiteEntry(includeTopPages: false, now: now).pageviewsToday != nil)
    }

    @Test func snapshotsWithoutPageviewsCanBeRead() throws {
        let json = #"{"profileID":"\#(UUID().uuidString)","siteID":3,"siteName":"S","visitsToday":1,"sparkline":[],"fetchedAt":0}"#
        #expect(try JSONDecoder().decode(WidgetSiteSnapshot.self, from: Data(json.utf8)).pageviewsToday == nil)
    }

    @Test func aRefusedTokenIsNamed() async throws {
        let f = try Fixture(calendar: Self.utc)
        defer { f.container.cleanup() }
        let fresh = await f.site(now)
        #expect(f.problem(fresh.status) == nil)
        f.server.mode = .refused
        let old = await f.site(now.addingTimeInterval(600))
        #expect(old.status == .stale)
        #expect(old.visitsToday == 9)
        #expect(f.problem(old.status) == .token)
        #expect(f.problem(.live, site: nil) == .token, "until the server has taken it again")
        f.server.mode = .working
        let later = await f.site(now.addingTimeInterval(600 + 3600))
        #expect(f.problem(later.status) == nil)

        try f.tokens.deleteToken(for: f.profile.id)
        #expect(f.problem(.stale) == .token)
        #expect(f.problem(.demo) == nil)
    }

    @Test func aMissingSiteAndAMissingConnectionAreNamed() async throws {
        let f = try Fixture(calendar: Self.utc)
        defer { f.container.cleanup() }
        f.server.mode = .down
        #expect(f.problem(await f.site(now).status) == .connection)
        f.server.mode = .working
        let gone = await f.site(now, id: 77)
        #expect(f.problem(gone.status, site: 77) == .site)
        #expect(f.problem(.live) == nil)
        #expect(f.problem(.needsData(.noSites), site: nil) == .noSites)
        #expect(f.problem(.needsData(.unavailable)) == nil)
    }

    // MARK: - Complications (N4.4)

    @Test func aComplicationsNumberStopsBeingTodaysAtMidnight() {
        let midnight = Date(timeIntervalSince1970: 1_766_016_000)
        let timeline = siteEntry().timeline(now: now, calendar: Self.utc)
        #expect(timeline.entries.map(\.date) == [now, midnight])
        #expect(timeline.entries.map(\.data.status) == [.live, .stale])
        #expect(timeline.entries[1].data.visitsToday == 9)
        #expect(timeline.entries[1].data.fetchedAt == now)
        #expect(timeline.reload == now.addingTimeInterval(1800))
        #expect(siteEntry(.stale).timeline(now: now, calendar: Self.utc).reload == now.addingTimeInterval(900))
        #expect(siteEntry(.demo).timeline(now: now, calendar: Self.utc).entries.count == 1)
        #expect(siteEntry(.needsData(.unreachable)).timeline(now: now, calendar: Self.utc).entries.count == 1)
    }

    /// The iPhone's widget opens the overview then, which the Watch doesn't have.
    @Test func aComplicationWithoutANumberOpensItsSite() {
        let empty = siteEntry(.needsData(.unreachable))
        let site = DeepLinkRoute.site(profileID: empty.profileID, siteID: 7).url
        #expect(empty.watchURL(pinnedProfileID: empty.profileID, pinnedSiteID: 7) == site)
        #expect(empty.watchURL(pinnedProfileID: nil, pinnedSiteID: nil) == empty.deepLinkURL, "no site was chosen")
        #expect(empty.watchURL(pinnedProfileID: UUID(), pinnedSiteID: 7) == empty.deepLinkURL, "its server is gone")
        let live = siteEntry()
        #expect(live.watchURL(pinnedProfileID: live.profileID, pinnedSiteID: 7) == live.deepLinkURL)
    }

    @Test func aComplicationCanBeSetToTheKnownSitesFavouritesFirst() async throws {
        let f = try Fixture(calendar: Self.utc)
        defer { f.container.cleanup() }
        #expect(f.loader.watchSiteChoices().isEmpty, "nothing is known yet")
        _ = await f.loader.loadTopSitesEntry(pinnedProfileID: nil, periodOverride: .day, now: now)
        let preferences = SitePreferencesStore(containerURL: f.container.url)
        try preferences.save(SitePreferences(favourites: [4]), profileID: f.profile.id)
        let loader = WidgetDataLoader(
            profileRegistry: f.registry, snapshotCache: SnapshotCache(containerURL: f.container.url), tokenStore: f.tokens,
            sitePreferences: preferences
        )
        #expect(loader.watchSiteChoices().map(\.siteID) == [4, 1, 2, 3, 5, 6])
        #expect(loader.watchSiteChoices(limit: 2).map(\.siteName) == ["S4", "S1"])
        #expect(loader.watchSiteChoices().allSatisfy { $0.profileID == f.profile.id && $0.serverName == nil }, "one server")

        // The active server comes first, and with two of them each site says whose it is.
        let other = makeProfile(name: "Other")
        try f.registry.upsert(other, activate: true)
        try SnapshotCache(containerURL: f.container.url).saveSites([MatomoSite(id: 9, name: "S9", mainURL: "")], for: other.id)
        #expect(loader.watchSiteChoices(limit: 1).map(\.siteID) == [9, 4], "for each server")
        #expect(loader.watchSiteChoices(limit: 1).map(\.serverName) == ["Other", f.profile.name])

        try f.registry.setDemoMode(true)
        #expect(Set(loader.watchSiteChoices().map(\.profileID)) == [DemoDataProvider.demoProfileID])
    }
}
