// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import AVFAudio
import Foundation
import XCTest
@testable import ReChord

final class GaplessBoundaryTests: XCTestCase {

    // MARK: - MP3 LAME Encoder Delay + Decoder Delay + Trailing Padding

    func testMP3EncoderDelayAndPaddingTrimEliminatesBoundaryGapAndClick() {
        let sampleRate = 44_100.0
        let trackFrames = 4_410 // 100 ms per track
        let lameDelay = 576
        let mp3LeadingTotal = lameDelay + Int(GaplessTrimPlan.mp3DecoderDelayFrames) // 1105 frames
        let lamePadding = 1128

        // Generate one continuous 440 Hz stereo sine wave split seamlessly into Track A and Track B.
        let (cleanA, cleanB) = makePhaseContinuousTracks(
            sampleRate: sampleRate,
            frequencyHz: 440.0,
            framesA: trackFrames,
            framesB: trackFrames
        )

        // Wrap both tracks with realistic silent MP3 leading delay and trailing padding frames.
        let paddedA = wrapWithSilence(cleanA, leadingZeros: mp3LeadingTotal, trailingZeros: lamePadding)
        let paddedB = wrapWithSilence(cleanB, leadingZeros: mp3LeadingTotal, trailingZeros: lamePadding)

        let meta = GaplessMetadata(
            encoderDelayFrames: lameDelay,
            encoderPaddingFrames: lamePadding,
            originalSampleCount: Int64(trackFrames)
        )

        let planA = GaplessTrimPlan.compute(
            format: .mp3,
            totalDecodedFrames: Int64(paddedA.frameCount),
            metadata: meta,
            containerPacketTableTrimmed: false
        )
        let planB = GaplessTrimPlan.compute(
            format: .mp3,
            totalDecodedFrames: Int64(paddedB.frameCount),
            metadata: meta,
            containerPacketTableTrimmed: false
        )

        XCTAssertEqual(planA.leadingFramesToSkip, Int64(mp3LeadingTotal))
        XCTAssertEqual(planA.playableFrameCount, Int64(trackFrames))
        XCTAssertEqual(planA.trailingFramesTrimmed, Int64(lamePadding))

        // 1. Trimmed stitch MUST have zero silent gap and zero click/discontinuity at the boundary.
        let (stitched, boundaries) = GaplessPCMStitcher.stitch(segments: [
            (paddedA, planA),
            (paddedB, planB),
        ])
        XCTAssertEqual(stitched.frameCount, trackFrames * 2)
        XCTAssertEqual(boundaries, [trackFrames])

        let report = GaplessPCMStitcher.analyzeBoundary(in: stitched, at: boundaries[0])
        XCTAssertEqual(report.silentZeroRunAtBoundary, 0, "Expected zero silent gap frames at MP3 track boundary")
        XCTAssertLessThanOrEqual(
            report.maxBoundaryStep,
            report.maxNeighborStep * 1.05,
            "Unexpected click/discontinuity at MP3 boundary: step=\(report.maxBoundaryStep), neighbor=\(report.maxNeighborStep)"
        )

        // 2. Negative control: untrimmed MP3 stitch MUST fail continuity with a massive silent gap.
        let untrimmedPlan = GaplessTrimPlan(
            leadingFramesToSkip: 0,
            playableFrameCount: Int64(paddedA.frameCount),
            trailingFramesTrimmed: 0,
            sourceAlreadyTrimmedByContainer: false
        )
        let (untrimmedStitched, untrimmedBounds) = GaplessPCMStitcher.stitch(segments: [
            (paddedA, untrimmedPlan),
            (paddedB, untrimmedPlan),
        ])
        let badReport = GaplessPCMStitcher.analyzeBoundary(in: untrimmedStitched, at: untrimmedBounds[0])
        XCTAssertEqual(badReport.silentZeroRunAtBoundary, lamePadding + mp3LeadingTotal)
    }

    // MARK: - AAC iTunSMPB Encoder Delay & Padding

