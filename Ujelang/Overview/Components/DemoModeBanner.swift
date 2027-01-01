import SwiftUI
import UjelangDesign

/// Slim single-line banner shown when Ujelang is displaying deterministic Demo Mode sample data.
struct DemoModeBanner: View {
    let onConnectServer: () -> Void

    var body: some View {
        SwissAdaptiveStack(spacing: 10) {
            SwissIconBadge(
                systemImage: "sparkles",
                tint: SwissTheme.cobalt,
                background: SwissTheme.surface,
                size: 28,
                iconScale: 0.48
            )

            Text("Offline demo preview")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(SwissTheme.inkPrimary)
                .swissLineLimit()

            Spacer(minLength: 8)

            Button(action: onConnectServer) {
                HStack(spacing: 4) {
                    Text("Connect")
                    Image(systemName: "arrow.right")
                        .swissFont(size: 10, weight: .bold)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.white)
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(SwissTheme.cobalt, in: Capsule())
            }
            .buttonStyle(.plain)
            .lineLimit(1)
            .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            SwissTheme.cobaltTint,
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(SwissTheme.cobaltBorder, lineWidth: 1)
        )
    }
}

/// Shared offline/stale-cache warning banner reused by Overview and Site Dashboard screens.
struct StaleDataBanner: View {
    let fetchedAt: Date
    let errorMessage: String?
    /// When set, the banner offers "Edit Server" instead of "Retry" (retrying a refused URL cannot help).
    var onEditServer: (() -> Void)? = nil
    let onRetry: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "wifi.slash")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(SwissTheme.warning)
                .padding(.top, 2)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text("Offline — cached \(Text(fetchedAt, style: .relative)) ago")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(SwissTheme.inkPrimary)

                if let errorMessage, !errorMessage.isEmpty {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(SwissTheme.inkSecondary)
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 8)

            Button(onEditServer == nil ? "Retry" : "Edit Server", action: onEditServer ?? onRetry)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(SwissTheme.warning)
                .buttonStyle(.plain)
                .fixedSize()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            SwissTheme.warningTint,
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(SwissTheme.warningBorder, lineWidth: 1)
        )
    }
}
