import Foundation
import Testing
@testable import UjelangCore

/// P1.4: the answers behind the Siri / Shortcuts actions for live visitors, top pages and the site summary.
@Suite("Site Insight Answers")
struct SiteInsightAnswersTests {
    private let now = Date(timeIntervalSince1970: 1_765_972_800) // 2025-12-17T12:00:00Z
    private let en = Locale(identifier: "en_US")

    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private static let pluginOff = #"{"result":"error","message":"The plugin Live is not enabled."}"#
    private static let noAccess = #"{"result":"error","message":"You can't access this resource as it requires 'view' access for the website id = 99."}"#

    private final class Server: @unchecked Sendable {
        /// `nil` can't be reached.
        var counters: String? = #"[{"visits":"9","actions":"30","visitors":"9","visitsConverted":"0"}]"#
        var pages: String? = """
        [{"label":"/pricing","nb_hits":312},{"label":"Others","nb_hits":250},{"label":"/blog","nb_hits":200},\
        {"label":"/about","nb_hits":"90"},{"label":"/contact","nb_hits":10}]
        """
        /// The whole server can't be reached.
        var isDown = false
        /// The server refuses the token for everything.
        var refusesToken = false
        /// The sites the token can see.
        var sites = #"[{"idsite":"3","name":"Shop","main_url":"https://shop.example.com"}]"#

