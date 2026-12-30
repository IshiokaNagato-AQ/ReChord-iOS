# Cinematic Lyrics Motion & Modernized Expanded Lyrics Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Upgrade ReChord-iOS’s `ExpandedLyricsView` to a 60–120 Hz ProMotion cinematic lyrics experience with feathered syllable wipes, staggered spring wave scroll, simultaneous overlapping vocals, breathing 3-dot instrumental interludes, instant drag-to-unblur, and a modernized portrait/landscape glass header + scrubber dock.

**Architecture:** All timing interpolation, overlapping-line precedence, duration-weighted syllable bloom/lift, interlude detection, CJK/Latin word clustering, and line blur/cascade math live in a pure, `Sendable`, zero-UI module (`Sources/Lyrics/LyricsMotionEngine.swift`) backed by offline XCTests. A dedicated SwiftUI wrapping layout (`Sources/UI/LyricsWordFlowLayout.swift`) renders feathered gradient token wipes and 3-dot interludes with zero layout reflow, and `ExpandedLyricsView.swift` + `NowPlayingView.swift` wire it up via a paused-when-idle `TimelineView` without modifying `PlaybackController.swift`.

**Tech Stack:** Swift 5.0, SwiftUI (iOS 17.0+ / iPadOS 17.0+), XCTest, XcodeGen (`project.yml`), zero third-party dependencies, GNU GPL-3.0.

**Spec:** [docs/superpowers/specs/2026-12-30-cinematic-lyrics-motion-design.md](../specs/2026-12-30-cinematic-lyrics-motion-design.md)

## Global Constraints

- Deployment target is strictly **iOS 17.0+ / iPadOS 17.0+** (`project.yml`) — do NOT use iOS 18-only APIs (`onScrollPhaseChange`, `onScrollGeometryChange`, `MeshGradient`, etc.).
- **Zero third-party dependencies**; include GNU GPL-3.0 header comments on every new `.swift` file.
- Work ONLY on branch `feat/cache-and-download-implementation`, push ONLY to remote `ishioka`, never touch protected `develop` (`f9d5840`), and never commit secrets, local `.ipa` files, or `HANDOVER_*.md`.
- **Do NOT modify `PlaybackController.swift`** audio playback, caching, or 0.25 s progress timer cadence.
- **Do NOT modify network lyrics providers** or persisted cache JSON schemas (`rechord-lyrics-cache-v4.json` must remain 100% backward compatible).
- Preserve `LyricsDocument.activeLineIndex(at:userOffsetSeconds:)` and `activeWordIndex(in:at:userOffsetSeconds:)` signatures and behavior so `NowPlayingLyricStripModel` and all 242 existing XCTests stay unbroken.
- Respect `@Environment(\.rechordReduceAnimation)`, `@Environment(\.rechordReduceBlur)`, and `@Environment(\.accessibilityReduceMotion)` everywhere.
- Windows 11 host has no local Xcode/Swift toolchain: Swift compilation & XCTests run on GitHub Actions `ReChord Check` (`macos-latest`); cancel any auto-triggered `ReChord Preview IPA` push run so only one macOS runner runs at a time.

## Review Focus

1. **Zero- or inverted-duration word timings (`endTime <= startTime`)** in malformed TTML/YRC must clamp duration to `>= 0.05 s` and never yield `NaN` or out-of-range gradient progress (`0...1`). *(Pinned in Task 1)*
2. **Backward seeks, track switches, and `durationSeconds == 0`** in `LyricsPlayheadClock` must snap immediately without clamping playhead to `0` when duration is unknown (`<= 0`) and without forward-drifting past `0.6 s` during audio stalls. *(Pinned in Task 1)*
3. **Leading or consecutive empty timestamp markers in LRC (`[00:05.00]\n[00:10.00]\n[00:12.00]Hello`)** must never crash, shift line IDs, or overwrite an earlier end-time cap on a preceding line. *(Pinned in Task 1)*
4. **Overlapping duet or `x-bg` lines with `endTime == nil` or trailing overlap into the next lead line** must not trap `activeLineIndices` or `focalLineIndex` on a finished line; the newest active lead line always takes focal precedence. *(Pinned in Task 1)*
5. **Mixed Latin + CJK + punctuation + empty tokens** in `LyricsWordCluster.group(_:)` (e.g. `world.execute(me);` followed by Japanese kana/kanji and closing punctuation) must keep Latin syllables grouped, break between CJK tokens, keep closing punctuation attached, and safely skip empty tokens. *(Pinned in Task 1)*

