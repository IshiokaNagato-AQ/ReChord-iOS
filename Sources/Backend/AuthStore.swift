// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation
import Observation

/// Owns the signed-in account. Accounts live only on this iPhone in the Keychain,
/// and the music client talks to YouTube Music directly. No server is needed.
@MainActor
@Observable
public final class AuthStore {
    public private(set) var user: BackendUser?
    public private(set) var isRestoring: Bool = true
    public private(set) var isBusy: Bool = false
    public private(set) var errorMessage: String?

    private var accounts: [LocalAccount]

    public init() {
        self.accounts = LocalAccountStore.loadAccounts()
        if let id = LocalAccountStore.currentUserID(),
           let account = accounts.first(where: { $0.id == id }) {
            self.user = BackendUser(id: account.id, email: account.email, displayName: account.displayName)
        }
    }

    public var isAuthenticated: Bool { user != nil }

    /// Finishes the launch check. The saved session was already read from the Keychain in `init`.
    public func restore() async {
        defer { isRestoring = false }
        YouTubeMusicClient.shared.configureBackend(baseURL: nil, token: nil)
    }

    public func login(email: String, password: String) async {
        errorMessage = nil
        let normalized = LocalAuthRules.normalizeEmail(email)
        guard let account = accounts.first(where: { $0.email == normalized }),
              LocalAuthRules.verifyPassword(password, account: account)
        else {
            errorMessage = "Wrong email or password."
            return
        }
        signIn(account)
    }

    public func register(email: String, password: String, displayName: String) async {
        errorMessage = nil
        let normalized = LocalAuthRules.normalizeEmail(email)
        if let problem = LocalAuthRules.validateRegistration(email: normalized, password: password) {
            errorMessage = problem
            return
        }
        if accounts.contains(where: { $0.email == normalized }) {
            errorMessage = "An account with this email already exists on this iPhone."
            return
        }
        let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmedName.isEmpty ? String(normalized.split(separator: "@").first ?? "") : String(trimmedName.prefix(60))
        let account = LocalAuthRules.makeAccount(email: normalized, password: password, displayName: name)
        accounts.append(account)
        LocalAccountStore.saveAccounts(accounts)
        signIn(account)
    }

    public func clearError() {
        errorMessage = nil
    }

    public func logout() {
        LocalAccountStore.setCurrentUserID(nil)
        user = nil
        errorMessage = nil
        YouTubeMusicClient.shared.configureBackend(baseURL: nil, token: nil)
    }

    private func signIn(_ account: LocalAccount) {
        LocalAccountStore.setCurrentUserID(account.id)
        user = BackendUser(id: account.id, email: account.email, displayName: account.displayName)
        YouTubeMusicClient.shared.configureBackend(baseURL: nil, token: nil)
    }
}
