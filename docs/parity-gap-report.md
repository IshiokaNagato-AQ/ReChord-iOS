# ReChord Android → iOS 1:1 UI Parity Gap Report

- **Android Reference:** `dabestakoh/ReChord` @ `0931010` (`v1.30.1`, GNU GPL-3.0, checked out in sibling folder `../ReChord-android-ref`)
- **iOS Target Audited:** `ReChord-iOS` on branch `ui-parity` (branched from `develop` @ `f9d5840`, app `v0.3.4` build `7`)
- **Audit Scope:** Read-only comparison of every screen, chrome bar, dialog/sheet, empty/loading state, animation, and gesture. No app code was modified in this audit.
- **Locked iOS Decisions & Guardrails Preserved:**
  - 4-tab bottom bar order stays **Home / Explore / Library** (pill) + detached **Search** (circle), with **Local Music** inside **Library**.
  - **Spotify-first Home & Library** (Phase 2.5) stays intact when Spotify is connected.
  - **Settings**, **Diagnostics Log**, and **GPL-3.0 Credits** remain always reachable; **Queue** remains reachable from both **Mini-Player** and **Now Playing**.
  - Guarded playback/streaming/auth/`AppLog` files remain off-limits; zero third-party dependencies.
- **Effort Scale:** `S` (≤ 0.5 day / localized view polish), `M` (1–2 days / screen rebuild or custom canvas), `L` (3+ days / multi-view system, complex physics, or new subsystem).
- **Platform Classification Tags:**
  - `ADAPT`: Feasible on iOS, but uses native iOS equivalent (e.g. `AVRoutePickerView` instead of Cast, `DocumentPicker` instead of SAF).
  - `DISPLAY-ONLY`: Visual parity only; backed by honest `AVAudioSession` telemetry without unsupported hardware control.
  - `SKIP`: Impossible or inappropriate on sideloaded iOS (e.g. `libusb` DAC driver, Wear OS, Android TV).

---

## 1. Tab Bar & Top Chrome

- **Android Sources:** `app/.../ui/app/AppChromeBars.kt`, `app/.../ui/components/GlassNavBar.kt`, `app/.../ui/components/FloatingBottomBar.kt`, `app/.../ui/components/floatingtabbar/FloatingTabBar.kt`, `app/.../ui/components/FrostedTopBar.kt`, `app/.../ui/components/TopFadeBlur.kt`, `app/.../ui/components/BottomFadeScrim.kt`
- **iOS Sources:** `Sources/UI/ContentView.swift`, `Sources/UI/ReChordTheme.swift`, `Sources/UI/SharedComponents.swift`
- **Effort:** `M`

### What Already Matches
- 4-tab floating Liquid Glass layout (`Home`, `Explore`, `Library` inside a capsule + detached circular `Search` button), max width `440 pt`, `19 pt` horizontal gutter, `6 pt` bottom lift.
- Fixed icon/label vertical baselines, spring active-pill indicator (`matchedGeometryEffect`), `140 ms` fade tab transition, VoiceOver hiding for inactive tabs.
- `BottomChromeBackdrop` height (`180 pt` / `254 pt` with mini-player) and `Reduce Blur` fallback.

### Differences
- **Scroll-Collapsed Inline Bottom Bar (Missing):** Android's `GlassNavBar` / `FloatingTabBar` collapses on downward scroll (`>= 50 pt`) into a single `48 pt` row (`INLINE_GUTTER = 28 pt`, `INLINE_SPACING = 14 pt`): `[Active Tab circle] [Compact Now Playing pill (no Next button)] [Search circle]`, and expands back on scroll up or active-tab tap. iOS always stays expanded.
- **Tap Active Tab to Scroll to Top (Missing):** Android scrolls the active tab's list smoothly (`550 ms` eased) back to top when tapping the already-selected tab; iOS ignores taps on the active tab (`guard selectedTab != tab else { return }`).
- **Tab Bar Dimensions & Icon Size:** Android expanded bar is `62 pt` tall (`TAB_ICON_SIZE = 28 dp`, Search circle `62 dp`, unselected alpha `0.65`). iOS uses `54 pt` inner height (`62 pt` with `4 pt` padding) with `19 pt` icons and `58 pt` Search circle (`0.62` alpha).
- **Top Chrome (`FrostedTopBar` + `TopFadeBlur`):** Android renders a floating `52 pt` top bar with a `24 pt` progressive `TopFadeBlur` scrim (`TopFadeBlur.kt`) that fades in as content scrolls, a circular `44 pt` glass Back button on pushed pages, and a grouped glass pill on the top-right (`ArtworkPageActions`) holding up to 3 icons (`Search`, `Sort`, `Avatar`). iOS uses standard `NavigationStack` nav bars on pushed pages and individual ungrouped top bars inside each tab's `ScrollView` (so top chrome scrolls away instead of floating over `TopFadeBlur`).
- **Reduced Motion Tab Transition:** Android switches to a `150 ms` `±20%` horizontal slide when `Reduce Animation` is enabled; iOS snaps with `nil` animation.
- **Landscape Side-by-Side Chrome (Missing):** On wide/landscape windows (`width >= 560 pt && width > height`), Android places the tab bar and mini-player side by side (`min(880 pt, width - 96 pt)`). iOS stacks them vertically in all orientations.

### Platform Notes
- `ADAPT`: Keep native iOS `NavigationStack` edge-swipe-back gesture alongside floating circular glass back buttons on detail screens.
- `ADAPT`: Keep iOS's locked 4-tab order (`Home / Explore / Library / Search`) rather than Android v1.30.1's `Home / Library / Local Music / Search`.
- `SKIP`: Android `Kyant0/backdrop` custom AGSL RuntimeShader refraction — iOS uses `.ultraThinMaterial` + `glassTint` + `0.5 pt` specular rim.

---

## 2. Mini-Player

- **Android Sources:** `app/.../ui/components/MiniPlayer.kt`, `app/.../ui/components/GlassNavBar.kt` (`GlassNowPlaying`), `sharedUi/.../ui/player/PlayerDock.kt`, `sharedUi/.../ui/player/PlayerPlayPauseMotion.kt`, `sharedUi/.../ui/player/PlayerSkipMotion.kt`
- **iOS Sources:** `Sources/UI/NowPlayingView.swift` (`MiniPlayerBar`)
- **Effort:** `M`

### What Already Matches
- Capsule glass pill (`56 pt` height, `40 pt` `8 pt`-radius art, `12 pt` horizontal / `8 pt` vertical padding, `8 pt` gap above tab bar).
- Horizontal drag (`>= 72 pt`) skips next/previous; vertical pull-up (`PULL_BIAS = 1.5`) opens Now Playing; direct **Queue** button is present (required iOS guardrail).
- Loading spinner replaces Play/Pause while resolving streams.

### Differences
- **Interactive Sheet Pull & Shared-Element Artwork Dock (Missing):** On Android, pulling up on the mini-player continuously drives the Now Playing sheet (`MiniPlayerPull`) with rubber-band lift (`pullLift` with `PULL_LIFT_EASE = 72 dp`, `PULL_LIFT_RATE = 0.5`) and flies the artwork directly from the mini-player thumbnail to Now Playing (`PlayerDock` / `playerDockArt`). On iOS, vertical drag only offsets up to `18 pt` and triggers a standard `.fullScreenCover` modal after finger release.
- **Press Scale Feedback (Missing):** Android `GlassNowPlaying` scales to `1.04×` (`spring(StiffnessMediumLow)`) on press; iOS has `.buttonStyle(.plain)` with no scale response.
- **Transport Glyph Motion & Sizing:** Android uses animated `PlayerPlayPauseGlyph` and `PlayerSkipGlyph` (`32 dp` glyph in `40 dp` slot, `8 dp` gap) and `13 pt` Semibold / `12 pt` Regular title/artist. iOS uses static SF Symbols (`18 pt` / `16 pt`) and `.subheadline` / `.caption`.
- **Inline Compact Density (Missing):** Paired with the collapsed tab bar, Android switches `GlassNowPlaying` to `48 pt` tall with `30.4 pt` art (`5.7 pt` corner) and hides the Next button.
- **Music Video 16:9 Thumbnail:** Android widens the thumbnail to `71×40 dp` when a music video is playing.

### Platform Notes
- `ADAPT`: Keep the direct **Queue** button on the iOS Mini-Player (mandatory reachability guardrail, even though Android omits Queue from the Mini-Player pill).
- `SKIP`: Listen Together host-lock swipe blocking (`controlsLocked`) — Listen Together is not on iOS.

---

## 3. Home Screen

- **Android Sources:** `sharedUi/.../ui/screens/HomeScreen.kt`, `sharedUi/.../ui/screens/TopPicksShelf.kt`
- **iOS Sources:** `Sources/UI/HomeFeedView.swift`, `Sources/UI/SpotifyFrontScreenComponents.swift`
- **Effort:** `M`

### What Already Matches
- Top-left `ReChordLogoMark` + top-right circular account/settings button (green broadcast Spotify icon already removed).
- `Featured` (`TopPicksShelf`), `Recents` 4-row multi-column shelf, `Radio` shortcut row, `Find Your Mood` horizontal shelf, and standard `150 pt` YouTube shelf carousels.
- `Spotify | YouTube Music | Mixed` front-screen switch and ordered Spotify shelves when connected.

