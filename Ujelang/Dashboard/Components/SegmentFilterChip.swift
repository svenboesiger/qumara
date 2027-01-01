import SwiftUI
import UjelangCore
import UjelangDesign

/// Filter chip under the period picker: "All visits" or one of the site's saved Matomo segments.
struct SegmentFilterChip: View {
    let segments: [SavedSegment]
    @Binding var selection: SavedSegment?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var isFiltered: Bool { selection != nil }

    var body: some View {
        HStack {
            Menu {
                Picker(selection: $selection) {
                    Label("All Visits", systemImage: "person.3").tag(SavedSegment?.none)
                    ForEach(segments) { segment in
                        Text(segment.name).tag(SavedSegment?.some(segment))
                    }
                } label: {
                    Text("Segment")
                }
                .pickerStyle(.inline)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isFiltered ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                        .accessibilityHidden(true)
                    Text(selection?.name ?? String(localized: "All Visits"))
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                        .multilineTextAlignment(.leading)
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .accessibilityHidden(true)
                }
                .swissFont(size: 13, weight: .semibold)
                .foregroundStyle(isFiltered ? SwissTheme.primaryActionForeground : SwissTheme.inkSecondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(isFiltered ? SwissTheme.indigo : SwissTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(SwissTheme.border, lineWidth: isFiltered ? 0 : 1))
                .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            .accessibilityLabel(Text("Segment"))
            .accessibilityValue(Text(selection?.name ?? String(localized: "All Visits")))

            Spacer(minLength: 0)
        }
    }
}

/// Shown instead of the charts when a segment returned no visits at all.
struct SegmentEmptyState: View {
    let segment: SavedSegment
    let showAllVisits: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("No Visits in This Segment", systemImage: "line.3.horizontal.decrease.circle")
        } description: {
            Text(segment.isPreProcessed
                ? "Matomo has no visits for “\(segment.name)” in this period."
                : "Matomo has no data for “\(segment.name)” in this period. Segments that aren't pre-processed only show data when the server processes reports in the browser, or after the next archiving run.")
        } actions: {
            Button("Show All Visits", action: showAllVisits)
                .buttonStyle(.borderedProminent)
        }
        .padding(.top, 24)
    }
}
