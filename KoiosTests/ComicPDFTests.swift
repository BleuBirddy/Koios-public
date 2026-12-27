@testable import Koios
import UIKit
import XCTest

/// Whether a PDF is a comic is saved with the book (at import, or once for
/// PDFs already in the library), so the Comics filter can include comic PDFs.
@MainActor
final class ComicPDFTests: XCTestCase {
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

    /// Pages that are only pictures (a comic), or paragraphs of text (a book).
    private func makePDF(named name: String, comic: Bool) throws -> URL {
        let url = folder.appendingPathComponent(name)
        let page = CGRect(x: 0, y: 0, width: 612, height: 792)
        try UIGraphicsPDFRenderer(bounds: page).writePDF(to: url) { context in
            for number in 1 ... 6 {
                context.beginPage()
                if comic {
                    UIColor(hue: CGFloat(number) / 6, saturation: 0.6, brightness: 0.8, alpha: 1).setFill()
                    context.fill(page.insetBy(dx: 36, dy: 36))
                } else {
                    let text = String(repeating: "Chapter \(number) goes on with plenty of words on every line. ", count: 12)
                    (text as NSString).draw(in: page.insetBy(dx: 72, dy: 72), withAttributes: [.font: UIFont.systemFont(ofSize: 12)])
                }
            }
        }
        return url
    }

    func testImportSavesWhetherAPDFIsAComic() async throws {
        let summary = await library.importFiles([
            try makePDF(named: "Panels.pdf", comic: true),
            try makePDF(named: "Essay.pdf", comic: false),
        ])
        XCTAssertEqual(summary.imported.count, 2, summary.failures.joined())
        let panels = try XCTUnwrap(library.books.first { $0.title == "Panels" })
        let essay = try XCTUnwrap(library.books.first { $0.title == "Essay" })
        XCTAssertEqual(panels.pdfKind, .comic)
        XCTAssertEqual(essay.pdfKind, .book)

        XCTAssertTrue(LibraryFilter.comics.includes(panels))
        XCTAssertFalse(LibraryFilter.comics.includes(essay))
        XCTAssertTrue(LibraryFilter.books.includes(panels), "Books still shows every non-audio book")
    }

    /// A page or two with a few words (too little for a book, but a comic
    /// page has none) is unsure: kept out of Comics until the reader says,
    /// and the answer sticks.
    func testNearlyBlankPDFIsUnsureUntilTheReaderSays() async throws {
        let url = folder.appendingPathComponent("Note.pdf")
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792)).writePDF(to: url) { context in
            context.beginPage()
            ("Prompt notes" as NSString).draw(at: CGPoint(x: 72, y: 72), withAttributes: nil)
        }
        XCTAssertEqual(PDFNavigation.kind(of: url), .unsure)

        _ = await library.importFiles([url])
        let note = try XCTUnwrap(library.books.first)
        XCTAssertEqual(note.pdfKind, .unsure)
        XCTAssertEqual(library.unsurePDFs.map(\.id), [note.id])
        XCTAssertFalse(LibraryFilter.comics.includes(note))

        library.setPDFKind(.comic, for: note.id)
        XCTAssertTrue(library.unsurePDFs.isEmpty)
        XCTAssertTrue(LibraryFilter.comics.includes(try XCTUnwrap(library.books.first)))

        // A launch check doesn't overwrite the answer.
        await library.fillMissingPDFKinds()
        XCTAssertEqual(library.books.first?.pdfKind, .comic)
    }

    /// PDFs from before the check was saved get checked once, at launch.
    func testPDFsAlreadyInTheLibraryAreCheckedOnce() async throws {
        let root = folder.appendingPathComponent("Library", isDirectory: true)
        _ = await library.importFiles([try makePDF(named: "Old Comic.pdf", comic: true)])

        // Rewrite library.json the way an older build saved it: no pdfKind.
        let index = root.appendingPathComponent("library.json")
        let text = try String(contentsOf: index, encoding: .utf8)
        let stripped = text.replacing(#/,?\s*"pdfKind"\s*:\s*"[a-z]+"/#, with: "")
        XCTAssertNotEqual(text, stripped, "the field was saved")
        try stripped.write(to: index, atomically: true, encoding: .utf8)

        library = LibraryStore(root: root)
        XCTAssertNil(library.books.first?.pdfKind)
        await library.fillMissingPDFKinds()
        XCTAssertEqual(library.books.first?.pdfKind, .comic)
    }
}
