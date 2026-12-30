# Cinematic Lyrics Motion & Modernized Expanded Lyrics Design

**Date:** 2026-12-30  
**Branch:** `feat/cache-and-download-implementation`  
**Status:** Draft — pending user approval  
**Scope:** Full Cinema Upgrade (Approach A) — 60–120 Hz Lyrics Motion Engine + Modernized `ExpandedLyricsView` Chrome

---

## 1. Intent & Why

ReChord-iOS already fetches rich word/syllable timings, TTML backing vocals (`isBackground`), and duet alignments (`isOppositeAligned`) across 5 providers (`BiniLyrics`, `BetterLyrics`, `LRCLIB`, `NetEase`, `YouTube Music`). However, `ExpandedLyricsView` currently updates at `PlaybackController`’s 4 Hz (`0.25 s`) timer, flips whole words with binary white/gray `Text` concatenation, scrolls all lines rigidly at once, and spends ~50 pt at the top on persistent control pills while offering no inline scrubber.

This design upgrades `ExpandedLyricsView` into a fluid, 60–120 Hz ProMotion-ready lyrics experience modeled on the best qualities of Apple Music / BetterLyrics while improving on the reference clip’s weak points:
- Smooth feathered mid-letter karaoke wipes driven by a local interpolated playhead clock.
- Early pre-scroll anticipation (`~180 ms`) paired with a staggered per-line wave cascade.
- Duration-aware syllable lift & luminous glow (calm and crisp on rapid-fire tracks like Mili’s `world.execute(me);`, expressive on sustained held notes).
- Simultaneous overlapping active lines for TTML backing vocals and duets.
- Breathing 3-dot instrumental interlude indicator (`• • •`) during intros and long gaps (`≥ 4.0 s`).
- Clean top/bottom vertical alpha edge fades so blurred lyrics dissolve *before* colliding with the top track pill or bottom glass scrubber dock.

---

## 2. Goals, Non-Goals & Anti-Goals

### Goals
1. **60–120 Hz local playhead interpolation** inside `ExpandedLyricsView` without modifying `PlaybackController`’s audio engine or 0.25 s timer cadence.
2. **True feathered left-to-right syllable wipes** with zero text reflow or horizontal jitter, including indivisible word-cluster wrapping so multi-syllable TTML words (e.g. `shi` + `nin'`) never split mid-word across lines.
3. **Staggered spring scroll** with `~180 ms` pre-scroll lookahead anchored around the upper-middle viewport (`~38%` height).
4. **Simultaneous overlapping vocal highlighting** when a backing vocal (`isBackground`) or duet line overlaps the primary active line (`startTime ≤ t ≤ endTime`).
5. **Breathing 3-dot instrumental interlude indicator (`• • •`)** whenever an intro or inter-line vocal gap is `≥ 4.0 s`.
6. **Distance-based depth-of-field blur** that immediately clears to `0` on manual drag, paired with a floating glass **`Resume Autoscroll`** pill.
7. **Modernized portrait & landscape chrome**: compact frosted top track pill with `•••` tools menu (`Style`, `Romanize`, `±0.1s` Timing Offset) and floating bottom glass dock with a slim `ReChordThinSlider` and rolling numeric timestamps (`contentTransition(.numericText())`).
8. **Honest line-synced fallback**: tracks from LRCLIB / plain LRC keep truthful line-level highlighting (never fake word timings) while receiving the same staggered wave scroll, distance blur, interlude dots, and smooth luminosity bloom.
9. **Full offline unit-test coverage** for all pure motion math, timing interpolation, overlapping lines, interlude detection, and punctuated title matching (e.g. `world.execute(me);`).

### Non-Goals
- No modifications to `PlaybackController.swift` audio playback, caching, or timer internals.
- No changes to network lyrics providers or persisted cache serialization formats (`rechord-lyrics-cache-v4.json` stays 100% backward compatible).
- No third-party dependencies.
- No shareable lyric quote card / long-press export in this iteration.

