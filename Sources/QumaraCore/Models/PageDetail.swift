import Foundation

/// One page's figures for a period (`Actions.getPageUrl`). A column the server leaves out, or sends unreadable, is `nil`.
public struct PageMetrics: Codable, Sendable, Equatable {
    public let pageviews: Int
    public let visits: Int?
    public let entries: Int?
    public let exits: Int?
    public let bounceRate: FlexiblePercent?
    public let exitRate: FlexiblePercent?
    public let avgTimeOnPageSeconds: Int?
    public let avgLoadTimeSeconds: Double?

    public init(
        pageviews: Int, visits: Int? = nil, entries: Int? = nil, exits: Int? = nil, bounceRate: FlexiblePercent? = nil,
        exitRate: FlexiblePercent? = nil, avgTimeOnPageSeconds: Int? = nil, avgLoadTimeSeconds: Double? = nil
    ) {
        self.pageviews = pageviews
        self.visits = visits
        self.entries = entries
        self.exits = exits
        self.bounceRate = bounceRate
        self.exitRate = exitRate
        self.avgTimeOnPageSeconds = avgTimeOnPageSeconds
        self.avgLoadTimeSeconds = avgLoadTimeSeconds
    }

    /// These figures with a load time from another request.
    public func withLoadTime(_ seconds: Double?) -> PageMetrics {
        PageMetrics(
            pageviews: pageviews, visits: visits, entries: entries, exits: exits, bounceRate: bounceRate,
            exitRate: exitRate, avgTimeOnPageSeconds: avgTimeOnPageSeconds, avgLoadTimeSeconds: seconds
        )
    }

    private enum CodingKeys: String, CodingKey {
        case pageviews = "nb_hits"
        case visits = "nb_visits"
        case entries = "entry_nb_visits"
        case exits = "exit_nb_visits"
        case bounceRate = "bounce_rate"
        case exitRate = "exit_rate"
        case avgTimeOnPageSeconds = "avg_time_on_page"
        case avgLoadTimeSeconds = "avg_page_load_time"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func int(_ key: CodingKeys) -> Int? {
            (try? container.decodeIfPresent(FlexibleInt.self, forKey: key))??.value
        }
        func percent(_ key: CodingKeys) -> FlexiblePercent? {
            (try? container.decodeIfPresent(FlexiblePercent.self, forKey: key)) ?? nil
        }
        self.init(
            pageviews: int(.pageviews) ?? 0,
            visits: int(.visits),
            entries: int(.entries),
            exits: int(.exits),
            bounceRate: percent(.bounceRate),
            exitRate: percent(.exitRate),
            avgTimeOnPageSeconds: int(.avgTimeOnPageSeconds),
            avgLoadTimeSeconds: (try? container.decodeIfPresent(FlexibleDouble.self, forKey: .avgLoadTimeSeconds))??.value
        )
    }
}

/// The answer of `Actions.getPageUrl` for one period: a list with the page's row, `[]` for a page without visits.
struct PageMetricsAnswer: Decodable {
    let metrics: PageMetrics?

    init(from decoder: Decoder) throws {
        if var rows = try? decoder.unkeyedContainer() {
            metrics = rows.isAtEnd ? nil : try rows.decode(PageMetrics.self)
            return
        }
        // The row without its list; an empty object is no row.
        let row = try decoder.container(keyedBy: AnyCodingKey.self)
        metrics = row.allKeys.isEmpty ? nil : try PageMetrics(from: decoder)
    }
}

/// Where visitors of a page came from or went next, and how often.
public struct PageFlow: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let label: String
    public let count: Int

    public init(id: String, label: String, count: Int) {
        self.id = id
        self.label = label
        self.count = count
    }
}

extension PageFlow {
    /// A referrer of `PageTransitions.referrers` for display: Matomo's short names in the app's language, anything
    /// else as the server sent it.
    public var channelTitle: String {
        switch label {
        case "direct": String(localized: "Direct Entry", bundle: .module)
        case "search": String(localized: "Search Engines", bundle: .module)
        case "website": String(localized: "Websites", bundle: .module)
        case "campaign": String(localized: "Campaigns", bundle: .module)
        case "social": String(localized: "Social Networks", bundle: .module)
        default: label
        }
    }
}

/// What happened before and after a page (`Transitions.getTransitionsForAction`). Matomo reads it from its raw
/// log, so a server that has deleted the log for the period answers with an error or with nothing: see `isEmpty`.
public struct PageTransitions: Decodable, Sendable, Equatable {
    public let pageviews: Int
    public let entries: Int
    public let exits: Int
    /// Reloads: the page came after itself.
    public let loops: Int
    public let previousPages: [PageFlow]
    public let followingPages: [PageFlow]
    /// The channels of the visits that started on the page. A channel's label is Matomo's short name ("direct",
    /// "search", "website", "campaign", "social"), which doesn't depend on the token's language; its own label
    /// when the server sends no short name.
    public let referrers: [PageFlow]
    public let outlinks: [PageFlow]
    public let downloads: [PageFlow]
    /// Site searches that led to the page, and those made from it.
    public let searchesBefore: Int
    public let searchesAfter: Int

