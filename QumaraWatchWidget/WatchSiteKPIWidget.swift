import AppIntents
import SwiftUI
import UjelangCore
import UjelangDesign
import WidgetKit

/// Complications with one site's visits today and the time of the number. A tap opens the site in the Watch app.
struct WatchSiteKPIWidget: Widget {
    static let kind = "com.mejatto.ujelang.watch.site-kpi"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: Self.kind, intent: SelectSiteIntent.self, provider: WatchSiteProvider()) { entry in
            SiteKPIWidgetView(entry: entry.data, metric: entry.metric, now: entry.date)
                .widgetTextLimits()
                // Only the Smart Stack shows it.
                .containerBackground(SwissTheme.surface, for: .widget)
                .widgetURL(entry.url)
        }
        .configurationDisplayName("Site Visits")
        .description("Today's visits for a Matomo site.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline, .accessoryCorner])
    }
}

struct WatchSiteEntry: TimelineEntry {
    let date: Date
    let data: SiteWidgetEntryData
    var configuration = SelectSiteIntent()

    var metric: SiteMetric { configuration.metric.siteMetric }
    var url: URL { data.watchURL(pinnedProfileID: configuration.site?.profileID, pinnedSiteID: configuration.site?.siteID) }
}

/// Loads like the iPhone's site widget, from the Watch's own container.
struct WatchSiteProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> WatchSiteEntry {
        let now = Date()
        return WatchSiteEntry(date: now, data: WidgetDataLoader.demoSiteEntry(includeTopPages: false, now: now))
    }

    /// Never asks a server: cached data, or Demo Mode's while someone picks a complication and nothing is cached yet.
    func snapshot(for configuration: SelectSiteIntent, in context: Context) async -> WatchSiteEntry {
        let now = Date()
        let data = await load(configuration, policy: .cacheOnly, now: now)
        if context.isPreview, data.status.noDataReason != nil { return placeholder(in: context) }
        return WatchSiteEntry(date: now, data: data, configuration: configuration)
    }

    func timeline(for configuration: SelectSiteIntent, in context: Context) async -> Timeline<WatchSiteEntry> {
        let now = Date()
        let timeline = await load(configuration, policy: .cacheIfFresh, now: now).timeline(now: now)
        return Timeline(
            entries: timeline.entries.map { WatchSiteEntry(date: $0.date, data: $0.data, configuration: configuration) },
            policy: .after(timeline.reload)
        )
    }

    /// What the list of complications offers: the busiest site, whichever that is, and each known one.
    func recommendations() -> [AppIntentRecommendation<SelectSiteIntent>] {
        [AppIntentRecommendation(intent: SelectSiteIntent(), description: Text("Busiest Site"))]
            + WidgetDataLoader.shared().watchSiteChoices().map { choice in
                let site = SiteWidgetEntity(
                    profileID: choice.profileID, profileName: choice.serverName ?? "", siteID: choice.siteID, siteName: choice.siteName
                )
                let name = [choice.siteName, choice.serverName].compactMap { $0 }.joined(separator: " · ")
                return AppIntentRecommendation(intent: SelectSiteIntent(site: site), description: Text(verbatim: name))
            }
    }

    private func load(_ configuration: SelectSiteIntent, policy: WidgetLoadPolicy, now: Date) async -> SiteWidgetEntryData {
        await WidgetDataLoader.shared().loadSiteEntry(
            pinnedProfileID: configuration.site?.profileID, pinnedSiteID: configuration.site?.siteID, includeTopPages: false,
            policy: policy, now: now
        )
    }
}
