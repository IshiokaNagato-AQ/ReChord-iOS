// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.
// Native iOS bridges for system volume (`MPVolumeView`) and AirPlay (`AVRoutePickerView`).

import AVKit
import MediaPlayer
import SwiftUI
import UIKit

/// Native iOS system volume slider wrapping `MPVolumeView` (zero third-party dependencies).
struct SystemVolumeSliderView: UIViewRepresentable {
    var tintColor: UIColor = .white

    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView(frame: .zero)
        view.showsVolumeSlider = true
        view.showsRouteButton = false
        view.tintColor = tintColor
        styleSlider(in: view, tint: tintColor)
        return view
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {
        uiView.tintColor = tintColor
        styleSlider(in: uiView, tint: tintColor)
    }

    private func styleSlider(in volumeView: MPVolumeView, tint: UIColor) {
        for subview in volumeView.subviews {
            if let slider = subview as? UISlider {
                slider.minimumTrackTintColor = tint.withAlphaComponent(0.92)
                slider.maximumTrackTintColor = tint.withAlphaComponent(0.26)
                slider.thumbTintColor = tint
            }
        }
    }
}

/// Volume control row flanked by low/high speaker icons matching Android `PlayerControls.kt`.
struct ReChordVolumeRow: View {
    var tint: Color = .white

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "speaker.wave.1.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint.opacity(0.68))

            SystemVolumeSliderView(tintColor: UIColor(tint))
                .frame(height: 28)

            Image(systemName: "speaker.wave.3.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint.opacity(0.68))
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("System Volume")
    }
}

/// Native iOS AirPlay / audio output route picker wrapping `AVRoutePickerView`.
struct AirPlayRoutePickerView: UIViewRepresentable {
    var tintColor: UIColor = .white
    var activeTintColor: UIColor = .systemBlue

    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.tintColor = tintColor
        picker.activeTintColor = activeTintColor
        picker.prioritizesVideoDevices = false
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
        uiView.tintColor = tintColor
        uiView.activeTintColor = activeTintColor
    }
}
