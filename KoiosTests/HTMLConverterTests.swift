@testable import Koios
import XCTest

/// Saved web pages (.html) → EPUB at import. The pages are built here; the
/// AO3 one copies the layout of AO3's own "Download → HTML" files.
final class HTMLConverterTests: XCTestCase {
    /// A 1×1 PNG.
    private static let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="

    private static let ao3 = """
    <!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Strict//EN" "http://www.w3.org/TR/xhtml1/DTD/xhtml1-strict.dtd">
    <html xmlns="http://www.w3.org/1999/xhtml" xml:lang="en" lang="en">
    <head>
      <meta charset="utf-8" />
      <title>A Test Work - Some Author - Some Fandom</title>
      <style type="text/css">
        .meta h1 { text-align: center; }
        body { background: url(https://tracker.example/pixel.gif); }
        @import url("https://example.com/remote.css");
        .toc-heading { display: none; }
      </style>
      <script>if (a<b) { document.write("</div>"); }</script>
    </head>
    <body>
    <div id="preface">
      <h2 class="toc-heading">Preface</h2>
      <div class="meta">
        <h1>A Test Work</h1>
        <div class="byline">by <a rel="author" href="https://archiveofourown.org/users/someone">Some Author</a></div>
        <p>Summary</p>
        <blockquote class="userstuff"><p>Café summary.</p></blockquote>
      </div>
    </div>

    <div id="chapters" class="userstuff">
    <div class="meta group">
      <h2 class="heading">
          Chapter 1: Prologue
      </h2>
    </div>
    <!--chapter content-->
    <div class="userstuff">
      <p onclick="steal()" style="color: red; background-image: url('https://x.example/a.png')">First chapter text.</p>
      <h2>Prologue</h2>
      <p>More of the first chapter.</p>
    </div>

    <div class="meta group">
      <h2 class="heading">
          Chapter 2: The Middle
      </h2>
      <div class="endnote-link">See the end of the chapter for <a href="#endnotes2">notes</a></div>
    </div>
    <img src="http://img.example/picture.jpg" alt="A drawing" width="355" height="710" />
    <div class="userstuff">
      <p>Second chapter text.<img src="data:image/png;base64,\(png)" alt="dot"/></p>
      <iframe src="https://video.example/embed"></iframe>
      <p><a href="javascript:alert(1)">bad link</a> <a href="https://example.com/x?a=1&amp;b=2">good link</a></p>
    </div>
    <div class="meta" id="endnotes2"><p>Chapter End Notes</p></div>

    <div class="meta group">
      <h2 class="heading">Chapter 3: The End</h2>
    </div>
    <div class="userstuff"><p>Third chapter text.<img src="data:image/png;base64,\(png)"/></p></div>
    </div>

    <div id="afterword">
      <h2 class="toc-heading">Afterword</h2>
      <p>End notes for the whole work.</p>
    </div>
    </body>
    </html>
    """

    private func convert(_ html: String, fileName: String = "Test.html") throws -> EPUBPackage {
        try HTMLConverter.package(fromHTML: Data(html.utf8), fileName: fileName)
    }

    private func page(_ package: EPUBPackage, _ index: Int) -> String {
        String(decoding: package.spine[index].data, as: UTF8.self)
    }

    // MARK: AO3

