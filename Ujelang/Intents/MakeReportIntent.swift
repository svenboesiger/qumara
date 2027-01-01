import AppIntents
import Foundation
import UjelangCore
import UniformTypeIdentifiers

// The Shortcuts action that makes the PDF report (P3.2). It does not open the app, so a Shortcuts automation can
// make a report each month and pass the file on, for example to Mail.

/// Period choices of the "Make Report" action.
enum ReportPeriodAppEnum: String, AppEnum, Sendable {
    case last7
    case last30
    case month

    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "Period")
    }

    static var caseDisplayRepresentations: [ReportPeriodAppEnum: DisplayRepresentation] {
        [
            .last7: DisplayRepresentation(title: "Last 7 Days"),
            .last30: DisplayRepresentation(title: "Last 30 Days"),
            .month: DisplayRepresentation(title: "This Month"),
        ]
    }

    /// Matomo's own keyword for the period: the device computes no date.
    var preset: DatePreset {
        switch self {
        case .last7: .last7
        case .last30: .last30
        case .month: .month
        }
    }
}

/// "Make a report for Alpenblog": the site's PDF report for a period, as a file for the next action.
struct MakeReportIntent: AppIntent {
    static var title: LocalizedStringResource { "Make Report" }
    static var description: IntentDescription {
        IntentDescription("Makes a PDF report of a Matomo site with its key figures, trend, summary and top lists.")
    }

    @Parameter(title: "Site")
    var site: SiteWidgetEntity

    @Parameter(title: "Period", default: .last30)
    var period: ReportPeriodAppEnum

    static var parameterSummary: some ParameterSummary {
        Summary("Make a report of \(\.$site) for \(\.$period)")
    }

    init() {}

    init(site: SiteWidgetEntity, period: ReportPeriodAppEnum = .last30) {
        self.site = site
        self.period = period
    }

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> & ProvidesDialog {
        let report = try await ReportMaker.make(
            loader: WidgetDataLoader.shared(), profileID: site.profileID, siteID: site.siteID, knownName: site.siteName,
            preset: period.preset
        )
        return .result(
            value: IntentFile(data: report.data, filename: report.fileName, type: .pdf),
            dialog: IntentDialog(stringLiteral: report.dialog)
        )
    }
}

/// Why the action made no report, in the words the widgets use when they have no data.
struct MakeReportError: Error, Equatable, CustomLocalizedStringResourceConvertible {
    let message: String

    var localizedStringResource: LocalizedStringResource {
        "\(message)"
    }
}

/// The report the action hands on.
struct MadeReport: Sendable {
    let data: Data
    /// Named like the report shared from the dashboard: `Qumara-<site>-<range>-<report>.pdf`.
    let fileName: String
    /// One or two sentences for Shortcuts to show: what the report is of and, when its figures are older than the
    /// report, from when they are.
    let dialog: String
}

/// What the action does, apart from AppIntents.
enum ReportMaker {
    /// The report of a site and period without goals and changes: the action has no dashboard on screen, so it asks
    /// the loader for the dashboard's figures, on the path of the other actions, and lays them out like the
    /// dashboard's own report.
    /// - Parameter locale: picks the paper, and writes the date in the result; the report's own numbers and dates
    ///   are in the device's formats, like the report shared from the dashboard.
    /// - Throws: `MakeReportError` with the loader's reason when there are no figures, or when the PDF can't be made.
    static func make(
        loader: WidgetDataLoader, profileID: UUID, siteID: Int, knownName: String?, preset: DatePreset,
        locale: Locale = .current, timeZone: TimeZone = .autoupdatingCurrent, now: Date = Date()
    ) async throws -> MadeReport {
        let answer = await loader.reportSnapshot(
            profileID: profileID, siteID: siteID, preset: preset, knownName: knownName, now: now
        )
        guard let snapshot = answer.snapshot else {
            throw MakeReportError(message: answer.problem ?? SiteVisitsAnswer.message(for: .unreachable))
        }
        let content = content(site: answer.site, snapshot: snapshot, now: now)
        guard let data = await ReportRenderer.pdf(content, locale: locale, timeZone: timeZone) else {
            throw MakeReportError(message: String(localized: "The report couldn't be made."))
        }
        return MadeReport(
            data: data,
            fileName: content.fileName(reportName: String(localized: "Report"), fileExtension: "pdf"),
            dialog: dialog(for: content, status: answer.status, locale: locale, timeZone: timeZone)
        )
    }

    /// The dashboard's report without what only the dashboard loads: goals and "What changed".
    static func content(site: MatomoSite, snapshot: SiteDashboardSnapshot, now: Date) -> ReportContent {
        let rangeTitle = snapshot.range.title()
        return ReportContent(
            siteName: site.name, host: site.displayHost, rangeTitle: rangeTitle, siteID: site.id, snapshot: snapshot,
            goals: nil, movers: nil,
            briefing: SiteBriefing.make(
                siteName: site.name, rangeTitle: rangeTitle, segmentName: nil, snapshot: snapshot, movers: nil, goals: nil,
                locale: .current
            ),
            currencyCode: site.currency, createdAt: now
        )
    }

    static func dialog(for content: ReportContent, status: SiteVisitsAnswer.Status, locale: Locale, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var sentences = [String(
            localized: "Report for \(content.siteName), \(content.rangeTitle).",
            comment: "Result of the Make Report action: site, period, e.g. Report for Alpenblog, Last 30 Days."
        )]
        if status == .demo {
            sentences.insert(String(localized: "Demo data."), at: 0)
        }
        // The server gave no answer, or the app's copy is of the day before: as the report's footer says.
        if status == .stale || content.figuresDate(calendar: calendar) != nil {
            let moment = content.snapshot.fetchedAt.formatted(
                Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale, calendar: calendar, timeZone: timeZone)
            )
            sentences.append(
                status == .stale
                    ? String(
                        localized: "Its figures are from \(moment); Qumara couldn't reach your server.",
                        comment: "Result of the Make Report action when the server gave no answer: date and time of the figures"
                    )
                    : String(
                        localized: "Its figures are from \(moment).",
                        comment: "Result of the Make Report action when its figures are of the day before: date and time of the figures"
                    )
            )
        }
        return sentences.joined(separator: " ")
    }
}
