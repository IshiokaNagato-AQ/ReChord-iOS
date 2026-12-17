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

Defaults: plain HTTP on `0.0.0.0:8787` (your computer and your home Wi-Fi), database at `backend/data/rechord.db`. No HTTPS, domain, or website is needed. On start it prints the addresses to use, for example:

```
ReChord backend listening on http://127.0.0.1:8787 (plain HTTP, no HTTPS needed)
On your home Wi-Fi: http://192.168.1.10:8787
```

Phones on the same Wi-Fi can open the `http://<your-computer-LAN-IP>:8787` address. To keep it on the computer only, set `HOST=127.0.0.1`.

The iOS app (v0.3.1 and newer) does not use this backend. It creates accounts on the iPhone and talks to YouTube Music directly.

## Environment variables

| Name | Default | Purpose |
| --- | --- | --- |
| `HOST` | `0.0.0.0` | Listen address. Set `127.0.0.1` to allow this computer only. |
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

## Notes on hosting

Run it on your own computer over plain HTTP. No HTTPS, domain, or cloud service is required. Keep one instance because the stream cache is in memory.
