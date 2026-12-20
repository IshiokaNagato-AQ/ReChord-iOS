// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import SwiftUI

@main
struct ReChordApp: App {
    @Environment(\.scenePhase) private var scenePhase

    init() {
        AppDiagnosticsMonitor.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .preferredColorScheme(.dark)
        }
        .onChange(of: scenePhase) { _, newPhase in
            AppDiagnosticsMonitor.shared.recordScenePhase(newPhase)
        }
    }
}
