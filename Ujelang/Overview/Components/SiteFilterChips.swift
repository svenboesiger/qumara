import SwiftUI
import UjelangCore
import UjelangDesign

/// "All · Favourites · <groups>": chooses which sites the overview shows.
struct SiteFilterChips: View {
    let groups: [SiteGroup]
    @Binding var selection: SiteFilter
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(.all) { Text("All") }
                chip(.favourites) { Label("Favourites", systemImage: "star.fill") }
                ForEach(groups) { group in
                    chip(.group(group.id)) { Text(group.name) }
                }
            }
        }
        .scrollClipDisabled()
        // The touch targets reach into the space around the row; only the capsules count for the layout.
        .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 0 : -7)
    }

    private func chip(_ filter: SiteFilter, @ViewBuilder label: () -> some View) -> some View {
        let isSelected = selection == filter
        return Button {
            selection = filter
        } label: {
            label()
                .labelStyle(ChipLabelStyle())
                .swissFont(size: 12.5, weight: isSelected ? .semibold : .medium)
                .foregroundStyle(isSelected ? SwissTheme.primaryActionForeground : SwissTheme.inkSecondary)
                .lineLimit(1)
                .padding(.horizontal, 13)
                .padding(.vertical, 7)
                .background(isSelected ? SwissTheme.primaryActionBackground : SwissTheme.surface, in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(isSelected ? .clear : SwissTheme.border, lineWidth: 1)
                )
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private struct ChipLabelStyle: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: 4) {
                configuration.icon
                    .imageScale(.small)
                    .accessibilityHidden(true)
                configuration.title
            }
        }
    }
}
