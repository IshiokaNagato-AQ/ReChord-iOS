# ReChord-iOS — Backend Phase Plan (B0–B7)

Branch: **`backend-fixes`** (cut from `develop`, pushed to remote **`ishioka`**).
Rules: One phase (or one bug in B1) per commit. Add offline unit tests under `Tests/ReChordTests/`. Never commit secrets or log tokens/cookies/query URLs. Keep `ReChord Check` green.

---

## Phase B0 — Read-Only Auth & Streaming Audit
- **Goal:** Document what changed in commits `36bfdae..0d2cad3` in Spotify/YouTube auth & streaming files and verify all Spotify login WebView fixes are intact. **No app code changes.**
- **Files to touch:**
  - Create `docs/backend-audit-notes.md` (read-only inspection of `Sources/Online/SpotifyWebAuth.swift`, `Sources/Online/SpotifyWebLoginView.swift`, `Sources/Online/SpotifyOAuth.swift`, `Sources/Online/YouTubeAuth.swift`, `Sources/Online/YouTubeMusicClient.swift`, `Sources/Online/YouTubeWebStreamResolver.swift`).
- **Steps:**
  1. Run `git log --stat 36bfdae^..0d2cad3` and `git diff 36bfdae^..0d2cad3 -- Sources/Online/`.
  2. Summarize every behavioral change per commit (coalesced Spotify token harvests, 429 fallback, YouTube `SAPISID1P`/`3P` & `LOGIN_INFO`, `YouTubeWebStreamResolver`, HLS segment probing).
  3. Inspect `Sources/Online/SpotifyWebLoginView.swift` and `Sources/Online/SpotifyWebAuth.swift` to confirm:
     - iOS Mobile Safari user agent (`SpotifyWebSupport.mobileSafariUserAgent`) is set.
     - Subframe navigation handling (`isMainFrame`) allows legitimate auth subframes without blocking OAuth/Google login.
     - WebKit error `102` ("Frame load interrupted") is ignored and does not show a false error banner.
  4. Write findings clearly into `docs/backend-audit-notes.md`, flagging any gap found.
- **Tests to add:** None (docs-only audit).
- **Done when:**
  - `docs/backend-audit-notes.md` exists, answers all 3 WebView checks with file + line citations, and summarizes `36bfdae..0d2cad3`.
  - No Swift files were modified (`git diff --name-only` shows only `docs/backend-audit-notes.md`).
  - Owner can verify Spotify login WebView status without re-reading the raw git diff.
- **Risks:** None (read-only).
- **Commit message:** `docs(backend): B0 audit of 36bfdae..0d2cad3 auth and streaming fixes`

---

## Phase B1 — Technical Debt Sprint 0 (4 Separate Commits: One Bug Per Commit)
Reference: `Technical debt.md` (Sprint 0).

### B1.1 — `BUG-01`: `OnlineStreamResourceLoader.invalidate()` Data Race
- **Goal:** Eliminate thread-safety data race between `invalidate()` (called on MainActor) and `URLSession` / `AVAssetResourceLoader` callbacks on `loaderQueue`.
- **Files to touch:**
  - `Sources/Audio/OnlineStreamResourceLoader.swift`
  - `Tests/ReChordTests/OnlineBackendTests.swift` (or new `Tests/ReChordTests/OnlineStreamResourceLoaderTests.swift`)
- **Steps:**
  1. Read `BUG-01` in `Technical debt.md` and inspect `invalidate()` and all mutable properties in `OnlineStreamResourceLoader.swift`.
  2. Serialize all mutable state (`isInvalidated`, active tasks, pending loading requests, buffers) onto `loaderQueue` (or an `OSAllocatedUnfairLock` / actor-safe lock) so `invalidate()` never races with `URLSession` delegate callbacks.
  3. Ensure cancelled requests finish cleanly without leaking `AVAssetResourceLoadingRequest` objects.
  4. Add an offline unit test calling `invalidate()` concurrently from multiple tasks/threads without crashing.
