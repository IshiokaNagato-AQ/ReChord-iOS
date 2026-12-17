// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import AVFAudio
import XCTest
@testable import ReChord

final class AudioSessionSnapshotTests: XCTestCase {

    func testFormatSampleRateStandardRates() {
        XCTAssertEqual(AudioSessionSnapshot.formatSampleRateHz(44_100), "44.1 kHz")
        XCTAssertEqual(AudioSessionSnapshot.formatSampleRateHz(48_000), "48 kHz")
        XCTAssertEqual(AudioSessionSnapshot.formatSampleRateHz(88_200), "88.2 kHz")
        XCTAssertEqual(AudioSessionSnapshot.formatSampleRateHz(96_000), "96 kHz")
        XCTAssertEqual(AudioSessionSnapshot.formatSampleRateHz(176_400), "176.4 kHz")
        XCTAssertEqual(AudioSessionSnapshot.formatSampleRateHz(192_000), "192 kHz")
        XCTAssertEqual(AudioSessionSnapshot.formatSampleRateHz(384_000), "384 kHz")
    }

    func testFormatSampleRateInvalidValues() {
        XCTAssertEqual(AudioSessionSnapshot.formatSampleRateHz(0), "Unavailable")
        XCTAssertEqual(AudioSessionSnapshot.formatSampleRateHz(-48_000), "Unavailable")
        XCTAssertEqual(AudioSessionSnapshot.formatSampleRateHz(.nan), "Unavailable")
        XCTAssertEqual(AudioSessionSnapshot.formatSampleRateHz(.infinity), "Unavailable")
    }

    func testFormatChannels() {
        XCTAssertEqual(AudioSessionSnapshot.formatChannels(0), "Unavailable")
        XCTAssertEqual(AudioSessionSnapshot.formatChannels(-1), "Unavailable")
        XCTAssertEqual(AudioSessionSnapshot.formatChannels(1), "Mono (1 ch)")
        XCTAssertEqual(AudioSessionSnapshot.formatChannels(2), "Stereo (2 ch)")
        XCTAssertEqual(AudioSessionSnapshot.formatChannels(6), "6 ch")
    }

    func testRouteSummaryAndBufferDuration() {
        let snapshot = AudioSessionSnapshot(
            actualSampleRateHz: 96_000,
            outputChannels: 2,
            portName: "USB-C DAC",
            portTypeDescription: "USB Audio DAC",
            ioBufferDurationMs: 5.33
        )
        XCTAssertEqual(snapshot.formattedSampleRate, "96 kHz")
        XCTAssertEqual(snapshot.formattedChannels, "Stereo (2 ch)")
        XCTAssertEqual(snapshot.formattedBufferDuration, "5.3 ms")
        XCTAssertEqual(snapshot.routeSummary, "USB-C DAC (USB Audio DAC)")
    }

    func testRouteSummaryFallsBackWhenPortNameBlank() {
        let snapshot = AudioSessionSnapshot(
            actualSampleRateHz: 48_000,
            outputChannels: 2,
            portName: "   ",
            portTypeDescription: "Built-in Speaker",
            ioBufferDurationMs: 0
        )
        XCTAssertEqual(snapshot.routeSummary, "Built-in Speaker")
        XCTAssertEqual(snapshot.formattedBufferDuration, "Unavailable")
    }

    func testDescribePortTypes() {
        XCTAssertEqual(AudioSessionSnapshot.describePortType(.builtInSpeaker), "Built-in Speaker")
        XCTAssertEqual(AudioSessionSnapshot.describePortType(.usbAudio), "USB Audio DAC")
        XCTAssertEqual(AudioSessionSnapshot.describePortType(.bluetoothA2DP), "Bluetooth A2DP")
        XCTAssertEqual(AudioSessionSnapshot.describePortType(nil), "Unknown Route")
    }
}
