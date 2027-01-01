import Foundation
import Testing
@testable import UjelangCore

/// N2.6: the live visitors widget's data and timeline.
@Suite("Live Widget")
struct LiveWidgetTests {
    private let now = Date(timeIntervalSince1970: 1_765_972_800) // 2025-12-17T12:00:00Z

    private static let midnight = Date(timeIntervalSince1970: 1_766_016_000)

    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private static let pluginOff = #"{"result":"error","message":"The plugin Live is not enabled."}"#

    private final class Server: @unchecked Sendable {
        /// `nil` can't be reached.
        var counters: String? = #"[{"visits":"9","actions":"30","visitors":"7","visitsConverted":"0"}]"#
        /// The sites the token can see.
        var sites = #"[{"idsite":"3","name":"Shop","main_url":"https://shop.example.com"}]"#
        var onRequest: @Sendable () -> Void = {}

        func transport() -> MockHTTPTransport {
            MockHTTPTransport { [self] request in
                onRequest()
                if queryDictionary(from: request.url)["method"] == "SitesManager.getSitesWithAtLeastViewAccess" {
                    return (Data(sites.utf8), 200)
                }
                guard let counters else { throw URLError(.notConnectedToInternet) }
                return (Data(counters.utf8), 200)
            }
        }
    }

    private struct Fixture {
        let container: TempContainer
        let cache: SnapshotCache
        let tokens: InMemoryTokenStore
        let profile: ServerProfile
        let server: Server
        let transport: MockHTTPTransport
        let loader: WidgetDataLoader

        func requests() async -> Int {
            await transport.recordedRequests().count
        }

        func load(policy: WidgetLoadPolicy = .cacheIfFresh, at now: Date) async -> LiveWidgetEntryData {
            await loader.loadLiveEntry(pinnedProfileID: profile.id, pinnedSiteID: 3, policy: policy, now: now)
        }
    }

    private func fixture() throws -> Fixture {
        let container = makeTempContainer()
        let registry = ProfileRegistry(containerURL: container.url)
        let cache = SnapshotCache(containerURL: container.url)
        let tokens = InMemoryTokenStore()
        let profile = makeProfile(name: "Live", baseURL: URL(string: "https://live.example.com")!)
        try tokens.save(token: "live-tok", for: profile.id)
        _ = try registry.upsert(profile, activate: true)
        try cache.saveSites([MatomoSite(id: 3, name: "Shop", mainURL: "")], for: profile.id)
        let server = Server()
        let transport = server.transport()
        let loader = WidgetDataLoader(
            profileRegistry: registry, snapshotCache: cache, tokenStore: tokens,
            apiClient: MatomoAPIClient(transport: transport), calendar: Self.utc
        )
        return Fixture(
            container: container, cache: cache, tokens: tokens, profile: profile, server: server, transport: transport, loader: loader
        )
    }

    @Test func liveWidgetShowsTheVisitorsOfTheLastHalfHour() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        let entry = await f.load(at: now)
        #expect(entry.status == .live)
        #expect(entry.visitors == 7)
        #expect(entry.siteName == "Shop")
        #expect(entry.fetchedAt == now)
        #expect(entry.deepLinkURL == DeepLinkRoute.site(profileID: f.profile.id, siteID: 3).url)
        let query = queryDictionary(from: try #require(await f.transport.recordedRequests().first).url)
        #expect(query["method"] == "Live.getCounters")
        #expect(query["lastMinutes"] == "30")
        #expect(query["idSite"] == "3")
        // Only the count is kept.
        let file = f.cache.snapshotsDirectoryURL.appendingPathComponent("widget-live-\(f.profile.id.uuidString)-3.json")
        let json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        #expect(Set(json.keys) == ["profileID", "siteID", "visitors", "fetchedAt"])
    }

    @Test func liveWidgetMarksPluginOffAsUnavailable() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        f.server.counters = Self.pluginOff
        let entry = await f.load(at: now)
        #expect(entry.status == .needsData(.unavailable))
        #expect(await f.requests() == 2, "the counters, and whether the token still sees the site")

