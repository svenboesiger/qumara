import Foundation
import Testing
@testable import UjelangCore

@Suite("Saved segments")
struct SegmentTests {
    /// `+`, `;`, `,`, `=`, `@`, `>` and an already-encoded `%2F` inside a value.
    static let definition = "referrerKeyword=@a+b;visitCount>=2,pageUrl=@%2Fshop"
    static let encoded = "referrerKeyword%3D%40a%2Bb%3BvisitCount%3E%3D2%2CpageUrl%3D%40%252Fshop"

    private static func rawQuery(_ request: URLRequest) -> String {
        request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.percentEncodedQuery } ?? ""
    }

    @Test(arguments: [AuthStyle.postBody, .header, .query])
    func segmentIsPercentEncodedExactly(_ authStyle: AuthStyle) throws {
        let request = try MatomoRequestBuilder.buildRequest(
            baseURL: URL(string: "https://matomo.example.org")!,
            token: "abc",
            authStyle: authStyle,
            allowInsecureHTTP: false,
            method: "VisitsSummary.get",
            params: ["idSite": "1", "period": "day", "date": "today", "segment": Self.definition]
        )
        let query = Self.rawQuery(request)
        #expect(query.contains("segment=\(Self.encoded)"))
        #expect(!query.contains("+"), "a literal + would reach PHP as a space")
        // Decoding once gives back the definition unchanged.
        #expect(queryDictionary(from: request.url)["segment"] == Self.definition)
    }

    @Test func plusInAnyValueIsEncoded() throws {
        let request = try MatomoRequestBuilder.buildRequest(
            baseURL: URL(string: "https://matomo.example.org")!,
            token: "abc",
            authStyle: .postBody,
            allowInsecureHTTP: false,
            method: "API.getRowEvolution",
            params: ["label": "C++ tips"]
        )
        #expect(Self.rawQuery(request).contains("label=C%2B%2B%20tips"))
    }

    @Test func everyDashboardRequestCarriesTheSegment() async throws {
        let transport = MockHTTPTransport { request in
            let method = queryDictionary(from: request.url)["method"] ?? ""
            if method == "VisitsSummary.get" {
                let date = queryDictionary(from: request.url)["date"] ?? ""
                return (Data((date.hasPrefix("last") ? #"{"2026-12-20":{"nb_visits":4}}"# : #"{"nb_visits":"4"}"#).utf8), 200)
            }
            return (Data("[]".utf8), 200)
        }
        let client = MatomoAPIClient(transport: transport)
        let snapshot = try await client.fetchSiteDashboard(
            profile: makeProfile(), token: "t", siteID: 1, range: .preset(.last7), segment: Self.definition
        )
        #expect(snapshot.segment == Self.definition)
        let requests = await transport.recordedRequests()
        #expect(requests.count >= 6)
        for request in requests {
            let method = queryDictionary(from: request.url)["method"] ?? ""
            if method == "Annotations.getAll" {
                // Annotations belong to the site, not to a segment.
                #expect(!Self.rawQuery(request).contains("segment="))
            } else {
                #expect(Self.rawQuery(request).contains("segment=\(Self.encoded)"), "\(method)")
            }
        }

        let plain = try await client.fetchSiteDashboard(profile: makeProfile(), token: "t", siteID: 1, range: .preset(.today))
        #expect(plain.segment == nil)
        #expect(await transport.recordedRequests().dropFirst(requests.count).allSatisfy { !Self.rawQuery($0).contains("segment=") })
    }

    @Test func savedSegmentsDecodeAndFilterBySite() throws {
        let json = #"""
        [{"idsegment":"4","name":"Returning","definition":"visitorType==returning","enable_only_idsite":"0","auto_archive":"1"},
         {"idsegment":"7","name":"Shop only","definition":"pageUrl=@%2Fshop","enable_only_idsite":"2","auto_archive":"0"},
         {"idsegment":"9","name":"","definition":""}]
        """#
        let all = try JSONDecoder().decode(SavedSegmentList.self, from: Data(json.utf8)).segments
        #expect(all.map(\.id) == [4, 7], "empty definitions are dropped")
        #expect(all[0] == SavedSegment(id: 4, name: "Returning", definition: "visitorType==returning", siteID: nil, isPreProcessed: true))
        #expect(all[1].siteID == 2)
        #expect(all[1].isPreProcessed == false)
        #expect(SavedSegment.applicable(all, to: 1).map(\.id) == [4])
        #expect(SavedSegment.applicable(all, to: 2).map(\.id) == [4, 7])
        #expect(try JSONDecoder().decode(SavedSegmentList.self, from: Data("{}".utf8)).segments.isEmpty)
    }

    @Test func segmentRequestsAskForTheSite() async throws {
        let transport = MockHTTPTransport { _ in (Data("[]".utf8), 200) }
        let client = MatomoAPIClient(transport: transport)
        #expect(try await client.savedSegments(profile: makeProfile(), token: "t", siteID: 3).isEmpty)
        let query = queryDictionary(from: try #require(await transport.recordedRequests().first).url)
        #expect(query["method"] == "SegmentEditor.getAll")
        #expect(query["idSite"] == "3")
    }

    @Test func segmentedResultsNeverShareACacheFileWithUnsegmentedOnes() throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        let cache = SnapshotCache(containerURL: container.url)
        let profileID = UUID()
        let all = DemoDataProvider.dashboardSnapshot(siteID: 1, range: .preset(.today))
        func reprofiled(_ snapshot: SiteDashboardSnapshot) -> SiteDashboardSnapshot {
            SiteDashboardSnapshot(
                profileID: profileID, siteID: 1, range: snapshot.range, summary: snapshot.summary,
                actionsSummary: snapshot.actionsSummary, sparkline: snapshot.sparkline, topPages: snapshot.topPages,
                topReferrers: snapshot.topReferrers, topCountries: snapshot.topCountries, fetchedAt: snapshot.fetchedAt,
                previousSummary: snapshot.previousSummary, segment: snapshot.segment
            )
        }
        let unsegmented = reprofiled(all)
        let segmented = reprofiled(DemoDataProvider.dashboardSnapshot(siteID: 1, range: .preset(.today), segment: "visitorType==returning"))
        #expect(segmented.summary.visits < unsegmented.summary.visits)
        try cache.saveDashboard(unsegmented)
        try cache.saveDashboard(segmented)

        #expect(cache.loadDashboard(profileID: profileID, siteID: 1, range: .preset(.today)) == unsegmented)
        #expect(cache.loadDashboard(profileID: profileID, siteID: 1, range: .preset(.today), segment: "visitorType==returning") == segmented)
        #expect(cache.loadDashboard(profileID: profileID, siteID: 1, range: .preset(.today), segment: "visitorType==new") == nil)

        let suffix = SegmentKey.suffix(for: "visitorType==returning")
        #expect(suffix.hasPrefix("-seg") && suffix.count == 12)
        #expect(SegmentKey.suffix(for: nil).isEmpty)
        #expect(SegmentKey.suffix(for: "").isEmpty)
        let directory = container.url.appendingPathComponent("snapshots-v\(SnapshotCache.schemaVersion)")
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("dashboard-\(profileID.uuidString)-1-today\(suffix).json").path))

        // Breakdowns and goals are keyed the same way.
        try cache.saveBreakdown(BreakdownSnapshot(
            profileID: profileID, siteID: 1, range: .preset(.today), descriptorID: "devices.type",
            rows: [RankedRow(id: "a", label: "a", value: 1)], fetchedAt: Date(), segment: "visitorType==returning"
        ))
        #expect(cache.loadBreakdown(profileID: profileID, siteID: 1, range: .preset(.today), descriptorID: "devices.type") == nil)
        #expect(cache.loadBreakdown(profileID: profileID, siteID: 1, range: .preset(.today), descriptorID: "devices.type", segment: "visitorType==returning") != nil)
        try cache.saveGoals(GoalsSnapshot(
            profileID: profileID, siteID: 1, range: .preset(.today), goals: [], overall: nil, fetchedAt: Date(), segment: "visitorType==returning"
        ))
        #expect(cache.loadGoals(profileID: profileID, siteID: 1, range: .preset(.today)) == nil)

        // Caches written before segments existed are unsegmented.
        let legacy = try JSONEncoder().encode(unsegmented)
        let decoded = try JSONDecoder().decode(SiteDashboardSnapshot.self, from: legacy)
        #expect(decoded.segment == nil)
    }

    @Test func demoSegmentsScaleEveryNumberAndOneIsEmpty() {
        let segments = DemoDataProvider.savedSegments(siteID: 1)
        #expect(segments.count >= 3)
        let all = DemoDataProvider.dashboardSnapshot(siteID: 1, range: .preset(.last7))
        let returning = DemoDataProvider.dashboardSnapshot(siteID: 1, range: .preset(.last7), segment: segments[0].definition)
        #expect(returning.segment == segments[0].definition)
        #expect(returning.summary.visits < all.summary.visits)
        #expect(returning.sparkline.count == all.sparkline.count)
        #expect(returning.topPages.first?.value ?? 0 < all.topPages.first?.value ?? 0)
        let rows = DemoDataProvider.breakdownRows(descriptorID: "devices.type", siteID: 1, range: .preset(.last7), segment: segments[0].definition)
        #expect(rows.first?.value ?? 0 < DemoDataProvider.breakdownRows(descriptorID: "devices.type", siteID: 1, range: .preset(.last7)).first?.value ?? 0)

        // One demo segment is "not processed": it returns nothing, like a server with browser archiving off.
        let empty = segments.first { !$0.isPreProcessed }
        #expect(empty != nil)
        let none = DemoDataProvider.dashboardSnapshot(siteID: 1, range: .preset(.last7), segment: empty?.definition)
        #expect(none.summary.visits == 0)
        #expect(none.topPages.isEmpty)
    }
}
