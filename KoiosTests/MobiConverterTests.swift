@testable import Koios
import XCTest

/// Kindle books → EPUB at import. MOBI 6 test books are built here
/// (`TestMobi`); KF8 uses a real AZW3, Standard Ebooks' public-domain (CC0)
/// "The Time Machine" (Fixtures/the-time-machine.azw3), since a hand-built
/// one would only check the reader against my own reading of the format.
final class MobiConverterTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Decompression

    func testPalmDOCDecompression() throws {
        XCTAssertEqual(try MobiFile.palmDOCDecompress([0x41]), Array("A".utf8))
        XCTAssertEqual(try MobiFile.palmDOCDecompress([0xC1]), Array(" A".utf8), "space + character")
        XCTAssertEqual(try MobiFile.palmDOCDecompress([0x02, 0xF0, 0x80]), [0xF0, 0x80], "literal run")
        // "abc", then 3 bytes from 3 back.
        XCTAssertEqual(try MobiFile.palmDOCDecompress([0x61, 0x62, 0x63, 0x80, 0x18]), Array("abcabc".utf8))
        XCTAssertThrowsError(try MobiFile.palmDOCDecompress([0x80, 0x18]), "a copy from before the start")
        XCTAssertThrowsError(try MobiFile.palmDOCDecompress([0x05, 0x41]), "a literal run past the end")
    }

    func testTrailingEntriesAreTrimmed() {
        // One trailing entry (flag bit 1): two bytes plus its size byte.
        XCTAssertEqual(MobiFile.trimTrailingEntries(Array("text".utf8) + [0x01, 0x02, 0x83], flags: 2), Array("text".utf8))
        // Multibyte overlap (bit 0): the low two bits of the last byte + 1.
        XCTAssertEqual(MobiFile.trimTrailingEntries(Array("text".utf8) + [0xE2, 0x01], flags: 1), Array("text".utf8))
        XCTAssertEqual(MobiFile.trimTrailingEntries([0x83], flags: 2), [], "never trims past the start")
    }

    // MARK: The EPUB

    func testBookBecomesAnEPUBWithChaptersLinksImagesAndContents() throws {
        let epub = try epubFile(TestMobi.sample())
        let zip = try ZipIndex(url: epub)
        XCTAssertEqual(zip.entries.first?.path, "mimetype")
        XCTAssertEqual(zip.entries.first?.method, 0, "mimetype must be stored")

        // Three pages: the trailing empty one after the last page break is dropped.
        let paths = Set(zip.entries.map(\.path))
        XCTAssertTrue(paths.isSuperset(of: ["OEBPS/part0001.html", "OEBPS/part0002.html", "OEBPS/part0003.html", "OEBPS/images/00001.png"]))
        XCTAssertFalse(paths.contains("OEBPS/part0004.html"))

        let one = try text(zip, "OEBPS/part0001.html")
        let two = try text(zip, "OEBPS/part0002.html")
        let target = TestMobi.sampleTargets.two
        XCTAssertTrue(one.contains("href=\"part0002.html#fp\(target)\""), one)
        XCTAssertTrue(one.contains("Café"), "UTF-8 text survives")
        XCTAssertTrue(one.contains("text-indent: 2em"), one)
        XCTAssertFalse(one.contains("mbp:"), one)
        XCTAssertTrue(two.contains("<span id=\"fp\(target)\"></span>"), two)
        XCTAssertTrue(two.contains("margin-top: 1em"), two)
        XCTAssertTrue(two.contains("<span style=\"font-size: 1.5em\">Two</span>"), two)
        XCTAssertTrue(two.contains("src=\"images/00001.png\""), two)

        let nav = try text(zip, "OEBPS/nav.xhtml")
        XCTAssertTrue(nav.contains(#"<a href="part0001.html#fp\#(TestMobi.sampleTargets.one)">One &amp; Only</a>"#), nav)
        XCTAssertTrue(nav.contains(#"<a href="part0002.html#fp\#(target)">Two</a>"#), nav)

        let opf = try text(zip, "OEBPS/content.opf")
        XCTAssertTrue(opf.contains("<dc:title>Test Book</dc:title>"), opf)
        XCTAssertTrue(opf.contains("<dc:creator>Ada Writer</dc:creator>"), opf)
        XCTAssertTrue(opf.contains(#"properties="cover-image""#), opf)
        XCTAssertFalse(paths.contains("OEBPS/cover.html"), "the text already shows the cover image")
        XCTAssertEqual(try EPUBCover.imageData(in: epub), TestMobi.png)
    }

    func testCoverPageIsAddedWhenTheTextDoesntShowIt() throws {
        let epub = try epubFile(TestMobi.build(html: "<html><body><p>Only text</p></body></html>", images: [TestMobi.png]))
        let zip = try ZipIndex(url: epub)
        XCTAssertTrue(try text(zip, "OEBPS/cover.html").contains("images/00001.png"))
        let package = try MobiConverter.package(fromMobi: TestMobi.build(html: "<html><body><p>Only text</p></body></html>", images: [TestMobi.png]))
        XCTAssertEqual(package.spine.first?.path, "cover.html", "the cover page comes first")
    }

    func testRefusals() {
        XCTAssertThrowsError(try MobiConverter.epub(fromMobi: Data("not a book at all, just some text that is long enough to have a header....".utf8))) {
            XCTAssertEqual($0 as? MobiError, .notAMobi)
        }
        XCTAssertThrowsError(try MobiConverter.epub(fromMobi: TestMobi.build(html: "<p>x</p>", encryption: 2))) {
            XCTAssertEqual($0 as? MobiError, .drmProtected)
        }
        XCTAssertThrowsError(try MobiConverter.epub(fromMobi: TestMobi.build(html: "<p>x</p>", version: 8))) {
            guard case .damaged = $0 as? MobiError else { return XCTFail("\($0)") }
        }
        XCTAssertThrowsError(try MobiConverter.epub(fromMobi: TestMobi.build(html: "<p>x</p>", compression: 17480))) {
            guard case .unsupported = $0 as? MobiError else { return XCTFail("\($0)") }
        }
    }

    /// The file is untrusted: damaged copies must fail or convert, never crash.
    func testDamagedFilesNeverCrash() {
        let good = [UInt8](TestMobi.sample())
        var generator = SystemRandomNumberGenerator()
        for round in 0 ..< 300 {
            var bad = good
            if round % 3 == 0 {
                bad = Array(bad.prefix(Int.random(in: 0 ..< bad.count, using: &generator)))
            } else {
                for _ in 0 ..< 8 {
                    bad[Int.random(in: 0 ..< bad.count, using: &generator)] = UInt8.random(in: 0 ... 255, using: &generator)
                }
            }
            _ = try? MobiConverter.epub(fromMobi: Data(bad))
        }
    }

    // MARK: KF8

    private func timeMachine() throws -> Data {
        try Data(contentsOf: XCTUnwrap(Bundle(for: Self.self).url(forResource: "the-time-machine", withExtension: "azw3")))
    }

    func testKF8BookBecomesItsXHTMLFilesWithStylesLinksAndContents() throws {
        let package = try MobiConverter.package(fromMobi: timeMachine())
        XCTAssertEqual(package.metadata.title, "The Time Machine")
        XCTAssertEqual(package.metadata.authors, ["H. G. Wells"])

        // 18 files, all well-formed XHTML, after a cover page.
        let parts = package.spine.filter { $0.path.hasPrefix("part") }
        XCTAssertEqual(parts.count, 18)
        XCTAssertEqual(package.spine.first?.path, "cover.html")
        XCTAssertTrue(parts.allSatisfy { $0.mediaType == "application/xhtml+xml" })

        func page(_ path: String) throws -> String {
            String(decoding: try XCTUnwrap(package.spine.first { $0.path == path }).data, as: UTF8.self)
        }
        let all = (package.spine + package.resources.filter { $0.mediaType == "text/css" }).map { String(decoding: $0.data, as: UTF8.self) }
        XCTAssertFalse(all.contains { $0.contains("kindle:") }, "every Kindle URL is rewritten")
        XCTAssertFalse(all.contains { $0.contains("srcset") }, "srcset pointed at images that aren't in the file")

        // Stylesheets and images resolve to files that exist.
        let resourcePaths = Set(package.resources.map(\.path))
        let imprint = try page("part0001.xhtml")
        XCTAssertTrue(imprint.contains(#"href="styles/flow0001.css""#), imprint)
        XCTAssertTrue(resourcePaths.contains("styles/flow0001.css"))
        let image = try XCTUnwrap(imprint.firstMatch(of: #/src="(images/[^"]+)"/#)?.output.1)
        XCTAssertTrue(resourcePaths.contains(String(image)), "\(image)")

        // A footnote and its way back, across files.
        XCTAssertTrue(try page("part0009.xhtml").contains(#"href="part0015.xhtml#note-1""#))
        XCTAssertTrue(try page("part0015.xhtml").contains(#"href="part0009.xhtml#noteref-1""#))

        // Contents: chapter headings with no id get one made from their aid.
        XCTAssertEqual(package.toc.count, 18)
        XCTAssertEqual(package.toc.first?.label, "Titlepage")
        XCTAssertEqual(package.toc.first?.href, "part0000.xhtml#titlepage")
        let two = try XCTUnwrap(package.toc.first { $0.label == "II" })
        let id = try XCTUnwrap(two.href.split(separator: "#").last)
        XCTAssertTrue(two.href.hasPrefix("part0003.xhtml#"))
        XCTAssertTrue(try page("part0003.xhtml").contains("id=\"\(id)\""), "the target id exists")

        XCTAssertNotNil(package.resources.first(where: \.isCover))
    }

    /// Joint file: MOBI 6, BOUNDARY, KF8. The KF8 half wins; if it's
    /// broken, the MOBI 6 half still opens.
    func testJointFilePrefersKF8AndFallsBackToMobi6() throws {
        let kf8 = try timeMachine()
        let joint = try TestMobi.joint(mobi6: TestMobi.sample(), kf8: kf8)
        XCTAssertEqual(try MobiConverter.package(fromMobi: joint).metadata.title, "The Time Machine")

        // Break the KF8 skeleton index (its INDX magic) so only MOBI 6 is left.
        var broken = [UInt8](joint)
        for range in TestMobi.recordRanges(joint).dropFirst(TestMobi.recordRanges(TestMobi.sample()).count + 1)
        where broken[range].starts(with: Array("INDX".utf8)) {
            broken[range.lowerBound] = UInt8(ascii: "X")
        }
        XCTAssertEqual(try MobiConverter.package(fromMobi: Data(broken)).metadata.title, "Test Book")
    }

    func testKF8DamagedCopiesNeverCrash() throws {
        let good = [UInt8](try timeMachine())
        var generator = SystemRandomNumberGenerator()
        for _ in 0 ..< 40 {
            var bad = good
            // Hit the headers, indexes and text alike.
            for _ in 0 ..< 16 {
                bad[Int.random(in: 0 ..< bad.count, using: &generator)] = UInt8.random(in: 0 ... 255, using: &generator)
            }
            for _ in 0 ..< 4 {
                bad[Int.random(in: 0 ..< min(4096, bad.count), using: &generator)] = UInt8.random(in: 0 ... 255, using: &generator)
            }
            _ = try? MobiConverter.epub(fromMobi: Data(bad))
        }
    }

    func testBase32() {
        XCTAssertEqual(KF8Book.base32("0015"), 37)
        XCTAssertEqual(KF8Book.base32("000000004J"), 147)
        XCTAssertNil(KF8Book.base32("00W0"))
        XCTAssertEqual(KF8Book.base32(37, width: 4), "0015")
    }

    // MARK: Import

    @MainActor
    func testImportedAZW3IsStoredAsAnEPUB() async throws {
        let library = LibraryStore(root: folder.appendingPathComponent("Library", isDirectory: true))
        defer { for book in library.books { library.remove(book) } }
        let file = folder.appendingPathComponent("the-time-machine.azw3")
        try timeMachine().write(to: file)

        let summary = await library.importFiles([file])
        let book = try XCTUnwrap(summary.imported.first?.book, summary.failures.joined())
        XCTAssertEqual(book.format, .epub)
        XCTAssertEqual(book.title, "The Time Machine")
        XCTAssertEqual(book.originalFileName, "the-time-machine.azw3")
    }

    @MainActor
    func testImportedMobiIsStoredAsAnEPUB() async throws {
        let library = LibraryStore(root: folder.appendingPathComponent("Library", isDirectory: true))
        defer { for book in library.books { library.remove(book) } }
        let file = folder.appendingPathComponent("Test Book.mobi")
        try TestMobi.sample().write(to: file)

        let summary = await library.importFiles([file])
        let book = try XCTUnwrap(summary.imported.first?.book, summary.failures.joined())
        XCTAssertEqual(book.format, .epub)
        XCTAssertTrue(book.fileName.hasSuffix(".epub"))
        XCTAssertEqual(book.originalFileName, "Test Book.mobi")
        XCTAssertEqual(book.title, "Test Book")
    }

    @MainActor
    func testDRMMobiImportSaysSo() async throws {
        let library = LibraryStore(root: folder.appendingPathComponent("Library", isDirectory: true))
        let file = folder.appendingPathComponent("Locked.mobi")
        try TestMobi.build(html: "<p>x</p>", encryption: 2).write(to: file)

        let summary = await library.importFiles([file])
        XCTAssertTrue(summary.imported.isEmpty)
        XCTAssertTrue(summary.failures.joined().contains("DRM"), summary.failures.joined())
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: library.libraryFolder.path).count, 0, "nothing left behind")
    }

    // MARK: Helpers

    private func epubFile(_ mobi: Data) throws -> URL {
        let url = folder.appendingPathComponent("\(UUID().uuidString).epub")
        try MobiConverter.epub(fromMobi: mobi).write(to: url)
        return url
    }

    private func text(_ zip: ZipIndex, _ path: String) throws -> String {
        let entry = try XCTUnwrap(zip.entry(at: path), path)
        return String(decoding: try zip.contents(of: entry), as: UTF8.self)
    }
}

/// Writes small MOBI files: a Palm database with a MOBI header, EXTH
/// metadata, uncompressed text records and image records.
enum TestMobi {
    static let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3, 4])

    /// Byte offsets the sample's links point at.
    static var sampleTargets: (one: Int, two: Int) {
        let html = sampleHTML
        func offset(_ marker: String) -> Int { html.utf8.count - html.components(separatedBy: marker).dropFirst().joined(separator: marker).utf8.count - marker.utf8.count }
        return (offset("<p width=\"2em\">"), offset("<p height=\"1em\">"))
    }

    /// Three pages and an empty one, a contents page at the end, a link from
    /// page one to page two, one image and Kindle paragraph spacing. Link
    /// offsets are 10 digits, as kindlegen writes them, so filling them in
    /// doesn't move anything.
    private static var sampleHTML: String {
        """
        <html><head><guide><reference type="toc" title="Contents" filepos=@TOC______ /></guide></head><body>\
        <p width="2em">Café one <a filepos=@TWO______>to two</a></p><mbp:pagebreak/>\
        <p height="1em"><font size="5">Two</font></p><p><img recindex="00001" width="10" height="10"></img></p><mbp:pagebreak/>\
        <p>Contents</p><p><a filepos=@ONE______>One &amp; Only</a></p><p><a filepos=@TWO______>Two</a></p>\
        <mbp:pagebreak/> <a ></a></body></html>
        """
    }

    static func sample() -> Data {
        var html = sampleHTML
        let targets = sampleTargets
        let toc = html.utf8.count - html.components(separatedBy: "<p>Contents</p>").last!.utf8.count - "<p>Contents</p>".utf8.count
        for (marker, value) in [("@TOC______", toc), ("@ONE______", targets.one), ("@TWO______", targets.two)] {
            html = html.replacingOccurrences(of: marker, with: String(format: "%010d", value))
        }
        return build(html: html, images: [png], coverOffset: 0)
    }

    /// A joint file: the MOBI 6 book's records, a BOUNDARY record, then the
    /// KF8 book's records. KF8 record numbers count from its own header, so
    /// they still hold.
    static func joint(mobi6: Data, kf8: Data) -> Data {
        let a = [UInt8](mobi6), b = [UInt8](kf8)
        let records = recordRanges(mobi6).map { Array(a[$0]) } + [Array("BOUNDARY".utf8) + [0, 0, 0, 0]] + recordRanges(kf8).map { Array(b[$0]) }
        return palmDatabase(records)
    }

    static func recordRanges(_ data: Data) -> [Range<Int>] {
        let bytes = [UInt8](data)
        let count = Int(bytes[76]) << 8 | Int(bytes[77])
        var starts = (0 ..< count).map { i in (0 ..< 4).reduce(0) { $0 << 8 | Int(bytes[78 + i * 8 + $1]) } }
        starts.append(bytes.count)
        return (0 ..< count).map { starts[$0] ..< starts[$0 + 1] }
    }

    static func build(
        html: String,
        title: String = "Test Book",
        author: String = "Ada Writer",
        images: [Data] = [],
        coverOffset: Int? = 0,
        encryption: UInt16 = 0,
        version: UInt32 = 6,
        compression: UInt16 = 1
    ) -> Data {
        let text = [UInt8](html.utf8)
        // Text records of 4096 bytes, each with one trailing entry (flags = 2).
        var textRecords: [[UInt8]] = stride(from: 0, to: max(text.count, 1), by: 4096).map {
            Array(text[$0 ..< min($0 + 4096, text.count)]) + [0x01, 0x02, 0x83]
        }
        if textRecords.isEmpty { textRecords = [[0x83]] }

        var exth: [(UInt32, [UInt8])] = [(503, Array(title.utf8)), (100, Array(author.utf8))]
        if let coverOffset, !images.isEmpty { exth.append((201, be32(UInt32(coverOffset)))) }
        var exthBytes: [UInt8] = []
        for (type, value) in exth { exthBytes += be32(type) + be32(UInt32(value.count + 8)) + value }
        exthBytes = Array("EXTH".utf8) + be32(UInt32(exthBytes.count + 12)) + be32(UInt32(exth.count)) + exthBytes

        let headerLength = 0xE8
        var mobi = [UInt8](repeating: 0, count: headerLength)
        func put32(_ offset: Int, _ value: UInt32) { mobi.replaceSubrange(offset - 16 ..< offset - 12, with: be32(value)) }
        mobi.replaceSubrange(0 ..< 4, with: Array("MOBI".utf8))
        put32(20, UInt32(headerLength))
        put32(24, 2)
        put32(28, 65001)
        put32(32, 42)
        put32(36, version)
        let firstImage = 1 + textRecords.count
        put32(0x50, UInt32(firstImage))
        put32(0x54, UInt32(16 + headerLength + exthBytes.count))
        put32(0x58, UInt32(title.utf8.count))
        put32(0x6C, images.isEmpty ? 0xFFFF_FFFF : UInt32(firstImage))
        put32(0x80, 0x40)
        mobi[0xF2 - 16] = 0
        mobi[0xF3 - 16] = 2

        var record0 = be16(compression) + be16(0) + be32(UInt32(text.count)) + be16(UInt16(textRecords.count))
            + be16(4096) + be16(encryption) + be16(0)
        record0 += mobi + exthBytes + Array(title.utf8)

        let records = [record0] + textRecords + images.map { [UInt8]($0) } + [Array("FLIS".utf8) + [0, 0, 0, 8]]
        return palmDatabase(records)
    }

    private static func palmDatabase(_ records: [[UInt8]]) -> Data {
        var out = [UInt8](repeating: 0, count: 78)
        out.replaceSubrange(0 ..< 9, with: Array("Test_Book".utf8))
        out.replaceSubrange(60 ..< 68, with: Array("BOOKMOBI".utf8))
        out.replaceSubrange(76 ..< 78, with: be16(UInt16(records.count)))
        var offset = 78 + records.count * 8 + 2
        for (index, record) in records.enumerated() {
            out += be32(UInt32(offset)) + be32(UInt32(index * 2))
            offset += record.count
        }
        out += [0, 0]
        for record in records { out += record }
        return Data(out)
    }

    private static func be16(_ value: UInt16) -> [UInt8] { [UInt8(value >> 8), UInt8(value & 0xFF)] }
    private static func be32(_ value: UInt32) -> [UInt8] { (0 ..< 4).map { UInt8((value >> (24 - 8 * $0)) & 0xFF) } }
}
