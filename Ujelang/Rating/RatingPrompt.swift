import StoreKit
import SwiftUI
import UjelangCore

/// Asks for an App Store rating with the system's own dialog, when someone goes back from numbers they came to see.
/// `RatingPromptState` has the rules; Demo Mode never counts.
@MainActor
final class RatingPrompt {
    static let stateKey = "ratingPrompt"

    private let defaults: UserDefaults?
    private let version: String
    private let nowProvider: () -> Date
    private(set) var state: RatingPromptState
    /// Whether the last dashboard loaded. Nobody is asked right after an error, or before the first one of a launch.
    private var isWorking = false

    init(
        defaults: UserDefaults?,
        version: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "",
        nowProvider: @escaping () -> Date = Date.init
    ) {
        self.defaults = defaults
        self.version = version
        self.nowProvider = nowProvider
        state = defaults?.data(forKey: Self.stateKey)
            .flatMap { try? JSONDecoder().decode(RatingPromptState.self, from: $0) } ?? RatingPromptState()
    }

    /// A dashboard of one's own server has loaded, or could not.
    func dashboardLoaded(_ succeeded: Bool) {
        isWorking = succeeded
        if succeeded, state.noteUse(on: DayStamp(date: nowProvider())) {
            save()
        }
    }

    var isDue: Bool {
        isWorking && state.shouldAsk(on: DayStamp(date: nowProvider()), version: version)
    }

    /// Call right before the system is asked. It doesn't tell whether it showed the dialog, so each request counts.
    func noteQuestion() {
        state.noteQuestion(on: DayStamp(date: nowProvider()), version: version)
        save()
    }

    /// From a report to its dashboard, or from there to the overview. Another site is no way back, and neither is a path
    /// that the app itself shortens, see `AppState.shownPath`.
    static func isGoingBack(from old: [AppRoute], to new: [AppRoute]) -> Bool {
        new.count < old.count && old.starts(with: new)
    }

    private func save() {
        defaults?.set(try? JSONEncoder().encode(state), forKey: Self.stateKey)
    }
}

/// Watches for the moment to ask. `isBusy` tells whether something is in front of the screen.
struct RatingPromptModifier: ViewModifier {
    let appState: AppState
    let isBusy: () -> Bool

    @Environment(\.requestReview) private var requestReview
    @Environment(\.scenePhase) private var scenePhase
    @State private var question: Task<Void, Never>?

    private struct Position: Equatable {
        let path: [AppRoute]
        let waysBack: UInt
    }

    /// Lets the screen come to rest first; whoever goes on in the meantime is not interrupted.
    private static let delay: Duration = .seconds(1.5)

    func body(content: Content) -> some View {
        content
            .onChange(of: Position(path: appState.navigationPath, waysBack: appState.waysBack)) { old, new in
                question?.cancel()
                guard let prompt = appState.ratingPrompt, !appState.isDemoMode, prompt.isDue,
                      old.waysBack != new.waysBack
                else {
                    return
                }
                question = Task {
                    try? await Task.sleep(for: Self.delay)
                    guard !Task.isCancelled, prompt.isDue, !isBusy() else {
                        return
                    }
                    prompt.noteQuestion()
                    requestReview()
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active {
                    question?.cancel()
                }
            }
    }
}