        // Not asked again every 15 minutes, and the next reload waits as long.
        for minutes in stride(from: 15, to: 180, by: 15) {
            #expect(await f.load(at: now.addingTimeInterval(Double(minutes) * 60)).status == .needsData(.unavailable))
        }
        #expect(await f.load(policy: .cacheOnly, at: now.addingTimeInterval(60)).status == .needsData(.unavailable))
        #expect(await f.requests() == 2)
        #expect(entry.timeline(now: now).reload == now.addingTimeInterval(WidgetDataLoader.unavailableRetryInterval))

        // Hours later the plugin is on again.
        f.server.counters = #"[{"visits":2,"actions":3,"visitors":2}]"#
        let later = await f.load(at: now.addingTimeInterval(WidgetDataLoader.unavailableRetryInterval))
        #expect(later.status == .live)
        #expect(later.visitors == 2)
    }

    /// One passing error doesn't replace a good number; the second in a row does.
    @Test func theFirstRefusalOfTheDayKeepsTheNumber() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        _ = await f.load(at: now)
        f.server.counters = Self.pluginOff
        let first = now.addingTimeInterval(900)
        let kept = await f.load(at: first)
        #expect(kept.status == .stale)
        #expect(kept.visitors == 7)
        #expect(kept.fetchedAt == now)
        #expect(kept.timeline(now: first).reload == first.addingTimeInterval(900), "the normal interval")
        #expect(await f.load(at: first.addingTimeInterval(1)) == kept)
        #expect(await f.requests() == 3)

        let second = first.addingTimeInterval(900)
        let entry = await f.load(at: second)
        #expect(entry.status == .needsData(.unavailable))
        #expect(entry.timeline(now: second).reload == second.addingTimeInterval(WidgetDataLoader.unavailableRetryInterval))
        #expect(f.cache.loadWidgetLive(profileID: f.profile.id, siteID: 3)?.visitors == 7, "never overwritten")
        #expect(await f.load(at: second.addingTimeInterval(3600)).status == .needsData(.unavailable))
        #expect(await f.requests() == 5)
    }

    /// Matomo 4 answers a refused token like a missing permission.
    @Test func aTokenThatNoLongerSeesTheSiteIsNotMissingLiveData() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        f.server.counters = #"{"result":"error","message":"You can't access this resource as it requires 'view' access for the website id = 3."}"#
        f.server.sites = "[]"
        #expect(await f.load(at: now).status == .needsData(.unreachable))
        #expect(f.cache.loadWidgetLive(profileID: f.profile.id, siteID: 3) == nil)
        f.cache.clearTokenRefusal(for: f.profile.id) // see TokenRefusalTests
        // It sees the site: then the permission for this report is what's missing.
        f.server.sites = Server().sites
        #expect(await f.load(at: now).status == .needsData(.unavailable))
    }

    @Test func aTapAsksEvenWhileTheServerIsLeftAloneButOncePerMinute() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        f.server.counters = Self.pluginOff
        _ = await f.load(at: now)
        f.server.counters = Server().counters
        #expect(await f.load(policy: .forceNetwork, at: now.addingTimeInterval(59)).status == .needsData(.unavailable))
        #expect(await f.requests() == 2)
        #expect(await f.load(policy: .forceNetwork, at: now.addingTimeInterval(60)).status == .live)
    }

    @Test func anAnswerForTheOldTokenIsNotKept() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        let tokens = f.tokens, id = f.profile.id
        f.server.onRequest = { try? tokens.save(token: "new-tok", for: id) }
        #expect(await f.load(at: now).status == .needsData(.unreachable))
        #expect(f.cache.loadWidgetLive(profileID: id, siteID: 3) == nil)
    }

    @Test func liveWidgetNeverServesANumberOlderThanTheWindowAsLive() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        _ = await f.load(at: now)
        #expect(await f.load(at: now.addingTimeInterval(299)).status == .live)
        #expect(await f.requests() == 1)

        #expect(await f.load(policy: .cacheOnly, at: now.addingTimeInterval(300)).status == .stale)
        f.server.counters = nil
        let stale = await f.load(at: now.addingTimeInterval(300))
        #expect(stale.status == .stale)
        #expect(stale.visitors == 7)
        #expect(stale.fetchedAt == now)
        #expect(await f.requests() == 2)
        // The clock was set back: the number seems to be from the future.
        #expect(await f.load(policy: .cacheOnly, at: now.addingTimeInterval(-60)).status == .stale)
    }

    /// iOS may leave the widget alone for a long time, so the timeline itself ends the live state.
    @Test func theTimelineTurnsALiveNumberStaleWhenTheWindowEnds() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        _ = await f.load(at: now)
        let later = now.addingTimeInterval(120)
        let timeline = await f.load(at: later).timeline(now: later, calendar: Self.utc)
        #expect(timeline.entries.map(\.date) == [later, now.addingTimeInterval(300), Self.midnight], "from midnight on with its date")
        #expect(timeline.entries.map(\.data.status) == [.live, .stale, .stale])
        #expect(timeline.entries.allSatisfy { $0.data.visitors == 7 && $0.data.fetchedAt == now })
        #expect(timeline.reload == later.addingTimeInterval(900))

        f.server.counters = nil
        let staleDate = now.addingTimeInterval(1000)
        let stale = await f.load(at: staleDate).timeline(now: staleDate, calendar: Self.utc)
        #expect(stale.entries.map(\.data.status) == [.stale, .stale])
        let beforeMidnight = Self.midnight.addingTimeInterval(-60)
        let late = LiveWidgetEntryData(
            profileID: UUID(), siteID: 3, siteName: "Shop", visitors: 7, fetchedAt: beforeMidnight, status: .live,
            deepLinkURL: DeepLinkRoute.overview(profileID: UUID()).url
        ).timeline(now: beforeMidnight, calendar: Self.utc)
        #expect(late.entries.map(\.date) == [beforeMidnight, Self.midnight, beforeMidnight.addingTimeInterval(300)])
        #expect(late.entries.map(\.data.status) == [.live, .live, .stale])
        #expect(stale.reload == staleDate.addingTimeInterval(900))
        #expect(WidgetDataLoader.demoLiveEntry(now: now).timeline(now: now).entries.map(\.data.status) == [.demo])
    }

    @Test func midnightDoesNotAgeANumber() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        _ = await f.load(at: Self.midnight.addingTimeInterval(-60))
        #expect(await f.load(at: Self.midnight.addingTimeInterval(60)).status == .live)
        #expect(await f.requests() == 1)
    }

    @Test func tokenProblemsUseTheUsualStates() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        f.server.counters = #"{"result":"error","message":"Unable to authenticate with the provided token."}"#
        #expect(await f.load(at: now).status == .needsData(.unreachable))
        #expect(await f.requests() == 1)
        try f.tokens.deleteToken(for: f.profile.id)
        #expect(await f.load(at: now).status == .needsData(.missingToken))
        #expect(await f.requests() == 1)
    }

    /// Without a token that is what's wrong, whatever the server said before.
    @Test func aMissingTokenIsNamedBeforeAnUnavailablePlugin() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        f.server.counters = Self.pluginOff
        _ = await f.load(at: now)
        try f.tokens.deleteToken(for: f.profile.id)
        #expect(await f.load(at: now.addingTimeInterval(900)).status == .needsData(.missingToken))
    }

    @Test func liveRefreshTargetRoundTripsAndAlwaysAsks() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        let target = WidgetRefreshTarget.live(profileID: f.profile.id, siteID: 3)
        #expect(target.parameters == "live|\(f.profile.id.uuidString)|3")
        #expect(WidgetRefreshTarget(parameters: target.parameters) == target)
        _ = await f.load(at: now)
        guard case let .live(entry) = await f.loader.refresh(target, now: now.addingTimeInterval(5)) else {
            Issue.record("Expected a live entry")
            return
        }
        #expect(entry.fetchedAt == now.addingTimeInterval(5))
        #expect(await f.requests() == 2)
    }

    @Test func demoLiveVisitorsNeedNoNetwork() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        let entry = await f.loader.loadLiveEntry(pinnedProfileID: DemoDataProvider.demoProfileID, pinnedSiteID: 2, now: now)
        #expect(entry.isDemo)
        #expect(entry.visitors == DemoDataProvider.liveVisitors(siteID: 2))
        #expect(await f.requests() == 0)
    }
}
