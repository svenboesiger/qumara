import SwiftUI
import UjelangCore
import UjelangDesign

/// The visit selected in the visitor log, next to the list. Personal data under the same rules as in
/// `VisitorLogView`: covered while the app is not active, copied on this device only, no way to share it.
struct VisitDetailView: View {
    let viewModel: VisitorLogViewModel

    var body: some View {
        ScrollView {
            if let visit = viewModel.selectedVisit {
                VisitRow(
                    entry: visit, now: viewModel.now, style: .detail, activeFilter: viewModel.filter,
                    onFilter: { viewModel.show(only: $0) }
                )
                // "Copied" belongs to one visit.
                .id(visit.id)
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
                .swissCard(cornerRadius: 16)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            } else if !viewModel.entries.isEmpty {
                ContentUnavailableView(
                    "Choose a visit", systemImage: "person.text.rectangle", description: Text("Its details appear here.")
                )
                .padding(.top, 36)
            }
        }
        .frame(maxWidth: .infinity)
        .background(SwissTheme.canvas.ignoresSafeArea())
        .privacyCovered()
        .navigationTitle(Text("Visit"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(SwissTheme.canvas, for: .navigationBar)
    }
}
