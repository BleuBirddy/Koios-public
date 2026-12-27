import Foundation
import ReadiumNavigator
import ReadiumShared

/// Turning Readium locators into marks and back. Kept apart from the view
/// controller so the tests can check it without a book on screen.
enum EPUBMarks {
    /// Readium's name for Koios's group of decorations. Taps on a decoration
    /// in this group come back to `ReaderViewController`.
    static let decorationGroup = "koios-marks"

    /// A highlight from Readium's text selection. The selection's locator
    /// carries the chapter (`href`), where the page is in it, and the
    /// selected words with a little text before and after, which is what
    /// Readium searches for to draw the highlight again later.
    static func highlight(
        from selection: Locator, color: HighlightColor, chapters: [String: String] = [:], note: String? = nil, now: Date = Date()
    ) -> Mark? {
        guard let json = try? selection.jsonString() else { return nil }
        let words = selection.text.highlight?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let words, !words.isEmpty else { return nil }
        return Mark.highlight(
            locatorJSON: json,
            progression: selection.locations.totalProgression,
            text: String(words.prefix(MarkLimits.maxTextLength)),
            chapter: chapterTitle(of: selection, in: chapters),
            color: color,
            note: note,
            now: now
        )
    }

    /// A bookmark for the page on screen.
    static func bookmark(at location: Locator, chapters: [String: String] = [:], now: Date = Date()) -> Mark? {
        // Only where the page is; any quoted text in the locator belongs to
        // whatever was last selected, not to the page.
        let place = location.copy(text: { $0 = Locator.Text() })
        guard let json = try? place.jsonString() else { return nil }
        return Mark.bookmark(
            locatorJSON: json,
            progression: location.locations.totalProgression,
            chapter: chapterTitle(of: location, in: chapters),
            now: now
        )
    }

    /// Chapter titles by chapter file, from the table of contents, for
    /// naming marks in the list. Readium's locators usually carry no title.
    ///
    /// A file listed once gets that entry's title. A file listed several
    /// times (a whole book in one file, split by anchors) gets none: which
    /// entry a highlight falls under can't be told from its locator, and no
    /// chapter beats a wrong one.
    static func chapterTitles(from toc: [ReadiumShared.Link]) -> [String: String] {
        var titles: [String: String] = [:]
        var seen: [String: Int] = [:]
        func walk(_ links: [ReadiumShared.Link]) {
            for link in links {
                let file = fileKey(link.href)
                seen[file, default: 0] += 1
                if let title = link.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty, titles[file] == nil {
                    titles[file] = title
                }
                walk(link.children)
            }
        }
        walk(toc)
        return titles.filter { seen[$0.key] == 1 }
    }

    /// A chapter file's address without its "#anchor".
    static func fileKey(_ href: String) -> String {
        String(href.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
    }

    static func chapterTitle(of locator: Locator, in titles: [String: String]) -> String? {
        if let title = locator.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty { return title }
        return titles[fileKey(locator.href.string)]
    }

    static func locator(of mark: Mark) -> Locator? {
        mark.locatorJSON.flatMap { try? Locator(jsonString: $0) }
    }

    /// The bookmark on the page `location` points at, if any.
    ///
    /// "The same page" means the same chapter file and the same Readium
    /// position. Readium numbers positions every ~1 000 characters, about a
    /// phone screen, and reports the one a page starts in; going to a
    /// bookmark lands on the page holding it, which reports the same number.
    /// Near a position boundary a page can hold two, so very rarely a
    /// bookmark shows on the page after the one it was made on.
    static func bookmark(in marks: [Mark], at location: Locator) -> Mark? {
        marks.first { mark in
            guard mark.kind == .bookmark, !mark.isDeleted, let saved = locator(of: mark) else { return false }
            guard saved.href.isEquivalentTo(location.href) else { return false }
            if let a = saved.locations.position, let b = location.locations.position { return a == b }
            // Books without positions: within half a percent of the chapter.
            if let a = saved.locations.progression, let b = location.locations.progression { return abs(a - b) < 0.005 }
            return false
        }
    }

    /// Readium decorations for the visible highlights. The decoration ID is
    /// the mark's ID, so a tap names the mark.
    static func decorations(for marks: [Mark]) -> [Decoration] {
        marks.compactMap { mark in
            guard mark.kind == .highlight, !mark.isDeleted, let locator = locator(of: mark) else { return nil }
            return Decoration(
                id: mark.id.uuidString,
                locator: locator,
                style: .highlight(tint: (mark.color ?? .yellow).uiColor, isActive: false)
            )
        }
    }
}