---

### Task 1: Pure Lyrics Motion Engine, Overlapping Active Lines & LRC End Markers

**Files:**
- Create: `Sources/Lyrics/LyricsMotionEngine.swift`
- Modify: `Sources/Lyrics/LyricsModels.swift` (extend `LyricsDocument` with overlapping active lines & pre-scroll focal index)
- Modify: `Sources/Lyrics/LRCParser.swift` (preserve explicit empty-timestamp LRC end-time caps without breaking existing LRC parsing)
- Test: `Tests/ReChordTests/LyricsEngineTests.swift`

**Interfaces:**
- Consumes: `LyricsDocument`, `LyricsLine`, `LyricsWord`, `LyricsSyncMode`, `LyricsAnimationStyle`, `LyricsMatchValidator` from `Sources/Lyrics/LyricsModels.swift`; `LRCParser.parseLRC` / `LRCParser.parseTTML` from `Sources/Lyrics/LRCParser.swift`.
- Produces:
  - `LyricsDocument.activeLineIndices(at playbackTime: Double, userOffsetSeconds: Double = 0) -> Set<Int>`
  - `LyricsDocument.focalLineIndex(at playbackTime: Double, userOffsetSeconds: Double = 0, lookaheadSeconds: Double = 0.18) -> Int?`
  - `public struct LyricsPlayheadClock: Equatable, Sendable`
    - `public init(anchorPlaybackTime: Double = 0, anchorDate: Date = Date(), isPlaying: Bool = false, durationSeconds: Double = 0)`
    - `public static let maxForwardExtrapolationSeconds: Double = 0.6`
    - `public static let seekSnapThresholdSeconds: Double = 0.35`
    - `public func interpolatedTime(at now: Date) -> Double`
    - `public func synced(playbackTime: Double, isPlaying: Bool, durationSeconds: Double, now: Date) -> LyricsPlayheadClock`
  - `public struct LyricsWordVisualState: Equatable, Sendable` (`progress: Double`, `liftPoints: CGFloat`, `glowIntensity: Double`, `isActive: Bool`)
  - `public struct LyricsInterludeState: Equatable, Sendable` (`anchorAfterLineIndex: Int?`, `progress: Double`, `dotActivations: [Double]`)
  - `public struct LyricsLineVisualState: Equatable, Sendable` (`opacity: Double`, `scale: CGFloat`, `blurRadius: CGFloat`, `cascadeDelaySeconds: Double`, `waveOffsetPoints: CGFloat`, `baseFontSize: CGFloat`)
  - `public struct LyricsWordCluster: Identifiable, Equatable, Sendable` (`id: Int`, `words: [LyricsWord]`, `hasTrailingSpace: Bool`)
  - `public enum LyricsMotionEngine`
    - `public static let defaultPreScrollLookaheadSeconds: Double = 0.18`
    - `public static let defaultMinimumInterludeGapSeconds: Double = 4.0`
    - `public static func wordVisualState(for word: LyricsWord, at effectiveTime: Double, reduceAnimation: Bool = false) -> LyricsWordVisualState`
    - `public static func interludeState(in document: LyricsDocument, at playbackTime: Double, userOffsetSeconds: Double = 0, minimumGapSeconds: Double = defaultMinimumInterludeGapSeconds) -> LyricsInterludeState?`
    - `public static func lineVisualState(style: LyricsAnimationStyle, lineIndex: Int, focalIndex: Int?, isActive: Bool, isBackground: Bool, isManualScrolling: Bool, isSynced: Bool, reduceAnimation: Bool, reduceBlur: Bool) -> LyricsLineVisualState`
    - `public static func groupWordClusters(_ words: [LyricsWord]) -> [LyricsWordCluster]`

- [ ] **Step 1: Add failing offline XCTests to `Tests/ReChordTests/LyricsEngineTests.swift`**

