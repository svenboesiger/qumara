import UjelangCore
import WidgetKit

struct SiteWidgetEntry: TimelineEntry {
    let date: Date
    let data: SiteWidgetEntryData
    var metric: SiteMetric = .visits
}

/// Timeline provider shared by the single-site widgets; `includeTopPages` adds the top pages the
/// Site KPI & Top Pages widget shows.
struct SiteWidgetProvider: AppIntentTimelineProvider {
    let includeTopPages: Bool

    func placeholder(in context: Context) -> SiteWidgetEntry {
        let now = Date()
        return SiteWidgetEntry(
            date: now,
            data: WidgetDataLoader.demoSiteEntry(includeTopPages: includeTopPages, now: now)
        )
    }

    /// Gallery and transient snapshots never touch the network: cached data, or the Demo placeholder in the
    /// widget gallery when nothing is cached yet.
    func snapshot(for configuration: SelectSiteIntent, in context: Context) async -> SiteWidgetEntry {
        let now = Date()
        let data = await WidgetDataLoader.shared().loadSiteEntry(
            pinnedProfileID: configuration.site?.profileID,
            pinnedSiteID: configuration.site?.siteID,
            includeTopPages: includeTopPages,
            policy: .cacheOnly,
            now: now
        )
        if context.isPreview, data.status.noDataReason != nil {
            return SiteWidgetEntry(
                date: now,
                data: WidgetDataLoader.demoSiteEntry(includeTopPages: includeTopPages, now: now),
                metric: configuration.metric.siteMetric
            )
        }
        return SiteWidgetEntry(date: now, data: data, metric: configuration.metric.siteMetric)
    }

    func timeline(for configuration: SelectSiteIntent, in context: Context) async -> Timeline<SiteWidgetEntry> {
        let now = Date()
        let data = await WidgetDataLoader.shared().loadSiteEntry(
            pinnedProfileID: configuration.site?.profileID,
            pinnedSiteID: configuration.site?.siteID,
            includeTopPages: includeTopPages,
            policy: .cacheIfFresh,
            now: now
        )
        let entry = SiteWidgetEntry(date: now, data: data, metric: configuration.metric.siteMetric)
        let refreshSeconds: TimeInterval = data.status == .live || data.isDemo ? 1800 : 900
        return Timeline(entries: [entry], policy: .after(now.addingTimeInterval(refreshSeconds)))
    }
}
