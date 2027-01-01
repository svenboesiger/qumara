import AppIntents
import Foundation
import UjelangCore
import WidgetKit

/// Refresh button on the small and medium widgets (M5.2). WidgetKit runs `perform()` and reloads the
/// widget's timeline afterwards; the fresh numbers are already in the cache by then.
struct RefreshWidgetIntent: AppIntent {
    static var title: LocalizedStringResource { "Refresh Widget" }
    static var description: IntentDescription {
        IntentDescription("Fetches the latest numbers from your Matomo server for this widget.")
    }

    /// Only meaningful from a widget button, so it is not offered in Shortcuts or Spotlight.
    static var isDiscoverable: Bool { false }

    /// `WidgetRefreshTarget.parameters`.
    @Parameter(title: "Widget")
    var target: String

    init() {
        target = ""
    }

    init(_ target: WidgetRefreshTarget) {
        self.target = target.parameters
    }

    func perform() async throws -> some IntentResult {
        if let target = WidgetRefreshTarget(parameters: target) {
            await WidgetDataLoader.shared().refresh(target)
        }
        return .result()
    }
}
