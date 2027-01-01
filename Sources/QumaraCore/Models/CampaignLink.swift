import Foundation

/// A link to a page of the user's site that carries campaign parameters, so that Matomo files the visits it brings
/// under the campaign. Made on the device; nothing about it is sent to the server.
public struct CampaignLink: Codable, Sendable, Equatable, Identifiable {
    /// Which parameter names the link uses. Matomo reads both.
    public enum Style: String, Codable, Sendable, CaseIterable {
        /// `mtm_campaign`, `mtm_source`, `mtm_medium`, `mtm_kwd`, `mtm_content`.
        case matomo
        /// `utm_campaign`, `utm_source`, `utm_medium`, `utm_term`, `utm_content`.
        case google

        /// The names for campaign, source, medium, keyword and content, in the order they are added.
        var parameterNames: [String] {
            switch self {
            case .matomo: ["mtm_campaign", "mtm_source", "mtm_medium", "mtm_kwd", "mtm_content"]
            case .google: ["utm_campaign", "utm_source", "utm_medium", "utm_term", "utm_content"]
            }
        }
    }

    public var id: UUID
    /// The page's address as typed, with or without a query and a fragment.
    public var page: String
    public var name: String
    public var source: String
    public var medium: String
    public var keyword: String
    public var content: String
    public var style: Style
    public var createdAt: Date

    public init(
        id: UUID = UUID(), page: String, name: String, source: String = "", medium: String = "", keyword: String = "",
        content: String = "", style: Style = .matomo, createdAt: Date
    ) {
        self.id = id
        self.page = page
        self.name = name
        self.source = source
        self.medium = medium
        self.keyword = keyword
        self.content = content
        self.style = style
        self.createdAt = createdAt
    }

    /// The names of both styles: a page that has one of them already loses it.
    private static let campaignParameterNames = Set(Style.allCases.flatMap(\.parameterNames))

    /// Letters, digits and `-._~` of ASCII: everything else in a value is percent-encoded, a space as `%20`.
    private static let unreservedCharacters = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    /// The finished link; `nil` unless `page` is an http or https address with a host and `name` is not empty.
    /// The parameters come after the query items the page already has, empty ones left out, values trimmed; the
    /// page's own campaign parameters are replaced, its fragment stays at the end.
    public var url: URL? {
        let values = [name, source, medium, keyword, content].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard !values[0].isEmpty,
              var components = URLComponents(string: page.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty
        else {
            return nil
        }
        var items = (components.percentEncodedQueryItems ?? []).filter { item in
            let name = item.name.removingPercentEncoding ?? item.name
            return !Self.campaignParameterNames.contains(name) && !(item.name.isEmpty && item.value == nil)
        }
        for (name, value) in zip(style.parameterNames, values) where !value.isEmpty {
            guard let encoded = value.addingPercentEncoding(withAllowedCharacters: Self.unreservedCharacters) else {
                return nil
            }
            items.append(URLQueryItem(name: name, value: encoded))
        }
        components.percentEncodedQueryItems = items
        return components.url
    }

    /// Whether both make the same link, whenever they were made. Spaces around a field don't count: `url` drops them.
    func hasSameFields(as other: CampaignLink) -> Bool {
        style == other.style && comparedFields == other.comparedFields
    }

    private var comparedFields: [String] {
        [page, name, source, medium, keyword, content].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    // MARK: Codable

    private enum CodingKeys: String, CodingKey {
        case id, page, name, source, medium, keyword, content, style, createdAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        page = try container.decode(String.self, forKey: .page)
        name = try container.decode(String.self, forKey: .name)
        source = try container.decodeIfPresent(String.self, forKey: .source) ?? ""
        medium = try container.decodeIfPresent(String.self, forKey: .medium) ?? ""
        keyword = try container.decodeIfPresent(String.self, forKey: .keyword) ?? ""
        content = try container.decodeIfPresent(String.self, forKey: .content) ?? ""
        // A style of a later version must not cost the link.
        style = (try? container.decodeIfPresent(Style.self, forKey: .style)) ?? .matomo
        createdAt = try container.decode(Date.self, forKey: .createdAt)
    }
}

/// `campaign-links.json` in the shared container: the links last copied or shared, newest first, `limit` kept. They
/// belong to no server, so none goes when a server is deleted, and they are not synced.
public struct CampaignLinkStore: Sendable {
    /// How many links are kept.
    public static let limit = 20

    private let containerURL: URL

    /// Held for every load-change-save.
    private static let lock = NSLock()

    public init(containerURL: URL) {
        self.containerURL = containerURL
    }

    private var fileURL: URL { containerURL.appendingPathComponent("campaign-links.json") }
    private var damagedURL: URL { containerURL.appendingPathComponent("campaign-links-unreadable.json") }

    /// The links this version can read; none when there is no file, or it can't be read.
    public func load() -> [CampaignLink] {
        (try? read()) ?? []
    }

    /// Puts the link first. One with the same fields that is listed already is replaced, the oldest beyond `limit`
    /// go. A file that is no list is copied aside first; one that can't be read now is left alone, and this throws.
    public func add(_ link: CampaignLink) throws {
        try update { links in
            links = Self.adding(link, to: links)
        }
    }

    /// `links` with the link first, as `add` keeps them: one with the same fields is replaced, the oldest beyond
    /// `limit` go. For a list that is kept nowhere, too.
    public static func adding(_ link: CampaignLink, to links: [CampaignLink]) -> [CampaignLink] {
        Array(([link] + links.filter { $0.id != link.id && !$0.hasSameFields(as: link) }).prefix(limit))
    }

    public func remove(id: UUID) throws {
        try update { links in
            links.removeAll { $0.id == id }
        }
    }

    private struct DamagedFile: Error {}

    /// An entry that does not decode is dropped, the others stay.
    private struct Entry: Decodable {
        let link: CampaignLink?

        init(from decoder: Decoder) throws {
            link = try? CampaignLink(from: decoder)
        }
    }

    /// Throws `DamagedFile` for a file that is no list, and the read error for one that can't be read now.
    private func read() throws -> [CampaignLink] {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
        guard let entries = try? JSONDecoder().decode([Entry].self, from: data) else {
            throw DamagedFile()
        }
        return Array(entries.compactMap(\.link).prefix(Self.limit))
    }

    private func update(_ change: (inout [CampaignLink]) -> Void) throws {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        var isDamaged = false
        let before: [CampaignLink]
        do {
            before = try read()
        } catch is DamagedFile {
            before = []
            isDamaged = true
        }
        var links = before
        change(&links)
        links = Array(links.prefix(Self.limit))
        guard links != before else {
            return
        }
        if isDamaged {
            try? FileManager.default.removeItem(at: damagedURL)
            try FileManager.default.copyItem(at: fileURL, to: damagedURL)
        }
        try FileManager.default.createDirectory(at: containerURL, withIntermediateDirectories: true)
        try JSONEncoder().encode(links).write(to: fileURL, options: .atomic)
    }
}
