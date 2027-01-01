import Foundation
import Testing
@testable import UjelangCore

@Suite("World map")
struct WorldMapTests {
    private static let now = Date(timeIntervalSince1970: 1_798_200_000)

    // MARK: - Outlines

    @Test func bundledMapDecodesAndHasSwitzerland() throws {
        let map = WorldMap.bundled
        #expect(map.countries.count > 150)
        #expect(map.countries.contains { $0.code == "ch" })
        // Lower-case codes as Matomo sends them, each once; the two territories without a code have none.
        let codes = map.countries.map(\.code).filter { !$0.isEmpty }
        #expect(codes.allSatisfy { $0.count == 2 && $0 == $0.lowercased() })
        #expect(Set(codes).count == codes.count)
        #expect(map.countries.filter { $0.code.isEmpty }.count == 2)
        #expect(!codes.contains("aq"), "Antarctica is left out")
        // Natural Earth has no ISO code of its own for these three.
        for code in ["fr", "no", "xk"] {
            #expect(codes.contains(code), "\(code)")
        }
        #expect(map.countries.allSatisfy { !$0.rings.isEmpty && $0.rings.allSatisfy { $0.count >= 3 } })
        let points = map.countries.flatMap(\.rings).joined()
        #expect(points.allSatisfy { (-180...180).contains($0.lon) && (-90...90).contains($0.lat) })

        let url = try #require(WorldMap.bundledFile)
        let size = try #require(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        #expect(size <= 150_000)
    }

    @Test func mapDecodesTheCompactFormatAndRefusesAnythingElse() throws {
        let map = try WorldMap.decode(Data(#"[{"c":"CH","r":[[[6,46],[10,46],[10,48],[6,48]],[[1,1],[2,2]]]},{"c":"","r":[[[0,0],[1,0],[1,1]]]}]"#.utf8))
        #expect(map.countries == [
            WorldMap.Country(code: "ch", rings: [[
                MapPoint(lon: 6, lat: 46), MapPoint(lon: 10, lat: 46), MapPoint(lon: 10, lat: 48), MapPoint(lon: 6, lat: 48),
            ]]),
            WorldMap.Country(code: "", rings: [[MapPoint(lon: 0, lat: 0), MapPoint(lon: 1, lat: 0), MapPoint(lon: 1, lat: 1)]]),
        ], "a ring of two points is no area")
        #expect(map.country(code: "CH")?.code == "ch")
        #expect(map.country(code: "") == nil)
        #expect(map.country(code: "de") == nil)
        #expect(throws: (any Error).self) { try WorldMap.decode(Data(#"{"c":"ch"}"#.utf8)) }
        #expect(throws: (any Error).self) { try WorldMap.decode(Data(#"[{"c":"ch","r":[[[6]]]}]"#.utf8)) }
    }

    // MARK: - Projection

    @Test func equalEarthMapsOriginAndCorners() {
        let origin = EqualEarth.project(MapPoint(lon: 0, lat: 0))
        #expect(origin.x == 0)
        #expect(origin.y == 0)
        #expect(abs(EqualEarth.project(MapPoint(lon: 180, lat: 0)).x - 2.7066) < 0.001)
        #expect(abs(EqualEarth.project(MapPoint(lon: -180, lat: 0)).x + 2.7066) < 0.001)
        #expect(abs(EqualEarth.project(MapPoint(lon: 0, lat: 90)).y - 1.3174) < 0.001)
        #expect(abs(EqualEarth.project(MapPoint(lon: 0, lat: -90)).y + 1.3174) < 0.001)
        #expect(abs(EqualEarth.xLimit - 2.7066) < 0.0001)
        #expect(abs(EqualEarth.yLimit - 1.3174) < 0.0001)
        // North is up in the projection's own terms, and east is right; a latitude beyond the pole is the pole.
        let zurich = EqualEarth.project(MapPoint(lon: 8.5, lat: 47.4))
        #expect(zurich.x > 0 && zurich.x < 0.2)
        #expect(zurich.y > 0.85 && zurich.y < 0.95)
        #expect(EqualEarth.project(MapPoint(lon: 0, lat: 120)).y == EqualEarth.project(MapPoint(lon: 0, lat: 90)).y)
    }

