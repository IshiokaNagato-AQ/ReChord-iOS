// ReChord backend — GNU GPL-3.0
// Clean-room InnerTube client for YouTube Music (port of the iOS Swift client).

import { makeOnlineTrack, makeShelf } from './tracks.js';

export const WEB_REMIX_VERSION = '1.20260707.12.00';
export const WEB_USER_AGENT =
  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/141.0.0.0 Safari/537.36';

export const STREAM_CLIENTS = [
  {
    clientName: 'IOS',
    clientId: '5',
    clientVersion: '20.11.6',
    userAgent: 'com.google.ios.youtube/20.11.6 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)',
    osName: 'iPhone',
    osVersion: '18.3.2.22D82',
    deviceMake: 'Apple',
    deviceModel: 'iPhone16,2',
  },
  {
    clientName: 'ANDROID',
    clientId: '3',
    clientVersion: '20.10.38',
    userAgent: 'com.google.android.youtube/20.10.38 (Linux; U; Android 14) gzip',
    osName: 'Android',
    osVersion: '14',
    deviceMake: 'Google',
    deviceModel: 'Pixel 8',
  },
  {
    clientName: 'IOS',
    clientId: '5',
    clientVersion: '21.29.1',
    userAgent: 'com.google.ios.youtube/21.29.1 (iPhone16,2; U; CPU iOS 18_5 like Mac OS X;)',
    osName: 'iPhone',
    osVersion: '18.5.22F76',
    deviceMake: 'Apple',
    deviceModel: 'iPhone16,2',
  },
  {
    clientName: 'ANDROID_VR',
    clientId: '28',
    clientVersion: '1.65.10',
    userAgent:
      'com.google.android.apps.youtube.vr.oculus/1.65.10 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip',
    osName: 'Android',
    osVersion: '12L',
    deviceMake: 'Oculus',
    deviceModel: 'Quest 3',
  },
  {
    clientName: 'ANDROID_VR',
    clientId: '28',
    clientVersion: '1.43.32',
    userAgent:
      'com.google.android.apps.youtube.vr.oculus/1.43.32 (Linux; U; Android 12; en_US; Quest 3; Build/SQ3A.220605.009.A1; Cronet/107.0.5284.2)',
    osName: 'Android',
    osVersion: '12',
    deviceMake: 'Oculus',
    deviceModel: 'Quest 3',
  },
];

export class YouTubeMusicError extends Error {
  constructor(message, status = 502) {
    super(message);
    this.name = 'YouTubeMusicError';
    this.status = status;
  }
}

// MARK: - Text, duration and thumbnail helpers

export function extractText(node) {
  if (!node || typeof node !== 'object' || Array.isArray(node)) return null;
  if (typeof node.simpleText === 'string') return node.simpleText;
  const runs = extractRunsTexts(node);
  return runs.length ? runs.join('') : null;
}

export function extractRunsTexts(node) {
  if (!node || typeof node !== 'object' || Array.isArray(node) || !Array.isArray(node.runs)) {
    return [];
  }
  return node.runs.map((run) => run && run.text).filter((text) => typeof text === 'string');
}

export function parseDurationString(text) {
  const trimmed = typeof text === 'string' ? text.trim() : '';
  if (!trimmed) return null;
  const parts = trimmed.split(':').map((part) => Number.parseInt(part, 10));
  if (parts.some((n) => !Number.isFinite(n))) return null;
  if (parts.length === 2) return parts[0] * 60 + parts[1];
  if (parts.length === 3) return parts[0] * 3600 + parts[1] * 60 + parts[2];
  return null;
}

function collectThumbnails(node, results) {
  if (Array.isArray(node)) {
    for (const item of node) collectThumbnails(item, results);
    return;
  }
  if (!node || typeof node !== 'object') return;
  if (Array.isArray(node.thumbnails)) {
    for (const thumb of node.thumbnails) {
      if (thumb && typeof thumb.url === 'string') {
        results.push({ width: Number(thumb.width) || 0, url: thumb.url });
      }
    }
    return;
  }
  for (const value of Object.values(node)) collectThumbnails(value, results);
}

