@testable import Koios
import XCTest

/// Reading series info out of files, and the rules that turn it into
/// shelves and suggestions.
final class SeriesMetadataTests: XCTestCase {
    private func elements(_ xml: String) -> [XMLElements.Element] {
        XMLElements(data: Data(xml.utf8)).elements
    }

    func testCalibreSeriesAsAO3WritesIt() {
        let opf = elements("""
        <package xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/"><metadata>
          <dc:publisher>Archive of Our Own</dc:publisher>
          <meta name="calibre:series" content="The Long Way Home"/>
          <meta name="calibre:series_index" content="3"/>
        </metadata></package>
        """)
        XCTAssertEqual(SeriesMetadata.series(inPackage: opf), BookSeries(name: "The Long Way Home", number: 3))
        XCTAssertTrue(SeriesMetadata.isAO3(opf))
    }

    func testEPUB3CollectionWinsAndNonSeriesCollectionsAreSkipped() {
        let opf = elements("""
        <package xmlns="http://www.idpf.org/2007/opf"><metadata>
          <meta property="belongs-to-collection" id="set">Box Set</meta>
          <meta refines="#set" property="collection-type">set</meta>
          <meta property="belongs-to-collection" id="c1">Dungeon Crawler Carl</meta>
          <meta refines="#c1" property="collection-type">series</meta>
          <meta refines="#c1" property="group-position">2</meta>
          <meta name="calibre:series" content="Something Else"/>
        </metadata></package>
        """)
        XCTAssertEqual(SeriesMetadata.series(inPackage: opf), BookSeries(name: "Dungeon Crawler Carl", number: 2))
        XCTAssertFalse(SeriesMetadata.isAO3(opf))
    }

    func testNoSeries() {
        XCTAssertNil(SeriesMetadata.series(inPackage: elements("<package><metadata/></package>")))
    }

    func testAO3FandomsFromTitlePage() {
        let page = elements("""
        <html xmlns="http://www.w3.org/1999/xhtml"><body><div class="meta"><dl class="tags">
          <dt>Rating:</dt><dd><a href="x">Teen And Up Audiences</a></dd>
          <dt>Fandoms:</dt><dd><a href="x">Dungeon Crawler Carl</a>, <a href="y">Original Work</a></dd>
          <dt>Additional Tags:</dt><dd><a href="z">Fluff</a></dd>
        </dl></div></body></html>
        """)
        XCTAssertEqual(SeriesMetadata.fandoms(inPreface: page), ["Dungeon Crawler Carl", "Original Work"])
        XCTAssertEqual(SeriesMetadata.fandoms(inPreface: elements("<html><body><p>Hi</p></body></html>")), [])
    }

    func testComicInfo() {
        let info = elements("<ComicInfo><Series>Saga</Series><Number>12</Number><Volume>2</Volume></ComicInfo>")
        XCTAssertEqual(SeriesMetadata.series(inComicInfo: info), BookSeries(name: "Saga", number: 12))
        let volumeOnly = elements("<ComicInfo><Series>Saga</Series><Volume>2</Volume></ComicInfo>")
        XCTAssertEqual(SeriesMetadata.series(inComicInfo: volumeOnly)?.number, 2)
        XCTAssertNil(SeriesMetadata.series(inComicInfo: elements("<ComicInfo><Number>1</Number></ComicInfo>")))
    }

    func testNumbers() {
        XCTAssertEqual(SeriesMetadata.number("2"), 2)
        XCTAssertEqual(SeriesMetadata.number(" 1.5 "), 1.5)
        XCTAssertEqual(SeriesMetadata.number("1,5"), 1.5)
        XCTAssertNil(SeriesMetadata.number("Two"))
        XCTAssertNil(SeriesMetadata.number("-1"))
        XCTAssertNil(SeriesMetadata.number("inf"))
    }
}

