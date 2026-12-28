// ReChord backend — GNU GPL-3.0

import http from 'node:http';
import { Readable } from 'node:stream';
import { pipeline } from 'node:stream/promises';
import { openDatabase, publicUser } from './db.js';
import {
  hashPassword,
  verifyPassword,
  DUMMY_PASSWORD_HASH,
  signToken,
  verifyToken,
  normalizeEmail,
  validateRegistration,
} from './auth.js';
import { YouTubeMusicClient, YouTubeMusicError } from './ytmusic.js';
import { fetchSpotifyMetadata, SpotifyImportError } from './spotify.js';

function readJsonBody(req, limitBytes = 1024 * 1024) {
  return new Promise((resolve, reject) => {
    let size = 0;
    const chunks = [];
    req.on('data', (chunk) => {
      size += chunk.length;
      if (size > limitBytes) {
        reject(new HttpError(413, 'Request body is too large.'));
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });
    req.on('end', () => {
      if (!chunks.length) return resolve({});
      try {
        const value = JSON.parse(Buffer.concat(chunks).toString('utf8'));
        resolve(value && typeof value === 'object' ? value : {});
      } catch {
        reject(new HttpError(400, 'Request body must be valid JSON.'));
      }
    });
    req.on('error', reject);
  });
}

class HttpError extends Error {
  constructor(status, message) {
    super(message);
    this.status = status;
  }
}

function sendJson(res, status, body) {
  const payload = JSON.stringify(body);
  res.writeHead(status, {
    'Content-Type': 'application/json; charset=utf-8',
    'Content-Length': Buffer.byteLength(payload),
    'Cache-Control': 'no-store',
  });
  res.end(payload);
}

function getBearerToken(req) {
  const header = req.headers.authorization || '';
  return header.startsWith('Bearer ') ? header.slice(7).trim() : '';
}

const MAX_STREAM_CACHE_ENTRIES = 500;
const AUTH_RATE_WINDOW_MS = 60 * 1000;
const AUTH_RATE_MAX_ATTEMPTS = 30;
const VIDEO_ID_REGEX = /^[A-Za-z0-9_-]{6,20}$/;
const RANGE_HEADER_REGEX = /^bytes=(?:\d+-\d*|-\d+)$/;

function sanitizeHostHeader(rawHost) {
  const host = String(rawHost || '').trim();
  if (/^[A-Za-z0-9.-]+(:\d{1,5})?$/.test(host)) {
    return host;
  }
  return 'localhost';
}

export function createServer(options = {}) {
  const config = {
    jwtSecret: '',
    tokenTtlSeconds: 60 * 60 * 24 * 30,
    mediaTokenTtlSeconds: 60 * 60 * 6,
    dbPath: ':memory:',
    publicBaseUrl: '',
    trustProxy: process.env.TRUST_PROXY === 'true',
    authRateLimitMax: AUTH_RATE_MAX_ATTEMPTS,
    ...options,
  };
  if (typeof config.jwtSecret !== 'string' || config.jwtSecret.length < 16) {
    throw new Error('jwtSecret option must be a string of at least 16 characters.');
  }
  const db = openDatabase(config.dbPath);
  const ytClient = options.ytClient || new YouTubeMusicClient();
  const spotifyFetch = options.spotifyFetch || ((url) => fetchSpotifyMetadata(url));
  const streamFetch = options.fetchImpl || fetch;

  // videoId -> { stream, expiresAt } (bounded LRU/FIFO map, BUG-33)
  const streamCache = new Map();
  // ip -> timestamps[] (sliding-window auth rate limiter, BUG-34)
  const authRateWindows = new Map();

  function cacheStream(videoId, stream) {
    const now = Date.now();
    if (streamCache.has(videoId)) {
      streamCache.delete(videoId);
    }
    streamCache.set(videoId, { stream, expiresAt: now + 60 * 60 * 1000 });
    if (streamCache.size > MAX_STREAM_CACHE_ENTRIES) {
      for (const [key, entry] of streamCache.entries()) {
        if (entry.expiresAt <= now || streamCache.size > MAX_STREAM_CACHE_ENTRIES) {
          streamCache.delete(key);
        }
        if (streamCache.size <= MAX_STREAM_CACHE_ENTRIES) break;
      }
    }
  }

  function getClientIp(req) {
    if (config.trustProxy) {
      const raw = req.headers['x-forwarded-for'];
      const first = (Array.isArray(raw) ? raw[0] : String(raw || ''))
        .split(',')[0]
        .trim();
      if (first) return first;
    }
    return req.socket?.remoteAddress || 'unknown';
  }

  function enforceAuthRateLimit(req) {
    const ip = getClientIp(req);
    const now = Date.now();
    const cutoff = now - AUTH_RATE_WINDOW_MS;
    const recent = (authRateWindows.get(ip) || []).filter((ts) => ts > cutoff);
    if (recent.length >= config.authRateLimitMax) {
      throw new HttpError(429, 'Too many authentication attempts. Please try again later.');
    }
    recent.push(now);
    authRateWindows.set(ip, recent);
    if (authRateWindows.size > 1000) {
      for (const [k, list] of authRateWindows.entries()) {
        if (!list.length || list[list.length - 1] <= cutoff) authRateWindows.delete(k);
      }
    }
  }

  function issueUserToken(user) {
    return signToken({ typ: 'user', sub: user.id, email: user.email }, config.jwtSecret, config.tokenTtlSeconds);
  }

  function issueMediaToken(videoId) {
    return signToken({ typ: 'media', vid: videoId }, config.jwtSecret, config.mediaTokenTtlSeconds);
  }

  function requireUser(req) {
    const token = getBearerToken(req);
    const payload = verifyToken(token, config.jwtSecret);
    if (!payload || payload.typ !== 'user' || !payload.sub) {
      throw new HttpError(401, 'Please sign in again.');
    }
    const user = db.findUserById(payload.sub);
    if (!user) throw new HttpError(401, 'Account not found.');
    return user;
  }

  async function handleRegister(req, res) {
    enforceAuthRateLimit(req);
    const body = await readJsonBody(req);
    const email = normalizeEmail(body.email);
    const password = body.password;
    const problem = validateRegistration({ email, password });
    if (problem) throw new HttpError(400, problem);
    if (db.findUserByEmail(email)) {
      throw new HttpError(409, 'An account with this email already exists.');
    }
    const displayName =
      (typeof body.displayName === 'string' && body.displayName.trim().slice(0, 60)) ||
      email.split('@')[0];
    const passwordHash = await hashPassword(password);
    const user = db.createUser({ email, passwordHash, displayName });
    sendJson(res, 201, { token: issueUserToken(user), user: publicUser(user) });
  }

  async function handleLogin(req, res) {
    enforceAuthRateLimit(req);
    const body = await readJsonBody(req);
    const email = normalizeEmail(body.email);
    const user = db.findUserByEmail(email);
    const hashToCheck = user ? user.password_hash : DUMMY_PASSWORD_HASH;
    const ok = await verifyPassword(String(body.password || ''), hashToCheck);
    if (!user || !ok) {
      throw new HttpError(401, 'Wrong email or password.');
    }
    sendJson(res, 200, { token: issueUserToken(user), user: publicUser(user) });
  }

  async function handleResolve(req, res, baseUrl) {
    requireUser(req);
    const body = await readJsonBody(req);
    const videoId = String(body.videoId || '').trim();
    if (!VIDEO_ID_REGEX.test(videoId)) {
      throw new HttpError(400, 'A valid videoId is required.');
    }
    const stream = await ytClient.resolveAudioStream(videoId);
    cacheStream(videoId, stream);

    if (stream.isHLS) {
      // HLS segments cannot be proxied simply; hand back the manifest URL and its headers.
      sendJson(res, 200, { stream });
      return;
    }
    const mediaToken = issueMediaToken(videoId);
    sendJson(res, 200, {
      stream: {
        ...stream,
        url: `${baseUrl}/api/ytmusic/stream/${encodeURIComponent(videoId)}`,
        headers: { Authorization: `Bearer ${mediaToken}` },
      },
    });
  }

  async function handleStream(req, res, videoId) {
    // Authorization: Bearer only — never accept JWTs in query strings (`BUG-35`).
    const token = getBearerToken(req);
    const payload = verifyToken(token, config.jwtSecret);
    if (!payload || payload.typ !== 'media' || payload.vid !== videoId) {
      throw new HttpError(401, 'Invalid or expired media token.');
    }

    let safeRange = null;
    if (req.headers.range !== undefined) {
      const rawRange = String(req.headers.range).trim();
      if (!RANGE_HEADER_REGEX.test(rawRange)) {
        throw new HttpError(400, 'Invalid Range header.');
      }
      safeRange = rawRange;
    }

    async function getStream(forceFresh) {
      const cached = streamCache.get(videoId);
      if (!forceFresh && cached && cached.expiresAt > Date.now()) return cached.stream;
      const stream = await ytClient.resolveAudioStream(videoId);
      cacheStream(videoId, stream);
      return stream;
    }

    // Header-only 30s timeout + client-disconnect abort controller so long songs never abort at 30s (`BUG-32`).
    const abortController = new AbortController();
    const onDisconnect = () => abortController.abort();
    req.on('close', onDisconnect);
    res.on('close', onDisconnect);

    let upstream;
    let stream;
    try {
      for (let attempt = 0; attempt < 2; attempt += 1) {
        stream = await getStream(attempt > 0);
        if (stream.isHLS) throw new HttpError(502, 'Only an HLS stream is available for this track.');
        const headers = { ...stream.headers };
        if (safeRange) headers.Range = safeRange;
        const headerTimer = setTimeout(() => abortController.abort(), 30000);
        try {
          upstream = await streamFetch(stream.url, { headers, signal: abortController.signal });
        } finally {
          clearTimeout(headerTimer);
        }
        if (upstream.ok || upstream.status === 206) break;
      }
      if (!upstream || !(upstream.ok || upstream.status === 206) || !upstream.body) {
        throw new HttpError(502, `Audio source returned HTTP ${upstream ? upstream.status : 'error'}.`);
      }

      const outHeaders = {
        'Content-Type': upstream.headers.get('content-type') || stream.mimeType || 'audio/mp4',
        'Accept-Ranges': 'bytes',
        'Cache-Control': 'no-store',
      };
      for (const name of ['content-length', 'content-range']) {
        const value = upstream.headers.get(name);
        if (value) outHeaders[name] = value;
      }
      res.writeHead(upstream.status, outHeaders);
      try {
        await pipeline(Readable.fromWeb(upstream.body), res);
      } catch (pipeError) {
        if (!abortController.signal.aborted && pipeError?.code !== 'ERR_STREAM_PREMATURE_CLOSE') {
          throw pipeError;
        }
      }
    } finally {
      req.off('close', onDisconnect);
      res.off('close', onDisconnect);
    }
  }

  async function route(req, res) {
    const url = new URL(req.url, 'http://localhost');
    const path = url.pathname;
    const method = req.method || 'GET';
    const rawForwarded = String(req.headers['x-forwarded-proto'] || '').split(',')[0].trim().toLowerCase();
    const proto = config.trustProxy && (rawForwarded === 'https' || rawForwarded === 'http') ? rawForwarded : 'http';
    const safeHost = sanitizeHostHeader(req.headers.host);
    const baseUrl = config.publicBaseUrl || `${proto}://${safeHost}`;

    if (method === 'GET' && path === '/healthz') {
      sendJson(res, 200, { ok: true });
      return;
    }

    if (method === 'POST' && path === '/api/auth/register') return handleRegister(req, res);
    if (method === 'POST' && path === '/api/auth/login') return handleLogin(req, res);

    if (method === 'GET' && path === '/api/auth/me') {
      const user = requireUser(req);
      sendJson(res, 200, { user: publicUser(user) });
      return;
    }

    if (method === 'GET' && path === '/api/ytmusic/search') {
      requireUser(req);
      const q = url.searchParams.get('q') || '';
      sendJson(res, 200, { tracks: await ytClient.searchSongs(q) });
      return;
    }

    if (method === 'GET' && path === '/api/ytmusic/home') {
      requireUser(req);
      sendJson(res, 200, { shelves: await ytClient.fetchHomeShelves() });
      return;
    }

    if (method === 'GET' && path === '/api/ytmusic/radio') {
      requireUser(req);
      const videoId = (url.searchParams.get('videoId') || '').trim();
      if (!VIDEO_ID_REGEX.test(videoId)) throw new HttpError(400, 'A valid videoId is required.');
      sendJson(res, 200, { tracks: await ytClient.fetchUpNextRadio(videoId) });
      return;
    }

    if (method === 'POST' && path === '/api/ytmusic/resolve') return handleResolve(req, res, baseUrl);

    const streamMatch = path.match(/^\/api\/ytmusic\/stream\/([A-Za-z0-9_-]{6,20})$/);
    if (method === 'GET' && streamMatch) return handleStream(req, res, streamMatch[1]);

    if (method === 'POST' && path === '/api/spotify/import') {
      requireUser(req);
      const body = await readJsonBody(req);
      const result = await spotifyFetch(String(body.url || ''));
      sendJson(res, 200, result);
      return;
    }

    throw new HttpError(404, 'Not found.');
  }

  const server = http.createServer(async (req, res) => {
    try {
      await route(req, res);
    } catch (error) {
      const isClientSafeError =
        error instanceof HttpError ||
        error instanceof YouTubeMusicError ||
        error instanceof SpotifyImportError ||
        error?.name === 'YouTubeMusicError' ||
        error?.name === 'SpotifyImportError';
      const status = isClientSafeError && Number.isInteger(error?.status)
        ? error.status
        : 500;
      const clientMessage = isClientSafeError
        ? (error.message || 'Server error.')
        : 'Internal server error.';
      if (!res.headersSent) {
        sendJson(res, status, { error: clientMessage });
      } else {
        res.destroy();
      }
      if (status >= 500 && !(error instanceof YouTubeMusicError) && !(error instanceof SpotifyImportError)) {
        console.error('[rechord]', error);
      }
    }
  });

  server.on('close', () => db.close());
  return server;
}
