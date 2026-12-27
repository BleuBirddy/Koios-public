@testable import Koios
import XCTest

final class LibraryOrderTests: XCTestCase {
    private func book(
        _ title: String, format: Book.Format = .epub, author: String? = nil,
        added: TimeInterval = 0, opened: TimeInterval? = nil
    ) -> Book {
        Book(
            id: UUID(), title: title, format: format, fileName: "\(title).\(format.rawValue)",
            originalFileName: title, addedAt: Date(timeIntervalSince1970: added),
            lastOpenedAt: opened.map { Date(timeIntervalSince1970: $0) },
            originalBookmark: nil, originalDeletedByKoios: false, position: nil,
            status: nil, finishedAt: nil,
            identity: author.map { WorkIdentity(title: title, authors: [$0]) }
        )
    }

    private func titles(_ books: [Book], _ sort: LibrarySort, _ filter: LibraryFilter = .all) -> [String] {
        LibraryOrder.arrange(books, by: sort, showing: filter).map(\.title)
    }

    func testRecentlyOpenedFallsBackToDateAdded() {
        let books = [book("Old", added: 1), book("Opened", added: 0, opened: 50), book("New", added: 10)]
        XCTAssertEqual(titles(books, .opened), ["Opened", "New", "Old"])
    }

    func testDateAddedNewestFirst() {
        let books = [book("A", added: 1), book("B", added: 3, opened: 99), book("C", added: 2)]
        XCTAssertEqual(titles(books, .added), ["B", "C", "A"])
    }

    func testTitleIsNaturalOrder() {
        let books = [book("Vol 10"), book("vol 2"), book("Apple")]
        XCTAssertEqual(titles(books, .title), ["Apple", "vol 2", "Vol 10"])
    }

    func testAuthorBySurnameWithUnknownAuthorsLast() {
        let books = [
            book("Comic"),
            book("Hail Mary", author: "Andy Weir"),
            book("Earthsea", author: "Le Guin, Ursula K."),
            book("Dune", author: "Frank Herbert"),
            book("Artemis", author: "Weir, Andy"),
        ]
        // Herbert, Le Guin, Weir (Artemis before Hail Mary), then no author.
        XCTAssertEqual(titles(books, .author), ["Dune", "Earthsea", "Artemis", "Hail Mary", "Comic"])
    }

    func testFilterSplitsBooksFromAudiobooksAndComics() {
        let books = [book("Read", format: .epub), book("Comic", format: .cbz), book("Listen", format: .m4b), book("Folder", format: .audiobook)]
        XCTAssertEqual(Set(titles(books, .title, .books)), ["Read", "Comic"])
        XCTAssertEqual(titles(books, .title, .all).count, 4)
        XCTAssertEqual(titles(books, .title, .comics), ["Comic"])
        // Every kind is in the menus' list, and no status is.
        XCTAssertEqual(Set(LibraryFilter.kinds), Set(LibraryFilter.allCases.filter { !$0.isStatus }))
        XCTAssertEqual(Set(LibraryFilter.statuses), Set(LibraryFilter.allCases.filter(\.isStatus)))
    }

    /// Currently Reading: opened and past 2%, from the saved position, not
    /// the status; Read and DNF books never count.
    func testCurrentlyReadingIsOpenedAndPastTwoPercent() {
        func reading(_ title: String, format: Book.Format = .epub, opened: Bool = true, progression: Double? = nil,
                     page: Int? = nil, of count: Int? = nil, status: ReadingStatus? = nil) -> Book {
            var b = book(title, format: format, opened: opened ? 1 : nil)
            b.position = ReadingPosition(progression: progression, page: page, pageCount: count, updatedAt: Date())
            b.status = status
            return b
        }
        let books = [
            reading("Started EPUB", progression: 0.13),
            reading("Barely opened", progression: 0.01),
            reading("Exactly two", progression: 0.02),
            reading("Comic page 5", format: .cbz, page: 5, of: 30),
            reading("Comic page 1", format: .cbz, page: 1, of: 30),
            reading("Audiobook", format: .m4b, progression: 0.4, page: 1, of: 3),
            reading("Never opened", opened: false, progression: 0.5),
            reading("Finished", progression: 1, status: .read),
            reading("Gave up", progression: 0.3, status: .dnf),
            reading("Caught up WIP", progression: 1, status: .awaitingUpdates),
            book("No position", opened: 1),
        ]
        XCTAssertEqual(Set(titles(books, .title, .currentlyReading)), ["Started EPUB", "Comic page 5", "Audiobook", "Caught up WIP"])
        XCTAssertTrue(LibraryFilter.currentlyReading.isStatus)
    }