final class SeriesShelfTests: XCTestCase {
    private func book(_ title: String, series: String? = nil, number: Double? = nil, author: String? = nil, fandom: String? = nil, added: TimeInterval = 0) -> Book {
        var book = Book(
            id: UUID(), title: title, format: .epub, fileName: "\(title).epub", originalFileName: title,
            addedAt: Date(timeIntervalSince1970: added), lastOpenedAt: nil, originalBookmark: nil,
            originalDeletedByKoios: false, position: nil, status: nil, finishedAt: nil,
            identity: author.map { WorkIdentity(title: title, authors: [$0]) }
        )
        book.series = series.map { BookSeries(name: $0, number: number) }
        book.fandoms = fandom.map { [$0] }
        return book
    }

    func testSeriesSortAndShelves() {
        let books = [
            book("Loose"),
            book("Saga Ten", series: "Saga", number: 10),
            book("Carl One", series: "Dungeon Crawler Carl", number: 1),
            book("Saga Two", series: "saga", number: 2),
            book("Only One", series: "Alone", number: 1),
            book("Saga Half", series: "Saga", number: 1.5),
        ]
        let arranged = LibraryOrder.arrange(books, by: .series, showing: .all)
        XCTAssertEqual(arranged.map(\.title), ["Only One", "Carl One", "Saga Half", "Saga Two", "Saga Ten", "Loose"])

        let entries = LibraryOrder.shelves(arranged)
        // "Alone" and Carl have one book each here: plain rows. Saga (any case) is a shelf.
        XCTAssertEqual(entries.count, 4)
        guard case let .shelf(name, shelf) = entries[2] else { return XCTFail("expected a shelf") }
        XCTAssertEqual(name, "Saga")
        XCTAssertEqual(shelf.map(\.title), ["Saga Half", "Saga Two", "Saga Ten"])
    }

    func testRemovedSeriesDoesNotShelve() {
        var removed = book("Removed")
        removed.series = BookSeries(name: "", number: nil, isManual: true)
        XCTAssertNil(removed.seriesName)
    }

    func testTitleParts() {
        func parts(_ title: String) -> String? {
            SeriesSuggestions.titleParts(title).map { "\($0.base)|\(formatSeriesNumber($0.number))" }
        }
        XCTAssertEqual(parts("Dungeon Crawler Carl Book 2: Carl's Doomsday Scenario"), "Dungeon Crawler Carl|2")
        XCTAssertEqual(parts("Saga, Vol. 3"), "Saga|3")
        XCTAssertEqual(parts("Saga #12"), "Saga|12")
        XCTAssertEqual(parts("The Wandering Inn Volume 1.5"), "The Wandering Inn|1.5")
        XCTAssertEqual(parts("Saga 02"), "Saga|2")
        // Real Dungeon Crawler Carl EPUB titles: the series comes after the book's name.
        XCTAssertEqual(parts("A Parade of Horribles: Dungeon Crawler Carl, Book 8"), "Dungeon Crawler Carl|8")
        XCTAssertEqual(parts("Carl's Doomsday Scenario: Dungeon Crawler Carl Book 2"), "Dungeon Crawler Carl|2")
        XCTAssertEqual(parts("Saga - Vol. 4"), "Saga|4")
        // No series anywhere in the title: nothing to guess from.
        XCTAssertNil(parts("Henry, Christina - Red Queen"))
        XCTAssertNil(parts("Looking Glass"))
        XCTAssertNil(parts("The Tower"))
        XCTAssertNil(parts("1984"))
    }

