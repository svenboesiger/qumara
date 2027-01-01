import Foundation

/// Orders and abandoned carts of a shop (`Goals.get` with `idGoal=ecommerceOrder` and `ecommerceAbandonedCart`).
public struct EcommerceSummary: Codable, Sendable, Equatable {
    public let orders: Int
    public let revenue: Double
    public let averageOrderValue: Double?
    /// Products sold, counted by quantity.
    public let items: Int?
    public let conversionRate: FlexiblePercent?
    /// `nil` when the server didn't answer for abandoned carts.
    public let abandonedCarts: Int?
    public let abandonedRevenue: Double?

    public init(
        orders: Int, revenue: Double, averageOrderValue: Double? = nil, items: Int? = nil, conversionRate: FlexiblePercent? = nil,
        abandonedCarts: Int? = nil, abandonedRevenue: Double? = nil
    ) {
        self.orders = orders
        self.revenue = revenue
        self.averageOrderValue = averageOrderValue
        self.items = items
        self.conversionRate = conversionRate
        self.abandonedCarts = abandonedCarts
        self.abandonedRevenue = abandonedRevenue
    }

    private enum CodingKeys: String, CodingKey {
        case orders = "nb_conversions"
        case revenue
        case averageOrderValue = "avg_order_revenue"
        case items
        case conversionRate = "conversion_rate"
        // Only in cached files: Matomo answers for abandoned carts separately.
        case abandonedCarts = "abandoned_carts"
        case abandonedRevenue = "abandoned_revenue"
    }

    public init(from decoder: Decoder) throws {
        // A period without data comes back as `[]`.
        if decoder.isEmptyUnkeyedArray {
            self.init(orders: 0, revenue: 0)
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func int(_ key: CodingKeys) -> Int? { (try? container.decodeIfPresent(FlexibleInt.self, forKey: key))??.value }
        func double(_ key: CodingKeys) -> Double? { (try? container.decodeIfPresent(FlexibleDouble.self, forKey: key))??.value }
        self.init(
            orders: int(.orders) ?? 0,
            revenue: double(.revenue) ?? 0,
            averageOrderValue: double(.averageOrderValue),
            items: int(.items),
            conversionRate: (try? container.decodeIfPresent(FlexiblePercent.self, forKey: .conversionRate)) ?? nil,
            abandonedCarts: int(.abandonedCarts),
            abandonedRevenue: double(.abandonedRevenue)
        )
    }

    /// These orders with the numbers of `cart`, the answer for abandoned carts.
    func withAbandonedCarts(_ cart: EcommerceSummary?) -> EcommerceSummary {
        EcommerceSummary(
            orders: orders, revenue: revenue, averageOrderValue: averageOrderValue, items: items, conversionRate: conversionRate,
            abandonedCarts: cart?.orders, abandonedRevenue: cart?.revenue
        )
    }
}

/// How the product list is grouped; each is a report of its own.
public enum ProductDimension: String, Codable, Sendable, CaseIterable, CodingKeyRepresentable {
    case name, sku, category

    var method: String {
        switch self {
        case .name: "Goals.getItemsName"
        case .sku: "Goals.getItemsSku"
        case .category: "Goals.getItemsCategory"
        }
    }
}

/// One product, SKU or category with what it sold.
public struct ProductRow: Codable, Sendable, Identifiable, Equatable {
    public let id, label: String
    public let revenue: Double
    public let quantity, orders: Int

    public init(id: String, label: String, revenue: Double, quantity: Int, orders: Int) {
        self.id = id
        self.label = label
        self.revenue = revenue
        self.quantity = quantity
        self.orders = orders
    }

    private enum CodingKeys: String, CodingKey {
        case id, label, revenue, quantity, orders
    }

    /// Matomo leaves the numbers out for a product that was only viewed.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let label = (try? container.decodeIfPresent(FlexibleString.self, forKey: .label))??.value ?? ""
        self.init(
            id: (try? container.decodeIfPresent(String.self, forKey: .id)) ?? label,
            label: label,
            revenue: (try? container.decodeIfPresent(FlexibleDouble.self, forKey: .revenue))??.value ?? 0,
            quantity: (try? container.decodeIfPresent(FlexibleInt.self, forKey: .quantity))??.value ?? 0,
            orders: (try? container.decodeIfPresent(FlexibleInt.self, forKey: .orders))??.value ?? 0
        )
    }

    /// Like `RankedRow.withUniqueIDs`: labels can repeat or be empty, a list needs distinct ids.
    static func withUniqueIDs(_ rows: [ProductRow]) -> [ProductRow] {
        var taken = Set(rows.map(\.id))
        var seen: Set<String> = []
        return rows.map { row in
            if seen.insert(row.id).inserted {
                return row
            }
            var count = 1
            while !taken.insert("\(row.id)#\(count)").inserted {
                count += 1
            }
            return ProductRow(
                id: "\(row.id)#\(count)", label: row.label, revenue: row.revenue, quantity: row.quantity, orders: row.orders
            )
        }
    }
}

/// Cached ecommerce numbers (`ecommerce-<profile>-<site>-<range>.json`).
public struct EcommerceSnapshot: Codable, Sendable, Equatable {
    public let profileID: UUID
    public let siteID: Int
    public let range: DashboardRange
    public let segment: String?
    public let summary: EcommerceSummary
    /// Only the lists opened so far.
    public let products: [ProductDimension: [ProductRow]]
    /// When `summary` was fetched; a list may be older.
    public let fetchedAt: Date

    public init(
        profileID: UUID, siteID: Int, range: DashboardRange, segment: String? = nil, summary: EcommerceSummary,
        products: [ProductDimension: [ProductRow]] = [:], fetchedAt: Date
    ) {
        self.profileID = profileID
        self.siteID = siteID
        self.range = range
        self.segment = (segment?.isEmpty ?? true) ? nil : segment
        self.summary = summary
        self.products = products
        self.fetchedAt = fetchedAt
    }

    /// This snapshot with the lists of `older` that it doesn't have itself. Lists of another day are left out:
    /// they don't belong under these totals.
    func keepingProducts(of older: EcommerceSnapshot?, calendar: Calendar) -> EcommerceSnapshot {
        guard let older, calendar.isDate(older.fetchedAt, inSameDayAs: fetchedAt) else { return self }
        return EcommerceSnapshot(
            profileID: profileID, siteID: siteID, range: range, segment: segment, summary: summary,
            products: products.merging(older.products) { own, _ in own }, fetchedAt: fetchedAt
        )
    }
}
