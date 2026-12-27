import Foundation

/// A book's highlights, notes and bookmarks as Markdown, for the share sheet
/// (Notes, Obsidian, Files, a message). Markdown rather than a choice of
/// formats: it reads fine as plain text too, so one format covers both.
///
/// Example:
///
///     # Frankenstein
///
///     ## Letter 1
///
///     > I am already far north of London…
///
///     *Yellow highlight · 2%*
///
///     Note: the framing letters
enum MarkExport {
    static func markdown(title: String, marks: [Mark]) -> String {
        var lines = ["# \(escapeLine(title))", ""]
        let visible = MarkList.inBookOrder(marks.filter { !$0.isDeleted })
        if visible.isEmpty {
            lines.append("No highlights, notes or bookmarks yet.")
            return lines.joined(separator: "\n") + "\n"
        }
        var chapter: String?
        for mark in visible {
            if let next = mark.chapter, !next.isEmpty, next != chapter {
                lines += ["## \(escapeLine(next))", ""]
                chapter = next
            }
            switch mark.kind {
            case .highlight:
                let text = (mark.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    // Every line of the quote keeps the ">" so a multi-line
                    // highlight stays one quote.
                    lines += text.components(separatedBy: .newlines).map { "> " + $0 }
                    lines.append("")
                }
                lines += ["*\(([(mark.color ?? .yellow).name + " highlight"] + place(mark)).joined(separator: " · "))*", ""]
                if let note = mark.note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
                    lines += ["Note: " + note, ""]
                }
            case .bookmark:
                lines += ["- Bookmark" + place(mark).map { ", " + $0 }.joined(), ""]
            }
        }
        return lines.joined(separator: "\n")
    }

    /// "Page 12" for paged books, "34%" for EPUBs.
    static func place(_ mark: Mark) -> [String] {
        if let page = mark.page { return ["Page \(page)"] }
        if let p = mark.progression { return ["\(Int((p * 100).rounded()))%"] }
        return []
    }

    /// Titles go on one line, and a leading "#" in a title shouldn't make a
    /// bigger heading.
    private static func escapeLine(_ text: String) -> String {
        let oneLine = text.components(separatedBy: .newlines).joined(separator: " ")
        return oneLine.hasPrefix("#") ? "\\" + oneLine : oneLine
    }

    /// A file name for the export: the book's title, made safe.
    static func fileName(for title: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.newlines).union(.controlCharacters)
        let cleaned = title.components(separatedBy: bad).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        return String((cleaned.isEmpty ? "Book" : cleaned).prefix(100)) + " - Marks.md"
    }
}
