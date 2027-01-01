import Foundation
import Testing
@testable import UjelangCore

@Suite("Page detail")
struct PageDetailTests {
    private static let page = "https://a.ch/blog/c++?x=1&y=2"

    private func client(_ answer: String) -> (MatomoAPIClient, MockHTTPTransport) {
        let transport = MockHTTPTransport { _ in (Data(answer.utf8), 200) }
        return (MatomoAPIClient(transport: transport), transport)
    }

    // MARK: - Figures

    @Test func pageMetricsDecodeStringsAndMissingColumns() async throws {
        let strings = #"""
        [{"label":"/blog/c++","nb_hits":"120","nb_visits":"90","entry_nb_visits":"40","exit_nb_visits":"35",
          "bounce_rate":"45%","exit_rate":"38.9%","avg_time_on_page":"64","avg_page_load_time":"0.82"}]
        """#
        let full = try #require(try await client(strings).0.pageMetrics(
            url: Self.page, profile: makeProfile(), token: "t", siteID: 4, period: "range", date: "last7"
        ))
        #expect(full == PageMetrics(
            pageviews: 120, visits: 90, entries: 40, exits: 35,
            bounceRate: FlexiblePercent(numericValue: 45, display: "45%"),
            exitRate: FlexiblePercent(numericValue: 38.9, display: "38.9%"),
            avgTimeOnPageSeconds: 64, avgLoadTimeSeconds: 0.82
        ))

        // Numbers as numbers, most columns missing, one unreadable, and the row without its list.
        let sparse = #"{"label":"/x","nb_hits":7,"avg_time_on_page":12.6,"exit_nb_visits":"many","bounce_rate":null}"#
        let few = try #require(try await client(sparse).0.pageMetrics(
            url: Self.page, profile: makeProfile(), token: "t", siteID: 4, period: "day", date: "today"
        ))
        #expect(few.pageviews == 7)
        #expect(few.visits == nil)
        #expect(few.entries == nil)
        #expect(few.exits == nil)
        #expect(few.bounceRate?.numericValue == nil)
        #expect(few.exitRate == nil)
        #expect(few.avgTimeOnPageSeconds == 12)
        #expect(few.avgLoadTimeSeconds == nil)

        let noHits = try #require(try await client(#"[{"label":"/x","nb_visits":3}]"#).0.pageMetrics(
            url: Self.page, profile: makeProfile(), token: "t", siteID: 4, period: "day", date: "today"
        ))
        #expect(noHits.pageviews == 0)
        #expect(noHits.visits == 3)

        // What is kept decodes again.
        #expect(try JSONDecoder().decode(PageMetrics.self, from: JSONEncoder().encode(full)) == full)
    }

    @Test func pageMetricsNilForEmptyArray() async throws {
        for answer in ["[]", "{}"] {
            let metrics = try await client(answer).0.pageMetrics(
                url: Self.page, profile: makeProfile(), token: "t", siteID: 4, period: "day", date: "today"
            )
            #expect(metrics == nil, "\(answer)")
        }
        // An error is no empty answer.
        await #expect(throws: MatomoError.self) {
            _ = try await client(#"{"result":"error","message":"The plugin Actions is not enabled."}"#).0.pageMetrics(
                url: Self.page, profile: makeProfile(), token: "t", siteID: 4, period: "day", date: "today"
            )
        }
    }

    // MARK: - Trend

    @Test func pageTrendFillsMissingDaysWithZero() async throws {
        let answer = #"""
        {"2026-12-21":[{"label":"/x","nb_hits":"9","nb_visits":"4"}],
         "2026-12-19":[{"label":"/x","nb_hits":5}],
         "2026-12-20":[],
         "2026-12-22":{"label":"/x","nb_hits":2},
         "2026-12-23":[{"label":"/x","nb_visits":8}]}
        """#
        let trend = try await client(answer).0.pageTrend(url: Self.page, profile: makeProfile(), token: "t", siteID: 4)
        #expect(trend.map(\.dateKey) == ["2026-12-19", "2026-12-20", "2026-12-21", "2026-12-22", "2026-12-23"])
        #expect(trend.map(\.visits) == [5, 0, 9, 2, 0])
        #expect(try await client("[]").0.pageTrend(url: Self.page, profile: makeProfile(), token: "t", siteID: 4).isEmpty)
    }

    // MARK: - Transitions

    private static let transitions = #"""
    {"date":"2026-12-18,2026-12-24",
     "pageMetrics":{"pageviews":"120","entries":40,"exits":"35","loops":2},
     "previousPages":[{"label":"a.ch/","referrals":"30"},{"label":"a.ch/blog","referrals":12},{"label":"Others","referrals":"3"}],
     "previousSiteSearches":[{"label":"c++","referrals":"4"},{"label":"swift","referrals":3}],
     "followingPages":[{"label":"a.ch/kontakt","referrals":"22"},{"label":404,"referrals":1}],
     "followingSiteSearches":[{"label":"rust","referrals":"2"}],
     "outlinks":[{"label":"swift.org","referrals":"6"}],
     "downloads":[{"label":"a.ch/files/x.pdf","referrals":"5"}],
     "referrers":[
       {"label":"Direct Entry","shortName":"direct","visits":"25","details":[]},
       {"label":"Search Engines","shortName":"search","visits":11,"details":[{"label":"Google","referrals":"11"}]},
       {"label":"Newsletter","visits":"4"}]}
    """#

    private func decodeTransitions(_ json: String) throws -> PageTransitions {
        try JSONDecoder().decode(PageTransitions.self, from: Data(json.utf8))
    }

    @Test func transitionsDecodeArraysAndEmptyObjects() throws {
        let full = try decodeTransitions(Self.transitions)
        let counts = [full.pageviews, full.entries, full.exits, full.loops]
        #expect(counts == [120, 40, 35, 2])
        #expect(full.previousPages.map(\.label) == ["a.ch/", "a.ch/blog", "Others"])
        #expect(full.previousPages.map(\.count) == [30, 12, 3])
        #expect(full.followingPages == [
            PageFlow(id: "a.ch/kontakt", label: "a.ch/kontakt", count: 22), PageFlow(id: "404", label: "404", count: 1),
        ])
        #expect(full.outlinks == [PageFlow(id: "swift.org", label: "swift.org", count: 6)])
        #expect(full.downloads == [PageFlow(id: "a.ch/files/x.pdf", label: "a.ch/files/x.pdf", count: 5)])
        #expect(!full.isEmpty)

        // Every list once as PHP's empty array, also where an object is expected.
        let lists = ["previousPages", "previousSiteSearches", "followingPages", "followingSiteSearches", "outlinks", "downloads", "referrers"]
        for name in lists + ["pageMetrics"] {
            var object = try #require(try JSONSerialization.jsonObject(with: Data(Self.transitions.utf8)) as? [String: Any])
            object[name] = [Any]()
            let one = try decodeTransitions(String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self))
            #expect(one.previousPages.isEmpty == (name == "previousPages"), "\(name)")
            #expect(one.followingPages.isEmpty == (name == "followingPages"), "\(name)")
            #expect(one.outlinks.isEmpty == (name == "outlinks"), "\(name)")
            #expect(one.downloads.isEmpty == (name == "downloads"), "\(name)")
            #expect(one.referrers.isEmpty == (name == "referrers"), "\(name)")
            #expect(one.searchesBefore == (name == "previousSiteSearches" ? 0 : 7), "\(name)")
            #expect(one.searchesAfter == (name == "followingSiteSearches" ? 0 : 2), "\(name)")
            #expect(one.pageviews == (name == "pageMetrics" ? 0 : 120), "\(name)")
            #expect(!one.isEmpty, "\(name)")
        }

        // Nothing at all: `[]`, `{}`, empty objects for the lists, missing keys, zeros.
        let nothing = [
            "[]", "{}", #"{"pageMetrics":{},"previousPages":{},"referrers":{},"outlinks":{}}"#,
            #"{"pageMetrics":{"pageviews":0,"loops":"0"},"previousPages":[],"followingPages":[{"label":"x","referrals":0}]}"#,
        ]
        for answer in nothing {
            let empty = try decodeTransitions(answer)
            #expect(empty.isEmpty, "\(answer)")
            #expect(empty == PageTransitions(), "\(answer)")
        }

        // PHP sends a list whose keys are not 0, 1, 2 … as an object; a row that isn't one is left out.
        let keyed = try decodeTransitions(#"""
        {"previousPages":{"0":{"label":"a","referrals":"5"},"2":{"label":"b","referrals":"9"}},
         "followingPages":[{"label":"a","referrals":2},"x",{"label":"a","referrals":"1"},{"referrals":4}]}
        """#)
        #expect(keyed.previousPages.map(\.label) == ["b", "a"])
        #expect(keyed.followingPages.map(\.count) == [4, 2, 1])
        #expect(Set(keyed.followingPages.map(\.id)).count == 3, "ids are distinct")
    }

    @Test func transitionsReferrerPrefersShortName() throws {
        let referrers = try decodeTransitions(Self.transitions).referrers
        #expect(referrers == [
            PageFlow(id: "direct", label: "direct", count: 25),
            PageFlow(id: "search", label: "search", count: 11),
            PageFlow(id: "Newsletter", label: "Newsletter", count: 4),
        ])
        // The short names don't depend on the token's language, so the app can name them in its own.
        #expect(referrers.map(\.channelTitle) == ["Direct Entry", "Search Engines", "Newsletter"])
        #expect(["website", "campaign", "social"].map { PageFlow(id: $0, label: $0, count: 1).channelTitle }
            == ["Websites", "Campaigns", "Social Networks"])
        // The other lists count referrals; a referrer counts visits.
        let other = try decodeTransitions(#"{"referrers":[{"label":"Websites","shortName":"","visits":3,"referrals":99}]}"#)
        #expect(other.referrers == [PageFlow(id: "Websites", label: "Websites", count: 3)])
    }

    @Test func transitionsSumSiteSearches() throws {
        let full = try decodeTransitions(Self.transitions)
        #expect(full.searchesBefore == 7)
        #expect(full.searchesAfter == 2)
        let odd = try decodeTransitions(#"{"previousSiteSearches":[{"label":"a","referrals":"x"},{"label":"b","referrals":2.0},{"label":"c"}]}"#)
        #expect(odd.searchesBefore == 2)
        #expect(odd.searchesAfter == 0)
    }

    // MARK: - Rows

    @Test func pageURLStripsUniqueSuffixAndRejectsLabels() throws {
        #expect(RankedRow(id: "https://a.ch/x#2", label: "/x", value: 1).pageURL == "https://a.ch/x")
        #expect(RankedRow(id: "/x", label: "/x", value: 1).pageURL == nil)
        #expect(RankedRow(id: "https://a.ch/x", label: "/x", value: 1).pageURL == "https://a.ch/x")
        #expect(RankedRow(id: "http://a.ch/x?p=1#top", label: "/x", value: 1).pageURL == "http://a.ch/x?p=1#top")
        #expect(RankedRow(id: "HTTPS://a.ch/", label: "/", value: 1).pageURL == "HTTPS://a.ch/")
        #expect(RankedRow(id: "ftp://a.ch/x", label: "/x", value: 1).pageURL == nil)
        #expect(RankedRow(id: "https://", label: "", value: 1).pageURL == nil)
        #expect(RankedRow(id: "ch:Switzerland", label: "Switzerland", value: 1, code: "ch").pageURL == nil)

        // As the server sends them: the address is the row's id, twice the same one gets a suffix, "Others" has none.
        let decoder = JSONDecoder()
        decoder.userInfo[.rankedRowValueColumn] = "nb_hits"
        let rows = RankedRow.withUniqueIDs(try decoder.decode([RankedRow].self, from: Data(#"""
        [{"label":"/x","nb_hits":5,"url":"https://a.ch/x"},{"label":"/x","nb_hits":3,"url":"https://a.ch/x"},
         {"label":"Others","nb_hits":2,"issummaryrow":true},{"label":"/blog/Others","nb_hits":1}]
        """#.utf8)))
        #expect(rows.map(\.pageURL) == ["https://a.ch/x", "https://a.ch/x", nil, nil])
    }

    // MARK: - Requests

    @Test func loadTimeComesFromTheListOfPages() async throws {
        let transport = MockHTTPTransport { _ in
            (Data(#"[{"label":"/y","nb_hits":9,"url":"https://a.ch/y","avg_page_load_time":3},{"label":"/x","nb_hits":5,"url":"https://a.ch/x","avg_page_load_time":1.25},{"label":"/z","nb_hits":1,"url":"https://a.ch/z"}]"#.utf8), 200)
        }
        let client = MatomoAPIClient(transport: transport)
        func seconds(_ url: String) async throws -> Double? {
            try await client.pageLoadTime(url: url, profile: makeProfile(), token: "t", siteID: 4, period: "range", date: "last7", segment: "a==b")
        }
        #expect(try await seconds("https://a.ch/x") == 1.25)
        #expect(try await seconds("https://a.ch/z") == nil, "no timing data")
        #expect(try await seconds("https://a.ch/unlisted") == nil)
        let query = queryDictionary(from: await transport.recordedRequests().first?.url)
        #expect(query["method"] == "Actions.getPageUrls")
        #expect(query["segment"] == "a==b")
        #expect(query["date"] == "last7")
        #expect(PageMetrics(pageviews: 5, visits: 4).withLoadTime(1.25) == PageMetrics(pageviews: 5, visits: 4, avgLoadTimeSeconds: 1.25))
    }

    @Test func pageRequestsSendUrlTypeAndSegment() async throws {
        let transport = MockHTTPTransport { request in
            let method = queryDictionary(from: request.url)["method"] ?? ""
            return (Data((method == "Transitions.getTransitionsForAction" ? "{}" : "[]").utf8), 200)
        }
        let client = MatomoAPIClient(transport: transport)
        let segment = "visitorType==new;browserCode==FF"
        _ = try await client.pageMetrics(
            url: Self.page, profile: makeProfile(), token: "t", siteID: 4, period: "range", date: "last7", segment: segment
        )
        _ = try await client.pageTrend(url: Self.page, profile: makeProfile(), token: "t", siteID: 4, segment: segment)
        _ = try await client.pageTransitions(
            url: Self.page, profile: makeProfile(), token: "t", siteID: 4, period: "range", date: "last7", segment: segment
        )
        _ = try await client.pageTransitions(
            url: Self.page, profile: makeProfile(), token: "t", siteID: 4, period: "day", date: "today"
        )
        let requests = await transport.recordedRequests()
        let queries = requests.map { queryDictionary(from: $0.url) }
        try #require(queries.count == 4)

        #expect(queries[0]["method"] == "Actions.getPageUrl")
        #expect(queries[0]["pageUrl"] == Self.page)
        #expect(queries[0]["period"] == "range")
        #expect(queries[0]["date"] == "last7")
        #expect(queries[0]["idSite"] == "4")
        #expect(queries[0]["segment"] == segment)

        #expect(queries[1]["method"] == "Actions.getPageUrl")
        #expect(queries[1]["pageUrl"] == Self.page)
        #expect(queries[1]["period"] == "day")
        #expect(queries[1]["date"] == "last30")
        #expect(queries[1]["segment"] == segment)

        #expect(queries[2]["method"] == "Transitions.getTransitionsForAction")
        #expect(queries[2]["actionName"] == Self.page)
        #expect(queries[2]["actionType"] == "url")
        #expect(queries[2]["limitBeforeGrouping"] == "5")
        #expect(queries[2]["period"] == "range")
        #expect(queries[2]["date"] == "last7")
        #expect(queries[2]["idSite"] == "4")
        #expect(queries[2]["segment"] == segment)
        #expect(queries[2]["pageUrl"] == nil)

        #expect(queries[3]["segment"] == nil)

        // The address arrives as it is: its own `+`, `&` and `?` encoded once.
        for (request, name) in zip(requests, ["pageUrl", "pageUrl", "actionName", "actionName"]) {
            let raw = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.percentEncodedQuery } ?? ""
            #expect(raw.contains("\(name)=https://a.ch/blog/c%2B%2B?x%3D1%26y%3D2"), "\(raw)")
            #expect(String(decoding: request.httpBody ?? Data(), as: UTF8.self) == "token_auth=t")
        }
    }

    // MARK: - Demo

    @Test func demoPageDetailIsStablePerAddress() throws {
        let now = Date(timeIntervalSince1970: 1_797_854_400) // 2026-12-21
        let rows = DemoDataProvider.breakdownRows(descriptorID: "pages.urls", siteID: 1, range: .preset(.last7), now: now)
        let row = try #require(rows.first)
        let url = try #require(row.pageURL)
        for id in ["pages.urls", "pages.entry", "pages.exit"] {
            let demo = DemoDataProvider.breakdownRows(descriptorID: id, siteID: 1, range: .preset(.last7), now: now)
            #expect(!demo.isEmpty && demo.allSatisfy { $0.pageURL != nil }, "\(id)")
        }

        let first = DemoDataProvider.pageDetail(url: url, siteID: 1, range: .preset(.last7), now: now)
        let again = DemoDataProvider.pageDetail(url: url, siteID: 1, range: .preset(.last7), now: now)
        #expect(first.metrics == again.metrics)
        #expect(first.trend == again.trend)
        #expect(first.transitions == again.transitions)
        #expect(first.metrics.pageviews == row.value, "the figure of the row that was tapped")
        #expect(first.transitions.pageviews == row.value)
        #expect(first.trend.count == 30)
        #expect(first.trend.last?.dateKey == "2026-12-21")
        #expect(!first.transitions.isEmpty)
        #expect(first.transitions.exits == first.metrics.exits)

        let other = DemoDataProvider.pageDetail(url: try #require(rows.last?.pageURL), siteID: 1, range: .preset(.last7), now: now)
        #expect(other.metrics != first.metrics)
        #expect(other.trend != first.trend)
        // An address the demo doesn't list still has figures.
        #expect(DemoDataProvider.pageDetail(url: "https://alpenblog.ch/neu", siteID: 1, range: .preset(.today), now: now).metrics.pageviews > 0)
    }
}