export function extractBestThumbnailURL(node) {
  if (!node) return null;
  const urls = [];
  collectThumbnails(node, urls);
  if (!urls.length) return null;
  let best = urls[0];
  for (const item of urls) {
    if (item.width > best.width) best = item;
  }
  const idx = best.url.indexOf('=w');
  if (best.url.includes('lh3.googleusercontent.com') && idx !== -1) {
    return `${best.url.slice(0, idx)}=w544-h544-l90-rj`;
  }
  return best.url;
}

export function extractVideoId(node) {
  if (Array.isArray(node)) {
    for (const element of node) {
      const found = extractVideoId(element);
      if (found) return found;
    }
    return null;
  }
  if (!node || typeof node !== 'object') return null;
  if (typeof node.videoId === 'string' && node.videoId) return node.videoId;
  if (node.watchEndpoint && typeof node.watchEndpoint.videoId === 'string' && node.watchEndpoint.videoId) {
    return node.watchEndpoint.videoId;
  }
  if (
    node.playlistItemData &&
    typeof node.playlistItemData.videoId === 'string' &&
    node.playlistItemData.videoId
  ) {
    return node.playlistItemData.videoId;
  }
  for (const key of ['overlay', 'navigationEndpoint', 'flexColumns']) {
    if (key in node) {
      const found = extractVideoId(node[key]);
      if (found) return found;
    }
  }
  for (const value of Object.values(node)) {
    const found = extractVideoId(value);
    if (found) return found;
  }
  return null;
}

// MARK: - Renderer walkers

function extractFlexColumnRuns(column) {
  if (!column || typeof column !== 'object') return [];
  const renderer = column.musicResponsiveListItemFlexColumnRenderer;
  if (!renderer || !renderer.text) return [];
  return extractRunsTexts(renderer.text);
}

function parseResponsiveListItem(renderer) {
  const videoId = extractVideoId(renderer);
  if (!videoId) return null;
  const flexColumns = Array.isArray(renderer.flexColumns) ? renderer.flexColumns : [];
  if (!flexColumns.length) return null;
  const titleRuns = extractFlexColumnRuns(flexColumns[0]);
  const title = titleRuns[0];
  if (!title) return null;

  let subtitleParts = [];
  if (flexColumns.length > 1) {
    subtitleParts = extractFlexColumnRuns(flexColumns[1]).filter((text) => {
      const t = text.trim();
      return (
        t !== '' &&
        t !== '•' &&
        t !== '·' &&
        t.toLowerCase() !== 'song' &&
        t.toLowerCase() !== 'video'
      );
    });
  }

  let durationSeconds = 0;
  if (subtitleParts.length) {
    const parsed = parseDurationString(subtitleParts[subtitleParts.length - 1]);
    if (parsed !== null) {
      durationSeconds = parsed;
      subtitleParts.pop();
    }
  }
  subtitleParts = subtitleParts.filter((part) => {
    const lower = part.toLowerCase();
    return !lower.includes('plays') && !lower.includes('views');
  });

  const artist = subtitleParts[0] || 'YouTube Music';
  const album = subtitleParts.length > 1 ? subtitleParts[1] : 'YouTube Music';
  return makeOnlineTrack({
    videoId,
    title,
    artist,
    album,
    durationSeconds,
    artworkURL: extractBestThumbnailURL(renderer.thumbnail),
  });
}

