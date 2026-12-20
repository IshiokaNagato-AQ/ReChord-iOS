// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import SwiftUI
import XCTest
@testable import ReChord

final class ReChordThemeTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "com.rechord.tests.theme.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() {
        if let suiteName {
            defaults?.removePersistentDomain(forName: suiteName)
        }
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    func testColorTokensResolveForDarkAmoledLightAndSystem() {
        let dark = ReChordColorTokens.resolved(for: .dark, systemColorScheme: .light)
        XCTAssertTrue(dark.isDark)
        XCTAssertEqual(dark.backgroundHex, 0x000000)
        XCTAssertEqual(dark.surfaceHex, 0x0D0D0F)
        XCTAssertEqual(dark.surfaceContainerHex, 0x141416)
        XCTAssertEqual(dark.primaryHex, 0xFFFFFF)

        let amoled = ReChordColorTokens.resolved(for: .amoled, systemColorScheme: .light)
        XCTAssertTrue(amoled.isDark)
        XCTAssertEqual(amoled.backgroundHex, 0x000000)
        XCTAssertEqual(amoled.surfaceHex, 0x000000)
        XCTAssertEqual(amoled.surfaceContainerHex, 0x000000)

        let light = ReChordColorTokens.resolved(for: .light, systemColorScheme: .dark)
        XCTAssertFalse(light.isDark)
        XCTAssertEqual(light.backgroundHex, 0xFFFFFF)
        XCTAssertEqual(light.surfaceHex, 0xF7F7F9)
        XCTAssertEqual(light.primaryHex, 0x000000)

        let systemLight = ReChordColorTokens.resolved(for: .system, systemColorScheme: .light)
        XCTAssertEqual(systemLight, .light)

        let systemDark = ReChordColorTokens.resolved(for: .system, systemColorScheme: .dark)
        XCTAssertEqual(systemDark, .dark)
    }

    func testAppearanceSettingsPersistsThemeAndPerformanceToggles() {
        let settings = AppearanceSettings(defaults: defaults)
        XCTAssertEqual(settings.themeMode, .dark)
        XCTAssertFalse(settings.reduceAnimation)
        XCTAssertFalse(settings.reduceBlur)

        settings.themeMode = .amoled
        settings.reduceAnimation = true
        settings.reduceBlur = true

        let reloaded = AppearanceSettings(defaults: defaults)
        XCTAssertEqual(reloaded.themeMode, .amoled)
        XCTAssertTrue(reloaded.reduceAnimation)
        XCTAssertTrue(reloaded.reduceBlur)
    }

    func testEffectiveReduceAnimationHonorsInAppAndSystemSettings() {
        let settings = AppearanceSettings(defaults: defaults)
        XCTAssertFalse(settings.effectiveReduceAnimation(systemReduceMotion: false))
        XCTAssertTrue(settings.effectiveReduceAnimation(systemReduceMotion: true))

        settings.reduceAnimation = true
        XCTAssertTrue(settings.effectiveReduceAnimation(systemReduceMotion: false))
        XCTAssertTrue(settings.effectiveReduceAnimation(systemReduceMotion: true))
    }

    func testSquirclePillShapeGeneratesBoundedPath() {
        let shape = SquirclePillShape()
        XCTAssertTrue(shape.path(in: .zero).isEmpty)

        let rect = CGRect(x: 0, y: 0, width: 200, height: 44)
        let path = shape.path(in: rect)
        XCTAssertFalse(path.isEmpty)
        let bounds = path.boundingRect
        XCTAssertGreaterThan(bounds.width, 195)
        XCTAssertGreaterThan(bounds.height, 40)
        XCTAssertLessThanOrEqual(bounds.maxX, rect.maxX + 0.5)
        XCTAssertLessThanOrEqual(bounds.maxY, rect.maxY + 0.5)
    }
}
