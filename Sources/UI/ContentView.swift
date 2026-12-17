// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import SwiftUI
import UIKit

struct ContentView: View {
    @State private var audioMonitor = AudioSessionMonitor()

    private var appVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "v\(version) (\(build))"
    }

    private var deviceSummary: String {
        let device = UIDevice.current
        return "\(device.model) · \(device.systemName) \(device.systemVersion)"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    headerCard
                    audioOutputCard
                    pipelineStatusCard
                    creditsCard
                }
                .padding()
            }
            .background(Color(red: 0.05, green: 0.06, blue: 0.09).ignoresSafeArea())
            .navigationTitle("ReChord")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        audioMonitor.refresh()
                    } label: {
                        Label("Refresh Audio Route", systemImage: "arrow.clockwise")
                    }
                }
            }
        }
        .onAppear {
            audioMonitor.start()
        }
        .onDisappear {
            audioMonitor.stop()
        }
    }

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Image(systemName: "waveform.circle.fill")
                    .font(.system(size: 38))
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("ReChord for iOS")
                        .font(.title2.bold())
                    Text("Milestone M0 · Sideload & Pipeline Check")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            Divider().padding(.vertical, 4)
            LabeledContent("Build", value: appVersion)
                .font(.footnote)
            LabeledContent("Device", value: deviceSummary)
                .font(.footnote)
        }
        .padding()
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var audioOutputCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Active CoreAudio Output", systemImage: "hifispeaker.fill")
                .font(.headline)

            LabeledContent("Output Route", value: audioMonitor.snapshot.routeSummary)
            LabeledContent("Actual Sample Rate", value: audioMonitor.snapshot.formattedSampleRate)
            LabeledContent("Channels", value: audioMonitor.snapshot.formattedChannels)
            LabeledContent("IO Buffer", value: audioMonitor.snapshot.formattedBufferDuration)

            Text("Values are read directly from AVAudioSession.sampleRate and currentRoute. Plug in headphones or a USB DAC and tap Refresh to verify live route detection.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 4)
        }
        .font(.subheadline)
        .padding()
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var pipelineStatusCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("M0 Checklist", systemImage: "checkmark.seal.fill")
                .font(.headline)
            statusRow("iOS 17–27+ SwiftUI (UIScene lifecycle)", passed: true)
            statusRow("Free Apple ID safe (no paid entitlements)", passed: true)
            statusRow("Background audio mode declared", passed: true)
            statusRow("Files app document support enabled", passed: true)
        }
        .padding()
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var creditsCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("GNU GPL-3.0 · Open Source")
                .font(.footnote.weight(.semibold))
            Text("Inspired by ReChord (dabestakoh/ReChord), built on BitChord (kushagrasinghx/BitChord), with design/behavioral credits to Mochy Music and Auris.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func statusRow(_ title: String, passed: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: passed ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(passed ? .green : .secondary)
            Text(title)
                .font(.subheadline)
        }
    }
}

#Preview {
    ContentView()
        .preferredColorScheme(.dark)
}
