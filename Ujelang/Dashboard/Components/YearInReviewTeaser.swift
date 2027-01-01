import SwiftUI
import UjelangCore
import UjelangDesign

/// Dashboard card from 15 December to 31 January that opens "Year in Review". It asks the server for nothing: the
/// year loads when the sheet opens.
struct YearInReviewTeaser: View {
    let year: Int
    let onOpen: () -> Void
    let onHide: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                SwissIconBadge(
                    systemImage: "chart.bar.xaxis",
                    tint: SwissTheme.cobalt,
                    background: SwissTheme.cobaltTint,
                    size: 26,
                    iconScale: 0.48
                )
                SwissKicker(String(localized: "Year in Review"))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Button(action: onHide) {
                    Image(systemName: "xmark")
                        .swissFont(size: 11, weight: .bold)
                        .foregroundStyle(SwissTheme.inkMuted)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                // A large target that takes no more room than the icon on the other side.
                .padding(.vertical, -9)
                .padding(.trailing, -14)
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Hide this card"))
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: YearInReviewContent.title(year: year))
                    .font(.headline)
                    .foregroundStyle(SwissTheme.inkPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Best month, busiest day and top pages on one picture, ready to share.")
                    .font(.footnote)
                    .foregroundStyle(SwissTheme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)

            Button(action: onOpen) {
                Label("See your year", systemImage: "chart.bar.xaxis")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(SwissTheme.cobalt)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .swissCard(cornerRadius: 16)
    }
}
