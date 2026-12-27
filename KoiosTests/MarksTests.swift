@testable import Koios
import PDFKit
import ReadiumShared
import XCTest

/// Highlights, notes and bookmarks: how they're stored, merged, checked,
/// ordered and exported, and how EPUB locators and PDF selections become
/// marks. Every store here uses its own temporary folder.
@MainActor
final class MarksTests: XCTestCase {
    private var folder: URL!
    private let book = UUID()

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func store() -> MarkStore { MarkStore(folder: folder.appendingPathComponent("Marks")) }

    private func date(_ seconds: Double) -> Date { Date(timeIntervalSince1970: seconds) }

    private func pageHighlight(page: Int, y: Double = 500, color: HighlightColor = .yellow, at seconds: Double = 1_000) -> Mark {
        .highlight(page: page, rects: [MarkRect(CGRect(x: 72, y: y, width: 200, height: 14))], progression: nil,
                   text: "words on page \(page)", chapter: nil, color: color, now: date(seconds))
    }

    // MARK: Storage

    func testMarksAreSavedPerBookAndReadBackByANewStore() {
        let marks = store()
        let other = UUID()
        let highlight = pageHighlight(page: 3)
        marks.add(highlight, to: book)
        marks.add(.bookmark(page: 7, progression: nil, chapter: nil), to: other)
        marks.update(highlight.id, in: book) { $0.note = "Remember this" }

        let reopened = store()
        XCTAssertEqual(reopened.marks(for: book).map(\.id), [highlight.id])
        XCTAssertEqual(reopened.marks(for: book).first?.note, "Remember this")
        XCTAssertEqual(reopened.marks(for: other).map(\.kind), [.bookmark])
    }

    func testUpdatingStampsTheChange() {
        let marks = store()
        let highlight = pageHighlight(page: 1, at: 1_000)
        marks.add(highlight, to: book)
        marks.update(highlight.id, in: book, now: date(5_000)) { $0.color = .blue }
        let saved = marks.mark(highlight.id, in: book)
        XCTAssertEqual(saved?.color, .blue)
        XCTAssertEqual(saved?.updatedAt, date(5_000))
        XCTAssertEqual(saved?.createdAt, date(1_000))
    }

    /// A deleted mark disappears from view but stays as a tombstone, with its
    /// words and note emptied, so backups and sync can pass the deletion on.
    func testDeletingLeavesAnEmptyTombstone() {
        let marks = store()
        var highlight = pageHighlight(page: 2)
        highlight.note = "private thought"
        marks.add(highlight, to: book)
        marks.delete(highlight.id, in: book, now: date(9_000))

        XCTAssertTrue(marks.marks(for: book).isEmpty)
        XCTAssertNil(marks.mark(highlight.id, in: book))
        let tombstone = store().allMarks(for: book).first
        XCTAssertEqual(tombstone?.deletedAt, date(9_000))
        XCTAssertNil(tombstone?.text)
        XCTAssertNil(tombstone?.note)
    }

    func testDeletedEPUBLocatorCannotLeakThroughDiskOrBackupMerge() throws {
        let marks = store()
        let original = Mark.highlight(locatorJSON: #"{"text":{"highlight":"sensitive passage"}}"#,
                                      progression: 0.2, text: "sensitive passage", chapter: "private chapter",
                                      color: .blue, note: "private note", now: date(100))
        marks.add(original, to: book)
        marks.delete(original.id, in: book, now: date(200))
        let file = try String(contentsOf: marks.url(for: book), encoding: .utf8)
        XCTAssertFalse(file.contains("sensitive passage"))
        XCTAssertFalse(file.contains("private"))
        let deletion = try XCTUnwrap(store().allMarks(for: book).first)
        XCTAssertNil(deletion.locatorJSON)
        XCTAssertNil(deletion.chapter)
        XCTAssertNil(deletion.progression)
        let destination = UUID()
        marks.add(original, to: destination)
        marks.merge([deletion], into: destination)
        marks.merge([original], into: destination)
        XCTAssertTrue(marks.marks(for: destination).isEmpty)
        XCTAssertEqual(store().allMarks(for: destination), [deletion])
    }

