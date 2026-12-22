// ReChord for iOS/iPadOS — GNU GPL-3.0
// Automated iOS Simulator smoke test for CI visual + Queue + Now Playing + WebView verification.

import XCTest

final class ReChordSmokeUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
        app.launch()
    }

    override func tearDownWithError() throws {
        XCUIDevice.shared.orientation = .portrait
    }

    private func capture(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func dismissPresentedSheet() {
        for identifier in ["now_playing_origin_header", "Done", "Close", "Cancel", "Close Now Playing"] {
            let button = app.buttons[identifier].firstMatch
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

    private func selectThemeMode(_ themeDisplayName: String) {
        let homeTab = app.buttons["tab_home"].firstMatch
        if homeTab.exists && homeTab.isHittable {
            homeTab.tap()
            sleep(1)
        }
        let settingsButton = app.buttons["button_settings"].firstMatch
        guard settingsButton.waitForExistence(timeout: 5) else { return }
        settingsButton.tap()
        sleep(1)

        // Scroll to Appearance -> Theme picker
        let themePicker = app.buttons["Theme"].firstMatch
        for _ in 0..<4 where !themePicker.isHittable {
            app.swipeUp()
            sleep(1)
        }
        if themePicker.exists && themePicker.isHittable {
            themePicker.tap()
            sleep(1)
            let option = app.buttons[themeDisplayName].firstMatch
            if option.waitForExistence(timeout: 3) && option.isHittable {
                option.tap()
                sleep(1)
            }
        }
        dismissPresentedSheet()
    }

    func testSmokeNavigationQueueAndNowPlaying() throws {
        // 1. Verify floating glass bottom bar tabs load cleanly on Home
        let homeTab = app.buttons["tab_home"].firstMatch
        let exploreTab = app.buttons["tab_explore"].firstMatch
        let libraryTab = app.buttons["tab_library"].firstMatch
        let searchTab = app.buttons["tab_search"].firstMatch

        XCTAssertTrue(homeTab.waitForExistence(timeout: 15), "Home tab should appear on launch")
        XCTAssertTrue(exploreTab.exists, "Explore tab should exist")
        XCTAssertTrue(libraryTab.exists, "Library tab should exist")
        XCTAssertTrue(searchTab.exists, "Detached Search button should exist")
        sleep(3)
        capture("01_home_featured_recents")

        // 2. Explore tab
        exploreTab.tap()
        sleep(2)
        capture("02_explore_screen")

        // 3. Library hub
        libraryTab.tap()
        sleep(1)
        capture("03_library_hub")

        // 4. Detached Search tab -> search & play track with Radio queue
        searchTab.tap()
        sleep(1)
        let query = ProcessInfo.processInfo.environment["RECHORD_SMOKE_QUERY"] ?? "Stars Align"
        let searchField = app.textFields["search_text_field"].firstMatch
        XCTAssertTrue(searchField.waitForExistence(timeout: 5), "Search field should exist")
        searchField.tap()
        searchField.typeText(query + "\n")
        sleep(5)
        capture("04_search_results")

        let firstResult = app.buttons["search_result_row"].firstMatch
        guard firstResult.waitForExistence(timeout: 6) && firstResult.isHittable else {
            XCTFail("Expected at least one search result row to start playback")
            return
        }
        firstResult.tap()
        // Wait for stream + radio up-next queue to populate
        sleep(6)
        capture("05_playback_mini_player")

        // 5. Queue opened from Mini-Player
        let miniQueue = app.buttons["mini_player_queue"].firstMatch
        if miniQueue.waitForExistence(timeout: 5) && miniQueue.isHittable {
            miniQueue.tap()
            sleep(2)
            capture("06_queue_from_mini_player")

            // 6. Queue Select Mode
            let selectToggle = app.buttons["queue_select_toggle"].firstMatch
            if selectToggle.waitForExistence(timeout: 3) && selectToggle.isHittable {
                selectToggle.tap()
                sleep(1)
                capture("07_queue_select_mode")
                // Exit select mode
                selectToggle.tap()
                sleep(1)
            }

            // 7. Queue Swipe-Left Remove + Undo Toast
            let firstQueueRow = app.otherElements["queue_row_0"].firstMatch
            let rowToSwipe = firstQueueRow.exists ? firstQueueRow : app.buttons["queue_row_0"].firstMatch
            if rowToSwipe.exists {
                let startCoord = rowToSwipe.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.5))
                let endCoord = rowToSwipe.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.5))
                startCoord.press(forDuration: 0.05, thenDragTo: endCoord)
                sleep(1)
            } else {
                // Fallback horizontal swipe across the upper queue list area
                let startCoord = app.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.36))
                let endCoord = app.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.36))
                startCoord.press(forDuration: 0.05, thenDragTo: endCoord)
                sleep(1)
            }
            capture("08_queue_swipe_undo_toast")

            // Tap Undo if visible to restore queue cleanly
            let undoButton = app.buttons["queue_undo_button"].firstMatch
            if undoButton.waitForExistence(timeout: 2) && undoButton.isHittable {
                undoButton.tap()
                sleep(1)
            }

            // Close Queue back to Now Playing
            let closeQueue = app.buttons["queue_close_button"].firstMatch
            if closeQueue.exists && closeQueue.isHittable {
                closeQueue.tap()
                sleep(1)
            } else {
                dismissPresentedSheet()
            }
        }

        // 8. Now Playing Portrait (Playing + Paused)
        let originHeader = app.buttons["now_playing_origin_header"].firstMatch
        if !originHeader.exists {
            let miniPlayer = app.buttons["mini_player_open"].firstMatch
            if miniPlayer.waitForExistence(timeout: 5) && miniPlayer.isHittable {
                miniPlayer.tap()
                sleep(2)
            }
        }
        capture("09_now_playing_portrait_playing")

        let playPauseButton = app.buttons["now_playing_play_pause"].firstMatch
        if playPauseButton.waitForExistence(timeout: 4) && playPauseButton.isHittable {
            playPauseButton.tap()
            sleep(1)
            capture("10_now_playing_portrait_paused")
        }

        // 9. Queue opened from Now Playing
        let npQueueButton = app.buttons["now_playing_queue_button"].firstMatch
        if npQueueButton.waitForExistence(timeout: 4) && npQueueButton.isHittable {
            npQueueButton.tap()
            sleep(2)
            capture("11_queue_from_now_playing")

            let closeQueue = app.buttons["queue_close_button"].firstMatch
            if closeQueue.exists && closeQueue.isHittable {
                closeQueue.tap()
                sleep(1)
            }
        }

        // 10. Expanded Lyrics opened from Now Playing
        let lyricsTrigger = app.buttons["now_playing_lyric_strip"].firstMatch.isHittable
            ? app.buttons["now_playing_lyric_strip"].firstMatch
            : app.buttons["now_playing_lyrics_button"].firstMatch
        if lyricsTrigger.waitForExistence(timeout: 4) && lyricsTrigger.isHittable {
            lyricsTrigger.tap()
            sleep(3)
            capture("12_expanded_lyrics_from_now_playing")

            let closeLyrics = app.buttons["Close Lyrics"].firstMatch
            if closeLyrics.exists && closeLyrics.isHittable {
                closeLyrics.tap()
                sleep(1)
            }
        }

        // 11. Now Playing Landscape (using XCUIDevice orientation)
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        capture("13_now_playing_landscape")
        XCUIDevice.shared.orientation = .portrait
        sleep(2)

        // Dismiss Now Playing to switch themes in Settings
        dismissPresentedSheet()

        // 12. Now Playing in True Black theme
        selectThemeMode("True Black")
        let miniPlayerTrueBlack = app.buttons["mini_player_open"].firstMatch
        if miniPlayerTrueBlack.waitForExistence(timeout: 5) && miniPlayerTrueBlack.isHittable {
            miniPlayerTrueBlack.tap()
            sleep(2)
            capture("14_now_playing_true_black")
            dismissPresentedSheet()
        }

        // 13. Now Playing in Light theme
        selectThemeMode("Light")
        let miniPlayerLight = app.buttons["mini_player_open"].firstMatch
        if miniPlayerLight.waitForExistence(timeout: 5) && miniPlayerLight.isHittable {
            miniPlayerLight.tap()
            sleep(2)
            capture("15_now_playing_light")
            dismissPresentedSheet()
        }

        // Restore Dark theme & capture Diagnostics Log
        selectThemeMode("Dark")
        let settingsButton = app.buttons["button_settings"].firstMatch
        if settingsButton.waitForExistence(timeout: 5) {
            settingsButton.tap()
            sleep(1)
            app.swipeUp()
            sleep(1)
            capture("16_diagnostics_log")
            dismissPresentedSheet()
        }
    }
}