### Anti-Goals
- **Zero layout reflow during singing:** Word lift, glow, and wipe progress must never alter token layout widths or wrap points mid-line.
- **Zero idle frame burn:** `TimelineView` must pause whenever playback is paused, the lyrics view is hidden, `Reduce Animation` is enabled, or the document is plain/loading/notFound.
- **Zero unreadable dock clutter:** Lyrics must smoothly fade to `0` alpha before intersecting the top pill or bottom glass scrubber card.
- **Zero Light-mode contrast regression:** Foreground text, inactive opacity, and glass chrome must adapt cleanly across Dark, True-Black AMOLED, and Light themes via `NowPlayingThemeStyle`.

---

## 3. Approaches Considered

| Approach | Summary | Trade-Offs | Decision |
| :--- | :--- | :--- | :--- |
| **A. Full Cinema Upgrade** | New 60–120 Hz motion engine + syllable flow layout + staggered wave scroll + overlapping vocals + 3-dot interlude + compact top glass pill (`•••` tools menu) + bottom glass scrubber dock. | Moves Style / Romanize / Offset one tap inside `•••`, in exchange for ~50 pt more lyric canvas, inline scrubbing, and clean edge-masked framing. | **Selected** |
| **B. Motion Engine Only** | Same 60–120 Hz engine inside the existing `ExpandedLyricsView` header (visible Style/Romanize/Offset pills) and scrubber-less bottom dock. | Keeps tools permanently visible, but leaves less vertical breathing room and requires closing lyrics to scrub. | Not selected |
| **C. Lightweight Native `Text` Polish** | Keep `Text` concatenation + `ScrollViewReader`; only add clock interpolation, drag-to-unblur, and fade masks. | Cannot render feathered mid-letter wipes or per-word glow/lift; misses the signature visual motion. | Ruled out |

---

## 4. Constraints & Preservation Guardrails
- **Platform:** Native SwiftUI for iOS 17+ / iPadOS 17+, Swift 5.0, XcodeGen (`project.yml`), zero third-party dependencies, **GNU GPL-3.0** headers on all new Swift files.
- **Backward Compatibility:** Keep existing `LyricsDocument.activeLineIndex(at:userOffsetSeconds:)` and `activeWordIndex(in:at:userOffsetSeconds:)` intact so `NowPlayingLyricStripModel` and existing `LyricsEngineTests` stay unbroken.
- **Accessibility:** Respect `@Environment(\.rechordReduceAnimation)`, `@Environment(\.rechordReduceBlur)`, and `@Environment(\.accessibilityReduceMotion)`:
  - When animation reduction is active: disable `TimelineView` high-frequency interpolation (use direct `currentTimeSeconds`), disable staggered delays/micro-lift/glow, force `.plain` visual curve, and scroll without spring motion.
  - When blur reduction is active: keep all line blur radii at `0`.
- **Existing UI Contracts:** Keep `"source: <provider>"` footer (`lyrics_source_footer`), tap-to-seek with light haptic, all four `LyricsAnimationStyle` presets (`Motion`, `Lift`, `Wave`, `Plain`), romanization (`LyricsRomanizer`), and per-song `0.1 s` timing offset persistence.

---

## 5. Architecture & Component Design

### 5.1 Pure Motion & Timing Layer — `Sources/Lyrics/LyricsMotionEngine.swift` (New)
All animation math lives in a pure, `Sendable`, UI-free module so it is 100% deterministic and unit-testable on CI:

