import SwiftUI
import UjelangCore
import UjelangDesign
import WidgetKit

struct TargetWidgetEntry: TimelineEntry {
    let date: Date
    let data: TargetWidgetEntryData
}

struct TargetWidgetProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> TargetWidgetEntry {
        let now = Date()
        return TargetWidgetEntry(date: now, data: WidgetDataLoader.demoTargetEntry(now: now))
    }

    /// Gallery and transient snapshots never touch the network: cached data, or the Demo placeholder in the
    /// widget gallery when there is nothing to show yet, a missing target included.
    func snapshot(for configuration: SelectSiteOnlyIntent, in context: Context) async -> TargetWidgetEntry {
        let now = Date()
        let data = await load(configuration, policy: .cacheOnly, now: now)
        if context.isPreview, data.status.noDataReason != nil {
            return placeholder(in: context)
        }
        return TargetWidgetEntry(date: now, data: data)
    }

    func timeline(for configuration: SelectSiteOnlyIntent, in context: Context) async -> Timeline<TargetWidgetEntry> {
        let now = Date()
        let timeline = await load(configuration, policy: .cacheIfFresh, now: now).timeline(now: now)
        return Timeline(
            entries: timeline.entries.map { TargetWidgetEntry(date: $0.date, data: $0.data) }, policy: .after(timeline.reload)
        )
    }

    private func load(_ configuration: SelectSiteOnlyIntent, policy: WidgetLoadPolicy, now: Date) async -> TargetWidgetEntryData {
        await WidgetDataLoader.shared().loadTargetEntry(
            pinnedProfileID: configuration.site?.profileID, pinnedSiteID: configuration.site?.siteID, policy: policy, now: now
        )
    }
}

/// Home Screen and Lock Screen widget with a site's visits this month against its monthly target.
struct TargetWidget: Widget {
    let kind = TargetWidgetEntryData.widgetKind

    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: kind, intent: SelectSiteOnlyIntent.self, provider: TargetWidgetProvider()) { entry in
            TargetWidgetView(entry: entry.data, now: entry.date)
                .widgetRefreshButton(
                    .target(profileID: entry.data.profileID, siteID: entry.data.siteID),
                    isDemo: entry.data.isDemo
                )
                .widgetTextLimits()
                .containerBackground(SwissTheme.surface, for: .widget)
                .widgetURL(entry.data.deepLinkURL)
        }
        .configurationDisplayName("Monthly Target")
        .description("A Matomo site's visits this month against its monthly target, with a forecast.")
        .supportedFamilies([.systemSmall, .accessoryCircular])
        .contentMarginsDisabled()
    }
}
