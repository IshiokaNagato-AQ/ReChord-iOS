// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import SwiftUI

struct MiniPlayerBar: View {
    let libraryStore: LibraryStore
    let playback: PlaybackController
    let onTap: () -> Void

    var body: some View {
        if let track = playback.currentTrack {
            HStack(spacing: 12) {
                ArtworkView(
                    image: libraryStore.artworkImage(for: track.artworkFileName),
                    remoteURL: track.remoteArtworkURL,
                    cornerRadius: 8
                )
                .frame(width: 42, height: 42)

                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(playback.isLoadingStream ? "Connecting stream…" : track.artist)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                if playback.isLoadingStream {
                    ProgressView()
                        .frame(width: 36, height: 36)
                } else {
                    Button {
                        playback.togglePlayPause()
                    } label: {
                        Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                            .font(.title3)
                            .frame(width: 36, height: 36)
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    playback.nextTrack()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.subheadline)
                        .frame(width: 32, height: 36)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(.white.opacity(0.12), lineWidth: 0.75)
            )
            .shadow(color: .black.opacity(0.35), radius: 12, y: 6)
            .contentShape(Rectangle())
            .onTapGesture(perform: onTap)
            .padding(.horizontal, 12)
            .padding(.bottom, 6)
        }
    }
}

struct NowPlayingView: View {
    let libraryStore: LibraryStore
    let playback: PlaybackController
    @Environment(\.dismiss) private var dismiss

    @State private var isScrubbing = false
    @State private var scrubValue: Double = 0
    @State private var showingAudioSheet = false

    private var displayedTime: Double {
        isScrubbing ? scrubValue : playback.currentTimeSeconds
    }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.12, green: 0.11, blue: 0.24),
                    Color(red: 0.05, green: 0.06, blue: 0.10),
                    Color(red: 0.03, green: 0.03, blue: 0.05),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            if let track = playback.currentTrack {
                VStack(spacing: 22) {
                    Capsule()
                        .fill(.white.opacity(0.28))
                        .frame(width: 38, height: 5)
                        .padding(.top, 10)

                    Spacer(minLength: 4)

                    ArtworkView(
                        image: libraryStore.artworkImage(for: track.artworkFileName),
                        remoteURL: track.remoteArtworkURL,
                        cornerRadius: 20
                    )
                    .aspectRatio(1, contentMode: .fit)
                    .frame(maxWidth: 340)
                    .scaleEffect(playback.isPlaying ? 1.0 : 0.94)
                    .shadow(color: .black.opacity(0.55), radius: 24, y: 14)
                    .animation(.spring(response: 0.35, dampingFraction: 0.78), value: playback.isPlaying)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(track.title)
                            .font(.title2.bold())
                            .lineLimit(1)
                        Text("\(track.artist) — \(track.album)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    // Audio pipeline transparency pill (source spec -> actual AVAudioSession output).
                    Button {
                        playback.refreshAudioSnapshot()
                        showingAudioSheet = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: track.isOnline ? "dot.radiowaves.left.and.right" : "waveform")
                                .font(.caption2.bold())
                            Text("\(sourceBadge(for: track))  →  \(playback.audioSnapshot.formattedSampleRate) · \(playback.audioSnapshot.portTypeDescription)")
                                .font(.caption2.weight(.medium))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.white.opacity(0.08), in: Capsule())
                        .foregroundStyle(.white.opacity(0.88))
                    }
                    .buttonStyle(.plain)

                    // Scrub bar
                    VStack(spacing: 6) {
                        Slider(
                            value: Binding(
                                get: { displayedTime },
                                set: { scrubValue = $0 }
                            ),
                            in: 0...max(1, playback.durationSeconds),
                            onEditingChanged: { editing in
                                isScrubbing = editing
                                if !editing {
                                    playback.seek(to: scrubValue)
                                }
                            }
                        )
                        .tint(.white)

                        HStack {
                            Text(TimeFormatting.mmss(displayedTime))
                            Spacer()
                            Text("-\(TimeFormatting.mmss(max(0, playback.durationSeconds - displayedTime)))")
                        }
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    }

                    // Transport controls
                    HStack(spacing: 28) {
                        Button {
                            playback.toggleShuffle()
                        } label: {
                            Image(systemName: "shuffle")
                                .font(.title3)
                                .foregroundStyle(playback.queue.isShuffled ? Color.accentColor : .secondary)
                        }

                        Button {
                            playback.previousTrack()
                        } label: {
                            Image(systemName: "backward.fill")
                                .font(.title2)
                        }

                        if playback.isLoadingStream {
                            ProgressView()
                                .scaleEffect(1.4)
                                .frame(width: 64, height: 64)
                        } else {
                            Button {
                                playback.togglePlayPause()
                            } label: {
                                Image(systemName: playback.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                                    .font(.system(size: 64))
                            }
                        }

                        Button {
                            playback.nextTrack()
                        } label: {
                            Image(systemName: "forward.fill")
                                .font(.title2)
                        }

                        Button {
                            playback.cycleRepeatMode()
                        } label: {
                            Image(systemName: playback.queue.repeatMode.systemImage)
                                .font(.title3)
                                .foregroundStyle(playback.queue.repeatMode == .off ? .secondary : Color.accentColor)
                        }
                    }
                    .foregroundStyle(.white)

                    if let err = playback.playbackError {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .multilineTextAlignment(.center)
                    }

                    Spacer(minLength: 10)
                }
                .padding(.horizontal, 24)
                .sheet(isPresented: $showingAudioSheet) {
                    AudioPipelineSheet(
                        track: track,
                        streamInfo: playback.activeStreamInfo,
                        snapshot: playback.audioSnapshot
                    )
                    .presentationDetents([.medium])
                }
            } else {
                VStack(spacing: 12) {
                    Text("Nothing Playing")
                        .font(.headline)
                    Button("Close") { dismiss() }
                }
            }
        }
    }

    private func sourceBadge(for track: Track) -> String {
        if let stream = playback.activeStreamInfo {
            if stream.isHLS {
                return "YouTube Music · HLS"
            }
            if let kbps = stream.bitrateKbps {
                return "YouTube Music · AAC \(kbps) kbps"
            }
            return "YouTube Music · AAC"
        }
        return track.qualitySummary
    }
}

