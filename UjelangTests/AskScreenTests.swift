import Foundation
import UjelangCore
import XCTest
@testable import Ujelang

/// The summary card and the Ask screen: what a device without the model shows, what is asked and kept, and the
/// caution under an answer with a figure the reports don't hold. The assistant is always a stand-in.
@MainActor
final class AskScreenTests: XCTestCase {
    private static let site = MatomoSite(id: 3, name: "Blog", mainURL: "https://stats.example.com")
    nonisolated private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// A dashboard of Demo Mode with everything loaded.
    private func demoDashboard(_ harness: NavigationHarness) async -> SiteDashboardViewModel {
        harness.appState.enterDemoMode()
        let dashboard = SiteDashboardViewModel(
            appState: harness.appState,
            destination: SiteDestination(profileID: DemoDataProvider.demoProfileID, site: DemoDataProvider.sites[0]),
            preset: .last7,
            nowProvider: { Self.now }
        )
        await dashboard.loadAll()
        return dashboard
    }

    /// A dashboard of a saved server that shows 12,340 visits, 10,000 the period before.
    private func dashboard(_ harness: NavigationHarness) throws -> SiteDashboardViewModel {
        let server = try harness.saveServer(sites: [Self.site])
        let snapshot = SiteDashboardSnapshot(
            profileID: server.id, siteID: Self.site.id, range: .preset(.last7), summary: VisitsSummary(visits: 12_340),
            actionsSummary: nil, sparkline: [], topPages: [], topReferrers: [], topCountries: [], fetchedAt: Self.now,
            previousSummary: VisitsSummary(visits: 10_000)
        )
        return SiteDashboardViewModel(
            appState: harness.appState, destination: SiteDestination(profileID: server.id, site: Self.site), preset: .last7,
            snapshot: snapshot, nowProvider: { Self.now }
        )
    }

    private func ask(_ harness: NavigationHarness) throws -> AskViewModel {
        try XCTUnwrap(try dashboard(harness).makeAskViewModel())
    }

    /// Every file below the harness's folder, as text.
    private func storedText(_ harness: NavigationHarness) -> String {
        let files = FileManager.default.enumerator(at: harness.folder, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL } ?? []
        return files.compactMap { try? String(decoding: Data(contentsOf: $0), as: UTF8.self) }.joined(separator: "\n")
    }

    // MARK: - Summary card

    func testSummaryCardShowsFactsWithoutAssistant() async throws {
        let harness = NavigationHarness(assistant: UnavailableAssistant(availability: .deviceNotEligible))
        defer { harness.cleanup() }
        harness.appState.enterDemoMode()
        let empty = SiteDashboardViewModel(
            appState: harness.appState,
            destination: SiteDestination(profileID: DemoDataProvider.demoProfileID, site: DemoDataProvider.sites[0])
        )
        // No snapshot, no card.
        XCTAssertNil(empty.briefing)

        let dashboard = await demoDashboard(harness)
        let briefing = try XCTUnwrap(dashboard.briefing)
        let visits = try XCTUnwrap(dashboard.snapshot).summary.visits
        XCTAssertEqual(briefing.headline.count, 3)
        XCTAssertEqual(briefing.headline.first?.id, "traffic.visits")
        XCTAssertTrue(briefing.headline[0].text.contains(visits.formatted(.number.locale(.current))), briefing.headline[0].text)
        // The riser of the "What changed" card is in it once that card is loaded.
        XCTAssertNotNil(dashboard.visibleMovers)
        XCTAssertTrue(briefing.facts.contains { $0.topic == .movers })
        XCTAssertEqual(briefing.siteName, DemoDataProvider.sites[0].name)

        // Facts, no button, no footnote, and no Ask screen.
        XCTAssertEqual(dashboard.assistantAvailability, .deviceNotEligible)
        XCTAssertEqual(SummaryCard.footer(for: dashboard.assistantAvailability), .nothing)
        XCTAssertEqual(SummaryCard.footer(for: .systemTooOld), .nothing)
        XCTAssertNil(dashboard.makeAskViewModel())
    }

