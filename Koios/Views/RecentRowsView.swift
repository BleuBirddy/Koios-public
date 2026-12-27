import SwiftUI

/// Recently Opened, Recently Finished and Recently Added, as horizontal cover
/// rows above the top level of the library. Each shows up to
/// `LibraryStore.recentRowLimit` books, newest first; an empty row is hidden.
struct RecentRowsView: View {
    @Environment(LibraryStore.self) private var library

    let theme: AppTheme
    let actions: LibraryActions

    /// True when there's nothing to show at all, so the caller can skip the section.
    static func isEmpty(in library: LibraryStore) -> Bool {
        library.recentlyOpened.isEmpty && library.recentlyFinished.isEmpty && library.recentlyAdded.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            row(.opened, books: library.recentlyOpened)
            row(.finished, books: library.recentlyFinished)
            row(.added, books: library.recentlyAdded)
        }
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private func row(_ list: RecentList, books: [Book]) -> some View {
        if !books.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                // The title opens the whole list. Plain style: inside a List
                // row, a default-style button would take taps for the whole row.
                Button { actions.showRecent(list) } label: {
                    HStack(spacing: 6) {
                        Text(list.title)
                            .font(.title3.weight(.semibold))
                        Image(systemName: "chevron.right")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(theme.accent)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(theme.foreground)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 16)
                .accessibilityAddTraits(.isHeader)
                .accessibilityHint("Shows every book in this list")

                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(books) { book in
                            RecentBookTile(book: book, theme: theme, actions: actions)
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
        }
    }
}

private struct RecentBookTile: View {
    let book: Book
    let theme: AppTheme
    let actions: LibraryActions

    private let coverWidth: CGFloat = 96

    var body: some View {
        Button { actions.openBook(book) } label: {
            VStack(alignment: .leading, spacing: 6) {
                BookCoverView(book: book, width: coverWidth, theme: theme)
                Text(book.title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(theme.foreground)
                    .lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.leading)
                    .frame(width: coverWidth, alignment: .leading)
            }
        }
        .buttonStyle(.plain)
        .contextMenu { BookMenuItems(book: book, actions: actions) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(book.title)
    }
}
