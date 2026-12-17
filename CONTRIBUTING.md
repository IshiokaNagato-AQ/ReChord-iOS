# Contributing to ReChord for iOS

ReChord for iOS is a port of [ReChord](https://github.com/dabestakoh/ReChord) (GPL-3.0). See the [ReChord engineering standards](https://github.com/dabestakoh/ReChord/blob/main/docs/RECHORD-STANDARDS.md) for coding and release guidance.

## Branch and Pull Request Workflow

Always check the repository for the current active version or development branch before starting.

Use the branch agreed for the task. New feature or fix branches usually start from `develop`. Approved changes move through `develop` before `main`, with releases run when authorized.

When contributing:
- Fork the repository and create a descriptive branch (e.g., `fix/streaming-buffer`, `feat/lyrics`). Name branches, commit messages, and PR titles strictly after the ReChord feature or fix.
- Keep pull requests focused on a single change or bug fix.
- Provide a clear PR description explaining what was changed and why.
- Include relevant testing and validation details with your PR.

## Development Setup

The iOS app requires:
- **Mac with Xcode**: Xcode 16 or newer (iOS 17.0+ deployment target).
- **XcodeGen**: install with `brew install xcodegen`.
- **Node.js** (optional): 24 or newer, only for the backend in `backend/`. The app does not need it.

## Build and Test Commands

Generate the Xcode project from the repository root:

```bash
xcodegen generate --spec project.yml
```

Build the production app (package `com.music.rechord`):

```bash
xcodebuild build -project ReChord.xcodeproj -scheme ReChord -configuration Debug \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO
```

Build the preview app (package `com.rechord.preview`, display name "ReChord Preview"):

```bash
xcodebuild build -project ReChord.xcodeproj -scheme ReChordPreview -configuration Release \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO
```

Run the unit tests:

```bash
xcodebuild test -project ReChord.xcodeproj -scheme ReChord -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 16' CODE_SIGNING_ALLOWED=NO
```

Run the backend (optional):

```bash
cd backend
node src/server.js
```

Run the backend tests:

```bash
cd backend
node --test test/*.test.js
```

## Versioning and Releases

`Config/Version.xcconfig` is the single source of truth for the app version. It holds the version name, the version code, and the beta suffix, like the version extras in the Android ReChord root `build.gradle.kts`.

- **Spotify account:** the default method is Spotify's web login in a WebView (`Sources/Online/SpotifyWebLoginView.swift`, `SpotifyWebAuth.swift`), the same method as the original ReChord app. The Client ID method is the backup: `Config/Spotify.xcconfig` holds the public `SPOTIFY_CLIENT_ID` and the callback `SPOTIFY_REDIRECT_URI` (`rechord://spotify-callback`). Leave the Client ID blank to let users paste it in the app.
- **Preview builds:** push approved code to `develop`. The **ReChord Preview IPA** workflow builds the preview app, names it `ReChord-Preview-v<version>-b<run number>-<date>.ipa`, and uploads it as one unzipped artifact.
- **Production releases:** update `RECHORD_VERSION_CODE` and `RECHORD_VERSION_NAME` in `Config/Version.xcconfig`, blank the beta suffix, write `docs/releases/v<version>.md`, and merge `develop` into `main` when authorized. The **ReChord iOS Release** workflow builds the unsigned IPA, verifies the package and version, writes `SHA256SUMS.txt`, and publishes a GitHub Release with the version tag. The IPA is unsigned because it is meant for sideloading with AltStore, SideStore, or Sideloadly.

## License

All contributed code and dependencies must be strictly compatible with GPLv3. Avoid introducing external dependencies unless strictly necessary.
