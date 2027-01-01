import SwiftUI
import UjelangCore
import WidgetKit

extension View {
    /// Puts an interactive refresh button (M5.2) in the widget's timestamp footer. Demo entries get none:
    /// there is nothing to fetch.
    func widgetRefreshButton(_ target: WidgetRefreshTarget, isDemo: Bool) -> some View {
        environment(
            \.widgetRefreshButton,
            isDemo ? nil : AnyView(
                Button(intent: RefreshWidgetIntent(target)) {
                    WidgetRefreshGlyph()
                }
                .buttonStyle(.plain)
            )
        )
    }
}
