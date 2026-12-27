@testable import Koios
import PDFKit
import UIKit
import XCTest

/// Book PDFs vs comic PDFs, the chapter list and text search.
final class PDFNavigationTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// Pages of real text, like a book.
    private func bookPDF(pages: Int) throws -> URL {
        let url = folder.appendingPathComponent("book.pdf")
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792)).writePDF(to: url) { context in
            for number in 1 ... pages {
                context.beginPage()
                let text = "Chapter \(number)\nThe tower stood over the valley, and on page \(number) the café was still open late into the night."
                (text as NSString).draw(in: CGRect(x: 72, y: 72, width: 468, height: 600), withAttributes: [.font: UIFont.systemFont(ofSize: 14)])
            }
        }
        return url
    }

    /// Pages that are only pictures, like a scanned comic.
    private func comicPDF(pages: Int) throws -> URL {
        let url = folder.appendingPathComponent("comic.pdf")
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 600, height: 900)).writePDF(to: url) { context in
            for number in 1 ... pages {
                context.beginPage()
                UIColor(hue: CGFloat(number) / CGFloat(pages), saturation: 0.6, brightness: 0.8, alpha: 1).setFill()
                context.fill(CGRect(x: 20, y: 20, width: 560, height: 860))
            }
        }
        return url
    }

    func testTellsBookPDFsFromComicPDFs() throws {
        XCTAssertTrue(PDFNavigation.isTextPDF(try bookPDF(pages: 20)))
        XCTAssertFalse(PDFNavigation.isTextPDF(try comicPDF(pages: 20)))
    }

    func testSearchFindsEveryPageIgnoringCaseAndAccents() throws {
        let url = try bookPDF(pages: 5)
        let hits = PDFNavigation.search("CAFE", in: url)
        XCTAssertEqual(hits.map(\.pageIndex), [0, 1, 2, 3, 4])
        XCTAssertTrue(hits[0].snippet.localizedCaseInsensitiveContains("café"), hits[0].snippet)
    }

    func testSearchOnAComicPDFFindsNothing() throws {
        XCTAssertTrue(PDFNavigation.search("tower", in: try comicPDF(pages: 3)).isEmpty)
    }

    /// Fixtures/outlined.pdf: a hand-written outline using both ways PDFs
    /// point at a page (a destination, and a "go to" action). PDFKit can't
    /// write outlines itself, so the test can't build one.
    func testOutlineIsFlattenedWithLevelsAndPages() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "outlined", withExtension: "pdf"))
        let outline = PDFNavigation.outline(of: url)
        XCTAssertEqual(outline.map(\.title), ["Part One", "Chapter 1", "Chapter 2", "Epilogue"])
        XCTAssertEqual(outline.map(\.level), [0, 1, 1, 0])
        XCTAssertEqual(outline.map(\.pageIndex), [0, 1, 3, 5])
    }

    func testNoOutlineMeansNoEntries() throws {
        XCTAssertTrue(PDFNavigation.outline(of: try bookPDF(pages: 2)).isEmpty)
    }
}
