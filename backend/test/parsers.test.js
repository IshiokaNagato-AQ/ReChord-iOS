// ReChord backend — GNU GPL-3.0

import test from 'node:test';
import assert from 'node:assert/strict';
import {
  parseSearchResponse,
  parseHomeResponse,
  parseUpNextResponse,
  parsePlayerResponse,
  parseDurationString,
  extractBestThumbnailURL,
  STREAM_CLIENTS,
} from '../src/ytmusic.js';
import { parseSpotifyURL, parseEmbedHTML } from '../src/spotify.js';

test('parseDurationString handles mm:ss and hh:mm:ss', () => {
  assert.equal(parseDurationString('3:45'), 225);
  assert.equal(parseDurationString('1:02:03'), 3723);
  assert.equal(parseDurationString('nope'), null);
  assert.equal(parseDurationString(null), null);
});

test('extractBestThumbnailURL upgrades googleusercontent thumbnails', () => {
  const url = extractBestThumbnailURL({
    thumbnails: [
      { width: 60, url: 'https://lh3.googleusercontent.com/abc=w60-h60' },
      { width: 120, url: 'https://lh3.googleusercontent.com/abc=w120-h120' },
    ],
  });
  assert.equal(url, 'https://lh3.googleusercontent.com/abc=w544-h544-l90-rj');
});

test('parseSearchResponse builds online Track objects', () => {
  const json = {
    contents: {
      musicResponsiveListItemRenderer: {
        playlistItemData: { videoId: 'abc123XYZ_-' },
        flexColumns: [
          {
            musicResponsiveListItemFlexColumnRenderer: {
              text: { runs: [{ text: 'Song Title' }] },
            },
          },
          {
            musicResponsiveListItemFlexColumnRenderer: {
              text: {
                runs: [
                  { text: 'Artist Name' },
                  { text: ' • ' },
                  { text: 'Album Name' },
                  { text: ' • ' },
                  { text: '4:05' },
                ],
              },
            },
          },
        ],
        thumbnail: { thumbnails: [{ width: 100, url: 'https://i.ytimg.com/vi/abc/hq.jpg' }] },
      },
    },
  };
  const tracks = parseSearchResponse(json);
  assert.equal(tracks.length, 1);
  const track = tracks[0];
  assert.equal(track.youtubeVideoId, 'abc123XYZ_-');
  assert.equal(track.title, 'Song Title');
  assert.equal(track.artist, 'Artist Name');
  assert.equal(track.album, 'Album Name');
  assert.equal(track.durationSeconds, 245);
  assert.equal(track.relativePath, 'ytm://abc123XYZ_-');
  assert.equal(track.format, 'm4a');
  assert.deepEqual(track.gapless, {
    encoderDelayFrames: 0,
    encoderPaddingFrames: 0,
    originalSampleCount: null,
  });
  assert.equal(typeof track.dateAdded, 'number');
});

test('parseHomeResponse returns shelves with deduplicated tracks', () => {
  const makeItem = (videoId, title) => ({
    musicResponsiveListItemRenderer: {
      videoId,
      flexColumns: [
        { musicResponsiveListItemFlexColumnRenderer: { text: { runs: [{ text: title }] } } },
        { musicResponsiveListItemFlexColumnRenderer: { text: { runs: [{ text: 'Artist' }, { text: '2:00' }] } } },
      ],
    },
  });
  const json = {
    contents: {
      musicCarouselShelfRenderer: {
        header: { musicCarouselShelfBasicHeaderRenderer: { title: { runs: [{ text: 'Quick Picks' }] } } },
        contents: [makeItem('vidAAAAAA1', 'One'), makeItem('vidAAAAAA1', 'One'), makeItem('vidAAAAAA2', 'Two')],
      },
    },
  };
  const shelves = parseHomeResponse(json);
  assert.equal(shelves.length, 1);
  assert.equal(shelves[0].title, 'Quick Picks');
  assert.equal(shelves[0].tracks.length, 2);
});

