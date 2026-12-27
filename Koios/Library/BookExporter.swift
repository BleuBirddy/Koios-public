import Foundation

/// What can leave Koios: one book, a folder with everything inside it, a
/// series, or the whole library.
enum ExportItem {
    case book(Book)
    case folder(Folder)
    case library
    /// Every book of a series, in reading order (`LibraryStore.allBooks(inSeries:)`).
    case series(name: String, books: [Book])
}

/// Copies books out of Koios under readable names, keeping folders as real
/// folders, for the share sheet (AirDrop, Save to Files, other apps) or the
/// Files export picker (any location, including USB drives and servers).
///
/// Koios stores books as `<uuid>.<ext>`, so exports are staged first: a
/// temporary folder with each book linked in as "<Title>.<ext>". Hard links
/// cost nothing (same volume); a copy is the fallback. `cleanUp` removes the
/// staging once the share sheet or picker is done.
enum BookExporter {
    struct Plan: Sendable {
        /// Top folder ("Fanfic", "Koios Library"), or nil for a single book.
        var rootName: String?
        /// Books, by path inside the root ("Sub/The Tower.epub").
        var files: [(source: URL, path: String)] = []
        /// Every folder inside the root, so empty ones come along too.
        var folders: [String] = []
        /// Library and folder exports: the reading data that goes with the
        /// books as `Koios Backup.json` (see `KoiosBackup`). Nil for one book,
        /// which is usually being sent to someone else.
        var backup: KoiosBackup?
        /// The folder holding custom covers for the backup, if any.
        var coversFolder: String?
    }

    struct Staged: Sendable {
        /// What to hand over: the single book, or the top folder.
        let url: URL
        let isFolder: Bool
        /// Delete this when done.
        let stagingFolder: URL
    }

    enum ExportError: LocalizedError {
        case empty(String)

        var errorDescription: String? {
            switch self {
            case let .empty(name): "\u{201C}\(name)\u{201D} has no books to export."
            }
        }
    }

    /// Reads the library on the main actor; the copying happens in `stage`.
    @MainActor
    /// `includingReadingData: false` = the books alone, with no
    /// `Koios Backup.json` (status, places, series, titles) and no custom
    /// covers: for giving books to someone else. A single book never carries
    /// reading data either way.
    static func plan(_ item: ExportItem, in library: LibraryStore, includingReadingData: Bool = true) -> Plan {
        var plan = planWithReadingData(item, in: library)
        if !includingReadingData {
            plan.backup = nil
            if let covers = plan.coversFolder {
                plan.folders.removeAll { $0 == covers }
                plan.files.removeAll { $0.path.hasPrefix(covers + "/") }
                plan.coversFolder = nil
            }
        }
        return plan
    }

    @MainActor
    private static func planWithReadingData(_ item: ExportItem, in library: LibraryStore) -> Plan {
        switch item {
        case let .book(book):
            var used: Set<String> = []
            return Plan(rootName: nil, files: [(library.fileURL(for: book), fileName(for: book, avoiding: &used))])
        case let .series(name, books):
            // A series isn't a folder in Koios, so its backup restores the
            // books (series included) wherever the import is started.
            var plan = Plan(rootName: safeName(name))
            plan.backup = KoiosBackup(version: KoiosBackup.currentVersion, exportedAt: Date(), rootFolderName: nil, folders: [], books: [])
            var used = reservedRootNames
            for (index, book) in books.enumerated() {
                // "1 - Title.epub" keeps reading order in Files, which sorts by name.
                let number = book.series?.number.map(formatSeriesNumber) ?? String(index + 1)
                let path = unique(safeName("\(number) - \(book.title)"),
                                  extension: book.format == .audiobook ? nil : book.format.rawValue, avoiding: &used)
                plan.files.append((library.fileURL(for: book), path))
                plan.backup?.books.append(entry(for: book, path: path, folder: [], library: library))
            }
            addCustomCovers(to: &plan, used: &used)
            return plan
        case let .folder(folder):
            var plan = Plan(rootName: safeName(folder.name))
            plan.backup = KoiosBackup(version: KoiosBackup.currentVersion, exportedAt: Date(), rootFolderName: folder.name, folders: [], books: [])
            var rootNames = reservedRootNames
            add(folderID: folder.id, at: "", names: [], to: &plan, used: &rootNames, library: library)
            addCustomCovers(to: &plan, used: &rootNames)
            return plan
        case .library:
            var plan = Plan(rootName: "Koios Library")
            plan.backup = KoiosBackup(version: KoiosBackup.currentVersion, exportedAt: Date(), rootFolderName: nil, folders: [], books: [])
            var rootNames = reservedRootNames
            add(folderID: nil, at: "", names: [], to: &plan, used: &rootNames, library: library)
            addCustomCovers(to: &plan, used: &rootNames)
            return plan
        }
    }

    /// Kept free at the top of an export, so a book or folder can't take
    /// the backup file's name.
    private static var reservedRootNames: Set<String> { [KoiosBackup.fileName.lowercased()] }

    /// `names` is the real folder path inside the export (for the backup);
    /// `prefix` the same path in safe file names (for the files). `used` is
    /// the names taken in this folder.
    @MainActor
    private static func add(
        folderID: Folder.ID?, at prefix: String, names: [String],
        to plan: inout Plan, used: inout Set<String>, library: LibraryStore
    ) {
        for book in library.allBooks(in: folderID) {
            let path = prefix + fileName(for: book, avoiding: &used)
            plan.files.append((library.fileURL(for: book), path))
            plan.backup?.books.append(entry(for: book, path: path, folder: names, library: library))
        }
        for subfolder in library.subfolders(of: folderID) {
            let path = prefix + unique(safeName(subfolder.name), avoiding: &used)
            plan.folders.append(path)
            plan.backup?.folders.append(names + [subfolder.name])
            var inner: Set<String> = []
            add(folderID: subfolder.id, at: path + "/", names: names + [subfolder.name], to: &plan, used: &inner, library: library)
        }
    }

