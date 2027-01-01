import Foundation
import Testing
@testable import UjelangCore

@Suite("Matomo API Client")
struct MatomoAPIClientTests {
    @Test func testRequestBuilderPreservesSubpathAndStripsDuplicateIndexPHP() {
        #expect(
            MatomoRequestBuilder.normalizedEndpoint(from: URL(string: "https://example.com/matomo/")!).absoluteString
                == "https://example.com/matomo/index.php"
        )
        #expect(
            MatomoRequestBuilder.normalizedEndpoint(from: URL(string: "https://example.com/matomo")!).absoluteString
                == "https://example.com/matomo/index.php"
        )
        #expect(
            MatomoRequestBuilder.normalizedEndpoint(from: URL(string: "https://example.com/matomo/index.php")!).absoluteString
                == "https://example.com/matomo/index.php"
        )
        #expect(
            MatomoRequestBuilder.normalizedEndpoint(from: URL(string: "https://example.com/matomo/index.php/")!).absoluteString
                == "https://example.com/matomo/index.php"
        )
        #expect(
            MatomoRequestBuilder.normalizedEndpoint(from: URL(string: "https://example.com/")!).absoluteString
                == "https://example.com/index.php"
        )
        #expect(
            MatomoRequestBuilder.normalizedEndpoint(from: URL(string: "https://example.com")!).absoluteString
                == "https://example.com/index.php"
        )
        #expect(
            MatomoRequestBuilder.normalizedEndpoint(from: URL(string: "https://example.com/index.php")!).absoluteString
                == "https://example.com/index.php"
        )
    }

    @Test func testPostBodyPercentEncodesSpecialTokenCharacters() throws {
        let token = "tok+a/b=c&d"
        let request = try MatomoRequestBuilder.buildRequest(
            baseURL: URL(string: "https://example.com/matomo/")!,
            token: token,
            authStyle: .postBody,
            allowInsecureHTTP: false,
            method: "VisitsSummary.get",
            params: ["idSite": "1", "period": "day", "date": "today"]
        )

        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded")

        let query = queryDictionary(from: request.url)
        #expect(query["module"] == "API")
        #expect(query["method"] == "VisitsSummary.get")
        #expect(query["format"] == "JSON")
        #expect(query["idSite"] == "1")
        #expect(query["token_auth"] == nil)

        let bodyString = String(data: request.httpBody ?? Data(), encoding: .utf8)
        #expect(bodyString == "token_auth=tok%2Ba%2Fb%3Dc%26d")
    }

    @Test func testHeaderAndQueryAuthStylesBuildExpectedRequests() throws {
        let token = "hdr_tok_123"
        let headerRequest = try MatomoRequestBuilder.buildRequest(
            baseURL: URL(string: "https://example.com/")!,
            token: token,
            authStyle: .header,
            allowInsecureHTTP: false,
            method: "SitesManager.getSitesWithAtLeastViewAccess",
            params: [:]
        )

        #expect(headerRequest.httpMethod == "GET")
        #expect(headerRequest.value(forHTTPHeaderField: "Authorization") == "Bearer \(token)")
        #expect(headerRequest.httpBody == nil)
        let headerQuery = queryDictionary(from: headerRequest.url)
        #expect(headerQuery["module"] == "API")
        #expect(headerQuery["method"] == "SitesManager.getSitesWithAtLeastViewAccess")
        #expect(headerQuery["format"] == "JSON")
        #expect(headerQuery["token_auth"] == nil)

        let queryToken = "qry+tok/a=b&c"
        let queryRequest = try MatomoRequestBuilder.buildRequest(
            baseURL: URL(string: "https://example.com/")!,
            token: queryToken,
            authStyle: .query,
            allowInsecureHTTP: false,
            method: "SitesManager.getSitesWithAtLeastViewAccess",
            params: [:]
        )

        #expect(queryRequest.httpMethod == "GET")
        #expect(queryRequest.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(queryRequest.httpBody == nil)
        #expect(queryRequest.url?.query?.contains("token_auth=qry%2Btok%2Fa%3Db%26c") == true)
        let queryParams = queryDictionary(from: queryRequest.url)
        #expect(queryParams["token_auth"] == queryToken)

        // Enforce HostSecurityPolicy in request builder
        #expect(throws: MatomoError.self) {
            _ = try MatomoRequestBuilder.buildRequest(
                baseURL: URL(string: "http://tracking.example.com/")!,
                token: token,
                authStyle: .postBody,
                allowInsecureHTTP: true,
                method: "VisitsSummary.get",
                params: [:]
            )
        }
        do {
            _ = try MatomoRequestBuilder.buildRequest(
                baseURL: URL(string: "http://192.168.1.50/")!,
                token: token,
                authStyle: .postBody,
                allowInsecureHTTP: false,
                method: "VisitsSummary.get",
                params: [:]
            )
            Issue.record("Expected insecureTransportBlocked when allowInsecureHTTP is false")
        } catch let error as MatomoError {
            guard case .insecureTransportBlocked = error else {
                Issue.record("Expected insecureTransportBlocked, got \(error)")
                return
            }
        }
    }

    @Test func testHTTP200ErrorPayloadAndNon200StatusThrowRedactedErrors() async throws {
        let secret = "secret123"
        let profile = makeProfile()

        let apiErrorTransport = MockHTTPTransport { _ in
            let json = #"{"result":"error","message":"bad token \#(secret) for token_auth=\#(secret)"}"#
            return (Data(json.utf8), 200)
        }
        let apiErrorClient = MatomoAPIClient(transport: apiErrorTransport)

        do {
            _ = try await apiErrorClient.listSites(profile: profile, token: secret)
            Issue.record("Expected MatomoError.apiError")
        } catch let error as MatomoError {
            guard case .apiError(let message) = error else {
                Issue.record("Expected .apiError, got \(error)")
                return
            }
            #expect(!message.contains(secret))
            #expect(message.contains("[REDACTED]"))
            #expect(!(error.errorDescription ?? "").contains(secret))
        }

        let httpErrorTransport = MockHTTPTransport { _ in
            let body = "Unauthorized token \(secret) Authorization: Bearer \(secret)"
            return (Data(body.utf8), 401)
        }
        let httpErrorClient = MatomoAPIClient(transport: httpErrorTransport)

        do {
            _ = try await httpErrorClient.listSites(profile: profile, token: secret)
            Issue.record("Expected MatomoError.httpError")
        } catch let error as MatomoError {
            guard case .httpError(let statusCode, let message) = error else {
                Issue.record("Expected .httpError, got \(error)")
                return
            }
            #expect(statusCode == 401)
            #expect(!(message ?? "").contains(secret))
            #expect(!(error.errorDescription ?? "").contains(secret))
        }
    }

    @Test func testAutoDetectFallsBackFromPostBodyToHeaderButNeverToQuery() async throws {
        let baseURL = URL(string: "https://matomo.example.com/")!
        let token = "auto-token-xyz"
        let sitesPayload = #"[{"idsite":"1","name":"Alpenblog","main_url":"https://alpenblog.ch"}]"#

        // Case 1: postBody returns Matomo error, header succeeds -> resolves .header
        let fallbackTransport = MockHTTPTransport { request in
            if request.httpMethod == "POST" {
                let err = #"{"result":"error","message":"Please specify token_auth"}"#
                return (Data(err.utf8), 200)
            }
            if request.value(forHTTPHeaderField: "Authorization") == "Bearer \(token)" {
                return (Data(sitesPayload.utf8), 200)
            }
            return (Data(#"{"result":"error","message":"Unexpected query auth"}"#.utf8), 200)
        }
        let fallbackClient = MatomoAPIClient(transport: fallbackTransport)
        let result = try await fallbackClient.testConnection(
            baseURL: baseURL,
            token: token,
            selection: .auto,
            allowInsecureHTTP: false
        )
        #expect(result.resolvedAuthStyle == .header)
        #expect(result.sites.count == 1)
        #expect(result.sites.first?.name == "Alpenblog")

        let fallbackRequests = await fallbackTransport.recordedRequests()
        #expect(fallbackRequests.count == 2)
        #expect(fallbackRequests[0].httpMethod == "POST")
        #expect(fallbackRequests[1].httpMethod == "GET")
        #expect(fallbackRequests[1].value(forHTTPHeaderField: "Authorization") == "Bearer \(token)")

        // Case 2: both postBody and header fail -> throws without ever issuing .query
        let failTransport = MockHTTPTransport { request in
            if request.httpMethod == "POST" {
                return (Data(#"{"result":"error","message":"POST failed"}"#.utf8), 200)
            }
            return (Data("Forbidden".utf8), 403)
        }
        let failClient = MatomoAPIClient(transport: failTransport)

        do {
            _ = try await failClient.testConnection(
                baseURL: baseURL,
                token: token,
                selection: .auto,
                allowInsecureHTTP: false
            )
            Issue.record("Expected testConnection to fail when postBody and header both fail")
        } catch is MatomoError {
            // Expected
        }

        let failRequests = await failTransport.recordedRequests()
        #expect(failRequests.count == 2)
        #expect(failRequests.allSatisfy { queryDictionary(from: $0.url)["token_auth"] == nil })
    }

    /// Regression (audit 1.2): a header retry that "succeeds" with an empty site list must not
    /// turn a rejected token into a successful connection test.
    @Test func autoAuthEmptyListAfterHeaderFallbackFails() async throws {
        let transport = MockHTTPTransport { request in
            if request.httpMethod == "POST" {
                return (Data(#"{"result":"error","message":"bad token"}"#.utf8), 200)
            }
            return (Data("[]".utf8), 200)
        }
        let client = MatomoAPIClient(transport: transport)

        do {
            _ = try await client.testConnection(
                baseURL: URL(string: "https://matomo.example.com")!,
                token: "bad-token-value",
                selection: .auto,
                allowInsecureHTTP: false
            )
            Issue.record("Expected the connection test to fail")
        } catch let error as MatomoError {
            #expect(error == .apiError(message: "bad token"))
        }
        #expect(await transport.recordedRequests().count == 2)

        // A header retry that itself fails also reports the original POST error.
        let failingRetry = MockHTTPTransport { request in
            if request.httpMethod == "POST" {
                return (Data(#"{"result":"error","message":"bad token"}"#.utf8), 200)
            }
            return (Data("Forbidden".utf8), 403)
        }
        await #expect(throws: MatomoError.apiError(message: "bad token")) {
            _ = try await MatomoAPIClient(transport: failingRetry).testConnection(
                baseURL: URL(string: "https://matomo.example.com")!,
                token: "bad-token-value",
                selection: .auto,
                allowInsecureHTTP: false
            )
        }
    }

    @Test func redirectPolicyAllowsOnlySameOriginMethodPreserving() {
        let base = URL(string: "https://stats.example.com/matomo/index.php?module=API")!
        let cases: [(to: String, status: Int, method: String, follow: Bool)] = [
            ("https://stats.example.com/matomo/index.php", 307, "POST", true),
            ("https://stats.example.com/matomo/index.php", 308, "POST", true),
            ("https://stats.example.com:443/other/index.php", 301, "GET", true),
            ("https://STATS.example.com/x", 302, "GET", true),
            ("https://stats.example.com/x", 301, "POST", false), // POST would be replayed as GET
            ("https://stats.example.com/x", 302, "POST", false),
            ("https://stats.example.com/x", 303, "POST", false),
            ("http://stats.example.com/x", 307, "POST", false), // scheme downgrade
            ("https://evil.example.net/x", 307, "POST", false), // other host
            ("https://evil.example.net/x", 302, "GET", false),
            ("https://stats.example.com:8443/x", 308, "GET", false), // other port
        ]
        for testCase in cases {
            let result = RedirectGuard.shouldFollow(
                from: base,
                to: URL(string: testCase.to)!,
                status: testCase.status,
                method: testCase.method
            )
            #expect(result == testCase.follow, "\(testCase.method) \(testCase.status) → \(testCase.to)")
        }
        // http → http on the default port is the same origin.
        #expect(RedirectGuard.shouldFollow(
            from: URL(string: "http://nas.example.ts.net/index.php")!,
            to: URL(string: "http://nas.example.ts.net:80/matomo/index.php")!,
            status: 301,
            method: "GET"
        ))
    }

    @Test func matomoSessionIsEphemeralWithTimeouts() {
        let configuration = URLSessionTransport.matomoConfiguration(requestTimeout: 8, resourceTimeout: 15)
        #expect(configuration.urlCache == nil)
        #expect(configuration.requestCachePolicy == .reloadIgnoringLocalCacheData)
        #expect(configuration.httpCookieStorage == nil)
        #expect(configuration.httpShouldSetCookies == false)
        #expect(configuration.waitsForConnectivity == false)
        #expect(configuration.timeoutIntervalForRequest == 8)
        #expect(configuration.timeoutIntervalForResource == 15)

        let defaults = URLSessionTransport.matomoConfiguration()
        #expect(defaults.timeoutIntervalForRequest == 15)
        #expect(defaults.timeoutIntervalForResource == 30)
    }

    @Test func performMapsRedirectToUpdateURLMessage() async throws {
        let token = "redirect-secret-token"
        let transport = MockHTTPTransport(headers: ["Location": "https://new.example.org/matomo/index.php?token_auth=\(token)"]) { _ in
            (Data(), 302)
        }
        let client = MatomoAPIClient(transport: transport)
        do {
            _ = try await client.listSites(profile: makeProfile(), token: token)
            Issue.record("Expected a redirect error")
        } catch let error as MatomoError {
            guard case let .httpError(statusCode, message) = error else {
                Issue.record("Unexpected error \(error)")
                return
            }
            #expect(statusCode == 302)
            #expect(message == "The server redirected to new.example.org. Update the server URL.")
            #expect(error.errorDescription?.contains(token) == false)
        }

        // A relative Location resolves against the request URL.
        let relative = MockHTTPTransport(headers: ["Location": "/login"]) { _ in (Data(), 301) }
        await #expect(throws: MatomoError.httpError(
            statusCode: 301,
            message: "The server redirected to matomo.example.com. Update the server URL."
        )) {
            _ = try await MatomoAPIClient(transport: relative).listSites(profile: makeProfile(), token: token)
        }
    }

    @Test func testFetchSiteDashboardFallsBackToActionsWhenActionsGetFails() async throws {
        let profile = makeProfile()
        let token = "dash-token"
        let transport = MockHTTPTransport { request in
            let query = queryDictionary(from: request.url)
            switch query["method"] {
            case "VisitsSummary.get":
                if query["date"] == "last7" {
                    let json = #"{"2026-05-19":[],"2026-05-20":{"nb_visits":120},"2026-05-21":{"nb_visits":"155"}}"#
                    return (Data(json.utf8), 200)
                }
                let json = #"{"nb_visits":"1284","nb_uniq_visitors":980,"nb_actions":4901,"nb_actions_per_visit":3.8,"avg_time_on_site":222,"bounce_rate":"48%"}"#
                return (Data(json.utf8), 200)
            case "Actions.get":
                return (Data("Internal Server Error".utf8), 500)
            case "Actions.getPageUrls":
                return (Data(#"[{"label":"/","nb_hits":420}]"#.utf8), 200)
            case "Referrers.getWebsites":
                return (Data(#"[{"label":"news.ycombinator.com","nb_visits":95}]"#.utf8), 200)
            case "UserCountry.getCountry":
                return (Data(#"[{"label":"Switzerland","nb_visits":310,"code":"ch"}]"#.utf8), 200)
            default:
                return (Data("[]".utf8), 200)
            }
        }

        let client = MatomoAPIClient(transport: transport)
        let snapshot = try await client.fetchSiteDashboard(
            profile: profile,
            token: token,
            siteID: 7,
            preset: .today
        )

        #expect(snapshot.profileID == profile.id)
        #expect(snapshot.siteID == 7)
        #expect(snapshot.preset == .today)
        #expect(snapshot.summary.visits == 1284)
        #expect(snapshot.actionsSummary == nil)
        #expect(snapshot.effectivePageviews == ("Actions", 4901))
        #expect(snapshot.sparkline.map(\.visits) == [0, 120, 155])
        #expect(snapshot.topPages.map(\.label) == ["/"])
        #expect(snapshot.topReferrers.map(\.label) == ["news.ycombinator.com"])
        #expect(snapshot.topCountries.first?.code == "ch")
    }

    @Test func fetchSiteDashboardMarksFailedBreakdownsIncomplete() async throws {
        let profile = makeProfile()
        let transport = MockHTTPTransport { request in
            let query = queryDictionary(from: request.url)
            switch query["method"] {
            case "VisitsSummary.get":
                if query["date"] == "last7" {
                    return (Data(#"{"2026-05-20":{"nb_visits":120}}"#.utf8), 200)
                }
                return (Data(#"{"nb_visits":10,"nb_actions":30}"#.utf8), 200)
            case "Actions.get":
                return (Data(#"{"nb_pageviews":25}"#.utf8), 200)
            case "Actions.getPageUrls":
                return (Data(#"[{"label":"/","nb_hits":4}]"#.utf8), 200)
            case "Referrers.getWebsites", "UserCountry.getCountry":
                return (Data("Internal Server Error".utf8), 500)
            default:
                return (Data("[]".utf8), 200)
            }
        }

        let client = MatomoAPIClient(transport: transport)
        let snapshot = try await client.fetchSiteDashboard(profile: profile, token: "t", siteID: 3, preset: .today)

        #expect(snapshot.incompleteSections == [.referrers, .countries])
        #expect(snapshot.isIncomplete(.referrers))
        #expect(snapshot.isIncomplete(.countries))
        #expect(!snapshot.isIncomplete(.pages))
        #expect(!snapshot.isIncomplete(.actions))
        #expect(snapshot.topPages.map(\.label) == ["/"])
        #expect(snapshot.topReferrers.isEmpty)
        #expect(snapshot.topCountries.isEmpty)
    }

    @Test func fillingIncompleteSectionsKeepsCachedRows() {
        let profileID = UUID()
        let summary = VisitsSummary(visits: 10, actions: 30)
        let cached = SiteDashboardSnapshot(
            profileID: profileID, siteID: 3, preset: .today, summary: summary,
            actionsSummary: ActionsSummary(pageviews: 22),
            sparkline: [],
            topPages: [RankedRow(id: "/old", label: "/old", value: 1)],
            topReferrers: [RankedRow(id: "cached.example", label: "cached.example", value: 5)],
            topCountries: [RankedRow(id: "ch", label: "Switzerland", value: 7, code: "ch")],
            fetchedAt: Date(timeIntervalSince1970: 1)
        )
        let fresh = SiteDashboardSnapshot(
            profileID: profileID, siteID: 3, preset: .today, summary: summary,
            actionsSummary: nil,
            sparkline: [],
            topPages: [RankedRow(id: "/new", label: "/new", value: 2)],
            topReferrers: [],
            topCountries: [],
            fetchedAt: Date(timeIntervalSince1970: 2),
            incompleteSections: [.actions, .referrers]
        )

        let merged = fresh.fillingIncompleteSections(from: cached)
        #expect(merged.topPages.map(\.label) == ["/new"])
        #expect(merged.topReferrers.map(\.label) == ["cached.example"])
        #expect(merged.topCountries.isEmpty)
        #expect(merged.actionsSummary?.pageviews == 22)
        #expect(merged.incompleteSections == [.actions, .referrers])
        #expect(merged.fetchedAt == Date(timeIntervalSince1970: 2))

        let otherPreset = SiteDashboardSnapshot(
            profileID: profileID, siteID: 3, preset: .yesterday, summary: summary,
            actionsSummary: nil, sparkline: [],
            topPages: [], topReferrers: [RankedRow(id: "other", label: "other", value: 1)], topCountries: [],
            fetchedAt: Date(timeIntervalSince1970: 1)
        )
        #expect(fresh.fillingIncompleteSections(from: otherPreset) == fresh)
        #expect(fresh.fillingIncompleteSections(from: nil) == fresh)
    }

    @Test func testAllCoreEndpointsSendExpectedQueryParameters() async throws {
        let profile = makeProfile()
        let token = "core-token"
        let transport = MockHTTPTransport { request in
            let query = queryDictionary(from: request.url)
            switch query["method"] {
            case "MultiSites.getAll":
                let json = #"[{"idsite":"1","label":"Alpenblog","main_url":"https://alpenblog.ch","nb_visits":420,"previous_nb_visits":380,"nb_pageviews":1050,"nb_actions":1200}]"#
                return (Data(json.utf8), 200)
            case "Actions.getPageUrls":
                let json = #"[{"label":"/guide","nb_hits":91}]"#
                return (Data(json.utf8), 200)
            case "Referrers.getWebsites":
                let json = #"[{"label":"duckduckgo.com","nb_visits":44}]"#
                return (Data(json.utf8), 200)
            case "UserCountry.getCountry":
                let json = #"[{"label":"Switzerland","nb_visits":180,"code":"ch"}]"#
                return (Data(json.utf8), 200)
            default:
                return (Data("[]".utf8), 200)
            }
        }

        let client = MatomoAPIClient(transport: transport)

        let overview = try await client.topSitesOverview(profile: profile, token: token, period: .yesterday)
        #expect(overview.count == 1)
        #expect(overview[0].visits == 420)

        let pages = try await client.topPages(profile: profile, token: token, siteID: 3, period: "day", date: "today")
        #expect(pages.first?.value == 91)

        let referrers = try await client.topReferrers(profile: profile, token: token, siteID: 3, period: "range", date: "last7", limit: 25)
        #expect(referrers.first?.value == 44)

        let countries = try await client.topCountries(profile: profile, token: token, siteID: 3, period: "month", date: "today")
        #expect(countries.first?.value == 180)
        #expect(countries.first?.code == "ch")

        let requests = await transport.recordedRequests()
        #expect(requests.count == 4)

        let multiSitesQ = queryDictionary(from: requests[0].url)
        #expect(multiSitesQ["method"] == "MultiSites.getAll")
        #expect(multiSitesQ["enhanced"] == "1")
        #expect(multiSitesQ["period"] == "day")
        #expect(multiSitesQ["date"] == "yesterday")
        #expect(multiSitesQ["filter_sort_column"] == "nb_visits")
        #expect(multiSitesQ["filter_sort_order"] == "desc")
        #expect(multiSitesQ["filter_limit"] == "-1")

        let pagesQ = queryDictionary(from: requests[1].url)
        #expect(pagesQ["method"] == "Actions.getPageUrls")
        #expect(pagesQ["idSite"] == "3")
        #expect(pagesQ["period"] == "day")
        #expect(pagesQ["date"] == "today")
        #expect(pagesQ["flat"] == "1")
        #expect(pagesQ["filter_sort_column"] == "nb_hits")
        #expect(pagesQ["filter_sort_order"] == "desc")
        #expect(pagesQ["filter_limit"] == "50")

        let referrersQ = queryDictionary(from: requests[2].url)
        #expect(referrersQ["method"] == "Referrers.getWebsites")
        #expect(referrersQ["idSite"] == "3")
        #expect(referrersQ["period"] == "range")
        #expect(referrersQ["date"] == "last7")
        #expect(referrersQ["filter_sort_column"] == "nb_visits")
        #expect(referrersQ["filter_sort_order"] == "desc")
        #expect(referrersQ["filter_limit"] == "25")

        let countriesQ = queryDictionary(from: requests[3].url)
        #expect(countriesQ["method"] == "UserCountry.getCountry")
        #expect(countriesQ["idSite"] == "3")
        #expect(countriesQ["period"] == "month")
        #expect(countriesQ["date"] == "today")
        #expect(countriesQ["filter_sort_column"] == "nb_visits")
        #expect(countriesQ["filter_sort_order"] == "desc")
        #expect(countriesQ["filter_limit"] == "50")
    }

    @Test func testMissingCredentialsDecodingAndNetworkErrorsAreTypedAndRedacted() async throws {
        let profile = makeProfile()
        let secret = "net-secret-789"

        // Empty/whitespace token throws .missingCredentials before touching transport
        let neverCalledTransport = MockHTTPTransport { _ in
            Issue.record("Transport should not be called when token is missing")
            return (Data(), 200)
        }
        let missingClient = MatomoAPIClient(transport: neverCalledTransport)
        await #expect(throws: MatomoError.missingCredentials) {
            _ = try await missingClient.listSites(profile: profile, token: "   ")
        }
        let neverCalledRequests = await neverCalledTransport.recordedRequests()
        #expect(neverCalledRequests.isEmpty)

        // Malformed JSON throws .decodingError with secret redacted
        let badJSONTransport = MockHTTPTransport { _ in
            (Data("<html>\(secret)</html>".utf8), 200)
        }
        let badJSONClient = MatomoAPIClient(transport: badJSONTransport)
        do {
            _ = try await badJSONClient.listSites(profile: profile, token: secret)
            Issue.record("Expected decodingError")
        } catch let error as MatomoError {
            guard case .decodingError(let detail) = error else {
                Issue.record("Expected .decodingError, got \(error)")
                return
            }
            #expect(!detail.contains(secret))
            #expect(!(error.errorDescription ?? "").contains(secret))
            #expect(error.errorDescription == "The server's answer was not in the expected format. Check that the URL points to Matomo.")
            #expect(error.diagnosticDescription.hasPrefix("Failed to decode Matomo response: "))
            #expect(!error.diagnosticDescription.contains(secret))
        }

        // Underlying transport NSError mentioning token is wrapped as redacted .networkError
        let failingTransport = MockHTTPTransport { _ in
            throw NSError(
                domain: NSURLErrorDomain,
                code: NSURLErrorTimedOut,
                userInfo: [
                    NSLocalizedDescriptionKey: "Request failed for https://matomo.example.com/index.php?token_auth=\(secret)"
                ]
            )
        }
        let failingClient = MatomoAPIClient(transport: failingTransport)
        do {
            _ = try await failingClient.listSites(profile: profile, token: secret)
            Issue.record("Expected networkError")
        } catch let error as MatomoError {
            guard case .networkError(let detail) = error else {
                Issue.record("Expected .networkError, got \(error)")
                return
            }
            #expect(!detail.contains(secret))
            #expect(detail.contains("[REDACTED]"))
            #expect(!(error.errorDescription ?? "").contains(secret))
        }
    }

    @Test func testConnectionAutoSucceedsOnPostBodyDoesNotRetryNetworkErrorAndSupportsExplicitQuery() async throws {
        let baseURL = URL(string: "https://matomo.example.com/")!
        let token = "conn-tok"
        let sitesPayload = #"[{"idsite":"2","name":"Kestrel Docs","main_url":"https://kestrel-docs.dev"}]"#

        // Auto succeeds immediately with postBody -> single request
        let postSuccessTransport = MockHTTPTransport { request in
            #expect(request.httpMethod == "POST")
            return (Data(sitesPayload.utf8), 200)
        }
        let postResult = try await MatomoAPIClient(transport: postSuccessTransport).testConnection(
            baseURL: baseURL,
            token: token,
            selection: .auto,
            allowInsecureHTTP: false
        )
        #expect(postResult.resolvedAuthStyle == .postBody)
        #expect(postResult.sites.map(\.id) == [2])
        #expect(await postSuccessTransport.recordedRequests().count == 1)

        // Auto stops immediately on network error (does not fall back to header)
        let networkFailTransport = MockHTTPTransport { _ in
            throw URLError(.cannotConnectToHost)
        }
        do {
            _ = try await MatomoAPIClient(transport: networkFailTransport).testConnection(
                baseURL: baseURL,
                token: token,
                selection: .auto,
                allowInsecureHTTP: false
            )
            Issue.record("Expected networkError")
        } catch let error as MatomoError {
            guard case .networkError = error else {
                Issue.record("Expected .networkError, got \(error)")
                return
            }
        }
        #expect(await networkFailTransport.recordedRequests().count == 1)

        // Explicit .query selection uses GET + token_auth query parameter
        let queryTransport = MockHTTPTransport { _ in
            (Data(sitesPayload.utf8), 200)
        }
        let queryResult = try await MatomoAPIClient(transport: queryTransport).testConnection(
            baseURL: baseURL,
            token: token,
            selection: .query,
            allowInsecureHTTP: false
        )
        #expect(queryResult.resolvedAuthStyle == .query)
        let queryRequests = await queryTransport.recordedRequests()
        #expect(queryRequests.count == 1)
        #expect(queryRequests[0].httpMethod == "GET")
        #expect(queryDictionary(from: queryRequests[0].url)["token_auth"] == token)
    }

    @Test func testFetchSiteDashboardUsesActionsPageviewsYearPresetAndPropagatesSummaryFailure() async throws {
        let profile = makeProfile()
        let token = "year-tok"

        let successTransport = MockHTTPTransport { request in
            let query = queryDictionary(from: request.url)
            switch query["method"] {
            case "VisitsSummary.get":
                if query["period"] == "month" && query["date"] == "last12" {
                    return (Data(#"{"2026-01":{"nb_visits":500},"2026-02":{"nb_visits":620}}"#.utf8), 200)
                }
                return (Data(#"{"nb_visits":1120,"nb_actions":4200}"#.utf8), 200)
            case "Actions.get":
                return (Data(#"{"nb_pageviews":3100,"nb_uniq_pageviews":2400}"#.utf8), 200)
            case "Actions.getPageUrls":
                return (Data("[]".utf8), 500) // partial breakdown failure degrades to []
            case "Referrers.getWebsites":
                return (Data(#"[{"label":"github.com","nb_visits":88}]"#.utf8), 200)
            case "UserCountry.getCountry":
                return (Data(#"{"result":"error","message":"geo disabled"}"#.utf8), 200) // partial error degrades to []
            default:
                return (Data("[]".utf8), 200)
            }
        }

        let snapshot = try await MatomoAPIClient(transport: successTransport).fetchSiteDashboard(
            profile: profile,
            token: token,
            siteID: 9,
            preset: .year
        )
        #expect(snapshot.effectivePageviews == ("Pageviews", 3100))
        #expect(snapshot.actionsSummary?.uniquePageviews == 2400)
        #expect(snapshot.sparkline.map(\.dateKey) == ["2026-01", "2026-02"])
        #expect(snapshot.topPages.isEmpty)
        #expect(snapshot.topReferrers.map(\.label) == ["github.com"])
        #expect(snapshot.topCountries.isEmpty)

        let requests = await successTransport.recordedRequests()
        // The comparison with the previous year (`date=last2`) runs concurrently, so the order is not fixed.
        let yearDates = requests.map { queryDictionary(from: $0.url) }
            .filter { $0["method"] == "VisitsSummary.get" && $0["period"] == "year" }
            .map { $0["date"] }
        let sparklineReq = requests.first {
            let q = queryDictionary(from: $0.url)
            return q["method"] == "VisitsSummary.get" && q["period"] == "month"
        }
        #expect(yearDates.contains("today"))
        #expect(queryDictionary(from: sparklineReq?.url)["date"] == "last12")

        // When required VisitsSummary.get fails, fetchSiteDashboard throws
        let requiredFailureTransport = MockHTTPTransport { request in
            let query = queryDictionary(from: request.url)
            if query["method"] == "VisitsSummary.get" && query["period"] == "day" {
                return (Data(#"{"result":"error","message":"Access denied"}"#.utf8), 200)
            }
            return (Data("[]".utf8), 200)
        }
        do {
            _ = try await MatomoAPIClient(transport: requiredFailureTransport).fetchSiteDashboard(
                profile: profile,
                token: token,
                siteID: 9,
                preset: .today
            )
            Issue.record("Expected fetchSiteDashboard to throw when VisitsSummary.get fails")
        } catch let error as MatomoError {
            #expect(error == .apiError(message: "Access denied"))
        }
    }

    @Test func testURLSessionTransportExecutesViaURLSessionAndRejectsNonHTTPResponses() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StatelessStubURLProtocol.self]
        let session = URLSession(configuration: config)
        let transport = URLSessionTransport(session: session)
        let client = MatomoAPIClient(transport: transport)

        let sites = try await client.listSites(
            profile: makeProfile(baseURL: URL(string: "https://stub.example/matomo/")!),
            token: "stub-token"
        )
        #expect(sites.map(\.name) == ["StubSite"])

        let nonHTTPRequest = URLRequest(url: URL(string: "https://nonhttp.example/index.php")!)
        do {
            _ = try await transport.data(for: nonHTTPRequest)
            Issue.record("Expected networkError for non-HTTPURLResponse")
        } catch let error as MatomoError {
            guard case .networkError = error else {
                Issue.record("Expected .networkError, got \(error)")
                return
            }
        }
    }

    @Test func testTopSitesOverviewRollingRangeFetchesPriorWindowAndDegradesGracefully() async throws {
        let profile = ServerProfile(
            id: UUID(),
            name: "Rolling",
            baseURL: URL(string: "https://stats.example.com")!,
            authStyle: .postBody,
            allowInsecureHTTP: false,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000)
        )

        // 1. Current window and doubled window succeed: the prior window is doubled − current for items
        //    with previous_nb_visits == 0; a non-zero previous_nb_visits from Matomo is kept.
        let transport = MockHTTPTransport { request in
            let q = queryDictionary(from: request.url)
            #expect(q["method"] == "MultiSites.getAll")
            if q["period"] == "range" && q["date"] == "last7" {
                let json = """
                [
                  {"idsite":"1","label":"Zero Prior","main_url":"https://a.example.com","nb_visits":700,"previous_nb_visits":0,"nb_pageviews":1400,"nb_actions":1500},
                  {"idsite":"2","label":"Has Prior","main_url":"https://b.example.com","nb_visits":300,"previous_nb_visits":250,"nb_pageviews":600,"nb_actions":650},
                  {"idsite":"3","label":"Odd Doubled","main_url":"https://c.example.com","nb_visits":90,"previous_nb_visits":0,"nb_pageviews":100,"nb_actions":110}
                ]
                """
                return (Data(json.utf8), 200)
            }
            if q["period"] == "range" && q["date"] == "last14" {
                let json = """
                [
                  {"idsite":"1","label":"Zero Prior","main_url":"https://a.example.com","nb_visits":1250,"nb_pageviews":2500,"nb_actions":2650},
                  {"idsite":"2","label":"Has Prior","main_url":"https://b.example.com","nb_visits":400,"nb_pageviews":800,"nb_actions":870},
                  {"idsite":"3","label":"Odd Doubled","main_url":"https://c.example.com","nb_visits":80,"nb_pageviews":90,"nb_actions":95}
                ]
                """
                return (Data(json.utf8), 200)
            }
            Issue.record("Unexpected query: \(q)")
            return (Data("[]".utf8), 400)
        }

        let client = MatomoAPIClient(transport: transport)
        let merged = try await client.topSitesOverview(profile: profile, token: "tok", period: .last7)
        #expect(merged.count == 3)
        #expect(merged[0].previousVisits == 550)
        #expect(merged[1].previousVisits == 250)
        #expect(merged[2].previousVisits == 0)
        // Fewer visits in 14 days than in the last 7 of them: the two answers don't fit together.
        #expect(merged.map(\.reportsPreviousVisits) == [true, true, false])

        let requests = await transport.recordedRequests()
        #expect(requests.count == 2)
        let dates = requests.compactMap { queryDictionary(from: $0.url)["date"] }
        #expect(Set(dates) == ["last7", "last14"])
        for request in requests {
            let url = request.url?.absoluteString ?? ""
            #expect(url.range(of: #"\d{4}-\d{2}-\d{2}"#, options: .regularExpression) == nil)
        }

        // 2. last30 asks for last60.
        let thirtyTransport = MockHTTPTransport { request in
            let q = queryDictionary(from: request.url)
            if q["date"] == "last30" {
                return (Data(#"[{"idsite":"1","label":"A","main_url":"https://a.example.com","nb_visits":3000,"previous_nb_visits":0}]"#.utf8), 200)
            }
            if q["date"] == "last60" {
                return (Data(#"[{"idsite":"1","label":"A","main_url":"https://a.example.com","nb_visits":5000}]"#.utf8), 200)
            }
            Issue.record("Unexpected query: \(q)")
            return (Data("[]".utf8), 400)
        }
        let thirty = try await MatomoAPIClient(transport: thirtyTransport)
            .topSitesOverview(profile: profile, token: "tok", period: .last30)
        #expect(thirty.first?.previousVisits == 2000)

        // 3. Doubled window fails: current overview still succeeds without throwing.
        let degradedTransport = MockHTTPTransport { request in
            let q = queryDictionary(from: request.url)
            if q["date"] == "last7" {
                let json = #"[{"idsite":"1","label":"Only Current","main_url":"https://a.example.com","nb_visits":700,"previous_nb_visits":0,"nb_pageviews":1400,"nb_actions":1500}]"#
                return (Data(json.utf8), 200)
            }
            throw URLError(.timedOut)
        }
        let degradedClient = MatomoAPIClient(transport: degradedTransport)
        let degraded = try await degradedClient.topSitesOverview(profile: profile, token: "tok", period: .last7)
        #expect(degraded.count == 1)
        #expect(degraded[0].visits == 700)
        #expect(degraded[0].previousVisits == 0)
        #expect(!degraded[0].reportsPreviousVisits)
    }

    @Test func dashboardLast7ComparisonUsesDoubledRange() async throws {
        let profile = makeProfile()
        let transport = MockHTTPTransport { request in
            let q = queryDictionary(from: request.url)
            switch (q["method"], q["period"], q["date"]) {
            case ("VisitsSummary.get", "range", "last7"):
                return (Data(#"{"nb_visits":420,"nb_actions":980,"nb_pageviews":800,"nb_uniq_visitors":300}"#.utf8), 200)
            case ("VisitsSummary.get", "range", "last14"):
                return (Data(#"{"nb_visits":800,"nb_actions":1700,"nb_pageviews":1500,"nb_uniq_visitors":500}"#.utf8), 200)
            case ("VisitsSummary.get", "day", "last7"):
                return (Data(#"{"2026-12-19":{"nb_visits":60},"2026-12-20":{"nb_visits":75}}"#.utf8), 200)
            default:
                return (Data("[]".utf8), 200)
            }
        }

        let client = MatomoAPIClient(transport: transport)
        let snapshot = try await client.fetchSiteDashboard(profile: profile, token: "t", siteID: 3, preset: .last7)
        let previous = try #require(snapshot.previousSummary)
        #expect(previous.visits == 380)
        #expect(previous.actions == 720)
        #expect(previous.pageviews == 700)
        #expect(previous.uniqueVisitors == nil)

        let requests = await transport.recordedRequests()
        let dates = requests.compactMap { queryDictionary(from: $0.url)["date"] }
        #expect(dates.contains("last14"))
        // Only the hours of the day the window before ended on name a date.
        for request in requests where queryDictionary(from: request.url)["method"] != "VisitTime.getVisitInformationPerServerTime" {
            let url = request.url?.absoluteString ?? ""
            #expect(url.range(of: #"\d{4}-\d{2}-\d{2}"#, options: .regularExpression) == nil)
        }

        // Today reads the day before from the sparkline; month has no comparison yet; no doubled request for either.
        let today = try await client.fetchSiteDashboard(profile: profile, token: "t", siteID: 3, preset: .today)
        #expect(today.previousSummary?.visits == 60)
        let month = try await client.fetchSiteDashboard(profile: profile, token: "t", siteID: 3, preset: .month)
        #expect(month.previousSummary == nil)
        let allDates = await transport.recordedRequests().compactMap { queryDictionary(from: $0.url)["date"] }
        #expect(allDates.filter { $0 == "last14" }.count == 1)
    }

    // MARK: - Live.getCounters (fixtures follow the documented response shape)

    @Test func liveCountersDecodeStringAndNumberValues() throws {
        // Matomo 4.x answers with strings.
        let matomo4 = #"[{"visits":"14","actions":"37","visitors":"12","visitsConverted":"0"}]"#
        let counters4 = try JSONDecoder().decode([LiveCounters].self, from: Data(matomo4.utf8))
        #expect(counters4.first == LiveCounters(visits: 14, actions: 37, visitors: 12))

        // Numbers, a missing field and an empty list are all tolerated.
        let numbers = #"[{"visits":3,"actions":5}]"#
        let counters = try JSONDecoder().decode([LiveCounters].self, from: Data(numbers.utf8))
        #expect(counters.first == LiveCounters(visits: 3, actions: 5, visitors: nil))
        #expect(try JSONDecoder().decode([LiveCounters].self, from: Data("[]".utf8)).isEmpty)
    }

    // MARK: - Matomo 6

    @Test func matomo6ErrorStatusCarriesServerMessage() async throws {
        let client = MatomoAPIClient(transport: MockHTTPTransport { _ in
            (Data(#"{"result":"error","message":"The website 99 does not exist"}"#.utf8), 400)
        })
        await #expect(throws: MatomoError.httpError(statusCode: 400, message: "The website 99 does not exist")) {
            _ = try await client.visitsSummary(profile: makeProfile(), token: "tok", siteID: 99, period: "day", date: "today")
        }
    }

    @Test func rankedRowIgnoresPercentOfTotalColumns() throws {
        let json = #"[{"label":"Home","nb_visits":10,"nb_visits_percent_of_total":"12.5%","nb_hits_percent_of_total":"3%"}]"#
        let rows = try JSONDecoder().decode([RankedRow].self, from: Data(json.utf8))
        #expect(rows.first?.value == 10)
        #expect(rows.first?.label == "Home")
    }

    @Test func othersSummaryRowDecodesWithoutBreakingTheList() throws {
        let json = """
        [{"label":"Home","nb_visits":10},
         {"label":"Others","nb_visits":"4","nb_visits_percent_of_total":"22%","issummaryrow":true},
         {"label":-1,"nb_visits":null},
         {"label":"Others","nb_visits":2}]
        """
        let rows = try JSONDecoder().decode([RankedRow].self, from: Data(json.utf8))
        #expect(rows.count == 4)
        #expect(rows[1].value == 4)
        #expect(rows[2].value == 0)
        // A real "Others" row next to Matomo's summary row must not share an id inside a list.
        #expect(Set(RankedRow.withUniqueIDs(rows).map(\.id)).count == 4)
    }

    @Test func expiredTokenIsNotReportedAsUnavailable() async throws {
        let client = MatomoAPIClient(transport: MockHTTPTransport { _ in
            (Data(#"{"result":"error","message":"Invalid token_auth: token has expired"}"#.utf8), 403)
        })
        do {
            _ = try await client.visitsSummary(profile: makeProfile(), token: "expired-token-12345", siteID: 1, period: "day", date: "today")
            Issue.record("expected an error")
        } catch let error as MatomoError {
            #expect(error.isAuthenticationFailure)
            #expect(!BreakdownCatalog.isUnavailable(error))
        }
        #expect(MatomoError.httpError(statusCode: 401, message: nil).isAuthenticationFailure)
        #expect(MatomoError.apiError(message: "Authentication failed").isAuthenticationFailure)
        #expect(!MatomoError.httpError(statusCode: 403, message: "You can't access this resource").isAuthenticationFailure)
        #expect(!MatomoError.httpError(statusCode: 403, message: nil).isAuthenticationFailure)
        #expect(!MatomoError.networkError(detail: "token_auth").isAuthenticationFailure)
    }

    @Test func matomoBadTokenMessageIsAnAuthenticationFailure() {
        let bad = "Unable to authenticate with the provided token. It is either invalid, expired or is required to be sent as a POST parameter."
        let asAPIError = MatomoError.apiError(message: bad)
        let as403 = MatomoError.httpError(statusCode: 403, message: bad)
        #expect(asAPIError.isAuthenticationFailure)
        #expect(as403.isAuthenticationFailure)
        #expect(!BreakdownCatalog.isUnavailable(asAPIError))
        #expect(!BreakdownCatalog.isUnavailable(as403))

        let permission = "You can't access this resource as it requires 'view' access for the website id = 1."
        #expect(BreakdownCatalog.isUnavailable(MatomoError.apiError(message: permission)))
        #expect(BreakdownCatalog.isUnavailable(MatomoError.httpError(statusCode: 403, message: permission)))
        #expect(!MatomoError.apiError(message: permission).isAuthenticationFailure)
    }

    /// Matomo's brute-force protection answers every request like this, even with the right token.
    @Test func tooManyFailedLoginsIsAnAuthenticationFailure() async throws {
        for text in [
            "Too many failed logins. Please wait and try logging in again later.",
            "You are currently not allowed to log in because you had too many failed logins, try again later.",
            "Aufgrund zu vieler fehlgeschlagener Anmeldungen sind Sie aktuell nicht berechtigt sich anzumelden.",
        ] {
            for status in [200, 403] {
                let client = MatomoAPIClient(transport: MockHTTPTransport { _ in
                    (Data(#"{"result":"error","message":"\#(text)"}"#.utf8), status)
                })
                let error = await #expect(throws: MatomoError.self) {
                    try await client.goals(profile: makeProfile(), token: "tok", siteID: 1)
                }
                #expect(error?.isAuthenticationFailure == true, "\(status): \(text)")
                #expect(!BreakdownCatalog.isUnavailable(try #require(error)), "\(status): \(text)")
            }
        }
    }

    /// A proxy or plugin can refuse one report with 401; only a 401 about the token, or one that says
    /// nothing, stops the others.
    @Test func a401OnOneOptionalReportStopsTheLoadOnlyWhenItIsAboutTheToken() async throws {
        func load(_ body: String) async throws -> SiteDashboardSnapshot {
            let transport = MockHTTPTransport { request in
                queryDictionary(from: request.url)["method"] == "Actions.get" ? (Data(body.utf8), 401) : (Data("[]".utf8), 200)
            }
            return try await MatomoAPIClient(transport: transport)
                .fetchSiteDashboard(profile: makeProfile(), token: "secret-12345", siteID: 1, range: .preset(.last7))
        }
        let partial = try await load(#"{"result":"error","message":"This report needs another plan."}"#)
        #expect(partial.incompleteSections == [.actions])
        for body in ["", " \n", #"{"result":"error","message":"Invalid token_auth"}"#] {
            let error = await #expect(throws: MatomoError.self) { try await load(body) }
            #expect(error?.isAuthenticationFailure == true, "\(body)")
        }
    }

    /// One refused token is enough to know: the other requests of the dashboard are given up.
    @Test func aRefusedTokenEndsTheWholeDashboardLoad() async throws {
        /// The other requests, which would take half a minute.
        actor Others {
            private(set) var started = 0
            private(set) var finished = 0
            func start() { started += 1 }
            func finish() { finished += 1 }
        }
        struct Transport: HTTPTransport {
            let others: Others

            func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                let isRefused = queryDictionary(from: request.url)["method"] == "Actions.get"
                if isRefused {
                    // Not before another one is on its way.
                    for _ in 0..<1000 where await others.started == 0 { try await Task.sleep(for: .milliseconds(10)) }
                } else {
                    await others.start()
                    // Throws when it is cancelled.
                    try await Task.sleep(for: .seconds(30))
                    await others.finish()
                }
                let body = isRefused ? #"{"result":"error","message":"Unable to authenticate with the provided token."}"# : "[]"
                return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }
        let others = Others()
        let error = await #expect(throws: MatomoError.self) {
            try await MatomoAPIClient(transport: Transport(others: others))
                .fetchSiteDashboard(profile: makeProfile(), token: "tok", siteID: 1, range: .preset(.last7))
        }
        #expect(error?.isAuthenticationFailure == true)
        #expect(await others.started > 0)
        #expect(await others.finished == 0, "the others are cancelled, not waited for")
    }

    @Test func unknownMethodStaysUnavailable() async throws {
        let client = MatomoAPIClient(transport: MockHTTPTransport { _ in
            (Data(#"{"result":"error","message":"The method 'Foo.bar' does not exist or is not available in the module 'Foo'."}"#.utf8), 400)
        })
        do {
            _ = try await client.visitsSummary(profile: makeProfile(), token: "tok", siteID: 1, period: "day", date: "today")
            Issue.record("expected an error")
        } catch let error as MatomoError {
            #expect(BreakdownCatalog.isUnavailable(error))
            #expect(!error.isAuthenticationFailure)
        }
    }

    @Test func autoAuthFallsBackOn403AndKeepsFirstError() async throws {
        let transport = MockHTTPTransport { request in
            if request.httpMethod == "POST" {
                return (Data(#"{"result":"error","message":"first failure"}"#.utf8), 403)
            }
            return (Data(#"{"result":"error","message":"second failure"}"#.utf8), 403)
        }
        await #expect(throws: MatomoError.httpError(statusCode: 403, message: "first failure")) {
            _ = try await MatomoAPIClient(transport: transport).testConnection(
                baseURL: URL(string: "https://matomo.example.com")!,
                token: "tok-value-1", selection: .auto, allowInsecureHTTP: false
            )
        }
        #expect(await transport.recordedRequests().count == 2)
    }

    @Test func liveCountersRequestsTheLastThirtyMinutes() async throws {
        let transport = MockHTTPTransport { _ in
            (Data(#"[{"visits":"2","actions":"4","visitors":"2"}]"#.utf8), 200)
        }
        let client = MatomoAPIClient(transport: transport)
        let counters = try await client.liveCounters(profile: makeProfile(), token: "tok", siteID: 7)
        #expect(counters == LiveCounters(visits: 2, actions: 4, visitors: 2))

        let request = try #require(await transport.recordedRequests().first)
        let sent = (request.url?.absoluteString ?? "") + "&" + (request.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? "")
        #expect(sent.contains("method=Live.getCounters"))
        #expect(sent.contains("idSite=7"))
        #expect(sent.contains("lastMinutes=30"))

        // An empty answer means nobody is on the site.
        let empty = MatomoAPIClient(transport: MockHTTPTransport { _ in (Data("[]".utf8), 200) })
        #expect(try await empty.liveCounters(profile: makeProfile(), token: "tok", siteID: 7) == LiveCounters(visits: 0, actions: 0, visitors: 0))

        // A disabled Live plugin answers with Matomo's error envelope.
        let disabled = MatomoAPIClient(transport: MockHTTPTransport { _ in
            (Data(#"{"result":"error","message":"The plugin Live is not enabled."}"#.utf8), 200)
        })
        await #expect(throws: MatomoError.self) {
            try await disabled.liveCounters(profile: makeProfile(), token: "tok", siteID: 7)
        }
    }

}

private final class StatelessStubURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }

        if url.host == "nonhttp.example" {
            let response = URLResponse(
                url: url,
                mimeType: "text/plain",
                expectedContentLength: 0,
                textEncodingName: nil
            )
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data())
            client?.urlProtocolDidFinishLoading(self)
            return
        }

        let response = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        let body = Data(#"[{"idsite":"1","name":"StubSite","main_url":"https://stub.example"}]"#.utf8)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