1. **`LyricsPlayheadClock` (Value Type):**
   - Stores `(anchorPlaybackTime: Double, anchorDate: Date, isPlaying: Bool, durationSeconds: Double)`.
   - `interpolatedTime(at now: Date) -> Double`:
     - When `!isPlaying`, returns `anchorPlaybackTime` unchanged.
     - When `isPlaying`, returns `min(effectiveDuration, anchorPlaybackTime + max(0, min(0.6, now.timeIntervalSince(anchorDate))))` — clamping forward extrapolation to `0.6 s` prevents runaway drift if playback stalls/buffers before `isPlaying` flips.
   - `synced(playbackTime:isPlaying:duration:now:) -> LyricsPlayheadClock`:
     - Re-anchors whenever `isPlaying` changes, track changes, `abs(playbackTime - currentInterpolated) > 0.35` (user seek or discontinuity), or a fresh `PlaybackController` tick arrives with a changed `playbackTime`.

2. **Overlapping Active Lines & Pre-Scroll Focal Index (`LyricsDocument` extensions + `LyricsMotionEngine`):**
   - `LyricsDocument.activeLineIndices(at playbackTime: Double, userOffsetSeconds: Double = 0) -> Set<Int>`:
     - Uses `effective = playbackTime + offsetSeconds + userOffsetSeconds`.
     - **Lead-over-background precedence (builder call):** Separates lead lines (`!isBackground`) from backing lines (`isBackground`). Any line `i` with `startTime <= effective && effective < resolvedEndTime(i)` (where `resolvedEndTime` uses `line.endTime ?? line.words.last?.endTime ?? nextSameRoleStart`) is concurrently active. If a lead line (`!isBackground`) is still within its `[startTime, endTime]` window when an overlapping `x-bg` backing vocal starts `0.5–2.0 s` later, **both** are returned in `activeLineIndices` and the lead line stays primary (never demoted mid-phrase).
     - If no line is strictly inside `[startTime, endTime]` (e.g. a short breath `< 4.0 s` between phrases), falls back to the latest line with `startTime <= effective` (matching `activeLineIndex`) until the next line or interlude starts.
   - `LyricsDocument.focalLineIndex(at playbackTime: Double, userOffsetSeconds: Double = 0, lookaheadSeconds: Double = 0.18) -> Int?`:
     - Evaluates active lines at `playbackTime + lookaheadSeconds`.
     - **Focal selection rule (builder call):** Prefers the latest active **lead** line (`!isBackground`) whenever any lead line is active (so a nested `x-bg` line starting mid-phrase never steals the scroll anchor away from the active lead vocal). Falls back to an active `isBackground` line when no lead line is active (such as standalone intro backing vocals like `Oh, oh-oh-oh`).
     - Drives the scroll target `~180 ms` ahead of the first syllable so the incoming line glides into the focal anchor right as singing begins.

3. **Per-Word / Syllable Sweep, Micro-Lift & Singing Bloom (`LyricsWordVisualState`):**
   - Computed for each `LyricsWord` at `effectiveTime`:
     - `duration = max(0.05, word.endTime - word.startTime)`
     - `progress = clamp((effectiveTime - word.startTime) / duration, 0, 1)`
     - `isActive = progress > 0 && progress < 1`
     - **Duration-weighted expressiveness:** `sustainFactor = clamp((duration - 0.30) / 0.55, 0, 1)`
       - Fast syllables (`≤ 0.30 s`, e.g. `world.execute(me);` rapid verses): `sustainFactor = 0` → ultra-crisp wipe, minimal lift (`0.6 pt`), subtle edge glow (`0.22`) so rapid lines never bounce or jitter.
       - Sustained syllables (`≥ 0.85 s`, e.g. held `oh` or `shinin'`): `sustainFactor = 1` → smooth bell-curve lift `sin(π * progress) * 2.6 pt` and luminous bloom `sin(π * progress) * 0.75`.
     - Completed words (`progress >= 1`) settle cleanly back to `lift = 0`, `glow = 0`, `progress = 1`.

