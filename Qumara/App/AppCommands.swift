import Observation
import SwiftUI

/// Carries keyboard shortcuts and menu items from the scene to the views that carry them out.
@MainActor
@Observable
final class AppCommandCenter {
    enum Command: Sendable {
        case refresh, searchSites, showSettings
    }

    struct Request: Equatable {
        let command: Command
        let number: UInt
    }

    private(set) var request: Request?
    /// Whether the sites with their search field are next to the content.
    var canSearchSites = false

    func send(_ command: Command) {
        request = Request(command: command, number: (request?.number ?? 0) &+ 1)
    }
}

/// ⌘, for the app's settings, ⌘R and ⌘F. iPadOS lists them while ⌘ is held down.
struct AppCommands: Commands {
    let center: AppCommandCenter
    /// Welcome has nothing to refresh, search or set.
    let isEnabled: Bool

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings") { center.send(.showSettings) }
                .keyboardShortcut(",")
                .disabled(!isEnabled)
        }
        CommandGroup(before: .toolbar) {
            Button("Refresh") { center.send(.refresh) }
                .keyboardShortcut("r")
                .disabled(!isEnabled)
            Button("Search Sites") { center.send(.searchSites) }
                .keyboardShortcut("f")
                .disabled(!isEnabled || !center.canSearchSites)
        }
    }
}
