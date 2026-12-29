// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import SwiftUI
import UIKit

struct AudioSettingsView: View {
    let libraryStore: LibraryStore
    let playback: PlaybackController
    let spotify: SpotifyAccountStore
    @Environment(\.dismiss) private var dismiss

    @State private var appLog = AppLog.shared
    @State private var appearance = AppearanceSettings.shared
    @State private var ytAuth = YouTubeAuthStore.shared
    @State private var audioQualityPrefs = AudioQualityPreferences.shared
    @State private var losslessPrefs = LosslessPreferencesStore.shared
    @State private var downloadStore = DownloadStore.shared
    @State private var downloadManager = DownloadManager.shared
    @State private var downloadPrefs = DownloadPreferencesStore.shared
    @State private var showYouTubeLogin = false
    @State private var copiedLogs = false
    @State private var selectedLogCategory = "All"
    @State private var cacheUsage: AudioDiskCacheUsage?
    @State private var selectedCacheCapMB: Int = AudioDiskCache.shared.capMB
    @State private var prefetchEnabled: Bool = StreamPrefetcher.isEnabled()
    @State private var skipCachingFlac: Bool = AudioDiskCache.shared.skipCachingFlac
    @State private var isClearingCache = false
    @State private var isPurgingPartialCache = false
    @State private var showDeleteDownloadsConfirm = false
    @Environment(\.rechordPalette) private var palette

    private var logCategories: [String] {
        ["All"] + appLog.availableCategories
    }

    private var filteredLogEntries: [AppLogEntry] {
        appLog.filteredEntries(category: selectedLogCategory)
    }

    private var diagnosticsSectionTitle: String {
        if selectedLogCategory == "All" {
            return "Diagnostics Log (\(appLog.entries.count))"
        }
        return "Diagnostics Log (\(filteredLogEntries.count)/\(appLog.entries.count))"
    }

