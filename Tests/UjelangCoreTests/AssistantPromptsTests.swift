import Foundation
import Testing
@testable import UjelangCore

@Suite struct AssistantPromptsTests {
    private static let rules = "You explain website statistics from Matomo to the owner of the website. "
        + "Use only figures from the data and from tool results. Never invent a figure. "
        + "If the data does not answer the question, say so. Answer in at most four sentences. "
        + "Decline anything that is not about this website's statistics."

    private func row(_ label: String, _ value: Int) -> RankedRow {
        RankedRow(id: label, label: label, value: value)
    }

    private func briefing() -> SiteBriefing {
        let profileID = UUID()
        let snapshot = SiteDashboardSnapshot(
            profileID: profileID,
            siteID: 1,
            range: .preset(.last7),
            summary: VisitsSummary(
                visits: 12_340, uniqueVisitors: 9_870, actionsPerVisit: 2.44, avgTimeOnSiteSeconds: 222,
                bounceRate: FlexiblePercent(48.2)
            ),
            actionsSummary: nil,
            sparkline: [],
            topPages: [row("/pricing", 4_210), row("/blog", 1_980), row("/docs", 1_200)],
            topReferrers: [row("example.org", 640), row("news.example.com", 310)],
            topCountries: [row("Switzerland", 5_100), row("Germany", 3_300)],
            fetchedAt: Date(timeIntervalSince1970: 1_800_000_000),
            previousSummary: VisitsSummary(visits: 11_426)
        )
        return SiteBriefing.make(
            siteName: "Example Shop", rangeTitle: "Last 7 days", segmentName: nil, snapshot: snapshot, movers: nil, goals: nil,
            locale: Locale(identifier: "en_US")
        )
    }

    // MARK: - Instructions

    @Test func instructionsNameLocaleAndLanguageForGerman() {
        let text = AssistantPrompts.instructions(locale: Locale(identifier: "de_CH"))
        #expect(text.hasPrefix("The person's locale is de_CH."))
        #expect(text.hasSuffix("You MUST respond in German."))
        #expect(text == "The person's locale is de_CH.\n\(Self.rules)\nYou MUST respond in German.")

        // Another English than the one of the United States gets both lines, too.
        let british = AssistantPrompts.instructions(locale: Locale(identifier: "en_GB"))
        #expect(british == "The person's locale is en_GB.\n\(Self.rules)\nYou MUST respond in English.")
    }

    @Test func instructionsSkipLocaleLineForUSEnglish() {
        #expect(AssistantPrompts.instructions(locale: Locale(identifier: "en_US")) == Self.rules)
        #expect(AssistantPrompts.instructions(locale: Locale(identifier: "en-US")) == Self.rules)
    }

    // MARK: - Prompts

    @Test func questionPromptCutsQuestionAndEarlierAnswer() throws {
        let briefing = briefing()
        let question = String(repeating: "q", count: 500)
        let previous = AskExchange(question: String(repeating: "p", count: 500), answer: String(repeating: "a", count: 900))

        let prompt = AssistantPrompts.questionPrompt(question, briefing: briefing, previous: previous)
        let lines = prompt.components(separatedBy: "\n")
        #expect(prompt.hasPrefix(briefing.text(maximumCharacters: 1800) + "\n\n"))
        let earlierQuestion = try #require(lines.first { $0.hasPrefix("Earlier question: ") })
        let earlierAnswer = try #require(lines.first { $0.hasPrefix("Earlier answer: ") })
        let asked = try #require(lines.last)
        #expect(earlierQuestion == "Earlier question: " + String(repeating: "p", count: 299) + "…")
        #expect(earlierAnswer == "Earlier answer: " + String(repeating: "a", count: 399) + "…")
        #expect(asked == "Question: " + String(repeating: "q", count: 299) + "…")

        // Short texts stay whole, on one line each; without an earlier exchange there is no line for one.
        let short = AssistantPrompts.questionPrompt(
            "Which page\nwas read most? ", briefing: briefing, previous: AskExchange(question: "How many\nvisits?", answer: "12,340\nvisits.")
        )
        #expect(short == briefing.text() + "\n\nEarlier question: How many visits?\nEarlier answer: 12,340 visits.\n\nQuestion: Which page was read most?")
        let first = AssistantPrompts.questionPrompt("Which page was read most?", briefing: briefing, previous: nil)
        #expect(first == briefing.text() + "\n\nQuestion: Which page was read most?")
        #expect(!first.contains("Earlier"))

        // The limit is the briefing's: the retry after a prompt that was too long sends fewer facts.
        let tight = AssistantPrompts.questionPrompt("Why?", briefing: briefing, previous: nil, maximumCharacters: 120)
        #expect(tight == briefing.text(maximumCharacters: 120) + "\n\nQuestion: Why?")
        #expect(briefing.text(maximumCharacters: 120).count < briefing.text().count)
    }

