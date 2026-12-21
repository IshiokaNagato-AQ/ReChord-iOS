# ReChord Android → iOS UI Port Specification

- **Upstream Reference:** [dabestakoh/ReChord](https://github.com/dabestakoh/ReChord) @ `0931010` (`v1.30.1`, GNU GPL-3.0), forked from [kushagrasinghx/BitChord](https://github.com/kushagrasinghx/BitChord) (GNU GPL-3.0).
- **Target:** `ReChord-iOS` (`develop`, SwiftUI, iOS 17+ / iPadOS 17+, GNU GPL-3.0).
- **Scope:** UI visual and behavioral 1:1 parity only. Playback, streaming, and auth engines (`PlaybackController`, `OnlineStreamResourceLoader`, `YouTubeMusicClient`, `YouTubeAuth`, `SpotifyWeb*`, `SpotifyOAuth`, `GaplessPCMDecoder`) remain untouched.
- **Attribution Requirement:** Any SwiftUI file that closely translates an Android Kotlin file must include a header comment naming the original Android file path and project (`dabestakoh/ReChord`, GPL-3.0). In-app credits row in `AudioSettingsView.swift`: `"UI adapted from ReChord by dabestakoh (GPL-3.0), which is a fork of BitChord by kushagrasinghx (GPL-3.0)."`

---

## 1. Color Tokens

Extracted verbatim from `app/src/main/java/com/music/bitchord/ui/theme/Theme.kt`, `app/src/main/java/com/music/bitchord/data/settings/AppSettings.kt`, `sharedUi/src/jvmSharedMain/kotlin/com/music/bitchord/ui/theme/ArtworkPalette.kt`, and `app/src/main/java/com/music/bitchord/ui/components/{LiquidGlass,IosMenu,IosSwitch}.kt`.

### 1.1 Theme Modes (`ThemeMode`)
`SYSTEM`, `LIGHT`, `DARK` (default), `AMOLED` (True-Black).

| Material3 Token | Dark (`DarkColors`) | True-Black (`AmoledColors`) | Light (`LightColors`) |
|---|---|---|---|
| `primary` | `#FFFFFFFF` | `#FFFFFFFF` | `#FF000000` |
| `onPrimary` | `#FF000000` | `#FF000000` | `#FFFFFFFF` |
| `primaryContainer` | `#FF2C2C2E` | `#FF2C2C2E` | `#FFE5E5EA` |
| `onPrimaryContainer` | `#FFFFFFFF` | `#FFFFFFFF` | `#FF000000` |
| `secondary` | `#FFD1D1D6` | `#FFD1D1D6` | `#FF3A3A3C` |
| `onSecondary` | `#FF000000` | `#FF000000` | `#FFFFFFFF` |
| `secondaryContainer` | `#FF242426` | `#FF242426` | `#FFECECF0` |
| `onSecondaryContainer` | `#FFFFFFFF` | `#FFFFFFFF` | `#FF000000` |
| `tertiary` | `#FFAEAEB2` | `#FFAEAEB2` | `#FF636366` |
| `onTertiary` | `#FF000000` | `#FF000000` | `#FFFFFFFF` |
| `tertiaryContainer` | `#FF1C1C1E` | `#FF1C1C1E` | `#FFF2F2F7` |
| `onTertiaryContainer` | `#FFFFFFFF` | `#FFFFFFFF` | `#FF000000` |
| `background` | `#FF000000` | `#FF000000` | `#FFFFFFFF` |
| `onBackground` | `#FFFFFFFF` | `#FFFFFFFF` | `#FF000000` |
| `surface` | `#FF0D0D0F` | `#FF000000` | `#FFF7F7F9` |
| `onSurface` | `#FFFFFFFF` | `#FFFFFFFF` | `#FF000000` |
| `surfaceVariant` | `#FF1C1C1E` | `#FF000000` | `#FFF2F2F7` |
| `onSurfaceVariant` | `#FF8E8E93` | `#FF8E8E93` | `#FF6E6E73` |
| `surfaceContainerLowest` | `#FF000000` | `#FF000000` | `#FFFFFFFF` |
| `surfaceContainerLow` | `#FF0D0D0F` | `#FF000000` | `#FFF7F7F9` |
| `surfaceContainer` | `#FF141416` | `#FF000000` | `#FFF2F2F7` |
| `surfaceContainerHigh` | `#FF1C1C1E` | `#FF000000` | `#FFECECF0` |
| `surfaceContainerHighest` | `#FF242426` | `#FF000000` | `#FFE5E5EA` |
| `outline` | `#FF2C2C2E` | `#FF2C2C2E` | `#FFE5E5EA` |

### 1.2 Accent, Glass, Menu, Switch & Fidelity Tokens
- **Brand / Replay Accent Red**: `AccentRed = #FFFA2D48`
- **Liquid Glass (`LiquidGlass.kt`)**:
  - Glass tint: Dark `#FF121212 @ 0.40`, Light `#FFFAFAFA @ 0.40`
  - Glass content: Dark `#FFFFFFFF`, Light `#FF000000`
  - Glass active indicator: Dark `#FFFFFFFF @ 0.14`, Light `#FFFFFFFF @ 0.50`
  - Glass rim: `GLASS_EDGE_COLOR = #FFFFFFFF @ 0.10`, `GLASS_EDGE_WIDTH = 0.5pt`
- **iOS Switch (`IosSwitch.kt`)**:
  - Checked track: Dark `#FF30D158`, Light `#FF34C759`
  - Unchecked track: Dark `#FF8E8E93 @ 0.36`, Light `#FF8E8E93 @ 0.22`
  - Thumb: `#FFFFFFFF`
- **iOS Popover Menu (`IosMenu.kt`)**:
  - Dark: fill `#FF1C1C1E`, rim `White @ 0.10`, label `White @ 0.75` (`1.0` if blend effects disabled), secondary `White @ 0.60`, separator `White @ 0.10`, pressed `White @ 0.10`
  - Light: fill `#FFF6F6F7`, rim `Black @ 0.06`, label `#FF1A1A1A`, secondary `#FF1A1A1A @ 0.55`, separator `Black @ 0.09`, pressed `Black @ 0.07`
- **Queue Swipe Destructive (`QueueSwipeRow.kt`)**: `#FFE35B67` (`0.22` reveal background)
- **Audio Pipeline Fidelity Badges (`AudioPipelineDialog.kt`)**:
  - Verified / Preserved: `#FF84D9AE`
  - Bluetooth: `#FF9DB4FF`
  - Modified: `#FFFFB86B`
  - Direct / USB / Hi-Res: `#FF74C7FF`

### 1.3 Dynamic Artwork Palette (`ArtworkPalette.kt`)
- Quantization: `PALETTE_PX = 128`, `SWATCH_COUNT = 24`, `EDGE_BAND = 0.18`, `TOP_BAND = 0.10`, `CHROMATIC_SATURATION_THRESHOLD = 0.12`, `DARK_ACCENT_MIN_LUMINANCE = 0.56`.
- Crossfade: `TINT_FADE_MS = 260ms` (snaps if cached or `reduceAnimation` enabled).
- **Dark**: `background` HSL S `[0.22..0.74]`, L `(L*0.36).clamped(0.14..0.23)`; `wash` (70% edge / 30% dominant) S `[0.20..0.68]`, L `[0.15..0.25]`; `elevated` L `(L*0.36+0.08).clamped(0.22..0.31)`; `accent` S `[0.55..1.0]`, L `[0.62..0.78]` (luminance `>= 0.56`); `onBackground = #FFFFFFFF`; `onBackgroundVariant` S `[0.22..0.52]`, L `0.84`; `divider = White @ 0.12`.
- **Light**: `background` S `[0.16..0.60]`, L `(0.83+L*0.08).clamped(0.83..0.91)`; `wash` S `[0.14..0.56]`, L `[0.78..0.89]`; `elevated` L `(0.76+L*0.07).clamped(0.76..0.84)`; `accent` S `[0.55..1.0]`, L `[0.30..0.44]`; `onBackground = #FF000000`; `onBackgroundVariant` S `[0.22..0.55]`, L `0.30`; `divider = Black @ 0.10`.
- **Player Top Status Scrim**: alpha linearly mapped `0.16..0.65` from top-10% artwork luminance.

---

## 2. Typography Scale

Extracted from `app/src/main/java/com/music/bitchord/ui/theme/Theme.kt`.

- **Android Font**: Bundled `sf_pro_display_{regular,medium,semibold,bold,heavy}.otf`.
- **iOS Equivalent**: Native iOS system SF Pro (`Font.system(...)`). No `.otf` files need to be copied from Android.
- **Optical Weight Shift (`AppFont.DEFAULT`)**: Android shifts `SFProDisplay` one weight lighter (`W500→Regular`, `W600→Medium`, `W700→Semibold`, `W800→Bold`) to match Apple Music's optical rendering; `AppFont.LEGACY` maps 1:1.

| Slot | Requested Weight | Rendered Weight (`DEFAULT`) | Size | Tracking (`DEFAULT`) | Tracking (`LEGACY`) |
|---|---|---|---|---|---|
| `displayLarge` | `W800` | Bold | `34 pt` | `-0.5 pt` | `-0.8 pt` |
| `headlineLarge` | `W800` | Bold | `30 pt` | `-0.4 pt` | `-0.7 pt` |
| `headlineMedium` | `W700` | Semibold | `22 pt` | `-0.25 pt` | `-0.4 pt` |
| `titleLarge` | `W700` | Semibold | `20 pt` | `-0.2 pt` | `-0.3 pt` |
| `titleMedium` | `W600` | Medium | `16 pt` | `+0.05 pt` | `-0.2 pt` |
| `bodyLarge` | `W400` | Regular | `16 pt` | `+0.2 pt` | `0` |
| `bodyMedium` | `W400` | Regular | `14 pt` | `+0.3 pt` | `0` |
| `labelMedium` | `W600` | Medium | `12 pt` | `+0.25 pt` | `0` |
| `labelSmall` | `W600` | Medium | `11 pt` | `+0.3 pt` | `0` |

### Component-Specific Typography
- **Bottom Tab Label**: `10 pt`, Medium, `+0.5 pt` tracking.
- **Glass Mini-Player**: Title `13 pt` Semibold (`+0.15 pt`), Artist `12 pt` Regular (`+0.35 pt`).
- **Top Picks Card**: Eyebrow `13 pt` (`16 pt` line height), Title `17 pt` Semibold (`21 pt` LH), Subtitle `13 pt` (`16 pt` LH).
- **Lyrics Panel (`PlayerLyrics.kt`)**: Synced `34 pt` ExtraBold (`41 pt` LH), Unsynced `30 pt` ExtraBold (`38 pt` LH), Backing `23 pt` (`29 pt` LH, `0.72` alpha), Sub-line `20 pt` Bold (`25 pt` LH, `0.85` alpha).
- **Poster Expressive Lyrics (`PosterExpressiveLyrics.kt`)**: Dynamic binary-searched base `12..116 pt` (`min(w*0.34, h*0.68)`), line height `0.96×`, tracking `-0.035 em`, emphasized short word `1.55×`, long words `0.86×` (≥9 chars) / `0.74×` (≥11 chars).

---

## 3. Corner Radii & Shapes

| Surface / Element | Shape / Radius | Source |
|---|---|---|
| Floating Tab Bar, Mini-Player, Action Pills | `Capsule` (`50%`) | `FloatingBottomBar.kt`, `GlassNavBar.kt`, `MiniPlayer.kt` |
| Detached Search Button, Floating Back/Action Circles | `Circle` | `GlassNavBar.kt`, `FrostedTopBar.kt` |
| Top Bar Search Field (`AccessoryPill`) | `SquirclePillShape` (superellipse `n = 2.1`) | `SquirclePillShape.kt` |
| iOS Context / Popover Menu | `30 pt` continuous rounded rect | `IosMenu.kt` |
| Bottom Drawers (`AudioOutputSheet`, `PlayerDrawer`) | Top `26 pt` rounded rect | `PlayerDrawer.kt` |
| Sign-In Banner, Layout Picker Cards, Vinyl Showcase | `22 pt` | `Common.kt`, `NowPlayingLayoutPicker.kt`, `VinylAppearanceEditor.kt` |
| Held Context Menu Plate, Replay Card Skeleton | `20 pt` | `HeldContextMenu.kt`, `Skeletons.kt` |
| Explore Mood/Genre Sleeve, Fidelity Summary Card | `18 pt` | `ExploreScreen.kt`, `AudioPipelineDialog.kt` |
| Vinyl Finish Tiles, Local Hub Tiles, Audio Output Rows, Top Picks Pill, Queue Undo/Selection Bar | `16 pt` | `VinylAppearanceEditor.kt`, `LocalMusicHub.kt`, `AudioOutputSheet.kt`, `QueueSelection.kt` |
| Settings Grouped Cards, Radio Feature Cards | `14 pt` | `SettingsPrimitives.kt`, `MixesScreen.kt` |
| Shelf Cards, Video Cards, Top Picks Cards, Mood Tiles, Station Tiles | `12 pt` | `HomeScreen.kt`, `TopPicksShelf.kt`, `MixesScreen.kt` |
| Standalone `SearchField` / `PillTextField` | `11 pt` | `SearchField.kt`, `Common.kt` |
| Top Result Card, Landscape Now Playing Artwork | `10 pt` | `SearchScreen.kt`, `LandscapePlayer.kt` |
| `SongRow` Thumb, `MiniPlayer` Art, Portrait Now Playing Framed Art, Collapsed Player Thumb | `8 pt` | `Common.kt`, `MiniPlayer.kt`, `NowPlayingScreen.kt` |
| `CompactTrackRow` Art (Home Recents), Active Lyrics/Queue Tile | `7 pt` | `HomeScreen.kt`, `PlayerControls.kt` |
| Queue Row Thumb, `SearchPlayingBars` Badge, Skeleton Block | `6 pt` | `PlayerQueue.kt`, `Common.kt`, `Skeletons.kt` |
| `GlassNowPlaying` Art (`ACCESSORY_ART_CORNER`) | `5.7 pt` | `GlassNavBar.kt` |
| Skeleton Line | `4 pt` | `Skeletons.kt` |

---

## 4. Spacing & Layout Dimensions

- **Page / Bar Gutters**: `PAGE_GUTTER = 16 pt`, `BAR_GUTTER = 16 pt`, `NAV_BAR_GUTTER = 19 pt`, `INLINE_GUTTER = 28 pt`, `PLAYER_GUTTER = 30 pt` (`20 pt` compact landscape).
- **Max Widths**: `FLOATING_BAR_MAX_WIDTH = 440 pt`, `PLAYER_MAX_WIDTH = 560 pt`, `DRAWER_MAX_WIDTH = 640 pt`, `LANDSCAPE_PLAYER_MAX_WIDTH = 1100 pt`, landscape side-by-side chrome (`width >= 560 pt && width > height`): `min(880 pt, width - 96 pt)`.
- **Top Chrome (`FrostedTopBar.kt`)**: content height `52 pt`, gap `12 pt` (`safeTop + 64 pt`), circular/pill controls `44 pt`, avatar `28 pt`, Home title lift `28 pt`.
- **Bottom Chrome (`AppChromeBars.kt`, `GlassNavBar.kt`, `MiniPlayer.kt`, `BottomFadeScrim.kt`)**:
  - `GESTURE_BAR_FLOOR = 15 pt`, `NAV_BAR_LIFT = 6 pt`.
  - Expanded Tab Bar height: `62 pt` (`PILL_INSET = 4 pt`, `TAB_ICON_SIZE = 28 pt`, `componentSpacing = 8 pt`).
  - Inline (scrolled) Tab Bar height: `48 pt` (`INLINE_SPACING = 14 pt`, `INLINE_LIFT = 7 pt`).
  - `MiniPlayer` (standard Haze): `56 pt` (`40 pt` art, `8 pt` vertical padding, `8 pt` gap above tab bar).
  - `GlassNowPlaying` (Liquid Glass): `48 pt` (`30.4 pt` art).
  - Scroll bottom clearance: `210 pt` with active track, `140 pt` without.
  - Bottom fade scrim: `180 pt` (`254 pt` with mini-player, `112 pt` landscape side-by-side).
- **Shelves & Rows**:
  - Shelf bottom padding `26 pt`, horizontal item gap `14 pt`, card-to-title gap `10 pt`, `SHELF_CARD_WIDTH = 150 pt`, `VIDEO_CARD_WIDTH = 248 pt` (`16:9`).
  - `TopPicksShelf`: width `clamp(available - 56 pt, 1..540 pt)`, height `min(width * 1.18, windowHeight * 0.56, 460 pt)`.
  - `SongRow`: `16 pt × 4 pt` padding, `52 pt` art, `14 pt` gap, inset divider `84 pt` (`56 pt` for numbered tracks).
  - `CompactTrackRow` (Home Recents): 4 rows per column, `48 pt` art, `12 pt` gap, column width `min(0.88 * available, 400 pt)`.
  - `HomeShortcutRow` / `LibraryLinkList`: `minHeight = 54 pt`, `24 pt` icon, `16 pt` gap, `0.5 pt` divider.
  - Settings grouped rows (`SettingsPrimitives.kt`): `16 pt` outer/inner inset, `minHeight = 52 pt`, `22 pt` icon, `14 pt` gap (`TEXT_INSET = 52 pt`).
  - Fast-scroll A–Z rail gutter: `32 pt` on right edge.

---

## 5. Elevation, Blur, Liquid Glass & Performance Settings

- **Liquid Glass (iOS equivalent: `.ultraThinMaterial` / `.thinMaterial` + subtle tint & specular `0.5 pt` `White @ 0.10` rim)**:
  - Android uses `Kyant0/backdrop` (`8 pt` blur at `0.33×` scale, `1.5×` vibrancy, `40%` tint, `Highlight.Default` `0.5 pt`, `Shadow(24 pt, y: 4 pt, Black @ 0.10)`).
  - `TopFadeBlur`: `topBarHeight + 16 pt`, `24 pt` progressive vertical blur fading out at `60%`.
  - `BottomFadeScrim`: 16-stop `EaseInCubic` alpha gradient (zero blur cost).
- **Reduce Dynamic Blur (`UserDefaults` key `rechord.reduceBlur`, default `false`)**:
  - Replaces translucent glass / material blurs on top bar, bottom bar, mini-player, menus, and backdrops with solid `surface` fill + `0.5 pt White @ 0.10` border, heavier opaque scrims (`0.62` dark / `0.36` light), and static gradient fades.
- **Reduce Animation (`UserDefaults` key `rechord.reduceAnimation`, default `false`)**:
  - Tab indicator & icon springs snap immediately; inline/expanded bar switch uses no transition.
  - Shimmer skeletons render static flat blocks (`#1C1C1E` dark / `surfaceVariant` light) with zero animation ticks.
  - `ArtworkPalette` crossfade snaps; `NowPlaying` expand/collapse snaps cleanly without flight morph; page transitions use brief `150 ms` slides; signal pulse & vinyl coast animations pause/snap.
  - Also respects iOS `UIAccessibility.isReduceMotionEnabled` / `@Environment(\.accessibilityReduceMotion)`.
- **Performance Guardrail (60 fps on older iPhones)**:
  - Never apply live blur modifiers inside scrolling `LazyVStack`/`List` rows.
  - Pre-bake patterned Vinyl wax textures once into a `CGImage` (`640×640`, cached) so spinning rotates a single GPU-composited layer.
  - Pre-compute blurred Top Picks backdrops off the main thread.

---

## 6. Icon Set & Asset Policy

- **Android Sources**:
  1. `BitChordIcons.kt` — custom `24 dp` rounded-cap `2.2` stroke vectors + Cupertino-derived solid tab glyphs (`TabExplore`, `TabLibrary`, `TabSearch`).
  2. `SfIcons.kt` — Jetpack SF Symbols Monochrome normalized to Bold stroke (`SFChevronBackward`, settings icons, iOS menus).
  3. `Icons.Rounded.*` — Material Rounded icons for transport, Local Music (`LibraryMusic`), more/sort/share/history.
  4. `ic_logo` — ReChord monogram (`36 pt` in Home top bar, `15 pt` on branded cards).
- **iOS Mapping (Zero External Assets Needed)**:
  - Use native **SF Symbols** (`weight: .semibold` / `.bold`) for all standard UI, Settings, Menus, and Tab icons — Android's `SfIcons` and `BitChordIcons` were explicitly modeled after iOS SF Symbols!
  - Reproduce `ReChordLogoMark` (already in `Sources/UI/ReChordTheme.swift`), `Lossless` wave emblem, and `BitChordIcons.Infinity` / custom vinyl/rim graphics as native SwiftUI `Shape`/`Canvas` vectors.
  - **Assets requiring user permission to copy:** **None.** We will not copy any `.otf` fonts or raster images from Android.

---

## 7. Bottom Tab Bar & Navigation Transitions

### 7.1 Exact Tabs & Order (ReChord-iOS Decision)
- **Bottom Tabs (4 tabs — overrides Android v1.30.1 order):**
  1. **Home** (`house.fill`)
  2. **Explore** (`square.grid.2x2.fill`)
  3. **Library** (`square.stack.fill`) — **Local Music** lives inside **Library**.
  4. **Search** (`magnifyingglass`) — detached circular glass button on the right.
- **Why:** Overrides Android v1.30.1's `Home / Library / Local Music / Search` order because **Explore** is already built and working cleanly in ReChord-iOS, and matches the classic ReChord `local-music.jpg` pill layout (`Home / Explore / Library` + detached `Search`).
- **Reachability Requirements (Mandatory):**
  - **Home top bar** removes the green broadcast-style Spotify icon in Phase 2.5 (Spotify shelves & connect banner live directly on Home and Library); the profile icon remains the Accounts/Settings entry (Audio & Settings, Spotify connect/disconnect, YouTube Music Account, Diagnostics Log, Credits). **The Diagnostics Log must never be hidden or removed.**
  - **Queue** **must** open from both the **Mini-Player** and **Now Playing** (matching Android).

### 7.2 Collapsed (Inline) vs Expanded Bar (`GlassNavBar.kt`, `FloatingTabBar.kt`)
- **Expanded**: `GlassNowPlaying` (`48 pt` tall) stacked `8 pt` above `[Home · Library · Local Music pill (62 pt)] [8 pt] [Search circle (62 pt)]`.
- **Inline (collapsed on scroll down `>= 50 pt`)**: single `48 pt` row (`INLINE_GUTTER = 28 pt`, `INLINE_SPACING = 14 pt`): `[Active Tab circle] [Compact Now Playing (no Next button)] [Search circle]`. Tapping the active tab circle expands the bar back or scrolls to top (`550 ms` eased).
- **Mini-Player Gestures**: horizontal swipe `>= 72 pt` skips next/previous; vertical pull-up (`PULL_BIAS = 1.5`) rubber-band lifts and expands Now Playing (`spring(dampingRatio: 1.0, stiffness: 195)` / fling `>= 400 pt/s`).

### 7.3 Navigation Transitions (`AppPageHost.kt`)
- **Normal**: Tab switch fade-in `140 ms` / fade-out `110 ms` (`easeInOut`); Push fade-in `150 ms`; Pop fade-out `140 ms`. On iOS, detail pushes use native `NavigationStack` swipe-back gestures.
- **Reduced Motion**: `±20%` horizontal slide (`150 ms` tabs, `160 ms` push/pop).

---

## 8. Screen-by-Screen Component Spec & iOS File Mapping

| Android Screen / Component | Key Components | Target iOS File(s) | Classification | Notes |
|---|---|---|---|---|
| **Design System & Theme** (`Theme.kt`, `LiquidGlass.kt`, `Skeletons.kt`, `Common.kt`, `IosSwitch.kt`, `ArtworkPalette.kt`) | Dark / AMOLED / Light tokens, SF Pro scale, squircle/pill shapes, shimmer clock, `SongRow`, `HiResBadge`, `ThinSlider`, `Reduce Animation` & `Reduce Blur` | `Sources/UI/ReChordTheme.swift` (+ new `Sources/UI/SharedComponents.swift`) | **PORT** | Store `themeMode`, `reduceAnimation`, `reduceBlur` in `UserDefaults`. |
| **App Shell & Bottom Bar** (`AppChromeBars.kt`, `GlassNavBar.kt`, `FloatingBottomBar.kt`, `MiniPlayer.kt`, `FrostedTopBar.kt`) | 4-tab bar (`Home`, `Library`, `Local Music`, `Search`), scroll-collapse inline mode, floating Mini-Player with swipe-skip & pull-to-expand, top bar with logo + avatar | `Sources/UI/ContentView.swift` | **PORT / ADAPT** | Keep native `NavigationStack` swipe-back & Dynamic Island safe areas. |
| **Home Screen** (`HomeScreen.kt`, `TopPicksShelf.kt`) | Top logo + settings/account avatar, **Featured** (`TopPicksShelf`) hero carousel with blurred bottom backdrop, **Recents** 4-row multi-column shelf, **Explore** & **Radio** shortcut rows, **Find Your Mood** tiles, YouTube shelves | `Sources/UI/ExploreSearchView.swift` (`HomeFeedView`) | **PORT** | Skip Apple Music motion video clips (`CardMotion`); use static artwork + smooth transitions. |
| **Explore & Radio (Mixes)** (`ExploreScreen.kt`, `MixesScreen.kt`) | Explore: New Releases shelf + 2-col duotone Moods & Genres sleeves (`1.72` aspect, `18 pt` radius). Radio: Signature Stations 3-col blurred tiles, Made for You `240 pt` wash cards, Mood Mix shelves | `Sources/UI/ExploreSearchView.swift` (`ExploreCatalogView`, `RadioMixesView`) | **PORT / ADAPT** | Push from Home shortcuts (`Explore`, `Radio`). Backed by existing `YouTubeMusicClient` shelves & radio mixes. |
| **Search Screen** (`SearchScreen.kt`, `TopBarSearchAccessory`) | Top-bar squircle search field, `YouTube` / `Library` segmented switcher (hides while typing), filter pills (`All`, `Songs`, `Albums`, `Artists`, `Playlists`), Recent Searches with clear/remove, Top Result card (`72 pt` art + Play button), sectioned results | `Sources/UI/ExploreSearchView.swift` (`SearchCatalogView`) | **PORT / ADAPT** | Omit `Addons` scope (QuickJS addons not on iOS); keep `YouTube` + `Library`. |
| **Library Hub** (`LibraryScreen.kt`) | `displayLarge` "Library", iOS-style rows (`Spotify`, `Local Music`, `Listening History`), On Device shelf, Playlists shelf with "Import Spotify" tile | `Sources/UI/LibraryView.swift`, `Sources/UI/SpotifyLibraryView.swift` | **PORT / ADAPT** | Preserve our working `SpotifyLibraryView` (Liked Songs, Top Songs, History, Playlists, `sp_dc` paste). Skip WebDAV/SMB/Downloads/Replay for now. |
| **Local Music & Detail Screens** (`DetailScreen.kt`, `LocalFolder.kt`, `LocalMusicHub.kt`) | **Hub** (2-col Walkman tiles) & **Tabs** (sticky pill bar) layouts; categories: Songs, Hi-Res, Albums, Artists, Folders, Recently Added, Recently Played, Most Played; inline Search with **Play / Shuffle** buttons; Sort menu; **A–Z jump rail** (`32 pt` gutter); `Hi-Res` badges; Album/Artist/Folder detail headers | `Sources/UI/LibraryView.swift` (`LocalMusicView`, `AlbumDetailView`, `ArtistDetailView`, `FolderDetailView`) | **PORT / ADAPT** | Keep iOS Files `DocumentPicker` + security-scoped bookmarks instead of Android SAF / All Files Access. |
| **Queue Screen** (`PlayerQueue.kt`, `QueueSwipeRow.kt`, `QueueSelection.kt`) | Header (`Queue`, `Familiar | Discovery` segmented pill, `Select`), sections (`Previously played`, `Next in queue`, `Next from…`, `AutoPlay`), drag-handle reorder, 45% swipe-left Remove / swipe-right Queue with **Undo** toast, bulk Selection bar, bottom compact controls | `Sources/UI/QueueView.swift` (and inline mount in `NowPlayingView.swift`) | **PORT / ADAPT** | Wire `Familiar`/`Discovery` UI to read-only/UI preference state (or existing Radio queue refill without changing `YouTubeMusicClient` streaming logic). |
| **Now Playing — Default Skin** (`NowPlayingScreen.kt`, `LandscapePlayer.kt`, `PlayerControls.kt`, `ThinSlider.kt`, `ArtworkMeshBackdrop.kt`) | Portrait (full-bleed banner or `8 pt` framed card, `ArtworkMeshBackdrop`, `NerdStats` line, title/artist marquee, `GlassDiscPair` Like/More, single-line lyric strip, `ThinSlider` + `Lossless` shimmer badge, Play/Pause spring morph & Skip conveyor, Volume row, bottom Lyrics/AirPlay/Queue + output caption) & Landscape 2-column layout | `Sources/UI/NowPlayingView.swift` | **PORT / ADAPT** | Replace Google Cast button with native iOS AirPlay (`AVRoutePickerView`). System volume slider via `MPVolumeView` / custom `ThinSlider` wrapper (or hideable). |
| **Now Playing — Vinyl Skin & Studio** (`VinylRecord.kt`, `VinylAppearanceEditor.kt`, `AlternateNowPlaying.kt`, `NowPlayingLayoutPicker.kt`) | Spinning `28°/s` vinyl disc (`640×640` cached wax texture), all **16 finishes** (`Plain`…`Gold Record`), `Black / Match album art / Custom` color modes, metallic **tonearm with drag-to-seek** + lift/drop/peek animations, right-side vertical pill stack (portrait) & 2-col (landscape), **Vinyl Studio** editor, **Skin Picker** | New `Sources/UI/VinylNowPlayingView.swift`, `Sources/UI/VinylStudioView.swift`, `Sources/UI/PlayerSkinPickerView.swift` | **PORT** | Tape Deck skin is listed in Android's picker but deferred (out of scope for Phases 1–9 unless requested later). |
| **Lyrics Engine & Expanded Lyrics** (`LyricsRepository.kt`, `BetterLyrics.kt`, `DirectCatalogLyrics.kt`, `YouTubeLyrics.kt`, `PlayerLyrics.kt`) | `LyricsProvider` protocol (BetterLyrics, LRCLIB, NetEase, YouTube Music via new read-only InnerTube client), `LyricsService` fallback/matching/cache, LRC + `<mm:ss.xx>` parser, `0.1s` offset, `StringTransform.toLatin` romanization, 4 animation styles (`Motion`, `Lift`, `Wave`, `Plain`), auto-scroll, tap-to-seek, `"source: <provider>"` footer | New `Sources/Lyrics/` + `Sources/UI/ExpandedLyricsView.swift` | **PORT** | New read-only files only (`YouTubeMusicClient` untouched). Privacy: send only title, artist, album, duration; log via `AppLog` category `"Lyrics"` with scheme+host only. |
| **Now Playing — Poster Skin** (`PosterExpressiveLyrics.kt`, `AlternateNowPlaying.kt`, `SyncedLyricsPanel.kt`) | Curved Bezier artwork mask (portrait bottom / landscape right), curved **rim seekbar** + **24-bar rim visualizer**, expressive **word-by-word lyrics** (`1.55×` emphasis, per-word enter/exit, singing sweep & glow, 3-dot interlude) + multi-line plain lyrics preview, right-side pill stack | New `Sources/UI/PosterNowPlayingView.swift` | **PORT** | Wired directly to the real `LyricsService` from Phase 3 (word-by-word when provider supplies word timings, line-synced / plain fallback otherwise). Rim visualizer uses lightweight UI animation (no audio engine tap). |
| **Settings & Audio Pipeline** (`SettingsSheet.kt`, `SettingsPrimitives.kt`, `AudioPipelineDialog.kt`, `CreditsSection.kt`) | iOS inset grouped cards (`14 pt`), live settings search, Appearance (Theme Dark/AMOLED/Light, Player Skin, Reduce Animation, Reduce Blur), Accounts (YouTube, Spotify), Local Folders, **Audio Pipeline** modal (5-stage signal bus + Fidelity gauge showing real `AudioSessionSnapshot` route/rate/channels/buffer), Diagnostics Log, **Credits** | `Sources/UI/AudioSettingsView.swift` (+ `AudioPipelineSheet`) | **PORT / DISPLAY-ONLY** | Audio Pipeline & Fidelity badges are strictly **DISPLAY-ONLY** from `AudioSessionSnapshot` — **no fake bit-perfect claims** and no USB DAC driver controls. |
| **USB DAC / Bit-Perfect Driver / Android Permissions** | `USB_DIRECT` libusb, DAP exclusive mode, `MANAGE_EXTERNAL_STORAGE`, SAF | — | **SKIP** | Not possible / not applicable on sideloaded iOS. |
| **Google Cast** (`CastController.kt`) | Chromecast sender | — | **SKIP** | Replaced by native iOS AirPlay (`AVRoutePickerView`). |
| **Wear OS, Android TV, Android Auto / Car** (`wearos/`, `tv/`, `MediaLibraryService`) | Watch receiver, Leanback TV skins, car head-unit | — | **SKIP** | Android-only platforms / separate Apple entitlements. |
| **Discord RPC, Listen Together, Google Drive Backup, QuickJS Addons, Replay Stories, Equalizer DSP** | `DiscordScreen`, `ListenTogetherScreen`, `DriveBackupScreen`, `SourcesScreen`, `ReplayScreen`, `EqualizerScreen` | — | **SKIP** (for this UI port) | Out of scope for UI-only port (EQ DSP is Milestone M3). |

---

## 9. Animation Reference Table

All durations and physics extracted verbatim from Android source (every animation snaps or simplifies when `Reduce Animation` is enabled):

| Motion | Type | Duration | Easing / Spring Spec |
|---|---|---|---|
| Tab bar pill indicator | Spring | — | `dampingRatio: 0.72`, `stiffness: 320` (stretch `0.16`, squash `0.5`) |
| Tab tint crossfade | Tween | `200 ms` | `easeInOut` |
| Page tab switch | Tween | `140 ms` in / `110 ms` out | `easeInOut` (Reduced: `150 ms` `±20%` slide) |
| Mini-Player → Now Playing sheet | Spring | ~`450 ms` | `dampingRatio: 1.0`, `stiffness: 195` (fling `>= 400 pt/s`) |
| Artwork palette crossfade | Tween | `260 ms` | `easeInOut` |
| Mesh backdrop crossfade / seam glide | Tween | `320 ms` / `220 ms` | `easeInOut` |
| Paused artwork shrink (`1.0 ↔ 0.86`) | Spring | — | `dampingRatio: 0.75`, `stiffness: 420` |
| Landscape artwork pose (`1.0 / 0.88 / 0.94`) | Tween | `250 ms` | `cubicBezier(0.215, 0.61, 0.355, 1.0)` |
| Full-bleed hero expand | Tween | `420 ms` | `easeInOut` |
| Sleeve collapse / Deck slide | Tween | `280 ms` | `easeInOut` |
| Play/Pause morph | Spring | — | `dampingRatio: 0.68`, `stiffness: 170` |
| Play/Pause press scale (`0.90`) | Tween | `100 ms` | `easeOut` |
| Skip arrowhead conveyor | Tween | `600 ms` | Cubic Hermite (`maxStartSlope = 2.0`) |
| Song info drag settle | Tween | `220 ms` | `easeOut` |
| `ThinSlider` thicken (`7 ↔ 12 pt`) | Spring | — | `dampingRatio: 0.50`, `stiffness: 400` |
| Lossless badge shimmer / upgrade pulse | Tween | `1400 ms` (+`4600 ms` rest) / `900 ms` | `linear` / `easeInOut` |
| Vinyl spin rate ramp up / coast down | Tween | `260 ms` / `230 ms` | `easeInOut` (`28°/s` steady) |
| Vinyl tonearm pause lift (`0.42`) | Spring | — | `dampingRatio: 0.84`, `stiffness: 420` |
| Vinyl tonearm track-change (clear / glide / lower) | Tween | `80 ms` / `180 ms` / `85 ms` | `linear` / `easeInOut` / `linear` |
| Vinyl disc drop-in | Spring | — | `dampingRatio: 0.86`, `stiffness: 360` |
| Vinyl/Poster `PlaybackPill` press / heart / skip nudge | Spring | — | Press `(0.54, 720)`; Heart `(0.42, 700)→(0.55, 420)`; Nudge `(0.50, 900)` |
| Poster rim seek expand / retract | Spring | Hold `1400 ms` / Peek `3000 ms` | Expand `(0.70, 340)`; Retract `(0.88, 420)` |
| Poster expressive word enter / exit | Analytical | `560 ms` (`+65 ms`/word) / `460 ms` (`+40 ms`/word) | `easeOutCubic` / `smoothstep` |
| Poster interlude dots pop | Spring | `70 ms` stagger | `dampingRatio: 0.55`, `stiffness: 260` |
| Synced lyrics scroll / blur / alpha | Tween | `400 ms` (lead `350–500 ms`) | `cubicBezier(0.41, 0.0, 0.12, 0.99)` |
| Queue row reorder / swipe commit / snap-back | Tween | `200 ms` / `180 ms` / `220 ms` | `easeInOut` |
| Shimmer skeleton clock | Linear loop | `1400 ms` | `linear` (static when `Reduce Animation` on) |
| Audio Pipeline signal pulse / fidelity gauge | Tween | `2400 ms` loop / `650 ms` | `linear` / `easeInOut` |

---

## 10. Phase Plan (Phases 1–10 + Phase 2.5)

Each phase is one focused run, one commit on `develop`, verified by `ReChord Check` (compile + unit tests) and extended `ReChordSmokeUITests` PNG captures. **Tape Deck** skin and **Equalizer** are skipped for now.

1. **Phase 1 — Design System, Theme Modes, Shared Components & In-App Credits** *(completed)*
   - `ReChordTheme.swift` 3-mode tokens (`Dark`, `AMOLED` True-Black, `Light`, `System`), SF Pro optical typography scale, corner radii, spacing, `AppearanceSettings` (`themeMode`, `reduceAnimation`, `reduceBlur` in `UserDefaults`), `SharedComponents.swift`, Appearance controls and verbatim in-app Credits row in `AudioSettingsView.swift`.
2. **Phase 2 — Navigation Shell** *(completed)*
   - Floating Liquid Glass bottom tab bar keeping **Home / Explore / Library / Search** (Local Music inside Library), fixed icon & label vertical baselines across all tabs, bottom scroll clearance (`144 pt` / `216 pt`) + fade/blur backdrop scrim behind the bar (respecting `Reduce Blur`), Mini-Player with swipe left/right skip, pull-up expand, and direct **Queue** button (Queue opens from both Mini-Player and Now Playing), fade tab transitions, VoiceOver hiding for inactive tabs, and Explore error/empty-state logging via `AppLog`.
   - *Deferred from Phase 2:* Scroll-collapsed inline tab bar (§7.2) and reduced-motion `±20%` horizontal slide transition (§7.3; currently snaps immediately when `Reduce Animation` is enabled).
3. **Phase 2.5 (Revised) — Spotify as Front Screen & Library** *(completed)*
   - **Goal:** When Spotify is connected, Spotify is the user's LIBRARY and front page; YouTube Music is only the playback backend. When not connected, Home keeps YouTube Music content plus a compact `"Connect Spotify"` card.
   - **0. Prerequisite:** `SpotifyAccountStore` is ONE shared instance owned by `AppModel`. Zero edits to guarded files (`SpotifyWebAuth`, `SpotifyWebLoginView`, `SpotifyOAuth`, `PlaybackController`, `OnlineStreamResourceLoader`, `YouTubeMusicClient`, `YouTubeAuth`, `GaplessPCMDecoder`).
   - **1. Home source switch:** Compact `Spotify | YouTube Music | Mixed` switch at the top of Home (default `Spotify` when connected, `YouTube Music` when not; remembered in `UserDefaults`).
     - **Spotify:** `Liked Songs` (with count), `Your Playlists`, `Made for you`, `Your Top Songs`, `Listening History` — each with `"See all"`.
     - **YouTube Music:** Existing YouTube Home (`Featured`, `Recents`, shelves).
     - **Mixed:** Interleaves Spotify shelves and YouTube shelves, Spotify first.
   - **2. "Made for you":** Audited existing Pathfinder GraphQL (`libraryV3`, `fetchPlaylist`, `fetchLibraryTracks`) and REST queries — no Spotify Home / Made for You feed endpoint exists in the codebase. Derived via case-insensitive name matching on loaded playlists (`Daily Mix 1–6`, `Discover Weekly`, `Release Radar`, `On Repeat`, `Repeat Rewind`); hidden completely if none match.
   - **3. Library tab (when connected):** Spotify section first (`Liked Songs`, `Playlists`, `Top Songs`, `History` as full lists) with Local Music underneath. **Explore** stays YouTube-only and unchanged.
   - **4. Playback matching (new files wrapping existing search):**
     - `SpotifyMatchCache`: Spotify track ID → YouTube `videoId`, in memory + size-capped disk file in `Caches`.
     - `SpotifyTrackMatcher`: prefers duration within ~3 s + title/artist match; avoids `live`/`remix`/`sped up`/`slowed`/`cover` unless present in the Spotify title.
     - `SpotifyQueueCoordinator`: queues Spotify list tracks in order, pre-matches the next 2 tracks while current plays, never falls back to YouTube radio unless the user taps `"Start radio"`, skips unmatchable tracks (logged via `AppLog` category `"Spotify-Match"`, no tokens, host only), and marks failed rows unavailable (greyed out visibly).
   - **5. Loading & Header:** Lazy loading, shimmer skeletons, in-memory session cache, independent shelf loading & error recovery (`"Couldn't load, tap to retry"`, logged via `AppLog` category `"Spotify-UI"`). Green broadcast Spotify icon removed from Home header; profile icon stays as Accounts/Settings.
   - **6. Previews & Tests:** `#Preview` mocks for connected, not-connected, loading, failed, and each source-switch state; offline unit tests covering shelf loading/independence, mix name matching, match cache, duration/variant result picking, and queue pre-matching order.
4. **Phase 3 — Lyrics Engine + Expanded Lyrics View** *(completed)*
   - New files under `Sources/Lyrics/` (`LyricsModels.swift`, `LRCParser.swift`, `LyricsCache.swift`, `LyricsProviders.swift`, `LyricsService.swift`) + `Sources/UI/ExpandedLyricsView.swift` (wired from `NowPlayingView.swift` & `ContentView.swift`); zero edits to guarded playback/auth files (`YouTubeMusicClient` untouched).
   - `LyricsProvider` protocol with verified Android providers from `dabestakoh/ReChord`:
     - **BetterLyrics** (`https://lyrics-api.boidu.dev/getLyrics`, keyless, word/syllable-timed TTML/LRC)
     - **LRCLIB** (`https://lrclib.net/api/get` & `/api/search`, keyless, synced LRC + plain)
     - **NetEase** (`https://music.163.com/api/search/get` + `/api/song/lyric`, keyless, word-synced `yrc` + line-synced `lrc`)
     - **YouTube Music Lyrics** via a new read-only InnerTube client in `Sources/Lyrics/` (`/youtubei/v1/next` → `MPLYt` Lyrics tab → `/youtubei/v1/browse`)
   - `LyricsService`: priority order with fallback, prefers synced over plain, rejects wrong-song matches (`±3 s` duration tolerance + normalized title/artist), `8 s` timeout per provider, cancels on track change.
   - LRC parser (`[mm:ss.xx]`, multi-timestamp lines, `[offset:]`, enhanced word tags `<mm:ss.xx>`), `Caches` disk cache with size cap & ~24 h negative cache, per-song offset in `0.1 s` steps with reset (no Auto-sync yet), Romanization toggle via `StringTransform.toLatin`.
   - Expanded Lyrics view matching Android's 4 animation styles (**Motion**, **Lift**, **Wave**, **Plain**), auto-scroll to active line, tap-to-seek, plain-text fallback, `"source: <provider>"` footer, respects `Reduce Animation`, word-by-word only when provider supplies word timings.
   - Privacy: send only title, artist, album, duration; log via `AppLog` category `"Lyrics"` with scheme+host only. Unit tests with mock providers and fixtures only (CI never hits live servers).
5. **Phase 4 — Home, Explore, Radio & Search** *(completed)*
   - Upgrade `ExploreSearchView.swift`: Home (`TopPicksShelf` hero carousel with blurred bottom backdrop, 4-row multi-column Recents, Find Your Mood tiles, YouTube shelves), Explore (New Releases + 2-column duotone Moods & Genres sleeves), Radio (Signature Stations blurred tiles + Made for You wash cards), and Search (top-bar squircle field, YouTube/Library scope toggle, filter pills, Recent Searches, Top Result card).
6. **Phase 5 — Library & Local Music** *(next)*
   - Upgrade `LibraryView.swift`: Library hub (Spotify, Local Music, Listening History rows + On Device & Playlists shelves) and Local Music with Hub + Tabs toggle, categories (Songs, Hi-Res, Albums, Artists, Folders, Recently Added, Recently Played, Most Played), **A–Z jump rail**, sort menu, and pinned inline search with **Play / Shuffle** buttons.
7. **Phase 6 — Queue Screen**
   - Rebuild `QueueView.swift` (and inline Queue sheet inside `NowPlayingView.swift`, reachable from both Mini-Player and Now Playing): `Queue` header with **Familiar | Discovery** segmented pill and `Select` mode, section headers (`Previously played`, `Next in queue`, `Next from…`, `AutoPlay`), drag-to-reorder, 45% swipe-left Remove / swipe-right Queue with **Undo** toast, and compact bottom controls.
8. **Phase 7 — Now Playing: Default Skin (Portrait & Landscape)**
   - Upgrade `NowPlayingView.swift`: full-bleed banner / `8 pt` framed card, `ArtworkMeshBackdrop`, `NerdStats` line, title/artist marquee + `GlassDiscPair` (Like/More), single-line lyric strip (wired to `LyricsService`), `ThinSlider` + `Lossless` shimmer badge, Play/Pause spring morph & Skip conveyor, Volume row, native AirPlay (`AVRoutePickerView`) route button, and full 2-column **Landscape** layout.
9. **Phase 8 — Now Playing: Vinyl Skin, Vinyl Studio & Skin Picker**
   - Add `VinylNowPlayingView.swift`, `VinylStudioView.swift`, and `PlayerSkinPickerView.swift`: all **16 finishes** (cached `640×640` wax texture), `Black / Match album art / Custom` color modes, `28°/s` rotation, metallic **tonearm with drag-to-seek** + lift/drop/peek animations, portrait right-rail & landscape 2-column layouts, and skin picker (`Default`, `Vinyl`, `Poster`).
10. **Phase 9 — Now Playing: Poster Skin**
    - Add `PosterNowPlayingView.swift`: curved Bezier artwork mask (portrait & landscape), curved **rim seekbar** + **24-bar rim visualizer**, expressive **word-by-word lyrics** (`1.55×` emphasis, per-word enter/exit, singing sweep & glow, 3-dot interlude) + multi-line lyrics preview powered by the real `LyricsService` from Phase 3.
11. **Phase 10 — Settings & Display-Only Audio Pipeline**
    - Upgrade `AudioSettingsView.swift`: iOS inset grouped cards (`14 pt`), live settings search, Appearance section (Theme Dark/AMOLED/Light, Player Skin, Vinyl Studio, Reduce Animation, Reduce Blur), Accounts (YouTube, Spotify), Local Folders, Diagnostics Log (always reachable), Credits, and the **Audio Pipeline** modal (5-stage signal bus + Fidelity summary strictly **DISPLAY-ONLY** from real `AudioSessionSnapshot` data — no fake bit-perfect claims).
