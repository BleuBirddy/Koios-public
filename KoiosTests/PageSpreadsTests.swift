@testable import Koios
import XCTest

/// Two-page mode for PDFs: the cover alone, then pages in pairs, and every
/// page lands in exactly one spread.
final class PageSpreadsTests: XCTestCase {
    func testCoverAloneThenPairs() {
        let spreads = PageSpreads(pageCount: 6, isOn: true)
        XCTAssertEqual(spreads.count, 4)
        XCTAssertEqual((0 ..< spreads.count).map(spreads.pages(of:)), [[0], [1, 2], [3, 4], [5]])
    }

    func testEvenAndOddCountsCoverEveryPageOnce() {
        for count in 1 ... 9 {
            let spreads = PageSpreads(pageCount: count, isOn: true)
            let all = (0 ..< spreads.count).flatMap(spreads.pages(of:))
            XCTAssertEqual(all, Array(0 ..< count), "pageCount \(count)")
            for page in 0 ..< count {
                XCTAssertTrue(spreads.pages(of: spreads.spread(containing: page)).contains(page), "page \(page) of \(count)")
            }
        }
    }

    func testOffMeansOnePagePerSpread() {
        let spreads = PageSpreads(pageCount: 5, isOn: false)
        XCTAssertEqual(spreads.count, 5)
        XCTAssertEqual(spreads.pages(of: 3), [3])
        XCTAssertEqual(spreads.spread(containing: 3), 3)
    }
}
