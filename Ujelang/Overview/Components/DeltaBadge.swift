import SwiftUI
import UjelangCore
import UjelangDesign

/// Compact pill badge displaying a period-over-period percentage delta.
struct DeltaBadge: View {
    let delta: TrendDelta
    let onDark: Bool

    init(delta: TrendDelta, onDark: Bool = false) {
        self.delta = delta
        self.onDark = onDark
    }

    init(current: Int, previous: Int, onDark: Bool = false) {
        self.delta = MetricFormatter.trend(current: current, previous: previous)
        self.onDark = onDark
    }

    private var foregroundColor: Color {
        guard onDark else {
            return SwissDeltaStyle(direction: delta.direction).foreground
        }
        switch delta.direction {
        case .up:
            return Color(red: 52.0 / 255.0, green: 211.0 / 255.0, blue: 153.0 / 255.0)
        case .down:
            return Color(red: 252.0 / 255.0, green: 165.0 / 255.0, blue: 165.0 / 255.0)
        case .flat:
            return Color(red: 203.0 / 255.0, green: 213.0 / 255.0, blue: 225.0 / 255.0)
        case .new:
            return Color(red: 147.0 / 255.0, green: 197.0 / 255.0, blue: 253.0 / 255.0)
        }
    }

    private var backgroundColor: Color {
        guard onDark else {
            return SwissDeltaStyle(direction: delta.direction).background
        }
        switch delta.direction {
        case .up:
            return Color(red: 52.0 / 255.0, green: 211.0 / 255.0, blue: 153.0 / 255.0).opacity(0.16)
        case .down:
            return Color(red: 239.0 / 255.0, green: 68.0 / 255.0, blue: 68.0 / 255.0).opacity(0.20)
        case .flat:
            return Color.white.opacity(0.12)
        case .new:
            return Color(red: 59.0 / 255.0, green: 130.0 / 255.0, blue: 246.0 / 255.0).opacity(0.22)
        }
    }

    var body: some View {
        Text(delta.formatted)
            .swissFont(size: 11.5, weight: .semibold)
            .monospacedDigit()
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(backgroundColor, in: Capsule())
            .overlay {
                if onDark {
                    Capsule()
                        .strokeBorder(foregroundColor.opacity(0.28), lineWidth: 0.75)
                }
            }
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel(delta.accessibilityText)
    }
}
