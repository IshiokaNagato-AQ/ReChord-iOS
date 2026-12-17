// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation
import Observation

/// Owns the signed-in account and points the music client at the backend.
@MainActor
@Observable
public final class AuthStore {
    public private(set) var user: BackendUser?
    public private(set) var isRestoring: Bool = true
    public private(set) var isBusy: Bool = false
    public private(set) var errorMessage: String?
    public var serverURLText: String

    private var token: String?
    private let defaultsKey = "rechord.backendURL"

    public init() {
        self.serverURLText = UserDefaults.standard.string(forKey: "rechord.backendURL") ?? "http://127.0.0.1:8787"
        self.token = KeychainTokenStore.read()
    }

    public var isAuthenticated: Bool { user != nil }

    /// Checks a stored token against the backend on launch.
    public func restore() async {
        defer { isRestoring = false }
        guard let savedToken = token,
              let baseURL = BackendClient.normalizedBaseURL(serverURLText)
        else {
            return
        }
        do {
            let response: BackendUserResponse = try await BackendClient.request(
                baseURL: baseURL,
                token: savedToken,
                path: "/api/auth/me"
            )
            YouTubeMusicClient.shared.configureBackend(baseURL: baseURL, token: savedToken)
            user = response.user
        } catch {
            KeychainTokenStore.clear()
            token = nil
        }
    }

    public func login(email: String, password: String) async {
        await authenticate(
            path: "/api/auth/login",
            body: ["email": email, "password": password]
        )
    }

    public func register(email: String, password: String, displayName: String) async {
        var body: [String: Any] = ["email": email, "password": password]
        let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty {
            body["displayName"] = trimmedName
        }
        await authenticate(path: "/api/auth/register", body: body)
    }

    public func clearError() {
        errorMessage = nil
    }

    public func logout() {
        KeychainTokenStore.clear()
        token = nil
        user = nil
        errorMessage = nil
        YouTubeMusicClient.shared.configureBackend(baseURL: nil, token: nil)
    }

    private func authenticate(path: String, body: [String: Any]) async {
        errorMessage = nil
        guard let baseURL = BackendClient.normalizedBaseURL(serverURLText) else {
            errorMessage = BackendError.invalidServerURL.localizedDescription
            return
        }
        isBusy = true
        defer { isBusy = false }
        do {
            let response: BackendAuthResponse = try await BackendClient.request(
                baseURL: baseURL,
                token: nil,
                method: "POST",
                path: path,
                body: body
            )
            let normalized = baseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            serverURLText = normalized
            UserDefaults.standard.set(normalized, forKey: defaultsKey)
            token = response.token
            KeychainTokenStore.save(response.token)
            YouTubeMusicClient.shared.configureBackend(baseURL: baseURL, token: response.token)
            user = response.user
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