test('parseUpNextResponse excludes the current video', () => {
  const json = {
    a: {
      playlistPanelVideoRenderer: {
        videoId: 'current0001',
        title: { runs: [{ text: 'Current' }] },
        longBylineText: { runs: [{ text: 'Artist' }] },
        lengthText: { simpleText: '3:00' },
      },
    },
    b: {
      playlistPanelVideoRenderer: {
        videoId: 'next000001',
        title: { runs: [{ text: 'Next Song' }] },
        longBylineText: { runs: [{ text: 'Artist' }, { text: 'Album' }] },
        lengthText: { simpleText: '2:30' },
      },
    },
  };
  const tracks = parseUpNextResponse(json, 'current0001');
  assert.equal(tracks.length, 1);
  assert.equal(tracks[0].title, 'Next Song');
  assert.equal(tracks[0].artist, 'Artist');
  assert.equal(tracks[0].album, 'Album');
  assert.equal(tracks[0].durationSeconds, 150);
});

test('parsePlayerResponse prefers highest bitrate audio/mp4 adaptive format', () => {
  const json = {
    streamingData: {
      adaptiveFormats: [
        { url: 'https://x/low', mimeType: 'audio/mp4; codecs="mp4a.40.2"', bitrate: 64000 },
        { url: 'https://x/webm', mimeType: 'audio/webm; codecs="opus"', bitrate: 160000 },
        { url: 'https://x/high', mimeType: 'audio/mp4; codecs="mp4a.40.2"', bitrate: 256000, audioSampleRate: '44100' },
      ],
    },
  };
  const stream = parsePlayerResponse(json, STREAM_CLIENTS[0]);
  assert.equal(stream.url, 'https://x/high');
  assert.equal(stream.bitrateKbps, 256);
  assert.equal(stream.sampleRateHz, 44100);
  assert.equal(stream.isHLS, false);
  assert.equal(stream.clientName, 'IOS');
});

test('parsePlayerResponse falls back to HLS manifest', () => {
  const stream = parsePlayerResponse(
    { streamingData: { hlsManifestUrl: 'https://x/manifest.m3u8' } },
    STREAM_CLIENTS[0]
  );
  assert.equal(stream.isHLS, true);
  assert.equal(stream.mimeType, 'application/vnd.apple.mpegurl');
});

test('parseSpotifyURL accepts track, album, playlist and intl paths', () => {
  assert.deepEqual(parseSpotifyURL('https://open.spotify.com/track/abc123'), { kind: 'track', id: 'abc123' });
  assert.deepEqual(parseSpotifyURL('https://open.spotify.com/intl-de/playlist/xyz'), { kind: 'playlist', id: 'xyz' });
  assert.equal(parseSpotifyURL('https://example.com/track/abc'), null);
  assert.equal(parseSpotifyURL('not a url'), null);
});

test('parseEmbedHTML reads a playlist trackList', () => {
  const nextData = {
    props: {
      pageProps: {
        state: {
          data: {
            entity: {
              name: 'My Playlist',
              trackList: [
                { title: 'First', subtitle: 'Artist A', duration: 180000 },
                { title: 'Second', subtitle: 'Artist B', duration: 0 },
              ],
            },
          },
        },
      },
    },
  };
  const html = `<html><body><script id="__NEXT_DATA__" type="application/json">${JSON.stringify(nextData)}</script></body></html>`;
  const result = parseEmbedHTML(html);
  assert.equal(result.collectionTitle, 'My Playlist');
  assert.equal(result.tracks.length, 2);
  assert.equal(result.tracks[0].artist, 'Artist A');
  assert.equal(result.tracks[0].durationSeconds, 180);
});

test('parseEmbedHTML reads a single track entity', () => {
  const nextData = {
    props: {
      pageProps: {
        state: {
          data: {
            entity: {
              name: 'Single Song',
              artists: [{ name: 'One' }, { name: 'Two' }],
              duration: 200000,
            },
          },
        },
      },
    },
  };
  const html = `<script id="__NEXT_DATA__">${JSON.stringify(nextData)}</script>`;
  const result = parseEmbedHTML(html);
  assert.equal(result.tracks.length, 1);
  assert.equal(result.tracks[0].artist, 'One, Two');
  assert.equal(result.tracks[0].durationSeconds, 200);
});
