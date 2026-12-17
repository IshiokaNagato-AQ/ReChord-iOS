// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import XCTest
@testable import ReChord

final class LocalAuthTests: XCTestCase {

    func testRegistrationValidation() {
        XCTAssertNil(LocalAuthRules.validateRegistration(email: "friend@example.com", password: "password123"))
        XCTAssertEqual(
            LocalAuthRules.validateRegistration(email: "not-an-email", password: "password123"),
            "Please enter a valid email address."
        )
        XCTAssertEqual(
            LocalAuthRules.validateRegistration(email: "friend@example.com", password: "short"),
            "Password must be at least 8 characters."
        )
    }

    func testEmailIsNormalized() {
        XCTAssertEqual(LocalAuthRules.normalizeEmail("  Friend@Example.COM "), "friend@example.com")
    }

    func testPasswordHashVerifiesAndRejectsWrongPassword() {
        let account = LocalAuthRules.makeAccount(email: "Friend@Example.com", password: "correct horse", displayName: "Friend")
        XCTAssertEqual(account.email, "friend@example.com")
        XCTAssertTrue(LocalAuthRules.verifyPassword("correct horse", account: account))
        XCTAssertFalse(LocalAuthRules.verifyPassword("wrong password", account: account))
    }

    func testAccountsWithSamePasswordGetDifferentHashes() {
        let a = LocalAuthRules.makeAccount(email: "a@example.com", password: "password123", displayName: "A")
        let b = LocalAuthRules.makeAccount(email: "b@example.com", password: "password123", displayName: "B")
        XCTAssertNotEqual(a.saltHex, b.saltHex)
        XCTAssertNotEqual(a.passwordHash, b.passwordHash)
    }
}