    // MARK: - Centroid

    @Test func centroidOfSwitzerlandIsInsideItsBounds() throws {
        let centroid = try #require(WorldMap.bundled.centroid(of: "ch"))
        #expect((5.9...10.5).contains(centroid.lon))
        #expect((45.8...47.9).contains(centroid.lat))
        #expect(WorldMap.bundled.centroid(of: "CH") == centroid)
        #expect(WorldMap.bundled.centroid(of: "xx") == nil)
        #expect(WorldMap.bundled.centroid(of: "") == nil)
    }

    @Test func centroidUsesLargestRing() throws {
        // France is in Europe, not in Guiana.
        let france = try #require(WorldMap.bundled.centroid(of: "fr"))
        #expect((-5...8.5).contains(france.lon))
        #expect((42...51.5).contains(france.lat))

        // The area centroid, not the mean of the corners: the many points on the left don't pull it over.
        let map = try WorldMap.decode(Data(#"""
        [{"c":"aa","r":[[[100,0],[101,0],[101,1]],[[0,0],[0,1],[0,2],[0,3],[0,4],[4,4],[4,0]]]}]
        """#.utf8))
        let centroid = try #require(map.centroid(of: "aa"))
        #expect(abs(centroid.lon - 2) < 0.000_001)
        #expect(abs(centroid.lat - 2) < 0.000_001)
    }

    @Test func largestRingIsTheOneTheCentroidIsOf() throws {
        let map = try WorldMap.decode(Data(#"""
        [{"c":"aa","r":[[[100,0],[101,0],[101,1]],[[0,0],[0,4],[4,4],[4,0]]]},{"c":"bb","r":[[[0,0],[1,1],[2,2]]]}]
        """#.utf8))
        #expect(map.largestRing(of: "AA") == [MapPoint(lon: 0, lat: 0), MapPoint(lon: 0, lat: 4), MapPoint(lon: 4, lat: 4), MapPoint(lon: 4, lat: 0)])
        // A ring without an area has no centroid, and is no part to circle.
        #expect(map.largestRing(of: "bb") == nil)
        #expect(map.largestRing(of: "xx") == nil)
        #expect(map.largestRing(of: "") == nil)
        // Fiji's largest island is east of Australia, in one piece on one side of the map.
        let fiji = try #require(WorldMap.bundled.largestRing(of: "fj"))
        #expect(fiji.allSatisfy { (176...180).contains($0.lon) && (-19...(-16)).contains($0.lat) })
    }

    // MARK: - Counts

    @Test func countsDropUnknownAndSummaryRows() throws {
        let decoder = JSONDecoder()
        decoder.userInfo[.rankedRowValueColumn] = "nb_visits"
        let rows = try decoder.decode([RankedRow].self, from: Data(#"""
        [{"label":"Switzerland","nb_visits":120,"code":"ch"},{"label":"Germany","nb_visits":"40","code":"DE"},
         {"label":"Unknown","nb_visits":9,"code":"xx"},{"label":"Others","nb_visits":7},
         {"label":"-1","nb_visits":3,"code":"at"},{"label":"Nowhere","nb_visits":2},
         {"label":"Schweiz","nb_visits":5,"code":" ch "},{"label":"France","nb_visits":0,"code":"fr"}]
        """#.utf8))
        #expect(CountryCounts.make(rows: rows) == ["ch": 125, "de": 40])
        #expect(CountryCounts.make(rows: []) == [:])
    }

    @Test func shadeIsZeroForZeroAndTopStepForTheMaximum() {
        #expect(CountryCounts.shade(value: 0, maximum: 500) == 0)
        #expect(CountryCounts.shade(value: -3, maximum: 500) == 0)
        #expect(CountryCounts.shade(value: 500, maximum: 500) == 5)
        #expect(CountryCounts.shade(value: 900, maximum: 500) == 5)
        #expect(CountryCounts.shade(value: 1, maximum: 1) == 5)
        #expect(CountryCounts.shade(value: 4, maximum: 0) == 5)
        #expect(CountryCounts.shade(value: 1, maximum: 100_000) == 1)
        #expect(CountryCounts.shade(value: 500, maximum: 500, steps: 3) == 3)
        // Logarithmic: a tenth of the maximum is still in the upper half, and the steps never go down.
        #expect(CountryCounts.shade(value: 1_000, maximum: 10_000) == 4)
        let shades = (1...10_000).map { CountryCounts.shade(value: $0, maximum: 10_000) }
        #expect(shades == shades.sorted())
        #expect(Set(shades) == [1, 2, 3, 4, 5])
    }

    // MARK: - Now

    @Test func liveCountsKeepOnlyTheLastThirtyMinutes() {
        func visit(_ code: String?, secondsAgo: TimeInterval) -> LiveCountryVisit {
            LiveCountryVisit(countryCode: code, lastActionAt: Self.now - secondsAgo)
        }
        #expect(LiveCountries.windowSeconds == 1_800)
        let counts = LiveCountries.counts([
            visit("ch", secondsAgo: 10), visit("CH", secondsAgo: 1_799), visit("ch", secondsAgo: 1_800),
            visit("ch", secondsAgo: 1_801), visit("de", secondsAgo: 60), visit("fr", secondsAgo: 7_200),
            visit("xx", secondsAgo: 5), visit(nil, secondsAgo: 5), visit("", secondsAgo: 5),
            // The server's clock is a little ahead of the device's.
            visit("at", secondsAgo: -20),
        ], now: Self.now)
        #expect(counts == ["ch": 3, "de": 1, "at": 1])
        #expect(LiveCountries.counts([], now: Self.now) == [:])
    }

    /// What `Live.getLastVisitsDetails` sends when `showColumns` is not honoured.
    private static let fullVisits = #"""
    [{"idSite":"3","idVisit":"8841","visitIp":"203.0.113.7","visitorId":"a1b2c3d4e5f60718","userId":"anna@example.com",
      "fingerprint":"f00d","actionDetails":[{"type":"action","url":"https://example.com/secret","pageTitle":"Secret"}],
      "countryCode":"ch","country":"Switzerland","city":"Bern","latitude":"46.948","longitude":"7.447",
      "lastActionTimestamp":1798199990,"lastActionDateTime":"2026-12-25 12:39:50","referrerName":"Google"},
     {"idVisit":"8840","visitIp":"198.51.100.2","visitorId":"0011223344556677","countryCode":"DE",
      "lastActionTimestamp":"1798199000"},
     {"idVisit":"8839","visitIp":"198.51.100.3","countryCode":false,"lastActionTimestamp":1798198000},
     {"idVisit":"8838","visitIp":"198.51.100.4","countryCode":"fr"},
     "x"]
    """#
    /// The same visits when it is.
    private static let twoColumnVisits = #"""
    [{"countryCode":"ch","lastActionTimestamp":1798199990},{"countryCode":"DE","lastActionTimestamp":"1798199000"},
     {"countryCode":false,"lastActionTimestamp":1798198000},{"countryCode":"fr"},"x"]
    """#
    private static let expectedVisits = [
        LiveCountryVisit(countryCode: "ch", lastActionAt: Date(timeIntervalSince1970: 1_798_199_990)),
        LiveCountryVisit(countryCode: "DE", lastActionAt: Date(timeIntervalSince1970: 1_798_199_000)),
        LiveCountryVisit(countryCode: nil, lastActionAt: Date(timeIntervalSince1970: 1_798_198_000)),
    ]

    @Test func liveVisitDecodesOnlyCountryAndTime() throws {
        let full = try JSONDecoder().decode(LiveCountryVisitList.self, from: Data(Self.fullVisits.utf8)).visits
        // A visit without a time is left out; the others have a country and a time, and nothing else.
        #expect(full == Self.expectedVisits)
        // An answer with every column decodes the same as one with the two that were asked for.
        let two = try JSONDecoder().decode(LiveCountryVisitList.self, from: Data(Self.twoColumnVisits.utf8)).visits
        #expect(two == full)

        // The value has no field for an address or a visitor, and so nothing of them in any description.
        for visit in full {
            #expect(Mirror(reflecting: visit).children.compactMap(\.label).sorted() == ["countryCode", "lastActionAt"])
            for text in [String(describing: visit), String(reflecting: visit)] {
                for secret in ["203.0.113.7", "198.51.100", "a1b2c3d4e5f60718", "anna@example.com", "8841", "Bern", "secret"] {
                    #expect(!text.contains(secret), "\(secret)")
                }
            }
        }

        // No visits, as an empty list; an answer without one readable visit is an error, not an empty map.
        #expect(try JSONDecoder().decode(LiveCountryVisitList.self, from: Data("[]".utf8)).visits.isEmpty)
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(LiveCountryVisitList.self, from: Data(#"[{"countryCode":"ch"},"x"]"#.utf8))
        }
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(LiveCountryVisitList.self, from: Data(#"{"countryCode":"ch"}"#.utf8))
        }
    }

    /// A busy site has more visits in half an hour than one page holds.
    @Test func liveCountriesReadsOnUntilThePagesReachPastTheWindow() async throws {
        let now = Self.now
        @Sendable func visits(_ count: Int, secondsAgo: Int) -> String {
            let stamp = Int(now.timeIntervalSince1970) - secondsAgo
            return "[" + Array(repeating: #"{"countryCode":"ch","lastActionTimestamp":\#(stamp)}"#, count: count).joined(separator: ",") + "]"
        }
        // Two full pages within the half hour, then one that ends before it began.
        let busy = MockHTTPTransport { request in
            switch queryDictionary(from: request.url)["filter_offset"] {
            case nil: (Data(visits(500, secondsAgo: 60).utf8), 200)
            case "500": (Data(visits(500, secondsAgo: 900).utf8), 200)
            case "1000": (Data((String(visits(120, secondsAgo: 1_500).dropLast()) + "," + visits(380, secondsAgo: 2_400).dropFirst()).utf8), 200)
            default: (Data("[]".utf8), 500)
            }
        }
        let all = try await MatomoAPIClient(transport: busy).liveCountries(profile: makeProfile(), token: "t", siteID: 3, now: now)
        #expect(LiveCountries.counts(all, now: now) == ["ch": 1_120])
        #expect(await busy.recordedRequests().count == 3)

        // Never more than four pages, and a later page that fails only leaves the count short.
        let endless = MockHTTPTransport { _ in (Data(visits(500, secondsAgo: 60).utf8), 200) }
        #expect(try await MatomoAPIClient(transport: endless).liveCountries(profile: makeProfile(), token: "t", siteID: 3, now: now).count == 2_000)
        #expect(await endless.recordedRequests().count == 4)
        let failing = MockHTTPTransport { request in
            queryDictionary(from: request.url)["filter_offset"] == nil ? (Data(visits(500, secondsAgo: 60).utf8), 200) : (Data("no".utf8), 500)
        }
        #expect(try await MatomoAPIClient(transport: failing).liveCountries(profile: makeProfile(), token: "t", siteID: 3, now: now).count == 500)
        // A quiet site: one request.
        let quiet = MockHTTPTransport { _ in (Data(visits(3, secondsAgo: 60).utf8), 200) }
        #expect(try await MatomoAPIClient(transport: quiet).liveCountries(profile: makeProfile(), token: "t", siteID: 3, now: now).count == 3)
        #expect(await quiet.recordedRequests().count == 1)
    }

    @Test func liveCountriesAsksForTwoColumns() async throws {
        let transport = MockHTTPTransport { _ in (Data(Self.fullVisits.utf8), 200) }
        let client = MatomoAPIClient(transport: transport)
        let visits = try await client.liveCountries(profile: makeProfile(), token: "t", siteID: 3)
        #expect(visits == Self.expectedVisits)
        _ = try await client.liveCountries(profile: makeProfile(), token: "t", siteID: 3, segment: "browserCode==FF")

        let queries = await transport.recordedRequests().map { queryDictionary(from: $0.url) }
        try #require(queries.count == 2)
        #expect(queries[0]["method"] == "Live.getLastVisitsDetails")
        #expect(queries[0]["idSite"] == "3")
        #expect(queries[0]["period"] == "day")
        #expect(queries[0]["date"] == "today")
        #expect(queries[0]["doNotFetchActions"] == "1")
        #expect(queries[0]["showColumns"] == "countryCode,lastActionTimestamp")
        #expect(queries[0]["filter_limit"] == "500")
        #expect(queries[0]["filter_offset"] == nil)
        #expect(queries[0]["segment"] == nil)
        #expect(queries[1]["segment"] == "browserCode==FF")

        // A server without the plugin, or a token that may not read visits: an error the screen takes as "not
        // available", with no text of the server's.
        let off = MatomoAPIClient(transport: MockHTTPTransport { _ in
            (Data(#"{"result":"error","message":"The plugin Live is not enabled. Visitor a1b2c3d4e5f60718"}"#.utf8), 200)
        })
        do {
            _ = try await off.liveCountries(profile: makeProfile(), token: "t", siteID: 3)
            Issue.record("expected an error")
        } catch {
            #expect(BreakdownCatalog.isUnavailable(error))
            #expect(!String(describing: error).contains("a1b2c3d4e5f60718"))
        }
        // An unreadable answer names no visit either.
        let odd = MatomoAPIClient(transport: MockHTTPTransport { _ in (Data(#"[{"visitIp":"203.0.113.7"}]"#.utf8), 200) })
        do {
            _ = try await odd.liveCountries(profile: makeProfile(), token: "t", siteID: 3)
            Issue.record("expected an error")
        } catch {
            #expect(!BreakdownCatalog.isUnavailable(error))
            #expect(!String(describing: error).contains("203.0.113.7"))
        }
    }

    // MARK: - Demo

    @Test func demoMapIsTheSameEveryTimeAndOnTheMap() {
        let rows = DemoDataProvider.mapCountries(siteID: 1, range: .preset(.last7), now: Self.now)
        #expect(rows == DemoDataProvider.mapCountries(siteID: 1, range: .preset(.last7), now: Self.now))
        let dashboard = DemoDataProvider.dashboardSnapshot(siteID: 1, range: .preset(.last7), now: Self.now)
        #expect(Array(rows.prefix(dashboard.topCountries.count)) == dashboard.topCountries, "the dashboard's countries first")
        #expect(rows.count == 14)
        #expect(rows.map(\.value) == rows.map(\.value).sorted(by: >))
        let counts = CountryCounts.make(rows: rows)
        #expect(counts.count == rows.count)
        #expect(counts.keys.allSatisfy { WorldMap.bundled.country(code: $0) != nil })
        // A segment has fewer visits in the same countries.
        let part = DemoDataProvider.mapCountries(siteID: 1, range: .preset(.last7), segment: "visitorType==new", now: Self.now)
        #expect(part.map(\.code) == rows.map(\.code))
        #expect(part[0].value < rows[0].value)

        // "Now": the visitors of the dashboard's pill.
        for site in DemoDataProvider.sites {
            let live = DemoDataProvider.liveCountries(siteID: site.id)
            #expect(live == DemoDataProvider.liveCountries(siteID: site.id))
            #expect(live.values.reduce(0, +) == DemoDataProvider.liveVisitors(siteID: site.id), "\(site.name)")
            #expect(live.values.allSatisfy { $0 > 0 })
            #expect(live.keys.allSatisfy { WorldMap.bundled.centroid(of: $0) != nil })
        }
        // Mostly from the site's first country, the others far apart, so that the dots can be told apart on a phone:
        // no two closer than a fifteenth of the map's width.
        let first = DemoDataProvider.liveCountries(siteID: 1)
        #expect(first["ch"] == 5)
        #expect(first.count >= 6)
        #expect(first.allSatisfy { $0.key == "ch" || $0.value < 5 })
        let places = first.keys.sorted().compactMap { WorldMap.bundled.centroid(of: $0) }.map(EqualEarth.project)
        for (index, place) in places.enumerated() {
            for other in places.dropFirst(index + 1) {
                let distance = ((place.x - other.x) * (place.x - other.x) + (place.y - other.y) * (place.y - other.y)).squareRoot()
                #expect(distance > 2 * EqualEarth.xLimit / 15)
            }
        }
    }
}