- **Tests to add:** `testConcurrentInvalidateIsThreadSafe` in `Tests/ReChordTests/OnlineStreamResourceLoaderTests.swift`.
- **Done when:**
  - `ReChord Check` passes green.
  - On iPhone: rapidly tapping Next 10+ times on online tracks never crashes or freezes; `AppLog` shows clean stream transitions.
- **Risks:** Deadlocking `loaderQueue` if `loaderQueue.sync` is called re-entrantly from a delegate callback already on `loaderQueue`. Always use `loaderQueue.async` or a non-reentrant lock held only around state swaps.
- **Commit message:** `fix(audio): B1.1 fix OnlineStreamResourceLoader.invalidate data race (BUG-01)`

### B1.2 — `BUG-02`: Local EOF Replay Deadlock
- **Goal:** Fix local `AVAudioEngine` playback failing to replay from `0:00` after a track naturally reaches EOF and stops at end of queue.
- **Files to touch:**
  - `Sources/Audio/PlaybackController.swift`
  - `Tests/ReChordTests/GaplessBoundaryTests.swift`
- **Steps:**
  1. Read `BUG-02` in `Technical debt.md` and inspect `executeDrainAction`, `resume()`, and `startLocalTrack` in `PlaybackController.swift`.
  2. When `executeDrainAction` handles `.stopAtEndOfQueue`, ensure `currentTimeSeconds` / `activeDecoder` state allows `resume()` to detect EOF and restart from `seekSeconds: 0` cleanly (instead of seeking to `durationSeconds` and immediately draining).
  3. Add an offline unit test covering EOF-to-replay state transition.
- **Tests to add:** `testReplayAfterLocalEOFStartsFromZero` in `Tests/ReChordTests/GaplessBoundaryTests.swift`.
- **Done when:**
  - `ReChord Check` passes green.
  - On iPhone: let a local FLAC/MP3 play to the very end, tap Play, and verify audio restarts cleanly from `0:00`.
- **Risks:** Breaking mid-track pause/resume (must only reset to `0` when at EOF, not when paused mid-song).
- **Commit message:** `fix(audio): B1.2 fix local EOF replay deadlock (BUG-02)`

### B1.3 — Security-Scoped Bookmark Lifecycle
- **Goal:** Balance every `startAccessingSecurityScopedResource()` with a matching `stopAccessingSecurityScopedResource()` so iOS does not leak file-descriptor access scopes.
- **Files to touch:**
  - `Sources/Library/BookmarkStore.swift`
  - `Sources/Library/LibraryStore.swift`
  - `Sources/Audio/PlaybackController.swift` (only if `openDecoder` accesses bookmarks)
  - `Tests/ReChordTests/PlaybackQueueAndLibraryTests.swift`
- **Steps:**
  1. Read the bookmark lifecycle findings in `Technical debt.md` and grep `startAccessingSecurityScopedResource` across `Sources/`.
  2. Introduce a scoped handle / `defer { url.stopAccessingSecurityScopedResource() }` pattern (or RAII wrapper held by `CoreAudioTrackDecoder` / scan task) so every `startAccessing` has a guaranteed `stopAccessing`.
  3. Add an offline unit test verifying the scoped token releases access on deinit/scope exit.
- **Tests to add:** `testSecurityScopedAccessReleasesOnScopeExit` in `Tests/ReChordTests/PlaybackQueueAndLibraryTests.swift`.
- **Done when:**
  - `ReChord Check` passes green.
  - On iPhone: importing a local folder, scanning, and playing multiple local tracks works cleanly without permission errors.
- **Risks:** Calling `stopAccessingSecurityScopedResource()` *before* `AVAudioFile` / `CoreAudioTrackDecoder` finishes reading the file (keep scope alive for the lifetime of the open decoder).
- **Commit message:** `fix(library): B1.3 balance security-scoped bookmark access lifecycle`

### B1.4 — Queue Clear & Shuffle Fixes
- **Goal:** Fix Queue Clear (empty queue state instead of leaving stale tracks) and Shuffle edge cases documented in `Technical debt.md` Sprint 0.
- **Files to touch:**
  - `Sources/Audio/PlaybackQueue.swift`
  - `Sources/Audio/PlaybackController.swift`
  - `Tests/ReChordTests/PlaybackQueueAndLibraryTests.swift`
