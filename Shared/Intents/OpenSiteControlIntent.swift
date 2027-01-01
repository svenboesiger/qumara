#if !targetEnvironment(macCatalyst)
import AppIntents
import Foundation
import UjelangCore

// Everything about the Control Center button is here and in `OpenSiteControl.swift`; controls don't exist on
// Mac Catalyst.

/// The site a control opens.
@available(iOS 18.0, *)
struct SelectSiteControlIntent: ControlConfigurationIntent {
    static var title: LocalizedStringResource { "Select Site" }
    static var description: IntentDescription {
        IntentDescription("Choose a Matomo site to open, or leave unset to open the overview.")
    }

    @Parameter(title: "Site")
    var site: SiteWidgetEntity?
}

/// Opens Qumara from a control. The link goes through a file (`PendingRouteStore`) that the app takes when it
/// becomes active, so it doesn't matter which process runs this.
@available(iOS 18.0, *)
struct OpenSiteControlIntent: AppIntent {
    static var title: LocalizedStringResource { "Open Site" }
    static var description: IntentDescription {
        IntentDescription("Opens a Matomo site's dashboard in Qumara.")
    }

    static var openAppWhenRun: Bool { true }

    /// Shortcuts and Siri have `OpenSiteIntent`.
    static var isDiscoverable: Bool { false }

    @Parameter(title: "Site")
    var site: SiteWidgetEntity?

    init() {}

    init(site: SiteWidgetEntity?) {
        self.site = site
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        try save(containerURL: UjelangIdentifiers.sharedContainerURL())
        // In the app this can run after the scene became active.
        NotificationCenter.default.post(name: PendingRouteStore.didSave, object: nil)
        return .result()
    }

    /// Without a site, the overview; before a server is set up, the app just opens.
    func save(containerURL: URL, now: Date = Date()) throws {
        let route = site.map { DeepLinkRoute.site(profileID: $0.profileID, siteID: $0.siteID) }
            ?? ProfileRegistry(containerURL: containerURL).load().overviewRoute
        if let route {
            try PendingRouteStore(containerURL: containerURL).save(url: route.url, now: now)
        }
    }
}
#endif
