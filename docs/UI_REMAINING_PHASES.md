# ReChord-iOS — Remaining UI Parity Phases (Fallback Plan)

Branch: **`ui-parity`** (push to remote **`ishioka`**).
**Ownership:** Antigravity owns `ui-parity`. Freebuff should ONLY work on this plan if the owner explicitly says Antigravity is out of quota and hands over `ui-parity`.

**Hard UI Guardrails:**
- **NEVER** modify guarded backend/playback/auth files: `PlaybackController.swift`, `OnlineStreamResourceLoader.swift`, `GaplessPCMDecoder.swift`, `YouTubeMusicClient.swift`, `YouTubeAuth.swift`, `YouTubeWebStreamResolver.swift`, `SpotifyWebAuth.swift`, `SpotifyWebLoginView.swift`, `SpotifyOAuth.swift`, `AppLog.swift`.
- **Zero third-party dependencies** (100% Apple SDK only).
- **GPL-3.0 headers** naming the adapted Android Kotlin file(s) from `dabestakoh/ReChord` on every adapted SwiftUI file.
- **Always reachable:** Settings (`AudioSettingsView`), Diagnostics Log (category filter, Copy, `ShareLink`, Clear), GPL-3.0 Credits row, and Queue (from both Mini-Player and Now Playing).
- **Locked tab order:** `Home / Explore / Library` (glass pill) + detached `Search` (circle); **Local Music** stays inside **Library**.
- **Already completed on `ui-parity`:** Step 0 Quick Wins (`c381acd`), Phase 6 Unified Queue (`c9881a5`, `48688ee`, `8d6eacb`), Phase 7 Now Playing Default Skin (`923f212`, `48688ee`), UI-1 Gap #10 Context Menus & Search Typeahead (`d9d9b6c`..`99a2221`), Duet Lyrics via BiniLyrics TTML & TTML Word Spacing (`5f08a0e`..`ce584d6`, `9fcb0cb` — verified on device), High-Res Cover Art (`5f08a0e`, `7098084`).

---

## UI-1 — Gap #10: Track & Browse Context Menus + Search Typeahead *(Done ✓)*
- **Status:** Done ✓ (on `ui-parity`).
- **Android refs:** `SongActionsMenu.kt`, `BrowseActionsMenu.kt`, `SearchScreen.kt` (see `docs/parity-gap-report.md` §6 & §16).
- **Goal:** Add consistent interactive `⋮`/`⋯` track & card menus across Home, Explore, Search, Library, and Now Playing, plus live search typeahead and auto-hiding scope switcher.
- **Files to touch:**
  - Create `Sources/UI/TrackActionMenus.swift`
  - `Sources/UI/HomeFeedView.swift`, `Sources/UI/ExploreCatalogView.swift`, `Sources/UI/SearchCatalogView.swift`, `Sources/UI/PlayerControls.swift`
  - `Tests/ReChordTests/CatalogAndSearchTests.swift`
- **Steps:**
  1. Build reusable `TrackActionsMenu` (`Like / Unlike`, `Play Next`, `Add to Queue`, `Start Radio`, `Share`, `Audio Pipeline / Info`) and `BrowseActionsMenu` (`Play`, `Shuffle`, `Play Next`).
  2. Wire interactive `⋮` buttons and `.contextMenu` on Home Recents, Explore rows/cards, and Search results (replacing non-interactive `⋮` icons).
  3. In `SearchCatalogView.swift`: collapse `YouTube Music | Local Library` switcher when `query` is non-empty, add `Playlists` filter chip, and add debounced (`300 ms`) live typeahead suggestions (with `↗` fill-in button) using existing local + history matches (offline-safe).
  4. Add `#Preview`s and offline unit tests for typeahead filtering/debouncing helpers.
- **Tests to add:** `testSearchTypeaheadRanksHistoryAndLocalMatches`, `testScopeSwitcherHidesWhileQueryNonEmpty`.
- **Done when:**
  - `ReChord Check` passes green.
  - Every track row on Home/Explore/Search has a working `⋮` menu; typing in Search hides the scope switcher and shows live suggestions.
- **Commit message:** `feat(ui): Gap 10 track and browse context menus with search typeahead`

---

