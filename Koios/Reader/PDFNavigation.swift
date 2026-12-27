import PDFKit
import SwiftUI

/// A PDF's chapter list (its outline) and text search, read through PDFKit.
/// Pages themselves are drawn by the page pager, so both only ever hand back
/// a page index to jump to.
///
/// Everything here is blocking; call it off the main actor. Each call opens
/// its own `PDFDocument`, so nothing is shared between threads.
enum PDFNavigation {
    struct OutlineEntry: Identifiable, Hashable, Sendable {
        let id: Int
        let title: String
        let level: Int
        /// 0-based.
        let pageIndex: Int
    }

    struct SearchHit: Identifiable, Hashable, Sendable {
        let id: Int
        /// 0-based.
        let pageIndex: Int
        /// The line the match is on, trimmed.
        let snippet: String
    }

    /// A PDF of text (a book, an AO3 work, a paper) rather than of pictures
    /// of pages (a comic, a scan).
    static func isTextPDF(_ url: URL) -> Bool {
        kind(of: url) == .book
    }

    /// Samples up to 8 pages spread through the file:
    /// - most have a real amount of text (40+ letters): a book. Scans with
    ///   an OCR text layer count too, which suits them: they can be searched.
    /// - most have no text at all: a comic (its words are in the pictures).
    /// - otherwise, pages with a little text but not much (a nearly blank
    ///   document, a title page or two): unsure, and the reader is asked.
    static func kind(of url: URL) -> PDFKind {
        guard let document = PDFDocument(url: url), document.pageCount > 0 else { return .comic }
        let count = document.pageCount
        let samples = Set((0 ..< min(8, count)).map { $0 * count / min(8, count) })
        let letters = samples.map { index in
            (document.page(at: index)?.string ?? "").filter(\.isLetter).count
        }
        if letters.filter({ $0 >= 40 }).count * 2 >= samples.count { return .book }
        if letters.filter({ $0 == 0 }).count * 2 >= samples.count { return .comic }
        return .unsure
    }

    /// Outlines this big are broken or hostile; the list stops here.
    static let maxOutlineEntries = 5000
    static let maxSearchHits = 500

    /// Depth-first, with each entry's nesting level. Entries that don't point
    /// to a page (a heading over its children, a web link) are skipped, but
    /// their children are kept.
    static func outline(of url: URL) -> [OutlineEntry] {
        guard let document = PDFDocument(url: url), let root = document.outlineRoot else { return [] }
        var entries: [OutlineEntry] = []

        func walk(_ node: PDFOutline, level: Int) {
            for index in 0 ..< node.numberOfChildren {
                guard entries.count < maxOutlineEntries, let child = node.child(at: index) else { return }
                let title = (child.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                // The target is either a destination or a "go to" link action.
                let destination = child.destination ?? (child.action as? PDFActionGoTo)?.destination
                if !title.isEmpty, let page = destination?.page {
                    let pageIndex = document.index(for: page)
                    if pageIndex != NSNotFound {
                        entries.append(OutlineEntry(id: entries.count, title: title, level: level, pageIndex: pageIndex))
                    }
                }
                // Level grows only under an entry that's shown.
                walk(child, level: title.isEmpty ? level : level + 1)
            }
        }
        walk(root, level: 0)
        return entries
    }

    /// Every match, in page order, ignoring case and accents. Stops at
    /// `maxSearchHits`, or when the task is cancelled (a newer query).
    static func search(_ query: String, in url: URL) -> [SearchHit] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, let document = PDFDocument(url: url) else { return [] }
        var hits: [SearchHit] = []
        // Page by page, so a cancelled search stops early on a long book.
        for pageIndex in 0 ..< document.pageCount {
            if Task.isCancelled || hits.count >= maxSearchHits { break }
            guard let page = document.page(at: pageIndex), let text = page.string, !text.isEmpty else { continue }
            let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
            var searchRange = text.startIndex ..< text.endIndex
            while hits.count < maxSearchHits, let match = text.range(of: query, options: options, range: searchRange) {
                hits.append(SearchHit(id: hits.count, pageIndex: pageIndex, snippet: line(around: match, in: text)))
                searchRange = match.upperBound ..< text.endIndex
            }
        }
        return hits
    }

