import SwiftUI
import UIKit

/// Where an export goes.
enum ExportDestination {
    /// The share sheet: AirDrop, Save to Files, Mail, other apps. Folders go
    /// as a .zip.
    case share
    /// The Files export picker: pick any folder, including USB drives and
    /// connected servers. Folders stay folders.
    case files
}

/// The system share sheet for staged files.
struct ShareSheet: UIViewControllerRepresentable {
    let urls: [URL]
    let onFinish: () -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: urls, applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in onFinish() }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// Files' "export to…" picker. Always copies (`asCopy: true`), so Koios's own
/// copy is never moved.
struct ExportPicker: UIViewControllerRepresentable {
    let urls: [URL]
    /// True when the user picked a place and the copy was saved, false when
    /// they cancelled. Deleting the library after an export waits on true.
    let onFinish: (_ saved: Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: urls, asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onFinish: (Bool) -> Void

        init(onFinish: @escaping (Bool) -> Void) {
            self.onFinish = onFinish
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onFinish(true)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onFinish(false)
        }
    }
}

/// The export choices, as a submenu. Library, folder and series exports
/// (`offersReadingData`) come in two kinds: with reading data (status,
/// places, series, folders; Koios restores it) or the books alone, for
/// giving to someone. One book is always the file alone.
struct ExportMenu: View {
    var title = "Export"
    var offersReadingData = false
    /// Where to, and whether to include reading data.
    let export: (ExportDestination, Bool) -> Void

    var body: some View {
        Menu {
            if offersReadingData {
                Section("With reading status, places and series") { choices(includingReadingData: true) }
                Section("Books only") { choices(includingReadingData: false) }
            } else {
                choices(includingReadingData: false)
            }
        } label: {
            Label(title, systemImage: "square.and.arrow.up.on.square")
        }
    }

    @ViewBuilder private func choices(includingReadingData: Bool) -> some View {
        Button { export(.share, includingReadingData) } label: {
            Label("Share\u{2026}", systemImage: "square.and.arrow.up")
        }
        Button { export(.files, includingReadingData) } label: {
            Label("Export to Files\u{2026}", systemImage: "folder")
        }
    }
}
