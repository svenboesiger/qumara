import Foundation
import Testing
@testable import UjelangCore

/// Answers follow Matomo's own expected test output (plugins/Ecommerce/tests/System/expected), not a real server.
@Suite("Ecommerce reports")
struct EcommerceTests {
    private static let order = #"{"nb_conversions":"4","nb_visits_converted":2,"revenue":"13351.11","items":"12","avg_order_revenue":"3337.78","conversion_rate":"40%"}"#
    private static let cart = #"{"nb_conversions":3,"revenue":7530.33,"items":12,"avg_order_revenue":2510.11,"conversion_rate":"60%"}"#
    private static let pluginOff = #"{"result":"error","message":"The plugin Goals is not activated."}"#

    private func client(order: String, cart: @escaping @Sendable () throws -> (Data, Int)) -> (MatomoAPIClient, MockHTTPTransport) {
        let transport = MockHTTPTransport { request in
            queryDictionary(from: request.url)["idGoal"] == "ecommerceAbandonedCart" ? try cart() : (Data(order.utf8), 200)
        }
        return (MatomoAPIClient(transport: transport), transport)
    }

    private func summary(_ client: MatomoAPIClient, segment: String? = nil) async throws -> EcommerceSummary {
        try await client.ecommerceSummary(
            profile: makeProfile(), token: "t", siteID: 7, period: "range", date: "last7", segment: segment
        )
    }

