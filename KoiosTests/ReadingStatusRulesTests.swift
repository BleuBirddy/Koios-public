@testable import Koios
import XCTest

/// The v2.0 status rules from the Definition of Done. Run with ⌘U.
final class ReadingStatusRulesTests: XCTestCase {
    private func pages(_ current: Int, of total: Int) -> ReadingProgress {
        ReadingProgress(unit: .page, current: current, total: total)
    }

    private func screens(_ current: Int, of total: Int) -> ReadingProgress {
        ReadingProgress(unit: .screen, current: current, total: total)
    }

    // MARK: Becoming Reading

    func testUnstartedBookBecomesReadingOnlyPastPage2() {
        XCTAssertFalse(ReadingStatusRules.shouldMarkReading(status: nil, progress: pages(1, of: 100)))
        XCTAssertFalse(ReadingStatusRules.shouldMarkReading(status: nil, progress: pages(2, of: 100)))
        XCTAssertTrue(ReadingStatusRules.shouldMarkReading(status: nil, progress: pages(3, of: 100)))
    }

    func testEPUBBecomesReadingOnlyPastScreen2() {
        XCTAssertFalse(ReadingStatusRules.shouldMarkReading(status: nil, progress: screens(2, of: 400)))
        XCTAssertTrue(ReadingStatusRules.shouldMarkReading(status: nil, progress: screens(3, of: 400)))
    }

    func testReadAndDNFAreNeverChangedAutomatically() {
        XCTAssertFalse(ReadingStatusRules.shouldMarkReading(status: .read, progress: pages(50, of: 100)))
        XCTAssertFalse(ReadingStatusRules.shouldMarkReading(status: .dnf, progress: pages(50, of: 100)))
        XCTAssertFalse(ReadingStatusRules.shouldMarkReading(status: .reading, progress: pages(50, of: 100)))
    }

    // MARK: Finish prompt

    func testComicPromptsOnlyInLast3Pages() {
        XCTAssertFalse(ReadingStatusRules.shouldPromptFinish(status: .reading, progress: pages(97, of: 100)))
        XCTAssertTrue(ReadingStatusRules.shouldPromptFinish(status: .reading, progress: pages(98, of: 100)))
        XCTAssertTrue(ReadingStatusRules.shouldPromptFinish(status: .reading, progress: pages(100, of: 100)))
    }

    func testEPUBPromptsOnlyInLast2Screens() {
        XCTAssertFalse(ReadingStatusRules.shouldPromptFinish(status: .reading, progress: screens(398, of: 400)))
        XCTAssertTrue(ReadingStatusRules.shouldPromptFinish(status: .reading, progress: screens(399, of: 400)))
        XCTAssertTrue(ReadingStatusRules.shouldPromptFinish(status: .reading, progress: screens(400, of: 400)))
    }

    /// DoD test condition: a short comic doesn't ask before its last 3 pages.
    func testShortComicDoesNotPromptEarly() {
        for page in 1 ... 19 {
            XCTAssertFalse(
                ReadingStatusRules.shouldPromptFinish(status: .reading, progress: pages(page, of: 22)),
                "page \(page) of 22"
            )
        }
        XCTAssertTrue(ReadingStatusRules.shouldPromptFinish(status: .reading, progress: pages(20, of: 22)))
    }

    /// A caught-up WIP is reopened at its end; it shouldn't ask every time.
    func testAwaitingUpdatesIsNotAskedAgain() {
        XCTAssertFalse(ReadingStatusRules.shouldPromptFinish(status: .awaitingUpdates, progress: pages(100, of: 100)))
        XCTAssertFalse(ReadingStatusRules.shouldPromptFinish(status: .awaitingUpdates, reachedEnd: true))
        XCTAssertTrue(ReadingStatusRules.shouldPromptFinish(status: .dnf, reachedEnd: true))
    }

    func testANewerFileTurnsAwaitingUpdatesBackToReading() {
        XCTAssertEqual(ReadingStatusRules.statusAfterUpdate(.awaitingUpdates), .reading)
        XCTAssertEqual(ReadingStatusRules.statusAfterUpdate(.read), .read)
        XCTAssertNil(ReadingStatusRules.statusAfterUpdate(nil))
    }

    func testTinyBookOnlyPromptsOnItsLastPage() {
        XCTAssertFalse(ReadingStatusRules.shouldPromptFinish(status: .reading, progress: pages(1, of: 2)))
        XCTAssertTrue(ReadingStatusRules.shouldPromptFinish(status: .reading, progress: pages(2, of: 2)))
        XCTAssertTrue(ReadingStatusRules.shouldPromptFinish(status: .reading, progress: pages(1, of: 1)))
    }

    func testNeverPromptsForABookAlreadyRead() {
        XCTAssertFalse(ReadingStatusRules.shouldPromptFinish(status: .read, progress: pages(100, of: 100)))
    }

    /// A book opened straight at its end (status still nil) still asks.
    func testUnstartedBookLeftAtTheEndStillPrompts() {
        XCTAssertTrue(ReadingStatusRules.shouldPromptFinish(status: nil, progress: pages(100, of: 100)))
    }

    func testEmptyOrBrokenProgressNeverPrompts() {
        XCTAssertFalse(ReadingStatusRules.shouldPromptFinish(status: .reading, progress: pages(0, of: 0)))
        XCTAssertFalse(ReadingStatusRules.shouldPromptFinish(status: .reading, progress: pages(0, of: 10)))
    }

    // MARK: EPUB cover paths

    func testCoverHrefResolvesAgainstThePackageFolder() {
        XCTAssertEqual(EPUBCover.resolve("images/cover.jpg", relativeTo: "OEBPS/content.opf"), "OEBPS/images/cover.jpg")
        XCTAssertEqual(EPUBCover.resolve("../Images/c%20v.png", relativeTo: "OPS/text/book.opf"), "OPS/Images/c v.png")
        XCTAssertEqual(EPUBCover.resolve("cover.jpg", relativeTo: "content.opf"), "cover.jpg")
        // ".." can't climb above the archive root.
        XCTAssertEqual(EPUBCover.resolve("../../../../etc/passwd", relativeTo: "OEBPS/content.opf"), "etc/passwd")
    }
}
