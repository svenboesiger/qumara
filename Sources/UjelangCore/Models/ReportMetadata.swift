import Foundation

/// One report as `API.getReportMetadata` describes it. Lets the app list and load reports it has no
/// hard-coded catalog entry for (AI assistants, custom dimensions).
///
/// Decoding is tolerant: `parameters`, `metrics` and `processedMetrics` may each be an object, `[]`
/// (PHP's empty array), `false` or missing; values may be strings or numbers. Metric columns of
/// `processedMetrics` (ratios, rates) are merged into `metrics`.
public struct ReportMetadata: Codable, Sendable, Equatable {
    public let module: String
    public let action: String
    public let name: String
    public let category: String?
    /// `nil`: a totals report (one flat set of numbers) instead of a ranked list.
    public let dimension: String?
    /// Column key → display name.
    public let metrics: [String: String]
    /// Extra request parameters of the report, e.g. `["idDimension": "3"]`. Never contains a key
    /// that selects site, period, date, segment, format, method, module, token or filters.
    public let parameters: [String: String]

    public var method: String { "\(module).\(action)" }

    public init(
        module: String, action: String, name: String, category: String? = nil, dimension: String? = nil,
        metrics: [String: String] = [:], parameters: [String: String] = [:]
    ) {
        self.module = module
        self.action = action
        self.name = name
        self.category = category
        self.dimension = dimension
        self.metrics = metrics
        self.parameters = Self.sanitizedParameters(parameters)
    }

    /// The usual count columns, then the same counts as the AIAgents and BotTracking plugins name them.
    /// Preferences only: a report with none of them still gets a value column.
    private static let preferredValueColumns = [
        "nb_visits", "nb_hits", "nb_events", "nb_requests",
        "nb_visits_ai_agent", "BotTracking_AIChatbotsRequests", "requests", "total_broken_requests", "ai_chatbot_requests",
    ]

    /// The number a report is about, which its list is sorted and valued by: the first preferred column that
    /// `metrics` contains, else any other count, else what is left; alphabetical among equals.
    public var valueColumn: String? {
        // Pages that people or AI chatbots favour: the list is about how far the two are apart.
        if action.lowercased().contains("favoured"), metrics["discrepancy_score"] != nil {
            return "discrepancy_score"
        }
        if let preferred = Self.preferredValueColumns.first(where: { metrics[$0] != nil }) {
            return preferred
        }
        func rank(_ key: String) -> Int {
            Self.isCountColumn(key) ? (Self.isHumanColumn(key) ? 1 : 0) : 2
        }
        return metrics.keys.min { (rank($0), $0) < (rank($1), $1) }
    }

    /// Words in a column key that mark an average, a size, a duration, a ratio or an extreme, not a count.
    private static let measureWords: Set<String> = [
        "avg", "average", "size", "time", "duration", "length", "rate", "ratio", "share", "percent", "percentage",
        "score", "per", "max", "min",
    ]

    /// `false` when the key names an average, size, duration, rate or score (`avg_server_time`,
    /// `nb_actions_per_visit`, `…ClickThroughRate`).
    public static func isCountColumn(_ key: String) -> Bool {
        var spaced = ""
        var previous: Character = "_"
        for character in key {
            if character.isUppercase, previous.isLowercase {
                spaced.append("_")
            }
            spaced.append(character)
            previous = character
        }
        return measureWords.isDisjoint(with: spaced.lowercased().split(separator: "_").map(String.init))
    }

    /// `true` for the people's half of a report that puts AI agents and people side by side.
    public static func isHumanColumn(_ key: String) -> Bool {
        key.hasSuffix("_human")
    }

    // MARK: Parameter sanitising

    /// Keys (lowercased) the server must never be able to change on a request the app builds.
    private static let reservedParameterKeys: Set<String> = [
        "idsite", "idsites", "period", "date", "segment", "format", "format_metrics", "method", "module",
        "token", "token_auth", "force_api_session", "language", "serialize",
        "idsubtable", "label", "expanded", "showcolumns", "hidecolumns",
        "disable_generic_filters", "disable_queued_filters",
    ]

    static func sanitizedParameters(_ parameters: [String: String]) -> [String: String] {
        parameters.filter { key, _ in
            let lowered = key.lowercased()
            return !key.isEmpty
                && key.unicodeScalars.allSatisfy(Self.isIdentifierScalar)
                && !reservedParameterKeys.contains(lowered)
                && !lowered.hasPrefix("filter_")
        }
    }

    private static func isIdentifierScalar(_ scalar: Unicode.Scalar) -> Bool {
        (scalar.value < 128) && (CharacterSet.alphanumerics.contains(scalar) || scalar == "_")
    }

    // MARK: Codable

