// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
// Login layout inspired by YumaPlayer (MuwMx/YumaPlayer, GPL-3.0).

import Observation
import SwiftUI

/// Holds the pending login5 verification-code challenge so the UI can ask for the code.
@MainActor
@Observable
final class SpotifyCodePromptModel {
    var codeLength: Int = 6
    var isAwaitingCode: Bool = false
    private var continuation: CheckedContinuation<String, Error>?

    func requestCode(length: Int) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            self.codeLength = length
            self.isAwaitingCode = true
        }
    }

    func submit(_ raw: String) {
        let code = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let pending = continuation
        continuation = nil
        isAwaitingCode = false
        pending?.resume(returning: code)
    }

    func cancel() {
        let pending = continuation
        continuation = nil
        isAwaitingCode = false
        pending?.resume(throwing: SpotifyAuthError.cancelled)
    }
}

public struct SpotifySyncedPlaylistsView: View {
    let playback: PlaybackController

    @State private var isRestoring = true
    @State private var isConnected = false
    @State private var isLoggingIn = false
    @State private var isLoading = false
    @State private var errorMessage: String?

    @State private var identifier = ""
    @State private var password = ""
    @State private var passwordMode = false
    @State private var otpCode = ""
    @State private var codePrompt = SpotifyCodePromptModel()

    @State private var accountLabel = ""
    @State private var avatarURLString: String?
    @State private var playlists: [SpotifyPlaylist] = []
    @State private var likedTrackCount = 0
    @State private var selectedPlaylist: SpotifyPlaylist?
    @State private var selectedIsLikedSongs = false
    @State private var showingDetail = false

    public init(playback: PlaybackController) {
        self.playback = playback
    }

