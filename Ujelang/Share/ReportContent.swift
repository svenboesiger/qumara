import Foundation
import UjelangCore

/// What the user left in the report. Everything is in until a switch takes it out.
struct ReportOptions: Equatable, Sendable {
    var includesLists = true
    var includesGoals = true
    var includesChanges = true
    var includesSummary = true
}

/// One sheet of the report.
enum ReportPage: Equatable, Sendable {
    /// Visits with their change, the trend, the key figures and the summary sentences.
    case overview
    /// Top pages, referrers and countries.
    case lists
    /// The goals' conversions and what gained and lost the most.
    case goalsAndChanges
}

/// A site's report as plain values: the dashboard's figures, its goals and its "What changed" card, and the briefing
/// made from them. Nothing here knows about paper or PDF; `ReportRenderer` lays it out.
///
/// The figures are the ones on screen, read from the reports of one site and one period. Nothing of single
/// visitors is part of it.
struct ReportContent: Sendable {
    /// Most rows of a top list.
    static let rowsPerList = 10
    /// Most risers, and most fallers, of one report.
    static let moversPerKind = 3

    /// One of the three top lists with the rows the report shows.
    struct List: Identifiable, Sendable, Equatable {
        enum Kind: String, Sendable, CaseIterable {
            case pages, referrers, countries
        }

        let kind: Kind
        /// At most `rowsPerList`, without the row the server folds the rest into.
        let rows: [RankedRow]
        /// What the shares refer to: the period's total, never less than the rows' sum.
        let total: Int

        var id: String { kind.rawValue }
    }

    /// The movers of one report ("pages.urls"), risers first.
    struct Changes: Identifiable, Sendable, Equatable {
        /// `BreakdownDescriptor.id`.
        let reportID: String
        let risers: [Mover]
        let fallers: [Mover]

        var id: String { reportID }
    }

    let siteName: String
    let host: String
    /// As the dashboard shows it ("Last 7 days", "Dec 1 – 14, 2026").
    let rangeTitle: String
    let siteID: Int
    let snapshot: SiteDashboardSnapshot
    /// `nil` when there are none, or when they were loaded for another site, period or segment.
    let goals: GoalsSnapshot?
    /// `nil` when there are none, or when they were loaded for another site, period or segment.
    let movers: MoversSnapshot?
    let briefing: SiteBriefing
    /// Name of the segment the numbers are filtered by; `nil` for all visits.
    var segmentName: String?
    /// The site's currency for the goals' revenue; `nil` shows a plain number.
    var currencyCode: String?
    var options = ReportOptions()
    /// When the report was made, for its footer. The period is never worked out from it.
    var createdAt: Date

    init(
        siteName: String, host: String, rangeTitle: String, siteID: Int, snapshot: SiteDashboardSnapshot,
        goals: GoalsSnapshot?, movers: MoversSnapshot?, briefing: SiteBriefing, segmentName: String? = nil,
        currencyCode: String? = nil, options: ReportOptions = ReportOptions(), createdAt: Date
    ) {
        // Goals and movers of another site, period or segment are not this dashboard's figures.
        func isOfThisDashboard(profileID: UUID, siteID: Int, range: DashboardRange, segment: String?) -> Bool {
            profileID == snapshot.profileID && siteID == snapshot.siteID && range == snapshot.range && segment == snapshot.segment
        }
        self.siteName = siteName
        self.host = host
        self.rangeTitle = rangeTitle
        self.siteID = siteID
        self.snapshot = snapshot
        self.goals = goals.flatMap {
            isOfThisDashboard(profileID: $0.profileID, siteID: $0.siteID, range: $0.range, segment: $0.segment) ? $0 : nil
        }
        self.movers = movers.flatMap {
            isOfThisDashboard(profileID: $0.profileID, siteID: $0.siteID, range: $0.range, segment: $0.segment) ? $0 : nil
        }
        self.briefing = briefing
        self.segmentName = segmentName
        self.currencyCode = currencyCode
        self.options = options
        self.createdAt = createdAt
    }

    /// The pages the report has with its switches as they are; the overview is always the first.
    var pages: [ReportPage] {
        var pages = [ReportPage.overview]
        if options.includesLists, !lists.isEmpty {
            pages.append(.lists)
        }
        if showsGoals || showsChanges {
            pages.append(.goalsAndChanges)
        }
        return pages
    }

    /// The top lists that have rows, in the dashboard's order. A list whose request failed is left out: its rows
    /// would be older than the other figures.
    var lists: [List] {
        List.Kind.allCases.compactMap { kind in
            let (section, all, total): (DashboardSection, [RankedRow], Int) = switch kind {
            case .pages: (.pages, snapshot.topPages, snapshot.effectivePageviews.value)
            case .referrers: (.referrers, snapshot.topReferrers, snapshot.summary.visits)
            case .countries: (.countries, snapshot.topCountries, snapshot.summary.visits)
            }
            guard !snapshot.isIncomplete(section) else {
                return nil
            }
            let rows = Array(all.lazy.filter { !$0.isSummaryRow }.prefix(Self.rowsPerList))
            guard !rows.isEmpty else {
                return nil
            }
            // The rows are only the top of the list, so their sum overstates each share; never go below it though.
            return List(kind: kind, rows: rows, total: max(total, all.reduce(0) { $0 + $1.value }))
        }
    }

    /// All goals together; `nil` when the goals are switched off or the site has none.
    var goalSummary: GoalSummary? {
        options.includesGoals ? goals?.overall : nil
    }

    var showsGoals: Bool {
        goalSummary != nil
    }

    var showsChanges: Bool {
        options.includesChanges && movers?.hasMovers == true
    }

    /// What gained and lost the most, per report in the card's order; empty when the changes are switched off.
    var changes: [Changes] {
        guard showsChanges, let movers else {
            return []
        }
        return MoversSnapshot.reportIDs.compactMap { reportID in
            guard let section = movers.sections[reportID], !section.isEmpty else {
                return nil
            }
            return Changes(
                reportID: reportID, risers: Array(section.risers.prefix(Self.moversPerKind)),
                fallers: Array(section.fallers.prefix(Self.moversPerKind))
            )
        }
    }

    /// The briefing's sentences under the key figures: its headline, then the notes of the period, which no other
    /// part of the report shows. Empty when the summary is switched off. With the changes switched off no sentence
    /// names a riser: the top page stands where the headline has one.
    var summaryFacts: [SiteBriefing.Fact] {
        guard options.includesSummary else {
            return []
        }
        let topPage = briefing.facts.first { $0.id == "pages.1" }
        let headline = briefing.headline.compactMap { fact in
            fact.topic == .movers && !options.includesChanges ? topPage : fact
        }
        return headline + briefing.facts.filter { $0.topic == .notes && !headline.contains($0) }
    }

    /// The moment the figures were fetched, when that was on another day than the report was made: the dashboard
    /// was showing an older copy. `nil` when one date says both.
    func figuresDate(calendar: Calendar = .current) -> Date? {
        calendar.isDate(snapshot.fetchedAt, inSameDayAs: createdAt) ? nil : snapshot.fetchedAt
    }

    /// `Qumara-<site>-<range>-<report>.<extension>`; `reportName` is the word for "report" in the user's language.
    func fileName(reportName: String, fileExtension: String) -> String {
        CSVExporter.fileName(site: siteName, range: snapshot.range, report: reportName, fileExtension: fileExtension)
    }
}
