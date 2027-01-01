import Foundation
import UjelangCore
import WatchConnectivity

/// What `PhoneWatchLink` needs of `WCSession`; tests have a stand-in.
@MainActor
protocol WatchSession: AnyObject {
    /// Whether there is a Watch with Qumara on it.
    var canSend: Bool { get }
    /// What was sent last. The system keeps it until something else is sent.
    var applicationContext: [String: Any] { get }
    func updateApplicationContext(_ context: [String: Any]) throws
}

extension WCSession: WatchSession {
    var canSend: Bool { activationState == .activated && isPaired && isWatchAppInstalled }
}

/// Hands servers, tokens, favourites and Demo Mode to the user's Watch (`WatchSyncPayload`). Without a Watch that has
/// the app it does nothing.
@MainActor
final class PhoneWatchLink: NSObject {
    private let session: any WatchSession
    private let payload: (Date, _ last: WatchSyncPayload?) throws -> WatchSyncPayload?
    private let onError: (Error) -> Void

    /// - Parameter payload: what there is to send now, see
    ///   `WatchSyncPayload.init(registry:tokenStore:preferences:last:sentAt:)`.
    init(
        session: any WatchSession, payload: @escaping (Date, _ last: WatchSyncPayload?) throws -> WatchSyncPayload?,
        onError: @escaping (Error) -> Void
    ) {
        self.session = session
        self.payload = payload
        self.onError = onError
    }

    /// Call after every change; what the Watch was sent already isn't sent again. A deleted server's token stays with
    /// the system until the next payload, so an empty one goes out, too.
    func send(now: Date = Date()) {
        guard session.canSend, let next = next(now: now), next.last?.hasSameContent(as: next.payload) != true else { return }
        send(next.payload)
    }

    /// The answer to the Watch's own question; empty when there is nothing to say.
    func answer(to message: [String: Any], now: Date = Date()) -> [String: Any] {
        guard message as? [String: String] == WatchSyncPayload.request, let next = next(now: now),
              let context = try? next.payload.applicationContext()
        else {
            return [:]
        }
        // Keeps the time of this answer: the next payload has to be newer.
        if session.canSend { send(next.payload) }
        return context
    }

    /// The Watch ignores what isn't newer than the last, whatever the clock here says.
    private func next(now: Date) -> (payload: WatchSyncPayload, last: WatchSyncPayload?)? {
        let last = WatchSyncPayload(applicationContext: session.applicationContext)
        do {
            let date = last.map { max(now, $0.sentAt.addingTimeInterval(0.001)) } ?? now
            return try payload(date, last).map { ($0, last) }
        } catch {
            onError(error)
            return nil
        }
    }

    private func send(_ payload: WatchSyncPayload) {
        do {
            try session.updateApplicationContext(payload.applicationContext())
        } catch WCError.deviceNotPaired, WCError.watchAppNotInstalled {
            // Since `canSend`.
        } catch {
            onError(error)
        }
    }
}

extension PhoneWatchLink: WCSessionDelegate {
    /// Only where `WCSession.isSupported()`: not on a Mac or an iPad.
    func start() {
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    nonisolated func session(
        _ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?
    ) {
        Task { @MainActor in send() }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    /// Another Watch is in use now.
    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    /// Paired, or Qumara was installed on the Watch.
    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in send() }
    }

    nonisolated func session(
        _ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void
    ) {
        nonisolated(unsafe) let (message, replyHandler) = (message, replyHandler)
        Task { @MainActor in replyHandler(answer(to: message)) }
    }
}
