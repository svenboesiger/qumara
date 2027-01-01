import Foundation

/// Typed errors emitted by Matomo request building, transport, response validation, and decoding.
public enum MatomoError: Error, LocalizedError, Equatable, Sendable {
    case httpError(statusCode: Int, message: String?)
    case apiError(message: String)
    case decodingError(detail: String)
    case insecureTransportBlocked(reason: String)
    case missingCredentials
    case networkError(detail: String)
    /// The token is valid but has view access to no site.
    case noAccessibleSites

    public var errorDescription: String? {
        switch self {
        case .httpError(let statusCode, let message):
            if let message, !message.isEmpty {
                return "HTTP \(statusCode): \(TokenRedactor.redact(message))"
            }
            return String(localized: "HTTP error \(statusCode).", bundle: .module)
        case .apiError(let message):
            return String(localized: "Matomo API error: \(TokenRedactor.redact(message))", bundle: .module)
        case .decodingError:
            return String(
                localized: "The server's answer was not in the expected format. Check that the URL points to Matomo.",
                bundle: .module
            )
        case .insecureTransportBlocked(let reason):
            return TokenRedactor.redact(reason)
        case .missingCredentials:
            return String(localized: "Missing authentication token for this Matomo server.", bundle: .module)
        case .networkError(let detail):
            return String(localized: "Network error: \(TokenRedactor.redact(detail))", bundle: .module)
        case .noAccessibleSites:
            return String(localized: "Connected, but this token cannot view any site.", bundle: .module)
        }
    }

    /// `true` when the server refused the token itself (expired, revoked, wrong): HTTP 401, or a 403 or
    /// API error whose message names the token or authentication, or says that Matomo's brute-force
    /// protection has locked this address out ("Too many failed logins", in English or German). Unlike a
    /// missing plugin or permission for one report, this affects every request and must be shown as the
    /// real message.
    public var isAuthenticationFailure: Bool {
        switch self {
        case .httpError(let statusCode, let message):
            return statusCode == 401 || (statusCode == 403 && Self.namesAuthentication(message))
        case .apiError(let message):
            return Self.namesAuthentication(message)
        default:
            return false
        }
    }

    /// Like `isAuthenticationFailure`, for the answer about one site or report: a 401 with a message about something
    /// else (newer versions of Matomo for a site the token can't see, a proxy or a plugin) says nothing about the others.
    public var refusesTokenForEveryReport: Bool {
        if case .httpError(401, let message?) = self, !message.isEmpty {
            return Self.namesAuthentication(message)
        }
        return isAuthenticationFailure
    }

    private static func namesAuthentication(_ message: String?) -> Bool {
        guard let message = message?.lowercased() else {
            return false
        }
        return message.contains("token_auth") || message.contains("authentication")
            || message.contains("unable to authenticate") || message.contains("too many failed logins")
            || message.contains("fehlgeschlagener anmeldungen")
    }

    /// `true` when nothing should be sent to this server for now: it refused the token, there is none, or
    /// the server can't be reached or its address isn't allowed.
    public var stopsFurtherRequests: Bool {
        switch self {
        case .missingCredentials, .networkError, .insecureTransportBlocked: true
        default: isAuthenticationFailure
        }
    }

    /// Text for the diagnostics report: like `errorDescription`, but keeps technical detail the user-facing
    /// message leaves out (the decoder's description of a malformed response). Always redacted.
    public var diagnosticDescription: String {
        switch self {
        case .decodingError(let detail):
            return "Failed to decode Matomo response: \(TokenRedactor.redact(detail))"
        default:
            return errorDescription ?? String(describing: self)
        }
    }
}
