import Foundation
import ImageIO
import PDFKit
import UIKit

/// Where one page's bytes live.
enum ComicPageData: Sendable {
    case file(URL)
    case data(Data)
    /// Page `index` (0-based) of a PDF, rendered when decoded.
    case pdfPage(URL, index: Int)
}

/// Hands the pager its pages.
///
/// - RAR: on first open, every page is extracted in one pass into
///   Caches/Koios/Pages/<book id>/ (see `ComicArchive.extractRAR` for why).
///   Pages are usable as soon as each one lands, so page 1 shows right away.
///   iOS may purge Caches; the next open just extracts again.
/// - ZIP (a .cbr that is really a ZIP): pages are read straight from the
///   archive, since ZIP allows random access.
/// - PDF: nothing to read up front; each page is rendered by PDFKit when the
///   pager decodes it.
actor ComicPageSource {
    nonisolated let pageCount: Int

    private let archiveURL: URL
    private let kind: ComicArchive.Kind
    private let paths: [String]
    private let zip: ZipIndex?
    private let cacheFolder: URL

    private var ready: Set<Int> = []
    private var extraction: Task<Void, Never>?
    private var extractionFinished = false
    private var extractionError: Error?

    /// Lists the pages (blocking work runs off the caller's actor).
    static func open(archiveURL: URL, bookID: UUID) async throws -> ComicPageSource {
        let listing = try await Task.detached(priority: .userInitiated) {
            try ComicArchive.pages(in: archiveURL)
        }.value
        let zip = listing.kind == .zip ? try ZipIndex(url: archiveURL) : nil
        let source = ComicPageSource(
            archiveURL: archiveURL,
            kind: listing.kind,
            paths: listing.paths,
            zip: zip,
            cacheFolder: ComicPageCache.folder(for: bookID)
        )
        await source.startExtractionIfNeeded()
        return source
    }

    private init(archiveURL: URL, kind: ComicArchive.Kind, paths: [String], zip: ZipIndex?, cacheFolder: URL) {
        self.archiveURL = archiveURL
        self.kind = kind
        self.paths = paths
        self.zip = zip
        self.cacheFolder = cacheFolder
        pageCount = paths.count
    }

    /// The bytes for page `index` (0-based). For RAR, waits until extraction
    /// reaches that page.
    func page(_ index: Int) async throws -> ComicPageData {
        guard paths.indices.contains(index) else { throw ComicArchiveError.pageMissing(index) }

        switch kind {
        case .zip:
            guard let zip, let entry = zip.entry(at: paths[index]) else { throw ComicArchiveError.pageMissing(index) }
            // Read off the actor so neighbouring pages can load in parallel.
            let data = try await Task.detached(priority: .userInitiated) {
                try zip.contents(of: entry, maxSize: 256 * 1024 * 1024)
            }.value
            return .data(data)

        case .rar:
            // Polling keeps this simple; the actor is free between checks, so
            // extraction progress gets through.
            while !ready.contains(index) {
                if let extractionError { throw extractionError }
                if extractionFinished { throw ComicArchiveError.pageMissing(index) }
                try await Task.sleep(for: .milliseconds(40))
            }
            return .file(pageFile(index))

        case .pdf:
            return .pdfPage(archiveURL, index: index)
        }
    }

    /// Stops extraction when the reader closes. Pages already extracted stay
    /// cached, so the next open only extracts the rest.
    func close() {
        extraction?.cancel()
        extraction = nil
    }

    // MARK: Extraction

    private func pageFile(_ index: Int) -> URL {
        let ext = (paths[index] as NSString).pathExtension.lowercased()
        return cacheFolder.appendingPathComponent(String(format: "%05d.%@", index, ext))
    }

    private func startExtractionIfNeeded() {
        guard kind == .rar else { return }
        ComicPageCache.prepare(cacheFolder)

        var targets: [String: URL] = [:]
        var indexByPath: [String: Int] = [:]
        for index in paths.indices {
            let file = pageFile(index)
            if FileManager.default.fileExists(atPath: file.path) {
                ready.insert(index)
            } else {
                targets[paths[index]] = file
                indexByPath[paths[index]] = index
            }
        }
        guard !targets.isEmpty else {
            extractionFinished = true
            return
        }

        let archiveURL = archiveURL
        extraction = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                try ComicArchive.extractRAR(at: archiveURL, targets: targets) { path in
                    guard let index = indexByPath[path] else { return }
                    Task { await self?.markReady(index) }
                }
                await self?.finishExtraction(error: nil)
            } catch {
                await self?.finishExtraction(error: error)
            }
        }
    }

    private func markReady(_ index: Int) {
        ready.insert(index)
    }

    private func finishExtraction(error: Error?) {
        // markReady hops are queued Tasks; give them a moment before declaring
        // a page missing.
        Task {
            try? await Task.sleep(for: .milliseconds(200))
            self.setFinished(error: error)
        }
    }

    private func setFinished(error: Error?) {
        extractionFinished = true
        if extractionError == nil { extractionError = error }
    }

    // MARK: Decoding

    /// Long side of a rendered PDF page, whatever the screen asks for. A page
    /// this size is about 50 MB in memory, so this stays below the 2× screen
    /// size comics get: zoom past about 1.5× on a big iPad and text softens.
    nonisolated static let maxPDFPixelSize = 4096

    /// Decodes a page at most `maxPixelSize` on its long side. Never upscales
    /// images; PDF pages are rendered at that size (capped by `maxPDFPixelSize`).
    /// Blocking; call from a background task.
    nonisolated static func decode(_ page: ComicPageData, maxPixelSize: Int) -> CGImage? {
        let source: CGImageSource?
        switch page {
        case let .file(url): source = CGImageSourceCreateWithURL(url as CFURL, nil)
        case let .data(data): source = CGImageSourceCreateWithData(data as CFData, nil)
        case let .pdfPage(url, index):
            return renderPDFPage(index, of: url, maxPixelSize: min(maxPixelSize, maxPDFPixelSize))
        }
        guard let source else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// Renders one PDF page on white, `maxPixelSize` on its long side, honouring
    /// the page's rotation. Opens the document each time: PDFKit parses lazily,
    /// so that's cheap, and no PDFDocument is shared between threads.
    nonisolated static func renderPDFPage(_ index: Int, of url: URL, maxPixelSize: Int) -> CGImage? {
        guard let document = PDFDocument(url: url), let page = document.page(at: index) else { return nil }
        let box = page.bounds(for: .cropBox)
        let turned = page.rotation % 180 != 0
        let pageSize = turned ? CGSize(width: box.height, height: box.width) : box.size
        guard pageSize.width > 0, pageSize.height > 0, maxPixelSize > 0 else { return nil }

        let scale = CGFloat(maxPixelSize) / max(pageSize.width, pageSize.height)
        let size = CGSize(width: (pageSize.width * scale).rounded(), height: (pageSize.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            // PDF space has its origin bottom-left; `draw(with:to:)` applies the
            // crop box origin and the page's rotation itself.
            context.cgContext.translateBy(x: 0, y: size.height)
            context.cgContext.scaleBy(x: scale, y: -scale)
            page.draw(with: .cropBox, to: context.cgContext)
        }
        return image.cgImage
    }
}

/// Extracted-page cache in Caches/Koios/Pages. Keeps the few most recently
/// opened books so the cache doesn't grow into a second copy of the library.
enum ComicPageCache {
    static let booksToKeep = 3

    static var root: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Koios/Pages", isDirectory: true)
    }

    static func folder(for bookID: UUID) -> URL {
        root.appendingPathComponent(bookID.uuidString, isDirectory: true)
    }

    static func remove(bookID: UUID) {
        try? FileManager.default.removeItem(at: folder(for: bookID))
    }

    /// Creates the book's folder, marks it most recently used and evicts the oldest others.
    static func prepare(_ folder: URL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: folder.path)

        let keys: [URLResourceKey] = [.contentModificationDateKey]
        guard let folders = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: keys) else { return }
        let byAge = folders.sorted {
            let a = (try? $0.resourceValues(forKeys: Set(keys)).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: Set(keys)).contentModificationDate) ?? .distantPast
            return a > b
        }
        for old in byAge.dropFirst(booksToKeep) where old.standardizedFileURL != folder.standardizedFileURL {
            try? fm.removeItem(at: old)
        }
    }
}
