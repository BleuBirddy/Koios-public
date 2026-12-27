import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// Book covers: made once from the book's file, kept on disk and in memory.
/// A custom cover (chosen from Photos or Files) sits beside the automatic one
/// and always wins.
///
/// On disk, in Application Support/Koios/Covers:
/// - `<book id>.jpg`         automatic cover
/// - `<book id>-custom.jpg`  custom cover
/// - `<book id>.none`        the file has no usable cover; the title placeholder
///                           shows and Koios doesn't retry on every scroll
///
/// Everything read here comes from untrusted files (EPUB, CBZ, CBR, images
/// from Files), so sizes are capped before anything is decoded. See the
/// limits below; they belong in the security review.
actor CoverStore {
    static let shared = CoverStore()

    /// Longest side of a stored cover, in pixels. Sharp on iPad rows without
    /// keeping full-size comic pages around.
    static let maxPixelSize = 900
    /// Largest compressed image Koios will read out of a book or from Files.
    static let maxSourceBytes = 50 * 1024 * 1024
    /// Largest image Koios will decode (width × height). Stops a tiny file
    /// that claims to be 50 000 × 50 000 from exhausting memory.
    static let maxSourcePixels = 200_000_000
    /// Covers generated at once. Opening a big library for the first time
    /// would otherwise unpack dozens of RAR files in parallel.
    private static let maxConcurrentGenerations = 2

    nonisolated static let folder: URL = {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Koios", isDirectory: true)
            .appendingPathComponent("Covers", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    private let memory = NSCache<NSUUID, UIImage>()
    private var inFlight: [UUID: Task<UIImage?, Never>] = [:]
    /// Bumped whenever a book's cover changes, so a generation that started
    /// before the change can't put the old image back in memory.
    private var revisions: [UUID: Int] = [:]

    private var runningGenerations = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    private init() {
        memory.countLimit = 300
    }

    // MARK: Paths

    nonisolated static func automaticURL(for id: UUID) -> URL {
        folder.appendingPathComponent("\(id.uuidString).jpg")
    }

    nonisolated static func customURL(for id: UUID) -> URL {
        folder.appendingPathComponent("\(id.uuidString)-custom.jpg")
    }

    nonisolated static func noCoverMarkerURL(for id: UUID) -> URL {
        folder.appendingPathComponent("\(id.uuidString).none")
    }

    nonisolated static func hasCustomCover(_ id: UUID) -> Bool {
        FileManager.default.fileExists(atPath: customURL(for: id).path)
    }

    // MARK: Reading

    /// The cover to show, or nil for the title placeholder.
    func cover(for id: UUID, format: Book.Format, fileURL: URL) async -> UIImage? {
        if let cached = memory.object(forKey: id as NSUUID) { return cached }
        if let running = inFlight[id] { return await running.value }

        let revision = revisions[id, default: 0]
        let task = Task<UIImage?, Never> {
            await acquireGenerationSlot()
            defer { releaseGenerationSlot() }
            return await Task.detached(priority: .utility) {
                await Self.loadOrGenerate(id: id, format: format, fileURL: fileURL)
            }.value
        }
        inFlight[id] = task
        let image = await task.value
        inFlight[id] = nil

        if let image, revisions[id, default: 0] == revision {
            memory.setObject(image, forKey: id as NSUUID)
        }
        return image
    }

    // MARK: Changing

    /// Saves `data` (any image format ImageIO reads) as the book's cover.
    func setCustomCover(_ data: Data, for id: UUID) throws {
        guard data.count <= Self.maxSourceBytes else { throw CoverError.tooLarge }
        guard let jpeg = Self.downsampledJPEG(from: data) else { throw CoverError.notAnImage }
        try jpeg.write(to: Self.customURL(for: id), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        invalidate(id)
    }

    /// Back to the automatic cover. Also forgets a "no cover found" result, so
    /// the file is checked again.
    func resetCover(for id: UUID) {
        try? FileManager.default.removeItem(at: Self.customURL(for: id))
        try? FileManager.default.removeItem(at: Self.noCoverMarkerURL(for: id))
        invalidate(id)
    }

    /// The book's file was replaced by a newer one: its automatic cover (or
    /// "no cover found") is made again from the new file. A custom cover stays.
    func fileChanged(for id: UUID) {
        try? FileManager.default.removeItem(at: Self.automaticURL(for: id))
        try? FileManager.default.removeItem(at: Self.noCoverMarkerURL(for: id))
        invalidate(id)
    }

    /// For a book removed from the library.
    func removeCovers(for id: UUID) {
        for url in [Self.automaticURL(for: id), Self.customURL(for: id), Self.noCoverMarkerURL(for: id)] {
            try? FileManager.default.removeItem(at: url)
        }
        invalidate(id)
    }

    private func invalidate(_ id: UUID) {
        revisions[id, default: 0] += 1
        memory.removeObject(forKey: id as NSUUID)
        inFlight[id] = nil
    }

    // MARK: Concurrency limit

    private func acquireGenerationSlot() async {
        if runningGenerations < Self.maxConcurrentGenerations {
            runningGenerations += 1
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    private func releaseGenerationSlot() {
        if waiting.isEmpty {
            runningGenerations -= 1
        } else {
            // Hand the slot straight to the next waiter; the count stays the same.
            waiting.removeFirst().resume()
        }
    }

    // MARK: Generation (off the actor)

    private nonisolated static func loadOrGenerate(id: UUID, format: Book.Format, fileURL: URL) async -> UIImage? {
        let fileManager = FileManager.default
        if let custom = UIImage(contentsOfFile: customURL(for: id).path) { return custom }
        if let automatic = UIImage(contentsOfFile: automaticURL(for: id).path) { return automatic }
        if fileManager.fileExists(atPath: noCoverMarkerURL(for: id).path) { return nil }

        let source: Data?
        switch format {
        case .epub:
            source = try? EPUBCover.imageData(in: fileURL)
        case .cbz, .cbr, .pdf:
            source = try? comicFirstPage(in: fileURL)
        case .mobi, .azw3, .html:
            source = nil // never stored; Kindle books become EPUBs at import
        case .mp3, .m4b, .m4a, .audiobook:
            // No audiobook support in this version. Returning here leaves no
            // "no cover" marker, so a version that has it can still make one.
            return nil
        }

        if let source, let jpeg = downsampledJPEG(from: source) {
            try? jpeg.write(to: automaticURL(for: id), options: [.atomic])
            return UIImage(data: jpeg)
        }
        fileManager.createFile(atPath: noCoverMarkerURL(for: id).path, contents: nil)
        return nil
    }

    /// First page of a CBZ, of a CBR that is really a RAR or a ZIP, or of a PDF.
    private nonisolated static func comicFirstPage(in url: URL) throws -> Data? {
        let (kind, paths) = try ComicArchive.pages(in: url)
        guard let first = paths.first else { return nil }

        switch kind {
        case .zip:
            let zip = try ZipIndex(url: url)
            guard let entry = zip.entries.first(where: { $0.path == first }) else { return nil }
            return try zip.contents(of: entry, maxSize: maxSourceBytes)

        case .rar:
            let scratch = FileManager.default.temporaryDirectory
                .appendingPathComponent("koios-cover-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: scratch) }
            try ComicArchive.extractRAR(at: url, targets: [first: scratch]) { _ in }
            let size = (try? scratch.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard size > 0, size <= maxSourceBytes else { return nil }
            return try Data(contentsOf: scratch)

        case .pdf:
            let page = ComicPageSource.renderPDFPage(0, of: url, maxPixelSize: maxPixelSize)
            return page.flatMap { UIImage(cgImage: $0).jpegData(compressionQuality: 0.85) }
        }
    }

    /// Decodes at most `maxPixelSize` on the long side straight from the
    /// compressed data (never the full-size bitmap), then re-encodes as JPEG.
    /// Nil for anything that isn't a readable image or is over the limits.
    nonisolated static func downsampledJPEG(from data: Data) -> Data? {
        guard data.count <= maxSourceBytes else { return nil }
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0,
              width.multipliedReportingOverflow(by: height).overflow == false,
              width * height <= maxSourcePixels
        else { return nil }

        let thumbnailOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ] as CFDictionary
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions) else { return nil }
        return UIImage(cgImage: thumbnail).jpegData(compressionQuality: 0.82)
    }
}

enum CoverError: LocalizedError {
    case tooLarge
    case notAnImage

    var errorDescription: String? {
        switch self {
        case .tooLarge: "That image is too large to use as a cover."
        case .notAnImage: "That file isn't an image Koios can read."
        }
    }
}

// MARK: - EPUB cover lookup

/// Finds an EPUB's cover image without opening it in Readium (much faster,
/// and it runs off the main actor).
///
/// container.xml → package (OPF) → cover image, tried in this order:
/// 1. EPUB 3: the manifest item with `properties="cover-image"`
/// 2. EPUB 2: `<meta name="cover" content="ID">` → manifest item with that id
/// 3. Any image item whose id or file name contains "cover"
/// Otherwise nil, and the title placeholder shows.
enum EPUBCover {
    private static let maxXMLBytes = 2 * 1024 * 1024

    static func imageData(in url: URL) throws -> Data? {
        let zip = try ZipIndex(url: url)
        guard let found = try self.package(in: zip) else { return nil }
        let (opfPath, package) = found
        let items = package.elements.filter { $0.name == "item" }

        func isImage(_ item: XMLElements.Element) -> Bool {
            item.attributes["media-type"]?.lowercased().hasPrefix("image/") == true
        }

        var href: String?
        // 1. EPUB 3
        href = items.first { item in
            (item.attributes["properties"] ?? "").split(separator: " ").contains("cover-image")
        }?.attributes["href"]

        // 2. EPUB 2
        if href == nil,
           let coverID = package.elements.first(where: {
               $0.name == "meta" && $0.attributes["name"]?.lowercased() == "cover"
           })?.attributes["content"] {
            href = items.first { $0.attributes["id"] == coverID && isImage($0) }?.attributes["href"]
        }

        // 3. Name guess
        if href == nil {
            href = items.first { item in
                isImage(item)
                    && ((item.attributes["id"] ?? "").lowercased().contains("cover")
                        || (item.attributes["href"] ?? "").lowercased().contains("cover"))
            }?.attributes["href"]
        }

        guard let href, let entry = zip.entry(at: resolve(href, relativeTo: opfPath)) else { return nil }
        return try zip.contents(of: entry, maxSize: CoverStore.maxSourceBytes)
    }

    /// container.xml → the package (OPF) file's path and its elements.
    /// Nil when the EPUB doesn't point to one.
    static func package(in zip: ZipIndex) throws -> (path: String, elements: XMLElements)? {
        guard let containerEntry = zip.entry(at: "META-INF/container.xml") else { return nil }
        let container = XMLElements(data: try zip.contents(of: containerEntry, maxSize: maxXMLBytes))
        guard let opfPath = container.elements.first(where: { $0.name == "rootfile" })?.attributes["full-path"],
              let opfEntry = zip.entry(at: opfPath)
        else { return nil }
        return (opfPath, XMLElements(data: try zip.contents(of: opfEntry, maxSize: maxXMLBytes)))
    }

    /// `href` is relative to the OPF's folder and may be percent-encoded or
    /// contain "..". This only builds a lookup key inside the ZIP; nothing is
    /// written to disk, so a hostile path can't escape anywhere.
    static func resolve(_ href: String, relativeTo opfPath: String) -> String {
        let decoded = (href.removingPercentEncoding ?? href)
            .split(separator: "#", maxSplits: 1).first.map(String.init) ?? ""
        var parts = opfPath.split(separator: "/").dropLast().map(String.init)
        for part in decoded.split(separator: "/") {
            switch part {
            case ".": continue
            case "..": if !parts.isEmpty { parts.removeLast() }
            default: parts.append(String(part))
            }
        }
        return parts.joined(separator: "/")
    }
}

/// A flat list of every element (local name, attributes and text) in an XML
/// file. External entities stay off (XMLParser's default), so a hostile OPF
/// can't make Koios read other files or reach the network.
final class XMLElements: NSObject, XMLParserDelegate {
    struct Element {
        let name: String
        let attributes: [String: String]
        /// Text directly inside the element (not its children's), capped at
        /// `maxTextLength`. Enough for titles and author names.
        var text = ""
    }

    private(set) var elements: [Element] = []
    private static let maxElements = 20_000
    private static let maxTextLength = 1000
    /// Indices of the elements currently open, innermost last.
    private var open: [Int] = []

    init(data: Data) {
        super.init()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = self
        parser.parse()
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName: String?,
        attributes: [String: String] = [:]
    ) {
        guard elements.count < Self.maxElements else {
            parser.abortParsing()
            return
        }
        // With namespaces on, attribute keys can arrive prefixed ("opf:role").
        var plain: [String: String] = [:]
        for (key, value) in attributes {
            let local = key.split(separator: ":").last.map(String.init) ?? key
            if plain[local] == nil { plain[local] = value }
        }
        elements.append(Element(name: elementName, attributes: plain))
        open.append(elements.count - 1)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        _ = open.popLast()
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard let index = open.last, elements[index].text.count < Self.maxTextLength else { return }
        elements[index].text += string.prefix(Self.maxTextLength - elements[index].text.count)
    }
}