Add the following 8 test methods at the end of `LyricsEngineTests` (covering all spec requirements + all 5 Review Focus failure modes):
- `testPlayheadClockInterpolatesPausedSeekAndDriftClamp`:
  - Starting at `(anchorPlaybackTime: 10.0, isPlaying: true, durationSeconds: 200.0)` at `t0`, `interpolatedTime(at: t0 + 0.2)` equals `10.2` (±0.001); at `t0 + 2.0` clamps to `10.6` (`maxForwardExtrapolationSeconds`).
  - When `isPlaying == false`, `interpolatedTime(at: t0 + 1.0)` stays `10.0`.
  - When `durationSeconds == 0`, forward interpolation still runs (`10.2`, never clamped to `0`).
  - `synced(playbackTime: 5.0, ...)` (backward jump `> 0.35s`) snaps immediately to `5.0`; `synced(playbackTime: 180.0, ...)` snaps to `180.0`.
- `testOverlappingActiveLinesAndPreScrollLookahead`:
  - Lead line `0` (`7.5–11.0`, `!isBackground`) + nested backing line `1` (`8.5–11.0`, `isBackground: true`) + lead line `2` (`11.2–14.0`, `!isBackground`) + duet line `3` (`12.0–14.0`, `!isBackground`, `isOppositeAligned: true`):
  - At `t = 9.0`: `activeLineIndices == [0, 1]` and `focalLineIndex(at: 9.0) == 0` (lead keeps scroll focus over mid-phrase `x-bg`).
  - At `t = 11.05` (with `0.18s` lookahead → `11.23`): `focalLineIndex(at: 11.05) == 2` (pre-scrolls before line 2 starts).
  - At `t = 12.5`: `activeLineIndices == [2, 3]` and `focalLineIndex(at: 12.5) == 3` (newest active lead takes focus).
  - Standalone intro `isBackground` line (`1.0–4.0`) before lead (`5.0–8.0`): at `t = 2.0`, `activeLineIndices == [0]` and `focalLineIndex(at: 2.0) == 0`.
  - Line with `endTime == nil` followed by line `1` starting at `5.0`: at `t = 5.5`, line `0` is NOT stuck in `activeLineIndices` (`activeLineIndices == [1]`).
- `testWordSweepProgressAndDurationScaledBloomAndLift`:
  - Fast syllable (`10.0–10.15`, `0.15s`): at `10.075` → `progress ≈ 0.5`, `isActive == true`, `liftPoints <= 0.7`, `glowIntensity <= 0.25`.
  - Sustained syllable (`10.0–11.2`, `1.2s`): at `10.6` → `progress ≈ 0.5`, `liftPoints >= 2.2`, `glowIntensity >= 0.65`; at `11.3` → `progress == 1.0`, `liftPoints == 0`, `glowIntensity == 0`, `isActive == false`.
  - Malformed zero/inverted duration (`startTime: 5.0, endTime: 5.0` and `endTime < startTime`): never produces `NaN`, progress stays in `0...1`.
  - With `reduceAnimation: true`: `liftPoints == 0` and `glowIntensity == 0`.
- `testInstrumentalInterludeDetectionAndThreeDotProgress`:
  - Intro gap (`line 0` starts at `6.0`): at `t = 3.0`, returns `anchorAfterLineIndex == nil`, `progress` near `0.5`, `dotActivations.count == 3` with `dotActivations[0] > dotActivations[2]`; at `t = 5.9` (within `0.25s` of vocal entry), returns `nil`.
  - Mid-song gap (`line 0` ends `10.0`, `line 1` starts `16.0`): at `t = 13.0`, returns `anchorAfterLineIndex == 0`, `progress` near `0.5`.
  - Short gap (`line 0` ends `10.0`, `line 1` starts `12.5`): returns `nil`.
  - Standard LRC without empty end markers (`line 0.endTime == line 1.startTime`): mid-song returns `nil`, intro (`line 0.startTime == 8.0`) still returns non-nil at `t = 4.0`.
- `testLineVisualStateBlurCascadeAndDragToUnblur`:
  - `.motion`, `focalIndex = 2`, `lineIndex = 5` (`distance = 3`), idle: `blurRadius ≈ 3.45`, `cascadeDelaySeconds ≈ 0.084`, `waveOffsetPoints > 0`.
  - Same inputs with `isManualScrolling = true`: `blurRadius == 0`, `cascadeDelaySeconds == 0`, `opacity >= 0.55`.
  - Same inputs with `reduceBlur = true`: `blurRadius == 0`.
  - Active lead vs active `isBackground`: lead `baseFontSize == 30`, `opacity == 1.0`; `isBackground` `baseFontSize == 21`, `opacity == 0.82` (both duet leads stay `30`).
