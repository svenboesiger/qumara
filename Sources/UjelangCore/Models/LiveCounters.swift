import Foundation

/// One row of `Live.getCounters`: activity in the last few minutes. Never cached as such; the
/// widget keeps the visitor count alone (`WidgetLiveSnapshot`).
/// Matomo 4.x sends the numbers as strings; missing fields decode as `0` (visits, actions) or `nil`.
public struct LiveCounters: Decodable, Sendable, Equatable {
    public let visits: Int
    public let actions: Int
    /// Unique visitors in the window; `nil` when the server leaves it out.
    public let visitors: Int?

    public init(visits: Int, actions: Int, visitors: Int?) {
        self.visits = visits
        self.actions = actions
        self.visitors = visitors
    }

    /// The number the dashboard shows: unique visitors, or visits when visitors are not reported.
    public var activeVisitors: Int {
        visitors ?? visits
    }

    private enum CodingKeys: String, CodingKey {
        case visits
        case actions
        case visitors
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            visits: try container.decodeIfPresent(FlexibleInt.self, forKey: .visits)?.value ?? 0,
            actions: try container.decodeIfPresent(FlexibleInt.self, forKey: .actions)?.value ?? 0,
            visitors: try container.decodeIfPresent(FlexibleInt.self, forKey: .visitors)?.value
        )
    }
}

/// The live widget's own cache (`widget-live-<profile>-<site>.json`): a count and its time, nothing about visits.
public struct WidgetLiveSnapshot: Codable, Sendable, Equatable {
    public let profileID: UUID
    public let siteID: Int
    /// `nil` when there was never a number.
    public let visitors: Int?
    public let fetchedAt: Date
    /// The server doesn't offer live data: plugin off, or no permission. The number is an older one.
    public let isUnavailable: Bool?
    /// When the server last refused the report; the number and `fetchedAt` stay those of the answer before.
    public let refusedAt: Date?

    public init(
        profileID: UUID, siteID: Int, visitors: Int?, fetchedAt: Date, isUnavailable: Bool? = nil, refusedAt: Date? = nil
    ) {
        self.profileID = profileID
        self.siteID = siteID
        self.visitors = visitors
        self.fetchedAt = fetchedAt
        self.isUnavailable = isUnavailable
        self.refusedAt = refusedAt
    }
}
