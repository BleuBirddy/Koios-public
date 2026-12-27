import Foundation

/// Everything about a library that isn't in the book files themselves:
/// reading status, where each book was left, series set by hand, renamed
/// titles, dates, folders, and highlights, notes and bookmarks. Written as `Koios Backup.json` next to the
/// books in a library or folder export, and read back when that folder is
/// imported (see `LibraryStore.restore`).
///
/// The export stays a plain folder of readable files, so other apps can
/// still use it; only Koios reads this file.
///
/// Why entries point at files by path rather than by Koios's book ID: the ID
/// means nothing in another library. A restore copies each file in, then
/// gives the new book this entry's details.
struct KoiosBackup: Codable {
    static let fileName = "Koios Backup.json"
    /// Bump when the format changes in a way older builds can't read. A
    /// restore refuses a backup newer than it understands rather than
    /// guessing.
    static let currentVersion = 1

    var version: Int
    var exportedAt: Date
    /// Folder export: that folder's name, so the restore recreates it. Nil
    /// for a whole-library export, whose top level is the library itself.
    var rootFolderName: String?
    /// Every folder inside the export as its path of real folder names
    /// (["Fanfic", "WIPs"]), so empty folders come back too.
    var folders: [[String]]
    var books: [Entry]

    struct Entry: Codable {
        /// The book's file (or audiobook folder) inside the export,
        /// "Fanfic/The Tower.epub". Uses the export's safe file names.
        var path: String
        /// The folder it was in, as real folder names; empty = the top.
        var folder: [String]
        var title: String
        var addedAt: Date
        var lastOpenedAt: Date?
        var position: ReadingPosition?
        /// Raw value, not `ReadingStatus`, so a status a newer Koios adds
        /// only loses that one field here instead of failing the backup.
        var status: String?
        var finishedAt: Date?
        var series: BookSeries?
        /// A cover chosen by hand, as a path inside the export.
        var customCover: String?
        /// The name the file had in Files before Koios, which the export
        /// replaces with the title. Koios matches a newer download of the
        /// same work by this name, so it comes back too. Optional, so
        /// backups without it still read.
        var originalFileName: String?
        /// PDFs: "book" or "comic" (`PDFKind`), including an answer the
        /// reader gave when Koios couldn't tell. Raw value, like `status`;
        /// optional, so older backups still read (their PDFs are checked
        /// again after a restore).
        var pdfKind: String?
        /// Highlights, notes and bookmarks, deleted ones included (so a
        /// restore can't bring back a mark deleted since). Optional, so
        /// older backups still read, and an older Koios reading a newer
        /// backup simply skips them. Checked by `MarkLimits` on restore.
        var marks: [Mark]?
    }
}

/// What Koios accepts from a backup on restore. A backup is a file from
/// outside the app (anyone can hand you a doctored one), so everything read
/// from it goes through here first. These limits belong in the security
/// review.
enum BackupLimits {
    /// Largest `Koios Backup.json` read. A real one is a few hundred bytes
    /// per book, so this is room for tens of thousands of books.
    static let maxFileBytes = 20 * 1024 * 1024
    static let maxBooks = 50_000
    static let maxFolders = 10_000
    /// Same cap the folder tree uses elsewhere.
    static let maxFolderDepth = 64
    static let maxNameLength = 300

    /// A path from the backup turned into a URL that is certainly inside
    /// `root`, or nil. Refuses absolute paths, "..", and anything that
    /// resolves (symlinks included) to somewhere outside the export.
    static func resolve(_ path: String, inside root: URL) -> URL? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !parts.isEmpty, !path.hasPrefix("/"), !path.contains("\0"),
              parts.allSatisfy({ $0 != "." && $0 != ".." && $0.count <= maxNameLength })
        else { return nil }
        // No step of the path may be a symlink. Resolving symlinks and then
        // checking the prefix isn't enough: the system only resolves paths
        // that exist, so a link to a missing target slipped through (caught
        // by testPathsOutsideTheExportAreRefused). Koios's exports are built
        // from hard links and copies, so a real export never has one.
        var url = root
        for part in parts {
            url.appendPathComponent(part)
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil { return nil }
        }
        let rootPath = root.standardizedFileURL.path
        guard url.standardizedFileURL.path.hasPrefix(rootPath + "/") else { return nil }
        return url
    }

    /// A folder path from the backup, cleaned: blank names dropped, long
    /// ones cut, depth capped. Folder names are only ever names inside
    /// Koios, never paths on disk.
    static func folderPath(_ names: [String]) -> [String] {
        let cleaned = names
            .map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxNameLength)) }
            .filter { !$0.isEmpty }
        return Array(cleaned.prefix(maxFolderDepth))
    }

    static func text(_ value: String) -> String {
        String(value.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxNameLength))
    }

    /// Reads and checks the backup file in an export folder. Throws a
    /// message fit to show.
    static func read(in folder: URL) throws -> KoiosBackup {
        guard let file = resolve(KoiosBackup.fileName, inside: folder),
              let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, let size = values.fileSize else {
            throw RestoreError("its backup file couldn't be read")
        }
        guard size <= maxFileBytes else { throw RestoreError("its backup file is too large to be a Koios backup") }
        guard let data = try? Data(contentsOf: file) else { throw RestoreError("its backup file couldn't be read") }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        // The version is checked before the rest, so a newer backup gets a
        // clear message instead of a decoding error.
        struct VersionOnly: Decodable { let version: Int }
        guard let version = try? decoder.decode(VersionOnly.self, from: data).version else {
            throw RestoreError("its backup file isn't a Koios backup")
        }
        guard version <= KoiosBackup.currentVersion else {
            throw RestoreError("it was made by a newer version of Koios; update Koios to restore it")
        }
        guard let backup = try? decoder.decode(KoiosBackup.self, from: data) else {
            throw RestoreError("its backup file is damaged")
        }
        guard backup.books.count <= maxBooks, backup.folders.count <= maxFolders else {
            throw RestoreError("its backup file lists more books or folders than Koios restores at once")
        }
        return backup
    }
}

struct RestoreError: LocalizedError {
    let reason: String
    init(_ reason: String) { self.reason = reason }
    var errorDescription: String? { reason }
}