- `testWordClusterGroupingKeepsMultiSyllableWordsTogetherAndWrapsCJK`:
  - Latin syllables `["shi", "nin' ", "bright"]` → 2 clusters: `["shi", "nin' "]` (`hasTrailingSpace == true`) and `["bright"]`.
  - CJK/YRC `["夢", "な", "ら", "ば", "。"]` → 4 clusters: `["夢"]`, `["な"]`, `["ら"]`, `["ば", "。"]`.
  - Mixed `["world.", "exe", "cute", "(me); ", "", "夢", "。"]` → skips empty token, keeps `world.execute(me); ` together, separates `["夢", "。"]`.
- `testLRCEmptyTimestampCapsEndTimeForMidSongInterludes`:
  - LRC containing leading blanks + lyric + two blank timestamps + next lyric:
    `"[00:02.00]\n[00:05.00]First line\n[00:09.00]\n[00:11.00]\n[00:16.00]Second line"`
  - Parses exactly 2 lines (`id: 0` `startTime: 5.0, endTime: 9.0`; `id: 1` `startTime: 16.0`), and `interludeState` triggers at `t = 12.5` (`anchorAfterLineIndex == 0`).
- `testLyricsMatchValidatorHandlesPunctuatedTitlesLikeWorldExecuteMe`:
  - Query `LyricsQuery(title: "world.execute(me);", artist: "Mili", durationSeconds: 211)` matches candidates `"world.execute(me);"` / `"Mili"`, `"world.execute (me)"` / `"Project Mili"`, and `"world execute me"` / `"Mili"` within `±3s`, and rejects wrong duration (`250s`).

- [ ] **Step 2: Implement `LRCParser.parseLRC` empty-timestamp end-time cap in `Sources/Lyrics/LRCParser.swift`**

