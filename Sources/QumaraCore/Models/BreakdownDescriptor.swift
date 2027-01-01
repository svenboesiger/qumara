import Foundation

/// One Matomo report that the app can show as a ranked list.
public struct BreakdownDescriptor: Sendable, Hashable, Identifiable {
    public enum Group: String, Sendable, CaseIterable {
        case pages
        case acquisition
        case audience
        case events
        /// Appended: server-described reports of AI assistants and bots.
        case ai
        /// Appended: server-described reports of custom dimensions.
        case custom
        /// Appended: server-described reports of the campaign plugin (name, keyword, source, medium, content…).
        case campaigns

        public var title: String {
            switch self {
            case .pages: String(localized: "Pages", bundle: .module)
            case .acquisition: String(localized: "Acquisition", bundle: .module)
            case .audience: String(localized: "Audience", bundle: .module)
            case .events: String(localized: "Events", bundle: .module)
            case .ai: String(localized: "AI Assistants", bundle: .module)
            case .custom: String(localized: "Custom Dimensions", bundle: .module)
            case .campaigns: String(localized: "Campaigns", bundle: .module)
            }
        }
    }

    public enum LabelStyle: Sendable, Hashable {
        case plain
        case country
        case url
    }

    /// Stable id, also part of the cache file name ("devices.type").
    public let id: String
    /// Matomo API method ("DevicesDetection.getType").
    public let method: String
    public let group: Group
    /// Column the server sorts by; also the row value when the row reports it.
    public let sortColumn: String
    public let extraParams: [String: String]
    public let labelStyle: LabelStyle
    /// `true` for visit-based, non-flattened reports: flattened labels are unverified with `API.getRowEvolution`,
    /// and the trend sheet plots visits.
    public let supportsRowEvolution: Bool
    public let systemImage: String
    /// The report's name, e.g. "Device Types".
    public let title: String
    /// Column header for the label, e.g. "Device Type" (also the CSV column).
    public let itemHeader: String
    /// Column header for the value, e.g. "Visits".
    public let valueHeader: String

    /// Matomo module and action, as `API.getRowEvolution` wants them.
    public var apiModule: String { String(method.split(separator: ".").first ?? "") }
    public var apiAction: String { String(method.split(separator: ".").last ?? "") }

    /// `true` for the app's own Campaigns list and the campaign reports a server describes: their screens offer
    /// the tracking-link builder.
    public var listsCampaigns: Bool { group == .campaigns || id == "referrers.campaigns" }