    public init(
        pageviews: Int = 0, entries: Int = 0, exits: Int = 0, loops: Int = 0, previousPages: [PageFlow] = [],
        followingPages: [PageFlow] = [], referrers: [PageFlow] = [], outlinks: [PageFlow] = [], downloads: [PageFlow] = [],
        searchesBefore: Int = 0, searchesAfter: Int = 0
    ) {
        self.pageviews = pageviews
        self.entries = entries
        self.exits = exits
        self.loops = loops
        self.previousPages = previousPages
        self.followingPages = followingPages
        self.referrers = referrers
        self.outlinks = outlinks
        self.downloads = downloads
        self.searchesBefore = searchesBefore
        self.searchesAfter = searchesAfter
    }

    /// `true` when the server knows nothing about the page in this period.
    public var isEmpty: Bool {
        pageviews == 0 && entries == 0 && exits == 0 && searchesBefore == 0 && searchesAfter == 0
            && [previousPages, followingPages, referrers, outlinks, downloads].allSatisfy(\.isEmpty)
    }

    /// Never fails on a list or a number in another form: PHP sends an empty list or object as `[]`, a list with
    /// gaps as an object, and numbers as strings. What can't be read counts as nothing.
    public init(from decoder: Decoder) throws {
        guard let top = try? decoder.container(keyedBy: AnyCodingKey.self) else {
            guard decoder.isEmptyUnkeyedArray else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Expected an object"))
            }
            self.init()
            return
        }
        let metrics = try? top.nestedContainer(keyedBy: AnyCodingKey.self, forKey: AnyCodingKey("pageMetrics"))
        func metric(_ name: String) -> Int {
            (try? metrics?.decodeIfPresent(FlexibleInt.self, forKey: AnyCodingKey(name)))??.value ?? 0
        }
        func rows(_ name: String) -> [FlowRow] {
            let key = AnyCodingKey(name)
            if let list = try? top.decodeIfPresent([LossyFlowRow].self, forKey: key) {
                return list.compactMap(\.row)
            }
            if let keyed = try? top.decodeIfPresent([String: LossyFlowRow].self, forKey: key) {
                return keyed.sorted { $0.key.compare($1.key, options: .numeric) == .orderedAscending }.compactMap(\.value.row)
            }
            return []
        }
        func flows(_ name: String) -> [PageFlow] {
            Self.flows(rows(name).map { ($0.label, $0.referrals) })
        }
        self.init(
            pageviews: metric("pageviews"),
            entries: metric("entries"),
            exits: metric("exits"),
            loops: metric("loops"),
            previousPages: flows("previousPages"),
            followingPages: flows("followingPages"),
            referrers: Self.flows(rows("referrers").map { row in
                (row.shortName.flatMap { $0.isEmpty ? nil : $0 } ?? row.label, row.visits)
            }),
            outlinks: flows("outlinks"),
            downloads: flows("downloads"),
            searchesBefore: rows("previousSiteSearches").reduce(0) { $0 + max(0, $1.referrals) },
            searchesAfter: rows("followingSiteSearches").reduce(0) { $0 + max(0, $1.referrals) }
        )
    }

    /// Most frequent first, without rows that count nothing; a label that comes twice gets an id of its own.
    private static func flows(_ rows: [(label: String, count: Int)]) -> [PageFlow] {
        var seen: [String: Int] = [:]
        return rows.filter { $0.count > 0 }
            .enumerated()
            .sorted { $0.element.count == $1.element.count ? $0.offset < $1.offset : $0.element.count > $1.element.count }
            .map { _, row in
                let repeats = seen[row.label, default: 0]
                seen[row.label] = repeats + 1
                return PageFlow(id: repeats == 0 ? row.label : "\(row.label)#\(repeats)", label: row.label, count: row.count)
            }
    }

    private struct FlowRow: Decodable {
        let label: String
        let shortName: String?
        let referrals: Int
        let visits: Int

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: AnyCodingKey.self)
            func text(_ name: String) -> String? {
                (try? container.decodeIfPresent(FlexibleString.self, forKey: AnyCodingKey(name)))??.value
            }
            func number(_ name: String) -> Int {
                (try? container.decodeIfPresent(FlexibleInt.self, forKey: AnyCodingKey(name)))??.value ?? 0
            }
            label = text("label") ?? ""
            shortName = text("shortName")
            referrals = number("referrals")
            visits = number("visits")
        }
    }

    /// A list entry that is no row is left out instead of failing the list.
    private struct LossyFlowRow: Decodable {
        let row: FlowRow?

        init(from decoder: Decoder) throws {
            row = try? FlowRow(from: decoder)
        }
    }
}

extension RankedRow {
    /// The page's address when the server sent one: `id` without the "#n" suffix of `withUniqueIDs`, if it starts with
    /// http:// or https://. `nil` for a summary row, which stands for many pages.
    public var pageURL: String? {
        guard !isSummaryRow else {
            return nil
        }
        var address = id
        if let mark = address.lastIndex(of: "#") {
            let suffix = address[address.index(after: mark)...]
            if !suffix.isEmpty, suffix.allSatisfy({ $0.isASCII && $0.isNumber }) {
                address = String(address[..<mark])
            }
        }
        let lowercased = address.lowercased()
        guard let scheme = ["http://", "https://"].first(where: lowercased.hasPrefix), address.count > scheme.count else {
            return nil
        }
        return address
    }
}
