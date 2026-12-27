import Foundation
import SwiftUI

/// A mark someone made in a book, the way people mark paper books: a
/// highlight (with an optional note in the margin) or a bookmark.
///
/// Why one type for every format: the list of marks, the backup and sync
/// treat them all alike. Only the "where" differs:
/// - EPUB: a Readium locator (`locatorJSON`), the same kind of JSON as the
///   saved reading place. For a highlight it holds the chapter, the quoted
///   words and a little text before and after; Readium finds the highlight
///   again by matching that text, so it survives text-size changes and,
///   mostly, a newer download of the same work.
/// - PDF and comics: the 1-based `page`. A PDF highlight also keeps the
///   rectangle of each line it covers (`rects`), in the page's own
///   coordinates, which don't change with zoom or screen size.
///
/// Why "Mark" and not "Bookmark": `Book.originalBookmark` already means a
/// link to the original file in Files.
///
/// Deleting a mark keeps it with `deletedAt` set (a "tombstone") instead of
/// throwing it away. Sync and backup restore merge lists of marks from
/// elsewhere; without the tombstone, a mark deleted here would come straight
/// back from a backup or another device that still has it.
struct Mark: Codable, Identifiable, Hashable {
    enum Kind: String, Codable {
        case highlight
        case bookmark
    }

    var id: UUID
    var kind: Kind
    /// EPUB only.
    var locatorJSON: String?
    /// PDF and comics: 1-based page.
    var page: Int?
    /// PDF highlights: one rectangle per line, in PDF page coordinates.
    var rects: [MarkRect]?
    /// How far into the book, 0...1, for putting the list in book order
    /// and for showing "34%".
    var progression: Double?
    /// The highlighted words, for the list and the export. Bookmarks: the
    /// start of the page, when there is text to quote.
    var text: String?
    /// The chapter's title, when the book has chapters.
    var chapter: String?
    /// Highlights only.
    var color: HighlightColor?
    /// Highlights only: the note in the margin.
    var note: String?
    var createdAt: Date
    var updatedAt: Date
    var deletedAt: Date?

    var isDeleted: Bool { deletedAt != nil }

    /// EPUB locators can quote the passage and surrounding text. Only the
    /// identity and timestamps are needed to prevent a deleted mark returning.
    var redactingDeletion: Mark {
        guard isDeleted else { return self }
        return Mark(id: id, kind: kind, createdAt: createdAt, updatedAt: updatedAt, deletedAt: deletedAt)
    }

    /// When this mark last changed in any way, deletion included. The newer
    /// copy of a mark wins when two lists are merged.
    var lastChange: Date { max(updatedAt, deletedAt ?? .distantPast) }

    static func highlight(
        locatorJSON: String? = nil, page: Int? = nil, rects: [MarkRect]? = nil, progression: Double?,
        text: String?, chapter: String?, color: HighlightColor, note: String? = nil, now: Date = Date()
    ) -> Mark {
        Mark(
            id: UUID(), kind: .highlight, locatorJSON: locatorJSON, page: page, rects: rects,
            progression: progression, text: text, chapter: chapter, color: color, note: note,
            createdAt: now, updatedAt: now, deletedAt: nil
        )
    }

    static func bookmark(
        locatorJSON: String? = nil, page: Int? = nil, progression: Double?, text: String? = nil,
        chapter: String?, now: Date = Date()
    ) -> Mark {
        Mark(
            id: UUID(), kind: .bookmark, locatorJSON: locatorJSON, page: page, rects: nil,
            progression: progression, text: text, chapter: chapter, color: nil, note: nil,
            createdAt: now, updatedAt: now, deletedAt: nil
        )
    }
}

/// A rectangle on a PDF page (origin bottom-left, in points).
struct MarkRect: Codable, Hashable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    init(_ rect: CGRect) {
        x = rect.origin.x
        y = rect.origin.y
        width = rect.width
        height = rect.height
    }

    var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

/// Highlighter colours. Five, like a pack of highlighters: enough to code
/// "quote", "question", "love this" without turning into a palette picker.
enum HighlightColor: String, Codable, CaseIterable, Identifiable {
    case yellow, green, blue, pink, orange

    var id: String { rawValue }
    var name: String { rawValue.capitalized }

