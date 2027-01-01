#if canImport(FoundationModels)
import Foundation
import FoundationModels
import os
import UjelangCore

/// The assistant on Apple's on-device model. It uses the system's default model and no other, so a prompt never
/// leaves the device.
@available(iOS 26.0, *)
struct FoundationModelsAssistant: StatsAssistant {
    /// The briefing's limit for the one retry after a prompt that didn't fit the model.
    static let retryCharacters = 900
    /// The briefing's limit in the first attempt.
    static let briefingCharacters = 1800

    var availability: AssistantAvailability {
        let model = SystemLanguageModel.default
        return Self.availability(for: model.availability, supportsLocale: model.supportsLocale())
    }

    static func availability(for availability: SystemLanguageModel.Availability, supportsLocale: Bool) -> AssistantAvailability {
        switch availability {
        case .available:
            return supportsLocale ? .available : .languageNotSupported
        case let .unavailable(reason):
            switch reason {
            case .deviceNotEligible: return .deviceNotEligible
            case .appleIntelligenceNotEnabled: return .turnedOff
            case .modelNotReady: return .notReady
            @unknown default: return .notReady
            }
        }
    }

    func summary(of briefing: SiteBriefing, locale: Locale) async throws -> String {
        try await Self.withOneShorterRetry { isRetry in
            let prompt = AssistantPrompts.summaryPrompt(
                briefing: briefing, maximumCharacters: isRetry ? Self.retryCharacters : Self.briefingCharacters
            )
            return try await respond(to: prompt, tools: [], locale: locale)
        }
    }

    func answer(
        _ question: String, briefing: SiteBriefing, lookup: any StatsLookup, previous: AskExchange?, locale: Locale
    ) async throws -> AssistantAnswer {
        try await Self.withOneShorterRetry { isRetry in
            // The retry starts over: with fewer facts, without the earlier exchange and without what was looked up.
            let limit = isRetry ? Self.retryCharacters : Self.briefingCharacters
            let prompt = AssistantPrompts.questionPrompt(
                question, briefing: briefing, previous: isRetry ? nil : previous, maximumCharacters: limit
            )
            let record = LookupRecord()
            let tools: [any Tool] = [TopRowsTool(lookup: lookup, record: record), DailyVisitsTool(lookup: lookup, record: record)]
            let text = try await respond(to: prompt, tools: tools, locale: locale)
            return AssistantAnswer(text: text, sources: [briefing.text(maximumCharacters: limit)] + record.texts)
        }
    }

    /// One new session for each call, so nothing is carried over from an earlier one.
    private func respond(to prompt: String, tools: [any Tool], locale: Locale) async throws -> String {
        let model = SystemLanguageModel.default
        switch Self.availability(for: model.availability, supportsLocale: model.supportsLocale(locale)) {
        case .available: break
        case .languageNotSupported: throw AssistantError.languageNotSupported
        default: throw AssistantError.unavailable
        }
        let session = LanguageModelSession(model: model, tools: tools, instructions: AssistantPrompts.instructions(locale: locale))
        let text = try await session.respond(to: prompt).content.trimmingCharacters(in: .whitespacesAndNewlines)
        try Task.checkCancellation()
        guard !text.isEmpty else {
            throw AssistantError.unavailable
        }
        return text
    }

    // MARK: - Errors

    /// What an error of a session means here.
    enum Failure: Equatable {
        /// The prompt, the tools and the answer didn't fit the model's context.
        case contextTooLarge
        case error(AssistantError)
    }

    /// The one place that knows the error types of the SDKs: `LanguageModelError` from iOS 27 on,
    /// `LanguageModelSession.GenerationError` on iOS 26.
    static func failure(for error: any Error) -> Failure {
        if let error = error as? AssistantError {
            return .error(error)
        }
        if #available(iOS 27.0, *), let error = error as? LanguageModelError {
            switch error {
            case .contextSizeExceeded: return .contextTooLarge
            case .unsupportedLanguageOrLocale: return .error(.languageNotSupported)
            case .guardrailViolation, .refusal: return .error(.refused)
            default: return .error(.unavailable)
            }
        }
        if let error = error as? LanguageModelSession.GenerationError {
            switch error {
            case .exceededContextWindowSize: return .contextTooLarge
            case .unsupportedLanguageOrLocale: return .error(.languageNotSupported)
            case .guardrailViolation, .refusal: return .error(.refused)
            default: return .error(.unavailable)
            }
        }
        return .error(.unavailable)
    }

    /// Runs `attempt`, and once more with `isRetry` when the context was too large; after that it is `.tooLong`.
    /// A cancellation and the error of a lookup are thrown as they are, every other error as an `AssistantError`.
    static func withOneShorterRetry<Answer>(_ attempt: (_ isRetry: Bool) async throws -> Answer) async throws -> Answer {
        do {
            return try await attempt(false)
        } catch {
            try throwUnlessContextTooLarge(error)
        }
        do {
            return try await attempt(true)
        } catch {
            try throwUnlessContextTooLarge(error)
            throw AssistantError.tooLong
        }
    }

    /// Throws what the caller of the assistant gets, and returns only for a context that was too large.
    private static func throwUnlessContextTooLarge(_ error: any Error) throws {
        if error is CancellationError || Task.isCancelled {
            throw CancellationError()
        }
        if let error = error as? LanguageModelSession.ToolCallError {
            throw error.underlyingError
        }
        if case let .error(error) = failure(for: error) {
            throw error
        }
    }
}

