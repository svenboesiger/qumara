import CoreGraphics
import Foundation
import PDFKit
import UjelangCore
import XCTest
@testable import Ujelang

/// The PDF report: which pages it has, its paper, that its text is text, and that it is made from what the
/// dashboard shows.
@MainActor
final class ReportTests: XCTestCase {
    nonisolated private static let now = ISO8601DateFormatter().date(from: "2026-12-17T12:00:00Z")!
    private static let site = DemoDataProvider.sites[0]
    private static let swiss = Locale(identifier: "de_CH")
    /// The zone the tests read the footer's days in: `now` is noon of Dec 17 there, whatever the machine's own zone.
    private static let utc = TimeZone(secondsFromGMT: 0)!

    /// The demo's first site with its goals and movers, as its dashboard would show them.
    private func demoContent(range: DashboardRange = .preset(.last7), options: ReportOptions = ReportOptions()) -> ReportContent {
        let snapshot = DemoDataProvider.dashboardSnapshot(siteID: Self.site.id, range: range, now: Self.now)
        let goals = DemoDataProvider.goalsSnapshot(siteID: Self.site.id, range: range, now: Self.now)
        let movers = DemoDataProvider.movers(siteID: Self.site.id, range: range, now: Self.now)
        return content(snapshot: snapshot, goals: goals, movers: movers, options: options)
    }

    private func content(
        snapshot: SiteDashboardSnapshot, goals: GoalsSnapshot? = nil, movers: MoversSnapshot? = nil,
        options: ReportOptions = ReportOptions()
    ) -> ReportContent {
        let title = snapshot.range.title(locale: Locale(identifier: "en_US"))
        return ReportContent(
            siteName: Self.site.name, host: Self.site.displayHost, rangeTitle: title, siteID: Self.site.id, snapshot: snapshot,
            goals: goals, movers: movers,
            briefing: SiteBriefing.make(
                siteName: Self.site.name, rangeTitle: title, segmentName: nil, snapshot: snapshot, movers: movers,
                goals: goals, locale: Locale(identifier: "en_US")
            ),
            options: options, createdAt: Self.now
        )
    }

    /// A dashboard with visits and a trend, and the lists given.
    private func snapshot(
        pages: [RankedRow] = [], referrers: [RankedRow] = [], countries: [RankedRow] = [],
        incomplete: [DashboardSection]? = nil
    ) -> SiteDashboardSnapshot {
        SiteDashboardSnapshot(
            profileID: DemoDataProvider.demoProfileID, siteID: Self.site.id, range: .preset(.last7),
            summary: VisitsSummary(visits: 1_240, uniqueVisitors: 980, actions: 3_100, pageviews: 2_900),
            actionsSummary: nil,
            sparkline: (11...17).map { SparklinePoint(id: "2026-12-\($0)", dateKey: "2026-12-\($0)", visits: 100 + $0 * 10) },
            topPages: pages, topReferrers: referrers, topCountries: countries, fetchedAt: Self.now,
            incompleteSections: incomplete, previousSummary: VisitsSummary(visits: 1_000)
        )
    }

    private func document(_ data: Data?) throws -> CGPDFDocument {
        let provider = try XCTUnwrap(CGDataProvider(data: try XCTUnwrap(data) as CFData))
        return try XCTUnwrap(CGPDFDocument(provider))
    }

