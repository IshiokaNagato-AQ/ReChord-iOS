// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
// Audio Quality & Sources screen adapted from MuwMx/YumaPlayer (GNU GPL-3.0):
//   - app/src/main/kotlin/re/muwmix/yuma/ui/screens/audiolab/quality/AudioQualitySourcesScreen.kt
//   - app/src/main/kotlin/re/muwmix/yuma/ui/screens/audiolab/quality/PlayerLosslessSection.kt

import SwiftUI

private enum ProviderConfigSheetRoute: Identifiable, Equatable {
    case monochrome
    case qobuz
    case addon(String)
    case addHttpAddon

    var id: String {
        switch self {
        case .monochrome: return "monochrome"
        case .qobuz: return "qobuz"
        case .addon(let addonID): return "addon:\(addonID)"
        case .addHttpAddon: return "add_http_addon"
        }
    }
}

/// Settings screen for YouTube Music audio quality, Lossless FLAC streaming, and
/// reorderable lossless provider priority (with per-provider configuration sheets).
struct AudioQualitySourcesView: View {
    @State private var audioQualityPrefs = AudioQualityPreferences.shared
    @State private var losslessPrefs = LosslessPreferencesStore.shared
    @State private var monochromeServers = MonochromeServerStore.shared
    @State private var monochromeSession = MonochromeSessionStore.shared
    @State private var qobuzStore = QobuzCredentialStore.shared
    @State private var addonStore = BitChordAddonStore.shared
    @State private var activeSheet: ProviderConfigSheetRoute?
    @State private var editMode: EditMode = .inactive
    @Environment(\.rechordPalette) private var palette

    private var availableProviderIDs: [String] {
        [LosslessProviderID.monochrome, LosslessProviderID.qobuz] + addonStore.addons.map(\.providerID)
    }

    private var orderedProviderIDs: [String] {
        let valid = Set(availableProviderIDs)
        var result = losslessPrefs.providerOrder.filter { valid.contains($0) }
        for id in availableProviderIDs where !result.contains(id) {
            result.append(id)
        }
        return result
    }

