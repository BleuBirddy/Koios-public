import PDFKit
import ReadiumShared
import SwiftUI

struct ReaderView: View {
    let bookID: Book.ID

    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss
    @AppStorage(AppTheme.storageKey) private var themeRaw = AppTheme.warm.rawValue
    @AppStorage(ComicLayout.storageKey) private var comicLayoutRaw = ComicLayout.paged.rawValue
    /// Book PDFs remember their own layout, starting at Fit Width; comic PDFs
    /// share the comics' one.
    @AppStorage(ComicLayout.bookPDFStorageKey) private var bookPDFLayoutRaw = ComicLayout.pagedWidth.rawValue
    @AppStorage(ReadingSettings.storageKey) private var readingSettingsJSON = ""
    @AppStorage(ComicLayout.pdfColumnsStorageKey) private var pdfColumnsRaw = ReaderColumns.one.rawValue

    @State private var state: LoadState = .loading
    @State private var showsChrome = true
    @State private var progressText = ""
    @State private var showsContents = false
    @State private var showsTextSettings = false
    @State private var epubHandle = EPUBReaderHandle()
    @State private var comicHandle = ComicReaderHandle()
    @State private var pdfBookHandle = PDFBookReaderHandle()

    /// EPUB: the place on screen, for the bookmark button.
    @State private var currentLocator: Locator?
    /// EPUB: chapter titles by chapter file, for naming marks.
    @State private var epubChapters: [String: String] = [:]
    /// The highlight whose sheet is open (tapped, or just made with Note…).
    @State private var editingMark: MarkEditTarget?

    struct MarkEditTarget: Identifiable {
        let id: Mark.ID
        var focusesNote = false
    }

    /// Comic page slider: current page (0-based), page count, the slider's
    /// value while dragging, and whether a drag is in progress.
    @State private var comicIndex = 0
    @State private var comicPageCount = 0
    @State private var sliderValue = 0.0
    @State private var isScrubbing = false

    /// Where the reader is, in the units the status rules use. Read when
    /// leaving the book to decide on the finish prompt.
    @State private var latestProgress: ReadingProgress?
    /// EPUB: Readium's position count for the book (0 until known). Readium
    /// splits text into positions of about 1 000 characters, roughly one
    /// phone screen at the default text size; Koios uses them as "screens".
    @State private var epubPositionCount = 0
    @State private var showsFinishPrompt = false

    /// PDF: its chapter list (empty when it has none), the two sheets, and
    /// the search text, kept while the book is open.
    @State private var pdfOutline: [PDFNavigation.OutlineEntry] = []
    /// A PDF of text (true) or of page pictures (false); nil for other formats.
    @State private var pdfIsBook: Bool?
    @State private var showsPDFContents = false
    @State private var showsPDFSearch = false
    @State private var pdfSearchQuery = ""

    private enum LoadState {
        case loading
        /// EPUB, through Readium.
        case ready(Publication, initialLocation: Locator?)
        /// CBR, CBZ and comic PDFs, through Koios's own page pager.
        case comic(ComicPageSource, initialIndex: Int)
        /// Book PDFs, through PDFKit, so their text can be highlighted.
        case pdfBook(PDFKit.PDFDocument, initialIndex: Int)
        case failed(symbol: String, message: String)
    }

    private var theme: AppTheme { AppTheme(rawValue: themeRaw) ?? .warm }
    private var comicLayout: ComicLayout { ComicLayout(rawValue: layoutRawBinding.wrappedValue) ?? .paged }
    private var layoutRawBinding: Binding<String> { pdfIsBook == true ? $bookPDFLayoutRaw : $comicLayoutRaw }
    private var readingSettings: ReadingSettings { ReadingSettings(json: readingSettingsJSON) }
    private var isPDF: Bool { book?.format == .pdf }
    /// Comics (CBR, CBZ) always show one page; only PDFs have the choice.
    private var pageColumns: ReaderColumns {
        isPDF ? ReaderColumns(rawValue: pdfColumnsRaw) ?? .one : .one
    }
    private var book: Book? { library.book(withID: bookID) }

    /// Edits from the "Aa" panel go straight back into AppStorage, so they are
    /// remembered for every book and the open book updates live.
    private var readingSettingsBinding: Binding<ReadingSettings> {
        Binding(
            get: { ReadingSettings(json: readingSettingsJSON) },
            set: { readingSettingsJSON = $0.json }
        )
    }

    /// The page pager is showing (CBR, CBZ, comic PDFs).
    private var isComic: Bool {
        if case .comic = state { return true }
        return false
    }