## UI-2 — Phase 5: Library & Local Music *(NEXT)*
- **Status:** Not started.
- **Android refs:** `LibraryScreen.kt`, `DetailScreen.kt`, `LocalFolder.kt`, `LocalMusicHub.kt`, `LocalLetterIndex.kt` (see `docs/ui-port-spec.md` §8, `docs/parity-gap-report.md` §7–8).
- **Goal:** Upgrade Local Music with Hub/Tabs toggle, all categories, A–Z jump rail, Sort menu, pinned inline search, and migrate `LibraryView.swift` to `@Environment(\.rechordPalette)` while preserving 100% of Phase 2.5 Spotify-first Library.
- **Files to touch:**
  - `Sources/UI/LibraryView.swift`
  - Create `Sources/UI/LocalMusicView.swift` (optional split for cleanliness)
  - Create `Tests/ReChordTests/LocalMusicViewTests.swift`
- **Steps:**
  1. Preserve the entire Phase 2.5 Spotify-first section at the top of `LibraryView` when connected (and `"Connect Spotify"` banner when disconnected).
  2. Migrate all hardcoded `.white`/`.black`/`ReChordTheme.*` tokens in `LibraryView.swift` (and detail views) to `@Environment(\.rechordPalette)` so Dark, True-Black, and Light render cleanly.
  3. Add **Hub** (2-column Sony Walkman tile grid) vs **Tabs** (sticky pill bar) layout toggle persisted in `UserDefaults`.
  4. Support categories: **Songs**, **Hi-Res**, **Albums**, **Artists**, **Folders**, **Recently Added**, **Recently Played**, **Most Played** (plus Genres/Years if tags exist).
  5. Add **Sort menu** (Title, Artist, Album, Date Added, Duration, Sample Rate — asc/desc), **32 pt right-gutter A–Z jump rail** (haptic tick per letter on alphabetic sorts), and **pinned inline search** with Play/Shuffle for filtered results.
  6. Keep iOS `DocumentPicker` + security-scoped bookmarks intact. Add `#Preview`s (Dark, True-Black, Light) and offline unit tests.
- **Tests to add:** `testLocalMusicSortModes`, `testAZJumpRailSectionIndexing`, `testInlineSearchFiltering`.
- **Done when:**
  - `ReChord Check` passes green.
  - Light and True-Black themes render cleanly across Library Hub, Local Music, Album/Artist details, and History; Hub/Tabs toggle persists across launches.
- **Commit message:** `feat(ui): Phase 5 Library palette migration and Local Music hub, sort, and A-Z rail`

---

## UI-3 — Phase 8: Now Playing Vinyl Skin, Vinyl Studio & Skin Picker
- **Status:** Not started.
- **Android refs:** `VinylRecord.kt`, `VinylAppearanceEditor.kt`, `AlternateNowPlaying.kt`, `NowPlayingLayoutPicker.kt` (see `docs/parity-gap-report.md` §11).
- **Goal:** Add spinning Vinyl Now Playing skin with 16 cached wax finishes, interactive drag-to-seek tonearm, Vinyl Studio editor, and Now Playing Skin Picker (`Default`, `Vinyl`, `Poster`).
- **Files to touch:**
  - Create `Sources/UI/VinylNowPlayingView.swift`
  - Create `Sources/UI/VinylStudioView.swift`
  - Create `Sources/UI/PlayerSkinPickerView.swift`
  - `Sources/UI/NowPlayingView.swift` (route active skin)
  - Create `Tests/ReChordTests/VinylSkinTests.swift`
- **Steps:**
  1. Persist `PlayerSkin` (`default`, `vinyl`, `poster`), `VinylColorMode` (`black`, `matchAlbumArt`, `custom`), and `VinylFinish` (all 16 finishes) in `UserDefaults`.
  2. Pre-bake `640×640` `CGImage` wax textures per finish/color and cache in `NSCache` for 60 fps rotation (`28°/s`, spin-up `260 ms`, coast-down `230 ms`; static under `Reduce Animation`).
  3. Build metallic tonearm with hit-tested headshell drag-to-seek (angular delta maps to `0...1` track progress) and pause lift/drop animation.
  4. Build Portrait right-rail 6-pill vertical `PlaybackPill` stack + Landscape 2-column layout, `VinylStudioView` (3-col 16-finish grid), and `PlayerSkinPickerView` (accessible from Now Playing More menu / artwork long-press).
  5. Add `#Preview`s and offline unit tests for angle-to-progress math and finish/color persistence.
- **Tests to add:** `testTonearmAngleToProgressMath`, `testVinylFinishAndSkinPersistence`.
- **Done when:**
  - `ReChord Check` passes green.
  - Switching to Vinyl skin spins smoothly, dragging tonearm seeks playback, and all 16 finishes render in Vinyl Studio.
- **Commit message:** `feat(ui): Phase 8 Vinyl Now Playing skin, Vinyl Studio, and Skin Picker`

---