4. **Instrumental Interlude Indicator (`LyricsInterludeState`):**
   - `LyricsMotionEngine.interludeState(in:at:userOffsetSeconds:minimumGapSeconds:) -> LyricsInterludeState?` (default `minimumGapSeconds = 4.0`):
     - Detects two cases without ever fabricating fake end timestamps (builder call):
       1. **Intro gap (all synced formats — TTML, YRC, Enhanced LRC, Standard LRC):** before line `0` if `line0.startTime >= 4.0` and `effectiveTime < line0.startTime - 0.25`.
       2. **Mid-song interlude (TTML, YRC, and LRC with explicit empty-timestamp end markers):** between line `i` (with explicit `endTime < nextStart`) and line `i + 1` when `nextStart - endTime >= 4.0` and `effectiveTime` is within `(endTime + 0.35)...(nextStart - 0.25)`.
     - **Tiny `LRCParser.parseLRC` enhancement (builder call, zero cache format change):** Preserve empty-body timestamp markers (e.g. `[01:15.20]` with blank text) as an explicit `endTime` cap on the preceding LRC line instead of discarding them. Standard LRC lines without blank end markers keep `endTime == nextStart`, so mid-song interludes never guess or fire falsely.
     - Returns `LyricsInterludeState(anchorAfterLineIndex: Int?, progress: Double)` where `progress` (`0...1`) drives the 3 breathing dots filling sequentially (`dot 0`: `0.0–0.33`, `dot 1`: `0.33–0.66`, `dot 2`: `0.66–1.0`) with a subtle scale pulse (`0.88...1.15`).

5. **Per-Line Visual Metrics & Staggered Wave Delay (`LyricsLineVisualState`):**
   - Inputs: `style: LyricsAnimationStyle`, `lineIndex`, `focalIndex`, `isActive`, `isBackground`, `isManualScrolling`, `reduceAnimation`, `reduceBlur`, `isSynced`.
   - **Fixed typography per role (zero mid-song reflow — builder call):**
     - All lead lines (including `v2` / `isOppositeAligned` duet leads) stay at full lead font size (`30 pt`, `.heavy`) whether solo or overlapping; overlapping duet leads both render at `1.0` opacity and active scale.
     - `isBackground` (`x-bg`) lines always render at backing font size (`21 pt`, `.bold`) and `0.82` opacity when active (slightly softer than lead) so hierarchy is clear without ever changing font size mid-song.
   - **Distance-based blur:**
     - `0` when `!isSynced`, `isActive`, `isManualScrolling`, `reduceAnimation`, `reduceBlur`, or `style == .plain`.
     - For `.motion`: `min(4.8, CGFloat(distance) * 1.15)` (distance 1 → `1.15 pt`, 2 → `2.3 pt`, 3 → `3.45 pt`, 4+ → `4.8 pt`).
     - For `.wave`: `min(3.2, CGFloat(distance) * 0.8)`.
     - For `.lift`: `0` (stays sharp, emphasizes vertical lift).
   - **Opacity & scale:**
     - Active lead line: opacity `1.0`, scale `1.03` (`.motion`) / `1.02` (`.lift`) / `1.04` (`.wave`) / `1.0` (`.plain`).
     - Active `isBackground` line: opacity `0.82`, scale `1.0`.
     - Inactive lines: graduated opacity `max(0.22, 0.44 - min(distance, 4) * 0.055)` (raised to `0.58` while `isManualScrolling` so every line is effortlessly readable when browsing).
   - **Staggered wave cascade delay:**
     - `relativeOffset = lineIndex - focalIndex`
     - Only applied when `!reduceAnimation && !isManualScrolling && (style == .motion || style == .wave)`.
     - Lines above or at focal line: `0 s` delay (lead the upward glide).
     - Lines below focal line (`1...5` away): `Double(min(relativeOffset, 5)) * 0.028` (`28 ms` step, max `140 ms`), plus a tiny transient wave spring offset (`+6 pt` per step decaying to `0` on `focalIndex` change) so lower lines visibly trail and smoothly catch up like an elastic wave.

---

