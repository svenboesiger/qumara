import SwiftUI
import UjelangCore
import UjelangDesign

/// What goes into the PDF report: four switches, how many pages that makes, and the button that shares it.
/// The report is made from the figures the dashboard had when the sheet opened.
struct ReportOptionsSheet: View {
    @State private var content: ReportContent
    @Environment(\.dismiss) private var dismiss

    init(content: ReportContent) {
        _content = State(initialValue: content)
    }

    private var pageCount: Int {
        ReportRenderer.pages(for: content).count
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Summary", isOn: $content.options.includesSummary)
                    Toggle("Pages, referrers and countries", isOn: $content.options.includesLists)
                    Toggle("Goals", isOn: $content.options.includesGoals)
                    Toggle("What Changed", isOn: $content.options.includesChanges)
                } header: {
                    Text("In the report")
                } footer: {
                    Text("Parts without figures in this period are left out.")
                }
                .listRowBackground(SwissTheme.surface)

                Section {
                    Text("\(pageCount) pages", comment: "Length of the PDF report, e.g. 3 pages")
                        .monospacedDigit()
                } footer: {
                    Text("The report is made on this device from the figures on your dashboard.")
                }
                .listRowBackground(SwissTheme.surface)

                Section {
                    ShareLink(
                        item: ReportPDFFile(content: content),
                        preview: SharePreview(
                            Text(verbatim: "\(content.siteName) – \(content.rangeTitle)"), image: Image(systemName: "doc.richtext")
                        )
                    ) {
                        Label("Share PDF", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                }
                .listRowBackground(SwissTheme.surface)
            }
            .scrollContentBackground(.hidden)
            .background(SwissTheme.canvas.ignoresSafeArea())
            .tint(SwissTheme.cobalt)
            .navigationTitle("PDF Report")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
        }
        // Full height: at half height the share button was below the fold on an upright iPad.
        .presentationDetents([.large])
    }
}

/// The sheet's content, identified per opening: the report of one dashboard at one moment.
struct ReportDraft: Identifiable {
    let id = UUID()
    let content: ReportContent
}