    func testSummaryCardExplainsTurnedOffAndNotReady() async throws {
        XCTAssertEqual(SummaryCard.footer(for: .available), .askButton)
        XCTAssertEqual(
            SummaryCard.footer(for: .turnedOff), .note("Turn on Apple Intelligence in Settings to ask questions.")
        )
        // The Mac has no "Settings".
        XCTAssertEqual(
            SummaryCard.footer(for: .turnedOff, texts: PlatformTexts(isMac: true)),
            .note("Turn on Apple Intelligence in System Settings to ask questions.")
        )
        XCTAssertEqual(SummaryCard.footer(for: .notReady), .note("Apple Intelligence is getting ready. Try again later."))
        XCTAssertEqual(
            SummaryCard.footer(for: .languageNotSupported), .note("Questions are not available in this language yet.")
        )

        // The sentences are there all the same, and nothing can be asked.
        for availability in [AssistantAvailability.turnedOff, .notReady, .languageNotSupported] {
            let harness = NavigationHarness(assistant: StubAssistant(availability: availability))
            defer { harness.cleanup() }
            let dashboard = try dashboard(harness)
            XCTAssertEqual(dashboard.briefing?.headline.map(\.id), ["traffic.visits"])
            XCTAssertEqual(dashboard.assistantAvailability, availability)
            XCTAssertNil(dashboard.makeAskViewModel())
        }

        let harness = NavigationHarness()
        defer { harness.cleanup() }
        let ask = try XCTUnwrap(try dashboard(harness).makeAskViewModel())
        // 12,340 after 10,000 is a change; this dashboard has no movers.
        XCTAssertEqual(ask.suggestions, ["Why did visits change?", "Where do visitors come from?"])
        let demoDashboard = await demoDashboard(harness)
        let demo = try XCTUnwrap(demoDashboard.makeAskViewModel())
        XCTAssertEqual(demo.suggestions, ["Why did visits change?", "Which pages grew most?", "Where do visitors come from?"])
        XCTAssertEqual(AskViewModel.suggestions(visitsChanged: false, hasMovers: false), ["Where do visitors come from?"])
    }

    /// While the server refuses the token nothing more is asked of it, so no sheet may send a lookup.
    func testSummaryCardHidesAskWhileTheTokenIsRefused() async throws {
        let refusal = #"{"result":"error","message":"Unable to authenticate with the provided token. It is either invalid, expired or is required to be sent as a POST parameter."}"#
        let refusing = NavigationHarness(transport: ConcurrentMockTransport { _ in (Data(refusal.utf8), 401) })
        defer { refusing.cleanup() }
        let refused = try dashboard(refusing)
        // Before the server has answered, the cached figures can be asked about.
        XCTAssertFalse(refused.isAccessRefused)
        XCTAssertNotNil(refused.makeAskViewModel())
        let outcome = await refused.load()
        XCTAssertEqual(outcome, .blocked)
        XCTAssertTrue(refused.isAccessRefused)
        // The facts stay, the button goes, and no footnote takes its place.
        XCTAssertEqual(refused.briefing?.headline.map(\.id), ["traffic.visits"])
        XCTAssertEqual(refused.assistantAvailability, .available)
        XCTAssertEqual(SummaryCard.footer(for: .available, canAsk: !refused.isAccessRefused), .nothing)
        XCTAssertNil(refused.makeAskViewModel())
        // What the device lacks is still said.
        XCTAssertEqual(
            SummaryCard.footer(for: .notReady, canAsk: false), .note("Apple Intelligence is getting ready. Try again later.")
        )

        // A server without its token is the same.
        let tokenless = NavigationHarness()
        defer { tokenless.cleanup() }
        let waiting = try dashboard(tokenless)
        try tokenless.appState.tokenStore.deleteToken(for: try XCTUnwrap(tokenless.appState.profiles.first).id)
        let waitingOutcome = await waiting.load()
        XCTAssertEqual(waitingOutcome, .blocked)
        XCTAssertTrue(waiting.isAccessRefused)
        XCTAssertNil(waiting.makeAskViewModel())

        // A server that can't be reached refuses nothing: the figures on screen can be asked about.
        let offline = NavigationHarness()
        defer { offline.cleanup() }
        let stale = try dashboard(offline)
        _ = await stale.load()
        XCTAssertNotNil(stale.errorMessage)
        XCTAssertFalse(stale.isAccessRefused)
        XCTAssertEqual(SummaryCard.footer(for: .available, canAsk: !stale.isAccessRefused), .askButton)
        XCTAssertNotNil(stale.makeAskViewModel())
    }

