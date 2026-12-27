import SwiftUI

/// The questions before "Delete Entire Library" wipes Koios:
///
/// 1. Are you sure? No stops here.
/// 2. Export your library first? Yes saves a full export (reading data
///    included) to Files, and the library is deleted only once that copy is
///    saved. No goes to 3.
/// 3. A last warning that this can't be undone. Yes deletes everything.
///
/// Alerts, not confirmation dialogs: iOS shows those as popovers that hide
/// the Cancel button. Each step is its own alert; a button sets the next
/// step's flag and the closing alert clears only its own.
struct WipeAlerts: ViewModifier {
    let bookCount: Int
    @Binding var showsConfirm: Bool
    @Binding var showsExportOffer: Bool
    @Binding var showsFinalWarning: Bool
    let exportFirst: () -> Void
    let wipe: () -> Void

    func body(content: Content) -> some View {
        content
            .alert("Delete your entire library?", isPresented: $showsConfirm) {
                Button("Yes", role: .destructive) { showsExportOffer = true }
                Button("No", role: .cancel) {}
            } message: {
                Text(
                    "This deletes \(bookCount == 0 ? "everything" : "all \(plural(bookCount, "book"))") in Koios: "
                        + "the files, folders, series, covers, statuses and reading places."
                )
            }
            .alert("Export your library first?", isPresented: $showsExportOffer) {
                Button("Yes, Export First") { exportFirst() }
                    .keyboardShortcut(.defaultAction)
                Button("No") { showsFinalWarning = true }
            } message: {
                Text(
                    "Pick a place in Files to save a copy of your library, with reading status, places and series. "
                        + "Importing that copy later brings everything back. "
                        + "Koios deletes the library only after the copy is saved."
                )
            }
            .alert("This can't be undone", isPresented: $showsFinalWarning) {
                Button("Yes, Delete Everything", role: .destructive) { wipe() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(
                    "Every book in Koios will be deleted for good, with its folders, series, statuses and reading places. "
                        + "Any book you haven't saved somewhere else will be lost. There's no copy to restore from."
                )
            }
    }
}