    private enum CodingKeys: String, CodingKey {
        case module, action, name, category, dimension, metrics, processedMetrics, parameters
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let module = try container.decode(LossyString.self, forKey: .module).value?.trimmedNonEmpty
        let action = try container.decode(LossyString.self, forKey: .action).value?.trimmedNonEmpty
        let name = try container.decode(LossyString.self, forKey: .name).value?.trimmedNonEmpty
        guard let module, let action, let name else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath, debugDescription: "Report without module, action or name"
            ))
        }
        var metrics = Self.stringMap(container, .processedMetrics)
        metrics.merge(Self.stringMap(container, .metrics)) { _, plain in plain }
        self.init(
            module: module,
            action: action,
            name: name,
            category: (try? container.decodeIfPresent(LossyString.self, forKey: .category))?.value?.trimmedNonEmpty,
            dimension: (try? container.decodeIfPresent(LossyString.self, forKey: .dimension))?.value?.trimmedNonEmpty,
            metrics: metrics,
            parameters: Self.stringMap(container, .parameters)
        )
    }

    /// An object of strings, numbers or Bools; `[]`, `false`, `null` or a missing key give an empty map, and
    /// an entry whose value is anything else (a list, an object, `null`) is dropped.
    private static func stringMap(_ container: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> [String: String] {
        guard let raw = try? container.decodeIfPresent([String: LossyString].self, forKey: key) else {
            return [:]
        }
        return raw.compactMapValues(\.value)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(module, forKey: .module)
        try container.encode(action, forKey: .action)
        try container.encode(name, forKey: .name)
        try container.encodeIfPresent(category, forKey: .category)
        try container.encodeIfPresent(dimension, forKey: .dimension)
        try container.encode(metrics, forKey: .metrics)
        try container.encode(parameters, forKey: .parameters)
    }
}

private extension String {
    var trimmedNonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// A string, number or Bool as text; anything else (and `null`) is `nil`. Never throws, so one odd value
/// does not lose its neighbours.
private struct LossyString: Decodable {
    let value: String?

    init(from decoder: Decoder) throws {
        guard let container = try? decoder.singleValueContainer() else {
            value = nil
            return
        }
        if let string = try? container.decode(String.self) {
            value = string
        } else if let int = try? container.decode(Int.self) {
            value = String(int)
        } else if let double = try? container.decode(Double.self), double.isFinite {
            // Int64: older Apple Watches have a 32-bit Int.
            value = double == double.rounded() && abs(double) < 1e15 ? String(Int64(double)) : String(double)
        } else if let bool = try? container.decode(Bool.self) {
            value = bool ? "1" : "0"
        } else {
            value = nil
        }
    }
}

/// The list as the server sends it: an entry that does not decode is dropped, the others stay.
struct ReportMetadataList: Decodable {
    let reports: [ReportMetadata]

    private struct Entry: Decodable {
        let report: ReportMetadata?
        init(from decoder: Decoder) throws {
            report = try? ReportMetadata(from: decoder)
        }
    }

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var reports: [ReportMetadata] = []
        while !container.isAtEnd {
            if let report = try container.decode(Entry.self).report {
                reports.append(report)
            }
        }
        self.reports = reports
    }
}

/// The cached list (`reports-<profile>-<site>.json`).
public struct ReportMetadataSnapshot: Codable, Sendable {
    public let reports: [ReportMetadata]
    public let fetchedAt: Date

    public init(reports: [ReportMetadata], fetchedAt: Date) {
        self.reports = reports
        self.fetchedAt = fetchedAt
    }
}

/// Turns server-described reports into app entries.
public enum ServerReportCatalog {
    /// Matomo plugins that report AI agents and AI chatbots reading the site.
    public static let aiModules: Set<String> = ["AIAgents", "BotTracking"]

    /// Matomo's plugin that reports a site's custom dimensions, one report per active dimension.
    public static let customDimensionModules: Set<String> = ["CustomDimensions"]

    /// Matomo's plugin that reports campaigns by name, keyword, source, medium and content. Matomo Cloud has it;
    /// other servers install it from the Marketplace, and one without it describes none of these reports.
    public static let campaignModules: Set<String> = ["MarketingCampaignsReporting"]

    /// `aiModules` that can answer for `segment`. BotTracking ignores segments and would return all requests.
    public static func aiModules(segment: String?) -> Set<String> {
        (segment?.isEmpty ?? true) ? aiModules : aiModules.subtracting(["BotTracking"])
    }

    /// Longest descriptor id that becomes part of a cache file name.
    private static let maximumIDLength = 120

