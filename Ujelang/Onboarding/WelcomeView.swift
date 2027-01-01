import SwiftUI
import UjelangDesign

/// First-run welcome screen offering connecting a Matomo server or exploring interactive Demo Mode.
struct WelcomeView: View {
    static var thirdPartyNotice: String {
        String(
            localized: "Qumara – Stats for Matomo is an independent third-party client and is not affiliated with Matomo. All analytics requests go directly from your device to your Matomo server."
        )
    }

    @Environment(AppState.self) private var appState
    @State private var isPresentingServerForm = false

    private let onConnectServer: (() -> Void)?

    init(onConnectServer: (() -> Void)? = nil) {
        self.onConnectServer = onConnectServer
    }

    var body: some View {
        ZStack(alignment: .top) {
            SwissTheme.canvas
                .ignoresSafeArea()

            architecturalGridBackdrop
                .frame(height: 320)
                .ignoresSafeArea(edges: .top)
                .allowsHitTesting(false)
                .accessibilityHidden(true)

            GeometryReader { proxy in
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 0) {
                        Spacer(minLength: 40)

                        heroBlock

                        capabilityCard
                            .padding(.top, 36)

                        Spacer(minLength: 40)

                        actionStack

                        Text(Self.thirdPartyNotice)
                            .swissFont(size: 11)
                            .foregroundStyle(SwissTheme.inkMuted)
                            .multilineTextAlignment(.center)
                            .lineSpacing(2)
                            .frame(maxWidth: 420)
                            .padding(.top, 16)
                    }
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 20)
                }
            }
        }
        .sheet(isPresented: $isPresentingServerForm) {
            NavigationStack {
                ServerFormView()
            }
        }
    }

    private var architecturalGridBackdrop: some View {
        ZStack {
            RadialGradient(
                colors: [
                    SwissTheme.cobalt.opacity(0.14),
                    SwissTheme.cyan.opacity(0.08),
                    Color.clear,
                ],
                center: UnitPoint(x: 0.35, y: 0.32),
                startRadius: 20,
                endRadius: 240
            )

            RadialGradient(
                colors: [
                    SwissTheme.mint.opacity(0.14),
                    Color.clear,
                ],
                center: UnitPoint(x: 0.72, y: 0.38),
                startRadius: 10,
                endRadius: 210
            )

            Canvas { context, size in
                let spacing: CGFloat = 32
                let strokeColor = SwissTheme.border.opacity(0.70)
                var path = Path()

                var x: CGFloat = 0
                while x <= size.width {
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: size.height))
                    x += spacing
                }

                var y: CGFloat = 0
                while y <= size.height {
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: size.width, y: y))
                    y += spacing
                }

                context.stroke(path, with: .color(strokeColor), lineWidth: 0.75)
            }
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .white.opacity(0.95), location: 0),
                        .init(color: .white.opacity(0.55), location: 0.55),
                        .init(color: .clear, location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
        }
    }

    private var heroBlock: some View {
        VStack(spacing: 16) {
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                SwissTheme.mint.opacity(0.22),
                                SwissTheme.cobalt.opacity(0.12),
                                Color.clear,
                            ],
                            center: .center,
                            startRadius: 12,
                            endRadius: 68
                        )
                    )
                    .frame(width: 136, height: 136)
                    .accessibilityHidden(true)

                Image("BrandIcon")
                    .resizable()
                    .scaledToFill()
                    .frame(width: 84, height: 84)
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75)
                    )
                    .shadow(color: SwissTheme.heroTop.opacity(0.28), radius: 18, y: 8)
                    .accessibilityHidden(true)
            }
            .padding(.bottom, -14)

            VStack(spacing: 8) {
                Text("Qumara")
                    .swissFont(size: 32, weight: .bold)
                    .tracking(-0.5)
                    .foregroundStyle(SwissTheme.inkPrimary)

                Text("Privacy-first Matomo analytics, at a glance.")
                    .font(.subheadline)
                    .foregroundStyle(SwissTheme.inkSecondary)
                    .multilineTextAlignment(.center)
                    // Wraps instead of being cut off when the screen is taller than the content.
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 6) {
                    Image(systemName: "lock.shield.fill")
                        .swissFont(size: 11, weight: .semibold)
                        .foregroundStyle(SwissTheme.positive)
                        .accessibilityHidden(true)

                    Text("Direct to your server · Zero tracking")
                        .swissFont(size: 11.5, weight: .semibold)
                        .foregroundStyle(SwissTheme.inkPrimary)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(SwissTheme.surface, in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(SwissTheme.border, lineWidth: 1)
                )
                .shadow(color: SwissTheme.cardShadow, radius: 4, y: 1)
                .padding(.top, 4)
            }
        }
    }

    private var capabilityCard: some View {
        VStack(spacing: 0) {
            capabilityRow(
                icon: "server.rack",
                tint: SwissTheme.cobalt,
                background: SwissTheme.cobaltTint,
                title: String(localized: "Direct to Your Server"),
                subtitle: String(localized: "Zero third-party tracking or cloud relay")
            )

            hairlineDivider

            capabilityRow(
                icon: "square.grid.2x2",
                tint: SwissTheme.positive,
                background: SwissTheme.positiveTint,
                title: String(localized: "Glanceable Widgets"),
                subtitle: String(localized: "Home & Lock Screen traffic at a glance")
            )

            hairlineDivider

            capabilityRow(
                icon: "rectangle.stack",
                tint: SwissTheme.indigo,
                background: SwissTheme.indigoTint,
                title: String(localized: "Multi-Server Ready"),
                subtitle: String(localized: "Switch Matomo instances effortlessly")
            )
        }
        .frame(maxWidth: 420)
        .swissCard(cornerRadius: 16)
    }

    private func capabilityRow(
        icon: String,
        tint: Color,
        background: Color,
        title: String,
        subtitle: String
    ) -> some View {
        HStack(spacing: 14) {
            SwissIconBadge(
                systemImage: icon,
                tint: tint,
                background: background,
                size: 38,
                iconScale: 0.46
            )

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(SwissTheme.inkPrimary)

                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(SwissTheme.inkSecondary)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .accessibilityElement(children: .combine)
    }

    private var hairlineDivider: some View {
        Rectangle()
            .fill(SwissTheme.divider)
            .frame(height: 1)
            .padding(.horizontal, 18)
    }

    private var actionStack: some View {
        VStack(spacing: 12) {
            Button {
                if let onConnectServer {
                    onConnectServer()
                } else {
                    isPresentingServerForm = true
                }
            } label: {
                HStack(spacing: 8) {
                    Text("Connect Matomo Server")
                    Image(systemName: "arrow.right")
                        .font(.subheadline.weight(.bold))
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.white)
                .frame(maxWidth: .infinity)
                .frame(height: 52)
                .background(
                    LinearGradient(
                        colors: [SwissTheme.heroTop, SwissTheme.heroBottom],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(SwissTheme.heroBorder, lineWidth: 1)
                )
                .shadow(color: SwissTheme.heroTop.opacity(0.22), radius: 10, y: 4)
            }
            .buttonStyle(.plain)

            Button {
                appState.enterDemoMode()
            } label: {
                Text("Try Demo Mode")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(SwissTheme.inkPrimary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
                    .background(
                        SwissTheme.surface,
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(SwissTheme.border, lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)

            cloudStack
                .padding(.top, 4)
        }
        .frame(maxWidth: 420)
    }

    /// The switch of Settings (`cloudSection`), for a device that is to get its servers from another one. Welcome goes
    /// away by itself when they arrive.
    private var cloudStack: some View {
        let isOn = appState.isCloudSyncEnabled
        let isWaiting = isOn && appState.cloudNotice == nil
        return VStack(spacing: 6) {
            if isWaiting {
                Label("No servers from iCloud yet", systemImage: "icloud")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(SwissTheme.inkPrimary)
            }
            Button {
                appState.setCloudSync(!isOn)
            } label: {
                (isOn ? Text("Turn Off iCloud Sync") : Text("Use Servers from iCloud"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(SwissTheme.cobalt)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // Below the button, which stays on screen without scrolling.
            (isWaiting
                ? Text("They can take a few minutes to arrive. “Sync servers with iCloud” must be on in Qumara's settings on the device that has them.")
                : Text(SettingsView.cloudText(isOn: isOn, notice: appState.cloudNotice, hasServers: false)))
                .font(.footnote)
                .foregroundStyle(SwissTheme.inkSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