    @Test func ecommerceSummaryDecodesStringNumbersAndEmptyArray() async throws {
        let (shop, transport) = client(order: Self.order) { (Data(Self.cart.utf8), 200) }
        let answer = try await summary(shop, segment: "countryCode==ch")
        #expect(answer == EcommerceSummary(
            orders: 4, revenue: 13351.11, averageOrderValue: 3337.78, items: 12,
            conversionRate: FlexiblePercent(numericValue: 40, display: "40%"), abandonedCarts: 3, abandonedRevenue: 7530.33
        ))
        let queries = await transport.recordedRequests().map { queryDictionary(from: $0.url) }
        #expect(queries.map { $0["idGoal"] } == ["ecommerceOrder", "ecommerceAbandonedCart"])
        for query in queries {
            #expect(query["method"] == "Goals.get")
            #expect(query["idSite"] == "7")
            #expect(query["period"] == "range")
            #expect(query["date"] == "last7")
            #expect(query["segment"] == "countryCode==ch")
        }

        let (quiet, _) = client(order: "[]") { (Data("[]".utf8), 200) }
        let empty = try await summary(quiet)
        #expect(empty.orders == 0)
        #expect(empty.revenue == 0)
        #expect(empty.averageOrderValue == nil)
        #expect(empty.abandonedCarts == 0)
        #expect(empty.abandonedRevenue == 0)

        // What is written to the cache reads back, abandoned carts included.
        #expect(try JSONDecoder().decode(EcommerceSummary.self, from: JSONEncoder().encode(answer)) == answer)
    }

    @Test func abandonedCartFailureKeepsOrderSummary() async throws {
        let failures: [@Sendable () throws -> (Data, Int)] = [
            { (Data(Self.pluginOff.utf8), 200) },
            { (Data(), 500) },
            { throw URLError(.timedOut) },
        ]
        for failure in failures {
            let (client, _) = client(order: Self.order, cart: failure)
            let answer = try await summary(client)
            #expect(answer.orders == 4)
            #expect(answer.revenue == 13351.11)
            #expect(answer.abandonedCarts == nil)
            #expect(answer.abandonedRevenue == nil)
        }
        // Orders are required, and once they are refused the carts are not asked for.
        let (refused, transport) = client(order: Self.pluginOff) { (Data(Self.cart.utf8), 200) }
        await #expect(throws: MatomoError.self) { try await summary(refused) }
        #expect(await transport.recordedRequests().count == 1)
    }

    @Test func productsSortByRevenueAndDecodeDecimals() async throws {
        // The third row was only viewed: Matomo leaves revenue, quantity and orders out.
        let transport = MockHTTPTransport { _ in
            (Data(#"""
            [{"label":"Map","revenue":"1500.33","quantity":"3","orders":"2","avg_price":500.11,"conversion_rate":"0%"},
             {"label":404,"revenue":30,"quantity":3,"orders":3},
             {"label":"Seen","nb_visits":2,"avg_price":832.78}]
            """#.utf8), 200)
        }
        let client = MatomoAPIClient(transport: transport)
        for dimension in ProductDimension.allCases {
            let rows = try await client.products(
                dimension, profile: makeProfile(), token: "t", siteID: 7, period: "day", date: "today", segment: "a==b"
            )
            #expect(rows == [
                ProductRow(id: "Map", label: "Map", revenue: 1500.33, quantity: 3, orders: 2),
                ProductRow(id: "404", label: "404", revenue: 30, quantity: 3, orders: 3),
                ProductRow(id: "Seen", label: "Seen", revenue: 0, quantity: 0, orders: 0),
            ])
        }
        let queries = await transport.recordedRequests().map { queryDictionary(from: $0.url) }
        #expect(queries.map { $0["method"] } == ["Goals.getItemsName", "Goals.getItemsSku", "Goals.getItemsCategory"])
        for query in queries {
            #expect(query["filter_sort_column"] == "revenue")
            #expect(query["filter_sort_order"] == "desc")
            #expect(query["filter_limit"] == "50")
            #expect(query["segment"] == "a==b")
        }
    }

    @Test func productRowsWithRepeatedOrEmptyLabelsKeepUniqueIDs() async throws {
        let transport = MockHTTPTransport { _ in
            (Data(#"[{"label":"A","revenue":5},{"label":"A#1","revenue":4},{"label":"A","revenue":3},{"label":"","revenue":2},{"revenue":1},{"label":null}]"#.utf8), 200)
        }
        let rows = try await MatomoAPIClient(transport: transport).products(
            .name, profile: makeProfile(), token: "t", siteID: 7, period: "day", date: "today", segment: nil
        )
        #expect(rows.map(\.label) == ["A", "A#1", "A", "", "", ""])
        #expect(Set(rows.map(\.id)).count == 6)
        #expect(rows.map(\.revenue) == [5, 4, 3, 2, 1, 0])
    }

    @Test func siteEcommerceFlagAcceptsIntStringBoolAndAbsence() throws {
        let cases: [(String, Bool?)] = [
            (#","ecommerce":1"#, true), (#","ecommerce":"1""#, true), (#","ecommerce":true"#, true),
            (#","ecommerce":0"#, false), (#","ecommerce":"0""#, false), (#","ecommerce":false"#, false),
            ("", nil), (#","ecommerce":null"#, nil), (#","ecommerce":[]"#, nil), (#","ecommerce":"""#, nil),
        ]
        for (json, expected) in cases {
            let site = try JSONDecoder().decode(MatomoSite.self, from: Data(#"{"idsite":1,"name":"Shop"\#(json)}"#.utf8))
            #expect(site.isEcommerce == expected, "\(json)")
            #expect(try JSONDecoder().decode(MatomoSite.self, from: JSONEncoder().encode(site)) == site)
        }
    }

    /// Site lists of 1.0 (no time zone) and 1.1 have no flag; the overview knows none and must not erase one.
    @Test func sitesCacheWrittenBy10StillDecodes() throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        let cache = SnapshotCache(containerURL: container.url)
        let profileID = UUID()
        try cache.saveSites([], for: profileID)
        let file = cache.snapshotsDirectoryURL.appendingPathComponent("sites-\(profileID.uuidString).json")
        try Data(#"[{"idsite":1,"name":"Shop","main_url":"https://shop.ch","currency":"CHF"},{"idsite":2,"name":"Blog","main_url":"","timezone":"UTC"}]"#.utf8)
            .write(to: file)
        #expect(cache.loadSites(for: profileID) == [
            MatomoSite(id: 1, name: "Shop", mainURL: "https://shop.ch", currency: "CHF"),
            MatomoSite(id: 2, name: "Blog", mainURL: "", timezone: "UTC"),
        ])

        try cache.saveSites([MatomoSite(id: 1, name: "Shop", mainURL: "", currency: "CHF", isEcommerce: true)], for: profileID)
        try cache.saveOverviewSites([MatomoSite(id: 1, name: "New name", mainURL: "")], for: profileID)
        #expect(cache.loadSites(for: profileID).first?.isEcommerce == true)
    }

    @Test func savingOneProductListKeepsTheOthers() throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        let cache = SnapshotCache(containerURL: container.url)
        let profileID = UUID()
        func snapshot(
            orders: Int, _ products: [ProductDimension: [ProductRow]], segment: String? = nil, range: DashboardRange = .preset(.last7)
        ) -> EcommerceSnapshot {
            EcommerceSnapshot(
                profileID: profileID, siteID: 1, range: range, segment: segment,
                summary: EcommerceSummary(orders: orders, revenue: 1), products: products,
                fetchedAt: Date(timeIntervalSince1970: Double(orders))
            )
        }
        func load(_ segment: String? = nil, range: DashboardRange = .preset(.last7)) -> EcommerceSnapshot? {
            cache.loadEcommerce(profileID: profileID, siteID: 1, range: range, segment: segment)
        }
        let map = ProductRow(id: "Map", label: "Map", revenue: 12.5, quantity: 1, orders: 1)
        let sku = ProductRow(id: "M-1", label: "M-1", revenue: 12.5, quantity: 1, orders: 1)
        #expect(load() == nil)
        try cache.saveEcommerce(snapshot(orders: 1, [.name: [map]]))
        try cache.saveEcommerce(snapshot(orders: 2, [.sku: [sku]]))
        #expect(load() == snapshot(orders: 2, [.name: [map], .sku: [sku]]))
        // A newer summary alone erases nothing; an answer without rows does replace its own list.
        try cache.saveEcommerce(snapshot(orders: 3, [:]))
        try cache.saveEcommerce(snapshot(orders: 4, [.name: []]))
        #expect(load() == snapshot(orders: 4, [.name: [], .sku: [sku]]))

        #expect(load("a==b") == nil)
        try cache.saveEcommerce(snapshot(orders: 5, [:], segment: "a==b"))
        #expect(load("a==b")?.products == [:])
        #expect(load()?.summary.orders == 4)
        let names = try FileManager.default.contentsOfDirectory(atPath: cache.snapshotsDirectoryURL.path)
        #expect(names.contains("ecommerce-\(profileID.uuidString)-1-last7.json"))
        #expect(names.contains { $0.hasPrefix("ecommerce-\(profileID.uuidString)-1-last7-seg") })

        // Custom ranges share one file; the lists of another range are not carried over.
        func custom(_ day: Int) -> DashboardRange {
            .custom(start: DayStamp(year: 2026, month: 12, day: day), end: DayStamp(year: 2026, month: 12, day: day + 1))
        }
        try cache.saveEcommerce(snapshot(orders: 6, [.name: [map]], range: custom(1)))
        try cache.saveEcommerce(snapshot(orders: 7, [:], range: custom(5)))
        #expect(load(range: custom(5))?.products == [:])
        #expect(load(range: custom(1)) == nil)
    }

    /// The server's "today" ends at the site's midnight, not at this device's.
    @Test func theDayOfProductListsIsTheSites() throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        let cache = SnapshotCache(containerURL: container.url)
        let map = ProductRow(id: "Map", label: "Map", revenue: 1, quantity: 1, orders: 1)
        #expect(MatomoSite(id: 1, name: "", mainURL: "").calendar.timeZone == .current)
        // Midnight in Auckland and in Honolulu, 23 hours apart: at least one of them is not this device's.
        for (zone, midnight) in [("Pacific/Auckland", 1_797_937_200.0), ("Pacific/Honolulu", 1_797_933_600.0)] {
            let calendar = MatomoSite(id: 1, name: "", mainURL: "", timezone: zone).calendar
            #expect(calendar.startOfDay(for: Date(timeIntervalSince1970: midnight)) == Date(timeIntervalSince1970: midnight))
            for (offset, isKept) in [(0.0, false), (6 * 3600, true), (12 * 3600, true), (18 * 3600, true)] {
                let profileID = UUID()
                func save(_ seconds: Double, _ products: [ProductDimension: [ProductRow]]) throws {
                    try cache.saveEcommerce(EcommerceSnapshot(
                        profileID: profileID, siteID: 1, range: .preset(.today), summary: EcommerceSummary(orders: 1, revenue: 1),
                        products: products, fetchedAt: Date(timeIntervalSince1970: midnight + offset + seconds)
                    ), calendar: calendar)
                }
                try save(-60, [.name: [map]])
                try save(60, [:])
                let products = cache.loadEcommerce(profileID: profileID, siteID: 1, range: .preset(.today))?.products
                #expect(products == (isKept ? [.name: [map]] : [:]), "\(zone), \(offset / 3600) h")
            }
        }
    }

    /// "Today" means another day tomorrow: yesterday's products don't belong under today's totals.
    @Test func productListsOfAnotherDayAreNotCarriedForward() throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        let cache = SnapshotCache(containerURL: container.url)
        let profileID = UUID()
        let noon = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_800_000_000)).addingTimeInterval(12 * 3600)
        func save(_ date: Date, _ products: [ProductDimension: [ProductRow]] = [:]) throws {
            try cache.saveEcommerce(EcommerceSnapshot(
                profileID: profileID, siteID: 1, range: .preset(.today), summary: EcommerceSummary(orders: 1, revenue: 1),
                products: products, fetchedAt: date
            ))
        }
        func products() -> [ProductDimension: [ProductRow]]? {
            cache.loadEcommerce(profileID: profileID, siteID: 1, range: .preset(.today))?.products
        }
        let map = ProductRow(id: "Map", label: "Map", revenue: 1, quantity: 1, orders: 1)
        try save(noon, [.name: [map]])
        try save(noon.addingTimeInterval(3600))
        #expect(products() == [.name: [map]], "same day")
        try save(noon.addingTimeInterval(24 * 3600), [.sku: [map]])
        #expect(products() == [.sku: [map]])
    }

    @Test func productsCSVHasPlainNumbersAndSafeLabels() {
        let csv = CSVExporter.productsCSV(
            rows: [
                ProductRow(id: "a", label: "=Map, big", revenue: 1500.3, quantity: 3, orders: 2),
                ProductRow(id: "b", label: "Tent", revenue: 30, quantity: 1, orders: 1),
            ],
            header: ["Rank", "Name", "Revenue (CHF)", "Orders", "Quantity"]
        )
        #expect(csv == "Rank,Name,Revenue (CHF),Orders,Quantity\r\n1,\"'=Map, big\",1500.30,2,3\r\n2,Tent,30.00,1,1\r\n")
    }

    @Test func demoShopIsConsistent() throws {
        #expect(DemoDataProvider.sites.map(\.isEcommerce) == [true, nil, nil])
        #expect(DemoDataProvider.ecommerceSnapshot(siteID: 2, range: .preset(.today)) == nil)
        for preset in DatePreset.allCases {
            for segment in [nil, "deviceType==smartphone", "referrerName==newsletter-dezember"] {
                let range = DashboardRange.preset(preset)
                let shop = try #require(DemoDataProvider.ecommerceSnapshot(siteID: 1, range: range, segment: segment))
                let goal = DemoDataProvider.goalSummary(siteID: 1, goalID: 2, range: range, segment: segment)
                #expect(shop.summary.orders == goal.conversions)
                #expect(shop.summary.revenue == goal.revenue ?? 0)
                for dimension in ProductDimension.allCases {
                    let rows = DemoDataProvider.products(dimension, siteID: 1, range: range, segment: segment)
                    #expect(rows.map(\.revenue).reduce(0, +) == shop.summary.revenue)
                    #expect(rows.map(\.quantity).reduce(0, +) == shop.summary.items)
                    #expect(rows.map(\.revenue) == rows.map(\.revenue).sorted(by: >))
                    #expect(Set(rows.map(\.id)).count == rows.count)
                }
            }
        }
    }
}