    @MainActor
    private static func entry(for book: Book, path: String, folder: [String], library: LibraryStore) -> KoiosBackup.Entry {
        let marks = library.marks.allMarks(for: book.id)
        return KoiosBackup.Entry(
            path: path, folder: folder, title: book.title, addedAt: book.addedAt,
            lastOpenedAt: book.lastOpenedAt, position: book.position, status: book.status?.rawValue,
            finishedAt: book.finishedAt, series: book.series,
            // Filled in by `addCustomCovers` once every name is taken.
            customCover: CoverStore.hasCustomCover(book.id) ? book.id.uuidString : nil,
            originalFileName: book.originalFileName,
            // "Unsure" isn't an answer worth keeping; the restore checks again.
            pdfKind: book.pdfKind == .unsure ? nil : book.pdfKind?.rawValue,
            // Left out when there are none, so books without marks look the
            // same as in older backups.
            marks: marks.isEmpty ? nil : marks
        )
    }

    static let coversFolderName = "Koios Backup Covers"

    /// Covers chosen by hand go in a folder of their own at the top of the
    /// export, named so it can't clash with a folder of books.
    private static func addCustomCovers(to plan: inout Plan, used: inout Set<String>) {
        guard let backup = plan.backup, backup.books.contains(where: { $0.customCover != nil }) else { return }
        let folder = unique(coversFolderName, avoiding: &used)
        plan.folders.append(folder)
        plan.coversFolder = folder
        for index in backup.books.indices {
            guard let id = backup.books[index].customCover.flatMap(UUID.init) else { continue }
            let path = "\(folder)/\(index + 1).jpg"
            plan.files.append((CoverStore.customURL(for: id), path))
            plan.backup?.books[index].customCover = path
        }
    }

    /// Builds the export in a fresh temporary folder. Blocking; call off the
    /// main actor.
    static func stage(_ plan: Plan) throws -> Staged {
        guard !plan.files.isEmpty else { throw ExportError.empty(plan.rootName ?? "This book") }
        let fileManager = FileManager.default
        let staging = fileManager.temporaryDirectory.appendingPathComponent("Export-\(UUID().uuidString)", isDirectory: true)
        let root = plan.rootName.map { staging.appendingPathComponent($0, isDirectory: true) } ?? staging
        do {
            try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
            for folder in plan.folders {
                try fileManager.createDirectory(at: root.appendingPathComponent(folder, isDirectory: true), withIntermediateDirectories: true)
            }
            for file in plan.files {
                let destination = root.appendingPathComponent(file.path)
                do {
                    try fileManager.linkItem(at: file.source, to: destination)
                } catch {
                    try fileManager.copyItem(at: file.source, to: destination)
                }
            }
            if let backup = plan.backup {
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try encoder.encode(backup).write(to: root.appendingPathComponent(KoiosBackup.fileName))
            }
        } catch {
            try? fileManager.removeItem(at: staging)
            throw error
        }

        if plan.rootName == nil, let only = plan.files.first {
            let url = root.appendingPathComponent(only.path)
            let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            return Staged(url: url, isFolder: isFolder, stagingFolder: staging)
        }
        return Staged(url: root, isFolder: true, stagingFolder: staging)
    }

    /// A folder as one .zip, for the share sheet: AirDrop and most apps take
    /// files, not folders. Made the way Files makes them, inside the staging
    /// folder so `cleanUp` removes it too. Blocking.
    static func zipped(_ staged: Staged) throws -> URL {
        let destination = staged.stagingFolder.appendingPathComponent(staged.url.lastPathComponent + ".zip")
        var coordinationError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: staged.url, options: [.forUploading], error: &coordinationError) { zip in
            do { try FileManager.default.copyItem(at: zip, to: destination) } catch { copyError = error }
        }
        if let error = coordinationError ?? copyError { throw error }
        return destination
    }

    static func cleanUp(_ staged: Staged) {
        try? FileManager.default.removeItem(at: staged.stagingFolder)
    }

    // MARK: Names

    /// "<Title>.<ext>", made safe and unique within its folder.
    static func fileName(for book: Book, avoiding used: inout Set<String>) -> String {
        // An audiobook folder exports as a plain folder named after the book.
        unique(safeName(book.title), extension: book.format == .audiobook ? nil : book.format.rawValue, avoiding: &used)
    }

    /// A name Files accepts: no "/" or ":", no leading dot, not empty, not
    /// absurdly long.
    static func safeName(_ name: String) -> String {
        var cleaned = name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        cleaned = String(cleaned.prefix(150)).trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "Untitled" : cleaned
    }

    /// "Name", then "Name (2)", "Name (3)"… ignoring case, as Files does.
    static func unique(_ base: String, extension ext: String? = nil, avoiding used: inout Set<String>) -> String {
        var number = 1
        while true {
            let stem = number == 1 ? base : "\(base) (\(number))"
            let name = ext.map { "\(stem).\($0)" } ?? stem
            if used.insert(name.lowercased()).inserted { return name }
            number += 1
        }
    }
}
