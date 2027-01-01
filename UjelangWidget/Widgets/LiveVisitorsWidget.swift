import SwiftUI
import UjelangCore
import UjelangDesign
import WidgetKit

struct LiveVisitorsEntry: TimelineEntry {
    let date: Date
    let data: LiveWidgetEntryData
}

struct LiveVisitorsProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> LiveVisitorsEntry {
        let now = Date()
        return LiveVisitorsEntry(date: now, data: WidgetDataLoader.demoLiveEntry(now: now))
    }

    /// Gallery and transient snapshots never touch the network: cached data, or the Demo placeholder in the
    /// widget gallery when nothing is cached yet.
    func snapshot(for configuration: SelectSiteOnlyIntent, in context: Context) async -> LiveVisitorsEntry {
        let now = Date()
        let data = await load(configuration, policy: .cacheOnly, now: now)
        if context.isPreview, data.status.noDataReason != nil {
            return placeholder(in: context)
        }
        return LiveVisitorsEntry(date: now, data: data)
    }

    func timeline(for configuration: SelectSiteOnlyIntent, in context: Context) async -> Timeline<LiveVisitorsEntry> {
        let now = Date()
        let timeline = await load(configuration, policy: .cacheIfFresh, now: now).timeline(now: now)
        return Timeline(
            entries: timeline.entries.map { LiveVisitorsEntry(date: $0.date, data: $0.data) }, policy: .after(timeline.reload)
        )
    }

    private func load(_ configuration: SelectSiteOnlyIntent, policy: WidgetLoadPolicy, now: Date) async -> LiveWidgetEntryData {
        await WidgetDataLoader.shared().loadLiveEntry(
            pinnedProfileID: configuration.site?.profileID, pinnedSiteID: configuration.site?.siteID, policy: policy, now: now
        )
    }
}

/// Home Screen and Lock Screen widget with a site's visitors in the last 30 minutes.
struct LiveVisitorsWidget: Widget {
    let kind = "com.mejatto.ujelang.widget.live"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: kind, intent: SelectSiteOnlyIntent.self, provider: LiveVisitorsProvider()) { entry in
            LiveVisitorsWidgetView(entry: entry.data, now: entry.date)
                .widgetRefreshButton(
                    .live(profileID: entry.data.profileID, siteID: entry.data.siteID),
                    isDemo: entry.data.isDemo
                )
                .widgetTextLimits()
                .containerBackground(SwissTheme.surface, for: .widget)
                .widgetURL(entry.data.deepLinkURL)
        }
        .configurationDisplayName("Live Visitors")
        .description("Visitors of a Matomo site in the last 30 minutes, with the time of the number.")
        .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryInline])
        .contentMarginsDisabled()
    }
}
