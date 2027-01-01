import Foundation

/// Abstraction over HTTP request execution to allow deterministic testing without live network calls.
public protocol HTTPTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// `URLSession`-backed implementation of `HTTPTransport`.
public struct URLSessionTransport: HTTPTransport {
    private let session: URLSession

    /// Wraps an existing session (tests use this with a stub `URLProtocol`).
    public init(session: URLSession = .shared) {
        self.session = session
    }

    /// The transport for Matomo requests: ephemeral (no URL cache, no cookies), short timeouts, no waiting
    /// for connectivity, and redirects followed only within the same origin (`RedirectGuard`).
    /// Sessions are shared per timeout pair, because a session with a delegate lives until invalidated.
    public static func matomo(requestTimeout: TimeInterval = 15, resourceTimeout: TimeInterval = 30) -> URLSessionTransport {
        URLSessionTransport(session: MatomoSessionStore.session(requestTimeout: requestTimeout, resourceTimeout: resourceTimeout))
    }

    /// The configuration behind `matomo(requestTimeout:resourceTimeout:)`.
    public static func matomoConfiguration(
        requestTimeout: TimeInterval = 15,
        resourceTimeout: TimeInterval = 30
    ) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.timeoutIntervalForResource = resourceTimeout
        return configuration
    }

    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw MatomoError.networkError(detail: String(localized: "Server returned a non-HTTP response.", bundle: .module))
        }
        return (data, httpResponse)
    }
}

/// One shared `URLSession` per timeout pair for `URLSessionTransport.matomo(...)`.
private enum MatomoSessionStore {
    private struct Key: Hashable {
        let request: TimeInterval
        let resource: TimeInterval
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var sessions: [Key: URLSession] = [:]

    static func session(requestTimeout: TimeInterval, resourceTimeout: TimeInterval) -> URLSession {
        let key = Key(request: requestTimeout, resource: resourceTimeout)
        return lock.withLock {
            if let existing = sessions[key] {
                return existing
            }
            let session = URLSession(
                configuration: URLSessionTransport.matomoConfiguration(
                    requestTimeout: requestTimeout,
                    resourceTimeout: resourceTimeout
                ),
                delegate: RedirectGuard(),
                delegateQueue: nil
            )
            sessions[key] = session
            return session
        }
    }
}

/// Follows a redirect only when it keeps scheme, host and port, and keeps the request intact: a 307/308
/// (method and body preserved) or a GET. Anything else is not followed, so the 3xx reaches
/// `MatomoAPIClient`, which reports it. This stops a POST body token from being silently replayed as a
/// GET, and the token from leaving the configured origin.
public final class RedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
    public static func shouldFollow(from original: URL, to target: URL, status: Int, method: String) -> Bool {
        guard let originalScheme = original.scheme?.lowercased(),
              let targetScheme = target.scheme?.lowercased(),
              originalScheme == targetScheme,
              let originalHost = original.host(percentEncoded: false)?.lowercased(),
              let targetHost = target.host(percentEncoded: false)?.lowercased(),
              originalHost == targetHost,
              effectivePort(of: original) == effectivePort(of: target)
        else {
            return false
        }
        return status == 307 || status == 308 || method.uppercased() == "GET"
    }

    static func effectivePort(of url: URL) -> Int? {
        if let port = url.port {
            return port
        }
        switch url.scheme?.lowercased() {
        case "https": return 443
        case "http": return 80
        default: return nil
        }
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard let original = task.originalRequest?.url ?? response.url,
              let target = request.url
        else {
            completionHandler(nil)
            return
        }
        let method = task.originalRequest?.httpMethod ?? "GET"
        completionHandler(
            Self.shouldFollow(from: original, to: target, status: response.statusCode, method: method) ? request : nil
        )
    }
}
