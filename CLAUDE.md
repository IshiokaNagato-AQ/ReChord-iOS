# Project Context: ReChord iOS (`.ipa`) Port

## 1. Goal
Bring **ReChord**—an open-source Android audiophile music player—to **iOS / iPadOS** as an installable **`.ipa`** package built via **macOS GitHub Actions** (unsigned `.ipa` artifact suitable for sideloading via AltStore, SideStore, or Sideloadly, without requiring a local Mac).

---

## 2. Source Project Overview
- **Upstream Repository:** `https://github.com/dabestakoh/ReChord`
- **Latest Observed Release:** `v1.21.3` (Android APKs only: universal, `arm64-v8a`, `armeabi-v7a`, `x86_64`)
- **License:** GNU General Public License v3.0 (**GPL-3.0**)
  - Forked from **BitChord** (`kushagrasinghx/BitChord`, GPL-3.0).
  - Visual/feature inspirations credited to **Mochy Music** (Vinyl & Poster skins, GPL-3.0) and **Auris** (Audio Fidelity UI/scoring & startup optimizations, GPL-3.0).
  - *Compliance note:* Any derivative port using ReChord/BitChord code must remain under **GPL-3.0**, preserve upstream credits (`LICENSE`, `NOTICE`), and publish Corresponding Source.
- **Tech Stack (Upstream):**
  - Primarily **Kotlin** (~89%), **TypeScript** (~7.1%), **C++** (~2%), **Go** (~0.9%).
  - Existing modules: `app` (Android), `tv` (Android TV), `wearos`, `web`, `backend`, `rechord-api`, `native`, `shared`, `sharedUi`.
  - **Current iOS Support:** None (no Xcode project or iOS target in the repository).

### Key Upstream ReChord Features
- **Playback & Streaming:** YouTube Music streaming (including Premium Opus), audio-first music videos, gapless playback, AutoMix, Listen Together, Radio mixes, Familiar/Discovery Autoplay.
- **Audio Engine & DSP:** Bit-perfect Direct USB DAC (`libusb` on Android), 12-band manual EQ with preamp/limiter/presets, ReplayGain (Track/Album/Smart), Fade on play/pause/skip, Audio Fidelity scoring.
- **Now Playing Skins:**
  - **Default**
  - **Vinyl** (16 finishes, tonearm & record-drop animations, album-art-colored controls)
  - **Poster** (word-by-word interactive synced lyrics, rim visualizer)
- **Local Hi-Res Library:** Multi-folder indexing (FLAC, MP3, M4A/MP4, OGG/Opus, DSF, etc.), automatic `.cue` album splitting, `.m3u`/`.m3u8`/`.pls`/`.xspf`/`.wpl` playlists, tag editing, custom artwork replacement, SMB/WebDAV network shares.
- **Lyrics & Integrations:** Synced lyrics with romanization, per-song offset & Auto-Sync, lyrics share cards/videos, ListenBrainz scrobbling, Discord Rich Presence, Google Drive backup & Replay stats sync.

---

## 3. Technical Constraints & Platform Reality

### Why Direct `.apk` → `.ipa` Conversion Is Not Possible
- Android `.apk` packages contain DEX/ART bytecode, Android SDK bindings, Media3/ExoPlayer, and Android NDK C++ libraries (`libusb`).
- iOS requires native ARM64 binaries compiled against Apple's iOS SDK (`UIKit`/`SwiftUI`, `AVFoundation`, `CoreAudio`) and packaged as a signed (or unsigned-for-sideloading) `Payload/<App>.app` `.ipa` archive.