    /// A colour a newer Koios adds becomes yellow here instead of failing
    /// the whole file.
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = HighlightColor(rawValue: raw) ?? .yellow
    }

    /// Full-strength colour; Readium and PDFKit draw it see-through over
    /// the text.
    var uiColor: UIColor {
        switch self {
        case .yellow: UIColor(red: 1.00, green: 0.84, blue: 0.04, alpha: 1)
        case .green: UIColor(red: 0.30, green: 0.80, blue: 0.40, alpha: 1)
        case .blue: UIColor(red: 0.25, green: 0.60, blue: 1.00, alpha: 1)
        case .pink: UIColor(red: 1.00, green: 0.40, blue: 0.65, alpha: 1)
        case .orange: UIColor(red: 1.00, green: 0.58, blue: 0.15, alpha: 1)
        }
    }

    var color: SwiftUI.Color { SwiftUI.Color(uiColor: uiColor) }

    /// The colour "Highlight" uses: the last one picked, remembered for
    /// every book.
    static let lastUsedKey = "koios.lastHighlightColor"
    static var lastUsed: HighlightColor {
        get { UserDefaults.standard.string(forKey: lastUsedKey).flatMap(HighlightColor.init(rawValue:)) ?? .yellow }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: lastUsedKey) }
    }
}

// MARK: - Merging, order and limits

enum MarkList {
    /// Marks from two places (this library and a backup, or two devices)
    /// as one list: every mark either side has, and where both have the
    /// same mark, the copy changed last. A tie keeps `local`'s, so merging
    /// the same list twice changes nothing.
    static func merged(_ local: [Mark], with incoming: [Mark]) -> [Mark] {
        var byID: [UUID: Mark] = [:]
        var order: [UUID] = []
        for mark in local where byID[mark.id] == nil {
            byID[mark.id] = mark
            order.append(mark.id)
        }
        for mark in incoming {
            if let mine = byID[mark.id] {
                if mark.lastChange > mine.lastChange { byID[mark.id] = mark }
            } else {
                byID[mark.id] = mark
                order.append(mark.id)
            }
        }
        return order.compactMap { byID[$0] }
    }

    /// Book order: how far in, then page, then top of the page first, then
    /// the order they were made. PDF rectangles count up from the bottom of
    /// the page, so a higher `y` is nearer the top.
    static func inBookOrder(_ marks: [Mark]) -> [Mark] {
        marks.sorted { a, b in
            let pa = a.progression ?? 0, pb = b.progression ?? 0
            if pa != pb { return pa < pb }
            let ga = a.page ?? 0, gb = b.page ?? 0
            if ga != gb { return ga < gb }
            let ya = a.rects?.first?.y ?? .infinity, yb = b.rects?.first?.y ?? .infinity
            if ya != yb { return ya > yb }
            return a.createdAt < b.createdAt
        }
    }
}

/// What Koios accepts in marks read from outside the app (a backup, or
/// another device's sync file). Anyone can hand over a doctored file, so
/// each mark is checked and trimmed here first. These limits belong in the
/// security review, next to `BackupLimits`.
enum MarkLimits {
    /// Per book. A heavy annotator makes a few hundred.
    static let maxMarks = 20_000
    static let maxNoteLength = 20_000
    /// The quoted text kept for the list and export.
    static let maxTextLength = 2_000
    /// A real locator is well under 2 KB.
    static let maxLocatorBytes = 16_384
    /// Lines in one PDF highlight.
    static let maxRects = 500
    static let maxPage = 1_000_000

    /// The mark, made safe, or nil when it can't be used.
    static func checked(_ mark: Mark) -> Mark? {
        if mark.isDeleted { return mark.redactingDeletion }
        var mark = mark
        if let json = mark.locatorJSON, json.utf8.count > maxLocatorBytes { return nil }
        if let page = mark.page, !(1 ... maxPage).contains(page) { return nil }
        // A mark has to say where it is.
        guard mark.locatorJSON != nil || mark.page != nil else { return nil }
        if let rects = mark.rects {
            let finite = rects.filter { [$0.x, $0.y, $0.width, $0.height].allSatisfy(\.isFinite) && $0.width >= 0 && $0.height >= 0 }
            mark.rects = Array(finite.prefix(maxRects))
        }
        if let p = mark.progression { mark.progression = p.isFinite ? min(max(p, 0), 1) : nil }
        mark.text = mark.text.map { String($0.prefix(maxTextLength)) }
        mark.note = mark.note.map { String($0.prefix(maxNoteLength)) }
        mark.chapter = mark.chapter.map(BackupLimits.text)
        switch mark.kind {
        case .highlight:
            mark.color = mark.color ?? .yellow
        case .bookmark:
            mark.color = nil
            mark.note = nil
        }
        return mark
    }

    /// A whole list from outside: each mark checked, duplicates of an ID
    /// reduced to one, and capped.
    static func checked(_ marks: [Mark]) -> [Mark] {
        let clean = MarkList.merged([], with: marks.compactMap(checked))
        return Array(clean.prefix(maxMarks))
    }
}
