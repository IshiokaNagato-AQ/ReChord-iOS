// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import AudioToolbox
import AVFAudio
import Foundation

/// Exact leading/trailing frame trim window for gapless playback of MP3 and AAC streams.
public struct GaplessTrimPlan: Equatable, Sendable {
    public let leadingFramesToSkip: Int64
    public let playableFrameCount: Int64
    public let trailingFramesTrimmed: Int64
    public let sourceAlreadyTrimmedByContainer: Bool

    public init(
        leadingFramesToSkip: Int64,
        playableFrameCount: Int64,
        trailingFramesTrimmed: Int64,
        sourceAlreadyTrimmedByContainer: Bool
    ) {
        self.leadingFramesToSkip = max(0, leadingFramesToSkip)
        self.playableFrameCount = max(0, playableFrameCount)
        self.trailingFramesTrimmed = max(0, trailingFramesTrimmed)
        self.sourceAlreadyTrimmedByContainer = sourceAlreadyTrimmedByContainer
    }

    /// Standard MPEG Layer III decoder synthesis delay added to LAME's encoder delay
    /// when decoding raw MP3 frames without container-level packet table trimming.
    public static let mp3DecoderDelayFrames: Int64 = 529

    /// Computes a safe trim plan for a decoded track of length `totalDecodedFrames`.
    ///
    /// When CoreAudio's `AudioFile` reports a populated `kAudioFilePropertyPacketTableInfo`
    /// (`containerPacketTableTrimmed == true`), `AVAudioFile` / `ExtAudioFile` has already
    /// removed priming and remainder frames, so we avoid double-trimming.
    public static func compute(
        format: AudioFileFormat,
        totalDecodedFrames: Int64,
        metadata: GaplessMetadata,
        containerPacketTableTrimmed: Bool
    ) -> GaplessTrimPlan {
        guard totalDecodedFrames > 0 else {
            return GaplessTrimPlan(
                leadingFramesToSkip: 0,
                playableFrameCount: 0,
                trailingFramesTrimmed: 0,
                sourceAlreadyTrimmedByContainer: containerPacketTableTrimmed
            )
        }

        // Lossless formats (FLAC, ALAC, WAV, AIFF) have no encoder priming delay.
        if format.isLossless || containerPacketTableTrimmed {
            return GaplessTrimPlan(
                leadingFramesToSkip: 0,
                playableFrameCount: totalDecodedFrames,
                trailingFramesTrimmed: 0,
                sourceAlreadyTrimmedByContainer: containerPacketTableTrimmed
            )
        }

        let rawDelay = Int64(metadata.encoderDelayFrames)
        let rawPadding = Int64(metadata.encoderPaddingFrames)

        // Only apply trimming when gapless delay/padding metadata is actually present.
        guard rawDelay > 0 || rawPadding > 0 || (metadata.originalSampleCount ?? 0) > 0 else {
            return GaplessTrimPlan(
                leadingFramesToSkip: 0,
                playableFrameCount: totalDecodedFrames,
                trailingFramesTrimmed: 0,
                sourceAlreadyTrimmedByContainer: false
            )
        }

        let leading: Int64
        if format == .mp3 && rawDelay > 0 {
            leading = rawDelay + mp3DecoderDelayFrames
        } else {
            leading = rawDelay
        }

        let clampedLeading = min(leading, totalDecodedFrames)
        let remainingAfterLeading = totalDecodedFrames - clampedLeading

        let playable: Int64
        if let exactOriginal = metadata.originalSampleCount, exactOriginal > 0 {
            playable = min(exactOriginal, remainingAfterLeading)
        } else {
            playable = max(0, remainingAfterLeading - rawPadding)
        }
        let trailing = max(0, remainingAfterLeading - playable)

        return GaplessTrimPlan(
            leadingFramesToSkip: clampedLeading,
            playableFrameCount: playable,
            trailingFramesTrimmed: trailing,
            sourceAlreadyTrimmedByContainer: false
        )
    }
}

/// Pure planar stereo PCM buffer used for deterministic gapless stitching and boundary tests.
public struct StereoPCMBuffer: Equatable, Sendable {
    public let sampleRate: Double
    public let left: [Float]
    public let right: [Float]

