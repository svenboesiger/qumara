import Foundation

/// Persisted configuration for a single Matomo server (token stored separately in Keychain).
public struct ServerProfile: Codable, Sendable, Identifiable, Hashable {
    public let id: UUID
    public let name: String
    public let baseURL: URL
    public let authStyle: AuthStyle
    public let allowInsecureHTTP: Bool
    public let createdAt: Date

    public init(
        id: UUID,
        name: String,
        baseURL: URL,
        authStyle: AuthStyle,
        allowInsecureHTTP: Bool,
        createdAt: Date
    ) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.authStyle = authStyle
        self.allowInsecureHTTP = allowInsecureHTTP
        self.createdAt = createdAt
    }
}

/// Deep-link destinations supported by the `qumara://` custom URL scheme.
public enum DeepLinkRoute: Equatable, Sendable {
    case overview(profileID: UUID)
    case site(profileID: UUID, siteID: Int)

    public init?(url: URL) {
        guard url.scheme?.lowercased() == UjelangIdentifiers.urlScheme,
              let host = url.host?.lowercased()
        else {
            return nil
        }

        let segments = url.pathComponents.filter { $0 != "/" }
        switch host {
        case "overview":
            guard segments.count == 1, let profileID = UUID(uuidString: segments[0]) else {
                return nil
            }
            self = .overview(profileID: profileID)
        case "site":
            guard segments.count == 2,
                  let profileID = UUID(uuidString: segments[0]),
                  let siteID = Int(segments[1])
            else {
                return nil
            }
            self = .site(profileID: profileID, siteID: siteID)
        default:
            return nil
        }
    }

    public var url: URL {
        switch self {
        case let .overview(profileID):
            URL(string: "\(UjelangIdentifiers.urlScheme)://overview/\(profileID.uuidString)")!
        case let .site(profileID, siteID):
            URL(string: "\(UjelangIdentifiers.urlScheme)://site/\(profileID.uuidString)/\(siteID)")!
        }
    }
}
