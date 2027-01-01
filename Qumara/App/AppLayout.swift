import SwiftUI

/// How the app divides its window.
enum AppLayout: Equatable, Sendable {
    /// One screen at a time.
    case stack
    /// The sites in a sidebar, the selected one next to it.
    case split
    /// Two neighbouring screens in the halves of a folding iPhone.
    case panes
}

private struct LayoutGenerationKey: EnvironmentKey {
    static let defaultValue: UInt = 0
}

extension EnvironmentValues {
    /// How often the layout has changed, see `ScreenLoad`.
    var layoutGeneration: UInt {
        get { self[LayoutGenerationKey.self] }
        set { self[LayoutGenerationKey.self] = newValue }
    }
}

/// Keeps a screen from loading again only because another layout shows it. SwiftUI starts the new views' tasks
/// anew, though their model already has everything. Within one layout a screen loads each time it appears, except in
/// one half of two (`inPane`): nothing covers it there, so it only appears again when it moves to the other half.
@MainActor
final class ScreenLoad {
    /// Stands for the generation in the halves. `ScreenModels.arrange` tells which screens come back.
    static let inPane = UInt.max

    private var finished: (key: AnyHashable, generation: UInt)?

    /// - Parameters:
    ///   - key: what is loaded, such as the range; another one always loads.
    ///   - generation: `EnvironmentValues.layoutGeneration`.
    func run(_ key: some Hashable, in generation: UInt, _ load: () async -> Void) async {
        let key = AnyHashable(key)
        if let finished, finished.key == key, finished.generation != generation || generation == Self.inPane {
            self.finished = (key, generation)
            return
        }
        finished = nil
        await load()
        // A load cut short by the change of layout is made up for by the new one.
        if !Task.isCancelled {
            finished = (key, generation)
        }
    }

    /// Pull to refresh. Only a refresh that ran to its end leaves the screen finished: SwiftUI ends it with the view
    /// it belongs to, and the new layout's view, which may come first, must load instead.
    func refresh(_ load: () async -> Void) async {
        let before = finished
        finished = nil
        await load()
        if !Task.isCancelled, finished == nil {
            finished = before
        }
    }

    /// Part of what was loaded was given up.
    func forget() {
        finished = nil
    }
}