    // MARK: - Ask

    func testAskFlagsFigureThatIsNotInTheReports() async throws {
        let harness = NavigationHarness(assistant: StubAssistant(
            summary: "You had 12,340 visits, far more than the 9,000 of a usual week.",
            answer: AssistantAnswer(text: "You had 4,200 visits, 23% more.", sources: ["- 12,340 visits, 23% more than the period before"])
        ))
        defer { harness.cleanup() }
        let dashboard = try dashboard(harness)
        XCTAssertTrue(try XCTUnwrap(dashboard.briefing).text().contains("12,340 visits, 23%"))
        let ask = try XCTUnwrap(dashboard.makeAskViewModel())

        await ask.ask("How many visits?")
        let entry = try XCTUnwrap(ask.entries.first)
        XCTAssertEqual(entry.question, "How many visits?")
        XCTAssertEqual(entry.answer, "You had 4,200 visits, 23% more.")
        XCTAssertEqual(entry.unsupportedFigures, ["4,200"])
        XCTAssertNil(entry.error)
        XCTAssertEqual(AskTexts.warning(for: entry.unsupportedFigures), "Check this: 4,200 is not in your reports.")
        XCTAssertEqual(AskTexts.warning(for: ["4,200", "37%"]), "Check this: 4,200 and 37% are not in your reports.")
        XCTAssertNil(AskTexts.warning(for: []))

        // The model's summary is checked against the briefing.
        await ask.loadSummary()
        XCTAssertEqual(ask.summary, "You had 12,340 visits, far more than the 9,000 of a usual week.")
        XCTAssertEqual(ask.summaryUnsupportedFigures, ["9,000"])

        // A figure of the reports passes.
        let honest = AskViewModel(
            assistant: StubAssistant(answer: AssistantAnswer(text: "You had 12'340 visits.", sources: ["Visits: 12,340"])),
            briefing: try XCTUnwrap(dashboard.briefing), lookup: NoLookup(), suggestions: []
        )
        await honest.ask("How many visits?")
        XCTAssertEqual(honest.entries.first?.unsupportedFigures, [])
    }

    func testAskKeepsNothingAfterClosing() async throws {
        let harness = NavigationHarness(assistant: StubAssistant(
            summary: "A summary nobody keeps.", answer: AssistantAnswer(text: "An answer nobody keeps.", sources: [])
        ))
        defer { harness.cleanup() }
        let dashboard = try dashboard(harness)
        let ask = try XCTUnwrap(dashboard.makeAskViewModel())
        await ask.loadSummary()
        await ask.ask("A question nobody keeps?")
        XCTAssertEqual(ask.summary, "A summary nobody keeps.")
        XCTAssertEqual(ask.entries.count, 1)

        ask.close()
        XCTAssertNil(ask.summary)
        XCTAssertEqual(ask.entries, [])
        XCTAssertFalse(ask.isAnswering)
        // The next sheet starts empty.
        let next = try XCTUnwrap(dashboard.makeAskViewModel())
        XCTAssertFalse(next === ask)
        XCTAssertNil(next.summary)
        XCTAssertEqual(next.entries, [])
        // Nothing was written: no cache, no widget data, no log.
        let stored = storedText(harness)
        XCTAssertFalse(stored.isEmpty)
        for text in ["nobody keeps", "A question"] {
            XCTAssertFalse(stored.contains(text), text)
        }

        // An answer still on its way when the sheet closes is dropped.
        let gate = Gate()
        let slow = AskViewModel(
            assistant: GatedAssistant(gate: gate), briefing: try XCTUnwrap(dashboard.briefing), lookup: NoLookup(), suggestions: []
        )
        let asking = Task { await slow.ask("Still there?") }
        await gate.waitForCall()
        slow.close()
        await gate.open()
        await asking.value
        XCTAssertEqual(slow.entries, [])
        XCTAssertFalse(slow.isAnswering)
    }