    private var appVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.3.4"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "7"
        return "v\(version) (\(build))"
    }

    private var qualitySourcesSummary: String {
        if losslessPrefs.enableLossless {
            return "FLAC \(losslessPrefs.flacQuality.shortBadge) · YT \(audioQualityPrefs.audioQuality.displayName)"
        }
        return "YouTube Music · \(audioQualityPrefs.audioQuality.displayName)"
    }

    private var formattedCacheUsageSummary: String {
        guard let usage = cacheUsage else { return "Calculating…" }
        if usage.totalBytes <= 0 && usage.entryCount == 0 {
            return "Empty"
        }
        let sizeText = ByteCountFormatter.string(fromByteCount: usage.totalBytes, countStyle: .file)
        let songCount = usage.fullyCachedCount
        let songLabel = songCount == 1 ? "1 song" : "\(songCount) songs"
        if usage.incompleteEntryCount > 0 {
            return "\(sizeText) · \(songLabel) + \(usage.incompleteEntryCount) partial"
        }
        return "\(sizeText) · \(songLabel)"
    }

    private var downloadSummary: DownloadStorageSummary {
        downloadStore.storageSummary()
    }

    private func formatCacheCapLabel(_ mb: Int) -> String {
        if mb == AudioDiskCache.unlimitedCapMB { return "Unlimited" }
        if mb <= 0 { return "Off" }
        if mb >= 1024 && mb % 1024 == 0 {
            return "\(mb / 1024) GB"
        }
        return "\(mb) MB"
    }

    private func refreshCacheUsage() {
        Task {
            let report = await AudioDiskCache.shared.usageReport()
            await MainActor.run {
                self.cacheUsage = report
                self.selectedCacheCapMB = report.capMB
            }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Streaming & Lossless") {
                    NavigationLink {
                        AudioQualitySourcesView()
                    } label: {
                        LabeledContent("Audio Quality & Sources", value: qualitySourcesSummary)
                    }
                    .accessibilityIdentifier("settings_audio_quality_sources")
                }

                Section {
                    LabeledContent("Downloaded Music", value: downloadSummary.formattedSummary)
                        .accessibilityIdentifier("settings_downloads_usage")

                    if let breakdown = downloadSummary.formatBreakdownText {
                        LabeledContent("Format Split", value: breakdown)
                    }

                    if downloadManager.inProgressCount > 0 {
                        LabeledContent("Active Queue", value: "\(downloadManager.inProgressCount) in progress")
                    }

                    Picker("Download Quality", selection: $downloadPrefs.quality) {
                        ForEach(DownloadQualityPreference.allCases) { option in
                            Text(option.displayName).tag(option)
                        }
                    }
                    .accessibilityIdentifier("settings_download_quality_picker")

                    Text(downloadPrefs.quality.storageHint)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Toggle(isOn: $downloadPrefs.wifiOnly) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Download Over Wi-Fi Only")
                            Text("Pauses manual downloads on cellular or Low Data Mode.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("settings_download_wifi_only_toggle")

                    Button(role: .destructive) {
                        showDeleteDownloadsConfirm = true
                    } label: {
                        Label("Delete All Downloads", systemImage: "trash")
                    }
                    .disabled(downloadStore.records.isEmpty)
                    .accessibilityIdentifier("settings_delete_all_downloads_button")
                } header: {
                    Text("Downloads")
                } footer: {
                    Text("Saved permanently in Files → On My iPhone → \(appearance.effectiveAppName) → Downloads (excluded from iCloud Backup). Promoting cached songs moves them here with zero duplication.")
                }

                Section {
                    LabeledContent("Cached Audio", value: formattedCacheUsageSummary)
                        .accessibilityIdentifier("settings_cache_usage")

                    Picker("Song Cache Limit", selection: $selectedCacheCapMB) {
                        ForEach(AudioDiskCache.supportedCapOptionsMB, id: \.self) { mb in
                            Text(formatCacheCapLabel(mb)).tag(mb)
                        }
                    }
                    .accessibilityIdentifier("settings_cache_cap_picker")
                    .onChange(of: selectedCacheCapMB) { _, newCap in
                        Task {
                            await AudioDiskCache.shared.setCapMB(newCap)
                            refreshCacheUsage()
                        }
                    }

                    Toggle(isOn: $prefetchEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Prefetch Next Track")
                            Text("Pre-resolves and caches the current & next track in the background for instant FLAC transitions.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("settings_prefetch_toggle")
                    .onChange(of: prefetchEnabled) { _, newVal in
                        StreamPrefetcher.setEnabled(newVal)
                    }

                    Toggle(isOn: $skipCachingFlac) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Skip Caching Lossless FLAC")
                            Text("Storage optimization: caches AAC streams only so small cache limits hold more songs. Manual FLAC downloads still work.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("settings_skip_cache_flac_toggle")
                    .onChange(of: skipCachingFlac) { _, newVal in
                        AudioDiskCache.shared.setSkipCachingFlac(newVal)
                    }

                    if (cacheUsage?.incompleteEntryCount ?? 0) > 0 {
                        Button {
                            guard !isPurgingPartialCache else { return }
                            isPurgingPartialCache = true
                            Task {
                                _ = await AudioDiskCache.shared.purgeIncompleteEntries(preservingActive: true)
                                let report = await AudioDiskCache.shared.usageReport()
                                await MainActor.run {
                                    self.cacheUsage = report
                                    self.isPurgingPartialCache = false
                                }
                            }
                        } label: {
                            Label(
                                isPurgingPartialCache ? "Purging Incomplete…" : "Purge Incomplete Cache (\(cacheUsage?.incompleteEntryCount ?? 0))",
                                systemImage: "sparkles"
                            )
                        }
                        .disabled(isPurgingPartialCache)
                    }

                    Button(role: .destructive) {
                        guard !isClearingCache else { return }
                        isClearingCache = true
                        Task {
                            await AudioDiskCache.shared.clearAll(preservingActive: true)
                            StreamUrlCache.shared.clear()
                            let report = await AudioDiskCache.shared.usageReport()
                            await MainActor.run {
                                self.cacheUsage = report
                                self.isClearingCache = false
                            }
                        }
                    } label: {
                        HStack {
                            Label(isClearingCache ? "Clearing Cache…" : "Clear Song Cache", systemImage: "trash")
                            if isClearingCache {
                                Spacer()
                                ProgressView().controlSize(.small)
                            }
                        }
                    }
                    .disabled(isClearingCache || ((cacheUsage?.totalBytes ?? 0) == 0 && (cacheUsage?.entryCount ?? 0) == 0))
                    .accessibilityIdentifier("settings_clear_cache_button")
                } header: {
                    Text("Song Cache")
                } footer: {
                    Text("Temporary automatic cache for streamed tracks. Incomplete stubs are evicted first when full. Clearing Song Cache preserves the playing track and never deletes permanent Downloads.")
                }
                .onAppear {
                    prefetchEnabled = StreamPrefetcher.isEnabled()
                    skipCachingFlac = AudioDiskCache.shared.skipCachingFlac
                    downloadStore.reconcileWithDisk()
                    refreshCacheUsage()
                }

                Section("Active CoreAudio Output") {
                    if let currentTrack = playback.currentTrack {
                        let indicator = AudioOutputIndicatorModel.resolve(
                            track: currentTrack,
                            streamInfo: playback.activeStreamInfo,
                            snapshot: playback.audioSnapshot,
                            isLoadingStream: playback.isLoadingStream
                        )
                        LabeledContent("Active Stream", value: indicator.sourcePillText)
                        LabeledContent("Signal Path", value: indicator.rateStatus.detailDescription)
                    }
                    LabeledContent("Output Route", value: playback.audioSnapshot.routeSummary)
                    LabeledContent("Actual Sample Rate", value: playback.audioSnapshot.formattedSampleRate)
                    LabeledContent("Channels", value: playback.audioSnapshot.formattedChannels)
                    LabeledContent("IO Buffer", value: playback.audioSnapshot.formattedBufferDuration)
                    Button("Refresh Audio Route") {
                        playback.refreshAudioSnapshot()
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

                Section("Spotify Account") {
                    if spotify.isConnected {
                        LabeledContent("Status", value: spotify.accountName ?? "Connected")
                        Button(role: .destructive) {
                            spotify.disconnect()
                        } label: {
                            Label("Disconnect Spotify", systemImage: "rectangle.portrait.and.arrow.right")
                        }
                    } else {
                        Text("Open Library → Spotify to sign in with Spotify, paste an sp_dc token, or import a public Spotify link.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Imported Folders (\(libraryStore.folders.count))") {
                    if libraryStore.folders.isEmpty {
                        Text("No folders linked yet. Import a folder from Library → Local Music.")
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

                Section {
                    HStack {
                        Text("App Name")
                        Spacer()
                        TextField(AppBranding.defaultInAppName, text: $appearance.customAppName)
                            .multilineTextAlignment(.trailing)
                            .autocorrectionDisabled()
                            .submitLabel(.done)
                            .accessibilityIdentifier("settings_custom_app_name_field")
                        if appearance.hasCustomAppName {
                            Button("Reset") {
                                appearance.resetAppName()
                            }
                            .font(.caption.weight(.semibold))
                            .buttonStyle(.borderless)
                            .accessibilityIdentifier("settings_reset_app_name_button")
                        }
                    }

                    Picker("Theme", selection: $appearance.themeMode) {
                        ForEach(ReChordThemeMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .accessibilityIdentifier("settings_theme_picker")

                    Toggle("Reduce Animation", isOn: $appearance.reduceAnimation)
                        .accessibilityIdentifier("settings_reduce_animation")

                    Toggle("Reduce Blur", isOn: $appearance.reduceBlur)
                        .accessibilityIdentifier("settings_reduce_blur")
                } header: {
                    Text("Appearance")
                } footer: {
                    Text("Custom App Name updates branding inside the app immediately. iOS locks the Home Screen icon label at build time — to rename the Home Screen icon, use Apple Shortcuts (Open App → Add to Home Screen) or set the Display Name in the Preview IPA workflow / sideloading signer.")
                }

                Section(diagnosticsSectionTitle) {
                    Picker("Category", selection: $selectedLogCategory) {
                        ForEach(logCategories, id: \.self) { category in
                            Text(category).tag(category)
                        }
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("diagnostics_category_filter")

                    HStack(spacing: 12) {
                        Button {
                            UIPasteboard.general.string = appLog.formattedExport(category: selectedLogCategory)
                            copiedLogs = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                                copiedLogs = false
                            }
                        } label: {
                            Label(copiedLogs ? "Copied!" : "Copy", systemImage: copiedLogs ? "checkmark" : "doc.on.doc")
                        }
                        .buttonStyle(.borderless)
                        .disabled(filteredLogEntries.isEmpty)

                        if let fileURL = appLog.logFileURL {
                            ShareLink(item: fileURL, subject: Text("\(appearance.effectiveAppName) Diagnostics Log")) {
                                Label("Share", systemImage: "square.and.arrow.up")
                            }
                            .buttonStyle(.borderless)
                            .disabled(appLog.entries.isEmpty)
                            .accessibilityIdentifier("diagnostics_share_log")
                        }

                        Spacer()

                        Button(role: .destructive) {
                            appLog.clear()
                            selectedLogCategory = "All"
                        } label: {
                            Label("Clear", systemImage: "trash")
                        }
                        .buttonStyle(.borderless)
                        .disabled(appLog.entries.isEmpty)
                    }

                    if filteredLogEntries.isEmpty {
                        Text(appLog.entries.isEmpty
                             ? "No log entries yet. Play a track or sign in to record stream and auth diagnostics."
                             : "No log entries in category \"\(selectedLogCategory)\".")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ScrollView(.vertical) {
                            LazyVStack(alignment: .leading, spacing: 2) {
                                ForEach(filteredLogEntries) { entry in
                                    Text(entry.line)
                                        .font(.system(.caption2, design: .monospaced))
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .textSelection(.enabled)
                                }
                            }
                        }
                        .frame(maxHeight: 240)
                    }
                }
                .onAppear {
                    appLog.flushAsync()
                }
                .onChange(of: appLog.entries.count) { _, _ in
                    appLog.flushAsync()
                }

                Section("About & License") {
                    LabeledContent("App Name", value: appearance.effectiveAppName)
                    LabeledContent("Build", value: appVersion)
                    LabeledContent("Device", value: "\(UIDevice.current.model) · \(UIDevice.current.systemName) \(UIDevice.current.systemVersion)")
                    LabeledContent("License", value: "GNU GPL-3.0")
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Credits")
                            .font(.subheadline.weight(.medium))
                        Text("UI adapted from ReChord by dabestakoh (GPL-3.0), which is a fork of BitChord by kushagrasinghx (GPL-3.0).")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityIdentifier("settings_credits_row")
                }
            }
            .scrollContentBackground(.hidden)
            .background(palette.background)
            .navigationTitle("Audio & Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
            .sheet(isPresented: $showYouTubeLogin) {
                YouTubeWebLoginSheet()
            }
            .confirmationDialog(
                "Delete all \(downloadStore.records.count) downloaded songs?",
                isPresented: $showDeleteDownloadsConfirm,
                titleVisibility: .visible
            ) {
                Button("Delete All Downloads", role: .destructive) {
                    downloadStore.removeAllDownloads()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Deletes permanently downloaded audio files from your device. Your temporary Song Cache is unaffected.")
            }
        }
        .tint(palette.primary)
    }
}
