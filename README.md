# ReChord for iOS / iPadOS

An open-source native SwiftUI audiophile music player for iOS 17+ / iPadOS 17+, inspired by [ReChord](https://github.com/dabestakoh/ReChord) (forked from [BitChord](https://github.com/kushagrasinghx/BitChord)) and built for sideloading via **AltStore**, **SideStore**, or **Sideloadly** with a free Apple ID.

> **Current Status: v0.3.3-online (YouTube Music Streaming + Spotify Link Import + Local Gapless Player)**
> - **Discover & Online Streaming:** YouTube Music Home shelves, instant song search, Radio/Up Next autoplay, public Spotify playlist/album/track link import, and an optional **Connect Spotify Account** to load Liked Songs, Recently Played, Top Tracks, and Playlists (matched & streamed via YouTube Music).
> - **Local Hi-Res Library & Gapless Playback:** Files app folder/file import with persistent security-scoped bookmarks, FLAC/MP3/M4A-ALAC metadata & ReplayGain tag reading, gapless CoreAudio playback with MP3 LAME & AAC `iTunSMPB` encoder delay/padding trimming, background audio, and Lock Screen controls.
>
> *Upcoming: M3 (12-band EQ, preamp, limiter & ReplayGain DSP) and M4 (Vinyl & Poster skins + synced lyrics).*

## Account (On-Device)
The app works fully on the iPhone. No server, computer, or account on a website is needed. Discover, search, radio, streams, and Spotify link import go directly from the app to YouTube Music and Spotify.

On the login screen, create an account with an email and password (8+ characters). The account is saved only on that iPhone in the Keychain. The Audio tab shows the signed-in account and has a Sign Out button.

**Spotify account (optional):** open **Discover → Spotify → Connect with Spotify Login**. Sign in on Spotify's own page in the app. The app keeps the `sp_dc` cookie in the Keychain, reads the token that Spotify's web player makes for itself, and calls the same library queries as the original ReChord app. This needs no Spotify Client ID. Liked Songs, Recently Played, Top Tracks, and Playlists are matched on YouTube Music for playback. **If that method stops working:** use a free Spotify Client ID instead. Put it in `Config/Spotify.xcconfig` (`SPOTIFY_CLIENT_ID = ...`), or enter it in the Spotify sheet on the phone, then tap **Connect with Client ID**. In the Spotify Developer dashboard, add `rechord://spotify-callback` as a Redirect URI and add the friend's Spotify account under **User Management**. Public Spotify link import works without either method.

The `backend/` folder is an optional Node.js server for your home Wi-Fi. It runs on plain HTTP only (no HTTPS, domain, or website). Run `node src/server.js` in `backend/`; it prints the `http://<your-computer-IP>:8787` address. The app does not use it and does not need it.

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

## Credits
UI adapted from [ReChord](https://github.com/dabestakoh/ReChord) by dabestakoh (GPL-3.0), which is a fork of [BitChord](https://github.com/kushagrasinghx/BitChord) by kushagrasinghx (GPL-3.0).

Additional upstream inspirations credited in ReChord:
- **[Mochy Music](https://github.com/realidkroo/Mochy-Music)** by `@realidkroo` (GPL-3.0) — Vinyl and Poster Now Playing skin concepts
- **[Auris](https://github.com/OreoMuncher45/Auris)** by `@OreoMuncher45` (GPL-3.0) — Audio Fidelity UI concepts

## License
Licensed under the **GNU General Public License v3.0 (GPL-3.0)** — see [LICENSE](LICENSE) and [NOTICE](NOTICE).