### Differences
- **TopPicksShelf Sizing & Card Polish:**
  - Android dynamically computes card width `(available - 56 pt).clamped(1..540 pt)` and height `min(width * 1.18, windowHeight * 0.56, 460 pt)`. iOS hardcodes `316 × 356 pt`.
  - Android's `Continue Listening` card pill says `"Now Playing"` with **no leading icon** (`home.jpg`), and does **not** put a ReChord monogram on artwork-led cards (only on branded/mood/station cards). iOS adds a `play.fill`/`waveform` icon inside the pill and stamps a `16 pt` logo on every Featured card.
  - Android supports 9 distinct `TopPickKind` variants (`Continue Listening`, `New from <Artist>`, `Because you like <Song>`, `More like <Artist>`, `Personal Station`, `Discovery Station`, `Mood for You`, `New Release Mix`, `Rediscover`) with custom Canvas vector artwork (folded chevrons, fan shards) for Made for You stations. iOS only renders track artwork with generic `"Continue Listening"` / `"Featured Pick"` eyebrows.
  - Android pre-computes blurred backdrops off-main-thread (`rememberBlurredBackdrop`) and warms the first 2 cards for up to `600 ms` before revealing to prevent pop-in.
- **Recents Section:**
  - Android uses `min(0.88 * available, 400 pt)` column width with horizontal paging/peeking, animated 3-bar `SearchPlayingBars` overlay on the playing track, and a full `SongActionsMenu` on `⋮` tap / long-press. iOS hardcodes `300 pt` column width, shows a static `waveform` icon, and `⋮` is non-interactive (only `.contextMenu` with "Play Next").
- **Find Your Mood Tiles:** Android includes a `"Show all"` button on the `Find Your Mood` header that opens a full Moods grid, plus richer illustrated/gradient mood cards with taglines. iOS has no `"Show all"` action.
- **Home Section Visibility Customization:** Android allows toggling individual Home sections (`HomeSections`) in Settings. iOS has no section customization.
- **Infinite Scroll Continuation (`onLoadMore`) & Shelf Long-Press Menus:** Android pages additional YouTube Home shelves on scroll and opens `BrowseActionsMenu`/`SongActionsMenu` on long-press. iOS loads only the initial page and has no long-press menu on shelf cards.

### Platform Notes
- `ADAPT`: Preserve Phase 2.5's `Spotify | YouTube Music | Mixed` source switch and Spotify shelves as an iOS enhancement over Android.
- `SKIP`: Apple Music / Spotify Canvas motion video clips (`CardMotion` / `CanvasArtworkPlayer`) inside `TopPicksShelf` cards.
- `SKIP`: `ReplayYearButton` badge beside the top-left wordmark (Replay Year Stories are not ported).

---

## 4. Explore Screen

- **Android Sources:** `sharedUi/.../ui/screens/ExploreScreen.kt`
- **iOS Sources:** `Sources/UI/ExploreCatalogView.swift`, `Sources/UI/CatalogModels.swift`
- **Effort:** `S`

### What Already Matches
- `displayLarge` `"Explore"` header, New Releases / featured horizontal shelves, 2-column `Moods & Genres` grid with `1.72` aspect ratio, `18 pt` corner radius, and `28%` left stripe / `72%` right panel split.
- `MoodPlaylistDetailView` pushed on tap with `Play` / `Shuffle` buttons and track list.

### Differences
- **Duotone Artwork Sleeves:** Android `MoodGenreSleeve` renders **real category artwork** on the `72%` right panel filtered through a luminance-mapped duotone `ColorMatrix` (`shadow = lerp(base, Black, 0.68)`, `highlight = lerp(base, White, 0.32)`), with only the title in the top-left (no subtitle, no SF Symbol watermark). iOS uses a static hardcoded catalog with CSS-style gradients, a subtitle line, and a trailing SF Symbol watermark.
- **Live Explore Data vs Home Shelves:** Android fetches live YouTube Music `Moods & Genres` categories + `New Releases` shelf. iOS calls `fetchHomeShelves()` for the top shelves and uses a static local `ExploreMoodCatalog` list for the 2-column grid.
- **Responsive Grid Columns:** Android adapts column count by viewport width (`moodColumns(maxWidth)`: 2 on phone, 3–4 on iPad/landscape); iOS locks to 2 columns.
- **Header Layout:** iOS adds an extra `"Radio"` capsule button next to Settings in the Explore header; Android keeps only the standard floating top bar.
- **Skeleton State:** Android shows `ExploreSkeletonRows` (matching 2-column `1.72` aspect shimmer cards); iOS only shimmers the top shelf and immediately shows the static mood grid.

### Platform Notes
- `ADAPT`: Keep Explore as a first-class bottom tab (locked iOS tab decision) rather than only a Home shortcut row.

---

## 5. Radio / Mixes Screen

- **Android Sources:** `sharedUi/.../ui/screens/MixesScreen.kt`
- **iOS Sources:** `Sources/UI/RadioMixesView.swift`, `Sources/UI/CatalogModels.swift`
- **Effort:** `S`

### What Already Matches
- `displayLarge` `"Radio"` heading, 3-column `Signature Stations` square tiles (`12 pt` radius, centered `ReChordLogoMark`, bottom title), `Made for You` horizontal feature carousel (`240 pt` wide, `14 pt` radius), and mood mix shelves below.

### Differences
- **Station Tile Artwork Blur:** Android `StationTile` loads the mix's real artwork (`TILE_BLUR_ART_PX`), overscans and blurs it (`TILE_BLUR_RADIUS`), and adds a veil (`TILE_VEIL_ALPHA` / fallback when `Reduce Blur` is on). iOS renders a 2-color linear gradient with no artwork wash.
- **Made for You Feature Cards:** Android `FeatureCarousel` uses dynamic `ArtworkPalette` extracted from each mix's real cover art to tint the card's bottom wash and shows real YouTube Music `My Mix` playlists; iOS uses static `RadioStationCatalog` gradient cards and fetches `fetchHomeShelves()` for the bottom shelves.
- **Adaptive Grid Columns:** Android switches `StationGrid` to 3 columns (phone), 4 (medium/landscape), 6 (wide tablet); iOS is hardcoded to 3.
- **Signed-Out State & Long-Press:** Android shows `SignInBanner` when signed out of YouTube Music and supports long-press playlist menus on every tile/card. iOS has no signed-out prompt or context menu.

### Platform Notes
- `ADAPT`: Keep Radio reachable from both Home's shortcut row and Explore's header so discovery stays fast even when signed out of YouTube Music.

---

## 6. Search Screen

- **Android Sources:** `sharedUi/.../ui/screens/SearchScreen.kt`, `app/.../ui/app/AppChromeBars.kt` (`TopBarSearchAccessory`), `sharedUi/.../ui/components/SearchField.kt`
- **iOS Sources:** `Sources/UI/SearchCatalogView.swift`, `Sources/UI/CatalogModels.swift`
- **Effort:** `M`

### What Already Matches
- `SquirclePillShape` search field, `YouTube Music | Local Library` segmented switcher (`ReChordSegmentedControl`), filter pills (`All`, `Songs`, `Artists`, `Albums`), persisted `Recent searches` with Clear + per-row remove, `Top Result` card (`72 pt` art + Play button), and song row skeletons.

### Differences
- **Search Field Placement & Auto-Focus:** Android docks the search field directly inside the floating `FrostedTopBar` (`TopBarSearchAccessory`) and auto-focuses + opens the keyboard when tapping the Search tab. iOS places a `"Search"` displayLarge header above the field and does not auto-focus on tab selection.
- **Source Switcher Auto-Hide:** Android wraps the `YouTube | Library` switcher in `AnimatedVisibility(visible = query.isEmpty())` so it collapses while typing to maximize result space. iOS keeps the switcher permanently visible.
- **Filter Control Style & Options:** Android uses `PillSegmentedControl` (not horizontal `ReChordChip`s) and includes `Playlists` (`All`, `Songs`, `Albums`, `Artists`, `Playlists`). iOS uses `ReChordChip` pills and omits `Playlists`.
- **Live Autocomplete Suggestions & Typeahead Media Results (Missing):** Android shows live text completion suggestions (with `↗` fill-in arrow) plus instant typeahead media rows while typing before hitting Submit. iOS only shows static hardcoded `quickSuggestions` and requires explicit Submit.
- **Swipe-to-Queue & Pagination (`onLoadMore`):** Android wraps result rows in `SwipeToQueueBox` and pages more results on scroll. iOS has neither swipe-to-queue nor pagination.
- **Top Result Card Styling:** Android's `TopResult` card has `10 pt` radius, a circular Play button + Add-to-Playlist button, and opens Artist/Album detail pages on tap. iOS puts two full-width pill buttons (`Play`, `Play Next`) beneath the artwork, and tapping an Artist or Album group just starts playing its tracks instead of opening a detail screen.

### Platform Notes
- `SKIP`: `Addons` search scope (QuickJS third-party provider addons are not on iOS).

---

## 7. Library Hub

