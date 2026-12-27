import Foundation

enum ImportError: LocalizedError {
    case unsupportedFormat(String)
    case drmProtected(String)
    case audiobook(String)
    case unreadable(String, reason: String)
    case copyFailed(String, underlying: Error)

    var errorDescription: String? {
        switch self {
        case let .unsupportedFormat(name):
            let list = Book.Format.importable.map { ".\($0.rawValue)" }.formatted(.list(type: .or))
            return "\(name): Koios opens \(list) files."
        case let .drmProtected(name):
            return "\(name) is DRM-protected and can't be opened. Koios reads DRM-free files only."
        case let .audiobook(name):
            return "\(name): audiobooks aren't in this version of Koios."
        case let .unreadable(name, reason):
            return "\(name) couldn't be read (\(reason))."
        case let .copyFailed(name, underlying):
            return "\(name) couldn't be copied into Koios: \(underlying.localizedDescription)"
        }
    }
}

/// File-system work for imports and deletions. Everything here is blocking, so
/// call it off the main actor.
enum BookImporter {
    /// Only iOS's temporary copies are disposable without confirmation.
    /// A document provider can have its own Documents/Inbox hierarchy.
    static func removeSharedCopy(at url: URL, documents: URL = .documentsDirectory) {
        guard url.isFileURL, documents.isFileURL else { return }
        let inbox = documents.resolvingSymlinksInPath().appendingPathComponent("Inbox", isDirectory: true)
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath()
        guard parent.path == inbox.path,
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink == false else { return }
        try? FileManager.default.removeItem(at: url)
    }

    struct Copied {
        let format: Book.Format
        let storedFileName: String
        let originalFileName: String
        let originalBookmark: Data?
        /// Title and authors known at copy time. EPUB titles come from
        /// Readium later; nil keeps the file name.
        var title: String?
        var identity: WorkIdentity?
        /// PDFs: book, comic or unsure. Nil for other formats.
        var pdfKind: PDFKind?
    }

    /// Copies the picked file into the library folder and validates it.
    /// Folders are refused here: the only folder Koios takes is its own
    /// export, which is restored before this is reached.
    /// `url` must come from a document picker opened in place (`asCopy: false`),
    /// so it carries security-scoped access to the original.
    static func copyIntoLibrary(from url: URL, libraryFolder: URL) async throws -> Copied {
        let name = url.lastPathComponent
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }

