import SwiftUI
import UjelangCore
import UjelangDesign

/// "Wall Display" in Settings: which sites of the server on the Overview take turns, and Start.
struct WallSetupSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.platformTexts) private var texts

    let profileID: UUID
    /// The server's sites as last listed, for choosing among them.
    let sites: [MatomoSite]

    @State private var settings: WallSettings
    @State private var wall: WallDisplayViewModel?

    init(profileID: UUID, sites: [MatomoSite], settings: WallSettings) {
        self.profileID = profileID
        self.sites = sites
        _settings = State(initialValue: settings)
    }

    /// For the server the Overview shows; `nil` without one.
    @MainActor
    init?(appState: AppState) {
        guard let profile = appState.effectiveProfile else {
            return nil
        }
        let sites = appState.isDemoMode ? DemoDataProvider.sites : appState.snapshotCache.loadSites(for: profile.id)
        self.init(profileID: profile.id, sites: sites, settings: appState.wallSettings(of: profile.id))
    }

    /// What the footer says about the scope.
    static func scopeText(_ scope: WallSettings.Scope) -> String {
        switch scope {
        case .top:
            String(localized: "Up to \(WallRotation.maximumSites) sites with the most visits today, busiest first.")
        case .favourites:
            String(localized: "Your favourites on this server, busiest first. Without favourites, the busiest sites are shown.")
        case .chosen:
            String(localized: "Shown in the order you choose them, up to \(WallRotation.maximumSites). Without a choice, the busiest sites are shown.")
        }
    }

    /// Chooses the site as the last one, or takes it out; a thirteenth is not added.
    static func toggle(_ siteID: Int, in settings: inout WallSettings) {
        if settings.chosenSiteIDs.contains(siteID) {
            settings.chosenSiteIDs.removeAll { $0 == siteID }
        } else if settings.chosenSiteIDs.count < WallRotation.maximumSites {
            settings.chosenSiteIDs.append(siteID)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Sites", selection: $settings.scope) {
                        Text("Busiest Today").tag(WallSettings.Scope.top)
                        Text("Favourites").tag(WallSettings.Scope.favourites)
                        Text("Chosen Sites").tag(WallSettings.Scope.chosen)
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: {
                    Text("Sites")
                } footer: {
                    Text(verbatim: Self.scopeText(settings.scope))
                }
                .listRowBackground(SwissTheme.surface)

                if settings.scope == .chosen {
                    Section {
                        if sites.isEmpty {
                            Text("Qumara doesn't know this server's sites yet.")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(sites) { site in
                                siteRow(site)
                            }
                        }
                    }
                    .listRowBackground(SwissTheme.surface)
                }

                Section {
                    Button {
                        start()
                    } label: {
                        Label("Start", systemImage: "play.fill")
                            .font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                } footer: {
                    Text(texts.wallHint)
                }
                .listRowBackground(SwissTheme.surface)
            }
            .scrollContentBackground(.hidden)
            .background(SwissTheme.canvas.ignoresSafeArea())
            .navigationTitle("Wall Display")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(SwissTheme.canvas, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .fullScreenCover(item: $wall) { wall in
            WallDisplayView(model: wall)
        }
    }

    private func siteRow(_ site: MatomoSite) -> some View {
        let place = settings.chosenSiteIDs.firstIndex(of: site.id)
        let isFull = settings.chosenSiteIDs.count >= WallRotation.maximumSites
        return Button {
            Self.toggle(site.id, in: &settings)
        } label: {
            HStack {
                Text(verbatim: site.name)
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                if let place {
                    Text(verbatim: "\(place + 1)")
                        .font(.footnote.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(SwissTheme.primaryActionForeground)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(SwissTheme.cobalt, in: Capsule())
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(place == nil && isFull)
        .accessibilityAddTraits(place == nil ? [] : .isSelected)
        .accessibilityValue(place.map { String(localized: "Place \($0 + 1)") } ?? "")
    }

    private func start() {
        appState.setWallSettings(settings, of: profileID)
        wall = WallDisplayViewModel(appState: appState, profileID: profileID, settings: settings)
    }
}

extension WallDisplayViewModel: Identifiable {}
