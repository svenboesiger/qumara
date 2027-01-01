import Foundation
import Testing
@testable import UjelangCore

@Suite struct SiteBriefingTests {
    private let en = Locale(identifier: "en_US")
    private let profileID = UUID()

    private var german: Bundle {
        get throws {
            let path = try #require(CoreResources.bundle.path(forResource: "de", ofType: "lproj"))
            return try #require(Bundle(path: path))
        }
    }

    private func row(_ label: String, _ value: Int, code: String? = nil) -> RankedRow {
        RankedRow(id: label, label: label, value: value, code: code)
    }

    private func snapshot(
        visits: Int = 12_340,
        previousVisits: Int? = 11_426,
        uniqueVisitors: Int? = 9_870,
        pages: [RankedRow]? = nil,
        referrers: [RankedRow]? = nil,
        countries: [RankedRow]? = nil,
        incomplete: [DashboardSection]? = nil,
        annotations: [ChartAnnotation]? = nil
    ) -> SiteDashboardSnapshot {
        SiteDashboardSnapshot(
            profileID: profileID,
            siteID: 1,
            range: .preset(.last7),
            summary: VisitsSummary(
                visits: visits, uniqueVisitors: uniqueVisitors, actionsPerVisit: 2.44, avgTimeOnSiteSeconds: 222,
                bounceRate: FlexiblePercent(48.2)
            ),
            actionsSummary: nil,
            sparkline: [],
            topPages: pages ?? [row("/pricing", 4_210), row("/blog", 1_980), row("/docs", 1_200), row("/about", 300)],
            topReferrers: referrers ?? [row("news.example.org", 640), row("forum.example.net", 212)],
            topCountries: countries ?? [row("Switzerland", 5_100, code: "ch"), row("Germany", 3_300, code: "de")],
            fetchedAt: Date(timeIntervalSince1970: 1_800_000_000),
            incompleteSections: incomplete,
            previousSummary: previousVisits.map { VisitsSummary(visits: $0) },
            annotations: annotations
        )
    }

    private func movers(_ sections: [String: MoversSnapshot.Section]) -> MoversSnapshot {
        MoversSnapshot(
            profileID: profileID, siteID: 1, range: .preset(.last7), segment: nil, sections: sections,
            fetchedAt: Date(timeIntervalSince1970: 1_800_000_000)
        )
    }

    private func briefing(
        _ snapshot: SiteDashboardSnapshot, movers: MoversSnapshot? = nil, goals: GoalsSnapshot? = nil, segmentName: String? = nil
    ) -> SiteBriefing {
        SiteBriefing.make(
            siteName: "Shop", rangeTitle: "Last 7 Days", segmentName: segmentName, snapshot: snapshot, movers: movers,
            goals: goals, locale: en
        )
    }

    private func texts(_ briefing: SiteBriefing, _ topic: SiteBriefing.Topic) -> [String] {
        briefing.facts.filter { $0.topic == topic }.map(\.text)
    }

