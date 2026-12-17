// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum ImportPickerMode: Identifiable {
    case folders
    case audioFiles

    var id: String {
        switch self {
        case .folders: return "folders"
        case .audioFiles: return "audioFiles"
        }
    }

    var contentTypes: [UTType] {
        switch self {
        case .folders:
            return [.folder]
        case .audioFiles:
            var types: [UTType] = [.audio, .mp3, .mpeg4Audio]
            if let flac = UTType(filenameExtension: "flac") {
                types.append(flac)
            }
            return types
        }
    }

    var allowsMultipleSelection: Bool {
        switch self {
        case .folders: return false
        case .audioFiles: return true
        }
    }
}

/// Presents iOS's native Files picker with security-scoped URLs (`asCopy: false`)
/// so large FLAC/ALAC libraries play in place without duplicating storage.
struct DocumentPicker: UIViewControllerRepresentable {
    let mode: ImportPickerMode
    let onPick: ([URL]) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let controller = UIDocumentPickerViewController(forOpeningContentTypes: mode.contentTypes, asCopy: false)
        controller.allowsMultipleSelection = mode.allowsMultipleSelection
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: ([URL]) -> Void

        init(onPick: @escaping ([URL]) -> Void) {
            self.onPick = onPick
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onPick(urls)
        }
    }
}