    public init(sampleRate: Double, left: [Float], right: [Float]) {
        self.sampleRate = sampleRate
        self.left = left
        self.right = right
    }

    public var frameCount: Int {
        min(left.count, right.count)
    }

    public func trimmed(using plan: GaplessTrimPlan) -> StereoPCMBuffer {
        let start = Int(min(plan.leadingFramesToSkip, Int64(frameCount)))
        let end = Int(min(plan.leadingFramesToSkip + plan.playableFrameCount, Int64(frameCount)))
        guard start < end else {
            return StereoPCMBuffer(sampleRate: sampleRate, left: [], right: [])
        }
        return StereoPCMBuffer(
            sampleRate: sampleRate,
            left: Array(left[start..<end]),
            right: Array(right[start..<end])
        )
    }
}

/// Metrics describing waveform continuity across the boundary between two stitched tracks.
public struct BoundaryContinuityReport: Equatable, Sendable {
    public let boundaryIndex: Int
    public let boundaryStepLeft: Float
    public let boundaryStepRight: Float
    public let maxNeighborStepLeft: Float
    public let maxNeighborStepRight: Float
    public let silentZeroRunAtBoundary: Int

    public var maxBoundaryStep: Float {
        max(boundaryStepLeft, boundaryStepRight)
    }

    public var maxNeighborStep: Float {
        max(maxNeighborStepLeft, maxNeighborStepRight)
    }
}

/// Deterministic gapless PCM stitcher and boundary analyzer (gap/click detector).
public enum GaplessPCMStitcher {
    /// Applies each track's `GaplessTrimPlan` and concatenates them back-to-back with zero gap.
    public static func stitch(
        segments: [(buffer: StereoPCMBuffer, plan: GaplessTrimPlan)]
    ) -> (stitched: StereoPCMBuffer, boundaryIndices: [Int]) {
        guard let first = segments.first else {
            return (StereoPCMBuffer(sampleRate: 44_100, left: [], right: []), [])
        }
        var outLeft: [Float] = []
        var outRight: [Float] = []
        var boundaries: [Int] = []

        for (index, item) in segments.enumerated() {
            let trimmed = item.buffer.trimmed(using: item.plan)
            if index > 0 {
                boundaries.append(outLeft.count)
            }
            outLeft.append(contentsOf: trimmed.left)
            outRight.append(contentsOf: trimmed.right)
        }

        return (
            StereoPCMBuffer(sampleRate: first.buffer.sampleRate, left: outLeft, right: outRight),
            boundaries
        )
    }

    /// Inspects a stitched stereo waveform at `boundaryIndex` (first sample of Track B)
    /// to detect silent gaps (near-zero runs) or audible clicks (step discontinuities).
    public static func analyzeBoundary(
        in buffer: StereoPCMBuffer,
        at boundaryIndex: Int,
        windowRadius: Int = 32,
        silenceThreshold: Float = 1e-5
    ) -> BoundaryContinuityReport {
        let n = buffer.frameCount
        guard boundaryIndex > 0, boundaryIndex < n else {
            return BoundaryContinuityReport(
                boundaryIndex: boundaryIndex,
                boundaryStepLeft: 0,
                boundaryStepRight: 0,
                maxNeighborStepLeft: 0,
                maxNeighborStepRight: 0,
                silentZeroRunAtBoundary: 0
            )
        }

        let stepL = abs(buffer.left[boundaryIndex] - buffer.left[boundaryIndex - 1])
        let stepR = abs(buffer.right[boundaryIndex] - buffer.right[boundaryIndex - 1])

        let lo = max(1, boundaryIndex - windowRadius)
        let hi = min(n - 1, boundaryIndex + windowRadius)
        var maxNeighborL: Float = 0
        var maxNeighborR: Float = 0
        for i in lo...hi where i != boundaryIndex {
            maxNeighborL = max(maxNeighborL, abs(buffer.left[i] - buffer.left[i - 1]))
            maxNeighborR = max(maxNeighborR, abs(buffer.right[i] - buffer.right[i - 1]))
        }

        // Count consecutive near-zero samples straddling the boundary.
        var zeroRun = 0
        var idx = boundaryIndex - 1
        while idx >= 0,
              abs(buffer.left[idx]) < silenceThreshold,
              abs(buffer.right[idx]) < silenceThreshold {
            zeroRun += 1
            idx -= 1
        }
        idx = boundaryIndex
        while idx < n,
              abs(buffer.left[idx]) < silenceThreshold,
              abs(buffer.right[idx]) < silenceThreshold {
            zeroRun += 1
            idx += 1
        }

        return BoundaryContinuityReport(
            boundaryIndex: boundaryIndex,
            boundaryStepLeft: stepL,
            boundaryStepRight: stepR,
            maxNeighborStepLeft: maxNeighborL,
            maxNeighborStepRight: maxNeighborR,
            silentZeroRunAtBoundary: zeroRun
        )
    }
}