    /// A book PDF is showing (PDFKit reader).
    private var isPDFBook: Bool {
        if case .pdfBook = state { return true }
        return false
    }

    /// Books counted in pages, with the page slider: comics and all PDFs.
    private var isPaged: Bool { isComic || isPDFBook }

    /// Comics, comic PDFs included, read on black: the frame around a page
    /// reads as a frame, not as empty space, and the status bar and controls
    /// switch to dark to match. Book PDFs read on the theme's page colour.
    private var readsOnBlack: Bool { isComic && pdfIsBook != true }

    private var marks: [Mark] { library.marks.marks(for: bookID) }

    private var epubPublication: Publication? {
        if case let .ready(publication, _) = state { return publication }
        return nil
    }

    var body: some View {
        ZStack {
            (readsOnBlack ? SwiftUI.Color.black : theme.background).ignoresSafeArea()

            switch state {
            case .loading:
                ProgressView().tint(theme.foreground)
            case let .ready(publication, initialLocation):
                ReaderContainer(
                    publication: publication,
                    initialLocation: initialLocation,
                    theme: theme,
                    settings: readingSettings,
                    handle: epubHandle,
                    marks: marks,
                    onLocationChange: { save($0, in: publication) },
                    onCenterTap: toggleChrome,
                    onHighlight: addHighlight,
                    onMarkTap: { editingMark = MarkEditTarget(id: $0) }
                )
                .ignoresSafeArea()
            case let .comic(source, initialIndex):
                ComicReaderContainer(
                    source: source,
                    initialIndex: initialIndex,
                    layout: comicLayout,
                    columns: pageColumns,
                    frameColor: readsOnBlack ? .black : UIColor(theme.background),
                    handle: comicHandle,
                    onPageChange: { saveComicPage($0, of: source.pageCount) },
                    onCenterTap: toggleChrome
                )
                .ignoresSafeArea()
            case let .pdfBook(document, initialIndex):
                PDFBookReaderContainer(
                    document: document,
                    initialIndex: initialIndex,
                    layout: comicLayout,
                    columns: pageColumns,
                    background: UIColor(theme.background),
                    handle: pdfBookHandle,
                    marks: marks,
                    onPageChange: { saveComicPage($0, of: document.pageCount) },
                    onCenterTap: toggleChrome,
                    onHighlight: addHighlights,
                    onMarkTap: { editingMark = MarkEditTarget(id: $0) }
                )
                .ignoresSafeArea()
            case let .failed(symbol, message):
                ReaderMessageView(symbol: symbol, message: message, theme: theme)
            }

            if showsChrome || isFailed {
                chrome
            }
        }
        .statusBarHidden(!showsChrome && !isFailed)
        .preferredColorScheme(readsOnBlack ? .dark : theme.colorScheme)
        .sheet(isPresented: $showsContents) {
            if let publication = epubPublication {
                listSheet(hasContents: true) {
                    TableOfContentsView(publication: publication) { link in
                        showsContents = false
                        epubHandle.go(to: link)
                    }
                }
            }
        }
        .sheet(isPresented: $showsTextSettings) {
            ReadingSettingsView(settings: readingSettingsBinding, themeRaw: $themeRaw)
                // Half height first, with the book still usable behind it, so
                // each change can be judged on the real page.
                .presentationDetents([.medium, .large])
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
                .preferredColorScheme(theme.colorScheme)
        }
        .sheet(isPresented: $showsPDFContents) {
            // Comics without an outline get the marks alone.
            listSheet(hasContents: pdfIsBook == true || !pdfOutline.isEmpty) {
                PDFContentsView(entries: pdfOutline) { pageIndex in
                    showsPDFContents = false
                    goToPage(pageIndex)
                }
            }
        }
        .sheet(isPresented: $showsPDFSearch) {
            if let book {
                PDFSearchView(url: library.fileURL(for: book), query: $pdfSearchQuery) { pageIndex in
                    showsPDFSearch = false
                    goToPage(pageIndex)
                }
            }
        }
        .sheet(item: $editingMark) { target in
            MarkEditSheet(bookID: bookID, markID: target.id, focusesNote: target.focusesNote)
        }
        .alert("Finished this book?", isPresented: $showsFinishPrompt) {
            Button("Mark as Read") {
                library.setStatus(.read, for: bookID)
                dismiss()
            }
            // For WIPs: caught up, not finished. Stops this prompt until a
            // newer file is imported.
            Button("Awaiting Updates") {
                library.setStatus(.awaitingUpdates, for: bookID)
                dismiss()
            }
            Button("Not Yet", role: .cancel) { dismiss() }
        } message: {
            if let title = book?.title {
                Text("Mark \u{201C}\(title)\u{201D} as Read, or as Awaiting Updates if it isn\u{2019}t finished yet?")
            }
        }
        .task { await load() }
        .onDisappear {
            switch state {
            case let .ready(publication, _):
                publication.close()
            case let .comic(source, _):
                Task { await source.close() }
            default:
                break
            }
        }
    }

