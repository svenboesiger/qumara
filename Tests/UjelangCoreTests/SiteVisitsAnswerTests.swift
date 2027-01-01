import Foundation
import Testing
@testable import UjelangCore

/// M5.3: the value and dialog behind the "Get Site Visits" Siri / Shortcuts action.
@Suite("Site Visits Answer")
struct SiteVisitsAnswerTests {
    private let fixedNow = Date(timeIntervalSince1970: 1_765_972_800) // 2025-12-17T12:00:00Z
    private let utc = TimeZone(identifier: "UTC")!
    private let en = Locale(identifier: "en_US")

    private static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private func answer(period: WidgetPeriod, visits: Int = 1_420, previous: Int = 1_180, status: SiteVisitsAnswer.Status = .live) -> SiteVisitsAnswer {
        SiteVisitsAnswer(
            profileID: UUID(),
            siteID: 1,
            siteName: "Alpenblog",
            period: period,
            visits: visits,
            delta: MetricFormatter.trend(current: visits, previous: previous, locale: en),
            fetchedAt: fixedNow.addingTimeInterval(-3600),
            status: status
        )
    }

    @Test func dialogNamesSiteValuePeriodAndChange() {
        #expect(answer(period: .day).dialog(locale: en, timeZone: utc) == "Visits to Alpenblog today: 1,420, up 20.3 percent.")
        #expect(answer(period: .week).dialog(locale: en, timeZone: utc) == "Visits to Alpenblog this week: 1,420, up 20.3 percent.")
        #expect(answer(period: .month, visits: 1, previous: 1).dialog(locale: en, timeZone: utc) == "Visits to Alpenblog this month: 1, no change.")
        #expect(answer(period: .last7).dialog(locale: en, timeZone: utc) == "Visits to Alpenblog in the last 7 days: 1,420, up 20.3 percent.")
        #expect(answer(period: .last30).dialog(locale: en, timeZone: utc) == "Visits to Alpenblog in the last 30 days: 1,420, up 20.3 percent.")
    }

