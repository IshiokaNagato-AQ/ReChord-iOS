# Technical Debt & Potential Bugs Audit — ReChord-iOS

- **Repository:** `https://github.com/IshiokaNagato-AQ/ReChord-iOS`
- **Branch / Commit:** `develop` @ `42a1f8c`
- **Audit Scope:** Full codebase (`Sources/`, `Tests/`, `backend/`, `project.yml`, `Resources/`, `Config/`, `.github/workflows/`, `docs/`)
- **Status:** Audit & remediation blueprint (no application source files modified)

---

## Executive Summary

| Domain | Critical | High | Medium | Low | Key Risk Theme |
| :--- | :---: | :---: | :---: | :---: | :--- |
| **Audio & Playback Engine** | 1 | 9 | 5 | 2 | Concurrency races, main-thread decoding, EOF & interruption state bugs |
| **Local Library & Tag Parsing** | 2 | 3 | 6 | 2 | Security-scoped access loss, uncached artwork I/O, destructive load fallback |
| **Online Streaming, Auth & Security** | 0 | 6 | 8 | 4 | Permissive `WKWebView` / URL validation, token exfiltration, `AppLog` leaks |
| **SwiftUI UI & Accessibility** | 2 | 5 | 6 | 3 | Broken Light Mode, broken Queue Clear & Shuffle, VoiceOver/Dynamic Type gaps |
| **Node.js Optional Backend** | 1 | 4 | 3 | 1 | 30s stream abort & uncaught pipe crash, `streamCache` leak, blocking `scryptSync` |
| **Architecture, Tests, CI & Config** | 0 | 2 | 6 | 3 | 0% tests on core playback/loader, god files, Swift 6 debt, URL scheme collision |

---

# Part 1: Potential Bugs & Concrete Solutions

## 1. Audio & Playback Engine (`Sources/Audio/`)

### BUG-01 · Data Race & Non-Thread-Safe `AVAssetResourceLoadingRequest` Access in `invalidate()`
- **Severity:** Critical
- **Location:** `Sources/Audio/OnlineStreamResourceLoader.swift:72-86, 180-188, 244-253, 288-307`; called from `Sources/Audio/PlaybackController.swift:508`
- **Root Cause:** `OnlineStreamResourceLoader` is `@unchecked Sendable` and serializes `AVAssetResourceLoaderDelegate` / `URLSessionDataDelegate` callbacks on `delegateQueue`. However, `invalidate()` is invoked on `@MainActor`, unlocks `lock`, and directly mutates/cancels `state.currentTask` and calls `state.loadingRequest.finishLoading()` while `delegateQueue` may simultaneously write `state.currentTask`, call `dataRequest?.respond(with:)`, or call `finishLoading()`. `AVAssetResourceLoadingRequest` is not thread-safe.
- **Solution:** Perform all `ChunkedRequestState` and `AVAssetResourceLoadingRequest` teardown strictly on `delegateQueue`:
  ```swift
  func invalidate() {
      delegateQueue.async { [self] in
          let states = Array(statesByRequestID.values)
          statesByTaskID.removeAll()
          statesByRequestID.removeAll()
          for state in states {
              state.currentTask?.cancel()
              state.currentTask = nil
              if !state.loadingRequest.isFinished && !state.loadingRequest.isCancelled {
                  state.loadingRequest.finishLoading()
              }
          }
          session.invalidateAndCancel()
      }
  }
  ```
  Once all mutable state is confined to `delegateQueue`, `lock` can also be removed.

### BUG-02 · EOF Replay Deadlock on Both Local and Online Playback
- **Severity:** High
- **Location:** `Sources/Audio/PlaybackController.swift:144-166, 403-409, 714-717`
- **Root Cause:** When a queue finishes naturally:
  1. **Online:** `handleOnlineTrackEnded()` sets `isPlaying = false` and `currentTimeSeconds = durationSeconds`, leaving `onlinePlayer.currentItem` parked at EOF. Pressing Play (`resume()`) checks `onlinePlayer.currentItem == nil` (false) and calls `onlinePlayer.play()` at EOF, producing silence.
  2. **Local:** `executeDrainAction(.stopAtEndOfQueue)` sets `activeDecoder = nil` and `currentTimeSeconds = durationSeconds`. Pressing Play (`resume()`) calls `startCurrentTrack(seekSeconds: currentTimeSeconds)` at `durationSeconds`, immediately hitting EOF and stopping again.
- **Solution:** Detect EOF in `resume()` (e.g., `let atEOF = durationSeconds > 0 && currentTimeSeconds >= durationSeconds - 0.25`):
  - Online: seek to `.zero` (`onlinePlayer.seek(to: .zero)`) and reset `currentTimeSeconds = 0` before calling `onlinePlayer.play()`.
  - Local: pass `seekSeconds: atEOF ? 0 : currentTimeSeconds` to `startCurrentTrack`.

### BUG-03 · Main-Thread Blocking Audio Decoding, File Open & Artwork Disk I/O
- **Severity:** High
- **Location:** `Sources/Audio/PlaybackController.swift:35, 538-590, 608-647, 676, 939`
- **Root Cause:** `decodeQueue` is only used in `preloadNextTrackIfAvailable`. Active local decoding (`decoder.readNextChunk(maxFrames: 16_384)` up to 4× per pass in `scheduleMoreBuffers`), `openDecoder(for:)` (bookmark resolution + `AVAudioFile` + `AudioFileOpenURL`), and `libraryStore.artworkImage(for:)` (`Data(contentsOf:)` + `UIImage(data:)`) all execute synchronously on `@MainActor`.
- **Solution:**
  - Move `CoreAudioTrackDecoder` ownership and buffer reading to a dedicated serial actor or `decodeQueue` worker; only hop to `@MainActor` to update published state (`isPlaying`, `currentTimeSeconds`, `playbackError`).
  - Pass pre-cached/downsampled artwork images (see `BUG-12`) to `MPNowPlayingInfoCenter`.

### BUG-04 · Missing `AVAudioEngineConfigurationChange` and `mediaServicesWereReset` Handling
- **Severity:** High
- **Location:** `Sources/Audio/PlaybackController.swift:167-178, 831-876`
- **Root Cause:** `PlaybackController` never observes `.AVAudioEngineConfigurationChange` or `AVAudioSession.mediaServicesWereResetNotification`. Plugging in a USB DAC, switching Bluetooth profiles, or recovering from media-server reset invalidates the `AVAudioEngine` graph. `resume()` calls `engine.start()` without reconnecting `playerNode` to `mainMixerNode`.
- **Solution:** Observe `.AVAudioEngineConfigurationChange` (rebuild graph via `configureGraphIfNeeded(for:)` and restart if `isPlaying`) and `AVAudioSession.mediaServicesWereResetNotification` (recreate/reattach nodes, reconfigure `AVAudioSession`, re-register remote commands, and resume from `currentTimeSeconds` if active).