    func testLegacyDeletionRedactedOnReadAndImport() throws {
        let marks = store()
        var legacy = pageHighlight(page: 5)
        legacy.deletedAt = date(2000)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode([legacy]).write(to: marks.url(for: book))
        let deleted = try XCTUnwrap(marks.allMarks(for: book).first)
        XCTAssertEqual(deleted.id, legacy.id)
        XCTAssertNil(deleted.page)
        XCTAssertNil(deleted.rects)
        XCTAssertNil(deleted.text)
        XCTAssertEqual(MarkLimits.checked(legacy), deleted)
    }

    func testADamagedFileIsSetAsideNotOverwritten() throws {
        let marks = store()
        let file = marks.url(for: book)
        try Data("{ not json".utf8).write(to: file)

        XCTAssertTrue(store().marks(for: book).isEmpty)
        let aside = marks.folder.appendingPathComponent(book.uuidString + ".unreadable.json")
        XCTAssertEqual(try String(contentsOf: aside, encoding: .utf8), "{ not json")
    }

    /// One entry a newer Koios wrote (a kind this build doesn't know) costs
    /// only that entry; an unknown colour becomes yellow.
    func testUnknownKindsAreSkippedAndUnknownColoursBecomeYellow() throws {
        let marks = store()
        let json = """
        [
          {"id":"\(UUID())","kind":"drawing","page":1,"createdAt":"2026-01-01T00:00:00Z","updatedAt":"2026-01-01T00:00:00Z"},
          {"id":"\(UUID())","kind":"highlight","page":2,"color":"purple","createdAt":"2026-01-01T00:00:00Z","updatedAt":"2026-01-01T00:00:00Z"}
        ]
        """
        try Data(json.utf8).write(to: marks.url(for: book))
        let read = store().marks(for: book)
        XCTAssertEqual(read.count, 1)
        XCTAssertEqual(read.first?.color, .yellow)
    }

