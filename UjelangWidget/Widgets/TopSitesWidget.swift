import SwiftUI
import UjelangCore
import UjelangDesign
import WidgetKit

struct TopSitesEntry: TimelineEntry {
    let date: Date
    let data: TopSitesWidgetEntryData
}

struct TopSitesProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> TopSitesEntry {
        let now = Date()
        return TopSitesEntry(date: now, data: WidgetDataLoader.demoTopSitesEntry(now: now))
    }

    /// Gallery and transient snapshots never touch the network: cached data, or the Demo placeholder in the
    /// widget gallery when nothing is cached yet.
    func snapshot(for configuration: SelectProfileIntent, in context: Context) async -> TopSitesEntry {
        let now = Date()
        let data = await WidgetDataLoader.shared().loadTopSitesEntry(
            pinnedProfileID: configuration.profile?.profileID,
            periodOverride: configuration.period.widgetPeriodOverride,
            scope: configuration.scope.topSitesScope,
            policy: .cacheOnly,
            now: now
        )
        if context.isPreview, data.status.noDataReason != nil {
            let previewPeriod = configuration.period.widgetPeriodOverride ?? .day
            return TopSitesEntry(date: now, data: WidgetDataLoader.demoTopSitesEntry(period: previewPeriod, now: now))
        }
        return TopSitesEntry(date: now, data: data)
    }

    func timeline(for configuration: SelectProfileIntent, in context: Context) async -> Timeline<TopSitesEntry> {
        let now = Date()
        let data = await WidgetDataLoader.shared().loadTopSitesEntry(
            pinnedProfileID: configuration.profile?.profileID,
            periodOverride: configuration.period.widgetPeriodOverride,
            scope: configuration.scope.topSitesScope,
            policy: .cacheIfFresh,
            now: now
        )
        let entry = TopSitesEntry(date: now, data: data)
        let refreshSeconds: TimeInterval = data.status == .live || data.isDemo ? 1800 : 900
        return Timeline(entries: [entry], policy: .after(now.addingTimeInterval(refreshSeconds)))
    }
}

/// Small and Medium Home Screen widget displaying top ranked Matomo sites with visits and trends.
struct TopSitesWidget: Widget {
    let kind = "com.mejatto.ujelang.widget.top-sites"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: kind, intent: SelectProfileIntent.self, provider: TopSitesProvider()) { entry in
            TopSitesWidgetView(entry: entry.data)
                .widgetRefreshButton(
                    .topSites(profileID: entry.data.profileID, period: entry.data.period),
                    isDemo: entry.data.isDemo
                )
                .widgetTextLimits()
                .containerBackground(TopSitesWidgetView.background, for: .widget)
                .widgetURL(entry.data.deepLinkURL)
        }
        .configurationDisplayName("Top Sites")
        .description("Ranked visits and trends for your top Matomo sites across 1 day, 1 week, 1 month, or the last 7 or 30 days.")
        .supportedFamilies([.systemSmall, .systemMedium])
        .contentMarginsDisabled()
    }
}
