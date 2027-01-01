import SwiftUI
import UjelangCore
import WidgetKit

@main
struct QumaraWatchApp: App {
    @State private var link: WatchPhoneLink
    @State private var model: WatchModel
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let link = WatchPhoneLink()
        // Here, not in a view: the system also starts the app in the background when the iPhone sent something.
        link.start()
        _link = State(initialValue: link)
        _model = State(initialValue: WatchModel(
            servers: { link.servers }, preferences: SitePreferencesStore(containerURL: UjelangIdentifiers.sharedContainerURL()),
            loader: { WidgetDataLoader.shared(freshnessWindow: $0) }
        ))
    }

    var body: some Scene {
        WindowGroup {
            WatchRootView(link: link, model: model, isActive: scenePhase == .active)
        }
        .onChange(of: scenePhase) {
            if scenePhase == .active {
                link.readAgain()
            } else if model.takeNewNumbers() {
                // From the cache the screens just filled.
                WidgetCenter.shared.reloadAllTimelines()
                WidgetCenter.shared.invalidateConfigurationRecommendations()
            }
        }
        .backgroundTask(.watchConnectivity) {
            await link.finishReceiving()
        }
    }
}

/// The screens with their loading: only the one in front loads, and only while the app is active.
private struct WatchRootView: View {
    let link: WatchPhoneLink
    @Bindable var model: WatchModel
    let isActive: Bool

    var body: some View {
        NavigationStack(path: $model.path) {
            // Numbers grow old while the screen is on, also with the wrist down.
            TimelineView(.everyMinute) { timeline in
                WatchSitesView(
                    content: model.sites, isConnected: link.isConnected, now: latest(timeline.date), startDemoMode: link.startDemoMode
                )
            }
            .loads(model.loading(of: nil, isActive: isActive && link.isConnected), with: model)
            .navigationDestination(for: WatchSiteRoute.self) { route in
                TimelineView(.everyMinute) { timeline in
                    WatchSiteView(content: model.content(of: route), now: latest(timeline.date))
                }
                .loads(model.loading(of: route, isActive: isActive), with: model)
                // Another site is another screen, at its top.
                .id(route)
            }
        }
        .onChange(of: link.revision) {
            model.startOver(servers: link.servers, isDemoMode: link.isDemoMode)
        }
        .onOpenURL { model.open($0, servers: link.servers) }
    }

    /// The timeline's date is the last full minute, and a number can be from after it.
    private func latest(_ date: Date) -> Date {
        max(date, Date())
    }
}

extension View {
    fileprivate func loads(_ loading: WatchLoading, with model: WatchModel) -> some View {
        task(id: loading) { await model.follow(loading) }
    }
}