    func testRemovingABookFromTheLibraryRemovesItsMarks() async throws {
        let library = LibraryStore(root: folder.appendingPathComponent("Library"))
        let pdf = folder.appendingPathComponent("Notes.pdf")
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 300, height: 400)).writePDF(to: pdf) { context in
            context.beginPage()
            ("Some words" as NSString).draw(at: CGPoint(x: 20, y: 20), withAttributes: [.font: UIFont.systemFont(ofSize: 14)])
        }
        let summary = await library.importFiles([pdf])
        let added = try XCTUnwrap(summary.imported.first?.book)
        library.marks.add(.bookmark(page: 1, progression: 0, chapter: nil), to: added.id)
        let file = library.marks.url(for: added.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))

        library.remove(added)

        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertTrue(library.marks.marks(for: added.id).isEmpty)
    }

    // MARK: Merging

    func testMergeKeepsBothSidesAndTheNewerCopyOfEachMark() {
        let shared = pageHighlight(page: 1, color: .yellow, at: 1_000)
        var recoloured = shared
        recoloured.color = .pink
        recoloured.updatedAt = date(2_000)
        let onlyMine = pageHighlight(page: 2)
        let onlyTheirs = pageHighlight(page: 3)

        let merged = MarkList.merged([shared, onlyMine], with: [recoloured, onlyTheirs])

        XCTAssertEqual(Set(merged.map(\.id)), [shared.id, onlyMine.id, onlyTheirs.id])
        XCTAssertEqual(merged.first { $0.id == shared.id }?.color, .pink)
        // And the other way round: the newer copy still wins.
        XCTAssertEqual(MarkList.merged([recoloured], with: [shared]).first?.color, .pink)
    }

    func testANewerDeletionBeatsAnOlderCopyAndANewerEditBeatsAnOlderDeletion() {
        let mark = pageHighlight(page: 1, at: 1_000)
        var deleted = mark
        deleted.deletedAt = date(3_000)
        XCTAssertTrue(MarkList.merged([mark], with: [deleted]).first?.isDeleted == true)
        XCTAssertTrue(MarkList.merged([deleted], with: [mark]).first?.isDeleted == true)

        var editedLater = mark
        editedLater.updatedAt = date(4_000)
        XCTAssertFalse(MarkList.merged([deleted], with: [editedLater]).first?.isDeleted == true)
    }

    func testMergingTheSameListTwiceChangesNothing() {
        let marks = [pageHighlight(page: 1), pageHighlight(page: 2)]
        let once = MarkList.merged(marks, with: marks)
        XCTAssertEqual(once, marks)
        XCTAssertEqual(MarkList.merged(once, with: marks), once)
    }

    func testStoreMergeChecksIncomingMarks() {
        let marks = store()
        var nowhere = pageHighlight(page: 1)
        nowhere.page = nil
        marks.merge([nowhere, pageHighlight(page: 4)], into: book)
        XCTAssertEqual(marks.marks(for: book).map(\.page), [4])
    }

    // MARK: Limits

    func testLimitsRefuseMarksThatSayNothingUsable() {
        var noPlace = pageHighlight(page: 1)
        noPlace.page = nil
        XCTAssertNil(MarkLimits.checked(noPlace))

        var badPage = pageHighlight(page: 1)
        badPage.page = 0
        XCTAssertNil(MarkLimits.checked(badPage))

        var hugeLocator = pageHighlight(page: 1)
        hugeLocator.page = nil
        hugeLocator.locatorJSON = String(repeating: "x", count: MarkLimits.maxLocatorBytes + 1)
        XCTAssertNil(MarkLimits.checked(hugeLocator))
    }

    func testLimitsTrimWhatTheyKeep() throws {
        var mark = pageHighlight(page: 1)
        mark.note = String(repeating: "n", count: MarkLimits.maxNoteLength + 50)
        mark.text = String(repeating: "t", count: MarkLimits.maxTextLength + 50)
        mark.progression = 7
        mark.rects = [MarkRect(CGRect(x: 0, y: 0, width: 10, height: 10)), MarkRect(x: .nan, y: 0, width: 1, height: 1)]
        let checked = try XCTUnwrap(MarkLimits.checked(mark))
        XCTAssertEqual(checked.note?.count, MarkLimits.maxNoteLength)
        XCTAssertEqual(checked.text?.count, MarkLimits.maxTextLength)
        XCTAssertEqual(checked.progression, 1)
        XCTAssertEqual(checked.rects?.count, 1)

        var bookmark = Mark.bookmark(page: 2, progression: nil, chapter: nil)
        bookmark.note = "bookmarks don't carry notes"
        bookmark.color = .green
        let cleanBookmark = try XCTUnwrap(MarkLimits.checked(bookmark))
        XCTAssertNil(cleanBookmark.note)
        XCTAssertNil(cleanBookmark.color)
    }

    func testAListIsCappedAndDeduplicated() {
        let mark = pageHighlight(page: 1)
        XCTAssertEqual(MarkLimits.checked([mark, mark, mark]).count, 1)
        let many = (0 ..< MarkLimits.maxMarks + 5).map { _ in Mark.bookmark(page: 1, progression: nil, chapter: nil) }
        XCTAssertEqual(MarkLimits.checked(many).count, MarkLimits.maxMarks)
    }

    // MARK: Order and export

    func testBookOrderIsPlaceThenPageThenTopOfThePageFirst() {
        let lower = pageHighlight(page: 2, y: 100)
        let upper = pageHighlight(page: 2, y: 600)
        let first = pageHighlight(page: 1, y: 50)
        XCTAssertEqual(MarkList.inBookOrder([lower, upper, first]).map(\.id), [first.id, upper.id, lower.id])

        let early = Mark.bookmark(locatorJSON: "{}", progression: 0.1, chapter: nil)
        let late = Mark.bookmark(locatorJSON: "{}", progression: 0.9, chapter: nil)
        XCTAssertEqual(MarkList.inBookOrder([late, early]).map(\.id), [early.id, late.id])
    }

    func testMarkdownExportGroupsByChapterAndSkipsDeletedMarks() {
        var quote = Mark.highlight(locatorJSON: "{}", progression: 0.02, text: "I am already far north\nof London",
                                   chapter: "Letter 1", color: .green, note: "the framing letters")
        quote.createdAt = date(1)
        var gone = Mark.highlight(locatorJSON: "{}", progression: 0.5, text: "deleted words", chapter: "Chapter 5", color: .pink)
        gone.deletedAt = date(2)
        let bookmark = Mark.bookmark(locatorJSON: "{}", progression: 0.34, chapter: "Chapter 3")

        let markdown = MarkExport.markdown(title: "Frankenstein", marks: [bookmark, quote, gone])

        XCTAssertEqual(markdown, """
        # Frankenstein

        ## Letter 1

        > I am already far north
        > of London

        *Green highlight · 2%*

        Note: the framing letters

        ## Chapter 3

        - Bookmark, 34%

        """)
        XCTAssertEqual(MarkExport.fileName(for: "AC/DC: Live?"), "AC DC  Live - Marks.md")
    }

    // MARK: EPUB locators

    private func selection(text: String?, position: Int = 12) throws -> Locator {
        Locator(
            href: try XCTUnwrap(AnyURL(string: "OEBPS/chapter3.xhtml")),
            mediaType: .xhtml,
            title: "Chapter 3",
            locations: .init(progression: 0.4, totalProgression: 0.31, position: position),
            text: .init(after: " and then", before: "It was ", highlight: text)
        )
    }

    func testAnEPUBSelectionBecomesAHighlightThatKeepsItsLocator() throws {
        let mark = try XCTUnwrap(EPUBMarks.highlight(from: try selection(text: "  a dark and stormy night "), color: .blue))
        XCTAssertEqual(mark.kind, .highlight)
        XCTAssertEqual(mark.text, "a dark and stormy night")
        XCTAssertEqual(mark.chapter, "Chapter 3")
        XCTAssertEqual(mark.progression, 0.31)
        XCTAssertEqual(mark.color, .blue)

        // The saved locator reads back with the words Readium searches for.
        let locator = try XCTUnwrap(EPUBMarks.locator(of: mark))
        XCTAssertEqual(locator.href.string, "OEBPS/chapter3.xhtml")
        XCTAssertEqual(locator.text.highlight, "  a dark and stormy night ")
        XCTAssertEqual(locator.text.before, "It was ")
        XCTAssertEqual(locator.locations.position, 12)

        XCTAssertNil(EPUBMarks.highlight(from: try selection(text: "   "), color: .yellow))
        XCTAssertNil(EPUBMarks.highlight(from: try selection(text: nil), color: .yellow))
    }

    func testAnEPUBBookmarkDropsSelectedTextAndMatchesItsOwnPage() throws {
        let here = try selection(text: "leftover selection", position: 12)
        let bookmark = try XCTUnwrap(EPUBMarks.bookmark(at: here))
        XCTAssertNil(EPUBMarks.locator(of: bookmark)?.text.highlight)

        XCTAssertEqual(EPUBMarks.bookmark(in: [bookmark], at: here)?.id, bookmark.id)
        XCTAssertNil(EPUBMarks.bookmark(in: [bookmark], at: try selection(text: nil, position: 13)))

        var otherChapter = try selection(text: nil, position: 12)
        otherChapter.href = try XCTUnwrap(AnyURL(string: "OEBPS/chapter4.xhtml"))
        XCTAssertNil(EPUBMarks.bookmark(in: [bookmark], at: otherChapter))

        var deleted = bookmark
        deleted.deletedAt = Date()
        XCTAssertNil(EPUBMarks.bookmark(in: [deleted], at: here))
    }

    func testChapterTitlesComeFromFilesListedOnceInTheContents() throws {
        func link(_ href: String, _ title: String, children: [ReadiumShared.Link] = []) -> ReadiumShared.Link {
            ReadiumShared.Link(href: href, title: title, children: children)
        }
        let toc = [
            link("text/ch1.xhtml", "Chapter One"),
            link("text/ch2.xhtml#start", "Chapter Two", children: [link("text/whole.xhtml#a", "Part A")]),
            link("text/whole.xhtml#b", "Part B"),
        ]
        let titles = EPUBMarks.chapterTitles(from: toc)
        XCTAssertEqual(titles, ["text/ch1.xhtml": "Chapter One", "text/ch2.xhtml": "Chapter Two"])

        var place = try selection(text: "words")
        place.title = nil
        place.href = try XCTUnwrap(AnyURL(string: "text/ch2.xhtml"))
        XCTAssertEqual(EPUBMarks.highlight(from: place, color: .yellow, chapters: titles)?.chapter, "Chapter Two")
        place.href = try XCTUnwrap(AnyURL(string: "text/whole.xhtml"))
        XCTAssertNil(EPUBMarks.highlight(from: place, color: .yellow, chapters: titles)?.chapter)
    }

    func testDecorationsCoverVisibleHighlightsOnly() throws {
        let highlight = try XCTUnwrap(EPUBMarks.highlight(from: try selection(text: "words"), color: .orange))
        var deleted = try XCTUnwrap(EPUBMarks.highlight(from: try selection(text: "gone"), color: .pink))
        deleted.deletedAt = Date()
        let bookmark = try XCTUnwrap(EPUBMarks.bookmark(at: try selection(text: nil)))

        let decorations = EPUBMarks.decorations(for: [highlight, deleted, bookmark])
        XCTAssertEqual(decorations.map(\.id), [highlight.id.uuidString])
    }

    // MARK: PDF selections

    func testAPDFSelectionBecomesOneHighlightPerPageWithItsLines() throws {
        let url = folder.appendingPathComponent("book.pdf")
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792)).writePDF(to: url) { context in
            for number in 1 ... 2 {
                context.beginPage()
                let text = "Page \(number) first line of words\nPage \(number) second line of words"
                (text as NSString).draw(in: CGRect(x: 72, y: 72, width: 468, height: 600), withAttributes: [.font: UIFont.systemFont(ofSize: 14)])
            }
        }
        let document = try XCTUnwrap(PDFDocument(url: url))
        let first = try XCTUnwrap(document.page(at: 0)), second = try XCTUnwrap(document.page(at: 1))
        let firstCount = try XCTUnwrap(first.string).count
        let selection = try XCTUnwrap(document.selection(from: first, atCharacterIndex: 0, to: second, atCharacterIndex: 10))

        let marks = PDFBookReaderViewController.highlights(from: selection, in: document, color: .green)

        XCTAssertEqual(marks.map(\.page), [1, 2])
        XCTAssertEqual(marks.first?.rects?.count, 2, "both lines of page 1")
        XCTAssertEqual(marks.last?.rects?.count, 1)
        XCTAssertTrue(marks.first?.text?.contains("second line") == true)
        XCTAssertTrue(marks.allSatisfy { $0.color == .green })
        XCTAssertGreaterThan(firstCount, 0)
        // Each rectangle sits on its page, in page coordinates.
        for rect in marks.flatMap({ $0.rects ?? [] }) {
            XCTAssertTrue(first.bounds(for: .mediaBox).contains(rect.cgRect))
        }
    }
}
