import SwiftUI

// MARK: - Editing one highlight

/// Opens when a highlight is tapped in the book (or Note… is chosen): change
/// its colour, write or edit its note, or delete it.
///
/// The note is saved when the sheet closes, not on every key press, so the
/// mark's change time (which decides between copies in backups and sync) is
/// stamped once.
struct MarkEditSheet: View {
    let bookID: Book.ID
    let markID: Mark.ID
    /// Opened from Note…: the note box starts focused.
    var focusesNote = false

    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss
    @AppStorage(AppTheme.storageKey) private var themeRaw = AppTheme.warm.rawValue
    @State private var note = ""
    @State private var loaded = false
    @State private var asksDelete = false
    @FocusState private var noteFocused: Bool

    private var theme: AppTheme { AppTheme(rawValue: themeRaw) ?? .warm }
    private var mark: Mark? { library.marks.mark(markID, in: bookID) }

    var body: some View {
        NavigationStack {
            Form {
                if let text = mark?.text, !text.isEmpty {
                    Section {
                        Text(text)
                            .font(.callout)
                            .lineLimit(6)
                            .padding(.leading, 10)
                            .overlay(alignment: .leading) {
                                RoundedRectangle(cornerRadius: 2)
                                    .fill((mark?.color ?? .yellow).color)
                                    .frame(width: 4)
                            }
                    }
                    .themedRow()
                }
                Section("Colour") {
                    HStack(spacing: 14) {
                        ForEach(HighlightColor.allCases) { color in
                            colorButton(color)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                }
                .themedRow()
                Section("Note") {
                    TextField("Write a note", text: $note, axis: .vertical)
                        .lineLimit(3 ... 12)
                        .focused($noteFocused)
                }
                .themedRow()
                Section {
                    Button("Delete Highlight", role: .destructive) {
                        if hasNote { asksDelete = true } else { delete() }
                    }
                }
                .themedRow()
            }
            .themedSheet()
            .navigationTitle("Highlight")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear {
            guard !loaded else { return }
            loaded = true
            note = mark?.note ?? ""
            if focusesNote { noteFocused = true }
        }
        .onDisappear(perform: saveNote)
        // An alert, not a confirmation dialog: on iPad a dialog becomes a
        // popover that hides its Cancel button.
        .alert("Delete this highlight?", isPresented: $asksDelete) {
            Button("Delete", role: .destructive, action: delete)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its note will be deleted too.")
        }
    }

    private var hasNote: Bool {
        !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func colorButton(_ color: HighlightColor) -> some View {
        let selected = mark?.color == color
        return Button {
            HighlightColor.lastUsed = color
            library.marks.update(markID, in: bookID) { $0.color = color }
        } label: {
            Circle()
                .fill(color.color)
                .frame(width: 34, height: 34)
                .overlay(Circle().strokeBorder(theme.foreground, lineWidth: selected ? 3 : 0))
                .padding(2)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(color.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func saveNote() {
        guard let mark else { return }
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let new: String? = trimmed.isEmpty ? nil : String(trimmed.prefix(MarkLimits.maxNoteLength))
        guard new != mark.note else { return }
        library.marks.update(markID, in: bookID) { $0.note = new }
    }

    private func delete() {
        library.marks.delete(markID, in: bookID)
        dismiss()
    }
}

// MARK: - The list

/// A book's highlights, notes and bookmarks in book order. Tap one to go
/// there; swipe to delete, or (highlights) to edit.
struct MarksListView: View {
    let bookID: Book.ID
    /// What to say when there are none, which depends on the book.
    let emptyHint: String
    let onSelect: (Mark) -> Void
    let onEdit: (Mark) -> Void

    @Environment(LibraryStore.self) private var library
    @State private var pendingDelete: Mark?

    var body: some View {
        let marks = library.marks.marks(for: bookID)
        Group {
            if marks.isEmpty {
                ContentUnavailableView("No marks yet", systemImage: "highlighter", description: Text(emptyHint))
            } else {
                List(marks) { mark in
                    Button { onSelect(mark) } label: { row(mark) }
                        .themedRow(card: false)
                        .swipeActions(edge: .trailing) {
                            Button("Delete", role: .destructive) {
                                if mark.note?.isEmpty == false { pendingDelete = mark } else { delete(mark) }
                            }
                        }
                        .swipeActions(edge: .leading) {
                            if mark.kind == .highlight {
                                Button("Edit") { onEdit(mark) }
                            }
                        }
                }
                .listStyle(.plain)
            }
        }
        .alert(
            "Delete this highlight?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })
        ) {
            Button("Delete", role: .destructive) {
                if let mark = pendingDelete { delete(mark) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its note will be deleted too.")
        }
    }

    private func delete(_ mark: Mark) {
        library.marks.delete(mark.id, in: bookID)
    }

    private func row(_ mark: Mark) -> some View {
        HStack(alignment: .top, spacing: 12) {
            switch mark.kind {
            case .highlight:
                RoundedRectangle(cornerRadius: 2)
                    .fill((mark.color ?? .yellow).color)
                    .frame(width: 4)
            case .bookmark:
                Image(systemName: "bookmark.fill")
                    .foregroundStyle(.red)
                    .frame(width: 16)
            }
            VStack(alignment: .leading, spacing: 4) {
                switch mark.kind {
                case .highlight:
                    Text(mark.text ?? "Highlight")
                        .font(.callout)
                        .lineLimit(4)
                case .bookmark:
                    Text("Bookmark")
                        .font(.callout.weight(.medium))
                }
                if let note = mark.note, !note.isEmpty {
                    Label(note, systemImage: "note.text")
                        .font(.footnote)
                        .lineLimit(3)
                        .foregroundStyle(.secondary)
                }
                Text(([mark.chapter].compactMap { $0 } + MarkExport.place(mark)).joined(separator: " \u{00B7} "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }
}

// MARK: - Contents | Marks

/// The reader's list sheet: the book's chapters and its marks, with a switch
/// at the top. One button in the top bar for both keeps room for the title
/// on a phone. Books without chapters (comics) show only the marks.
struct ContentsAndMarksSheet<Contents: View>: View {
    let bookID: Book.ID
    let bookTitle: String
    /// False for comics: no chapter list, no switch.
    let hasContents: Bool
    let emptyHint: String
    @ViewBuilder let contents: () -> Contents
    let onSelectMark: (Mark) -> Void
    let onEditMark: (Mark) -> Void

    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss
    /// Remembered, so someone reviewing their highlights comes back to them.
    @AppStorage("koios.readerListTab") private var tab = Tab.contents.rawValue

    enum Tab: String { case contents, marks }

    private var showsMarks: Bool { !hasContents || tab == Tab.marks.rawValue }

    var body: some View {
        NavigationStack {
            Group {
                if showsMarks {
                    MarksListView(bookID: bookID, emptyHint: emptyHint, onSelect: onSelectMark, onEdit: onEditMark)
                } else {
                    contents()
                }
            }
            .themedSheet()
            .navigationTitle(hasContents ? "" : "Marks")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if hasContents {
                    ToolbarItem(placement: .principal) {
                        Picker("Show", selection: $tab) {
                            Text("Contents").tag(Tab.contents.rawValue)
                            Text("Marks").tag(Tab.marks.rawValue)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 220)
                    }
                }
                if showsMarks {
                    ToolbarItem(placement: .topBarLeading) {
                        ShareLink(
                            item: MarksDocument(title: bookTitle, markdown: MarkExport.markdown(title: bookTitle, marks: library.marks.marks(for: bookID))),
                            preview: SharePreview(MarkExport.fileName(for: bookTitle))
                        ) {
                            Image(systemName: "square.and.arrow.up")
                        }
                        .accessibilityLabel("Export Marks as Markdown")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

/// The Markdown export handed to the share sheet as a `.md` file, so apps
/// like Files, Obsidian or Notes receive a named file, not loose text.
struct MarksDocument: Transferable {
    let title: String
    let markdown: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .plainText) { document in
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent(MarkExport.fileName(for: document.title))
            try Data(document.markdown.utf8).write(to: url)
            return SentTransferredFile(url)
        }
        // Apps that take text but not files (Messages, Notes) get the text.
        DataRepresentation(exportedContentType: .utf8PlainText) { document in
            Data(document.markdown.utf8)
        }
    }
}