In `parseLRC(_:provider:)`, collect timestamps from empty-body timestamp lines (`bodyRaw.isEmpty`) into an `emptyEndTimestamps: [Double]` array instead of discarding them. After sorting `parsedEntries` by `start`, for each line `idx`, if there is an empty-body timestamp strictly between `entry.start` and `nextStart` (or `> entry.start` for the final line), pick the **earliest** such timestamp `cap` and clamp `lineEnd` (and the last enhanced word's `endTime` if it stretched past `cap`) to `cap`. Ignore any empty timestamps before the first lyric line.

- [ ] **Step 3: Add `activeLineIndices` and `focalLineIndex` to `LyricsDocument` in `Sources/Lyrics/LyricsModels.swift`**

Add:
- `public func activeLineIndices(at playbackTime: Double, userOffsetSeconds: Double = 0) -> Set<Int>`
- `public func focalLineIndex(at playbackTime: Double, userOffsetSeconds: Double = 0, lookaheadSeconds: Double = 0.18) -> Int?`

Rules:
- Resolve each line `i`’s effective end boundary `resolvedEnd(i)` as `line.endTime ?? line.words.last?.endTime ?? nextLineStartWithSameRole(after: i)`. (If `endTime == nil` and there is a subsequent line, never let line `i` stay open past the next line’s `startTime`.)
- Collect all indices `i` with `start <= effective && effective < resolvedEnd(i)`.
- If non-empty, return that set. If empty (e.g. a brief pause between lines or after the final line), fall back to `activeLineIndex(at: playbackTime, userOffsetSeconds: userOffsetSeconds)` (unless an active `LyricsInterludeState` gap exists—keep `activeLineIndices` returning the single fallback index so line-synced scrolling remains consistent, while `ExpandedLyricsView` dims lines during active interludes if desired or lets the interlude dots show cleanly).
- `focalLineIndex` evaluates `activeLineIndices` at `playbackTime + lookaheadSeconds`, preferring the highest index where `!lines[i].isBackground`, else falling back to the highest active index (supporting standalone `isBackground` intros), else `activeLineIndex(at: playbackTime + lookaheadSeconds, userOffsetSeconds: userOffsetSeconds)`.

- [ ] **Step 4: Create `Sources/Lyrics/LyricsMotionEngine.swift` with GPL-3.0 header**

Implement `LyricsPlayheadClock`, `LyricsWordVisualState`, `LyricsInterludeState`, `LyricsLineVisualState`, `LyricsWordCluster`, and `LyricsMotionEngine` with the exact constants and formulas from Spec Section 5.1 & 5.2:
- `sustainFactor = clamp((duration - 0.30) / 0.55, 0, 1)` where `duration = max(0.05, word.endTime - word.startTime)`.
- `bell = sin(.pi * progress)` when `0 < progress < 1`, else `0`.
- `liftPoints = reduceAnimation ? 0 : CGFloat(bell * (0.6 + sustainFactor * 2.0))`.
- `glowIntensity = reduceAnimation ? 0 : bell * (0.22 + sustainFactor * 0.53)`.
- `interludeState`: intro gap (`line0.start >= minimumGapSeconds`, `effective < line0.start - 0.25`) and mid-song gap (`explicitEnd < nextStart`, `nextStart - explicitEnd >= minimumGapSeconds`, `effective` in `(explicitEnd + 0.35)...(nextStart - 0.25)`). `dotActivations` maps `progress` linearly across 3 thirds `[0..1/3, 1/3..2/3, 2/3..1]`.
- `groupWordClusters`: skips empty tokens; keeps tokens together when neither boundary has whitespace AND neither adjacent edge scalar is CJK/Hiragana/Katakana/Hangul; attaches leading closing-punctuation tokens (`。`, `、`, `」`, `』`, `）`, `！`, `？`, `,`, `.`, `!`, `?`, `;`, `:`, `)`, `]`, `"`, `'`) to the preceding cluster.

- [ ] **Step 5: Verify no syntax/type mismatches locally & commit Task 1**

Run a quick PowerShell sanity check (`git diff --stat`, grep for GPL header, confirm no iOS 18-only APIs) and commit:
`git add Sources/Lyrics/LyricsMotionEngine.swift Sources/Lyrics/LyricsModels.swift Sources/Lyrics/LRCParser.swift Tests/ReChordTests/LyricsEngineTests.swift && git commit -m "feat(lyrics): add 120Hz playhead clock, overlapping vocal math, interludes & CJK word clustering"`

---

### Task 2: Zero-Reflow Wrapping Karaoke Layout & Breathing 3-Dot Interlude View

**Files:**
- Create: `Sources/UI/LyricsWordFlowLayout.swift`

**Interfaces:**
- Consumes: `LyricsLine`, `LyricsWord` (`LyricsModels.swift`); `LyricsWordCluster`, `LyricsWordVisualState`, `LyricsInterludeState`, `LyricsMotionEngine` (`LyricsMotionEngine.swift`).
- Produces:
  - `struct LyricsWordFlowLayout: Layout` (`init(alignment: HorizontalAlignment = .leading, lineSpacing: CGFloat = 6)`)
  - `struct KaraokeLineTextView: View` (`line: LyricsLine`, `isActiveLine: Bool`, `effectiveTime: Double`, `fontSize: CGFloat`, `primaryColor: Color`, `glowTint: Color`, `reduceAnimation: Bool`)
  - `struct KaraokeWordTokenView: View` (`word: LyricsWord`, `visualState: LyricsWordVisualState`, `isActiveLine: Bool`, `fontSize: CGFloat`, `weight: Font.Weight`, `primaryColor: Color`, `glowTint: Color`, `reduceAnimation: Bool`)
  - `struct InstrumentalInterludeView: View` (`interlude: LyricsInterludeState`, `alignment: HorizontalAlignment`, `tint: Color`, `reduceAnimation: Bool`)

- [ ] **Step 1: Create `Sources/UI/LyricsWordFlowLayout.swift` with GPL-3.0 header**

Implement:
1. `LyricsWordFlowLayout: Layout`:
   - `sizeThatFits(proposal:subviews:cache:)` and `placeSubviews(in:proposal:subviews:cache:)` packing subviews horizontally into rows up to `maxWidth = proposal.width ?? .infinity`.
   - Clamps any single subview wider than `maxWidth` to `ProposedViewSize(width: maxWidth, height: nil)` so long unspaced tokens never overflow horizontally.
   - Aligns each row to `.leading` (`bounds.minX`) or `.trailing` (`bounds.maxX - rowWidth`) based on `alignment`.
2. `KaraokeLineTextView`:
   - Calls `LyricsMotionEngine.groupWordClusters(line.words)`.
   - Renders each `LyricsWordCluster` as an `HStack(spacing: 0)` of `KaraokeWordTokenView` inside `LyricsWordFlowLayout(alignment: line.isOppositeAligned ? .trailing : .leading, lineSpacing: line.isBackground ? 4 : 6)`.
   - For trailing spaces on the *last* word in a cluster, keeps the natural space width (or strips only when trimming trailing edge of a trailing-aligned row so right-aligned lines stay flush right).
3. `KaraokeWordTokenView`:
   - Inactive line: single `Text(word.text)` in `primaryColor` (zero mask/shadow overhead).
   - Active line: base `Text(word.text).foregroundStyle(primaryColor.opacity(0.36))` overlaid with lit `Text(word.text).foregroundStyle(primaryColor)` masked by a horizontal `LinearGradient` feathered across `0.18` (`progress == 0` → fully unlit, `progress >= 1` → fully lit, `0 < progress < 1` → stops at `max(0, p * 1.18 - 0.18)` white → `min(1, p * 1.18)` clear).
   - Applies `.shadow(color: glowTint.opacity(visualState.glowIntensity * 0.55), radius: 8)` ONLY when `!reduceAnimation && visualState.glowIntensity > 0.02`.
   - Applies `.offset(y: reduceAnimation ? 0 : -visualState.liftPoints)` (strictly offset, never changing layout bounds).
4. `InstrumentalInterludeView`:
   - Three `8 pt` circles (`spacing: 10`) aligned `.leading` or `.trailing`, driven by `interlude.dotActivations` (`opacity: 0.25 + 0.75 * activation`, `scaleEffect: reduceAnimation ? 1.0 : 0.85 + 0.30 * activation`), subtle breathing animation, and `.accessibilityLabel("Instrumental interlude")`.

- [ ] **Step 2: Sanity-check file & commit Task 2**

Verify GPL-3.0 header, iOS 17-only APIs, and exact symbol match against Task 1, then commit:
`git add Sources/UI/LyricsWordFlowLayout.swift && git commit -m "feat(lyrics): add zero-reflow LyricsWordFlowLayout, feathered syllable wipe & interlude dots"`

---

### Task 3: Modernized `ExpandedLyricsView` & `NowPlayingView` Integration

**Files:**
- Modify: `Sources/UI/ExpandedLyricsView.swift`
- Modify: `Sources/UI/NowPlayingView.swift` (both portrait and landscape `ExpandedLyricsView` call sites)

**Interfaces:**
- Consumes: Task 1 (`LyricsPlayheadClock`, `LyricsMotionEngine`, `LyricsDocument.activeLineIndices`, `LyricsDocument.focalLineIndex`); Task 2 (`KaraokeLineTextView`, `InstrumentalInterludeView`); existing `ReChordMarqueeText`, `ReChordThinSlider`, `ArtworkView`, `NowPlayingThemeStyle`, `PlayPauseMorphButton`, `SkipConveyorButton`, `DownloadStore`, `LyricsService`, `LyricsRomanizer`.
- Produces: Updated `ExpandedLyricsView` initializer:
  ```swift
  init(
      track: Track,
      currentTimeSeconds: Double,
      durationSeconds: Double = 0,
      artworkImage: UIImage? = nil,
      remoteArtworkURL: URL? = nil,
      accentColor: Color,
      themeStyle: NowPlayingThemeStyle? = nil,
      isLandscape: Bool = false,
      lyricsService: LyricsService,
      onSeek: @escaping (Double) -> Void,
      onClose: @escaping () -> Void,
      onOpenQueue: @escaping () -> Void,
      isPlaying: Bool,
      onPrevious: @escaping () -> Void,
      onTogglePlayPause: @escaping () -> Void,
      onNext: @escaping () -> Void
  )
  ```

- [ ] **Step 1: Upgrade `ExpandedLyricsView.swift` with 60–120 Hz `TimelineView`, staggered wave scroll, drag-to-unblur, edge fade masks, compact top pill & floating glass scrubber dock**

Key implementation requirements from Spec Section 5.3:
- **Theme adaptation:** Resolve `effectiveTheme` from passed `themeStyle` (defaulting to a dark `NowPlayingThemeStyle` using `accentColor` when nil for standalone Previews). Ensure text, inactive opacity, glass fills, and borders adapt across Dark, True-Black AMOLED, and Light themes.
- **Playhead clock:** Maintain `@State private var playheadClock = LyricsPlayheadClock()`. Sync it in `.onAppear`, `.onChange(of: currentTimeSeconds)`, `.onChange(of: isPlaying)`, and `.onChange(of: track.id)` via `playheadClock.synced(...)`.
- **`TimelineView(.animation(paused: shouldPauseClock))`:** Pause whenever `!isPlaying || effectiveReduceAnimation || !(document.syncMode.isSynced) || isScrubbing`. Inside the timeline body, compute `liveTime = isScrubbing ? scrubValue : (shouldPauseClock ? currentTimeSeconds : playheadClock.interpolatedTime(at: context.date))`.
- **Focal scroll & staggered wave:**
  - Track `focalIndex = document.focalLineIndex(at: liveTime, userOffsetSeconds: lyricsService.currentOffsetSeconds)`.
  - Maintain `@State private var wavePulseActive = false` (briefly pulsed when `focalIndex` advances and `!isManualScrolling && !effectiveReduceAnimation`) or apply per-line `.animation(.spring(response: 0.46, dampingFraction: 0.84).delay(visual.cascadeDelaySeconds), value: focalIndex)` on visual state + wave offset so lower lines smoothly trail and catch up.
  - Scroll `proxy.scrollTo(targetId, anchor: UnitPoint(x: 0.5, y: 0.38))` with `.spring(response: 0.52, dampingFraction: 0.88)` (or instant if `effectiveReduceAnimation`).
- **Overlapping active lines & interludes:**
  - Compute `activeIndices = document.activeLineIndices(at: liveTime, userOffsetSeconds: lyricsService.currentOffsetSeconds)` and `interlude = LyricsMotionEngine.interludeState(in: document, at: liveTime, userOffsetSeconds: lyricsService.currentOffsetSeconds)`.
  - Render `InstrumentalInterludeView` before line `0` when `interlude?.anchorAfterLineIndex == nil` (intro) and directly below `line` when `interlude?.anchorAfterLineIndex == index`.
  - Render `KaraokeLineTextView` for word-synced lines and crisp `Text(line.text)` for line-synced/plain lines; keep romanization subtitle below when enabled and `"source: \(document.provider)"` footer (`lyrics_source_footer`).
- **Instant drag-to-unblur & `Resume Autoscroll` pill:**
  - `simultaneousGesture(DragGesture(minimumDistance: 12))` sets `isManualScrolling = true` (animating all blur radii immediately to `0` over `0.22s`), resets after `5s` of inactivity or on pill tap / tap-to-seek.
  - Centered translucent frosted glass pill `"Resume Autoscroll"` (`lyrics_resume_autoscroll`) above the bottom edge fade when `isManualScrolling && document.syncMode.isSynced`.
- **Top & bottom vertical alpha fade masks:**
  - Apply `.mask(LinearGradient(stops: [.clear @ 0.0, .black @ 0.05, .black @ 0.87, .clear @ 1.0], startPoint: .top, endPoint: .bottom))` to the lyrics `ScrollView` container so lyrics dissolve cleanly before intersecting the top pill or bottom dock.
- **Top compact glass pill & on-demand offset stepper bar:**
  - Rounded glass pill: collapse chevron (`chevron.down`, `"Close Lyrics"`), circular `34×34` `ArtworkView` when `!isLandscape`, `ReChordMarqueeText` title + single-line artist, tappable active offset chip (only when `abs(offset) >= 0.05`), and `•••` `Menu` (`lyrics_tools_menu`) holding Animation Style submenu (`Motion`, `Lift`, `Wave`, `Plain`), `Romanize Lyrics` (`lyrics_romanize_toggle`), and `Timing Offset…` (toggling `@State private var showingOffsetBar`).
  - When `showingOffsetBar && document.syncMode.isSynced`, show a slim inline floating glass stepper pill (`lyrics_offset_controls`) directly under the top pill with `-0.1s`, monospaced readout, `+0.1s`, `Reset`, and `Done`.
- **Floating bottom glass dock (Portrait & Compact Landscape):**
  - Local `@State private var isScrubbing = false` and `@State private var scrubValue: Double = 0`.
  - Effective duration: `max(durationSeconds, track.durationSeconds, 1)`.
  - Portrait (`!isLandscape`): floating frosted `RoundedRectangle(cornerRadius: 24, style: .continuous)` with `ReChordThinSlider(idleHeight: 5, activeHeight: 9)` (`lyrics_scrubber`), rolling numeric timestamps (`.contentTransition(.numericText())`), and transport row (`quote.bubble.fill` close on left, `SkipConveyorButton` Prev, circular Play/Pause `PlayPauseMorphButton`, `SkipConveyorButton` Next, `list.bullet` Queue on right).
  - Compact Landscape (`isLandscape`): slim single-row frosted bar with compact `ReChordThinSlider` + timestamps + mini Prev / Play-Pause / Next (no duplicate Lyrics/Queue buttons).
- Update `#Preview` blocks at the bottom of `ExpandedLyricsView.swift` to exercise the updated initializer.

- [ ] **Step 2: Wire updated props in `Sources/UI/NowPlayingView.swift`**

Update both `ExpandedLyricsView(...)` call sites in `NowPlayingView.swift`:
- `portraitOverlayHost`: pass `durationSeconds: max(playback.durationSeconds, track.durationSeconds)`, `artworkImage: heroArt.image`, `remoteArtworkURL: heroArt.remoteURL`, `themeStyle: style`, `isLandscape: false` (reusing `resolvedHeroArtwork(for: track)`).
- `landscapePlayerLayout`: pass `durationSeconds: max(playback.durationSeconds, track.durationSeconds)`, `artworkImage: nil`, `remoteArtworkURL: nil`, `themeStyle: style`, `isLandscape: true`.

- [ ] **Step 3: Sanity-check cross-file signatures & commit Task 3**

Verify all call sites of `ExpandedLyricsView` across `Sources/` and `Tests/` compile cleanly by checking signatures/argument labels, verify no iOS 18-only APIs slipped in, verify `PlaybackController.swift` is untouched (`git status`), and commit:
`git add Sources/UI/ExpandedLyricsView.swift Sources/UI/NowPlayingView.swift && git commit -m "feat(lyrics): upgrade ExpandedLyricsView with 120Hz karaoke motion, drag-to-unblur & glass scrubber dock"`

---

### Task 4: CI Verification (`ReChord Check` + Optional `iPayn't` Preview IPA)

**Files:**
- Modify: `docs/superpowers/specs/2026-12-30-cinematic-lyrics-motion-design.md` (mark Status: Implemented after CI passes)

- [ ] **Step 1: Run local Node backend tests & verify git cleanliness**

Run: `cd backend; node --test test/*.test.js` (expect 19/19 PASS) and `git status -sb` (confirm only tracked project files committed; no `HANDOVER_*.md`, `.ipa`, or secrets staged).

- [ ] **Step 2: Push `feat/cache-and-download-implementation` to `ishioka` and verify `ReChord Check` on GitHub Actions**

1. Push: `git push ishioka feat/cache-and-download-implementation`
2. Cancel any auto-triggered `ReChord Preview IPA` push workflow run immediately via `gh run cancel` so `ReChord Check` gets the macOS runner without contention.
3. Monitor `ReChord Check` (`gh run watch` / `gh run view`) with `NotificationTimeoutSeconds: 180` until complete.
4. Expected: **250/250 iOS XCTests PASSED** (242 existing + 8 new lyrics motion tests) and **19/19 backend tests PASSED**, 0 failures, 0 warnings introduced.

- [ ] **Step 3: Build unsigned `iPayn't` Preview IPA once `ReChord Check` is green**

Run: `gh workflow run preview-ipa.yml --ref feat/cache-and-download-implementation -f app_display_name="iPayn't"` and wait for completion with `NotificationTimeoutSeconds: 180`. Verify artifact name and `CFBundleDisplayName = iPayn't`, then report verified CI links and test counts to the user.
