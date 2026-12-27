# Technical Debt Audit & Comparison — `ui-parity` vs `Technical debt.md`

- **Audited Branch / HEAD:** `ui-parity` @ `735f6f1` (`ishioka/ui-parity`)
- **Reference Baseline:** [Technical debt.md](../Technical%20debt.md) (written against `develop` @ `42a1f8c`)
- **Delta Audited:** 39 files changed vs `develop` (`+8,507 / -1,013` lines across 25 `ui-parity` commits) + 12 commits between `42a1f8c` and `f9d5840` (Phases 2.5, 3, Auth/YouTube HLS, Phase 4).
- **Guardrail Compliance:** Read-only audit — no source files or `Technical debt.md` modified.

---

## Executive Scorecard

| Category | Total in `Technical debt.md` | Resolved ✓ | Partially Resolved | Still Open | New Issues Found |
| :--- | :---: | :---: | :---: | :---: | :---: |
| **Audio & Playback (`BUG-01`–`BUG-10`)** | 10 | 0 | 0 | **10** *(guarded)* | 1 (`NEW-02` / `B1.5`) |
| **Local Library & Tags (`BUG-11`–`BUG-16`)** | 6 | 0 | 0 | **6** *(guarded/backend)* | 0 |
| **Online, Auth & Security (`BUG-17`–`BUG-23`)** | 7 | 0 | **2** (`BUG-17`, `BUG-23`) | **5** *(guarded)* | 1 (`NEW-01`) |
| **SwiftUI UI & A11y (`BUG-24`–`BUG-31`)** | 8 | **1** (`BUG-27`) | **6** (`BUG-24`–`26`, `28`, `30`, `31`) | **1** (`BUG-29`) | 4 (`NEW-03`–`06`) |
| **Node.js Backend (`BUG-32`–`BUG-35`)** | 4 | 0 | 0 | **4** *(untouched)* | 0 |
| **Structural Debt (`TD-01`–`TD-08`)** | 8 | **1** (`TD-03` mostly) | **2** (`TD-01`, `TD-04`) | **5** (`TD-02`, `05`–`08`) | — |
| **Total** | **43** | **2** | **10** | **31** | **6** |

> **Why backend items are still open on `ui-parity`:** By design, `ui-parity` is a UI-only branch with 10 guarded core audio/streaming/auth/`AppLog` files. Nearly all progress since `42a1f8c` landed in the **UI, Lyrics, and Auth** layers, while Sprint 0/1 backend bugs remain tracked for the `backend-fixes` stream ([BACKEND_PHASE_PLAN.md](./BACKEND_PHASE_PLAN.md)).

---

## Part 1: UI & Accessibility Bugs (`BUG-24`–`BUG-31`) — Biggest Movement