## UI-4 — Phase 9: Now Playing Poster Skin
- **Status:** Not started.
- **Android refs:** `PosterExpressiveLyrics.kt`, `AlternateNowPlaying.kt` (see `docs/parity-gap-report.md` §12).
- **Goal:** Add Poster Now Playing skin with curved Bezier artwork mask, curved rim seekbar + 24-bar UI rim visualizer, and expressive word-by-word lyrics powered by `LyricsService`.
- **Files to touch:**
  - Create `Sources/UI/PosterNowPlayingView.swift`
  - `Sources/UI/NowPlayingView.swift` (enable `.poster` skin route)
  - Create `Tests/ReChordTests/PosterSkinTests.swift`
- **Steps:**
  1. Draw sweeping Bezier artwork mask (portrait bottom / landscape right) with curved rim seekbar + elapsed/remaining labels.
  2. Add lightweight 24-bar rim visualizer driven by `isPlaying` UI animation (NO audio engine tap; static when paused or `Reduce Animation`).
  3. Wire expressive word-by-word lyrics (`1.55×` active word emphasis, per-word enter/exit, 3-dot interlude) directly to real `LyricsService` (with plain-text fallback).
  4. Reuse right-rail `PlaybackPill` stack (portrait) and 2-column layout (landscape). Add `#Preview`s and offline unit tests.
- **Tests to add:** `testPosterRimProgressProjection`, `testPosterExpressiveWordEmphasisSelection`.
- **Done when:**
  - `ReChord Check` passes green.
  - Selecting Poster in Skin Picker renders live synced lyrics over the curved artwork rim in Portrait and Landscape.
- **Commit message:** `feat(ui): Phase 9 Poster Now Playing skin with curved rim and expressive lyrics`

---

## UI-5 — Phase 10: Settings Hub & Display-Only Audio Pipeline
- **Status:** Not started.
- **Android refs:** `SettingsSheet.kt`, `SettingsPrimitives.kt`, `AudioPipelineDialog.kt`, `CreditsSection.kt` (see `docs/parity-gap-report.md` §14–15).
- **Goal:** Upgrade Settings into `14 pt` inset grouped category cards with live cross-section search, and upgrade `AudioPipelineSheet` into the display-only Fidelity Gauge + 5-stage animated vertical signal bus.
- **Files to touch:**
  - `Sources/UI/AudioSettingsView.swift`
  - Create `Sources/UI/AudioPipelineDialogView.swift`
  - `Sources/UI/NowPlayingView.swift` (present new `AudioPipelineDialogView`)
  - Create `Tests/ReChordTests/SettingsAndPipelineTests.swift`
- **Steps:**
  1. Refactor `AudioSettingsView` into `14 pt` inset grouped category cards (Appearance + Skin Picker + Vinyl Studio, Accounts, Local Folders, **Diagnostics Log** always directly reachable, verbatim **GPL-3.0 Credits**).
  2. Add live cross-section settings search filtering all rows cleanly.
  3. Build `AudioPipelineDialogView` (strictly **DISPLAY-ONLY**): circular Fidelity Gauge (`650 ms` sweep), honest badges (`Rate Matched`, `Resampled`, `Bluetooth` — **never** claim bit-perfect or USB DAC bypass), and 5-stage vertical signal bus (`Track Info → Decoder → Resampler → DSP → Output Device`) backed strictly by `AudioSessionSnapshot` + `Track` / `ResolvedAudioStream`.
  4. Add `#Preview`s (Dark, True-Black, Light) and offline unit tests for settings search filtering and honest fidelity classification.
- **Tests to add:** `testSettingsSearchMatchesAcrossCategories`, `testAudioPipelineFidelityClassificationIsHonest`.
- **Done when:**
  - `ReChord Check` passes green.
  - Settings search works live; Diagnostics Log and Credits stay directly reachable; Audio Pipeline shows live `AVAudioSession` telemetry with no false bit-perfect claims.
- **Commit message:** `feat(ui): Phase 10 categorized Settings hub with search and display-only Audio Pipeline`

---

## UI-6 — Optional Small Features (Only If Owner Requests)
- **Sleep Timer** (`Sources/UI/SleepTimerSheet.swift`): Countdown presets (`5 / 15 / 30 / 45 / 60 min`, `End of Track`) calling `playback.pause()` when timer fires.
- **Song Info Sheet** (`Sources/UI/SongInfoSheet.swift`): Clean modal showing track tags, codec, sample rate, bit depth, channels, and album/artist labels.
- **Onboarding Sheet** (`Sources/UI/OnboardingView.swift`): Optional first-launch welcome flow (theme choice + Spotify/Local quick links, skippable, persisted flag in `UserDefaults`).