- **Steps:**
  1. Read the Queue Clear/Shuffle findings in `Technical debt.md`.
  2. Add a `clear()` method on `PlaybackQueue` (and `clearQueue()` on `PlaybackController` if needed) that resets `originalTracks`, `activeTracks`, and `currentIndex = nil`.
  3. Verify `toggleShuffle()` preserves the current track at index `0` without duplicating tracks or losing manually enqueued tracks when un-shuffling.
  4. Add offline unit tests for `clear()`, shuffle-after-enqueue, and unshuffle index restoration.
- **Tests to add:** `testQueueClearResetsAllState`, `testShuffleAndUnshufflePreservesCurrentAndEnqueuedTracks` in `Tests/ReChordTests/PlaybackQueueAndLibraryTests.swift`.
- **Done when:**
  - `ReChord Check` passes green.
  - Note: `Sources/Audio/PlaybackQueue.swift` was also edited on `ui-parity` — keep changes minimal and additive to make merging easy.
- **Risks:** Merge conflict with `ui-parity`'s `PlaybackQueue.swift` additions (`previousTracks`, `moveUpNext`, `insert`, `replaceUpNext`); keep existing signatures unchanged.
- **Commit message:** `fix(queue): B1.4 fix queue clear and shuffle state edge cases`

### B1.5 — Natural End-of-Track Auto-Advance (Online & Local EOF / Queue Empty / Background Resolve)
- **Goal:** Fix playback stopping at `duration / -0:00` (`isPlaying = false`) when a track finishes naturally instead of automatically advancing to the next song. Verified via iPhone screen recording + log (`Boys Back Home` hit `2:45 / -0:00` and flipped Pause → Play with no error, proving `AVPlayerItemDidPlayToEndTime` fired and `handleOnlineTrackEnded()` saw `queue.nextTrackIndex(forAutoAdvance: true) == nil`).
- **Files to touch:**
  - `Sources/Audio/PlaybackController.swift`
  - `Sources/Online/SpotifyQueueCoordinator.swift`
  - `Sources/Audio/OnlineStreamResourceLoader.swift`
  - `Tests/ReChordTests/GaplessBoundaryTests.swift` (and/or `Tests/ReChordTests/SpotifyFrontScreenTests.swift`, `Tests/ReChordTests/OnlineStreamResourceLoaderTests.swift`)
- **Steps:**
  1. **Log and diagnose `handleOnlineTrackEnded()` (`PlaybackController.swift`):** Log `AppLog.log("Playback", "Online track ended; currentIdx=\(queue.currentIndex ?? -1) nextIdx=\(nextIdx ?? -1) queueCount=\(queue.activeTracks.count)", level: .info)` inside `handleOnlineTrackEnded()`. When `nextIdx == nil` and AutoPlay is enabled (`rechord.queue.autoplayEnabled`, default `true`) for an online track, trigger a radio seed (`fetchUpNextRadio(videoId:)`) and start the first returned track instead of stopping at `-0:00` (coordinating with Phase B5).
  2. **Audit `SpotifyQueueCoordinator` pre-match race (`SpotifyQueueCoordinator.swift`):** Prevent `handleCurrentTrackChanged` (triggered by SwiftUI `.onChange` immediately after `sink.play(tracks: [firstTrack])`) from racing with or cancelling `playList`'s own `prematchAheadIfNeeded(for:sink:)` call, and log when pre-matched tracks are appended (`Spotify-Match`) so Up Next is guaranteed populated before the current track finishes.
  3. **Protect async next-track resolution in background/lock-screen (`PlaybackController.swift`):** Wrap the async `resolveAudioStream(videoId:)` transition in `UIApplication.shared.beginBackgroundTask(withName: "ReChordNextTrackResolve")` (ending the task in expiration + completion handlers) so iOS does not suspend the app during the silent gap between tracks when locked or backgrounded.
  4. **Fix `OnlineStreamResourceLoader.swift` EOF chunk edge cases:** Audit the final byte-range chunk near `knownContentLength` (`targetEnd`): clamp `end = min(start + chunkSize - 1, targetEnd)` strictly and handle HTTP `416` / `0`-byte final responses after `bytesServed > 0` at EOF by calling `finish(state, error: nil)`.
  5. **Verify local track auto-advance (`PlaybackController.swift`):** Check `handleEndOfDecodedTrack` / `executeDrainAction` so local-to-local and local-to-online transitions reliably advance to `nextIdx`.
  6. Add offline unit tests for end-of-track auto-advance, `SpotifyQueueCoordinator` non-racing pre-match, and EOF resource-loader completion.