| ID | Severity | Status on `ui-parity` | What Changed & What Still Remains |
| :--- | :---: | :---: | :--- |
| **BUG-24** | Critical | **Partially Mitigated** | The broken `"Clear"` button that only called `playback.stop()` was removed in Phase 6's unified [QueueView.swift](../Sources/UI/QueueView.swift) (replaced by multi-select Remove + swipe-left Remove + Undo). However, `PlaybackController.clearQueue()` still does not exist ([PlaybackController.swift](../Sources/Audio/PlaybackController.swift#L217)). |
| **BUG-25** | Critical | **Partially Resolved** | **Fixed:** [ContentView.swift](../Sources/UI/ContentView.swift#L110-L145) now sets `.accessibilityHidden(selectedTab != ...)` on all 4 tabs (`af6e6cd`).<br>**Still open:** Both [HomeFeedView.swift](../Sources/UI/HomeFeedView.swift#L693) and [ExploreCatalogView.swift](../Sources/UI/ExploreCatalogView.swift#L216) still fire separate `YouTubeMusicClient.shared.fetchHomeShelves()` calls on cold launch because all 4 tabs mount eagerly. |
| **BUG-26** | High | **Mostly Resolved (~70%)** | **Fixed:** `ContentView`, `HomeFeedView`, `ExploreCatalogView`, `RadioMixesView`, `SearchCatalogView`, `NowPlayingView`, `QueueView`, `TrackActionMenus`, `AudioSettingsView`, and `SharedComponents` all consume `@Environment(\.rechordPalette)`.<br>**Still hardcoded (`ReChordTheme.*` / `.white`):**<br>• [LibraryView.swift](../Sources/UI/LibraryView.swift) (`0` `rechordPalette`, `13` static `ReChordTheme.*` — planned for **Phase 5**)<br>• [SpotifyLibraryView.swift](../Sources/UI/SpotifyLibraryView.swift) (`10` static `ReChordTheme.*`)<br>• [SpotifyFrontScreenComponents.swift](../Sources/UI/SpotifyFrontScreenComponents.swift#L29-L65) (`10` static `ReChordTheme.*`, e.g. `HomeSourceSwitchBar`)<br>• [ArtworkView.swift](../Sources/UI/ArtworkView.swift#L126-L140) (placeholder gradient & note icon) |
| **BUG-27** | High | **Resolved ✓** | Replaced view-local `backgroundMatchTask` with shared [SpotifyQueueCoordinator.swift](../Sources/Online/SpotifyQueueCoordinator.swift) (`5064c1f`), preserving playback order and lookahead across back navigation. *(Remaining EOF auto-advance prematch race is tracked separately as `B1.5`.)* |
| **BUG-28** | High | **Partially Resolved** | **Fixed:** [SearchTypeaheadStore.swift](../Sources/UI/SearchTypeaheadStore.swift#L189-L255) cancels `pendingTask` and checks `requestGeneration` + `!Task.isCancelled`.<br>**Still open:** Full search execution ([SearchCatalogView.swift](../Sources/UI/SearchCatalogView.swift#L793-L828)) and mood/shelf loads ([ExploreCatalogView.swift](../Sources/UI/ExploreCatalogView.swift#L93-L237)) still spawn untracked `Task { ... }` calls; `clearSearch()` does not cancel an in-flight `searchSongs` request. |
| **BUG-29** | High | **Still Open** | [LibraryView.swift](../Sources/UI/LibraryView.swift#L261-L267) (plus lines 574, 724, 778, 1116, 1211) still calls `playback.toggleShuffle()` followed by `playback.play(tracks:, startingAt: 0)`, which pins track 0. Needs `playShuffled` / `playInOrder` on guarded `PlaybackController`. |
| **BUG-30** | High | **Partially Resolved** | **Fixed (Phase 7 `923f212`):** Responsive `GeometryReader` layout (Portrait + 2-column Landscape), `disableMotion` (`rechordReduceAnimation \|\| systemReduceMotion`), and inline queue moved into `QueueView` (no more nested remove button).<br>**Still open in [NowPlayingView.swift](../Sources/UI/NowPlayingView.swift):**<br>• `scrubValue` ([L198](../Sources/UI/NowPlayingView.swift#L198)) is not reset when `playback.currentTrack?.id` changes.<br>• `updatePalette(for:)` ([L795-L812](../Sources/UI/NowPlayingView.swift#L795-L812)) still runs `URLSession.shared` + `ArtworkMeshPalette.extract` on `@MainActor` and swallows `CancellationError` into `.fallback`.<br>• `.sheet(isPresented: $showingAudioSheet)` ([L269](../Sources/UI/NowPlayingView.swift#L269)) still uses conditional `if let track` instead of `.sheet(item:)`. |
| **BUG-31** | Medium | **Partially Resolved** | **Fixed:** [SearchCatalogView.swift](../Sources/UI/SearchCatalogView.swift#L777) guards `videoId != nil`; [QueueStateStore.swift](../Sources/UI/QueueStateStore.swift#L52) uses unique composite `QueueRowItem.id` (fixing duplicate `ForEach` IDs).<br>**Still open:**<br>• `nil == nil` highlight bug still present in [ExploreCatalogView.swift](../Sources/UI/ExploreCatalogView.swift#L427).<br>• [ContentView.swift](../Sources/UI/ContentView.swift#L179) still couples `recordPlay` to `.onChange`.<br>• [LibraryView.swift](../Sources/UI/LibraryView.swift#L518) still has unused `@State searchText` (Phase 5).<br>• [AudioSettingsView.swift](../Sources/UI/AudioSettingsView.swift#L181-L187) still joins up to 2,000 log lines in one `Text(...)`.<br>• [ReChordTheme.swift](../Sources/UI/ReChordTheme.swift#L262-L264) still ignores `relativeTo` (no Dynamic Type scaling).<br>• [SharedComponents.swift](../Sources/UI/SharedComponents.swift#L677-L687) `ReChordThinSlider.accessibilityAdjustableAction` still omits `onEditingChanged(true)/(false)`. |

---

## Part 2: Audio, Library, Online & Backend Bugs (`BUG-01`–`BUG-23`, `BUG-32`–`BUG-35`)

| Range | Status on `ui-parity` | Notes |
| :--- | :---: | :--- |
| **`BUG-01`–`BUG-10`** *(Audio & Playback)* | **Still Open** | Guarded files (`PlaybackController.swift`, `OnlineStreamResourceLoader.swift`, `GaplessPCMDecoder.swift`) were not modified on `ui-parity`. Note: `PlaybackQueue.swift` gained `moveUpNext` / `insert` / `replaceUpNext` for Phase 6, which increases exposure to `BUG-05` (`PendingBoundary` staleness) and `BUG-10` (duplicate track identity in `toggleShuffle`/`remove(at:)`). |
| **`BUG-11`–`BUG-16`** *(Local Library & Tags)* | **Still Open** | `LibraryStore.swift`, `ListeningHistoryStore.swift`, `AudioTagReader.swift`, and `Track.swift` are unchanged since `42a1f8c`. |
| **`BUG-17`** *(`YouTubeAuth` WebView & cookies)* | **Partially Resolved** | `55f1e41` added `YouTubeAuthSupport.isYouTubeCookieDomain` and `isYouTubeAppHost` ([YouTubeAuth.swift](../Sources/Online/YouTubeAuth.swift#L15-L34)), fixing substring cookie/domain spoofing (`evilyoutube.com`, `google.com.evil.tld`). **Still open:** `decidePolicyFor` ([L350-L361](../Sources/Online/YouTubeAuth.swift#L350-L361)) still allows any `https://` host, and cookies are not checked for `cookie.isSecure`. |
| **`BUG-18`–`BUG-22`** *(Spotify WebView/OAuth, YTM races & cancellation, LocalAuth)* | **Still Open** | `SpotifyWebAuth.swift` still uses `forMainFrameOnly: false` ([L577](../Sources/Online/SpotifyWebAuth.swift#L577)) without origin checks; `SpotifyOAuth.swift`, `YouTubeMusicClient.swift`, `AuthStore.swift`, and `LocalAuth.swift` retain their `42a1f8c` issues. |
| **`BUG-23`** *(Hardening bundle)* | **Partially Resolved** | `36bfdae` added in-flight coalescing (`inFlightTokenTask`, `inFlightClientTokenTask`) in [SpotifyWebAuth.swift](../Sources/Online/SpotifyWebAuth.swift#L524-L640). Keychain `ThisDeviceOnly`, `AppLog` multi-cookie redaction / `#if DEBUG`, `SecRandomCopyBytes` checks, `withTaskCancellationHandler` on hidden WebViews, and ephemeral `URLSession` remain open. |
| **`BUG-32`–`BUG-35`** *(Node.js Backend)* | **Still Open** | `backend/` has not been modified since `42a1f8c`. |

---

## Part 3: Structural Technical Debt (`TD-01`–`TD-08`)

| ID | Status on `ui-parity` | Comparison (`42a1f8c` → `735f6f1`) |
| :--- | :---: | :--- |
| **TD-01** *(God Files & Protocols)* | **Mixed** | **Improved:** Split `ExploreSearchView.swift` into 6 focused files (`CatalogModels`, `HomeFeedView`, `ExploreCatalogView`, `RadioMixesView`, `SearchCatalogView`, `SearchTypeaheadStore`); extracted `QueueStateStore`, `PlayerControls`, `TrackActionMenus`, `SystemMediaControls`; added testable protocols (`SpotifyPlaybackSink`, `LyricsHTTPClient`, `LyricsProvider`).<br>**Worsened:** Top monoliths grew significantly — `YouTubeMusicClient.swift` (`1,047 → 1,435`), `LibraryView.swift` (`780 → 1,325`), `SpotifyLibraryView.swift` (`1,000 → 1,324`), `QueueView.swift` (`75 → 1,053`), `PlaybackController.swift` (`849 → 947`), `NowPlayingView.swift` (`640 → 935`). |
| **TD-02** *(Swift 6 Concurrency)* | **Still Open** | [project.yml](../project.yml#L15) still uses `SWIFT_VERSION: "5.0"` with no `SWIFT_STRICT_CONCURRENCY`. New `@unchecked Sendable` types in `Sources/Lyrics/` (`LyricsCache`, `LyricsPreferencesStore`, `URLSessionLyricsHTTPClient`) are `NSLock`-guarded but still opt out of compiler checking. |
| **TD-03** *(Design System Drift & Dead Code)* | **Mostly Resolved ✓** | `QueueView.swift` is now live (Phase 6); `SharedComponents` is actively used across 8 UI files (`SearchCatalogView` 12×, `ExploreCatalogView` 9×, `NowPlayingView` 8×, `HomeFeedView` 6×, etc.); static `ellipsis` icons were replaced with interactive `TrackMoreButton` / `CollectionMoreButton`. Remaining drift is limited to `LibraryView` & Spotify views (Phase 5). |
| **TD-04** *(Test Coverage & Flaky Smoke UITests)* | **Partially Resolved** | **Improved:** Unit test suite expanded to **17 test files** (new `LyricsEngineTests` 588 lines, `SpotifyFrontScreenTests` 439 lines, `CatalogAndSearchTests` 294 lines, `QueueLogicTests` 156 lines, `TrackActionMenusTests` 121 lines, `NowPlayingDefaultTests` 102 lines, `NavigationShellTests` 68 lines); `ReChordSmokeUITests` added 8 real `XCTAssertTrue` assertions.<br>**Still open / regressed:** Still **0% unit tests** on `PlaybackController`, `OnlineStreamResourceLoader`, `LibraryStore` I/O, `ListeningHistoryStore` I/O, `AuthStore`, `BackendClient`; [ReChordSmokeUITests.swift](../Tests/ReChordUITests/ReChordSmokeUITests.swift) grew from 17 to **31 `sleep(...)` calls** (~52s of hardcoded sleeps) and still depends on live YouTube/Spotify networks. |
| **TD-05** *(Dormant Node Backend)* | **Still Open** | `backend/` and `BackendClient.swift` remain unchanged and further drifted from `YouTubeMusicClient.swift` (now 1,435 lines with `MWEB_WEBVIEW` & HLS probing). |
| **TD-06** *(Reverse-Engineered & Private APIs)* | **Still Open** | `WKNavigationActionPolicy(rawValue: allow.rawValue + 2)` and `"AVURLAssetHTTPHeaderFieldsKey"` remain unchanged; `YouTubeWebStreamResolver` adds a second hidden-WebView JS hook (`MWEB_WEBVIEW`). |
| **TD-07** *(Persistence Scalability)* | **Still Open** | `library.json` / `history.json` remain unversioned synchronous `@MainActor` JSON stores; `LyricsCache` was cleanly versioned (`rechord-lyrics-cache-v4.json`) with a 2 MB size cap. |
| **TD-08** *(URL Scheme, CI Supply-Chain, Docs)* | **Still Open** | [Info.plist](../Resources/Info.plist#L28-L30) still shares `rechord://` across both `ReChord` and `ReChordPreview`; workflows still use mutable tags (and CI logs warn Node 20 actions are deprecated). |

---

## Part 4: New Issues Introduced Since `42a1f8c` (Not Yet in `Technical debt.md`)

### NEW-01 · Hidden WebView Security & Cancellation Leak (`YouTubeWebStreamResolver`)
- **Severity:** High *(Backend / Guarded — added to Phase B6 in `docs/BACKEND_PHASE_PLAN.md`)*
- **Location:** [YouTubeWebStreamResolver.swift](../Sources/Online/YouTubeWebStreamResolver.swift#L343-L481)
- **Findings:**
  1. Injects `hookScript` with `forMainFrameOnly: false` ([L437](../Sources/Online/YouTubeWebStreamResolver.swift#L437)) and does not implement `decidePolicyFor` or validate `message.frameInfo.securityOrigin` in `YouTubeWebStreamHandler`.
  2. No `withTaskCancellationHandler` around the 18-second `withCheckedThrowingContinuation` ([L467-L479](../Sources/Online/YouTubeWebStreamResolver.swift#L467-L479)) — cancelling a track load leaves the hidden `WKWebView` attached to `window` and polling `setInterval` until timeout.

### NEW-02 · End-of-Track Auto-Advance / Spotify Prematch Race (`B1.5`)
- **Severity:** High *(Backend / Guarded — tracked in `docs/BACKEND_PHASE_PLAN.md`)*
- **Location:** [BACKEND_PHASE_PLAN.md](./BACKEND_PHASE_PLAN.md) (`1a06de7`)
- **Findings:** Already diagnosed from screen recording — when a Spotify-origin track finishes before lookahead matching enqueues the next track, EOF sees `nextIdx == nil` and halts playback.

### NEW-03 · VoiceOver Cannot Seek in Now Playing (`ReChordThinSlider`)
- **Severity:** Medium *(UI — fixable on `ui-parity`)*
- **Location:** [SharedComponents.swift](../Sources/UI/SharedComponents.swift#L677-L687) + [NowPlayingView.swift](../Sources/UI/NowPlayingView.swift#L685-L700)
- **Findings:** Phase 7 migrated Now Playing's scrubber to `ReChordThinSlider`, which commits `playback.seek(to: scrubValue)` inside `onEditingChanged(false)`. Because `accessibilityAdjustableAction` updates `value` without firing `onEditingChanged(true)` / `onEditingChanged(false)`, VoiceOver swipe up/down on the scrubber **never seeks playback**.

### NEW-04 · Unscaled `=s0` Cover Art Memory Amplification & Double Network Fetch
- **Severity:** Medium *(UI — fixable on `ui-parity`)*
- **Location:** [ArtworkView.swift](../Sources/UI/ArtworkView.swift#L16-L95) + [NowPlayingView.swift](../Sources/UI/NowPlayingView.swift#L795-L812)
- **Findings:**
  1. `ArtworkURLResolver.highResURL` upgrades every Google/YTM URL to `=s0` (unscaled original, often 2000×2000–3000×3000 px) even for `44–56 pt` list thumbnails inside `AsyncImage` (no downsampling or shared LRU cache). Adding a target-size hint (`=w256-h256` for thumbnails vs `=s0` for hero Now Playing / detail headers) cuts thumbnail memory & bandwidth dramatically while keeping crisp hero art.
  2. `NowPlayingView.updatePalette` separately fetches `track.remoteArtworkURL` via `URLSession.shared` on `@MainActor`, duplicating the download already done by `ArtworkView`.

### NEW-05 · Queue Reorder / Undo Widens `BUG-05` Gapless `PendingBoundary` Surface
- **Severity:** Medium *(Cross-layer)*
- **Location:** [PlaybackQueue.swift](../Sources/Audio/PlaybackQueue.swift#L53-L94) + [QueueView.swift](../Sources/UI/QueueView.swift)
- **Findings:** Phase 6's drag-to-reorder (`moveUpNext`) and Undo (`insert` / `replaceUpNext`) mutate `PlaybackQueue.activeTracks` directly while local gapless buffers may already be scheduled in `PlaybackController.pendingBoundaries`. Needs coordination when Sprint 0 fixes `BUG-05`.

### NEW-06 · Growing UI File Sizes (`LibraryView`, `SpotifyLibraryView`, `QueueView`)
- **Severity:** Low *(UI — fixable during Phase 5)*
- **Location:** [LibraryView.swift](../Sources/UI/LibraryView.swift) (`1,325` lines), [SpotifyLibraryView.swift](../Sources/UI/SpotifyLibraryView.swift) (`1,324` lines), [QueueView.swift](../Sources/UI/QueueView.swift) (`1,053` lines).
- **Recommendation:** Split `LibraryView.swift` into modular files (`LocalMusicHubView.swift`, `LocalDetailViews.swift`, etc.) as part of **Phase 5**.

---

## Quick UI-Only Wins to Fold Into Upcoming `ui-parity` Phases
*(Zero guarded files touched)*
1. **In Phase 5 (Library & Local Music):** Split `LibraryView.swift`, migrate `LibraryView` + `SpotifyLibraryView` + `SpotifyFrontScreenComponents` + `ArtworkView` placeholder to `@Environment(\.rechordPalette)` (closes the rest of `BUG-26`), and wire the unused `LocalMusicView.searchText` into Phase 5's pinned inline search (part of `BUG-31`).
2. **Small UI Hygiene Pass (anytime on `ui-parity`):**
   - Fix `ReChordThinSlider.accessibilityAdjustableAction` (`NEW-03` / `BUG-31`) — fire `onEditingChanged(true)` / `onEditingChanged(false)` so VoiceOver can seek.
   - Fix `ExploreCatalogView.swift:427` `nil == nil` check (`BUG-31`) + cancel `SearchCatalogView.runSearch` & `ExploreCatalogView` tasks (`BUG-28`).
   - Reset `scrubValue` on track change + check `!Task.isCancelled` & offload `updatePalette` off `@MainActor` + `.sheet(item:)` in `NowPlayingView.swift` (`BUG-30`).
   - Use thumbnail sizing (`=w256-h256`) for small list rows vs `=s0` for hero covers in `ArtworkView` (`NEW-04`).
   - Replace `AudioSettingsView`'s giant joined `Text` with `LazyVStack` (can fold into **Phase 10**).