- **Android Sources:** `sharedUi/.../ui/screens/LibraryScreen.kt`, `app/.../ui/screens/LibraryPhoneParts.kt`, `app/.../ui/screens/HistoryScreen.kt`
- **iOS Sources:** `Sources/UI/LibraryView.swift`, `Sources/UI/SpotifyLibraryView.swift`
- **Effort:** `M` *(Planned in Phase 5)*

### What Already Matches
- `displayLarge` `"Library"` heading, iOS-style link rows (`54 pt` min height, leading icon, title, trailing detail + chevron, inset hairline dividers), `On Device` album shelf, and `Listening History` screen (`Songs History` / `Top Songs`).
- Spotify-first section when Spotify is connected (Phase 2.5).

### Differences
- **Theme Token Migration (Broken in Light/AMOLED Mode):** `LibraryView.swift`, `LocalMusicView`, `ListeningHistoryView`, `AlbumDetailView`, and `ArtistDetailView` still hardcode `.white`, `.black`, and static `ReChordTheme.*` dark tokens instead of `@Environment(\.rechordPalette)`. Light mode renders white text on dark background here.
- **Playlists Shelf & "New Playlist" / "Import Spotify" Tiles:** Android displays a `Playlists` shelf with pinned-first ordering (`pinnedPlaylists`), a `+ New Playlist` tile, an `Import Spotify` tile, and `"Show all"` grid navigation (`LibraryGridShelf` caps shelves at 5 cards). iOS only shows Spotify playlists inside a list row and has no local/YouTube playlist creation.
- **YouTube Music Library Shelves:** Android renders the signed-in YouTube Music library (`Playlists`, `Albums`, `Artists`, `Subscriptions`) as `LibraryGridShelf` rows. iOS does not show YouTube Music library shelves.
- **Row Styling & Typography:** Android uses `ReChordTypography.bodyLarge`, `16 pt` page gutter (`PAGE_GUTTER`), and `24 pt` icons; iOS uses `20 pt` horizontal padding and default SwiftUI `.body` / `.title3.bold()`.

### Platform Notes
- `ADAPT`: Preserve Phase 2.5's Spotify-first section when connected and compact `"Connect Spotify"` banner when disconnected.
- `SKIP`: `Replay` cards row at top of Library, `Downloads`, `Song Cache`, `WebDAV`, and `SMB` link rows (until/unless those features are opted into).

---

## 8. Local Music & Detail Screens

- **Android Sources:** `app/.../ui/screens/LocalMusicHub.kt`, `app/.../ui/screens/LocalFolder.kt`, `app/.../ui/screens/LocalFolderCards.kt`, `app/.../ui/screens/LocalFolderChrome.kt`, `app/.../ui/screens/LocalLetterIndex.kt`, `app/.../ui/screens/DetailScreen.kt`, `app/.../ui/screens/DetailHeaders.kt`
- **iOS Sources:** `Sources/UI/LibraryView.swift` (`LocalMusicView`, `AlbumDetailView`, `ArtistDetailView`)
- **Effort:** `L` *(Planned in Phase 5)*

### What Already Matches
- Centered `"Local Music"` / `"Audio files on device"` / `"N Tracks · Xh Ym"` header (`local-music.jpg`).
- Full-width `Play` (white pill) + `Shuffle` (dark bordered pill) buttons, horizontal pill tabs (`Songs`, `Hi-Res`, `Albums`, `Artists`), `Hi-Res` badge on lossless rows, and `DocumentPicker` import menu.

### Differences
- **Hub vs Tabs Layout Toggle (Missing):** Android offers a Sony Walkman-style **Hub** (2-column tile grid, 3 on landscape, 4 on tablet, `16 pt` radius cards with icon, title, live item count) AND a **Tabs** mode (sticky pill bar), toggled via settings/top bar. iOS only has the 4-tab view.
- **Missing Categories (8 of 12 missing):** Android has **12 categories**: `Songs`, `Hi-Res`, `Albums`, `Artists`, `Album Artists`, `Genres`, `Years`, `Folders`, `Playlists`, `Recently Added`, `Recently Played`, `Most Played`. iOS only has 4 (`Songs`, `Hi-Res`, `Albums`, `Artists`).
- **A–Z Fast-Scroll Jump Rail (Missing):** Android renders a `32 pt` right-gutter A–Z letter index (`LocalLetterIndex.kt`) with haptic tick per letter and floating letter bubble on alphabetic sorts. iOS has no jump rail.
- **Sort Menu (Missing):** Android provides a top-bar Sort button (`LocalMusicSort`: Title, Artist, Album, Date Added, Duration, Sample Rate — asc/desc, per-tab options). iOS has no sort control.
- **Pinned Inline Search with Play/Shuffle (Missing):** Android's Local Music top bar includes a Search icon that opens a live inline search bar filtering across Artists, Albums, Folders, and Songs with Play/Shuffle on filtered results. iOS's `LocalMusicView` has `@State private var searchText` declared but **no search bar rendered in the UI**!
- **Top Chrome (`local-music.jpg`):** Android uses floating circular glass Back button + top-right glass action pill (`Search | Sort | Avatar`). iOS uses a standard nav bar with only a `+` circle menu.
- **Row Styling & Dividers:** Android `SongRow` has `16 pt × 4 pt` padding, `52 pt` art, `84 pt` inset hairline dividers, `Hi-Res` pill badge, and interactive `⋮` menu button. iOS has no inset dividers and uses `.contextMenu` only.
- **Multi-Select & Bulk Actions (Missing):** Android supports long-press multi-select (`Play Next`, `Add to Queue`, `Add to Playlist`, `Remove from Library`).
- **Theme Token Migration:** Hardcoded dark colors throughout `LocalMusicView` and detail views.

### Platform Notes
- `ADAPT`: Keep iOS Files `DocumentPicker` + security-scoped bookmarks instead of Android SAF / `MANAGE_EXTERNAL_STORAGE` / volume scanner.
- `SKIP`: `"Delete from device"` file deletion on security-scoped external bookmarks (only `"Remove from Library"` is safe on iOS unless user-owned sandbox copy).

---

## 9. Queue Screen

- **Android Sources:** `sharedUi/.../ui/player/PlayerQueue.kt`, `sharedUi/.../ui/player/QueueSwipeRow.kt`, `sharedUi/.../ui/player/QueueSelection.kt`, `app/.../ui/components/QueueActionNotice.kt`
- **iOS Sources:** `Sources/UI/QueueView.swift` (unused/separate) & `Sources/UI/NowPlayingView.swift` (`inlineQueueContent`)
- **Effort:** `L` *(Planned in Phase 6)*

### What Already Matches
- Queue opens from both Mini-Player and Now Playing.
- Shows `"Queue"` header, `∞` icon, upcoming tracks list with tap-to-jump and single-item removal, and a compact bottom dock with track title/artist + transport controls + active Queue toggle button.

### Differences
- **Split / Duplicated Implementations:** `QueueView.swift` is a plain iOS `insetGrouped` `List` that differs completely from `NowPlayingView.inlineQueueContent`; Android has one unified `InlineQueue`.
- **Header Controls (Missing):** Android header has `"Queue"` on the left, a centered **`Familiar | Discovery`** segmented pill (`AutoplayModeHeaderPill`), and `"Select"` multi-select button on the right (no destructive `"Clear"` button in the top right).
- **Queue Sectioning (Missing):** Android splits the queue into `Previously played` (collapsible history toggle), `Next in queue` (user-added), `Next from <Source>` (context), and `AutoPlay` (`∞` + `"Similar music, selected to play next"` + save-to-playlist icon). iOS lumps everything under a flat `"Up Next"` list.
- **Drag-to-Reorder Handles (Missing):** Android renders `=` (`Icons.Rounded.DragHandle`) on the right of every row for smooth intra-section drag reordering (`200 ms` `QUEUE_ROW_MOTION`). iOS has no reorder handles or drag-to-reorder.
- **Swipe Gestures & Undo Toast (Missing):** Android `QueueSwipeRow` supports 45% swipe-left **Remove** (`#E35B67` reveal) and swipe-right **Add to queue**, with an animated **Undo** toast banner (`QueueActionNotice`). iOS uses a tiny `×` button with no undo.
- **Multi-Select Mode (Missing):** Android's `"Select"` mode shows checkboxes and a bottom bulk action bar (`Play Next`, `Add to Playlist`, `Remove`).
- **Bottom Dock Completeness (`queue-autoplay.jpg`):** Android's queue bottom dock has **5 circular glass buttons** (`⏮`, `⏸`, `⏭`, `♥`, `⋯`), centered `NerdStats` spec line, **Volume `ThinSlider`**, centered `Lossless` badge, **`[Lyrics] [Shuffle | Repeat | AutoPlay 3-segment capsule] [Active Queue square]`**, and output device caption. iOS only shows 3 circle buttons (`⏮`, `⏸`, `⏭`) and the Queue square.
- **Top/Bottom Fading Edges (Missing):** Android applies a `28 pt` `DstIn` alpha fade (`fadingEdges`) at top and bottom of the scrolling queue list.

### Platform Notes
- `ADAPT`: Wire `Familiar | Discovery` toggle to UI preference / existing radio queue refill without modifying guarded `YouTubeMusicClient` streaming internals.

---

## 10. Now Playing — Default Skin (Portrait & Landscape)

