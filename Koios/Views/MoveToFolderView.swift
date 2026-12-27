import SwiftUI

/// What the "Move to…" sheet is moving.
enum MoveItem: Identifiable {
    case book(Book)
    case folder(Folder)
    /// Every book on one series shelf. A series isn't stored anywhere (it's
    /// a name on its books), so moving it means moving its books.
    case series(name: String, books: [Book])

    var id: UUID {
        switch self {
        case let .book(book): return book.id
        case let .folder(folder): return folder.id
        // Stable for the sheet's lifetime; the first book stands in.
        case let .series(_, books): return books.first?.id ?? UUID()
        }
    }

    var name: String {
        switch self {
        case let .book(book): return book.title
        case let .folder(folder): return folder.name
        case let .series(name, books): return "\(name) (\(plural(books.count, "book")))"
        }
    }
}

/// Picks where a book, folder or series goes: the top of the library or any folder,
/// shown as an indented tree. The current location is checked and disabled;
/// a folder can't be moved into itself or its own subfolders.
struct MoveToFolderView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss

    let item: MoveItem
    let onPick: (Folder.ID?) -> Void

    private struct Entry: Identifiable {
        let folder: Folder
        let depth: Int
        var id: Folder.ID { folder.id }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    row(to: nil, name: "Library", systemImage: "books.vertical", depth: 0)
                    ForEach(entries) { entry in
                        row(to: entry.folder.id, name: entry.folder.name, systemImage: "folder", depth: entry.depth)
                    }
                } header: {
                    Text(item.name)
                        .lineLimit(1)
                } footer: {
                    if entries.isEmpty {
                        Text("No folders yet. Create one with + in the library.")
                    }
                }
                .themedRow()
            }
            .themedSheet()
            .navigationTitle("Move to…")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    /// Every folder, parents before children, each with its nesting depth.
    private var entries: [Entry] {
        var result: [Entry] = []
        func walk(_ parentID: Folder.ID?, depth: Int) {
            // Depth cap only guards against corrupt data; real trees never reach it.
            guard depth < 64 else { return }
            for folder in library.subfolders(of: parentID) {
                result.append(Entry(folder: folder, depth: depth))
                walk(folder.id, depth: depth + 1)
            }
        }
        walk(nil, depth: 1)
        return result
    }

    /// Where the item is now. The outer nil means "no single place": a
    /// series whose books are spread over several folders, so no row is
    /// checked or disabled.
    private var currentLocation: Folder.ID?? {
        switch item {
        case let .book(book): return library.folderID(of: book)
        case let .folder(folder): return library.folder(withID: folder.id)?.parentID
        case let .series(_, books):
            let places = Set(books.map { library.folderID(of: $0) })
            return places.count == 1 ? places.first : nil
        }
    }

    private func canMove(to destination: Folder.ID?) -> Bool {
        if destination == currentLocation { return false }
        if case let .folder(folder) = item, let destination {
            return !library.isFolder(destination, inside: folder.id)
        }
        return true
    }

    private func row(to destination: Folder.ID?, name: String, systemImage: String, depth: Int) -> some View {
        let allowed = canMove(to: destination)
        return Button {
            onPick(destination)
            dismiss()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .foregroundStyle(allowed ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                Text(name)
                    .foregroundStyle(allowed ? .primary : .secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if destination == currentLocation {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Current location")
                }
            }
            .padding(.leading, CGFloat(depth) * 18)
        }
        .disabled(!allowed)
    }
}