### BUG-05 · Stale `PendingBoundary.trackIndex` After Queue Mutations During Gapless Playback
- **Severity:** High
- **Location:** `Sources/Audio/PlaybackController.swift:238-268, 689-695, 795-805`
- **Root Cause:** Once `handleEndOfDecodedTrack` queues the next track's PCM buffers into `playerNode` and appends a `PendingBoundary(trackIndex: nextIdx, ...)`, any subsequent `toggleShuffle()`, `cycleRepeatMode()`, `enqueueNext(_:)`, or `removeFromQueue(at:)` shifts `queue.activeTracks` indices while leaving `pendingBoundaries` and already-scheduled audio untouched. Crossing the boundary selects the wrong track index while playing the old track's audio.
- **Solution:** Store `trackId: UUID` (not only raw index) in `PendingBoundary`, and whenever the queue order changes while `pendingBoundaries` is non-empty (or the next scheduled track no longer matches `queue.nextTrackIndex(forAutoAdvance: true)`), either reschedule from the current playback time cleanly or track scheduled-track identity so `queue.activeTracks.firstIndex(where:)` stays accurate.

### BUG-06 · Unconditional Auto-Resume After Audio Interruptions When Already Paused
- **Severity:** High
- **Location:** `Sources/Audio/PlaybackController.swift:848-875`
- **Root Cause:** `.began` pauses if `isPlaying`, without recording whether playback was active. `.ended` with `.shouldResume` unconditionally calls `self.resume()`, starting music unexpectedly after Siri or a phone call when the user was paused.
- **Solution:** Add `private var wasPlayingBeforeInterruption = false`. Set it to `isPlaying` on `.began`; on `.ended`, only call `resume()` if `wasPlayingBeforeInterruption && options.contains(.shouldResume)`, then reset the flag to `false`.

### BUG-07 · Missing Generation Guard After `await onlinePlayer.seek(to:)`
- **Severity:** High
- **Location:** `Sources/Audio/PlaybackController.swift:378-392`
- **Root Cause:** `startOnlineTrack` checks `guard self.generation == expectedGen` on line 342, but does not re-check after `await self.onlinePlayer.seek(to: target)` (line 381). Switching tracks or calling `stop()` during the seek lets the stale task call `onlinePlayer.play()` and overwrite `isLoadingStream` / Now Playing info.
- **Solution:** Add `guard self.generation == expectedGen else { return }` immediately after `await self.onlinePlayer.seek(to: target)`.

### BUG-08 · `OnlineStreamResourceLoader` Range Math, HTTP `200 OK` Corruption & Silent Truncation
- **Severity:** High
- **Location:** `Sources/Audio/OnlineStreamResourceLoader.swift:102-116, 211-253, 275-284`
- **Root Cause:**
  1. Line 111 calculates `targetEnd = max(startOffset, startOffset + Int64(dataRequest.requestedLength) - 1)`. When `currentOffset > requestedOffset`, the true end is `dataRequest.requestedOffset + Int64(dataRequest.requestedLength) - 1`. If `requestedLength == 0`, `max(startOffset, startOffset - 1)` erroneously requests 1 byte.
  2. Line 212 accepts HTTP `200 OK` for a `Range: bytes=start-end` request where `start > 0`, feeding byte 0's payload into `dataRequest` at `startOffset` and corrupting the container.
  3. Line 252 passes `data` directly to `dataRequest?.respond(with:)` without clamping to `targetEnd`.
  4. Lines 275-283: if a chunk finishes with `bytesReceivedInCurrentChunk == 0` while `state.nextOffset <= targetEnd`, it calls `finish(state, error: nil)` instead of reporting an unexpected EOF error.
- **Solution:**
  - Compute `let requestEnd = dataRequest.requestedOffset + Int64(dataRequest.requestedLength) - 1`; finish immediately if `requestedLength <= 0` or `startOffset > requestEnd`.
  - Reject HTTP `200` when `state.nextOffset > 0` (require `206`, or slice/discard leading bytes only if strictly intentional; failing with an error is safer).
  - Clamp incoming `data` to `targetEnd - state.nextOffset + 1`.
  - If `bytesReceivedInCurrentChunk == 0` before reaching `targetEnd`, call `finish(state, error: URLError(.networkConnectionLost))`.

### BUG-09 · `URLSession` Retain Cycle & Missing Observer Teardown (`PlaybackController` / `AudioSessionMonitor`)
- **Severity:** High
- **Location:** `Sources/Audio/PlaybackController.swift:78-92, 497-516, 760-781, 831-922`; `Sources/Audio/OnlineStreamResourceLoader.swift:59`; `Sources/Audio/AudioSessionSnapshot.swift:125-170`
- **Root Cause:**
  - `OnlineStreamResourceLoader` retains itself via `URLSession(configuration:delegate:self:...)` until `invalidate()` is called. `handleOnlineFailure` clears KVO/fail observers but never clears `onlineEndObserver` or calls `onlineResourceLoader?.invalidate()`, leaking the loader and `URLSession` until the next track or `stop()`.
  - Neither `PlaybackController` nor `AudioSessionMonitor` implements `deinit` to invalidate `progressTimer`, remove `NotificationCenter` observers, or detach `MPRemoteCommandCenter` targets.
- **Solution:** Call `onlineResourceLoader?.invalidate(); onlineResourceLoader = nil` and remove `onlineEndObserver` in `handleOnlineFailure` (or reuse `teardownOnlinePlayer()`). Implement `deinit` (or an explicit `shutdown()`) on `PlaybackController` and `AudioSessionMonitor` storing command target tokens to remove them cleanly.

### BUG-10 · Playback Edge Cases: Decode Error Stall, `NaN` Seek, Ignored `.paused`, Unbounded Artwork Cache, Multichannel Drop
- **Severity:** Medium
- **Locations:**
  - `Sources/Audio/PlaybackController.swift:640-643` (decode error breaks loop without setting `isPlaying = false` or clearing `activeDecoder`)
  - `Sources/Audio/PlaybackController.swift:203-215, 774-775` (`min(Double.nan, x)` returns `x`; `max(durationSeconds, 1)` lets seek reach `1.0` on 0s tracks; online seek gets immediately overwritten by 0.25s timer until completion; local seek re-opens `AVAudioFile` on `@MainActor`)
  - `Sources/Audio/PlaybackController.swift:477-494` (`onlineRateObs` ignores `.paused`, leaving `isPlaying == true` on external pause/AirPlay disconnect)
  - `Sources/Audio/PlaybackController.swift:46, 518-534` (`remoteArtworkCache: [URL: UIImage]` grows without bound)
  - `Sources/Audio/GaplessPCMDecoder.swift:332-353` (multichannel branch copies only channels `0` and `1`, discarding center/LFE/surround vocals in 5.1/7.1 files)
  - `Sources/Audio/PlaybackQueue.swift:73-105` (`toggleShuffle()` and `remove(at:)` filter by `Track.id`, corrupting queues containing duplicate tracks)
