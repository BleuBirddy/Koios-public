@testable import Koios
import XCTest

/// The whole import path for a newer copy of a book: copy in, match, ask.
/// Each test gets its own empty library in a temporary folder.
@MainActor
final class ImportUpdateTests: XCTestCase {
    private var folder: URL!
    private var library: LibraryStore!
    private var booksBefore: Set<Book.ID> = []

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        library = LibraryStore(root: folder.appendingPathComponent("Library", isDirectory: true))
        booksBefore = []
    }

    override func tearDown() async throws {
        // Covers live in the app's shared Covers folder.
        for book in library.books { library.remove(book) }
        try? FileManager.default.removeItem(at: folder)
    }

    /// A fixture EPUB copied under the name a download would have.
    private func file(_ fixture: String, as name: String) throws -> URL {
        let source = try XCTUnwrap(Bundle(for: Self.self).url(forResource: fixture, withExtension: "epub"))
        let url = folder.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.copyItem(at: source, to: url)
        return url
    }

    /// A non-empty directory in place of the test library's index makes
    /// an atomic write fail without filling the host's disk.
    private func blockIndexWrite() throws -> URL {
        let index = folder.appendingPathComponent("Library/library.json")
        let fm = FileManager.default
        if fm.fileExists(atPath: index.path) {
            try fm.moveItem(at: index, to: folder.appendingPathComponent("saved-index"))
        }
        try fm.createDirectory(at: index, withIntermediateDirectories: false)
        try Data("occupied".utf8).write(to: index.appendingPathComponent("sentinel"))
        return index
    }

    func testFailedIndexWriteDoesNotOfferOriginalForDeletion() async throws {
        _ = try blockIndexWrite()
        let original = try file("identity", as: "The Tower.epub")
        let bytes = try Data(contentsOf: original)
        let summary = await library.importFiles([original])
        XCTAssertTrue(summary.imported.isEmpty)
        XCTAssertFalse(summary.failures.isEmpty)
        XCTAssertTrue(library.books.isEmpty)
        XCTAssertEqual(try Data(contentsOf: original), bytes)
    }

    func testFailedReplacementPreservesBothSourcesAcrossRelaunch() async throws {
        let first = await library.importFiles([try file("identity", as: "The Tower.epub")])
        let old = try XCTUnwrap(first.imported.first?.book)
        let oldCopy = library.fileURL(for: old)
        let before = try Data(contentsOf: oldCopy)
        let newer = try file("identity-updated", as: "The Tower 2.epub")
        let after = try Data(contentsOf: newer)
        let second = await library.importFiles([newer])
        let pending = try XCTUnwrap(second.updates.first)
        let index = try blockIndexWrite()
        let result = await library.applyUpdate(pending)
        XCTAssertFalse(library.didCommit(result, copy: pending.copied))
        XCTAssertNotNil(library.loadError)
        XCTAssertEqual(library.book(withID: old.id)?.fileName, old.fileName)
        XCTAssertEqual(try Data(contentsOf: oldCopy), before)
        XCTAssertEqual(try Data(contentsOf: newer), after)
        try FileManager.default.removeItem(at: index)
        try FileManager.default.moveItem(at: folder.appendingPathComponent("saved-index"), to: index)
        let reopened = LibraryStore(root: index.deletingLastPathComponent())
        XCTAssertEqual(reopened.books.map(\.id), [old.id])
        XCTAssertEqual(try Data(contentsOf: reopened.fileURL(for: old)), before)
    }

    func testDeleteOriginalRequiresWritableIndexEvenWithIdenticalCopy() async throws {
        let original = try file("identity", as: "The Tower.epub")
        let bytes = try Data(contentsOf: original)
        let first = await library.importFiles([original])
        XCTAssertEqual(first.imported.count, 1)
        _ = try blockIndexWrite()
        let failures = await library.deleteOriginals(first.imported)
        XCTAssertEqual(failures.count, 1)
        XCTAssertEqual(try Data(contentsOf: original), bytes)
    }

    func testNewerCopyWithCopyNumberAsksToUpdate() async throws {
        let first = await library.importFiles([try file("identity", as: "The Tower.epub")])
        XCTAssertEqual(first.imported.count, 1, first.failures.joined())

        let second = await library.importFiles([try file("identity-updated", as: "The Tower 2.epub")])
        XCTAssertEqual(second.updates.count, 1, second.failures.joined())
        XCTAssertEqual(second.imported.count, 0)
        second.updates.forEach(library.discard)
    }

    /// The same file again, under any name: nothing added, no question.
    func testIdenticalFileIsNeverAddedTwice() async throws {
        let first = await library.importFiles([try file("identity", as: "The Tower.epub")])
        let original = try XCTUnwrap(first.imported.first?.book)

        for name in ["The Tower.epub", "The Tower 2.epub", "Totally Different.epub"] {
            let again = await library.importFiles([try file("identity", as: name)])
            XCTAssertEqual(again.alreadyInLibrary.map(\.id), [original.id], name)
            XCTAssertTrue(again.imported.isEmpty && again.updates.isEmpty, name)
        }
        XCTAssertEqual(library.books.filter { !booksBefore.contains($0.id) }.count, 1)
        // No stray copies left behind.
        let files = try FileManager.default.contentsOfDirectory(atPath: library.libraryFolder.path)
        XCTAssertEqual(Set(files), Set(library.books.map(\.fileName)))
    }

    func testNewerCopyUnderAnotherNameMatchesByTitleAndAuthor() async throws {
        let first = await library.importFiles([try file("identity", as: "Download.epub")])
        XCTAssertEqual(first.imported.count, 1, first.failures.joined())

        let second = await library.importFiles([try file("identity-updated", as: "Something Else.epub")])
        XCTAssertEqual(second.updates.count, 1, second.failures.joined())
        second.updates.forEach(library.discard)
    }

    func testApplyingTheUpdateKeepsTheBookAndSwapsTheFile() async throws {
        let first = await library.importFiles([try file("identity", as: "The Tower.epub")])
        let original = try XCTUnwrap(first.imported.first?.book)
        let oldFile = library.fileURL(for: original)
        library.setStatus(.awaitingUpdates, for: original.id)

        let second = await library.importFiles([try file("identity-updated", as: "The Tower 2.epub")])
        let pending = try XCTUnwrap(second.updates.first)
        let updated = await library.applyUpdate(pending)

        XCTAssertEqual(updated.id, original.id)
        XCTAssertEqual(updated.originalFileName, "The Tower.epub")
        // New chapters arrived, so the caught-up WIP is back to Reading.
        XCTAssertEqual(library.book(withID: original.id)?.status, .reading)
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.fileURL(for: updated).path))
        XCTAssertEqual(library.books.filter { !booksBefore.contains($0.id) }.count, 1)
    }
}
