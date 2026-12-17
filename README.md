# ReChord for iOS / iPadOS

An open-source native SwiftUI audiophile music player for iOS 17+ / iPadOS 17+, inspired by [ReChord](https://github.com/dabestakoh/ReChord) (forked from [BitChord](https://github.com/kushagrasinghx/BitChord)) and built for sideloading via **AltStore**, **SideStore**, or **Sideloadly** with a free Apple ID.

> **Current Status: v0.3.0-online (YouTube Music Streaming + Spotify Link Import + Local Gapless Player)**
> - **Discover & Online Streaming:** YouTube Music Home shelves, instant song search, Radio/Up Next autoplay, and public Spotify playlist/album/track link import (matched & streamed via YouTube Music).
> - **Local Hi-Res Library & Gapless Playback:** Files app folder/file import with persistent security-scoped bookmarks, FLAC/MP3/M4A-ALAC metadata & ReplayGain tag reading, gapless CoreAudio playback with MP3 LAME & AAC `iTunSMPB` encoder delay/padding trimming, background audio, and Lock Screen controls.
>
> *Upcoming: M3 (12-band EQ, preamp, limiter & ReplayGain DSP) and M4 (Vinyl & Poster skins + synced lyrics).*

## Account & Backend (`backend/`)
The app now signs in to a self-hosted Node.js backend that serves YouTube Music (home, search, radio, stream proxy) and Spotify link import through authenticated endpoints. Only Node.js 22.5+ is needed; there are no npm dependencies.

1. Start the server on your computer:
   ```shell
   cd backend
   node src/server.js
   ```
2. Run the app. On the login screen, enter the server URL (`http://127.0.0.1:8787` in the Simulator; `http://<your-computer-LAN-IP>:8787` on a phone, with the server started as `HOST=0.0.0.0`).
3. Create an account, then sign in. The Audio tab shows the signed-in account and has a Sign Out button.

See `backend/README.md` for endpoints, environment variables, and deployment notes.

## Sideloading (`ReChord-v<version>.ipa`)
1. Download `ReChord-v<version>.ipa` directly from the **[Releases](https://github.com/Sea8611/ReChord-iOS/releases)** page (or from the release artifact on the latest **Actions** run).
2. Sideload it onto your iPhone or iPad using **AltStore**, **SideStore**, or **Sideloadly**.
   - No paid Apple Developer entitlements or TrollStore privileges are required.

Preview builds are on the `develop` branch: push to `develop` and the **ReChord Preview IPA** workflow uploads one unzipped `ReChord-Preview-...ipa` artifact for 14 days. The preview app has package `com.rechord.preview` and the name **ReChord Preview**, so it installs next to the production app.

## Build Configuration
- **Deployment Target:** iOS 17.0+ (iPhone & iPad)
- **Project Generator:** [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`project.yml`)
- **Version:** `Config/Version.xcconfig` holds the version name, version code, and beta suffix, like the root `build.gradle.kts` of the Android ReChord project.
- **CI Workflows:** `ReChord Check` (tests), `ReChord Preview IPA` (push to `develop`), `ReChord iOS Release` (push to `main`, makes a GitHub Release with `SHA256SUMS.txt` from `docs/releases/v<version>.md`).

See [CONTRIBUTING.md](CONTRIBUTING.md) for local build and test commands.

## License & Credits
Licensed under the **GNU General Public License v3.0 (GPL-3.0)** — see [LICENSE](LICENSE) and [NOTICE](NOTICE).

Full credit to upstream projects:
- **[ReChord](https://github.com/dabestakoh/ReChord)** by `@dabestakoh` and contributors (GPL-3.0)
- **[BitChord](https://github.com/kushagrasinghx/BitChord)** by Kushagra Singh (`@kushagrasinghx`) and contributors (GPL-3.0)
- **[Mochy Music](https://github.com/realidkroo/Mochy-Music)** by `@realidkroo` (GPL-3.0)
- **[Auris](https://github.com/OreoMuncher45/Auris)** by `@OreoMuncher45` (GPL-3.0)
