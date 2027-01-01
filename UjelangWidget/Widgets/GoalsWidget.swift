import SwiftUI
import UjelangCore
import UjelangDesign
import WidgetKit

struct GoalsWidgetEntry: TimelineEntry {
    let date: Date
    let data: GoalsWidgetEntryData
}

struct GoalsWidgetProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> GoalsWidgetEntry {
        let now = Date()
        return GoalsWidgetEntry(date: now, data: WidgetDataLoader.demoGoalsEntry(now: now))
    }

    /// Gallery and transient snapshots never touch the network: cached data, or the Demo placeholder in the
    /// widget gallery when nothing is cached yet.
    func snapshot(for configuration: SelectSiteOnlyIntent, in context: Context) async -> GoalsWidgetEntry {
        let now = Date()
        let data = await load(configuration, policy: .cacheOnly, now: now)
        if context.isPreview, data.status.noDataReason != nil {
            return placeholder(in: context)
        }
        return GoalsWidgetEntry(date: now, data: data)
    }

    func timeline(for configuration: SelectSiteOnlyIntent, in context: Context) async -> Timeline<GoalsWidgetEntry> {
        let now = Date()
        let timeline = await load(configuration, policy: .cacheIfFresh, now: now).timeline(now: now)
        return Timeline(
            entries: timeline.entries.map { GoalsWidgetEntry(date: $0.date, data: $0.data) }, policy: .after(timeline.reload)
        )
    }

    private func load(_ configuration: SelectSiteOnlyIntent, policy: WidgetLoadPolicy, now: Date) async -> GoalsWidgetEntryData {
        await WidgetDataLoader.shared().loadGoalsEntry(
            pinnedProfileID: configuration.site?.profileID, pinnedSiteID: configuration.site?.siteID, policy: policy, now: now
        )
    }
}

/// Home Screen and Lock Screen widget with a site's goal conversions today.
struct GoalsWidget: Widget {
    let kind = "com.mejatto.ujelang.widget.goals"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: kind, intent: SelectSiteOnlyIntent.self, provider: GoalsWidgetProvider()) { entry in
            GoalsWidgetView(entry: entry.data, now: entry.date)
                .widgetRefreshButton(
                    .goals(profileID: entry.data.profileID, siteID: entry.data.siteID),
                    isDemo: entry.data.isDemo
                )
                .widgetTextLimits()
                .containerBackground(SwissTheme.surface, for: .widget)
                .widgetURL(entry.data.deepLinkURL)
        }
        .configurationDisplayName("Goals")
        .description("Today's goal conversions, conversion rate, and revenue for a Matomo site.")
        .supportedFamilies([.systemSmall, .accessoryRectangular])
        .contentMarginsDisabled()
    }
}