    func testAACEncoderDelayAndPaddingTrimEliminatesBoundaryGapAndClick() {
        let sampleRate = 48_000.0
        let trackFrames = 4_800
        let aacDelay = 2112
        let aacPadding = 448

        let (cleanA, cleanB) = makePhaseContinuousTracks(
            sampleRate: sampleRate,
            frequencyHz: 330.0,
            framesA: trackFrames,
            framesB: trackFrames
        )

        let paddedA = wrapWithSilence(cleanA, leadingZeros: aacDelay, trailingZeros: aacPadding)
        let paddedB = wrapWithSilence(cleanB, leadingZeros: aacDelay, trailingZeros: aacPadding)

        let meta = GaplessMetadata(
            encoderDelayFrames: aacDelay,
            encoderPaddingFrames: aacPadding,
            originalSampleCount: Int64(trackFrames)
        )

        let planA = GaplessTrimPlan.compute(
            format: .m4a,
            totalDecodedFrames: Int64(paddedA.frameCount),
            metadata: meta,
            containerPacketTableTrimmed: false
        )
        let planB = GaplessTrimPlan.compute(
            format: .m4a,
            totalDecodedFrames: Int64(paddedB.frameCount),
            metadata: meta,
            containerPacketTableTrimmed: false
        )

        XCTAssertEqual(planA.leadingFramesToSkip, Int64(aacDelay))
        XCTAssertEqual(planA.playableFrameCount, Int64(trackFrames))
        XCTAssertEqual(planA.trailingFramesTrimmed, Int64(aacPadding))

        let (stitched, boundaries) = GaplessPCMStitcher.stitch(segments: [
            (paddedA, planA),
            (paddedB, planB),
        ])
        let report = GaplessPCMStitcher.analyzeBoundary(in: stitched, at: boundaries[0])
        XCTAssertEqual(report.silentZeroRunAtBoundary, 0, "Expected zero silent gap frames at AAC track boundary")
        XCTAssertLessThanOrEqual(
            report.maxBoundaryStep,
            report.maxNeighborStep * 1.05,
            "Unexpected click/discontinuity at AAC boundary"
        )
    }

    func testContainerAlreadyTrimmedPreventsDoubleTrimming() {
        let meta = GaplessMetadata(encoderDelayFrames: 2112, encoderPaddingFrames: 448, originalSampleCount: 48_000)
        let plan = GaplessTrimPlan.compute(
            format: .m4a,
            totalDecodedFrames: 48_000,
            metadata: meta,
            containerPacketTableTrimmed: true
        )
        XCTAssertEqual(plan.leadingFramesToSkip, 0)
        XCTAssertEqual(plan.trailingFramesTrimmed, 0)
        XCTAssertEqual(plan.playableFrameCount, 48_000)
        XCTAssertTrue(plan.sourceAlreadyTrimmedByContainer)
    }

    func testBoundaryAnalyzerDetectsStepClickWithoutSilence() {
        // Track A ends near +0.8, Track B abruptly jumps to -0.8 -> must flag a large step discontinuity!
        let leftA = [Float](repeating: 0.8, count: 64)
        let leftB = [Float](repeating: -0.8, count: 64)
        let stitched = StereoPCMBuffer(
            sampleRate: 44_100,
            left: leftA + leftB,
            right: leftA + leftB
        )
        let report = GaplessPCMStitcher.analyzeBoundary(in: stitched, at: 64)
        XCTAssertEqual(report.silentZeroRunAtBoundary, 0)
        XCTAssertEqual(report.maxBoundaryStep, 1.6, accuracy: 0.001)
        XCTAssertEqual(report.maxNeighborStep, 0.0, accuracy: 0.001)
    }

    // MARK: - On-Disk CoreAudioTrackDecoder Round-Trip Boundary Test