- **Android Sources:** `sharedUi/.../ui/player/NowPlayingScreen.kt`, `sharedUi/.../ui/player/LandscapePlayer.kt`, `sharedUi/.../ui/player/PlayerControls.kt`, `sharedUi/.../ui/player/ThinSlider.kt`, `sharedUi/.../ui/player/ArtworkMeshBackdrop.kt`, `sharedUi/.../ui/player/ExpandedPlayPauseMotion.kt`, `sharedUi/.../ui/player/PlayerSkipMotion.kt`, `sharedUi/.../ui/player/SongInfoTransition.kt`, `sharedUi/.../ui/theme/ArtworkPalette.kt`
- **iOS Sources:** `Sources/UI/NowPlayingView.swift`, `Sources/UI/ReChordTheme.swift` (`ArtworkMeshPalette`)
- **Effort:** `L` *(Planned in Phase 7)*

### What Already Matches
- Full-bleed edge-to-edge artwork dissolving smoothly into an artwork-extracted gradient backdrop.
- Top grabber pill, centered audio spec line (tappable to open Audio Pipeline), title/artist row, scrubber with elapsed / badge / remaining, large centered transport controls, bottom action strip, and output route caption.

### Differences
- **Top Bar & Origin Caption (`now-playing-default.jpg`):** Android has a centered grabber handle with `"Playing from <Source>"` directly underneath (tappable to jump to source) and **no top-left circular `chevron.down` button** (swipe down dismisses). Android also applies a top status-bar luminance scrim (`0.16..0.65`).
- **Artwork Modes & Interactions:**
  - Android supports **Framed (`8 pt` rounded card)** vs **Full-Bleed** artwork modes, **paused artwork shrink** (`1.0 ↔ 0.86`, spring `0.75 / 420`), **horizontal swipe on artwork** to skip tracks with `SongInfoTransition` (`220 ms` settle), **upward swipe on artwork** to open Queue (`280 ms` sleeve collapse into `54 pt` header thumb), and **long-press on artwork** to open the Skin Picker (`openLayoutOnHold`). iOS has none of these.
- **Dynamic Palette & Animated Mesh Backdrop:** Android `ArtworkPalette.kt` quantizes `128×128` into 24 swatches with edge-band weighting (`0.18`), enforces dark accent luminance `>= 0.56`, crossfades in `260 ms`, and drives an animated multi-node `ArtworkMeshBackdrop` (`320 ms` crossfade). iOS extracts a simple `16×16` top/bottom average with static `LinearGradient` + two `RadialGradient`s.
- **Title/Artist Row (`GlassDiscPair` & Marquee):** Android uses marquee scrolling for long titles/artists and a **`GlassDiscPair`** (Star/Like disc + `⋯` More disc opening `SongActionsMenu`). iOS has static truncated text and only a single `⋯` button that opens `AudioPipelineSheet`.
- **Single-Line Synced Lyric Strip (Missing):** Android renders a live tappable single-line synced lyric strip (`ulil bogo malhae jakku jakku >`) with progressive word highlight directly above the scrubber (`now-playing-default.jpg`). iOS has no inline lyric strip (lyrics only load after tapping the Lyrics button).
- **Scrubber (`ThinSlider` vs system `Slider`) & Lossless Shimmer:** Android uses thumb-less `ReChordThinSlider` (`7 pt` idle → `12 pt` dragging with spring `0.50 / 400`) and a shimmering `Lossless` wave emblem (`1400 ms` sweep + `4600 ms` rest). iOS currently uses standard SwiftUI `Slider` (with a circular thumb!) even though `ReChordThinSlider` already exists in `SharedComponents.swift`!
- **Play/Pause Morph & Skip Conveyor Motion:** Android morphs Play↔Pause (`dampingRatio: 0.68, stiffness: 170`, press scale `0.90` in `100 ms`) and runs a `600 ms` cubic-Hermite arrowhead conveyor on Skip. iOS swaps static SF Symbols with no animation.
- **Volume Row (Missing):** Android shows a `ThinSlider` volume row flanked by `speaker.wave.1.fill` / `speaker.wave.3.fill` (`now-playing-default.jpg`). iOS has no volume slider in Now Playing.
- **Bottom Action Row:** Android has a clean **3-button row** (`Lyrics | Output/Cast | Queue`) because Shuffle/Repeat/AutoPlay live inside Queue. iOS crowds 5 buttons (`Lyrics | Shuffle | Output | Repeat | Queue`) into the bottom bar.
- **Landscape 2-Column Layout (Missing):** Android `LandscapePlayer.kt` (`landscape-default.jpg`) splits into a left full-bleed/framed artwork column (with `28%` right-edge dissolve + bottom 3-button strip) and a right column (drag handle, title/artist + `GlassDiscPair`, lyric strip, `ThinSlider`, transport, volume, spec line) that crossfades into Lyrics or Queue (`150 ms` in / `90 ms` out) while keeping artwork visible on the left. iOS has zero landscape adaptation (portrait VStack overflows on landscape).

### Platform Notes
- `ADAPT`: Replace Android Cast / `AudioOutputSheet` trigger with native iOS AirPlay (`AVRoutePickerView`) + route caption.
- `ADAPT`: Volume slider on iOS must bridge `MPVolumeView` (system volume) or hide cleanly if user prefers hardware buttons.

---

## 11. Now Playing — Vinyl Skin, Vinyl Studio & Skin Picker

- **Android Sources:** `sharedUi/.../ui/player/VinylRecord.kt`, `sharedUi/.../ui/player/VinylAppearanceEditor.kt`, `sharedUi/.../ui/player/AlternateNowPlaying.kt`, `sharedUi/.../ui/player/NowPlayingLayoutPicker.kt`
- **iOS Sources:** *Not implemented yet*
- **Effort:** `L` *(Planned in Phase 8)*

### What Already Matches
- Nothing yet (0% implemented on iOS).

### Differences (Full Port Needed)
- **Spinning Vinyl Disc (`now-playing-vinyl.jpg`):** `28°/s` rotation (`260 ms` spin-up, `230 ms` coast-down), circular album center label, radial groove sheen, `640×640` cached wax `CGImage` texture, drop-in spring (`0.86 / 360`).
- **16 Vinyl Finishes:** `Plain`, `Translucent`, `Smoked`, `Marbled`, `Swirl`, `Galaxy`, `Splatter`, `Split`, `Color-in-color`, `Shimmer`, `Metallic`, `Glitter`, `Picture disc`, `Pinwheel`, `Tri-Color`, `Gold Record`.
- **Color Modes:** `Black`, `Match album art`, `Custom` (presets + hex picker).
- **Interactive Metallic Tonearm:** Realistic counterweight, arm tube, headshell; pause lift (`0.42`, spring `0.84 / 420`), track-change lift/glide/lower (`80 / 180 / 85 ms`), and **drag-to-seek** by dragging the headshell along the groove arc.
- **Portrait Right-Rail `PlaybackPill` Stack:** Vertical column of 6 circular glass pills on the right (`Skin Switcher`, `⋯`, `♥`, `⏮`, `⏸`, `⏭`) with spring press/heart/skip-nudge physics; bottom track info + single-line lyric strip + spec line + volume `ThinSlider` + `Lossless` badge + 3-button bottom bar + output caption.
- **Landscape 2-Column Layout (`landscape-vinyl.jpg`):** Left vinyl + tonearm, right metadata/controls/lyrics/queue.
- **Vinyl Studio (`vinyl-studio.jpg`):** Live preview disc + `Black | Match album art | Custom` segmented control + 3-column grid of all 16 finish tiles (`16 pt` radius, white selection border).
- **Skin Picker (`NowPlayingLayoutPicker.kt`):** Visual card selector (`22 pt` radius) accessible from Settings or long-pressing Now Playing artwork.

### Platform Notes
- `ADAPT`: Skin Picker includes `Default`, `Vinyl`, `Poster` (omitting `Tape Deck` unless the user opts in from the feature list below).

---

## 12. Now Playing — Poster Skin

- **Android Sources:** `sharedUi/.../ui/player/PosterExpressiveLyrics.kt`, `sharedUi/.../ui/player/AlternateNowPlaying.kt`, `sharedUi/.../ui/player/SyncedLyricsPanel.kt`
- **iOS Sources:** *Not implemented yet*
- **Effort:** `L` *(Planned in Phase 9)*

### What Already Matches
- Real `LyricsService` with word-timed BetterLyrics/NetEase + line-synced LRCLIB + plain YouTube Music fallback is already built (Phase 3) and ready to power Poster.

### Differences (Full Port Needed)
- **Curved Bezier Artwork Mask (`now-playing-poster.jpg`):** Top artwork clipped by a sweeping S-curve (portrait) or right-edge curve (landscape) seamlessly merging into the artwork-tinted backdrop.
- **Curved Rim Seekbar + 24-Bar Rim Visualizer:** Curved progress track hugged directly along the artwork's Bezier rim with elapsed (`1:42`) and remaining (`-0:58`) labels at the ends, expandable on touch (`spring(0.70, 340)` / `1400 ms` hold), plus a subtle 24-bar visualizer along the rim.
- **Expressive Word-by-Word Lyrics:** Binary-searched dynamic font size (`12..116 pt`, `0.96×` line height, `-0.035 em` tracking), `1.55×` emphasis on short active words, `0.86×` / `0.74×` compression on long words, per-word analytical enter/exit (`560 ms` / `460 ms`), singing glow/sweep, original/sub-line underneath, and 3-dot interlude animation (`70 ms` stagger, spring `0.55 / 260`).
- **Right-Rail `PlaybackPill` Stack & Bottom Strip:** Identical right-rail controls and bottom metadata/volume/3-button strip as Vinyl (`now-playing-poster.jpg`), plus 2-column Landscape layout (`landscape-poster.jpg`).