    @Test func dialogFlagsCachedAndDemoNumbers() {
        #expect(
            answer(period: .day, status: .stale).dialog(locale: en, timeZone: utc)
                .replacingOccurrences(of: "\u{202F}", with: " ")
                == "Visits to Alpenblog today: 1,420, up 20.3 percent. These numbers are from 11:00 AM; Qumara couldn't reach your server."
        )
        #expect(
            answer(period: .day, status: .demo).dialog(locale: en, timeZone: utc)
                == "Demo data. Visits to Alpenblog today: 1,420, up 20.3 percent."
        )
    }

    @Test func dialogExplainsMissingData() {
        #expect(answer(period: .day, status: .needsData(.missingToken)).dialog(locale: en, timeZone: utc)
            == "Qumara has no token for this server. Open Qumara to sign in again.")
        #expect(answer(period: .day, status: .needsData(.unreachable)).dialog(locale: en, timeZone: utc)
            == "Qumara couldn't reach your Matomo server. Try again later.")
        #expect(answer(period: .day, status: .siteNotFound).dialog(locale: en, timeZone: utc)
            == "Alpenblog is no longer available on this server.")
        #expect(answer(period: .day, status: .siteNotFound).value == nil)
        #expect(answer(period: .day).value == 1_420)
    }

    // MARK: - Loader

    private func transport(fail: Bool = false) -> MockHTTPTransport {
        MockHTTPTransport { request in
            if fail { throw URLError(.notConnectedToInternet) }
            switch queryDictionary(from: request.url)["method"] {
            case "MultiSites.getAll":
                // The week, then last week up to the same weekday for the change.
                #expect(["week", "range"].contains(queryDictionary(from: request.url)["period"]))
                if queryDictionary(from: request.url)["period"] == "range" {
                    return (Data(#"[{"idsite":"3","label":"Shop","nb_visits":450},{"idsite":"4","label":"Blog","nb_visits":30}]"#.utf8), 200)
                }
                return (Data(#"[{"idsite":"3","label":"Shop","main_url":"https://shop.example.com","nb_visits":700,"previous_nb_visits":500,"nb_pageviews":1,"nb_actions":1},{"idsite":"4","label":"Blog","main_url":"https://blog.example.com","nb_visits":20,"previous_nb_visits":40,"nb_pageviews":1,"nb_actions":1}]"#.utf8), 200)
            default:
                return (Data("[]".utf8), 200)
            }
        }
    }

    private func fixture(_ transport: MockHTTPTransport, token: Bool = true) throws -> (TempContainer, WidgetDataLoader, SnapshotCache, ServerProfile) {
        let container = makeTempContainer()
        let registry = ProfileRegistry(containerURL: container.url)
        let cache = SnapshotCache(containerURL: container.url)
        let tokens = InMemoryTokenStore()
        let profile = makeProfile(name: "Siri Server", baseURL: URL(string: "https://siri.example.com")!)
        if token { try tokens.save(token: "siri-tok", for: profile.id) }
        _ = try registry.upsert(profile, activate: true)
        let loader = WidgetDataLoader(
            profileRegistry: registry,
            snapshotCache: cache,
            tokenStore: tokens,
            apiClient: MatomoAPIClient(transport: transport),
            freshnessWindow: 300,
            calendar: Self.utcCalendar
        )
        return (container, loader, cache, profile)
    }

    @Test func liveAnswerFetchesThePeriodAndCachesIt() async throws {
        let transport = transport()
        let (container, loader, cache, profile) = try fixture(transport)
        defer { container.cleanup() }

        let live = await loader.siteVisits(profileID: profile.id, siteID: 4, period: .week, now: fixedNow)
        #expect(live.status == .live)
        #expect(live.siteName == "Blog")
        #expect(live.visits == 20)
        #expect(live.delta.direction == .down)
        #expect(cache.loadOverview(profileID: profile.id, period: .week)?.sites.count == 2)

        // Fresh cache: no second request.
        let before = await transport.recordedRequests().count
        let again = await loader.siteVisits(profileID: profile.id, siteID: 3, period: .week, now: fixedNow.addingTimeInterval(60))
        #expect(again.visits == 700)
        #expect(await transport.recordedRequests().count == before)

        let missing = await loader.siteVisits(profileID: profile.id, siteID: 99, period: .week, now: fixedNow)
        #expect(missing.status == .siteNotFound)
    }

    @Test func failuresFallBackToTheCacheOrExplain() async throws {
        let (container, loader, cache, profile) = try fixture(transport(fail: true))
        defer { container.cleanup() }

        let nothing = await loader.siteVisits(profileID: profile.id, siteID: 3, period: .day, now: fixedNow)
        #expect(nothing.status == .needsData(.unreachable))

        try cache.saveOverview(
            OverviewSnapshot(
                profileID: profile.id,
                period: .today,
                sites: [SiteOverviewItem(id: 3, label: "Shop", mainURL: "", visits: 55, previousVisits: 50, pageviews: 1, actions: 1)],
                fetchedAt: fixedNow.addingTimeInterval(-7200)
            )
        )
        let stale = await loader.siteVisits(profileID: profile.id, siteID: 3, period: .day, now: fixedNow)
        #expect(stale.status == .stale)
        #expect(stale.visits == 55)

        let (container2, noToken, _, profile2) = try fixture(transport(), token: false)
        defer { container2.cleanup() }
        let missingToken = await noToken.siteVisits(profileID: profile2.id, siteID: 3, period: .day, now: fixedNow)
        #expect(missingToken.status == .needsData(.missingToken))
    }

    @Test func demoAnswersNeverTouchTheNetwork() async throws {
        let transport = transport()
        let (container, loader, _, _) = try fixture(transport)
        defer { container.cleanup() }
        let demo = await loader.siteVisits(profileID: DemoDataProvider.demoProfileID, siteID: 1, period: .day, now: fixedNow)
        #expect(demo.status == .demo)
        #expect(demo.siteName == "Alpenblog")
        #expect(demo.visits > 0)
        #expect(await transport.recordedRequests().isEmpty)
    }
}
