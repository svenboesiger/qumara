import Observation
import SwiftUI
import UjelangCore
import UjelangDesign

/// Observable state and validation logic for adding or editing a Matomo server profile.
@MainActor
@Observable
final class ServerFormViewModel {
    enum TestState: Equatable {
        case idle
        case testing
        case succeeded(siteCount: Int, resolvedAuthStyle: AuthStyle)
        case failed(String)
    }

    var urlText: String
    var nameText: String
    var tokenText: String
    var authSelection: AuthSelection
    var allowInsecureHTTP: Bool
    var testState: TestState = .idle
    var isPendingDismiss: Bool = false
    /// For a server from another device whose token hasn't arrived: there is none to keep.
    var isTokenMissing = false

    /// Why the token has to be typed again: the server was changed or deleted while the form was open.
    private(set) var changeNotice: String?
    /// The server as this form last saw it.
    private(set) var existingProfile: ServerProfile?
    private var isDeleted = false

    init(existingProfile: ServerProfile? = nil) {
        self.existingProfile = existingProfile
        if let existingProfile {
            self.urlText = existingProfile.baseURL.absoluteString
            self.nameText = existingProfile.name
            self.tokenText = ""
            self.authSelection = AuthSelection(authStyle: existingProfile.authStyle)
            self.allowInsecureHTTP = existingProfile.allowInsecureHTTP
        } else {
            self.urlText = ""
            self.nameText = ""
            self.tokenText = ""
            self.authSelection = .auto
            self.allowInsecureHTTP = false
        }
    }

