import Foundation
import Observation
import UjelangCore

/// The Ask screen of one dashboard: the model's summary, and the questions and answers of one sitting.
///
/// Everything here lives in memory while the sheet is open. Nothing reaches a cache, a widget, a notification or
/// the diagnostics.
@MainActor
@Observable
final class AskViewModel: Identifiable {
    struct Entry: Identifiable, Equatable {
        let id: UUID
        let question: String
        var answer: String?
        /// Figures of `answer` that are in none of the texts the model was given, as the answer wrote them.
        var unsupportedFigures: [String]
        var error: AssistantError?
    }

    /// Most questions of one sitting.
    static let maximumEntries = 20

    let briefing: SiteBriefing
    /// The model's summary; `nil` until loaded, and when the model can't write one.
    private(set) var summary: String?
    /// Figures of `summary` that are not in the briefing.
    private(set) var summaryUnsupportedFigures: [String] = []
    private(set) var isLoadingSummary = false
    /// Memory only.
    private(set) var entries: [Entry] = []
    private(set) var isAnswering = false
    /// `true` once a report could not be read because the server refused the token, has none or can't be asked:
    /// nothing more is asked in this sitting.
    private(set) var isStopped = false
    /// Up to three questions to start with.
    let suggestions: [String]

    @ObservationIgnored
    private let assistant: any StatsAssistant
    @ObservationIgnored
    private let lookup: any StatsLookup
    @ObservationIgnored
    private let locale: Locale
    /// Changes when the sheet closes: what is still on its way then is dropped.
    @ObservationIgnored
    private var sitting: UInt = 0

    init(
        assistant: any StatsAssistant, briefing: SiteBriefing, lookup: any StatsLookup, suggestions: [String],
        locale: Locale = .current
    ) {
        self.assistant = assistant
        self.briefing = briefing
        self.lookup = lookup
        self.suggestions = suggestions
        self.locale = locale
    }

    /// "Why did visits change?" only when the briefing names a change, "Which pages grew most?" only with movers.
    static func suggestions(visitsChanged: Bool, hasMovers: Bool) -> [String] {
        [
            visitsChanged ? String(localized: "Why did visits change?") : nil,
            hasMovers ? String(localized: "Which pages grew most?") : nil,
            String(localized: "Where do visitors come from?"),
        ].compactMap { $0 }
    }

    var canAsk: Bool {
        !isAnswering && !isStopped && entries.count < Self.maximumEntries
    }

    var isFull: Bool {
        entries.count >= Self.maximumEntries
    }

    /// Asks the model for its summary, once. A failure leaves `summary` empty: the screen keeps the briefing's facts.
    func loadSummary() async {
        guard summary == nil, !isLoadingSummary else {
            return
        }
        let sitting = sitting
        isLoadingSummary = true
        let text = try? await assistant.summary(of: briefing, locale: locale)
        guard sitting == self.sitting else {
            return
        }
        isLoadingSummary = false
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return
        }
        summary = text
        summaryUnsupportedFigures = FigureCheck.unsupportedFigures(
            in: text, sources: [briefing.text(maximumCharacters: .max)]
        )
    }

    /// Ignored while answering, for empty text, beyond 20 entries, and after the server stopped the sitting.
    func ask(_ question: String) async {
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canAsk, !question.isEmpty else {
            return
        }
        // Only the exchange before this one is carried over, and only when it has an answer.
        let previous = entries.last.flatMap { entry in
            entry.answer.map { AskExchange(question: entry.question, answer: $0) }
        }
        let sitting = sitting
        let id = UUID()
        entries.append(Entry(id: id, question: question, answer: nil, unsupportedFigures: [], error: nil))
        isAnswering = true

        var answer: AssistantAnswer?
        var failure: AssistantError?
        var stops = false
        do {
            answer = try await assistant.answer(question, briefing: briefing, lookup: lookup, previous: previous, locale: locale)
        } catch let error as AssistantError {
            failure = error
        } catch where Task.isCancelled {
            // The sheet is closing: the question goes with it.
            if sitting == self.sitting {
                entries.removeAll { $0.id == id }
                isAnswering = false
            }
            return
        } catch {
            // A report the model asked for could not be read. After a refused token nothing more is asked.
            failure = .unavailable
            stops = (error as? MatomoError)?.stopsFurtherRequests == true
        }
        guard sitting == self.sitting, let index = entries.firstIndex(where: { $0.id == id }) else {
            return
        }
        if let answer {
            entries[index].answer = answer.text
            entries[index].unsupportedFigures = FigureCheck.unsupportedFigures(in: answer.text, sources: answer.sources)
        }
        entries[index].error = failure
        isStopped = isStopped || stops
        isAnswering = false
    }

    /// The sheet closed: the summary, the questions and the answers are gone, and an answer still on its way
    /// is not kept.
    func close() {
        sitting &+= 1
        summary = nil
        summaryUnsupportedFigures = []
        isLoadingSummary = false
        entries = []
        isAnswering = false
    }
}
