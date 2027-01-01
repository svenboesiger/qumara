import Foundation
import Testing
@testable import UjelangCore

@Suite("Per-row evolution")
struct RowEvolutionTests {
    /// Documented shape: `reportData` maps each day to the matching row (a one-element list) or `[]`.
    static let fixture = #"""
    {"reportData":{
      "2026-12-19":[{"label":"Chrome","nb_visits":"12","nb_actions":"30"}],
      "2026-12-20":[],
      "2026-12-21":[{"label":"Chrome","nb_visits":7}]
    },
    "metadata":{"columns":{"nb_visits":"Visits"},"dimension":"Browser"}}
    """#

    @Test func decodesDaysIncludingEmptyOnes() throws {
        let evolution = try RowEvolution.decode(Data(Self.fixture.utf8), column: "nb_visits")
        #expect(evolution.points.map(\.dateKey) == ["2026-12-19", "2026-12-20", "2026-12-21"])
        #expect(evolution.points.map(\.visits) == [12, 0, 7])
        #expect(evolution.total == 19)
    }

    @Test func toleratesOtherShapes() throws {
        // Without the `reportData` wrapper, with a row object instead of a list, and a missing column.
        let bare = #"{"2026-12-02":{"label":"x","nb_visits":"3"},"2026-12-01":[{"label":"x"}],"2026-12-03":[]}"#
        let evolution = try RowEvolution.decode(Data(bare.utf8), column: "nb_visits")
        #expect(evolution.points.map(\.dateKey) == ["2026-12-01", "2026-12-02", "2026-12-03"])
        #expect(evolution.points.map(\.visits) == [0, 3, 0])

        #expect(try RowEvolution.decode(Data("[]".utf8), column: "nb_visits").points.isEmpty)
        #expect(throws: (any Error).self) {
            try RowEvolution.decode(Data(#""nonsense""#.utf8), column: "nb_visits")
        }
    }

    /// On a Watch with a 32-bit `Int` the limit is 2^31.
    @Test func aNumberTooLargeForAnIntIsNoNumber() throws {
        let huge = #"{"2026-12-01":[{"nb_visits":1e30}],"2026-12-02":[{"nb_visits":"-1e30"}],"2026-12-03":[{"nb_visits":2.6}]}"#
        let evolution = try RowEvolution.decode(Data(huge.utf8), column: "nb_visits")
        #expect(evolution.points.map(\.visits) == [0, 0, 2])
    }

    @Test func requestNamesTheReportRowAndColumn() async throws {
        let transport = MockHTTPTransport { _ in (Data(Self.fixture.utf8), 200) }
        let client = MatomoAPIClient(transport: transport)
        let descriptor = try #require(BreakdownCatalog.descriptor(id: "devices.browser"))
        let evolution = try await client.rowEvolution(
            descriptor, label: "C++ & Co", profile: makeProfile(), token: "t", siteID: 4, segment: "visitorType==new"
        )
        #expect(evolution.points.count == 3)
        let request = try #require(await transport.recordedRequests().first)
        let query = queryDictionary(from: request.url)
        #expect(query["method"] == "API.getRowEvolution")
        #expect(query["apiModule"] == "DevicesDetection")
        #expect(query["apiAction"] == "getBrowsers")
        #expect(query["label"] == "C%2B%2B%20%26%20Co", "encoded once more: the server splits plain labels at commas")
        #expect(query["column"] == "nb_visits")
        #expect(query["period"] == "day")
        #expect(query["date"] == "last30")
        #expect(query["idSite"] == "4")
        #expect(query["segment"] == "visitorType==new")
        let raw = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.percentEncodedQuery } ?? ""
        #expect(raw.contains("label=C%252B%252B%2520%2526%2520Co"))
    }

    @Test func onlyVisitBasedUnflattenedReportsSupportIt() {
        for descriptor in BreakdownCatalog.all {
            #expect(descriptor.supportsRowEvolution == (descriptor.extraParams["flat"] == nil && descriptor.sortColumn == "nb_visits"), "\(descriptor.id)")
        }
        #expect(BreakdownCatalog.descriptor(id: "devices.type")?.supportsRowEvolution == true)
        #expect(BreakdownCatalog.descriptor(id: "pages.urls")?.supportsRowEvolution == false)
    }

    @Test func demoEvolutionHasThirtyStableDays() {
        let now = Date(timeIntervalSince1970: 1_797_854_400) // 2026-12-21
        let first = DemoDataProvider.rowEvolution(descriptorID: "devices.browser", label: "Safari", siteID: 1, now: now)
        let again = DemoDataProvider.rowEvolution(descriptorID: "devices.browser", label: "Safari", siteID: 1, now: now)
        let other = DemoDataProvider.rowEvolution(descriptorID: "devices.browser", label: "Firefox", siteID: 1, now: now)
        #expect(first.points.count == 30)
        #expect(first == again)
        #expect(first.points.map(\.visits) != other.points.map(\.visits))
        #expect(first.points.allSatisfy { $0.visits > 0 })
    }
}