// MARK: - Tools

/// The lookups of one answer: what the model received, for the check of its figures, and how often it may ask.
/// A small model can ask for the same reports over and over; each lookup can be a request to the server.
@available(iOS 26.0, *)
final class LookupRecord: Sendable {
    /// Most reports that are looked up for one answer.
    static let maximumLookups = 4
    /// Most calls of a tool in one answer, counting those that were not carried out; the next one ends the answer.
    static let maximumCalls = 8
    /// What a tool answers with instead of a result: for a lookup the model already made, and for one too many.
    static let noMore = "No further data. Answer the question with what you have."

    private struct State {
        /// The lookups in the order they were first asked for.
        var keys: [String] = []
        /// The most rows each was asked for.
        var limits: [String: Int] = [:]
        var texts: [String: String] = [:]
        var calls = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    /// The results the model received, one for each lookup, in the order it first asked for them.
    var texts: [String] { state.withLock { state in state.keys.compactMap { state.texts[$0] } } }

    /// The result of `lookup`, or `noMore` without asking. `key` names what is looked up, without its row count:
    /// asking again for more rows of the same is carried out and takes the place of the shorter result; asking
    /// for as many or fewer is not. Throws `AssistantError.tooLong` for a model that doesn't stop asking.
    func result(for key: String, limit: Int = 1, _ lookup: () async throws -> String) async throws -> String {
        let isCarriedOut = try state.withLock { state in
            state.calls += 1
            guard state.calls <= Self.maximumCalls else {
                throw AssistantError.tooLong
            }
            if let served = state.limits[key] {
                guard limit > served else {
                    return false
                }
            } else {
                guard state.keys.count < Self.maximumLookups else {
                    return false
                }
                state.keys.append(key)
            }
            state.limits[key] = limit
            return true
        }
        guard isCarriedOut else {
            return Self.noMore
        }
        let text = try await lookup()
        state.withLock { $0.texts[key] = text }
        return text
    }
}

/// The reports the model may ask for: `AssistantPrompts.lookupReportIDs`, as words it can choose from.
@available(iOS 26.0, *)
@Generable
enum LookupReport: CaseIterable {
    case pageURLs, entryPages, channelTypes, referringWebsites, searchEngines, campaigns, countries, deviceTypes

    var reportID: String {
        switch self {
        case .pageURLs: "pages.urls"
        case .entryPages: "pages.entry"
        case .channelTypes: "referrers.type"
        case .referringWebsites: "referrers.websites"
        case .searchEngines: "referrers.search"
        case .campaigns: "referrers.campaigns"
        case .countries: "audience.country"
        case .deviceTypes: "devices.type"
        }
    }
}

@available(iOS 26.0, *)
private struct TopRowsTool: Tool {
    let name = "topRows"
    let description = "The top rows of one report, for the website, period and segment of the data."
    let lookup: any StatsLookup
    let record: LookupRecord

    @Generable
    struct Arguments {
        @Guide(description: "The report to read")
        var report: LookupReport
        @Guide(description: "How many rows", .range(1...10))
        var limit: Int
    }

    func call(arguments: Arguments) async throws -> String {
        let reportID = arguments.report.reportID
        let limit = min(max(arguments.limit, 1), AssistantPrompts.maximumLookupRows)
        return try await record.result(for: reportID, limit: limit) {
            try await lookup.topRows(reportID: reportID, limit: limit)
        }
    }
}

@available(iOS 26.0, *)
private struct DailyVisitsTool: Tool {
    let name = "dailyVisits"
    let description = "The visits per day, week or month of the trend chart. It may cover more than the period."
    let lookup: any StatsLookup
    let record: LookupRecord

    @Generable
    struct Arguments {}

    func call(arguments: Arguments) async throws -> String {
        try await record.result(for: name) {
            await lookup.dailyVisits()
        }
    }
}
#endif
