# ReChord for iOS / iPadOS

An open-source native SwiftUI audiophile music player for iOS 17+ / iPadOS 17+, inspired by [ReChord](https://github.com/dabestakoh/ReChord) (forked from [BitChord](https://github.com/kushagrasinghx/BitChord)) and built for sideloading via **AltStore**, **SideStore**, or **Sideloadly** with a free Apple ID.

> **Current Status: v0.3.0-online (YouTube Music Streaming + Spotify Link Import + Local Gapless Player)**
> - **Discover & Online Streaming:** YouTube Music Home shelves, instant song search, Radio/Up Next autoplay, and public Spotify playlist/album/track link import (matched & streamed via YouTube Music).
> - **Local Hi-Res Library & Gapless Playback:** Files app folder/file import with persistent security-scoped bookmarks, FLAC/MP3/M4A-ALAC metadata & ReplayGain tag reading, gapless CoreAudio playback with MP3 LAME & AAC `iTunSMPB` encoder delay/padding trimming, background audio, and Lock Screen controls.
>
> *Upcoming: M3 (12-band EQ, preamp, limiter & ReplayGain DSP) and M4 (Vinyl & Poster skins + synced lyrics).*

## Sideloading (`ReChord-unsigned.ipa`)
1. Download `ReChord-unsigned.ipa` directly from the **[Releases](https://github.com/IshiokaNagato-AQ/ReChord-iOS/releases)** page (or from the **`ReChord-unsigned-ipa`** artifact on the latest **Actions** run).
2. Sideload `ReChord-unsigned.ipa` onto your iPhone or iPad using **AltStore**, **SideStore**, or **Sideloadly**.
   - No paid Apple Developer entitlements or TrollStore privileges are required.

## Build Configuration
- **Deployment Target:** iOS 17.0+ (built with iOS 27.2 SDK; compatible with iOS 17–27+ on iPhone & iPad)
- **Project Generator:** [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`project.yml`)
- **CI Runner:** Pinned `xcode-27` with pinned Xcode `27.2`

## License & Credits
Licensed under the **GNU General Public License v3.0 (GPL-3.0)** — see [LICENSE](LICENSE) and [NOTICE](NOTICE).

Full credit to upstream projects:
- **[ReChord](https://github.com/dabestakoh/ReChord)** by `@dabestakoh` and contributors (GPL-3.0)
- **[BitChord](https://github.com/kushagrasinghx/BitChord)** by Kushagra Singh (`@kushagrasinghx`) and contributors (GPL-3.0)
- **[Mochy Music](https://github.com/realidkroo/Mochy-Music)** by `@realidkroo` (GPL-3.0)
- **[Auris](https://github.com/OreoMuncher45/Auris)** by `@OreoMuncher45` (GPL-3.0)
- **[YumaPlayer](https://github.com/MuwMx/YumaPlayer)** by `@MuwMx` and contributors (GPL-3.0) — Spotify account linking protocol reference and adapted code