    var trimmedURLString: String {
        urlText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The address as typed, with `https://` in front of one that names no scheme ("stats.example.com/matomo").
    /// Plain HTTP has to be typed out: it is never assumed.
    var parsedURL: URL? {
        guard !trimmedURLString.isEmpty else {
            return nil
        }
        return URL(string: trimmedURLString.contains("://") ? trimmedURLString : "https://" + trimmedURLString)
    }

    var transportValidation: HostSecurityPolicy.ValidationResult {
        guard let url = parsedURL else {
            return .blocked(reason: String(localized: "Enter a valid Matomo server URL (e.g. https://analytics.example.com)."))
        }
        return HostSecurityPolicy.validate(url: url, allowInsecureHTTP: allowInsecureHTTP)
    }

    /// `true` while editing a profile whose server origin (scheme, host or port) has changed. The stored
    /// token is then never sent to the new address; the user has to enter it again.
    var requiresTokenReentry: Bool {
        guard let existingProfile, let url = parsedURL else {
            return false
        }
        return url.serverOrigin != existingProfile.baseURL.serverOrigin
    }

    var tokenPlaceholder: String {
        guard existingProfile != nil, !isTokenMissing, changeNotice == nil else {
            return String(localized: "Auth Token")
        }
        return requiresTokenReentry
            ? String(localized: "Auth Token (required, server address changed)")
            : String(localized: "Auth Token (leave blank to keep existing)")
    }

    var canSave: Bool {
        guard testState != .testing, !isPendingDismiss else {
            return false
        }
        guard parsedURL != nil, transportValidation == .allowed else {
            return false
        }
        let hasNewToken = !tokenText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if requiresTokenReentry || changeNotice != nil {
            return hasNewToken
        }
        return hasNewToken || existingProfile != nil
    }

    /// Compares with the server as it is now: another device can change it at any time. Returns true when it is another
    /// than this form knew; `changeNotice` then says so, and nothing is sent or saved without a new token.
    @discardableResult
    func checkForChanges(in appState: AppState) -> Bool {
        guard let known = existingProfile else { return false }
        if let current = appState.profiles.first(where: { $0.id == known.id }) {
            guard current != known || isDeleted else { return false }
            existingProfile = current
            isDeleted = false
            let address = current.baseURL.host(percentEncoded: false) ?? current.baseURL.absoluteString
            changeNotice = String(
                localized: "This server was changed while the form was open. It is now \(current.name) at \(address). Check your entries and enter the token again."
            )
        } else {
            guard !isDeleted else { return false }
            isDeleted = true
            changeNotice = String(localized: "This server was deleted while the form was open. To add it again, enter its token.")
        }
        tokenText = ""
        testState = .idle
        return true
    }

    var shouldShowInsecureHTTPToggle: Bool {
        switch transportValidation {
        case .requiresOptInWarning:
            return true
        case .allowed:
            return allowInsecureHTTP && parsedURL?.scheme?.lowercased() == "http"
        case .blocked:
            return false
        }
    }

    func testAndSave(into appState: AppState) async -> Bool {
        guard !checkForChanges(in: appState) else { return false }
        guard let url = parsedURL else {
            let error = MatomoError.insecureTransportBlocked(
                reason: String(localized: "Enter a valid Matomo server URL (e.g. https://analytics.example.com).")
            )
            return recordFailure(error, host: nil, knownToken: nil, appState: appState)
        }

        switch transportValidation {
        case .allowed:
            break
        case .requiresOptInWarning(let hostDescription):
            let error = MatomoError.insecureTransportBlocked(
                reason: String(localized: "HTTP is off for \(hostDescription). Turn on Allow HTTP on Local Network or Tailscale or switch to HTTPS.")
            )
            return recordFailure(error, host: url.host(percentEncoded: false), knownToken: nil, appState: appState)
        case .blocked(let reason):
            let error = MatomoError.insecureTransportBlocked(reason: reason)
            return recordFailure(error, host: url.host(percentEncoded: false), knownToken: nil, appState: appState)
        }

        let trimmedInputToken = tokenText.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveToken: String
        if !trimmedInputToken.isEmpty {
            effectiveToken = trimmedInputToken
        } else if let existingProfile,
                  !requiresTokenReentry, changeNotice == nil,
                  let storedToken = try? appState.tokenStore.loadToken(for: existingProfile),
                  !storedToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            effectiveToken = storedToken
        } else {
            return recordFailure(
                MatomoError.missingCredentials,
                host: url.host(percentEncoded: false),
                knownToken: nil,
                appState: appState
            )
        }

        testState = .testing
        let (known, wasDeleted) = (existingProfile, isDeleted)

        do {
            let result = try await appState.apiClient.testConnection(
                baseURL: url,
                token: effectiveToken,
                selection: authSelection,
                allowInsecureHTTP: allowInsecureHTTP
            )

            try Task.checkCancellation()

            // A token that can view no site is useless here, whichever auth style worked.
            guard !result.sites.isEmpty else {
                throw MatomoError.noAccessibleSites
            }

            let trimmedName = nameText.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedName: String
            if trimmedName.isEmpty {
                resolvedName = url.host(percentEncoded: false) ?? url.absoluteString
            } else {
                resolvedName = trimmedName
            }

            let resolvedAllowInsecureHTTP = (url.scheme?.lowercased() == "http") ? allowInsecureHTTP : false
            let profile = ServerProfile(
                id: existingProfile?.id ?? UUID(),
                name: resolvedName,
                baseURL: url,
                authStyle: result.resolvedAuthStyle,
                allowInsecureHTTP: resolvedAllowInsecureHTTP,
                createdAt: existingProfile?.createdAt ?? Date()
            )

            try Task.checkCancellation()
            // The view may have noticed it already.
            guard !checkForChanges(in: appState), existingProfile == known, isDeleted == wasDeleted else { return false }

            try appState.saveProfile(
                profile,
                token: trimmedInputToken,
                discoveredSites: result.sites
            )
            if existingProfile != nil {
                existingProfile = profile
                isDeleted = false
                changeNotice = nil
            }

            if nameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                nameText = resolvedName
            }
            testState = .succeeded(
                siteCount: result.sites.count,
                resolvedAuthStyle: result.resolvedAuthStyle
            )
            return true
        } catch is CancellationError {
            testState = .idle
            return false
        } catch where Task.isCancelled {
            testState = .idle
            return false
        } catch {
            return recordFailure(
                error,
                host: url.host(percentEncoded: false),
                knownToken: effectiveToken,
                appState: appState
            )
        }
    }

    private func recordFailure(
        _ error: Error,
        host: String?,
        knownToken: String?,
        appState: AppState
    ) -> Bool {
        let rawDescription = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        let tokens = knownToken.map { [$0] } ?? []
        let redactedDescription = TokenRedactor.redact(rawDescription, knownTokens: tokens)
        let diagnosticError: Error = (redactedDescription == rawDescription)
            ? error
            : MatomoError.networkError(detail: redactedDescription)

        appState.recordDiagnostic(
            error: diagnosticError,
            host: host,
            authStyle: authSelection.explicitAuthStyle
        )
        testState = .failed(redactedDescription)
        return false
    }
}

