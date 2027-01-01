import Foundation
import Testing
@testable import UjelangCore

@Suite("Server-described reports")
struct ReportMetadataTests {
    private static func decodeList(_ json: String) throws -> [ReportMetadata] {
        try JSONDecoder().decode(ReportMetadataList.self, from: Data(json.utf8)).reports
    }

    private static func dimensionReport(
        module: String = "CustomDimensions", action: String = "getCustomDimension",
        metrics: [String: String] = ["nb_visits": "Visits"], parameters: [String: String] = [:]
    ) -> ReportMetadata {
        ReportMetadata(module: module, action: action, name: "Report", dimension: "Item", metrics: metrics, parameters: parameters)
    }

    @Test func reportMetadataDecodesParametersArrayAsEmpty() throws {
        let reports = try Self.decodeList(#"""
        [
          {"module":"A","action":"a","name":"Empty array","dimension":"D","metrics":{"nb_visits":"Visits"},"parameters":[]},
          {"module":"B","action":"b","name":"Missing","dimension":"D","metrics":[]},
          {"module":"C","action":"c","name":"Numbers","dimension":"D","metrics":{"nb_visits":"Visits"},
           "parameters":{"idDimension":3,"flag":true,"ratio":1.5}},
          {"module":"D","action":"d","name":"Only processed","metrics":[],"processedMetrics":{"rate":"Rate"}}
        ]
        """#)
        #expect(reports.count == 4)
        #expect(reports[0].parameters.isEmpty)
        #expect(reports[1].parameters.isEmpty && reports[1].metrics.isEmpty)
        #expect(reports[2].parameters == ["idDimension": "3", "flag": "1", "ratio": "1.5"])
        #expect(reports[3].metrics == ["rate": "Rate"])
        #expect(reports[3].valueColumn == "rate")
        #expect(reports[0].method == "A.a")
    }

    @Test func oneBrokenEntryDoesNotLoseTheList() throws {
        let reports = try Self.decodeList(#"""
        [{"module":"A","action":"a","name":"Good"}, 42, "x", {"action":"b","name":"No module"},
         {"module":"B","action":"b","name":"Odd","metrics":"nonsense","parameters":7},
         {"module":"C","action":"c","name":"Also good","metrics":{"nb_visits":"Visits","bad":["x"]}}]
        """#)
        #expect(reports.map(\.module) == ["A", "B", "C"])
        #expect(reports[1].metrics.isEmpty && reports[1].parameters.isEmpty)
        #expect(reports[2].metrics["nb_visits"] == "Visits")
    }

    @Test func nonScalarMetricAndParameterValuesAreDropped() throws {
        let reports = try Self.decodeList(#"""
        [{"module":"A","action":"a","name":"Odd values","dimension":"D",
          "metrics":{"nb_visits":["x"],"nb_hits":{"a":1},"nb_events":null,"nb_requests":"Requests"},
          "processedMetrics":{"rate":[]},
          "parameters":{"idDimension":[3],"other":{"a":1},"none":null,"kept":4,"flag":false}}]
        """#)
        let report = try #require(reports.first)
        #expect(report.metrics == ["nb_requests": "Requests"])
        #expect(report.valueColumn == "nb_requests")
        #expect(report.parameters == ["kept": "4", "flag": "0"])
    }

    @Test func valueColumnPrefersVisitsThenHitsThenEventsThenRequests() {
        func column(_ keys: [String]) -> String? {
            Self.dimensionReport(metrics: Dictionary(uniqueKeysWithValues: keys.map { ($0, $0) })).valueColumn
        }
        #expect(column(["nb_requests", "nb_events", "nb_hits", "nb_visits"]) == "nb_visits")
        #expect(column(["nb_requests", "nb_events", "nb_hits"]) == "nb_hits")
        #expect(column(["nb_requests", "nb_events"]) == "nb_events")
        #expect(column(["nb_requests", "zeta"]) == "nb_requests")
        #expect(column(["zeta", "alpha"]) == "alpha")
        #expect(column([]) == nil)
    }

    @Test func valueColumnPrefersCountsOverAveragesSizesRatesAndScores() {
        func column(_ keys: [String], action: String = "x") -> String? {
            Self.dimensionReport(action: action, metrics: Dictionary(uniqueKeysWithValues: keys.map { ($0, $0) })).valueColumn
        }
        #expect(column(["nb_visits_human", "nb_visits_ai_agent", "avg_time_on_site_ai_agent"]) == "nb_visits_ai_agent")
        #expect(column(["requests", "nb_requests"]) == "nb_requests", "the plan's order comes first")
        #expect(column(["avg_response_size", "bounce_rate", "zeta_count"]) == "zeta_count")
        #expect(column(["nb_actions_per_visit", "max_actions", "nb_uniq_visitors"]) == "nb_uniq_visitors")
        #expect(column(["ClickThroughRate", "discrepancy_score", "UniqueThings"]) == "UniqueThings")
        #expect(column(["a_human", "b_ai_agent"]) == "b_ai_agent", "people's numbers only when there is nothing else")
        #expect(column(["discrepancy_score", "avg_time"]) == "avg_time", "alphabetical when only such columns exist")
        let favoured = ["unique_human_pageviews", "ai_chatbot_requests", "discrepancy_score"]
        #expect(column(favoured, action: "getAIChatbotHumanFavouredPages") == "discrepancy_score")
        #expect(column(favoured, action: "getAIChatbotAIFavouredPages") == "discrepancy_score")
        #expect(column(["unique_human_pageviews", "ai_chatbot_requests"], action: "getAIChatbotAIFavouredPages") == "ai_chatbot_requests")
        #expect(column(favoured, action: "somethingElse") == "ai_chatbot_requests")
    }

    @Test func percentagesAreRecognisedOnlyWhenSafe() {
        func percentage(_ key: String, _ value: Double, isPercent: Bool = false) -> Double? {
            ReportTotals.Value(key: key, name: key, value: value, isPercent: isPercent).percentage
        }
        #expect(percentage("bounce_rate_ai_agent", 48, isPercent: true) == 48)
        #expect(abs((percentage("BotTracking_AIChatbotsClickThroughRate", 0.1) ?? 0) - 10) < 0.001)
        #expect(percentage("bounce_rate", 1) == 100)
        #expect(percentage("bounce_rate", 12) == nil, "12 % or a factor of 12? not safe")
        #expect(percentage("share", 0.5) == nil && percentage("iterate", 0.5) == nil && percentage("nb_visits", 1) == nil)
    }

    @Test func descriptorsKeepServerOrderAndCarryParameters() throws {
        let reports = try Self.decodeList(#"""
        [{"module":"CustomDimensions","action":"getCustomDimension","name":"Plan","dimension":"Plan",
          "metrics":{"nb_visits":"Visits"},"parameters":{"idDimension":"3"}},
         {"module":"Other","action":"x","name":"Other","dimension":"D","metrics":{"nb_visits":"Visits"}},
         {"module":"CustomDimensions","action":"getCustomDimension","name":"Customer","dimension":"Customer type",
          "metrics":{"nb_visits":"Visits"},"parameters":{"idDimension":"4"}},
         {"module":"CustomDimensions","action":"totals","name":"Totals","metrics":{"nb_visits":"Visits"}},
         {"module":"CustomDimensions","action":"noValue","name":"No value","dimension":"D","metrics":[]}]
        """#)
        let descriptors = ServerReportCatalog.descriptors(from: reports, modules: ["CustomDimensions"], group: .custom)
        #expect(descriptors.map(\.id) == ["dyn.CustomDimensions.getCustomDimension.3", "dyn.CustomDimensions.getCustomDimension.4"])
        let first = try #require(descriptors.first)
        #expect(first.method == "CustomDimensions.getCustomDimension")
        #expect(first.extraParams == ["idDimension": "3"])
        #expect(first.sortColumn == "nb_visits")
        #expect(first.labelStyle == .plain)
        #expect(!first.supportsRowEvolution)
        #expect(first.title == "Plan" && first.itemHeader == "Plan" && first.valueHeader == "Visits")
        #expect(first.group == .custom)
        #expect(first.systemImage == "chart.bar.doc.horizontal")
        #expect(ServerReportCatalog.totals(from: reports, modules: ["CustomDimensions"]).map(\.action) == ["totals"])
    }

    @Test func customDimensionDescriptorSendsIdDimension() async throws {
        // One dimension per scope, as Matomo's own source describes them.
        let reports = try Self.decodeList(#"""
        [{"module":"CustomDimensions","action":"getCustomDimension","name":"Plan","dimension":"Plan",
          "metrics":{"nb_visits":"Visits","nb_uniq_visitors":"Unique visitors","nb_actions":"Actions","nb_users":"Users"},
          "parameters":{"idDimension":3}},
         {"module":"CustomDimensions","action":"getCustomDimension","name":"Author","dimension":"Author",
          "metrics":{"nb_hits":"Actions","nb_visits":"Unique Actions"},"parameters":{"idDimension":"4"}}]
        """#)
        let descriptors = ServerReportCatalog.descriptors(from: reports, modules: ServerReportCatalog.customDimensionModules, group: .custom)
        #expect(descriptors.map(\.valueHeader) == ["Visits", "Unique Actions"])
        for (descriptor, idDimension) in zip(descriptors, ["3", "4"]) {
            let transport = MockHTTPTransport { _ in (Data(#"[{"label":"Pro","nb_visits":"12","nb_hits":40}]"#.utf8), 200) }
            let rows = try await MatomoAPIClient(transport: transport).breakdown(
                descriptor, profile: makeProfile(), token: "t", siteID: 5, period: "range", date: "last7", segment: "countryCode==ch"
            )
            #expect(rows.map(\.value) == [12])
            let query = queryDictionary(from: await transport.recordedRequests().first?.url)
            #expect(query["method"] == "CustomDimensions.getCustomDimension")
            #expect(query["idDimension"] == idDimension && query["idSite"] == "5")
            #expect(query["filter_sort_column"] == "nb_visits" && query["segment"] == "countryCode==ch")
        }
    }

    @Test func oddCustomDimensionsDoNotBreakTheOthers() throws {
        let long = String(repeating: "Sehr lange Dimension ", count: 12)
        let reports = try Self.decodeList(#"""
        [{"module":"CustomDimensions","action":"getCustomDimension","name":"Plan","dimension":"Plan","metrics":{"nb_visits":"V"},"parameters":{"idDimension":"1"}},
         {"module":"CustomDimensions","action":"getCustomDimension","name":"Plan","dimension":"Plan","metrics":{"nb_visits":"V"},"parameters":{"idDimension":"2"}},
         {"module":"CustomDimensions","action":"getCustomDimension","name":" ","dimension":" ","metrics":{"nb_visits":"V"},"parameters":{"idDimension":"3"}},
         {"module":"CustomDimensions","action":"getCustomDimension","name":"Custom Dimensions","metrics":[],"parameters":[]},
         {"module":"CustomDimensions","action":"getCustomDimension","name":"\#(long)","dimension":"\#(long)","metrics":{"nb_visits":"V"},"parameters":{"idDimension":"5"}}]
        """#)
        let descriptors = ServerReportCatalog.descriptors(from: reports, modules: ServerReportCatalog.customDimensionModules, group: .custom)
        #expect(descriptors.map { $0.extraParams["idDimension"] } == ["1", "2", "5"])
        #expect(Set(descriptors.map(\.id)).count == 3, "equal names stay separate reports")
    }

    @Test func serverParametersNeverOverrideTheRequest() async throws {
        let hostile = ReportMetadata(
            module: "AIAgents", action: "get", name: "Totals", metrics: ["nb_visits": "Visits"],
            parameters: ["idSite": "99", "PERIOD": "year", "date": "1999-01-01", "segment": "x==y", "format": "XML",
                         "method": "Evil.method", "module": "Evil", "token_auth": "stolen", "token": "stolen",
                         "filter_limit": "1", "filter_pattern": "x", "idDimension": "3", "bad key": "1", "a&b": "1"]
        )
        #expect(hostile.parameters == ["idDimension": "3"])

        let transport = MockHTTPTransport { _ in (Data(#"{"nb_visits":4}"#.utf8), 200) }
        _ = try await MatomoAPIClient(transport: transport).reportTotals(
            hostile, profile: makeProfile(), token: "tok", siteID: 7, period: "day", date: "today"
        )
        let query = try queryDictionary(from: #require(await transport.recordedRequests().first?.url))
        #expect(query["idSite"] == "7" && query["period"] == "day" && query["date"] == "today")
        #expect(query["method"] == "AIAgents.get" && query["module"] == "API" && query["format"] == "JSON")
        #expect(query["idDimension"] == "3")
        #expect(query["segment"] == nil && query["filter_limit"] == nil && query["token_auth"] == nil)
    }

    @Test func descriptorIDsAreSafeFileNameParts() {
        let nasty = Self.dimensionReport(parameters: ["idDimension": "../../etc/passwd"])
        let id = ServerReportCatalog.descriptorID(for: nasty)
        #expect(id == "dyn.CustomDimensions.getCustomDimension.______etc_passwd")
        #expect(id?.contains("/") == false)

        #expect(ServerReportCatalog.descriptorID(for: Self.dimensionReport(module: "../Evil")) == nil)
        #expect(ServerReportCatalog.descriptorID(for: Self.dimensionReport(action: "a/b")) == nil)
        #expect(ServerReportCatalog.descriptorID(for: Self.dimensionReport(parameters: ["idDimension": String(repeating: "7", count: 300)])) == nil)

        let twins = [Self.dimensionReport(parameters: ["idDimension": "a/b"]), Self.dimensionReport(parameters: ["idDimension": "a_b"])]
        #expect(ServerReportCatalog.descriptors(from: twins, modules: ["CustomDimensions"], group: .custom).count == 1)
    }

    @Test func totalsDecodeNumbersStringsAndPercents() async throws {
        let report = ReportMetadata(
            module: "AIAgents", action: "get", name: "AI", metrics: [
                "nb_visits": "Visits", "bounce_rate": "Bounce Rate", "nb_pageviews": "Pageviews", "share": "Share", "missing": "Missing",
            ]
        )
        let body = #"{"nb_visits":12,"nb_pageviews":"34.5","bounce_rate":"48%","share":0.5,"not_in_metrics":99,"junk":["x"],"nope":"abc"}"#
        let transport = MockHTTPTransport { _ in (Data(body.utf8), 200) }
        let totals = try await MatomoAPIClient(transport: transport).reportTotals(
            report, profile: makeProfile(), token: "tok", siteID: 1, period: "range", date: "last7", segment: "pageUrl=@x"
        )
        #expect(totals.values.map(\.key) == ["bounce_rate", "nb_pageviews", "share", "nb_visits"])
        #expect(totals.values.map(\.value) == [48, 34.5, 0.5, 12])
        #expect(totals.values.first?.name == "Bounce Rate")
        #expect(totals.values.map(\.isPercent) == [true, false, false, false], "only what the server sent with a percent sign")

        let request = try #require(await transport.recordedRequests().first)
        let query = queryDictionary(from: request.url)
        #expect(query["segment"] == "pageUrl=@x" && query["date"] == "last7" && query["period"] == "range")

        let noSegment = MockHTTPTransport { _ in (Data(body.utf8), 200) }
        _ = try await MatomoAPIClient(transport: noSegment).reportTotals(
            report, profile: makeProfile(), token: "tok", siteID: 1, period: "day", date: "today", segment: ""
        )
        #expect(queryDictionary(from: await noSegment.recordedRequests().first?.url)["segment"] == nil)
    }

    @Test func totalsDecodeEmptyArrayAsNoValues() async throws {
        let report = ReportMetadata(module: "AIAgents", action: "get", name: "AI", metrics: ["nb_visits": "Visits"])
        let transport = MockHTTPTransport { _ in (Data("[]".utf8), 200) }
        let totals = try await MatomoAPIClient(transport: transport).reportTotals(
            report, profile: makeProfile(), token: "tok", siteID: 1, period: "day", date: "today"
        )
        #expect(totals.values.isEmpty)
    }

    @Test func metadataRequestAsksForReportsOfOneSite() async throws {
        let transport = MockHTTPTransport { _ in (Data(#"[{"module":"A","action":"a","name":"A"},{"x":1}]"#.utf8), 200) }
        let reports = try await MatomoAPIClient(transport: transport).reportMetadata(profile: makeProfile(), token: "tok", siteID: 5)
        #expect(reports.map(\.method) == ["A.a"])
        let query = queryDictionary(from: await transport.recordedRequests().first?.url)
        #expect(query["method"] == "API.getReportMetadata")
        #expect(query["idSites"] == "5" && query["hideMetricsDoc"] == "1" && query["showSubtableReports"] == "0")
    }

    @Test func metadataCacheExpiresAfterADay() throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        let cache = SnapshotCache(containerURL: container.url)
        let profileID = UUID()
        let fetched = Date(timeIntervalSince1970: 1_800_000_000)
        let report = Self.dimensionReport()
        try cache.saveReportMetadata(ReportMetadataSnapshot(reports: [report], fetchedAt: fetched), profileID: profileID, siteID: 2)

        #expect(cache.loadReportMetadata(profileID: profileID, siteID: 2, now: fetched.addingTimeInterval(60))?.reports == [report])
        #expect(cache.loadReportMetadata(profileID: profileID, siteID: 2, now: fetched.addingTimeInterval(86_399)) != nil)
        #expect(cache.loadReportMetadata(profileID: profileID, siteID: 2, now: fetched.addingTimeInterval(86_400)) == nil)
        #expect(cache.loadReportMetadata(profileID: profileID, siteID: 2, now: fetched.addingTimeInterval(-60)) == nil, "clock moved back")
        #expect(cache.loadReportMetadata(profileID: profileID, siteID: 3, now: fetched) == nil)
        #expect(cache.loadReportMetadata(profileID: UUID(), siteID: 2, now: fetched) == nil)

        cache.deleteAll(for: profileID)
        #expect(cache.loadReportMetadata(profileID: profileID, siteID: 2, now: fetched) == nil)
    }

    @Test func expiredMetadataIsReadableOnlyWhenAskedFor() throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        let cache = SnapshotCache(containerURL: container.url)
        let profileID = UUID()
        let fetched = Date(timeIntervalSince1970: 1_800_000_000)
        let report = Self.dimensionReport()
        try cache.saveReportMetadata(ReportMetadataSnapshot(reports: [report], fetchedAt: fetched), profileID: profileID, siteID: 2)

        #expect(cache.loadReportMetadata(profileID: profileID, siteID: 2, now: fetched.addingTimeInterval(10 * 86_400)) == nil)
        #expect(cache.loadStaleReportMetadata(profileID: profileID, siteID: 2)?.reports == [report])
        #expect(cache.loadStaleReportMetadata(profileID: profileID, siteID: 2)?.fetchedAt == fetched)
        #expect(cache.loadStaleReportMetadata(profileID: profileID, siteID: 3) == nil)
        #expect(cache.loadStaleReportMetadata(profileID: UUID(), siteID: 2) == nil)
    }

    @Test func deletingAServersReportListsLeavesItsOtherFilesAndOtherServers() throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        let cache = SnapshotCache(containerURL: container.url)
        cache.deleteReportMetadata(for: UUID())  // nothing cached yet
        let (edited, other) = (UUID(), UUID())
        let snapshot = ReportMetadataSnapshot(reports: [Self.dimensionReport()], fetchedAt: Date(timeIntervalSince1970: 1_800_000_000))
        for siteID in [2, 31] { try cache.saveReportMetadata(snapshot, profileID: edited, siteID: siteID) }
        try cache.saveReportMetadata(snapshot, profileID: other, siteID: 2)
        let sites = [MatomoSite(id: 2, name: "Shop", mainURL: "")]
        try cache.saveSites(sites, for: edited)

        cache.deleteReportMetadata(for: edited)
        #expect(cache.loadStaleReportMetadata(profileID: edited, siteID: 2) == nil)
        #expect(cache.loadStaleReportMetadata(profileID: edited, siteID: 31) == nil)
        #expect(cache.loadStaleReportMetadata(profileID: other, siteID: 2) != nil)
        #expect(cache.loadSites(for: edited) == sites)
    }

    /// What the widgets know of a server is another server's, or another token's, after an edit.
    @Test func editingAServerForgetsItsWidgetAnswersAndThatASiteHasNoGoals() throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        let cache = SnapshotCache(containerURL: container.url)
        let (edited, other, now) = (UUID(), UUID(), Date(timeIntervalSince1970: 1_800_000_000))
        for id in [edited, other] {
            try cache.saveWidgetGoals(WidgetGoalsSnapshot(profileID: id, siteID: 2, conversionsToday: 0, fetchedAt: now, isUnavailable: true))
            try cache.saveWidgetLive(WidgetLiveSnapshot(profileID: id, siteID: 2, visitors: nil, fetchedAt: now))
            for (siteID, goals) in [(2, []), (3, [MatomoGoal(id: 1, name: "Signup")])] {
                try cache.saveGoals(GoalsSnapshot(
                    profileID: id, siteID: siteID, range: .preset(.today), goals: goals, overall: nil, fetchedAt: now
                ))
            }
        }

        cache.deleteReportMetadata(for: edited)
        #expect(cache.loadWidgetGoals(profileID: edited, siteID: 2) == nil)
        #expect(cache.loadWidgetLive(profileID: edited, siteID: 2) == nil)
        #expect(cache.loadGoals(profileID: edited, siteID: 2, range: .preset(.today)) == nil)
        #expect(cache.loadGoals(profileID: edited, siteID: 3, range: .preset(.today)) != nil)
        #expect(cache.loadWidgetGoals(profileID: other, siteID: 2) != nil)
        #expect(cache.loadWidgetLive(profileID: other, siteID: 2) != nil)
        #expect(cache.loadGoals(profileID: other, siteID: 2, range: .preset(.today)) != nil)
    }

    @Test func newGroupsHaveTitlesAndDoNotChangeTheCatalog() {
        #expect(!BreakdownDescriptor.Group.ai.title.isEmpty && !BreakdownDescriptor.Group.custom.title.isEmpty)
        #expect(BreakdownCatalog.grouped.map(\.group) == [.pages, .acquisition, .audience, .events])
        #expect(BreakdownDescriptor.Group.allCases.dropFirst(4).prefix(2) == [.ai, .custom], "appended")
    }

    /// The fixture's AI reports are built from Matomo's public source, 5.x-dev, not captured from a server:
    /// modules, actions and column keys are the source's; some display names are approximations.
    @Test func handMadeFixtureDecodes() throws {
        let url = try #require(Bundle.module.url(forResource: "report-metadata", withExtension: "json", subdirectory: "Fixtures"))
        let reports = try JSONDecoder().decode(ReportMetadataList.self, from: Data(contentsOf: url)).reports
        #expect(reports.count == 13, "the entry without a module is dropped")

        let custom = ServerReportCatalog.descriptors(from: reports, modules: ["CustomDimensions"], group: .custom)
        #expect(custom.map(\.id) == ["dyn.CustomDimensions.getCustomDimension.3", "dyn.CustomDimensions.getCustomDimension.4"])
        #expect(custom.first?.extraParams == ["idDimension": "3"])

        let ai = ServerReportCatalog.descriptors(from: reports, modules: ["AIAgents", "BotTracking"], group: .ai)
        #expect(ai.map { "\($0.method) \($0.sortColumn)" } == [
            "BotTracking.getAIChatbotRequests requests",
            "BotTracking.getAIChatbotContentPages requests",
            "BotTracking.getAIChatbotContentDocuments requests",
            "BotTracking.getAIChatbotBrokenContent total_broken_requests",
            "BotTracking.getAIChatbotHumanFavouredPages discrepancy_score",
            "BotTracking.getAIChatbotAIFavouredPages discrepancy_score",
        ], "each list is sorted and valued by the number it is about")
        #expect(ai.last?.valueHeader == "Discrepancy score")
        #expect(ai.first?.valueHeader == "Requests")
        #expect(
            ServerReportCatalog.totals(from: reports, modules: ServerReportCatalog.aiModules).map(\.valueColumn)
                == ["nb_visits_ai_agent", "BotTracking_AIChatbotsRequests"]
        )
        #expect(ServerReportCatalog.totals(from: reports, modules: ["AIAgents", "BotTracking"]).map(\.method) == ["AIAgents.get", "BotTracking.get"])

        let pages = reports.first { $0.method == "Actions.getPageUrls" }
        #expect(pages?.metrics["bounce_rate"] == "Bounce Rate")
        #expect(pages?.valueColumn == "nb_visits")
    }

    @Test func reportRoundTripsThroughJSON() throws {
        let report = ReportMetadata(
            module: "CustomDimensions", action: "getCustomDimension", name: "Plan", category: "Custom", dimension: "Plan",
            metrics: ["nb_visits": "Visits"], parameters: ["idDimension": "3"]
        )
        #expect(try JSONDecoder().decode(ReportMetadata.self, from: JSONEncoder().encode(report)) == report)
    }
}
