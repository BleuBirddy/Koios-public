import PDFKit
import SwiftUI
import UIKit

/// The reader for book PDFs (text, not page pictures), built on PDFKit's own
/// `PDFView` so their text can be selected and highlighted.
///
/// Why book PDFs left the page pager: the pager shows each page as a
/// picture, which has no text to select. Comic PDFs stay in the pager: they
/// are pictures anyway, and the pager's black frame and spreads suit them.
///
/// Highlights are drawn as PDFKit highlight annotations added to the open
/// document in memory only. The file is never written back: changing it
/// would change the book's fingerprint (duplicate checks, sync) and put
/// Koios's marks inside a file people may open elsewhere. The marks live in
/// `MarkStore` like every other book's.
final class PDFBookReaderViewController: UIViewController, UIGestureRecognizerDelegate {
    var onPageChange: ((Int) -> Void)?
    var onCenterTap: (() -> Void)?
    /// Text was selected and Highlight (`withNote` false) or Note… chosen:
    /// one highlight per page the selection covers.
    var onHighlight: (([Mark], _ withNote: Bool) -> Void)?
    var onMarkTap: ((UUID) -> Void)?

    let document: PDFDocument
    private let pdfView = MarkingPDFView()
    private var layout: ComicLayout
    private var columns: ReaderColumns
    private let initialIndex: Int
    private var didShowInitialPage = false
    private(set) var currentIndex: Int
    private var appliedMarks: [Mark] = []
    /// Annotations Koios added, by page, so they can be taken off again.
    private var drawn: [(page: PDFPage, annotation: PDFAnnotation)] = []

    /// Coming back from the background: same reason as the other readers
    /// (iOS lays the app out at other sizes for the app switcher).
    private var indexBeforeBackground: Int?

    /// Annotation `userName`s start with this, so Koios's own highlights
    /// can be told apart from annotations that came in the file.
    private static let annotationPrefix = "koios-mark:"

    init(document: PDFDocument, initialIndex: Int, layout: ComicLayout, columns: ReaderColumns, background: UIColor) {
        self.document = document
        self.layout = layout
        self.columns = columns
        self.initialIndex = min(max(initialIndex, 0), max(document.pageCount - 1, 0))
        currentIndex = self.initialIndex
        super.init(nibName: nil, bundle: nil)
        pdfView.backgroundColor = background
        NotificationCenter.default.addObserver(
            self, selector: #selector(didEnterBackground),
            name: UIApplication.didEnterBackgroundNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(didBecomeActive),
            name: UIApplication.didBecomeActiveNotification, object: nil
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = pdfView.backgroundColor
        view.addSubviewInsideHorizontalSafeArea(pdfView)
        pdfView.document = document
        pdfView.onHighlight = { [weak self] withNote in self?.takeSelection(withNote: withNote) }
        configureLayout()

        NotificationCenter.default.addObserver(
            self, selector: #selector(pageChanged), name: .PDFViewPageChanged, object: pdfView
        )

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.delegate = self
        // PDFView's own double tap zooms; a single tap waits for it to fail
        // only through timing in `handleTap`, so turning pages stays quick.
        tap.cancelsTouchesInView = false
        pdfView.addGestureRecognizer(tap)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if layout == .pagedWidth { fitWidth() }
        if !didShowInitialPage, view.bounds.width > 0, let page = document.page(at: initialIndex) {
            didShowInitialPage = true
            pdfView.go(to: page)
        }
    }

    // MARK: Layout

    func apply(_ newLayout: ComicLayout, columns newColumns: ReaderColumns) {
        guard newLayout != layout || newColumns != columns else { return }
        layout = newLayout
        columns = newColumns
        let page = document.page(at: currentIndex)
        configureLayout()
        if let page { pdfView.go(to: page) }
    }

    /// The same three choices as the pager:
    /// - Fit Page: whole pages, swiped sideways (one or two at a time).
    /// - Fit Width: pages swiped sideways, each filling the width; scroll
    ///   down within a page.
    /// - Vertical Scroll: one long strip, scrolled down.
    private func configureLayout() {
        switch layout {
        case .paged, .pagedWidth:
            pdfView.displayMode = columns == .two ? .twoUp : .singlePage
            pdfView.displayDirection = .horizontal
            pdfView.displaysAsBook = columns == .two
            pdfView.usePageViewController(true, withViewOptions: nil)
            pdfView.autoScales = true
            if layout == .pagedWidth { fitWidth() }
        case .scroll:
            pdfView.usePageViewController(false, withViewOptions: nil)
            pdfView.displayMode = .singlePageContinuous
            pdfView.displayDirection = .vertical
            pdfView.displaysAsBook = false
            pdfView.autoScales = true
        }
    }

    /// Scales the page to the view's width; the page then scrolls down.
    private func fitWidth() {
        guard let page = pdfView.currentPage ?? document.page(at: currentIndex) else { return }
        let pageWidth = page.bounds(for: pdfView.displayBox).width * (columns == .two ? 2 : 1)
        // The PDF view's own width: it's narrower than the screen when a
        // side of the screen is kept clear (see addSubviewInsideHorizontalSafeArea).
        let width = pdfView.bounds.width
        guard pageWidth > 0, width > 0 else { return }
        pdfView.autoScales = false
        pdfView.scaleFactor = width / pageWidth
    }

    // MARK: Pages

    func go(to index: Int) {
        guard let page = document.page(at: min(max(index, 0), document.pageCount - 1)) else { return }
        pdfView.go(to: page)
    }

    /// Goes to a highlight: its page, scrolled to its first line.
    func go(to mark: Mark) {
        guard let index = mark.page.map({ $0 - 1 }), let page = document.page(at: index) else { return }
        if let first = mark.rects?.first {
            pdfView.go(to: first.cgRect, on: page)
        } else {
            pdfView.go(to: page)
        }
    }

    @objc private func pageChanged() {
        guard let page = pdfView.currentPage else { return }
        let index = document.index(for: page)
        guard index != NSNotFound else { return }
        // A page change from the app-switcher layouts isn't a real one.
        if indexBeforeBackground != nil, UIApplication.shared.applicationState == .background { return }
        currentIndex = index
        onPageChange?(index)
        if layout == .pagedWidth { fitWidth() }
    }

    @objc private func didEnterBackground() {
        if indexBeforeBackground == nil { indexBeforeBackground = currentIndex }
    }

    @objc private func didBecomeActive() {
        guard let saved = indexBeforeBackground else { return }
        indexBeforeBackground = nil
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self else { return }
            if let page = self.pdfView.currentPage, self.document.index(for: page) != saved { self.go(to: saved) }
        }
    }