    /// Finished means status Read only: DNF and Reading are not finished.
    func testStatusFiltersMatchOnlyTheirStatus() {
        func with(_ title: String, _ status: ReadingStatus?, _ format: Book.Format = .epub) -> Book {
            var b = book(title, format: format)
            b.status = status
            return b
        }
        let books = [
            with("Done", .read), with("Done Audio", .read, .m4b), with("WIP", .awaitingUpdates),
            with("Dropped", .dnf), with("Current", .reading), with("Unread", nil),
        ]
        XCTAssertEqual(titles(books, .title, .finished), ["Done", "Done Audio"])
        XCTAssertEqual(titles(books, .title, .awaitingUpdates), ["WIP"])
    }

    /// An older build stores only the old raw values; a newer value it
    /// doesn't know must not crash anything, and ours must round-trip.
    func testStatusFiltersRoundTripThroughStorage() {
        for filter in [LibraryFilter.finished, .awaitingUpdates] {
            XCTAssertEqual(LibraryFilter(rawValue: filter.rawValue), filter)
            XCTAssertTrue(filter.isStatus)
        }
        XCTAssertNil(LibraryFilter(rawValue: "someFutureFilter"))
        XCTAssertFalse(LibraryFilter.series.isStatus)
    }
}

/// The filter changes what the library shows, never what it exports.
@MainActor
final class LibraryFilterStoreTests: XCTestCase {
    func testExportIgnoresTheFilter() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let library = LibraryStore(root: folder.appendingPathComponent("Library", isDirectory: true))
        let epub = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "identity", withExtension: "epub"))
        let copy = folder.appendingPathComponent("Book.epub")
        try FileManager.default.copyItem(at: epub, to: copy)
        _ = await library.importFiles([copy])
        defer { for book in library.books { library.remove(book) } }

        library.filter = .comics
        XCTAssertTrue(library.books(in: nil).isEmpty)
        XCTAssertTrue(library.recent(.added).isEmpty)
        XCTAssertEqual(library.allBooks(in: nil).count, 1)
        XCTAssertEqual(BookExporter.plan(.library, in: library).files.count, 1)
    }

    /// Folder rows count what the filter shows; the delete message (and
    /// search) still count every book.
    func testFolderCountsFollowTheFilterOnlyWhenAsked() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let library = LibraryStore(root: folder.appendingPathComponent("Library", isDirectory: true))
        let epub = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "identity", withExtension: "epub"))
        let copy = folder.appendingPathComponent("Counted.epub")
        try FileManager.default.copyItem(at: epub, to: copy)
        _ = await library.importFiles([copy])
        defer { for book in library.books { library.remove(book) } }
        let book = try XCTUnwrap(library.books.first)
        let shelf = try XCTUnwrap(library.createFolder(named: "Shelf", in: nil))
        library.move(book: book.id, to: shelf.id)

        library.filter = .finished
        var counts = library.contentCounts(of: shelf.id, filtered: true)
        XCTAssertEqual(counts.books, 0)
        XCTAssertEqual(counts.hiddenBooks, 1)
        XCTAssertEqual(library.contentCounts(of: shelf.id).books, 1, "unfiltered counts every book")

        library.setStatus(.read, for: book.id)
        counts = library.contentCounts(of: shelf.id, filtered: true)
        XCTAssertEqual(counts.books, 1)
        XCTAssertEqual(counts.hiddenBooks, 0)
    }

    /// Search finds books the Show filter hides: under Series it used to
    /// miss every book that wasn't in a series.
    func testSearchIgnoresTheFilter() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let library = LibraryStore(root: folder.appendingPathComponent("Library", isDirectory: true))
        let epub = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "identity", withExtension: "epub"))
        let copy = folder.appendingPathComponent("Lonely Book.epub")
        try FileManager.default.copyItem(at: epub, to: copy)
        _ = await library.importFiles([copy])
        defer { for book in library.books { library.remove(book) } }
        let book = try XCTUnwrap(library.books.first)
        XCTAssertNil(book.seriesName, "the fixture must not be in a series for this test to mean anything")

        for filter in [LibraryFilter.series, .comics] {
            library.filter = filter
            XCTAssertEqual(library.search("lonely").books.map(\.id), [book.id], "hidden by \(filter)")
        }
    }
}
