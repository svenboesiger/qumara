import AppIntents
import UjelangCore

// More Siri / Shortcuts actions (P1.4). Each answers with a dialog and a value, and none opens the app.

/// "How many people are on Alpenblog right now?" The server is asked each time; a cached number is never given.
struct GetLiveVisitorsIntent: AppIntent {
    static var title: LocalizedStringResource { "Get Live Visitors" }
    static var description: IntentDescription {
        IntentDescription("Tells you how many visitors a Matomo site had in the last 30 minutes.")
    }

    @Parameter(title: "Site")
    var site: SiteWidgetEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Get live visitors of \(\.$site)")
    }

    init() {}

    init(site: SiteWidgetEntity) {
        self.site = site
    }

    func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        let answer = await WidgetDataLoader.shared().liveVisitors(
            profileID: site.profileID, siteID: site.siteID, knownName: site.siteName
        )
        return .result(value: answer.visitors ?? 0, dialog: IntentDialog(stringLiteral: answer.dialog()))
    }
}

/// "Top pages of Alpenblog": the busiest pages of today, this week or this month.
struct GetTopPagesIntent: AppIntent {
    static var title: LocalizedStringResource { "Get Top Pages" }
    static var description: IntentDescription {
        IntentDescription("Tells you the most viewed pages of a Matomo site for today, this week or this month.")
    }

    @Parameter(title: "Site")
    var site: SiteWidgetEntity

    @Parameter(title: "Period", default: .day)
    var period: VisitsPeriodAppEnum

    static var parameterSummary: some ParameterSummary {
        Summary("Get top pages of \(\.$site) for \(\.$period)")
    }

    init() {}

    init(site: SiteWidgetEntity, period: VisitsPeriodAppEnum = .day) {
        self.site = site
        self.period = period
    }

    func perform() async throws -> some IntentResult & ReturnsValue<[String]> & ProvidesDialog {
        let answer = await WidgetDataLoader.shared().topPages(
            profileID: site.profileID, siteID: site.siteID, period: period.widgetPeriod, knownName: site.siteName
        )
        return .result(value: answer.names, dialog: IntentDialog(stringLiteral: answer.dialog()))
    }
}

/// "Summarise Alpenblog": the last 7 days in up to three sentences, made without a model, so on every device.
struct GetSiteSummaryIntent: AppIntent {
    static var title: LocalizedStringResource { "Get Site Summary" }
    static var description: IntentDescription {
        IntentDescription("Sums up a Matomo site's last 7 days in a few sentences.")
    }

    @Parameter(title: "Site")
    var site: SiteWidgetEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Summarise \(\.$site)")
    }

    init() {}

    init(site: SiteWidgetEntity) {
        self.site = site
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let answer = await WidgetDataLoader.shared().siteSummary(
            profileID: site.profileID, siteID: site.siteID, knownName: site.siteName
        )
        let text = answer.dialog()
        return .result(value: text, dialog: IntentDialog(stringLiteral: text))
    }
}
