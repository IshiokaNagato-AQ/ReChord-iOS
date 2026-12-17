// ReChord backend — GNU GPL-3.0

import http from 'node:http';
import { Readable } from 'node:stream';
import { openDatabase, publicUser } from './db.js';
import {
  hashPassword,
  verifyPassword,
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

export function createServer(options = {}) {
  const config = {
    jwtSecret: 'test-secret-test-secret',
    tokenTtlSeconds: 60 * 60 * 24 * 30,
    mediaTokenTtlSeconds: 60 * 60 * 6,
    dbPath: ':memory:',
    publicBaseUrl: '',
    ...options,
  };
  const db = openDatabase(config.dbPath);
  const ytClient = options.ytClient || new YouTubeMusicClient();
  const spotifyFetch = options.spotifyFetch || ((url) => fetchSpotifyMetadata(url));
  const streamFetch = options.fetchImpl || fetch;

  // videoId -> { stream, expiresAt }
  const streamCache = new Map();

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
    const user = db.createUser({ email, passwordHash: hashPassword(password), displayName });
    sendJson(res, 201, { token: issueUserToken(user), user: publicUser(user) });
  }

  async function handleLogin(req, res) {
    const body = await readJsonBody(req);
    const email = normalizeEmail(body.email);
    const user = db.findUserByEmail(email);
    if (!user || !verifyPassword(String(body.password || ''), user.password_hash)) {
      throw new HttpError(401, 'Wrong email or password.');
    }
    sendJson(res, 200, { token: issueUserToken(user), user: publicUser(user) });
  }

  async function handleResolve(req, res, baseUrl) {
    requireUser(req);
    const body = await readJsonBody(req);
    const videoId = String(body.videoId || '').trim();
    if (!/^[A-Za-z0-9_-]{6,20}$/.test(videoId)) {
      throw new HttpError(400, 'A valid videoId is required.');
    }
    const stream = await ytClient.resolveAudioStream(videoId);
    streamCache.set(videoId, { stream, expiresAt: Date.now() + 60 * 60 * 1000 });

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
    const token = getBearerToken(req) || new URL(req.url, 'http://localhost').searchParams.get('token') || '';
    const payload = verifyToken(token, config.jwtSecret);
    if (!payload || payload.typ !== 'media' || payload.vid !== videoId) {
      throw new HttpError(401, 'Invalid or expired media token.');
    }

    async function getStream(forceFresh) {
      const cached = streamCache.get(videoId);
      if (!forceFresh && cached && cached.expiresAt > Date.now()) return cached.stream;
      const stream = await ytClient.resolveAudioStream(videoId);
      streamCache.set(videoId, { stream, expiresAt: Date.now() + 60 * 60 * 1000 });
      return stream;
    }

    let upstream;
    let stream;
    for (let attempt = 0; attempt < 2; attempt += 1) {
      stream = await getStream(attempt > 0);
      if (stream.isHLS) throw new HttpError(502, 'Only an HLS stream is available for this track.');
      const headers = { ...stream.headers };
      if (req.headers.range) headers.Range = req.headers.range;
      upstream = await streamFetch(stream.url, { headers, signal: AbortSignal.timeout(30000) });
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
    Readable.fromWeb(upstream.body).pipe(res);
  }

  async function route(req, res) {
    const url = new URL(req.url, 'http://localhost');
    const path = url.pathname;
    const method = req.method || 'GET';
    const forwardedProto = (req.headers['x-forwarded-proto'] || 'http').split(',')[0].trim();
    const baseUrl = config.publicBaseUrl || `${forwardedProto}://${req.headers.host || 'localhost'}`;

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
      if (!videoId) throw new HttpError(400, 'videoId is required.');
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
      const status = Number.isInteger(error?.status) ? error.status : 500;
      if (!res.headersSent) {
        sendJson(res, status, { error: error.message || 'Server error.' });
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