- **Tests to add:** `testResourceLoaderCompletesCleanlyAtEOFWithout416Failure`, `testQueueAutoAdvanceSelectsNextTrackAtEOF`, `testSpotifyCoordinatorPrematchPopulatesUpNextWithoutRace`.
- **Done when:**
  - `ReChord Check` passes green.
  - On iPhone (both screen awake AND screen locked/backgrounded): let an online song (from Spotify Liked Songs, Home, Search) and a local song play naturally to `-0:00`; the next track starts playing automatically without flipping to Play/stopping.
  - Diagnostics Log (`Playback`) shows `Online track ended; ... nextIdx=...` followed by `Starting online track ...` and `timeControlStatus=2`.
- **Risks:** Forgetting to call `UIApplication.shared.endBackgroundTask(taskId)` on all exit paths; infinite radio loop if `fetchUpNextRadio` returns only the same `videoId` (always filter out `currentTrack.youtubeVideoId`).
- **Commit message:** `fix(audio): B1.5 fix automatic next-track advance at end of track (EOF, prematch race, background resolve)`

---

## Phase B2 — Mid-Song Stream Re-Resolve on IP Change (403 / Connection Drop)
- **Goal:** When an online YouTube stream hits HTTP `403` or a network connection error *after* bytes have already been served (e.g., Wi-Fi → cellular IP change), transparently re-resolve the stream for the same `videoId`, swap URL + headers inside `OnlineStreamResourceLoader`, and re-issue the failed byte range so `AVPlayer` continues seamlessly.
- **Files to touch:**
  - `Sources/Audio/OnlineStreamResourceLoader.swift`
  - `Sources/Audio/PlaybackController.swift`
  - `Tests/ReChordTests/OnlineStreamResourceLoaderTests.swift`
- **Steps:**
  1. Pass an async re-resolve closure `onReResolve: (() async throws -> ResolvedAudioStream)?` into `OnlineStreamResourceLoader.init(stream:onReResolve:)`.
  2. Track `bytesServedCount > 0` and `reResolveAttempts` (hard cap: **max 2 re-resolves per track**).
  3. On HTTP `403` or `URLError` (`.networkConnectionLost`, `.notConnectedToInternet`, `.timedOut`) when `bytesServedCount > 0` and `reResolveAttempts < 2`:
     - Increment `reResolveAttempts`.
     - Coalesce concurrent re-resolve calls so only one resolve runs at a time.
     - Log via `AppLog.log("YT-Stream", "Mid-song re-resolve attempt \(attempt)/2 after status=\(code)", level: .info)` (never log query URLs!).
     - Swap `stream` (URL + headers) and re-issue the exact failed byte-range request to `URLSession`.
  4. In `PlaybackController.swift`, pass `{ [weak self] in try await self.youtubeClient.resolveAudioStream(videoId: videoId) }` when creating `OnlineStreamResourceLoader`.
  5. Add offline unit tests mocking a 403 on chunk #2 -> verifying re-resolve fires, retries same byte range, succeeds, and stops after 2 attempts.
- **Tests to add:** `testMidSong403TriggersReResolveAndRetriesByteRange`, `testMidSongReResolveCapsAtTwoAttempts`.
- **Done when:**
  - `ReChord Check` passes green.
  - On iPhone: start an online song on Wi-Fi, turn Wi-Fi off mid-song (drop to cellular); playback continues without stopping.
  - Diagnostics Log (`YT-Stream`) shows: `Mid-song re-resolve attempt 1/2...` followed by resumed chunk delivery.
