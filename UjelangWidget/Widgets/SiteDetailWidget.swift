import SwiftUI
import UjelangCore
import UjelangDesign
import WidgetKit

/// Medium and large Home Screen widget showing a site's visits, delta, 7-day trend, and top 3 (medium) or 5 (large) pages today.
struct SiteDetailWidget: Widget {
    let kind = "com.mejatto.ujelang.widget.site-detail"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: kind,
            intent: SelectSiteIntent.self,
            provider: SiteWidgetProvider(includeTopPages: true)
        ) { entry in
            SiteDetailWidgetView(entry: entry.data)
                .widgetRefreshButton(
                    .site(profileID: entry.data.profileID, siteID: entry.data.siteID, includeTopPages: true),
                    isDemo: entry.data.isDemo
                )
                .widgetTextLimits()
                .containerBackground(SwissTheme.surface, for: .widget)
                .widgetURL(entry.data.deepLinkURL)
        }
        .configurationDisplayName("Site KPI & Top Pages")
        .description("Today's visits, 7-day trend, and top pages for a Matomo site.")
        .supportedFamilies([.systemMedium, .systemLarge])
        .contentMarginsDisabled()
    }
}