    func testAO3DownloadSplitsIntoChaptersWithContents() throws {
        let book = try convert(Self.ao3)
        XCTAssertEqual(book.metadata.title, "A Test Work", "the page's heading, not the long AO3 <title>")
        XCTAssertEqual(book.metadata.authors, ["Some Author"])
        XCTAssertEqual(book.metadata.language, "en")

        // Preface, three chapters, afterword.
        XCTAssertEqual(book.spine.map(\.path), ["part0001.html", "part0002.html", "part0003.html", "part0004.html", "part0005.html"])
        XCTAssertEqual(book.toc.map(\.label), ["A Test Work", "Chapter 1: Prologue", "Chapter 2: The Middle", "Chapter 3: The End", "Afterword"])
        XCTAssertTrue(page(book, 0).contains("Café summary."))
        XCTAssertTrue(page(book, 1).contains("First chapter text."))
        XCTAssertTrue(page(book, 1).contains("<h2>Prologue</h2>"), "a heading inside the chapter doesn't split it")
        XCTAssertFalse(page(book, 1).contains("Second chapter text."))
        XCTAssertTrue(page(book, 4).contains("End notes for the whole work."))
        // The heading's wrapper divs open in the new chapter, not left empty at the end of the old one.
        XCTAssertFalse(page(book, 0).contains("meta group"), page(book, 0))
        XCTAssertTrue(page(book, 1).contains(#"<div id="chapters" class="userstuff">"#), page(book, 1))
    }

    func testEveryChapterIsBalancedAndReopensItsContainer() throws {
        let book = try convert(Self.ao3)
        for index in book.spine.indices {
            let html = page(book, index)
            let opens = html.components(separatedBy: "<div").count - 1
            let closes = html.components(separatedBy: "</div>").count - 1
            XCTAssertEqual(opens, closes, "part \(index + 1) has balanced divs")
        }
        // Chapter 2 starts inside #chapters, so it reopens it without the id (ids stay unique).
        XCTAssertNotNil(page(book, 2).firstMatch(of: #/<body><div class="userstuff">\s*<div class="meta group">/#), page(book, 2))
    }

    func testNothingCanLoadFromTheInternetOrRunScript() throws {
        let book = try convert(Self.ao3)
        let all = book.spine.map { String(decoding: $0.data, as: UTF8.self) }.joined()
        XCTAssertFalse(all.contains("<script"))
        XCTAssertFalse(all.contains("<iframe"))
        XCTAssertFalse(all.contains("onclick"))
        XCTAssertFalse(all.contains("javascript:"))
        XCTAssertFalse(all.contains("x.example/a.png"))
        XCTAssertFalse(all.contains(#"src="http"#))
        XCTAssertTrue(all.contains("Content-Security-Policy"))
        // An online picture becomes a link to it, which loads nothing until tapped.
        XCTAssertTrue(page(book, 2).contains(#"<a class="koios-online-picture" href="http://img.example/picture.jpg">Picture (online): A drawing</a>"#), page(book, 2))
        // Links out stay, with their & written once.
        XCTAssertTrue(page(book, 2).contains(#"href="https://example.com/x?a=1&amp;b=2""#), page(book, 2))

        let css = String(decoding: book.resources.first { $0.path == "style.css" }!.data, as: UTF8.self)
        XCTAssertTrue(css.contains(".meta h1"), "the page's own styles are kept")
        XCTAssertFalse(css.contains("tracker.example"))
        XCTAssertFalse(css.contains("@import"))
    }

    func testEmbeddedPicturesBecomeOneFile() throws {
        let book = try convert(Self.ao3)
        let images = book.resources.filter { $0.mediaType == "image/png" }
        XCTAssertEqual(images.map(\.path), ["images/00001.png"], "the same picture twice is stored once")
        XCTAssertEqual(images.first?.data, Data(base64Encoded: Self.png))
        XCTAssertTrue(page(book, 2).contains(#"<img src="images/00001.png" alt="dot">"#), page(book, 2))
        XCTAssertTrue(page(book, 3).contains(#"src="images/00001.png""#))
    }

    func testLinksInsideThePageFollowTheirTarget() throws {
        let book = try convert(Self.ao3)
        XCTAssertTrue(page(book, 2).contains(#"href="part0003.html#endnotes2""#), page(book, 2))
    }

    // MARK: Other pages

    func testOtherPagesSplitAtTheirBiggestRepeatedHeading() throws {
        let book = try convert("""
        <html><head><title>Notes</title></head><body>
        <h1>My Story</h1><p>Intro.</p>
        <h2>One</h2><p>a</p><h3>Scene</h3><p>b</p>
        <h2>Two</h2><p>c</p>
        </body></html>
        """)
        XCTAssertEqual(book.metadata.title, "Notes")
        XCTAssertEqual(book.toc.map(\.label), ["Notes", "One", "Two"])
        XCTAssertEqual(book.spine.count, 3)
    }

    func testPageWithoutHeadingsIsOneChapterNamedAfterTheFile() throws {
        let book = try convert("<p>Just <em>one</em> paragraph.", fileName: "loose page.htm")
        XCTAssertEqual(book.spine.count, 1)
        XCTAssertEqual(book.metadata.title, "loose page")
        XCTAssertTrue(page(book, 0).contains("<p>Just <em>one</em> paragraph.</p>"), page(book, 0))
    }

    func testUnclosedHeadStillReadsTheBody() throws {
        let book = try convert("<html><head><title>T</title><body><p>Body text.</p></body></html>")
        XCTAssertTrue(page(book, 0).contains("Body text."))
    }

    func testDeclaredCharsetIsUsed() throws {
        var data = Data("<html><head><meta charset=\"windows-1252\"><title>x</title></head><body><p>".utf8)
        data.append(contentsOf: [0x93, 0x43, 0x61, 0x66, 0xE9, 0x94]) // “Café” in Windows-1252
        data.append(Data("</p></body></html>".utf8))
        let book = try HTMLConverter.package(fromHTML: data, fileName: "old.html")
        XCTAssertTrue(page(book, 0).contains("\u{201C}Café\u{201D}"), page(book, 0))
    }

    func testEmptyPageIsRefused() {
        XCTAssertThrowsError(try convert("<html><head><title>Nothing</title><script>x()</script></head><body> &nbsp; </body></html>")) { error in
            XCTAssertEqual(error as? HTMLBookError, .empty)
        }
    }

    func testSamePageGivesTheSameEPUB() throws {
        // Identical files are never added twice, which relies on this.
        let one = try HTMLConverter.epub(fromHTML: Data(Self.ao3.utf8), fileName: "a.html")
        let two = try HTMLConverter.epub(fromHTML: Data(Self.ao3.utf8), fileName: "a.html")
        XCTAssertEqual(one, two)
    }

    func testHTMExtensionIsHTML() {
        XCTAssertEqual(Book.Format(fileExtension: "HTM"), .html)
        XCTAssertTrue(Book.Format.importable.contains(.html))
        XCTAssertTrue(Book.Format.html.convertsToEPUB)
    }

    // MARK: Import

    func testImportStoresTheEPUB() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("A Test Work.html")
        try Data(Self.ao3.utf8).write(to: source)
        let library = folder.appendingPathComponent("Books", isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)

        let copied = try await BookImporter.copyIntoLibrary(from: source, libraryFolder: library)
        XCTAssertEqual(copied.format, .epub)
        XCTAssertTrue(copied.storedFileName.hasSuffix(".epub"))
        XCTAssertEqual(copied.originalFileName, "A Test Work.html")
        let zip = try ZipIndex(url: library.appendingPathComponent(copied.storedFileName))
        XCTAssertNotNil(zip.entry(at: "OEBPS/part0005.html"))
    }
}
