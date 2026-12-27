import Foundation

/// Decides whether an imported file is a newer copy of a book already in the
/// library, so Koios can offer to update the book instead of adding a
/// second copy. Made for AO3 works in progress: each download of a work has
/// new chapters inside, and the file name drifts ("The Tower.epub",
/// "The Tower 2.epub", "The_Tower.epub").
///
/// Two independent signals; either one is enough:
/// - the file name (`isSameFile`), for every format
/// - for EPUB, the title and authors inside the book (`isSameWork`)
///
/// Contents are compared separately (`LibraryStore.bookToUpdate`).
enum ReimportMatch {
    /// Same extension, and the same name once case, accents, underscores and
    /// punctuation are ignored. The new file may also carry a copy number it
    /// picked up on the way in, when an older download was still in the
    /// folder: "Work-1.epub" (Safari), "Work (2).epub", "Work 2.epub" (Files).
    ///
    /// Only the new file's number is dropped, never both: "Vol 1.cbz" and
    /// "Vol 2.cbz" are different books, not copies of "Vol". Koios keeps the
    /// name without the number across updates (`nameToKeep`), so the third
    /// download, "Work 3.epub", still finds "Work.epub".
    static func isSameFile(_ newName: String, as existingName: String) -> Bool {
        let new = split(newName)
        let existing = split(existingName)
        guard new.ext == existing.ext else { return false }
        let existingBase = normalized(existing.base)
        guard !existingBase.isEmpty else { return false }
        return normalized(new.base) == existingBase || normalized(withoutCopyNumber(new.base)) == existingBase
    }

    /// EPUB metadata: same title and the same set of authors, ignoring case,
    /// accents and punctuation. A book with no title or no author never
    /// matches this way.
    static func isSameWork(_ new: WorkIdentity, as existing: WorkIdentity) -> Bool {
        let title = normalized(new.title)
        guard !title.isEmpty, title == normalized(existing.title) else { return false }
        let newAuthors = Set(new.authors.map(normalized).filter { !$0.isEmpty })
        let existingAuthors = Set(existing.authors.map(normalized).filter { !$0.isEmpty })
        return !newAuthors.isEmpty && newAuthors == existingAuthors
    }

    /// The `originalFileName` a book keeps after an update. "The Tower 2.epub"
    /// replacing "The Tower.epub" keeps "The Tower.epub", so later downloads
    /// with other numbers still match by name.
    static func nameToKeep(existing existingName: String, new newName: String) -> String {
        let new = split(newName)
        let existing = split(existingName)
        if new.ext == existing.ext, normalized(withoutCopyNumber(new.base)) == normalized(existing.base) {
            return existingName
        }
        return newName
    }

    private static func split(_ name: String) -> (base: String, ext: String) {
        let ns = name as NSString
        return (ns.deletingPathExtension, ns.pathExtension.lowercased())
    }

    /// "work-1", "work (2)" and "work 2" → "work". Anything else unchanged.
    static func withoutCopyNumber(_ base: String) -> String {
        guard let match = base.range(of: #"(-| \(| )\d{1,3}\)?$"#, options: .regularExpression) else { return base }
        let suffix = base[match]
        // "(2" without ")" or "2)" without "(" isn't a copy number.
        guard suffix.hasPrefix(" (") == suffix.hasSuffix(")") else { return base }
        let stripped = String(base[..<match.lowerBound])
        return stripped.isEmpty ? base : stripped
    }

    /// For comparing only: case, accents and full-width forms folded, every
    /// run of non-letters-or-digits (underscores, dashes, colons, spaces)
    /// made one space. "The_Tower: Ré-mix" → "the tower re mix".
    static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .joined(separator: " ")
    }
}

/// Who and what a book is, from its own metadata rather than its file name.
/// EPUB only for now. An empty title means "read, nothing found", so the
/// file isn't read again.
struct WorkIdentity: Codable, Hashable {
    var title: String
    var authors: [String]

    static let unknown = WorkIdentity(title: "", authors: [])

    /// dc:title and dc:creator from the EPUB's package file, read without
    /// Readium. Blocking; call off the main actor.
    static func read(epubAt url: URL) -> WorkIdentity {
        guard let zip = try? ZipIndex(url: url),
              let package = (try? EPUBCover.package(in: zip))??.elements
        else { return .unknown }
        let text = { (name: String) in
            package.elements
                .filter { $0.name == name }
                .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        return WorkIdentity(title: text("title").first ?? "", authors: text("creator"))
    }
}
