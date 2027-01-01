import Foundation
import UjelangCore
import XCTest
@testable import Ujelang
#if canImport(FoundationModels)
import FoundationModels
#endif

/// The assistant behind its protocol: which one a device gets, what the unavailable one and the stub do, how the
/// model's errors are told apart, and what the model's tools may read.
final class AskTests: XCTestCase {
    private static let site = MatomoSite(id: 3, name: "Blog", mainURL: "https://stats.example.com")
    private static let devicesAnswer = #"[{"label":"Smartphone","nb_visits":"312"},{"label":"Desktop","nb_visits":120},{"label":"Tablet","nb_visits":9}]"#

    private var briefing: SiteBriefing {
        SiteBriefing.make(
            siteName: "Blog", rangeTitle: "Last 7 days", segmentName: nil,
            snapshot: DemoDataProvider.dashboardSnapshot(siteID: 1, range: .preset(.last7), now: Date(timeIntervalSince1970: 1_800_000_000)),
            movers: nil, goals: nil, locale: Locale(identifier: "en_US")
        )
    }

    @MainActor
    private func makeLookup(
        _ harness: NavigationHarness, range: DashboardRange = .preset(.last7), segment: String? = nil,
        chartPoints: [SparklinePoint] = []
    ) throws -> (DashboardStatsLookup, ServerProfile) {
        let server = try harness.saveServer(sites: [Self.site])
        let lookup = DashboardStatsLookup(
            appState: harness.appState, profileID: server.id, site: Self.site, range: range, segment: segment,
            chartPoints: chartPoints
        )
        return (lookup, server)
    }

    // MARK: - Which assistant

