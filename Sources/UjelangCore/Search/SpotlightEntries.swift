import Foundation

/// A site as the system's search lists it: its name and its server's name. No figure, and nothing else the server
/// said about it.
public struct SpotlightEntry: Sendable, Equatable {
    /// `<profile UUID>:<site ID>`, see `SpotlightEntries.route(forIdentifier:)`.
    public let id: String
    /// The profile's UUID: a server's entries are replaced and removed together.
    public let domain: String
    /// The site's name.
    public let title: String
    /// The server's name, as the user wrote it.
    public let subtitle: String
    /// The site's name, the host of its address and the server's name, each once.
    public let keywords: [String]

    public init(id: String, domain: String, title: String, subtitle: String, keywords: [String]) {
        self.id = id
        self.domain = domain
        self.title = title
        self.subtitle = subtitle
        self.keywords = keywords
    }
}

/// Makes the search entries of a server's sites, and reads the identifier of one that was tapped.
public enum SpotlightEntries {
    public static func make(profile: ServerProfile, sites: [MatomoSite]) -> [SpotlightEntry] {
        let domain = profile.id.uuidString
        return sites.map { site in
            let host = URL(string: site.mainURL)?.host(percentEncoded: false)
            var keywords: [String] = []
            for word in [site.name, host ?? "", profile.name].map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
            where !word.isEmpty && !keywords.contains(where: { $0.caseInsensitiveCompare(word) == .orderedSame }) {
                keywords.append(word)
            }
            return SpotlightEntry(
                id: "\(domain):\(site.id)", domain: domain, title: site.name, subtitle: profile.name, keywords: keywords
            )
        }
    }

    /// The site an entry stands for; `nil` for anything that isn't an identifier written by `make`.
    public static func route(forIdentifier identifier: String) -> DeepLinkRoute? {
        let parts = identifier.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let profileID = UUID(uuidString: String(parts[0])),
              parts[1].allSatisfy({ $0.isASCII && $0.isNumber }), let siteID = Int(parts[1]), siteID > 0
        else {
            return nil
        }
        return .site(profileID: profileID, siteID: siteID)
    }
}
