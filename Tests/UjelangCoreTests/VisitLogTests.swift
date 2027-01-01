import Foundation
import Testing
@testable import UjelangCore

@Suite("Visitor log")
struct VisitLogTests {
    static let address = "203.0.113.7"
    static let visitorID = "a1b2c3d4e5f60718"
    static let userID = "anna"

    static let identified = #"""
    [{"idVisit":"41","visitIp":"203.0.113.7","visitorId":"a1b2c3d4e5f60718","userId":"anna",
      "lastActionTimestamp":1800000000,"visitDuration":"125","actions":"2","visitorType":"returning",
      "country":"Switzerland","countryCode":"ch","city":"Bern","referrerTypeName":"Search Engines","referrerName":"Google",
      "deviceType":"Smartphone","browserName":"Safari","operatingSystemName":"iOS","goalConversions":"1",
      "customVariables":{"1":{"customVariableName1":"secret"}},
      "actionDetails":[
        {"type":"action","title":"Account of anna","url":"https://example.com/u/anna","timestamp":"1799999900"},
        {"type":"goal","title":"Signup","url":null,"timestamp":1800000000}]}]
    """#

    private func page(_ json: String) throws -> VisitLogPage {
        try JSONDecoder().decode(VisitLogPage.self, from: Data(json.utf8))
    }

    /// Matomo sends action times shifted by the website's UTC offset; the visit's own times are right.
    @Test func actionTimesAreBroughtBackIntoTheVisit() throws {
        func visit(first: Int?, last: Int, steps: [Int?]) throws -> [Date?] {
            let details = steps.map { #"{"type":"action","url":"https://example.com/","timestamp":\#($0.map(String.init) ?? "null")}"# }
            let firstField = first.map { #""firstActionTimestamp":\#($0),"# } ?? ""
            let json = #"[{"idVisit":1,\#(firstField)"lastActionTimestamp":\#(last),"actionDetails":[\#(details.joined(separator: ","))]}]"#
            return try #require(try page(json).entries.first).steps.map(\.at)
        }
        func dates(_ seconds: [Int?]) -> [Date?] { seconds.map { $0.map { Date(timeIntervalSince1970: TimeInterval($0)) } } }
        let start = 1_800_000_000

        // Zurich in winter: one hour ahead. New York: five behind.
        #expect(try visit(first: start, last: start + 300, steps: [start + 3600, start + 3700, start + 3900]) == dates([start, start + 100, start + 300]))
        #expect(try visit(first: start, last: start + 300, steps: [start - 18000, start - 17700]) == dates([start, start + 300]))
        // Kathmandu, 5:45 ahead, and a first action a few seconds after the visit began.
        #expect(try visit(first: start, last: start + 60, steps: [start + 20700 + 4, start + 20760]) == dates([start + 4, start + 60]))
        // A server that sends real times is left alone.
        #expect(try visit(first: start, last: start + 300, steps: [start, nil, start + 300]) == dates([start, nil, start + 300]))
        // Matomo cuts a long list at its end: the first action still tells the offset.
        #expect(try visit(first: start, last: start + 5000, steps: [start + 3600, start + 3600 + 900]) == dates([start, start + 900]))
        // No start of the visit: the last action tells it, too.
        #expect(try visit(first: nil, last: start + 300, steps: [start + 7200, start + 7500]) == dates([start, start + 300]))
        // More than any time zone is off: no times instead of wrong ones.
        #expect(try visit(first: start, last: start + 300, steps: [start + 90000, start + 90300]) == [nil, nil])
        #expect(try visit(first: start, last: start + 300, steps: [nil]) == [nil])
    }

    @Test func visitLogDecodesStringNumbersAndMissingFields() throws {
        let full = try #require(try page(Self.identified).entries.first)
        #expect(full.id == "41")
        #expect(full.lastActionAt == Date(timeIntervalSince1970: 1_800_000_000))
        #expect(full.durationSeconds == 125)
        #expect(full.actionCount == 2)
        #expect(full.countryCode == "ch")
        #expect(full.city == "Bern")
        #expect(full.referrerName == "Google")
        #expect(full.osName == "iOS")
        #expect(full.isReturning)
        #expect(full.goalConversions == 1)
        #expect(full.steps.map(\.kind) == [.page, .goal])
        #expect(full.steps.first?.at == Date(timeIntervalSince1970: 1_799_999_900))

        let bare = try #require(try page(#"[{"idVisit":7,"lastActionTimestamp":"1800000000","actionDetails":[]}]"#).entries.first)
        #expect(bare.id == "7")
        #expect(bare.durationSeconds == nil)
        #expect(bare.actionCount == 0)
        #expect(bare.country == nil)
        #expect(!bare.isReturning)
        #expect(bare.steps.isEmpty)

        #expect(try page("[]").entries.isEmpty)
        #expect(try page("{}").entries.isEmpty)
    }

    @Test func oneBrokenVisitDoesNotLoseThePage() throws {
        let mixed = try page(#"""
        [{"idVisit":1,"lastActionTimestamp":1800000000,"actionDetails":{"0":{"type":"event"},"1":"broken"}},
         {"lastActionTimestamp":1800000000},null,"text",
         {"idVisit":2,"lastActionTimestamp":[],"city":{"a":1}},
         {"idVisit":3,"lastActionTimestamp":1799999000,"actions":{},"visitDuration":null,"actionDetails":"none"}]
        """#)
        #expect(mixed.entries.map(\.id) == ["1", "3"])
        #expect(mixed.entries.first?.steps.map(\.kind) == [.event])
        #expect(mixed.serverCount == 6, "paging counts what the server sent")
        // Nothing readable at all is a format problem, not an empty log.
        #expect(throws: DecodingError.self) { try page(#"[{"foo":1}]"#) }
        #expect(throws: DecodingError.self) { try page(#""text""#) }
    }

    @Test func visitLogStepKindsMapKnownTypesAndFallBackToOther() throws {
        let types = ["action", "outlink", "download", "event", "search", "goal", "ecommerceOrder", "ecommerceAbandonedCart", ""]
        let steps = types.map { #"{"type":"\#($0)"}"# }.joined(separator: ",")
        let entry = try #require(try page(
            #"[{"idVisit":1,"lastActionTimestamp":1800000000,"actionDetails":[\#(steps),{"title":"no type"}]}]"#
        ).entries.first)
        #expect(entry.steps.map(\.kind) == [
            .page, .outlink, .download, .event, .search, .goal, .ecommerceOrder, .other, .other, .other,
        ])
    }

    @Test func visitLogDecodesAddressAndIdentifiersWhenSent() throws {
        let entry = try #require(try page(Self.identified).entries.first)
        #expect(entry.ipAddress == Self.address)
        #expect(entry.visitorID == Self.visitorID)
        #expect(entry.userID == Self.userID)
        let anonymised = try page(#"[{"idVisit":1,"lastActionTimestamp":1,"visitIp":"203.0.0.0","userId":4711}]"#).entries.first
        #expect(anonymised?.ipAddress == "203.0.0.0", "shown as sent")
        #expect(anonymised?.userID == "4711")
    }

    @Test func visitLogTreatsEmptyOrMissingIdentifiersAsNil() throws {
        let entries = try page(#"""
        [{"idVisit":1,"lastActionTimestamp":1800000000,"visitIp":"","visitorId":"  ","userId":null},
         {"idVisit":2,"lastActionTimestamp":1800000000},
         {"idVisit":3,"lastActionTimestamp":1800000000,"visitIp":false,"visitorId":false,"userId":false},
         {"idVisit":4,"lastActionTimestamp":1800000000,"visitIp":[],"visitorId":{},"userId":[]}]
        """#).entries
        #expect(entries.count == 4)
        for entry in entries {
            #expect(entry.ipAddress == nil)
            #expect(entry.visitorID == nil)
            #expect(entry.userID == nil)
        }
    }

    @Test func visitLogDescriptionRedactsIdentifiers() throws {
        let decoded = try page(Self.identified)
        let entry = try #require(decoded.entries.first)
        let filter = try #require(VisitLogFilter(visitorID: Self.visitorID))
        var dumped = ""
        dump(entry, to: &dumped)
        dump(decoded, to: &dumped)
        dump(filter, to: &dumped)
        let texts = [
            String(describing: entry), String(reflecting: entry), String(describing: decoded.entries),
            String(reflecting: decoded), "\(entry.steps)", String(reflecting: entry.steps), "\(filter)",
            String(reflecting: filter), dumped,
        ]
        for text in texts {
            for value in [Self.address, Self.visitorID, Self.userID] {
                #expect(!text.contains(value), "\(text)")
            }
        }
        #expect(String(describing: entry).components(separatedBy: "<redacted>").count == 4)
        #expect(!((entry as Any) is any Encodable))
    }

    @Test func visitLogSendsLimitOffsetAndSegment() async throws {
        let transport = MockHTTPTransport { _ in (Data(Self.identified.utf8), 200) }
        let client = MatomoAPIClient(transport: transport)
        let visits = try await client.visitLogPage(
            profile: makeProfile(), token: "0123secret-tok", siteID: 7, period: "range", date: "last7",
            segment: "countryCode==ch,countryCode==de;visitorId==\(Self.visitorID)", limit: 10, offset: 20
        )
        #expect(visits.entries.map(\.id) == ["41"])
        _ = try await client.visitLogPage(profile: makeProfile(), token: "0123secret-tok", siteID: 7, period: "day", date: "today")

        let requests = await transport.recordedRequests()
        let first = queryDictionary(from: requests[0].url)
        #expect(first["method"] == "Live.getLastVisitsDetails")
        #expect(first["idSite"] == "7")
        #expect(first["period"] == "range")
        #expect(first["date"] == "last7")
        #expect(first["filter_limit"] == "10")
        #expect(first["filter_offset"] == "20")
        #expect(first["doNotFetchActions"] == "0")
        #expect(first["segment"] == "countryCode==ch,countryCode==de;visitorId==\(Self.visitorID)")
        let second = queryDictionary(from: requests[1].url)
        #expect(second["filter_limit"] == "25")
        #expect(second["filter_offset"] == "0")
        #expect(second["segment"] == nil)
    }

    @Test func visitorFilterCombinesWithDashboardSegment() throws {
        let filter = try #require(VisitLogFilter(visitorID: Self.visitorID))
        #expect(filter.segment(combinedWith: nil) == "visitorId==\(Self.visitorID)")
        #expect(filter.segment(combinedWith: "") == "visitorId==\(Self.visitorID)")
        #expect(filter.segment(combinedWith: "countryCode==ch,countryCode==de;deviceType==smartphone")
            == "countryCode==ch,countryCode==de;deviceType==smartphone;visitorId==\(Self.visitorID)")
        for bad in ["", "anna", "a1b2", "a1b2c3d4e5f60718;userId==x", "a1b2c3d4e5f6071g", "a1b2c3d4e5f607189", "ａ1b2c3d4e5f60718"] {
            #expect(VisitLogFilter(visitorID: bad) == nil, "\(bad)")
        }
    }

    // MARK: - Errors never carry visitor data

    @Test func visitLogErrorsNeverCarryVisitorValues() async throws {
        let segment = "userId==anna;visitorId==\(Self.visitorID)"
        let encoded = "userId%3D%3Danna%3BvisitorId%3D%3D\(Self.visitorID)"
        let twice = encoded.replacingOccurrences(of: "%", with: "%25")
        let echoes = [
            "Segment '\(segment)' is not supported", "GET /index.php?segment=\(encoded)", "GET ?segment=\(twice)",
            "authentication failed for \(segment)", "token_auth refused for anna", "token_auth refused for \(Self.visitorID.uppercased())",
            "SELECT * WHERE location_ip = '\(Self.address)' (authentication)",
        ]
        var answers: [(String, Int)] = [
            (#"[{"visitIp":"203.0.113.7","visitorId":"a1b2c3d4e5f60718","userId":"anna"}]"#, 200),
            (#"{"userId":"anna","visitIp":"203.0.113.7""#, 200),
        ]
        for echo in echoes {
            answers.append((#"{"result":"error","message":"\#(echo)"}"#, 200))
            for status in [400, 401, 403, 429, 500] {
                answers.append((echo, status))
                answers.append(("<html>" + String(repeating: "authentication ", count: 15) + echo, status))
            }
        }
        for (body, status) in answers {
            let client = MatomoAPIClient(transport: MockHTTPTransport { _ in (Data(body.utf8), status) })
            do {
                _ = try await client.visitLogPage(
                    profile: makeProfile(), token: "0123secret-tok", siteID: 1, period: "day", date: "today", segment: segment
                )
                Issue.record("expected an error for \(status) \(body)")
            } catch let error as MatomoError {
                expectClean(error)
            }
        }
        let offline = MatomoAPIClient(transport: MockHTTPTransport { request in
            throw NSError(domain: "x", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed: \(request.url!.absoluteString)"])
        })
        do {
            _ = try await offline.visitLogPage(profile: makeProfile(), token: "0123secret-tok", siteID: 1, period: "day", date: "today", segment: segment)
            Issue.record("expected an error")
        } catch let error as MatomoError {
            expectClean(error)
        }
    }

    private func expectClean(_ error: MatomoError) {
        for text in [error.diagnosticDescription, error.errorDescription ?? "", String(reflecting: error)] {
            for value in [Self.address, Self.visitorID, Self.userID] {
                #expect(!text.lowercased().contains(value), "\(text)")
            }
        }
    }

    @Test func visitLogErrorsKeepTheirMeaning() async throws {
        func failure(_ body: String, _ status: Int) async -> MatomoError? {
            let client = MatomoAPIClient(transport: MockHTTPTransport { _ in (Data(body.utf8), status) })
            do {
                _ = try await client.visitLogPage(profile: makeProfile(), token: "0123secret-tok", siteID: 1, period: "day", date: "today", segment: "userId==anna")
                return nil
            } catch {
                return error as? MatomoError
            }
        }
        let refused = "Unable to authenticate with the provided token. It is either invalid, expired or is required to be sent as a POST parameter."
        // A refused token stays recognisable, with the status but without the server's words.
        for (body, status) in [
            (#"{"result":"error","message":"\#(refused)"}"#, 200), (#"{"result":"error","message":"\#(refused)"}"#, 403),
            ("", 401),
        ] {
            let error = try #require(await failure(body, status))
            #expect(error.isAuthenticationFailure)
            #expect(!BreakdownCatalog.isUnavailable(error))
            #expect(!error.diagnosticDescription.contains("provided") && !error.diagnosticDescription.contains("nobody"))
            #expect(status == 200 || error.diagnosticDescription.contains("\(status)"))
            #expect(VisitLogPrivacy.sanitized(error) == error, "a second pass changes nothing")
        }

        // A site the token can't see: newer versions of Matomo send 401, too, and that says nothing about the token.
        let noAccess = "You can't access this resource as it requires 'view' access for the website id = 3 (nobody)"
        let lost = try #require(await failure(#"{"result":"error","message":"\#(noAccess)"}"#, 401))
        #expect(!lost.refusesTokenForEveryReport)
        #expect(lost.diagnosticDescription.contains("401") && !lost.diagnosticDescription.contains("nobody"))
        #expect(VisitLogPrivacy.sanitized(lost) == lost)

        let deactivated = "Visits log is deactivated globally. A user with super user access can enable this feature in the general settings."
        for message in [deactivated, "The plugin Live is not activated."] {
            let off = try #require(await failure(#"{"result":"error","message":"\#(message)"}"#, 200))
            #expect(BreakdownCatalog.isUnavailable(off))
        }
        #expect(await failure("boom", 500) == .httpError(statusCode: 500, message: nil))
    }

    @Test func demoVisitLogIsDeterministicAndScalesWithTheSegment() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        for site in DemoDataProvider.sites {
            let all = DemoDataProvider.visitLog(siteID: site.id, range: .preset(.today), now: now)
            #expect(all == DemoDataProvider.visitLog(siteID: site.id, range: .preset(.today), now: now))
            #expect(all.count == 30)
            #expect(Set(all.map(\.id)).count == 30)
            #expect(all.map(\.lastActionAt) == all.map(\.lastActionAt).sorted(by: >), "newest first")
            #expect(all.allSatisfy { $0.lastActionAt <= now && $0.actionCount > 0 && !$0.steps.isEmpty })
            #expect(all.contains { $0.userID == nil } && all.contains { $0.userID != nil })
            #expect(all.allSatisfy { visit in
                ["192.0.2.", "198.51.100.", "203.0.113."].contains { visit.ipAddress?.hasPrefix($0) == true }
            })
            #expect(all.allSatisfy { $0.visitorID.flatMap(VisitLogFilter.init(visitorID:)) != nil })
            #expect(Dictionary(grouping: all, by: \.visitorID).values.contains { $0.count > 1 })
            for segment in DemoDataProvider.savedSegments(siteID: site.id) {
                let visits = DemoDataProvider.visitLog(siteID: site.id, range: .preset(.today), segment: segment.definition, now: now)
                #expect(visits.count == Int((30 * DemoDataProvider.segmentShare(segment.definition)).rounded()), "\(segment.name)")
                #expect(visits.allSatisfy(all.contains))
            }
            #expect(DemoDataProvider.visitLog(siteID: site.id, range: .preset(.today), segment: "x==y", now: now).count == 15)
        }
        let yesterday = DemoDataProvider.visitLog(siteID: 1, range: .preset(.yesterday), now: now)
        #expect(yesterday.allSatisfy { $0.lastActionAt <= now.addingTimeInterval(-86_400) })
    }
}
