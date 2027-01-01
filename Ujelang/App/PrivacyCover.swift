import SwiftUI
import UIKit
import UjelangDesign

/// Covers a screen whenever the app is not active, because iOS then stores a picture of the screen for the app
/// switcher. On the Mac that includes a window behind another.
private struct PrivacyCover: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isWindowInFront) private var isWindowInFront

    private var isCovered: Bool { scenePhase != .active || !isWindowInFront }

    func body(content: Content) -> some View {
        content
            .accessibilityHidden(isCovered)
            .overlay {
                if isCovered {
                    SwissTheme.canvas
                        .ignoresSafeArea()
                        .overlay {
                            Image(systemName: "eye.slash.fill")
                                .font(.largeTitle)
                                .foregroundStyle(SwissTheme.inkMuted)
                                .accessibilityHidden(true)
                        }
                }
            }
    }
}

extension View {
    /// Hides the screen behind the canvas colour and an icon while the app is not active or its window is not in front.
    func privacyCovered() -> some View {
        modifier(PrivacyCover())
    }
}

/// Whether the window is the one in use. On the Mac a window behind another stays active as a scene; elsewhere the
/// trait never says inactive.
private struct WindowInFrontKey: UITraitBridgedEnvironmentKey {
    static let defaultValue = true

    static func read(from traitCollection: UITraitCollection) -> Bool {
        traitCollection.activeAppearance != .inactive
    }

    static func write(to mutableTraits: inout any UIMutableTraits, value: Bool) {
        mutableTraits.activeAppearance = value ? .active : .inactive
    }
}

extension EnvironmentValues {
    fileprivate var isWindowInFront: Bool {
        get { self[WindowInFrontKey.self] }
        set { self[WindowInFrontKey.self] = newValue }
    }
}
