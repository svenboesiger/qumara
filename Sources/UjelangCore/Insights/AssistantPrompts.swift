import Foundation

/// One question and its answer. The assistant is told the one before the current question, nothing older.
public struct AskExchange: Sendable, Equatable {
    public let question: String
    public let answer: String

    public init(question: String, answer: String) {
        self.question = question
        self.answer = answer
    }
}

/// Every text the on-device assistant is given: its instructions, the two prompts, and what its tools answer with.
/// The texts are for the model, not for the screen, so they are English and in no string catalog; the briefing
/// inside a prompt is in the app's language.
public enum AssistantPrompts {
    public static let maximumQuestionCharacters = 300
    public static let maximumPreviousAnswerCharacters = 400
    public static let maximumLookupCharacters = 600
    /// Most rows a lookup answers with.
    public static let maximumLookupRows = 10
    /// Longest label of a row in a lookup, in characters.
    public static let maximumLookupLabelCharacters = 120

    /// The reports the assistant may look up, by their id in `BreakdownCatalog`.
    public static let lookupReportIDs = [
        "pages.urls", "pages.entry", "referrers.type", "referrers.websites",
        "referrers.search", "referrers.campaigns", "audience.country", "devices.type",
    ]

    private static let rules = "You explain website statistics from Matomo to the owner of the website. "
        + "Use only figures from the data and from tool results. Never invent a figure. "
        + "If the data does not answer the question, say so. Answer in at most four sentences. "
        + "Decline anything that is not about this website's statistics."

    /// The rules of every session. For a locale other than US English the locale is named first, in the phrase
    /// Apple documents for it, and the language to answer in last.
    public static func instructions(locale: Locale) -> String {
        guard !Locale.Language(identifier: "en-US").isEquivalent(to: locale.language) else {
            return rules
        }
        var lines = ["The person's locale is \(locale.identifier).", rules]
        let english = Locale(identifier: "en_US")
        if let code = locale.language.languageCode?.identifier, let language = english.localizedString(forLanguageCode: code) {
            lines.append("You MUST respond in \(language).")
        }
        return lines.joined(separator: "\n")
    }

    /// `maximumCharacters` is the briefing's limit, see `SiteBriefing.text(maximumCharacters:)`: whole facts only.
    public static func summaryPrompt(briefing: SiteBriefing, maximumCharacters: Int = 1800) -> String {
        "In two or three sentences, summarise what happened on this website.\n\n"
            + briefing.text(maximumCharacters: maximumCharacters)
    }

    /// The briefing, the exchange before this question when there is one, then the question. The question and the
    /// earlier exchange are cut to their limits and put on one line each; `maximumCharacters` is the briefing's limit.
    public static func questionPrompt(
        _ question: String, briefing: SiteBriefing, previous: AskExchange?, maximumCharacters: Int = 1800
    ) -> String {
        var parts = [briefing.text(maximumCharacters: maximumCharacters)]
        if let previous {
            parts.append(
                "Earlier question: " + cut(previous.question, to: maximumQuestionCharacters) + "\n"
                    + "Earlier answer: " + cut(previous.answer, to: maximumPreviousAnswerCharacters)
            )
        }
        parts.append("Question: " + cut(question, to: maximumQuestionCharacters))
        return parts.joined(separator: "\n\n")
    }

    /// "1. /pricing: 312" lines for the top rows of a report: at most `limit` rows (1 to 10), whole lines only, at
    /// most 600 characters. Empty for a report without rows. The row Matomo folds the rest into is left out.
    public static func lookupText(rows: [RankedRow], limit: Int) -> String {
        let count = min(max(limit, 1), maximumLookupRows)
        let lines = rows.lazy.filter { !$0.isSummaryRow }.prefix(count).enumerated().map { index, row in
            "\(index + 1). \(cut(row.label, to: maximumLookupLabelCharacters)): \(row.value)"
        }
        var text = ""
        for line in lines {
            let next = text.isEmpty ? line : "\n" + line
            guard text.count + next.count <= maximumLookupCharacters else {
                break
            }
            text += next
        }
        return text
    }

    /// "2026-12-18: 412" lines from the trend chart's points, with the server's own keys: days, weeks or months,
    /// whatever the chart shows. When they pass 600 characters the latest are kept, under a first line that says
    /// so ("Latest 36 of 60:"); that line counts towards the 600.
    public static func dailyVisitsText(points: [SparklinePoint]) -> String {
        let all = points.map { "\(cut($0.dateKey, to: 40)): \($0.visits)" }
        let whole = all.joined(separator: "\n")
        guard whole.count > maximumLookupCharacters else {
            return whole
        }
        // Room for the first line with the largest count it can name.
        let budget = maximumLookupCharacters - "Latest \(all.count) of \(all.count):\n".count
        var kept: [String] = []
        var length = 0
        for line in all.reversed() {
            let added = line.count + (kept.isEmpty ? 0 : 1)
            guard length + added <= budget else {
                break
            }
            kept.append(line)
            length += added
        }
        return (["Latest \(kept.count) of \(all.count):"] + kept.reversed()).joined(separator: "\n")
    }

    /// On one line, and at most `limit` characters; a text that is cut ends in "…".
    private static func cut(_ text: String, to limit: Int) -> String {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count > limit ? line.prefix(limit - 1) + "…" : line
    }
}
