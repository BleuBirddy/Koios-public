/* UnRAR distribution notice, paragraph 2. See Resources/Licenses/License-UnRAR.txt.
UnRAR source code may be used in any software to handle
      RAR archives without limitations free of charge, but cannot be
      used to develop RAR (WinRAR) compatible archiver and to
      re-create RAR compression algorithm, which is proprietary.
      Distribution of modified UnRAR source code in separate form
      or as a part of other software is permitted, provided that
      full text of this paragraph, starting from "UnRAR source code"
      words, is included in license, or in documentation if license
      is not available, and in source code comments of resulting package.
*/
import CoreGraphics
import Cunrar
import Foundation
import Unrar

enum ComicArchiveError: LocalizedError {
    case notAnArchive
    case passwordProtected
    case multiVolume
    case noImages
    case noPages
    case rarFailed(code: Int32)
    case pageMissing(Int)

    var errorDescription: String? {
        switch self {
        case .notAnArchive:
            return "not a RAR or ZIP archive"
        case .passwordProtected:
            return "password-protected"
        case .multiVolume:
            return "part of a multi-volume RAR; Koios needs a single-file .cbr"
        case .noImages:
            return "no images found inside"
        case .noPages:
            return "no pages found inside"
        case let .rarFailed(code):
            return "the RAR data couldn't be read (unrar error \(code))"
        case let .pageMissing(index):
            return "page \(index + 1) couldn't be extracted"
        }
    }
}

/// Reading-side helpers for comic archives, and for PDFs, which open in the
/// same pager. A `.cbr` can be a real RAR or a ZIP with the wrong extension
/// (common), so everything here checks the magic bytes instead of trusting
/// the extension.
enum ComicArchive {
    enum Kind: Sendable {
        case rar
        case zip
        /// Pages are rendered by PDFKit; `paths` are just "1", "2", ….
        case pdf
    }

    static let imageExtensions: Set<String> = [
        "jpg", "jpeg", "png", "gif", "webp", "avif", "heic", "jxl", "bmp", "tif", "tiff",
    ]

    static func kind(of url: URL) throws -> Kind {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let magic = [UInt8](try handle.read(upToCount: 4) ?? Data())
        if magic.starts(with: [0x50, 0x4B]) { return .zip } // "PK"
        if magic.starts(with: [0x52, 0x61, 0x72, 0x21]) { return .rar } // "Rar!"
        // Most PDFs start with "%PDF"; the format allows junk before it, so
        // trust the extension as well.
        if magic.starts(with: [0x25, 0x50, 0x44, 0x46]) || url.pathExtension.lowercased() == "pdf" { return .pdf }
        throw ComicArchiveError.notAnArchive
    }

