import Foundation
import Unrar

/// A book's place in a series: from the file itself, or set by hand.
struct BookSeries: Codable, Hashable, Sendable {
    var name: String
    /// 1, 2, 1.5… Nil when the file names a series but not a position.
    var number: Double?
    /// Set with "Set Series…" (or a confirmed suggestion). Never replaced by
    /// what a newer copy of the file says.
    var isManual = false
}

/// Series and fandoms as the file states them.
struct FileSeriesInfo: Equatable, Sendable {
    var series: BookSeries?
    /// AO3 works only: the fandoms on the work's title page.
    var fandoms: [String] = []

    static let none = FileSeriesInfo()
}

/// Reads series info out of EPUB package files and comics' ComicInfo.xml,
/// and AO3 fandoms out of a work's title page. Everything here reads
/// untrusted files, so sizes are capped like the cover and title readers.
enum SeriesMetadata {
    /// Bumped when Koios learns to read more, so books already in the
    /// library get read again once (`LibraryStore.fillMissingSeries`).
    static let currentScan = 1

    private static let maxXMLBytes = 2 * 1024 * 1024
    /// AO3 title pages are tiny; only the first few content files are tried.
    private static let maxPrefaceFiles = 3

    /// Blocking; call off the main actor.
    static func read(format: Book.Format, at url: URL) -> FileSeriesInfo {
        switch format {
        case .epub: epub(at: url)
        case .cbz, .cbr: FileSeriesInfo(series: comic(at: url))
        case .pdf, .mp3, .m4b, .m4a, .audiobook, .mobi, .azw3, .html: .none
        }
    }

    // MARK: EPUB

    static func epub(at url: URL) -> FileSeriesInfo {
        guard let zip = try? ZipIndex(url: url),
              let package = try? EPUBCover.package(in: zip)
        else { return .none }
        let elements = package.elements.elements
        var info = FileSeriesInfo(series: series(inPackage: elements))
        if isAO3(elements) {
            info.fandoms = ao3Fandoms(in: zip, package: package)
        }
        return info
    }