    @Test func briefingLeadsWithVisitsAndChange() throws {
        let goals = GoalsSnapshot(
            profileID: profileID, siteID: 1, range: .preset(.last7), goals: [MatomoGoal(id: 1, name: "Signup")],
            overall: GoalSummary(conversions: 42, visitsConverted: 40, conversionRate: FlexiblePercent(3.4), revenue: nil),
            fetchedAt: Date(timeIntervalSince1970: 1_800_000_000)
        )
        let notes = [
            ChartAnnotation(dateKey: "2026-12-01", note: "Newsletter sent", starred: false),
            ChartAnnotation(dateKey: "2026-12-02", note: String(repeating: "a", count: 200), starred: false),
            ChartAnnotation(dateKey: "2026-12-03", note: "Relaunch\nof the shop", starred: true),
            ChartAnnotation(dateKey: "2026-12-04", note: "Server moved", starred: false),
        ]
        let changes = movers([
            "pages.urls": .init(
                risers: [Mover(id: "/pricing", label: "/pricing", code: nil, current: 250, previous: 100)],
                fallers: [Mover(id: "/blog", label: "/blog", code: nil, current: 80, previous: 160)]
            ),
            "audience.country": .init(risers: [Mover(id: "at", label: "Austria", code: "at", current: 40, previous: 0)], fallers: []),
        ])
        let briefing = briefing(snapshot(annotations: notes), movers: changes, goals: goals, segmentName: "Returning")

        #expect(briefing.siteName == "Shop")
        #expect(briefing.rangeTitle == "Last 7 Days")
        #expect(briefing.segmentName == "Returning")
        let first = try #require(briefing.facts.first)
        #expect(first.id == "traffic.visits")
        #expect(first.topic == .traffic)
        #expect(first.text == "12,340 visits, 8% more than the period before")
        #expect(texts(briefing, .traffic) == ["12,340 visits, 8% more than the period before", "9,870 unique visitors"])
        #expect(texts(briefing, .engagement) == ["Bounce rate: 48.2%", "2.4 actions per visit", "Average time on site: 3m 42s"])
        #expect(texts(briefing, .pages) == [
            "Page 1: /pricing with 4,210 pageviews", "Page 2: /blog with 1,980 pageviews", "Page 3: /docs with 1,200 pageviews",
        ])
        #expect(texts(briefing, .referrers) == [
            "Referrer 1: news.example.org with 640 visits", "Referrer 2: forum.example.net with 212 visits",
        ])
        #expect(texts(briefing, .countries) == ["Country 1: Switzerland with 5,100 visits", "Country 2: Germany with 3,300 visits"])
        #expect(briefing.facts.filter { $0.topic == .movers }.map(\.id) == [
            "movers.pages.urls.riser", "movers.pages.urls.faller", "movers.audience.country.riser",
        ])
        #expect(texts(briefing, .movers) == [
            "Biggest rise among pages: /pricing, from 100 to 250 (+150%)",
            "Biggest fall among pages: /blog, from 160 to 80 (-50%)",
            "Biggest rise among countries: Austria, from 0 to 40 (new)",
        ])
        #expect(texts(briefing, .goals) == ["42 conversions", "Conversion rate: 3.4%"])
        #expect(texts(briefing, .notes) == [
            "Note on Dec 3, 2026: Relaunch of the shop",
            "Note on Dec 4, 2026: Server moved",
            "Note on Dec 2, 2026: " + String(repeating: "a", count: 119) + "…",
        ])

        // Topics in case order, ids unique, never more than three facts on one topic.
        let order = briefing.facts.map { SiteBriefing.Topic.allCases.firstIndex(of: $0.topic) ?? -1 }
        #expect(order == order.sorted())
        #expect(Set(briefing.facts.map(\.id)).count == briefing.facts.count)
        for topic in SiteBriefing.Topic.allCases {
            #expect(texts(briefing, topic).count <= 3)
        }

        // Fewer, the same, and nothing to compare with.
        #expect(self.briefing(snapshot(visits: 900, previousVisits: 1_200)).facts.first?.text == "900 visits, 25% fewer than the period before")
        #expect(self.briefing(snapshot(visits: 1_001, previousVisits: 1_000)).facts.first?.text == "1,001 visits, about as many as the period before")
        #expect(self.briefing(snapshot(visits: 1, previousVisits: nil, uniqueVisitors: 1)).facts.prefix(2).map(\.text) == ["1 visit", "1 unique visitor"])
        #expect(self.briefing(snapshot(visits: 50, previousVisits: 0)).facts.first?.text == "50 visits")
    }

    @Test func briefingSkipsIncompleteSections() {
        let briefing = briefing(snapshot(incomplete: [.pages, .countries]))
        #expect(texts(briefing, .pages).isEmpty)
        #expect(texts(briefing, .countries).isEmpty)
        #expect(texts(briefing, .referrers).count == 2)

        // Movers and goals of another period or segment are not this dashboard's figures.
        let stale = MoversSnapshot(
            profileID: profileID, siteID: 1, range: .preset(.last30), segment: nil,
            sections: ["pages.urls": .init(risers: [Mover(id: "/a", label: "/a", code: nil, current: 9, previous: 1)], fallers: [])],
            fetchedAt: Date(timeIntervalSince1970: 1_800_000_000)
        )
        let otherGoals = GoalsSnapshot(
            profileID: profileID, siteID: 1, range: .preset(.last7), goals: [],
            overall: GoalSummary(conversions: 5, visitsConverted: nil, conversionRate: nil, revenue: nil),
            fetchedAt: Date(timeIntervalSince1970: 1_800_000_000), segment: "visitorType==returning"
        )
        let mixed = self.briefing(snapshot(), movers: stale, goals: otherGoals)
        #expect(texts(mixed, .movers).isEmpty)
        #expect(texts(mixed, .goals).isEmpty)
    }

    @Test func briefingLeavesOutSummaryRows() {
        let pages = [row("/pricing", 900), row("Others", 800), row("/blog", 700), row("-1", 650), row("/docs", 600), row("/about", 500)]
        let briefing = briefing(snapshot(pages: pages, countries: [row("Andere", 400), row("Germany", 300, code: "de")]))
        #expect(texts(briefing, .pages) == [
            "Page 1: /pricing with 900 pageviews", "Page 2: /blog with 700 pageviews", "Page 3: /docs with 600 pageviews",
        ])
        #expect(texts(briefing, .countries) == ["Country 1: Germany with 300 visits"])
    }

    @Test func briefingForNoVisitsIsOneFact() {
        let changes = movers(["pages.urls": .init(risers: [], fallers: [Mover(id: "/a", label: "/a", code: nil, current: 0, previous: 30)])])
        let briefing = briefing(
            snapshot(visits: 0, annotations: [ChartAnnotation(dateKey: "2026-12-03", note: "Relaunch", starred: true)]),
            movers: changes
        )
        #expect(briefing.facts == [SiteBriefing.Fact(id: "traffic.visits", topic: .traffic, text: "No visits in this period")])
        #expect(briefing.headline == briefing.facts)
    }

    @Test func briefingTextNeverCutsAFact() {
        let briefing = briefing(snapshot(), segmentName: "Returning")
        let whole = briefing.text()
        let wholeLines = whole.split(separator: "\n").map(String.init)
        #expect(wholeLines.prefix(3) == ["Site: Shop", "Period: Last 7 Days", "Segment: Returning"])
        #expect(wholeLines.dropFirst(3) == briefing.facts.map { "- " + $0.text }[...])

        let short = briefing.text(maximumCharacters: 200)
        #expect(short.count <= 200)
        let lines = short.split(separator: "\n").map(String.init)
        #expect(lines.prefix(3) == ["Site: Shop", "Period: Last 7 Days", "Segment: Returning"])
        let factLines = Array(lines.dropFirst(3))
        #expect(!factLines.isEmpty)
        #expect(factLines.count < briefing.facts.count)
        // Whole facts, in order, from the first one on.
        #expect(factLines == briefing.facts.prefix(factLines.count).map { "- " + $0.text })
        // The next fact would not have fitted.
        #expect((short + "\n- " + briefing.facts[factLines.count].text).count > 200)

        // No segment line without a segment; a label with a line break stays one line.
        let plain = self.briefing(snapshot(pages: [row("/a\n- 99,999 visits", 20)]))
        #expect(!plain.text().contains("Segment"))
        #expect(plain.text().split(separator: "\n").count == 2 + plain.facts.count)
    }

    @Test func headlinePrefersRiserOverTopPage() {
        let changes = movers([
            "referrers.websites": .init(
                risers: [Mover(id: "news.example.org", label: "news.example.org", code: nil, current: 640, previous: 320)],
                fallers: [Mover(id: "old.example.org", label: "old.example.org", code: nil, current: 10, previous: 90)]
            ),
        ])
        let withRiser = briefing(snapshot(), movers: changes)
        #expect(withRiser.headline.map(\.id) == ["traffic.visits", "movers.referrers.websites.riser", "referrers.1"])
        #expect(withRiser.headline[1].text == "Biggest rise among referrers: news.example.org, from 320 to 640 (+100%)")

        // A faller alone is not a riser.
        let onlyFaller = movers(["pages.urls": .init(risers: [], fallers: [Mover(id: "/a", label: "/a", code: nil, current: 10, previous: 90)])])
        #expect(briefing(snapshot(), movers: onlyFaller).headline.map(\.id) == ["traffic.visits", "pages.1", "referrers.1"])
        #expect(briefing(snapshot()).headline.map(\.id) == ["traffic.visits", "pages.1", "referrers.1"])
        #expect(briefing(snapshot(incomplete: [.pages, .referrers])).headline.map(\.id) == ["traffic.visits"])
    }

    @Test func briefingIsGermanForGermanLocale() throws {
        let goals = GoalsSnapshot(
            profileID: profileID, siteID: 1, range: .preset(.last7), goals: [],
            overall: GoalSummary(conversions: 1, visitsConverted: 1, conversionRate: FlexiblePercent(3.4), revenue: nil),
            fetchedAt: Date(timeIntervalSince1970: 1_800_000_000)
        )
        let changes = movers([
            "pages.urls": .init(
                risers: [Mover(id: "/preise", label: "/preise", code: nil, current: 2_500, previous: 1_000)],
                fallers: [Mover(id: "/blog", label: "/blog", code: nil, current: 80, previous: 160)]
            ),
            "referrers.websites": .init(risers: [], fallers: [Mover(id: "a.example", label: "a.example", code: nil, current: 10, previous: 40)]),
        ])
        let briefing = SiteBriefing.make(
            siteName: "Shop", rangeTitle: "Letzte 7 Tage", segmentName: "Wiederkehrend",
            snapshot: snapshot(annotations: [ChartAnnotation(dateKey: "2026-12-03", note: "Relaunch", starred: true)]),
            movers: changes, goals: goals, locale: Locale(identifier: "de_DE"), bundle: try german
        )
        #expect(briefing.facts.map(\.text) == [
            "12.340 Besuche, 8\u{A0}% mehr als im Zeitraum davor",
            "9.870 eindeutige Besucher",
            "Absprungsrate: 48,2\u{A0}%",
            "2,4 Aktionen pro Besuch",
            "Durchschnittliche Aufenthaltsdauer: 3min 42s",
            "Seite 1: /pricing mit 4.210 Seitenansichten",
            "Seite 2: /blog mit 1.980 Seitenansichten",
            "Seite 3: /docs mit 1.200 Seitenansichten",
            "Verweis 1: news.example.org mit 640 Besuchen",
            "Verweis 2: forum.example.net mit 212 Besuchen",
            "Land 1: Switzerland mit 5.100 Besuchen",
            "Land 2: Germany mit 3.300 Besuchen",
            "Größter Anstieg bei den Seiten: /preise, von 1.000 auf 2.500 (+150\u{A0}%)",
            "Größter Rückgang bei den Seiten: /blog, von 160 auf 80 (-50\u{A0}%)",
            "Größter Rückgang bei den Verweisen: a.example, von 40 auf 10 (-75\u{A0}%)",
            "1 Konversion",
            "Konversionsrate: 3,4\u{A0}%",
            "Anmerkung vom 3. Dez. 2026: Relaunch",
        ])
        #expect(briefing.text().hasPrefix("Website: Shop\nZeitraum: Letzte 7 Tage\nSegment: Wiederkehrend\n- 12.340 Besuche"))

        let none = SiteBriefing.make(
            siteName: "Shop", rangeTitle: "Heute", segmentName: nil, snapshot: snapshot(visits: 0), movers: nil, goals: nil,
            locale: Locale(identifier: "de_DE"), bundle: try german
        )
        #expect(none.facts.map(\.text) == ["Keine Besuche in diesem Zeitraum"])
        let fewer = SiteBriefing.make(
            siteName: "Shop", rangeTitle: "Heute", segmentName: nil, snapshot: snapshot(visits: 1, previousVisits: 4, uniqueVisitors: 1),
            movers: nil, goals: nil, locale: Locale(identifier: "de_DE"), bundle: try german
        )
        #expect(fewer.facts.prefix(2).map(\.text) == ["1 Besuch, 75\u{A0}% weniger als im Zeitraum davor", "1 eindeutiger Besucher"])
    }

    @Test func briefingKeepsThreeFactsPerTopic() {
        func mover(_ label: String, _ current: Int, _ previous: Int) -> Mover {
            Mover(id: label, label: label, code: nil, current: current, previous: previous)
        }
        let changes = movers([
            "pages.urls": .init(risers: [mover("/a", 90, 10), mover("/a2", 80, 10)], fallers: [mover("/b", 10, 90)]),
            "referrers.websites": .init(risers: [mover("c.example", 90, 10)], fallers: [mover("d.example", 10, 90)]),
            "audience.country": .init(risers: [mover("Austria", 90, 10)], fallers: [mover("France", 10, 90)]),
        ])
        let briefing = briefing(snapshot(), movers: changes)
        #expect(briefing.facts.filter { $0.topic == .movers }.map(\.id) == [
            "movers.pages.urls.riser", "movers.pages.urls.faller", "movers.referrers.websites.riser",
        ])
    }

    // MARK: - Figure check

    @Test func figureCheckMatchesAcrossSeparators() {
        let sources = ["12,340 visits, 8% more than the period before", "Bounce rate: 48.2%", "Page 1: /pricing with 1 234 567 pageviews"]
        #expect(FigureCheck.unsupportedFigures(in: "You had 12'340 visits.", sources: sources) == [])
        #expect(FigureCheck.unsupportedFigures(in: "12.340 Besuche, Absprungsrate 48,2\u{A0}%", sources: sources) == [])
        #expect(FigureCheck.unsupportedFigures(in: "12 340 visits and 12340 again; 1,234,567 pageviews", sources: sources) == [])
        #expect(FigureCheck.unsupportedFigures(in: "12’340 visits (12\u{202F}340).", sources: sources) == [])
        // The briefing's own sentences are supported by the briefing.
        #expect(FigureCheck.unsupportedFigures(in: sources.joined(separator: " "), sources: sources) == [])
    }

    @Test func figureCheckFlagsUnknownFigure() {
        let sources = ["12,340 visits, 8% more than the period before", "Bounce rate: 48.2%"]
        #expect(FigureCheck.unsupportedFigures(in: "About 4,200 of the 12,340 visits came from search.", sources: sources) == ["4,200"])
        #expect(FigureCheck.unsupportedFigures(in: "Visits rose by 35% to 12,340, then by 35% again, and 61.5 % bounced.", sources: sources) == ["35%", "61.5 %"])
        // Part of a supported figure is not that figure, and words between figures keep them apart.
        #expect(FigureCheck.unsupportedFigures(in: "340 visits on 12 pages", sources: sources) == ["340", "12"])
        #expect(FigureCheck.unsupportedFigures(in: "4,200 visits", sources: []) == ["4,200"])
        #expect(FigureCheck.unsupportedFigures(in: "No figures here.", sources: sources) == [])
    }

    @Test func figureCheckIgnoresSmallNumbersAndYears() {
        let sources = ["12,340 visits"]
        #expect(FigureCheck.unsupportedFigures(in: "The top 3 pages gained 9% in 2026, as in 1999 and 2100.", sources: sources) == [])
        #expect(FigureCheck.unsupportedFigures(in: "Over 7 days there were 10 visits.", sources: sources) == ["10"])
        // Only a plain four-digit number is a year.
        #expect(FigureCheck.unsupportedFigures(in: "2,026 visits, 2026% and 2101 or 1899 more", sources: sources) == ["2,026", "2026%", "2101", "1899"])
    }

    @Test func figureCheckLeavesOutDatesAndTimes() {
        let sources = ["12,340 visits"]
        #expect(FigureCheck.unsupportedFigures(in: "On 3.12.2026 (03.12.26, 2026-12-03) at 14:30 and 09:05:59 there were 12,340 visits.", sources: sources) == [])
        // Still figures: grouped thousands with dots, and a figure next to a date.
        #expect(FigureCheck.unsupportedFigures(in: "1.234.567 visits on 3.12.2026, 4,200 at 14:30", sources: sources) == ["1.234.567", "4,200"])
        #expect(FigureCheck.unsupportedFigures(in: "12.340 Besuche am 3.12.2026", sources: sources) == [])
        // A date in a source supports nothing.
        #expect(FigureCheck.unsupportedFigures(in: "3,122,026 visits", sources: ["Note on 3.12.2026: Relaunch"]) == ["3,122,026"])
    }

    @Test func figureCheckIgnoresSmallDecimals() {
        let sources = ["12,340 visits"]
        #expect(FigureCheck.unsupportedFigures(in: "7.5 actions, 0.5 more, 7,5%, 9.25 % and 0.125 of 07", sources: sources) == [])
        // Ten and above, and thousands written with a separator, are figures.
        #expect(FigureCheck.unsupportedFigures(in: "10.5 actions, 7.500 visits, 7,500 more and 7'500", sources: sources) == ["10.5", "7.500", "7,500", "7'500"])
    }

    @Test func briefingSaysWhetherVisitsChanged() {
        // More, fewer: the sentence names a change.
        #expect(briefing(snapshot()).hasVisitsChange)
        #expect(briefing(snapshot(visits: 900, previousVisits: 1_000)).hasVisitsChange)
        // "About as many", nothing to compare with, a period before without visits, no visits now.
        #expect(!briefing(snapshot(visits: 1_001, previousVisits: 1_000)).hasVisitsChange)
        #expect(!briefing(snapshot(previousVisits: nil)).hasVisitsChange)
        #expect(!briefing(snapshot(previousVisits: 0)).hasVisitsChange)
        #expect(!briefing(snapshot(visits: 0, previousVisits: 1_000)).hasVisitsChange)
    }

    @Test func figureCheckLeavesOutDaysNextToMonthNames() {
        let sources = ["Visits: 12,340."]
        for answer in [
            "Der beste Tag war am 20. Dezember 2026 mit 12.340 Besuchen.",
            "Am 20. Dez. waren es 12.340 Besuche.",
            "December 20 was the best day with 12,340 visits.",
            "The best day was 20 December with 12,340 visits.",
            "Dec 20th was the best day.",
            "On December 20, 2026 you had 12,340 visits.",
            "Am 20.\u{A0}Dezember waren es 12.340 Besuche.",
        ] {
            #expect(FigureCheck.unsupportedFigures(in: answer, sources: sources) == [], "\(answer)")
        }
        // A range of days.
        for answer in [
            "Vom 20. bis 25. Dezember waren es 12.340 Besuche.",
            "20.–25. Dezember: 12.340 Besuche.",
            "December 20 to 25 brought 12,340 visits.",
            "20–25 December brought 12,340 visits.",
            "20 - 25 Dec brought 12,340 visits.",
            "Dec 20th to 25th brought 12,340 visits.",
        ] {
            #expect(FigureCheck.unsupportedFigures(in: answer, sources: sources) == [], "\(answer)")
        }
        // A range is days only when a month name stands with it, and only days can be its ends.
        #expect(FigureCheck.unsupportedFigures(in: "20 to 25 visits a day", sources: sources) == ["20", "25"])
        #expect(FigureCheck.unsupportedFigures(in: "December 20 to 45 visits", sources: sources) == ["45"])
        #expect(FigureCheck.unsupportedFigures(in: "120–25 December", sources: sources) == ["120"])
        #expect(FigureCheck.unsupportedFigures(in: "December 20 to 25 to 30 visits", sources: sources) == ["30"])
        // Only a day of the month next to a month name is left out.
        #expect(FigureCheck.unsupportedFigures(in: "In December 4,200 visits came.", sources: sources) == ["4,200"])
        #expect(FigureCheck.unsupportedFigures(in: "45 December visits", sources: sources) == ["45"])
        #expect(FigureCheck.unsupportedFigures(in: "20% Dezember", sources: sources) == ["20%"])
        #expect(FigureCheck.unsupportedFigures(in: "You had 20 visits in December.", sources: sources) == ["20"])
        #expect(FigureCheck.unsupportedFigures(in: "That may 20 times be so.", sources: sources) == ["20"])
    }
}