    /// True for image files that are real pages (skips macOS metadata and dotfiles).
    static func isPage(_ path: String) -> Bool {
        if path.hasPrefix("__MACOSX/") || path.contains("/__MACOSX/") { return false }
        let name = (path as NSString).lastPathComponent
        if name.hasPrefix(".") { return false }
        return imageExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    /// Archive kind plus page paths in reading order ("2.jpg" before "10.jpg").
    static func pages(in url: URL) throws -> (kind: Kind, paths: [String]) {
        let kind = try kind(of: url)
        let paths: [String]

        switch kind {
        case .zip:
            let zip: ZipIndex
            do { zip = try ZipIndex(url: url) } catch { throw ComicArchiveError.notAnArchive }
            let pageEntries = zip.entries.filter { !$0.isDirectory && isPage($0.path) }
            if pageEntries.contains(where: { $0.flags & 0x1 != 0 }) { throw ComicArchiveError.passwordProtected }
            paths = pageEntries.map(\.path)

        case .rar:
            let archive: Unrar.Archive
            do { archive = try Unrar.Archive(fileURL: url) } catch { throw ComicArchiveError.notAnArchive }
            if archive.isHeaderEncrypted { throw ComicArchiveError.passwordProtected }
            if archive.isVolume { throw ComicArchiveError.multiVolume }
            let pageEntries = try archive.entries().filter { !$0.directory && isPage($0.fileName) }
            if pageEntries.contains(where: \.encrypted) { throw ComicArchiveError.passwordProtected }
            paths = pageEntries.map(\.fileName)

        case .pdf:
            guard let document = CGPDFDocument(url as CFURL) else { throw ComicArchiveError.notAnArchive }
            // A PDF with only an owner password (printing or copying limits)
            // opens with an empty one; a real user password can't.
            if document.isEncrypted, !document.isUnlocked, !document.unlockWithPassword("") {
                throw ComicArchiveError.passwordProtected
            }
            guard document.numberOfPages > 0 else { throw ComicArchiveError.noPages }
            return (kind, (1 ... document.numberOfPages).map(String.init))
        }

        let ordered = paths.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        guard !ordered.isEmpty else { throw ComicArchiveError.noImages }
        return (kind, ordered)
    }

    /// Extracts the wanted RAR entries in a single forward pass, writing each to
    /// its target URL.
    ///
    /// Why not `Unrar.Archive.extract(_:)` per page: it reopens the archive and
    /// skips forward to the entry every time. In a solid RAR, skipping still
    /// decompresses every earlier file, so page N costs N pages of work and
    /// reading a whole book costs N². One pass costs the book once.
    ///
    /// Blocking; run it off the main actor. Stops early when the task is cancelled.
    static func extractRAR(
        at url: URL,
        targets: [String: URL],
        onExtracted: (String) -> Void
    ) throws {
        guard !targets.isEmpty else { return }

        var flags = RAROpenArchiveDataEx()
        flags.OpenMode = UInt32(RAR_OM_EXTRACT)
        flags.CmtBuf = nil
        flags.CmtBufW = nil
        flags.CmtBufSize = 0

        // Same open sequence as Unrar.swift's Archive.open.
        let opened = url.path.utf8CString.withUnsafeBufferPointer { path -> UnsafeMutableRawPointer? in
            flags.ArcName = UnsafeMutablePointer(mutating: path.baseAddress)
            return UnsafeMutableRawPointer(RAROpenArchiveEx(&flags))
        }
        guard let handle = opened else { throw ComicArchiveError.notAnArchive }
        defer { RARCloseArchive(handle) }
        guard flags.OpenResult == ERAR_SUCCESS else { throw ComicArchiveError.rarFailed(code: Int32(flags.OpenResult)) }

        var header = RARHeaderDataEx()
        var remaining = targets.count

        while remaining > 0, !Task.isCancelled {
            let read = RARReadHeaderEx(handle, &header)
            if read == ERAR_END_ARCHIVE { break }
            guard read == ERAR_SUCCESS else { throw ComicArchiveError.rarFailed(code: read) }

            // Same name decoding as Unrar.swift's Entry, so paths match pages(in:).
            let name = withUnsafePointer(to: &header.FileName.0) { String(cString: $0) }

            guard let target = targets[name] else {
                let skipped = RARProcessFile(handle, RAR_SKIP, nil, nil)
                guard skipped == ERAR_SUCCESS else { throw ComicArchiveError.rarFailed(code: skipped) }
                continue
            }

            guard header.Flags & UInt32(RHDF_ENCRYPTED) == 0 else { throw ComicArchiveError.passwordProtected }

            // Write to a .part file and rename, so the pager never reads half a page.
            let partial = target.appendingPathExtension("part")
            try? FileManager.default.removeItem(at: partial)
            let result = partial.path.utf8CString.withUnsafeBufferPointer { path in
                RARProcessFile(handle, RAR_EXTRACT, nil, UnsafeMutablePointer(mutating: path.baseAddress))
            }
            guard result == ERAR_SUCCESS else {
                try? FileManager.default.removeItem(at: partial)
                throw ComicArchiveError.rarFailed(code: result)
            }
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.moveItem(at: partial, to: target)
            remaining -= 1
            onExtracted(name)
        }
    }
}