### 5.2 Zero-Reflow Wrapping Karaoke Layout — `Sources/UI/LyricsWordFlowLayout.swift` (New)

1. **`LyricsWordCluster` Grouping (Pure helper, unit-tested — builder call for CJK & Latin):**
   - Groups consecutive `LyricsWord` items into indivisible clusters when building Latin/space-delimited multi-syllable words (previous token does *not* end with whitespace and next token does *not* begin with whitespace), **except** when either side is a CJK ideograph / Hiragana / Katakana / Hangul syllable (e.g. NetEase YRC or Japanese/Chinese TTML), which allows clean line wrapping between CJK tokens while keeping closing punctuation (`。`, `、`, `」`, `)`, `,`, `.`, `!`, `?`) attached to the preceding token.
   - Example: Latin TTML `["shi", "nin' "]` stays in one indivisible cluster so `shinin'` wraps as a whole word while each syllable sweeps independently; Japanese YRC `["夢", "な", "ら", "ば", ...]` wraps naturally at container width without ever clipping off-screen.
   - Leading/trailing spaces inside tokens are preserved cleanly between clusters without creating ragged leading indents on wrapped lines.

2. **`LyricsWordFlowLayout: Layout`:**
   - Custom SwiftUI `Layout` supporting `alignment: HorizontalAlignment` (`.leading` or `.trailing` for `isOppositeAligned` duet/backing lines) and `lineSpacing: CGFloat`.
   - Measures each word cluster naturally (`proposal: .unspecified`), clamps any pathological single cluster wider than `containerWidth` to `containerWidth` as an overflow safety net, packs clusters into visual rows, and aligns each wrapped row to `.leading` or `.trailing`.

3. **`KaraokeWordTokenView`:**
   - Renders one syllable/word token at fixed font size/weight (`heavy` for lead, `semibold`/`bold` for backing).
   - **Inactive line:** single text view (no gradient mask overhead).
   - **Active line:**
     - Base layer: unsung translucent text (`primaryForeground.opacity(0.36)`).
     - Lit overlay: pure `primaryForeground` text masked with a `LinearGradient` whose soft feathered edge spans `0.18` of token width (`start = progress * 1.18 - 0.18`, `end = progress * 1.18`), producing crisp half-lit characters mid-sweep.
     - Active glow: lightweight `.shadow(color: glowTint.opacity(glow * 0.55), radius: 8)` applied only when `glow > 0.02`.
     - Micro-lift: `.offset(y: -lift)` (never `.scaleEffect` inside the flow layout, guaranteeing zero overlap/clipping with neighboring syllables).

4. **`InstrumentalInterludeView`:**
   - Three soft circular dots (`8 pt` diameter, `10 pt` spacing) aligned to the upcoming line's side (`.leading` or `.trailing`), filling and breathing smoothly from `0.28` to `1.0` opacity and `0.85` to `1.15` scale across `LyricsInterludeState.progress`, with smooth `.transition(.opacity.combined(with: .scale(scale: 0.85)))`.

---

### 5.3 Modernized `ExpandedLyricsView` & `NowPlayingView` Integration

#### Signature Update (`ExpandedLyricsView.swift` & `NowPlayingView.swift`)
Add lightweight display inputs to `ExpandedLyricsView` (with sensible defaults so SwiftUI Previews remain clean):
- `durationSeconds: Double`
- `artworkImage: UIImage?`
- `remoteArtworkURL: URL?`
- `themeStyle: NowPlayingThemeStyle`
- `isLandscape: Bool` (`false` in portrait, `true` in `landscapePlayerLayout` so artwork & duplicate bottom actions stay on the left column)

