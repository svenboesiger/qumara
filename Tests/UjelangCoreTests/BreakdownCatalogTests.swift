import Foundation
import Testing
@testable import UjelangCore

@Suite("Breakdown catalog and lazy reports")
struct BreakdownCatalogTests {
    /// Expected `(method, sort column, extra parameters)` for every report in the catalog.
    private static let parameterTable: [String: (method: String, sort: String, extra: [String: String])] = [
        "pages.urls": ("Actions.getPageUrls", "nb_hits", ["flat": "1"]),
        "pages.entry": ("Actions.getEntryPageUrls", "entry_nb_visits", ["flat": "1"]),
        "pages.exit": ("Actions.getExitPageUrls", "exit_nb_visits", ["flat": "1"]),
        "pages.titles": ("Actions.getPageTitles", "nb_hits", ["flat": "1"]),
        "pages.outlinks": ("Actions.getOutlinks", "nb_hits", ["flat": "1"]),
        "pages.downloads": ("Actions.getDownloads", "nb_hits", ["flat": "1"]),
        "search.keywords": ("Actions.getSiteSearchKeywords", "nb_visits", [:]),
        "search.noresults": ("Actions.getSiteSearchNoResultKeywords", "nb_visits", [:]),
        "referrers.type": ("Referrers.getReferrerType", "nb_visits", [:]),
        "referrers.websites": ("Referrers.getWebsites", "nb_visits", [:]),
        "referrers.search": ("Referrers.getSearchEngines", "nb_visits", [:]),
        "referrers.social": ("Referrers.getSocials", "nb_visits", [:]),
        "referrers.campaigns": ("Referrers.getCampaigns", "nb_visits", [:]),
        "referrers.ai": ("Referrers.getAIAssistants", "nb_visits", [:]),
        "audience.country": ("UserCountry.getCountry", "nb_visits", [:]),
        "audience.region": ("UserCountry.getRegion", "nb_visits", [:]),
        "audience.city": ("UserCountry.getCity", "nb_visits", [:]),
        "devices.type": ("DevicesDetection.getType", "nb_visits", [:]),
        "devices.browser": ("DevicesDetection.getBrowsers", "nb_visits", [:]),
        "devices.os": ("DevicesDetection.getOsFamilies", "nb_visits", [:]),
        "events.category": ("Events.getCategory", "nb_events", [:]),
        "events.action": ("Events.getAction", "nb_events", [:]),
        "events.name": ("Events.getName", "nb_events", [:]),
    ]

    @Test func catalogMatchesTheParameterTable() {
        let ids = BreakdownCatalog.all.map(\.id)
        #expect(Set(ids).count == ids.count, "ids are unique (they are cache keys)")
        #expect(Set(ids) == Set(Self.parameterTable.keys))
        for descriptor in BreakdownCatalog.all {
            let expected = Self.parameterTable[descriptor.id]
            #expect(descriptor.method == expected?.method, "\(descriptor.id)")
            #expect(descriptor.sortColumn == expected?.sort, "\(descriptor.id)")
            #expect(descriptor.extraParams == expected?.extra, "\(descriptor.id)")
            #expect(!descriptor.title.isEmpty)
        }
        // Flattened hierarchical reports have no row evolution until their labels are verified.
        #expect(BreakdownCatalog.all.filter { $0.extraParams["flat"] == "1" }.allSatisfy { !$0.supportsRowEvolution })
        #expect(BreakdownCatalog.descriptor(id: "devices.type")?.group == .audience)
        #expect(BreakdownCatalog.grouped.map(\.group) == [.pages, .acquisition, .audience, .events])
    }

