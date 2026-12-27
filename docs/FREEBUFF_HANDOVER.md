# ReChord-iOS — Freebuff Handover Guide

## 1. Project in 5 Lines
1. **ReChord-iOS** is a native SwiftUI iOS 17+ / iPadOS 17+ music player (local lossless/FLAC + Spotify library + YouTube Music playback backend), licensed under **GNU GPL-3.0**.
2. Zero third-party Swift dependencies (100% Apple SDK only); project files are generated via XcodeGen (`project.yml`).
3. Development happens on **Windows 11 with NO local macOS or Xcode**.
4. **GitHub Actions (`macos-latest`)** is the ONLY compiler, unit-test runner (`ReChord Check`), and `.ipa` builder (`ReChord Preview IPA`).
5. This repository is **PUBLIC** (`IshiokaNagato-AQ/ReChord-iOS`). **NEVER commit tokens, cookies, API keys, passwords, or secrets.**

---

## 2. Branches and Remotes
- **`develop`** — Protected backend baseline (`f9d5840`). Do **NOT** commit to it.
- **`ui-parity`** — UI-only port branch, owned by Antigravity. Do **NOT** commit to it unless the owner explicitly tells you to take over UI work.
- **`backend-fixes`** — **Your active branch**, cut from `develop`. Do ALL backend work here.
- **Push remote:** Always push to **`ishioka`** (`https://github.com/IshiokaNagato-AQ/ReChord-iOS`). **NEVER** push to `origin` (`Sea8611/ReChord-iOS`).
- **Hard rules:**
  - Never force-push (`git push --force` is forbidden).
  - Never merge into `develop`, `ui-parity`, or the default branch (`m0-bootstrap`) without the owner's explicit say-so.
  - Git identity (`user.name` / `user.email`) is already configured; never change `git config`.
  - If `git push` prompts for sign-in or fails with an auth error, **STOP immediately** and ask the owner.

---

## 3. Merge Plan & Expected Conflict Files
- Periodically, the owner will merge `backend-fixes` (or `develop`) **into** `ui-parity`.
- Because `ui-parity` is UI-only and `backend-fixes` is backend-only, most files will merge cleanly.
- **Files changed on `ui-parity` where merge conflicts are expected if backend work touches them:**
  1. `Sources/Audio/PlaybackQueue.swift` — `ui-parity` added `previousTracks`, `moveUpNext`, `insert`, and `replaceUpNext`. Backend B1 (Queue Clear/Shuffle) will also touch this file.
  2. `.github/workflows/check.yml` and `.github/workflows/preview-ipa.yml` — both branches add their own branch name to `on.push.branches`. Keep BOTH `ui-parity` and `backend-fixes` when resolving.
  3. `Sources/UI/QueueStateStore.swift` — exists on `ui-parity` (stores `autoplayEnabled`, `autoplayMode`, `likedTrackKeys` in `UserDefaults` under keys `rechord.queue.autoplayEnabled` and `rechord.queue.autoplayMode`). For Phase B5, read those exact `UserDefaults` keys from backend code instead of editing UI files on `backend-fixes`.
  4. `Sources/UI/ContentView.swift`, `Sources/UI/NowPlayingView.swift`, `Sources/UI/QueueView.swift`, `Sources/UI/LibraryView.swift` — heavily modified on `ui-parity`. Avoid editing `Sources/UI/*` on `backend-fixes` unless a task explicitly requires it (e.g., B6 URL scheme / B7 off-main-thread artwork loading).

---

