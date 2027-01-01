import Foundation
import Testing
@testable import UjelangCore

@Suite("Page speed")
struct PageSpeedTests {
    private func speed(_ json: String) throws -> PageSpeed {
        try JSONDecoder().decode(PageSpeed.self, from: Data(json.utf8))
    }

    // MARK: - Decoding

    @Test func pageSpeedDecodesNumbersStringsAndEmptyArray() throws {
        let numbers = try speed(#"""
        {"avg_time_network":0.12,"avg_time_server":0.3,"avg_time_transfer":0.05,"avg_time_dom_processing":0.4,
         "avg_time_dom_completion":0.2,"avg_time_on_load":0.01,"avg_page_load_time":1.08,"nb_hits":40}
        """#)
        #expect(numbers == PageSpeed(
            network: 0.12, server: 0.3, transfer: 0.05, domProcessing: 0.4, domCompletion: 0.2, onLoad: 0.01, total: 1.08
        ))
        #expect(numbers.hasData)

        // Numbers as strings and whole numbers; what can't be read, is missing or below zero is nil.
        let strings = try speed(#"""
        {"avg_time_network":"0.12","avg_time_server":1,"avg_time_transfer":" 0.05 ","avg_time_dom_processing":"fast",
         "avg_time_dom_completion":null,"avg_time_on_load":-1,"avg_page_load_time":"2.5"}
        """#)
        #expect(strings == PageSpeed(network: 0.12, server: 1, transfer: 0.05, total: 2.5))
        #expect(strings.hasData)

        // No timing data: PHP's empty object, an empty object, zeros, and the row in a list.
        for empty in ["[]", "{}", #"{"nb_hits":3}"#] {
            let none = try speed(empty)
            #expect(none == PageSpeed(), "\(empty)")
            #expect(!none.hasData, "\(empty)")
            #expect(none.phases.isEmpty, "\(empty)")
        }
        let zeros = try speed(#"{"avg_time_network":0,"avg_page_load_time":"0"}"#)
        #expect(zeros == PageSpeed(network: 0, total: 0))
        #expect(!zeros.hasData)
        #expect(try speed(#"[{"avg_page_load_time":0.8}]"#) == PageSpeed(total: 0.8))

        // Something else than figures is an error, not "no data".
        for unreadable in [#""none""#, "3", #"["a","b"]"#] {
            #expect(throws: DecodingError.self, "\(unreadable)") { _ = try speed(unreadable) }
        }

        // What is encoded decodes again.
        #expect(try JSONDecoder().decode(PageSpeed.self, from: JSONEncoder().encode(numbers)) == numbers)
        #expect(try JSONDecoder().decode(PageSpeed.self, from: JSONEncoder().encode(PageSpeed())) == PageSpeed())
    }

    @Test func phasesDropZeroAndMissing() {
        let all = PageSpeed(network: 0.1, server: 0.2, transfer: 0.3, domProcessing: 0.4, domCompletion: 0.5, onLoad: 0.6, total: 2.1)
        #expect(all.phases.map(\.seconds) == [0.1, 0.2, 0.3, 0.4, 0.5, 0.6])
        #expect(all.phases.map(\.name).count == 6)
        #expect(Set(all.phases.map(\.name)).count == 6)
        #expect(all.phases.allSatisfy { !$0.name.isEmpty })

        let some = PageSpeed(network: 0, server: 0.2, transfer: nil, domProcessing: 0.4, domCompletion: 0, onLoad: nil, total: 0.6)
        #expect(some.phases.map(\.seconds) == [0.2, 0.4])
        #expect(some.phases.map(\.name) == [all.phases[1].name, all.phases[3].name], "in Matomo's order")
        #expect(PageSpeed(total: 1.2).phases.isEmpty)
        #expect(PageSpeed(total: 1.2).hasData)
        #expect(!PageSpeed(network: 0.4).hasData, "the headline is the total")
    }

    // MARK: - Ranking

    @Test func slowestNeedsTenHitsAndSortsBySeconds() {
        func row(_ label: String, _ hits: Int, _ seconds: Double) -> PageSpeedRow {
            PageSpeedRow(id: "https://example.com\(label)", label: label, url: "https://example.com\(label)", hits: hits, seconds: seconds)
        }
        #expect(PageSpeedRanking.minimumHits == 10)
        let rows = [
            row("/home", 900, 0.8), row("/once", 1, 30), row("/nine", 9, 12), row("/ten", 10, 4.5),
            row("/untimed", 500, 0), row("/slow", 40, 6.2), row("/tie-few", 20, 0.8),
        ]
        #expect(PageSpeedRanking.slowest(rows).map(\.label) == ["/slow", "/ten", "/home", "/tie-few"])
        #expect(PageSpeedRanking.slowest(rows, limit: 2).map(\.label) == ["/slow", "/ten"])
        #expect(PageSpeedRanking.slowest(rows, limit: 0).isEmpty)
        #expect(PageSpeedRanking.slowest([]).isEmpty)
        let many = (0..<30).map { row("/p\($0)", 10 + $0, Double($0 + 1)) }
        #expect(PageSpeedRanking.slowest(many).count == 20)
        #expect(PageSpeedRanking.slowest(many).first?.label == "/p29")
    }

    // MARK: - Requests

    @Test func historyKeepsDaysWithoutDataAsNil() async throws {
        let answer = #"""
        {"2026-12-22":{"avg_page_load_time":"1.5","avg_time_server":0.4},"2026-12-20":{"avg_page_load_time":0.9},
         "2026-12-21":[],"2026-12-23":{"avg_page_load_time":0},"2026-12-24":"none","2026-12-25":{"avg_time_server":0.2}}
        """#
        let transport = MockHTTPTransport { _ in (Data(answer.utf8), 200) }
        let client = MatomoAPIClient(transport: transport)
        let days = try await client.pageSpeedHistory(profile: makeProfile(), token: "t", siteID: 4)
        #expect(days == [
            PageSpeedDay(dateKey: "2026-12-20", seconds: 0.9),
            PageSpeedDay(dateKey: "2026-12-21", seconds: nil),
            PageSpeedDay(dateKey: "2026-12-22", seconds: 1.5),
            PageSpeedDay(dateKey: "2026-12-23", seconds: nil),
            PageSpeedDay(dateKey: "2026-12-24", seconds: nil),
            PageSpeedDay(dateKey: "2026-12-25", seconds: nil),
        ])
        _ = try await client.pageSpeedHistory(profile: makeProfile(), token: "t", siteID: 4, days: 16)
        _ = try await client.pageSpeed(
            profile: makeProfile(), token: "t", siteID: 4, period: "range", date: "2026-12-01,2026-12-24", segment: "browserCode==FF"
        )

        let queries = await transport.recordedRequests().map { queryDictionary(from: $0.url) }
        try #require(queries.count == 3)
        #expect(queries[0]["method"] == "PagePerformance.get")
        #expect(queries[0]["idSite"] == "4")
        #expect(queries[0]["period"] == "day")
        #expect(queries[0]["date"] == "last30")
        #expect(queries[0]["segment"] == nil)
        #expect(queries[1]["date"] == "last16")
        #expect(queries[2]["method"] == "PagePerformance.get")
        #expect(queries[2]["period"] == "range")
        #expect(queries[2]["date"] == "2026-12-01,2026-12-24")
        #expect(queries[2]["segment"] == "browserCode==FF")

        // No days at all, and what is kept decodes again.
        let empty = MatomoAPIClient(transport: MockHTTPTransport { _ in (Data("[]".utf8), 200) })
        #expect(try await empty.pageSpeedHistory(profile: makeProfile(), token: "t", siteID: 4).isEmpty)
        #expect(try JSONDecoder().decode([PageSpeedDay].self, from: JSONEncoder().encode(days)) == days)
        // A server without the plugin is an error the catalog calls "unavailable", not an empty answer.
        let off = MatomoAPIClient(transport: MockHTTPTransport { _ in
            (Data(#"{"result":"error","message":"The plugin PagePerformance is not enabled."}"#.utf8), 200)
        })
        do {
            _ = try await off.pageSpeed(profile: makeProfile(), token: "t", siteID: 4, period: "day", date: "today")
            Issue.record("expected an error")
        } catch {
            #expect(BreakdownCatalog.isUnavailable(error))
        }
    }

    @Test func pageSpeedRowsRequestFlatPagesByHits() async throws {
        let answer = #"""
        [{"label":"/blog/post","url":"https://example.com/blog/post","nb_hits":"120","avg_page_load_time":"1.25"},
         {"label":"/","url":"https://example.com/","nb_hits":300,"avg_page_load_time":0.6},
         "x",
         {"label":"/untimed","url":"https://example.com/untimed","nb_hits":50},
         {"label":"/blog/post","url":"https://example.com/blog/post","nb_hits":4,"avg_page_load_time":"slow"},
         {"label":"/no-address","nb_hits":12,"avg_page_load_time":2},
         {"label":"Others","nb_hits":900,"avg_page_load_time":3,"issummaryrow":true}]
        """#
        let transport = MockHTTPTransport { _ in (Data(answer.utf8), 200) }
        let client = MatomoAPIClient(transport: transport)
        let rows = try await client.pageSpeedRows(profile: makeProfile(), token: "t", siteID: 4, period: "day", date: "yesterday")
        #expect(rows == [
            PageSpeedRow(id: "https://example.com/blog/post", label: "/blog/post", url: "https://example.com/blog/post", hits: 120, seconds: 1.25),
            PageSpeedRow(id: "https://example.com/", label: "/", url: "https://example.com/", hits: 300, seconds: 0.6),
            PageSpeedRow(id: "https://example.com/untimed", label: "/untimed", url: "https://example.com/untimed", hits: 50, seconds: 0),
            PageSpeedRow(id: "https://example.com/blog/post#1", label: "/blog/post", url: "https://example.com/blog/post", hits: 4, seconds: 0),
            PageSpeedRow(id: "/no-address", label: "/no-address", url: nil, hits: 12, seconds: 2),
        ], "without the row that stands for many pages")
        _ = try await client.pageSpeedRows(
            profile: makeProfile(), token: "t", siteID: 4, period: "week", date: "today", segment: "browserCode==FF", limit: 25
        )

        let queries = await transport.recordedRequests().map { queryDictionary(from: $0.url) }
        try #require(queries.count == 2)
        #expect(queries[0]["method"] == "Actions.getPageUrls")
        #expect(queries[0]["flat"] == "1")
        #expect(queries[0]["filter_sort_column"] == "nb_hits")
        #expect(queries[0]["filter_sort_order"] == "desc")
        #expect(queries[0]["filter_limit"] == "100")
        #expect(queries[0]["idSite"] == "4")
        #expect(queries[0]["period"] == "day")
        #expect(queries[0]["date"] == "yesterday")
        #expect(queries[0]["segment"] == nil)
        #expect(queries[1]["filter_limit"] == "25")
        #expect(queries[1]["period"] == "week")
        #expect(queries[1]["segment"] == "browserCode==FF")

        // No pages, as a list or as PHP's empty object.
        let empty = MatomoAPIClient(transport: MockHTTPTransport { _ in (Data("[]".utf8), 200) })
        #expect(try await empty.pageSpeedRows(profile: makeProfile(), token: "t", siteID: 4, period: "day", date: "today").isEmpty)
    }

    // MARK: - Demo

    @Test func demoPageSpeedIsTheSameEveryTime() {
        let now = ISO8601DateFormatter().date(from: "2026-12-17T12:00:00Z")!
        let demo = DemoDataProvider.pageSpeed(siteID: 1, range: .preset(.last7), now: now)
        #expect(demo.speed.hasData)
        #expect(demo.speed.phases.count == 6)
        let total = try! #require(demo.speed.total)
        #expect(abs(demo.speed.phases.reduce(0) { $0 + $1.seconds } - total) < 0.001, "the phases add up to the headline")
        let today = DayStamp(date: now)
        #expect(demo.history.map(\.dateKey) == (0..<30).map { today.adding(days: $0 - 29).matomoString })
        #expect(demo.history.allSatisfy { ($0.seconds ?? 0) > 0 })
        #expect(!demo.rows.isEmpty)
        #expect(demo.rows.allSatisfy { $0.url != nil && $0.seconds > 0 })
        #expect(!PageSpeedRanking.slowest(demo.rows).isEmpty)
        #expect(Set(demo.rows.map(\.id)).count == demo.rows.count)

        let again = DemoDataProvider.pageSpeed(siteID: 1, range: .preset(.last7), now: now)
        #expect(again.speed == demo.speed)
        #expect(again.history == demo.history)
        #expect(again.rows == demo.rows)
    }
}