- **Solutions:**
  - On decode error: stop `playerNode`, clear `activeDecoder`/`pendingBoundaries`, set `isPlaying = false`, update Now Playing.
  - In `seek(to:)`: guard `seconds.isFinite`, clamp to `0...max(0, durationSeconds)`, track a `pendingOnlineSeekTarget` until the seek completion handler fires, and seek existing `activeDecoder` + `playerNode.stop()` instead of reopening bookmarks.
  - Handle `case .paused:` in `onlineRateObs` (`isLoadingStream = false; isPlaying = false; updateNowPlayingInfo()`).
  - Replace `remoteArtworkCache` with `NSCache<NSURL, UIImage>` with `countLimit` and `totalCostLimit`.
  - Downmix >2 channels using standard ITU-R BS.775 coefficients (or `AVAudioConverter` to stereo Float32).
  - Wrap queue items in a `QueueItem(entryId: UUID, track: Track)` so duplicate tracks have distinct queue identities.

---

## 2. Local Library & Tag Parsing (`Sources/Library/`, `Sources/Models/`)

### BUG-11 · Parent Folder Security-Scoped Access Revoked Before Indexing Child Files
- **Severity:** Critical
- **Location:** `Sources/Library/LibraryStore.swift:171-197`
- **Root Cause:** `scanFolder` wraps only `FileManager.default.enumerator(...)` inside `BookmarkStore.withScopedAccess(to: url)` and exits the scope before looping through `audioURLs` to call `indexSingleFile` (`BookmarkStore.makeBookmark` + `AudioTagReader.read`). On physical iOS devices (Files/iCloud/USB), revoking the parent folder's scope denies access to enumerated child URLs, causing `indexSingleFile` to silently return `nil` on every file.
- **Solution:** Wrap both the enumeration and the entire indexing loop inside a single `await BookmarkStore.withScopedAccess(to: url) { scopedRoot in ... }`.

### BUG-12 · Uncached Synchronous Disk I/O & Full-Resolution Image Decoding on `@MainActor`
- **Severity:** Critical
- **Location:** `Sources/Library/LibraryStore.swift:60-65`; called on every render in `NowPlayingView.swift`, `LibraryView.swift`, `ExploreSearchView.swift`, `PlaybackController.swift:939`
- **Root Cause:** `artworkImage(for:)` performs uncached `Data(contentsOf:)` + `UIImage(data:)` synchronously on `@MainActor` every time a SwiftUI body evaluates (including 4×/sec timer ticks in `NowPlayingView` and every recycled list row).
- **Solution:** Add an `NSCache<NSString, UIImage>` (keyed by `"\(fileName)@\(pixelSize)"`), downsample via `CGImageSourceCreateThumbnailAtIndex` on a background task, and expose an async loader / cached lookup for `ArtworkView`.

### BUG-13 · `rescanFolders()` Index-Out-Of-Bounds Crash, Re-entrancy Race & Ghost Tracks
- **Severity:** High
- **Location:** `Sources/Library/LibraryStore.swift:74-149`
- **Root Cause:**
  1. `rescanFolders()` loops `for idx in folders.indices` across `await scanFolder(...)`. Calling `removeFolder(_:)` while suspended shrinks `folders` and traps with an index-out-of-range crash.
  2. Neither `importURLs` nor `rescanFolders` guards `guard !isScanning else { return }`, allowing overlapping scans to clobber `isScanning`/`scanStatus`.
  3. `rescanFolders()` only appends new files; deleted/moved files remain in `tracks` forever.
- **Solution:** Guard `!isScanning`, snapshot `let snapshotFolders = folders` and look up by `folder.id` when updating refreshed bookmarks, and reconcile each folder's discovered `relativePath` set against existing tracks with `folderBookmarkId == folder.id` to prune deleted files (and remove unreferenced `.img` artwork).

### BUG-14 · Folder Deduplication Creates Orphaned `folderBookmarkId`s
- **Severity:** High
- **Location:** `Sources/Library/LibraryStore.swift:91-96`
- **Root Cause:** `importURLs` skips appending `folder` if `folders.contains(where: { $0.displayName == folder.displayName })`, yet passes the discarded `folder.id` to `scanFolder`. Resulting tracks have a `folderBookmarkId` referencing no stored `ImportedFolder` and cannot be deleted by `removeFolder(_:)`. Matching by `displayName` also collides distinct folders with the same name.
- **Solution:** Deduplicate by canonical/standardized URL (or resolved bookmark path) and reuse the existing folder's `id` (`let targetFolderId = existing?.id ?? folder.id`) when re-importing an already-tracked folder.

### BUG-15 · `AudioTagReader` ID3v2.3 Extended Header Off-by-4 & MP4 `Data` Slice Crash
- **Severity:** High
- **Location:** `Sources/Library/AudioTagReader.swift:268-271, 494-520`
- **Root Cause:**
  1. In ID3v2.3, the 4-byte extended header size field **excludes** the 4 size bytes themselves (unlike ID3v2.4). `pos += max(4, extSize)` skips 4 bytes too few, corrupting frame alignment for all ID3v2.3 files with extended headers.
  2. `findMP4FreeformValue` mixes `data.range(of:)` indices (relative to `data.startIndex`) with `data.count` instead of `data.endIndex`, crashing if callers pass a `Data` slice with `startIndex > 0`.
- **Solution:** For ID3v2.3 (`major == 3`), advance `pos += 4 + extSize`; for ID3v2.4 (`major == 4`), decode synchsafe size and advance `pos += max(4, extSize)`. Replace `data.count` with `data.endIndex` throughout `findMP4FreeformValue` (or normalize slice indexing).

### BUG-16 · Destructive Store Overwrite on Decode Failure, Stale Bookmarks in `history.json`, & Path/Format Gaps
- **Severity:** Medium
- **Locations:**
  - `Sources/Library/LibraryStore.swift:270-285` & `Sources/Library/ListeningHistoryStore.swift:94-107`: Silent `try?` on `load()` leaves arrays empty on a decode error; the next `save()` permanently destroys `library.json` / `history.json`. Both also perform synchronous JSON I/O on `@MainActor`.
  - `Sources/Library/ListeningHistoryStore.swift:57-74`: Embeds full `Track` structs (with `bookmarkData` and `embeddedLyrics`) in `history.json`; stale local bookmarks updated in `LibraryStore` are never synced to history, and `prefix(maxEntries)` by recency can evict all-time top tracks.
  - `Sources/Library/LibraryStore.swift:60-70, 151-160, 188-191`: `artworkURL` doesn't sanitize `fileName` (`URL(fileURLWithPath: fileName).lastPathComponent`); `removeFolder`/`removeTrack` leak unreferenced `.img` files; `replacingOccurrences(of: rootPath, ...)` breaks on `/var` vs `/private/var` symlinks and replaces all occurrences instead of prefix only.
  - `Sources/Library/AudioTagReader.swift:77, 108, 248, 262`: 4 MB prefix cap misses EOF `moov` ReplayGain atoms and >4 MB ID3v2 artwork; copies 4 MB `Data` into `[UInt8]`; ignores ID3v2 unsynchronization flag (`flags & 0x80`).
  - `Sources/Models/Track.swift:36-47`: `AudioFileFormat.supportedExtensions` (`["flac", "mp3", "m4a"]`) excludes `wav`, `aif`, `aiff`, `mp4`, `aac` even though `from(fileExtension:)` supports them.
