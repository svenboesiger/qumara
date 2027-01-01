import Foundation

/// Normalizes Matomo server endpoints and constructs authenticated `URLRequest` instances.
public struct MatomoRequestBuilder: Sendable {
    // Strictly ASCII unreserved characters for application/x-www-form-urlencoded values.
    // Percent-encodes +, /, =, &, %, spaces, and non-ASCII bytes so tokens survive form submission intact.
    private static let formURLEncodedAllowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._*"
    )

    private static let reservedQueryKeys: Set<String> = [
        "module",
        "method",
        "format",
        "token_auth",
    ]

    /// Normalizes a user-supplied Matomo base URL to `<base>/index.php`, preserving subpaths
    /// and stripping trailing slashes or duplicate `/index.php` segments.
    public static func normalizedEndpoint(from baseURL: URL) -> URL {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            return baseURL
        }
        components.query = nil
        components.fragment = nil

        var path = components.path
        while path.hasSuffix("/") {
            path.removeLast()
        }
        while path.lowercased().hasSuffix("/index.php") {
            path = String(path.dropLast("/index.php".count))
        }
        if path.lowercased() == "index.php" {
            path = ""
        }
        while path.hasSuffix("/") {
            path.removeLast()
        }

        components.path = path + "/index.php"
        return components.url ?? baseURL
    }

    /// Builds a Matomo API `URLRequest` after enforcing `HostSecurityPolicy` and applying `authStyle`.
    public static func buildRequest(
        baseURL: URL,
        token: String,
        authStyle: AuthStyle,
        allowInsecureHTTP: Bool,
        method: String,
        params: [String: String] = [:]
    ) throws -> URLRequest {
        switch HostSecurityPolicy.validate(url: baseURL, allowInsecureHTTP: allowInsecureHTTP) {
        case .allowed:
            break
        case .requiresOptInWarning(let hostDescription):
            throw MatomoError.insecureTransportBlocked(
                reason: String(localized: "Insecure HTTP is disabled for \(hostDescription). Enable insecure HTTP or switch to HTTPS.", bundle: .module)
            )
        case .blocked(let reason):
            throw MatomoError.insecureTransportBlocked(reason: reason)
        }

        guard !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MatomoError.missingCredentials
        }

        let endpoint = normalizedEndpoint(from: baseURL)
        guard var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else {
            throw MatomoError.insecureTransportBlocked(reason: String(localized: "URL is malformed.", bundle: .module))
        }

        var queryItems: [URLQueryItem] = [
            URLQueryItem(name: "module", value: "API"),
            URLQueryItem(name: "method", value: method),
            URLQueryItem(name: "format", value: "JSON"),
        ]
        for key in params.keys.sorted() where !reservedQueryKeys.contains(key) && key != "segment" {
            if let value = params[key] {
                queryItems.append(URLQueryItem(name: key, value: value))
            }
        }
        components.queryItems = queryItems
        // `URLQueryItem` leaves `+` as is, and PHP decodes it as a space: encode it in every value.
        if let encodedQuery = components.percentEncodedQuery, encodedQuery.contains("+") {
            components.percentEncodedQuery = encodedQuery.replacingOccurrences(of: "+", with: "%2B")
        }
        // A segment definition is sent exactly once-encoded, every reserved character included
        // (`;` `,` `=` `@` `+` and the `%` of values Matomo stores already encoded), so the server
        // decodes it back to the stored definition.
        if let segment = params["segment"], !segment.isEmpty {
            let encodedSegment = try percentEncodeFormValue(segment)
            let existingQuery = components.percentEncodedQuery ?? ""
            let separator = existingQuery.isEmpty ? "" : "&"
            components.percentEncodedQuery = existingQuery + separator + "segment=\(encodedSegment)"
        }

        if authStyle == .query {
            let encodedToken = try percentEncodeFormValue(token)
            let existingQuery = components.percentEncodedQuery ?? ""
            let separator = existingQuery.isEmpty ? "" : "&"
            components.percentEncodedQuery = existingQuery + separator + "token_auth=\(encodedToken)"
        }

        guard let requestURL = components.url else {
            throw MatomoError.insecureTransportBlocked(reason: String(localized: "Failed to construct request URL.", bundle: .module))
        }

        var request = URLRequest(url: requestURL)
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        switch authStyle {
        case .postBody:
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            let encodedToken = try percentEncodeFormValue(token)
            request.httpBody = Data("token_auth=\(encodedToken)".utf8)
        case .header:
            request.httpMethod = "GET"
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        case .query:
            request.httpMethod = "GET"
        }

        return request
    }

    private static func percentEncodeFormValue(_ value: String) throws -> String {
        guard let encoded = value.addingPercentEncoding(withAllowedCharacters: formURLEncodedAllowed) else {
            throw MatomoError.missingCredentials
        }
        return encoded
    }
}