## 4. Backend File Map
- `Sources/Audio/PlaybackController.swift` — Dual audio engine (`AVAudioEngine` local gapless + `AVPlayer` online YouTube Music streams), transport, progress timer, Lock Screen controls, radio queue fill.
- `Sources/Audio/OnlineStreamResourceLoader.swift` — `AVAssetResourceLoaderDelegate` URLSession proxy with bounded Range requests and custom headers for `googlevideo.com`.
- `Sources/Audio/GaplessPCMDecoder.swift` — CoreAudio local file decoder (`FLAC`/`MP3`/`M4A-ALAC`/`WAV`/`AIFF`) with sample-accurate gapless delay/padding trimming.
- `Sources/Audio/PlaybackQueue.swift` — Pure value-type queue state (`originalTracks`, `activeTracks`, `currentIndex`, `isShuffled`, `repeatMode`, next/prev index math).
- `Sources/Online/YouTubeMusicClient.swift` — InnerTube search, home shelves, radio Up Next (`fetchUpNextRadio`), `VISIONOS` 0.1 stream resolution, `visitorData` cache, >1 MB range probe.
- `Sources/Online/YouTubeAuth.swift` — Optional YouTube account cookie store (`SAPISID1P`/`3P`, `LOGIN_INFO`) and login WebView for age-restricted tracks.
- `Sources/Online/YouTubeWebStreamResolver.swift` — Hidden `WKWebView` fallback stream decipherer for age-restricted/signature-gated YouTube tracks.
- `Sources/Online/SpotifyWebAuth.swift` — Spotify web-session auth (`sp_dc` Keychain storage, coalesced token harvest, `spclient` & Pathfinder API requests, 429 fallback).
- `Sources/Online/SpotifyWebLoginView.swift` — In-app `WKWebView` Spotify sign-in capturing `sp_dc` cookie with `allowWithoutAppLink` and iOS Mobile Safari UA.
- `Sources/Online/SpotifyOAuth.swift` — Spotify account state (`SpotifyAccountStore`) and OAuth/session glue.
- `Sources/Online/SpotifyTrackMatcher.swift` — Matches Spotify tracks to YouTube Music search results (title/artist/duration scoring).
- `Sources/Online/SpotifyMatchCache.swift` — Persisted cache mapping Spotify track IDs to matched YouTube Music `videoId`s.
- `Sources/Online/SpotifyQueueCoordinator.swift` — Background lookahead (`lookahead = 2`) resolving upcoming Spotify tracks into playable YouTube Music queue items.
- `Sources/Lyrics/` — `LyricsModels.swift`, `LRCParser.swift`, `LyricsCache.swift`, `LyricsProviders.swift` (BetterLyrics, LRCLIB, NetEase, YouTube Music), `LyricsService.swift`.
- `Sources/Online/AppLog.swift` — Persistent rotating `Caches/ReChord/diagnostics.log` (~1 MB, 2000-entry cap) with automatic token/cookie/email/query-URL redaction.
- `backend/` — Lightweight Node.js companion server and its tests (run in `ReChord Check`).
- `Tests/ReChordTests/` — Offline XCTest unit tests (mocks/fixtures only, zero live network calls).
- `Tests/ReChordUITests/` — iOS Simulator XCUITest smoke suite (`ReChordSmokeUITests.swift`).

---

## 5. Hard-Won Facts (DO NOT BREAK)
1. **YouTube Streaming Chain:** Keep `VISIONOS 0.1` + cached `visitorData` + the >1 MB probe (`bytes=1100000-1104095`). `IOS 20.11.6` without a PO token hard-caps at `1,048,576` bytes and returns HTTP `403` around `0:10`.
2. **Dead InnerTube Clients:** Do **NOT** re-add `IOS 19.29.1` or `19.22.3` clients — YouTube returns HTTP `400`.
3. **Proxy Requirement:** `AVPlayer` **must** go through `OnlineStreamResourceLoader` (URLSession proxy with bounded Range chunks: `1 MB` default, `512 KB` for `ANDROID_VR` and `TVHTML5_SIMPLY`); CoreMedia strips custom `User-Agent` headers otherwise (HTTP `403`).
4. **Stream URL Expiry:** `googlevideo.com` URLs are IP-bound and expire after ~6 hours (so switching Wi-Fi ↔ cellular causes a mid-song `403`).
5. **Spotify Web APIs:** Spotify REST `/v1` endpoints return HTTP `404` for web-session tokens; the app **must** use `spclient` and Pathfinder GraphQL endpoints instead.
6. **Spotify Login WebView:** Must keep `allowWithoutAppLink` (`WKNavigationActionPolicy(rawValue: allow + 2)`) and the iOS Mobile Safari user agent. **Status verified in current build:** BOTH `webView.customUserAgent = SpotifyWebSupport.mobileSafariUserAgent` and `allowWithoutAppLink` ARE present in `Sources/Online/SpotifyWebLoginView.swift` (Phase B0 confirms subframe handling and WebKit error 102 ignoring).
7. **Privacy & Offline Tests:** Never log tokens, cookies (`sp_dc`, `SAPISID`, `LOGIN_INFO`), emails, or query-bearing URLs (log scheme + host only via `AppLog`). Every unit test in `Tests/ReChordTests/` must run 100% offline using mocks/fixtures.