        func transport() -> MockHTTPTransport {
            MockHTTPTransport { [self] request in
                if isDown { throw URLError(.notConnectedToInternet) }
                if refusesToken {
                    return (Data(#"{"result":"error","message":"Unable to authenticate with the provided token."}"#.utf8), 200)
                }
                let query = queryDictionary(from: request.url)
                let isKnownSite = query["idSite"] == "3"
                switch query["method"] {
                case "SitesManager.getSitesWithAtLeastViewAccess":
                    return (Data(sites.utf8), 200)
                case _ where !isKnownSite:
                    return (Data(SiteInsightAnswersTests.noAccess.utf8), 200)
                case "Live.getCounters":
                    guard let counters else { throw URLError(.notConnectedToInternet) }
                    return (Data(counters.utf8), 200)
                case "Actions.getPageUrls":
                    guard let pages else { throw URLError(.notConnectedToInternet) }
                    return (Data(pages.utf8), 200)
                case "VisitsSummary.get":
                    if query["period"] == "day" {
                        return (Data(#"{"2025-12-16":{"nb_visits":120},"2025-12-17":{"nb_visits":155}}"#.utf8), 200)
                    }
                    return (Data(#"{"nb_visits":"1284","nb_uniq_visitors":980,"nb_actions":4901}"#.utf8), 200)
                case "Referrers.getWebsites":
                    return (Data(#"[{"label":"news.example.org","nb_visits":95}]"#.utf8), 200)
                default:
                    return (Data("[]".utf8), 200)
                }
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

        func requests() async -> [[String: String]] {
            await transport.recordedRequests().map { queryDictionary(from: $0.url) }
        }
    }

    private func fixture() throws -> Fixture {
        let container = makeTempContainer()
        let registry = ProfileRegistry(containerURL: container.url)
        let cache = SnapshotCache(containerURL: container.url)
        let tokens = InMemoryTokenStore()
        let profile = makeProfile(name: "Insights", baseURL: URL(string: "https://insights.example.com")!)
        try tokens.save(token: "insight-tok", for: profile.id)
        _ = try registry.upsert(profile, activate: true)
        try cache.saveSites([MatomoSite(id: 3, name: "Shop", mainURL: "")], for: profile.id)
        let server = Server()
        let transport = server.transport()
        let loader = WidgetDataLoader(
            profileRegistry: registry, snapshotCache: cache, tokenStore: tokens,
            apiClient: MatomoAPIClient(transport: transport), calendar: Self.utc
        )
        return Fixture(container: container, cache: cache, tokens: tokens, profile: profile, server: server, transport: transport, loader: loader)
    }

    private func dashboard(profileID: UUID, visits: Int, fetchedAt: Date, preset: DatePreset = .last7) -> SiteDashboardSnapshot {
        SiteDashboardSnapshot(
            profileID: profileID, siteID: 3, range: .preset(preset),
            summary: VisitsSummary(visits: visits), actionsSummary: nil, sparkline: [],
            topPages: [RankedRow(id: "p1", label: "/cached", value: 40)],
            topReferrers: [RankedRow(id: "r1", label: "cached.example.org", value: 12)],
            topCountries: [], fetchedAt: fetchedAt
        )
    }

    // MARK: - Live visitors

    @Test func liveAnswerNeverSpeaksACachedNumber() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        // A number the widget would still show as live.
        try f.cache.saveWidgetLive(
            WidgetLiveSnapshot(profileID: f.profile.id, siteID: 3, visitors: 7, fetchedAt: now.addingTimeInterval(-60))
        )

        f.server.counters = nil
        let offline = await f.loader.liveVisitors(profileID: f.profile.id, siteID: 3, now: now)
        #expect(offline.visitors == nil)
        #expect(offline.status == .needsData(.unreachable))
        #expect(offline.siteName == "Shop")
        #expect(offline.dialog(locale: en) == "Qumara couldn't reach your Matomo server. Try again later.")

        // A fresh cached number is not served either: the server is asked.
        f.server.counters = #"[{"visits":"9","actions":"30","visitors":"9","visitsConverted":"0"}]"#
        let before = await f.requests().count
        let live = await f.loader.liveVisitors(profileID: f.profile.id, siteID: 3, now: now.addingTimeInterval(30))
        #expect(await f.requests().count == before + 1)
        #expect(live.visitors == 9)
        #expect(live.status == .live)
        #expect(live.dialog(locale: en) == "Shop: 9 visitors in the last 30 minutes.")

        let one = LiveVisitorsAnswer(siteID: 3, siteName: "Shop", visitors: 1, status: .live)
        #expect(one.dialog(locale: en) == "Shop: 1 visitor in the last 30 minutes.")
        // Without a number there is nothing to speak, whatever the status says.
        let empty = LiveVisitorsAnswer(siteID: 3, siteName: "Shop", visitors: nil, status: .live)
        #expect(empty.dialog(locale: en) == "Qumara couldn't reach your Matomo server. Try again later.")
    }

    @Test func liveAnswerSaysWhenTheServerHasNoLiveData() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        f.server.counters = Self.pluginOff

        let answer = await f.loader.liveVisitors(profileID: f.profile.id, siteID: 3, now: now)
        #expect(answer.visitors == nil)
        #expect(answer.status == .needsData(.unavailable))
        #expect(answer.dialog(locale: en) == "Live data is not available on this server.")
    }

    @Test func liveAnswerInDemoModeIsFlagged() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        let demo = await f.loader.liveVisitors(profileID: DemoDataProvider.demoProfileID, siteID: 1, now: now)
        #expect(demo.status == .demo)
        #expect(demo.visitors == DemoDataProvider.liveVisitors(siteID: 1))
        #expect(demo.dialog(locale: en) == "Demo data. Alpenblog: 12 visitors in the last 30 minutes.")
        #expect(await f.requests().isEmpty)
    }

    // MARK: - Top pages

    @Test func topPagesDialogNamesThreeAndSkipsSummaryRow() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }

        let answer = await f.loader.topPages(profileID: f.profile.id, siteID: 3, period: .week, now: now)
        #expect(answer.status == .live)
        #expect(answer.period == .week)
        #expect(answer.pages.count == 5)
        #expect(answer.names == ["/pricing", "/blog", "/about", "/contact"])
        #expect(answer.dialog(locale: en)
            == "Top pages of Shop this week: /pricing with 312 views, /blog with 200 views, /about with 90 views.")

        let request = try #require(await f.requests().last)
        #expect(request["method"] == "Actions.getPageUrls")
        #expect(request["period"] == "week")
        #expect(request["date"] == "today")
        #expect(request["filter_limit"] == "5")
        #expect(request["idSite"] == "3")

        func dialog(_ period: WidgetPeriod, _ pages: [RankedRow], status: SiteVisitsAnswer.Status = .live) -> String {
            TopPagesAnswer(siteID: 1, siteName: "Alpenblog", period: period, pages: pages, status: status).dialog(locale: en)
        }
        let rows = [RankedRow(id: "a", label: "/pricing", value: 1_312), RankedRow(id: "b", label: "/one", value: 1)]
        #expect(dialog(.day, rows) == "Top pages of Alpenblog today: /pricing with 1,312 views, /one with 1 view.")
        #expect(dialog(.month, rows) == "Top pages of Alpenblog this month: /pricing with 1,312 views, /one with 1 view.")
        #expect(dialog(.last7, rows) == "Top pages of Alpenblog in the last 7 days: /pricing with 1,312 views, /one with 1 view.")
        #expect(dialog(.last30, rows) == "Top pages of Alpenblog in the last 30 days: /pricing with 1,312 views, /one with 1 view.")
        #expect(dialog(.day, rows, status: .demo) == "Demo data. Top pages of Alpenblog today: /pricing with 1,312 views, /one with 1 view.")
        #expect(dialog(.day, [RankedRow(id: "o", label: "Others", value: 9)]) == "Alpenblog has no page views in this period.")
        #expect(dialog(.day, []) == "Alpenblog has no page views in this period.")

        f.server.pages = nil
        let offline = await f.loader.topPages(profileID: f.profile.id, siteID: 3, period: .day, now: now)
        #expect(offline.status == .needsData(.unreachable))
        #expect(offline.pages.isEmpty)
        #expect(offline.dialog(locale: en) == "Qumara couldn't reach your Matomo server. Try again later.")
    }

    // MARK: - Summary

    @Test func summaryUsesCacheYoungerThanAnHour() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }

        try f.cache.saveDashboard(dashboard(profileID: f.profile.id, visits: 640, fetchedAt: now.addingTimeInterval(-59 * 60)))
        let cached = await f.loader.siteSummary(profileID: f.profile.id, siteID: 3, locale: en, now: now)
        #expect(await f.requests().isEmpty)
        #expect(cached.status == .live)
        #expect(cached.sentences == ["640 visits", "Page 1: /cached with 40 pageviews", "Referrer 1: cached.example.org with 12 visits"])
        #expect(cached.dialog()
            == "Shop in the last 7 days: 640 visits. Page 1: /cached with 40 pageviews. Referrer 1: cached.example.org with 12 visits.")

        // An hour old: the server is asked, and the app's own dashboard file stays as it is.
        try f.cache.saveDashboard(dashboard(profileID: f.profile.id, visits: 640, fetchedAt: now.addingTimeInterval(-60 * 60)))
        let fetched = await f.loader.siteSummary(profileID: f.profile.id, siteID: 3, locale: en, now: now)
        #expect(fetched.status == .live)
        #expect(fetched.sentences.first == "1,284 visits")
        #expect(fetched.sentences.last == "Referrer 1: news.example.org with 95 visits")
        #expect(await f.requests().contains { $0["method"] == "VisitsSummary.get" && $0["date"] == "last7" })
        #expect(f.cache.loadDashboard(profileID: f.profile.id, siteID: 3, preset: .last7)?.summary.visits == 640)

        // An old file is not read out when the server can't be reached.
        f.server.isDown = true
        let offline = await f.loader.siteSummary(profileID: f.profile.id, siteID: 3, locale: en, now: now)
        #expect(offline.status == .needsData(.unreachable))
        #expect(offline.sentences.isEmpty)
        #expect(offline.dialog() == "Qumara couldn't reach your Matomo server. Try again later.")
    }

