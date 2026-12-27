import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Files-app picker opened *in place* (`asCopy: false`). Unlike "import as copy",
/// this hands Koios security-scoped URLs to the originals, which is what makes
/// "delete the original after import" possible.
struct DocumentPicker: UIViewControllerRepresentable {
    let onPick: ([URL]) -> Void

    /// Built from `Book.Format.importable`, so dropping CBZ is a one-line change there.
    ///
    /// Each comic format lists both Koios's own declared type and whatever type
    /// the system already maps the extension to. If another installed app
    /// exports its own .cbr type, iOS may tag files with that one instead of
    /// Koios's, and the picker would grey them out without the second entry.
    /// Anything that slips through is still checked by extension at import.
    ///
    /// Folders can be picked too: a Koios export folder is restored. So can .zip files (a shared export,
    /// or zipped books or comics; see `LibraryStore.importArchive`).
    static var contentTypes: [UTType] {
        var types: [UTType] = [.folder, .zip]
        for format in Book.Format.importable {
            switch format {
            case .epub:
                types.append(.epub)
            case .html:
                types.append(.html)
            case .pdf:
                types.append(.pdf)
            case .cbz, .cbr, .mobi, .azw3:
                if let own = UTType("dev.jey.koios.\(format.rawValue)") { types.append(own) }
                if let system = UTType(filenameExtension: format.rawValue) { types.append(system) }
            case .mp3, .m4b, .m4a, .audiobook:
                break
            }
        }
        var seen = Set<UTType>()
        return types.filter { seen.insert($0).inserted }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: Self.contentTypes, asCopy: false)
        picker.allowsMultipleSelection = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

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
