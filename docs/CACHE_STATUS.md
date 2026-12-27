# ReChord-iOS — Cache & Download Implementation Status

- **Branch:** `feat/cache-and-download-implementation` (remote: `ishioka` → `IshiokaNagato-AQ/ReChord-iOS`)
- **Base:** Branched from merged `ui-parity` (`aa66a0e`, containing both `backend-fixes` `8463de3` and `ui-parity` `fd193af`)
- **Upstream Reference:** `MuwMx/YumaPlayer` (**GNU GPL-3.0**, reference clone kept outside repo; GPL-3.0 attribution headers included on adapted Swift files)
- **Last Updated:** 2026-12-27

---

## Stage 1 — Song Cache (`B8.1` – `B8.3`) — COMPLETE ✓

### Commits & Verified CI Runs

| Phase | Commit | Summary | ReChord Check | ReChord Preview IPA |
| :--- | :---: | :--- | :--- | :--- |
| **CI Setup** | `144378c` | Enable `ReChord Check` + `ReChord Preview IPA` on `feat/cache-and-download-implementation` | — | **PASSED ✓** ([#65](https://github.com/IshiokaNagato-AQ/ReChord-iOS/actions/runs/52104929156)) |
| **B8.1** | `8d64c89` | `AudioDiskCache` core (`Sources/Audio/AudioDiskCache.swift`) + offline unit tests (`Tests/ReChordTests/AudioDiskCacheTests.swift`) | **PASSED ✓** ([#67](https://github.com/IshiokaNagato-AQ/ReChord-iOS/actions/runs/52106724470)) | **PASSED ✓** ([#66](https://github.com/IshiokaNagato-AQ/ReChord-iOS/actions/runs/52106724468)) |
| **B8.2** | `ca39d70` | Write-through disk caching in `OnlineStreamResourceLoader` + `PlaybackController` wiring + mock `URLProtocol` tests | **PASSED ✓** ([#68](https://github.com/IshiokaNagato-AQ/ReChord-iOS/actions/runs/52110179563)) | **PASSED ✓** ([#67](https://github.com/IshiokaNagato-AQ/ReChord-iOS/actions/runs/52110179548)) |
| **B8.3** | `cd3d9fa` | Cache-first read-through, zero-network replay (airplane mode), `AppLog` `"Cache"` hit/miss logging, corruption & purge fallback tests | **PASSED ✓** ([#69](https://github.com/IshiokaNagato-AQ/ReChord-iOS/actions/runs/52111494993)) | **PASSED ✓** ([#68](https://github.com/IshiokaNagato-AQ/ReChord-iOS/actions/runs/52111495002) — `ReChord-Preview-v0.3.4-b68-20261227.ipa`) |

### What Was Implemented in Stage 1
1. **`AudioDiskCache` (`Sources/Audio/AudioDiskCache.swift`):**
   - Stored under `Caches/ReChordAudioCache/` (OS-purgeable cache directory).
   - Strict key isolation: `v1_<source>_<videoId>_<itag>_<totalLength>` (e.g., `v1_yt_<videoId>_140_<bytes>`). Bytes from different formats, `itag`s, or content lengths never mix.
   - `<key>.bin` + atomic `<key>.json` index (`write .tmp` + `replaceItemAt`) tracking sorted, merged, non-overlapping half-open byte ranges, total length, MIME type, timestamps (`createdAt`, `lastAccessedAt`), and playback metadata.
   - All index/file mutation confined to one private serial `DispatchQueue` (`com.rechord.audio.diskcache`); `@MainActor` callers use non-blocking `async` APIs.
   - Crash-safe write order: `.bin` bytes are written & synced before `.json` is atomically replaced; reload recovers by dropping incomplete/truncated ranges, stray `.tmp` files, corrupt `.json`, and orphan `.bin` files.
   - Container magic-byte validation (`ftyp` for MP4/M4A, plus `EBML` / `OggS` / `fLaC`) enforced on write and before serving any read; corrupt entries are deleted immediately so playback falls back to the network.
   - LRU eviction by `lastAccessedAt` with cap stored in `UserDefaults` (`rechord.cache.maxSongCacheSizeMB`: `0` off, `128 / 256 / 512 / 1024 [default] / 2048 / 4096 / 8192 MB`, or `-1` unlimited). Active playing entries are pinned and never evicted.
2. **Write-Through (`OnlineStreamResourceLoader.swift` + `PlaybackController.swift`):**
   - Buffers each downloaded range chunk on `delegateQueue` (preserving `BUG-01` confinement) while immediately delivering bytes to `AVPlayer`, then flushes asynchronously to `AudioDiskCache`.
   - Pins the active cache key while streaming and unpins on `invalidate()`.
   - Preserves `B2` mid-song `403`/network stream re-resolve; if the re-resolved stream has a different `itag` or `clen`, bytes are written under the new isolated cache key and never spliced into the old entry.
3. **Cache-First Read-Through & Zero-Network Replay (`OnlineStreamResourceLoader.swift` + `PlaybackController.swift`):**
   - `PlaybackController.startOnlineTrack` checks `AudioDiskCache.shared.latestFullyCachedEntry(videoId:)` before calling `YouTubeMusicClient.resolveAudioStream(videoId:)`, enabling instant replay online and full playback in airplane mode with zero network calls.
   - `OnlineStreamResourceLoader.startNextChunk` checks `AudioDiskCache.readSync` before issuing any HTTP `Range` request, serving fully cached byte ranges directly from disk (with async `delegateQueue` chunk pacing and automatic network/`onReResolve` fallback if an entry was corrupt or purged by the OS).
   - Emits `AppLog` category `"Cache"` hit/miss diagnostics containing only `videoId`, `itag`, and byte counts (no URLs or query strings).
4. **Offline Unit Tests (`AudioDiskCacheTests.swift` + `OnlineStreamResourceLoaderTests.swift`):**
   - Range merging, partial vs full hits, LRU eviction order, active pinning, cap changes (`0` / byte shrink / `-1`), header validation & on-disk corruption recovery, key isolation across `itag`/length and `B2` mid-song re-resolve, mid-write crash recovery, mock `URLProtocol` write-through, zero-network full-track & multi-chunk read-through, mixed hit/miss tail completion, and `AppLog` `"Cache"` sanitization checks.

---

## Phone Checklist (Preview IPA After B8.3)
Test using **`ReChord-Preview-v0.3.4-b68-20261227.ipa`** (from Preview IPA [#68](https://github.com/IshiokaNagato-AQ/ReChord-iOS/actions/runs/52111495002)):

- [ ] **Play a song fully, then replay it:** the second start is noticeably faster (instant start from disk cache, skipping InnerTube stream resolve).
- [ ] **Airplane mode, replay that song:** it plays cleanly from start to finish from the cache with zero network access.
- [ ] **Uncached song in airplane mode:** a song you never played does NOT play in airplane mode (expected error state, no crash).
- [ ] **Diagnostics Log (`Cache` category):** open Settings → Diagnostics Log → filter by `Cache` and verify `Cache hit` / `Cache miss` lines appear with `videoId`, `itag`, and `bytes=` only (no URLs or query strings).
- [ ] **Regression check:** end-of-track auto-advance, Wi-Fi off mid-song (B2 re-resolve recovery), Spotify login/playback, and YouTube login still work cleanly.

---

## What Remains (Awaiting "next")

### Stage 1.5 — Cache Ecosystem & Settings (`B9.1` – `B9.3`)
- **B9.1 — Stream URL Memory Cache:** Auth-fingerprint-scoped in-memory cache of resolved YouTube stream URLs with `expire` query-param + 60 s safety margin (matching YumaPlayer's `StreamUrlCache.kt`), cleared automatically on YouTube auth changes.
- **B9.2 — Next-Track Background Prefetch:** Background prefetcher (matching YumaPlayer's `StreamPrefetcher.kt`) that caches the current track's tail + next queued track on background QoS, cancels immediately on skip/queue change via monotonic generation counter, skips HLS/local tracks, and respects Low Data Mode / cellular settings.
- **B9.3 — Storage & Cache Settings Section:** Add Storage & Cache controls inside `AudioSettingsView` showing live disk usage (`AudioDiskCache.usageReport()`), cache size cap picker (`Off / 128 MB … 8 GB / Unlimited`), Low Data Mode caching toggle, and **Clear Song Cache** action.

### Stage 2 — Permanent Offline Downloads
- **Download Manager (`Application Support/ReChordDownloads/`, excluded from iCloud backup):** Persistent download queue (up to 3 concurrent downloads), pause/resume/retry/remove, failure classification (`matchFailed`, `timedOut`, `streamFailed`), chunked downloads matching `OnlineStreamResourceLoader` headers.
- **Cache Promotion & Deduplication:** Copy already-cached tracks straight from `AudioDiskCache` instead of re-downloading, then evict the duplicate from `AudioDiskCache` (unless actively playing); persist local artwork + `Track` metadata for 100% offline playback.
- **Downloads UI:** `Download` / `Remove Download` actions in `TrackActionsMenu` / `BrowseActionsMenu` / Now Playing, plus Downloads & Cached Songs library sections with live progress and batch completion status.