    func testSeriesAfterTheBookNameGroupsTogether() {
        let books = [
            book("A Parade of Horribles: Dungeon Crawler Carl, Book 8"),
            book("Carl's Doomsday Scenario: Dungeon Crawler Carl Book 2"),
            book("Dungeon Crawler Carl"),
        ]
        let found = SeriesSuggestions.find(in: books, dismissed: [])
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found[0].name, "Dungeon Crawler Carl")
        XCTAssertEqual(found[0].bookIDs, [books[1].id, books[0].id])
        XCTAssertEqual(found[0].numbers[books[0].id], 8)
    }

    func testNumberedTitlesSuggestOnlyWithTwoDifferentNumbers() {
        let books = [
            book("Dungeon Crawler Carl Book 2"), book("Dungeon Crawler Carl Book 1"), book("dungeon crawler carl, book 3"),
            book("Saga #1"), book("Saga #1"),
            book("The Tower"), book("The Tower Guard"),
        ]
        let found = SeriesSuggestions.find(in: books, dismissed: [])
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found[0].name, "Dungeon Crawler Carl")
        XCTAssertEqual(found[0].bookIDs.compactMap { id in books.first { $0.id == id }?.title },
                       ["Dungeon Crawler Carl Book 1", "Dungeon Crawler Carl Book 2", "dungeon crawler carl, book 3"])
        XCTAssertEqual(SeriesSuggestions.find(in: books, dismissed: [found[0].id]).count, 0)
    }

    func testAO3AuthorAndFandomSuggestion() {
        let books = [
            book("Fic A", author: "inkwell", fandom: "Dungeon Crawler Carl", added: 2),
            book("Fic B", author: "Inkwell", fandom: "dungeon crawler carl", added: 1),
            book("Fic C", author: "inkwell", fandom: "Other Fandom"),
            book("Fic D", series: "Already a Series", author: "inkwell", fandom: "Dungeon Crawler Carl"),
        ]
        let found = SeriesSuggestions.find(in: books, dismissed: [])
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found[0].kind, .authorFandom)
        XCTAssertEqual(found[0].bookIDs, [books[1].id, books[0].id])
        XCTAssertEqual(found[0].name, "Dungeon Crawler Carl by inkwell")
    }

    func testBooksInASeriesAreNeverSuggested() {
        let books = [book("Saga #1", series: "Saga", number: 1), book("Saga #2")]
        XCTAssertTrue(SeriesSuggestions.find(in: books, dismissed: []).isEmpty)
    }
}