    // MARK: Taps

    /// A tap on a highlight opens it; otherwise the outer 30% on each side
    /// turns the page (paged layouts) and the middle shows or hides the
    /// reader's controls, the same as the other readers.
    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: pdfView)
        if let id = mark(at: point) {
            onMarkTap?(id)
            return
        }
        // A tap that ended a text selection just clears it.
        if pdfView.currentSelection != nil {
            pdfView.clearSelection()
            return
        }
        let width = pdfView.bounds.width
        if layout != .scroll, point.x < width * 0.3 {
            pdfView.goToPreviousPage(nil)
        } else if layout != .scroll, point.x > width * 0.7 {
            pdfView.goToNextPage(nil)
        } else {
            onCenterTap?()
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }

    private func mark(at point: CGPoint) -> UUID? {
        guard let page = pdfView.page(for: point, nearest: false) else { return nil }
        let pagePoint = pdfView.convert(point, to: page)
        let index = document.index(for: page) + 1
        for mark in appliedMarks where mark.page == index {
            if mark.rects?.contains(where: { $0.cgRect.insetBy(dx: -2, dy: -2).contains(pagePoint) }) == true {
                return mark.id
            }
        }
        return nil
    }

    // MARK: Highlights

    private func takeSelection(withNote: Bool) {
        guard let selection = pdfView.currentSelection else { return }
        let marks = Self.highlights(from: selection, in: document, color: HighlightColor.lastUsed)
        pdfView.clearSelection()
        guard !marks.isEmpty else { return }
        onHighlight?(marks, withNote)
    }

    /// One highlight per page the selection touches, each with the
    /// rectangle of every line on that page.
    static func highlights(from selection: PDFSelection, in document: PDFDocument, color: HighlightColor, now: Date = Date()) -> [Mark] {
        let lines = selection.selectionsByLine()
        var result: [Mark] = []
        for page in selection.pages {
            let index = document.index(for: page)
            guard index != NSNotFound else { continue }
            var rects: [MarkRect] = []
            var words: [String] = []
            for line in lines where line.pages.contains(page) {
                let bounds = line.bounds(for: page)
                guard bounds.width > 0, bounds.height > 0 else { continue }
                rects.append(MarkRect(bounds))
                if let text = line.string { words.append(text) }
            }
            guard !rects.isEmpty else { continue }
            // On one page the selection's own text is the most faithful (PDFKit
            // can group a column of words as one "line" and give only its
            // first word). Across pages, each page keeps its own lines' text.
            let pageText = selection.pages.count == 1 ? (selection.string ?? "") : words.joined(separator: " ")
            let text = pageText.trimmingCharacters(in: .whitespacesAndNewlines)
            result.append(.highlight(
                page: index + 1,
                rects: rects,
                progression: document.pageCount > 0 ? Double(index) / Double(document.pageCount) : nil,
                text: text.isEmpty ? nil : String(text.prefix(MarkLimits.maxTextLength)),
                chapter: chapterTitle(for: page, in: document),
                color: color,
                now: now
            ))
        }
        return result
    }

    /// The outline entry the page falls under, if the PDF has an outline.
    static func chapterTitle(for page: PDFPage, in document: PDFDocument) -> String? {
        guard let root = document.outlineRoot else { return nil }
        let index = document.index(for: page)
        var best: (index: Int, title: String)?
        func walk(_ node: PDFOutline) {
            for i in 0 ..< node.numberOfChildren {
                guard let child = node.child(at: i) else { continue }
                if let target = child.destination?.page, let title = child.label {
                    let start = document.index(for: target)
                    if start != NSNotFound, start <= index, start >= (best?.index ?? -1) { best = (start, title) }
                }
                walk(child)
            }
        }
        walk(root)
        return best?.title
    }

    /// Puts the book's highlights on the pages, replacing the ones drawn
    /// before. Called whenever the marks change.
    func apply(marks: [Mark]) {
        let highlights = marks.filter { $0.kind == .highlight && !$0.isDeleted && $0.page != nil }
        guard highlights != appliedMarks else { return }
        appliedMarks = highlights
        for item in drawn { item.page.removeAnnotation(item.annotation) }
        drawn = []
        for mark in highlights {
            guard let page = mark.page.flatMap({ document.page(at: $0 - 1) }), let rects = mark.rects, !rects.isEmpty else { continue }
            for rect in rects {
                // One annotation per line: a single annotation over all the
                // lines would also cover the margins between them.
                let annotation = PDFAnnotation(bounds: rect.cgRect, forType: .highlight, withProperties: nil)
                annotation.color = (mark.color ?? .yellow).uiColor.withAlphaComponent(0.4)
                annotation.userName = Self.annotationPrefix + mark.id.uuidString
                annotation.isReadOnly = true
                page.addAnnotation(annotation)
                drawn.append((page, annotation))
            }
        }
    }
}

