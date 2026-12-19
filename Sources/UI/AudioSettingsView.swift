// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import SwiftUI
import UIKit

struct AudioSettingsView: View {
    let libraryStore: LibraryStore
    let playback: PlaybackController
    @State private var appLog = AppLog.shared
    @State private var ytAuth = YouTubeAuthStore.shared
    @State private var showYouTubeLogin = false
    @State private var copiedLogs = false

    private var appVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.2.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "2"
        return "v\(version) (\(build))"
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Active CoreAudio Output") {
                    LabeledContent("Output Route", value: playback.audioSnapshot.routeSummary)
                    LabeledContent("Actual Sample Rate", value: playback.audioSnapshot.formattedSampleRate)
                    LabeledContent("Channels", value: playback.audioSnapshot.formattedChannels)
                    LabeledContent("IO Buffer", value: playback.audioSnapshot.formattedBufferDuration)
                    Button("Refresh Audio Route") {
                        playback.refreshAudioSnapshot()
                    }
                }

                Section("Imported Folders (\(libraryStore.folders.count))") {
                    if libraryStore.folders.isEmpty {
                        Text("No folders linked yet. Import a folder from the Library tab.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(libraryStore.folders) { folder in
                            HStack {
                                Label(folder.displayName, systemImage: "folder.fill")
                                Spacer()
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    libraryStore.removeFolder(folder)
                                } label: {
                                    Label("Remove", systemImage: "trash")
                                }
                            }
                        }
                        Button {
                            Task { await libraryStore.rescanFolders() }
                        } label: {
                            Label("Rescan All Folders", systemImage: "arrow.clockwise")
                        }
                    }
                }

                Section("YouTube Music Account") {
                    if ytAuth.isSignedIn {
                        LabeledContent("Status", value: "Signed in")
                        Button(role: .destructive) {
                            ytAuth.signOut()
                        } label: {
                            Label("Sign Out of YouTube", systemImage: "rectangle.portrait.and.arrow.right")
                        }
                    } else {
                        Text("Optional. Sign in with an 18+ Google account to play age-restricted or explicit tracks.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button {
                            showYouTubeLogin = true
                        } label: {
                            Label("Sign In to YouTube", systemImage: "person.crop.circle.badge.plus")
                        }
                    }
                }

                Section("Diagnostics Log (\(appLog.entries.count))") {
                    HStack {
                        Button {
                            UIPasteboard.general.string = appLog.formattedExport
                            copiedLogs = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                                copiedLogs = false
                            }
                        } label: {
                            Label(copiedLogs ? "Copied!" : "Copy Log", systemImage: copiedLogs ? "checkmark" : "doc.on.doc")
                        }
                        .disabled(appLog.entries.isEmpty)

                        Spacer()

                        Button(role: .destructive) {
                            appLog.clear()
                        } label: {
                            Label("Clear", systemImage: "trash")
                        }
                        .disabled(appLog.entries.isEmpty)
                    }

                    if appLog.entries.isEmpty {
                        Text("No log entries yet. Play a track to record stream and playback diagnostics.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ScrollView(.vertical) {
                            Text(appLog.entries.joined(separator: "\n"))
                                .font(.system(.caption2, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                        .frame(maxHeight: 240)
                    }
                }

                Section("About & License") {
                    LabeledContent("Build", value: appVersion)
                    LabeledContent("Device", value: "\(UIDevice.current.model) · \(UIDevice.current.systemName) \(UIDevice.current.systemVersion)")
                    LabeledContent("License", value: "GNU GPL-3.0")
                    Text("Inspired by ReChord (dabestakoh/ReChord), built on BitChord (kushagrasinghx/BitChord), with credits to Mochy Music and Auris.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Audio & Settings")
            .safeAreaInset(edge: .bottom) {
                Color.clear.frame(height: playback.currentTrack == nil ? 0 : 76)
            }
            .sheet(isPresented: $showYouTubeLogin) {
                YouTubeWebLoginSheet()
            }
        }
    }
}
