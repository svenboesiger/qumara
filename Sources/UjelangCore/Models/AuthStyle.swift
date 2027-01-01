import Foundation

/// Authentication transport method for Matomo API requests.
public enum AuthStyle: String, Codable, Sendable, CaseIterable {
    case postBody
    case header
    case query
}

/// User-selectable authentication mode in onboarding and server settings.
public enum AuthSelection: String, Codable, Sendable, CaseIterable {
    case auto
    case postBody
    case header
    case query
}
