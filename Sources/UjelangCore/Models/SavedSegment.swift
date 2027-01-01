import CryptoKit
import Foundation

/// A segment saved in Matomo's segment editor (`SegmentEditor.getAll`).
public struct SavedSegment: Codable, Sendable, Identifiable, Hashable {
    public let id: Int
    public let name: String
    /// The segment definition exactly as Matomo stores it (values inside are already URL-encoded).
    public let definition: String
    /// The only site it applies to; `nil` for all sites.
    public let siteID: Int?
    /// `auto_archive`: pre-processed by cron. Others only return data on servers that archive in the browser.
    public let isPreProcessed: Bool

    public init(id: Int, name: String, definition: String, siteID: Int? = nil, isPreProcessed: Bool = true) {
        self.id = id
        self.name = name
        self.definition = definition
        self.siteID = siteID
        self.isPreProcessed = isPreProcessed
    }

    private enum CodingKeys: String, CodingKey {
        case id = "idsegment"
        case name
        case definition
        case siteID = "enable_only_idsite"
        case isPreProcessed = "auto_archive"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(FlexibleInt.self, forKey: .id).value
        definition = (try? container.decodeIfPresent(FlexibleString.self, forKey: .definition))??.value ?? ""
        let name = (try? container.decodeIfPresent(FlexibleString.self, forKey: .name))??.value ?? ""
        self.name = name.isEmpty ? definition : name
        let site = (try? container.decodeIfPresent(FlexibleInt.self, forKey: .siteID))??.value ?? 0
        siteID = site > 0 ? site : nil
        isPreProcessed = ((try? container.decodeIfPresent(FlexibleInt.self, forKey: .isPreProcessed))??.value ?? 0) != 0
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(definition, forKey: .definition)
        try container.encode(siteID ?? 0, forKey: .siteID)
        try container.encode(isPreProcessed ? 1 : 0, forKey: .isPreProcessed)
    }

    /// Segments for all sites plus those limited to `siteID`, in the server's order.
    public static func applicable(_ segments: [SavedSegment], to siteID: Int) -> [SavedSegment] {
        segments.filter { $0.siteID == nil || $0.siteID == siteID }
    }
}

/// `SegmentEditor.getAll`: a list (or `{}`/`[]` when there are none). Entries without a definition are dropped.
public struct SavedSegmentList: Decodable, Sendable {
    public let segments: [SavedSegment]

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let entries: [Lenient]
        if let list = try? container.decode([Lenient].self) {
            entries = list
        } else if let keyed = try? container.decode([String: Lenient].self) {
            entries = keyed.sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }.map(\.value)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unexpected SegmentEditor.getAll shape")
        }
        segments = entries.compactMap(\.segment).filter { !$0.definition.isEmpty }
    }

    private struct Lenient: Decodable {
        let segment: SavedSegment?
        init(from decoder: Decoder) throws {
            segment = try? SavedSegment(from: decoder)
        }
    }
}

/// Cache file suffix for a segment: `-seg` + the first 8 hex digits of SHA-256 of the definition;
/// empty for all visits, so unsegmented files keep their names.
public enum SegmentKey {
    public static func suffix(for definition: String?) -> String {
        guard let definition, !definition.isEmpty else {
            return ""
        }
        let digest = SHA256.hash(data: Data(definition.utf8))
        return "-seg" + digest.prefix(4).map { String(format: "%02x", $0) }.joined()
    }
}