#### Top Compact Glass Pill & On-Demand Timing Offset Bar
- Rounded frosted pill (`rechordGlassCapsule()` / adaptive `themeStyle.glassDiscFill` + stroke):
  - Left: Collapse chevron (`chevron.down`, accessibility label `"Close Lyrics"`).
  - Portrait circular artwork thumbnail (`34×34`, `ArtworkView(..., resolution: .thumbnail)`) clipped to `Circle()` (omitted when `isLandscape == true`).
  - Center: `ReChordMarqueeText` song title (`.subheadline.weight(.bold)`) + single-line artist (`.caption.weight(.medium)`).
  - Optional tappable offset chip (e.g. `+0.3s`) shown next to `•••` *only* when `abs(lyricsService.currentOffsetSeconds) >= 0.05` so an active offset is visible at a glance and opens the stepper bar in one tap.
  - Right: `•••` (`ellipsis`) `Menu` (`lyrics_tools_menu`) containing:
    - **Animation Style** submenu (`Motion`, `Lift`, `Wave`, `Plain` with checkmark)
    - **Romanize Lyrics** toggle (`lyrics_romanize_toggle`)
    - **Timing Offset…** button (synced lyrics only) — toggles a sleek **inline floating `±0.1s` stepper pill** (`lyrics_offset_controls`) right beneath the top header (`-0.1s`, live offset readout, `+0.1s`, `Reset`, `Done`). Because SwiftUI `Menu` dismisses on every tap on iOS 17, using an on-demand stepper pill keeps the header spotless by default while letting users tap repeatedly and watch sync live (builder call).

#### Lyrics Scroll Canvas
- Driven by `TimelineView(.animation(paused: shouldPauseClock))` where `shouldPauseClock` is `true` whenever `!isPlaying || effectiveReduceAnimation || !(document.syncMode.isSynced)`.
- Vertical alpha gradient edge mask (`LinearGradient` mask: `0.0 → 1.0` over top `5%`, `1.0` through middle `82%`, `1.0 → 0.0` over bottom `13%`) so lyrics fade cleanly before touching the top pill or bottom glass dock.
- Extra top (`36 pt`) and bottom (`96 pt`) scroll insets so the first and last lines can center comfortably at the `38%` focal anchor without getting clipped by the edge fade masks.
- Manual scroll handling:
  - Dragging sets `isManualScrolling = true`, immediately animating all line blur radii to `0` (`0.22 s` ease-out) and revealing a centered translucent glass **`Resume Autoscroll`** pill (`lyrics_resume_autoscroll`) just above the bottom edge fade.
  - Auto-resumes after `5 s` of inactivity or immediately on pill tap / tapping any lyric line to seek.
- Scroll anchoring:
  - `onChange(of: focalIndex)` smoothly scrolls `proxy.scrollTo(targetId, anchor: UnitPoint(x: 0.5, y: 0.38))` using `.spring(response: 0.52, dampingFraction: 0.88)` (or instant jump if `effectiveReduceAnimation`).
  - Also renders `InstrumentalInterludeView` inline before line `0` or right after `interlude.anchorAfterLineIndex` when active.

