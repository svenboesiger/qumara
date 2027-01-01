import SwiftUI
import UjelangCore
import UjelangDesign

/// Sheet of a dashboard: the model's summary of what is on screen, and questions about it. Written on the device;
/// gone when the sheet closes, and covered while the app is not active.
struct AskSheet: View {
    @State var viewModel: AskViewModel
    @Environment(\.dismiss) private var dismiss
    /// The answer on its way, so that it ends with the sheet.
    @State private var asking: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            AskView(viewModel: viewModel) { question in
                asking = Task { await viewModel.ask(question) }
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .privacyCovered()
        .task {
            await viewModel.loadSummary()
        }
        .onDisappear {
            asking?.cancel()
            viewModel.close()
        }
    }
}

struct AskView: View {
    let viewModel: AskViewModel
    let onAsk: (String) -> Void
    @State private var question = ""
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    summary
                    if !viewModel.suggestions.isEmpty {
                        suggestions
                    }
                    ForEach(viewModel.entries) { entry in
                        AskEntryView(entry: entry)
                            .id(entry.id)
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .frame(maxWidth: horizontalSizeClass == .regular ? 860 : .infinity)
                .frame(maxWidth: .infinity)
            }
            .onChange(of: viewModel.entries) { _, entries in
                if let last = entries.last {
                    withAnimation(.snappy) {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
        }
        .background(SwissTheme.canvas.ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) {
            footer
        }
        .navigationTitle(Text("Ask"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(SwissTheme.canvas, for: .navigationBar)
    }

    // MARK: - Summary

    private var summary: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                SwissKicker(String(localized: "Summary"))
                    .accessibilityAddTraits(.isHeader)
                if viewModel.isLoadingSummary {
                    ProgressView()
                        .controlSize(.mini)
                        .accessibilityLabel(Text("Writing a summary…"))
                }
            }
            Text(verbatim: "\(viewModel.briefing.siteName) · \(viewModel.briefing.rangeTitle)")
                .font(.footnote)
                .foregroundStyle(SwissTheme.inkMuted)
            // The briefing's own sentences until the model's summary arrives, and when it doesn't.
            if let text = viewModel.summary {
                Text(verbatim: text)
                    .font(.subheadline)
                    .foregroundStyle(SwissTheme.inkPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                AskNotes(unsupportedFigures: viewModel.summaryUnsupportedFigures)
            } else {
                SummaryLines(facts: viewModel.briefing.headline)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .swissCard(cornerRadius: 16)
    }

    // MARK: - Suggestions

    private var suggestions: some View {
        // Each chip is at least 44 points high to the finger, which sets them apart at the usual text sizes.
        VStack(alignment: .leading, spacing: 4) {
            ForEach(viewModel.suggestions, id: \.self) { suggestion in
                Button {
                    onAsk(suggestion)
                } label: {
                    Text(verbatim: suggestion)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(viewModel.canAsk ? SwissTheme.cobalt : SwissTheme.inkMuted)
                        .multilineTextAlignment(.leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(SwissTheme.cobaltTint, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!viewModel.canAsk)
            }
        }
    }

    // MARK: - Question field

    @ViewBuilder
    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if viewModel.isStopped {
                notice(String(localized: "Your reports could not be read. Check the server in Settings, then open this again."))
            } else if viewModel.isFull {
                notice(String(localized: "That is all for one sitting. Close this and open it again to ask more."))
            } else {
                HStack(alignment: .bottom, spacing: 8) {
                    TextField(String(localized: "Ask about these numbers"), text: $question, axis: .vertical)
                        .lineLimit(1 ... 4)
                        .font(.subheadline)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(SwissTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(SwissTheme.border, lineWidth: 1)
                        )
                        .submitLabel(.send)
                        .onSubmit(send)
                    Button(action: send) {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.title)
                            .foregroundStyle(canSend ? SwissTheme.cobalt : SwissTheme.inkMuted)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSend)
                    .accessibilityLabel(Text("Send question"))
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: horizontalSizeClass == .regular ? 860 : .infinity)
        .frame(maxWidth: .infinity)
        .background(SwissTheme.canvas)
    }

    private func notice(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.footnote)
            .foregroundStyle(SwissTheme.inkSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var canSend: Bool {
        viewModel.canAsk && !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func send() {
        guard canSend else {
            return
        }
        onAsk(question)
        question = ""
    }
}

/// One question with its answer, or with the reason there is none.
private struct AskEntryView: View {
    let entry: AskViewModel.Entry

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: entry.question)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(SwissTheme.inkPrimary)
                .fixedSize(horizontal: false, vertical: true)
            if let answer = entry.answer {
                Text(verbatim: answer)
                    .font(.subheadline)
                    .foregroundStyle(SwissTheme.inkPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                AskNotes(unsupportedFigures: entry.unsupportedFigures)
                Text("Written on this device from your Matomo figures.")
                    .font(.caption)
                    .foregroundStyle(SwissTheme.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let error = entry.error {
                Text(verbatim: AskTexts.message(for: error))
                    .font(.subheadline)
                    .foregroundStyle(SwissTheme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ProgressView()
                    .accessibilityLabel(Text("Writing an answer…"))
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .swissCard(cornerRadius: 16)
        .accessibilityElement(children: .combine)
    }
}

/// The caution under a text that states figures the reports don't hold.
private struct AskNotes: View {
    let unsupportedFigures: [String]

    var body: some View {
        if let warning = AskTexts.warning(for: unsupportedFigures) {
            Label {
                Text(verbatim: warning)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .accessibilityHidden(true)
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(SwissTheme.warning)
        }
    }
}

/// The Ask screen's sentences about an answer.
enum AskTexts {
    /// "Check this: 4,200 is not in your reports."; `nil` when every figure is in the reports.
    static func warning(for unsupportedFigures: [String]) -> String? {
        switch unsupportedFigures.count {
        case 0:
            nil
        case 1:
            String(localized: "Check this: \(unsupportedFigures[0]) is not in your reports.")
        default:
            String(localized: "Check this: \(unsupportedFigures.formatted(.list(type: .and))) are not in your reports.")
        }
    }

    static func message(for error: AssistantError) -> String {
        switch error {
        case .refused:
            String(localized: "No answer to that. Ask about this website's figures.")
        case .tooLong:
            String(localized: "That was too much at once. Ask a shorter question.")
        case .languageNotSupported:
            String(localized: "Questions are not available in this language yet.")
        case .unavailable:
            String(localized: "No answer right now. Try again later.")
        }
    }
}
