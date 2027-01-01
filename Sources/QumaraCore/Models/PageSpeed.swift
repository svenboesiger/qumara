import Foundation

/// How long pages take to load, in seconds, averaged over a period (`PagePerformance.get`). A value the server
/// leaves out, or sends unreadable or below zero, is `nil`; a site without timing data answers with zeros or `[]`.
public struct PageSpeed: Codable, Sendable, Equatable {
    public let network, server, transfer, domProcessing, domCompletion, onLoad: Double?
    /// The six phases together, as the server adds them up.
    public let total: Double?

    public init(
        network: Double? = nil, server: Double? = nil, transfer: Double? = nil, domProcessing: Double? = nil,
        domCompletion: Double? = nil, onLoad: Double? = nil, total: Double? = nil
    ) {
        self.network = network
        self.server = server
        self.transfer = transfer
        self.domProcessing = domProcessing
        self.domCompletion = domCompletion
        self.onLoad = onLoad
        self.total = total
    }

    /// `false` when the period has no timing data.
    public var hasData: Bool {
        (total ?? 0) > 0
    }

    /// The six phases in the order a page goes through them, without those that took no time or are unknown.
    public var phases: [(name: String, seconds: Double)] {
        let all: [(name: String, seconds: Double?)] = [
            (String(localized: "Network", bundle: .module, comment: "Page speed phase: connecting to the server"), network),
            (String(localized: "Server", bundle: .module, comment: "Page speed phase: the server builds the page"), server),
            (String(localized: "Transfer", bundle: .module, comment: "Page speed phase: downloading the page"), transfer),
            (String(localized: "DOM Processing", bundle: .module, comment: "Page speed phase: the browser reads the page"), domProcessing),
            (String(localized: "DOM Completion", bundle: .module, comment: "Page speed phase: images and styles load"), domCompletion),
            (String(localized: "On Load", bundle: .module, comment: "Page speed phase: scripts run after loading"), onLoad),
        ]
        return all.compactMap { phase in
            guard let seconds = phase.seconds, seconds > 0 else {
                return nil
            }
            return (phase.name, seconds)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case network = "avg_time_network"
        case server = "avg_time_server"
        case transfer = "avg_time_transfer"
        case domProcessing = "avg_time_dom_processing"
        case domCompletion = "avg_time_dom_completion"
        case onLoad = "avg_time_on_load"
        case total = "avg_page_load_time"
    }

    /// Reads the figures as an object, or as the one row of a list. PHP sends an empty object as `[]`: no data.
    public init(from decoder: Decoder) throws {
        if var rows = try? decoder.unkeyedContainer() {
            self = rows.isAtEnd ? PageSpeed() : try rows.decode(PageSpeed.self)
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func seconds(_ key: CodingKeys) -> Double? {
            guard let value = ((try? container.decodeIfPresent(FlexibleDouble.self, forKey: key)) ?? nil)?.value, value >= 0 else {
                return nil
            }
            return value
        }
        self.init(
            network: seconds(.network), server: seconds(.server), transfer: seconds(.transfer),
            domProcessing: seconds(.domProcessing), domCompletion: seconds(.domCompletion), onLoad: seconds(.onLoad),
            total: seconds(.total)
        )
    }
}

/// The average load time of one day.
public struct PageSpeedDay: Codable, Sendable, Equatable {
    /// "yyyy-MM-dd", as the server names the day.
    public let dateKey: String
    /// `nil`: no timing data that day.
    public let seconds: Double?

    public init(dateKey: String, seconds: Double?) {
        self.dateKey = dateKey
        self.seconds = seconds
    }
}

/// The answer of `PagePerformance.get` for several days: the figures of each day by its date, `[]` for none. A
/// day that can't be read is a day without data.
struct PageSpeedHistoryAnswer: Decodable {
    /// Oldest first.
    let days: [PageSpeedDay]

    init(from decoder: Decoder) throws {
        guard let container = try? decoder.container(keyedBy: AnyCodingKey.self) else {
            guard decoder.isEmptyUnkeyedArray else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Expected the days by date"))
            }
            days = []
            return
        }
        days = container.allKeys
            .map { key in
                let speed = try? container.decode(PageSpeed.self, forKey: key)
                return PageSpeedDay(dateKey: key.stringValue, seconds: speed?.hasData == true ? speed?.total : nil)
            }
            .sorted { $0.dateKey < $1.dateKey }
    }
}

/// A page with its views and its average load time (`Actions.getPageUrls`).
public struct PageSpeedRow: Decodable, Sendable, Equatable, Identifiable {
    public let id: String, label: String
    /// The page's address, when the server sent one.
    public let url: String?
    public let hits: Int
    /// 0 when the page has no timing data.
    public let seconds: Double

