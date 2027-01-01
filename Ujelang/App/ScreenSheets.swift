import Observation
import SwiftUI
import UjelangCore

/// The sheet a screen has opened. `RootNavigationView` shows it above both layouts: a sheet of a view that the
/// other layout replaces would close, and with it everything typed so far.
@MainActor
@Observable
final class ScreenSheets {
    enum Sheet: Identifiable, Hashable {
        /// The custom range of a dashboard.
        case dateRange(SiteDestination)
        /// The monthly visits target of a dashboard's site.
        case target(SiteDestination)
        case siteGroups
        case editServer(ServerProfile)

        var id: Self { self }
    }

    var current: Sheet?
    /// How often a link has closed everything. A view with a sheet of its own closes it when this changes.
    private(set) var closings: UInt = 0

    /// A link opens its screen: nothing may stay in front of it.
    func closeAll() {
        current = nil
        closings &+= 1
    }
}
