# ReChord-iOS — Conversation Handover & Future Phases Guide

## 1. Current Repository & Build State
- **Primary Remote / Repo:** `ishioka` → `https://github.com/IshiokaNagato-AQ/ReChord-iOS` (**public repo**, free macOS Actions runners).
  - Always push to `ishioka develop` (NOT `origin`, which points to `Sea8611/ReChord-iOS`).
- **Active Branch & HEAD:** `develop` @ `f9d5840` (in sync with `ishioka/develop`).
- **App Version:** `0.3.4` (build `7`, source of truth: `Config/Version.xcconfig`).
- **Platform & License:** Native SwiftUI for iOS 17+ / iPadOS 17+, XcodeGen (`project.yml`), zero external dependencies, **GNU GPL-3.0**.
- **Environment:** Windows 11 (no local macOS/Xcode). Compilation, unit tests (`ReChord Check`), unsigned `.ipa` packaging (`ReChord Preview IPA`), and iOS Simulator XCUITests (`ReChord Simulator Smoke Test`) all run on GitHub Actions `macos-latest` runners.
- **Latest Verified CI Runs:**
  - **ReChord Check (PASSED ✓):** https://github.com/IshiokaNagato-AQ/ReChord-iOS/actions/runs/50889488055
  - **ReChord Preview IPA (#30 PASSED ✓):** https://github.com/IshiokaNagato-AQ/ReChord-iOS/actions/runs/50884882518
  - **ReChord Preview IPA (#31):** https://github.com/IshiokaNagato-AQ/ReChord-iOS/actions/runs/50889488254
- **Key Reference Docs in Repo:**
  - `docs/ui-port-spec.md` — Verbatim Android ReChord (`dabestakoh/ReChord` @ `0931010`, GPL-3.0) design tokens, typography, shapes, spacing, animations, screen mappings, and phase plan.
  - `HANDOFF.md` — Team architecture map and completed work ledger.
  - `Technical debt.md` — Full audit of 35 potential bugs (`BUG-01`–`BUG-35`) and 8 structural debt items (`TD-01`–`TD-08`) with a 5-sprint remediation roadmap.

---

## 2. Hard Guardrails (Do Not Violate During UI Port Phases)
1. **Off-Limits / Guarded Files:** Do **NOT** modify these during UI port phases (Phases 5–10). Read existing state or wrap from new files/views only:
   - `Sources/Audio/PlaybackController.swift`
   - `Sources/Audio/OnlineStreamResourceLoader.swift`
   - `Sources/Audio/GaplessPCMDecoder.swift`
   - `Sources/Online/YouTubeMusicClient.swift`
   - `Sources/Online/YouTubeAuth.swift`
   - `Sources/Online/YouTubeWebStreamResolver.swift`
   - `Sources/Online/SpotifyWebAuth.swift`
   - `Sources/Online/SpotifyWebLoginView.swift`
   - `Sources/Online/SpotifyOAuth.swift`
   - `Sources/Online/AppLog.swift`
2. **No new third-party dependencies** without asking first (100% Apple SDK only).
3. **Always Reachable:**
   - **Settings** (`person.crop.circle.fill` → `AudioSettingsView`), **Diagnostics Log** (with category filter, Copy, `ShareLink`, Clear), and **GPL-3.0 Credits** row must never be hidden or removed.
   - **Queue** must remain reachable from **both** the Mini-Player and Now Playing.
4. **Tab Order (Locked Decision):** Keep **Home / Explore / Library / Search** (grouped glass pill: `Home`, `Explore`, `Library`; detached circular button: `Search`), with **Local Music** inside **Library**.
5. **GPL-3.0 Attribution:** Any SwiftUI file closely adapted from an Android Kotlin file in `dabestakoh/ReChord` must include a top header comment naming the original Android file path and project (`dabestakoh/ReChord`, GPL-3.0).
6. **Privacy & Offline CI:**
   - Never log tokens, cookies (`sp_dc`, `SAPISID`), emails, or query-bearing URLs (scheme+host only via `AppLog`).
   - All unit tests in `Tests/ReChordTests/` must run 100% offline with mocks/fixtures (never hit live servers in CI).
7. **Workflow Discipline:**
   - Confirm `git log -1` shows `develop` at `f9d5840` or newer before starting.
   - **One phase per run, one commit per phase on `develop`**, push to `ishioka develop`, wait for **ReChord Check** to pass green, then stop and wait for the user's `"next"`.
   - Add `#Preview` blocks with mock data for new views, add unit tests for new non-layout logic, and extend `Tests/ReChordUITests/ReChordSmokeUITests.swift` when adding new major screens.
   - **Out of scope for UI port:** Tape Deck skin, Equalizer DSP (Milestone M3), USB DAC / libusb bit-perfect controls, Google Cast, Wear OS, Android TV, Android Auto / CarPlay.

---

## 3. Phase Tracker (Completed vs Remaining)

### Completed Phases
| Phase | Commit(s) | Status | Summary |
| :--- | :--- | :---: | :--- |
| **Phase 0 — Audit & Spec** | `7c4957f` | Done ✓ | `docs/ui-port-spec.md` + `README.md` GPL-3.0 credits. |
| **Diagnostics — `AppLog`** | `a1ff4b4` | Done ✓ | Persistent rotating `Caches/ReChord/diagnostics.log` (~1 MB), 2000-entry cap, `debug`/`info`/`error` levels, automatic URL/cookie/token/email redaction, session header, `NWPathMonitor`, `AVAudioSession`/scene-phase logs, category filter + `ShareLink` UI, `AppLogTests`. |
| **Phase 1 — Design System** | `48accc7` | Done ✓ | `ReChordTheme.swift` (Dark / True-Black AMOLED / Light / System palettes, SF Pro optical scale, radii, spacing, `AppearanceSettings` in `UserDefaults`), `SharedComponents.swift` (cards, shimmers, buttons, chips, segmented control, `ThinSlider`, `SquirclePillShape`), Appearance toggles & verbatim Credits row in `AudioSettingsView`, `ReChordThemeTests`. |
| **Phase 2 — Navigation Shell** | `42a1f8c`, `af6e6cd` | Done ✓ | 4-tab floating glass shell (`Home / Explore / Library` + detached `Search`), fixed icon/label baselines, `144 pt`/`216 pt` scroll clearance + `BottomChromeBackdrop` (respects `Reduce Blur`), Mini-Player swipe/pull gestures & direct Queue button, fade tab transitions, VoiceOver hiding for inactive tabs, `NavigationShellTests`. |
| **Phase 2.5 — Spotify Front Screen** | `5064c1f`, `937b54e` | Done ✓ | `Spotify \| YouTube Music \| Mixed` Home source switch, ordered Spotify shelves (`Liked Songs`, `Your Playlists`, `Made for you`, `Your Top Songs`, `Listening History`), `SpotifyMatchCache`, `SpotifyTrackMatcher`, `SpotifyQueueCoordinator` (lookahead=2), removed green broadcast icon from Home header, `SpotifyFrontScreenTests`. |
| **Phase 3 — Lyrics Engine & View** | `034cfa5` | Done ✓ | `Sources/Lyrics/` (BetterLyrics TTML, LRCLIB, NetEase `yrc`/`lrc`, read-only YouTube Music InnerTube lyrics), `±3 s` validation, `8 s` timeout, `Caches` disk + ~24h negative cache, `0.1 s` offset + reset, `StringTransform.toLatin` romanization, `ExpandedLyricsView` (`Motion`/`Lift`/`Wave`/`Plain`, tap-to-seek, `"source: <provider>"`), `LyricsEngineTests`. |
| **Auth & YouTube Age-Gate / HLS** | `36bfdae`..`0d2cad3` | Done ✓ | Coalesced Spotify token harvests + 429 fallback, YouTube `SAPISID1P`/`3P` & `LOGIN_INFO` cookies, `YouTubeWebStreamResolver`, HLS segment probing. |
| **Phase 4 — Home, Explore, Radio & Search** | `c19543a`, `f9d5840` | Done ✓ | Split `ExploreSearchView.swift` into `CatalogModels.swift`, `HomeFeedView.swift` (preserves Phase 2.5 + `TopPicksShelf`, Recents, Radio shortcut, Find Your Mood), `ExploreCatalogView.swift` (2-col duotone Moods & Genres sleeves + `MoodPlaylistDetailView`), `RadioMixesView.swift` (Signature Stations + Made for You), `SearchCatalogView.swift` (`SquirclePillShape`, filter chips, Top Result, persisted `SearchHistoryStore`), full `rechordPalette` support, `CatalogAndSearchTests`. |
| **Step 0 — Parity Quick Wins** *(on `ui-parity`)* | `c381acd` | Done ✓ | Tap-active-tab scroll-to-top across all 4 tabs, `1.04×` mini-player press scale, `ReChordLosslessBadge` shimmer (`1.4 s` sweep / `4.6 s` rest), synchronized `ReChordShimmerClock`. |
| **Phase 6 — Unified Queue** *(on `ui-parity`)* | `c9881a5`, `48688ee` | Done ✓ | Unified `QueueView` opened from Mini-Player and Now Playing: `Familiar \| Discovery` header pill, `"Select"` multi-select + bulk action bar, `Previously played` / `Next in queue` / `Next from…` / `AutoPlay` sections, `=` drag-to-reorder handles, 45% swipe-left Remove / swipe-right Add to queue + Undo toast, 5-button + `MPVolumeView` + `Shuffle \| Repeat \| AutoPlay` dock, `QueueLogicTests`. |
| **Phase 7 — Now Playing Default Skin** *(on `ui-parity`)* | `923f212`, `48688ee` | Done ✓ | Portrait + 2-column Landscape Default skin: `ArtworkMeshBackdropView` (Dark / True-Black / Light), `"Playing from…"` top caption, full-bleed / framed artwork with swipe-to-skip, `ReChordMarqueeText` + `GlassDiscPair` (Like/More), live `SyncedLyricStripView` wired to `LyricsService`, `ReChordThinSlider` + Lossless shimmer, Play/Pause spring morph & Skip conveyor motion, `MPVolumeView`, `Lyrics \| AirPlay (AVRoutePickerView) \| Queue` row, `NowPlayingDefaultTests`. |
| **Gap #10 — Context Menus & Search Typeahead** *(on `ui-parity`)* | `d9d9b6c`, `9adff56`, `7194c37`, `99a2221` | Done ✓ | Shared `TrackActionMenus` (`TrackMenuAvailability`, `CollectionMenuAvailability`, `TrackMoreButton`, `CollectionMoreButton`, `.trackContextMenu`, `.collectionContextMenu`) wired across Home, Explore, Radio, Library, Queue, Spotify views, and Search; `SearchTypeaheadStore` (250 ms debounce, cancellation, `SearchHistoryStore` + local + read-only online suggestions) + auto-hiding Search scope switcher; offline tests in `TrackActionMenusTests` and `CatalogAndSearchTests`. |
| **Duet Lyrics (BiniLyrics TTML), Word Spacing & High-Res Covers** *(on `ui-parity`)* | `5f08a0e`, `72ac01a`, `e657c96`, `ce584d6`, `7098084`, `9fcb0cb` | Done ✓ | Added `BiniLyricsProvider` (`lyrics-api.binimum.org` → `lrc.red` TTML) as top-priority lyrics provider ahead of BetterLyrics/LRCLIB/NetEase/YouTube; `isOppositeAligned` & `isBackground` on `LyricsLine` splitting `ttm:role="x-bg"` without `(...)` + `48 pt` duet left/right alignment in `ExpandedLyricsView`; rebuilt `TTMLXMLParserDelegate` (from Android `TtmlLyrics.kt`) to preserve inter-span word spacing while keeping syllable spans joined, skip `x-translation`/`x-roman`, and bump cache to `rechord-lyrics-cache-v4.json` (verified on device); `ArtworkURLResolver` upgrading Google/YTM (`=s0`), Spotify (`ab67616d0000b273`, `mosaic.scdn.co/640/`), and YouTube (`maxresdefault.jpg` stripping `?sqp=`) covers with automatic fallback. |

---

## 4. Future Phases Blueprint (Phases 5–10)

### **Phase 5 (NEXT) — Library & Local Music**
- **Primary file(s):** `Sources/UI/LibraryView.swift` (consider splitting `LocalMusicView` / detail views if helpful).
- **Android references:** `LibraryScreen.kt`, `DetailScreen.kt`, `LocalFolder.kt`, `LocalMusicHub.kt` (see `docs/ui-port-spec.md` §8).
- **Requirements:**
  - **Preserve 100%** of Phase 2.5's Spotify-first section in `LibraryView` when Spotify is connected (and compact `"Connect Spotify"` card when disconnected).
  - **Local Music:**
    - Support **Hub** (2-column Sony Walkman-style tile grid) and **Tabs** (sticky pill bar) layout toggle (persisted in `UserDefaults`).
    - Categories: **Songs**, **Hi-Res**, **Albums**, **Artists**, **Folders**, **Recently Added**, **Recently Played**, **Most Played**.
    - **A–Z jump rail** (`32 pt` right gutter, haptic tick per letter) on alphabetic sorts.
    - **Sort menu** (Title, Artist, Album, Date Added, Duration, Sample Rate — asc/desc) + **Pinned inline search** with embedded **Play / Shuffle** buttons for filtered results.
    - Keep iOS Files `DocumentPicker` + security-scoped bookmarks (`ADAPT` from Android SAF).
  - Migrate all views in `LibraryView.swift` to `@Environment(\.rechordPalette)` so Dark, True-Black AMOLED, and Light modes all render cleanly.
  - Add `#Preview`s + offline unit tests (sorting, A–Z section indexing, inline search filtering).

### **Phase 6 — Queue Screen**
- **Primary file(s):** `Sources/UI/QueueView.swift`, `Sources/UI/NowPlayingView.swift`.
- **Android references:** `PlayerQueue.kt`, `QueueSwipeRow.kt`, `QueueSelection.kt`.
- **Requirements:**
  - Unify `QueueView.swift` and `NowPlayingView`'s inline queue so both Mini-Player Queue button and Now Playing Queue button present the exact same Android-parity Queue screen.
  - Header: `"Queue"`, centered **Familiar | Discovery** segmented pill (`AutoplayModeHeaderPill`), and `"Select"` multi-select mode toggle.
  - Sections: `Previously played` (history toggle), `Next in queue`, `Next from…`, `AutoPlay` (`∞` icon + subtitle).
  - Drag-to-reorder handles, 45% swipe-left **Remove** (`#E35B67`) / swipe-right **Add to queue** with **Undo** toast banner, and bulk selection action bar.
  - Compact bottom transport controls + volume + `Shuffle | Repeat | AutoPlay` 3-segment capsule.
  - Add `#Preview`s + offline unit tests for queue sectioning, selection state, and undo snapshot logic.

### **Phase 7 — Now Playing: Default Skin (Portrait & Landscape)**
- **Primary file(s):** `Sources/UI/NowPlayingView.swift`.
- **Android references:** `NowPlayingScreen.kt`, `LandscapePlayer.kt`, `PlayerControls.kt`, `ThinSlider.kt`, `ArtworkMeshBackdrop.kt`, `ExpandedPlayPauseMotion.kt`, `PlayerSkipMotion.kt`.
- **Requirements:**
  - **Portrait:** Full-bleed hero banner (or `8 pt` framed card) over `ArtworkMeshBackdrop`, `NerdStats` audio info line, title/artist marquee + `GlassDiscPair` (Like/More), single-line synced lyric strip (wired to Phase 3 `LyricsService`), `ReChordThinSlider` + `Lossless` shimmer badge, Play/Pause spring morph & Skip motion, Volume row, bottom `Lyrics | AirPlay (AVRoutePickerView) | Queue` row + output route caption.
  - **Landscape:** Full 2-column layout (`LandscapePlayer.kt`) with left artwork + actions and right scrollable credits/lyrics/scrubber/transport/volume pane.
  - Respect `Reduce Animation` and `Reduce Blur`. Add `#Preview`s (Portrait + Landscape).

### **Phase 8 — Now Playing: Vinyl Skin, Vinyl Studio & Skin Picker**
- **Primary file(s):** New `Sources/UI/VinylNowPlayingView.swift`, `Sources/UI/VinylStudioView.swift`, `Sources/UI/PlayerSkinPickerView.swift`.
- **Android references:** `VinylRecord.kt`, `VinylAppearanceEditor.kt`, `AlternateNowPlaying.kt`, `NowPlayingLayoutPicker.kt` (see `docs/ui-port-spec.md` §2 & §8).
- **Requirements:**
  - Spinning vinyl disc (`28°/s`, spin-up `260 ms`, coast-down `230 ms`) with all **16 finishes** (`Plain`, `Translucent`, `Smoked`, `Marbled`, `Swirl`, `Galaxy`, `Splatter`, `Split`, `Color-in-color`, `Shimmer`, `Metallic`, `Glitter`, `Picture disc`, `Pinwheel`, `Tri-Color`, `Gold Record`) pre-baked into cached `640×640` `CGImage` wax textures for 60 fps performance.
  - Color modes (`Black`, `Match album art`, `Custom` presets + hex).
  - Metallic **tonearm with drag-to-seek** (hit-tested on headshell, angular delta maps to groove progress, lift/drop/peek animations).
  - Portrait right-rail vertical `PlaybackPill` stack + Landscape 2-column layout.
  - **Skin Picker** (`Default`, `Vinyl`, `Poster`, persisted in `UserDefaults`).
  - Add `#Preview`s + offline unit tests for tonearm angle-to-progress math and finish/color resolution.

### **Phase 9 — Now Playing: Poster Skin**
- **Primary file(s):** New `Sources/UI/PosterNowPlayingView.swift`.
- **Android references:** `PosterExpressiveLyrics.kt`, `AlternateNowPlaying.kt`.
- **Requirements:**
  - Curved Bezier artwork mask (portrait bottom / landscape right) + curved **rim seekbar** + **24-bar rim visualizer** (lightweight UI animation, no audio engine tap).
  - Expressive **word-by-word lyrics** (`1.55×` emphasis, per-word enter/exit, singing sweep & glow, 3-dot interlude) + multi-line plain lyrics preview wired directly to Phase 3's real **`LyricsService`** (no mock placeholder in production).
  - Portrait right-rail & Landscape 2-column layouts; respects `Reduce Animation` / `Reduce Blur`.

### **Phase 10 — Settings & Display-Only Audio Pipeline**
- **Primary file(s):** `Sources/UI/AudioSettingsView.swift` (+ `AudioPipelineSheet`).
- **Android references:** `SettingsSheet.kt`, `SettingsPrimitives.kt`, `AudioPipelineDialog.kt`, `CreditsSection.kt`.
- **Requirements:**
  - iOS inset grouped cards (`14 pt`), live cross-section settings search.
  - Sections: Appearance (Theme Dark/AMOLED/Light/System, Player Skin, Vinyl Studio, Reduce Animation, Reduce Blur), Accounts (YouTube, Spotify), Local Folders, **Diagnostics Log** (always reachable, unchanged), **Credits**.
  - **Audio Pipeline modal (strictly DISPLAY-ONLY):** 5-stage animated vertical signal bus + Fidelity gauge showing **real `AudioSessionSnapshot` data only** (output route, actual sample rate, channels, I/O buffer) — **no fake bit-perfect claims** and no USB DAC driver controls.

---

## 5. Optional Stabilization Sprints (Separate from UI Port)
When ready for a dedicated bug-fix sprint outside the UI port phases, see **`Technical debt.md`**:
- **Sprint 0 (Critical/High):** `BUG-01` (`OnlineStreamResourceLoader.invalidate()` data race), `BUG-02` (EOF replay deadlock), security-scoped bookmark lifecycle, Queue Clear/Shuffle fixes.
- **Sprint 1 (Security & Privacy):** Hardening WebViews/tokens/Keychain, `TD-08` (`rechord://` vs `rechord-preview://` URL scheme collision).
- **Sprint 2 (Performance & A11y):** Off-main-thread local decoding & artwork disk I/O (`BUG-03`), VoiceOver/Dynamic Type polish.

---

## 6. Copy-Paste Starter Prompt for a New Conversation
```text
Read HANDOVER_NEXT_CHAT.md, HANDOFF.md, and docs/ui-port-spec.md in this workspace.
Confirm `git log -1` shows `develop` at `f9d5840` or newer on remote `ishioka` (IshiokaNagato-AQ/ReChord-iOS).
We have completed Phases 0, Diagnostics (AppLog), 1, 2, 2.5, 3, and 4.
Proceed with Phase 5 (Library & Local Music) ONLY, following all guardrails (do not touch guarded playback/streaming/auth/AppLog files, preserve Phase 2.5 Spotify-first Library, add #Previews and offline unit tests, one commit on `develop`, push to `ishioka develop`, and verify ReChord Check passes green). Stop and report after Phase 5.
```


---

## Addendum: ui-parity work stream

### BRANCHES
- `ui-parity` = active **UI-only** parity branch. Do **not** touch backend code, playback code, or `Technical debt.md` on `ui-parity` (another tool handles backend/tech-debt work separately).
- `develop` = protected backup with the backend work (HEAD: `f9d5840`). Never commit to or merge into `develop`; never force-push. Occasionally merge `develop` INTO `ui-parity` for backend fixes.
- Push remote: `ishioka` (`https://github.com/IshiokaNagato-AQ/ReChord-iOS`), not `origin`.
- CI triggers for `ui-parity`: Added `ui-parity` to `on.push.branches` in `.github/workflows/check.yml`, `.github/workflows/preview-ipa.yml`, and `.github/workflows/simulator-smoke.yml` (commit `39fb574`). Latest verified green **ReChord Check** on `ui-parity`: https://github.com/IshiokaNagato-AQ/ReChord-iOS/actions/runs/50959603156.
- Git identity is already configured by the user.
- Note: the repo's default branch is `m0-bootstrap` (unrelated history); there is no `main` branch yet. Merging into `main` is a decision for the user and their friend, not for the agent.

### REFERENCE MATERIAL
- Android reference clone: `C:\Users\user\Downloads\ReChord-iOS-0.3.0-online\ReChord-android-ref` at commit `0931010` (`v1.30.1`), OUTSIDE this repo, never committed.
- `docs/ui-port-spec.md` and `docs/parity-gap-report.md` (includes full text notes from all inspected Android screenshots in §21).
- Top 10 gaps:
  1. **Now Playing — Default Skin Overhaul (Portrait + Landscape)** *(L, Phase 7)*: `ReChordThinSlider` + `Lossless` shimmer, single-line synced lyric strip, `GlassDiscPair` (Like/More), Volume row, 3-button bottom strip, `"Playing from …"` top caption (removing top-left `chevron.down`), Play/Pause spring morph, artwork swipe-to-skip, and 2-column Landscape layout.
  2. **Queue Screen Unification & Rebuild** *(L, Phase 6)*: Unify `QueueView` + inline Queue with `Familiar | Discovery` pill, `"Select"` multi-select, queue sections (`Previously played` / `Next in queue` / `AutoPlay`), `=` drag-to-reorder handles, 45% swipe-left Remove / swipe-right Queue with Undo toast, and the full 5-button + 3-segment bottom dock.
  3. **Now Playing — Vinyl Skin, Vinyl Studio & Skin Picker** *(L, Phase 8)*: Spinning `640×640` wax disc with 16 finishes, interactive drag-to-seek metallic tonearm, right-rail `PlaybackPill` stack, Vinyl Studio editor, and Skin Picker.
  4. **Now Playing — Poster Skin** *(L, Phase 9)*: Curved Bezier artwork mask, curved rim seekbar + 24-bar rim visualizer, and expressive word-by-word typography powered by `LyricsService`.
  5. **Local Music Hub, 12 Categories, A–Z Jump Rail, Sort & Inline Search** *(L, Phase 5)*: Walkman-style 2-column Hub / Tabs toggle, all 12 categories (`Folders`, `Genres`, `Years`, `Recently Added/Played`, `Most Played`, etc.), `32 pt` A–Z fast-scroll rail, Sort menu, pinned inline search, and migrating `LibraryView.swift` off hardcoded dark tokens so Light & AMOLED modes render cleanly.
  6. **Scroll-Collapsed Inline Bottom Bar & Floating Top Chrome** *(M)*: Scroll-down collapse into `[Active Tab] [Compact Mini-Player] [Search]`, tap-active-tab scroll-to-top, and floating `TopFadeBlur` + circular glass Back / grouped action pill (`Search | Sort | Avatar`) on pushed pages.
  7. **Interactive Mini-Player Pull-Up & Artwork Dock Flight** *(M)*: Continuous finger-tracking pull-up sheet (`pullLift` rubber band + shared-element artwork flight) and `1.04×` press scale instead of the threshold `.fullScreenCover` snap.
  8. **Audio Pipeline Modal Redesign (Display-Only)** *(M, Phase 10)*: Frosted floating card with animated circular Fidelity Gauge, color-coded badges, and 5-stage animated vertical signal bus backed strictly by `AudioSessionSnapshot`.
  9. **Settings Categorized Hub & Live Cross-Section Search** *(M, Phase 10)*: `14 pt` inset grouped category cards with live cross-section search, Skin Picker / Vinyl Studio entries, and appearance toggles while keeping Diagnostics Log and Credits always reachable.
  10. **Track & Browse Context Menus (`SongActionsMenu` / `BrowseActionsMenu`) + Search Typeahead** *(M)*: Interactive `⋮` / `⋯` popovers across Home, Explore, Search, Library, and Now Playing (`Like`, `Play Next`, `Add to Queue`, `Start Radio`, `Go to Album/Artist`, `Song Info`, `Sleep Timer`), plus live search autocomplete, auto-hiding scope switcher, and Explore duotone artwork sleeves.

### LOCKED DECISIONS
- Tabs: **Home / Explore / Library** + detached **Search**; **Local Music** inside **Library**.
- **Spotify** is the LIBRARY and front page when connected (`Spotify | YouTube Music | Mixed` switch on Home); YouTube Music is only the playback backend.
- **Settings**, **Diagnostics Log**, and **Credits** are always reachable; **Queue** is reachable from the **Mini-Player** and **Now Playing**.
- `"1:1"` means the same look and behavior wherever iOS allows; `ADAPT` / `DISPLAY-ONLY` / `SKIP` items in `docs/parity-gap-report.md` stay that way.
- Out of scope: Tape Deck skin, Equalizer DSP, USB DAC / bit-perfect, Cast, Wear OS, TV, Android Auto / CarPlay.

### GUARDRAILS
- Do not modify: `PlaybackController`, `OnlineStreamResourceLoader`, `GaplessPCMDecoder`, `YouTubeMusicClient`, `YouTubeAuth`, `YouTubeWebStreamResolver`, `SpotifyWebAuth`, `SpotifyWebLoginView`, `SpotifyOAuth`, `AppLog`.
- No new dependencies. GPL-3.0 attribution headers on files closely adapted from Android sources. Never log tokens/cookies/emails/query URLs. The repo is **PUBLIC**; never commit secrets.
- Tests run offline with mocks. One phase per run, one commit per phase on `ui-parity`, wait for **ReChord Check** to pass, then stop for the user's `"next"`.

### IMPLEMENTATION ORDER (supersedes older docs)
0. ~~Quick-wins commit `"feat(ui): parity quick wins"`~~ **Done ✓ (`c381acd`)**: tap-active-tab scrolls to top, mini-player press scale (`1.04×`), Lossless badge shimmer, shared shimmer clock.
1. ~~**Phase 7:** Now Playing Default skin (portrait + landscape)~~ **Done ✓ (`923f212`, `48688ee`)**
2. ~~**Phase 6:** Queue~~ **Done ✓ (`c9881a5`, `48688ee`)**
3. ~~**Gap #10:** Song/browse context menus + search typeahead~~ **Done ✓ (`d9d9b6c`..`99a2221`)** + Duet lyrics / TTML word spacing & high-res covers **Done ✓ (`5f08a0e`..`9fcb0cb`, verified on device)**
4. **Phase 5 (NEXT):** Library & Local Music
5. **Phase 8** (Vinyl), **Phase 9** (Poster)
6. **Phase 10:** Settings + display-only Audio Pipeline
- Optional small features the user may pick later: Sleep Timer, Song Info sheet, Onboarding, update checker.

### DEFERRED BACKLOG (do NOT start unless asked)
- **Backend:** re-resolve the stream on a mid-song 403 (Wi-Fi/cellular switch); second-chance search for tracks with no YouTube Music songs match (fan remixes, strict duration/title checks); confirm the Spotify login WebView fixes are in the build.
- **`Technical debt.md`:** Sprint 0 (`BUG-01` data race in `OnlineStreamResourceLoader.invalidate`, `BUG-02` EOF replay deadlock, bookmark lifecycle, Queue Clear/Shuffle), Sprint 1 (security/privacy, `TD-08` URL scheme collision), Sprint 2 (performance/accessibility).
- **Open question:** what commits `36bfdae..0d2cad3` changed in guarded files.

### REAL-DEVICE TEST CHECKLIST (iPhone owner is the tester)
1. Home opens on Spotify after login; all Spotify shelves load.
2. Tap a Liked Song: right version plays, next track starts by itself.
3. Expanded Lyrics: loads, scrolls, tap-to-seek (English, Tagalog, Japanese/Korean).
4. Explore, Radio, Search load; nothing hidden behind tab bar / mini-player.
5. Spotify login from scratch (Google and email) stays inside the app.
6. Wi-Fi off mid-song: playback continues.
7. Settings > Diagnostics Log > Share, and send the log.