    @Test func summaryAnswersInDemoMode() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }

        let demo = await f.loader.siteSummary(profileID: DemoDataProvider.demoProfileID, siteID: 1, locale: en, now: now)
        #expect(demo.status == .demo)
        #expect(demo.siteName == "Alpenblog")
        let briefing = SiteBriefing.make(
            siteName: "Alpenblog", rangeTitle: "Last 7 Days", segmentName: nil,
            snapshot: DemoDataProvider.dashboardSnapshot(siteID: 1, preset: .last7, now: now),
            movers: nil, goals: nil, locale: en
        )
        #expect(demo.sentences == briefing.headline.map(\.text))
        #expect(demo.sentences.count == 3)
        #expect(demo.dialog() == "Demo data. Alpenblog in the last 7 days: " + demo.sentences.joined(separator: ". ") + ".")
        #expect(await f.requests().isEmpty)
    }

    // MARK: - Report (P3.2)

    @Test func reportUsesCacheYoungerThanAnHour() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        try f.cache.saveSites(
            [MatomoSite(id: 3, name: "Shop", mainURL: "https://shop.example.com", currency: "CHF")], for: f.profile.id
        )

        try f.cache.saveDashboard(
            dashboard(profileID: f.profile.id, visits: 640, fetchedAt: now.addingTimeInterval(-59 * 60), preset: .last30)
        )
        let cached = await f.loader.reportSnapshot(profileID: f.profile.id, siteID: 3, preset: .last30, now: now)
        #expect(await f.requests().isEmpty)
        #expect(cached.status == .live)
        #expect(cached.snapshot?.summary.visits == 640)
        #expect(cached.problem == nil)
        #expect(cached.site.name == "Shop")
        #expect(cached.site.displayHost == "shop.example.com")
        #expect(cached.site.currency == "CHF")

        // The copy of another period is not this report's, and nothing is asked for with a segment.
        let other = await f.loader.reportSnapshot(profileID: f.profile.id, siteID: 3, preset: .month, now: now)
        #expect(other.status == .live)
        #expect(other.snapshot?.summary.visits == 1_284)
        #expect(other.snapshot?.range == .preset(.month))
        #expect(other.snapshot?.segment == nil)
        #expect(await f.requests().contains { $0["method"] == "VisitsSummary.get" && $0["period"] == "month" })
        #expect(await f.requests().allSatisfy { $0["segment"] == nil })

        // An hour old: the server is asked, and the app's own dashboard file stays as it is.
        try f.cache.saveDashboard(
            dashboard(profileID: f.profile.id, visits: 640, fetchedAt: now.addingTimeInterval(-60 * 60), preset: .last30)
        )
        let fetched = await f.loader.reportSnapshot(profileID: f.profile.id, siteID: 3, preset: .last30, now: now)
        #expect(fetched.status == .live)
        #expect(fetched.snapshot?.summary.visits == 1_284)
        #expect(await f.requests().contains { $0["method"] == "VisitsSummary.get" && $0["date"] == "last30" })
        #expect(f.cache.loadDashboard(profileID: f.profile.id, siteID: 3, preset: .last30)?.summary.visits == 640)
    }

    @Test func reportFromAnOlderCopySaysSoAndADayOldOneIsNotUsed() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        f.server.isDown = true

        // The server can't be reached: the copy of three hours ago makes the report, marked as older.
        let copied = now.addingTimeInterval(-3 * 60 * 60)
        try f.cache.saveDashboard(dashboard(profileID: f.profile.id, visits: 640, fetchedAt: copied, preset: .last30))
        let stale = await f.loader.reportSnapshot(profileID: f.profile.id, siteID: 3, preset: .last30, now: now)
        #expect(stale.status == .stale)
        #expect(stale.snapshot?.summary.visits == 640)
        #expect(stale.snapshot?.fetchedAt == copied)
        #expect(stale.problem == nil)

        // A day old: its "last 30 days" are other days than the report's. No report.
        try f.cache.saveDashboard(
            dashboard(profileID: f.profile.id, visits: 640, fetchedAt: now.addingTimeInterval(-24 * 60 * 60), preset: .last30)
        )
        let offline = await f.loader.reportSnapshot(profileID: f.profile.id, siteID: 3, preset: .last30, now: now)
        #expect(offline.status == .needsData(.unreachable))
        #expect(offline.snapshot == nil)
        #expect(offline.problem == "Qumara couldn't reach your Matomo server. Try again later.")
    }

    @Test func reportNeverUsesTheCopyOfAnotherDay() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        // Five past midnight on the first of the month, as a monthly automation runs; the app's copy of "This
        // Month" is of 23:30, and so of last month.
        let midnight = Date(timeIntervalSince1970: 1_767_225_900) // 2026-01-01T00:05:00Z
        let copied = midnight.addingTimeInterval(-35 * 60)
        try f.cache.saveDashboard(dashboard(profileID: f.profile.id, visits: 640, fetchedAt: copied, preset: .month))

        // Younger than an hour, but of yesterday: the server is asked.
        let fetched = await f.loader.reportSnapshot(profileID: f.profile.id, siteID: 3, preset: .month, now: midnight)
        #expect(fetched.status == .live)
        #expect(fetched.snapshot?.summary.visits == 1_284)
        #expect(await f.requests().contains { $0["method"] == "VisitsSummary.get" && $0["period"] == "month" })

        // And when the server can't be reached, yesterday's copy does not stand in: no report.
        f.server.isDown = true
        let offline = await f.loader.reportSnapshot(profileID: f.profile.id, siteID: 3, preset: .month, now: midnight)
        #expect(offline.status == .needsData(.unreachable))
        #expect(offline.snapshot == nil)

        // A copy of the same day does both, as before.
        let sameDay = midnight.addingTimeInterval(60)
        try f.cache.saveDashboard(dashboard(profileID: f.profile.id, visits: 641, fetchedAt: sameDay, preset: .month))
        let later = sameDay.addingTimeInterval(3 * 60 * 60)
        let stale = await f.loader.reportSnapshot(profileID: f.profile.id, siteID: 3, preset: .month, now: later)
        #expect(stale.status == .stale)
        #expect(stale.snapshot?.summary.visits == 641)
    }

    @Test func summaryNeverReadsOutTheCopyOfAnotherDay() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        let midnight = Date(timeIntervalSince1970: 1_767_225_900) // 2026-01-01T00:05:00Z
        try f.cache.saveDashboard(dashboard(profileID: f.profile.id, visits: 640, fetchedAt: midnight.addingTimeInterval(-35 * 60)))

        // Yesterday's "last 7 days" are other days: the server is asked.
        let fetched = await f.loader.siteSummary(profileID: f.profile.id, siteID: 3, locale: en, now: midnight)
        #expect(fetched.status == .live)
        #expect(fetched.sentences.first == "1,284 visits")
    }

    @Test func reportMakesNoReportFromACopyAfterARefusedToken() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        try f.cache.saveDashboard(
            dashboard(profileID: f.profile.id, visits: 640, fetchedAt: now.addingTimeInterval(-3 * 60 * 60), preset: .last30)
        )
        f.server.refusesToken = true

        // The server refuses the token: the app's copy of three hours ago does not make a report.
        let refused = await f.loader.reportSnapshot(profileID: f.profile.id, siteID: 3, preset: .last30, now: now)
        #expect(refused.status == .needsData(.unreachable))
        #expect(refused.snapshot == nil)
        let sent = await f.requests().count
        #expect(sent > 0)

        // Nor later, while nothing is sent to the server that refused.
        let again = await f.loader.reportSnapshot(
            profileID: f.profile.id, siteID: 3, preset: .last30, now: now.addingTimeInterval(30 * 60)
        )
        #expect(again.status == .needsData(.unreachable))
        #expect(again.snapshot == nil)
        #expect(again.problem == "Qumara couldn't reach your Matomo server. Try again later.")
        #expect(await f.requests().count == sent)

        // Nor from a copy of the last hour, which the app made before the server refused. (Saving a dashboard
        // forgets the refusal, so it is put back.)
        let refusedAt = try #require(f.cache.loadTokenRefusal(for: f.profile.id))
        try f.cache.saveDashboard(
            dashboard(profileID: f.profile.id, visits: 640, fetchedAt: now.addingTimeInterval(-10 * 60), preset: .last30)
        )
        f.cache.saveTokenRefusal(for: f.profile.id, at: refusedAt)
        let fresh = await f.loader.reportSnapshot(profileID: f.profile.id, siteID: 3, preset: .last30, now: now)
        #expect(fresh.status == .needsData(.unreachable))
        #expect(fresh.snapshot == nil)
        #expect(await f.requests().count == sent)
    }

    @Test func topPagesSendNothingMoreAfterARefusedToken() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        f.server.refusesToken = true

        let refused = await f.loader.topPages(profileID: f.profile.id, siteID: 3, period: .last7, now: now)
        #expect(refused.status == .needsData(.unreachable))
        #expect(refused.pages.isEmpty)
        let sent = await f.requests().count
        #expect(sent > 0)

        // Matomo locks an address out after too many refused requests: nothing is sent for an hour.
        let again = await f.loader.topPages(profileID: f.profile.id, siteID: 3, period: .last7, now: now.addingTimeInterval(59 * 60))
        #expect(again.status == .needsData(.unreachable))
        #expect(again.pages.isEmpty)
        #expect(await f.requests().count == sent)
    }

    @Test func summarySendsNothingMoreAfterARefusedToken() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        f.server.refusesToken = true

        let refused = await f.loader.siteSummary(profileID: f.profile.id, siteID: 3, locale: en, now: now)
        #expect(refused.status == .needsData(.unreachable))
        #expect(refused.sentences.isEmpty)
        let sent = await f.requests().count
        #expect(sent > 0)

        let again = await f.loader.siteSummary(profileID: f.profile.id, siteID: 3, locale: en, now: now.addingTimeInterval(59 * 60))
        #expect(again.status == .needsData(.unreachable))
        #expect(again.sentences.isEmpty)
        #expect(await f.requests().count == sent)
    }

    @Test func reportSendsNothingMoreAfterARefusedToken() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        f.server.refusesToken = true

        let refused = await f.loader.reportSnapshot(profileID: f.profile.id, siteID: 3, preset: .last30, now: now)
        #expect(refused.status == .needsData(.unreachable))
        #expect(refused.snapshot == nil)
        let sent = await f.requests().count
        #expect(sent > 0)

        // Matomo locks an address out after too many refused requests: nothing is sent for an hour.
        let again = await f.loader.reportSnapshot(
            profileID: f.profile.id, siteID: 3, preset: .last30, now: now.addingTimeInterval(59 * 60)
        )
        #expect(again.snapshot == nil)
        #expect(again.problem == "Qumara couldn't reach your Matomo server. Try again later.")
        #expect(await f.requests().count == sent)
    }

    @Test func reportWithoutATokenOrASiteSaysWhy() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }

        let gone = await f.loader.reportSnapshot(profileID: f.profile.id, siteID: 99, preset: .last7, knownName: "Old Blog", now: now)
        #expect(gone.status == .siteNotFound)
        #expect(gone.snapshot == nil)
        #expect(gone.problem == "Old Blog is no longer available on this server.")

        let deleted = await f.loader.reportSnapshot(profileID: UUID(), siteID: 3, preset: .last7, now: now)
        #expect(deleted.status == .siteNotFound)
        #expect(deleted.problem == "Site 3 is no longer available on this server.")

        try f.tokens.deleteToken(for: f.profile.id)
        let before = await f.requests().count
        let signedOut = await f.loader.reportSnapshot(profileID: f.profile.id, siteID: 3, preset: .last7, now: now)
        #expect(signedOut.status == .needsData(.missingToken))
        #expect(signedOut.problem == "Qumara has no token for this server. Open Qumara to sign in again.")
        #expect(await f.requests().count == before)
    }

    @Test func reportAnswersInDemoMode() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }

        let demoID = DemoDataProvider.demoProfileID
        let demo = await f.loader.reportSnapshot(profileID: demoID, siteID: 1, preset: .last30, now: now)
        #expect(demo.status == .demo)
        #expect(demo.site == DemoDataProvider.sites[0])
        #expect(demo.snapshot == DemoDataProvider.dashboardSnapshot(siteID: 1, preset: .last30, now: now))
        #expect(demo.problem == nil)
        #expect(await f.loader.reportSnapshot(profileID: demoID, siteID: 99, preset: .last30, now: now).status == .siteNotFound)
        #expect(await f.requests().isEmpty)
    }

    // MARK: - Unknown sites

    @Test func answersForUnknownSiteSaySo() async throws {
        let f = try fixture()
        defer { f.container.cleanup() }
        let gone = "Old Blog is no longer available on this server."

        // A site the token can't see any more.
        let live = await f.loader.liveVisitors(profileID: f.profile.id, siteID: 99, knownName: "Old Blog", now: now)
        #expect(live.status == .siteNotFound)
        #expect(live.visitors == nil)
        #expect(live.dialog(locale: en) == gone)
        f.cache.clearSiteRefusal(for: f.profile.id, siteID: 99)

        let pages = await f.loader.topPages(profileID: f.profile.id, siteID: 99, period: .day, knownName: "Old Blog", now: now)
        #expect(pages.status == .siteNotFound)
        #expect(pages.pages.isEmpty)
        #expect(pages.dialog(locale: en) == gone)
        f.cache.clearSiteRefusal(for: f.profile.id, siteID: 99)

        let summary = await f.loader.siteSummary(profileID: f.profile.id, siteID: 99, knownName: "Old Blog", locale: en, now: now)
        #expect(summary.status == .siteNotFound)
        #expect(summary.sentences.isEmpty)
        #expect(summary.dialog() == gone)

        // Once the server said so, it isn't asked again right away.
        let before = await f.requests().count
        let again = await f.loader.topPages(profileID: f.profile.id, siteID: 99, period: .day, now: now.addingTimeInterval(60))
        #expect(again.status == .siteNotFound)
        #expect(again.dialog(locale: en) == "Site 99 is no longer available on this server.")
        #expect(await f.requests().count == before)

        // A server that was deleted: no other server answers in its place.
        let deleted = UUID()
        #expect(await f.loader.liveVisitors(profileID: deleted, siteID: 3, now: now).status == .siteNotFound)
        #expect(await f.loader.topPages(profileID: deleted, siteID: 3, period: .day, now: now).status == .siteNotFound)
        #expect(await f.loader.siteSummary(profileID: deleted, siteID: 3, locale: en, now: now).status == .siteNotFound)
        #expect(await f.requests().count == before)

        // Demo Mode has no such site, and doesn't answer with another one's numbers.
        let demoID = DemoDataProvider.demoProfileID
        #expect(await f.loader.liveVisitors(profileID: demoID, siteID: 99, now: now).status == .siteNotFound)
        #expect(await f.loader.topPages(profileID: demoID, siteID: 99, period: .day, now: now).status == .siteNotFound)
        #expect(await f.loader.siteSummary(profileID: demoID, siteID: 99, locale: en, now: now).status == .siteNotFound)
    }
}