    public var body: some View {
        NavigationStack {
            Group {
                if isRestoring {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("Checking Spotify session…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if !isConnected {
                    loginView
                } else if isLoading && playlists.isEmpty && likedTrackCount == 0 {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("Syncing Spotify library…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    connectedView
                }
            }
            .navigationTitle("Spotify")
            .sheet(isPresented: $showingDetail) {
                if let playlist = selectedPlaylist {
                    SpotifyPlaylistDetailView(
                        playlist: playlist,
                        playback: playback,
                        isLikedSongs: selectedIsLikedSongs
                    )
                }
            }
            .task {
                await restoreState()
            }
        }
    }

    // MARK: - Login

    private var loginView: some View {
        ScrollView {
            VStack(spacing: 18) {
                Image(systemName: "music.note.house.fill")
                    .font(.system(size: 64))
                    .foregroundStyle(.green)
                    .padding(.top, 24)

                Text("Spotify login")
                    .font(.title2.bold())

                Text("Sign in natively with your Spotify account to sync your Liked Songs and playlists.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)

                if codePrompt.isAwaitingCode {
                    otpForm
                } else {
                    credentialsForm
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }

                Text("Playback is matched to YouTube Music streams. You can also paste any public Spotify link in the Discover tab.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 24)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var credentialsForm: some View {
        VStack(spacing: 12) {
            TextField(passwordMode ? "Email or username" : "Email", text: $identifier)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(passwordMode ? .default : .emailAddress)
                .textContentType(passwordMode ? .username : .emailAddress)
                .textFieldStyle(.roundedBorder)
                .disabled(isLoggingIn)

            if passwordMode {
                SecureField("Password", text: $password)
                    .textContentType(.password)
                    .textFieldStyle(.roundedBorder)
                    .disabled(isLoggingIn)
            }

            Button {
                submitCredentials()
            } label: {
                HStack(spacing: 8) {
                    if isLoggingIn {
                        ProgressView()
                            .tint(.white)
                    }
                    Text(isLoggingIn
                         ? "Signing in…"
                         : (passwordMode ? "Sign in with password" : "Send sign-in code"))
                        .font(.headline)
                }
                .frame(maxWidth: .infinity)
                .padding()
                .background(canSubmit ? Color.green : Color.gray, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .disabled(!canSubmit || isLoggingIn)

            Button(passwordMode ? "Use email code instead" : "Use password instead") {
                errorMessage = nil
                passwordMode.toggle()
                password = ""
            }
            .font(.caption.weight(.medium))
            .disabled(isLoggingIn)
        }
        .padding(20)
    }

    private var otpForm: some View {
        VStack(spacing: 12) {
            Text("Enter the \(codePrompt.codeLength)-digit code sent to your email.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            TextField("Verification code", text: $otpCode)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.center)
                .font(.title3.monospacedDigit())
                .onChange(of: otpCode) { _, newValue in
                    let digits = newValue.filter { $0.isNumber }
                    let trimmed = String(digits.prefix(max(1, codePrompt.codeLength)))
                    if trimmed != newValue {
                        otpCode = trimmed
                    }
                }

            Button {
                let code = otpCode
                otpCode = ""
                codePrompt.submit(code)
            } label: {
                Text("Confirm code")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding()
                    .background(otpCode.count == codePrompt.codeLength ? Color.green : Color.gray, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .disabled(otpCode.count != codePrompt.codeLength)

            Button("Cancel") {
                otpCode = ""
                codePrompt.cancel()
            }
            .font(.caption.weight(.medium))
        }
        .padding(20)
    }

    private var canSubmit: Bool {
        let id = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return false }
        return !passwordMode || !password.isEmpty
    }

    // MARK: - Connected

    private var connectedView: some View {
        List {
            Section {
                HStack(spacing: 12) {
                    ArtworkView(
                        image: nil,
                        remoteURL: avatarURLString.flatMap(URL.init(string:)),
                        cornerRadius: 26
                    )
                    .frame(width: 52, height: 52)
                    .clipShape(Circle())

                    VStack(alignment: .leading, spacing: 4) {
                        Text(accountLabel.isEmpty ? "Connected to Spotify" : "Connected as \(accountLabel)")
                            .font(.headline)
                            .lineLimit(1)
                        Text("Synced from your Spotify account")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Log out", role: .destructive) {
                        disconnect()
                    }
                    .font(.caption.weight(.medium))
                }
                .padding(.vertical, 4)

                if let errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            Section("Library") {
                Button {
                    openLikedSongs()
                } label: {
                    HStack(spacing: 12) {
                        ArtworkView(image: nil, cornerRadius: 8)
                            .frame(width: 52, height: 52)
                            .overlay {
                                Image(systemName: "heart.fill")
                                    .font(.title3)
                                    .foregroundStyle(.white)
                            }
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Liked Songs")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text("\(likedTrackCount) \(likedTrackCount == 1 ? "track" : "tracks")")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            Section("Your Playlists (\(playlists.count))") {
                if playlists.isEmpty {
                    Text("No playlists found in this Spotify account.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(playlists) { playlist in
                        Button {
                            openPlaylist(playlist)
                        } label: {
                            HStack(spacing: 12) {
                                ArtworkView(
                                    image: playlist.artworkImage,
                                    remoteURL: playlist.artworkURLString.flatMap(URL.init(string:)),
                                    cornerRadius: 8
                                )
                                .frame(width: 52, height: 52)

                                VStack(alignment: .leading, spacing: 4) {
                                    Text(playlist.name)
                                        .font(.body.weight(.semibold))
                                        .lineLimit(1)
                                        .foregroundStyle(.primary)

                                    Text(playlist.owner.isEmpty ? "\(playlist.trackCount) tracks" : "\(playlist.trackCount) tracks · By \(playlist.owner)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .refreshable {
            await sync()
        }
    }

    // MARK: - Actions

    private func restoreState() async {
        let restored = await SpotifyAuthService.shared.restoreSession()
        isConnected = restored && SpotifyAuthService.shared.isAuthenticated
        accountLabel = SpotifyAuthService.shared.accountName
        if isConnected {
            await sync()
        }
        isRestoring = false
    }

    private func submitCredentials() {
        let trimmedIdentifier = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedIdentifier.isEmpty else { return }
        if passwordMode && password.isEmpty { return }

        let usePassword = passwordMode
        let secret = password
        isLoggingIn = true
        errorMessage = nil

        Task {
            do {
                if usePassword {
                    try await SpotifyAuthService.shared.loginWithPassword(
                        usernameOrEmail: trimmedIdentifier,
                        password: secret
                    ) { length in
                        try await codePrompt.requestCode(length: length)
                    }
                } else {
                    try await SpotifyAuthService.shared.loginWithEmailCode(email: trimmedIdentifier) { length in
                        try await codePrompt.requestCode(length: length)
                    }
                }
                password = ""
                otpCode = ""
                isConnected = SpotifyAuthService.shared.isAuthenticated
                accountLabel = SpotifyAuthService.shared.accountName
                await sync()
            } catch {
                errorMessage = error.localizedDescription
                codePrompt.cancel()
            }
            isLoggingIn = false
        }
    }

    private func disconnect() {
        SpotifyAuthService.shared.signOut()
        isConnected = false
        accountLabel = ""
        avatarURLString = nil
        playlists = []
        likedTrackCount = 0
        errorMessage = nil
    }

    private func sync() async {
        isLoading = true
        errorMessage = nil
        do {
            if let profile = try? await SpotifyAPIClient.shared.fetchCurrentUser() {
                if let display = profile.displayName, !display.isEmpty {
                    accountLabel = display
                } else if !profile.id.isEmpty {
                    accountLabel = profile.id
                }
                avatarURLString = profile.avatarURLString
            } else if accountLabel.isEmpty {
                accountLabel = SpotifyAuthService.shared.accountName
            }

            let loadedPlaylists = try await SpotifyAPIClient.shared.fetchUserPlaylists()
            let count = (try? await SpotifyAPIClient.shared.fetchSavedTrackCount()) ?? 0
            playlists = loadedPlaylists
            likedTrackCount = count
            isConnected = true
        } catch {
            errorMessage = error.localizedDescription
            if case SpotifyAPIError.unauthorized = error {
                isConnected = false
            }
        }
        isLoading = false
    }

    private func openLikedSongs() {
        selectedPlaylist = SpotifyPlaylist(
            id: "liked",
            name: "Liked Songs",
            trackCount: likedTrackCount,
            owner: accountLabel
        )
        selectedIsLikedSongs = true
        showingDetail = true
    }

    private func openPlaylist(_ playlist: SpotifyPlaylist) {
        selectedPlaylist = playlist
        selectedIsLikedSongs = false
        showingDetail = true
    }
}
