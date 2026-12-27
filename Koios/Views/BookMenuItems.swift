import SwiftUI

/// The book menu (long press), shared by list rows and Recent row covers.
struct BookMenuItems: View {
    @Environment(LibraryStore.self) private var library

    let book: Book
    let actions: LibraryActions

    var body: some View {
        Menu {
            Picker("Status", selection: statusBinding) {
                Text("No Status").tag(ReadingStatus?.none)
                ForEach(ReadingStatus.allCases) { status in
                    Label(status.label, systemImage: status.symbolName).tag(ReadingStatus?.some(status))
                }
            }
        } label: {
            Label("Status: \(book.status?.label ?? "None")", systemImage: "bookmark")
        }

        // PDFs: comic or book, whatever the page check said.
        if book.format == .pdf {
            Menu {
                Picker("Read As", selection: pdfKindBinding) {
                    Label("Book", systemImage: "doc.text").tag(PDFKind?.some(.book))
                    Label("Comic", systemImage: "rectangle.3.group").tag(PDFKind?.some(.comic))
                }
            } label: {
                Label("Read As: \(pdfKindLabel)", systemImage: "doc.richtext")
            }
        }

        if book.status != .read {
            Button { actions.setStatus(book, .read) } label: {
                Label("Mark as Read", systemImage: "checkmark.circle")
            }
        }

        Menu {
            Button { actions.chooseCover(book, .photos) } label: {
                Label("Choose from Photos", systemImage: "photo")
            }
            Button { actions.chooseCover(book, .files) } label: {
                Label("Choose from Files", systemImage: "folder")
            }
            if library.hasCustomCover(book.id) {
                Button { actions.resetCover(book) } label: {
                    Label("Use Automatic Cover", systemImage: "arrow.uturn.backward")
                }
            }
        } label: {
            Label("Cover", systemImage: "photo.artframe")
        }

        Button { actions.setSeries(book) } label: {
            Label(book.seriesName == nil ? "Set Series\u{2026}" : "Series: \(book.seriesName ?? "")", systemImage: "books.vertical")
        }

        ExportMenu { actions.export(.book(book), $0, $1) }

        Divider()

        Button { actions.renameBook(book) } label: {
            Label("Rename", systemImage: "pencil")
        }
        Button { actions.move(.book(book)) } label: {
            Label("Move to\u{2026}", systemImage: "folder")
        }
        Button(role: .destructive) { actions.removeBook(book) } label: {
            Label("Remove from Library", systemImage: "trash")
        }
    }

    private var pdfKindBinding: Binding<PDFKind?> {
        Binding(get: { book.pdfKind == .unsure ? nil : book.pdfKind }, set: { if let kind = $0 { library.setPDFKind(kind, for: book.id) } })
    }

    private var pdfKindLabel: String {
        switch book.pdfKind {
        case .book: "Book"
        case .comic: "Comic"
        case .unsure, nil: "Not Set"
        }
    }

    private var statusBinding: Binding<ReadingStatus?> {
        Binding(get: { book.status }, set: { actions.setStatus(book, $0) })
    }
}

/// Where a custom cover comes from.
enum CoverSource {
    case photos
    case files
}
