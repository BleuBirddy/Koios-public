import ReadiumShared
import SwiftUI

/// The EPUB chapter list. Tapping a chapter jumps there and closes the sheet.
///
/// SwiftUI has its own `Link` view, so this file always writes
/// `ReadiumShared.Link` for a book's table-of-contents entries.
///
/// In Readium 3, `tableOfContents()` is an async call that returns a result
/// (some books build it on demand), so the list loads when the sheet opens.
struct TableOfContentsView: View {
    let publication: Publication
    let onSelect: (ReadiumShared.Link) -> Void

    @State private var entries: [Entry]?

    private struct Entry: Identifiable {
        let id: Int
        let title: String
        let level: Int
        let link: ReadiumShared.Link
    }

    /// The list only: `ContentsAndMarksSheet` gives it the sheet, title bar
    /// and Done button.
    var body: some View {
        Group {
            if let entries {
                if entries.isEmpty {
                    ContentUnavailableView(
                        "No chapters",
                        systemImage: "list.bullet",
                        description: Text("This book doesn't list its chapters.")
                    )
                } else {
                    List(entries) { entry in
                        Button {
                            onSelect(entry.link)
                        } label: {
                            Text(entry.title)
                                .font(entry.level == 0 ? .body : .subheadline)
                                .foregroundStyle(.primary)
                                .padding(.leading, CGFloat(entry.level) * 16)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .themedRow(card: false)
                    }
                    .listStyle(.plain)
                }
            } else {
                ProgressView()
            }
        }
        .task { await load() }
    }

    /// Nested chapters flattened into one list, indented by depth. Books with no
    /// table of contents (or one that fails to load) fall back to their reading
    /// order ("Section 1", ...).
    private func load() async {
        let toc = (try? await publication.tableOfContents().get()) ?? []
        let links = toc.isEmpty ? publication.readingOrder : toc

        var result: [Entry] = []
        func add(_ links: [ReadiumShared.Link], level: Int) {
            for link in links {
                let title = link.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                result.append(Entry(
                    id: result.count,
                    title: title.isEmpty ? "Section \(result.count + 1)" : title,
                    level: level,
                    link: link
                ))
                add(link.children, level: level + 1)
            }
        }
        add(links, level: 0)
        entries = result
    }
}
