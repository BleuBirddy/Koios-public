import XCTest
@testable import Koios

/// The Licenses page is only worth having if every text is really in the
/// app: a missing file would leave Koios shipping someone's work without
/// the license that allows it.
final class LicensesTests: XCTestCase {
    func testEveryLicenseTextIsInTheApp() {
        for entry in LicenseEntry.all {
            let text = entry.text ?? ""
            XCTAssertGreaterThan(text.count, 200, "\(entry.name): \(entry.file).txt is missing or empty")
        }
    }

    func testNoEntryIsListedTwice() {
        XCTAssertEqual(Set(LicenseEntry.all.map(\.name)).count, LicenseEntry.all.count)
        XCTAssertEqual(Set(LicenseEntry.all.map(\.file)).count, LicenseEntry.all.count)
    }

    /// Joining lines for the screen must never change a word.
    func testDisplayTextChangesOnlySpacing() throws {
        for entry in LicenseEntry.all {
            let original = try XCTUnwrap(entry.text, entry.name)
            let shown = try XCTUnwrap(entry.displayText, entry.name)
            XCTAssertEqual(
                shown.split(whereSeparator: \.isWhitespace),
                original.split(whereSeparator: \.isWhitespace),
                entry.name
            )
            XCTAssertLessThan(shown.components(separatedBy: "\n").count, original.components(separatedBy: .newlines).count, entry.name)
        }
    }

    /// UnRAR's license asks for this paragraph, word for word, wherever
    /// its code is passed on.
    func testUnRARParagraphIsKept() throws {
        let entry = try XCTUnwrap(LicenseEntry.all.first { $0.name == "UnRAR" })
        let text = try XCTUnwrap(entry.text)
        let paragraph = """
        UnRAR source code may be used in any software to handle
        RAR archives without limitations free of charge, but cannot be
        used to develop RAR (WinRAR) compatible archiver and to
        re-create RAR compression algorithm, which is proprietary.
        Distribution of modified UnRAR source code in separate form
        or as a part of other software is permitted, provided that
        full text of this paragraph, starting from "UnRAR source code"
        words, is included in license, or in documentation if license
        is not available, and in source code comments of resulting package.
        """
        let normalized = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        XCTAssertTrue(normalized.contains(paragraph.split(whereSeparator: \.isWhitespace).joined(separator: " ")))
        XCTAssertTrue(text.contains("UnRAR source code may be used in any software to handle"))
        XCTAssertTrue(text.contains("re-create RAR compression algorithm"))
    }
}
