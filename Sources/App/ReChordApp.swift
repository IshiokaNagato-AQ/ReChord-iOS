// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import SwiftUI

@main
struct ReChordApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var appearance = AppearanceSettings.shared

    init() {
        NetworkPathMonitor.shared.start()
        AppDiagnosticsMonitor.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .preferredColorScheme(appearance.themeMode.preferredColorScheme)
        }
        .onChange(of: scenePhase) { _, newPhase in
            AppDiagnosticsMonitor.shared.recordScenePhase(newPhase)
        }
    }
}
