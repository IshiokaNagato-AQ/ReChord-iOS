// ReChord backend — GNU GPL-3.0

import test from 'node:test';
import assert from 'node:assert/strict';
import { createServer } from '../src/app.js';

function makeFakeYouTube() {
  const track = (videoId, title) => ({
    id: 'id-' + videoId,
    bookmarkData: '',
    folderBookmarkId: null,
    relativePath: `ytm://${videoId}`,
    fileName: `${videoId}.m4a`,
    format: 'm4a',
    title,
    artist: 'Fake Artist',
    album: 'Fake Album',
    albumArtist: null,
    trackNumber: null,
    discNumber: null,
    year: null,
    genre: null,
    durationSeconds: 120,
    sampleRateHz: null,
    bitDepth: null,
    channels: null,
    bitrateKbps: null,
    artworkFileName: null,
    artworkURLString: null,
    youtubeVideoId: videoId,
    replayGain: null,
    gapless: { encoderDelayFrames: 0, encoderPaddingFrames: 0, originalSampleCount: null },
    embeddedLyrics: null,
    dateAdded: 0,
  });
  return {
    async searchSongs(query) {
      return [track('vidSEARCH1', 'Result for ' + query)];
    },
    async fetchHomeShelves() {
      return [{ id: 'shelf-1', title: 'Home', tracks: [track('vidHOME001', 'Home Song')] }];
    },
    async fetchUpNextRadio(videoId) {
      return [track('vidRADIO01', 'Radio after ' + videoId)];
    },
    async resolveAudioStream(videoId) {
      return {
        url: `https://upstream.example/${videoId}.m4a`,
        headers: { 'User-Agent': 'test-agent' },
        mimeType: 'audio/mp4',
        bitrateKbps: 128,
        sampleRateHz: 44100,
        clientName: 'IOS',
        isHLS: false,
      };
    },
  };
}

async function startTestServer(overrides = {}) {
  const server = createServer({
    jwtSecret: 'unit-test-secret-0123456789',
    ytClient: makeFakeYouTube(),
    spotifyFetch: async () => ({
      collectionTitle: 'Fake List',
      tracks: [{ id: '0-A', title: 'A', artist: 'B', durationSeconds: 1 }],
    }),
    fetchImpl: async (url, init) => {
      const range = init.headers.Range;
      if (range) {
        return new Response(Buffer.from('abcd'), {
          status: 206,
          headers: { 'content-type': 'audio/mp4', 'content-length': '2', 'content-range': 'bytes 0-1/4' },
        });
      }
      return new Response(Buffer.from('abcd'), {
        status: 200,
        headers: { 'content-type': 'audio/mp4', 'content-length': '4' },
      });
    },
    ...overrides,
  });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const { port } = server.address();
  return {
    server,
    base: `http://127.0.0.1:${port}`,
    close: () => new Promise((resolve) => server.close(resolve)),
  };
}

async function api(base, path, { method = 'GET', token, body } = {}) {
  const headers = {};
  if (token) headers.Authorization = `Bearer ${token}`;
  if (body) headers['Content-Type'] = 'application/json';
  const response = await fetch(base + path, {
    method,
    headers,
    body: body ? JSON.stringify(body) : undefined,
  });
  const data = await response.json().catch(() => null);
  return { status: response.status, data };
}

test('health check works without auth', async () => {
  const ctx = await startTestServer();
  try {
    const res = await api(ctx.base, '/healthz');
    assert.equal(res.status, 200);
    assert.equal(res.data.ok, true);
  } finally {
    await ctx.close();
  }
});

test('register, login and /me flow', async () => {
  const ctx = await startTestServer();
  try {
    const bad = await api(ctx.base, '/api/auth/register', {
      method: 'POST',
      body: { email: 'bad', password: 'short' },
    });
    assert.equal(bad.status, 400);

    const reg = await api(ctx.base, '/api/auth/register', {
      method: 'POST',
      body: { email: 'Friend@Example.com', password: 'password123', displayName: 'Friend' },
    });
    assert.equal(reg.status, 201);
    assert.ok(reg.data.token);
    assert.equal(reg.data.user.email, 'friend@example.com');
    assert.equal(reg.data.user.displayName, 'Friend');
    assert.equal(JSON.stringify(reg.data).includes('password'), false);

    const dup = await api(ctx.base, '/api/auth/register', {
      method: 'POST',
      body: { email: 'friend@example.com', password: 'password123' },
    });
    assert.equal(dup.status, 409);

    const wrong = await api(ctx.base, '/api/auth/login', {
      method: 'POST',
      body: { email: 'friend@example.com', password: 'wrongpass' },
    });
    assert.equal(wrong.status, 401);

    const login = await api(ctx.base, '/api/auth/login', {
      method: 'POST',
      body: { email: 'friend@example.com', password: 'password123' },
    });
    assert.equal(login.status, 200);

    const me = await api(ctx.base, '/api/auth/me', { token: login.data.token });
    assert.equal(me.status, 200);
    assert.equal(me.data.user.email, 'friend@example.com');

    const unauth = await api(ctx.base, '/api/auth/me');
    assert.equal(unauth.status, 401);
  } finally {
    await ctx.close();
  }
});