    func testCoreAudioDecoderGaplessBoundaryOnDisk() throws {
        let sampleRate = 48_000.0
        let framesPerTrack = 4_800
        let (cleanA, cleanB) = makePhaseContinuousTracks(
            sampleRate: sampleRate,
            frequencyHz: 440.0,
            framesA: framesPerTrack,
            framesB: framesPerTrack
        )

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let urlA = tmpDir.appendingPathComponent("trackA.wav")
        let urlB = tmpDir.appendingPathComponent("trackB.wav")
        try writeStereoPCMFile(cleanA, to: urlA)
        try writeStereoPCMFile(cleanB, to: urlB)

        let decoderA = try CoreAudioTrackDecoder(url: urlA, format: .wav, gapless: .none)
        let decoderB = try CoreAudioTrackDecoder(url: urlB, format: .wav, gapless: .none)

        let decodedA = try decoderA.decodeAllToStereoBuffer()
        let decodedB = try decoderB.decodeAllToStereoBuffer()

        let passthroughA = GaplessTrimPlan(leadingFramesToSkip: 0, playableFrameCount: Int64(decodedA.frameCount), trailingFramesTrimmed: 0, sourceAlreadyTrimmedByContainer: false)
        let passthroughB = GaplessTrimPlan(leadingFramesToSkip: 0, playableFrameCount: Int64(decodedB.frameCount), trailingFramesTrimmed: 0, sourceAlreadyTrimmedByContainer: false)

        let (stitched, boundaries) = GaplessPCMStitcher.stitch(segments: [
            (decodedA, passthroughA),
            (decodedB, passthroughB),
        ])

        XCTAssertEqual(stitched.frameCount, framesPerTrack * 2)
        let report = GaplessPCMStitcher.analyzeBoundary(in: stitched, at: boundaries[0])
        XCTAssertEqual(report.silentZeroRunAtBoundary, 0)
        XCTAssertLessThanOrEqual(report.maxBoundaryStep, report.maxNeighborStep * 1.05)
    }

    // MARK: - Signal Helpers

    private func makePhaseContinuousTracks(
        sampleRate: Double,
        frequencyHz: Double,
        framesA: Int,
        framesB: Int
    ) -> (StereoPCMBuffer, StereoPCMBuffer) {
        let total = framesA + framesB
        var left = [Float](repeating: 0, count: total)
        var right = [Float](repeating: 0, count: total)
        let omega = 2.0 * Double.pi * frequencyHz / sampleRate
        // Offset initial phase slightly so sample at boundary isn't accidentally near zero.
        let phaseOffset = 0.73
        for i in 0..<total {
            let phase = omega * Double(i) + phaseOffset
            left[i] = Float(0.6 * sin(phase))
            right[i] = Float(0.6 * cos(phase))
        }
        return (
            StereoPCMBuffer(sampleRate: sampleRate, left: Array(left[0..<framesA]), right: Array(right[0..<framesA])),
            StereoPCMBuffer(sampleRate: sampleRate, left: Array(left[framesA..<total]), right: Array(right[framesA..<total]))
        )
    }

    private func wrapWithSilence(_ buffer: StereoPCMBuffer, leadingZeros: Int, trailingZeros: Int) -> StereoPCMBuffer {
        let lead = [Float](repeating: 0, count: leadingZeros)
        let trail = [Float](repeating: 0, count: trailingZeros)
        return StereoPCMBuffer(
            sampleRate: buffer.sampleRate,
            left: lead + buffer.left + trail,
            right: lead + buffer.right + trail
        )
    }

    private func writeStereoPCMFile(_ pcm: StereoPCMBuffer, to url: URL) throws {
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: pcm.sampleRate,
            channels: 2,
            interleaved: false
        ),
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(pcm.frameCount)),
        let channels = buffer.floatChannelData
        else {
            XCTFail("Failed to allocate AVAudioPCMBuffer")
            return
        }
        buffer.frameLength = AVAudioFrameCount(pcm.frameCount)
        pcm.left.withUnsafeBufferPointer { src in
            channels[0].update(from: src.baseAddress!, count: pcm.frameCount)
        }
        pcm.right.withUnsafeBufferPointer { src in
            channels[1].update(from: src.baseAddress!, count: pcm.frameCount)
        }
        let file = try AVAudioFile(
            forWriting: url,
            settings: format.settings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
        try file.write(from: buffer)
    }
}