    func testFactoryGivesUnavailableAssistantBelowIOS26() async {
        if #unavailable(iOS 26.0) {
            let assistant = AssistantFactory.make()
            XCTAssertTrue(assistant is UnavailableAssistant)
            XCTAssertEqual(assistant.availability, .systemTooOld)
            await assertThrows(.unavailable) { _ = try await assistant.summary(of: self.briefing, locale: Locale(identifier: "en_US")) }
        }
    }

    /// From iOS 26 on the factory gives the on-device assistant. The test simulator reported `.available` on this
    /// Mac (it reaches the Mac's model, though a session fails there), so the availability is not fixed here: only
    /// when the model is not available, both calls must throw instead of asking it.
    func testFactoryGivesTheOnDeviceAssistantFromIOS26() async throws {
        #if canImport(FoundationModels)
        guard #available(iOS 26.0, *) else {
            throw XCTSkip("needs iOS 26")
        }
        let assistant = AssistantFactory.make()
        XCTAssertTrue(assistant is FoundationModelsAssistant)
        let availability = assistant.availability
        XCTAssertNotEqual(availability, .systemTooOld)
        if availability != .available {
            // Without a model nothing is asked of it, and nothing crashes.
            let expected: AssistantError = availability == .languageNotSupported ? .languageNotSupported : .unavailable
            await assertThrows(expected) { _ = try await assistant.summary(of: self.briefing, locale: .current) }
            await assertThrows(expected) {
                _ = try await assistant.answer(
                    "Which page was read most?", briefing: self.briefing, lookup: FixedLookup(), previous: nil, locale: .current
                )
            }
        }
        #else
        throw XCTSkip("the SDK has no FoundationModels")
        #endif
    }

    func testUnavailableAssistantAndStub() async throws {
        let unavailable = UnavailableAssistant(availability: .deviceNotEligible)
        XCTAssertEqual(unavailable.availability, .deviceNotEligible)
        await assertThrows(.unavailable) { _ = try await unavailable.summary(of: self.briefing, locale: .current) }
        await assertThrows(.unavailable) {
            _ = try await unavailable.answer("Why?", briefing: self.briefing, lookup: FixedLookup(), previous: nil, locale: .current)
        }

        let stub = StubAssistant(summary: "Quiet week.", answer: AssistantAnswer(text: "312 visits.", sources: ["1. Smartphone: 312"]))
        XCTAssertEqual(stub.availability, .available)
        let summary = try await stub.summary(of: briefing, locale: .current)
        XCTAssertEqual(summary, "Quiet week.")
        let answer = try await stub.answer("How many?", briefing: briefing, lookup: FixedLookup(), previous: nil, locale: .current)
        XCTAssertEqual(answer, AssistantAnswer(text: "312 visits.", sources: ["1. Smartphone: 312"]))
        let refusing = StubAssistant(availability: .notReady, error: .refused)
        XCTAssertEqual(refusing.availability, .notReady)
        await assertThrows(.refused) { _ = try await refusing.summary(of: self.briefing, locale: .current) }
        await assertThrows(.refused) {
            _ = try await refusing.answer("Why?", briefing: self.briefing, lookup: FixedLookup(), previous: nil, locale: .current)
        }
    }

    // MARK: - The on-device model's states and errors

    #if canImport(FoundationModels)
    func testAvailabilityNamesTheSystemsReason() throws {
        guard #available(iOS 26.0, *) else {
            throw XCTSkip("needs iOS 26")
        }
        func availability(_ state: SystemLanguageModel.Availability, supportsLocale: Bool = true) -> AssistantAvailability {
            FoundationModelsAssistant.availability(for: state, supportsLocale: supportsLocale)
        }
        XCTAssertEqual(availability(.available), .available)
        XCTAssertEqual(availability(.available, supportsLocale: false), .languageNotSupported)
        XCTAssertEqual(availability(.unavailable(.deviceNotEligible)), .deviceNotEligible)
        XCTAssertEqual(availability(.unavailable(.appleIntelligenceNotEnabled)), .turnedOff)
        XCTAssertEqual(availability(.unavailable(.modelNotReady)), .notReady)
        // The reason comes first: a language is not the problem of a device without the model.
        XCTAssertEqual(availability(.unavailable(.deviceNotEligible), supportsLocale: false), .deviceNotEligible)
    }

    func testModelErrorsBecomeAssistantErrors() throws {
        guard #available(iOS 26.0, *) else {
            throw XCTSkip("needs iOS 26")
        }
        typealias Old = LanguageModelSession.GenerationError
        let context = Old.Context(debugDescription: "test")
        func failure(_ error: any Error) -> FoundationModelsAssistant.Failure { FoundationModelsAssistant.failure(for: error) }
        XCTAssertEqual(failure(Old.exceededContextWindowSize(context)), .contextTooLarge)
        XCTAssertEqual(failure(Old.unsupportedLanguageOrLocale(context)), .error(.languageNotSupported))
        XCTAssertEqual(failure(Old.guardrailViolation(context)), .error(.refused))
        XCTAssertEqual(failure(Old.refusal(.init(transcriptEntries: []), context)), .error(.refused))
        XCTAssertEqual(failure(Old.rateLimited(context)), .error(.unavailable))
        XCTAssertEqual(failure(Old.assetsUnavailable(context)), .error(.unavailable))
        XCTAssertEqual(failure(URLError(.badURL)), .error(.unavailable))
        XCTAssertEqual(failure(AssistantError.languageNotSupported), .error(.languageNotSupported))

        if #available(iOS 27.0, *) {
            XCTAssertEqual(
                failure(LanguageModelError.contextSizeExceeded(.init(contextSize: 4_096, tokenCount: 5_000, debugDescription: "test"))),
                .contextTooLarge
            )
            XCTAssertEqual(failure(LanguageModelError.timeout(.init(debugDescription: "test"))), .error(.unavailable))
            XCTAssertEqual(failure(LanguageModelError.guardrailViolation(.init(debugDescription: "test"))), .error(.refused))
            XCTAssertEqual(
                failure(LanguageModelError.refusal(.init(explanation: "No.", debugDescription: "test"))), .error(.refused)
            )
            XCTAssertEqual(
                failure(LanguageModelError.unsupportedLanguageOrLocale(.init(languageCode: "tlh", debugDescription: "test"))),
                .error(.languageNotSupported)
            )
        }
    }

    func testTooLongPromptIsRetriedOnceThenGivenUp() async throws {
        guard #available(iOS 26.0, *) else {
            throw XCTSkip("needs iOS 26")
        }
        typealias Old = LanguageModelSession.GenerationError
        let tooLarge = Old.exceededContextWindowSize(.init(debugDescription: "test"))
        let attempts = RequestRecorder()
        func run(_ results: [Result<String, any Error>]) async throws -> String {
            attempts.reset()
            return try await FoundationModelsAssistant.withOneShorterRetry { isRetry in
                attempts.record(isRetry ? "retry" : "first")
                return try results[attempts.urls.count - 1].get()
            }
        }

        let first = try await run([.success("answer")])
        XCTAssertEqual(first, "answer")
        XCTAssertEqual(attempts.urls, ["first"])

        let second = try await run([.failure(tooLarge), .success("shorter")])
        XCTAssertEqual(second, "shorter")
        XCTAssertEqual(attempts.urls, ["first", "retry"])

        await assertThrows(.tooLong) { _ = try await run([.failure(tooLarge), .failure(tooLarge)]) }
        XCTAssertEqual(attempts.urls, ["first", "retry"], "one retry, not more")

        // Every other error ends the call at once, also in the retry.
        await assertThrows(.refused) { _ = try await run([.failure(Old.guardrailViolation(.init(debugDescription: "test")))]) }
        XCTAssertEqual(attempts.urls, ["first"])
        await assertThrows(.unavailable) { _ = try await run([.failure(tooLarge), .failure(URLError(.badURL))]) }

        // A model that didn't stop asking for data was stopped by its tool: that is "too long", not "not available".
        await assertThrows(.tooLong) {
            _ = try await run([.failure(LanguageModelSession.ToolCallError(tool: NoTool(), underlyingError: AssistantError.tooLong))])
        }

        // A lookup that failed is thrown as it is: its error says whether the server may be asked again.
        let refused = MatomoError.httpError(statusCode: 401, message: nil)
        do {
            _ = try await run([.failure(LanguageModelSession.ToolCallError(tool: NoTool(), underlyingError: refused))])
            XCTFail("should throw")
        } catch {
            XCTAssertEqual((error as? MatomoError)?.isAuthenticationFailure, true, "\(error)")
        }
        do {
            _ = try await run([.failure(CancellationError())])
            XCTFail("should throw")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
    }

    func testLookupsOfOneAnswerAreLimited() async throws {
        guard #available(iOS 26.0, *) else {
            throw XCTSkip("needs iOS 26")
        }
        let record = LookupRecord()
        let asked = RequestRecorder()
        func ask(_ key: String, _ limit: Int = 1) async throws -> String {
            try await record.result(for: key, limit: limit) {
                asked.record("\(key) \(limit)")
                return "\(limit) of \(key)"
            }
        }

        let first = try await ask("devices.type", 3)
        XCTAssertEqual(first, "3 of devices.type")
        // The same report again, with as many rows or fewer, is not looked up: the model has them.
        for limit in [3, 2] {
            let repeated = try await ask("devices.type", limit)
            XCTAssertEqual(repeated, LookupRecord.noMore)
        }
        // More rows of it are looked up, and take the place of the shorter result: one report, one of the four.
        let longer = try await ask("devices.type", 5)
        XCTAssertEqual(longer, "5 of devices.type")
        XCTAssertEqual(record.texts, ["5 of devices.type"])
        for key in ["pages.urls", "dailyVisits", "audience.country"] {
            let text = try await ask(key, 3)
            XCTAssertEqual(text, "3 of \(key)")
        }
        // Four reports are the most one answer gets.
        let fifth = try await ask("referrers.type", 3)
        XCTAssertEqual(fifth, LookupRecord.noMore)
        XCTAssertEqual(asked.urls, ["devices.type 3", "devices.type 5", "pages.urls 3", "dailyVisits 3", "audience.country 3"])
        XCTAssertEqual(
            record.texts, ["5 of devices.type", "3 of pages.urls", "3 of dailyVisits", "3 of audience.country"],
            "only what the model received is a source"
        )

        // A model that keeps asking ends the answer, as one that was too long: eight calls so far.
        await assertThrows(.tooLong) { _ = try await ask("referrers.search", 3) }
        await assertThrows(.tooLong) { _ = try await ask("devices.type", 10) }
        XCTAssertEqual(asked.urls.count, 5)

        // A lookup that failed is no source, and its error is the caller's.
        let failing = LookupRecord()
        do {
            _ = try await failing.result(for: "devices.type", limit: 3) { throw MatomoError.missingCredentials }
            XCTFail("should throw")
        } catch {
            XCTAssertTrue(error is MatomoError, "\(error)")
        }
        XCTAssertEqual(failing.texts, [])
    }

    func testModelMayAskForExactlyTheListedReports() throws {
        guard #available(iOS 26.0, *) else {
            throw XCTSkip("needs iOS 26")
        }
        XCTAssertEqual(LookupReport.allCases.map(\.reportID), AssistantPrompts.lookupReportIDs)
    }
    #endif

    // MARK: - Lookup

    @MainActor
    func testLookupUsesCacheBeforeNetwork() async throws {
        let requests = RequestRecorder()
        let harness = NavigationHarness(transport: ConcurrentMockTransport { request in
            requests.record(request.url?.absoluteString ?? "")
            return (Data(Self.devicesAnswer.utf8), 200)
        })
        defer { harness.cleanup() }
        let (lookup, server) = try makeLookup(harness, segment: "browserCode==FF")
        let cache = harness.appState.snapshotCache
        func save(_ rows: [RankedRow], range: DashboardRange = .preset(.last7), segment: String? = "browserCode==FF") throws {
            try cache.saveBreakdown(BreakdownSnapshot(
                profileID: server.id, siteID: 3, range: range, descriptorID: "referrers.search", rows: rows, fetchedAt: Date(), segment: segment
            ))
        }
        try save([RankedRow(id: "Google", label: "Google", value: 640), RankedRow(id: "Bing", label: "Bing", value: 55)])

        let cached = try await lookup.topRows(reportID: "referrers.search", limit: 5)
        XCTAssertEqual(cached, "1. Google: 640\n2. Bing: 55")
        let one = try await lookup.topRows(reportID: "referrers.search", limit: 1)
        XCTAssertEqual(one, "1. Google: 640")
        XCTAssertEqual(requests.urls, [], "the cache holds the report for this range and segment")

        // A report the cache doesn't hold is requested for the dashboard's site, range and segment, and kept.
        let fresh = try await lookup.topRows(reportID: "devices.type", limit: 2)
        XCTAssertEqual(fresh, "1. Smartphone: 312\n2. Desktop: 120")
        XCTAssertEqual(requests.urls.count, 1)
        let url = try XCTUnwrap(requests.urls.first)
        XCTAssertTrue(url.contains("DevicesDetection.getType"), url)
        XCTAssertTrue(url.contains("idSite=3"), url)
        XCTAssertTrue(url.contains("period=range") && url.contains("date=last7"), url)
        XCTAssertTrue(url.contains("segment=browserCode%3D%3DFF"), url)
        XCTAssertEqual(
            cache.loadBreakdown(profileID: server.id, siteID: 3, range: .preset(.last7), descriptorID: "devices.type", segment: "browserCode==FF")?
                .rows.map(\.label),
            ["Smartphone", "Desktop", "Tablet"]
        )
        let again = try await lookup.topRows(reportID: "devices.type", limit: 10)
        XCTAssertEqual(again, "1. Smartphone: 312\n2. Desktop: 120\n3. Tablet: 9")
        XCTAssertEqual(requests.urls.count, 1)

        // The same report of another range or of all visits is not this dashboard's.
        requests.reset()
        let allVisits = DashboardStatsLookup(
            appState: harness.appState, profileID: server.id, site: Self.site, range: .preset(.last7), segment: nil, chartPoints: []
        )
        let unsegmented = try await allVisits.topRows(reportID: "referrers.search", limit: 5)
        XCTAssertEqual(unsegmented, "1. Smartphone: 312\n2. Desktop: 120\n3. Tablet: 9", "the mocked server's answer, not the cached rows")
        XCTAssertEqual(requests.urls.count, 1)
        XCTAssertFalse(try XCTUnwrap(requests.urls.first).contains("segment="))

        // A cached report without rows is an answer, too.
        try save([])
        let empty = try await lookup.topRows(reportID: "referrers.search", limit: 5)
        XCTAssertEqual(empty, "No data for this period.")
    }

    @MainActor
    func testLookupAsksAgainWhenTheCachedReportIsOld() async throws {
        let requests = RequestRecorder()
        let offline = AnswerBox(Self.devicesAnswer, status: 200)
        let harness = NavigationHarness(transport: ConcurrentMockTransport { request in
            requests.record(request.url?.absoluteString ?? "")
            if offline.value.1 == 0 { throw URLError(.notConnectedToInternet) }
            return offline.value
        })
        defer { harness.cleanup() }
        let server = try harness.saveServer(sites: [Self.site])
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let lookup = DashboardStatsLookup(
            appState: harness.appState, profileID: server.id, site: Self.site, range: .preset(.today), segment: nil,
            chartPoints: [], nowProvider: { now }
        )
        let cache = harness.appState.snapshotCache
        func save(_ id: String, age: TimeInterval) throws {
            try cache.saveBreakdown(BreakdownSnapshot(
                profileID: server.id, siteID: 3, range: .preset(.today), descriptorID: id,
                rows: [RankedRow(id: "Old", label: "Old", value: 777)], fetchedAt: now.addingTimeInterval(-age)
            ))
        }

        // Just under an hour old: still this period's figures.
        try save("referrers.search", age: 59 * 60)
        let fresh = try await lookup.topRows(reportID: "referrers.search", limit: 5)
        XCTAssertEqual(fresh, "1. Old: 777")
        XCTAssertEqual(requests.urls, [])

        // An hour old, or days: "Today" of then is not today. The server is asked, and its answer replaces the file.
        for age in [60 * 60, 3 * 24 * 60 * 60] as [TimeInterval] {
            requests.reset()
            try save("devices.type", age: age)
            let text = try await lookup.topRows(reportID: "devices.type", limit: 5)
            XCTAssertEqual(text, "1. Smartphone: 312\n2. Desktop: 120\n3. Tablet: 9", "\(age)")
            XCTAssertEqual(requests.urls.count, 1, "\(age)")
            XCTAssertEqual(
                cache.loadBreakdown(profileID: server.id, siteID: 3, range: .preset(.today), descriptorID: "devices.type")?.fetchedAt, now
            )
        }

        // Without a connection the old copy is no answer either: its figures would be checked as if they were current.
        requests.reset()
        offline.set("", status: 0)
        try save("referrers.type", age: 2 * 60 * 60)
        let unreachable = try await lookup.topRows(reportID: "referrers.type", limit: 5)
        XCTAssertEqual(unreachable, "Not available right now.")
        XCTAssertFalse(unreachable.contains("777"))
        XCTAssertEqual(requests.urls.count, 1)
        let nothingCached = try await lookup.topRows(reportID: "referrers.campaigns", limit: 5)
        XCTAssertEqual(nothingCached, "Not available right now.")
    }

    @MainActor
    func testLookupRejectsReportOutsideTheList() async throws {
        let requests = RequestRecorder()
        let harness = NavigationHarness(transport: ConcurrentMockTransport { request in
            requests.record(request.url?.absoluteString ?? "")
            return (Data(Self.devicesAnswer.utf8), 200)
        })
        defer { harness.cleanup() }
        let (lookup, _) = try makeLookup(harness)

        // Reports of the catalog that are not on the list, and names that are no report at all.
        for id in ["pages.exit", "audience.city", "events.name", "Live.getLastVisitsDetails", "", "pages.urls "] {
            let text = try await lookup.topRows(reportID: id, limit: 5)
            XCTAssertEqual(text, "Unknown report.", id)
        }
        XCTAssertEqual(requests.urls, [], "nothing is asked of the server for a report outside the list")

        for id in AssistantPrompts.lookupReportIDs {
            let text = try await lookup.topRows(reportID: id, limit: 1)
            XCTAssertEqual(text, "1. Smartphone: 312", id)
        }
        XCTAssertEqual(requests.urls.count, AssistantPrompts.lookupReportIDs.count)
    }

    @MainActor
    func testLookupSaysUnavailableForMissingPlugin() async throws {
        let answer = AnswerBox(#"{"result":"error","message":"The plugin DevicesDetection is not enabled."}"#, status: 200)
        let harness = NavigationHarness(transport: ConcurrentMockTransport { _ in answer.value })
        defer { harness.cleanup() }
        let (lookup, server) = try makeLookup(harness)

        let missing = try await lookup.topRows(reportID: "devices.type", limit: 5)
        XCTAssertEqual(missing, "Not available on this server.")
        answer.set("No permission", status: 403)
        let forbidden = try await lookup.topRows(reportID: "referrers.campaigns", limit: 5)
        XCTAssertEqual(forbidden, "Not available on this server.")
        XCTAssertNil(harness.appState.snapshotCache.loadBreakdown(
            profileID: server.id, siteID: 3, range: .preset(.last7), descriptorID: "devices.type"
        ))

        // A refused token is not a missing report: the error is thrown, so the answer ends and nothing more is asked.
        answer.set(#"{"result":"error","message":"Unable to authenticate with the provided token_auth."}"#, status: 200)
        do {
            _ = try await lookup.topRows(reportID: "devices.type", limit: 5)
            XCTFail("should throw")
        } catch {
            XCTAssertEqual((error as? MatomoError)?.isAuthenticationFailure, true, "\(error)")
        }
        // So is a server that answers with a failure of its own.
        answer.set("", status: 503)
        do {
            _ = try await lookup.topRows(reportID: "devices.type", limit: 5)
            XCTFail("should throw")
        } catch {
            XCTAssertTrue(error is MatomoError, "\(error)")
        }
    }

    @MainActor
    func testLookupAnswersFromTheSampleDataInDemoMode() async throws {
        let requests = RequestRecorder()
        let harness = NavigationHarness(transport: ConcurrentMockTransport { request in
            requests.record(request.url?.absoluteString ?? "")
            return (Data("[]".utf8), 200)
        })
        defer { harness.cleanup() }
        harness.appState.enterDemoMode()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let site = DemoDataProvider.sites[0]
        let snapshot = DemoDataProvider.dashboardSnapshot(siteID: site.id, range: .preset(.last7), now: now)
        let lookup = DashboardStatsLookup(
            appState: harness.appState, profileID: DemoDataProvider.demoProfileID, site: site, range: .preset(.last7), segment: nil,
            chartPoints: snapshot.sparkline, nowProvider: { now }
        )

        for id in AssistantPrompts.lookupReportIDs {
            let rows = DemoDataProvider.breakdownRows(descriptorID: id, siteID: site.id, range: .preset(.last7), now: now)
            XCTAssertFalse(rows.isEmpty, id)
            let text = try await lookup.topRows(reportID: id, limit: 3)
            XCTAssertEqual(text, AssistantPrompts.lookupText(rows: rows, limit: 3), id)
            XCTAssertTrue(text.hasPrefix("1. \(rows[0].label): \(rows[0].value)"), id)
        }

        // The days are those of the dashboard's chart.
        let days = await lookup.dailyVisits()
        XCTAssertFalse(snapshot.sparkline.isEmpty)
        XCTAssertEqual(days, snapshot.sparkline.map { "\($0.dateKey): \($0.visits)" }.joined(separator: "\n"))
        let none = DashboardStatsLookup(
            appState: harness.appState, profileID: DemoDataProvider.demoProfileID, site: site, range: .preset(.last7), segment: nil,
            chartPoints: []
        )
        let noDays = await none.dailyVisits()
        XCTAssertEqual(noDays, "No data for this period.")
        XCTAssertEqual(requests.urls, [])
    }

    // MARK: - Helpers

    private func assertThrows(
        _ expected: AssistantError, file: StaticString = #filePath, line: UInt = #line, _ work: () async throws -> Void
    ) async {
        do {
            try await work()
            XCTFail("should throw \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? AssistantError, expected, "\(error)", file: file, line: line)
        }
    }
}

/// A lookup with one answer, for assistants that never ask.
private struct FixedLookup: StatsLookup {
    func topRows(reportID: String, limit: Int) async throws -> String { "1. /pricing: 312" }
    func dailyVisits() async -> String { "2026-12-18: 412" }
}

/// What the mocked server answers with, changeable between requests.
private final class AnswerBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: (Data, Int)

    init(_ body: String, status: Int) {
        stored = (Data(body.utf8), status)
    }

    var value: (Data, Int) { lock.withLock { stored } }

    func set(_ body: String, status: Int) {
        lock.withLock { stored = (Data(body.utf8), status) }
    }
}

#if canImport(FoundationModels)
@available(iOS 26.0, *)
private struct NoTool: Tool {
    let name = "none"
    let description = "Does nothing."

    @Generable
    struct Arguments {}

    func call(arguments: Arguments) async throws -> String { "" }
}
#endif