/// Import and update with a real (generated) EPUB.
@MainActor
final class SeriesImportTests: XCTestCase {
    private var folder: URL!
    private var library: LibraryStore!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        library = LibraryStore(root: folder.appendingPathComponent("Library", isDirectory: true))
    }

    override func tearDown() async throws {
        for book in library.books { library.remove(book) }
        try? FileManager.default.removeItem(at: folder)
    }

    /// Moving a series takes every book in it, even ones the Show filter
    /// hides, in one go; a folder that doesn't exist moves nothing.
    func testMovingASeriesMovesAllItsBooksWhateverTheFilter() async throws {
        _ = await library.importFiles([
            try makeAO3EPUB(named: "One.epub", title: "One", series: "Arc", index: 1),
            try makeAO3EPUB(named: "Two.epub", title: "Two", series: "Arc", index: 2),
        ])
        library.filter = .comics // hides both EPUBs
        let series = library.allBooks(inSeries: "Arc", folderID: nil, wholeLibrary: false)
        XCTAssertEqual(series.map(\.title), ["One", "Two"])
        XCTAssertTrue(library.books(inSeries: "Arc", folderID: nil, wholeLibrary: false).isEmpty, "the shelf itself is filtered")

        library.move(books: series.map(\.id), to: UUID())
        XCTAssertEqual(library.allBooks(in: nil).count, 2, "unknown folder: nothing moves")

        let shelf = try XCTUnwrap(library.createFolder(named: "Arc Shelf", in: nil))
        library.move(books: series.map(\.id), to: shelf.id)
        XCTAssertTrue(library.allBooks(in: nil).isEmpty)
        XCTAssertEqual(library.allBooks(inSeries: "Arc", folderID: shelf.id, wholeLibrary: false).count, 2)
    }

    /// A minimal AO3-style EPUB: Calibre series in the OPF, fandom on the title page.
    private func makeAO3EPUB(named name: String, title: String, series: String, index: Int, chapterText: String = "Hello") throws -> URL {
        let root = folder.appendingPathComponent("src-\(UUID().uuidString)", isDirectory: true)
        func write(_ path: String, _ text: String) throws {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try write("mimetype", "application/epub+zip")
        try write("META-INF/container.xml", """
        <?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
        <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>
        """)
        try write("OEBPS/content.opf", """
        <?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id">
        <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
          <dc:title>\(title)</dc:title><dc:creator>inkwell</dc:creator><dc:publisher>Archive of Our Own</dc:publisher>
          <dc:identifier id="id">\(UUID().uuidString)</dc:identifier><dc:language>en</dc:language>
          <meta name="calibre:series" content="\(series)"/><meta name="calibre:series_index" content="\(index)"/>
        </metadata>
        <manifest><item id="preface" href="preface.xhtml" media-type="application/xhtml+xml"/>
          <item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/></manifest>
        <spine><itemref idref="preface"/><itemref idref="ch1"/></spine></package>
        """)
        try write("OEBPS/preface.xhtml", """
        <html xmlns="http://www.w3.org/1999/xhtml"><body><dl class="tags">
        <dt>Fandom:</dt><dd><a href="https://archiveofourown.org/tags/x">Dungeon Crawler Carl</a></dd></dl></body></html>
        """)
        try write("OEBPS/ch1.xhtml", "<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><p>\(chapterText)</p></body></html>")

        let destination = folder.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: destination)
        let paths = ["mimetype", "META-INF/container.xml", "OEBPS/content.opf", "OEBPS/preface.xhtml", "OEBPS/ch1.xhtml"]
        try TestZip.stored(paths.map { ($0, try Data(contentsOf: root.appendingPathComponent($0))) }).write(to: destination)
        return destination
    }

    func testAO3SeriesAndFandomAreReadAtImport() async throws {
        let file = try makeAO3EPUB(named: "Part 2.epub", title: "Part Two", series: "The Long Way Home", index: 2)

        let summary = await library.importFiles([file])
        let book = try XCTUnwrap(summary.imported.first?.book, summary.failures.joined())
        XCTAssertEqual(book.series, BookSeries(name: "The Long Way Home", number: 2))
        XCTAssertEqual(book.fandoms, ["Dungeon Crawler Carl"])
        XCTAssertEqual(book.metadataScan, SeriesMetadata.currentScan)
    }

    func testUpdateRefreshesSeriesButKeepsOneSetByHand() async throws {
        _ = await library.importFiles([try makeAO3EPUB(named: "Fic.epub", title: "Fic", series: "Arc", index: 1)])
        let id = try XCTUnwrap(library.books.first?.id)

        // A newer copy moved the work to part 2 of the series: picked up.
        let newer = await library.importFiles([try makeAO3EPUB(named: "Fic.epub", title: "Fic", series: "Arc", index: 2, chapterText: "More")])
        _ = await library.applyUpdate(try XCTUnwrap(newer.updates.first, newer.failures.joined()))
        XCTAssertEqual(library.book(withID: id)?.series?.number, 2)

        // Set by hand: the next update leaves it alone.
        library.setSeries(id, name: "My Shelf", number: 7)
        let again = await library.importFiles([try makeAO3EPUB(named: "Fic.epub", title: "Fic", series: "Arc", index: 3, chapterText: "Even more")])
        _ = await library.applyUpdate(try XCTUnwrap(again.updates.first, again.failures.joined()))
        XCTAssertEqual(library.book(withID: id)?.series, BookSeries(name: "My Shelf", number: 7, isManual: true))
    }

    func testSeriesSpanFolders() async throws {
        _ = await library.importFiles([try makeAO3EPUB(named: "Two.epub", title: "Two", series: "Arc", index: 2)])
        _ = await library.importFiles([try makeAO3EPUB(named: "One.epub", title: "One", series: "arc", index: 1, chapterText: "1")])
        _ = await library.importFiles([try makeAO3EPUB(named: "Solo.epub", title: "Solo", series: "Alone", index: 1, chapterText: "s")])
        let folder = try XCTUnwrap(library.createFolder(named: "Shelf", in: nil))
        let two = try XCTUnwrap(library.books.first { $0.title == "Two" })
        library.move(book: two.id, to: folder.id)

        // A shelf across folders, and the one-book series as a plain row.
        let entries = library.allSeriesEntries
        XCTAssertEqual(entries.count, 2)
        guard case let .shelf(name, books) = entries[1] else { return XCTFail("expected Arc's shelf") }
        XCTAssertEqual(name.lowercased(), "arc")
        XCTAssertEqual(books.map(\.title), ["One", "Two"])
        XCTAssertEqual(library.books(inSeries: "ARC", folderID: nil, wholeLibrary: true).map(\.title), ["One", "Two"])
        XCTAssertEqual(library.books(inSeries: "Arc", folderID: nil, wholeLibrary: false).map(\.title), ["One"])

        // The Series filter shows only books in a series.
        library.filter = .series
        XCTAssertEqual(Set(library.recent(.added).map(\.title)), ["One", "Two", "Solo"])
    }

    func testSameAuthorBooksAreOfferedAndNumberedInOrder() async throws {
        _ = await library.importFiles([try makeAO3EPUB(named: "Alice.epub", title: "Alice", series: "", index: 0, chapterText: "a")])
        _ = await library.importFiles([try makeAO3EPUB(named: "Red Queen.epub", title: "Red Queen", series: "", index: 0, chapterText: "b")])
        _ = await library.importFiles([try makeAO3EPUB(named: "Looking Glass.epub", title: "Looking Glass", series: "", index: 0, chapterText: "c")])
        let byTitle = { (title: String) in self.library.books.first { $0.title == title }! }

        library.setSeries(byTitle("Alice").id, name: "Alice", number: 1)
        let offered = library.sameAuthorBooks(as: [byTitle("Alice").id])
        XCTAssertEqual(offered.map(\.title), ["Looking Glass", "Red Queen"])

        // Tapped in reading order: Red Queen, then Looking Glass.
        library.add([byTitle("Red Queen").id, byTitle("Looking Glass").id], toSeries: "Alice")
        XCTAssertEqual(byTitle("Red Queen").series?.number, 2)
        XCTAssertEqual(byTitle("Looking Glass").series?.number, 3)
        XCTAssertTrue(library.sameAuthorBooks(as: [byTitle("Alice").id]).isEmpty)
    }

    func testAcceptingASuggestionSetsTheSeries() async throws {
        for part in 1...2 {
            _ = await library.importFiles([try makeAO3EPUB(named: "Saga #\(part).epub", title: "Saga #\(part)", series: "", index: 0, chapterText: "\(part)")])
        }
        let suggestion = try XCTUnwrap(library.seriesSuggestions.first { $0.kind == .numberedTitles })
        library.accept(suggestion, as: "Saga")
        let numbers = library.books.compactMap(\.series).sorted { ($0.number ?? 0) < ($1.number ?? 0) }
        XCTAssertEqual(numbers, [BookSeries(name: "Saga", number: 1, isManual: true), BookSeries(name: "Saga", number: 2, isManual: true)])
        XCTAssertTrue(library.seriesSuggestions.filter { $0.kind == .numberedTitles }.isEmpty)
    }

    func testFixingASeriesByHand() async throws {
        _ = await library.importFiles([try makeAO3EPUB(named: "One.epub", title: "One", series: "DCC", index: 1, chapterText: "1")])
        _ = await library.importFiles([try makeAO3EPUB(named: "Two.epub", title: "Two", series: "Dungeon Crawler Carl", index: 2, chapterText: "2")])
        _ = await library.importFiles([try makeAO3EPUB(named: "Loose.epub", title: "Loose", series: "", index: 0, chapterText: "l")])
        let titles = { (series: String) in self.library.books(inSeries: series, folderID: nil, wholeLibrary: true).map(\.title) }

        // Renaming onto another series's name merges the two shelves.
        library.renameSeries("dcc", to: " Dungeon Crawler Carl ")
        XCTAssertEqual(titles("Dungeon Crawler Carl"), ["One", "Two"])
        XCTAssertTrue(titles("DCC").isEmpty)
        // Set by hand, so a rescan of the file doesn't bring "DCC" back.
        XCTAssertEqual(library.books.first { $0.title == "One" }?.series?.isManual, true)

        // Only books outside the series are offered to add, loose ones first.
        XCTAssertEqual(library.booksOutside(series: "Dungeon Crawler Carl").map(\.title), ["Loose"])

        // Dragging Two above One swaps their numbers.
        let ids = titles("Dungeon Crawler Carl").reversed().map { t in self.library.books.first { $0.title == t }!.id }
        library.reorder(ids, inSeries: "Dungeon Crawler Carl")
        XCTAssertEqual(titles("Dungeon Crawler Carl"), ["Two", "One"])
        XCTAssertEqual(library.books.first { $0.title == "Two" }?.series?.number, 1)

        // Ungrouping empties the shelf and keeps the books.
        library.ungroupSeries("Dungeon Crawler Carl")
        XCTAssertTrue(titles("Dungeon Crawler Carl").isEmpty)
        XCTAssertEqual(library.books.count, 3)
        XCTAssertEqual(library.books.first { $0.title == "One" }?.series, BookSeries(name: "", number: nil, isManual: true))
    }
}