    var body: some View {
        List {
            Section {
                Toggle(isOn: $losslessPrefs.enableLossless) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Lossless FLAC Streaming")
                        Text("Stream lossless FLAC from enabled providers before falling back to YouTube Music.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityIdentifier("settings_enable_lossless")

                if losslessPrefs.enableLossless {
                    Picker("FLAC Streaming Quality", selection: $losslessPrefs.flacQuality) {
                        ForEach(FlacQuality.allCases) { tier in
                            Text("\(tier.displayName) (\(tier.shortBadge))").tag(tier)
                        }
                    }
                    .accessibilityIdentifier("settings_flac_quality_picker")

                    Toggle(isOn: $losslessPrefs.losslessOnlyMode) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("FLAC Only")
                            Text("Skip lossy YouTube Music fallback if no lossless match is found.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("settings_flac_only")

                    Toggle(isOn: $losslessPrefs.bypassOnMetered) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Bypass FLAC on Cellular / Low Data")
                            Text("Automatically use YouTube Music AAC on cellular or iOS Low Data Mode.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("settings_bypass_metered")
                }
            } header: {
                Text("Lossless FLAC")
            }

            Section {
                Picker("Streaming Quality", selection: $audioQualityPrefs.audioQuality) {
                    ForEach(AudioQuality.allCases) { quality in
                        Text(quality.shortLabel).tag(quality)
                    }
                }
                .accessibilityIdentifier("settings_yt_quality_picker")

                Text(audioQualityPrefs.audioQuality.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("YouTube Music Quality")
            }

            Section {
                ForEach(orderedProviderIDs, id: \.self) { providerID in
                    Button {
                        openSheet(for: providerID)
                    } label: {
                        providerRow(for: providerID)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("provider_row_\(providerID)")
                }
                .onMove { source, destination in
                    losslessPrefs.syncProviderOrder(with: availableProviderIDs)
                    losslessPrefs.moveProviders(from: source, to: destination)
                }

                // Pinned fallback row (always last, not movable)
                HStack(spacing: 12) {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 8, height: 8)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("YouTube Music")
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                        Text(losslessPrefs.enableLossless && losslessPrefs.losslessOnlyMode
                             ? "Skipped while FLAC Only is enabled"
                             : "Pinned fallback · \(audioQualityPrefs.audioQuality.shortLabel)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "pin.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
                .accessibilityIdentifier("provider_row_yt_fallback")

                Button {
                    activeSheet = .addHttpAddon
                } label: {
                    Label("Add HTTP Addon", systemImage: "plus.circle")
                }
                .accessibilityIdentifier("settings_add_http_addon")
            } header: {
                HStack {
                    Text("Stream Priority")
                    Spacer()
                    Button(editMode == .active ? "Done" : "Reorder") {
                        withAnimation {
                            editMode = (editMode == .active) ? .inactive : .active
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .textCase(nil)
                }
            } footer: {
                Text("Enabled providers race in parallel and the highest-priority match wins. Tap a provider to configure it, or tap Reorder to change priority.")
            }
        }
        .environment(\.editMode, $editMode)
        .scrollContentBackground(.hidden)
        .background(palette.background)
        .navigationTitle("Audio Quality & Sources")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            losslessPrefs.syncProviderOrder(with: availableProviderIDs)
        }
        .sheet(item: $activeSheet) { route in
            switch route {
            case .monochrome:
                MonochromeConfigSheet(
                    losslessPrefs: losslessPrefs,
                    serverStore: monochromeServers,
                    sessionStore: monochromeSession
                )
                .environment(\.rechordPalette, palette)
            case .qobuz:
                QobuzConfigSheet(
                    losslessPrefs: losslessPrefs,
                    credentialStore: qobuzStore
                )
                .environment(\.rechordPalette, palette)
            case .addon(let addonID):
                if let addon = addonStore.addons.first(where: { $0.id == addonID }) {
                    HttpAddonConfigSheet(
                        addon: addon,
                        addonStore: addonStore,
                        losslessPrefs: losslessPrefs
                    )
                    .environment(\.rechordPalette, palette)
                } else {
                    Text("Addon no longer installed.")
                        .padding()
                }
            case .addHttpAddon:
                AddHttpAddonSheet(
                    addonStore: addonStore,
                    losslessPrefs: losslessPrefs
                )
                .environment(\.rechordPalette, palette)
            }
        }
    }

    private func openSheet(for providerID: String) {
        if providerID == LosslessProviderID.monochrome {
            activeSheet = .monochrome
        } else if providerID == LosslessProviderID.qobuz {
            activeSheet = .qobuz
        } else if providerID.hasPrefix("addon:") {
            let addonID = String(providerID.dropFirst("addon:".count))
            activeSheet = .addon(addonID)
        }
    }

    @ViewBuilder
    private func providerRow(for providerID: String) -> some View {
        let info = providerDisplayInfo(for: providerID)
        HStack(spacing: 12) {
            Circle()
                .fill(info.dotColor)
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(info.name)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                Text(info.status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
        .padding(.vertical, 2)
    }

    private func providerDisplayInfo(for providerID: String) -> (name: String, status: String, dotColor: Color) {
        let losslessOn = losslessPrefs.enableLossless
        switch providerID {
        case LosslessProviderID.monochrome:
            if !losslessPrefs.monochromeEnabled {
                return ("Monochrome", "Disabled", .secondary)
            }
            let relayCount = monochromeServers.customServers.count
            let baseText = relayCount > 0
                ? "Default + \(relayCount) custom relay\(relayCount == 1 ? "" : "s")"
                : "Default server (tracks.monochrome.st)"
            if monochromeSession.sessionRequiredNotice {
                return ("Monochrome", "Verification required — tap to verify", .orange)
            }
            let suffix = monochromeSession.hasVerifiedSession ? " · Session active" : ""
            return ("Monochrome", baseText + suffix, losslessOn ? .green : .secondary)

        case LosslessProviderID.qobuz:
            if !losslessPrefs.qobuzEnabled {
                return ("Qobuz", "Disabled", .secondary)
            }
            if qobuzStore.isConnected {
                if qobuzStore.needsReauth {
                    return ("Qobuz", "Session expired — tap to reconnect", .orange)
                }
                let acct = qobuzStore.accountEmail ?? "Connected"
                return ("Qobuz", "Ready · \(acct)", losslessOn ? .green : .secondary)
            }
            return ("Qobuz", "Not signed in — tap to connect paid account", .secondary)

        default:
            let addonID = providerID.hasPrefix("addon:") ? String(providerID.dropFirst("addon:".count)) : providerID
            if let addon = addonStore.addons.first(where: { $0.id == addonID }) {
                if !addon.isEnabled {
                    return (addon.name, "Disabled · HTTP Addon", .secondary)
                }
                let host = URL(string: addon.baseUrl)?.host ?? addon.baseUrl
                return (addon.name, "HTTP Addon · \(host)", losslessOn ? .green : .secondary)
            }
            return (providerID, "HTTP Addon", .secondary)
        }
    }
}

// MARK: - Monochrome Config Sheet

private struct MonochromeConfigSheet: View {
    @Bindable var losslessPrefs: LosslessPreferencesStore
    var serverStore: MonochromeServerStore
    var sessionStore: MonochromeSessionStore

    @Environment(\.dismiss) private var dismiss
    @State private var showWebCheck = false
    @State private var newServerURL = ""
    @State private var newServerName = ""
    @State private var newServerKind: MonochromeServerKind = .relay
    @State private var addError: String?
    @State private var probeResults: [String: MonochromeServerProbeResult] = [:]
    @State private var isProbing = false

    var body: some View {
        let _ = serverStore.statusRevision
        return NavigationStack {
            List {
                Section {
                    Toggle("Enable Monochrome", isOn: $losslessPrefs.monochromeEnabled)
                }

                Section {
                    if let expiry = sessionStore.activeSessionExpiryDate {
                        LabeledContent("Session", value: "Active")
                        LabeledContent("Expires", value: expiry.formatted(date: .abbreviated, time: .shortened))
                        Button(role: .destructive) {
                            sessionStore.clearSession()
                        } label: {
                            Label("Clear Session", systemImage: "trash")
                        }
                    } else {
                        LabeledContent(
                            "Session",
                            value: sessionStore.sessionRequiredNotice ? "Verification Required" : "Not Verified"
                        )
                    }

                    Button {
                        sessionStore.resetVerificationBackoff()
                        showWebCheck = true
                    } label: {
                        Label("Verify Monochrome Session", systemImage: "checkmark.shield")
                    }
                } header: {
                    Text("Session Verification")
                } footer: {
                    Text("If Monochrome requests human verification (HTTP 401), ReChord can prompt automatically during foreground playback or you can verify anytime here.")
                }

                Section {
                    serverRow(MonochromeServer.defaultServer, removable: false)
                    ForEach(serverStore.customServers) { server in
                        serverRow(server, removable: true)
                    }
                } header: {
                    HStack {
                        Text("Servers")
                        Spacer()
                        Button {
                            probeAllServers()
                        } label: {
                            HStack(spacing: 4) {
                                if isProbing {
                                    ProgressView().controlSize(.mini)
                                }
                                Text(isProbing ? "Testing…" : "Test")
                            }
                            .font(.caption.weight(.semibold))
                            .textCase(nil)
                        }
                        .disabled(isProbing)
                    }
                }

                Section("Add Custom Server") {
                    TextField("https://relay.example.com", text: $newServerURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    TextField("Display Name (optional)", text: $newServerName)
                    Picker("Type", selection: $newServerKind) {
                        Text("Relay").tag(MonochromeServerKind.relay)
                        Text("Streamer").tag(MonochromeServerKind.streamer)
                    }
                    if let addError {
                        Text(addError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                    Button("Add Server") {
                        let ok = serverStore.addServer(
                            url: newServerURL,
                            kind: newServerKind,
                            name: newServerName
                        )
                        if ok {
                            newServerURL = ""
                            newServerName = ""
                            addError = nil
                        } else {
                            addError = "Enter a valid, unique http:// or https:// server URL."
                        }
                    }
                    .disabled(newServerURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .navigationTitle("Monochrome")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $showWebCheck) {
                MonochromeWebCheckSheet(sessionStore: sessionStore)
            }
        }
    }

    @ViewBuilder
    private func serverRow(_ server: MonochromeServer, removable: Bool) -> some View {
        let down = serverStore.downReason(for: server.url)
        let probe = probeResults[server.url]
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(server.name)
                    .font(.body.weight(.medium))
                Spacer()
                Text(server.kind.rawValue)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.quaternary, in: Capsule())
            }
            Text(server.url)
                .font(.caption)
                .foregroundStyle(.secondary)
            if let probe {
                switch probe {
                case .checking:
                    Text("Checking reachability…")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                case .reachable(let latencyMs):
                    Text("Reachable · \(latencyMs) ms")
                        .font(.caption2)
                        .foregroundStyle(.green)
                case .unreachable(let reason):
                    Text("Unreachable · \(reason)")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
            if let down {
                HStack {
                    Text("Paused (10m backoff): \(down)")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("Retry Now") {
                        serverStore.clearDown(url: server.url)
                    }
                    .font(.caption2.weight(.semibold))
                    .buttonStyle(.borderless)
                }
            }
        }
        .swipeActions(edge: .trailing) {
            if removable {
                Button(role: .destructive) {
                    serverStore.removeServer(url: server.url)
                } label: {
                    Label("Remove", systemImage: "trash")
                }
            }
        }
    }

    private func probeAllServers() {
        guard !isProbing else { return }
        isProbing = true
        let targets = [MonochromeServer.defaultServer] + serverStore.customServers
        for server in targets {
            probeResults[server.url] = .checking
        }
        Task {
            let results: [(String, MonochromeServerProbeResult)] = await withTaskGroup(
                of: (String, MonochromeServerProbeResult).self
            ) { group in
                for server in targets {
                    group.addTask {
                        let res = await MonochromeServerStore.probeServer(server)
                        return (server.url, res)
                    }
                }
                var collected: [(String, MonochromeServerProbeResult)] = []
                for await pair in group {
                    collected.append(pair)
                }
                return collected
            }
            await MainActor.run {
                for (url, res) in results {
                    probeResults[url] = res
                    if case .reachable = res {
                        serverStore.clearDown(url: url)
                    }
                }
                isProbing = false
            }
        }
    }
}

// MARK: - Qobuz Config Sheet

private struct QobuzConfigSheet: View {
    @Bindable var losslessPrefs: LosslessPreferencesStore
    var credentialStore: QobuzCredentialStore

    @Environment(\.dismiss) private var dismiss
    @State private var authMode = 0 // 0 = Email/Password, 1 = Auth Token, 2 = Manual (App ID + Secret + Token)
    @State private var email = ""
    @State private var password = ""
    @State private var authToken = ""
    @State private var manualAppId = ""
    @State private var manualAppSecret = ""
    @State private var isSubmitting = false
    @State private var feedbackMessage: String?
    @State private var feedbackIsError = false

    private var canSubmit: Bool {
        guard !isSubmitting else { return false }
        switch authMode {
        case 0:
            return !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !password.isEmpty
        case 1:
            return !authToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        default:
            return !manualAppId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !manualAppSecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !authToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle("Enable Qobuz", isOn: $losslessPrefs.qobuzEnabled)
                }

                if credentialStore.isConnected {
                    Section {
                        LabeledContent("Account", value: credentialStore.accountEmail ?? "Connected via Token")
                        LabeledContent(
                            "Status",
                            value: credentialStore.needsReauth ? "Expired — Reconnect Required" : "Ready"
                        )
                        Button(role: .destructive) {
                            credentialStore.disconnect()
                            feedbackMessage = nil
                        } label: {
                            Label("Disconnect Qobuz", systemImage: "rectangle.portrait.and.arrow.right")
                        }
                    } header: {
                        Text("Connected Account")
                    } footer: {
                        Text("Your Qobuz credentials are stored exclusively in the iOS Keychain on this device.")
                    }
                }

                if !credentialStore.isConnected || credentialStore.needsReauth {
                    Section {
                        Picker("Sign-In Method", selection: $authMode) {
                            Text("Email").tag(0)
                            Text("Token").tag(1)
                            Text("Manual").tag(2)
                        }
                        .pickerStyle(.segmented)

                        if authMode == 0 {
                            TextField("Qobuz Email", text: $email)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .keyboardType(.emailAddress)
                            SecureField("Password", text: $password)
                        } else if authMode == 1 {
                            SecureField("X-User-Auth-Token", text: $authToken)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        } else {
                            TextField("App ID (9 digits)", text: $manualAppId)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .keyboardType(.numberPad)
                            SecureField("App Secret (32-char hex)", text: $manualAppSecret)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            SecureField("X-User-Auth-Token", text: $authToken)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }

                        if let feedbackMessage {
                            Text(feedbackMessage)
                                .font(.caption)
                                .foregroundStyle(feedbackIsError ? .red : .green)
                        }

                        Button {
                            submitLogin()
                        } label: {
                            HStack {
                                if isSubmitting {
                                    ProgressView()
                                        .controlSize(.small)
                                }
                                Text(authMode == 0
                                     ? "Sign In to Qobuz"
                                     : (authMode == 1 ? "Verify & Connect Token" : "Verify & Connect Manual Credentials"))
                            }
                        }
                        .disabled(!canSubmit)
                    } header: {
                        Text("Connect Paid Qobuz Account")
                    } footer: {
                        Text("Requires an active paid Qobuz subscription (Studio or Sublime) for lossless FLAC and Hi-Res streaming. Use Manual if automatic web-credential lookup is unavailable.")
                    }
                }
            }
            .navigationTitle("Qobuz")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func submitLogin() {
        isSubmitting = true
        feedbackMessage = nil
        feedbackIsError = false
        let mode = authMode
        let enteredEmail = email
        let enteredPassword = password
        let enteredToken = authToken
        let enteredAppId = manualAppId
        let enteredAppSecret = manualAppSecret

        Task {
            let client = QobuzLoginClient()
            let result: QobuzLoginResult
            if mode == 0 {
                result = await client.login(email: enteredEmail, password: enteredPassword)
            } else if mode == 1 {
                result = await client.loginWithToken(enteredToken)
            } else {
                result = await client.loginWithManualCredentials(
                    appId: enteredAppId,
                    appSecret: enteredAppSecret,
                    token: enteredToken
                )
            }
            await MainActor.run {
                isSubmitting = false
                switch result {
                case .success(let creds):
                    credentialStore.save(creds)
                    password = ""
                    authToken = ""
                    manualAppSecret = ""
                    feedbackIsError = false
                    feedbackMessage = "Connected Qobuz account."
                case .invalidCredentials:
                    feedbackIsError = true
                    feedbackMessage = mode == 0
                        ? "Invalid Qobuz email or password."
                        : (mode == 1 ? "Invalid or expired Qobuz auth token." : "Invalid App ID, App Secret, or auth token.")
                case .freeAccount:
                    feedbackIsError = true
                    feedbackMessage = "This Qobuz account does not include lossless streaming. A paid Qobuz subscription is required."
                case .error(let message):
                    feedbackIsError = true
                    feedbackMessage = message
                }
            }
        }
    }
}

// MARK: - HTTP Addon Config & Add Sheets

private struct HttpAddonConfigSheet: View {
    let addon: BitChordHttpAddon
    var addonStore: BitChordAddonStore
    var losslessPrefs: LosslessPreferencesStore

    @Environment(\.dismiss) private var dismiss
    @State private var isEnabled: Bool
    @State private var selectedQuality: String
    @State private var testStatus: String?
    @State private var isTesting = false

    init(
        addon: BitChordHttpAddon,
        addonStore: BitChordAddonStore,
        losslessPrefs: LosslessPreferencesStore
    ) {
        self.addon = addon
        self.addonStore = addonStore
        self.losslessPrefs = losslessPrefs
        self._isEnabled = State(initialValue: addon.isEnabled)
        self._selectedQuality = State(initialValue: addon.selectedQuality ?? addon.qualityOptions.first?.value ?? "")
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle("Enable Addon", isOn: $isEnabled)
                        .onChange(of: isEnabled) { _, newValue in
                            addonStore.setEnabled(newValue, forAddonID: addon.id)
                        }
                }

                Section("Details") {
                    LabeledContent("Name", value: addon.name)
                    LabeledContent("Endpoint", value: addon.baseUrl)
                    if !addon.version.isEmpty {
                        LabeledContent("Version", value: addon.version)
                    }
                    if !addon.author.isEmpty {
                        LabeledContent("Author", value: addon.author)
                    }
                    if !addon.description.isEmpty {
                        Text(addon.description)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if !addon.qualityOptions.isEmpty {
                    Section("Addon Quality") {
                        Picker("Quality", selection: $selectedQuality) {
                            ForEach(addon.qualityOptions, id: \.value) { opt in
                                Text(opt.label).tag(opt.value)
                            }
                        }
                        .onChange(of: selectedQuality) { _, newValue in
                            addonStore.setSelectedQuality(newValue, forAddonID: addon.id)
                        }
                    }
                }

                Section {
                    Button {
                        runTest()
                    } label: {
                        HStack {
                            if isTesting {
                                ProgressView().controlSize(.small)
                            }
                            Text("Test Connection")
                        }
                    }
                    .disabled(isTesting)

                    if let testStatus {
                        Text(testStatus)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Button(role: .destructive) {
                        addonStore.remove(id: addon.id)
                        losslessPrefs.providerOrder.removeAll { $0 == addon.providerID }
                        dismiss()
                    } label: {
                        Label("Remove Addon", systemImage: "trash")
                    }
                }
            }
            .navigationTitle(addon.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func runTest() {
        isTesting = true
        testStatus = nil
        let targetAddon = addon
        Task {
            let client = BitChordHttpAddonClient()
            let result = await client.testConnection(addon: targetAddon)
            await MainActor.run {
                isTesting = false
                testStatus = result.message
            }
        }
    }
}

private struct AddHttpAddonSheet: View {
    var addonStore: BitChordAddonStore
    var losslessPrefs: LosslessPreferencesStore

    @Environment(\.dismiss) private var dismiss
    @State private var rawURL = ""
    @State private var isLoading = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://addon.example.com/manifest.json", text: $rawURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                } header: {
                    Text("HTTP Addon URL")
                } footer: {
                    Text("Enter a BitChord-compatible HTTP addon base URL or manifest.json URL. JavaScript module packs are not supported on iOS.")
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }

                Section {
                    Button {
                        validateAndAdd()
                    } label: {
                        HStack {
                            if isLoading {
                                ProgressView().controlSize(.small)
                            }
                            Text("Validate & Add")
                        }
                    }
                    .disabled(isLoading || rawURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .navigationTitle("Add HTTP Addon")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private func validateAndAdd() {
        isLoading = true
        errorMessage = nil
        let input = rawURL
        Task {
            do {
                let addon = try await addonStore.addAddon(from: input)
                await MainActor.run {
                    isLoading = false
                    if !losslessPrefs.providerOrder.contains(addon.providerID) {
                        losslessPrefs.providerOrder.append(addon.providerID)
                    }
                    dismiss()
                }
            } catch {
                await MainActor.run {
                    isLoading = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }
}