function parseTwoRowItem(renderer) {
  const videoId = extractVideoId(renderer.navigationEndpoint || renderer);
  if (!videoId) return null;
  const title = extractText(renderer.title);
  if (!title) return null;
  const subtitleParts = extractRunsTexts(renderer.subtitle).filter((text) => {
    const t = text.trim();
    return (
      t !== '' &&
      t !== '•' &&
      t !== '·' &&
      t.toLowerCase() !== 'song' &&
      t.toLowerCase() !== 'video'
    );
  });
  return makeOnlineTrack({
    videoId,
    title,
    artist: subtitleParts[0] || 'YouTube Music',
    album: 'YouTube Music',
    durationSeconds: 0,
    artworkURL: extractBestThumbnailURL(renderer.thumbnailRenderer),
  });
}

export function collectResponsiveListItems(node, tracks, seenIds) {
  if (Array.isArray(node)) {
    for (const element of node) collectResponsiveListItems(element, tracks, seenIds);
    return;
  }
  if (!node || typeof node !== 'object') return;
  if (node.musicResponsiveListItemRenderer) {
    const track = parseResponsiveListItem(node.musicResponsiveListItemRenderer);
    if (track && track.youtubeVideoId && !seenIds.has(track.youtubeVideoId)) {
      seenIds.add(track.youtubeVideoId);
      tracks.push(track);
    }
    return;
  }
  for (const value of Object.values(node)) collectResponsiveListItems(value, tracks, seenIds);
}

function collectTwoRowItems(node, tracks, seenIds) {
  if (Array.isArray(node)) {
    for (const element of node) collectTwoRowItems(element, tracks, seenIds);
    return;
  }
  if (!node || typeof node !== 'object') return;
  if (node.musicTwoRowItemRenderer) {
    const track = parseTwoRowItem(node.musicTwoRowItemRenderer);
    if (track && track.youtubeVideoId && !seenIds.has(track.youtubeVideoId)) {
      seenIds.add(track.youtubeVideoId);
      tracks.push(track);
    }
    return;
  }
  for (const value of Object.values(node)) collectTwoRowItems(value, tracks, seenIds);
}

function extractShelfTitle(header) {
  if (!header || typeof header !== 'object') return null;
  const basic = header.musicCarouselShelfBasicHeaderRenderer;
  if (basic && typeof basic === 'object') return extractText(basic.title);
  return extractText(header.title);
}

function collectShelves(node, shelves) {
  if (Array.isArray(node)) {
    for (const element of node) collectShelves(element, shelves);
    return;
  }
  if (!node || typeof node !== 'object') return;

  if (node.musicCarouselShelfRenderer) {
    const carousel = node.musicCarouselShelfRenderer;
    const title = extractShelfTitle(carousel.header) || 'Discover';
    const seen = new Set();
    const items = [];
    if (carousel.contents) {
      collectResponsiveListItems(carousel.contents, items, seen);
      collectTwoRowItems(carousel.contents, items, seen);
    }
    if (items.length) {
      shelves.push(makeShelf({ id: `${title}-${shelves.length}`, title, tracks: items }));
    }
    return;
  }
  if (node.musicShelfRenderer) {
    const shelf = node.musicShelfRenderer;
    const title = extractText(shelf.title) || 'Songs';
    const seen = new Set();
    const items = [];
    if (shelf.contents) collectResponsiveListItems(shelf.contents, items, seen);
    if (items.length) {
      shelves.push(makeShelf({ id: `${title}-${shelves.length}`, title, tracks: items }));
    }
    return;
  }
  for (const value of Object.values(node)) collectShelves(value, shelves);
}

function collectPlaylistPanelRenderers(node, tracks, seenIds) {
  if (Array.isArray(node)) {
    for (const element of node) collectPlaylistPanelRenderers(element, tracks, seenIds);
    return;
  }
  if (!node || typeof node !== 'object') return;
  const renderer = node.playlistPanelVideoRenderer;
  if (renderer && typeof renderer.videoId === 'string' && renderer.videoId && !seenIds.has(renderer.videoId)) {
    const title = extractText(renderer.title) || 'Unknown Title';
    const byline = extractRunsTexts(renderer.longBylineText || renderer.shortBylineText).filter(
      (text) => text !== ' • ' && text !== ' · '
    );
    seenIds.add(renderer.videoId);
    tracks.push(
      makeOnlineTrack({
        videoId: renderer.videoId,
        title,
        artist: byline[0] || 'YouTube Music',
        album: byline.length > 1 ? byline[1] : 'YouTube Music',
        durationSeconds: parseDurationString(extractText(renderer.lengthText)) || 0,
        artworkURL: extractBestThumbnailURL(renderer.thumbnail),
      })
    );
    return;
  }
  for (const value of Object.values(node)) collectPlaylistPanelRenderers(value, tracks, seenIds);
}

