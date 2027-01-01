import SwiftUI
import UjelangCore
import UjelangDesign

/// A site's year as a picture: the preview, its format, the year, whether it names the site, and the button that
/// shares it. The picture is made on this device.
struct YearInReviewSheet: View {
    @Bindable var viewModel: YearInReviewViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale

    private var content: YearInReviewContent? {
        viewModel.content(isDark: colorScheme == .dark)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    preview
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                } footer: {
                    if let staleNote {
                        Text(verbatim: staleNote)
                    }
                }

                if let content {
                    options
                } else if viewModel.selectableYears.count > 1 {
                    Section { yearPicker }
                        .listRowBackground(SwissTheme.surface)
                }
            }
            .listSectionSpacing(.compact)
            .contentMargins(.top, 0, for: .scrollContent)
            // The picture starts right below the title: no room for a header the first section doesn't have.
            .environment(\.defaultMinListHeaderHeight, 0)
            .scrollContentBackground(.hidden)
            .background(SwissTheme.canvas.ignoresSafeArea())
            // Below the list, not in it: the button stays in view however tall the picture is.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let content {
                    shareButton(content)
                }
            }
            .tint(SwissTheme.cobalt)
            .navigationTitle("Year in Review")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.large])
        .task(id: viewModel.loadRequest) {
            await viewModel.load()
        }
    }

    private func shareButton(_ content: YearInReviewContent) -> some View {
        ShareLink(
            item: YearInReviewImage(content: content),
            preview: SharePreview(Text(verbatim: content.title), image: Image(systemName: "chart.bar.xaxis"))
        ) {
            Label("Share image", systemImage: "square.and.arrow.up")
                .font(.body.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 28)
        }
        .buttonStyle(.borderedProminent)
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(SwissTheme.canvas)
    }

    private var options: some View {
        Section {
            Picker("Format", selection: $viewModel.format) {
                ForEach(YearInReviewContent.Format.allCases) { format in
                    Text(Self.name(of: format)).tag(format)
                }
            }
            .pickerStyle(.segmented)
            if viewModel.selectableYears.count > 1 {
                yearPicker
            }
            Toggle("Show site name", isOn: $viewModel.showsSiteName)
        } footer: {
            Text("The picture is made on this device. It goes only where you share it.")
        }
        .listRowBackground(SwissTheme.surface)
    }

    private var yearPicker: some View {
        Picker("Year", selection: Binding(get: { viewModel.year }, set: { viewModel.select($0) })) {
            ForEach(viewModel.selectableYears, id: \.self) { year in
                Text(verbatim: String(year)).tag(year)
            }
        }
    }

    private static func name(of format: YearInReviewContent.Format) -> String {
        switch format {
        case .story: String(localized: "Story", comment: "Format of a picture to share: upright, for stories in social media")
        case .square: String(localized: "Square", comment: "Format of a picture to share: as wide as it is high")
        }
    }

    /// Under figures the server couldn't refresh: why, and from when they are.
    private var staleNote: String? {
        guard case let .failed(message) = viewModel.status, let review = viewModel.review else {
            return nil
        }
        let date = review.fetchedAt.formatted(.dateTime.day().month().year().hour().minute().locale(locale))
        return [message, String(localized: "Figures from \(date)")].joined(separator: "\n")
    }

    @ViewBuilder
    private var preview: some View {
        if let content {
            YearInReviewPreview(content: content)
        } else if viewModel.hasNoVisits {
            ContentUnavailableView {
                Label("No Visits", systemImage: "calendar")
            } description: {
                Text("Matomo has no visits for \(String(viewModel.year)).")
            }
        } else {
            switch viewModel.status {
            case let .failed(message):
                ContentUnavailableView {
                    Label("Could Not Load Your Year", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(verbatim: message)
                } actions: {
                    Button("Retry") {
                        viewModel.retry()
                    }
                    .buttonStyle(.borderedProminent)
                }
            case .unavailable:
                ContentUnavailableView {
                    Label("Could Not Load Your Year", systemImage: "exclamationmark.triangle")
                } description: {
                    Text("This Matomo server doesn't offer this report, or your token can't read it.")
                }
            case .idle, .loading, .loaded:
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Loading your year…")
                        .font(.subheadline)
                        .foregroundStyle(SwissTheme.inkSecondary)
                }
                .frame(maxWidth: .infinity, minHeight: 320)
            }
        }
    }
}

/// The picture, smaller, with the edge a white one needs on a white sheet.
private struct YearInReviewPreview: View {
    let content: YearInReviewContent

    var body: some View {
        let scale: CGFloat = content.format == .story ? 0.6 : 0.8
        let size = content.format.size
        YearInReviewCard(content: content)
            .scaleEffect(scale)
            .frame(width: size.width * scale, height: size.height * scale)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(SwissTheme.border, lineWidth: 1)
            )
            .accessibilityElement(children: .combine)
    }
}
