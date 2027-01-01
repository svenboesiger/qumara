/// When the Watch asks the iPhone for a payload (`WatchSyncPayload.request`): until it got one, once per launch. Without
/// an answer it asks again only when the iPhone comes into reach.
public struct WatchSyncQuestion: Sendable {
    private enum State {
        case open, asked, answered
    }

    private var state = State.open

    public init() {}

    /// Call at launch and when the iPhone's reach changes. `true`: send the question now, and report what comes of it.
    public mutating func ask(isReachable: Bool) -> Bool {
        guard isReachable, state == .open else { return false }
        state = .asked
        return true
    }

    /// - Parameter payload: `nil` when the answer held none: the iPhone has no server list or can't read it now.
    public mutating func answered(_ payload: WatchSyncPayload?) {
        state = payload == nil ? .open : .answered
    }

    public mutating func failed() {
        if state == .asked { state = .open }
    }
}