    func testAskIgnoresSecondQuestionWhileAnswering() async throws {
        let harness = NavigationHarness()
        defer { harness.cleanup() }
        let gate = Gate()
        let assistant = GatedAssistant(gate: gate)
        let ask = AskViewModel(
            assistant: assistant, briefing: try XCTUnwrap(try dashboard(harness).briefing), lookup: NoLookup(), suggestions: []
        )
        // Nothing to ask.
        await ask.ask("  \n ")
        XCTAssertEqual(ask.entries, [])

        let first = Task { await ask.ask(" First? ") }
        await gate.waitForCall()
        XCTAssertTrue(ask.isAnswering)
        XCTAssertFalse(ask.canAsk)
        await ask.ask("Second?")
        XCTAssertEqual(ask.entries.map(\.question), ["First?"])
        XCTAssertNil(ask.entries[0].answer)
        await gate.open()
        await first.value
        XCTAssertFalse(ask.isAnswering)
        XCTAssertEqual(ask.entries.map(\.answer), ["Answer 1"])

        // The next question carries the exchange before it, and nothing older.
        await ask.ask("Second?")
        await ask.ask("Third?")
        let previous = await gate.previous
        XCTAssertEqual(previous, [
            nil, AskExchange(question: "First?", answer: "Answer 1"), AskExchange(question: "Second?", answer: "Answer 2"),
        ])

        // 20 questions in one sitting, not one more.
        for number in 4 ... 25 {
            await ask.ask("Question \(number)?")
        }
        XCTAssertEqual(ask.entries.count, AskViewModel.maximumEntries)
        XCTAssertEqual(ask.entries.last?.question, "Question 20?")
        XCTAssertTrue(ask.isFull)
        XCTAssertFalse(ask.canAsk)
    }

    func testAskShowsRefusal() async throws {
        let harness = NavigationHarness(assistant: StubAssistant(error: .refused))
        defer { harness.cleanup() }
        let dashboard = try dashboard(harness)
        let ask = try XCTUnwrap(dashboard.makeAskViewModel())
        await ask.ask("What is the weather?")
        XCTAssertEqual(ask.entries.count, 1)
        XCTAssertNil(ask.entries[0].answer)
        XCTAssertEqual(ask.entries[0].error, .refused)
        XCTAssertEqual(AskTexts.message(for: .refused), "No answer to that. Ask about this website's figures.")
        XCTAssertEqual(AskTexts.message(for: .tooLong), "That was too much at once. Ask a shorter question.")
        XCTAssertEqual(AskTexts.message(for: .languageNotSupported), "Questions are not available in this language yet.")
        XCTAssertEqual(AskTexts.message(for: .unavailable), "No answer right now. Try again later.")
        // A refusal ends nothing: the next question is asked, and no summary means the briefing's own sentences.
        XCTAssertTrue(ask.canAsk)
        await ask.loadSummary()
        XCTAssertNil(ask.summary)
        XCTAssertFalse(ask.isLoadingSummary)
        XCTAssertFalse(ask.briefing.headline.isEmpty)

        // A report the server refuses to give ends the sitting: nothing more is asked of it.
        let refusedToken = MatomoError.apiError(message: "You can't access this resource as it requires a 'view' access, token_auth invalid.")
        XCTAssertTrue(refusedToken.isAuthenticationFailure)
        let gate = Gate()
        let stopped = AskViewModel(
            assistant: GatedAssistant(gate: gate, failure: refusedToken), briefing: ask.briefing, lookup: NoLookup(), suggestions: []
        )
        await gate.open()
        await stopped.ask("Which devices?")
        XCTAssertEqual(stopped.entries.map(\.error), [.unavailable])
        XCTAssertTrue(stopped.isStopped)
        XCTAssertFalse(stopped.canAsk)
        await stopped.ask("And browsers?")
        XCTAssertEqual(stopped.entries.count, 1)
        let calls = await gate.previous.count
        XCTAssertEqual(calls, 1)

        // A question cancelled on its way (the sheet is closing) leaves no entry and no error behind.
        let held = Gate()
        let cancelled = AskViewModel(
            assistant: GatedAssistant(gate: held), briefing: ask.briefing, lookup: NoLookup(), suggestions: []
        )
        let asking = Task { await cancelled.ask("Still there?") }
        await held.waitForCall()
        XCTAssertEqual(cancelled.entries.map(\.question), ["Still there?"])
        asking.cancel()
        await held.open()
        await asking.value
        XCTAssertEqual(cancelled.entries, [])
        XCTAssertFalse(cancelled.isAnswering)
        XCTAssertFalse(cancelled.isStopped)
        XCTAssertTrue(cancelled.canAsk)

        // A report that fails for another reason costs only that answer.
        let failing = AskViewModel(
            assistant: GatedAssistant(gate: gate, failure: MatomoError.httpError(statusCode: 500, message: nil)),
            briefing: ask.briefing, lookup: NoLookup(), suggestions: []
        )
        await failing.ask("Which devices?")
        XCTAssertEqual(failing.entries.map(\.error), [.unavailable])
        XCTAssertFalse(failing.isStopped)
        XCTAssertTrue(failing.canAsk)
    }

