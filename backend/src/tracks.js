// ReChord backend — GNU GPL-3.0

import crypto from 'node:crypto';

const SWIFT_REFERENCE_EPOCH_OFFSET = 978_307_200; // seconds between 1970 and 2001

/**
 * Builds a JSON object with the exact shape of the Swift `Track` Codable struct,
 * so the iOS app can decode online tracks without a separate DTO.
 */
export function makeOnlineTrack({
  videoId,
  title,
  artist,
  album,
  durationSeconds = 0,
  artworkURL = null,
  bitrateKbps = null,
  sampleRateHz = null,
}) {
  return {
    id: crypto.randomUUID(),
    bookmarkData: '',
    folderBookmarkId: null,
    relativePath: `ytm://${videoId}`,
    fileName: `${videoId}.m4a`,
    format: 'm4a',
    title,
    artist,
    album,
    albumArtist: null,
    trackNumber: null,
    discNumber: null,
    year: null,
    genre: null,
    durationSeconds: durationSeconds || 0,
    sampleRateHz,
    bitDepth: null,
    channels: null,
    bitrateKbps,
    artworkFileName: null,
    artworkURLString: artworkURL || null,
    youtubeVideoId: videoId,
    replayGain: null,
    gapless: { encoderDelayFrames: 0, encoderPaddingFrames: 0, originalSampleCount: null },
    embeddedLyrics: null,
    dateAdded: Date.now() / 1000 - SWIFT_REFERENCE_EPOCH_OFFSET,
  };
}

export function makeShelf({ id, title, tracks }) {
  return { id: id || crypto.randomUUID(), title, tracks };
}