    public static func == (lhs: BreakdownDescriptor, rhs: BreakdownDescriptor) -> Bool {
        lhs.id == rhs.id
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

extension BreakdownDescriptor: CustomStringConvertible {
    public var description: String { id }
}

/// Every report the app knows. The dashboard loads three of them eagerly (pages, websites, countries);
/// the others load only when opened from "More reports".
public enum BreakdownCatalog {
    public static let all: [BreakdownDescriptor] = [
        make("pages.urls", "Actions.getPageUrls", .pages, "nb_hits", flat: true, .url, "doc.text.fill",
             String(localized: "Page URLs", bundle: .module), String(localized: "Page", bundle: .module), hits),
        make("pages.entry", "Actions.getEntryPageUrls", .pages, "entry_nb_visits", flat: true, .url, "arrow.down.right.circle.fill",
             String(localized: "Entry Pages", bundle: .module), String(localized: "Page", bundle: .module),
             String(localized: "Entrances", bundle: .module)),
        make("pages.exit", "Actions.getExitPageUrls", .pages, "exit_nb_visits", flat: true, .url, "arrow.up.right.circle.fill",
             String(localized: "Exit Pages", bundle: .module), String(localized: "Page", bundle: .module),
             String(localized: "Exits", bundle: .module)),
        make("pages.titles", "Actions.getPageTitles", .pages, "nb_hits", flat: true, .plain, "textformat",
             String(localized: "Page Titles", bundle: .module), String(localized: "Title", bundle: .module), hits),
        make("pages.outlinks", "Actions.getOutlinks", .pages, "nb_hits", flat: true, .url, "arrow.up.forward.app.fill",
             String(localized: "Outlinks", bundle: .module), String(localized: "Link", bundle: .module), clicks),
        make("pages.downloads", "Actions.getDownloads", .pages, "nb_hits", flat: true, .url, "arrow.down.circle.fill",
             String(localized: "Downloads", bundle: .module), String(localized: "File", bundle: .module), clicks),
        // Matomo calls the visits of these two "Searches" and sorts by them; their hits count result pages.
        make("search.keywords", "Actions.getSiteSearchKeywords", .pages, "nb_visits", flat: false, .plain, "text.magnifyingglass",
             String(localized: "Site Search Keywords", bundle: .module), String(localized: "Keyword", bundle: .module), searches),
        make("search.noresults", "Actions.getSiteSearchNoResultKeywords", .pages, "nb_visits", flat: false, .plain, "questionmark.circle.fill",
             String(localized: "Search Keywords with No Results", bundle: .module), String(localized: "Keyword", bundle: .module), searches),
        make("referrers.type", "Referrers.getReferrerType", .acquisition, "nb_visits", flat: false, .plain, "point.3.connected.trianglepath.dotted",
             String(localized: "Channel Types", bundle: .module), String(localized: "Channel", bundle: .module), visits),
        make("referrers.websites", "Referrers.getWebsites", .acquisition, "nb_visits", flat: false, .plain, "link",
             String(localized: "Websites", bundle: .module), String(localized: "Website", bundle: .module), visits),
        make("referrers.search", "Referrers.getSearchEngines", .acquisition, "nb_visits", flat: false, .plain, "magnifyingglass",
             String(localized: "Search Engines", bundle: .module), String(localized: "Search Engine", bundle: .module), visits),
        make("referrers.social", "Referrers.getSocials", .acquisition, "nb_visits", flat: false, .plain, "bubble.left.and.bubble.right.fill",
             String(localized: "Social Networks", bundle: .module), String(localized: "Network", bundle: .module), visits),
        make("referrers.campaigns", "Referrers.getCampaigns", .acquisition, "nb_visits", flat: false, .plain, "megaphone.fill",
             String(localized: "Campaigns", bundle: .module), String(localized: "Campaign", bundle: .module), visits),
        make("referrers.ai", "Referrers.getAIAssistants", .acquisition, "nb_visits", flat: false, .plain, "sparkles",
             String(localized: "AI Assistants", bundle: .module), String(localized: "Assistant", bundle: .module), visits),
        make("audience.country", "UserCountry.getCountry", .audience, "nb_visits", flat: false, .country, "globe",
             String(localized: "Countries", bundle: .module), String(localized: "Country", bundle: .module), visits),
        make("audience.region", "UserCountry.getRegion", .audience, "nb_visits", flat: false, .plain, "map.fill",
             String(localized: "Regions", bundle: .module), String(localized: "Region", bundle: .module), visits),
        make("audience.city", "UserCountry.getCity", .audience, "nb_visits", flat: false, .plain, "building.2.fill",
             String(localized: "Cities", bundle: .module), String(localized: "City", bundle: .module), visits),
        make("devices.type", "DevicesDetection.getType", .audience, "nb_visits", flat: false, .plain, "iphone",
             String(localized: "Device Types", bundle: .module), String(localized: "Device Type", bundle: .module), visits),
        make("devices.browser", "DevicesDetection.getBrowsers", .audience, "nb_visits", flat: false, .plain, "safari.fill",
             String(localized: "Browsers", bundle: .module), String(localized: "Browser", bundle: .module), visits),
        make("devices.os", "DevicesDetection.getOsFamilies", .audience, "nb_visits", flat: false, .plain, "desktopcomputer",
             String(localized: "Operating Systems", bundle: .module), String(localized: "Operating System", bundle: .module), visits),
        make("events.category", "Events.getCategory", .events, "nb_events", flat: false, .plain, "square.stack.3d.up.fill",
             String(localized: "Event Categories", bundle: .module), String(localized: "Category", bundle: .module), events),
        make("events.action", "Events.getAction", .events, "nb_events", flat: false, .plain, "hand.tap.fill",
             String(localized: "Event Actions", bundle: .module), String(localized: "Action", bundle: .module), events),
        make("events.name", "Events.getName", .events, "nb_events", flat: false, .plain, "tag.fill",
             String(localized: "Event Names", bundle: .module), String(localized: "Name", bundle: .module), events),
    ]

    /// Reports the dashboard shows as cards of their own.
    public static let dashboardIDs: Set<String> = ["pages.urls", "referrers.websites", "audience.country"]

    /// Reports whose rows are pages of the site with their address (`RankedRow.pageURL`): a row opens the page's detail.
    public static let pageListIDs: Set<String> = ["pages.urls", "pages.entry", "pages.exit"]

    public static func descriptor(id: String) -> BreakdownDescriptor? {
        all.first { $0.id == id }
    }

    /// The catalog in group order, for the "More reports" card.
    public static var grouped: [(group: BreakdownDescriptor.Group, descriptors: [BreakdownDescriptor])] {
        BreakdownDescriptor.Group.allCases.compactMap { group in
            let members = all.filter { $0.group == group }
            return members.isEmpty ? nil : (group, members)
        }
    }

    /// `true` when the server answered but cannot serve the report: plugin not activated, unknown
    /// method, no permission. Shown as "Not available on this server" for that report only.
    /// A refused token is not this: it affects every report and shows its real message.
    public static func isUnavailable(_ error: Error) -> Bool {
        if (error as? MatomoError)?.refusesTokenForEveryReport == true {
            return false
        }
        switch error as? MatomoError {
        case .apiError?:
            return true
        case let .httpError(statusCode, _)?:
            return (400..<500).contains(statusCode) && statusCode != 408 && statusCode != 429
        default:
            return false
        }
    }

    private static var hits: String { String(localized: "Hits", bundle: .module) }
    private static var clicks: String { String(localized: "Clicks", bundle: .module) }
    private static var searches: String { String(localized: "Searches", bundle: .module) }
    private static var visits: String { String(localized: "Visits", bundle: .module) }
    private static var events: String { String(localized: "Events", bundle: .module) }

    // swiftlint:disable:next function_parameter_count
    private static func make(
        _ id: String,
        _ method: String,
        _ group: BreakdownDescriptor.Group,
        _ sortColumn: String,
        flat: Bool,
        _ labelStyle: BreakdownDescriptor.LabelStyle,
        _ systemImage: String,
        _ title: String,
        _ itemHeader: String,
        _ valueHeader: String
    ) -> BreakdownDescriptor {
        BreakdownDescriptor(
            id: id,
            method: method,
            group: group,
            sortColumn: sortColumn,
            extraParams: flat ? ["flat": "1"] : [:],
            labelStyle: labelStyle,
            // Flattened labels are unverified with `API.getRowEvolution`, and the trend sheet plots visits only.
            supportsRowEvolution: !flat && sortColumn == "nb_visits",
            systemImage: systemImage,
            title: title,
            itemHeader: itemHeader,
            valueHeader: valueHeader
        )
    }
}

/// A cached lazy report (`breakdown-<profile>-<site>-<range>-<report>.json`).
public struct BreakdownSnapshot: Codable, Sendable, Equatable {
    public let profileID: UUID
    public let siteID: Int
    public let range: DashboardRange
    public let descriptorID: String
    public let rows: [RankedRow]
    public let fetchedAt: Date
    public let segment: String?

    public init(
        profileID: UUID, siteID: Int, range: DashboardRange, descriptorID: String, rows: [RankedRow], fetchedAt: Date,
        segment: String? = nil
    ) {
        self.segment = (segment?.isEmpty ?? true) ? nil : segment
        self.profileID = profileID
        self.siteID = siteID
        self.range = range
        self.descriptorID = descriptorID
        self.rows = rows
        self.fetchedAt = fetchedAt
    }
}
