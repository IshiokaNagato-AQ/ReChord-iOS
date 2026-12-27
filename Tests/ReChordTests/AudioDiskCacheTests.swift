// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation
import XCTest
@testable import ReChord

final class AudioDiskCacheTests: XCTestCase {
    private final class TestClock: @unchecked Sendable {
        private let lock = NSLock()
        private var current: Date

        init(_ initial: Date) {
            self.current = initial
        }

        var now: Date {
            lock.lock()
            defer { lock.unlock() }
            return current
        }

        func advance(by seconds: TimeInterval) {
            lock.lock()
            current.addTimeInterval(seconds)
            lock.unlock()
        }
    }

    private var tempDir: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReChordAudioDiskCacheTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        suiteName = "rechord.tests.audiodiskcache.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        if let suiteName {
            defaults?.removePersistentDomain(forName: suiteName)
        }
        try super.tearDownWithError()
    }

    /// Builds a valid synthetic MP4/M4A payload with an ISO BMFF `ftyp` header at offset 0.
    private func makeValidMP4Payload(length: Int, fillByte: UInt8 = 0xAB) -> Data {
        precondition(length >= 16)
        var data = Data(repeating: fillByte, count: length)
        // 4-byte box size (0x00000018 = 24 bytes) + "ftyp" + "M4A " + version 0
        let header: [UInt8] = [
            0x00, 0x00, 0x00, 0x18,
            0x66, 0x74, 0x79, 0x70, // "ftyp"
            0x4D, 0x34, 0x41, 0x20, // "M4A "
            0x00, 0x00, 0x00, 0x00,
        ]
        data.replaceSubrange(0..<header.count, with: header)
        return data
    }

    private func makeMP4Metadata(mimeType: String = "audio/mp4; codecs=\"mp4a.40.2\"") -> AudioCacheStreamMetadata {
        AudioCacheStreamMetadata(
            mimeType: mimeType,
            bitrateKbps: 128,
            sampleRateHz: 44_100,
            durationSeconds: 180,
            clientName: "VISIONOS"
        )
    }

    // MARK: - 1. Range Merge

    func testCachedByteRangeMergesOverlappingAdjacentAndUnsortedRanges() throws {
        let r1 = try XCTUnwrap(CachedByteRange(start: 200, end: 300))
        let r2 = try XCTUnwrap(CachedByteRange(start: 0, end: 100))
        let r3 = try XCTUnwrap(CachedByteRange(start: 100, end: 200)) // adjacent to r2 and r1
        let r4 = try XCTUnwrap(CachedByteRange(start: 50, end: 150))  // overlapping
        let r5 = try XCTUnwrap(CachedByteRange(start: 400, end: 500)) // disjoint

        let merged = CachedByteRange.merge([r1, r2, r3, r4, r5])
        XCTAssertEqual(merged, [
            try XCTUnwrap(CachedByteRange(start: 0, end: 300)),
            try XCTUnwrap(CachedByteRange(start: 400, end: 500)),
        ])

        XCTAssertTrue(CachedByteRange.covers(merged, target: 0..<300))
        XCTAssertTrue(CachedByteRange.covers(merged, target: 50..<250))
        XCTAssertFalse(CachedByteRange.covers(merged, target: 250..<450))
        XCTAssertFalse(CachedByteRange.covers(merged, target: 300..<400))
        XCTAssertTrue(CachedByteRange.covers(merged, target: 400..<500))
    }

    // MARK: - 2. Partial vs Full Hit

    func testReadReturnsDataOnlyWhenRequestedRangeIsFullyCached() throws {
        let cache = AudioDiskCache(directory: tempDir, userDefaults: defaults)
        let payload = makeValidMP4Payload(length: 1024, fillByte: 0x33)
        let key = try XCTUnwrap(AudioDiskCache.makeKey(videoId: "vidA", itag: 140, totalLength: 1024))

        // Write first half [0, 512)
        let ok1 = cache.writeSync(
            key: key,
            videoId: "vidA",
            itag: 140,
            totalLength: 1024,
            range: 0..<512,
            data: payload.subdata(in: 0..<512),
            metadata: makeMP4Metadata()
        )
        XCTAssertTrue(ok1)

        // Full hit inside [0, 512)
        XCTAssertEqual(cache.readSync(key: key, range: 0..<512), payload.subdata(in: 0..<512))
        XCTAssertEqual(cache.readSync(key: key, range: 16..<256), payload.subdata(in: 16..<256))

        // Partial overlap across uncached gap -> MUST return nil
        XCTAssertNil(cache.readSync(key: key, range: 256..<768))
        XCTAssertNil(cache.readSync(key: key, range: 0..<1024))
        XCTAssertFalse(cache.entrySync(forKey: key)?.isFullyCached ?? true)
        XCTAssertNil(cache.latestFullyCachedEntrySync(videoId: "vidA"))

        // Write remaining half [512, 1024)
        let ok2 = cache.writeSync(
            key: key,
            videoId: "vidA",
            itag: 140,
            totalLength: 1024,
            range: 512..<1024,
            data: payload.subdata(in: 512..<1024),
            metadata: makeMP4Metadata()
        )
        XCTAssertTrue(ok2)

        // Merged into single [0, 1024) range -> full hit across entire file
        XCTAssertEqual(cache.entrySync(forKey: key)?.ranges.count, 1)
        XCTAssertTrue(cache.entrySync(forKey: key)?.isFullyCached ?? false)
        XCTAssertEqual(cache.readSync(key: key, range: 0..<1024), payload)
        XCTAssertEqual(cache.readSync(key: key, range: 256..<768), payload.subdata(in: 256..<768))
        XCTAssertEqual(cache.latestFullyCachedEntrySync(videoId: "vidA")?.key, key)
    }

    // MARK: - 3. Key Isolation Between Itags & Lengths

    func testKeyIsolationPreventsMixingDifferentItagsOrLengths() throws {
        let cache = AudioDiskCache(directory: tempDir, userDefaults: defaults)
        let payload140 = makeValidMP4Payload(length: 512, fillByte: 0x11)
        let payload141 = makeValidMP4Payload(length: 512, fillByte: 0x22)
        let payloadAltLen = makeValidMP4Payload(length: 768, fillByte: 0x44)

        let k140 = try XCTUnwrap(AudioDiskCache.makeKey(videoId: "sameVid", itag: 140, totalLength: 512))
        let k141 = try XCTUnwrap(AudioDiskCache.makeKey(videoId: "sameVid", itag: 141, totalLength: 512))
        let kAlt = try XCTUnwrap(AudioDiskCache.makeKey(videoId: "sameVid", itag: 140, totalLength: 768))

        XCTAssertEqual(k140, "v1_yt_sameVid_140_512")
        XCTAssertNotEqual(k140, k141)
        XCTAssertNotEqual(k140, kAlt)

        XCTAssertTrue(cache.writeSync(key: k140, videoId: "sameVid", itag: 140, totalLength: 512, range: 0..<512, data: payload140, metadata: makeMP4Metadata()))
        XCTAssertTrue(cache.writeSync(key: k141, videoId: "sameVid", itag: 141, totalLength: 512, range: 0..<512, data: payload141, metadata: makeMP4Metadata()))
        XCTAssertTrue(cache.writeSync(key: kAlt, videoId: "sameVid", itag: 140, totalLength: 768, range: 0..<768, data: payloadAltLen, metadata: makeMP4Metadata()))

        // Mismatched key/itag write must be rejected
        XCTAssertFalse(cache.writeSync(key: k140, videoId: "sameVid", itag: 141, totalLength: 512, range: 0..<512, data: payload141, metadata: makeMP4Metadata()))

        // Each entry keeps its exact isolated bytes
        XCTAssertEqual(cache.readSync(key: k140, range: 0..<512), payload140)
        XCTAssertEqual(cache.readSync(key: k141, range: 0..<512), payload141)
        XCTAssertEqual(cache.readSync(key: kAlt, range: 0..<768), payloadAltLen)
        XCTAssertEqual(cache.usageReportSync().entryCount, 3)
    }

    // MARK: - 4. LRU Eviction Order & Active-Playback Protection

    func testLRUEvictionEvictsOldestFirstAndProtectsPinnedEntry() throws {
        let clock = TestClock(Date(timeIntervalSince1970: 1_000))
        let cache = AudioDiskCache(directory: tempDir, userDefaults: defaults, now: { clock.now })
        cache.setCapBytesOverrideForTesting(1024) // fits 2 entries of 512 bytes

        let kA = try XCTUnwrap(AudioDiskCache.makeKey(videoId: "vidA", itag: 140, totalLength: 512))
        let kB = try XCTUnwrap(AudioDiskCache.makeKey(videoId: "vidB", itag: 140, totalLength: 512))
        let kC = try XCTUnwrap(AudioDiskCache.makeKey(videoId: "vidC", itag: 140, totalLength: 512))
        let kD = try XCTUnwrap(AudioDiskCache.makeKey(videoId: "vidD", itag: 140, totalLength: 512))

        XCTAssertTrue(cache.writeSync(key: kA, videoId: "vidA", itag: 140, totalLength: 512, range: 0..<512, data: makeValidMP4Payload(length: 512, fillByte: 0x0A), metadata: makeMP4Metadata()))
        clock.advance(by: 10)
        XCTAssertTrue(cache.writeSync(key: kB, videoId: "vidB", itag: 140, totalLength: 512, range: 0..<512, data: makeValidMP4Payload(length: 512, fillByte: 0x0B), metadata: makeMP4Metadata()))

        // Touch A so B becomes the oldest
        clock.advance(by: 10)
        XCTAssertNotNil(cache.readSync(key: kA, range: 0..<64))

        // Writing C must evict B (oldest), keeping A and C
        clock.advance(by: 10)
        XCTAssertTrue(cache.writeSync(key: kC, videoId: "vidC", itag: 140, totalLength: 512, range: 0..<512, data: makeValidMP4Payload(length: 512, fillByte: 0x0C), metadata: makeMP4Metadata()))
        XCTAssertNil(cache.entrySync(forKey: kB))
        XCTAssertNotNil(cache.entrySync(forKey: kA))
        XCTAssertNotNil(cache.entrySync(forKey: kC))

        // Pin A (now oldest) as currently playing -> writing D must skip A and evict C instead!
        cache.pinActiveKeySync(kA)
        clock.advance(by: 10)
        XCTAssertTrue(cache.writeSync(key: kD, videoId: "vidD", itag: 140, totalLength: 512, range: 0..<512, data: makeValidMP4Payload(length: 512, fillByte: 0x0D), metadata: makeMP4Metadata()))

        XCTAssertNotNil(cache.entrySync(forKey: kA), "Pinned currently-playing entry must never be evicted")
        XCTAssertNil(cache.entrySync(forKey: kC), "Unpinned C should be evicted instead of pinned A")
        XCTAssertNotNil(cache.entrySync(forKey: kD))

        cache.unpinActiveKeySync(kA)
    }

    // MARK: - 5. Cap Changes & UserDefaults Persistence

    func testCapChangesTriggerEvictionAndRespectOffAndUnlimitedModes() throws {
        let clock = TestClock(Date(timeIntervalSince1970: 2_000))
        let cache = AudioDiskCache(directory: tempDir, userDefaults: defaults, now: { clock.now })

        // Default cap is 1024 MB
        XCTAssertEqual(cache.capMB, AudioDiskCache.defaultCapMB)

        let k1 = try XCTUnwrap(AudioDiskCache.makeKey(videoId: "cap1", itag: 140, totalLength: 512))
        let k2 = try XCTUnwrap(AudioDiskCache.makeKey(videoId: "cap2", itag: 140, totalLength: 512))
        XCTAssertTrue(cache.writeSync(key: k1, videoId: "cap1", itag: 140, totalLength: 512, range: 0..<512, data: makeValidMP4Payload(length: 512), metadata: makeMP4Metadata()))
        clock.advance(by: 5)
        XCTAssertTrue(cache.writeSync(key: k2, videoId: "cap2", itag: 140, totalLength: 512, range: 0..<512, data: makeValidMP4Payload(length: 512), metadata: makeMP4Metadata()))
        XCTAssertEqual(cache.usageReportSync().totalBytes, 1024)

        // Shrink cap to 512 bytes -> immediately evicts oldest (k1)
        cache.setCapBytesOverrideForTesting(512)
        XCTAssertNil(cache.entrySync(forKey: k1))
        XCTAssertNotNil(cache.entrySync(forKey: k2))
        XCTAssertEqual(cache.usageReportSync().totalBytes, 512)

        // Unlimited (-1) stores cap in UserDefaults and sets capBytes to nil
        cache.setCapBytesOverrideForTesting(nil)
        cache.setCapMBSync(AudioDiskCache.unlimitedCapMB)
        XCTAssertEqual(cache.capMB, -1)
        XCTAssertNil(cache.usageReportSync().capBytes)

        // Cap 0 (off) evicts all unpinned entries and rejects new writes
        cache.setCapMBSync(0)
        XCTAssertEqual(cache.capMB, 0)
        XCTAssertEqual(cache.usageReportSync().entryCount, 0)
        XCTAssertFalse(cache.writeSync(key: k1, videoId: "cap1", itag: 140, totalLength: 512, range: 0..<512, data: makeValidMP4Payload(length: 512), metadata: makeMP4Metadata()))

        // Re-enable at 256 MB and verify persistence in UserDefaults
        cache.setCapMBSync(256)
        XCTAssertEqual(defaults.integer(forKey: AudioDiskCache.capUserDefaultsKey), 256)
        XCTAssertEqual(cache.usageReportSync().capBytes, 256 * 1024 * 1024)
    }

    // MARK: - 6. Header Validation & Corruption Recovery

    func testBadHeaderRejectedAndOnDiskCorruptionDeletesEntry() throws {
        let cache = AudioDiskCache(directory: tempDir, userDefaults: defaults)
        let badKey = try XCTUnwrap(AudioDiskCache.makeKey(videoId: "badHtml", itag: 140, totalLength: 128))
        let htmlError = Data("<html>403 Forbidden</html>".utf8) + Data(repeating: 0x20, count: 102)

        // Writing non-ftyp data at offset 0 for audio/mp4 must fail and leave no files
        XCTAssertFalse(cache.writeSync(key: badKey, videoId: "badHtml", itag: 140, totalLength: 128, range: 0..<128, data: htmlError, metadata: makeMP4Metadata()))
        XCTAssertNil(cache.entrySync(forKey: badKey))
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("\(badKey).bin").path))

        // Write valid MP4 entry, then corrupt its magic bytes on disk
        let goodKey = try XCTUnwrap(AudioDiskCache.makeKey(videoId: "corruptMe", itag: 140, totalLength: 256))
        XCTAssertTrue(cache.writeSync(key: goodKey, videoId: "corruptMe", itag: 140, totalLength: 256, range: 0..<256, data: makeValidMP4Payload(length: 256), metadata: makeMP4Metadata()))

        let binFile = tempDir.appendingPathComponent("\(goodKey).bin")
        let handle = try FileHandle(forWritingTo: binFile)
        try handle.seek(toOffset: 4)
        try handle.write(contentsOf: Data("XXXX".utf8))
        try handle.close()

        // Any read (even at a non-zero offset) must detect header corruption, delete entry, and return nil
        XCTAssertNil(cache.readSync(key: goodKey, range: 64..<128))
        XCTAssertNil(cache.entrySync(forKey: goodKey))
        XCTAssertFalse(FileManager.default.fileExists(atPath: binFile.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("\(goodKey).json").path))
    }

    // MARK: - 7. Kill-Mid-Write Crash Recovery

    func testCrashRecoveryDropsHalfWrittenRangesTempFilesAndOrphans() throws {
        let keyA = try XCTUnwrap(AudioDiskCache.makeKey(videoId: "crashA", itag: 140, totalLength: 1024))
        let keyB = try XCTUnwrap(AudioDiskCache.makeKey(videoId: "crashB", itag: 140, totalLength: 1024))
        let payload = makeValidMP4Payload(length: 1024, fillByte: 0x77)

        // Session 1: commit [0, 512) for crashA and [0, 1024) for crashB
        do {
            let cache1 = AudioDiskCache(directory: tempDir, userDefaults: defaults)
            XCTAssertTrue(cache1.writeSync(key: keyA, videoId: "crashA", itag: 140, totalLength: 1024, range: 0..<512, data: payload.subdata(in: 0..<512), metadata: makeMP4Metadata()))
            XCTAssertTrue(cache1.writeSync(key: keyB, videoId: "crashB", itag: 140, totalLength: 1024, range: 0..<512, data: payload.subdata(in: 0..<512), metadata: makeMP4Metadata()))
            XCTAssertTrue(cache1.writeSync(key: keyB, videoId: "crashB", itag: 140, totalLength: 1024, range: 768..<1024, data: payload.subdata(in: 768..<1024), metadata: makeMP4Metadata()))
        }

        // Simulate 4 mid-write crash artifacts on disk:
        // (1) Half-written uncommitted trailing bytes appended to crashA.bin while crashA.json still only commits [0, 512)
        let binA = tempDir.appendingPathComponent("\(keyA).bin")
        let handleA = try FileHandle(forWritingTo: binA)
        try handleA.seekToEnd()
        try handleA.write(contentsOf: Data(repeating: 0xFF, count: 200))
        try handleA.close()

        // (2) Stray half-written .json.tmp left next to crashA.json
        let tmpA = tempDir.appendingPathComponent("\(keyA).json.tmp")
        try Data("{half-written".utf8).write(to: tmpA)

        // (3) Truncated crashB.bin (cut to 600 bytes so [768, 1024) is incomplete while [0, 512) is intact)
        let binB = tempDir.appendingPathComponent("\(keyB).bin")
        let handleB = try FileHandle(forWritingTo: binB)
        try handleB.truncate(atOffset: 600)
        try handleB.close()

        // (4) Orphan .bin file with no .json index (killed during very first write before first index commit)
        let orphanBin = tempDir.appendingPathComponent("v1_yt_orphan_140_512.bin")
        try makeValidMP4Payload(length: 256).write(to: orphanBin)

        // (5) Corrupt JSON index file
        let corruptJson = tempDir.appendingPathComponent("v1_yt_broken_140_512.json")
        try Data("not json".utf8).write(to: corruptJson)

        // Session 2: reload from disk and verify clean recovery
        let cache2 = AudioDiskCache(directory: tempDir, userDefaults: defaults)

        // crashA keeps committed [0, 512) and ignores uncommitted bytes [512, 712)
        XCTAssertEqual(cache2.readSync(key: keyA, range: 0..<512), payload.subdata(in: 0..<512))
        XCTAssertNil(cache2.readSync(key: keyA, range: 512..<600))
        XCTAssertFalse(FileManager.default.fileExists(atPath: tmpA.path))

        // crashB drops truncated [768, 1024) range while preserving intact [0, 512)
        XCTAssertEqual(cache2.entrySync(forKey: keyB)?.ranges, [try XCTUnwrap(CachedByteRange(start: 0, end: 512))])
        XCTAssertEqual(cache2.readSync(key: keyB, range: 0..<512), payload.subdata(in: 0..<512))
        XCTAssertNil(cache2.readSync(key: keyB, range: 768..<1024))

        // Orphan .bin and corrupt .json were swept cleanly
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanBin.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: corruptJson.path))
    }

    // MARK: - 8. Usage Report & ClearAll

    func testUsageReportAndClearAll() async throws {
        let cache = AudioDiskCache(directory: tempDir, userDefaults: defaults)
        let k1 = try XCTUnwrap(AudioDiskCache.makeKey(videoId: "u1", itag: 140, totalLength: 512))
        let k2 = try XCTUnwrap(AudioDiskCache.makeKey(videoId: "u2", itag: 140, totalLength: 512))

        let w1 = await cache.write(key: k1, videoId: "u1", itag: 140, totalLength: 512, range: 0..<512, data: makeValidMP4Payload(length: 512), metadata: makeMP4Metadata())
        let w2 = await cache.write(key: k2, videoId: "u2", itag: 140, totalLength: 512, range: 0..<256, data: makeValidMP4Payload(length: 512).subdata(in: 0..<256), metadata: makeMP4Metadata())
        XCTAssertTrue(w1)
        XCTAssertTrue(w2)

        let report = await cache.usageReport()
        XCTAssertEqual(report.entryCount, 2)
        XCTAssertEqual(report.fullyCachedCount, 1)
        XCTAssertEqual(report.totalBytes, 768)

        // Pin k1 and clearAll(preservingActive: true) -> only k2 cleared
        cache.pinActiveKeySync(k1)
        await cache.clearAll(preservingActive: true)
        let afterPartialClear = await cache.usageReport()
        XCTAssertEqual(afterPartialClear.entryCount, 1)
        XCTAssertEqual(afterPartialClear.totalBytes, 512)

        cache.unpinActiveKeySync(k1)
        await cache.clearAll(preservingActive: false)
        let afterFullClear = await cache.usageReport()
        XCTAssertEqual(afterFullClear.entryCount, 0)
        XCTAssertEqual(afterFullClear.totalBytes, 0)
    }
}
