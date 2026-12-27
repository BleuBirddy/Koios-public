@testable import Koios
import XCTest

/// The count Koios reads from a zip's table of contents before asking
/// "this zip holds N books": no unpacking, and the same idea of a book as
/// the import (audio files aren't books in this version).
final class ArchiveCountTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func zip(_ name: String, _ paths: [String]) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try TestZip.stored(paths.map { ($0, Data("x".utf8)) }).write(to: url)
        return url
    }

    func testAZipOfComicIssuesCountsEachIssue() throws {
        let url = try zip("Nightwing 005-052.zip", (5 ... 52).map { "Nightwing \(String(format: "%03d", $0)).cbr" } + ["Nightwing Special.cbz"])
        XCTAssertEqual(LibraryStore.archiveBookCount(url), 49)
    }

    func testAudioFilesAndJunkAreNotCounted() throws {
        let url = try zip("Mixed.zip", [
            "Saga/01.mp3", "Saga/02.mp3", "Saga/03.mp3",
            "Notes/Story.epub",
            "Notes/cover.jpg", "readme.txt",
            "__MACOSX/Notes/._Story.epub", ".DS_Store",
        ])
        XCTAssertEqual(LibraryStore.archiveBookCount(url), 1, "only the EPUB")
    }

    func testAZipOfOneComicsPagesOrOneBookDoesntAsk() throws {
        XCTAssertEqual(LibraryStore.archiveBookCount(try zip("Pages.zip", ["001.jpg", "002.jpg"])), 0)
        XCTAssertEqual(LibraryStore.archiveBookCount(try zip("One.zip", ["Story.epub"])), 1)
    }

    func testAKoiosExportIsRestoredNotCounted() throws {
        let url = try zip("Koios Library.zip", ["Koios Library/Koios Backup.json", "Koios Library/A.epub", "Koios Library/B.epub"])
        XCTAssertNil(LibraryStore.archiveBookCount(url))
    }

    func testAFileThatIsntAZipGivesNil() throws {
        let url = folder.appendingPathComponent("Broken.zip")
        try Data("not a zip".utf8).write(to: url)
        XCTAssertNil(LibraryStore.archiveBookCount(url))
    }
}
