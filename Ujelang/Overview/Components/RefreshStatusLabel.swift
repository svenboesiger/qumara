import SwiftUI
import UjelangDesign

/// Small status line under the period picker: "Updated 14:32" from the snapshot's fetch time,
/// or a spinner with "Updating…" while a load is in flight.
struct RefreshStatusLabel: View {
    let fetchedAt: Date?
    let isLoading: Bool

    var body: some View {
        HStack(spacing: 6) {
            if isLoading {
                ProgressView()
                    .controlSize(.mini)
                Text("Updating…")
            } else if let fetchedAt {
                Text("Updated \(Text(fetchedAt, format: .dateTime.hour().minute()))")
            }
        }
        .font(.caption)
        .foregroundStyle(SwissTheme.inkSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
        .accessibilityElement(children: .combine)
    }

    /// Whether there is anything to show.
    static func isVisible(fetchedAt: Date?, isLoading: Bool) -> Bool {
        isLoading || fetchedAt != nil
    }
}