    /// The line holding `match`, cut to about 120 characters around it.
    static func line(around match: Range<String.Index>, in text: String) -> String {
        let lineStart = text[..<match.lowerBound].lastIndex(where: \.isNewline).map { text.index(after: $0) } ?? text.startIndex
        let lineEnd = text[match.upperBound...].firstIndex(where: \.isNewline) ?? text.endIndex
        let before = text[lineStart ..< match.lowerBound].suffix(50)
        let after = text[match.upperBound ..< lineEnd].prefix(70)
        let snippet = (before.count < text.distance(from: lineStart, to: match.lowerBound) ? "\u{2026}" : "")
            + before + text[match] + after
            + (after.count < text.distance(from: match.upperBound, to: lineEnd) ? "\u{2026}" : "")
        return snippet.trimmingCharacters(in: .whitespaces)
    }
}

/// The PDF chapter list. Tapping an entry jumps to its page and closes the sheet.
struct PDFContentsView: View {
    let entries: [PDFNavigation.OutlineEntry]
    let onSelect: (Int) -> Void

    /// The list only: `ContentsAndMarksSheet` gives it the sheet, title bar
    /// and Done button.
    var body: some View {
        Group {
            if entries.isEmpty {
                ContentUnavailableView(
                    "No chapters",
                    systemImage: "list.bullet",
                    description: Text("This PDF doesn't list its chapters. Use search or the page slider instead.")
                )
            } else {
                List(entries) { entry in
                    Button { onSelect(entry.pageIndex) } label: {
                        HStack(alignment: .firstTextBaseline) {
                            Text(entry.title)
                                .font(entry.level == 0 ? .body : .subheadline)
                                .foregroundStyle(.primary)
                            Spacer(minLength: 12)
                            Text("\(entry.pageIndex + 1)")
                                .font(.footnote.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .padding(.leading, CGFloat(min(entry.level, 6)) * 16)
                        .contentShape(Rectangle())
                    }
                    .themedRow(card: false)
                }
                .listStyle(.plain)
            }
        }
    }
}

/// Searches the PDF's text as you type (after a short pause) and lists the
/// matches by page. The query stays while the book is open.
struct PDFSearchView: View {
    let url: URL
    @Binding var query: String
    let onSelect: (Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var hits: [PDFNavigation.SearchHit] = []
    @State private var isSearching = false
    @State private var searchedQuery = ""

    var body: some View {
        NavigationStack {
            Group {
                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    ContentUnavailableView(
                        "Search this PDF",
                        systemImage: "magnifyingglass",
                        description: Text("Find a word or phrase and jump to its page.")
                    )
                } else if isSearching && hits.isEmpty {
                    ProgressView("Searching\u{2026}")
                } else if hits.isEmpty && searchedQuery == query {
                    ContentUnavailableView(
                        "No matches",
                        systemImage: "magnifyingglass",
                        description: Text("Nothing found for \u{201C}\(query)\u{201D}. Scanned PDFs are pictures of pages, with no text to search.")
                    )
                } else {
                    List(hits) { hit in
                        Button { onSelect(hit.pageIndex) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Page \(hit.pageIndex + 1)")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Text(hit.snippet)
                                    .font(.subheadline)
                                    .foregroundStyle(.primary)
                                    .lineLimit(3)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .themedRow(card: false)
                    }
                    .listStyle(.plain)
                    .overlay(alignment: .bottom) {
                        if hits.count >= PDFNavigation.maxSearchHits {
                            Text("Showing the first \(PDFNavigation.maxSearchHits) matches")
                                .font(.footnote)
                                .padding(8)
                                .background(.regularMaterial, in: Capsule())
                                .padding(.bottom, 8)
                        }
                    }
                }
            }
            .themedSheet()
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search this PDF")
            .navigationTitle("Search")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            // Restarts on every change; the pause skips searching half-typed words.
            .task(id: query) {
                let current = query
                guard !current.trimmingCharacters(in: .whitespaces).isEmpty else {
                    hits = []
                    return
                }
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                isSearching = true
                let url = url
                let search = Task.detached(priority: .userInitiated) { PDFNavigation.search(current, in: url) }
                let found = await withTaskCancellationHandler {
                    await search.value
                } onCancel: {
                    search.cancel()
                }
                guard !Task.isCancelled else { return }
                hits = found
                searchedQuery = current
                isSearching = false
            }
        }
    }
}

/// What a PDF is, for layout and the Comics filter. Stored in library.json:
/// never delete or rename a case.
enum PDFKind: String, Codable {
    case book
    case comic
    /// Koios couldn't tell from the pages; the reader is asked
    /// (`LibraryView`'s "comic or book?" question).
    case unsure
}
