@testable import Koios
import UniformTypeIdentifiers
import XCTest

/// This version ships without audiobooks. What must hold: the app doesn't
/// claim background audio or audio files, audio is refused out loud, and a
/// library that already has audiobooks loses nothing.
@MainActor
final class NoAudiobooksTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private var root: URL { folder.appendingPathComponent("Library", isDirectory: true) }

    private func write(_ text: String, to path: String) throws -> URL {
        let url = folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func zip(_ name: String, _ entries: [(String, Data)]) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try TestZip.stored(entries).write(to: url)
        return url
    }

    private func storedFiles(_ library: LibraryStore) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: library.libraryFolder.path)
    }

    func testTheAppDeclaresNoBackgroundAudioOrAudioFiles() throws {
        XCTAssertNil(Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes"))
        let types = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "CFBundleDocumentTypes") as? [[String: Any]])
        let claimed = types.flatMap { $0["LSItemContentTypes"] as? [String] ?? [] }
        XCTAssertFalse(claimed.isEmpty, "the app still claims its book types")
        XCTAssertTrue(claimed.allSatisfy { UTType($0)?.conforms(to: .audio) != true }, "\(claimed)")
        XCTAssertTrue(DocumentPicker.contentTypes.allSatisfy { !$0.conforms(to: .audio) })
    }

    func testAudioFilesAndTrackFoldersAreRefused() async throws {
        let library = LibraryStore(root: root)
        let file = try write("x", to: "Song.mp3")
        _ = try write("x", to: "Tracks/01.m4a")

        let summary = await library.importFiles([file, folder.appendingPathComponent("Tracks", isDirectory: true)])

        XCTAssertEqual(summary.failures.count, 2)
        XCTAssertTrue(summary.failures.allSatisfy { $0.contains("audiobooks aren't in this version") }, "\(summary.failures)")
        XCTAssertTrue(library.books.isEmpty)
        XCTAssertEqual(try storedFiles(library), [])
    }

    func testAZippedAudiobookWithCoverArtIsNotImportedAsAComic() async throws {
        let library = LibraryStore(root: root)
        let archive = try zip("Saga.zip", [("01.mp3", Data("x".utf8)), ("cover.jpg", Data("x".utf8))])

        let summary = await library.importFiles([archive])

        XCTAssertTrue(library.books.isEmpty)
        XCTAssertEqual(summary.failures.count, 1)
        XCTAssertTrue(summary.failures.first?.contains("audiobooks") == true, "\(summary.failures)")
    }

    func testAudioBesideABookInAZipIsReportedAsSkipped() async throws {
        let library = LibraryStore(root: root)
        let epub = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "identity", withExtension: "epub"))
        let archive = try zip("Mixed.zip", [("Story.epub", try Data(contentsOf: epub)), ("Extra/01.mp3", Data("x".utf8))])

        let summary = await library.importFiles([archive])

        XCTAssertEqual(library.books.map(\.format), [.epub])
        XCTAssertTrue(summary.failures.contains { $0.contains("were skipped") }, "\(summary.failures)")
    }

    /// A library written by a build with audiobooks: both kinds stay, keep
    /// their listening place through a save, and are exported.
    func testAudiobooksFromAnEarlierBuildAreKept() async throws {
        let books = root.appendingPathComponent("Books", isDirectory: true)
        let tracks = books.appendingPathComponent("B.audiobook", isDirectory: true)
        try FileManager.default.createDirectory(at: tracks, withIntermediateDirectories: true)
        try Data("single".utf8).write(to: books.appendingPathComponent("A.m4b"))
        try Data("track".utf8).write(to: tracks.appendingPathComponent("0001 - One.mp3"))
        func entry(_ id: String, _ title: String, _ format: String, _ file: String) -> String {
            """
            {"id":"\(id)","title":"\(title)","format":"\(format)","fileName":"\(file)","originalFileName":"\(file)",
             "addedAt":"2026-11-01T00:00:00Z","originalDeletedByKoios":false,
             "position":{"page":1,"progression":0.4,"audioTime":123.5,"updatedAt":"2026-11-02T00:00:00Z"}}
            """
        }
        let index = "[" + entry("11111111-1111-1111-1111-111111111111", "Single", "m4b", "A.m4b") + ","
            + entry("22222222-2222-2222-2222-222222222222", "Folder", "audiobook", "B.audiobook") + "]"
        try Data(index.utf8).write(to: root.appendingPathComponent("library.json"))

        let library = LibraryStore(root: root)
        XCTAssertEqual(Set(library.books.map(\.title)), ["Single", "Folder"])
        // Any change saves the whole index again.
        library.setStatus(.reading, for: try XCTUnwrap(library.books.first).id)

        let reloaded = LibraryStore(root: root)
        XCTAssertEqual(reloaded.books.count, 2)
        XCTAssertEqual(reloaded.books.map { $0.position?.audioTime }, [123.5, 123.5])
        XCTAssertEqual(BookExporter.plan(.library, in: reloaded).files.count, 2)
        XCTAssertTrue(reloaded.books.allSatisfy { FileManager.default.fileExists(atPath: reloaded.fileURL(for: $0).path) })

        // Restoring that export here can't bring audiobooks back; it must
        // name each one it skipped, and leave the export alone.
        let staged = try BookExporter.stage(BookExporter.plan(.library, in: reloaded))
        defer { try? FileManager.default.removeItem(at: staged.stagingFolder) }
        let other = LibraryStore(root: folder.appendingPathComponent("Other", isDirectory: true))
        let result = await other.restore(from: staged.url, into: nil)
        XCTAssertTrue(other.books.isEmpty)
        XCTAssertEqual(result.failures.count, 2, "\(result.failures)")
        for name in ["Single", "Folder"] {
            XCTAssertTrue(result.failures.contains { $0.hasPrefix(name) && $0.contains("audiobooks") }, "\(result.failures)")
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: staged.url.path).count, 3, "two audiobooks and the backup file")
    }
}
