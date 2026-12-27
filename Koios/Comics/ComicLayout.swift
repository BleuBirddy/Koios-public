import SwiftUI

/// How comics are laid out. Chosen in the reader's top bar, remembered for all comics.
/// Stored by raw value; an unknown value falls back to `.paged`.
enum ComicLayout: String, CaseIterable, Identifiable {
    /// One page at a time, the whole page fitted on a black frame.
    case paged
    /// One page at a time, filling the screen's width. Scroll down within a
    /// page, then swipe or tap an edge to turn.
    case pagedWidth
    /// Pages stacked edge to edge at full width, scrolled vertically. No gaps.
    /// Double-tap a page to zoom into it.
    case scroll

    static let storageKey = "koios.comicLayout"
    /// Book PDFs (text, not page pictures) keep their own layout.
    static let bookPDFStorageKey = "koios.bookPDFLayout"
    /// One page or two side by side, for every PDF (`ReaderColumns` raw value).
    /// Starts at One, which is how PDFs always showed before this existed.
    static let pdfColumnsStorageKey = "koios.pdfColumns"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .paged: return "Fit Page"
        case .pagedWidth: return "Fit Width"
        case .scroll: return "Vertical Scroll"
        }
    }

    var symbol: String {
        switch self {
        case .paged: return "book.pages"
        case .pagedWidth: return "arrow.left.and.right"
        case .scroll: return "arrow.up.and.down.text.horizontal"
        }
    }
}

struct ComicLayoutMenu: View {
    @Binding var layoutRaw: String
    /// PDFs only: one page or two side by side. Nil hides the choice.
    var columnsRaw: Binding<String>?

    private var layout: ComicLayout { ComicLayout(rawValue: layoutRaw) ?? .paged }

    var body: some View {
        Menu {
            Picker("Layout", selection: $layoutRaw) {
                ForEach(ComicLayout.allCases) { layout in
                    Label(layout.label, systemImage: layout.symbol).tag(layout.rawValue)
                }
            }
            // Vertical Scroll is one long strip, so there's nothing to pair.
            if let columnsRaw, layout != .scroll {
                // iOS doesn't show this title in the compact menu; the drawn
                // icons carry the meaning there.
                Picker("Page Layout", selection: columnsRaw) {
                    ForEach(ReaderColumns.allCases) { columns in
                        Label {
                            Text(columns.menuLabel)
                        } icon: {
                            Image(uiImage: PageLayoutIcon.menuImage(columns))
                        }
                        .tag(columns.rawValue)
                    }
                }
                .pickerStyle(.inline)
            }
        } label: {
            Image(systemName: (ComicLayout(rawValue: layoutRaw) ?? .paged).symbol)
        }
        .accessibilityLabel("Page layout")
    }
}
