import SwiftUI

/// A book's cover at a fixed width (2:3, like most books and comics). Shows
/// the title placeholder until the cover loads, and for books without one.
struct BookCoverView: View {
    @Environment(LibraryStore.self) private var library

    let book: Book
    let width: CGFloat
    let theme: AppTheme

    @State private var image: UIImage?

    private var height: CGFloat { (width * 1.5).rounded() }

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                CoverPlaceholder(book: book, width: width, theme: theme)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            // Audiobooks sit in the same grid as books; the badge tells them apart.
            // Not over the small placeholder, which already shows headphones.
            if book.format.isAudio, image != nil || width >= 60 {
                Image(systemName: "headphones")
                    .font(.system(size: max(9, width / 9), weight: .bold))
                    .padding(max(3, width / 22))
                    .background(.black.opacity(0.55), in: Circle())
                    .foregroundStyle(.white)
                    .padding(max(2, width / 30))
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: max(3, width / 18)))
        .overlay(
            RoundedRectangle(cornerRadius: max(3, width / 18))
                .stroke(theme.foreground.opacity(0.12), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(width > 60 ? 0.18 : 0), radius: 4, y: 2)
        // Reloads when the cover changes (custom set or reset).
        .task(id: CoverKey(id: book.id, revision: library.coverRevision(for: book.id))) {
            image = await CoverStore.shared.cover(
                for: book.id,
                format: book.format,
                fileURL: library.fileURL(for: book)
            )
        }
        .accessibilityHidden(true)
    }
}

private struct CoverKey: Hashable {
    let id: Book.ID
    let revision: Int
}

/// Shown for books with no usable cover: the title on the theme's accent.
/// Too small for readable text (list rows), it shows a format icon instead.
private struct CoverPlaceholder: View {
    let book: Book
    let width: CGFloat
    let theme: AppTheme

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [theme.accent.opacity(0.85), theme.accent.opacity(0.55)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            if width >= 60 {
                Text(book.title)
                    .font(.system(size: max(10, width / 8), weight: .semibold, design: .serif))
                    .multilineTextAlignment(.center)
                    .lineLimit(5)
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(theme.background)
                    .padding(width / 10)
            } else {
                Image(systemName: book.format.isAudio ? "headphones" : book.format.isComic ? "photo.on.rectangle" : "book.closed")
                    .font(.system(size: width / 2.4))
                    .foregroundStyle(theme.background)
            }
        }
    }
}

/// The status chip in list rows ("Reading", "Read", "DNF"). Nothing for no status.
struct StatusChip: View {
    let status: ReadingStatus?
    let theme: AppTheme

    var body: some View {
        if let status {
            Label(status.label, systemImage: status.symbolName)
                .labelStyle(.titleAndIcon)
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(theme.accent.opacity(status == .reading ? 0.22 : 0.12), in: Capsule())
                .foregroundStyle(theme.foreground.opacity(0.8))
        }
    }
}