    private var isFailed: Bool {
        if case .failed = state { return true }
        return false
    }

    private func toggleChrome() {
        withAnimation(.easeInOut(duration: 0.2)) { showsChrome.toggle() }
    }

    /// Leaving the book. Asks about marking it Read only when leaving from
    /// the final stretch (last 3 pages, or last 2 screens of an EPUB) of a
    /// book that isn't Read yet; otherwise just closes.
    private func close() {
        if let book, let latestProgress,
           ReadingStatusRules.shouldPromptFinish(status: book.status, progress: latestProgress) {
            showsFinishPrompt = true
        } else {
            dismiss()
        }
    }

    // MARK: Chrome

    private var chrome: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button { close() } label: {
                    Image(systemName: "xmark")
                        .font(.body.weight(.semibold))
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Close")

                Text(book?.title ?? "")
                    .font(.headline)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)

                trailingControls
            }
            .padding(.horizontal, 8)
            .background(.regularMaterial)

            Spacer()

            if isPaged, comicPageCount > 1 {
                comicPageSlider
            } else if !progressText.isEmpty, !isFailed {
                Text(progressText)
                    .font(.footnote.monospacedDigit())
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.bottom, 12)
            }
        }
        .transition(.opacity)
    }

    /// Drag to any page; the label follows the drag and the jump happens on
    /// release (a RAR page further in may need a moment to extract).
    private var comicPageSlider: some View {
        let shownPage = isScrubbing ? Int(sliderValue.rounded()) + 1 : comicIndex + 1
        return VStack(spacing: 4) {
            Text("Page \(shownPage) of \(comicPageCount)")
                .font(.footnote.monospacedDigit())
            Slider(value: $sliderValue, in: 0 ... Double(comicPageCount - 1), step: 1) { editing in
                isScrubbing = editing
                if !editing {
                    goToPage(Int(sliderValue.rounded()))
                }
            }
            .accessibilityLabel("Page")
            .accessibilityValue("Page \(shownPage) of \(comicPageCount)")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    /// Comics get the layout menu; PDFs also get their chapter list and
    /// search; EPUBs get the chapter list and the "Aa" panel (which also holds
    /// the theme). While loading or on an error, the theme menu stays reachable.
    @ViewBuilder
    private var trailingControls: some View {
        if isPaged {
            bookmarkButton
            // Contents (when the PDF lists chapters) and marks. A comic PDF
            // has no text to search, but some list their issues.
            Button { showsPDFContents = true } label: {
                Image(systemName: "list.bullet")
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel(pdfIsBook == true || !pdfOutline.isEmpty ? "Contents and Marks" : "Marks")
            if pdfIsBook == true {
                Button { showsPDFSearch = true } label: {
                    Image(systemName: "magnifyingglass")
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Search")
            }
            ComicLayoutMenu(layoutRaw: layoutRawBinding, columnsRaw: isPDF ? $pdfColumnsRaw : nil)
                .frame(width: 44, height: 44)
        } else if epubPublication != nil {
            bookmarkButton
            Button { showsContents = true } label: {
                Image(systemName: "list.bullet")
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Contents and Marks")

            Button { showsTextSettings = true } label: {
                Image(systemName: "textformat.size")
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Reading settings")
        } else {
            ThemeMenu(themeRaw: $themeRaw)
                .frame(width: 44, height: 44)
        }
    }

    // MARK: Loading and saving

    private func load() async {
        guard let book else {
            state = .failed(symbol: "questionmark.folder", message: "This book is no longer in the library.")
            return
        }
        let url = library.fileURL(for: book)

        // The library never routes audiobooks here.
        if book.format.isAudio {
            state = .failed(symbol: "headphones", message: "Audiobooks aren\u{2019}t in this version of Koios.")
            return
        }

        // CBR, CBZ and PDF: Koios's page pager. A CBZ position saved by the old
        // Readium path already has `page`, so it restores to the same page.
        if book.format.opensInPager {
            await loadComic(book, at: url)
            return
        }

        // Second line of defense: files imported before the DRM check existed,
        // or anything that slipped past it.
        if book.format == .epub, (try? DRMDetector.isProtected(epubAt: url)) == true {
            state = .failed(symbol: "lock.fill", message: "This file is DRM-protected and can't be opened.")
            return
        }

        do {
            // Book pages must not reach the web, so the blocking list has to
            // exist before the first chapter loads (`PageNetworkBlock`).
            try await PageNetworkBlock.prepare()
            let publication = try await ReadiumService.shared.open(url)
            // Readium's navigator stops the app on a book with nothing to show.
            guard !publication.readingOrder.isEmpty else {
                state = .failed(symbol: "exclamationmark.triangle", message: "This book has no chapters to show.")
                return
            }
            let initialLocation = book.position?.locatorJSON.flatMap { try? Locator(jsonString: $0) }
            // Before the reader appears, so the first location change can
            // already be turned into screens.
            epubPositionCount = (try? await publication.positions().get())?.count ?? 0
            epubChapters = EPUBMarks.chapterTitles(from: (try? await publication.tableOfContents().get()) ?? [])
            library.markOpened(bookID)
            updateProgressText(book.position)
            state = .ready(publication, initialLocation: initialLocation)
        } catch {
            state = .failed(symbol: "exclamationmark.triangle", message: error.localizedDescription)
        }
    }

    private func loadComic(_ book: Book, at url: URL) async {
        do {
            if book.format == .pdf {
                // The saved answer (the reader's own, for an unsure PDF) wins;
                // otherwise the pages are checked.
                let saved = book.pdfKind
                let (isBook, outline) = await Task.detached(priority: .userInitiated) {
                    let isBook = switch saved {
                    case .book: true
                    case .comic: false
                    case .unsure, nil: PDFNavigation.isTextPDF(url)
                    }
                    return (isBook, PDFNavigation.outline(of: url))
                }.value
                pdfIsBook = isBook
                pdfOutline = outline
                if isBook {
                    guard let document = PDFKit.PDFDocument(url: url), document.pageCount > 0 else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    let savedPage = book.position?.page ?? 1
                    let initialIndex = min(max(savedPage - 1, 0), document.pageCount - 1)
                    library.markOpened(bookID)
                    saveComicPage(initialIndex, of: document.pageCount)
                    state = .pdfBook(document, initialIndex: initialIndex)
                    return
                }
            }
            let source = try await ComicPageSource.open(archiveURL: url, bookID: book.id)
            let savedPage = book.position?.page ?? 1
            let initialIndex = min(max(savedPage - 1, 0), source.pageCount - 1)
            library.markOpened(bookID)
            saveComicPage(initialIndex, of: source.pageCount)
            state = .comic(source, initialIndex: initialIndex)
        } catch {
            state = .failed(
                symbol: "exclamationmark.triangle",
                message: "This \(book.format == .pdf ? "PDF" : "comic") couldn't be opened (\(error.localizedDescription))."
            )
        }
    }

    /// EPUB position: the full Readium locator plus overall progress.
    private func save(_ locator: Locator, in publication: Publication) {
        // In Readium 3, jsonString is a throwing method, not a property.
        guard let json = try? locator.jsonString() else { return }
        let position = ReadingPosition(
            locatorJSON: json,
            progression: locator.locations.totalProgression,
            page: nil,
            pageCount: nil,
            updatedAt: Date()
        )
        library.savePosition(position, for: bookID)
        updateProgressText(position)
        currentLocator = locator

        if let screen = locator.locations.position, epubPositionCount > 0 {
            record(ReadingProgress(unit: .screen, current: screen, total: epubPositionCount))
        }
    }

    /// Comic position: the 1-based page number is the source of truth.
    private func saveComicPage(_ index: Int, of pageCount: Int) {
        comicIndex = index
        comicPageCount = pageCount
        if !isScrubbing { sliderValue = Double(index) }
        let position = ReadingPosition(
            locatorJSON: nil,
            progression: pageCount > 0 ? Double(index + 1) / Double(pageCount) : nil,
            page: index + 1,
            pageCount: pageCount,
            updatedAt: Date()
        )
        library.savePosition(position, for: bookID)
        updateProgressText(position)
        record(ReadingProgress(unit: .page, current: index + 1, total: pageCount))
    }

    /// Feeds the status rules: may move the book to Reading, and remembers
    /// where the reader is for the finish prompt.
    private func record(_ progress: ReadingProgress) {
        latestProgress = progress
        library.recordProgress(progress, for: bookID)
    }

    private func updateProgressText(_ position: ReadingPosition?) {
        guard let position else { return }
        if let page = position.page, let count = position.pageCount {
            progressText = "Page \(page) of \(count)"
        } else if let progression = position.progression {
            progressText = "\(Int((progression * 100).rounded()))%"
        }
    }
}

// MARK: - Marks

extension ReaderView {
    /// The Contents | Marks sheet, with how to make marks in this kind of book.
    private func listSheet<Contents: View>(hasContents: Bool, @ViewBuilder contents: @escaping () -> Contents) -> some View {
        ContentsAndMarksSheet(
            bookID: bookID,
            bookTitle: book?.title ?? "Book",
            hasContents: hasContents,
            emptyHint: isComic
                ? "Tap the bookmark button to bookmark a page."
                : "Select text and choose Highlight or Note\u{2026}, or tap the bookmark button to bookmark a page.",
            contents: contents,
            onSelectMark: { mark in
                showsContents = false
                showsPDFContents = false
                go(to: mark)
            },
            onEditMark: { mark in
                showsContents = false
                showsPDFContents = false
                // After the list closes: one sheet at a time.
                Task {
                    try? await Task.sleep(for: .milliseconds(450))
                    editingMark = MarkEditTarget(id: mark.id)
                }
            }
        )
    }

    private func go(to mark: Mark) {
        switch state {
        case .ready:
            if let locator = EPUBMarks.locator(of: mark) { epubHandle.go(to: locator) }
        case .pdfBook:
            pdfBookHandle.go(to: mark)
        case .comic:
            if let page = mark.page { comicHandle.go(to: page - 1) }
        default:
            break
        }
    }

    /// Page jumps from the slider, Contents and Search.
    private func goToPage(_ index: Int) {
        if isPDFBook { pdfBookHandle.go(to: index) } else { comicHandle.go(to: index) }
    }

    private func addHighlight(_ selection: Locator, withNote: Bool) {
        guard let mark = EPUBMarks.highlight(from: selection, color: HighlightColor.lastUsed, chapters: epubChapters) else { return }
        library.marks.add(mark, to: bookID)
        if withNote { editingMark = MarkEditTarget(id: mark.id, focusesNote: true) }
    }

    private func addHighlights(_ new: [Mark], withNote: Bool) {
        for mark in new { library.marks.add(mark, to: bookID) }
        if withNote, let first = new.first { editingMark = MarkEditTarget(id: first.id, focusesNote: true) }
    }

    /// The bookmark on the page on screen, if there is one.
    private var bookmarkHere: Mark? {
        if isPaged {
            return marks.first { $0.kind == .bookmark && $0.page == comicIndex + 1 }
        }
        guard let currentLocator else { return nil }
        return EPUBMarks.bookmark(in: marks, at: currentLocator)
    }

    /// Filled when this page has a bookmark; a tap adds or removes it.
    private var bookmarkButton: some View {
        let existing = bookmarkHere
        return Button {
            if let existing {
                library.marks.delete(existing.id, in: bookID)
            } else if let mark = newBookmark() {
                library.marks.add(mark, to: bookID)
            }
        } label: {
            Image(systemName: existing == nil ? "bookmark" : "bookmark.fill")
                .frame(width: 44, height: 44)
        }
        .accessibilityLabel(existing == nil ? "Bookmark This Page" : "Remove Bookmark")
    }

    private func newBookmark() -> Mark? {
        switch state {
        case .ready:
            return currentLocator.flatMap { EPUBMarks.bookmark(at: $0, chapters: epubChapters) }
        case let .pdfBook(document, _):
            let page = document.page(at: comicIndex)
            return Mark.bookmark(
                page: comicIndex + 1,
                progression: comicPageCount > 0 ? Double(comicIndex) / Double(comicPageCount) : nil,
                text: page?.string.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120)) },
                chapter: page.flatMap { PDFBookReaderViewController.chapterTitle(for: $0, in: document) }
            )
        case .comic:
            return Mark.bookmark(
                page: comicIndex + 1,
                progression: comicPageCount > 0 ? Double(comicIndex) / Double(comicPageCount) : nil,
                chapter: nil
            )
        default:
            return nil
        }
    }
}

struct ReaderMessageView: View {
    let symbol: String
    let message: String
    let theme: AppTheme

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: symbol)
                .font(.system(size: 44))
            Text(message)
                .font(.body)
                .multilineTextAlignment(.center)
        }
        .foregroundStyle(theme.foreground)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.background)
    }
}
