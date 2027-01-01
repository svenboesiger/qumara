#if !targetEnvironment(macCatalyst)
import BackgroundTasks
import Foundation
import SwiftUI
import UjelangCore

/// Background refresh: iOS decides when the task runs. The Mac has none, see `MacSupport`.
extension BackgroundAlerts {
    /// Schedules the next refresh when a live server has alert rules or a monthly target that notifies, or the weekly
    /// summary is on; otherwise cancels any pending one (Demo Mode, none of them).
    static func scheduleIfNeeded(refresher: BackgroundRefresher = .shared(), now: Date = Date()) {
        let scheduler = BGTaskScheduler.shared
        guard refresher.shouldSchedule() else {
            scheduler.cancel(taskRequestWithIdentifier: BackgroundRefresher.taskIdentifier)
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: BackgroundRefresher.taskIdentifier)
        request.earliestBeginDate = now.addingTimeInterval(BackgroundRefresher.minimumInterval)
        try? scheduler.submit(request)
    }

    /// The first alert or the weekly summary was turned on. iOS checks when it runs the scheduled task.
    static func turnedOn() {}

    /// The `.backgroundTask(.appRefresh(...))` handler.
    static func handleAppRefresh() async {
        let refresher = BackgroundRefresher.shared()
        // Schedule the next run first, so an expired task still leaves one queued.
        scheduleIfNeeded(refresher: refresher)
        await check(refresher: refresher)
    }
}

extension Scene {
    func alertRefreshTask() -> some Scene {
        backgroundTask(.appRefresh(BackgroundRefresher.taskIdentifier)) {
            await BackgroundAlerts.handleAppRefresh()
        }
    }
}
#endif
