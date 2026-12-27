import Foundation
import Observation

/// Keeps each book's marks in its own file: `Koios/Marks/<book ID>.json` in
/// Application Support, on the device only.
///
/// Why not in `library.json`: marks change often while reading, and the
/// library index is the one file Koios can't afford to lose. A damaged
/// marks file costs one book's marks, never the library. One file per book
/// also means opening a book reads only its own marks.
///
/// Files are read the first time a book's marks are asked for, then kept in
/// memory while the app runs.
@MainActor
@Observable
final class MarkStore {
    let folder: URL
    private var cache: [Book.ID: [Mark]] = [:]

    /// Called after any change, so sync (on its branch) can notice it.
    @ObservationIgnored var onChange: (() -> Void)?

    init(folder: URL) {
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    // MARK: Reading

    /// Every mark of the book, deleted ones (tombstones) included. For the
    /// backup and sync, which must pass deletions on.
    func allMarks(for bookID: Book.ID) -> [Mark] {
        if let cached = cache[bookID] { return cached }
        let marks = load(bookID)
        cache[bookID] = marks
        return marks
    }

    /// The marks someone can see, in book order.
    func marks(for bookID: Book.ID) -> [Mark] {
        MarkList.inBookOrder(allMarks(for: bookID).filter { !$0.isDeleted })
    }

    func mark(_ id: Mark.ID, in bookID: Book.ID) -> Mark? {
        allMarks(for: bookID).first { $0.id == id && !$0.isDeleted }
    }

    // MARK: Changing

    func add(_ mark: Mark, to bookID: Book.ID) {
        var marks = allMarks(for: bookID)
        marks.append(mark)
        store(marks, for: bookID)
    }

    /// Changes a mark in place and stamps it, so this change beats older
    /// copies of it elsewhere.
    func update(_ id: Mark.ID, in bookID: Book.ID, now: Date = Date(), _ change: (inout Mark) -> Void) {
        var marks = allMarks(for: bookID)
        guard let index = marks.firstIndex(where: { $0.id == id && !$0.isDeleted }) else { return }
        change(&marks[index])
        marks[index].updatedAt = now
        store(marks, for: bookID)
    }

    /// Leaves a tombstone: the mark stays in the file with `deletedAt` set
    /// and its words and note emptied (nothing left to read back).
    func delete(_ id: Mark.ID, in bookID: Book.ID, now: Date = Date()) {
        var marks = allMarks(for: bookID)
        guard let index = marks.firstIndex(where: { $0.id == id }) else { return }
        marks[index].deletedAt = now
        marks[index] = marks[index].redactingDeletion
        store(marks, for: bookID)
    }

    /// Marks from a backup or another device, merged in (see
    /// `MarkList.merged`). Checked against `MarkLimits` first.
    func merge(_ incoming: [Mark], into bookID: Book.ID) {
        let clean = MarkLimits.checked(incoming)
        guard !clean.isEmpty else { return }
        let current = allMarks(for: bookID)
        let merged = MarkList.merged(current, with: clean)
        guard merged != current else { return }
        store(Array(merged.prefix(MarkLimits.maxMarks)), for: bookID)
    }

    /// The book left the library: its marks go with it.
    func removeAll(for bookID: Book.ID) {
        cache[bookID] = nil
        try? FileManager.default.removeItem(at: url(for: bookID))
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(bookID.uuidString + ".unreadable.json"))
    }

    /// Delete Entire Library.
    func removeEverything() {
        cache = [:]
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    // MARK: Files

    func url(for bookID: Book.ID) -> URL {
        folder.appendingPathComponent(bookID.uuidString + ".json")
    }

    private func store(_ marks: [Mark], for bookID: Book.ID) {
        cache[bookID] = marks
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(marks).write(to: url(for: bookID), options: [.atomic])
        } catch {
            // Still in memory for this session; the next change tries again.
        }
        onChange?()
    }

    private func load(_ bookID: Book.ID) -> [Mark] {
        let file = url(for: bookID)
        guard let data = try? Data(contentsOf: file) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let marks = try? decoder.decode([LossyMark].self, from: data) {
            // Scrub legacy deletions before they can reach backups. Leave
            // the source alone until the next normal write to this book.
            return marks.compactMap(\.mark).map(\.redactingDeletion)
        }
        // Damaged: keep it aside rather than overwrite the only copy on the
        // next save. Its marks can't be shown, but they aren't destroyed.
        let aside = folder.appendingPathComponent(bookID.uuidString + ".unreadable.json")
        try? FileManager.default.removeItem(at: aside)
        try? FileManager.default.moveItem(at: file, to: aside)
        return []
    }
}

/// One entry of a marks list, or nil when that entry can't be read (a kind
/// a newer Koios added). One odd entry then costs only itself.
struct LossyMark: Codable {
    let mark: Mark?

    init(from decoder: Decoder) throws {
        mark = try? Mark(from: decoder)
    }

    func encode(to encoder: Encoder) throws {
        try mark.encode(to: encoder)
    }
}