/// Form for connecting a new Matomo server or editing an existing server profile.
struct ServerFormView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var viewModel: ServerFormViewModel
    @State private var isTokenGuideExpanded = false
    @State private var saveTask: Task<Void, Never>?
    @State private var saveTaskID: UUID?

    private let isEditing: Bool

    init(existingProfile: ServerProfile? = nil) {
        self.isEditing = existingProfile != nil
        _viewModel = State(initialValue: ServerFormViewModel(existingProfile: existingProfile))
    }

    var body: some View {
        Form {
            serverDetailsSection
                .listRowBackground(SwissTheme.surface)
            authenticationSection
                .listRowBackground(SwissTheme.surface)
            actionSection
                .listRowBackground(SwissTheme.surface)
        }
        .scrollContentBackground(.hidden)
        .background(SwissTheme.canvas.ignoresSafeArea())
        .navigationTitle(isEditing ? "Edit Server" : "Add Matomo Server")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(SwissTheme.canvas, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") {
                    cancelSaveTask()
                    dismiss()
                }
            }
        }
        .onAppear {
            viewModel.checkForChanges(in: appState)
            if let profile = viewModel.existingProfile {
                viewModel.isTokenMissing = (try? appState.tokenStore.loadToken(for: profile)) == nil
            }
        }
        .onChange(of: appState.profiles) {
            viewModel.checkForChanges(in: appState)
        }
        .onDisappear {
            cancelSaveTask()
        }
    }

    @ViewBuilder
    private var serverDetailsSection: some View {
        Section {
            TextField("https://analytics.example.com", text: $viewModel.urlText)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            if !viewModel.trimmedURLString.isEmpty {
                transportFeedbackView
            }

            if viewModel.shouldShowInsecureHTTPToggle {
                Toggle("Allow HTTP on Local Network or Tailscale", isOn: $viewModel.allowInsecureHTTP)
            }

            TextField("Server Name (Optional)", text: $viewModel.nameText)
                .autocorrectionDisabled()
        } header: {
            Text("Server")
        } footer: {
            Text("If left blank, the server name defaults to its hostname.")
        }
    }

    @ViewBuilder
    private var transportFeedbackView: some View {
        switch viewModel.transportValidation {
        case .allowed:
            if viewModel.parsedURL?.scheme?.lowercased() == "http" {
                Label(
                    "Using unencrypted HTTP on your local network or Tailscale.",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.footnote)
                .foregroundStyle(.orange)
            }
        case .requiresOptInWarning(let hostDescription):
            Label(
                "HTTP is unencrypted for \(hostDescription). Turn on Allow HTTP on Local Network or Tailscale below or switch to HTTPS.",
                systemImage: "exclamationmark.triangle.fill"
            )
            .font(.footnote)
            .foregroundStyle(.orange)
        case .blocked(let reason):
            Label(reason, systemImage: "xmark.octagon.fill")
                .font(.footnote)
                .foregroundStyle(.red)
        }
    }

    @ViewBuilder
    private var authenticationSection: some View {
        Section {
            if let notice = viewModel.changeNotice {
                Label(notice, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }

            SecureField(viewModel.tokenPlaceholder, text: $viewModel.tokenText)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()

            DisclosureGroup("Where to find your Auth Token", isExpanded: $isTokenGuideExpanded) {
                Text("In your Matomo dashboard, go to Personal → Security → Auth tokens → Create new token.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
            }

            Picker("Auth Style", selection: $viewModel.authSelection) {
                ForEach(AuthSelection.allCases, id: \.self) { selection in
                    Text(selection.displayName).tag(selection)
                }
            }
        } header: {
            Text("Authentication")
        } footer: {
            if viewModel.authSelection == .query {
                Text(
                    "Security warning: Legacy Query sends your auth token in the URL query string, which may be recorded in web server or proxy logs. Prefer POST Body or Bearer Header."
                )
                .foregroundStyle(.orange)
            } else if viewModel.authSelection == .auto {
                Text("Tries POST Body first and falls back to Bearer Header if needed. Never uses URL query parameters.")
            }
        }
    }

    @ViewBuilder
    private var actionSection: some View {
        Section {
            Button {
                startSaveTask()
            } label: {
                HStack {
                    Text(viewModel.testState == .testing ? "Testing Connection…" : "Test & Save")
                        .fontWeight(.semibold)
                    Spacer()
                    if viewModel.testState == .testing {
                        ProgressView()
                    }
                }
            }
            .disabled(!viewModel.canSave)

            switch viewModel.testState {
            case .idle, .testing:
                EmptyView()
            case .succeeded(let siteCount, let resolvedAuthStyle):
                Label {
                    let sites = String(localized: "\(siteCount) sites")
                    Text("Connected — discovered \(sites) (\(resolvedAuthStyle.displayName)).")
                } icon: {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                }
                .font(.footnote)
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
    }

    private func startSaveTask() {
        cancelSaveTask()
        let token = UUID()
        saveTaskID = token
        saveTask = Task {
            let succeeded = await viewModel.testAndSave(into: appState)
            guard saveTaskID == token, !Task.isCancelled else {
                return
            }
            guard succeeded else {
                clearSaveTask(matching: token)
                return
            }

            viewModel.isPendingDismiss = true
            do {
                try await Task.sleep(for: .milliseconds(850))
                guard saveTaskID == token, !Task.isCancelled else {
                    return
                }
                saveTask = nil
                saveTaskID = nil
                dismiss()
            } catch {
                clearSaveTask(matching: token)
            }
        }
    }

    private func clearSaveTask(matching token: UUID) {
        guard saveTaskID == token else {
            return
        }
        saveTask = nil
        saveTaskID = nil
        viewModel.isPendingDismiss = false
    }

    private func cancelSaveTask() {
        saveTask?.cancel()
        saveTask = nil
        saveTaskID = nil
        viewModel.isPendingDismiss = false
    }
}

extension AuthSelection {
    init(authStyle: AuthStyle) {
        switch authStyle {
        case .postBody: self = .postBody
        case .header: self = .header
        case .query: self = .query
        }
    }

    var explicitAuthStyle: AuthStyle? {
        switch self {
        case .auto: nil
        case .postBody: .postBody
        case .header: .header
        case .query: .query
        }
    }

    var displayName: String {
        switch self {
        case .auto: String(localized: "Auto")
        case .postBody: String(localized: "POST Body")
        case .header: String(localized: "Bearer Header")
        case .query: String(localized: "Legacy Query")
        }
    }
}

extension AuthStyle {
    var displayName: String {
        switch self {
        case .postBody: String(localized: "POST Body")
        case .header: String(localized: "Bearer Header")
        case .query: String(localized: "Legacy Query")
        }
    }
}
