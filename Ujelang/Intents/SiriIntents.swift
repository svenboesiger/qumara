import AppIntents
import SwiftUI
import UjelangCore
import UjelangDesign

/// Period choices for the Siri / Shortcuts visits action.
enum VisitsPeriodAppEnum: String, AppEnum, Sendable {
    case day
    case week
    case month

    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "Period")
    }

    static var caseDisplayRepresentations: [VisitsPeriodAppEnum: DisplayRepresentation] {
        [
            .day: DisplayRepresentation(title: "Today"),
            .week: DisplayRepresentation(title: "This Week"),
            .month: DisplayRepresentation(title: "This Month"),
        ]
    }

    var widgetPeriod: WidgetPeriod {
        switch self {
        case .day: .day
        case .week: .week
        case .month: .month
        }
    }
}

/// "How many visits did Alpenblog have today?" (M5.3). Answers from the widget cache when it is fresh.
struct GetSiteVisitsIntent: AppIntent {
    static var title: LocalizedStringResource { "Get Site Visits" }
    static var description: IntentDescription {
        IntentDescription("Tells you how many visits a Matomo site had today, this week or this month.")
    }

    @Parameter(title: "Site")
    var site: SiteWidgetEntity

    @Parameter(title: "Period", default: .day)
    var period: VisitsPeriodAppEnum

    static var parameterSummary: some ParameterSummary {
        Summary("Get visits to \(\.$site) for \(\.$period)")
    }

    init() {}

    init(site: SiteWidgetEntity, period: VisitsPeriodAppEnum = .day) {
        self.site = site
        self.period = period
    }

    func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog & ShowsSnippetView {
        let answer = await WidgetDataLoader.shared().siteVisits(
            profileID: site.profileID,
            siteID: site.siteID,
            period: period.widgetPeriod,
            knownName: site.siteName
        )
        return .result(
            value: answer.value ?? 0,
            dialog: IntentDialog(stringLiteral: answer.dialog()),
            view: SiteVisitsSnippetView(answer: answer)
        )
    }
}

/// Opens Qumara on a site's dashboard (M5.3), routed through `DeepLinkRoute` like widget taps.
struct OpenSiteIntent: AppIntent {
    static var title: LocalizedStringResource { "Open Site" }
    static var description: IntentDescription {
        IntentDescription("Opens a Matomo site's dashboard in Qumara.")
    }

    static var openAppWhenRun: Bool { true }

    @Parameter(title: "Site")
    var site: SiteWidgetEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Open \(\.$site)")
    }

    init() {}

    init(site: SiteWidgetEntity) {
        self.site = site
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        IntentRouter.shared.open(DeepLinkRoute.site(profileID: site.profileID, siteID: site.siteID).url)
        return .result()
    }
}

/// Hands URLs from intents that open the app to the scene, which routes them like `onOpenURL`.
@MainActor
@Observable
final class IntentRouter {
    static let shared = IntentRouter()

    private(set) var pendingURL: URL?

    func open(_ url: URL) {
        pendingURL = url
    }

    /// Returns the pending URL once.
    func take() -> URL? {
        defer { pendingURL = nil }
        return pendingURL
    }
}

/// Phrases for Siri and the Shortcuts app (M5.3, P1.4, P3.2): 6 of the 10 shortcuts the system allows. Every phrase names
/// the app; the first one of each shortcut is its key in `AppShortcuts.xcstrings`.
struct QumaraShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: GetSiteVisitsIntent(),
            phrases: [
                "Get visits in \(.applicationName)",
                "How many visits in \(.applicationName)",
                "Get visits to \(\.$site) in \(.applicationName)",
                "How many visits did \(\.$site) have in \(.applicationName)",
            ],
            shortTitle: "Site Visits",
            systemImageName: "chart.xyaxis.line"
        )
        AppShortcut(
            intent: OpenSiteIntent(),
            phrases: [
                "Open a site in \(.applicationName)",
                "Open \(\.$site) in \(.applicationName)",
            ],
            shortTitle: "Open Site",
            systemImageName: "globe"
        )
        AppShortcut(
            intent: GetLiveVisitorsIntent(),
            phrases: [
                "Live visitors in \(.applicationName)",
                "How many people are on \(\.$site) right now in \(.applicationName)",
                "Live visitors of \(\.$site) in \(.applicationName)",
            ],
            shortTitle: "Live Visitors",
            systemImageName: "person.2.wave.2"
        )
        AppShortcut(
            intent: GetTopPagesIntent(),
            phrases: [
                "Top pages in \(.applicationName)",
                "Top pages of \(\.$site) in \(.applicationName)",
            ],
            shortTitle: "Top Pages",
            systemImageName: "doc.text"
        )
        AppShortcut(
            intent: GetSiteSummaryIntent(),
            phrases: [
                "Summarise a site in \(.applicationName)",
                "Summarize a site in \(.applicationName)",
                "Summarise \(\.$site) in \(.applicationName)",
                "Summarize \(\.$site) in \(.applicationName)",
            ],
            shortTitle: "Site Summary",
            systemImageName: "text.alignleft"
        )
        AppShortcut(
            intent: MakeReportIntent(),
            phrases: [
                "Make a report in \(.applicationName)",
                "Make a report for \(\.$site) in \(.applicationName)",
            ],
            shortTitle: "Make Report",
            systemImageName: "doc.richtext"
        )
    }
}

/// Snippet shown with the Siri / Shortcuts answer.
struct SiteVisitsSnippetView: View {
    let answer: SiteVisitsAnswer

    private var periodTitle: String {
        answer.period.overviewPeriod.accessibilityTitle
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle()
                    .fill(SwissSiteAccent.color(for: answer.siteID))
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
                Text(answer.siteName)
                    .font(.headline)
                    .lineLimit(2)
                Spacer(minLength: 4)
                if answer.status == .demo {
                    Text("DEMO")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(SwissTheme.cobalt)
                } else if answer.status == .stale {
                    Image(systemName: "wifi.slash")
                        .foregroundStyle(SwissTheme.warning)
                        .accessibilityLabel(Text("Cached"))
                }
            }
            if let value = answer.value {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(MetricFormatter.integer(value))
                        .font(.largeTitle.weight(.bold))
                        .monospacedDigit()
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)
                    DeltaBadge(delta: answer.delta)
                }
                Text(periodTitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                Text(answer.dialog())
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
