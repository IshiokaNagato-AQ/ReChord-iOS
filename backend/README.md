# ReChord backend

Small self-hosted account and music service for the ReChord iOS app.
It uses Node.js 22.5+ only. There are no npm dependencies.

## What it does

- **Accounts:** register and sign in with email and password. Passwords are hashed with scrypt. Signed tokens last 30 days. Data is stored in SQLite (`data/rechord.db`).
- **YouTube Music:** home shelves, song search, radio ("Up Next"), and audio stream resolution through the YouTube internal API (InnerTube). Audio is proxied through the server with Range support, so stream URLs are not tied to the server's IP address.
- **Spotify links:** reads public track, album, and playlist metadata from the Spotify embed page. The iOS app then matches each song on YouTube Music.

Every `/api/*` endpoint except `/api/auth/register` and `/api/auth/login` needs `Authorization: Bearer <token>`.

## Run locally

```shell
cd backend
node src/server.js
```

Defaults: `http://127.0.0.1:8787`, database at `backend/data/rechord.db`.
In the iOS app, the Server URL field defaults to `http://127.0.0.1:8787` (works in the Simulator).

To test from a real iPhone on the same Wi-Fi, bind to all interfaces and enter your computer's LAN address in the app:

```shell
HOST=0.0.0.0 JWT_SECRET=change-me-to-a-long-random-string PORT=8787 node src/server.js
```

On Windows, use Git Bash or PowerShell with `$env:HOST="0.0.0.0"` and `$env:JWT_SECRET="..."` before `node src/server.js`.

## Environment variables

| Name | Default | Purpose |
| --- | --- | --- |
| `HOST` | `127.0.0.1` | Listen address. Use `0.0.0.0` to allow phones on your LAN. |
| `PORT` | `8787` | Listen port. |
| `JWT_SECRET` | random per start | Signing key for tokens. Set it in production, or sessions end on restart. |
| `DB_PATH` | `backend/data/rechord.db` | SQLite file path. |
| `PUBLIC_BASE_URL` | request host | Public URL used in stream proxy links (needed behind a reverse proxy). |
| `TOKEN_TTL_SECONDS` | `2592000` (30 days) | Account token lifetime. |
| `MEDIA_TOKEN_TTL_SECONDS` | `21600` (6 hours) | Stream proxy token lifetime. |

## API

| Method | Path | Body / query | Result |
| --- | --- | --- | --- |
| `GET` | `/healthz` | — | `{ "ok": true }` |
| `POST` | `/api/auth/register` | `{ email, password, displayName? }` | `201 { token, user }` |
| `POST` | `/api/auth/login` | `{ email, password }` | `200 { token, user }` |
| `GET` | `/api/auth/me` | — | `{ user }` |
| `GET` | `/api/ytmusic/search` | `?q=...` | `{ tracks: [Track] }` |
| `GET` | `/api/ytmusic/home` | — | `{ shelves: [{ id, title, tracks }] }` |
| `GET` | `/api/ytmusic/radio` | `?videoId=...` | `{ tracks: [Track] }` |
| `POST` | `/api/ytmusic/resolve` | `{ videoId }` | `{ stream: { url, headers, mimeType, bitrateKbps, sampleRateHz, clientName, isHLS } }` |
| `GET` | `/api/ytmusic/stream/:videoId` | `Authorization: Bearer <mediaToken>` or `?token=` | Audio bytes (supports `Range`) |
| `POST` | `/api/spotify/import` | `{ url }` | `{ collectionTitle, tracks: [{ id, title, artist, durationSeconds }] }` |

`Track` has the same JSON shape as the Swift `Track` struct in the iOS app.

## Test

```shell
cd backend
node --test test/*.test.js
```

## Notes and limits

- The YouTube Music client uses the same informal InnerTube API as the iOS app. It is not an official API and can break if Google changes it. Client versions are in `src/ytmusic.js`.
- If YouTube returns only an HLS stream for a track, `/api/ytmusic/resolve` returns the HLS URL directly instead of a proxy URL. HLS playback may fail if the URL is tied to the server's IP.
- Spotify audio is not downloaded or streamed. Only public metadata is read.
- Use of YouTube Music streams without a subscription or with ad blocking may conflict with YouTube's terms of service. Check your local rules.

## Deploy hint

Run it behind an HTTPS reverse proxy (Caddy, nginx) and set `JWT_SECRET` and `PUBLIC_BASE_URL` (for example `https://music-api.example.com`). Any small VPS or free VM works. Keep one instance because the stream cache is in memory.