// MARK: - Pure response parsers

export function parseSearchResponse(json) {
  const seenIds = new Set();
  const tracks = [];
  collectResponsiveListItems(json, tracks, seenIds);
  return tracks;
}

export function parseHomeResponse(json) {
  const shelves = [];
  collectShelves(json, shelves);
  return shelves;
}

export function parseUpNextResponse(json, excludingVideoId) {
  const seenIds = new Set([excludingVideoId]);
  const tracks = [];
  collectPlaylistPanelRenderers(json, tracks, seenIds);
  return tracks;
}

export function extractPlayabilityReason(json) {
  const playability = json && json.playabilityStatus;
  if (!playability || typeof playability !== 'object') return null;
  const status = playability.status || 'UNKNOWN';
  if (typeof playability.reason === 'string' && playability.reason) {
    return `${status}: ${playability.reason}`;
  }
  return status;
}

export function parsePlayerResponse(json, client) {
  const streamingData = json && json.streamingData;
  if (!streamingData || typeof streamingData !== 'object') return null;

  if (Array.isArray(streamingData.adaptiveFormats)) {
    let best = null;
    for (const fmt of streamingData.adaptiveFormats) {
      if (!fmt || typeof fmt.url !== 'string' || typeof fmt.mimeType !== 'string') continue;
      if (!fmt.mimeType.toLowerCase().startsWith('audio/mp4')) continue;
      const bitrate = Number(fmt.bitrate) || Number(fmt.averageBitrate) || 0;
      const sampleRate = Number.parseInt(String(fmt.audioSampleRate ?? ''), 10);
      const candidate = {
        url: fmt.url,
        headers: { 'User-Agent': client.userAgent },
        mimeType: fmt.mimeType,
        bitrateKbps: bitrate > 0 ? Math.floor(bitrate / 1000) : null,
        sampleRateHz: Number.isFinite(sampleRate) ? sampleRate : null,
        clientName: client.clientName,
        isHLS: false,
      };
      if (!best || bitrate > best._bitrate) {
        best = { _bitrate: bitrate, ...candidate };
      }
    }
    if (best) {
      delete best._bitrate;
      return best;
    }
  }

  if (typeof streamingData.hlsManifestUrl === 'string' && streamingData.hlsManifestUrl) {
    return {
      url: streamingData.hlsManifestUrl,
      headers: { 'User-Agent': client.userAgent },
      mimeType: 'application/vnd.apple.mpegurl',
      bitrateKbps: null,
      sampleRateHz: null,
      clientName: client.clientName,
      isHLS: true,
    };
  }

  if (Array.isArray(streamingData.formats)) {
    for (const fmt of streamingData.formats) {
      if (!fmt || typeof fmt.url !== 'string' || typeof fmt.mimeType !== 'string') continue;
      if (!fmt.mimeType.toLowerCase().includes('mp4')) continue;
      const bitrate = Number(fmt.bitrate) || 0;
      return {
        url: fmt.url,
        headers: { 'User-Agent': client.userAgent },
        mimeType: fmt.mimeType,
        bitrateKbps: bitrate > 0 ? Math.floor(bitrate / 1000) : null,
        sampleRateHz: null,
        clientName: client.clientName,
        isHLS: false,
      };
    }
  }
  return null;
}

// MARK: - Client

