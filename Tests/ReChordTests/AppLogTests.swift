// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation
import XCTest
@testable import ReChord

final class AppLogTests: XCTestCase {
    private var tempDir: URL!

    override func setUp() {
        super.setUp()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppLogTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        super.tearDown()
    }

    func testRotationCapsFileSizeAndDropsOldestEntries() throws {
        let logURL = tempDir.appendingPathComponent("diagnostics.log")
        let maxBytes = 2048
        let log = AppLog(fileURL: logURL, maxEntries: 2000, maxFileBytes: maxBytes, flushInterval: 0.05)

        for i in 0..<120 {
            log.append(tag: "RotationTest", message: "entry-\(i) payload=\(String(repeating: "x", count: 40))")
        }
        log.flushSync()

        let data = try Data(contentsOf: logURL)
        XCTAssertLessThanOrEqual(data.count, maxBytes, "Rotated log file must not exceed maxFileBytes")

        let persistedText = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertFalse(persistedText.contains("entry-0 "), "Oldest entry should be dropped during rotation")
        XCTAssertTrue(persistedText.contains("entry-119 "), "Newest entry should be retained after rotation")

        // Verify the first line after rotation starts cleanly on a timestamp bracket, not mid-line.
        let firstLine = persistedText.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        XCTAssertTrue(firstLine.hasPrefix("["), "Rotated log should align to a newline boundary: \(firstLine)")

        // Verify a fresh AppLog instance reloads the persisted entries from disk.
        let reloaded = AppLog(fileURL: logURL, maxEntries: 2000, maxFileBytes: maxBytes, flushInterval: 0.05)
        reloaded.waitForIOQueueSync()
        let reloadedLines = reloaded.currentLines()
        XCTAssertFalse(reloadedLines.isEmpty)
        XCTAssertTrue(reloadedLines.last?.contains("entry-119 ") == true)

        // Verify clear() deletes the persisted file on disk.
        reloaded.clear()
        reloaded.waitForIOQueueSync()
        XCTAssertFalse(FileManager.default.fileExists(atPath: logURL.path))
        XCTAssertTrue(reloaded.currentLines().isEmpty)
    }

    func testDefaultInMemoryCapIs2000AndDefaultFileCapIsOneMegabyte() {
        XCTAssertEqual(AppLog.defaultMaxEntries, 2000)
        XCTAssertEqual(AppLog.defaultMaxFileBytes, 1_048_576)
    }

    func testLevelsAndLineParsing() {
        let logURL = tempDir.appendingPathComponent("levels.log")
        let log = AppLog(fileURL: logURL, maxEntries: 100, maxFileBytes: 65_536, flushInterval: 0.05)

        log.append(tag: "Spotify-Auth", message: "page 1", level: .debug)
        log.append(tag: "Spotify-Auth", message: "summary") // default .info
        log.append(tag: "Playback", message: "failed", level: .error)
        log.flushSync()

        let lines = log.currentLines()
        XCTAssertEqual(lines.count, 3)
        XCTAssertTrue(lines[0].contains("[DEBUG] [Spotify-Auth] page 1"))
        XCTAssertTrue(lines[1].contains("[INFO] [Spotify-Auth] summary"))
        XCTAssertTrue(lines[2].contains("[ERROR] [Playback] failed"))

        let parsed = lines.compactMap { AppLogEntry.parse(line: $0) }
        XCTAssertEqual(parsed.count, 3)
        XCTAssertEqual(parsed[0].level, .debug)
        XCTAssertEqual(parsed[1].level, .info)
        XCTAssertEqual(parsed[2].level, .error)
        XCTAssertEqual(parsed[2].category, "Playback")
    }

    func testRedactionStripsQueryStringsCookiesTokensAndEmailsFromMemoryAndDisk() throws {
        let logURL = tempDir.appendingPathComponent("redacted.log")
        let log = AppLog(fileURL: logURL, maxEntries: 100, maxFileBytes: 65_536, flushInterval: 0.05)

        log.append(
            tag: "Spotify-Auth",
            message: "GET https://api.spotify.com/v1/me/tracks?limit=50&access_token=supersecret123#frag"
        )
        log.append(
            tag: "Spotify-Auth",
            message: "Relative /v1/playlists/abc?si=secretquery&token=tok999"
        )
        log.append(
            tag: "Spotify-Auth",
            message: "Headers Cookie: sp_dc=AQAbcdefghijklmnopqrstuvwxyz123456; SAPISID=mysapisid999"
        )
        log.append(
            tag: "Spotify-Auth",
            message: "Authorization: Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.signature123"
        )
        log.append(
            tag: "Spotify-Auth",
            message: "User alice.smith@example.com token=BQD1234567890abcdefghijklmnop"
        )
        // Normal diagnostic line should remain readable.
        log.append(
            tag: "StreamLoader",
            message: "HTTP 206 for bytes=0-1048575 videoId=dQw4w9WgXcQ"
        )
        log.flushSync()

        let memoryText = log.currentLines().joined(separator: "\n")
        let diskText = try String(contentsOf: logURL, encoding: .utf8)

        for combined in [memoryText, diskText] {
            XCTAssertTrue(combined.contains("https://api.spotify.com"))
            XCTAssertFalse(combined.contains("/v1/me/tracks"))
            XCTAssertFalse(combined.contains("supersecret123"))
            XCTAssertFalse(combined.contains("secretquery"))
            XCTAssertFalse(combined.contains("tok999"))
            XCTAssertFalse(combined.contains("AQAbcdefghijklmnopqrstuvwxyz123456"))
            XCTAssertFalse(combined.contains("mysapisid999"))
            XCTAssertFalse(combined.contains("eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9"))
            XCTAssertFalse(combined.contains("alice.smith@example.com"))
            XCTAssertFalse(combined.contains("BQD1234567890abcdefghijklmnop"))
            XCTAssertTrue(combined.contains("[redacted-email]"))
            XCTAssertTrue(combined.contains("HTTP 206 for bytes=0-1048575 videoId=dQw4w9WgXcQ"))
        }
    }

    func testAppLogRedactsMultiCookieHeadersSecretsAndCustomCallbackSchemes() {
        let multiCookie = AppLog.redact("Cookie: sp_dc=sec1; LOGIN_INFO=sec2; SIDCC=sec3")
        XCTAssertFalse(multiCookie.contains("sec1"))
        XCTAssertFalse(multiCookie.contains("sec2"))
        XCTAssertFalse(multiCookie.contains("sec3"))

        let secrets = AppLog.redact("client-token: ct999 password=myPass123 code_verifier=verif888 x-goog-visitor-id: CgtVisitor rechord-preview://spotify-callback?code=abc&state=xyz")
        XCTAssertFalse(secrets.contains("ct999"))
        XCTAssertFalse(secrets.contains("myPass123"))
        XCTAssertFalse(secrets.contains("verif888"))
        XCTAssertFalse(secrets.contains("CgtVisitor"))
        XCTAssertFalse(secrets.contains("code=abc"))
        XCTAssertTrue(secrets.contains("[redacted-callback]"))
    }
}
