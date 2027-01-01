import SwiftUI
import UjelangCore
import UjelangDesign

/// Dashboard card: what is on screen in up to three plain sentences, on every device. Where the on-device model
/// answers questions the card opens the Ask screen; where it could but doesn't yet, the card says why.
struct SummaryCard: View {
    /// What stands under the sentences.
    enum Footer: Equatable {
        case askButton
        case note(String)
        case nothing
    }

    let briefing: SiteBriefing
    let availability: AssistantAvailability
    /// `false` while the server refuses the token: the sentences stay, the button goes.
    var canAsk = true
    let onAsk: () -> Void
    @Environment(\.platformTexts) private var texts

    static func footer(
        for availability: AssistantAvailability, canAsk: Bool = true, texts: PlatformTexts = .current
    ) -> Footer {
        switch availability {
        case .available:
            canAsk ? .askButton : .nothing
        case .turnedOff:
            .note(texts.turnOnAppleIntelligence)
        case .notReady:
            .note(String(localized: "Apple Intelligence is getting ready. Try again later."))
        case .languageNotSupported:
            .note(String(localized: "Questions are not available in this language yet."))
        case .systemTooOld, .deviceNotEligible:
            .nothing
        }
    }

    var body: some View {
        let footer = Self.footer(for: availability, canAsk: canAsk, texts: texts)
        return VStack(alignment: .leading, spacing: footer == .askButton ? 4 : 12) {
            HStack(spacing: 9) {
                SwissIconBadge(
                    systemImage: "text.alignleft",
                    tint: SwissTheme.cobalt,
                    background: SwissTheme.cobaltTint,
                    size: 26,
                    iconScale: 0.48
                )
                SwissKicker(String(localized: "Summary"))
                    .accessibilityAddTraits(.isHeader)
            }

            SummaryLines(facts: briefing.headline)
                .padding(.top, footer == .askButton ? 8 : 0)

            switch footer {
            case .askButton:
                Button(action: onAsk) {
                    Label("Ask about these numbers", systemImage: "text.bubble")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(SwissTheme.cobalt)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            case let .note(text):
                Text(verbatim: text)
                    .font(.footnote)
                    .foregroundStyle(SwissTheme.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
            case .nothing:
                EmptyView()
            }
        }
        .padding([.horizontal, .top], 16)
        // The button brings its own space around its label.
        .padding(.bottom, footer == .askButton ? 4 : 16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .swissCard(cornerRadius: 16)
    }
}

/// The briefing's sentences, one per line; on the card and, until the model's summary is there, on the Ask screen.
struct SummaryLines: View {
    let facts: [SiteBriefing.Fact]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(facts) { fact in
                Text(verbatim: fact.text)
                    .font(.subheadline)
                    .foregroundStyle(SwissTheme.inkPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