    /// EPUB 3 `belongs-to-collection` (when its type is series or unstated),
    /// else Calibre's `calibre:series` / `calibre:series_index`, which AO3
    /// downloads and most Calibre-made EPUBs carry.
    static func series(inPackage elements: [XMLElements.Element]) -> BookSeries? {
        let metas = elements.filter { $0.name == "meta" }
        for collection in metas where collection.attributes["property"] == "belongs-to-collection" {
            let name = collection.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            let refined = collection.attributes["id"].map { id in metas.filter { $0.attributes["refines"] == "#" + id } } ?? []
            let refinement = { (property: String) in
                refined.first { $0.attributes["property"] == property }?.text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let type = refinement("collection-type"), type != "series" { continue }
            return BookSeries(name: name, number: refinement("group-position").flatMap(number))
        }
        let calibre = { (name: String) in
            metas.first { $0.attributes["name"] == name }?.attributes["content"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let name = calibre("calibre:series"), !name.isEmpty else { return nil }
        return BookSeries(name: name, number: calibre("calibre:series_index").flatMap(number))
    }

    static func isAO3(_ elements: [XMLElements.Element]) -> Bool {
        elements.contains { $0.name == "publisher" && $0.text.localizedCaseInsensitiveContains("Archive of Our Own") }
    }

    /// AO3 lists fandoms on the title page as `<dt>Fandom:</dt><dd><a>…</a>, <a>…</a></dd>`
    /// ("Fandoms:" for several). The OPF's subjects mix every tag type, so this
    /// page is the only place the fandom is marked as one.
    static func ao3Fandoms(in zip: ZipIndex, package: (path: String, elements: XMLElements)) -> [String] {
        let elements = package.elements.elements
        let manifest = Dictionary(
            elements.filter { $0.name == "item" }.compactMap { item in item.attributes["id"].flatMap { id in item.attributes["href"].map { (id, $0) } } },
            uniquingKeysWith: { first, _ in first }
        )
        let spine = elements.filter { $0.name == "itemref" }.compactMap { $0.attributes["idref"].flatMap { manifest[$0] } }
        for href in spine.prefix(maxPrefaceFiles) {
            let path = EPUBCover.resolve(href, relativeTo: package.path)
            guard let entry = zip.entry(at: path), let data = try? zip.contents(of: entry, maxSize: maxXMLBytes) else { continue }
            let found = fandoms(inPreface: XMLElements(data: data).elements)
            if !found.isEmpty { return found }
        }
        return []
    }

    /// The link texts in the `<dd>` after a `<dt>` starting "Fandom".
    static func fandoms(inPreface elements: [XMLElements.Element]) -> [String] {
        guard let label = elements.firstIndex(where: {
            $0.name == "dt" && $0.text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("fandom")
        }) else { return [] }
        var names: [String] = []
        var inValue = false
        for element in elements[(label + 1)...] {
            if element.name == "dt" { break }
            if element.name == "dd" {
                if inValue { break }
                inValue = true
            } else if inValue, element.name == "a" {
                let name = element.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty { names.append(name) }
            }
        }
        return names
    }

    // MARK: Comics

    /// ComicInfo.xml (ComicRack's format, also written by Mylar, Komga and
    /// others): Series, then Number, else Volume.
    static func comic(at url: URL) -> BookSeries? {
        guard let data = comicInfoData(at: url) else { return nil }
        return series(inComicInfo: XMLElements(data: data).elements)
    }

    static func series(inComicInfo elements: [XMLElements.Element]) -> BookSeries? {
        let text = { (name: String) in
            elements.first { $0.name == name }?.text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let name = text("Series"), !name.isEmpty else { return nil }
        let number = text("Number").flatMap(number) ?? text("Volume").flatMap(number)
        return BookSeries(name: name, number: number)
    }

    /// ComicInfo.xml at the archive's top level, or the shallowest one.
    private static func comicInfoData(at url: URL) -> Data? {
        guard let kind = try? ComicArchive.kind(of: url) else { return nil }
        let isComicInfo = { (path: String) in (path as NSString).lastPathComponent.lowercased() == "comicinfo.xml" }
        let depth = { (path: String) in path.split(separator: "/").count }

        switch kind {
        case .zip:
            guard let zip = try? ZipIndex(url: url),
                  let entry = zip.entries.filter({ !$0.isDirectory && isComicInfo($0.path) }).min(by: { depth($0.path) < depth($1.path) })
            else { return nil }
            return try? zip.contents(of: entry, maxSize: maxXMLBytes)

        case .rar:
            guard let archive = try? Unrar.Archive(fileURL: url),
                  !archive.isHeaderEncrypted, !archive.isVolume,
                  let entry = (try? archive.entries())?
                      .filter({ !$0.directory && !$0.encrypted && isComicInfo($0.fileName) })
                      .min(by: { depth($0.fileName) < depth($1.fileName) }),
                  entry.uncompressedSize <= UInt64(maxXMLBytes)
            else { return nil }
            let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("koios-comicinfo-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: scratch) }
            guard (try? ComicArchive.extractRAR(at: url, targets: [entry.fileName: scratch]) { _ in }) != nil,
                  let size = try? scratch.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= maxXMLBytes
            else { return nil }
            return try? Data(contentsOf: scratch)

        case .pdf:
            return nil
        }
    }

    // MARK: Numbers

    /// "2", "2.5", "02", " 3 ", "1,5" → number; "Two", "" → nil. Negative and
    /// absurd values are dropped rather than sorted strangely.
    static func number(_ text: String) -> Double? {
        let cleaned = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard let value = Double(cleaned), value.isFinite, value >= 0, value < 1_000_000 else { return nil }
        return value
    }
}
