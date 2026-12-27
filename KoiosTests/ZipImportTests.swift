@testable import Koios
import XCTest

/// .zip files picked or shared into Koios: exports sent with Share…, zipped
/// books, and hostile archives.
@MainActor
final class ZipImportTests: XCTestCase {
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

    private func fixture(_ name: String, _ ext: String, as fileName: String) throws -> URL {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: ext))
        let copy = folder.appendingPathComponent(fileName)
        try? FileManager.default.removeItem(at: copy)
        try FileManager.default.copyItem(at: url, to: copy)
        return copy
    }

    /// What Share… sends: the export zipped by the system.
    private func sharedZip(_ item: ExportItem, includingReadingData: Bool) throws -> URL {
        let result = try BookExporter.stage(BookExporter.plan(item, in: source, includingReadingData: includingReadingData))
        staged.append(result)
        return try BookExporter.zipped(result)
    }

    func testASharedSeriesZipRestoresWithItsReadingData() async throws {
        let imported = await source.importFiles([try fixture("identity", "epub", as: "Story.epub")])
        let book = try XCTUnwrap(imported.imported.first?.book)
        source.setSeries(book.id, name: "Saga", number: 1)
        source.setStatus(.read, for: book.id)
        let books = source.allBooks(inSeries: "Saga", folderID: nil, wholeLibrary: true)

        let summary = await target.importArchive(try sharedZip(.series(name: "Saga", books: books), includingReadingData: true), into: nil)
        XCTAssertTrue(summary.failures.isEmpty, summary.failures.joined(separator: "\n"))
        let restored = try XCTUnwrap(target.books.first)
        XCTAssertEqual(restored.seriesName, "Saga")
        XCTAssertEqual(restored.status, .read)
        XCTAssertTrue(summary.restoreReports.first?.hasPrefix("Restored") == true, summary.restoreReports.joined())
    }

    func testABooksOnlyZipImportsTheBooksIntoTheirFolders() async throws {
        let imported = await source.importFiles([try fixture("identity", "epub", as: "Story.epub")])
        let book = try XCTUnwrap(imported.imported.first?.book)
        let shelf = try XCTUnwrap(source.createFolder(named: "Shelf", in: nil))
        source.move(book: book.id, to: shelf.id)

        let summary = await target.importArchive(try sharedZip(.library, includingReadingData: false), into: nil)
        XCTAssertTrue(summary.failures.isEmpty, summary.failures.joined(separator: "\n"))
        XCTAssertTrue(summary.imported.isEmpty, "never offered for deleting originals: they're inside the zip")
        let newShelf = try XCTUnwrap(target.subfolders(of: nil).first { $0.name == "Shelf" })
        XCTAssertEqual(target.allBooks(in: newShelf.id).count, 1)
        XCTAssertNil(target.books.first?.status, "books only: no reading data came along")
    }

    /// Deflated entries (what most zips use), one expanding to 4.4 MB, so
    /// the streaming decoder runs through several output chunks.
    func testDeflatedEntriesUnpackExactly() throws {
        let zip = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "deflated", withExtension: "zip"))
        let out = folder.appendingPathComponent("Out", isDirectory: true)
        try ZipUnpacker.unpack(zip, into: out)

        let big = try Data(contentsOf: out.appendingPathComponent("Folder/big.txt"))
        XCTAssertEqual(big, Data(String(repeating: "Koios streams this line out of a deflated entry. ", count: 90_000).utf8))
        let noise = try Data(contentsOf: out.appendingPathComponent("Folder/noise.bin"))
        XCTAssertEqual(noise.count, 300_000)
    }

    func testDeletionRequiresAnUnchangedOriginalAndAnExactCopy() throws {
        for ext in ["mobi", "azw3", "html", "htm"] {
            XCTAssertFalse(BookImporter.canOfferDeletion(of: folder.appendingPathComponent("story." + ext)))
        }
        let sourceFile = folder.appendingPathComponent("story.epub")
        let copy = folder.appendingPathComponent("copy.epub")
        try Data("new".utf8).write(to: sourceFile)
        try Data("old".utf8).write(to: copy)
        XCTAssertThrowsError(try BookImporter.deleteOriginal(at: sourceFile, matching: copy))
        XCTAssertThrowsError(try BookImporter.deleteOriginal(at: sourceFile, matching: sourceFile))
        XCTAssertEqual(try Data(contentsOf: sourceFile), Data("new".utf8))
        try Data("new".utf8).write(to: copy)
        try BookImporter.deleteOriginal(at: sourceFile, matching: copy)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sourceFile.path))
        XCTAssertEqual(try Data(contentsOf: copy), Data("new".utf8))
    }

    func testSharedCleanupOnlyRemovesRegularFilesInOurInbox() throws {
        let fm = FileManager.default
        let documents = folder.appendingPathComponent("App/Documents", isDirectory: true)
        let inbox = documents.appendingPathComponent("Inbox", isDirectory: true)
        let original = folder.appendingPathComponent("Provider/Documents/Inbox/book.epub")
        let nested = inbox.appendingPathComponent("Subfolder/book.epub")
        let sibling = documents.appendingPathComponent("InboxArchive/book.epub")
        let copy = inbox.appendingPathComponent("book.epub")
        for url in [original, nested, sibling, copy] {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("book".utf8).write(to: url)
        }
        let link = inbox.appendingPathComponent("linked.epub")
        try fm.createSymbolicLink(at: link, withDestinationURL: original)
        for url in [original, nested, sibling, link, nested.deletingLastPathComponent(), inbox] {
            BookImporter.removeSharedCopy(at: url, documents: documents)
            XCTAssertTrue(fm.fileExists(atPath: url.path), url.path)
        }
        BookImporter.removeSharedCopy(at: copy, documents: documents)
        XCTAssertFalse(fm.fileExists(atPath: copy.path))
        XCTAssertEqual(try Data(contentsOf: original), Data("book".utf8))
    }

    // MARK: Hostile archives

    func testNamesThatClimbOutAreNeverWritten() throws {
        let zip = folder.appendingPathComponent("evil.zip")
        try TestZip.stored([
            ("../escaped.txt", Data("x".utf8)),
            ("/absolute.txt", Data("x".utf8)),
            ("__MACOSX/._ok.txt", Data("x".utf8)),
            ("inside/ok.txt", Data("fine".utf8)),
        ]).write(to: zip)
        let out = folder.appendingPathComponent("Out", isDirectory: true)

        try ZipUnpacker.unpack(zip, into: out)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("escaped.txt").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: "/absolute.txt"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.appendingPathComponent("__MACOSX").path))
        XCTAssertEqual(try String(contentsOf: out.appendingPathComponent("inside/ok.txt"), encoding: .utf8), "fine")
    }

    /// The archive says 3 bytes; the real data is longer. Extraction must
    /// stop at what was claimed rather than trust it.
    func testAFileLargerThanItClaimsIsRefused() throws {
        var data = TestZip.stored([("big.txt", Data(repeating: 65, count: 100))])
        // Central directory entry: uncompressed size at +24 from its start.
        let central = data.range(of: Data([0x50, 0x4B, 0x01, 0x02]))!.lowerBound
        data.replaceSubrange((central + 24)..<(central + 28), with: withUnsafeBytes(of: UInt32(3).littleEndian) { Data($0) })
        let zip = folder.appendingPathComponent("liar.zip")
        try data.write(to: zip)
        let out = folder.appendingPathComponent("Out", isDirectory: true)

        XCTAssertThrowsError(try ZipUnpacker.unpack(zip, into: out))
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path), "nothing left behind")
    }

    func testANonZipIsRefusedWithAMessage() async throws {
        let fake = folder.appendingPathComponent("not really.zip")
        try Data("hello".utf8).write(to: fake)
        let summary = await target.importArchive(fake, into: nil)
        XCTAssertEqual(summary.failures.count, 1)
        XCTAssertTrue(target.books.isEmpty)
    }
}
