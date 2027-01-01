import SwiftUI
import UjelangCore
import UjelangDesign

/// The overview's six periods as a capsule.
struct OverviewPeriodPicker: View {
    @Binding var period: OverviewPeriod
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// At accessibility text sizes the six periods no longer fit side by side, so the row scrolls.
    @ViewBuilder
    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            ScrollView(.horizontal, showsIndicators: false) {
                periodSegmentedRow
            }
        } else {
            periodSegmentedRow
        }
    }

    private var periodSegmentedRow: some View {
        HStack(spacing: 2) {
            ForEach(OverviewPeriod.allCases, id: \.self) { value in
                periodButton(title: value.shortLabel, value: value)
            }
        }
        .padding(3)
        .background(SwissTheme.surface, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(SwissTheme.border, lineWidth: 1)
        )
        .shadow(color: SwissTheme.cardShadow, radius: 4, y: 1)
    }

    private func periodButton(title: String, value: OverviewPeriod) -> some View {
        let isSelected = period == value
        return Button {
            period = value
        } label: {
            Text(title)
                .swissFont(size: 12.5, weight: isSelected ? .semibold : .medium)
                .foregroundStyle(isSelected ? SwissTheme.primaryActionForeground : SwissTheme.inkSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .fixedSize(horizontal: dynamicTypeSize.isAccessibilitySize, vertical: false)
                .padding(.horizontal, dynamicTypeSize.isAccessibilitySize ? 12 : 0)
                .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? nil : .infinity)
                .padding(.vertical, 7)
                .background {
                    if isSelected {
                        Capsule()
                            .fill(SwissTheme.primaryActionBackground)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(value.accessibilityTitle)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