- **Risks:** Infinite retry loop if YouTube returns persistent 403 -> mitigated by strict `reResolveAttempts < 2` cap and coalescing. Do NOT break the `1 MB` / `512 KB` bounded Range chunking.
- **Commit message:** `feat(youtube): B2 re-resolve stream mid-song on 403 or IP change`

---

## Phase B3 — `visitorData` Auto-Refresh on Bot Check
- **Goal:** When `VISIONOS 0.1` returns a bot-check / `LOGIN_REQUIRED` error, drop the cached `visitorData`, fetch a fresh `visitorData`, and retry resolution once automatically.
- **Files to touch:**
  - `Sources/Online/YouTubeMusicClient.swift`
  - `Tests/ReChordTests/OnlineBackendTests.swift`
- **Steps:**
  1. Locate the `visitorData` cache and `VISIONOS` player response check in `Sources/Online/YouTubeMusicClient.swift`.
  2. Extract a pure helper `isBotCheckResponse(status:reason:)` (checks `LOGIN_REQUIRED` / `"confirm you’re not a bot"` / `"not a bot"`).
  3. On a bot-check response from `VISIONOS`: clear cached `visitorData`, log `AppLog.log("YT-Stream", "VISIONOS bot check detected; refreshing visitorData and retrying once", level: .info)`, fetch fresh `visitorData`, and retry `VISIONOS` **once** before falling through to fallback clients.
  4. Add offline unit tests verifying bot-check detection, cache invalidation, and single-retry cap.
- **Tests to add:** `testVisionOSBotCheckRefreshesVisitorDataOnce` in `Tests/ReChordTests/OnlineBackendTests.swift`.
- **Done when:**
  - `ReChord Check` passes green.
  - `VISIONOS 0.1` + `visitorData` + `bytes=1100000-1104095` >1 MB probe remain intact.
  - Diagnostics Log (`YT-Stream`) logs `VISIONOS bot check detected; refreshing visitorData and retrying once` when triggered.
- **Risks:** Never re-add `IOS 19.29.1` / `19.22.3`; never retry more than once.
- **Commit message:** `fix(youtube): B3 auto-refresh visitorData once on VISIONOS bot check`

---

## Phase B4 — Second-Chance YouTube Video Matcher for Spotify Tracks
- **Goal:** When a Spotify track (e.g., fan remix, cover, obscure track) has no confident YouTube Music *Songs* match, fall back to regular YouTube *Videos* search with strict validation and cache both hits and 24h misses.
- **Files to touch:**
  - `Sources/Online/YouTubeMusicClient.swift` (add/expose video-scoped search helper if not present)
  - `Sources/Online/SpotifyTrackMatcher.swift`
  - `Sources/Online/SpotifyMatchCache.swift`
  - `Tests/ReChordTests/SpotifyFrontScreenTests.swift` (or new `Tests/ReChordTests/SpotifySecondChanceMatcherTests.swift`)
- **Steps:**
  1. In `SpotifyTrackMatcher.swift`, keep the existing primary YouTube Music Songs search unchanged.
  2. If primary matching returns `nil` (no confident match), run a second-chance search against regular YouTube video results with strict filters:
     - **Duration:** within `±3.0 s` of Spotify track duration (when duration > 0).
     - **Title tokens:** strong token overlap with normalized Spotify track title.
     - **Artist / channel:** artist name matches video artist/channel or title.
     - **Reject keywords:** reject candidates containing `reaction`, `tutorial`, `full album`, `1 hour`, `loop`, `slowed`, `reverb`, `nightcore`, `karaoke`, `instrumental`, `live` **unless** the Spotify title itself contains that keyword.
  3. In `SpotifyMatchCache.swift`, persist negative ("no match") entries with a **24-hour TTL** so misses aren't re-queried every session.
  4. Log match outcomes via `AppLog.log("Spotify-Match", ...)` (no tokens/query URLs).
  5. Add comprehensive offline unit tests for duration bounds, keyword rejection, keyword pass-through when in Spotify title, and 24h negative cache expiry.
