@testable import Koios
import UIKit
import XCTest

/// PDFs open in the page pager: listing pages and rendering them.
final class PDFPagesTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// A US Letter PDF (612 × 792 points) with `pages` pages.
    private func makePDF(pages: Int, named name: String = "test.pdf") throws -> URL {
        let url = folder.appendingPathComponent(name)
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792))
        try renderer.writePDF(to: url) { context in
            for number in 1 ... pages {
                context.beginPage()
                ("Page \(number)" as NSString).draw(at: CGPoint(x: 72, y: 72), withAttributes: nil)
            }
        }
        return url
    }

    func testListsEveryPageInOrder() throws {
        let url = try makePDF(pages: 12)
        let listing = try ComicArchive.pages(in: url)
        XCTAssertEqual(listing.kind, .pdf)
        XCTAssertEqual(listing.paths.count, 12)
        XCTAssertEqual(listing.paths.first, "1")
        XCTAssertEqual(listing.paths.last, "12")
    }

    func testRendersAtTheRequestedLongSide() throws {
        let url = try makePDF(pages: 2)
        let image = try XCTUnwrap(ComicPageSource.decode(.pdfPage(url, index: 1), maxPixelSize: 1000))
        XCTAssertEqual(image.height, 1000)
        XCTAssertEqual(image.width, 773) // 612 × 1000 / 792, rounded
    }

    func testRenderSizeIsCapped() throws {
        let url = try makePDF(pages: 1)
        let image = try XCTUnwrap(ComicPageSource.decode(.pdfPage(url, index: 0), maxPixelSize: 20000))
        XCTAssertEqual(image.height, ComicPageSource.maxPDFPixelSize)
    }

    /// A black band across the top of the page must come out at the top.
    func testRendersRightSideUp() throws {
        let url = folder.appendingPathComponent("band.pdf")
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 600, height: 800))
        try renderer.writePDF(to: url) { context in
            context.beginPage()
            UIColor.black.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 600, height: 100))
        }
        let image = try XCTUnwrap(ComicPageSource.decode(.pdfPage(url, index: 0), maxPixelSize: 800))
        XCTAssertLessThan(try brightness(of: image, x: 300, y: 50), 0.1)
        XCTAssertGreaterThan(try brightness(of: image, x: 300, y: 750), 0.9)
    }

    /// 0 (black) to 1 (white) at one pixel, top-left origin.
    private func brightness(of image: CGImage, x: Int, y: Int) throws -> Double {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try XCTUnwrap(CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        // Draw so that pixel (x, y) lands on the 1 × 1 context.
        context.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
        return (Double(pixel[0]) + Double(pixel[1]) + Double(pixel[2])) / (3 * 255)
    }

    func testMissingPageRendersNothing() throws {
        let url = try makePDF(pages: 1)
        XCTAssertNil(ComicPageSource.decode(.pdfPage(url, index: 5), maxPixelSize: 1000))
    }

    func testNotAPDFIsRejected() throws {
        let url = folder.appendingPathComponent("broken.pdf")
        try Data("not a pdf".utf8).write(to: url)
        XCTAssertThrowsError(try ComicArchive.pages(in: url))
    }
}
