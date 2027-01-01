import SwiftUI
import UjelangCore
import UjelangDesign
import WidgetKit

/// Home Screen, Lock Screen and StandBy widget displaying a single site's visits today, delta, and mini sparkline.
struct SiteKPIWidget: Widget {
    let kind = "com.mejatto.ujelang.widget.site-kpi"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: kind,
            intent: SelectSiteIntent.self,
            provider: SiteWidgetProvider(includeTopPages: false)
        ) { entry in
            SiteKPIWidgetView(entry: entry.data, metric: entry.metric)
                .widgetRefreshButton(
                    .site(profileID: entry.data.profileID, siteID: entry.data.siteID, includeTopPages: false),
                    isDemo: entry.data.isDemo
                )
                .widgetTextLimits()
                .containerBackground(SwissTheme.surface, for: .widget)
                .widgetURL(entry.data.deepLinkURL)
        }
        .configurationDisplayName("Site Visits")
        .description("Today's visits, day-over-day delta, and 7-day trend for a Matomo site.")
        .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryRectangular, .accessoryInline])
        .contentMarginsDisabled()
    }
}
