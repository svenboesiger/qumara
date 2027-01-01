import Foundation

/// A goal configured for a site (`Goals.getGoals`).
public struct MatomoGoal: Codable, Sendable, Identifiable, Hashable {
    public let id: Int
    public let name: String
    /// The goal's default revenue per conversion; `nil` or 0 when the goal has none.
    public let defaultRevenue: Double?

    public init(id: Int, name: String, defaultRevenue: Double? = nil) {
        self.id = id
        self.name = name
        self.defaultRevenue = defaultRevenue
    }

    private enum CodingKeys: String, CodingKey {
        case id = "idgoal"
        case name
        case defaultRevenue = "revenue"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(FlexibleInt.self, forKey: .id).value
        name = (try? container.decodeIfPresent(FlexibleString.self, forKey: .name)?.value) ?? ""
        defaultRevenue = (try? container.decodeIfPresent(FlexibleDouble.self, forKey: .defaultRevenue))??.value
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encodeIfPresent(defaultRevenue, forKey: .defaultRevenue)
    }
}

/// `Goals.getGoals` answers with an object keyed by goal id, a list, or `[]` when the site has none.
/// Entries that do not decode (e.g. a future shape) are skipped rather than failing the whole list.
public struct MatomoGoalList: Decodable, Sendable {
    public let goals: [MatomoGoal]

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let keyed = try? container.decode([String: LenientGoal].self) {
            goals = keyed.values.compactMap(\.goal).sorted { $0.id < $1.id }
        } else if let list = try? container.decode([LenientGoal].self) {
            goals = list.compactMap(\.goal).sorted { $0.id < $1.id }
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unexpected Goals.getGoals shape")
        }
    }

    private struct LenientGoal: Decodable {
        let goal: MatomoGoal?
        init(from decoder: Decoder) throws {
            goal = try? MatomoGoal(from: decoder)
        }
    }
}

/// Conversions for one goal or all goals together (`Goals.get`).
public struct GoalSummary: Codable, Sendable, Equatable {
    public let conversions: Int
    public let visitsConverted: Int?
    public let conversionRate: FlexiblePercent?
    public let revenue: Double?

    public init(conversions: Int, visitsConverted: Int?, conversionRate: FlexiblePercent?, revenue: Double?) {
        self.conversions = conversions
        self.visitsConverted = visitsConverted
        self.conversionRate = conversionRate
        self.revenue = revenue
    }

    private enum CodingKeys: String, CodingKey {
        case conversions = "nb_conversions"
        case visitsConverted = "nb_visits_converted"
        case conversionRate = "conversion_rate"
        case revenue
    }

    public init(from decoder: Decoder) throws {
        // A period without data comes back as `[]`.
        if let list = try? decoder.singleValueContainer().decode([FlexibleString].self), list.isEmpty {
            self.init(conversions: 0, visitsConverted: nil, conversionRate: nil, revenue: nil)
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            conversions: (try? container.decodeIfPresent(FlexibleInt.self, forKey: .conversions))??.value ?? 0,
            visitsConverted: (try? container.decodeIfPresent(FlexibleInt.self, forKey: .visitsConverted))??.value,
            conversionRate: (try? container.decodeIfPresent(FlexiblePercent.self, forKey: .conversionRate)) ?? nil,
            revenue: (try? container.decodeIfPresent(FlexibleDouble.self, forKey: .revenue))??.value
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(conversions, forKey: .conversions)
        try container.encodeIfPresent(visitsConverted, forKey: .visitsConverted)
        try container.encodeIfPresent(conversionRate, forKey: .conversionRate)
        try container.encodeIfPresent(revenue, forKey: .revenue)
    }

    /// Revenue in the site's currency when Matomo reported one, otherwise as a plain number.
    /// `wholeUnits` leaves the decimals out.
    public static func formatRevenue(
        _ value: Double, currencyCode: String?, wholeUnits: Bool = false, locale: Locale = .current
    ) -> String {
        if let currencyCode, !currencyCode.isEmpty {
            let style = FloatingPointFormatStyle<Double>.Currency(code: currencyCode, locale: locale)
            return value.formatted(wholeUnits ? style.precision(.fractionLength(0)) : style)
        }
        return value.formatted(.number.precision(.fractionLength(0...(wholeUnits ? 0 : 2))).locale(locale))
    }
}

/// Cached goals card data (`goals-<profile>-<site>-<range>.json`).
public struct GoalsSnapshot: Codable, Sendable, Equatable {
    public let profileID: UUID
    public let siteID: Int
    public let range: DashboardRange
    public let goals: [MatomoGoal]
    /// All goals together; `nil` when the site has no goals.
    public let overall: GoalSummary?
    public let fetchedAt: Date
    public let segment: String?

    public init(
        profileID: UUID, siteID: Int, range: DashboardRange, goals: [MatomoGoal], overall: GoalSummary?, fetchedAt: Date,
        segment: String? = nil
    ) {
        self.segment = (segment?.isEmpty ?? true) ? nil : segment
        self.profileID = profileID
        self.siteID = siteID
        self.range = range
        self.goals = goals
        self.overall = overall
        self.fetchedAt = fetchedAt
    }
}

/// The goals widget's own cache (`widget-goals-<profile>-<site>.json`).
public struct WidgetGoalsSnapshot: Codable, Sendable, Equatable {
    public let profileID: UUID
    public let siteID: Int
    public let conversionsToday: Int
    public let conversionRate: Double?
    public let revenue: Double?
    public let fetchedAt: Date
    /// Whether the site has goals; `nil` when not known. `Goals.get` answers 0 either way.
    public let hasGoals: Bool?
    /// When `hasGoals` was learned, which can be long before `fetchedAt`.
    public let goalsCheckedAt: Date?
    /// The server has no goals to offer: plugin off, or no permission. The number is an older one, or 0.
    public let isUnavailable: Bool?
    /// When the server last refused the report; the number and `fetchedAt` stay those of the answer before.
    public let refusedAt: Date?

    public init(
        profileID: UUID, siteID: Int, conversionsToday: Int, conversionRate: Double? = nil, revenue: Double? = nil,
        fetchedAt: Date, hasGoals: Bool? = nil, goalsCheckedAt: Date? = nil, isUnavailable: Bool? = nil,
        refusedAt: Date? = nil
    ) {
        self.profileID = profileID
        self.siteID = siteID
        self.conversionsToday = conversionsToday
        self.conversionRate = conversionRate
        self.revenue = revenue
        self.fetchedAt = fetchedAt
        self.hasGoals = hasGoals
        self.goalsCheckedAt = goalsCheckedAt
        self.isUnavailable = isUnavailable
        self.refusedAt = refusedAt
    }

    func refused(at date: Date, isUnavailable: Bool) -> WidgetGoalsSnapshot {
        WidgetGoalsSnapshot(
            profileID: profileID, siteID: siteID, conversionsToday: conversionsToday, conversionRate: conversionRate, revenue: revenue,
            fetchedAt: fetchedAt, hasGoals: hasGoals, goalsCheckedAt: goalsCheckedAt, isUnavailable: isUnavailable ? true : nil,
            refusedAt: date
        )
    }
}
