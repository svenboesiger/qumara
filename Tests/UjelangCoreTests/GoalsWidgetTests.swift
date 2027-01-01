import Foundation
import Testing
@testable import UjelangCore

/// N2.5: the goals widget's data.
@Suite("Goals Widget")
struct GoalsWidgetTests {
    private let now = Date(timeIntervalSince1970: 1_765_972_800) // 2025-12-17T12:00:00Z

    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    /// What the server answers; `nil` can't be reached.
    private final class Server: @unchecked Sendable {
        var summary: String? = #"{"nb_conversions":"14","nb_visits_converted":12,"conversion_rate":"3.5%","revenue":"120.5"}"#
        var goals: String? = #"{"1":{"idgoal":"1","name":"Signup"}}"#
        var overview = #"[{"idsite":"3","label":"Shop","main_url":"https://shop.example.com","nb_visits":9,"nb_pageviews":1,"nb_actions":1}]"#
        /// The sites the token can see.
        var sites: String? = #"[{"idsite":"3","name":"Shop","main_url":"https://shop.example.com"}]"#
        var onRequest: @Sendable () -> Void = {}
        var onSiteList: @Sendable () -> Void = {}

        func transport() -> MockHTTPTransport {
            MockHTTPTransport { [self] request in
                onRequest()
                let method = queryDictionary(from: request.url)["method"]
                if method == "SitesManager.getSitesWithAtLeastViewAccess" { onSiteList() }
                let body: String? = switch method {
                case "Goals.get": summary
                case "Goals.getGoals": goals
                case "MultiSites.getAll": overview
                case "SitesManager.getSitesWithAtLeastViewAccess": sites
                default: "[]"
                }
                guard let body else { throw URLError(.notConnectedToInternet) }
                return (Data(body.utf8), 200)
            }
        }
    }

    private static func failure(_ message: String) -> String {
        #"{"result":"error","message":"\#(message)"}"#
    }

    private struct Fixture {
        let container: TempContainer
        let registry: ProfileRegistry
        let cache: SnapshotCache
        let tokens: InMemoryTokenStore
        let profile: ServerProfile
        let server: Server
        let transport: MockHTTPTransport
        let loader: WidgetDataLoader

        func methods() async -> [String] {
            await transport.recordedRequests().compactMap { queryDictionary(from: $0.url)["method"] }
        }

        func load(_ siteID: Int? = 3, policy: WidgetLoadPolicy = .cacheIfFresh, at now: Date) async -> GoalsWidgetEntryData {
            await loader.loadGoalsEntry(pinnedProfileID: profile.id, pinnedSiteID: siteID, policy: policy, now: now)
        }
    }

    private func fixture(isShop: Bool? = false, currency: String? = "CHF", listsSite: Bool = true) throws -> Fixture {
        let container = makeTempContainer()
        let registry = ProfileRegistry(containerURL: container.url)
        let cache = SnapshotCache(containerURL: container.url)
        let tokens = InMemoryTokenStore()
        let profile = makeProfile(name: "Goals", baseURL: URL(string: "https://goals.example.com")!)
        try tokens.save(token: "goals-tok", for: profile.id)
        _ = try registry.upsert(profile, activate: true)
        if listsSite {
            try cache.saveSites([MatomoSite(id: 3, name: "Shop", mainURL: "", currency: currency, isEcommerce: isShop)], for: profile.id)
        }
        let server = Server()
        let transport = server.transport()
        let loader = WidgetDataLoader(
            profileRegistry: registry, snapshotCache: cache, tokenStore: tokens,
            apiClient: MatomoAPIClient(transport: transport), calendar: Self.utc
        )
        return Fixture(
            container: container, registry: registry, cache: cache, tokens: tokens, profile: profile,
            server: server, transport: transport, loader: loader
        )
    }

    @Test func goalsWidgetServesFreshCacheWithoutNetwork() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        let first = await f.load(at: now)
        #expect(first.status == .live)
        #expect(first.siteName == "Shop")
        #expect(first.conversionsToday == 14)
        #expect(first.conversionRate == 3.5)
        #expect(first.revenue == 120.5)
        #expect(first.shownRevenue == 120.5)
        #expect(first.currencyCode == "CHF")
        #expect(first.hasGoals)
        #expect(first.deepLinkURL == DeepLinkRoute.site(profileID: f.profile.id, siteID: 3).url)
        let request = try #require(await f.transport.recordedRequests().first)
        let query = queryDictionary(from: request.url)
        #expect(query["period"] == "day")
        #expect(query["date"] == "today")
        #expect(query["idSite"] == "3")
        #expect(await f.methods() == ["Goals.get"], "conversions prove that there are goals")

