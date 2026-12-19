// ReChord for iOS/iPadOS — GNU GPL-3.0
// Automated iOS Simulator smoke test for CI visual + WebView verification.

import XCTest

final class ReChordSmokeUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = true
        app = XCUIApplication()
        app.launch()
    }

    private func capture(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func dismissPresentedSheet() {
        for label in ["Cancel", "Done", "Close"] {
            let button = app.buttons[label].firstMatch
            if button.exists && button.isHittable {
                button.tap()
                sleep(1)
                return
            }
        }
        // Fallback: swipe down from top-center of screen
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.18))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
        start.press(forDuration: 0.05, thenDragTo: end)
        sleep(1)
    }

    func testSmokeNavigationWebViewsAndPlayback() throws {
        // 1. Verify main tabs load cleanly
        let discoverTab = app.tabBars.buttons["Discover"]
        let libraryTab = app.tabBars.buttons["Library"]
        let queueTab = app.tabBars.buttons["Queue"]
        let audioTab = app.tabBars.buttons["Audio"]

        XCTAssertTrue(discoverTab.waitForExistence(timeout: 15), "Discover tab should appear on launch")
        XCTAssertTrue(libraryTab.exists, "Library tab should exist")
        XCTAssertTrue(queueTab.exists, "Queue tab should exist")
        XCTAssertTrue(audioTab.exists, "Audio tab should exist")
        sleep(2)
        capture("01_discover_home")

        // 2. Test Spotify Login WebView (verify it stays inside ReChord)
        let spotifyNavButton = app.navigationBars.buttons["Spotify"].firstMatch
        if spotifyNavButton.waitForExistence(timeout: 5) {
            spotifyNavButton.tap()
            sleep(1)
            capture("02_spotify_import_sheet")

            let spotifyLoginButton = app.buttons["Connect with Spotify Login"].firstMatch
            if spotifyLoginButton.waitForExistence(timeout: 5) {
                spotifyLoginButton.tap()
                let webView = app.webViews.firstMatch
                _ = webView.waitForExistence(timeout: 10)
                sleep(5)
                XCTAssertEqual(app.state, .runningForeground, "ReChord should remain in foreground during Spotify login")
                capture("03_spotify_login_webview")
                dismissPresentedSheet()
            }
            dismissPresentedSheet()
        }

        // 3. Test Audio & Settings + YouTube Music Account sign-in sheet
        audioTab.tap()
        sleep(1)
        capture("04_audio_settings")

        let ytSignInButton = app.buttons["Sign In to YouTube"].firstMatch
        var scrolls = 0
        while !ytSignInButton.exists && scrolls < 4 {
            app.swipeUp()
            scrolls += 1
        }
        if ytSignInButton.waitForExistence(timeout: 5) {
            ytSignInButton.tap()
            let webView = app.webViews.firstMatch
            _ = webView.waitForExistence(timeout: 10)
            sleep(5)
            XCTAssertEqual(app.state, .runningForeground, "ReChord should remain in foreground during YouTube login")
            capture("05_youtube_login_webview")
            dismissPresentedSheet()
        }

        // 4. Test online search & stream playback in Discover
        discoverTab.tap()
        sleep(1)
        let query = ProcessInfo.processInfo.environment["RECHORD_SMOKE_QUERY"] ?? "Stars Align"
        let searchField = app.searchFields.firstMatch
        if searchField.waitForExistence(timeout: 5) {
            searchField.tap()
            searchField.typeText(query + "\n")
            sleep(5)
            capture("06_search_results")

            // Tap first playable row if present
            let firstCell = app.cells.element(boundBy: 0)
            if firstCell.exists && firstCell.isHittable {
                firstCell.tap()
                sleep(8)
                capture("07_playback_started")
            }
        }

        // 5. Return to Audio & Settings to capture Diagnostics Log
        audioTab.tap()
        sleep(1)
        app.swipeUp()
        sleep(1)
        capture("08_diagnostics_log")
    }
}
