// ReChord backend — GNU GPL-3.0
// Reads public Spotify track/album/playlist metadata from the public embed page.
// Spotify audio is DRM-protected; playback is matched and streamed via YouTube Music.

import { WEB_USER_AGENT } from './ytmusic.js';

export class SpotifyImportError extends Error {
  constructor(message, status = 400) {
    super(message);
    this.name = 'SpotifyImportError';
    this.status = status;
  }
}

export function parseSpotifyURL(raw) {
  const trimmed = String(raw || '').trim();
  let url;
  try {
    url = new URL(trimmed);
  } catch {
    return null;
  }
  const protocol = (url.protocol || '').toLowerCase();
  if (protocol !== 'https:' && protocol !== 'http:') return null;
  const host = (url.hostname || '').toLowerCase();
  if (host !== 'spotify.com' && !host.endsWith('.spotify.com')) return null;
  const segments = url.pathname.split('/').filter((seg) => seg && !seg.startsWith('intl-'));
  const kindIdx = segments.findIndex((seg) => seg === 'track' || seg === 'album' || seg === 'playlist');
  if (kindIdx === -1 || kindIdx + 1 >= segments.length) return null;
  const id = segments[kindIdx + 1];
  if (!id || !/^[A-Za-z0-9]+$/.test(id)) return null;
  return { kind: segments[kindIdx], id };
}

export function parseEmbedHTML(html) {
  if (typeof html !== 'string') return null;
  const marker = 'id="__NEXT_DATA__"';
  const markerIndex = html.indexOf(marker);
  if (markerIndex === -1) return null;
  const tagEnd = html.indexOf('>', markerIndex + marker.length);
  if (tagEnd === -1) return null;
  const contentStart = tagEnd + 1;
  const scriptEnd = html.indexOf('</script>', contentStart);
  if (scriptEnd === -1) return null;
  const jsonString = html.slice(contentStart, scriptEnd);

  let root;
  try {
    root = JSON.parse(jsonString);
  } catch {
    return null;
  }
  const entity =
    root &&
    root.props &&
    root.props.pageProps &&
    root.props.pageProps.state &&
    root.props.pageProps.state.data &&
    root.props.pageProps.state.data.entity;
  if (!entity || typeof entity !== 'object') return null;

  const collectionTitle = entity.name || entity.title || 'Spotify Import';

  if (Array.isArray(entity.trackList) && entity.trackList.length) {
    const tracks = [];
    entity.trackList.forEach((item, idx) => {
      if (!item || typeof item.title !== 'string' || !item.title) return;
      const durationMs = Number(item.duration) || 0;
      tracks.push({
        id: `${idx}-${item.title}`,
        title: item.title,
        artist: typeof item.subtitle === 'string' ? item.subtitle : '',
        durationSeconds: durationMs / 1000.0,
      });
    });
    if (tracks.length) return { collectionTitle, tracks };
  }

  if (typeof entity.name === 'string' && entity.name) {
    const artists = Array.isArray(entity.artists)
      ? entity.artists
          .map((artist) => artist && artist.name)
          .filter((name) => typeof name === 'string')
          .join(', ')
      : '';
    const durationMs = Number(entity.duration) || 0;
    return {
      collectionTitle: entity.name,
      tracks: [
        {
          id: `0-${entity.name}`,
          title: entity.name,
          artist: artists,
          durationSeconds: durationMs / 1000.0,
        },
      ],
    };
  }

  return null;
}

export async function fetchSpotifyMetadata(rawURL, { fetchImpl = fetch, timeoutMs = 15000 } = {}) {
  const parsed = parseSpotifyURL(rawURL);
  if (!parsed) {
    throw new SpotifyImportError(
      'Please paste a valid open.spotify.com track, album, or playlist link.',
      400
    );
  }
  const embedURL = `https://open.spotify.com/embed/${parsed.kind}/${parsed.id}`;
  const response = await fetchImpl(embedURL, {
    headers: { 'User-Agent': WEB_USER_AGENT },
    signal: AbortSignal.timeout(timeoutMs),
  });
  if (!response.ok) {
    throw new SpotifyImportError(`Spotify returned HTTP ${response.status}.`, 502);
  }
  const html = await response.text();
  const result = parseEmbedHTML(html);
  if (!result) {
    throw new SpotifyImportError(
      'Could not read tracks from that Spotify link (it may be private).',
      404
    );
  }
  return result;
}
