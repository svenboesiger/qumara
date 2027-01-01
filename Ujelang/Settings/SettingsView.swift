import SwiftUI
import UIKit
import UjelangCore
import UjelangDesign

/// Settings screen for managing Matomo servers, Demo Mode, redacted diagnostics, and privacy info.
struct SettingsView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.platformTexts) private var texts

    @State private var isAddingServer = false
    @State private var editingProfile: ServerProfile?
    @State private var pendingDeleteProfile: ServerProfile?
    @State private var deleteErrorMessage: String?
    @State private var didCopyDiagnostics = false
    @State private var isConfirmingCloudRemoval = false
    @State private var isSettingUpWall = false

    private var appVersion: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }

    private var demoModeBinding: Binding<Bool> {
        Binding(
            get: { appState.isDemoMode },
            set: { enabled in
                if enabled {
                    appState.enterDemoMode()
                } else {
                    appState.exitDemoMode()
                }
            }
        )
    }

    private var widgetPeriodBinding: Binding<WidgetPeriod> {
        Binding(
            get: { appState.defaultWidgetPeriod },
            set: { appState.setDefaultWidgetPeriod($0) }
        )
    }

    var body: some View {
        List {
            serversSection
                .listRowBackground(SwissTheme.surface)
            cloudSection
                .listRowBackground(SwissTheme.surface)
            demoModeSection
                .listRowBackground(SwissTheme.surface)
            widgetsSection
            spotlightSection
                .listRowBackground(SwissTheme.surface)

            alertsSection
                .listRowBackground(SwissTheme.surface)
            if appState.effectiveProfile != nil {
                wallSection
                    .listRowBackground(SwissTheme.surface)
            }
            diagnosticsSection
                .listRowBackground(SwissTheme.surface)
            aboutSection
                .listRowBackground(SwissTheme.surface)
        }
        .scrollContentBackground(.hidden)
        .background(SwissTheme.canvas.ignoresSafeArea())
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(SwissTheme.canvas, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") {
                    dismiss()
                }
            }
        }
        .sheet(isPresented: $isAddingServer) {
            NavigationStack {
                ServerFormView()
            }
        }
        .sheet(isPresented: $isSettingUpWall) {
            WallSetupSheet(appState: appState)
        }
        .sheet(item: $editingProfile) { profile in
            NavigationStack {
                ServerFormView(existingProfile: profile)
            }
        }
        .confirmationDialog(
            "Delete Server?",
            isPresented: Binding(
                get: { pendingDeleteProfile != nil },
                set: { presented in
                    if !presented {
                        pendingDeleteProfile = nil
                    }
                }
            ),
            presenting: pendingDeleteProfile
        ) { profile in
            Button("Delete \"\(profile.name)\"", role: .destructive) {
                deleteProfile(profile)
            }
            Button("Cancel", role: .cancel) {
                pendingDeleteProfile = nil
            }
        } message: { profile in
            Text(Self.deletionText(for: profile, reach: appState.deletionReach(of: profile)))
        }
        .confirmationDialog("Remove from iCloud?", isPresented: $isConfirmingCloudRemoval, titleVisibility: .visible) {
            Button("Remove from iCloud", role: .destructive) {
                appState.removeFromCloud()
            }
            Button("Remove and Delete Tokens There", role: .destructive) {
                appState.removeFromCloud(deletingTokens: true)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This turns sync off here and removes your server list, favourites and groups from iCloud. Your other devices keep their servers; one that still syncs saves them to iCloud again. Tokens stay in iCloud Keychain, unless you delete them there, too: your other devices then ask for them again. If you keep them there and later delete a server while sync is off, its token stays in iCloud Keychain.")
        }
        .alert(
            "Could Not Delete Server",
            isPresented: Binding(
                get: { deleteErrorMessage != nil },
                set: { presented in
                    if !presented {
                        deleteErrorMessage = nil
                    }
                }
            )
        ) {
            Button("OK", role: .cancel) {
                deleteErrorMessage = nil
            }
        } message: {
            Text(deleteErrorMessage ?? "")
        }
    }

    /// Where the visitor map's outlines come from (`world-110m.json`, see THIRD_PARTY_NOTICES.md).
    static var mapDataNotice: String {
        String(
            localized: "The country outlines of the map are made from Natural Earth data, which is in the public domain. Qumara draws the map itself and uses no map service."
        )
    }

    /// Makes `id` the active server, as shown on the Overview and in widgets without a server of their
    /// own, and closes Settings so the Overview appears with that server's data.
    static func selectServer(_ id: UUID, in appState: AppState, dismiss: () -> Void) {
        appState.selectProfile(id)
        dismiss()
    }

    /// What deleting the server does, here and elsewhere.
    static func deletionText(for profile: ServerProfile, reach: AppState.DeletionReach) -> String {
        switch reach {
        case .everywhere:
            String(localized: "This removes \(profile.name), its cached snapshots, and its stored Keychain token, here and on your other devices that sync with iCloud.")
        case .thisDevice:
            String(localized: "This removes \(profile.name), its cached snapshots, and its token from this device only.")
        case .paused:
            String(localized: "This removes \(profile.name), its cached snapshots, and its token from this device now. Sync is paused: your other devices and iCloud keep the server and its token until sync works again.")
        case .syncIsOff:
            String(localized: "This removes \(profile.name), its cached snapshots, and its token from this device only. Sync is off here: if the server is still in iCloud or on your other devices, it stays there with its token.")
        case .tokenStays:
            String(localized: "This removes \(profile.name), its cached snapshots, and its token from this device only. A copy of the token stays in iCloud Keychain.")
        }
    }

    /// What sync does now, or why it does nothing.
    static func cloudText(isOn: Bool, notice: AppState.CloudNotice?, hasServers: Bool) -> String {
        switch (notice, isOn) {
        case (.unknownAccount, true):
            String(localized: "Paused: Qumara can't tell which Apple Account this device uses, so nothing goes to iCloud or comes from it. Check that you are signed in and that iCloud Drive is on. If that doesn't help, turn sync off and on again.")
        case (.newAccount, true):
            String(localized: "Paused: when you turned sync on, Qumara couldn't tell which Apple Account this device uses. Turn sync off and on again to use the iCloud of the current account.")
        case (.unknownAccount, false):
            String(localized: "The copy in iCloud can't be removed while the Apple Account is unknown.")
        case (.newAccount, false):
            String(localized: "The copy in iCloud can't be removed: when you turned sync on, Qumara couldn't tell which Apple Account this device uses. Turn sync on again to use the iCloud of the current account.")
        case (.otherAccount, _) where !hasServers:
            String(localized: "Sync is off because the Apple Account on this device changed or was signed out. Turn sync on to use the iCloud of the current account.")
        case (.otherAccount, _):
            String(localized: "Sync is off because the Apple Account on this device changed or was signed out. Your servers are still here. Turn sync on to use the iCloud of the current account.")
        case (.signedOut, _) where !hasServers:
            String(localized: "Sync is off because the Apple Account on this device changed or was signed out. Sign in, then turn sync on to use the iCloud of that account.")
        case (.signedOut, _):
            String(localized: "Sync is off because the Apple Account on this device changed or was signed out. Your servers are still here. Sign in, then turn sync on to use the iCloud of that account.")
        case (.copyElsewhere, _):
            String(localized: "The copy is in the iCloud of another Apple Account and can't be removed from here.")
        case (nil, true):
            String(localized: "Your servers, favourites and groups are kept in your own iCloud, and their tokens in iCloud Keychain. The developer receives nothing.")
        case (nil, false):
            String(localized: "Off until you turn it on. Your servers, favourites and groups are then kept in your own iCloud, and their tokens in iCloud Keychain. The developer receives nothing.")
        }
    }

    private var serversSection: some View {
        Section {
            if appState.profiles.isEmpty {
                Text("No Matomo servers configured.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(appState.profiles) { profile in
                    serverRow(profile)
                        // A mouse can't swipe.
                        .contextMenu {
                            Button("Delete", systemImage: "trash", role: .destructive) { pendingDeleteProfile = profile }
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button("Delete", role: .destructive) {
                                pendingDeleteProfile = profile
                            }
                        }
                }
            }

            Button {
                isAddingServer = true
            } label: {
                Label("Add Server", systemImage: "plus.circle.fill")
            }
        } header: {
            Text("Servers")
        } footer: {
            if !appState.profiles.isEmpty {
                Text(texts.chooseServer)
            }
        }
    }

    private var cloudSection: some View {
        Section {
            Toggle("Sync servers with iCloud", isOn: Binding(
                get: { appState.isCloudSyncEnabled },
                set: { appState.setCloudSync($0) }
            ))
            if appState.isCloudSyncEnabled || appState.hasCloudCopy {
                Button("Remove from iCloud", role: .destructive) {
                    isConfirmingCloudRemoval = true
                }
                .disabled(!appState.canRemoveCloudCopy)
            }
        } footer: {
            Text(Self.cloudText(
                isOn: appState.isCloudSyncEnabled, notice: appState.cloudNotice, hasServers: !appState.profiles.isEmpty
            ))
        }
    }

    /// Tapping the row switches to the server; the trailing button edits it. Both buttons need an explicit
    /// style: with the automatic one, a tap anywhere in a list row triggers every button in it.
    private func serverRow(_ profile: ServerProfile) -> some View {
        let isActive = !appState.isDemoMode && appState.effectiveProfile?.id == profile.id
        return HStack(spacing: 12) {
            Button {
                Self.selectServer(profile.id, in: appState) { dismiss() }
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(profile.name)
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                        // The address only: how the token is sent is in the server's form, for those who need it.
                        Text(verbatim: profile.baseURL.host(percentEncoded: false) ?? profile.baseURL.absoluteString)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    if isActive {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.tint)
                            .accessibilityHidden(true)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isActive ? .isSelected : [])

            Button {
                editingProfile = profile
            } label: {
                Image(systemName: "pencil")
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Edit \(profile.name)")
        }
    }

    @ViewBuilder
    private var widgetsSection: some View {
        Section {
            Picker("Top Sites Period", selection: widgetPeriodBinding) {
                ForEach(WidgetPeriod.allCases, id: \.self) { period in
                    Text(period.displayTitle).tag(period)
                }
            }
            .pickerStyle(.menu)
        } header: {
            Text("Widgets")
        } footer: {
            Text("Default period for Top Sites widgets when not overridden in Edit Widget.")
        }
    }

    private var spotlightSection: some View {
        Section {
            Toggle("Show sites in Spotlight", isOn: Binding(
                get: { appState.isSpotlightEnabled },
                set: { appState.setSpotlight($0) }
            ))
        } footer: {
            Text(texts.spotlightFootnote)
        }
    }

    private var alertsSection: some View {
        Section {
            NavigationLink {
                AlertsSettingsView(model: AlertsSettingsViewModel(appState: appState))
            } label: {
                Label("Traffic Alerts", systemImage: "bell.badge")
            }
        } footer: {
            Text("Get a notification when a site's traffic spikes or drops, and a weekly summary if you like. Off until you set them up.")
        }
    }

    private var wallSection: some View {
        Section {
            Button {
                isSettingUpWall = true
            } label: {
                Label("Wall Display", systemImage: "tv")
            }
        } footer: {
            Text("Shows the live numbers of your sites full screen, one site after the other, for a screen on the wall.")
        }
    }

    @ViewBuilder
    private var demoModeSection: some View {
        Section {
            Toggle("Demo Mode", isOn: demoModeBinding)
        } header: {
            Text("Demo")
        } footer: {
            if appState.isDemoMode, !appState.profiles.isEmpty {
                Text("Shows sample data instead of your servers. Alerts and the weekly summary are paused while it is on.")
            } else {
                Text("Explores offline sample analytics without connecting to a live Matomo server.")
            }
        }
    }

    @ViewBuilder
    private var diagnosticsSection: some View {
        Section {
            Button {
                UIPasteboard.general.string = appState.formattedDiagnostics()
                didCopyDiagnostics = true
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    didCopyDiagnostics = false
                }
            } label: {
                Label(
                    didCopyDiagnostics ? "Copied Redacted Diagnostics" : "Copy Redacted Diagnostics",
                    systemImage: didCopyDiagnostics ? "checkmark" : "doc.on.doc"
                )
            }
        } header: {
            Text("Diagnostics")
        } footer: {
            Text("Includes app version, host, auth style, and last error with all authentication tokens redacted.")
        }
    }

    @ViewBuilder
    private var aboutSection: some View {
        Section("About & Privacy") {
            LabeledContent("Version", value: appVersion)

            Link(destination: URL(string: "https://qumara.com")!) {
                LabeledContent("Support & Website") {
                    Image(systemName: "arrow.up.right.square")
                        .foregroundStyle(.secondary)
                }
            }

            Link(destination: URL(string: "https://qumara.com/privacy")!) {
                LabeledContent("Privacy Policy") {
                    Image(systemName: "arrow.up.right.square")
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Zero Tracking")
                    .font(.subheadline.weight(.medium))
                Text(
                    "Qumara includes zero analytics, crash reporting, or telemetry. Auth tokens are stored only in the Keychain: on this device, or in iCloud Keychain if you sync servers."
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)

            Text(WelcomeView.thirdPartyNotice)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.vertical, 2)

            Text(Self.mapDataNotice)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.vertical, 2)
        }
    }

    private func deleteProfile(_ profile: ServerProfile) {
        pendingDeleteProfile = nil
        do {
            try appState.deleteProfile(profile.id)
        } catch {
            deleteErrorMessage = TokenRedactor.redact(error.localizedDescription)
        }
    }
}
