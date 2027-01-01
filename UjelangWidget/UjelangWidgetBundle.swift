import SwiftUI
import WidgetKit

@main
struct UjelangWidgetBundle: WidgetBundle {
    var body: some Widget {
        SiteKPIWidget()
        TopSitesWidget()
        SiteDetailWidget()
        GoalsWidget()
        LiveVisitorsWidget()
        TargetWidget()
        #if !targetEnvironment(macCatalyst)
        if #available(iOS 18.0, *) {
            OpenSiteControl()
        }
        #endif
    }
}
