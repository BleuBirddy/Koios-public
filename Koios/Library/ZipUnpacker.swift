import Foundation

/// Unzips a .zip picked or shared into Koios (a series or library export
/// sent with Share…, or a comic or book someone zipped) into a fresh
/// temporary folder, so it can be imported like a folder (see
/// `LibraryStore.importArchive`).
///
/// A .zip from outside is untrusted, and unzipping is a classic place to be
/// attacked: names that climb out of the folder ("../../x"), absolute paths,
/// symlinks, and small archives that expand to gigabytes. So:
/// - every name is rebuilt from its parts; "..", "." and absolute paths are
///   refused, and nothing is ever written outside the destination;
/// - only regular files and folders are created, never links;
/// - file count, each file's size and the total are capped, and the real
///   output is counted while writing (`ZipIndex.extract`), not taken from
///   the sizes the archive claims;
/// - encrypted entries are refused.
/// These limits belong in the security review.
enum ZipUnpacker {
    static let maxEntries = 10_000
    static let maxEntryBytes: UInt64 = 4 * 1024 * 1024 * 1024
    static let maxTotalBytes: UInt64 = 8 * 1024 * 1024 * 1024
    static let maxDepth = 32
    static let maxNameLength = 255

    struct UnpackError: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }

    /// Unzips `zip` into `destination` (created; must not exist yet).
    /// Throws a message fit to show; on failure nothing is left behind.
    static func unpack(_ zip: URL, into destination: URL) throws {
        let index: ZipIndex
        do { index = try ZipIndex(url: zip) } catch { throw UnpackError(reason: "it isn\u{2019}t a readable .zip file") }
        let files = index.entries.filter { !$0.isDirectory }
        guard files.count <= maxEntries else { throw UnpackError(reason: "it holds more than \(maxEntries) files") }
        var remaining = maxTotalBytes
        for file in files {
            guard file.uncompressedSize <= remaining else { throw UnpackError(reason: "it would unpack to more than 8 GB") }
            remaining -= file.uncompressedSize
        }

        let fileManager = FileManager.default
        try fileManager.createDirectory(at: destination, withIntermediateDirectories: false)
        do {
            for entry in index.entries {
                guard let parts = safeParts(entry.path) else { continue }
                var target = destination
                for part in parts { target.appendPathComponent(part) }
                if entry.isDirectory {
                    try fileManager.createDirectory(at: target, withIntermediateDirectories: true)
                    continue
                }
                try fileManager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                // A name used twice: keep the first rather than overwrite.
                guard !fileManager.fileExists(atPath: target.path) else { continue }
                do {
                    try index.extract(entry, to: target, maxSize: maxEntryBytes)
                } catch ZipError.encryptedEntry {
                    throw UnpackError(reason: "it\u{2019}s password-protected")
                } catch {
                    throw UnpackError(reason: "\u{201C}\(parts.last ?? entry.path)\u{201D} inside it couldn\u{2019}t be unpacked")
                }
            }
        } catch {
            try? fileManager.removeItem(at: destination)
            throw error
        }
    }

    /// The entry's name as safe folder and file names, or nil to skip it:
    /// unsafe names, and macOS clutter (`__MACOSX/`, `._name`, `.DS_Store`).
    static func safeParts(_ path: String) -> [String]? {
        guard !path.hasPrefix("/"), !path.hasPrefix("\\") else { return nil }
        let parts = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).map(String.init).filter { !$0.isEmpty && $0 != "." }
        guard !parts.isEmpty, parts.count <= maxDepth,
              !parts.contains(".."),
              parts.allSatisfy({ $0.count <= maxNameLength && !$0.contains("\0") && !$0.hasSuffix(":") }),
              parts.first != "__MACOSX",
              let last = parts.last, !last.hasPrefix("._"), last != ".DS_Store"
        else { return nil }
        return parts
    }
}
