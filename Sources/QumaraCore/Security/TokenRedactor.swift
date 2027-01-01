import Foundation

/// Redacts Matomo `token_auth` credentials, Bearer headers, and known token values from diagnostic text.
public enum TokenRedactor: Sendable {
    private static let placeholder = "[REDACTED]"
    // RFC 3986 unreserved characters; all other bytes are percent-encoded in standard URI contexts.
    private static let rfc3986Unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )
    // Same allowed set as MatomoRequestBuilder.formURLEncodedAllowed (~ is encoded, * stays unencoded).
    private static let formURLEncodedAllowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._*"
    )

    /// Returns a copy of `text` with `token_auth=` parameters, `Authorization: Bearer` headers,
    /// and all known raw, RFC 3986 percent-encoded, or form-URL-encoded tokens replaced by `[REDACTED]`.
    public static func redact(_ text: String, knownTokens: [String] = []) -> String {
        var result = text

        var candidates = Set<String>()
        for token in knownTokens where !token.isEmpty && token != placeholder {
            candidates.insert(token)
            for allowedCharacters in [rfc3986Unreserved, formURLEncodedAllowed] {
                if let percentEncoded = token.addingPercentEncoding(withAllowedCharacters: allowedCharacters),
                   percentEncoded != token {
                    candidates.insert(percentEncoded)
                    let formEncoded = percentEncoded.replacingOccurrences(of: "%20", with: "+")
                    if formEncoded != percentEncoded {
                        candidates.insert(formEncoded)
                    }
                }
            }
        }

        // Replace longest candidates first so shorter substrings do not leave partial tokens behind.
        for candidate in candidates.sorted(by: { $0.count > $1.count }) {
            result = result.replacingOccurrences(of: candidate, with: placeholder)
        }

        result = result.replacing(/token_auth=[^&\s]+/, with: "token_auth=\(placeholder)")

        let bearerPattern = /Authorization:\s*Bearer\s+\S+/.ignoresCase()
        result = result.replacing(bearerPattern, with: "Authorization: Bearer \(placeholder)")

        return result
    }
}