### Key iOS Platform Differences to Account For
| Feature | Android (ReChord) | iOS Equivalent / Limitation |
| --- | --- | --- |
| **USB DAC / Bit-Perfect Audio** | Custom C++ `libusb` Direct USB driver | iOS prohibits raw `libusb` access; **CoreAudio / `AVAudioSession`** natively supports external USB-C/Lightning DACs and sample-rate switching when configured properly. |
| **Audio Engine & 12-Band EQ** | Media3 / ExoPlayer + native DSP | `AVAudioEngine` + `AVAudioUnitEQ` (supports multi-band parametric EQ) / `AudioUnit` / FFmpeg or native FLAC/ALAC/Opus decoding. |
| **Local File Access** | Direct filesystem & SD/USB scanning | Sandboxed Files app / `UIDocumentPickerViewController` with security-scoped bookmarks (`App Group` / `Documents` folder) + optional SMB/WebDAV client. |
| **Background Audio & Controls** | Foreground Service + MediaSession | `UIBackgroundModes: audio`, `AVAudioSession` (`.playback`), `MPNowPlayingInfoCenter`, `MPRemoteCommandCenter`. |
| **Build Environment** | Linux/macOS/Windows via Gradle | **Requires macOS + Xcode** (handled via GitHub Actions `macos-latest` runner). |
| **Installation** | Direct APK sideload | Unsigned `.ipa` sideloaded with **AltStore**, **SideStore**, **Sideloadly**, or **TrollStore** (if supported on device). |

---

## 4. Candidate Implementation Approaches

### Option 1: Port `dabestakoh/ReChord` via Kotlin/Compose Multiplatform (KMP)
- **How:** Clone `dabestakoh/ReChord`, audit `shared/` and `sharedUi/` for KMP/iOS compatibility, add an `iosApp` Xcode target, and implement iOS `actual` bindings for audio playback, local storage, background audio, and settings.
- **Pros:** Maximum feature and UI parity with upstream ReChord; reuses existing business logic where Android-free.
- **Cons:** Heavy refactoring if `shared/` or `sharedUi/` depend tightly on Android APIs; requires cloning/accessing the GitHub repo first.

### Option 2: Standalone Native SwiftUI iOS App (ReChord-Inspired)
- **How:** Build a clean-room Swift/SwiftUI iOS project (generated with XcodeGen or SwiftPM + `.xcodeproj`) implementing core ReChord features (Local Hi-Res library, `AVAudioEngine` + 12-band EQ + ReplayGain, Default / Vinyl / Poster Now Playing skins, synced lyrics, optional YouTube Music / SMB support).
- **Pros:** Fast, native iOS performance and CoreAudio reliability, cleaner codebase, zero Android/Gradle friction.
- **Cons:** Requires re-implementing features from scratch rather than sharing upstream Kotlin code.

### Alternative (No `.ipa` Needed)
- **Web Player / PWA:** Upstream includes a `web/` player + `backend/`/`rechord-api/` that can be self-hosted and added to the iOS Home Screen via Safari.

---

## 5. Planned CI/CD Pipeline (`.ipa` Build via GitHub Actions)
Regardless of Option 1 or Option 2, the final `.ipa` build pipeline will run on GitHub Actions:
1. **Runner:** `macos-latest` with Xcode installed.
2. **Build Step:** `xcodebuild` targeting `generic/platform=iOS` with `CODE_SIGNING_ALLOWED=NO` (produces an unsigned `.app` bundle).
3. **Packaging Step:**
   ```bash
   mkdir -p Payload
   cp -R build/Build/Products/Release-iphoneos/ReChord.app Payload/
   zip -r ReChord-unsigned.ipa Payload
   ```
4. **Artifact Output:** Upload `ReChord-unsigned.ipa` as a GitHub Actions workflow artifact / GitHub Release asset for sideloading.

---

## 6. Current Status & Next Steps
- **Status:** Planning phase; repository not yet cloned in this environment (GitHub plugin not connected).
- **Open Decisions:**
  1. **Architecture choice:** Option 1 (KMP port of `dabestakoh/ReChord`) vs. Option 2 (standalone native SwiftUI iOS app).
  2. **MVP feature scope:** Local Hi-Res player only (FLAC/MP3/M4A + Vinyl/Poster skins + EQ + lyrics) vs. full YouTube Music streaming + integrations.
  3. **Sideloading target:** Standard iOS sideload (AltStore/SideStore/Sideloadly) vs. TrollStore, and minimum iOS version target (e.g., iOS 16+ or iOS 17+, preferred ios 27).
