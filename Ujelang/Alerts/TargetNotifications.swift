import UjelangCore
import WidgetKit

/// What follows a changed monthly target (P2.6): the target widget shows it, the alert check is queued for a
/// target that wants its "reached" notification (or cancelled without one), and when that notification is turned on
/// the system asks whether Qumara may send notifications, as it does for the first alert. Demo Mode's targets are
/// not stored and change nothing.
@MainActor
struct TargetNotifications {
    var authorizer: any NotificationAuthorizing = SystemNotificationAuthorizer()
    var onChanged: () -> Void = { BackgroundAlerts.scheduleIfNeeded() }
    var onTurnedOn: () -> Void = { BackgroundAlerts.turnedOn() }
    var reloadWidget: () -> Void = { WidgetCenter.shared.reloadTimelines(ofKind: TargetWidgetEntryData.widgetKind) }

    /// - Parameters:
    ///   - old: the site's target before; `nil` when it had none.
    ///   - new: the one stored now; `nil` when it was removed.
    func targetChanged(from old: SiteTarget?, to new: SiteTarget?, isDemo: Bool) async {
        guard !isDemo, old != new else { return }
        reloadWidget()
        let isTurnedOn = new?.notifies == true && old?.notifies != true
        if isTurnedOn {
            // Without permission the setting stays; the sheet says that the system won't show it.
            _ = await authorizer.requestAuthorization()
        }
        onChanged()
        if isTurnedOn { onTurnedOn() }
    }
}
