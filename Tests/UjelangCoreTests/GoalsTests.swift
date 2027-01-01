import Foundation
import Testing
@testable import UjelangCore

@Suite("Goals and conversions")
struct GoalsTests {
    /// `Goals.getGoals` returns an object keyed by goal id ...
    static let goalsKeyed = #"""
    {"1":{"idsite":"1","idgoal":"1","name":"Newsletter","match_attribute":"url","pattern":"/danke","revenue":"0","deleted":"0"},
     "3":{"idsite":"1","idgoal":"3","name":"Shop order","revenue":"25.5","deleted":"0"}}
    """#
    /// ... or a list (Matomo 5 for sequential ids), or `[]` when the site has none.
    static let goalsList = #"[{"idsite":1,"idgoal":2,"name":"Signup","revenue":0}]"#

    @Test func goalsDecodeFromObjectListOrEmpty() throws {
        let keyed = try JSONDecoder().decode(MatomoGoalList.self, from: Data(Self.goalsKeyed.utf8)).goals
        #expect(keyed.map(\.id) == [1, 3], "sorted by id")
        #expect(keyed.map(\.name) == ["Newsletter", "Shop order"])
        #expect(keyed.last?.defaultRevenue == 25.5)

        let list = try JSONDecoder().decode(MatomoGoalList.self, from: Data(Self.goalsList.utf8)).goals
        #expect(list == [MatomoGoal(id: 2, name: "Signup", defaultRevenue: 0)])

        #expect(try JSONDecoder().decode(MatomoGoalList.self, from: Data("[]".utf8)).goals.isEmpty)
        #expect(try JSONDecoder().decode(MatomoGoalList.self, from: Data("{}".utf8)).goals.isEmpty)
    }

    @Test func goalSummaryDecodesStringsNumbersAndPercent() throws {
        let json = #"{"nb_conversions":"42","nb_visits_converted":"40","conversion_rate":"2.96%","revenue":"1049.5"}"#
        let summary = try JSONDecoder().decode(GoalSummary.self, from: Data(json.utf8))
        #expect(summary.conversions == 42)
        #expect(summary.visitsConverted == 40)
        #expect(summary.conversionRate?.numericValue == 2.96)
        #expect(summary.revenue == 1049.5)

        let numeric = try JSONDecoder().decode(GoalSummary.self, from: Data(#"{"nb_conversions":3,"conversion_rate":1.5,"revenue":0}"#.utf8))
        #expect(numeric.conversions == 3)
        #expect(numeric.visitsConverted == nil)
        #expect(numeric.conversionRate?.numericValue == 1.5)

        // No data for the period.
        let empty = try JSONDecoder().decode(GoalSummary.self, from: Data("[]".utf8))
        #expect(empty == GoalSummary(conversions: 0, visitsConverted: nil, conversionRate: nil, revenue: nil))
    }

    @Test func goalRequestsCarryTheirParameters() async throws {
        let transport = MockHTTPTransport { request in
            let query = queryDictionary(from: request.url)
            if query["method"] == "Goals.getGoals" {
                return (Data(Self.goalsKeyed.utf8), 200)
            }
            return (Data(#"{"nb_conversions":"5"}"#.utf8), 200)
        }
        let client = MatomoAPIClient(transport: transport)
        let goals = try await client.goals(profile: makeProfile(), token: "t", siteID: 7)
        #expect(goals.count == 2)
        _ = try await client.goalSummary(profile: makeProfile(), token: "t", siteID: 7, period: "day", date: "today")
        _ = try await client.goalSummary(profile: makeProfile(), token: "t", siteID: 7, period: "range", date: "2026-12-01,2026-12-14", goalID: 3)

        let queries = await transport.recordedRequests().map { queryDictionary(from: $0.url) }
        #expect(queries[0]["method"] == "Goals.getGoals")
        #expect(queries[0]["idSite"] == "7")
        #expect(queries[1]["method"] == "Goals.get")
        #expect(queries[1]["idGoal"] == nil, "all goals together")
        #expect(queries[1]["period"] == "day")
        #expect(queries[2]["idGoal"] == "3")
        #expect(queries[2]["date"] == "2026-12-01,2026-12-14")
    }

    @Test func revenueUsesTheSiteCurrencyOnlyWhenKnown() {
        let en = Locale(identifier: "en_US")
        #expect(GoalSummary.formatRevenue(1049.5, currencyCode: "EUR", locale: en) == "€1,049.50")
        #expect(GoalSummary.formatRevenue(1049.5, currencyCode: nil, locale: en) == "1,049.5")
        #expect(GoalSummary.formatRevenue(1049.5, currencyCode: "", locale: en) == "1,049.5")
    }

    @Test func sitesKeepTheirCurrency() throws {
        let json = #"[{"idsite":"1","name":"Shop","main_url":"https://shop.ch","currency":"CHF"},{"idsite":"2","name":"Blog","main_url":"https://b.ch"}]"#
        let sites = try JSONDecoder().decode([MatomoSite].self, from: Data(json.utf8))
        #expect(sites.map(\.currency) == ["CHF", nil])
        let roundTrip = try JSONDecoder().decode([MatomoSite].self, from: JSONEncoder().encode(sites))
        #expect(roundTrip == sites)
    }

    @Test func goalsCacheIsPerRangeAndDemoCoversSitesWithAndWithoutGoals() throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        let cache = SnapshotCache(containerURL: container.url)
        let profileID = UUID()
        let snapshot = GoalsSnapshot(
            profileID: profileID, siteID: 1, range: .preset(.last7),
            goals: [MatomoGoal(id: 1, name: "Newsletter", defaultRevenue: nil)],
            overall: GoalSummary(conversions: 9, visitsConverted: 8, conversionRate: FlexiblePercent(1.2), revenue: nil),
            fetchedAt: Date(timeIntervalSince1970: 1_800_000_000)
        )
        try cache.saveGoals(snapshot)
        #expect(cache.loadGoals(profileID: profileID, siteID: 1, range: .preset(.last7)) == snapshot)
        #expect(cache.loadGoals(profileID: profileID, siteID: 1, range: .preset(.today)) == nil)
        #expect(FileManager.default.fileExists(atPath: container.url
            .appendingPathComponent("snapshots-v\(SnapshotCache.schemaVersion)")
            .appendingPathComponent("goals-\(profileID.uuidString)-1-last7.json").path))

        let withGoals = DemoDataProvider.goalsSnapshot(siteID: DemoDataProvider.sites[0].id, range: .preset(.today))
        #expect(!withGoals.goals.isEmpty)
        #expect(withGoals.overall?.conversions ?? 0 > 0)
        let summaries = withGoals.goals.map { DemoDataProvider.goalSummary(siteID: DemoDataProvider.sites[0].id, goalID: $0.id, range: .preset(.today)) }
        #expect(summaries.map(\.conversions).reduce(0, +) == withGoals.overall?.conversions)

        let noGoals = DemoDataProvider.goalsSnapshot(siteID: DemoDataProvider.sites[2].id, range: .preset(.today))
        #expect(noGoals.goals.isEmpty, "one demo site has no goals, so the card hides")
        #expect(noGoals.overall == nil)
    }
}