        if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            if containsAudio(url) { throw ImportError.audiobook(name) }
            throw ImportError.unreadable(name, reason: "pick book files, or a Koios export folder")
        }

        if Book.Format.audioTrackExtensions.contains(url.pathExtension.lowercased()) {
            throw ImportError.audiobook(name)
        }
        guard let format = Book.Format(fileExtension: url.pathExtension),
              Book.Format.importable.contains(format)
        else {
            throw ImportError.unsupportedFormat(name)
        }

        // A Kindle book or web page is stored as the EPUB it's turned into.
        let storedFormat: Book.Format = format.convertsToEPUB ? .epub : format
        let storedFileName = "\(UUID().uuidString).\(storedFormat.rawValue)"
        let destination = libraryFolder.appendingPathComponent(storedFileName)
        if format.isKindle {
            try convertMobi(from: url, to: destination, displayName: name)
        } else if format == .html {
            try convertHTML(from: url, to: destination, displayName: name)
        } else {
            try coordinatedCopy(from: url, to: destination, displayName: name)
        }

        var copied = Copied(
            format: storedFormat,
            storedFileName: storedFileName,
            originalFileName: name,
            originalBookmark: try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        )
        do {
            try validate(destination, format: storedFormat, displayName: name)
            if storedFormat == .pdf {
                copied.pdfKind = PDFNavigation.kind(of: destination)
            }
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        return copied
    }

    /// Coordinated read: makes iCloud Drive and other providers download the
    /// file first instead of handing us a placeholder.
    private static func coordinatedCopy(from url: URL, to destination: URL, displayName: String) throws {
        var coordinationError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [.withoutChanges], error: &coordinationError) { readURL in
            do {
                try FileManager.default.copyItem(at: readURL, to: destination)
            } catch {
                copyError = error
            }
        }
        if let error = coordinationError ?? copyError {
            throw ImportError.copyFailed(displayName, underlying: error)
        }
    }

    /// Largest Kindle book Koios converts. The whole file is read into
    /// memory, and Kindle books with pictures rarely pass 50 MB.
    static let maxMobiBytes = 300 * 1024 * 1024

    /// Reads the .mobi or .azw3 (coordinated, like `coordinatedCopy`) and writes the
    /// EPUB made from it to `destination`.
    private static func convertMobi(from url: URL, to destination: URL, displayName: String) throws {
        var coordinationError: NSError?
        var result: Result<Data, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [.withoutChanges], error: &coordinationError) { readURL in
            result = Result {
                let size = (try? readURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                guard size <= maxMobiBytes else {
                    throw ImportError.unreadable(displayName, reason: "larger than 300 MB")
                }
                return try Data(contentsOf: readURL)
            }
        }
        if let coordinationError { throw ImportError.copyFailed(displayName, underlying: coordinationError) }
        let mobi: Data
        do {
            mobi = try result!.get()
        } catch let error as ImportError {
            throw error
        } catch {
            throw ImportError.copyFailed(displayName, underlying: error)
        }

        let epub: Data
        do {
            epub = try MobiConverter.epub(fromMobi: mobi)
        } catch MobiError.drmProtected {
            throw ImportError.drmProtected(displayName)
        } catch let error as MobiError {
            throw ImportError.unreadable(displayName, reason: error.reason)
        }
        do {
            try epub.write(to: destination, options: .atomic)
        } catch {
            throw ImportError.copyFailed(displayName, underlying: error)
        }
    }

    /// Largest web page Koios converts. The whole page is read into memory;
    /// AO3's longest works are a few MB, and pages with pictures stored
    /// inside them grow by a third over the pictures' own size.
    static let maxHTMLBytes = 200 * 1024 * 1024

    /// Reads the .html (coordinated, like `coordinatedCopy`) and writes the
    /// EPUB made from it to `destination`.
    private static func convertHTML(from url: URL, to destination: URL, displayName: String) throws {
        var coordinationError: NSError?
        var result: Result<Data, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [.withoutChanges], error: &coordinationError) { readURL in
            result = Result {
                let size = (try? readURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                guard size <= maxHTMLBytes else {
                    throw ImportError.unreadable(displayName, reason: "larger than 200 MB")
                }
                return try Data(contentsOf: readURL)
            }
        }
        if let coordinationError { throw ImportError.copyFailed(displayName, underlying: coordinationError) }
        let html: Data
        do {
            html = try result!.get()
        } catch let error as ImportError {
            throw error
        } catch {
            throw ImportError.copyFailed(displayName, underlying: error)
        }

        let epub: Data
        do {
            epub = try HTMLConverter.epub(fromHTML: html, fileName: displayName)
        } catch let error as HTMLBookError {
            throw ImportError.unreadable(displayName, reason: error.reason)
        }
        do {
            try epub.write(to: destination, options: .atomic)
        } catch {
            throw ImportError.copyFailed(displayName, underlying: error)
        }
    }

    /// Whether a folder holds audio files anywhere inside, to say why it
    /// isn't imported.
    static func containsAudio(_ folder: URL) -> Bool {
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        else { return false }
        for case let file as URL in files where Book.Format.audioTrackExtensions.contains(file.pathExtension.lowercased()) {
            return true
        }
        return false
    }

    /// Rejects broken archives, password-protected comics and DRM-protected EPUBs
    /// at import time.
    private static func validate(_ url: URL, format: Book.Format, displayName: String) throws {
        switch format {
        case .cbr, .cbz:
            // Both open in the comic pager, which checks the magic bytes, so a
            // .cbr that is really a ZIP (or a .cbz that is really a RAR) still works.
            do {
                _ = try ComicArchive.pages(in: url)
            } catch let error as ComicArchiveError {
                throw ImportError.unreadable(displayName, reason: error.localizedDescription)
            } catch {
                throw ImportError.unreadable(displayName, reason: "not a readable RAR or ZIP archive")
            }

        case .epub:
            let zip: ZipIndex
            do {
                zip = try ZipIndex(url: url)
            } catch {
                throw ImportError.unreadable(displayName, reason: "not a valid ZIP archive")
            }
            if zip.entry(at: "META-INF/container.xml") == nil {
                throw ImportError.unreadable(displayName, reason: "missing META-INF/container.xml")
            }
            if (try? DRMDetector.isProtected(zip)) == true {
                throw ImportError.drmProtected(displayName)
            }

        case .pdf:
            do {
                _ = try ComicArchive.pages(in: url)
            } catch ComicArchiveError.passwordProtected {
                throw ImportError.unreadable(displayName, reason: "password-protected")
            } catch {
                throw ImportError.unreadable(displayName, reason: "not a readable PDF")
            }

        case .mobi, .azw3, .html:
            // Never stored: checked as the EPUB it becomes.
            break

        case .mp3, .m4b, .m4a, .audiobook:
            // Never stored: `copyIntoLibrary` refuses audio.
            break
        }
    }

    private struct UnverifiedCopy: LocalizedError {
        var errorDescription: String? { "Koios couldn't verify that the two files are identical." }
    }

    /// An EPUB conversion does not preserve the original file.
    static func canOfferDeletion(of url: URL) -> Bool {
        guard url.isFileURL, let format = Book.Format(fileExtension: url.pathExtension) else { return false }
        return Book.Format.importable.contains(format) && !format.convertsToEPUB
    }

    /// Deletes the original file in Files. Some providers (Dropbox, Google Drive,
    /// read-only locations) refuse; the thrown error is shown to the user.
    static func deleteOriginal(at url: URL, matching copy: URL) throws {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }

        var coordinationError: NSError?
        var deleteError: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: [.forDeleting], error: &coordinationError) { writeURL in
            do {
                // The file may have changed since the picker returned, or our
                // own copy may have disappeared while the alert was open.
                let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
                let original = try writeURL.resourceValues(forKeys: keys)
                let stored = try copy.resourceValues(forKeys: keys)
                guard canOfferDeletion(of: url),
                      original.isRegularFile == true, original.isSymbolicLink == false,
                      stored.isRegularFile == true, stored.isSymbolicLink == false,
                      writeURL.resolvingSymlinksInPath().path != copy.resolvingSymlinksInPath().path,
                      FileManager.default.contentsEqual(atPath: writeURL.path, andPath: copy.path)
                else { throw UnverifiedCopy() }
                try FileManager.default.removeItem(at: writeURL)
            } catch {
                deleteError = error
            }
        }
        if let error = coordinationError ?? deleteError {
            throw error
        }
    }

    /// Resolves a stored bookmark back to the original's URL, if it still exists.
    static func resolveOriginal(_ bookmark: Data) -> URL? {
        var isStale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &isStale) else {
            return nil
        }
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}