/// `PDFView` with Highlight and Note… in the menu over selected text.
final class MarkingPDFView: PDFView {
    var onHighlight: ((Bool) -> Void)?

    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard currentSelection?.string?.isEmpty == false else { return }
        let marks = UIMenu(options: .displayInline, children: [
            UIAction(title: "Highlight") { [weak self] _ in self?.onHighlight?(false) },
            UIAction(title: "Note\u{2026}") { [weak self] _ in self?.onHighlight?(true) },
        ])
        builder.insertChild(marks, atStartOfMenu: .standardEdit)
    }
}

@MainActor
final class PDFBookReaderHandle {
    weak var reader: PDFBookReaderViewController?

    func go(to index: Int) { reader?.go(to: index) }
    func go(to mark: Mark) { reader?.go(to: mark) }
}

struct PDFBookReaderContainer: UIViewControllerRepresentable {
    let document: PDFDocument
    let initialIndex: Int
    let layout: ComicLayout
    let columns: ReaderColumns
    let background: UIColor
    let handle: PDFBookReaderHandle
    let marks: [Mark]
    let onPageChange: (Int) -> Void
    let onCenterTap: () -> Void
    let onHighlight: ([Mark], Bool) -> Void
    let onMarkTap: (UUID) -> Void

    func makeUIViewController(context: Context) -> PDFBookReaderViewController {
        let reader = PDFBookReaderViewController(
            document: document, initialIndex: initialIndex, layout: layout, columns: columns, background: background
        )
        update(reader)
        return reader
    }

    func updateUIViewController(_ reader: PDFBookReaderViewController, context: Context) {
        update(reader)
        reader.apply(layout, columns: columns)
    }

    private func update(_ reader: PDFBookReaderViewController) {
        reader.onPageChange = onPageChange
        reader.onCenterTap = onCenterTap
        reader.onHighlight = onHighlight
        reader.onMarkTap = onMarkTap
        reader.apply(marks: marks)
        handle.reader = reader
    }
}