    /// Ranked-list descriptors for the dimension reports of `modules`, in server order. A report without
    /// dimension or value column, or whose names would not make a safe cache file name, yields none.
    public static func descriptors(
        from reports: [ReportMetadata], modules: Set<String>, group: BreakdownDescriptor.Group
    ) -> [BreakdownDescriptor] {
        var seen = Set<String>()
        var result: [BreakdownDescriptor] = []
        for report in reports where modules.contains(report.module) {
            guard let dimension = report.dimension, let valueColumn = report.valueColumn,
                  let id = descriptorID(for: report), seen.insert(id).inserted
            else {
                continue
            }
            result.append(BreakdownDescriptor(
                id: id,
                method: report.method,
                group: group,
                sortColumn: valueColumn,
                extraParams: report.parameters,
                labelStyle: .plain,
                supportsRowEvolution: false,
                systemImage: "chart.bar.doc.horizontal",
                title: report.name,
                itemHeader: dimension,
                valueHeader: report.metrics[valueColumn] ?? valueColumn
            ))
        }
        return result
    }

    /// Totals reports (no dimension) of `modules`, in server order.
    public static func totals(from reports: [ReportMetadata], modules: Set<String>) -> [ReportMetadata] {
        reports.filter { modules.contains($0.module) && $0.dimension == nil && !$0.metrics.isEmpty }
    }

    /// `dyn.<module>.<action>` plus `.<value>` per parameter in key order; `nil` when module or action
    /// are not plain identifiers. Characters outside `A-Za-z0-9_-` in a parameter value become `_`.
    static func descriptorID(for report: ReportMetadata) -> String? {
        guard isPlainIdentifier(report.module), isPlainIdentifier(report.action) else {
            return nil
        }
        var id = "dyn.\(report.module).\(report.action)"
        for key in report.parameters.keys.sorted() {
            let value = String(String(report.parameters[key] ?? "").unicodeScalars.map { scalar -> Character in
                isSafeScalar(scalar) ? Character(scalar) : "_"
            })
            id += "." + (value.isEmpty ? "_" : value)
        }
        return id.count <= maximumIDLength ? id : nil
    }

    private static func isSafeScalar(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value < 128 && (CharacterSet.alphanumerics.contains(scalar) || scalar == "_" || scalar == "-")
    }

    private static func isPlainIdentifier(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy { $0.value < 128 && (CharacterSet.alphanumerics.contains($0) || $0 == "_") }
    }
}

/// The numbers of a totals report, in the order of the report's display names.
public struct ReportTotals: Sendable, Equatable {
    public struct Value: Sendable, Equatable {
        public let key: String
        public let name: String
        public let value: Double
        /// `true` when the server sent the number with a percent sign (`"48%"`, value 48).
        public let isPercent: Bool

        public init(key: String, name: String, value: Double, isPercent: Bool = false) {
            self.key = key
            self.name = name
            self.value = value
            self.isPercent = isPercent
        }

        /// The number on the 0–100 scale when it surely is a percentage: sent with a percent sign, or a raw
        /// ratio between 0 and 1 in a column named as a rate (`bounce_rate`, `…ClickThroughRate`).
        public var percentage: Double? {
            if isPercent {
                return value
            }
            guard key.hasSuffix("_rate") || key.hasSuffix("Rate"), (0...1).contains(value) else {
                return nil
            }
            return value * 100
        }
    }

    public let values: [Value]

    public init(values: [Value]) {
        self.values = values
    }

    /// Only the columns named in `metrics` are kept; others in `columns` are ignored.
    init(columns: [String: Double], percentColumns: Set<String> = [], metrics: [String: String]) {
        values = metrics
            .compactMap { key, name in
                columns[key].map { Value(key: key, name: name, value: $0, isPercent: percentColumns.contains(key)) }
            }
            .sorted {
                let order = $0.name.compare($1.name, options: [.caseInsensitive, .diacriticInsensitive])
                return order == .orderedSame ? $0.key < $1.key : order == .orderedAscending
            }
    }
}

/// A flat object of numbers, numeric strings or percent strings; `[]` and anything else is empty.
/// A one-row list is read as its row.
struct ReportTotalsPayload: Decodable {
    let columns: [String: Double]
    /// Keys of `columns` that arrived as percent strings.
    let percentColumns: Set<String>

    private struct Number: Decodable {
        let value: Double?
        let isPercent: Bool
        init(from decoder: Decoder) throws {
            if let double = try? FlexibleDouble(from: decoder) {
                value = double.value
                isPercent = false
            } else if let percent = try? FlexiblePercent(from: decoder) {
                value = percent.numericValue
                isPercent = value != nil
            } else {
                value = nil
                isPercent = false
            }
        }
    }

    private struct Row: Decodable {
        let numbers: [String: Number]
        init(from decoder: Decoder) throws {
            numbers = (try? [String: Number](from: decoder)) ?? [:]
        }
    }

    init(from decoder: Decoder) throws {
        let numbers: [String: Number]
        if var list = try? decoder.unkeyedContainer() {
            numbers = list.isAtEnd ? [:] : ((try? list.decode(Row.self))?.numbers ?? [:])
        } else {
            numbers = try Row(from: decoder).numbers
        }
        columns = numbers.compactMapValues(\.value)
        percentColumns = Set(numbers.filter { $0.value.isPercent }.keys)
    }
}