        let cached = await f.load(at: now.addingTimeInterval(299))
        #expect(cached == first)
        #expect(await f.methods().count == 1)
        let files = try FileManager.default.contentsOfDirectory(atPath: f.cache.snapshotsDirectoryURL.path)
        #expect(files.contains("widget-goals-\(f.profile.id.uuidString)-3.json"))

        // Older, or from the day before: asked again.
        _ = await f.load(at: now.addingTimeInterval(301))
        #expect(await f.methods().count == 2)
        let midnight = Date(timeIntervalSince1970: 1_766_016_000)
        _ = await f.load(at: midnight.addingTimeInterval(-60))
        _ = await f.load(at: midnight.addingTimeInterval(60))
        #expect(await f.methods().count == 4)
        // The refresh button always asks.
        _ = await f.loader.refresh(.goals(profileID: f.profile.id, siteID: 3), now: midnight.addingTimeInterval(61))
        #expect(await f.methods().count == 5)
    }

    @Test func goalsWidgetNoDataWhenTokenMissing() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        try f.tokens.deleteToken(for: f.profile.id)
        let entry = await f.load(at: now)
        #expect(entry.status == .needsData(.missingToken))
        #expect(entry.siteName == "Shop")
        #expect(entry.deepLinkURL == DeepLinkRoute.overview(profileID: f.profile.id).url)
        #expect(await f.methods().isEmpty)
    }

    @Test func goalsRefreshTargetRoundTrips() {
        let id = UUID()
        let target = WidgetRefreshTarget.goals(profileID: id, siteID: 12)
        #expect(target.parameters == "goals|\(id.uuidString)|12")
        #expect(WidgetRefreshTarget(parameters: target.parameters) == target)
        #expect(WidgetRefreshTarget(parameters: "goals|\(id.uuidString)|-") == nil)
        #expect(WidgetRefreshTarget(parameters: "goals|\(id.uuidString)|1|1") == nil)
    }

    @Test func noConversionsYetIsNotNoGoals() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        f.server.summary = #"{"nb_conversions":0,"nb_visits_converted":0,"conversion_rate":0,"revenue":0}"#
        let entry = await f.load(at: now)
        #expect(entry.hasGoals)
        #expect(entry.conversionsToday == 0)
        #expect(entry.shownRevenue == nil)
        #expect(await f.methods() == ["Goals.get", "Goals.getGoals"])

        // The answer is kept for a day.
        _ = await f.load(at: now.addingTimeInterval(23 * 3600))
        #expect(await f.methods().filter { $0 == "Goals.getGoals" }.count == 1)
        _ = await f.load(at: now.addingTimeInterval(24 * 3600))
        #expect(await f.methods().filter { $0 == "Goals.getGoals" }.count == 2)
    }

    @Test func aSiteWithoutGoalsSaysSoAndIsAskedOncePerDay() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        f.server.summary = "[]"
        f.server.goals = "[]"
        let entry = await f.load(at: now)
        #expect(entry.status == .live)
        #expect(!entry.hasGoals)
        #expect(await f.load(at: now.addingTimeInterval(20 * 3600)).hasGoals == false)
        #expect(await f.methods() == ["Goals.get", "Goals.getGoals"])
        // A goal was added since.
        f.server.goals = #"[{"idgoal":1,"name":"New"}]"#
        #expect(await f.load(at: now.addingTimeInterval(25 * 3600)).hasGoals)
    }

    @Test func anUnknownGoalListShowsZeroAndIsAskedAgain() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        f.server.summary = #"{"nb_conversions":0}"#
        f.server.goals = nil
        let entry = await f.load(at: now)
        #expect(entry.status == .live)
        #expect(entry.hasGoals)
        #expect(entry.conversionsToday == 0)
        f.server.goals = "[]"
        #expect(await f.load(at: now.addingTimeInterval(400)).hasGoals == false)
    }

    /// Orders count as conversions, so a shop without goals has something to count.
    @Test func aShopWithoutGoalsShowsZero() async throws {
        let f = try fixture(isShop: true)
        defer { f.container.cleanup() }
        f.server.summary = #"{"nb_conversions":0}"#
        f.server.goals = "[]"
        #expect(await f.load(at: now).hasGoals)
        #expect(await f.methods() == ["Goals.get"])
    }

    @Test func aServerWithoutTheGoalsPluginSaysNoGoalsAndIsLeftAloneForHours() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        f.server.summary = Self.failure("The plugin Goals is not enabled.")
        let entry = await f.load(at: now)
        #expect(entry.status == .live)
        #expect(!entry.hasGoals)
        #expect(await f.load(at: now.addingTimeInterval(2 * 3600)).hasGoals == false)
        #expect(await f.methods() == ["Goals.get", Self.siteList], "and whether the token still sees the site")
        f.server.summary = #"{"nb_conversions":2}"#
        #expect(await f.load(at: now.addingTimeInterval(WidgetDataLoader.unavailableRetryInterval)).conversionsToday == 2)
    }

    private static let siteList = "SitesManager.getSitesWithAtLeastViewAccess"
    private static let noAccess = failure("You can't access this resource as it requires 'view' access for the website id = 3.")

    /// One passing error doesn't replace good numbers.
    @Test func theFirstRefusalOfTheDayKeepsTheNumber() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        _ = await f.load(at: now)
        f.server.summary = Self.failure("The plugin Goals is not enabled.")
        let first = now.addingTimeInterval(1800)
        let kept = await f.load(at: first)
        #expect(kept.status == .stale)
        #expect(kept.hasGoals)
        #expect(kept.conversionsToday == 14)
        #expect(kept.revenue == 120.5)
        #expect(kept.fetchedAt == now)
        let count = await f.methods().count
        // The reload right after a refresh doesn't count as a second try.
        #expect(await f.load(at: first.addingTimeInterval(1)) == kept)
        #expect(await f.methods().count == count)

        // An answer in between: the next refusal is a first one again.
        f.server.summary = #"{"nb_conversions":15}"#
        #expect(await f.load(at: first.addingTimeInterval(900)).conversionsToday == 15)
        f.server.summary = Self.noAccess
        #expect(await f.load(at: first.addingTimeInterval(1800)).conversionsToday == 15)

        // The second in a row starts the long wait. The number stays in the file.
        let second = first.addingTimeInterval(2700)
        #expect(await f.load(at: second).hasGoals == false)
        #expect(f.cache.loadWidgetGoals(profileID: f.profile.id, siteID: 3)?.conversionsToday == 15)
        let asked = await f.methods().count
        #expect(await f.load(at: second.addingTimeInterval(2 * 3600)).hasGoals == false)
        #expect(await f.methods().count == asked)
        #expect(await f.load(at: second.addingTimeInterval(WidgetDataLoader.unavailableRetryInterval)).hasGoals == false)
        #expect(await f.methods().count > asked)
    }

    /// At midnight "today" becomes another day, even when iOS leaves the widget alone.
    @Test func theTimelineMarksTheNumberAtMidnight() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        let entry = await f.load(at: now)
        let timeline = entry.timeline(now: now, calendar: Self.utc)
        #expect(timeline.entries.map(\.date) == [now, Date(timeIntervalSince1970: 1_766_016_000)])
        #expect(timeline.entries.map(\.data.status) == [.live, .stale])
        #expect(timeline.entries.last?.data.conversionsToday == 14)
        #expect(timeline.entries.last?.data.fetchedAt == now)
        #expect(timeline.reload == now.addingTimeInterval(1800))
        f.server.summary = nil
        let later = now.addingTimeInterval(3600)
        #expect(await f.load(at: later).timeline(now: later, calendar: Self.utc).reload == later.addingTimeInterval(900))

        // Nothing to mark: sample data, no goals, no data.
        #expect(WidgetDataLoader.demoGoalsEntry(now: now).timeline(now: now, calendar: Self.utc).entries.count == 1)
        #expect(WidgetDataLoader.demoGoalsEntry(siteID: 3, now: now).timeline(now: now, calendar: Self.utc).entries.count == 1)
    }

    @Test func yesterdaysNumberDoesNotOutliveARefusal() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        _ = await f.load(at: now)
        f.server.summary = Self.failure("The plugin Goals is not enabled.")
        #expect(await f.load(at: now.addingTimeInterval(24 * 3600)).hasGoals == false)
    }

    /// Matomo 4 answers a refused token like a missing permission.
    @Test(arguments: ["[]", #"[{"idsite":"8","name":"Other","main_url":""}]"#, noAccess, nil])
    func aTokenThatNoLongerSeesTheSiteIsNotNoGoals(sites: String?) async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        f.server.summary = Self.noAccess
        f.server.sites = sites
        let entry = await f.load(at: now)
        #expect(entry.status == .needsData(.unreachable))
        #expect(entry.hasGoals)
        #expect(await f.methods() == ["Goals.get", Self.siteList])
        #expect(f.cache.loadWidgetGoals(profileID: f.profile.id, siteID: 3) == nil)

        // With a good number: kept as it was.
        f.cache.clearTokenRefusal(for: f.profile.id) // see TokenRefusalTests
        f.cache.clearSiteRefusal(for: f.profile.id, siteID: 3)
        f.server.summary = #"{"nb_conversions":7}"#
        _ = await f.load(at: now)
        let stored = f.cache.loadWidgetGoals(profileID: f.profile.id, siteID: 3)
        f.server.summary = Self.noAccess
        for hours in 1 ... 3 {
            let stale = await f.load(at: now.addingTimeInterval(Double(hours) * 3600))
            #expect(stale.status == .stale)
            #expect(stale.conversionsToday == 7)
        }
        #expect(f.cache.loadWidgetGoals(profileID: f.profile.id, siteID: 3) == stored)
    }

    @Test func noGoalsIsNotShownWithoutATokenOrWithARefusedOne() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        f.server.summary = "[]"
        f.server.goals = "[]"
        #expect(await f.load(at: now).hasGoals == false)
        f.server.summary = Self.noAccess
        f.server.sites = "[]"
        #expect(await f.load(at: now.addingTimeInterval(25 * 3600)).status == .needsData(.unreachable))
        try f.tokens.deleteToken(for: f.profile.id)
        #expect(await f.load(at: now.addingTimeInterval(60)).status == .needsData(.missingToken))
    }

    @Test func aTapAsksEvenWhileTheServerIsLeftAloneButOncePerMinute() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        let target = WidgetRefreshTarget.goals(profileID: f.profile.id, siteID: 3)
        f.server.summary = Self.failure("The plugin Goals is not enabled.")
        _ = await f.load(at: now)
        #expect(await f.methods().count == 2)
        _ = await f.loader.refresh(target, now: now.addingTimeInterval(59))
        #expect(await f.methods().count == 2)
        f.server.summary = "[]"
        f.server.goals = "[]"
        #expect(await f.loader.refresh(target, now: now.addingTimeInterval(60)).goals?.hasGoals == false)
        #expect(await f.methods().count == 4)

        // The same for a site without goals: a tap asks for the list, too.
        f.server.goals = #"[{"idgoal":1,"name":"New"}]"#
        #expect(await f.loader.refresh(target, now: now.addingTimeInterval(119)).goals?.hasGoals == false)
        #expect(await f.loader.refresh(target, now: now.addingTimeInterval(120)).goals?.hasGoals == true)
    }

    /// The server is edited while its answer is on the way.
    @Test(arguments: [true, false])
    func anAnswerOfTheOldAddressOrTokenIsNotKept(changesToken: Bool) async throws {
        let f = try fixture(listsSite: false)
        defer { f.container.cleanup() }
        let registry = f.registry, tokens = f.tokens, profile = f.profile
        let edited = ServerProfile(
            id: profile.id, name: profile.name, baseURL: URL(string: "https://new.example.com")!, authStyle: profile.authStyle,
            allowInsecureHTTP: false, createdAt: profile.createdAt
        )
        let edit: @Sendable () -> Void = {
            if changesToken {
                try? tokens.save(token: "new-tok", for: profile.id)
            } else {
                _ = try? registry.upsert(edited, activate: true)
            }
        }
        f.server.onRequest = edit
        #expect(await f.load(at: now).conversionsToday == 0)
        #expect(f.cache.loadWidgetGoals(profileID: profile.id, siteID: 3) == nil)

        // Only the site list is asked for after the edit's check: the busiest site isn't known.
        try tokens.save(token: "goals-tok", for: profile.id)
        _ = try registry.upsert(profile, activate: true)
        f.server.overview = "[]"
        f.server.onRequest = {}
        f.server.onSiteList = edit
        _ = await f.load(nil, at: now)
        #expect(await f.methods().last == Self.siteList)
        #expect(f.cache.loadSites(for: profile.id).isEmpty)
    }

    @Test func aRefusedTokenAndAnUnreachableServerUseTheUsualStates() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        f.server.summary = Self.failure("Unable to authenticate with the provided token.")
        #expect(await f.load(at: now).status == .needsData(.unreachable))
        #expect(await f.methods() == ["Goals.get"], "nothing more is asked with a refused token")

        f.cache.clearTokenRefusal(for: f.profile.id) // see TokenRefusalTests
        f.server.summary = #"{"nb_conversions":7}"#
        #expect(await f.load(at: now).status == .live)
        f.server.summary = nil
        let stale = await f.load(at: now.addingTimeInterval(3600))
        #expect(stale.status == .stale)
        #expect(stale.conversionsToday == 7)
        #expect(stale.fetchedAt == now)
        let count = await f.methods().count
        #expect(await f.load(policy: .cacheOnly, at: now.addingTimeInterval(3600)).status == .stale)
        #expect(await f.methods().count == count)
    }

    @Test func revenueNeedsAnAmountAndACurrency() async throws {
        let unknown = try fixture(currency: nil)
        defer { unknown.container.cleanup() }
        let entry = await unknown.load(at: now)
        #expect(entry.revenue == 120.5)
        #expect(entry.shownRevenue == nil)

        let none = try fixture()
        defer { none.container.cleanup() }
        none.server.summary = #"{"nb_conversions":3,"revenue":0}"#
        #expect(await none.load(at: now).shownRevenue == nil)
    }

    /// The app asked the same a moment ago, or knows the site's goals.
    @Test func theDashboardsGoalsAreUsed() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        func save(_ goals: [MatomoGoal], _ conversions: Int?, at date: Date) throws {
            try f.cache.saveGoals(GoalsSnapshot(
                profileID: f.profile.id, siteID: 3, range: .preset(.today), goals: goals,
                overall: conversions.map { GoalSummary(conversions: $0, visitsConverted: nil, conversionRate: FlexiblePercent(1.5), revenue: nil) },
                fetchedAt: date
            ))
        }
        try save([MatomoGoal(id: 1, name: "Signup")], 6, at: now.addingTimeInterval(-60))
        let entry = await f.load(at: now)
        #expect(entry.status == .live)
        #expect(entry.conversionsToday == 6)
        #expect(entry.conversionRate == 1.5)
        #expect(await f.methods().isEmpty)
        // Too old for the number, but not for the goals.
        f.server.summary = #"{"nb_conversions":0}"#
        #expect(await f.load(at: now.addingTimeInterval(3600)).hasGoals)
        #expect(await f.methods() == ["Goals.get"])
        // The app's newer answer replaces the widget's.
        try save([], nil, at: now.addingTimeInterval(7200))
        #expect(await f.load(at: now.addingTimeInterval(7300)).hasGoals == false)
        #expect(await f.methods() == ["Goals.get"])
    }

    @Test func withoutAChosenSiteTheBusiestOneIsShown() async throws {
        let f = try fixture(listsSite: false)
        defer { f.container.cleanup() }
        let entry = await f.load(nil, at: now)
        #expect(entry.siteID == 3)
        #expect(entry.siteName == "Shop")
        #expect(await f.methods() == ["MultiSites.getAll", "Goals.get"])
        #expect(await f.load(nil, at: now.addingTimeInterval(10)) == entry)

        let empty = try fixture(listsSite: false)
        defer { empty.container.cleanup() }
        empty.server.overview = "[]"
        empty.server.sites = "[]"
        #expect(await empty.load(nil, at: now).status == .needsData(.noSites))
    }

    @Test func aServerDeletedDuringTheRequestLeavesNoFile() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        let registry = f.registry, id = f.profile.id, cache = f.cache, tokens = f.tokens
        f.server.onRequest = { _ = try? registry.deleteProfile(id: id, tokenStore: tokens, snapshotCache: cache) }
        _ = await f.load(at: now)
        #expect(cache.loadWidgetGoals(profileID: id, siteID: 3) == nil)
    }

    @Test func demoGoalsNeedNoNetwork() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        let entry = await f.loader.loadGoalsEntry(pinnedProfileID: DemoDataProvider.demoProfileID, pinnedSiteID: 1, now: now)
        #expect(entry == WidgetDataLoader.demoGoalsEntry(siteID: 1, now: now))
        #expect(entry.isDemo)
        let overall = DemoDataProvider.goalsSnapshot(siteID: 1, range: .preset(.today), now: now).overall
        #expect(entry.conversionsToday == overall?.conversions)
        #expect(entry.shownRevenue == overall?.revenue)
        #expect(WidgetDataLoader.demoGoalsEntry(siteID: 3, now: now).hasGoals == false)
        #expect(await f.methods().isEmpty)
    }
}

private extension WidgetRefreshResult {
    var goals: GoalsWidgetEntryData? {
        if case let .goals(entry) = self { entry } else { nil }
    }
}
