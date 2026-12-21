# ReChord-iOS — Team Handoff Guide

- **Repository:** `https://github.com/IshiokaNagato-AQ/ReChord-iOS`
- **Active Branch:** `develop`
- **Current Phase:** **Phase 4 Complete** (Home, Explore, Radio & Search) — **Next Up: Phase 5 (Library & Local Music)**
- **App Version:** `0.3.4` (build `7`, see `Config/Version.xcconfig`)
- **Platform & License:** Native SwiftUI for iOS 17+ / iPadOS 17+, generated via [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`project.yml`), zero external dependencies, **GNU GPL-3.0**.
- **Source of Truth:** `docs/ui-port-spec.md` (Android UI port spec adapted from [dabestakoh/ReChord](https://github.com/dabestakoh/ReChord) @ `0931010`, GPL-3.0, forked from [kushagrasinghx/BitChord](https://github.com/kushagrasinghx/BitChord), GPL-3.0).

---

## 1. Quick-Start Checklist for Any Developer or Agent Joining

Before making any changes:
1. Pull latest `develop` and verify you are on `IshiokaNagato-AQ/ReChord-iOS`:
   ```bash
   git status
   git remote -v
   git log -10 --oneline
   ```
2. Read `docs/ui-port-spec.md` (especially §10 Phase Plan) and review `Technical debt.md` if touching legacy screens or planning a bug-fix sprint.
3. Follow the workflow rules below: **one focused commit per phase**, **CI (`ReChord Check`) must stay green**, and **do not modify off-limits files** during UI phases.

---

## 2. Hard Guardrails (Do Not Violate During UI Port Phases)

### Off-Limits / Guarded Files
The following playback, streaming, authentication, and diagnostics files are **locked during the UI port phases (Phases 1–10)**. Wrap or consume them from new files/views instead of editing them:
- `Sources/Audio/PlaybackController.swift`
- `Sources/Audio/OnlineStreamResourceLoader.swift`
- `Sources/Audio/GaplessPCMDecoder.swift`
- `Sources/Online/YouTubeMusicClient.swift`
- `Sources/Online/YouTubeAuth.swift`
- `Sources/Online/SpotifyWebAuth.swift`
- `Sources/Online/SpotifyWebLoginView.swift`
- `Sources/Online/SpotifyOAuth.swift`
- `Sources/Online/AppLog.swift`

### Project Rules
- **No external dependencies:** Keep the project 100% Apple SDK + Foundation/SwiftUI/AVFoundation/WebKit/CryptoKit.
- **Always reachable:** The **Profile / Settings** button (`person.crop.circle.fill` → `AudioSettingsView`), **Diagnostics Log** (with category filter, Copy, `ShareLink`, Clear), and **GPL-3.0 Credits** row must never be hidden or removed.
- **Queue access:** Queue must stay reachable from **both** the Mini-Player and Now Playing.
- **Privacy in `AppLog`:** Never log raw tokens, cookies (`sp_dc`, `SAPISID`), emails, or query-bearing URLs. Log scheme + host only (e.g. `https://lrclib.net`).
- **GPL-3.0 attribution:** Any SwiftUI file closely adapted from an Android Kotlin file in `dabestakoh/ReChord` must carry a top header comment naming the upstream file path and license (`GNU GPL-3.0`).
- **Offline CI unit tests:** Unit tests in `Tests/ReChordTests/` must never hit live YouTube, Spotify, or lyrics servers — inject protocols/mocks and fixture payloads only.

---

## 3. Completed Work Ledger (on `develop`)

| Phase / Milestone | Commit(s) | Summary | Verified CI |
| :--- | :--- | :--- | :--- |
| **Phase 0 — Spec & Credits** | `7c4957f` | Added `docs/ui-port-spec.md` and GPL-3.0 provenance/credits. | Passed |
| **Diagnostics — Persistent `AppLog`** | `a1ff4b4` | Rotating file-backed `AppLog`, secret/URL redaction, log levels (`debug`/`info`/`error`), category filter, `ShareLink` UI. | Passed |
| **Phase 1 — Design System** | `48accc7` | `ReChordTheme.swift` (Dark / AMOLED / Light / System palettes, SF Pro optical scale, radii, spacing, `AppearanceSettings`), `SharedComponents.swift`, Settings Appearance & verbatim Credits row. | Passed |
| **Phase 2 — Navigation Shell** | `42a1f8c`, `af6e6cd` | 4-tab floating glass shell (`Home / Explore / Library` pill + detached `Search` circle), fixed tab baselines, `144 pt`/`216 pt` scroll clearance + `BottomChromeBackdrop`, Mini-Player swipe/pull gestures & direct Queue button, VoiceOver hiding for inactive tabs, Explore empty state + `AppLog`, `NavigationShellTests`. | [Check](https://github.com/IshiokaNagato-AQ/ReChord-iOS/actions/runs/50729065069) · [IPA](https://github.com/IshiokaNagato-AQ/ReChord-iOS/actions/runs/50729065151) |
| **Technical Debt Audit** | `9502718` | Added `Technical debt.md` documenting 35 potential bugs, 8 structural debt items, and a prioritized sprint roadmap. | [IPA](https://github.com/IshiokaNagato-AQ/ReChord-iOS/actions/runs/50728801791) |
| **Phase 2.5 (Revised) — Spotify Front Screen & Library** | `5064c1f`, `937b54e` | When Spotify is connected, Spotify is the front page & primary Library (`YouTube Music` is playback backend only). Added `Spotify \| YouTube Music \| Mixed` Home source switch (`UserDefaults`), ordered Spotify shelves (`Liked Songs (count)`, `Your Playlists`, `Made for you`, `Your Top Songs`, `Listening History`), `SpotifyMixMatcher`, `SpotifyMatchCache`, `SpotifyTrackMatcher`, `SpotifyQueueCoordinator` (ordered lookahead=2 pre-matching, unavailable row greying, explicit `"Start radio"`), removed green broadcast icon from Home header, `#Preview` mocks, and offline `SpotifyFrontScreenTests`. | [Check](https://github.com/IshiokaNagato-AQ/ReChord-iOS/actions/runs/50730353023) · [IPA](https://github.com/IshiokaNagato-AQ/ReChord-iOS/actions/runs/50730353082) · [Smoke](https://github.com/IshiokaNagato-AQ/ReChord-iOS/actions/runs/50730099580) |
| **Phase 3 — Lyrics Engine + Expanded Lyrics View** | `034cfa5` | New `Sources/Lyrics/` module (`LyricsModels`, `LRCParser`, `LyricsCache`, `LyricsProviders`, `LyricsService`) supporting BetterLyrics (TTML), LRCLIB (`/get` + `/search`), NetEase (`yrc`/`lrc`), and a new read-only YouTube Music InnerTube lyrics client (`/next` → `MPLYt` → `/browse`). Includes `±3 s` match validation, `8 s` per-provider timeout, `Caches` disk + ~24h negative cache, `0.1 s` per-song offset + reset, `StringTransform.toLatin` romanization, `ExpandedLyricsView` (`Motion`/`Lift`/`Wave`/`Plain`, auto-scroll, tap-to-seek, word-by-word when supplied, `"source: <provider>"` footer) wired into `NowPlayingView`, and offline `LyricsEngineTests`. | [Check](https://github.com/IshiokaNagato-AQ/ReChord-iOS/actions/runs/50734784167) · [IPA](https://github.com/IshiokaNagato-AQ/ReChord-iOS/actions/runs/50734784042) |
| **Auth & YouTube Age-Gate / HLS Fixes** | `36bfdae`..`0d2cad3` | Coalesced Spotify token harvests + 429 fallback, YouTube `SAPISID1P`/`3P` + `LOGIN_INFO` cookie capture, `YouTubeWebStreamResolver` authenticated WebView fallback, and HLS segment probing to reject `403 /n/` manifests. | [Check](https://github.com/IshiokaNagato-AQ/ReChord-iOS/actions/runs/50762386981) · [IPA #29](https://github.com/IshiokaNagato-AQ/ReChord-iOS/actions/runs/50762386850) |
| **Phase 4 — Home, Explore, Radio & Search** | *(this commit)* | Split `ExploreSearchView.swift` into `CatalogModels.swift`, `HomeFeedView.swift` (preserving Phase 2.5 Spotify Front Screen & Source Switch + upgraded `TopPicksShelf`, Recents, Radio shortcut, Find Your Mood), `ExploreCatalogView.swift` (YouTube shelves + 2-column duotone Moods & Genres sleeves + `MoodPlaylistDetailView`), `RadioMixesView.swift` (Signature Stations + Made for You + live shelves), `SearchCatalogView.swift` (`SquirclePillShape` bar, `ReChordSegmentedControl` scope, filter chips, Top Result card, persisted `SearchHistoryStore`), full `rechordPalette` support, and `CatalogAndSearchTests`. | Pending |

---

## 4. What Is NEXT — Remaining UI Port Roadmap

Detailed specifications for every phase live in `docs/ui-port-spec.md` (§1–§10).

### Next Up: **Phase 5 — Library & Local Music**
- **Primary file(s):** `Sources/UI/LibraryView.swift`
- **Deliverables:** Hub + Tabs toggle, Songs / Hi-Res / Albums / Artists / Folders / Recently Added / Recently Played / Most Played, **A–Z jump rail**, sort menu, pinned inline local search with **Play / Shuffle** buttons, full `@Environment(\.rechordPalette)` support — **preserving Phase 2.5's Spotify-first section when connected**.

### Upcoming Phases (After Phase 5)
| Phase | Scope | Target Files |
| :--- | :--- | :--- |
| **Phase 6** | Queue Screen rebuild (`Familiar \| Discovery` pill, `Select` mode, sections, drag-to-reorder, swipe Remove/Queue with Undo toast; unify `QueueView.swift` & `NowPlayingView` inline queue) | `Sources/UI/QueueView.swift`, `Sources/UI/NowPlayingView.swift` |
| **Phase 7** | Now Playing — Default Skin (Portrait & Landscape 2-column, `ArtworkMeshBackdrop`, `NerdStats`, marquee, single-line lyric strip wired to `LyricsService`, `ThinSlider` + Lossless shimmer, native `AVRoutePickerView` AirPlay) | `Sources/UI/NowPlayingView.swift` |
| **Phase 8** | Now Playing — Vinyl Skin, Vinyl Studio & Skin Picker (16 finishes with cached `640×640` wax texture, `28°/s` spin, drag-to-seek tonearm, `Default`/`Vinyl`/`Poster` picker) | New `VinylNowPlayingView.swift`, `VinylStudioView.swift`, `PlayerSkinPickerView.swift` |
| **Phase 9** | Now Playing — Poster Skin (curved Bezier artwork mask, curved rim seekbar + 24-bar visualizer, expressive word-by-word lyrics powered by Phase 3 `LyricsService`) | New `PosterNowPlayingView.swift` |
| **Phase 10** | Settings & Display-Only Audio Pipeline (inset grouped `14 pt` cards, live settings search, Appearance/Skin/Vinyl links, Accounts, Folders, Diagnostics Log, Credits, display-only 5-stage Audio Pipeline modal from `AudioSessionSnapshot`) | `Sources/UI/AudioSettingsView.swift` |

*Out of scope for the UI port:* Tape Deck skin, Equalizer DSP (Milestone M3), USB DAC drivers, Google Cast, Wear OS/Car/TV.

---

## 5. Repository & Architecture Map

```text
Sources/
  App/        ReChordApp.swift                 App entry, AppearanceSettings theme wiring
  Audio/      PlaybackController.swift         [GUARDED] Dual engine (CoreAudio gapless + AVPlayer)
              OnlineStreamResourceLoader.swift [GUARDED] Chunked Range proxy for googlevideo
              GaplessPCMDecoder.swift          [GUARDED] MP3/AAC priming/padding trim & PCM decode
              PlaybackQueue.swift              Queue state struct (shuffle, repeat, upNext)
              AudioSessionSnapshot.swift       Live AVAudioSession route/rate/channels/buffer reader
  Backend/    AuthStore.swift, LocalAuth.swift, KeychainTokenStore.swift, BackendClient.swift, LoginView.swift
  Library/    LibraryStore.swift, BookmarkStore.swift, AudioTagReader.swift, ListeningHistoryStore.swift
  Lyrics/     LyricsModels.swift               [Phase 3] Models, ±3s validator, toLatin romanizer
              LRCParser.swift                  [Phase 3] LRC, Enhanced LRC, NetEase YRC, BetterLyrics TTML, plain
              LyricsCache.swift                [Phase 3] Caches disk cache (~24h negative TTL) + offset prefs
              LyricsProviders.swift            [Phase 3] BetterLyrics, LRCLIB, NetEase, YouTube Music (read-only)
              LyricsService.swift              [Phase 3] Priority fallback, 8s timeout, cancellation
  Models/     Track.swift                      Track, ImportedFolder, AlbumGroup, ArtistGroup
  Online/     AppLog.swift                     [GUARDED] Rotating diagnostic log + redaction
              YouTubeMusicClient.swift         [GUARDED] InnerTube search/home/radio/stream resolver
              YouTubeAuth.swift                [GUARDED] Optional YouTube sign-in WebView
              SpotifyWebAuth.swift             [GUARDED] Web-login token harvest + Pathfinder GraphQL
              SpotifyWebLoginView.swift        [GUARDED] Spotify login WebView sheet
              SpotifyOAuth.swift               [GUARDED] Shared SpotifyAccountStore (Web + PKCE OAuth)
              SpotifyImportService.swift       Public Spotify embed HTML parser
              SpotifyMatchCache.swift          [Phase 2.5] Spotify track ID -> YouTube videoId cache
              SpotifyTrackMatcher.swift        [Phase 2.5] Duration/keyword-aware YouTube matcher
              SpotifyQueueCoordinator.swift    [Phase 2.5] Ordered queue + lookahead=2 pre-matcher
              SpotifyFrontScreenStore.swift    [Phase 2.5] Home source switch, independent shelves, mix matcher
  UI/         ContentView.swift                AppModel (shared stores) + 4-tab floating glass shell
              ReChordTheme.swift               Theme modes, palettes, SF Pro scale, radii, spacing
              SharedComponents.swift           Reusable cards, shimmer skeletons, pills, chips, ThinSlider
              CatalogModels.swift              [Phase 4] Mood/genre/station catalogs, SearchHistoryStore, grouping
              HomeFeedView.swift               [Phase 4] Home (Phase 2.5 Spotify switch + TopPicks + Recents + Moods)
              ExploreCatalogView.swift         [Phase 4] Explore (YouTube shelves + 2-col duotone Moods & Genres)
              RadioMixesView.swift             [Phase 4] Radio (Signature Stations + Made for You + Mix shelves)
              SearchCatalogView.swift          [Phase 4] Search (Squircle bar, filters, Top Result, Recent Searches)
              SpotifyFrontScreenComponents.swift [Phase 2.5] Source switch, Spotify shelves, previews
              LibraryView.swift                Library hub (Spotify-first when connected), Local Music, History
              SpotifyLibraryView.swift         Spotify connect flows + collection detail screen
              NowPlayingView.swift             MiniPlayerBar, full-bleed player, inline Queue, Lyrics toggle
              ExpandedLyricsView.swift         [Phase 3] Full-screen lyrics (4 animation styles, tap-to-seek)
              AudioSettingsView.swift          Audio route, Accounts, Folders, Appearance, Diagnostics, Credits
              ArtworkView.swift, DocumentPicker.swift, QueueView.swift (unused legacy queue view)

Tests/
  ReChordTests/    13 unit test files (all offline; run on every `ReChord Check`)
  ReChordUITests/  ReChordSmokeUITests.swift (runs on `simulator-smoke.yml`)

backend/           Optional home-Wi-Fi Node.js backend (not used by iOS app; tested in `ReChord Check`)
docs/              ui-port-spec.md + release notes (v0.3.0 – v0.3.4)
Technical debt.md  Full bug + technical debt audit and sprint remediation roadmap
```

---

## 6. Build, Test & CI Workflows

This repository is developed primarily from Windows without local Xcode, using GitHub Actions macOS runners for all builds and tests:

| Workflow | File | Trigger | Output |
| :--- | :--- | :--- | :--- |
| **ReChord Check** | `.github/workflows/check.yml` | Push/PR to `develop` / `main` | XcodeGen + `ReChordTests` (iOS Simulator) + `backend` Node tests |
| **ReChord Preview IPA** | `.github/workflows/preview-ipa.yml` | Push to `develop` | Unsigned arm64 `ReChord-Preview-*.ipa` (`com.rechord.preview`, 14-day artifact) |
| **ReChord Simulator Smoke Test** | `.github/workflows/simulator-smoke.yml` | Manual (`gh workflow run simulator-smoke.yml --ref develop`) or `Tests/ReChordUITests/**` change | Simulator PNG screenshots + H.264 recording |
| **ReChord iOS Release** | `.github/workflows/ios.yml` | Push to `main` | Signed-off unsigned release IPA + `SHA256SUMS.txt` + GitHub Release |

On macOS with Xcode 16+ and XcodeGen installed, see `CONTRIBUTING.md` for local `xcodegen generate --spec project.yml` and `xcodebuild test` commands.

---

## 7. Known Caveats, Deferred Items & Technical Debt

- **Deferred from Phase 2:** Scroll-collapsed inline tab bar (`docs/ui-port-spec.md` §7.2) and reduced-motion `±20%` horizontal slide transition (§7.3; currently snaps cleanly when `Reduce Animation` is enabled).
- **Spotify "Made for you" endpoint note:** Existing Spotify queries only cover `libraryV3`, `fetchPlaylist`, `fetchLibraryTracks`, and standard REST user endpoints — there is no Spotify Home feed query in the codebase. `"Made for you"` filters loaded playlists by exact case-insensitive mix names (`Daily Mix 1–6`, `Discover Weekly`, `Release Radar`, `On Repeat`, `Repeat Rewind`) and hides the shelf if empty.
- **Spotify Web Cookie (`sp_dc`) REST limits:** Spotify occasionally returns 401/403 for REST `/v1/me/top/tracks` and `/v1/me/player/recently-played` under web cookies. On Home, those shelves fail independently with `"Couldn't load, tap to retry"` without blocking Liked Songs / Playlists; tapping *See all* retains the on-device history fallback.
- **CI Simulator runs signed-out:** `ReChordSmokeUITests` runs without a logged-in Spotify account, so connected Spotify front-screen states are verified via `#Preview` mocks (`SpotifyFrontScreenComponents.swift`) and offline unit tests (`SpotifyFrontScreenTests.swift`).
- **Light Mode & deeper engine technical debt:** Main legacy screens (`ExploreSearchView`, `LibraryView`, `SpotifyLibraryView`, `NowPlayingView`) still contain hardcoded dark colors (to be migrated to `@Environment(\.rechordPalette)` during Phases 4–10). See **`Technical debt.md`** for the full catalog of 35 bugs and 8 structural debt items (including guarded-file audio/security fixes recommended for a dedicated stabilization pass outside the UI port phases).
