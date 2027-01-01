#if !targetEnvironment(macCatalyst)
import AppIntents
import SwiftUI
import WidgetKit

/// Button for Control Center, the Lock Screen and the Action button that opens a site's dashboard.
@available(iOS 18.0, *)
struct OpenSiteControl: ControlWidget {
    static let kind = "com.mejatto.ujelang.control.open-site"

    var body: some ControlWidgetConfiguration {
        AppIntentControlConfiguration(kind: Self.kind, intent: SelectSiteControlIntent.self) { configuration in
            ControlWidgetButton(action: OpenSiteControlIntent(site: configuration.site)) {
                Label(configuration.site?.siteName ?? String(localized: "Overview"), systemImage: "chart.xyaxis.line")
            }
        }
        .displayName("Open Site")
        .description("Opens a Matomo site's dashboard in Qumara.")
        .promptsForUserConfiguration()
    }
}
#endif
