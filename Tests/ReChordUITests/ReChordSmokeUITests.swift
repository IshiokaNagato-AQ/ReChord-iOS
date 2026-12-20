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
        for label in ["Done", "Close", "Cancel", "Close Now Playing"] {
            let button = app.buttons[label].firstMatch
            if button.exists && button.isHittable {
                button.tap()
                sleep(1)
                return
            }
        }
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.18))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
        start.press(forDuration: 0.05, thenDragTo: end)
        sleep(1)
    }

    func testSmokeNavigationWebViewsAndPlayback() throws {
        // 1. Verify floating glass bottom bar tabs load cleanly on Home
        let homeTab = app.buttons["tab_home"].firstMatch
        let exploreTab = app.buttons["tab_explore"].firstMatch
        let libraryTab = app.buttons["tab_library"].firstMatch
        let searchTab = app.buttons["tab_search"].firstMatch

        XCTAssertTrue(homeTab.waitForExistence(timeout: 15), "Home tab should appear on launch")
        XCTAssertTrue(exploreTab.exists, "Explore tab should exist")
        XCTAssertTrue(libraryTab.exists, "Library tab should exist")
        XCTAssertTrue(searchTab.exists, "Detached Search button should exist")
        sleep(4)
        capture("01_home_featured_recents")

        // 2. Explore tab
        exploreTab.tap()
        sleep(2)
        capture("02_explore_screen")

        // 3. Library hub -> Spotify Library -> Spotify Login WebView
        libraryTab.tap()
        sleep(1)
        capture("03_library_hub")

        let spotifyLink = app.buttons["library_link_spotify"].firstMatch
        if spotifyLink.waitForExistence(timeout: 5) {
            spotifyLink.tap()
            sleep(1)
            capture("04_spotify_library")

            let spotifyLoginButton = app.buttons["Connect with Spotify Login"].firstMatch
            if spotifyLoginButton.waitForExistence(timeout: 5) {
                spotifyLoginButton.tap()
                let webView = app.webViews.firstMatch
                _ = webView.waitForExistence(timeout: 10)
                sleep(4)
                XCTAssertEqual(app.state, .runningForeground, "ReChord should remain in foreground during Spotify login")
                capture("05_spotify_login_webview")
                dismissPresentedSheet()
            }

            // Navigate back to Library Hub
            let backButton = app.navigationBars.buttons.element(boundBy: 0)
            if backButton.exists && backButton.isHittable {
                backButton.tap()
                sleep(1)
            }
        }

        // 4. Library hub -> Local Music screen
        let localLink = app.buttons["library_link_local"].firstMatch
        if localLink.waitForExistence(timeout: 5) {
            localLink.tap()
            sleep(1)
            capture("06_local_music")
            let backButton = app.navigationBars.buttons.element(boundBy: 0)
            if backButton.exists && backButton.isHittable {
                backButton.tap()
                sleep(1)
            }
        }

        // 5. Settings sheet + YouTube Music Account sign-in WebView
        homeTab.tap()
        sleep(1)
        let settingsButton = app.buttons["button_settings"].firstMatch
        if settingsButton.waitForExistence(timeout: 5) {
            settingsButton.tap()
            sleep(1)
            capture("07_audio_settings")

            let ytSignInButton = app.buttons["Sign In to YouTube"].firstMatch
            if ytSignInButton.waitForExistence(timeout: 5) {
                ytSignInButton.tap()
                let webView = app.webViews.firstMatch
                _ = webView.waitForExistence(timeout: 10)
                sleep(4)
                XCTAssertEqual(app.state, .runningForeground, "ReChord should remain in foreground during YouTube login")
                capture("08_youtube_login_webview")
                dismissPresentedSheet()
            }
            dismissPresentedSheet()
        }

        // 6. Detached Search tab -> search & play track -> open full-bleed Now Playing
        searchTab.tap()
        sleep(1)
        let query = ProcessInfo.processInfo.environment["RECHORD_SMOKE_QUERY"] ?? "Stars Align"
        let searchField = app.textFields["search_text_field"].firstMatch
        if searchField.waitForExistence(timeout: 5) {
            searchField.tap()
            searchField.typeText(query + "\n")
            sleep(5)
            capture("09_search_results")

            let firstResult = app.buttons["search_result_row"].firstMatch
            if firstResult.waitForExistence(timeout: 5) && firstResult.isHittable {
                firstResult.tap()
                sleep(6)
                capture("10_playback_mini_player")

                let miniPlayer = app.buttons["mini_player_open"].firstMatch
                if miniPlayer.waitForExistence(timeout: 5) && miniPlayer.isHittable {
                    miniPlayer.tap()
                    sleep(2)
                    capture("11_now_playing_fullbleed")
                    dismissPresentedSheet()
                }

                let miniQueue = app.buttons["mini_player_queue"].firstMatch
                if miniQueue.waitForExistence(timeout: 3) && miniQueue.isHittable {
                    miniQueue.tap()
                    sleep(2)
                    capture("11b_queue_from_mini_player")
                    dismissPresentedSheet()
                }
            }
        }

        // 7. Capture Diagnostics Log in Settings
        homeTab.tap()
        sleep(1)
        if settingsButton.waitForExistence(timeout: 5) {
            settingsButton.tap()
            sleep(1)
            app.swipeUp()
            sleep(1)
            capture("12_diagnostics_log")
            dismissPresentedSheet()
        }
    }
}
