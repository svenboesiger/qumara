import Foundation

/// A note on a day from Matomo's annotations (`Annotations.getAll`), drawn on the trend chart.
public struct ChartAnnotation: Codable, Sendable, Hashable {
    /// The annotated day, `YYYY-MM-DD`.
    public let dateKey: String
    public let note: String
    public let starred: Bool

    public init(dateKey: String, note: String, starred: Bool) {
        self.dateKey = dateKey
        self.note = note
        self.starred = starred
    }

    /// Annotations grouped by the id of the chart bucket (`SparklinePoint.id`) whose day, month or
    /// `start,end` range contains them. Annotations outside the chart are left out.
    public static func byBucket(_ annotations: [ChartAnnotation], in points: [SparklinePoint]) -> [String: [ChartAnnotation]] {
        var result: [String: [ChartAnnotation]] = [:]
        for annotation in annotations {
            guard let point = points.first(where: { contains(bucket: $0.dateKey, day: annotation.dateKey) }) else {
                continue
            }
            result[point.id, default: []].append(annotation)
        }
        return result
    }

    private static func contains(bucket: String, day: String) -> Bool {
        let parts = bucket.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        if parts.count == 2 {
            return parts[0] <= day && day <= parts[1]
        }
        let key = parts.first ?? bucket
        if key.count == 7 {
            return day.hasPrefix(key + "-")
        }
        return key == day
    }
}

/// `Annotations.getAll`: annotations nested by site id and, for some requests, by date; also a plain list.
/// Every object with a valid `date` and a non-empty `note` is an annotation, wherever it sits.
public struct ChartAnnotationList: Decodable, Sendable {
    public let annotations: [ChartAnnotation]

    public init(from decoder: Decoder) throws {
        var found: [ChartAnnotation] = []
        Node.collect(try Node(from: decoder), into: &found)
        var seen = Set<ChartAnnotation>()
        annotations = found
            .filter { seen.insert($0).inserted }
            .sorted { $0.dateKey == $1.dateKey ? $0.note < $1.note : $0.dateKey < $1.dateKey }
    }

    private indirect enum Node: Decodable {
        case annotation(ChartAnnotation)
        case list([Node])
        case object([Node])
        case other

        init(from decoder: Decoder) throws {
            if let keyed = try? decoder.container(keyedBy: AnyCodingKey.self) {
                if keyed.contains(AnyCodingKey("note")), keyed.contains(AnyCodingKey("date")) {
                    let rawDate = (try? keyed.decode(FlexibleString.self, forKey: AnyCodingKey("date")))?.value ?? ""
                    let note = ((try? keyed.decode(FlexibleString.self, forKey: AnyCodingKey("note")))?.value ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let day = String(rawDate.prefix(10))
                    guard DayStamp(matomoString: day) != nil, !note.isEmpty else {
                        self = .other
                        return
                    }
                    let starred: Bool
                    if let flag = try? keyed.decode(Bool.self, forKey: AnyCodingKey("starred")) {
                        starred = flag
                    } else {
                        starred = ((try? keyed.decode(FlexibleInt.self, forKey: AnyCodingKey("starred")))?.value ?? 0) != 0
                    }
                    self = .annotation(ChartAnnotation(dateKey: day, note: note, starred: starred))
                    return
                }
                self = .object(keyed.allKeys.compactMap { try? keyed.decode(Node.self, forKey: $0) })
                return
            }
            if var unkeyed = try? decoder.unkeyedContainer() {
                var nodes: [Node] = []
                while !unkeyed.isAtEnd {
                    if let node = try? unkeyed.decode(Node.self) {
                        nodes.append(node)
                    } else {
                        _ = try? unkeyed.decode(Skip.self)
                    }
                }
                self = .list(nodes)
                return
            }
            self = .other
        }

        static func collect(_ node: Node, into found: inout [ChartAnnotation]) {
            switch node {
            case let .annotation(annotation): found.append(annotation)
            case let .list(nodes), let .object(nodes): nodes.forEach { collect($0, into: &found) }
            case .other: break
            }
        }
    }

    private struct Skip: Decodable {
        init(from decoder: Decoder) throws {}
    }
}