### Platform Notes
- `ADAPT`: Rim visualizer uses lightweight UI animation synced to `isPlaying` rather than tapping raw PCM audio buffers (keeps guarded playback engine untouched).

---

## 13. Expanded Lyrics

- **Android Sources:** `sharedUi/.../ui/player/PlayerLyrics.kt`, `sharedUi/.../ui/player/SyncedLyricsPanel.kt`, `sharedUi/.../ui/player/LyricsOffsetSheet.kt`, `sharedUi/.../ui/player/LyricsProviderSheet.kt`, `sharedUi/.../ui/player/LyricsControlsGesture.kt`
- **iOS Sources:** `Sources/UI/ExpandedLyricsView.swift`, `Sources/Lyrics/*`
- **Effort:** `M`

### What Already Matches
- 4 animation styles (`Motion`, `Lift`, `Wave`, `Plain`), `34 pt` Heavy synced / `30 pt` unsynced / `23 pt` backing vocal / `20 pt` romanization scale, `400 ms` `cubicBezier(0.41, 0.0, 0.12, 0.99)` auto-scroll, tap-to-seek, `0.1 s` timing offset + reset, `StringTransform.toLatin` romanization, `"source: <provider>"` footer, manual scroll detection with `"Sync"` resume pill, and `Reduce Animation` / `Reduce Blur` support.

### Differences
- **Continuous Per-Syllable Sweep & Held-Note Bloom:** Android's `PlayerLyrics.kt` draws a continuous sub-pixel horizontal highlight sweep (`Brush` gradient) across each syllable/word plus a soft white glow halo (`BLOOM`) on sustained notes. iOS switches whole words discretely between `1.0` and `0.42` opacity.
- **Duet / Multi-Voice Alignment & RTL Support:** Android aligns secondary vocalists (`alignEnd` / `laneLocked`) to the right edge and auto-detects RTL scripts (Arabic/Hebrew). iOS left-aligns all lines.
- **Interlude 3-Dot Indicator:** Android renders animated pulsing 3-dot interlude pills during long instrumental gaps (`> 5 s`). iOS shows nothing between lines.
- **Header Artwork & Controls Layout:** Android collapses Now Playing artwork into a `54 pt` thumbnail header beside title/artist + `GlassDiscPair` and hides utility controls (Offset, Provider switcher, Translation, Share) behind clean popovers (`LyricsOffsetSheet`, `LyricsProviderSheet`) instead of a permanently visible horizontal pill strip at the top.
- **Auto-Hide Bottom Controls on Scroll (`LyricsControlsGesture`):** Android fades out the bottom transport dock while reading lyrics and reveals it on tap/up-scroll. iOS keeps the bottom dock permanently pinned.
- **Top & Bottom Fading Edges:** Android fades scrolling lyrics smoothly at top and bottom (`DstIn` gradient). iOS clips hard at the top/bottom edges.
- **Per-Track Provider Switcher (`LyricsProviderSheet`) & Auto-Sync:** Android lets users manually switch between BetterLyrics / LRCLIB / NetEase / YouTube for the current song. iOS only uses automatic fallback.

### Platform Notes
- `ADAPT`: Keep iOS's on-device `StringTransform.toLatin` romanization (zero API keys/dependencies).
- `SKIP`: Cloud AI lyrics translation (`TranslationLanguageDialog`) unless user opts in separately.

---

## 14. Settings Screen

- **Android Sources:** `app/.../ui/screens/SettingsSheet.kt`, `app/.../ui/screens/SettingsPrimitives.kt`, `app/.../ui/screens/SettingsGeneralSections.kt`, `app/.../ui/screens/SettingsAudioSections.kt`, `app/.../ui/screens/SettingsChoicePages.kt`, `app/.../ui/screens/CreditsSection.kt`
- **iOS Sources:** `Sources/UI/AudioSettingsView.swift`
- **Effort:** `M` *(Planned in Phase 10)*

### What Already Matches
- Theme Mode picker (`System`, `Light`, `Dark`, `True Black`), `Reduce Animation`, `Reduce Blur`, YouTube & Spotify account sections, Imported Folders list + rescan, Diagnostics Log (category filter, Copy, `ShareLink`, Clear), and verbatim GPL-3.0 Credits row.

### Differences
- **Categorized Landing Page + Live Cross-Section Search (Missing):** Android's `SettingsScreen` opens on a clean categorized hub (Appearance, Playback, Audio, Lyrics, Accounts, Storage/Local, About/Credits) with a live `SearchField` that flattens and filters every setting across all categories. iOS renders one long flat `List`.
- **Visual Card Styling (`SettingsPrimitives.kt`):** Android uses custom `14 pt` inset grouped cards (`surfaceContainer`), `52 pt` min row height, `22 pt` leading icons with `52 pt` text inset, trailing value labels + chevrons, custom `IosSwitch` (`#30D158` / `#34C759`), and plain-language section footers. iOS uses default `List` styling with minimal icons.
- **Missing Appearance & UI Settings:**
  - **Now Playing Layout / Skin Picker** (`Default`, `Vinyl`, `Poster`) + **Vinyl Studio** entry.
  - **Player Artwork Style** (`Full-Bleed` vs `Framed 8 pt`), **Show Total Duration vs Remaining Time** (`showTotalDuration`), **Hide Volume Slider**, **Optical Font Weight (`DEFAULT` vs `LEGACY`)**, **Local Music Default Layout (`Hub` vs `Tabs`)**.
  - **Keep Screen On** (`Never`, `Now Playing`, `Lyrics`), **Audio Pipeline** quick-entry row.

### Platform Notes
- `ADAPT`: Keep **Diagnostics Log** (with category filter, Copy, `ShareLink`, Clear) and **Credits** always directly reachable.
- `SKIP`: Android-specific settings (`Bit-Perfect USB Driver`, `DAC Memory`, `Display Refresh Rate`, `App Language` per-app override — iOS handles per-app language in iOS Settings, `Wear OS`, `Drive Backup`, `QuickJS Addons`).

---

## 15. Audio Pipeline Modal

- **Android Sources:** `app/.../ui/components/AudioPipelineDialog.kt`, `sharedUi/.../ui/player/AudioOutputSheet.kt`
- **iOS Sources:** `Sources/UI/NowPlayingView.swift` (`AudioPipelineSheet`)
- **Effort:** `M` *(Planned in Phase 10)*

### What Already Matches
- Displays honest source info (stream transport/bitrate/sample rate or local format/bit depth/sample rate/gapless trim) and live `AudioSessionSnapshot` output telemetry (route, actual `AVAudioSession.sampleRate`, channels, I/O buffer) with an explicit honesty disclaimer.

### Differences
- **Visual Design (`audio-pipeline-fidelity.jpg`):** Android renders a frosted dark floating card (`22 pt` radius) with:
  - Header (`"Audio Pipeline"` / `"Live signal path, decoder to output"`).
  - **Fidelity Summary Card (`18 pt` radius)** with an animated circular **Fidelity Gauge** (`650 ms` sweep) and color-coded status badge (`#84D9AE` Preserved, `#9DB4FF` Bluetooth, `#FFB86B` Resampled/Modified, `#74C7FF` Hi-Res).
  - **5-Stage Vertical Signal Bus** (`Track Info → Decoder → Resampler → DSP → Output Device`) with circular stage icons connected by a vertical line carrying an animated **`2400 ms` linear signal pulse** while playing (pauses when paused or `Reduce Animation` is on).
  - Full-width `"Done"` footer button.
- iOS currently shows a plain standard SwiftUI `List` with `LabeledContent` rows inside a `.medium` sheet — no gauge, no signal bus, no animation, and no color-coded fidelity badges.

### Platform Notes
- `DISPLAY-ONLY`: Strictly display real `AudioSessionSnapshot` + `Track` / `ResolvedAudioStream` data only. **Never claim bit-perfect / mixer bypass**; show `"Resampled"` when source rate ≠ `AVAudioSession.sampleRate`, `"Bluetooth"` on A2DP/HFP routes, and `"Rate Matched"` (not `"Bit-Perfect"`) when sample rates match over wired/USB-C CoreAudio.
- `SKIP`: Android `AudioTrack` direct flags, `libusb` exclusive DAC status, DSD DoP/PCM filter controls, and Equalizer/Spatial DSP stage toggles (until Milestone M3).

---

## 16. Dialogs, Context Menus & Sheets

- **Android Sources:** `app/.../ui/components/IosMenu.kt`, `app/.../ui/components/HeldContextMenu.kt`, `app/.../ui/components/SongActionsMenu.kt`, `app/.../ui/components/BrowseActionsMenu.kt`, `app/.../ui/components/SongInfoDialog.kt`, `app/.../ui/components/LocalSongInfoSheet.kt`, `app/.../ui/components/AccountAlerts.kt`
- **iOS Sources:** Native `.contextMenu` (only `"Play Next"` and `"Remove from Library"` in a few places)
- **Effort:** `M`