- **Tests to add:** `testSecondChanceMatcherAcceptsStrictRemixMatch`, `testSecondChanceMatcherRejectsReactionAndLoopVideos`, `testSecondChanceMatcherAllowsKeywordPresentInSpotifyTitle`, `testNegativeMatchCacheExpiresAfter24Hours`.
- **Done when:**
  - `ReChord Check` passes green.
  - On iPhone: tapping a Spotify fan-remix track with no YT Music song match resolves and plays the matching YouTube video; Diagnostics Log (`Spotify-Match`) shows `second-chance video match` or `negative cache hit`.
- **Risks:** False-positive matches playing wrong videos (prevented by strict ±3 s duration + keyword blocklist + title/artist checks).
- **Commit message:** `feat(spotify): B4 add strict second-chance YouTube video matcher with 24h miss cache`

---

## Phase B5 — Wire Queue AutoPlay & Familiar/Discovery Mode to Radio Seed
- **Goal:** Connect the persisted Queue UI preferences (`rechord.queue.autoplayEnabled` and `rechord.queue.autoplayMode` = `"familiar"` | `"discovery"`, written by `QueuePreferencesStore` on `ui-parity`) to `PlaybackController` and `YouTubeMusicClient.fetchUpNextRadio`.
- **Files to touch:**
  - `Sources/Online/YouTubeMusicClient.swift`
  - `Sources/Audio/PlaybackController.swift`
  - `Tests/ReChordTests/OnlineBackendTests.swift`
- **Steps:**
  1. Read `UserDefaults.standard` keys `rechord.queue.autoplayEnabled` (default `true` if unset) and `rechord.queue.autoplayMode` (`"familiar"` default, or `"discovery"`). Do **not** import or edit `Sources/UI/QueueStateStore.swift` on `backend-fixes` (it lives on `ui-parity`).
  2. In `PlaybackController.playOnlineTrackWithRadio(_:)`, skip fetching/appending radio recommendations when `autoplayEnabled == false`.
  3. In `YouTubeMusicClient.fetchUpNextRadio(videoId:mode:)`, accept the mode (`"familiar"` vs `"discovery"`): pass the corresponding YouTube Music radio playlist seed / params (or apply discovery diversity filtering — e.g., de-prioritizing tracks by the exact same artist when in `"discovery"` mode if InnerTube returns a mixed radio list).
  4. Log via `AppLog.log("YT-Radio", "AutoPlay=\(enabled) mode=\(mode) count=\(radio.count)", level: .info)`.
  5. Add offline unit tests for autoplay disabled (0 appended) and Familiar vs Discovery ordering/filtering.
- **Tests to add:** `testAutoplayDisabledSkipsRadioAppend`, `testDiscoveryModeDiversifiesRadioResults`.
- **Done when:**
  - `ReChord Check` passes green.
  - After merging into `ui-parity` on iPhone: turning AutoPlay off stops radio queueing; toggling `Familiar` ↔ `Discovery` changes the Up Next radio mix and logs `YT-Radio`.
- **Risks:** Keep default `fetchUpNextRadio(videoId:)` signature backward-compatible (default `mode: String = "familiar"`).
- **Commit message:** `feat(audio): B5 wire Queue AutoPlay toggle and Familiar/Discovery mode to radio`

---

## Phase B6 — Security & Privacy Sprint 1 (WebView/Keychain + `TD-08` URL Scheme)
Reference: `Technical debt.md` (Sprint 1) and `docs/ui-parity-tech-debt-audit.md` (`NEW-01`).
- **Goal:** Harden WebView/token/Keychain handling (including `YouTubeWebStreamResolver` hidden WebView hardening & cancellation cleanup) and fix `TD-08` (`rechord://` vs `rechord-preview://` URL scheme collision when production and preview apps are installed side by side).
- **Files to touch:**
  - `project.yml`, `Resources/Info.plist` (or target-specific scheme build setting `RECHORD_URL_SCHEME`)
  - `Sources/Online/SpotifyOAuth.swift`, `Sources/Backend/KeychainTokenStore.swift`, `Sources/Online/SpotifyWebLoginView.swift`, `Sources/Online/YouTubeAuth.swift`, `Sources/Online/YouTubeWebStreamResolver.swift`
  - `Tests/ReChordTests/SpotifyAccountTests.swift`
