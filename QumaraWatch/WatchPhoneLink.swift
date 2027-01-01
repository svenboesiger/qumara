import Foundation
import Observation
import UjelangCore
import WatchConnectivity
import WidgetKit

/// Takes over what the iPhone sends (`WatchSyncPayload`) into the Watch's own files and Keychain, and asks for it
/// (`WatchSyncQuestion`). Without the iPhone the Watch keeps what it has.
@MainActor
@Observable
final class WatchPhoneLink: NSObject {
    private var receiver: WatchSyncReceiver
    /// Counts what was taken over: screens load again.
    private(set) var revision = 0

    /// The servers the iPhone handed over.
    var servers: [ServerProfile] { receiver.servers }
    var isDemoMode: Bool { receiver.isDemoMode }

    /// Whether there is something to show: a server, or Demo Mode.
    var isConnected: Bool { !servers.isEmpty || isDemoMode }

    @ObservationIgnored private var question = WatchSyncQuestion()

    override init() {
        let containerURL = UjelangIdentifiers.sharedContainerURL()
        receiver = WatchSyncReceiver(
            registry: ProfileRegistry(containerURL: containerURL),
            tokenStore: KeychainTokenStore.watch(containerURL: containerURL),
            preferences: SitePreferencesStore(containerURL: containerURL)
        )
        super.init()
    }

    func start() {
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    /// For the background task the system starts when the iPhone sent something: returns when it has arrived.
    func finishReceiving() async {
        for _ in 0..<50 where WCSession.default.activationState != .activated || WCSession.default.hasContentPending {
            guard (try? await Task.sleep(for: .milliseconds(200))) != nil else { return }
        }
        // What was delivered last may still wait for its turn here; it does no harm twice.
        take(WatchSyncPayload(applicationContext: WCSession.default.receivedApplicationContext))
    }

    /// Call when the app comes to the front: it may have been started before its files could be read.
    func readAgain() {
        take(nil)
    }

    /// Works without an iPhone.
    func startDemoMode() {
        if receiver.startDemoMode() { announceChange() }
    }

    private func take(_ payload: WatchSyncPayload?) {
        if receiver.take(payload) { announceChange() }
    }

    private func announceChange() {
        revision += 1
        WidgetCenter.shared.reloadAllTimelines()
        // The sites a complication can be set to.
        WidgetCenter.shared.invalidateConfigurationRecommendations()
    }

    private func ask() {
        guard question.ask(isReachable: WCSession.default.isReachable) else { return }
        // WatchConnectivity calls both on a queue of its own. Without `@Sendable` they would belong to the main actor,
        // and the app would crash there.
        WCSession.default.sendMessage(WatchSyncPayload.request, replyHandler: { @Sendable context in
            let payload = WatchSyncPayload(applicationContext: context)
            Task { @MainActor in
                self.question.answered(payload)
                self.take(payload)
            }
        }, errorHandler: { @Sendable _ in
            Task { @MainActor in self.question.failed() }
        })
    }
}

extension WatchPhoneLink: WCSessionDelegate {
    nonisolated func session(
        _ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?
    ) {
        let payload = WatchSyncPayload(applicationContext: session.receivedApplicationContext)
        Task { @MainActor in
            take(payload)
            ask()
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        let payload = WatchSyncPayload(applicationContext: applicationContext)
        Task { @MainActor in take(payload) }
    }

    /// The iPhone was out of reach at launch.
    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor in ask() }
    }
}