- **Solutions:**
  - On decode failure, back up the unreadable file (`library.json.corrupt.<timestamp>`) and surface `lastError` instead of silently overwriting. Move JSON encoding/writing to a serial background I/O actor.
  - Store lightweight track references (or refresh local `Track` from `LibraryStore` by `relativePath` before playback) and strip `embeddedLyrics` from `history.json`.
  - Use `resolvingSymlinksInPath()` for `relativePath` prefix stripping, sanitize artwork filenames with `lastPathComponent`, garbage-collect orphaned `.img` files after folder/track removal, and align `supportedExtensions` with `from(fileExtension:)`.

---

## 3. Online Streaming, Auth & Security (`Sources/Online/`, `Sources/Backend/`)

### BUG-17 · Overly Permissive `WKWebView` Navigation & Substring Cookie/Domain Matching (`YouTubeAuth`)
- **Severity:** High
- **Location:** `Sources/Online/YouTubeAuth.swift:109-123, 189-191, 200-216, 229-231`
- **Root Cause:**
  - `decidePolicyFor` allows **any** `https://` host with zero allowlist.
  - Host check `host.hasSuffix("youtube.com")` matches `evilyoutube.com`.
  - `checkCookies` matches `SAPISID` / `__Secure-3PAPISID` without checking `cookie.domain` or `cookie.isSecure`.
  - `saveCookies` filters with `domain.contains("youtube.com") || domain.contains("google.com")` (matches `google.com.evil.tld`) and sweeps unrelated Google cookies into InnerTube requests.
- **Solution:** Enforce a strict HTTPS host helper (`host == domain || host.hasSuffix(".\(domain)")`) against an explicit Google/YouTube auth allowlist (`accounts.google.com`, `music.youtube.com`, `youtube.com`, `google.com`, `gstatic.com`, `googleusercontent.com` as needed), and verify `cookie.isSecure` plus exact/dot-prefixed `.youtube.com` / `.google.com` domain before capturing or persisting cookies.

### BUG-18 · Missing Origin & Frame Validation in Spotify WebView Login & Hidden Token Harvester
- **Severity:** High
- **Location:** `Sources/Online/SpotifyWebAuth.swift:91-104, 143-145, 491-499, 561-567`; `Sources/Online/SpotifyWebLoginView.swift:52-65`
- **Root Cause:**
  - `isAllowedWebViewNavigation` permits **every** `https://` host, plus `about:` in main frame and `blob:`/`data:` in subframes.
  - `checkForSessionCookie` grabs the first `sp_dc` cookie without checking `cookie.domain` (`spotify.com`/`.spotify.com`) or `cookie.isSecure`.
  - `harvestViaWebView` injects `hookScript` with `forMainFrameOnly: false` into every frame on every origin, and `SpotifyHarvestHandler.userContentController(_:didReceive:)` never checks `message.frameInfo.isMainFrame` or `message.frameInfo.securityOrigin.host == "open.spotify.com"`. Any third-party iframe can spoof a bearer token and `clientId`.
- **Solution:** Allowlist Spotify + OAuth IdP hosts (Apple/Google/Facebook auth domains if login supports SSO, otherwise Spotify hosts), set `forMainFrameOnly: true` for `hookScript`, validate `message.frameInfo.isMainFrame && message.frameInfo.securityOrigin.host == "open.spotify.com"` in `didReceive`, and validate `cookie.domain` + `cookie.isSecure` in `checkForSessionCookie`.

### BUG-19 · Bearer Token Exfiltration Risk via Unvalidated Absolute URLs (`SpotifyAccountStore`)
- **Severity:** High
- **Location:** `Sources/Online/SpotifyOAuth.swift:283-291, 716-725, 744-755, 769-776`
- **Root Cause:** `get(_ pathOrURL:)` and `webGet(_ path:)` accept any `http*` string (including server-returned pagination `next` URLs in `pagedTracks`) and immediately attach `Authorization: Bearer <token>` (and `Client-Token`). A tampered or unexpected `next` URL (or `http://` downgrade) exfiltrates Spotify tokens.
- **Solution:** Enforce a strict URL guard before attaching headers:
  ```swift
  guard let url = URL(string: text),
        url.scheme?.lowercased() == "https",
        url.host?.lowercased() == "api.spotify.com"
  else {
      throw SpotifyAccountError.invalidURL
  }
  ```

### BUG-20 · Unsynchronized Data Race on `backendBaseURL` / `backendToken` in `YouTubeMusicClient`
- **Severity:** High
- **Location:** `Sources/Online/YouTubeMusicClient.swift:68-85, 236, 267, 295, 363-366, 438, 467`; written from `Sources/Backend/AuthStore.swift:32, 74, 80`
- **Root Cause:** `YouTubeMusicClient` is `@unchecked Sendable`. `backendBaseURL` and `backendToken` are mutated on `@MainActor` and read concurrently from async background tasks without any lock (unlike `cachedVisitorData` which uses `visitorLock`).
- **Solution:** Guard `(backendBaseURL, backendToken)` with `OSAllocatedUnfairLock` (iOS 16+) or an `NSLock`, taking an atomic snapshot tuple at the start of each method.

### BUG-21 · Ignored Cancellation & Unbounded Sequential Fallback Storm (`resolveAudioStream`)
- **Severity:** High
- **Location:** `Sources/Online/YouTubeMusicClient.swift:353-356, 361-432`
- **Root Cause:** `resolveAudioStream` iterates sequentially over 8 `streamClients` (15s POST + up to 3×8s probes each = ~322s worst-case) with zero `Task.checkCancellation()` checks, and `catch` blocks swallow `CancellationError` / `URLError.cancelled`, causing rapid track skipping to spawn lingering background request storms and trigger YouTube rate limits.
- **Solution:** Call `try Task.checkCancellation()` at the top of both the client loop and candidate-probe loop, and explicitly rethrow `CancellationError` (and `URLError.cancelled` when `Task.isCancelled`) instead of swallowing them in `catch`.

### BUG-22 · Main-Thread Blocking Password Hashing & Broken `isBusy` in `AuthStore`
- **Severity:** High
- **Location:** `Sources/Backend/AuthStore.swift:14, 35-64`; `Sources/Backend/LocalAuth.swift:19, 47-53`; `Sources/Backend/LoginView.swift:95-107`
- **Root Cause:** `login` and `register` execute 20,000 SHA-256 rounds (with 20,000 `Data` allocations) synchronously on `@MainActor` and never set `isBusy = true`, freezing the UI and allowing duplicate submissions.
- **Solution:** Bracket `login`/`register` with `guard !isBusy else { return }; isBusy = true; defer { isBusy = false }`, run key derivation off the main actor via `Task.detached(priority: .userInitiated)`, and migrate new accounts to versioned PBKDF2-HMAC-SHA256 (`CCKeyDerivationPBKDF`).

