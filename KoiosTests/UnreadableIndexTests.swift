@testable import Koios
import XCTest

/// A library.json this build can't decode (damaged, or written by a newer
/// Koios) must never be overwritten, and the book files must stay.
@MainActor
final class UnreadableIndexTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Books"), withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testUnknownFormatLeavesIndexAndFilesAlone() async throws {
        // A book in a format this build doesn't have, as a newer version would write it.
        let index = Data("""
        [{"id":"8E1B2C3D-0000-4000-8000-000000000001","title":"Future","format":"hologram",
          "fileName":"8E1B2C3D-0000-4000-8000-000000000001.hologram","originalFileName":"Future.hologram",
          "addedAt":"2026-10-27T12:00:00Z","originalDeletedByKoios":false}]
        """.utf8)
        let indexURL = root.appendingPathComponent("library.json")
        try index.write(to: indexURL)
        let bookFile = root.appendingPathComponent("Books/8E1B2C3D-0000-4000-8000-000000000001.hologram")
        try Data("book".utf8).write(to: bookFile)

        let library = LibraryStore(root: root)
        XCTAssertNotNil(library.loadError)
        XCTAssertTrue(library.books.isEmpty)

        // Anything that would normally save the index.
        _ = await library.deleteOriginals([])
        let summary = await library.importFiles([bookFile])
        XCTAssertTrue(summary.imported.isEmpty)
        XCTAssertFalse(summary.failures.isEmpty)

        XCTAssertEqual(try Data(contentsOf: indexURL), index)
        XCTAssertTrue(FileManager.default.fileExists(atPath: bookFile.path))
    }
}