    public init(id: String, label: String, url: String?, hits: Int, seconds: Double) {
        self.id = id
        self.label = label
        self.url = url
        self.hits = hits
        self.seconds = seconds
    }

    /// The row as a row of the pages list, which opens the page's detail when it has an address.
    public var rankedRow: RankedRow {
        RankedRow(id: url ?? id, label: label, value: hits)
    }

    private enum CodingKeys: String, CodingKey {
        case label, url
        case hits = "nb_hits"
        case seconds = "avg_page_load_time"
    }

    /// Fails only for something that is no row. Views and seconds the server leaves out, or sends unreadable, are 0.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func text(_ key: CodingKeys) -> String? {
            ((try? container.decodeIfPresent(FlexibleString.self, forKey: key)) ?? nil)?.value
        }
        let label = text(.label) ?? ""
        let url = text(.url).flatMap { $0.isEmpty ? nil : $0 }
        let seconds = ((try? container.decodeIfPresent(FlexibleDouble.self, forKey: .seconds)) ?? nil)?.value ?? 0
        self.init(
            id: url ?? label, label: label, url: url,
            hits: max(0, ((try? container.decodeIfPresent(FlexibleInt.self, forKey: .hits)) ?? nil)?.value ?? 0),
            seconds: max(0, seconds)
        )
    }
}

/// The answer of `Actions.getPageUrls` for the page speed report: its rows without the one that stands for many
/// pages, each with an id of its own. An entry that is no row is left out.
struct PageSpeedRowList: Decodable {
    let rows: [PageSpeedRow]

    init(from decoder: Decoder) throws {
        var seen: [String: Int] = [:]
        rows = try decoder.singleValueContainer().decode([Entry].self).compactMap(\.row).map { row in
            let repeats = seen[row.id, default: 0]
            seen[row.id] = repeats + 1
            return repeats == 0
                ? row
                : PageSpeedRow(id: "\(row.id)#\(repeats)", label: row.label, url: row.url, hits: row.hits, seconds: row.seconds)
        }
    }

    private struct Entry: Decodable {
        let row: PageSpeedRow?

        init(from decoder: Decoder) throws {
            guard let row = try? PageSpeedRow(from: decoder), (try? RankedRow(from: decoder))?.isSummaryRow != true else {
                self.row = nil
                return
            }
            self.row = row
        }
    }
}

/// Which pages are slow. Ranked on the device among the most viewed pages: sorted by load time on the server, pages
/// with a single slow view would be on top.
public enum PageSpeedRanking {
    /// Views a page needs for its average to say something.
    public static let minimumHits = 10

    /// The pages with at least `minimumHits` views and a load time, slowest first; of two equally slow pages the
    /// one with more views.
    public static func slowest(_ rows: [PageSpeedRow], limit: Int = 20) -> [PageSpeedRow] {
        let ranked = rows.enumerated()
            .filter { $0.element.hits >= minimumHits && $0.element.seconds > 0 }
            .sorted { first, second in
                if first.element.seconds != second.element.seconds {
                    return first.element.seconds > second.element.seconds
                }
                if first.element.hits != second.element.hits {
                    return first.element.hits > second.element.hits
                }
                return first.offset < second.offset
            }
        return Array(ranked.prefix(max(0, limit)).map(\.element))
    }
}