### BUG-23 · Security, Privacy & Reliability Hardening (Keychain, `AppLog`, `SpotifyImport`, Coalescing, OAuth)
- **Severity:** Medium
- **Locations & Fixes:**
  1. **Keychain accessibility & non-atomic writes** (`KeychainTokenStore.swift:20-24`, `LocalAuth.swift:140-148`, `SpotifyOAuth.swift:385-389`, `SpotifyWebAuth.swift:52-56`, `YouTubeAuth.swift:63-67`): Switch `kSecAttrAccessibleAfterFirstUnlock` → `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` (matching the "this iPhone only" claim), use `SecItemUpdate` with fallback to `SecItemAdd` instead of `SecItemDelete` + unchecked `SecItemAdd`, and log non-success `OSStatus`.
  2. **`AppLog` redaction gaps & race conditions** (`Sources/Online/AppLog.swift:194, 272-299, 398-409, 460-462, 511-516`; `YouTubeMusicClient.swift:549`):
     - `cookieRegex` stops at the first `;`, leaking all subsequent cookies in multi-cookie headers (`LOGIN_INFO`, `SIDCC`, `__Secure-3PSIDTS`, etc.). Redact entire `Cookie:` / `Set-Cookie:` header lines.
     - Add patterns for `client-token:`, `password=`, `code=`, `code_verifier=`, `client_secret=`, `x-goog-visitor-id:`, URL `#` fragments, and `rechord://` callback URLs. Stop logging `visitorData` prefix.
     - Gate `print(entry.line)` behind `#if DEBUG` and apply `FileProtectionType.completeUntilFirstUserAuthentication` to `diagnostics.log`.
     - Replace per-append unstructured `Task { @MainActor }` + full array copy with a coalesced dirty-flag publisher and monotonic generation check (preventing out-of-order snapshots or `loadPersistedLogsAsync` resurrecting cleared logs).
  3. **Unchecked `SecRandomCopyBytes`** (`LocalAuth.swift:42`, `SpotifyOAuth.swift:132`): Verify `status == errSecSuccess` instead of discarding it (`_ = ...`).
  4. **Weak Spotify URL host check & path injection** (`SpotifyImportService.swift:74-99`): Require `https`/`http` scheme, exact/subdomain `spotify.com` host (not `.contains("spotify.com")`), and validate `id` matches `^[A-Za-z0-9]+$`.
  5. **Missing in-flight coalescing & 401 token wipe** (`SpotifyWebAuth.swift:536-612`, `SpotifyOAuth.swift:757-788`, `YouTubeMusicClient.swift:516-555`): Store an in-flight `Task` to coalesce concurrent WebView harvests, OAuth refreshes, and `visitorData` fetches; wrap `harvestViaWebView` in `withTaskCancellationHandler` so cancelled callers tear down the hidden `WKWebView` immediately; on OAuth 401 in `SpotifyAccountStore.get`, attempt one forced refresh before calling `disconnect()`.
  6. **OAuth callback & path injection** (`SpotifyOAuth.swift:166-179, 416-453, 689`): Validate callback `scheme`/`host`/`path` and `!expectedState.isEmpty`; reject re-entrant `SpotifyAuthSession.authorize` calls while a continuation is active; sanitize playlist `id` against `/`.
  7. **`URLSession.shared` disk/cookie leakage**: Use `.ephemeral` `URLSessionConfiguration` for authenticated Spotify/YouTube/Backend clients so tokens and API payloads aren't cached to `Cache.db` or shared cookies.

---

## 4. SwiftUI UI, Navigation & Accessibility (`Sources/UI/`)

### BUG-24 · "Clear" Queue Button Does Not Clear the Queue
- **Severity:** Critical
- **Location:** `Sources/UI/NowPlayingView.swift:492-495`, `Sources/UI/QueueView.swift:67-69`, `Sources/Audio/PlaybackController.swift:217-236`
- **Root Cause:** Tapping **Clear** calls `playback.stop()` and dismisses the queue view, but `PlaybackController.stop()` never empties `queue`. The tracks and MiniPlayer stay populated.
- **Solution:** Add `public func clearQueue()` to `PlaybackController` calling `stop()` followed by `queue.setQueue([])` and `updateNowPlayingInfo()`, and invoke `playback.clearQueue()` from the **Clear** button.

### BUG-25 · Hidden Tabs Exposed to VoiceOver & Duplicate Cold-Launch Network Requests
- **Severity:** Critical
- **Location:** `Sources/UI/ContentView.swift:77-115`; `Sources/UI/ExploreSearchView.swift:113-117, 584-588`
- **Root Cause:**
  1. `.opacity(0)` + `.allowsHitTesting(false)` do not hide inactive tabs from the accessibility tree, exposing all 4 tabs simultaneously to VoiceOver and UI tests.
  2. Both `HomeFeedView` and `ExploreCatalogView` are mounted simultaneously on launch and run `.task`, firing duplicate `YouTubeMusicClient.shared.fetchHomeShelves()` calls on startup.
