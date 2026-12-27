@testable import Koios
import XCTest

/// Library and folder exports carry `Koios Backup.json`; importing the
/// export folder restores it. Each test exports from one test library and
/// restores into another, both in their own temporary folders.
@MainActor
final class KoiosBackupTests: XCTestCase {
    private var folder: URL!
    private var source: LibraryStore!
    private var target: LibraryStore!
    private var staged: [BookExporter.Staged] = []

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        source = LibraryStore(root: folder.appendingPathComponent("Source", isDirectory: true))
        target = LibraryStore(root: folder.appendingPathComponent("Target", isDirectory: true))
    }

    override func tearDown() async throws {
        for library in [source, target] {
            for book in library?.books ?? [] { library?.remove(book) }
        }
        staged.forEach(BookExporter.cleanUp)
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Helpers

    private func fixture(_ name: String, _ ext: String, as fileName: String) throws -> URL {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: ext))
        let copy = folder.appendingPathComponent(fileName)
        try? FileManager.default.removeItem(at: copy)
        try FileManager.default.copyItem(at: url, to: copy)
        return copy
    }

    /// An EPUB with `chapters` spine entries, padded with `padding` bytes of
    /// text so file size and chapter count can disagree.
    private func epub(_ fileName: String, title: String, chapters: Int, padding: Int = 0) throws -> URL {
        let items = (1...chapters).map { "<item id=\"c\($0)\" href=\"c\($0).xhtml\" media-type=\"application/xhtml+xml\"/>" }.joined()
        let spine = (1...chapters).map { "<itemref idref=\"c\($0)\"/>" }.joined()
        var files: [(String, Data)] = [
            ("mimetype", Data("application/epub+zip".utf8)),
            ("META-INF/container.xml", Data("""
            <?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
            <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>
            """.utf8)),
            ("OEBPS/content.opf", Data("""
            <?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id">
            <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>\(title)</dc:title><dc:creator>inkwell</dc:creator>
            <dc:identifier id="id">\(title)</dc:identifier><dc:language>en</dc:language></metadata>
            <manifest>\(items)</manifest><spine>\(spine)</spine></package>
            """.utf8)),
        ]
        for n in 1...chapters {
            let text = n == 1 ? String(repeating: "x", count: padding) : "Chapter \(n)"
            files.append(("OEBPS/c\(n).xhtml", Data("<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><p>\(text)</p></body></html>".utf8)))
        }
        let url = folder.appendingPathComponent(fileName)
        try? FileManager.default.removeItem(at: url)
        try TestZip.stored(files).write(to: url)
        return url
    }

    private func importInto(_ library: LibraryStore, _ urls: [URL]) async throws -> [Book] {
        let summary = await library.importFiles(urls)
        XCTAssertTrue(summary.failures.isEmpty, summary.failures.joined(separator: "\n"))
        return summary.imported.map(\.book)
    }

    private func importOne(_ library: LibraryStore, _ url: URL) async throws -> Book {
        let books = try await importInto(library, [url])
        return try XCTUnwrap(books.first)
    }

    private func export(_ item: ExportItem = .library) throws -> URL {
        let result = try BookExporter.stage(BookExporter.plan(item, in: source))
        staged.append(result)
        return result.url
    }

    private func onlyBook(titled title: String, in library: LibraryStore) throws -> Book {
        let matches = library.books.filter { $0.title == title }
        XCTAssertEqual(matches.count, 1, "books titled \(title)")
        return try XCTUnwrap(matches.first)
    }

    // MARK: Round trip

    /// The "Delete Entire Library" path when the user exports first: the
    /// export taken before the wipe must still restore everything after it.
    func testDeleteEverythingEmptiesTheLibraryAndAnExportBringsItBack() async throws {
        let shelf = try XCTUnwrap(source.createFolder(named: "Shelf", in: nil))
        let book = try await importOne(source, try epub("Tower.epub", title: "The Tower", chapters: 2))
        source.move(book: book.id, to: shelf.id)
        source.setStatus(.reading, for: book.id)
        let exported = try export()
        // A stray file in Books (left by an interrupted update) goes too.
        try Data("stray".utf8).write(to: source.libraryFolder.appendingPathComponent("stray.epub"))

        let failed = await source.deleteEverything()

        XCTAssertEqual(failed, [])
        XCTAssertTrue(source.books.isEmpty)
        XCTAssertTrue(source.folders.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: source.libraryFolder.path), [])
        // Saved empty, not just emptied in memory.
        let reopened = LibraryStore(root: source.libraryFolder.deletingLastPathComponent())
        XCTAssertTrue(reopened.books.isEmpty)
        XCTAssertTrue(reopened.folders.isEmpty)

        _ = await source.importFiles([exported])
        let restored = try onlyBook(titled: "The Tower", in: source)
        XCTAssertEqual(restored.status, .reading)
        XCTAssertEqual(source.folders.map(\.name), ["Shelf"])
    }

    func testRestoreBringsBackEverythingTheBackupKnows() async throws {
        let books = try await importInto(source, [
            try fixture("identity", "epub", as: "Story.epub"),
            try fixture("outlined", "pdf", as: "Notes.pdf"),
        ])
        let story = try XCTUnwrap(books.first { $0.format == .epub })
        let notes = try XCTUnwrap(books.first { $0.format == .pdf })

        let shelf = try XCTUnwrap(source.createFolder(named: "Shelf", in: nil))
        let inner = try XCTUnwrap(source.createFolder(named: "Inner", in: shelf.id))
        source.createFolder(named: "Empty", in: nil)
        source.move(book: story.id, to: inner.id)
        source.rename(story.id, to: "My Story")
        source.setStatus(.read, for: story.id)
        source.setSeries(story.id, name: "Saga", number: 2)
        let place = ReadingPosition(locatorJSON: nil, progression: 0.5, page: 2, pageCount: 3, updatedAt: Date(timeIntervalSince1970: 1_000))
        source.savePosition(place, for: notes.id)
        // A text PDF the reader said to treat as a comic: the answer must survive.
        XCTAssertEqual(source.books.first { $0.id == notes.id }?.pdfKind, .book)
        source.setPDFKind(.comic, for: notes.id)

        let result = await target.restore(from: try export(), into: nil)
        XCTAssertTrue(result.failures.isEmpty, result.failures.joined(separator: "\n"))
        XCTAssertEqual(target.books.count, 2)

        let restoredStory = try onlyBook(titled: "My Story", in: target)
        XCTAssertEqual(restoredStory.status, .read)
        XCTAssertNotNil(restoredStory.finishedAt)
        XCTAssertEqual(restoredStory.series, BookSeries(name: "Saga", number: 2, isManual: true))
        XCTAssertEqual(restoredStory.addedAt.timeIntervalSince1970, story.addedAt.timeIntervalSince1970, accuracy: 1)
        XCTAssertEqual(restoredStory.originalFileName, "Story.epub", "not the export's title-based name")

        let restoredNotes = try XCTUnwrap(target.books.first { $0.format == .pdf })
        XCTAssertEqual(restoredNotes.position?.page, 2)
        XCTAssertEqual(restoredNotes.position?.pageCount, 3)
        XCTAssertEqual(restoredNotes.pdfKind, .comic, "the reader's answer, not a fresh check")

        // Shelf/Inner holds the story; Empty came back too; Notes is at the top.
        let newShelf = try XCTUnwrap(target.subfolders(of: nil).first { $0.name == "Shelf" })
        let newInner = try XCTUnwrap(target.subfolders(of: newShelf.id).first { $0.name == "Inner" })
        XCTAssertEqual(target.folderID(of: restoredStory), newInner.id)
        XCTAssertNil(target.folderID(of: restoredNotes))
        XCTAssertTrue(target.subfolders(of: nil).contains { $0.name == "Empty" })
    }

    // MARK: Marks

    func testHighlightsNotesAndBookmarksComeBackFromABackup() async throws {
        let story = try await importOne(source, try epub("Tower.epub", title: "The Tower", chapters: 2))
        var highlight = Mark.highlight(locatorJSON: #"{"href":"OEBPS/c1.xhtml","type":"application/xhtml+xml","text":{"highlight":"x"}}"#,
                                       progression: 0.2, text: "x", chapter: "One", color: .pink, note: "my note")
        highlight.createdAt = Date(timeIntervalSince1970: 1_000)
        highlight.updatedAt = Date(timeIntervalSince1970: 1_000)
        let bookmark = Mark.bookmark(locatorJSON: #"{"href":"OEBPS/c2.xhtml","type":"application/xhtml+xml"}"#, progression: 0.7, chapter: "Two")
        source.marks.add(highlight, to: story.id)
        source.marks.add(bookmark, to: story.id)
        let exported = try export()

        _ = await target.importFiles([exported])

        let restored = try onlyBook(titled: "The Tower", in: target)
        let marks = target.marks.marks(for: restored.id)
        XCTAssertEqual(marks.map(\.id), [highlight.id, bookmark.id])
        XCTAssertEqual(marks.first?.note, "my note")
        XCTAssertEqual(marks.first?.color, .pink)
        XCTAssertEqual(marks.first?.locatorJSON, highlight.locatorJSON)
        // Saved to the target's own marks file, not only held in memory.
        XCTAssertEqual(MarkStore(folder: target.marks.folder).marks(for: restored.id).count, 2)
    }

    /// Restoring into a library that already has the book merges marks:
    /// ones made since the backup stay, and one deleted since stays deleted.
    func testRestoringMergesMarksWithoutBringingBackDeletedOnes() async throws {
        let story = try await importOne(source, try epub("Tower.epub", title: "The Tower", chapters: 2))
        let kept = Mark.bookmark(locatorJSON: #"{"href":"OEBPS/c1.xhtml","type":"application/xhtml+xml"}"#, progression: 0.1, chapter: nil)
        let deletedLater = Mark.bookmark(locatorJSON: #"{"href":"OEBPS/c2.xhtml","type":"application/xhtml+xml"}"#, progression: 0.6, chapter: nil)
        source.marks.add(kept, to: story.id)
        source.marks.add(deletedLater, to: story.id)
        let exported = try export()

        let newer = Mark.bookmark(locatorJSON: #"{"href":"OEBPS/c2.xhtml","type":"application/xhtml+xml"}"#, progression: 0.9, chapter: nil)
        source.marks.add(newer, to: story.id)
        source.marks.delete(deletedLater.id, in: story.id, now: Date().addingTimeInterval(60))

        _ = await source.importFiles([exported])

        XCTAssertEqual(source.books.count, 1)
        XCTAssertEqual(Set(source.marks.marks(for: story.id).map(\.id)), [kept.id, newer.id])
    }

    func testBooksOnlyExportsLeaveMarksBehindAndBooksWithoutMarksWriteNone() async throws {
        let story = try await importOne(source, try epub("Tower.epub", title: "The Tower", chapters: 2))
        let plain = try await importOne(source, try epub("Plain.epub", title: "Plain", chapters: 1))
        source.marks.add(.bookmark(locatorJSON: "{}", progression: 0, chapter: nil), to: story.id)

        let plan = BookExporter.plan(.library, in: source)
        XCTAssertEqual(plan.backup?.books.first { $0.title == "The Tower" }?.marks?.count, 1)
        XCTAssertNil(plan.backup?.books.first { $0.title == plain.title }?.marks)
        XCTAssertNil(BookExporter.plan(.library, in: source, includingReadingData: false).backup)
    }

    func testAFolderExportComesBackAsThatFolder() async throws {
        let book = try await importOne(source, try fixture("identity", "epub", as: "Story.epub"))
        let fanfic = try XCTUnwrap(source.createFolder(named: "Fanfic", in: nil))
        source.move(book: book.id, to: fanfic.id)

        _ = await target.restore(from: try export(.folder(fanfic)), into: nil)
        let restored = try XCTUnwrap(target.subfolders(of: nil).first { $0.name == "Fanfic" })
        XCTAssertEqual(target.allBooks(in: restored.id).count, 1)
    }

    func testOneBookExportHasNoBackup() async throws {
        let book = try await importOne(source, try fixture("identity", "epub", as: "Story.epub"))
        XCTAssertNil(BookExporter.plan(.book(book), in: source).backup)
    }

    // MARK: Series and books-only exports

    func testASeriesExportsInReadingOrderAndRestoresItsSeries() async throws {
        let two = try await importOne(source, try epub("Second.epub", title: "Second", chapters: 2))
        let one = try await importOne(source, try epub("First.epub", title: "First", chapters: 3))
        source.setSeries(one.id, name: "Saga", number: 1)
        source.setSeries(two.id, name: "Saga", number: 2)
        let books = source.allBooks(inSeries: "Saga", folderID: nil, wholeLibrary: true)

        let plan = BookExporter.plan(.series(name: "Saga", books: books), in: source)
        XCTAssertEqual(plan.rootName, "Saga")
        XCTAssertEqual(plan.files.map(\.path), ["1 - First.epub", "2 - Second.epub"], "numbered, so Files sorts them in order")
        XCTAssertEqual(plan.backup?.rootFolderName, nil, "a series isn't a folder")

        let staged = try BookExporter.stage(plan)
        self.staged.append(staged)
        _ = await target.restore(from: staged.url, into: nil)
        XCTAssertEqual(target.allBooks(inSeries: "Saga", folderID: nil, wholeLibrary: true).map(\.title), ["First", "Second"])
        XCTAssertTrue(target.subfolders(of: nil).isEmpty)
    }

    func testBooksOnlyLeavesTheReadingDataBehind() async throws {
        let book = try await importOne(source, try fixture("identity", "epub", as: "Story.epub"))
        source.setStatus(.read, for: book.id)
        let shelf = try XCTUnwrap(source.createFolder(named: "Shelf", in: nil))
        source.move(book: book.id, to: shelf.id)

        let plan = BookExporter.plan(.library, in: source, includingReadingData: false)
        XCTAssertNil(plan.backup)
        XCTAssertEqual(plan.files.map(\.path), ["Shelf/The Tower.epub"], "the books and their folders, nothing else")

        let staged = try BookExporter.stage(plan)
        self.staged.append(staged)
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged.url.appendingPathComponent(KoiosBackup.fileName).path))
    }

    // MARK: Restoring into a library that has the book

    func testRestoreFillsGapsButNeverOverwrites() async throws {
        let theirs = try await importOne(source, try fixture("identity", "epub", as: "Story.epub"))
        source.setStatus(.read, for: theirs.id)
        source.setSeries(theirs.id, name: "Saga", number: 1)
        source.savePosition(ReadingPosition(progression: 0.9, updatedAt: Date(timeIntervalSince1970: 1_000)), for: theirs.id)
        let backup = try export()

        let mine = try await importOne(target, try fixture("identity", "epub", as: "Story.epub"))
        target.setStatus(.dnf, for: mine.id)
        target.savePosition(ReadingPosition(progression: 0.2, updatedAt: Date(timeIntervalSince1970: 2_000)), for: mine.id)

        _ = await target.restore(from: backup, into: nil)
        XCTAssertEqual(target.books.count, 1, "an identical file is never added twice")
        let book = try XCTUnwrap(target.book(withID: mine.id))
        XCTAssertEqual(book.status, .dnf, "Koios's own status stays")
        XCTAssertEqual(book.position?.progression, 0.2, "the more recent place wins")
        XCTAssertEqual(book.seriesName, "Saga", "no series here, so the backup's fills the gap")
    }

    func testAnOlderPlaceInKoiosIsReplacedByTheBackupsNewerOne() async throws {
        let theirs = try await importOne(source, try fixture("identity", "epub", as: "Story.epub"))
        source.savePosition(ReadingPosition(progression: 0.9, updatedAt: Date(timeIntervalSince1970: 3_000)), for: theirs.id)
        let backup = try export()
        let mine = try await importOne(target, try fixture("identity", "epub", as: "Story.epub"))
        target.savePosition(ReadingPosition(progression: 0.2, updatedAt: Date(timeIntervalSince1970: 1_000)), for: mine.id)

        _ = await target.restore(from: backup, into: nil)
        XCTAssertEqual(target.book(withID: mine.id)?.position?.progression, 0.9)
    }

    // MARK: Two versions of one book

    func testMoreChaptersWinsEvenWhenTheFileIsSmaller() async throws {
        // The backup has 5 chapters; Koios has 2 chapters padded larger.
        _ = try await importInto(source, [try epub("Work.epub", title: "Work", chapters: 5)])
        let backup = try export()
        let mine = try await importOne(target, try epub("Work.epub", title: "Work", chapters: 2, padding: 20_000))

        let result = await target.restore(from: backup, into: nil)
        XCTAssertEqual(target.books.count, 1)
        let kept = try XCTUnwrap(target.book(withID: mine.id), "the book keeps its place in Koios")
        XCTAssertEqual(VersionPick.chapterCount(target.fileURL(for: kept)), 5)
        XCTAssertTrue(result.message.contains("replaced"), result.message)
    }

    func testFewerChaptersInTheBackupKeepsKoiossCopy() async throws {
        _ = try await importInto(source, [try epub("Work.epub", title: "Work", chapters: 2, padding: 20_000)])
        let backup = try export()
        let mine = try await importOne(target, try epub("Work.epub", title: "Work", chapters: 5))

        _ = await target.restore(from: backup, into: nil)
        XCTAssertEqual(target.books.count, 1)
        XCTAssertEqual(VersionPick.chapterCount(target.fileURL(for: try XCTUnwrap(target.book(withID: mine.id)))), 5)
    }

    func testSameChapterCountKeepsTheLargerFile() async throws {
        // These two fixtures have no spine, so size decides.
        _ = try await importInto(source, [try fixture("identity-updated", "epub", as: "The Tower.epub")])
        let backup = try export()
        _ = try await importInto(target, [try fixture("identity", "epub", as: "The Tower.epub")])

        _ = await target.restore(from: backup, into: nil)
        XCTAssertEqual(target.books.count, 1)
        let kept = try XCTUnwrap(target.books.first)
        let updated = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "identity-updated", withExtension: "epub"))
        XCTAssertEqual(try Data(contentsOf: target.fileURL(for: kept)), try Data(contentsOf: updated))
    }

    func testTwoVersionsInsideOneBackupRestoreAsOneBook() async throws {
        // A source library that has both versions (kept with Keep Both).
        _ = try await importInto(source, [try epub("Work.epub", title: "Work", chapters: 2)])
        let newer = try epub("Work v2.epub", title: "Work", chapters: 6)
        let summary = await source.importFiles([newer])
        let pending = try XCTUnwrap(summary.updates.first, "same work → offered as an update")
        _ = await source.addAsNewBook(pending)
        XCTAssertEqual(source.books.count, 2)

        _ = await target.restore(from: try export(), into: nil)
        XCTAssertEqual(target.books.count, 1)
        XCTAssertEqual(VersionPick.chapterCount(target.fileURL(for: try XCTUnwrap(target.books.first))), 6)
    }

    // MARK: A backup is untrusted input

    func testBackupManifestMustBeInsideTheExport() async throws {
        _ = try await importOne(source, epub("Story.epub", title: "Story", chapters: 1))
        let root = try export()
        _ = try BackupLimits.read(in: root)
        let manifest = root.appendingPathComponent(KoiosBackup.fileName)
        let outside = folder.appendingPathComponent("external.json")
        try FileManager.default.moveItem(at: manifest, to: outside)
        try FileManager.default.createSymbolicLink(at: manifest, withDestinationURL: outside)
        XCTAssertThrowsError(try BackupLimits.read(in: root))
    }

    func testPathsOutsideTheExportAreRefused() throws {
        let root = folder.appendingPathComponent("Export", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        XCTAssertNil(BackupLimits.resolve("../Source/library.json", inside: root))
        XCTAssertNil(BackupLimits.resolve("/etc/hosts", inside: root))
        XCTAssertNil(BackupLimits.resolve("", inside: root))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("escape"), withDestinationURL: folder)
        XCTAssertNil(BackupLimits.resolve("escape/Source/library.json", inside: root), "a symlink can't lead out")
        XCTAssertNotNil(BackupLimits.resolve("Shelf/Book.epub", inside: root))
    }

    func testABackupFromANewerKoiosIsRefusedClearly() async throws {
        let root = folder.appendingPathComponent("Future", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(#"{"version": 999}"#.utf8).write(to: root.appendingPathComponent(KoiosBackup.fileName))

        let result = await target.restore(from: root, into: nil)
        XCTAssertTrue(result.message.contains("newer version of Koios"), result.message)
        XCTAssertTrue(target.books.isEmpty)
    }
}