---

## 6. How to Work
1. **One task per commit** on `backend-fixes` (follow `docs/BACKEND_PHASE_PLAN.md` in exact order B0 → B7).
2. **Commit message format:** Conventional Commits (`fix(audio): ...`, `feat(youtube): ...`, `docs: ...`). Exact commit messages are listed in `docs/BACKEND_PHASE_PLAN.md`.
3. **Push & CI:**
   - Push with `git push ishioka backend-fixes`.
   - Report the commit hash and GitHub Actions link (`https://github.com/IshiokaNagato-AQ/ReChord-iOS/actions`) to the owner.
   - Wait for **ReChord Check** to turn green. If a GitHub `macos-latest` runner times out waiting to acquire a runner (15 min timeout with no build output), re-run the workflow. Never leave CI red.
4. **Unit tests:** Add offline XCTests under `Tests/ReChordTests/` for every new behavior or bug fix. Tests run only in GitHub Actions (`ReChord Check`), never locally on Windows.
5. **Device diagnostics:** On the iPhone, logs live at **Settings → Diagnostics Log** (with category filter and **Share** button).

---

## 7. Real-Device Test Tracking (iPhone Owner Checklist)

| # | Area / Phase | Real-Device Check on iPhone | Status |
| :-: | :--- | :--- | :---: |
| 1 | Baseline | Home opens on Spotify after login; all Spotify shelves load. | [ ] |
| 2 | Baseline | Tap a Liked Song: right version plays, next track starts automatically. | [ ] |
| 3 | Baseline | Expanded Lyrics: loads, scrolls, tap-to-seek (English, Tagalog, Japanese/Korean). | [ ] |
| 4 | Baseline | Explore, Radio, Search load; nothing hidden behind tab bar or mini-player. | [ ] |
| 5 | Baseline / B0 | Spotify login from scratch (Google and email) stays inside the app (no bounce to Spotify app). | [ ] |
| 6 | Baseline | Settings → Diagnostics Log → Share exports a clean redacted log. | [ ] |
| 7 | B1 | Local track plays to EOF, then tapping Play replays cleanly from `0:00` (no deadlock). | [ ] |
| 8 | B1 | Rapidly skipping online tracks causes no crash (`OnlineStreamResourceLoader.invalidate` race fixed). | [ ] |
| 9 | B1 | Clearing Queue / toggling Shuffle keeps active track and upcoming list consistent. | [ ] |
| 9b | B1.5 | Let an online song and a local song play naturally to the very end (both screen awake and screen locked): next queued track starts automatically without tapping Next. | [ ] |
| 10 | B2 | Turn Wi-Fi off mid-song (switch to cellular): playback continues without stopping; `YT-Stream` re-resolve logged. | [ ] |
| 11 | B3 | Bot-check response from YouTube auto-refreshes `visitorData` and plays without manual retry. | [ ] |
| 12 | B4 | Tap a Spotify fan-remix / obscure track with no YT Music song match: plays matching YouTube video with correct duration. | [ ] |
| 13 | B5 | Toggle AutoPlay off in Queue: playback stops at end of queue. Switch `Familiar` ↔ `Discovery`: radio recommendations reflect selection. | [ ] |
| 14 | B6 | Preview app (`rechord-preview://`) and production app (`rechord://`) OAuth callbacks do not collide on the same iPhone. | [ ] |
| 15 | B7 | Scrolling a large local library and starting local playback stays 60 fps with zero UI stutter. | [ ] |

---

## 8. STARTER PROMPT FOR FREEBUFF
Copy-paste this verbatim to start a Freebuff session:

```text
Read docs/FREEBUFF_HANDOVER.md and docs/BACKEND_PHASE_PLAN.md fully.
Run `git status` and `git log -5`. Confirm you are on branch `backend-fixes`.
Summarize in 10 lines: the branch rules, the do-not-break list, and the first task.
Do NOT write code until I reply 'confirmed'. Then do ONE task, push, report the commit hash, and wait for 'next'.
```