export class YouTubeMusicClient {
  constructor({ fetchImpl = fetch, timeoutMs = 15000 } = {}) {
    this.fetchImpl = fetchImpl;
    this.timeoutMs = timeoutMs;
  }

  webRemixContext() {
    return {
      client: {
        clientName: 'WEB_REMIX',
        clientVersion: WEB_REMIX_VERSION,
        hl: 'en',
        gl: 'US',
      },
    };
  }

  async postJson(url, headers, body) {
    const response = await this.fetchImpl(url, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', ...headers },
      body: JSON.stringify(body),
      signal: AbortSignal.timeout(this.timeoutMs),
    });
    if (!response.ok) {
      throw new YouTubeMusicError(`YouTube Music request failed (HTTP ${response.status}).`, 502);
    }
    return response.json();
  }

  postWebRemix(endpoint, body) {
    const url = `https://music.youtube.com/youtubei/v1/${endpoint}?prettyPrint=false`;
    return this.postJson(
      url,
      {
        'User-Agent': WEB_USER_AGENT,
        Origin: 'https://music.youtube.com',
        Referer: 'https://music.youtube.com/',
        'X-YouTube-Client-Name': '67',
        'X-YouTube-Client-Version': WEB_REMIX_VERSION,
      },
      body
    );
  }

  postPlayer(videoId, client) {
    const clientDict = {
      clientName: client.clientName,
      clientVersion: client.clientVersion,
      hl: 'en',
      gl: 'US',
      osName: client.osName,
      osVersion: client.osVersion,
      deviceMake: client.deviceMake,
      deviceModel: client.deviceModel,
    };
    const url = 'https://www.youtube.com/youtubei/v1/player?prettyPrint=false';
    return this.postJson(
      url,
      {
        'User-Agent': client.userAgent,
        'X-YouTube-Client-Name': client.clientId,
        'X-YouTube-Client-Version': client.clientVersion,
      },
      { context: { client: clientDict }, videoId, contentCheckOk: true, racyCheckOk: true }
    );
  }

  async searchSongs(query) {
    const trimmed = String(query || '').trim();
    if (!trimmed) return [];
    const data = await this.postWebRemix('search', {
      context: this.webRemixContext(),
      query: trimmed,
      params: 'EgWKAQIIAWoKEAMQBBAJEAoQBQ%3D%3D',
    });
    const songs = parseSearchResponse(data);
    if (songs.length) return songs;
    const broad = await this.postWebRemix('search', {
      context: this.webRemixContext(),
      query: trimmed,
    });
    return parseSearchResponse(broad);
  }

  async fetchHomeShelves() {
    const home = await this.postWebRemix('browse', {
      context: this.webRemixContext(),
      browseId: 'FEmusic_home',
    });
    const shelves = parseHomeResponse(home);
    if (shelves.length) return shelves;
    const explore = await this.postWebRemix('browse', {
      context: this.webRemixContext(),
      browseId: 'FEmusic_explore',
    });
    return parseHomeResponse(explore);
  }

  async fetchUpNextRadio(videoId) {
    const data = await this.postWebRemix('next', {
      context: this.webRemixContext(),
      videoId,
      playlistId: `RDAMVM${videoId}`,
      isAudioOnly: true,
    });
    return parseUpNextResponse(data, videoId);
  }

  async resolveAudioStream(videoId) {
    let lastReason = 'no client succeeded';
    for (const client of STREAM_CLIENTS) {
      try {
        const data = await this.postPlayer(videoId, client);
        const stream = parsePlayerResponse(data, client);
        if (stream) return stream;
        const reason = extractPlayabilityReason(data);
        if (reason) lastReason = `${client.clientName}: ${reason}`;
      } catch (error) {
        lastReason = `${client.clientName}: ${error.message}`;
      }
    }
    throw new YouTubeMusicError(`Could not resolve an iOS-playable audio stream (${lastReason}).`, 502);
  }
}