    @Test func summaryPromptHoldsWholeFactsOnly() throws {
        let briefing = briefing()
        let lead = "In two or three sentences, summarise what happened on this website."
        #expect(AssistantPrompts.summaryPrompt(briefing: briefing) == lead + "\n\n" + briefing.text(maximumCharacters: 1800))

        let prompt = AssistantPrompts.summaryPrompt(briefing: briefing, maximumCharacters: 150)
        let lines = prompt.components(separatedBy: "\n")
        #expect(Array(lines.prefix(4)) == [lead, "", "Site: Example Shop", "Period: Last 7 days"])
        let facts = lines.dropFirst(4)
        #expect(!facts.isEmpty)
        #expect(facts.count < briefing.facts.count)
        // Each line is one whole fact, in the briefing's order: none is cut.
        #expect(Array(facts) == briefing.facts.prefix(facts.count).map { "- " + $0.text })
        #expect(prompt.count <= lead.count + 2 + 150)
    }

    // MARK: - Lookup texts

    @Test func lookupTextCapsRowsAndLength() throws {
        let rows = (1...14).map { row("/page-\($0)", 1_000 - $0) }
        #expect(AssistantPrompts.lookupText(rows: Array(rows.prefix(2)), limit: 5) == "1. /page-1: 999\n2. /page-2: 998")
        #expect(AssistantPrompts.lookupText(rows: rows, limit: 3).components(separatedBy: "\n").count == 3)
        // Never more than ten rows, never fewer than one, whatever the model asks for.
        #expect(AssistantPrompts.lookupText(rows: rows, limit: 50).components(separatedBy: "\n").count == 10)
        #expect(AssistantPrompts.lookupText(rows: rows, limit: 0) == "1. /page-1: 999")
        #expect(AssistantPrompts.lookupText(rows: [], limit: 5) == "")

        // Whole lines only, up to 600 characters; a long label is cut, a line break in one starts no line.
        let long = (1...10).map { row(String(repeating: "x", count: 70) + "\n\($0)", $0 * 100) }
        let text = AssistantPrompts.lookupText(rows: long, limit: 10)
        let lines = text.components(separatedBy: "\n")
        #expect(text.count <= AssistantPrompts.maximumLookupCharacters)
        #expect(lines.count == 7)
        #expect(lines.allSatisfy { $0.wholeMatch(of: /\d+\. x{70} \d+: \d+/) != nil })
        let endless = AssistantPrompts.lookupText(rows: [row(String(repeating: "y", count: 2_000), 12)], limit: 1)
        #expect(endless == "1. " + String(repeating: "y", count: 119) + "…: 12")

        // The row Matomo folds the rest into is no entry of the ranking.
        #expect(AssistantPrompts.lookupText(rows: [row("Others", 900), row("/a", 40)], limit: 5) == "1. /a: 40")
    }

    @Test func dailyVisitsTextKeepsTheLatestDays() {
        let points = (1...60).map { SparklinePoint(dateKey: String(format: "2026-%02d-%02d", ($0 - 1) / 30 + 11, ($0 - 1) % 30 + 1), visits: 400 + $0) }
        #expect(AssistantPrompts.dailyVisitsText(points: Array(points.prefix(2))) == "2026-11-01: 401\n2026-11-02: 402")
        #expect(AssistantPrompts.dailyVisitsText(points: []) == "")

        let text = AssistantPrompts.dailyVisitsText(points: points)
        let lines = text.components(separatedBy: "\n")
        #expect(text.count <= AssistantPrompts.maximumLookupCharacters)
        // The model is told that it sees the end of a longer list; that line is part of the 600 characters.
        #expect(lines.first == "Latest 36 of 60:")
        #expect(lines.count == 37)
        #expect(lines.last == "2026-12-30: 460")
        #expect(lines[1] == "2026-11-25: 425")

        // Nothing is said when nothing is cut: 37 lines are 591 characters.
        let fitting = AssistantPrompts.dailyVisitsText(points: Array(points.prefix(37)))
        #expect(fitting.count == 591)
        #expect(fitting.components(separatedBy: "\n").count == 37)
        #expect(fitting.hasPrefix("2026-11-01: 401\n"))
        #expect(AssistantPrompts.dailyVisitsText(points: Array(points.prefix(38))).hasPrefix("Latest 36 of 38:\n2026-11-03: 403\n"))
    }

    @Test func lookupReportsAreInTheCatalog() {
        #expect(AssistantPrompts.lookupReportIDs.count == 8)
        for id in AssistantPrompts.lookupReportIDs {
            #expect(BreakdownCatalog.descriptor(id: id) != nil, "\(id)")
        }
    }
}