private struct AudioPipelineSheet: View {
    let track: Track
    let streamInfo: ResolvedAudioStream?
    let snapshot: AudioSessionSnapshot

    var body: some View {
        NavigationStack {
            List {
                Section(track.isOnline ? "Online Stream" : "Source File") {
                    if let streamInfo {
                        LabeledContent("Source", value: "YouTube Music (\(streamInfo.clientName))")
                        LabeledContent("Transport", value: streamInfo.isHLS ? "HLS Manifest" : "Direct M4A/AAC")
                        if let kbps = streamInfo.bitrateKbps {
                            LabeledContent("Bitrate", value: "\(kbps) kbps")
                        }
                        if let sr = streamInfo.sampleRateHz {
                            LabeledContent("Stream Sample Rate", value: AudioSessionSnapshot.formatSampleRateHz(Double(sr)))
                        }
                    } else {
                        LabeledContent("Format", value: track.qualitySummary)
                        if let sr = track.sampleRateHz {
                            LabeledContent("Source Sample Rate", value: AudioSessionSnapshot.formatSampleRateHz(Double(sr)))
                        }
                        if let depth = track.bitDepth {
                            LabeledContent("Bit Depth", value: "\(depth)-bit")
                        }
                        if track.gapless.encoderDelayFrames > 0 || track.gapless.encoderPaddingFrames > 0 {
                            LabeledContent("Gapless Trim", value: "Delay \(track.gapless.encoderDelayFrames) / Pad \(track.gapless.encoderPaddingFrames) frames")
                        }
                    }
                }
                Section("Actual CoreAudio Output") {
                    LabeledContent("Route", value: snapshot.routeSummary)
                    LabeledContent("Actual Sample Rate", value: snapshot.formattedSampleRate)
                    LabeledContent("Channels", value: snapshot.formattedChannels)
                    LabeledContent("IO Buffer", value: snapshot.formattedBufferDuration)
                }
                Section {
                    Text("iOS treats preferred sample rate as a request. The rate above is read directly from AVAudioSession.sampleRate.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Audio Pipeline")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