    @Test func aiCatalogEntryRequestsReferrersGetAIAssistants() async throws {
        let descriptor = try #require(BreakdownCatalog.descriptor(id: "referrers.ai"))
        #expect(descriptor.group == .acquisition)
        #expect(descriptor.supportsRowEvolution)
        #expect(!BreakdownCatalog.dashboardIDs.contains(descriptor.id), "listed under More Reports")

        let transport = MockHTTPTransport { _ in (Data(#"[{"label":"ChatGPT","nb_visits":"12"}]"#.utf8), 200) }
        let rows = try await MatomoAPIClient(transport: transport).breakdown(
            descriptor, profile: makeProfile(), token: "t", siteID: 5, period: "range", date: "last7", segment: "countryCode==ch"
        )
        #expect(rows.map(\.label) == ["ChatGPT"] && rows.first?.value == 12)
        let query = queryDictionary(from: await transport.recordedRequests().first?.url)
        #expect(query["method"] == "Referrers.getAIAssistants")
        #expect(query["filter_sort_column"] == "nb_visits" && query["flat"] == nil)
        #expect(query["date"] == "last7" && query["segment"] == "countryCode==ch")
    }

    /// Matomo calls `nb_visits` "Searches" in both reports and sorts them by it; `nb_hits` counts result pages.
    @Test func siteSearchEntriesRequestTheirMethods() async throws {
        let expected = [("search.keywords", "Actions.getSiteSearchKeywords"), ("search.noresults", "Actions.getSiteSearchNoResultKeywords")]
        for (id, method) in expected {
            let descriptor = try #require(BreakdownCatalog.descriptor(id: id))
            #expect(descriptor.group == .pages)
            #expect(descriptor.valueHeader == "Searches" && descriptor.itemHeader == "Keyword")
            #expect(descriptor.supportsRowEvolution)
            #expect(!BreakdownCatalog.dashboardIDs.contains(id), "listed under More Reports")

            let transport = MockHTTPTransport { _ in
                (Data(#"[{"label":"rösti","nb_visits":"12","nb_hits":"30","nb_pages_per_search":2.5}]"#.utf8), 200)
            }
            let rows = try await MatomoAPIClient(transport: transport).breakdown(
                descriptor, profile: makeProfile(), token: "t", siteID: 5, period: "range", date: "last7", segment: "countryCode==ch"
            )
            #expect(rows.map(\.label) == ["rösti"] && rows.first?.value == 12, "searches, not result pages")
            let query = queryDictionary(from: await transport.recordedRequests().first?.url)
            #expect(query["method"] == method)
            #expect(query["filter_sort_column"] == "nb_visits" && query["flat"] == nil)
            #expect(query["date"] == "last7" && query["segment"] == "countryCode==ch")
        }
    }

    @Test func demoCustomDimensionsBelongToOneSite() throws {
        let now = Date(timeIntervalSince1970: 1_797_508_800)
        let descriptors = DemoDataProvider.customDimensions(siteID: 1)
        #expect(descriptors.map(\.valueHeader) == ["Visits", "Unique Actions"], "one per scope")
        #expect(descriptors.allSatisfy { $0.group == .custom && !$0.supportsRowEvolution })
        for descriptor in descriptors {
            let rows = DemoDataProvider.breakdownRows(descriptorID: descriptor.id, siteID: 1, range: .preset(.last7), now: now)
            #expect(!rows.isEmpty, "\(descriptor.id)")
        }
        #expect(DemoDataProvider.customDimensions(siteID: 2).isEmpty && DemoDataProvider.customDimensions(siteID: 3).isEmpty)
    }

    @Test func demoAIReportsScaleWithSiteRangeAndSegment() throws {
        let now = Date(timeIntervalSince1970: 1_797_508_800)
        for site in DemoDataProvider.sites {
            let demo = DemoDataProvider.aiReports(siteID: site.id, range: .preset(.last7), now: now)
            #expect(demo.totals.count == 2 && demo.totals.allSatisfy { !$0.values.isEmpty })
            #expect(demo.reports.count == demo.totals.count)
            #expect(demo.descriptors.count == 3 && Set(demo.descriptors.map(\.id)).count == 3)
            #expect(demo.descriptors.allSatisfy { $0.group == .ai })
            #expect(demo.totals == DemoDataProvider.aiReports(siteID: site.id, range: .preset(.last7), now: now).totals)
            for descriptor in demo.descriptors {
                #expect(!DemoDataProvider.breakdownRows(descriptorID: descriptor.id, siteID: site.id, range: .preset(.last7), now: now).isEmpty)
            }
        }
        func visits(_ range: DashboardRange, _ segment: String? = nil) throws -> Double {
            let demo = DemoDataProvider.aiReports(siteID: 1, range: range, segment: segment, now: now)
            return try #require(demo.totals.first?.values.first { $0.key == "nb_visits_ai_agent" }).value
        }
        #expect(try visits(.preset(.month)) > visits(.preset(.today)))
        #expect(try visits(.preset(.month), "deviceType==smartphone") < visits(.preset(.month)))

        // Like the real plugin, chatbot numbers cannot be filtered, so a segment leaves them out.
        let segmented = DemoDataProvider.aiReports(siteID: 1, range: .preset(.month), segment: "deviceType==smartphone", now: now)
        #expect(segmented.reports.map(\.module) == ["AIAgents"] && segmented.totals.count == 1)
        #expect(segmented.descriptors.isEmpty)

        // The tile and the list behind it agree.
        let demo = DemoDataProvider.aiReports(siteID: 1, range: .preset(.month), now: now)
        let requests = try #require(demo.totals.last?.values.first { $0.key == "BotTracking_AIChatbotsRequests" }).value
        let listed = DemoDataProvider.breakdownRows(
            descriptorID: try #require(demo.descriptors.first).id, siteID: 1, range: .preset(.month), now: now
        )
        #expect(requests == Double(listed.reduce(0) { $0 + $1.value }))
    }

    @Test(arguments: BreakdownCatalog.all)
    func breakdownRequestCarriesTheDescriptorParameters(_ descriptor: BreakdownDescriptor) async throws {
        let transport = MockHTTPTransport { _ in (Data("[]".utf8), 200) }
        let client = MatomoAPIClient(transport: transport)
        _ = try await client.breakdown(descriptor, profile: makeProfile(), token: "t", siteID: 5, period: "day", date: "today")
        let query = queryDictionary(from: try #require(await transport.recordedRequests().first).url)
        #expect(query["method"] == descriptor.method)
        #expect(query["idSite"] == "5")
        #expect(query["period"] == "day")
        #expect(query["date"] == "today")
        #expect(query["filter_sort_column"] == descriptor.sortColumn)
        #expect(query["filter_sort_order"] == "desc")
        #expect(query["filter_limit"] == "50")
        for (key, value) in descriptor.extraParams {
            #expect(query[key] == value)
        }
    }

    @Test func rankedRowsReadTheReportsValueColumn() async throws {
        // Events report nb_events; entry pages report entry_nb_visits next to nb_hits.
        let events = #"[{"label":"Video","nb_events":"42","nb_visits":"30"}]"#
        let rows = try JSONDecoder().decode([RankedRow].self, from: Data(events.utf8))
        #expect(rows.first?.value == 42)

        let entry = #"[{"label":"/start","nb_hits":"90","entry_nb_visits":"61","url":"https://a.ch/start"}]"#
        let client = MatomoAPIClient(transport: MockHTTPTransport { _ in (Data(entry.utf8), 200) })
        let entryPages = try await client.breakdown(
            try #require(BreakdownCatalog.descriptor(id: "pages.entry")),
            profile: makeProfile(), token: "t", siteID: 1, period: "day", date: "today"
        )
        #expect(entryPages.first?.value == 61)
        #expect(entryPages.first?.label == "/start")

        // The wrappers keep their old behaviour.
        let pages = MatomoAPIClient(transport: MockHTTPTransport { _ in
            (Data(#"[{"label":"/","nb_hits":"7","nb_visits":"5"}]"#.utf8), 200)
        })
        #expect(try await pages.topPages(profile: makeProfile(), token: "t", siteID: 1, period: "day", date: "today").first?.value == 7)
    }

    @Test func disabledPluginIsReportedAsUnavailable() async throws {
        let client = MatomoAPIClient(transport: MockHTTPTransport { _ in
            (Data(#"{"result":"error","message":"The plugin Events is not activated."}"#.utf8), 200)
        })
        do {
            _ = try await client.breakdown(
                try #require(BreakdownCatalog.descriptor(id: "events.category")),
                profile: makeProfile(), token: "t", siteID: 1, period: "day", date: "today"
            )
            Issue.record("expected an error")
        } catch {
            #expect(BreakdownCatalog.isUnavailable(error))
        }
        #expect(!BreakdownCatalog.isUnavailable(MatomoError.networkError(detail: "offline")))
        #expect(BreakdownCatalog.isUnavailable(MatomoError.httpError(statusCode: 403, message: nil)))
    }

    @Test func tokenFailureOnAReportIsNotShownAsUnavailable() async throws {
        let client = MatomoAPIClient(transport: MockHTTPTransport { _ in
            (Data(#"{"result":"error","message":"token_auth expired"}"#.utf8), 401)
        })
        do {
            _ = try await client.breakdown(
                try #require(BreakdownCatalog.descriptor(id: "events.category")),
                profile: makeProfile(), token: "long-token-value-1", siteID: 1, period: "day", date: "today"
            )
            Issue.record("expected an error")
        } catch {
            #expect(!BreakdownCatalog.isUnavailable(error))
        }
    }

    @Test func breakdownRowsGetDistinctIDsWhenOthersRepeats() async throws {
        let client = MatomoAPIClient(transport: MockHTTPTransport { _ in
            (Data(#"[{"label":"Others","nb_visits":3},{"label":"Others","nb_visits":9}]"#.utf8), 200)
        })
        let rows = try await client.breakdown(
            try #require(BreakdownCatalog.descriptor(id: "referrers.websites")),
            profile: makeProfile(), token: "t", siteID: 1, period: "day", date: "today"
        )
        #expect(Set(rows.map(\.id)).count == 2)
        #expect(rows.map(\.value) == [3, 9])
    }

    @Test func demoModeHasRowsForEveryReport() {
        for descriptor in BreakdownCatalog.all {
            let rows = DemoDataProvider.breakdownRows(descriptorID: descriptor.id, siteID: 1, range: .preset(.today))
            #expect(!rows.isEmpty, "\(descriptor.id)")
            #expect(rows == rows.sorted { $0.value > $1.value }, "\(descriptor.id) sorted")
            #expect(Set(rows.map(\.id)).count == rows.count, "\(descriptor.id) unique ids")
        }
        let today = DemoDataProvider.breakdownRows(descriptorID: "devices.type", siteID: 1, range: .preset(.today))
        let month = DemoDataProvider.breakdownRows(descriptorID: "devices.type", siteID: 1, range: .preset(.month))
        #expect(month.first?.value ?? 0 > today.first?.value ?? 0, "scales with the range")
    }

    @Test func breakdownCacheIsPerReportAndRange() throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        let cache = SnapshotCache(containerURL: container.url)
        let profileID = UUID()
        let rows = [RankedRow(id: "Desktop", label: "Desktop", value: 10)]
        let snapshot = BreakdownSnapshot(
            profileID: profileID, siteID: 2, range: .preset(.today), descriptorID: "devices.type",
            rows: rows, fetchedAt: Date(timeIntervalSince1970: 1_800_000_000)
        )
        try cache.saveBreakdown(snapshot)
        #expect(cache.loadBreakdown(profileID: profileID, siteID: 2, range: .preset(.today), descriptorID: "devices.type")?.rows == rows)
        #expect(cache.loadBreakdown(profileID: profileID, siteID: 2, range: .preset(.last7), descriptorID: "devices.type") == nil)
        #expect(cache.loadBreakdown(profileID: profileID, siteID: 2, range: .preset(.today), descriptorID: "devices.os") == nil)
        #expect(FileManager.default.fileExists(atPath: container.url
            .appendingPathComponent("snapshots-v\(SnapshotCache.schemaVersion)")
            .appendingPathComponent("breakdown-\(profileID.uuidString)-2-today-devices.type.json").path))
        cache.deleteAll(for: profileID)
        #expect(cache.loadBreakdown(profileID: profileID, siteID: 2, range: .preset(.today), descriptorID: "devices.type") == nil)
    }
}