/// Reads decoded stereo Float32 PCM chunks from an on-disk audio file while enforcing
/// exact MP3/AAC encoder delay and trailing padding trimming.
public final class CoreAudioTrackDecoder {
    public let url: URL
    public let sampleRate: Double
    public let trimPlan: GaplessTrimPlan
    public let processingFormat: AVAudioFormat

    private let audioFile: AVAudioFile
    private let securityScopedActive: Bool
    private var currentTrimmedFrame: Int64 = 0

    public var playableFrameCount: Int64 {
        trimPlan.playableFrameCount
    }

    public var durationSeconds: Double {
        guard sampleRate > 0 else { return 0 }
        return Double(playableFrameCount) / sampleRate
    }

    public init(url: URL, format: AudioFileFormat, gapless: GaplessMetadata) throws {
        let accessed = url.startAccessingSecurityScopedResource()
        do {
            let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
            let rate = file.processingFormat.sampleRate
            let containerTrimmed = Self.hasContainerPacketTableTrimming(url: url)
            let plan = GaplessTrimPlan.compute(
                format: format,
                totalDecodedFrames: file.length,
                metadata: gapless,
                containerPacketTableTrimmed: containerTrimmed
            )

            guard let stereoFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: rate,
                channels: 2,
                interleaved: false
            ) else {
                throw NSError(domain: "ReChord.Decoder", code: -1, userInfo: [
                    NSLocalizedDescriptionKey: "Unable to construct stereo Float32 format at \(rate) Hz."
                ])
            }

            self.url = url
            self.audioFile = file
            self.sampleRate = rate
            self.trimPlan = plan
            self.processingFormat = stereoFormat
            self.securityScopedActive = accessed

            if plan.leadingFramesToSkip > 0 {
                seek(toTrimmedFrame: 0)
            }
        } catch {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
            throw error
        }
    }

    deinit {
        if securityScopedActive {
            url.stopAccessingSecurityScopedResource()
        }
    }

    /// Seeks cleanly to a frame position in trimmed-track coordinates (`0 ..< playableFrameCount`).
    public func seek(toTrimmedFrame frame: Int64) {
        let clamped = max(0, min(frame, trimPlan.playableFrameCount))
        let targetRawFrame = trimPlan.leadingFramesToSkip + clamped
        audioFile.framePosition = min(targetRawFrame, audioFile.length)
        currentTrimmedFrame = clamped
    }

    /// Reads the next chunk of stereo Float32 PCM frames, returning `nil` at end-of-track.
    public func readNextChunk(maxFrames: AVAudioFrameCount = 16_384) throws -> AVAudioPCMBuffer? {
        let remaining = trimPlan.playableFrameCount - currentTrimmedFrame
        guard remaining > 0 else { return nil }

        let framesToRead = AVAudioFrameCount(min(Int64(maxFrames), remaining))
        guard let rawBuffer = AVAudioPCMBuffer(
            pcmFormat: audioFile.processingFormat,
            frameCapacity: framesToRead
        ) else {
            return nil
        }

        try audioFile.read(into: rawBuffer, frameCount: framesToRead)
        let actuallyRead = rawBuffer.frameLength
        guard actuallyRead > 0 else { return nil }
        currentTrimmedFrame += Int64(actuallyRead)

        // Up-mix mono or down-mix multichannel into clean non-interleaved stereo Float32.
        if rawBuffer.format.channelCount == 2 {
            return rawBuffer
        }

        guard let stereo = AVAudioPCMBuffer(pcmFormat: processingFormat, frameCapacity: actuallyRead),
              let srcData = rawBuffer.floatChannelData,
              let dstData = stereo.floatChannelData
        else {
            return nil
        }

        stereo.frameLength = actuallyRead
        let count = Int(actuallyRead)
        let channels = Int(rawBuffer.format.channelCount)
        if channels == 1 {
            dstData[0].update(from: srcData[0], count: count)
            dstData[1].update(from: srcData[0], count: count)
        } else if channels >= 6 {
            // Standard ITU-R BS.775 5.1/7.1 downmix (L, R, C, LFE, Ls, Rs[, Lrs, Rrs]) so vocals in center are preserved.
            let centerGain: Float = 0.70710678
            let surroundGain: Float = 0.70710678
            let norm: Float = 1.0 / (1.0 + centerGain + surroundGain)
            let hasBackSurrounds = channels >= 8
            for i in 0..<count {
                let c = srcData[2][i] * centerGain
                var l = srcData[0][i] + c + srcData[4][i] * surroundGain
                var r = srcData[1][i] + c + srcData[5][i] * surroundGain
                if hasBackSurrounds {
                    l += srcData[6][i] * surroundGain
                    r += srcData[7][i] * surroundGain
                }
                dstData[0][i] = max(-1.0, min(1.0, l * norm))
                dstData[1][i] = max(-1.0, min(1.0, r * norm))
            }
        } else {
            // Balanced stereo fold-down for 3/4/5-channel layouts (preserves center/surround channels).
            let scale = 1.0 / sqrt(Float(channels) / 2.0)
            for i in 0..<count {
                var l = srcData[0][i]
                var r = srcData[1][i]
                for ch in 2..<channels {
                    let s = srcData[ch][i] * 0.70710678
                    l += s
                    r += s
                }
                dstData[0][i] = max(-1.0, min(1.0, l * scale))
                dstData[1][i] = max(-1.0, min(1.0, r * scale))
            }
        }
        return stereo
    }

    /// Decodes the entire trimmed track into a `StereoPCMBuffer` (useful for unit tests and short clips).
    public func decodeAllToStereoBuffer() throws -> StereoPCMBuffer {
        seek(toTrimmedFrame: 0)
        var left: [Float] = []
        var right: [Float] = []
        left.reserveCapacity(Int(playableFrameCount))
        right.reserveCapacity(Int(playableFrameCount))

        while let chunk = try readNextChunk(maxFrames: 16_384) {
            let n = Int(chunk.frameLength)
            if let channels = chunk.floatChannelData {
                left.append(contentsOf: UnsafeBufferPointer(start: channels[0], count: n))
                right.append(contentsOf: UnsafeBufferPointer(start: channels[1], count: n))
            }
        }
        return StereoPCMBuffer(sampleRate: sampleRate, left: left, right: right)
    }

    /// Inspects `kAudioFilePropertyPacketTableInfo` via AudioToolbox to determine whether
    /// CoreAudio already trims encoder priming/remainder frames during `AVAudioFile` decoding.
    public static func hasContainerPacketTableTrimming(url: URL) -> Bool {
        var fileID: AudioFileID?
        let openStatus = AudioFileOpenURL(url as CFURL, .readPermission, 0, &fileID)
        guard openStatus == noErr, let audioFileID = fileID else { return false }
        defer { AudioFileClose(audioFileID) }

        var packetTable = AudioFilePacketTableInfo()
        var propSize = UInt32(MemoryLayout<AudioFilePacketTableInfo>.size)
        let propStatus = AudioFileGetProperty(
            audioFileID,
            kAudioFilePropertyPacketTableInfo,
            &propSize,
            &packetTable
        )
        guard propStatus == noErr else { return false }
        return packetTable.mNumberValidFrames > 0
            && (packetTable.mPrimingFrames > 0 || packetTable.mRemainderFrames > 0)
    }
}