    func testDiagnosticsNeverContainQuestionsOrAnswers() async throws {
        let harness = NavigationHarness(assistant: StubAssistant(
            summary: "Summary with the secret word plover.", answer: AssistantAnswer(text: "Answer with the secret word plover.", sources: [])
        ))
        defer { harness.cleanup() }
        let dashboard = try dashboard(harness)
        let before = harness.appState.formattedDiagnostics()
        let ask = try XCTUnwrap(dashboard.makeAskViewModel())
        await ask.loadSummary()
        await ask.ask("Question with the secret word plover?")
        XCTAssertEqual(ask.entries.first?.answer, "Answer with the secret word plover.")

        // Failures are not written down either: neither the model's nor a report's.
        let gate = Gate()
        await gate.open()
        for failure in [AssistantError.refused as any Error, MatomoError.apiError(message: "token_auth plover")] {
            let failing = AskViewModel(
                assistant: GatedAssistant(gate: gate, failure: failure), briefing: ask.briefing, lookup: NoLookup(), suggestions: []
            )
            await failing.ask("Another plover question?")
            XCTAssertNotNil(failing.entries.first?.error)
        }

        let diagnostics = harness.appState.formattedDiagnostics()
        XCTAssertEqual(diagnostics, before)
        XCTAssertFalse(diagnostics.contains("plover"))
        XCTAssertNil(harness.appState.lastRedactedDiagnostic)
        XCTAssertFalse(storedText(harness).contains("plover"))
    }
}

private struct NoLookup: StatsLookup {
    func topRows(reportID: String, limit: Int) async throws -> String { "" }
    func dailyVisits() async -> String { "" }
}

/// Holds answers back until it is opened, and remembers what each call carried over.
private actor Gate {
    private(set) var previous: [AskExchange?] = []
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var callers: [CheckedContinuation<Void, Never>] = []

    /// Returns the number of this call once the gate is open.
    func pass(previous exchange: AskExchange?) async -> Int {
        previous.append(exchange)
        let number = previous.count
        callers.forEach { $0.resume() }
        callers = []
        if !isOpen {
            await withCheckedContinuation { waiting.append($0) }
        }
        return number
    }

    func open() {
        isOpen = true
        waiting.forEach { $0.resume() }
        waiting = []
    }

    /// Returns once a call is held, or has passed.
    func waitForCall() async {
        if previous.isEmpty {
            await withCheckedContinuation { callers.append($0) }
        }
    }
}

/// Answers "Answer 1", "Answer 2", … when its gate lets it, or throws `failure`.
private struct GatedAssistant: StatsAssistant {
    let gate: Gate
    var failure: (any Error)?
    var availability: AssistantAvailability { .available }

    func summary(of briefing: SiteBriefing, locale: Locale) async throws -> String {
        throw AssistantError.unavailable
    }

    func answer(
        _ question: String, briefing: SiteBriefing, lookup: any StatsLookup, previous: AskExchange?, locale: Locale
    ) async throws -> AssistantAnswer {
        let number = await gate.pass(previous: previous)
        try Task.checkCancellation()
        if let failure {
            throw failure
        }
        return AssistantAnswer(text: "Answer \(number)", sources: [])
    }
}