    private func pageTexts(_ data: Data?) throws -> [String] {
        let document = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(data)))
        return (0 ..< document.pageCount).map { document.page(at: $0)?.string ?? "" }
    }

    // MARK: - Pages

    func testReportHasOnlyTheOverviewPageWithoutListsGoalsOrChanges() {
        XCTAssertEqual(ReportRenderer.pages(for: content(snapshot: snapshot())), [.overview])

        // Goals of a site without goals, and a card on which nothing moved, make no page either.
        let noGoals = GoalsSnapshot(
            profileID: DemoDataProvider.demoProfileID, siteID: Self.site.id, range: .preset(.last7), goals: [], overall: nil,
            fetchedAt: Self.now
        )
        let nothingMoved = MoversSnapshot(
            profileID: DemoDataProvider.demoProfileID, siteID: Self.site.id, range: .preset(.last7), segment: nil,
            sections: ["pages.urls": MoversSnapshot.Section(risers: [], fallers: [])], fetchedAt: Self.now
        )
        XCTAssertEqual(ReportRenderer.pages(for: content(snapshot: snapshot(), goals: noGoals, movers: nothingMoved)), [.overview])

        // The row the server folds the rest into is no row of a list, and a list whose request failed is left out.
        let others = RankedRow(id: "others", label: "Others", value: 40)
        XCTAssertEqual(ReportRenderer.pages(for: content(snapshot: snapshot(pages: [others]))), [.overview])
        let page = RankedRow(id: "https://example.com/", label: "/", value: 400)
        XCTAssertEqual(ReportRenderer.pages(for: content(snapshot: snapshot(pages: [page], incomplete: [.pages]))), [.overview])
        XCTAssertEqual(ReportRenderer.pages(for: content(snapshot: snapshot(pages: [page]))), [.overview, .lists])
    }

    func testReportPagesFollowTheSwitches() {
        var report = demoContent()
        XCTAssertEqual(ReportRenderer.pages(for: report), [.overview, .lists, .goalsAndChanges])
        XCTAssertFalse(report.summaryFacts.isEmpty)

        report.options.includesLists = false
        XCTAssertEqual(ReportRenderer.pages(for: report), [.overview, .goalsAndChanges])

        // The third page stays for the part that is left on it.
        report.options = ReportOptions(includesGoals: false)
        XCTAssertEqual(ReportRenderer.pages(for: report), [.overview, .lists, .goalsAndChanges])
        XCTAssertNil(report.goalSummary)
        XCTAssertFalse(report.changes.isEmpty)
        report.options = ReportOptions(includesChanges: false)
        XCTAssertEqual(ReportRenderer.pages(for: report), [.overview, .lists, .goalsAndChanges])
        XCTAssertNotNil(report.goalSummary)
        XCTAssertTrue(report.changes.isEmpty)

        report.options = ReportOptions(includesGoals: false, includesChanges: false)
        XCTAssertEqual(ReportRenderer.pages(for: report), [.overview, .lists])

        // Without the changes the summary names no riser either: the top page stands in its place.
        XCTAssertFalse(report.summaryFacts.contains { $0.topic == .movers })
        XCTAssertTrue(report.summaryFacts.contains { $0.id == "pages.1" })
        XCTAssertEqual(report.summaryFacts.prefix(3).map(\.id), ["traffic.visits", "pages.1", "referrers.1"])
        report.options = ReportOptions()
        XCTAssertTrue(report.summaryFacts.contains { $0.topic == .movers })
        XCTAssertFalse(report.summaryFacts.contains { $0.id == "pages.1" })

        // The summary is on the overview: without it the page stays, its sentences go.
        report.options = ReportOptions(includesLists: false, includesGoals: false, includesChanges: false, includesSummary: false)
        XCTAssertEqual(ReportRenderer.pages(for: report), [.overview])
        XCTAssertTrue(report.summaryFacts.isEmpty)
    }

    func testReportListsHaveTenRowsWithoutTheSummaryRow() {
        let rows = (1...14).map { RankedRow(id: "https://example.com/\($0)", label: "/page-\($0)", value: 200 - $0) }
            + [RankedRow(id: "others", label: "Others", value: 900)]
        let report = content(snapshot: snapshot(pages: rows, countries: [RankedRow(id: "ch", label: "Switzerland", value: 620, code: "ch")]))
        XCTAssertEqual(report.lists.map(\.kind), [.pages, .countries])
        XCTAssertEqual(report.lists[0].rows.map(\.label), (1...10).map { "/page-\($0)" })
        // Shares refer to the period's pageviews, or to all rows when those are more.
        XCTAssertEqual(report.lists[0].total, rows.reduce(0) { $0 + $1.value })
        XCTAssertEqual(report.lists[1].total, 1_240)
    }

    func testReportLeavesOutGoalsAndChangesOfAnotherPeriod() {
        let week = DemoDataProvider.dashboardSnapshot(siteID: Self.site.id, range: .preset(.last7), now: Self.now)
        let report = content(
            snapshot: week,
            goals: DemoDataProvider.goalsSnapshot(siteID: Self.site.id, range: .preset(.last30), now: Self.now),
            movers: DemoDataProvider.movers(siteID: Self.site.id, range: .preset(.last30), now: Self.now)
        )
        XCTAssertNil(report.goals)
        XCTAssertNil(report.movers)
        XCTAssertEqual(ReportRenderer.pages(for: report), [.overview, .lists])
    }

    // MARK: - Paper and PDF

    func testReportPDFHasOnePagePerReportPage() throws {
        let whole = demoContent()
        let pdf = try document(ReportRenderer.pdf(whole, locale: Self.swiss))
        XCTAssertEqual(pdf.numberOfPages, ReportRenderer.pages(for: whole).count)
        XCTAssertEqual(pdf.numberOfPages, 3)
        for number in 1...pdf.numberOfPages {
            let box = try XCTUnwrap(pdf.page(at: number)).getBoxRect(.mediaBox)
            XCTAssertEqual(box, CGRect(origin: .zero, size: ReportRenderer.pageSize(locale: Self.swiss)), "page \(number)")
        }

        let short = demoContent(
            options: ReportOptions(includesLists: false, includesGoals: false, includesChanges: false, includesSummary: false)
        )
        XCTAssertEqual(try document(ReportRenderer.pdf(short, locale: Self.swiss)).numberOfPages, 1)
    }

    func testReportUsesLetterInTheUS() throws {
        let letter = CGSize(width: 612, height: 792)
        let a4 = CGSize(width: 595, height: 842)
        for identifier in ["en_US", "en_CA", "fr_CA", "es_MX"] {
            XCTAssertEqual(ReportRenderer.pageSize(locale: Locale(identifier: identifier)), letter, identifier)
        }
        for identifier in ["de_CH", "en_GB", "de_DE", "fr_FR", "en", "ja_JP"] {
            XCTAssertEqual(ReportRenderer.pageSize(locale: Locale(identifier: identifier)), a4, identifier)
        }
        let pdf = try document(ReportRenderer.pdf(demoContent(), locale: Locale(identifier: "en_US")))
        XCTAssertEqual(try XCTUnwrap(pdf.page(at: 1)).getBoxRect(.mediaBox).size, letter)
    }

    func testReportPDFContainsTheSiteNameAsText() throws {
        let report = demoContent()
        let texts = try pageTexts(ReportRenderer.pdf(report, locale: Locale(identifier: "en_US")))
        XCTAssertEqual(texts.count, 3)
        for (index, text) in texts.enumerated() {
            XCTAssertTrue(text.contains(Self.site.name), "page \(index + 1): \(text)")
            XCTAssertTrue(text.contains("Qumara"), "page \(index + 1)")
            XCTAssertTrue(text.contains("Page \(index + 1) of 3"), "page \(index + 1): \(text)")
        }
        // The figures are text, too: the visits and a sentence of the briefing on the first page, a row on the second.
        XCTAssertTrue(texts[0].contains(MetricFormatter.integer(report.snapshot.summary.visits)), texts[0])
        let sentence = try XCTUnwrap(report.summaryFacts.first?.text)
        XCTAssertTrue(texts[0].split(whereSeparator: \.isWhitespace).joined(separator: " ").contains(sentence), texts[0])
        let row = try XCTUnwrap(report.lists.first?.rows.first)
        XCTAssertTrue(texts[1].contains(MetricFormatter.integer(row.value)), texts[1])
    }

    func testReportNamesTheSegmentOnEveryPage() throws {
        var report = demoContent()
        report.segmentName = "Returning readers"
        let texts = try pageTexts(ReportRenderer.pdf(report, locale: Self.swiss))
        XCTAssertEqual(texts.count, 3)
        for (index, text) in texts.enumerated() {
            XCTAssertTrue(text.contains("Segment: Returning readers"), "page \(index + 1): \(text)")
        }
        XCTAssertFalse(try pageTexts(ReportRenderer.pdf(demoContent(), locale: Self.swiss)).joined().contains("Segment:"))
    }

    // MARK: - Figures older than the report

    func testReportDatesItsFiguresWhenTheyAreOlderThanTheReport() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = Self.utc
        // Made on the day the figures were fetched: one date is enough.
        let fresh = demoContent()
        XCTAssertNil(fresh.figuresDate(calendar: calendar))
        XCTAssertFalse(try pageTexts(ReportRenderer.pdf(fresh, timeZone: Self.utc)).joined().contains("Figures from"))

        // The server can't be reached on Dec 25 and the dashboard shows its copy of Dec 17.
        var stale = demoContent()
        stale.createdAt = Self.now.addingTimeInterval(8 * 24 * 3600)
        XCTAssertEqual(stale.figuresDate(calendar: calendar), stale.snapshot.fetchedAt)
        let texts = try pageTexts(ReportRenderer.pdf(stale, timeZone: Self.utc))
        XCTAssertEqual(texts.count, 3)
        for (index, text) in texts.enumerated() {
            XCTAssertTrue(text.contains("Figures from Dec 17, 2026"), "page \(index + 1): \(text)")
            XCTAssertTrue(text.contains("Created Dec 25, 2026"), "page \(index + 1): \(text)")
        }
    }

    func testReportDaysAreThoseOfTheTimeZoneGiven() throws {
        // Noon in Greenwich is the next day in Auckland and still the 17th in Honolulu.
        let auckland = try XCTUnwrap(TimeZone(identifier: "Pacific/Auckland"))
        let honolulu = try XCTUnwrap(TimeZone(identifier: "Pacific/Honolulu"))
        for text in try pageTexts(ReportRenderer.pdf(demoContent(), timeZone: auckland)) {
            XCTAssertTrue(text.contains("Dec 18, 2026"), text)
        }
        for text in try pageTexts(ReportRenderer.pdf(demoContent(), timeZone: honolulu)) {
            XCTAssertTrue(text.contains("Dec 17, 2026"), text)
        }

        // Figures of 11 pm and a report of 1 am are of two days where the clock says so, and of one day elsewhere.
        var overnight = demoContent()
        overnight.createdAt = Self.now.addingTimeInterval(12 * 3600 + 1800)
        let late = try pageTexts(ReportRenderer.pdf(overnight, timeZone: Self.utc)).joined()
        XCTAssertTrue(late.contains("Figures from Dec 17, 2026"), late)
        XCTAssertTrue(late.contains("Created Dec 18, 2026"), late)
        XCTAssertFalse(try pageTexts(ReportRenderer.pdf(overnight, timeZone: honolulu)).joined().contains("Figures from"))
    }

    func testReportFooterLeavesTheSegmentToTheHeaderWhenItDatesTheFigures() throws {
        func count(_ word: String, in text: String) -> Int {
            text.components(separatedBy: word).count - 1
        }
        var report = demoContent()
        report.segmentName = "Returning readers"
        // On the day of its figures: the segment is in the header and in the footer.
        for text in try pageTexts(ReportRenderer.pdf(report, locale: Self.swiss, timeZone: Self.utc)) {
            XCTAssertEqual(count("Segment: Returning readers", in: text), 2, text)
        }

        // With older figures the footer holds two dates. On A4, the narrower paper, nothing of it is cut: the
        // segment stays in the header only.
        report.createdAt = Self.now.addingTimeInterval(8 * 24 * 3600)
        let texts = try pageTexts(ReportRenderer.pdf(report, locale: Self.swiss, timeZone: Self.utc))
        XCTAssertEqual(texts.count, 3)
        for (index, text) in texts.enumerated() {
            XCTAssertEqual(count("Segment: Returning readers", in: text), 1, "page \(index + 1): \(text)")
            XCTAssertTrue(text.contains("\(Self.site.name) · \(report.rangeTitle)"), "page \(index + 1): \(text)")
            XCTAssertTrue(text.contains("Figures from Dec 17, 2026 · Created Dec 25, 2026"), "page \(index + 1): \(text)")
            XCTAssertFalse(text.contains("…"), "page \(index + 1): \(text)")
        }
    }

    func testDashboardWithAnOldCopyMakesAReportThatSaysSo() throws {
        let harness = NavigationHarness()
        defer { harness.cleanup() }
        let server = try harness.saveServer(sites: [Self.site])
        let copy = SiteDashboardSnapshot(
            profileID: server.id, siteID: Self.site.id, range: .preset(.last7), summary: VisitsSummary(visits: 12_340),
            actionsSummary: nil, sparkline: [], topPages: [], topReferrers: [], topCountries: [], fetchedAt: Self.now
        )
        let later = Self.now.addingTimeInterval(8 * 24 * 3600)
        let dashboard = SiteDashboardViewModel(
            appState: harness.appState, destination: SiteDestination(profileID: server.id, site: Self.site), preset: .last7,
            snapshot: copy, nowProvider: { later }
        )
        let report = try XCTUnwrap(dashboard.makeReportContent())
        XCTAssertEqual(report.createdAt, later)
        XCTAssertEqual(report.figuresDate(), Self.now)
    }

    // MARK: - Full pages

    /// The footer's place on each page, from the bottom of the page.
    private func footerPositions(_ data: Data?, pageCount: Int) throws -> [CGFloat] {
        let document = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(data)))
        XCTAssertEqual(document.pageCount, pageCount)
        return try (0 ..< document.pageCount).map { index in
            let page = try XCTUnwrap(document.page(at: index))
            let found = document.findString("Page \(index + 1) of \(pageCount)", withOptions: []).first { $0.pages.contains(page) }
            return try XCTUnwrap(found, "page \(index + 1)").bounds(for: page).minY
        }
    }

    func testFullReportFitsOnLetterAndA4() throws {
        let full = Self.fullContent()
        XCTAssertEqual(full.lists.map(\.rows.count), [10, 10, 10])
        XCTAssertEqual(full.changes.map { $0.risers.count + $0.fallers.count }, [6, 6, 6])
        XCTAssertNotNil(full.goalSummary)
        for identifier in ["en_US", "de_CH"] {
            let positions = try footerPositions(ReportRenderer.pdf(full, locale: Locale(identifier: identifier)), pageCount: 3)
            // A page with more than fits pushes its footer down, off its place.
            XCTAssertEqual(positions[1], positions[0], accuracy: 0.5, "lists, \(identifier)")
            XCTAssertEqual(positions[2], positions[0], accuracy: 0.5, "goals and changes, \(identifier)")
            XCTAssertEqual(positions[0], ReportPageView.margin, accuracy: 4, identifier)
        }
    }

    /// Everything a report can hold: ten rows per list, goals with revenue, three risers and three fallers per report,
    /// three notes and long labels.
    static func fullContent() -> ReportContent {
        func rows(_ label: (Int) -> String, code: ((Int) -> String)? = nil) -> [RankedRow] {
            (1...12).map { RankedRow(id: "https://example.com/\($0)", label: label($0), value: 5_000 - $0 * 310, code: code?($0)) }
        }
        let codes = ["ch", "de", "at", "fr", "it", "us", "gb", "nl", "es", "se", "no", "dk"]
        let names = [
            "Switzerland", "Germany", "Austria", "France", "Italy", "United States", "United Kingdom", "Netherlands", "Spain",
            "Sweden", "Norway", "Denmark",
        ]
        let snapshot = SiteDashboardSnapshot(
            profileID: DemoDataProvider.demoProfileID, siteID: site.id, range: .preset(.last7),
            summary: VisitsSummary(
                visits: 48_210, uniqueVisitors: 39_874, actions: 131_502, pageviews: 120_480, actionsPerVisit: 2.7,
                avgTimeOnSiteSeconds: 218, bounceRate: FlexiblePercent(41.6)
            ),
            actionsSummary: nil,
            sparkline: (11...17).map { SparklinePoint(id: "2026-12-\($0)", dateKey: "2026-12-\($0)", visits: 6_000 + ($0 % 3) * 700) },
            topPages: rows { "/touren/berner-oberland/etappe-\($0)-von-grindelwald-ueber-die-grosse-scheidegg-nach-meiringen" },
            topReferrers: rows { "referrer-\($0).example.com" },
            topCountries: rows({ names[$0 - 1] }, code: { codes[$0 - 1] }),
            fetchedAt: now,
            previousSummary: VisitsSummary(visits: 44_100, actions: 120_000, pageviews: 110_000),
            annotations: [
                ChartAnnotation(dateKey: "2026-12-12", note: "Winter hiking series published on the front page and in the newsletter", starred: true),
                ChartAnnotation(dateKey: "2026-12-15", note: "Newsletter sent to all subscribers", starred: false),
                ChartAnnotation(dateKey: "2026-12-16", note: "Server moved to the new data centre", starred: false),
            ]
        )
        func movers(_ label: (Int) -> String, code: ((Int) -> String)? = nil) -> MoversSnapshot.Section {
            func mover(_ index: Int, rises: Bool) -> Mover {
                let before = 2_000 + index * 137
                return Mover(
                    id: "\(rises)-\(index)", label: label(index), code: code?(index),
                    current: rises ? before + 900 - index * 120 : before - 700 + index * 90, previous: before
                )
            }
            return MoversSnapshot.Section(risers: (1...3).map { mover($0, rises: true) }, fallers: (4...6).map { mover($0, rises: false) })
        }
        let changes = MoversSnapshot(
            profileID: DemoDataProvider.demoProfileID, siteID: site.id, range: .preset(.last7), segment: nil,
            sections: [
                "pages.urls": movers { "/huetten/sac-packliste/teil-\($0)-was-in-den-rucksack-gehoert-und-was-zuhause-bleibt" },
                "referrers.websites": movers { "referrer-\($0).example.com" },
                "audience.country": movers({ names[$0 - 1] }, code: { codes[$0 - 1] }),
            ],
            fetchedAt: now
        )
        let goals = GoalsSnapshot(
            profileID: DemoDataProvider.demoProfileID, siteID: site.id, range: .preset(.last7),
            goals: [MatomoGoal(id: 1, name: "Newsletter"), MatomoGoal(id: 2, name: "Contact")],
            overall: GoalSummary(conversions: 1_276, visitsConverted: 1_190, conversionRate: FlexiblePercent(2.6), revenue: 18_660),
            fetchedAt: now
        )
        let title = snapshot.range.title()
        return ReportContent(
            siteName: site.name, host: site.displayHost, rangeTitle: title, siteID: site.id, snapshot: snapshot, goals: goals,
            movers: changes,
            briefing: SiteBriefing.make(
                siteName: site.name, rangeTitle: title, segmentName: "Returning readers", snapshot: snapshot, movers: changes,
                goals: goals, locale: .current
            ),
            segmentName: "Returning readers", currencyCode: "CHF", createdAt: now
        )
    }

    // MARK: - A PDF that is whole

    func testReportIsNoPDFWhenAPageWasNotDrawn() throws {
        let size = CGSize(width: 200, height: 100)
        func blank(_ context: CGContext) {
            context.beginPDFPage(nil)
            context.endPDFPage()
        }
        let whole = ReportRenderer.document(pageCount: 3, pageSize: size, title: "Whole") { _, context in
            blank(context)
            return true
        }
        XCTAssertEqual(try document(whole).numberOfPages, 3)

        // The drawing of the second page never ran.
        XCTAssertNil(ReportRenderer.document(pageCount: 3, pageSize: size, title: "Short") { index, context in
            guard index != 1 else {
                return false
            }
            blank(context)
            return true
        })
        // It says it ran and drew nothing.
        XCTAssertNil(ReportRenderer.document(pageCount: 3, pageSize: size, title: "Short") { index, context in
            if index != 1 {
                blank(context)
            }
            return true
        })
        XCTAssertNil(ReportRenderer.document(pageCount: 0, pageSize: size, title: "Empty") { _, _ in true })
    }

    // MARK: - Language and formats

    func testReportLocalePicksThePaperOnly() throws {
        // English app on a US device, asked for Swiss paper: A4, and every text as on the other pages of the app.
        let data = ReportRenderer.pdf(demoContent(), locale: Self.swiss, timeZone: Self.utc)
        XCTAssertEqual(try XCTUnwrap(try document(data).page(at: 1)).getBoxRect(.mediaBox).size, CGSize(width: 595, height: 842))
        let texts = try pageTexts(data)
        for (index, text) in texts.enumerated() {
            XCTAssertTrue(text.contains("Page \(index + 1) of 3"), "page \(index + 1): \(text)")
            XCTAssertTrue(text.contains("Dec 17, 2026"), "page \(index + 1): \(text)")
            XCTAssertFalse(text.contains("Dez."), "page \(index + 1): \(text)")
            XCTAssertFalse(text.contains("Seite"), "page \(index + 1): \(text)")
        }
    }

    func testDemoReportIsTheSameEachTime() throws {
        let first = try pageTexts(ReportRenderer.pdf(demoContent(), locale: Self.swiss))
        let second = try pageTexts(ReportRenderer.pdf(demoContent(), locale: Self.swiss))
        XCTAssertEqual(first, second)
        XCTAssertFalse(first.joined().isEmpty)
    }

    func testReportFileIsNamedAfterSiteAndPeriod() {
        let file = ReportPDFFile(content: demoContent())
        XCTAssertTrue(file.fileName.hasPrefix("Qumara-"), file.fileName)
        XCTAssertTrue(file.fileName.contains("-last7-"), file.fileName)
        XCTAssertTrue(file.fileName.hasSuffix(".pdf"), file.fileName)
        XCTAssertEqual(ReportPDFFile(content: demoContent(), fileName: "a.pdf").fileName, "a.pdf")
    }

    // MARK: - From the dashboard

    func testDashboardMakesTheReportFromWhatIsOnScreen() async throws {
        // An assistant that would answer: the report still holds the briefing's sentences only.
        let harness = NavigationHarness(assistant: StubAssistant(summary: "Stand-in summary that is no figure of the reports."))
        defer { harness.cleanup() }
        harness.appState.enterDemoMode()
        let dashboard = SiteDashboardViewModel(
            appState: harness.appState,
            destination: SiteDestination(profileID: DemoDataProvider.demoProfileID, site: Self.site),
            preset: .last7,
            nowProvider: { Self.now }
        )
        XCTAssertNil(dashboard.makeReportContent())

        await dashboard.loadAll()
        let report = try XCTUnwrap(dashboard.makeReportContent())
        XCTAssertEqual(report.siteName, Self.site.name)
        XCTAssertEqual(report.host, Self.site.displayHost)
        XCTAssertEqual(report.snapshot, dashboard.snapshot)
        XCTAssertEqual(report.briefing, dashboard.briefing)
        XCTAssertEqual(report.goals, dashboard.goals)
        XCTAssertEqual(report.movers, dashboard.visibleMovers?.snapshot)
        XCTAssertNil(report.segmentName)
        XCTAssertEqual(report.createdAt, Self.now)
        XCTAssertEqual(ReportRenderer.pages(for: report), [.overview, .lists, .goalsAndChanges])

        let text = try pageTexts(ReportRenderer.pdf(report, locale: Self.swiss)).joined(separator: "\n")
        XCTAssertFalse(text.contains("Stand-in summary"))
    }

    // MARK: - Image of a report list (P3.2)

    func testBreakdownImageShowsTenRowsAndNoSummaryRow() throws {
        var rows = (1...14).map { RankedRow(id: "https://example.com/\($0)", label: "/page-\($0)", value: 1_500 - $0 * 100) }
        // The row Matomo folds the rest into, in the middle of the first ten.
        rows.insert(RankedRow(id: "others", label: "Others", value: 5_000), at: 4)
        let content = BreakdownShareContent(
            siteName: Self.site.name, host: Self.site.displayHost, siteID: Self.site.id, rangeTitle: "Last 7 Days",
            title: "Top Pages", itemHeader: "PAGE", valueHeader: "PAGEVIEWS", rows: rows, total: 20_000
        )
        XCTAssertEqual(content.shownRows.map(\.label), (1...10).map { "/page-\($0)" })
        XCTAssertFalse(content.shownRows.contains(where: \.isSummaryRow))
        // The shares are of the period's total, which the row left out is part of.
        XCTAssertEqual(content.shareTotal, 20_000)
        XCTAssertEqual(
            BreakdownShareContent(
                siteName: "", host: "", siteID: 1, rangeTitle: "", title: "", itemHeader: "", valueHeader: "", rows: rows
            ).shareTotal,
            rows.reduce(0) { $0 + $1.value }
        )

        // A short list is shown whole; the picture has the card's fixed width at 3×, whatever the device.
        let short = BreakdownShareContent(
            siteName: Self.site.name, host: "", siteID: Self.site.id, rangeTitle: "Last 7 Days", title: "Countries",
            itemHeader: "COUNTRY", valueHeader: "VISITS", rows: Array(rows.prefix(3)), showsCountryFlags: true
        )
        XCTAssertEqual(short.shownRows.count, 3)
        for content in [content, short] {
            let image = try XCTUnwrap(UIImage(data: try XCTUnwrap(content.renderPNG())))
            XCTAssertEqual(image.size.width * image.scale, BreakdownShareContent.width * 3, accuracy: 1)
        }
        let tall = try XCTUnwrap(UIImage(data: try XCTUnwrap(content.renderPNG())))
        let low = try XCTUnwrap(UIImage(data: try XCTUnwrap(short.renderPNG())))
        XCTAssertGreaterThan(tall.size.height * tall.scale, low.size.height * low.scale)
    }

    // MARK: - The Shortcuts action (P3.2)

    private static let english = Locale(identifier: "en_US")

    /// A loader on a folder of its own, with one server whose requests all fail; `nil` token: none is stored.
    /// The loader's day is UTC's, whatever the Mac's time zone: a copy is used only on the day it was made.
    private static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        return calendar
    }()

    private func loader(
        token: String? = "tok"
    ) throws -> (loader: WidgetDataLoader, cache: SnapshotCache, server: ServerProfile, cleanup: () -> Void) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ujelang-make-report-\(UUID().uuidString)")
        let registry = ProfileRegistry(containerURL: folder)
        let cache = SnapshotCache(containerURL: folder)
        let tokens = InMemoryTokenStore()
        let server = ServerProfile(
            id: UUID(), name: "Server", baseURL: URL(string: "https://stats.example.com")!,
            authStyle: .postBody, allowInsecureHTTP: false, createdAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        _ = try registry.upsert(server, activate: true)
        if let token {
            try tokens.save(token: token, for: server)
        }
        try cache.saveSites([Self.site], for: server.id)
        let loader = WidgetDataLoader(
            profileRegistry: registry, snapshotCache: cache, tokenStore: tokens,
            apiClient: MatomoAPIClient(transport: ConcurrentMockTransport { _ in throw URLError(.notConnectedToInternet) }),
            calendar: Self.utcCalendar
        )
        return (loader, cache, server, { try? FileManager.default.removeItem(at: folder) })
    }

    func testMakeReportReturnsAPDFInDemoMode() async throws {
        let (loader, _, _, cleanup) = try loader()
        defer { cleanup() }
        let report = try await ReportMaker.make(
            loader: loader, profileID: DemoDataProvider.demoProfileID, siteID: Self.site.id, knownName: nil,
            preset: .last30, locale: Self.swiss, timeZone: Self.utc, now: Self.now
        )

        // The overview and the lists: an action has no goals and no "What changed" at hand.
        let pdf = try document(report.data)
        XCTAssertEqual(pdf.numberOfPages, 2)
        XCTAssertEqual(try XCTUnwrap(pdf.page(at: 1)).getBoxRect(.mediaBox).size, CGSize(width: 595, height: 842))
        let texts = try pageTexts(report.data)
        let snapshot = DemoDataProvider.dashboardSnapshot(siteID: Self.site.id, preset: .last30, now: Self.now)
        XCTAssertTrue(texts[0].contains(Self.site.name), texts[0])
        XCTAssertTrue(texts[0].contains(Self.site.displayHost), texts[0])
        XCTAssertTrue(texts[0].contains(MetricFormatter.integer(snapshot.summary.visits)), texts[0])
        XCTAssertTrue(texts[0].contains("Last 30 Days"), texts[0])
        XCTAssertTrue(texts[0].contains("Page 1 of 2 · Dec 17, 2026"), texts[0])
        let row = try XCTUnwrap(snapshot.topPages.first { !$0.isSummaryRow })
        XCTAssertTrue(texts[1].contains(MetricFormatter.integer(row.value)), texts[1])

        // Named like the report shared from the dashboard.
        let content = ReportMaker.content(site: Self.site, snapshot: snapshot, now: Self.now)
        XCTAssertEqual(ReportRenderer.pages(for: content), [.overview, .lists])
        XCTAssertNil(content.goals)
        XCTAssertNil(content.movers)
        XCTAssertNil(content.segmentName)
        XCTAssertEqual(report.fileName, ReportPDFFile(content: content).fileName)
        XCTAssertTrue(report.fileName.contains("-last30-"), report.fileName)
        XCTAssertTrue(report.fileName.hasSuffix(".pdf"), report.fileName)
        XCTAssertEqual(report.dialog, "Demo data. Report for \(Self.site.name), Last 30 Days.")

        // The periods the action offers are Matomo's own keywords.
        XCTAssertEqual(ReportPeriodAppEnum.last7.preset, .last7)
        XCTAssertEqual(ReportPeriodAppEnum.last30.preset, .last30)
        XCTAssertEqual(ReportPeriodAppEnum.month.preset, .month)
        XCTAssertEqual(MakeReportIntent().period, .last30)
        XCTAssertFalse(MakeReportIntent.openAppWhenRun)
    }

    func testMakeReportFailsWithTheNoDataReason() async throws {
        func failure(
            _ loader: WidgetDataLoader, profileID: UUID, siteID: Int = Self.site.id, knownName: String? = nil
        ) async -> String? {
            do {
                _ = try await ReportMaker.make(
                    loader: loader, profileID: profileID, siteID: siteID, knownName: knownName, preset: .last30,
                    locale: Self.english, timeZone: Self.utc, now: Self.now
                )
                return nil
            } catch {
                return (error as? MakeReportError)?.message
            }
        }

        // The server gives no answer and the app has no copy.
        let (offline, _, server, cleanup) = try loader()
        defer { cleanup() }
        let unreachable = await failure(offline, profileID: server.id)
        XCTAssertEqual(unreachable, "Qumara couldn't reach your Matomo server. Try again later.")
        XCTAssertEqual(unreachable, SiteVisitsAnswer.message(for: .unreachable))

        // No token: the user has to sign in again.
        let (signedOut, _, other, otherCleanup) = try loader(token: nil)
        defer { otherCleanup() }
        let missing = await failure(signedOut, profileID: other.id)
        XCTAssertEqual(missing, "Qumara has no token for this server. Open Qumara to sign in again.")
        XCTAssertEqual(missing, SiteVisitsAnswer.message(for: .missingToken))

        // A server that was deleted, and a site Demo Mode does not have: no other one's report is made.
        let deleted = await failure(offline, profileID: UUID(), knownName: "Old Blog")
        XCTAssertEqual(deleted, "Old Blog is no longer available on this server.")
        let unknown = await failure(offline, profileID: DemoDataProvider.demoProfileID, siteID: 99)
        XCTAssertEqual(unknown, "Site 99 is no longer available on this server.")

        // The text is what Shortcuts shows.
        XCTAssertEqual(String(localized: MakeReportError(message: "No report.").localizedStringResource), "No report.")
    }

    func testMakeReportFromTheAppsCopySaysFromWhenItsFiguresAre() async throws {
        let (loader, cache, server, cleanup) = try loader()
        defer { cleanup() }
        func copy(fetchedAt: Date) -> SiteDashboardSnapshot {
            SiteDashboardSnapshot(
                profileID: server.id, siteID: Self.site.id, range: .preset(.last30), summary: VisitsSummary(visits: 12_340),
                actionsSummary: nil, sparkline: [], topPages: [RankedRow(id: "p", label: "/pricing", value: 40)],
                topReferrers: [], topCountries: [], fetchedAt: fetchedAt
            )
        }
        func make() async throws -> MadeReport {
            try await ReportMaker.make(
                loader: loader, profileID: server.id, siteID: Self.site.id, knownName: nil, preset: .last30,
                locale: Self.english, timeZone: Self.utc, now: Self.now
            )
        }

        // Cached by the app half an hour ago: the report is of now, and says nothing more.
        try cache.saveDashboard(copy(fetchedAt: Self.now.addingTimeInterval(-30 * 60)))
        let fresh = try await make()
        XCTAssertEqual(fresh.dialog, "Report for \(Self.site.name), Last 30 Days.")
        XCTAssertTrue(try pageTexts(fresh.data).joined().contains("12,340"))

        // The server can't be reached and the copy is three hours old: the result says from when the figures are.
        try cache.saveDashboard(copy(fetchedAt: Self.now.addingTimeInterval(-3 * 3600)))
        let stale = try await make()
        XCTAssertTrue(stale.dialog.hasPrefix("Report for \(Self.site.name), Last 30 Days. Its figures are from Dec 17, 2026"), stale.dialog)
        XCTAssertTrue(stale.dialog.hasSuffix("; Qumara couldn't reach your server."), stale.dialog)
        XCTAssertFalse(try pageTexts(stale.data).joined().contains("Figures from"))

        // A copy of the evening before is of another day, and its "last 30 days" are other days: no report.
        try cache.saveDashboard(copy(fetchedAt: Self.now.addingTimeInterval(-13 * 3600)))
        do {
            let older = try await make()
            XCTFail("expected no report, got: \(older.dialog)")
        } catch {
            XCTAssertEqual((error as? MakeReportError)?.message, "Qumara couldn't reach your Matomo server. Try again later.")
        }
    }
}