test('music endpoints require login and proxy audio with a media token', async () => {
  const ctx = await startTestServer();
  try {
    const noAuth = await api(ctx.base, '/api/ytmusic/search?q=test');
    assert.equal(noAuth.status, 401);

    const reg = await api(ctx.base, '/api/auth/register', {
      method: 'POST',
      body: { email: 'a@b.co', password: 'password123' },
    });
    const token = reg.data.token;

    const search = await api(ctx.base, '/api/ytmusic/search?q=hello', { token });
    assert.equal(search.status, 200);
    assert.equal(search.data.tracks[0].title, 'Result for hello');

    const home = await api(ctx.base, '/api/ytmusic/home', { token });
    assert.equal(home.status, 200);
    assert.equal(home.data.shelves[0].tracks[0].youtubeVideoId, 'vidHOME001');

    const radio = await api(ctx.base, '/api/ytmusic/radio?videoId=vidHOME001', { token });
    assert.equal(radio.status, 200);
    assert.equal(radio.data.tracks[0].title, 'Radio after vidHOME001');

    const resolved = await api(ctx.base, '/api/ytmusic/resolve', {
      method: 'POST',
      token,
      body: { videoId: 'vidHOME001' },
    });
    assert.equal(resolved.status, 200);
    const stream = resolved.data.stream;
    assert.match(stream.url, /\/api\/ytmusic\/stream\/vidHOME001$/);
    assert.match(stream.headers.Authorization, /^Bearer /);

    const streamResponse = await fetch(stream.url, { headers: stream.headers });
    assert.equal(streamResponse.status, 200);
    assert.equal(await streamResponse.text(), 'abcd');

    const rangeResponse = await fetch(stream.url, {
      headers: { ...stream.headers, Range: 'bytes=0-1' },
    });
    assert.equal(rangeResponse.status, 206);
    assert.equal(rangeResponse.headers.get('content-range'), 'bytes 0-1/4');

    const noMediaToken = await fetch(stream.url);
    assert.equal(noMediaToken.status, 401);

    const spotify = await api(ctx.base, '/api/spotify/import', {
      method: 'POST',
      token,
      body: { url: 'https://open.spotify.com/playlist/abc' },
    });
    assert.equal(spotify.status, 200);
    assert.equal(spotify.data.collectionTitle, 'Fake List');

    const badResolve = await api(ctx.base, '/api/ytmusic/resolve', {
      method: 'POST',
      token,
      body: { videoId: '' },
    });
    assert.equal(badResolve.status, 400);
  } finally {
    await ctx.close();
  }
});

test('errors from upstream return their status code and JSON error', async () => {
  const ctx = await startTestServer({
    spotifyFetch: async () => {
      const error = new Error('Please paste a valid open.spotify.com link.');
      error.name = 'SpotifyImportError';
      error.status = 400;
      throw error;
    },
  });
  try {
    const reg = await api(ctx.base, '/api/auth/register', {
      method: 'POST',
      body: { email: 'c@d.co', password: 'password123' },
    });
    const res = await api(ctx.base, '/api/spotify/import', {
      method: 'POST',
      token: reg.data.token,
      body: { url: 'https://open.spotify.com/playlist/x' },
    });
    assert.equal(res.status, 400);
    assert.match(res.data.error, /spotify/i);
  } finally {
    await ctx.close();
  }
});

test('security hardening: rejects missing jwtSecret, query media tokens, invalid radio videoId, and auth floods', async () => {
  assert.throws(() => createServer({}), /jwtSecret/i);

  const ctx = await startTestServer({ authRateLimitMax: 3 });
  try {
    const reg = await api(ctx.base, '/api/auth/register', {
      method: 'POST',
      body: { email: 'sec@example.com', password: 'password123' },
    });
    assert.equal(reg.status, 201);
    const token = reg.data.token;

    // Invalid radio videoId must return 400 (BUG-35)
    const badRadio = await api(ctx.base, '/api/ytmusic/radio?videoId=bad/id!', { token });
    assert.equal(badRadio.status, 400);

    // Query-string ?token= must NOT authenticate stream proxy (BUG-35)
    const resolved = await api(ctx.base, '/api/ytmusic/resolve', {
      method: 'POST',
      token,
      body: { videoId: 'vidHOME001' },
    });
    const mediaToken = resolved.data.stream.headers.Authorization.replace('Bearer ', '');
    const queryTokenRes = await fetch(`${resolved.data.stream.url}?token=${encodeURIComponent(mediaToken)}`);
    assert.equal(queryTokenRes.status, 401);

    // Per-IP auth rate limiting (BUG-34): 2nd & 3rd attempts allowed, 4th returns 429
    const login2 = await api(ctx.base, '/api/auth/login', {
      method: 'POST',
      body: { email: 'missing@example.com', password: 'password123' },
    });
    assert.equal(login2.status, 401);
    const login3 = await api(ctx.base, '/api/auth/login', {
      method: 'POST',
      body: { email: 'missing@example.com', password: 'password123' },
    });
    assert.equal(login3.status, 401);
    const login4 = await api(ctx.base, '/api/auth/login', {
      method: 'POST',
      body: { email: 'missing@example.com', password: 'password123' },
    });
    assert.equal(login4.status, 429);
  } finally {
    await ctx.close();
  }
});
