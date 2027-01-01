import Foundation
@testable import UjelangCore

/// Records every request and answers it with the handler's `(body, statusCode)`.
actor MockHTTPTransport: HTTPTransport {
    typealias Handler = @Sendable (URLRequest) throws -> (Data, Int)

    private var requests: [URLRequest] = []
    private let handler: Handler
    private let headers: [String: String]?

    init(headers: [String: String]? = nil, handler: @escaping Handler) {
        self.handler = handler
        self.headers = headers
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        let (data, statusCode) = try handler(request)
        let url = request.url ?? URL(string: "https://example.com/index.php")!
        let response = HTTPURLResponse(
            url: url,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        )!
        return (data, response)
    }

    func recordedRequests() -> [URLRequest] {
        requests
    }
}

/// Query items of `url` as a dictionary (last value wins).
func queryDictionary(from url: URL?) -> [String: String] {
    guard let url, let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
        return [:]
    }
    var dict: [String: String] = [:]
    for item in components.queryItems ?? [] {
        dict[item.name] = item.value ?? ""
    }
    return dict
}

func makeProfile(
    id: UUID = UUID(),
    name: String = "Test Server",
    baseURL: URL = URL(string: "https://matomo.example.com/analytics/")!,
    authStyle: AuthStyle = .postBody,
    allowInsecureHTTP: Bool = false
) -> ServerProfile {
    ServerProfile(
        id: id,
        name: name,
        baseURL: baseURL,
        authStyle: authStyle,
        allowInsecureHTTP: allowInsecureHTTP,
        createdAt: Date(timeIntervalSince1970: 1_700_000_000)
    )
}

/// A fresh, empty temporary container directory. Call `cleanup()` (usually in `defer`) when done.
struct TempContainer {
    let url: URL

    func cleanup() {
        try? FileManager.default.removeItem(at: url)
    }
}

func makeTempContainer() -> TempContainer {
    TempContainer(url: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
}