#### Floating Bottom Glass Dock (Portrait & Compact Landscape Modes)
- Floating translucent rounded rectangle (`RoundedRectangle(cornerRadius: 24, style: .continuous)` with adaptive frosted material/fill + hairline border, matching `NowPlayingThemeStyle`), inset `16 pt` horizontally above the home indicator:
  - **Portrait mode (`!isLandscape`):**
    - **Slim Scrubber Row:** `ReChordThinSlider` (`idleHeight: 5`, `activeHeight: 9`, local `isScrubbing` + `scrubValue` state so dragging doesn't fight `TimelineView` and seeks cleanly on release) + elapsed & duration timestamps using `.font(.caption2.monospacedDigit().weight(.medium))` and `.contentTransition(.numericText())`.
    - **Transport Row:** Lyrics active indicator/close button on far left, centered `SkipConveyorButton` (Prev) + circular Play/Pause button (`PlayPauseMorphButton` inside a high-contrast circle), `SkipConveyorButton` (Next), and `Queue` (`list.bullet`) button on far right.
  - **Compact Landscape mode (`isLandscape` — builder call):** Because `NowPlayingView.landscapePlayerLayout` already shows artwork + `NowPlayingBottomActionRow` (`Lyrics`, `AirPlay`, `Queue`) in the left column and iPhone landscape has limited vertical height (~360 pt), render a slim single-row glass bar containing the compact scrubber + timestamps + mini Prev / Play-Pause / Next controls (omitting duplicate `Lyrics`/`Queue` buttons) so 3–4 lyric lines remain comfortably visible.

---

## 6. Verification & Offline Test Plan

Add offline unit tests to `Tests/ReChordTests/LyricsEngineTests.swift`:
1. **`testPlayheadClockInterpolatesPausedSeekAndDriftClamp`:** Verifies smooth forward extrapolation while playing, freeze on pause, `0.6 s` stall clamp, and immediate re-anchor on seek discontinuities (`> 0.35 s`).
2. **`testOverlappingActiveLinesAndPreScrollLookahead`:** Verifies simultaneous highlighting of overlapping TTML `x-bg` / duet lines alongside the lead line, and verifies `focalLineIndex` advances `~0.18 s` early.
3. **`testWordSweepProgressAndDurationScaledBloomAndLift`:** Verifies `0...1` wipe progression, fast syllable (`0.15 s`) stays calm/low-lift (e.g. `world.execute(me);` rapid tempo), and sustained syllable (`1.2 s`) hits peak bell-curve lift and glow at midpoint `0.5` then settles back to `0` at completion.
4. **`testInstrumentalInterludeDetectionAndThreeDotProgress`:** Verifies intro gaps (`>= 4.0 s`), mid-song interludes (`>= 4.0 s`), rejection of short breaths (`< 4.0 s`), and `0...1` 3-dot fill progression.
5. **`testLineVisualStateBlurCascadeAndDragToUnblur`:** Verifies graduated distance blur for `.motion`, instant blur clearing (`0`) when `isManualScrolling == true`, `0` blur when `reduceBlur == true`, and monotonic staggered cascade delays below focal line.
6. **`testWordClusterGroupingKeepsMultiSyllableWordsTogetherAndWrapsCJK`:** Verifies Latin `["shi", "nin' ", "bright"]` groups into `[["shi", "nin' "], ["bright"]]` (no mid-word split) while CJK/YRC `["夢", "な", "ら", "ば", "。"]` splits cleanly between characters with closing punctuation attached (`["夢"]`, `["な"]`, `["ら"]`, `["ば", "。"]`).
7. **`testLRCEmptyTimestampCapsEndTimeForMidSongInterludes`:** Verifies `[00:20.00]` empty line in LRC sets the preceding line's `endTime` to `20.0` so a `>= 4.0 s` gap triggers mid-song interlude dots cleanly without faking end times on normal LRC lines.
8. **`testLyricsMatchValidatorHandlesPunctuatedTitlesLikeWorldExecuteMe`:** Verifies `world.execute(me);` by `Mili` matches reliably against provider titles with/without trailing punctuation.

All tests run 100% offline via GitHub Actions `ReChord Check` (`macos-latest`).

---

## 7. Left to the Builder
- Exact glass opacity/blur material tuning between Dark, AMOLED, and Light modes so contrast passes WCAG AA over bright album art (e.g. yellow/gold artwork like *Doo-Wops & Hooligans*).
- Exact font size adjustments for compact iPhone SE vs. iPad split-view/landscape widths (keeping lead text comfortably readable without excessive 4–5 line wraps).
- Choosing the cleanest way to avoid nested `ScrollView` / `DragGesture` touch conflicts on iOS 17 (`simultaneousGesture(DragGesture(...))` vs. `onScrollGeometryChange` / `ScrollPhase` fallback since deployment target is iOS 17.0, where `onScrollPhaseChange` is iOS 18+ only — must remain strictly iOS 17-compatible!).
