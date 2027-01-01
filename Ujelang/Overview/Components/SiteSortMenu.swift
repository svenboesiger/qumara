import SwiftUI
import UjelangCore

/// Menu with the order of the sites and the way to the groups.
struct SiteSortMenu<Label: View>: View {
    @Binding var sort: SiteSort
    let onManageGroups: () -> Void
    @ViewBuilder let label: Label

    var body: some View {
        Menu {
            // Toggles, as a menu shows no title for an inline picker.
            Section("Sort by") {
                ForEach(SiteSort.allCases, id: \.self) { order in
                    Toggle(order.title, isOn: Binding(get: { sort == order }, set: { _ in sort = order }))
                }
            }

            Button("Manage Groups", systemImage: "folder", action: onManageGroups)
        } label: {
            label
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Order and groups")
        .accessibilityValue(sort.title)
    }
}

extension SiteSort {
    var title: String {
        switch self {
        case .visits: String(localized: "Visits")
        case .name: String(localized: "Name")
        case .change: String(localized: "Change")
        }
    }
}