/// Writes a ZIP with uncompressed ("stored") entries: enough to build test
/// EPUBs with their files at the top level.
enum TestZip {
    static func stored(_ entries: [(path: String, data: Data)]) -> Data {
        var out = Data()
        var central = Data()
        func le16(_ v: Int) -> Data { withUnsafeBytes(of: UInt16(v).littleEndian) { Data($0) } }
        func le32(_ v: UInt32) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
        for entry in entries {
            let name = Data(entry.path.utf8)
            let crc = crc32(entry.data)
            let size = UInt32(entry.data.count)
            let offset = UInt32(out.count)
            out += le32(0x0403_4B50) + le16(20) + le16(0) + le16(0) + le16(0) + le16(0)
            out += le32(crc) + le32(size) + le32(size) + le16(name.count) + le16(0) + name + entry.data
            central += le32(0x0201_4B50) + le16(20) + le16(20) + le16(0) + le16(0) + le16(0) + le16(0)
            central += le32(crc) + le32(size) + le32(size) + le16(name.count) + le16(0) + le16(0)
            central += le16(0) + le16(0) + le32(0) + le32(offset) + name
        }
        let centralOffset = UInt32(out.count)
        out += central
        out += le32(0x0605_4B50) + le16(0) + le16(0) + le16(entries.count) + le16(entries.count)
        out += le32(UInt32(central.count)) + le32(centralOffset) + le16(0)
        return out
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ (0xEDB8_8320 & (0 &- (crc & 1))) }
        }
        return ~crc
    }
}

/// "More by this author" after grouping by hand.
final class SameAuthorTests: XCTestCase {
    func testAuthorKeyIgnoresNameOrder() {
        func book(_ author: String) -> Book {
            Book(
                id: UUID(), title: "T", format: .epub, fileName: "t.epub", originalFileName: "t.epub",
                addedAt: Date(), lastOpenedAt: nil, originalBookmark: nil, originalDeletedByKoios: false,
                position: nil, status: nil, finishedAt: nil, identity: WorkIdentity(title: "T", authors: [author])
            )
        }
        XCTAssertEqual(LibraryOrder.authorKey(book("Henry, Christina")), LibraryOrder.authorKey(book("Christina Henry")))
        XCTAssertNotEqual(LibraryOrder.authorKey(book("Christina Henry")), LibraryOrder.authorKey(book("Matt Dinniman")))
    }
}
