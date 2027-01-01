import Foundation
import UjelangCore

/// Whether questions can be answered on this device, and if not, why.
enum AssistantAvailability: Equatable {
    case available
    /// Before iOS 26.
    case systemTooOld
    case deviceNotEligible
    /// Apple Intelligence is turned off in Settings.
    case turnedOff
    /// The model is still downloading, or the system gives a reason this version doesn't know.
    case notReady
    case languageNotSupported
}

enum AssistantError: Error, Equatable {
    /// The model declined, or its guardrails stopped the question or the answer.
    case refused
    case languageNotSupported
    /// The prompt didn't fit the model, also not with the shorter briefing, or the model kept asking for data
    /// instead of answering.
    case tooLong
    case unavailable
}

struct AssistantAnswer: Equatable {
    let text: String
    /// The briefing text and every lookup result the model received: what the figures of `text` are checked against.
    let sources: [String]
}

/// Writes about a site's figures. The model behind it runs on the device; nothing is sent anywhere.
protocol StatsAssistant: Sendable {
    var availability: AssistantAvailability { get }

    /// Two or three sentences about the briefing. Throws `AssistantError`.
    func summary(of briefing: SiteBriefing, locale: Locale) async throws -> String

    /// Throws `AssistantError`, or the error of a `lookup` that failed.
    /// - Parameter previous: the exchange before this question; nothing older is carried over.
    func answer(
        _ question: String, briefing: SiteBriefing, lookup: any StatsLookup, previous: AskExchange?, locale: Locale
    ) async throws -> AssistantAnswer
}

enum AssistantFactory {
    /// The on-device assistant from iOS 26 on; before that, and where the SDK has no model, one that is unavailable.
    static func make() -> any StatsAssistant {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            return FoundationModelsAssistant()
        }
        #endif
        return UnavailableAssistant(availability: .systemTooOld)
    }
}

struct UnavailableAssistant: StatsAssistant {
    let availability: AssistantAvailability

    func summary(of briefing: SiteBriefing, locale: Locale) async throws -> String {
        throw AssistantError.unavailable
    }

    func answer(
        _ question: String, briefing: SiteBriefing, lookup: any StatsLookup, previous: AskExchange?, locale: Locale
    ) async throws -> AssistantAnswer {
        throw AssistantError.unavailable
    }
}

/// Fixed answers, for tests and snapshots.
struct StubAssistant: StatsAssistant {
    var availability: AssistantAvailability = .available
    var summary = "Visits rose this week. Most of them read the pricing page."
    var answer = AssistantAnswer(text: "The pricing page was read most.", sources: [])
    /// When set, both calls throw it.
    var error: AssistantError?

    func summary(of briefing: SiteBriefing, locale: Locale) async throws -> String {
        if let error {
            throw error
        }
        return summary
    }

    func answer(
        _ question: String, briefing: SiteBriefing, lookup: any StatsLookup, previous: AskExchange?, locale: Locale
    ) async throws -> AssistantAnswer {
        if let error {
            throw error
        }
        return answer
    }
}