### What Already Matches
- Native iOS `.contextMenu` gives basic `"Play Next"` on some rows and `"Remove from Library"` on local tracks.

### Differences
- **Comprehensive `SongActionsMenu` (Mostly Missing):** Android's track menu (opened from `⋮` or `⋯` or long-press) includes: `Like / Favorite`, `Add to Playlist`, `Play Next`, `Add to Queue`, `Start Radio`, `Go to Album`, `Go to Artist`, `Song Info` (metadata + audio specs modal), `Sleep Timer`, `Lyrics Offset`, `Now Playing Layout`, `Share`, and `Copy Track Log`. iOS lacks almost all of these actions on rows and in Now Playing (`⋯` in Now Playing currently opens Audio Pipeline instead of Song Actions).
- **Consistent `⋮` / `⋯` Affordances:** Android puts tappable `⋮` (`RowMoreButton`) on every `SongRow` and `CompactTrackRow` opening an iOS-style frosted popover (`30 pt` radius). iOS draws decorative non-tappable `⋮` icons on Home Recents and omits them on Explore/Search/Local rows.
- **`BrowseActionsMenu` (Missing):** Long-pressing any album, playlist, or mix card on Android offers `Play`, `Shuffle`, `Play Next`, `Add to Queue`, `Pin/Unpin`, and `Share`. iOS has no long-press menu on cards.
- **`SongInfoDialog` / `LocalSongInfoSheet` (Missing):** Clean modal showing full track tags, codec, sample rate, bit depth, file path/size, and album/artist links.

