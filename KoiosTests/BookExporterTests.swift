@testable import Koios
import XCTest

/// Exports: readable names, folders kept, staging removed afterwards.
final class BookExporterTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func source(_ name: String, contents: String = "book") throws -> URL {
        let url = folder.appendingPathComponent(name)
        try Data(contents.utf8).write(to: url)
        return url
    }

    func testSafeNames() {
        XCTAssertEqual(BookExporter.safeName("AC/DC: Live"), "AC-DC- Live")
        XCTAssertEqual(BookExporter.safeName("..hidden"), "hidden")
        XCTAssertEqual(BookExporter.safeName("   "), "Untitled")
        XCTAssertEqual(BookExporter.safeName(String(repeating: "a", count: 400)).count, 150)
    }

    func testDuplicateNamesGetNumbersIgnoringCase() {
        var used: Set<String> = []
        XCTAssertEqual(BookExporter.unique("The Tower", extension: "epub", avoiding: &used), "The Tower.epub")
        XCTAssertEqual(BookExporter.unique("the tower", extension: "epub", avoiding: &used), "the tower (2).epub")
        XCTAssertEqual(BookExporter.unique("The Tower", extension: "pdf", avoiding: &used), "The Tower.pdf")
    }

    func testSingleBookIsHandedOverAsItsFile() throws {
        let plan = BookExporter.Plan(rootName: nil, files: [(try source("A1B2.epub", contents: "tower"), "The Tower.epub")])
        let staged = try BookExporter.stage(plan)
        defer { BookExporter.cleanUp(staged) }

        XCTAssertFalse(staged.isFolder)
        XCTAssertEqual(staged.url.lastPathComponent, "The Tower.epub")
        XCTAssertEqual(try String(contentsOf: staged.url, encoding: .utf8), "tower")
    }

    func testFolderKeepsItsStructureAndEmptySubfolders() throws {
        let plan = BookExporter.Plan(
            rootName: "Fanfic",
            files: [(try source("1.epub"), "The Tower.epub"), (try source("2.epub"), "WIPs/The Bridge.epub")],
            folders: ["WIPs", "Empty"]
        )
        let staged = try BookExporter.stage(plan)
        defer { BookExporter.cleanUp(staged) }

        XCTAssertTrue(staged.isFolder)
        XCTAssertEqual(staged.url.lastPathComponent, "Fanfic")
        let fileManager = FileManager.default
        XCTAssertTrue(fileManager.fileExists(atPath: staged.url.appendingPathComponent("The Tower.epub").path))
        XCTAssertTrue(fileManager.fileExists(atPath: staged.url.appendingPathComponent("WIPs/The Bridge.epub").path))
        XCTAssertTrue(fileManager.fileExists(atPath: staged.url.appendingPathComponent("Empty").path))
    }

    func testFolderZipsForSharingAndCleanUpRemovesEverything() throws {
        let plan = BookExporter.Plan(rootName: "Fanfic", files: [(try source("1.epub"), "The Tower.epub")])
        let staged = try BookExporter.stage(plan)
        let zip = try BookExporter.zipped(staged)
        XCTAssertEqual(zip.lastPathComponent, "Fanfic.zip")
        XCTAssertTrue(FileManager.default.fileExists(atPath: zip.path))

        BookExporter.cleanUp(staged)
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged.stagingFolder.path))
        // Koios's own copy is untouched.
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("1.epub").path))
    }

    func testEmptyExportIsRefused() {
        XCTAssertThrowsError(try BookExporter.stage(BookExporter.Plan(rootName: "Empty")))
    }
}
