// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import CryptoKit
import Foundation
import Security

/// An account stored only on this iPhone.
public struct LocalAccount: Codable, Equatable, Sendable {
    public let id: String
    public let email: String
    public let displayName: String
    let saltHex: String
    let passwordHash: String
}

/// Pure account rules: email check, password check, and salted password hashing.
public enum LocalAuthRules {
    private static let hashRounds = 20_000

    public static func normalizeEmail(_ email: String) -> String {
        email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public static func validateRegistration(email: String, password: String) -> String? {
        let normalized = normalizeEmail(email)
        let parts = normalized.split(separator: "@", omittingEmptySubsequences: false)
        if parts.count != 2 || parts[0].isEmpty || parts[1].isEmpty || parts[1].contains(".") == false || normalized.contains(where: { $0.isWhitespace }) {
            return "Please enter a valid email address."
        }
        if password.count < 8 {
            return "Password must be at least 8 characters."
        }
        if password.count > 200 {
            return "Password is too long."
        }
        return nil
    }

    public static func makeSalt() -> Data {
        var bytes = [UInt8](repeating: 0, count: 16)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            var rng = SystemRandomNumberGenerator()
            for i in bytes.indices {
                bytes[i] = UInt8.random(in: 0...255, using: &rng)
            }
        }
        return Data(bytes)
    }

    /// Iterated salted SHA-256. Good enough for an on-device app lock.
    public static func hashPassword(_ password: String, salt: Data) -> String {
        var digest = Data(SHA256.hash(data: salt + Data(password.utf8)))
        for _ in 1..<hashRounds {
            digest = Data(SHA256.hash(data: salt + digest))
        }
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func makeAccount(email: String, password: String, displayName: String) -> LocalAccount {
        let salt = makeSalt()
        return LocalAccount(
            id: UUID().uuidString,
            email: normalizeEmail(email),
            displayName: displayName,
            saltHex: salt.map { String(format: "%02x", $0) }.joined(),
            passwordHash: hashPassword(password, salt: salt)
        )
    }

    public static func verifyPassword(_ password: String, account: LocalAccount) -> Bool {
        guard let salt = hexToData(account.saltHex) else { return false }
        let actual = hashPassword(password, salt: salt)
        return constantTimeEquals(actual, account.passwordHash)
    }

    static func hexToData(_ hex: String) -> Data? {
        guard hex.count % 2 == 0 else { return nil }
        var data = Data(capacity: hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            data.append(byte)
            index = next
        }
        return data
    }

    static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let left = Array(a.utf8)
        let right = Array(b.utf8)
        guard left.count == right.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<left.count {
            diff |= left[i] ^ right[i]
        }
        return diff == 0
    }
}

/// Stores local accounts and the signed-in user id in the iPhone Keychain.
enum LocalAccountStore {
    private static let accountsService = "com.rechord.ios.accounts"
    private static let accountsAccount = "accounts"
    private static let sessionService = "com.rechord.ios.session"
    private static let sessionAccount = "currentUserID"

    static func loadAccounts() -> [LocalAccount] {
        guard let data = read(service: accountsService, account: accountsAccount) else { return [] }
        return (try? JSONDecoder().decode([LocalAccount].self, from: data)) ?? []
    }

    static func saveAccounts(_ accounts: [LocalAccount]) {
        guard let data = try? JSONEncoder().encode(accounts) else { return }
        write(data, service: accountsService, account: accountsAccount)
    }

    static func currentUserID() -> String? {
        read(service: sessionService, account: sessionAccount).flatMap { String(data: $0, encoding: .utf8) }
    }

    static func setCurrentUserID(_ id: String?) {
        if let id {
            write(Data(id.utf8), service: sessionService, account: sessionAccount)
        } else {
            clear(service: sessionService, account: sessionAccount)
        }
    }

    private static func read(service: String, account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    private static func write(_ data: Data, service: String, account: String) {
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let update: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemUpdate(baseQuery as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var item = baseQuery
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            _ = SecItemAdd(item as CFDictionary, nil)
        }
    }

    private static func clear(service: String, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