### Platform Notes
- `ADAPT`: Use native iOS `.contextMenu` and `.confirmationDialog` / SwiftUI frosted sheets (which natively match Android's `IosMenu.kt` and `HeldContextMenu.kt` aesthetic without needing custom Android Backdrop shaders).

---

## 17. Empty & Loading States

- **Android Sources:** `sharedUi/.../ui/components/Skeletons.kt`, `sharedUi/.../ui/components/Common.kt` (`MessageState`, `SignInBanner`)
- **iOS Sources:** `Sources/UI/SharedComponents.swift`, inline views across `HomeFeedView`, `ExploreCatalogView`, `SearchCatalogView`, `LibraryView`, `ExpandedLyricsView`
- **Effort:** `S`

### What Already Matches
- `ReChordShimmerBlock` (`1400 ms` linear sweep, static flat block under `Reduce Animation`), `ReChordSongRowSkeleton`, `ReChordShelfSkeleton`.
- Error + Retry states on Home, Explore, Search, Spotify shelves, and Expanded Lyrics.

### Differences
- **Synchronized Shimmer Clock (`ProvideShimmerClock`):** Android drives all visible skeletons from a single shared clock so shimmer waves travel synchronously across rows and cards. iOS creates an independent `@State private var phase` animation per `ReChordShimmerBlock`, so skeletons can drift out of phase.
- **Screen-Specific Skeletons:** Android has dedicated `topPicksSkeleton` (2 side-by-side hero cards), `recentlyPlayedSkeleton` (4-row column skeleton), `ExploreSkeletonRows` (2-col `1.72` aspect sleeves), and `librarySkeleton`. iOS uses generic single blocks or `ReChordShelfSkeleton`.
- **Unified `MessageState` Component:** Android uses one consistent empty/error view (`MessageState`) with uniform typography, spacing, and capsule CTA button across every screen. iOS has ad-hoc `VStack`s and `ContentUnavailableView` (in `QueueView`) with inconsistent padding and colors.

### Platform Notes
- None (`PORT` directly).

---

## 18. Animations & Gestures Matrix

| Motion / Gesture | Android Reference Spec | Current iOS Status | Gap / Effort |
|---|---|---|---|
| **Tab bar active pill spring** | `damping: 0.72, stiffness: 320` + stretch/squash | `spring(response: 0.34, dampingFraction: 0.72)` (`matchedGeometryEffect`) | **Matches** (no stretch/squash) (`S`) |
| **Tab bar scroll collapse → inline** | Collapses at `>= 50 pt` downward scroll; expands on scroll up | **Missing** | **Major gap** (`M`) |
| **Active tab tap → scroll to top** | `550 ms` eased scroll to top | **Missing** | **Gap** (`S`) |
| **Mini-Player swipe left/right** | `>= 72 pt` skips next/previous | Implemented (`MiniPlayerGestureAction`) | **Matches** |
| **Mini-Player pull-up → Now Playing** | Continuous interactive sheet + `pullLift` rubber band + artwork flight (`PlayerDock`) | Threshold drag (`48 pt`) triggers modal `.fullScreenCover` | **Major gap** (`M`) |
| **Now Playing artwork swipe left/right** | Horizontal drag skips track + `SongInfoTransition` (`220 ms`) | **Missing** | **Gap** (`S`) |
| **Now Playing artwork swipe up → Queue** | Continuous `280 ms` sleeve collapse into `54 pt` thumb | **Missing** (button tap only) | **Gap** (`M`) |
| **Now Playing paused artwork shrink** | `1.0 ↔ 0.86`, spring `0.75 / 420` | **Missing** | **Gap** (`S`) |
| **Now Playing artwork long-press** | Opens Skin Picker (`openLayoutOnHold`) | **Missing** | **Gap** (`S`) |
| **Play/Pause morph + press scale** | Spring `0.68 / 170` morph + `0.90` scale (`100 ms`) | Static SF Symbol swap | **Gap** (`S`) |
| **Skip arrowhead conveyor** | `600 ms` cubic-Hermite conveyor | Static SF Symbol | **Gap** (`S`) |
| **`ThinSlider` thicken** | `7 pt ↔ 12 pt` spring `0.50 / 400` | Built in `SharedComponents.swift`, **not used in Now Playing** | **Quick win** (`S`) |
| **Lossless badge shimmer** | `1400 ms` sweep + `4600 ms` rest | **Missing** | **Gap** (`S`) |
| **Vinyl spin + tonearm drag-to-seek** | `28°/s`, `260/230 ms` ramp, headshell groove drag | **Missing** (Phase 8) | **Major gap** (`L`) |
| **Poster rim seek + expressive lyrics** | Curved rim expand + word enter/exit + 3-dot interlude | **Missing** (Phase 9) | **Major gap** (`L`) |
| **Queue row drag-reorder & 45% swipe** | `200 ms` reorder, 45% swipe Remove/Queue + Undo toast | **Missing** (Phase 6) | **Major gap** (`M`) |
| **Audio Pipeline signal pulse & gauge** | `2400 ms` linear pulse + `650 ms` fidelity gauge | **Missing** (Phase 10) | **Gap** (`M`) |
| **Synced lyrics scroll & blur** | `400 ms` `cubicBezier(0.41, 0, 0.12, 0.99)` + per-syllable sweep | Scroll curve matches; per-syllable sweep & interlude dots missing | **Partial** (`M`) |
| **Synchronized shimmer clock** | Single shared `1400 ms` linear clock | Per-view independent `1400 ms` phase | **Minor gap** (`S`) |

---

## 19. Android Features We Don't Have At All (Beyond Phases 5–10)

These exist in `dabestakoh/ReChord` @ `0931010` outside the current Phases 5–10 UI port plan. Listed so you can cherry-pick what to add later:

| Feature | Android Source(s) | Feasibility on iOS | Notes |
|---|---|---|---|
| **Tape Deck Now Playing Skin + Editor** | `TapeDeck.kt`, `TapeDeckAppearanceEditor.kt` | **Feasible (`L`)** | 4th player skin with animated cassette reels, window tint, and shell customization (`now-playing-tapedeck.jpg`, `landscape-tapedeck.jpg`). |
| **Sleep Timer** | `SongActionsMenu.kt`, `SleepTimer.kt` | **Feasible (`S`)** | Countdown presets (5/15/30/45/60m, End of Track) pausing playback cleanly. |
| **Lyrics Share Card & Video Export** | `LyricsShare.kt`, `LyricsShareCard.kt`, `LyricsShareVideo.kt` | **Feasible (`M`)** | Select 1–4 lyric lines and render a styled artwork-tinted image card for iOS Share Sheet. |
| **Local Playlists & M3U/CUE Import** | `OfflinePlaylists.kt`, `PlaylistPickerSheet.kt`, `ReorderPlaylistPage.kt` | **Feasible (`M`)** | Create/edit/reorder on-device playlists and import `.m3u`/`.m3u8`/`.cue` files. |
| **Local Tag Editor & Custom Artwork Picker** | `LocalTagEditorDialog.kt`, `ArtworkPickerDialog.kt` | **Feasible (`M`)** | Edit title/artist/album/year/genre metadata overrides and pick custom cover art for local files. |
| **Replay & Year-in-Review Stories** | `ReplayScreen.kt`, `ReplayStories.kt`, `ReplayYearStories.kt`, `ReplayShareSheet.kt` | **Feasible (`L`)** | Monthly/yearly listening stats, top artists/songs/albums, Instagram-style story slides + shareable poster. |
| **Equalizer DSP (10-Band / Parametric + Presets)** | `EqualizerScreen.kt` | **Feasible (`L`)** | Already planned as Milestone M3 (`AVAudioUnitEQ` in `PlaybackController`). |
| **AutoMix / Beat-Matched Crossfade** | `AutoMixCanvas.kt`, `AutoMixAmbient.kt`, `MixViewPopup.kt` | **Feasible (`L`)** | Smart beat/energy transition blending between tracks with visual "Mixing" scrubber sheen. |
| **Onboarding Screen** | `OnboardingScreen.kt` | **Feasible (`S`)** | First-launch welcome flow (display name, optional sign-in, appearance choice). |
| **Offline Downloads & Song Cache Manager** | `DownloadManagerSheet.kt`, `DownloadSettingsUi.kt` | **Feasible (`L`)** | Download online tracks/albums for offline playback with cache size management. |
| **Song Info Modal & Playback Origin Jump** | `SongInfoDialog.kt`, `LocalSongInfoSheet.kt` | **Feasible (`S`)** | Detailed metadata/codec sheet + tapping `"Playing from …"` to jump back to source album/playlist. |
| **Music Video Mode & Spotify Canvas Loops** | `MusicVideoPlayer.kt`, `CanvasArtworkPlayer.kt`, `SpotifyCanvasAuthScreen.kt` | **Feasible (`M`)** | Toggle between audio and video stream in Now Playing; looping 8s Canvas art. |
| **Listen Together (Party Rooms)** | `ListenTogetherScreen.kt`, `ListenTogetherSheets.kt`, `PartyServerEditor.kt` | **Feasible (`L`)** | Real-time synced listening rooms over WebSocket with QR code invites and host lock. |
| **WebDAV / SMB Remote Music Libraries** | `WebDavRepository`, `SmbRepository` | **Feasible (`L`)** | Stream personal FLAC libraries from NAS/WebDAV/SMB servers. |
| **Discord Rich Presence & Last.fm / ListenBrainz Scrobbling** | `DiscordScreen.kt`, `AccountAndScrobblingScreen.kt` | **Feasible (`M`)** | Scrobble plays to Last.fm/ListenBrainz; Discord RPC via gateway/token. |
| **Google Drive Backup & Multi-Device Sync** | `DriveBackupScreen.kt`, `DriveDevicesScreen.kt` | **Feasible (`M`)** | Cloud backup/restore of history, playlists, and settings (or iCloud Drive on iOS). |
| **QuickJS Provider Addons (`SourcesScreen`)** | `SourcesScreen.kt`, `AddonBlockedAlert.kt` | **ADAPT / SKIP** | Dynamic JS scraper plugins (complex & fragile under iOS App Store/sideload rules). |
| **App Update Checker Dialog** | `UpdateAvailableDialog.kt` | **Feasible (`S`)** | Check GitHub Releases API for newer `.ipa` builds. |
| **USB DAC Bit-Perfect Driver (`libusb`)** | `BitPerfectOutput`, `DacVolumeHud.kt` | **SKIP** | Not possible on iOS (CoreAudio owns USB audio routing). |
| **Google Cast, Wear OS, Android TV, Android Auto** | `CastDialog.kt`, `WearOsSettings.kt`, `TvPlayerSkins.kt` | **SKIP** | Android-only ecosystems (AirPlay replaces Cast; watchOS/tvOS/CarPlay are separate targets). |

---

## 20. Ranked Top-10 High-Impact Visual Parity Gaps

Ordered by **biggest immediate visible difference** to a user comparing Android and iOS side by side:

1. **Now Playing — Default Skin Overhaul (Portrait + Landscape)** *(Effort: L, Phase 7)*
   - Replacing the system `Slider` with `ReChordThinSlider` + `Lossless` shimmer, adding the single-line synced lyric strip, `GlassDiscPair` (Like/More), Volume row, 3-button bottom strip, `"Playing from …"` top caption (removing the `chevron.down` circle), Play/Pause spring morph, artwork swipe-to-skip, and the full 2-column Landscape layout transforms the most-viewed screen in the app.
2. **Queue Screen Unification & Rebuild** *(Effort: L, Phase 6)*
   - Unifying `QueueView` + inline Queue with the `Familiar | Discovery` header pill, `"Select"` multi-select, queue sections (`Previously played` / `Next in queue` / `AutoPlay`), `=` drag-to-reorder handles, 45% swipe-left Remove / swipe-right Queue with Undo toast, and the complete 5-button + 3-segment bottom dock (`queue-autoplay.jpg`).
3. **Now Playing — Vinyl Skin, Vinyl Studio & Skin Picker** *(Effort: L, Phase 8)*
   - ReChord's signature visual differentiator: spinning `640×640` wax disc with 16 finishes, interactive drag-to-seek metallic tonearm, right-rail `PlaybackPill` stack, Vinyl Studio editor, and Skin Picker.
4. **Now Playing — Poster Skin** *(Effort: L, Phase 9)*
   - Sweeping Bezier artwork mask, curved rim seekbar + 24-bar rim visualizer, and expressive word-by-word typography powered by Phase 3's live `LyricsService`.
5. **Local Music Hub, 12 Categories, A–Z Jump Rail, Sort & Inline Search** *(Effort: L, Phase 5)*
   - Adding the Walkman-style 2-column Hub / Tabs toggle, all 12 categories (`Folders`, `Genres`, `Years`, `Recently Added/Played`, `Most Played`, etc.), `32 pt` A–Z fast-scroll rail, Sort menu, pinned inline search, and migrating `LibraryView.swift` off hardcoded dark tokens so Light & AMOLED modes stop breaking.
6. **Scroll-Collapsed Inline Bottom Bar & Floating Top Chrome** *(Effort: M)*
   - Adding the iOS 26 / Android `GlassNavBar` scroll-down collapse (`[Active Tab] [Compact Mini-Player] [Search]`), tap-active-tab scroll-to-top, and floating `TopFadeBlur` + circular glass Back / grouped action pill (`Search | Sort | Avatar`) on pushed pages.
7. **Interactive Mini-Player Pull-Up & Artwork Dock Flight** *(Effort: M)*
   - Replacing the abrupt `.fullScreenCover` snap with a continuous finger-tracking pull-up sheet (`pullLift` rubber band + shared-element artwork flight) and `1.04×` press scale.
8. **Audio Pipeline Modal Redesign (Display-Only)** *(Effort: M, Phase 10)*
   - Upgrading the plain `List` sheet to the frosted floating card with animated circular Fidelity Gauge, color-coded badges, and 5-stage animated vertical signal bus (`audio-pipeline-fidelity.jpg`) backed honestly by `AudioSessionSnapshot`.
9. **Settings Categorized Hub & Live Cross-Section Search** *(Effort: M, Phase 10)*
   - Upgrading the flat `AudioSettingsView` list into `14 pt` inset grouped category cards with live search, Skin Picker / Vinyl Studio links, and appearance toggles while keeping Diagnostics Log and Credits always reachable.
10. **Track & Browse Context Menus (`SongActionsMenu` / `BrowseActionsMenu`) + Search Typeahead** *(Effort: M — **Done ✓** on `ui-parity`)*
    - Implemented shared `TrackActionMenus` (`TrackMenuAvailability`, `CollectionMenuAvailability`, `TrackMoreButton`, `CollectionMoreButton`, `.trackContextMenu`, `.collectionContextMenu`) across Home, Explore, Radio, Library, Queue, Spotify views, and Search (`Play Next`, `Add to Queue`, `Like/Unlike`, `Start Radio`, `Go to Artist/Album` where local navigation exists, `Share`, `Remove from Queue/Library`), plus `SearchTypeaheadStore` (250 ms debounce, stale-request cancellation, `SearchHistoryStore` + local + read-only online suggestions) and auto-hiding Search scope switcher. Remaining follow-ups: `Song Info`, `Sleep Timer`, `Add to Playlist`, and Explore duotone artwork sleeves.


---

## 21. Screenshot Visual Verification Notes (Text Reference for Future Chats)

Everything observed directly from the 9 Android `v1.30.1` reference screenshots in `../ReChord-android-ref/docs/screenshots/`, recorded as text so future conversations have exact pixel/copy/layout details without re-opening the images:

- **`home.jpg` (Home Screen, Scrolled State):**
  - Top bar: white `ReChord` monogram (`36 pt`) on left, circular user avatar inside a subtle hairline glass ring on right.
  - `Featured` section: large rounded hero card (`12 pt` radius, ~86% viewport width so the next card peeks on the right edge) with bottom blurred gradient readability band. Bottom-left text stack: muted eyebrow `"Continue Listening"`, bold white title (`"Psycho"`), muted artist (`"Red Velvet"`), and a dark translucent capsule pill reading `"Now Playing"` with **no leading icon**. **No ReChord watermark** stamped on artwork-led Featured cards.
  - `Recents` section: 4-row vertical track column with the next column peeking on the right. Each row has `48 pt` rounded square art (`7 pt` radius), bold white title, muted gray artist, and a trailing vertical 3-dot icon (`⋮`). The currently playing track overlays an **animated white 3-bar equalizer (`SearchPlayingBars`)** centered over its darkened artwork.
  - Bottom chrome (scrolled/collapsed inline state): single horizontal `48 pt` row — circular glass `[Home]` button on left, compact glass `[Art + Title/Artist + Pause (no Next button)]` pill in center, circular glass `[Search]` button on right.

- **`local-music.jpg` (Local Music Tabs View + Expanded Bottom Chrome):**
  - Top chrome: floating `44 pt` circular glass Back (`<`) button on top-left; floating glass capsule pill on top-right grouping `[Search | Sort (3 descending bars) | User Avatar]`.
  - Centered header: bold `"Local Music"`, muted gray `"Audio files on device"`, smaller muted `"30 Tracks · 1h 31m"`.
  - Action buttons: equal-width full-capsule row — solid white `"▶ Play"` (black text/icon) on left, dark bordered `"🔀 Shuffle"` (white text/icon) on right.
  - Sticky category bar: dark capsule track containing pill tabs (`Songs` active with elevated gray capsule fill, `Hi-Res`, `Albums`, `Artists`, `Album Artists`, scrolling horizontally).
  - Track rows: `52 pt` rounded artwork (`8 pt` radius), white title (single-line ellipsis), muted gray artist, trailing outlined **`Hi-Res` capsule badge** (mini waveform icon + `"Hi-Res"` text, `0.8 pt` light border), trailing `⋮` button, and subtle inset horizontal hairline divider aligned with the text column (`84 pt` inset).
  - Bottom chrome (expanded state): full-width glass Mini-Player pill (`Art + Title/Artist + Pause + Next`, no Queue button on Android) stacked `8 pt` above `[Home · Explore · Library glass pill]` + detached circular glass `[Search]` button. Active tab (`Library`) has a soft radial glass highlight pill behind its icon + label.

- **`now-playing-default.jpg` (Now Playing Default Skin — Portrait):**
  - Background: rich dynamic color mesh extracted from album art (deep emerald/teal wash with soft crimson/blue ambient bloom).
  - Top chrome: centered translucent white grabber bar (`38×5 pt`), with `"Playing from Looks Can Kill"` directly underneath in small tinted caption text. **No top-left close/chevron button** — dismiss is swipe-down.
  - Artwork: full-bleed edge-to-edge top banner seamlessly dissolving via smooth alpha curve into the colored mesh backdrop below.
  - Spec line: centered small muted text `"FLAC · 16-bit · 44.1 kHz · Stereo"`.
  - Metadata row: left-aligned bold accent-tinted title (`"Psycho"`) and softer accent/white artist (`"Red Velvet"`); right-aligned **`GlassDiscPair`** — two `36 pt` circular tinted glass discs side-by-side: filled Star/Favorite disc (bright accent fill when active) + `⋯` More disc.
  - Single-line synced lyric strip: directly above the scrubber, single line with bright sung prefix + dimmed unsung suffix + trailing `>` chevron (`"ulil bogo malhae jakku jakku  >"`), tapping opens Expanded Lyrics.
  - Scrubber: thumb-less `ThinSlider` capsule bar (bright accent fill, muted translucent track), with elapsed (`"2:47"`) left, centered `Lossless` wave emblem + `"Lossless"` text, and total/remaining (`"3:30"`) right.
  - Transport: large bold accent-tinted `⏮` / `⏸` / `⏭` centered with generous spacing.
  - Volume row: `ThinSlider` flanked by small low-volume (`🔈`) and high-volume (`🔊`) icons.
  - Bottom row: 3 evenly spaced icons — `Lyrics` (quote bubble), `Output/Cast` (replaced by AirPlay on iOS), `Queue` (bulleted list) — with output device name (`"Marlon's Phone"`) centered beneath.

- **`landscape-default.jpg` (Now Playing Default Skin — Landscape):**
  - 2-column split: left half shows full-bleed artwork dissolving horizontally (`28%` right-edge fade) into the right column's dark teal mesh backdrop, with the 3-icon bottom action row (`Lyrics | Output | Queue`) centered along the bottom of the left artwork column.
  - Right half: small grabber bar top-left, bold white title + muted artist + `GlassDiscPair` (`☆` / `⋯`) on right, `"Playing from Search"` origin caption, single-line synced lyric strip (`"naui sidaega sijag-iya Baby, we are champions  >"`), `ThinSlider` with `1:15` / `-1:25`, large centered `⏮ ⏸ ⏭`, volume `ThinSlider`, and centered spec line (`"Opus · 48.0 kHz · Stereo"`) at the bottom.

- **`queue-autoplay.jpg` (Queue Screen):**
  - Backdrop: inherits Now Playing's dynamic artwork mesh gradient.
  - Header: centered grabber pill; below it, bold white `"Queue"` on left, centered **`Familiar | Discovery`** glass segmented pill, `"Select"` text button on right.
  - Section header: `∞` icon + bold `"AutoPlay"` + muted subtitle `"Similar music, selected to play next"`, with a trailing add-to-playlist icon on right.
  - Queue rows: `48 pt` rounded art (`6 pt` radius), bold white title, muted artist, and trailing `=` drag-to-reorder handle on the right.
  - Bottom dock: bold accent-tinted title + muted artist, row of **5 circular glass buttons** (`⏮`, `⏸`, `⏭`, `♥`, `⋯`), centered spec line (`"FLAC · 16-bit · 44.1 kHz · Stereo"`), volume `ThinSlider`, centered `Lossless` wave badge, bottom control row `[Lyrics icon]` `[Shuffle | Repeat | AutoPlay 3-segment glass capsule]` `[Active Queue accent-filled rounded square]`, and centered output device name (`"Marlon's Phone"`).

- **`now-playing-vinyl.jpg` (Now Playing Vinyl Skin — Portrait):**
  - Upper-left oversized spinning vinyl disc (`Marbled` emerald-tinted wax matching album art, concentric specular groove sheen, large circular center album art label) clipped off the top-left edge; metallic S-shaped tonearm pivoted in top-right with counterweight, tubular arm, and black headshell resting on the active groove with a thin white progress arc.
  - Right-rail vertical stack of **6 circular tinted glass pills**: `Skin Switcher` (top), `⋯`, `♥`, `⏮`, `⏸`, `⏭` (bottom).
  - Lower-left stack (clearing the right rail): bold accent title, muted artist, `"Playing from Looks Can Kill"`, single-line lyric strip with `>`.
  - Bottom full-width strip: centered spec line, volume `ThinSlider`, `Lossless` badge, 3-icon row (`Lyrics | Output | Queue`), output device caption.

- **`vinyl-studio.jpg` (Vinyl Studio Editor):**
  - Top bar: floating circular glass Back (`<`) button overlapping a `"Record color"` header + `Black | Match album art | Custom` full-width segmented pill.
  - `"Record finish"` section: 3-column grid of `16 pt` rounded dark surface cards (`#141416`), each showing a rendered preview disc + centered finish name below (`Plain`, `Translucent`, `Smoked`, `Marbled` [highlighted with crisp white `2 pt` border], `Swirl`, `Galaxy`, `Splatter`, `Split`, `Color-in-color`, `Shimmer`, `Metallic`, `Glitter`, `Picture disc`, `Pinwheel`, `Tri-Color`, `Gold Record`).

- **`now-playing-poster.jpg` (Now Playing Poster Skin — Portrait):**
  - Top artwork fills ~40% of the screen and is clipped along its bottom edge by a smooth upward-sweeping Bezier curve.
  - Curved rim seekbar hugs directly beneath the Bezier curve with elapsed (`"1:42"`) on the left and remaining (`"-0:58"`) on the right.
  - Middle-left expressive lyrics block: large bold white active words (`"tteugeobgeona chagabji"`, active word emphasized larger with subtle white glow), dimmed upcoming lines (`"nan geug-eseo"` / `"bichnaneun Star"`), and smaller original-script sub-line underneath (`"뜨겁거나 차갑지 난 극에서 빛나는 Star"`).
  - Right-rail 6-button vertical `PlaybackPill` stack (`Skin Switcher`, `⋯`, `♥`, `⏮`, `⏸`, `⏭`), lower-left title/artist/`"Playing from Search"`, centered spec line (`"Opus · 48.0 kHz · 286 kbps · Stereo"`), volume `ThinSlider`, quality badge (`🎧 High quality`), 3-icon bottom row, output device name.

- **`audio-pipeline-fidelity.jpg` (Audio Pipeline Modal):**
  - Frosted dark rounded floating card (`22 pt` radius) centered over dimmed Now Playing backdrop.
  - Centered title `"Audio Pipeline"`, muted subtitle `"Live signal path, decoder to output"`.
  - Elevated `18 pt` Fidelity card: left side has an open-bottom circular gauge (`"100 / 100"`), right side has eyebrow `"FIDELITY"`, bold `"PCM Preserved"`, subtitle `"Standard Output"`, and footer line `"No PCM conversion detected"`.
  - Below: vertical signal-bus line connecting circular stage icons (`TRACK INFO`, `DECODER`, `RESAMPLER`, `DSP`, `OUTPUT DEVICE`) with bold-key / muted-value metadata rows (`Source`, `Format`, `Bit Depth`, `Sample Rate`, `Bitrate`, `PCM Data Rate`, `Channels`, `Decoder Name`, `Format`).
  - Bottom full-width hairline separator + centered `"Done"` action button.