- **Steps:**
  1. Read Sprint 1 & `TD-08` in `Technical debt.md` and `NEW-01` in `docs/ui-parity-tech-debt-audit.md`.
  2. Parameterize the URL scheme in `project.yml` (`RECHORD_URL_SCHEME`: `rechord` for `ReChord`, `rechord-preview` for `ReChordPreview`) and reference `$(RECHORD_URL_SCHEME)` in `Resources/Info.plist` and OAuth redirect URI resolution.
  3. Apply Keychain accessibility attributes (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`) and verify no WebView persists cookies outside non-persistent stores or leaks tokens to `AppLog`.
  4. Harden `YouTubeWebStreamResolver.swift` (`NEW-01`): add `decidePolicyFor` host allowlist (`youtube.com` / `googlevideo.com` / `google.com`), validate `message.frameInfo.securityOrigin` in `YouTubeWebStreamHandler`, restrict `forMainFrameOnly: true` (or allowlisted origins), and wrap `withCheckedThrowingContinuation` in `withTaskCancellationHandler` so cancelled track loads immediately tear down the hidden `WKWebView` instead of lingering 18s in `window`.
  5. Add offline unit tests verifying scheme resolution, Keychain/redaction invariants, and `YouTubeWebStreamResolver` origin/cancellation guards.
- **Tests to add:** `testURLSchemeMatchesBundleConfiguration`, `testAppLogRedactsAllAuthSecrets`, `testYouTubeWebStreamResolverRejectsUntrustedOrigin`.
- **Done when:**
  - `ReChord Check` and `ReChord Preview IPA` pass green.
  - On iPhone: `ReChord` (`rechord://`) and `ReChord Preview` (`rechord-preview://`) can coexist without OAuth callback hijacking.
- **Risks:** Changing `Info.plist` / `project.yml` incorrectly can break XcodeGen; verify `ReChord Check` runs `xcodegen generate` cleanly.
- **Commit message:** `fix(security): B6 harden Keychain/WebView auth and separate preview URL scheme (TD-08)`

---

## Phase B7 — Performance & Accessibility Sprint 2 (`BUG-03` + A11y Polish)
Reference: `Technical debt.md` (Sprint 2).
- **Goal:** Move local audio decoding setup and artwork disk I/O off the main thread (`BUG-03`) and apply Sprint 2 VoiceOver / Dynamic Type polish.
- **Files to touch:**
  - `Sources/Audio/PlaybackController.swift`
  - `Sources/Library/LibraryStore.swift`
  - `Sources/UI/ArtworkView.swift` (minimal, low-conflict)
  - `Tests/ReChordTests/PlaybackQueueAndLibraryTests.swift`
- **Steps:**
  1. Read `BUG-03` and Sprint 2 in `Technical debt.md`.
  2. In `PlaybackController.startLocalTrack`, move `openDecoder(for:)` and initial chunk read off `@MainActor` onto `decodeQueue`, checking `self.generation == expectedGen` before attaching and playing.
  3. In `LibraryStore.artworkImage(for:)`, add an in-memory `NSCache<NSString, UIImage>` and async disk loading so scrolling never blocks the main thread on repeated `UIImage(contentsOfFile:)` calls.
  4. Add offline unit tests for artwork cache hit/miss and generation-guarded async local track start.
- **Tests to add:** `testArtworkCacheAvoidsRepeatedDiskReads`, `testStaleGenerationLocalStartIsIgnored`.
- **Done when:**
  - `ReChord Check` passes green.
  - On iPhone: scrolling local music and starting local FLAC tracks feels instant with zero frame drops.
- **Risks:** Keep `artworkImage(for:)` synchronous return signature intact (returning cached image immediately or populating cache) so existing UI call sites on `ui-parity` compile without conflict.
- **Commit message:** `perf(audio): B7 move local decoding and artwork disk I/O off main thread (BUG-03)`