- **Solution:** Add `.accessibilityHidden(selectedTab != .<tab>)` to each tab view; share a single cached `HomeShelvesStore` / view model in `AppModel` (or gate `ExploreCatalogView`'s load until `selectedTab == .explore`).

### BUG-26 · Broken Light Mode Across All Main Screens (Invisible Navigation Chrome)
- **Severity:** High
- **Location:** `Sources/UI/LibraryView.swift:32, 167, 206, 268, 466, 631, 671, 799, 829`; `Sources/UI/ExploreSearchView.swift:101, 157, 396, 575, 646, 743`; `Sources/UI/SpotifyLibraryView.swift:50, 98, 168, 666`; `Sources/UI/ArtworkView.swift:50-58`
- **Root Cause:** Settings enables `Light` / `System` theme modes and sets `.preferredColorScheme`, but all main screens ignore `@Environment(\.rechordPalette)` and hardcode `ReChordTheme.background` (`#000000`), `ReChordTheme.surfaceElevated`, and `.foregroundStyle(.white)`. System `NavigationStack` back buttons and titles render dark ink on black.
- **Solution:** Replace all static `ReChordTheme.*` color references and hardcoded `.white` foregrounds in views with `@Environment(\.rechordPalette)` tokens (`palette.background`, `palette.surfaceContainerHigh`, `palette.onBackground`, `palette.onSurfaceVariant`).

### BUG-27 · Background Spotify Matching Corrupts Unrelated Queues & Loses Progress on Back Navigation
- **Severity:** High
- **Location:** `Sources/UI/SpotifyLibraryView.swift:671-673, 810-885`
- **Root Cause:** `backgroundMatchTask` continues running if the user plays a different track elsewhere, then injects up to 24 tracks directly after the unrelated current track. Conversely, because it waits for all 4 batches before enqueuing anything, navigating back cancels `.onDisappear` and discards every track already matched.
- **Solution:** Move Spotify queue-matching orchestration into `AppModel`/`PlaybackController` scoped to `playback.generation` (auto-cancelling only when a new track/queue starts, not on view navigation) and enqueue each matched batch incrementally in order.

### BUG-28 · Uncancelled Concurrent Search & Mood Tasks Overwrite Fresh Results
- **Severity:** High
- **Location:** `Sources/UI/ExploreSearchView.swift:414-422, 605-615, 669-682, 800, 826, 852-863`
- **Root Cause:** Every mood tap and search trigger spawns an untracked `Task`. Clearing search or deselecting a mood does not cancel in-flight requests, allowing late responses to overwrite cleared or newer results.
- **Solution:** Store `@State private var searchTask: Task<Void, Never>?` and `@State private var moodTask: Task<Void, Never>?`, cancel the previous task before starting a new one or clearing state, and check `!Task.isCancelled` before mutating state.

### BUG-29 · Broken Shuffle & Play Queue Semantics
- **Severity:** High
- **Location:** `Sources/UI/LibraryView.swift:280-303, 726-743`; `Sources/Audio/PlaybackQueue.swift:48-67`
- **Root Cause:**
  1. **Shuffle** enables shuffle and calls `playback.play(tracks: filteredTracks, startingAt: 0)`. Because `PlaybackQueue.setQueue` pins `tracks[startAt]` at index 0, Shuffle always plays the first track.
  2. **Play** never disables shuffle if it was previously toggled on.
- **Solution:** Add explicit `playShuffled(tracks:)` (sets `isShuffled = true` and picks `Int.random(in: tracks.indices)`) and `playInOrder(tracks:startingAt:)` (sets `isShuffled = false` before `setQueue`) on `PlaybackController`.

### BUG-30 · `NowPlayingView` Layout Overflow, Stale Scrub Value, Main-Thread Palette Race & Nested Buttons
- **Severity:** High
- **Location:** `Sources/UI/NowPlayingView.swift:176, 214-227, 259-268, 351-363, 526-561, 627-643`
- **Root Cause:**
  1. Hardcoded `.frame(height: 390)` artwork in a non-scrolling `VStack` clips controls off-screen on iPhone SE / landscape / Split View.
  2. `scrubValue` isn't reset when `currentTrack?.id` changes, allowing an accidental tap to seek a new track to the prior track's timestamp.
  3. `updatePalette` re-fetches remote artwork via `URLSession.shared` and runs `CGContext` pixel sampling on `@MainActor`; `try?` swallows `CancellationError` and falls through to `palette = .fallback`, flashing the backdrop on fast skips.
  4. Conditional `.sheet(isPresented:)` can present a blank sheet if `currentTrack` becomes `nil`; inline queue nests a remove `Button` inside a row `Button`.
- **Solution:** Size artwork responsively with `GeometryReader` (e.g., `min(geo.size.width - 48, geo.size.height * 0.44)`), reset `scrubValue` in `.onChange(of: playback.currentTrack?.id)`, extract palette off `@MainActor` checking `guard !Task.isCancelled else { return }`, use `.sheet(item:)`, and place the remove button as a sibling `HStack` button next to the row tap button.

### BUG-31 · Additional UI, History & Accessibility Bugs
- **Severity:** Medium
- **Locations & Fixes:**
  1. **Listening History coupled to `ContentView.onChange`:** `ContentView.swift:145-149` misses repeated plays of the same track (Repeat One / restart) and records plays for tracks that immediately fail to resolve. Move history recording to a callback in `PlaybackController` fired once playback actually starts (`isPlaying` transitions to `true` for a new playback session).
  2. **Missing Local Search Bar:** `LocalMusicView` (`LibraryView.swift:246, 250`) wires `@State searchText` into `libraryStore.search(query:)` with no `.searchable` or `TextField`. Add a search bar or remove dead state.
  3. **`nil == nil` row highlight:** `ExploreSearchView.swift:497, 777` compares `playback.currentTrack?.youtubeVideoId == track.youtubeVideoId` without guarding `!= nil`. Compare `track.youtubeVideoId != nil && ...`.
  4. **Duplicate `ForEach` IDs in Queue:** `NowPlayingView.swift:524` & `QueueView.swift:34` use `id: \.element.id`; switch to `QueueItem.entryId` (or `\.offset`).
  5. **2,000-line selectable `Text` in Settings:** `AudioSettingsView.swift:182-188` joins and renders up to 2,000 lines in one `Text` on every log update. Render via `LazyVStack` of recent lines (e.g., last 200 visible, full export via `ShareLink`).
  6. **Dynamic Type & VoiceOver gaps:** `ReChordTheme.swift:249-265` ignores `relativeTo` (use `@ScaledMetric` or `.font(.system(relativeTo:))` helper); `SharedComponents.swift:590-600` `ReChordThinSlider.accessibilityAdjustableAction` must invoke `onEditingChanged(true)`/`onEditingChanged(false)`; add `.accessibilityLabel` to all icon-only controls in `NowPlayingView` and `ExploreSearchView`; honor `rechordReduceAnimation` on `NowPlayingView.swift:213, 253`.

---

## 5. Optional Node.js Backend (`backend/`)

### BUG-32 · Audio Stream Proxy Aborts at 30s & Can Crash Process on Unhandled Stream Error
- **Severity:** Critical
- **Location:** `backend/src/app.js:174-192`
- **Root Cause:** `handleStream` passes `signal: AbortSignal.timeout(30000)` to `streamFetch` and executes `Readable.fromWeb(upstream.body).pipe(res)` without error listeners or client-disconnect cleanup. The 30s timeout kills active body streaming mid-song, and any upstream abort/error on the piped stream can throw an uncaught exception crashing Node.js.
- **Solution:** Replace `.pipe(res)` with `pipeline(Readable.fromWeb(upstream.body), res)` from `node:stream/promises`, attach an `AbortController` aborted on `req.on('close')` / `res.on('close')`, and apply the 30s timeout only to fetching headers (clearing the timer once headers arrive).

### BUG-33 · Unbounded `streamCache` Memory Leak
- **Severity:** High
- **Location:** `backend/src/app.js:80, 135, 163`
- **Root Cause:** `streamCache` (`Map`) inserts entries on every resolve/stream and never sweeps expired entries or caps size, leaking memory indefinitely.
- **Solution:** Cap size (e.g., max 500 entries with FIFO/LRU eviction via `Map` insertion order) and prune expired entries periodically or on insert.

### BUG-34 · Blocking `scryptSync` DoS, Zero Rate Limiting & Login Timing Side-Channel
- **Severity:** High
- **Location:** `backend/src/auth.js:9-21`; `backend/src/app.js:101-125`
- **Root Cause:**
  1. `crypto.scryptSync` blocks the Node.js event loop on every login/register.
  2. No rate limiting exists on `/api/auth/login` or `/api/auth/register`.
  3. `handleLogin` short-circuits `verifyPassword` when `!user`, enabling email enumeration via response latency.
- **Solution:** Convert `hashPassword`/`verifyPassword` to async `util.promisify(crypto.scrypt)`, always verify against a dummy hash when `!user`, and add per-IP sliding-window rate limiting on auth routes.

### BUG-35 · Untrusted `Host` / `X-Forwarded-Proto` Injection, Query-String JWTs & Validation Gaps
- **Severity:** High / Medium
- **Locations:**
  - `backend/src/app.js:198-199`: Builds `baseUrl` from unvalidated `X-Forwarded-Proto` and `Host` headers when `PUBLIC_BASE_URL` is unset. Validate `forwardedProto` against `http`/`https` (and only trust forwarded headers behind an explicit `TRUST_PROXY=true` flag) and sanitize `Host`.
  - `backend/src/app.js:153`: Accepts `?token=` in query strings (leaks JWTs to proxy/access logs). Accept `Authorization: Bearer` only.
  - `backend/src/app.js:67`: Remove hardcoded fallback `jwtSecret: 'test-secret-test-secret'` in `createServer` — throw if `jwtSecret` is missing or `< 32` chars.
  - `backend/src/app.js:230-232`: Apply the same `/^[A-Za-z0-9_-]{6,20}$/` `videoId` regex to `/api/ytmusic/radio` as `/api/ytmusic/resolve`.
  - `backend/src/spotify.js:24-30`: Replace `host.includes('spotify.com')` with exact/subdomain check (`host === 'spotify.com' || host.endsWith('.spotify.com')`) and validate `id` matches `/^[A-Za-z0-9]+$/`.

---

# Part 2: Architectural & Structural Technical Debt & Solutions

### TD-01 · Monolithic "God Files" & Missing Protocol Boundaries
- **Evidence:** The top 12 source files average **740+ lines** and mix UI, state management, network I/O, Keychain access, and parsing in single concrete classes:
  - `Sources/Online/YouTubeMusicClient.swift` (1,047 lines)
  - `Sources/UI/SpotifyLibraryView.swift` (1,000 lines)
  - `Sources/Audio/PlaybackController.swift` (849 lines)
  - `Sources/UI/ExploreSearchView.swift` (811 lines)
  - `Sources/UI/LibraryView.swift` (780 lines)
  - `Sources/Online/SpotifyWebAuth.swift` (731 lines)
  - `Sources/Online/SpotifyOAuth.swift` (724 lines)
  - `Sources/Library/AudioTagReader.swift` (715 lines)
  - `Sources/UI/NowPlayingView.swift` (640 lines)
  - `Sources/Online/AppLog.swift` (623 lines)
  - `Sources/UI/SharedComponents.swift` (613 lines)
  - `Sources/UI/ReChordTheme.swift` (560 lines)
- **Impact:** Impossible to unit-test `PlaybackController`, `LibraryStore`, or auth stores without real hardware audio sessions, `URLSession`, Keychain, or `WKWebView`; high merge-conflict surface during UI port phases.
- **Solution:** Introduce thin protocols (`AudioStreamingClient`, `LocalAudioEngine`, `BookmarkResolving`, `KeychainStoring`, `HTTPTransport`) and split monoliths along responsibility boundaries:
  - Split `PlaybackController` into `LocalGaplessEngine`, `OnlineAVPlayerEngine`, `NowPlayingBridge`, and thin `PlaybackController` coordinator.
  - Split `ExploreSearchView.swift` into `HomeFeedView.swift`, `ExploreCatalogView.swift`, `SearchCatalogView.swift`.
  - Split `YouTubeMusicClient.swift` into `InnerTubeClient.swift`, `InnerTubeParsers.swift`, `StreamResolver.swift`.

### TD-02 · Swift 6 & Strict Concurrency Debt
- **Evidence:** `project.yml:15` sets `SWIFT_VERSION: "5.0"` with no `SWIFT_STRICT_CONCURRENCY`. Four core types rely on `@unchecked Sendable` (`OnlineStreamResourceLoader`, `YouTubeMusicClient`, `AppearanceSettings`, `AppLog`), and `PlaybackController.preloadNextTrackIfAvailable` transfers non-`Sendable` `CoreAudioTrackDecoder` across `decodeQueue` → `@MainActor`.
- **Impact:** Compiler hides real data races (`BUG-01`, `BUG-20`) and will fail under Swift 6 language mode.
- **Solution:** Enable `SWIFT_STRICT_CONCURRENCY: targeted` (then `complete`) in `project.yml`; isolate `AppearanceSettings` to `@MainActor`; protect `YouTubeMusicClient` mutable state with `OSAllocatedUnfairLock` or convert to an `actor`; confine `OnlineStreamResourceLoader` state to `delegateQueue`; make decoder creation/reading live inside a dedicated audio-decoding actor.

### TD-03 · Design System Drift & Dead UI Code
- **Evidence:**
  - `Sources/UI/QueueView.swift` (75 lines) is completely unused (dead code).
  - Phase 1 built 10 reusable components in `Sources/UI/SharedComponents.swift` (`SquirclePillShape`, `ReChordCard`, `ReChordShelfCard`, `ReChordShimmerBlock`, `ReChordSongRowSkeleton`, `ReChordShelfSkeleton`, `ReChordPillButton`, `ReChordChip`, `ReChordSegmentedControl`, `ReChordThinSlider`), yet **zero** of them are used outside previews.
  - Main screens hardcode dark colors instead of consuming `ReChordPalette` (`BUG-26`), and `ExploreCatalogView` duplicates `HomeFeedView`'s exact `fetchHomeShelves()` data.
  - `ContentView`, `AudioSettingsView`, and `ReChordApp` hold global `@Observable` singletons (`AppearanceSettings.shared`, `AppLog.shared`, `YouTubeAuth.shared`) inside `@State`.
- **Solution:** Delete or rebuild `QueueView.swift` per Phase 6; adopt `SharedComponents` & `@Environment(\.rechordPalette)` incrementally as Phases 2.5–10 land; pass singletons via plain `let` / `@Bindable` or `@Environment`; remove decorative non-functional controls (`NowPlayingView` grabber without drag-dismiss, static `ellipsis` icon in `HomeFeedView.recentsSection`).

### TD-04 · Critical Test Coverage Gaps & Flaky UI Smoke Test
- **Evidence:**
  - **0% unit test coverage** on `PlaybackController`, `OnlineStreamResourceLoader`, `LibraryStore` (stateful methods), `ListeningHistoryStore` (stateful methods), `BookmarkStore`, `KeychainTokenStore`, `AuthStore`, `BackendClient`, and `YouTubeAuth`.
  - `Tests/ReChordUITests/ReChordSmokeUITests.swift` has 17 hardcoded `sleep(...)` calls (~37s), hits live YouTube/Spotify networks, and wraps almost all checks in `if element.waitForExistence(...)` **without `XCTAssertTrue`**, enabling silent false-positive passes.
- **Solution:**
  - Add protocol-backed unit tests for `PlaybackController` (play/pause/stop/clearQueue/EOF-replay/shuffle/interruption/generation guard), `OnlineStreamResourceLoader` (mock `URLProtocol`: 206 chunking, 200 rejection, range clamping, invalidate), and `LibraryStore`/`ListeningHistoryStore` (temp directory import/rescan/prune/corrupt JSON recovery).
  - Add a launch argument (e.g., `-RECHORD_UI_TEST_MOCKS`) for `ReChordUITests` to serve deterministic offline fixtures, replace `sleep` with `waitForExistence(timeout:)`, and convert silent `if` checks into `XCTAssertTrue`.

### TD-05 · Dormant Dual-Backend Architecture & Client/Server Drift
- **Evidence:** `README.md:18` notes the app does not use or need `backend/`, and `AuthStore` passes `nil` to `configureBackend`. Meanwhile, `backend/src/ytmusic.js` has drifted behind `Sources/Online/YouTubeMusicClient.swift` (lacking `VISIONOS`, `visitorData`, chunked Range streaming, and duration fixes), while `Sources/Backend/BackendClient.swift` and `Info.plist`'s `NSAllowsLocalNetworking` remain shipped in the binary.
- **Solution:** Decide explicitly:
  - **Option A (Archive/Remove):** If the app is permanently on-device only, remove `BackendClient.swift` wiring + `NSAllowsLocalNetworking` and archive `backend/` into a separate repo/branch.
  - **Option B (Maintain):** Extract shared InnerTube client definitions into a single JSON spec consumed by both Swift and Node.js and fix `BUG-32`–`BUG-35`.

### TD-06 · Fragile Reverse-Engineered APIs & Private Apple APIs
- **Evidence:**
  - Hardcoded Spotify GraphQL persisted-query SHA-256 hashes and YouTube InnerTube client versions (`WEB_REMIX`, `VISIONOS`, `IOS`, `ANDROID_VR`) break silently whenever upstream rotates hashes/clients.
  - Undocumented `WKNavigationActionPolicy(rawValue: allow.rawValue + 2)` (`SpotifyWebLoginView.swift:41`, `SpotifyWebAuth.swift:454`, `YouTubeAuth.swift:179`) and `"AVURLAssetHTTPHeaderFieldsKey"` (`PlaybackController.swift:354`) risk breakage across iOS upgrades and block App Store distribution.
- **Solution:** Centralize all InnerTube client configs and Spotify GraphQL operation hashes into dedicated versioned configuration structs with explicit diagnostic error reporting in `AppLog` when upstream returns `400`/`403`/`PersistedQueryNotFound`. Guard private API usage behind clearly documented helper wrappers with documented fallbacks (`URLProtocol`/resource loader for headers, universal-link navigation interception).

### TD-07 · Persistence Scalability & Unversioned JSON Schemas
- **Evidence:** `LibraryStore` and `ListeningHistoryStore` serialize entire libraries (including `bookmarkData` and `embeddedLyrics`) as monolithic JSON files on `@MainActor` with no `schemaVersion` field, recompute `albums`/`artists` grouping & sorting on every SwiftUI body read (`LibraryStore.swift:41-47`), and never clean up orphaned `.img` artwork files.
- **Solution:** Add a `schemaVersion` wrapper to persisted JSON (or migrate to SQLite/GRDB/SwiftData if libraries exceed ~5,000 tracks), cache derived `albums`/`artists` invalidated only on `tracks` mutation, move `embeddedLyrics` out of the index JSON (load lazily on demand), and add an artwork garbage-collection pass after removals.

### TD-08 · Custom URL Scheme Collision, CI Supply-Chain & License Attribution Hygiene
- **Evidence:**
  - **URL scheme collision:** Both `ReChord` (`com.music.rechord`) and `ReChordPreview` (`com.rechord.preview`) share `Resources/Info.plist:23-33` and register `rechord://`, breaking OAuth callback routing when installed side-by-side (`project.yml:51`).
  - **CI supply-chain:** `.github/workflows/*.yml` pin actions to mutable major tags (`@v4`, `@v7` — inconsistent across workflows) and download `xcodegen.artifactbundle.zip` via `curl` without SHA-256 verification.
  - **Docs & GPL attribution drift:** `README.md:5,21` cites `v0.3.3-online` (repo is `0.3.4`) and links Releases to `Sea8611/ReChord-iOS`; `NOTICE:48-52` retains a stale M0 note and omits YumaPlayer attribution referenced in commit `fdce6f9` and `OnlineStreamResourceLoader.swift:9`.
- **Solution:**
  - Parameterize `RECHORD_URL_SCHEME` per target in `project.yml` (`rechord` vs `rechord-preview`) and reference `$(RECHORD_URL_SCHEME)` in `Info.plist` and `Spotify.xcconfig`.
  - Pin GitHub Actions to full commit SHAs, standardize `upload-artifact` version, and verify `xcodegen.artifactbundle.zip` against a pinned SHA-256 checksum.
  - Update `README.md` version/release links and update `NOTICE` to remove the stale M0 note and record YumaPlayer attribution/license compliance cleanly.

---

# Part 3: Prioritized Remediation Roadmap

| Sprint | Focus | Items Included | Effort |
| :--- | :--- | :--- | :--- |
| **Sprint 0 — Stability & Correctness** | Fix data races, crashes & broken core flows | `BUG-01`, `BUG-02`, `BUG-07`, `BUG-08`, `BUG-11`, `BUG-13`, `BUG-14`, `BUG-15`, `BUG-20`, `BUG-24`, `BUG-29` | 3–4 days |
| **Sprint 1 — Security & Privacy** | Harden WebViews, tokens, Keychain & logs | `BUG-17`, `BUG-18`, `BUG-19`, `BUG-21`, `BUG-22`, `BUG-23`, `TD-08` (URL scheme) | 3–4 days |
| **Sprint 2 — Performance & UI Polish** | Eliminate main-thread jank, fix Light Mode & a11y | `BUG-03`, `BUG-04`, `BUG-05`, `BUG-06`, `BUG-09`, `BUG-10`, `BUG-12`, `BUG-25`, `BUG-26`, `BUG-27`, `BUG-28`, `BUG-30`, `BUG-31` | 4–6 days |
| **Sprint 3 — Testing & Architecture** | Break up god files, add core tests, enable Swift 6 checks | `TD-01`, `TD-02`, `TD-03`, `TD-04`, `TD-07` | 1–2 weeks |
| **Sprint 4 — Backend, CI & Hygiene** | Fix/decide on Node backend, harden CI & docs | `BUG-32`, `BUG-33`, `BUG-34`, `BUG-35`, `TD-05`, `TD-06`, `TD-08` | 2–3 days |
