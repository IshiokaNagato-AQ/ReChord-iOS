// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation
import XCTest
@testable import ReChord

final class OnlineStreamResourceLoaderTests: XCTestCase {

    private func makeStream(urlString: String = "https://rr1---sn.googlevideo.com/videoplayback?clen=2048") -> ResolvedAudioStream {
        ResolvedAudioStream(
            url: URL(string: urlString)!,
            headers: ["User-Agent": "TestAgent"],
            mimeType: "audio/mp4; codecs=\"mp4a.40.2\"",
            bitrateKbps: 128,
            sampleRateHz: 44_100,
            clientName: "VISIONOS",
            isHLS: false,
            durationSeconds: 180
        )
    }

    // MARK: - B1.1 (BUG-01): Concurrent invalidate() thread safety

    func testConcurrentInvalidateIsThreadSafe() async {
        let loader = OnlineStreamResourceLoader(stream: makeStream())
        _ = loader.makeAsset()

        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<24 {
                group.addTask {
                    loader.invalidate()
                }
            }
        }
        // Calling invalidate again after concurrent teardown must remain a safe no-op.
        loader.invalidate()
    }

    // MARK: - BUG-08 & B1.5: Range math, clamping & EOF edge cases

    func testComputeByteRangeUsesRequestedOffsetPlusLengthNotCurrentOffset() {
        // AVPlayer resumed mid-request (currentOffset=500, requestedOffset=100, requestedLength=1000)
        // True end is 100 + 1000 - 1 = 1099 (NOT 500 + 1000 - 1 = 1499).
        let r = OnlineStreamResourceLoader.computeByteRange(
            requestedOffset: 100,
            currentOffset: 500,
            requestedLength: 1000,
            requestsAllDataToEndOfResource: false,
            knownContentLength: 5000
        )
        XCTAssertEqual(r.startOffset, 500)
        XCTAssertEqual(r.targetEnd, 1099)
        XCTAssertFalse(r.finishImmediately)
    }

    func testComputeByteRangeFinishesImmediatelyOnZeroLengthOrPastEOF() {
        let zeroLen = OnlineStreamResourceLoader.computeByteRange(
            requestedOffset: 0,
            currentOffset: 0,
            requestedLength: 0,
            requestsAllDataToEndOfResource: false,
            knownContentLength: 2048
        )
        XCTAssertTrue(zeroLen.finishImmediately)

        let pastEOF = OnlineStreamResourceLoader.computeByteRange(
            requestedOffset: 2048,
            currentOffset: 2048,
            requestedLength: 512,
            requestsAllDataToEndOfResource: true,
            knownContentLength: 2048
        )
        XCTAssertTrue(pastEOF.finishImmediately)
    }

    func testClampedPayloadNeverExceedsTargetEnd() {
        let data = Data([0, 1, 2, 3, 4, 5, 6, 7])
        let clamped = OnlineStreamResourceLoader.clampedPayload(data, nextOffset: 100, targetEnd: 103)
        XCTAssertEqual(clamped, Data([0, 1, 2, 3]))

        let empty = OnlineStreamResourceLoader.clampedPayload(data, nextOffset: 104, targetEnd: 103)
        XCTAssertTrue(empty.isEmpty)
    }

    // MARK: - B2: Retryable mid-song failure detection

    func testMidSongRetryableFailureClassifier() {
        XCTAssertTrue(OnlineStreamResourceLoader.isRetryableMidSongFailure(statusCode: 403, error: nil))
        XCTAssertFalse(OnlineStreamResourceLoader.isRetryableMidSongFailure(statusCode: 404, error: nil))
        XCTAssertFalse(OnlineStreamResourceLoader.isRetryableMidSongFailure(statusCode: 416, error: nil))
        XCTAssertTrue(
            OnlineStreamResourceLoader.isRetryableMidSongFailure(
                statusCode: nil,
                error: NSError(domain: NSURLErrorDomain, code: NSURLErrorNetworkConnectionLost)
            )
        )
        XCTAssertTrue(
            OnlineStreamResourceLoader.isRetryableMidSongFailure(
                statusCode: nil,
                error: NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)
            )
        )
        XCTAssertFalse(
            OnlineStreamResourceLoader.isRetryableMidSongFailure(
                statusCode: nil,
                error: NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)
            )
        )
        XCTAssertEqual(OnlineStreamResourceLoader.maxReResolveAttempts, 2)
    }
}
