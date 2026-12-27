@testable import Koios
import XCTest

/// Which imported file names count as a newer copy of a book already in the
/// library (the update question). Contents are compared separately.
final class ReimportMatchTests: XCTestCase {
    func testSameNameMatchesIgnoringCase() {
        XCTAssertTrue(ReimportMatch.isSameFile("The_Long_Way.epub", as: "The_Long_Way.epub"))
        XCTAssertTrue(ReimportMatch.isSameFile("the_long_way.EPUB", as: "The_Long_Way.epub"))
    }

    func testDifferentExtensionNeverMatches() {
        XCTAssertFalse(ReimportMatch.isSameFile("Work.pdf", as: "Work.epub"))
    }

    func testCopyNumberOnTheNewFileStillMatches() {
        XCTAssertTrue(ReimportMatch.isSameFile("Work-1.epub", as: "Work.epub"))
        XCTAssertTrue(ReimportMatch.isSameFile("Work (2).epub", as: "Work.epub"))
        XCTAssertTrue(ReimportMatch.isSameFile("Work 2.epub", as: "Work.epub"))
    }

    func testNumberedVolumesAreNotCopiesOfEachOther() {
        XCTAssertFalse(ReimportMatch.isSameFile("Saga Vol 2.cbz", as: "Saga Vol 1.cbz"))
        XCTAssertFalse(ReimportMatch.isSameFile("Issue-2.cbr", as: "Issue-1.cbr"))
    }

    func testDifferentNamesDontMatch() {
        XCTAssertFalse(ReimportMatch.isSameFile("Another Work.epub", as: "Work.epub"))
    }

    func testCopyNumberStripping() {
        XCTAssertEqual(ReimportMatch.withoutCopyNumber("work-12"), "work")
        XCTAssertEqual(ReimportMatch.withoutCopyNumber("work (3)"), "work")
        XCTAssertEqual(ReimportMatch.withoutCopyNumber("work 2)"), "work 2)")
        XCTAssertEqual(ReimportMatch.withoutCopyNumber("work (3"), "work (3")
        XCTAssertEqual(ReimportMatch.withoutCopyNumber("2"), "2")
        XCTAssertEqual(ReimportMatch.withoutCopyNumber("work-2024"), "work-2024")
    }
}

/// The tightened net: underscores and punctuation, later updates, and EPUB
/// title + author matching whatever the file is called.
final class ReimportMatchWiderTests: XCTestCase {
    func testUnderscoresAndPunctuationDontMatter() {
        XCTAssertTrue(ReimportMatch.isSameFile("The Tower 2.epub", as: "The_Tower.epub"))
        XCTAssertTrue(ReimportMatch.isSameFile("The Tower: Rémix.epub", as: "the_tower_remix.epub"))
    }

    func testThirdDownloadMatchesBecauseTheBaseNameIsKept() {
        let kept = ReimportMatch.nameToKeep(existing: "The Tower.epub", new: "The Tower 2.epub")
        XCTAssertEqual(kept, "The Tower.epub")
        XCTAssertTrue(ReimportMatch.isSameFile("The Tower 3.epub", as: kept))
    }

    func testUnrelatedNewNameIsTakenOnUpdate() {
        XCTAssertEqual(ReimportMatch.nameToKeep(existing: "Old Name.epub", new: "New Name.epub"), "New Name.epub")
    }

    func testSameTitleAndAuthorsMatch() {
        let old = WorkIdentity(title: "The Tower", authors: ["inkwell_writes"])
        let new = WorkIdentity(title: "the tower", authors: ["Inkwell Writes"])
        XCTAssertTrue(ReimportMatch.isSameWork(new, as: old))
    }

    func testDifferentAuthorOrTitleDoesNotMatch() {
        let old = WorkIdentity(title: "The Tower", authors: ["A"])
        XCTAssertFalse(ReimportMatch.isSameWork(WorkIdentity(title: "The Tower", authors: ["B"]), as: old))
        XCTAssertFalse(ReimportMatch.isSameWork(WorkIdentity(title: "The Bridge", authors: ["A"]), as: old))
    }

    func testMissingTitleOrAuthorNeverMatches() {
        XCTAssertFalse(ReimportMatch.isSameWork(.unknown, as: .unknown))
        let noAuthor = WorkIdentity(title: "The Tower", authors: [])
        XCTAssertFalse(ReimportMatch.isSameWork(noAuthor, as: noAuthor))
    }

    /// Reads dc:title and dc:creator from a minimal EPUB (Fixtures/identity.epub).
    func testReadsTitleAndAuthorFromAnEPUB() throws {
        let epub = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "identity", withExtension: "epub"))
        let identity = WorkIdentity.read(epubAt: epub)
        XCTAssertEqual(identity.title, "The Tower")
        XCTAssertEqual(identity.authors, ["inkwell_writes", "Co Author"])
    }
}
