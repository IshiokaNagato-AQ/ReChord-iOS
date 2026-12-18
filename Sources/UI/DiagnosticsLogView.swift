// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Combine
import SwiftUI
import UIKit

/// Shows the in-app backend log so failures in YouTube Music, Spotify, and playback can be diagnosed.
struct DiagnosticsLogView: View {
    @State private var entries: [DiagnosticLog.Entry] = []
    @State private var copied = false

    var body: some View {
        Group {
            if entries.isEmpty {
                ContentUnavailableView(
                    "No Log Entries",
                    systemImage: "doc.text.magnifyingglass",
                    description: Text("Backend events will appear here as you search, sign in, and play music.")
                )
            } else {
                List {
                    ForEach(entries.reversed()) { entry in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.formatted)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                        }
                        .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                    }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle("Backend Logs")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    UIPasteboard.general.string = DiagnosticLog.shared.exportText()
                    copied = true
                } label: {
                    Label(copied ? "Copied" : "Copy All", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .disabled(entries.isEmpty)

                ShareLink(item: DiagnosticLog.shared.exportText()) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
                .disabled(entries.isEmpty)
            }
        }
        .onAppear { reload() }
        .onReceive(NotificationCenter.default.publisher(for: DiagnosticLog.didChangeNotification)) { _ in
            reload()
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Clear", role: .destructive) {
                    DiagnosticLog.shared.clear()
                }
                .disabled(entries.isEmpty)
            }
        }
    }

    private func reload() {
        entries = DiagnosticLog.shared.entries()
    }
}
