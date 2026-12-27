import SwiftUI
import UIKit

// MARK: - Image loading (shared by both layouts)

/// Decodes pages and keeps a small memory-capped cache (a full-size page is
/// ~24 MB decoded). Both layouts load through this, so switching layout keeps
/// what's already decoded.
@MainActor
final class ComicImageLoader {
    let source: ComicPageSource
    var pageCount: Int { source.pageCount }

    /// Long side the decoder targets, set by the host from the screen size.
    var maxPixelSize = 4096

    /// What shows around and between pages: black for comics, the theme's
    /// page colour for book PDFs. Every layout reads it from here.
    var frameColor: UIColor = .black

    /// Height ÷ width of pages decoded so far. The scroll layout sizes rows
    /// with these and falls back to `estimatedAspect` for pages not seen yet.
    private(set) var aspects: [Int: CGFloat] = [:]
    private(set) var estimatedAspect: CGFloat = 1.5

    private let cache = NSCache<NSNumber, UIImage>()
    private var loading: [Int: Task<UIImage, Error>] = [:]
    private var memoryObserver: NSObjectProtocol?

    init(source: ComicPageSource) {
        self.source = source
        // About 6 full-size pages.
        cache.totalCostLimit = 150 * 1024 * 1024
        memoryObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.cache.removeAllObjects() }
        }
    }

    deinit {
        if let memoryObserver { NotificationCenter.default.removeObserver(memoryObserver) }
    }

    func cachedImage(at index: Int) -> UIImage? {
        cache.object(forKey: index as NSNumber)
    }

    func image(at index: Int) async throws -> UIImage {
        if let cached = cachedImage(at: index) { return cached }
        if let pending = loading[index] { return try await pending.value }

        let source = source
        let maxPixelSize = maxPixelSize
        let task = Task<UIImage, Error> {
            let data = try await source.page(index)
            let decoded = await Task.detached(priority: .userInitiated) {
                ComicPageSource.decode(data, maxPixelSize: maxPixelSize)
            }.value
            guard let decoded else { throw ComicArchiveError.pageMissing(index) }
            return UIImage(cgImage: decoded)
        }
        loading[index] = task
        defer { loading[index] = nil }

        let image = try await task.value
        if image.size.width > 0 {
            let aspect = image.size.height / image.size.width
            if aspects.isEmpty { estimatedAspect = aspect }
            aspects[index] = aspect
        }
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        cache.setObject(image, forKey: index as NSNumber, cost: cost)
        return image
    }

    func preload(around index: Int) {
        for neighbour in [index + 1, index - 1, index + 2] where (0 ..< pageCount).contains(neighbour) {
            Task { _ = try? await image(at: neighbour) }
        }
    }
}

// MARK: - Host

/// Hosts the chosen comic layout and swaps it in place, keeping the current page.
final class ComicReaderViewController: UIViewController {
    var onPageChange: ((Int) -> Void)?
    var onCenterTap: (() -> Void)?

    private let loader: ComicImageLoader
    private var layout: ComicLayout
    /// One page or two side by side, for the paged layouts. Vertical Scroll
    /// ignores it: a strip has no pages to pair.
    private var columns: ReaderColumns
    private(set) var currentIndex: Int
    private var child: UIViewController?

    // MARK: Coming back from the background
    //
    // Same problem as the EPUB reader (see `ReaderViewController`): while
    // Koios is in the background, iOS can lay it out at other sizes for the
    // app-switcher pictures. The page pager and the zoomable pages re-lay out
    // with it, and can be left part-way between pages or off-centre when
    // Koios comes back. So the page is remembered on the way out, and if the
    // reader was resized while away, it's rebuilt at that page on return.
    // When nothing was resized it's left alone, so a zoomed-in page stays
    // zoomed after a quick look at a message.

    /// The page on screen when Koios went to the background; nil while in front.
    private var indexBeforeBackground: Int?
    private var sizeBeforeBackground: CGSize = .zero
    private var resizedInBackground = false
    private var restoreTask: Task<Void, Never>?
    /// Lets iOS finish laying the app back out at full size before rebuilding.
    private static let restoreDelay: Duration = .milliseconds(300)

    init(source: ComicPageSource, initialIndex: Int, layout: ComicLayout, columns: ReaderColumns = .one, frameColor: UIColor = .black) {
        loader = ComicImageLoader(source: source)
        loader.frameColor = frameColor
        currentIndex = min(max(initialIndex, 0), source.pageCount - 1)
        self.layout = layout
        self.columns = columns
        super.init(nibName: nil, bundle: nil)

        // Background, not "resign active": Control Center and notifications
        // also resign active but never resize the app.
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

    deinit {
        restoreTask?.cancel()
    }

    @objc private func didEnterBackground() {
        restoreTask?.cancel()
        // Keep the first saved page if iOS sends this twice.
        guard indexBeforeBackground == nil else { return }
        indexBeforeBackground = currentIndex
        sizeBeforeBackground = view.bounds.size
        resizedInBackground = false
    }

    @objc private func didBecomeActive() {
        guard indexBeforeBackground != nil else { return }
        restoreTask?.cancel()
        restoreTask = Task { [weak self] in
            try? await Task.sleep(for: Self.restoreDelay)
            guard !Task.isCancelled, let self, let saved = self.indexBeforeBackground else { return }
            if self.resizedInBackground {
                // A fresh pager or strip at the saved page: no leftover
                // half-turn or zoom offset from the background layouts.
                self.currentIndex = saved
                self.install()
            }
            self.indexBeforeBackground = nil
            self.resizedInBackground = false
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = loader.frameColor
        updatePixelSize()
        install()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updatePixelSize()
        if indexBeforeBackground != nil, view.bounds.size != sizeBeforeBackground {
            resizedInBackground = true
        }
    }

    func apply(_ newLayout: ComicLayout, columns newColumns: ReaderColumns) {
        guard newLayout != layout || newColumns != columns else { return }
        layout = newLayout
        columns = newColumns
        install()
    }

    /// Jumps straight to a page (0-based), from the page slider.
    func go(to index: Int) {
        let target = min(max(index, 0), loader.pageCount - 1)
        switch child {
        case let paged as PagedComicViewController:
            paged.go(to: target, animated: false)
        case let scroll as ScrollComicViewController:
            scroll.go(to: target)
        default:
            break
        }
    }

    /// Twice the screen's long side in pixels, so a 2× zoom stays sharp. Most
    /// comic pages are smaller than this and stay full size.
    private func updatePixelSize() {
        let screen = view.window?.windowScene?.screen.bounds.size ?? view.bounds.size
        let pixels = Int(max(screen.width, screen.height) * traitCollection.displayScale * 2)
        loader.maxPixelSize = max(2048, pixels)
    }

    private func install() {
        if let child {
            child.willMove(toParent: nil)
            child.view.removeFromSuperview()
            child.removeFromParent()
        }

        let pageChanged: (Int) -> Void = { [weak self] index in
            guard let self else { return }
            if self.indexBeforeBackground != nil {
                // Once iOS has resized the reader while away, page changes come
                // from those background layouts; saving one would move the
                // bookmark. Before that they're real: a page turn still
                // finishing as the reader leaves, so it becomes the saved page.
                guard !self.resizedInBackground else { return }
                self.indexBeforeBackground = index
            }
            self.currentIndex = index
            self.onPageChange?(index)
        }
        let centerTapped: () -> Void = { [weak self] in self?.onCenterTap?() }

        let next: UIViewController
        switch layout {
        case .paged, .pagedWidth:
            let paged = PagedComicViewController(
                loader: loader,
                initialIndex: currentIndex,
                fitsWidth: layout == .pagedWidth,
                columns: columns
            )
            paged.onPageChange = pageChanged
            paged.onCenterTap = centerTapped
            next = paged
        case .scroll:
            let scroll = ScrollComicViewController(loader: loader, initialIndex: currentIndex)
            scroll.onPageChange = pageChanged
            scroll.onCenterTap = centerTapped
            next = scroll
        }

        addChild(next)
        view.addSubviewInsideHorizontalSafeArea(next.view)
        next.didMove(toParent: self)
        child = next
    }
}

// MARK: - Paged layout

/// One page (or a two-page spread) on screen on a black frame. Swipe or tap
/// the left/right edge to turn pages, tap the center for the reader controls,
/// double-tap or pinch to zoom, arrow keys on iPad. With `fitsWidth`, each
/// page opens filling the screen's width, top first.
///
/// `currentIndex` is always a page, never a spread. A turn reports the last
/// page of the new spread, so reaching the last spread counts as reaching the
/// end of the book.
final class PagedComicViewController: UIViewController {
    var onPageChange: ((Int) -> Void)?
    var onCenterTap: (() -> Void)?

    private let loader: ComicImageLoader
    private let fitsWidth: Bool
    private let columns: ReaderColumns
    private var currentIndex: Int
    /// How pages are grouped right now. Auto regroups when the screen turns.
    private var spreads: PageSpreads
    private let pager = UIPageViewController(
        transitionStyle: .scroll,
        navigationOrientation: .horizontal,
        options: [.interPageSpacing: 12]
    )

    init(loader: ComicImageLoader, initialIndex: Int, fitsWidth: Bool, columns: ReaderColumns = .one) {
        self.loader = loader
        self.fitsWidth = fitsWidth
        self.columns = columns
        currentIndex = initialIndex
        // Auto's real answer needs the view's size; viewDidLayoutSubviews fixes it.
        spreads = PageSpreads(pageCount: loader.pageCount, isOn: columns == .two)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = loader.frameColor

        addChild(pager)
        pager.view.frame = view.bounds
        pager.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        pager.view.backgroundColor = loader.frameColor
        view.addSubview(pager.view)
        pager.didMove(toParent: self)
        pager.dataSource = self
        pager.delegate = self
        pager.setViewControllers([makePage(spread: currentSpread)], direction: .forward, animated: false)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap(_:)))
        singleTap.require(toFail: doubleTap)
        view.addGestureRecognizer(doubleTap)
        view.addGestureRecognizer(singleTap)

        loader.preload(around: currentIndex)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        regroupIfNeeded()
    }

    /// Auto shows two pages when the screen is wider than tall (an iPad on its
    /// side), like the EPUB reader.
    private var wantsSpreads: Bool {
        switch columns {
        case .one: return false
        case .two: return true
        case .auto: return view.bounds.width > view.bounds.height
        }
    }

    private var currentSpread: Int { spreads.spread(containing: currentIndex) }

    /// Rebuilds the page on screen when the grouping changes (rotation with Auto).
    private func regroupIfNeeded() {
        guard view.bounds.width > 0, wantsSpreads != spreads.isOn else { return }
        spreads = PageSpreads(pageCount: loader.pageCount, isOn: wantsSpreads)
        pager.setViewControllers([makePage(spread: currentSpread)], direction: .forward, animated: false)
    }

    override var canBecomeFirstResponder: Bool { true }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
    }

    override var keyCommands: [UIKeyCommand]? {
        [
            UIKeyCommand(input: UIKeyCommand.inputLeftArrow, modifierFlags: [], action: #selector(previousPage)),
            UIKeyCommand(input: UIKeyCommand.inputRightArrow, modifierFlags: [], action: #selector(nextPage)),
        ]
    }

    @objc private func previousPage() { turn(by: -1) }
    @objc private func nextPage() { turn(by: 1) }

    /// One page (or spread) back or forward, animated: edge taps and arrow keys.
    private func turn(by delta: Int) {
        let target = currentSpread + delta
        guard (0 ..< spreads.count).contains(target) else { return }
        pager.setViewControllers([makePage(spread: target)], direction: delta > 0 ? .forward : .reverse, animated: true)
        pageDidChange(to: spreads.pages(of: target).last ?? currentIndex)
    }

    /// Jumps to page `index` (0-based), from the page slider. In two-page mode
    /// that's the spread holding it; the slider keeps the exact page.
    func go(to index: Int, animated: Bool = true) {
        guard (0 ..< loader.pageCount).contains(index), index != currentIndex else { return }
        let target = spreads.spread(containing: index)
        if target != currentSpread {
            let direction: UIPageViewController.NavigationDirection = target > currentSpread ? .forward : .reverse
            pager.setViewControllers([makePage(spread: target)], direction: direction, animated: animated)
        }
        pageDidChange(to: index)
    }

    fileprivate func pageDidChange(to index: Int) {
        currentIndex = index
        onPageChange?(index)
        loader.preload(around: index)
    }

    @objc private func handleSingleTap(_ gesture: UITapGestureRecognizer) {
        let x = gesture.location(in: view).x / max(view.bounds.width, 1)
        if x < 0.25 {
            turn(by: -1)
        } else if x > 0.75 {
            turn(by: 1)
        } else {
            onCenterTap?()
        }
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        guard let page = pager.viewControllers?.first as? ComicPageViewController else { return }
        page.toggleZoom(at: gesture.location(in: page.view))
    }

    fileprivate func makePage(spread: Int) -> ComicPageViewController {
        ComicPageViewController(pages: spreads.pages(of: spread), loader: loader, fitsWidth: fitsWidth)
    }
}

extension PagedComicViewController: UIPageViewControllerDataSource, UIPageViewControllerDelegate {
    func pageViewController(_ pageViewController: UIPageViewController, viewControllerBefore viewController: UIViewController) -> UIViewController? {
        guard let page = viewController as? ComicPageViewController else { return nil }
        let spread = spreads.spread(containing: page.index)
        return spread > 0 ? makePage(spread: spread - 1) : nil
    }

    func pageViewController(_ pageViewController: UIPageViewController, viewControllerAfter viewController: UIViewController) -> UIViewController? {
        guard let page = viewController as? ComicPageViewController else { return nil }
        let spread = spreads.spread(containing: page.index)
        return spread < spreads.count - 1 ? makePage(spread: spread + 1) : nil
    }

    func pageViewController(
        _ pageViewController: UIPageViewController,
        didFinishAnimating finished: Bool,
        previousViewControllers: [UIViewController],
        transitionCompleted completed: Bool
    ) {
        guard completed, let page = pageViewController.viewControllers?.first as? ComicPageViewController else { return }
        pageDidChange(to: page.pages.last ?? page.index)
    }
}

/// Which pages share the screen in two-page mode. Laid out like a printed
/// book: the cover (page 0) alone on the right-hand side of the first spread,
/// then 1–2, 3–4 and so on, so left and right pages land where the book's
/// designer put them. With spreads off, every page is its own "spread".
struct PageSpreads: Equatable {
    let pageCount: Int
    let isOn: Bool

    var count: Int {
        guard isOn, pageCount > 1 else { return pageCount }
        // The cover, then the other pages in pairs (rounded up).
        return 1 + pageCount / 2
    }

    func spread(containing page: Int) -> Int {
        guard isOn, page > 0 else { return max(page, 0) }
        return (page - 1) / 2 + 1
    }

    func pages(of spread: Int) -> [Int] {
        guard isOn, spread > 0 else { return [spread] }
        let first = spread * 2 - 1
        return [first, first + 1].filter { $0 < pageCount }
    }
}

/// One zoomable page, or two side by side (a spread). Used by the paged layout.
///
/// The pages sit in `contentView`, sized to fit the screen at zoom scale 1;
/// pinch and double-tap zoom the pair as one, like an open book.
/// `baseZoomScale` is where the page rests: 1 for Fit Page, or the scale that
/// fills the screen's width for Fit Width. Pinching out below it shows the
/// whole page.
final class ComicPageViewController: UIViewController, UIScrollViewDelegate {
    /// The pages shown, left to right: one, or two in a spread.
    let pages: [Int]
    /// The first page shown.
    var index: Int { pages[0] }
    private let loader: ComicImageLoader
    private let fitsWidth: Bool
    /// Point to zoom into once the page loads, as a fraction (0...1) of the page.
    private var pendingZoomPoint: CGPoint?

    private let scrollView = UIScrollView()
    private let contentView = UIView()
    private var imageViews: [UIImageView] = []
    private let spinner = UIActivityIndicatorView(style: .large)
    private let errorLabel = UILabel()
    private var loadTasks: [Task<Void, Never>] = []

    private var laidOutSize: CGSize = .zero
    private var baseZoomScale: CGFloat = 1

    init(pages: [Int], loader: ComicImageLoader, fitsWidth: Bool = false, zoomPoint: CGPoint? = nil) {
        precondition(!pages.isEmpty)
        self.pages = pages
        self.loader = loader
        self.fitsWidth = fitsWidth
        pendingZoomPoint = zoomPoint
        super.init(nibName: nil, bundle: nil)
    }

    convenience init(index: Int, loader: ComicImageLoader, fitsWidth: Bool = false, zoomPoint: CGPoint? = nil) {
        self.init(pages: [index], loader: loader, fitsWidth: fitsWidth, zoomPoint: zoomPoint)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = loader.frameColor

        scrollView.frame = view.bounds
        scrollView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scrollView.delegate = self
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 4
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        view.addSubview(scrollView)
        scrollView.addSubview(contentView)

        for page in pages {
            let imageView = UIImageView()
            imageView.contentMode = .scaleAspectFit
            imageView.isAccessibilityElement = true
            imageView.accessibilityLabel = "Page \(page + 1)"
            contentView.addSubview(imageView)
            imageViews.append(imageView)
        }

        spinner.color = .lightGray
        spinner.translatesAutoresizingMaskIntoConstraints = false
        errorLabel.translatesAutoresizingMaskIntoConstraints = false
        errorLabel.textColor = .lightGray
        errorLabel.numberOfLines = 0
        errorLabel.textAlignment = .center
        errorLabel.isHidden = true
        view.addSubview(spinner)
        view.addSubview(errorLabel)
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            errorLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            errorLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 32),
            errorLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -32),
        ])

        for (slot, page) in pages.enumerated() {
            if let cached = loader.cachedImage(at: page) {
                show(cached, in: slot)
                continue
            }
            spinner.startAnimating()
            loadTasks.append(Task { [weak self, loader] in
                do {
                    let image = try await loader.image(at: page)
                    self?.show(image, in: slot)
                } catch is CancellationError {
                    // Page scrolled away before it loaded.
                } catch {
                    self?.showError(error, page: page)
                }
            })
        }
    }

    deinit {
        loadTasks.forEach { $0.cancel() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let size = scrollView.bounds.size
        guard size.width > 0, size.height > 0, size != laidOutSize else { return }
        laidOutSize = size
        resetLayout()
    }

    private func show(_ image: UIImage, in slot: Int) {
        imageViews[slot].image = image
        if imageViews.allSatisfy({ $0.image != nil }) { spinner.stopAnimating() }
        laidOutSize = .zero
        view.setNeedsLayout()
    }

    /// Width ÷ height of the page in `slot`: its own once loaded, otherwise
    /// the book's usual page shape, so a half-loaded spread already has its
    /// final size.
    private func widthRatio(_ slot: Int) -> CGFloat {
        if let size = imageViews[slot].image?.size, size.width > 0, size.height > 0 {
            return size.width / size.height
        }
        return 1 / max(loader.estimatedAspect, 0.1)
    }

    /// Sizes the page(s) for the current screen and returns to the resting zoom.
    /// Runs when an image arrives and when the screen size changes (rotation).
    private func resetLayout() {
        let bounds = scrollView.bounds.size
        scrollView.zoomScale = 1

        guard imageViews.contains(where: { $0.image != nil }) else {
            contentView.frame = CGRect(origin: .zero, size: bounds)
            scrollView.contentSize = bounds
            scrollView.contentInset = .zero
            return
        }

        // Pages share one height; each is as wide as its shape needs.
        let ratios = imageViews.indices.map(widthRatio)
        let totalRatio = ratios.reduce(0, +)
        let height = floor(min(bounds.height, bounds.width / totalRatio))
        var x: CGFloat = 0
        for (imageView, ratio) in zip(imageViews, ratios) {
            let width = floor(height * ratio)
            imageView.frame = CGRect(x: x, y: 0, width: width, height: height)
            x += width
        }
        let fitted = CGSize(width: x, height: height)
        contentView.frame = CGRect(origin: .zero, size: fitted)
        scrollView.contentSize = fitted

        let widthScale = fitted.width > 0 ? bounds.width / fitted.width : 1
        baseZoomScale = fitsWidth ? max(1, widthScale) : 1
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = max(4, baseZoomScale * 3)
        scrollView.zoomScale = baseZoomScale
        centerContent()
        // Top of the page first (matters for Fit Width, where the page is taller than the screen).
        scrollView.contentOffset = CGPoint(x: -scrollView.contentInset.left, y: -scrollView.contentInset.top)

        if let point = pendingZoomPoint {
            pendingZoomPoint = nil
            let target = CGPoint(x: point.x * fitted.width, y: point.y * fitted.height)
            zoom(into: target, scale: min(baseZoomScale * 2.5, scrollView.maximumZoomScale), animated: false)
        }
    }

    /// Double-tap: zoom in around the tapped point, or back to the resting zoom.
    /// `point` is in this view controller's view.
    func toggleZoom(at point: CGPoint) {
        guard imageViews.contains(where: { $0.image != nil }) else { return }
        if scrollView.zoomScale > baseZoomScale + 0.01 {
            scrollView.setZoomScale(baseZoomScale, animated: true)
        } else {
            let target = contentView.convert(point, from: view)
            zoom(into: target, scale: min(baseZoomScale * 2, scrollView.maximumZoomScale), animated: true)
        }
    }

    /// `point` is in the content view's own (unzoomed) coordinates.
    private func zoom(into point: CGPoint, scale: CGFloat, animated: Bool) {
        let size = CGSize(width: scrollView.bounds.width / scale, height: scrollView.bounds.height / scale)
        let rect = CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height)
        scrollView.zoom(to: rect, animated: animated)
    }

    /// Keeps a page smaller than the screen centered instead of pinned top-left.
    private func centerContent() {
        let bounds = scrollView.bounds.size
        let content = scrollView.contentSize
        let x = max(0, (bounds.width - content.width) / 2)
        let y = max(0, (bounds.height - content.height) / 2)
        scrollView.contentInset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        contentView
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerContent()
    }

    private func showError(_ error: Error, page: Int) {
        spinner.stopAnimating()
        errorLabel.text = "Page \(page + 1) couldn't be shown.\n(\(error.localizedDescription))"
        errorLabel.isHidden = false
    }
}

// MARK: - Vertical scroll layout

/// Pages stacked edge to edge at full width, no gaps, as one long strip that
/// zooms as a whole: pinch anywhere, pan around while zoomed, double-tap to
/// zoom in around a spot or back out. Tap for the reader controls. The current
/// page is the one under the middle of the screen.
///
/// Built on a zooming UIScrollView rather than a table (tables can't zoom).
/// Only pages near the screen have views; they're reused as you scroll.
/// Heights come from each page's real proportions once decoded; pages not
/// decoded yet use the first page's proportions, which fit most comics. A
/// double-page spread grows when it loads, keeping the page you're on still.
final class ScrollComicViewController: UIViewController, UIScrollViewDelegate {
    var onPageChange: ((Int) -> Void)?
    var onCenterTap: (() -> Void)?

    private let loader: ComicImageLoader
    private var currentIndex: Int
    private let scrollView = UIScrollView()
    /// The whole strip, unzoomed: as wide as the screen. The scroll view zooms it.
    private let stripView = UIView()

    /// Top of each page in the unzoomed strip; the last value is the strip's height.
    private var tops: [CGFloat] = []
    private var stripWidth: CGFloat = 0
    private var pageViews: [Int: ComicStripPageView] = [:]
    private var reusable: [ComicStripPageView] = []

    static let maxZoom: CGFloat = 4

    init(loader: ComicImageLoader, initialIndex: Int) {
        self.loader = loader
        currentIndex = initialIndex
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = loader.frameColor

        scrollView.frame = view.bounds
        scrollView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scrollView.backgroundColor = loader.frameColor
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = Self.maxZoom
        scrollView.delegate = self
        scrollView.addSubview(stripView)
        view.addSubview(scrollView)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        tap.require(toFail: doubleTap)
        scrollView.addGestureRecognizer(tap)
    }

    /// First layout, and after rotation: back to unzoomed, the current page at the top.
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let width = scrollView.bounds.width
        guard width > 0, width != stripWidth else { return }
        let anchor = currentIndex
        scrollView.zoomScale = 1
        stripWidth = width
        rebuildStrip()
        scrollToTop(of: anchor)
        loader.preload(around: anchor)
    }

    @objc private func handleTap() {
        onCenterTap?()
    }

    /// Jumps to `index` with the page's top at the top of the screen, keeping the zoom.
    func go(to index: Int) {
        guard (0 ..< loader.pageCount).contains(index), !tops.isEmpty else { return }
        scrollToTop(of: index)
        loader.preload(around: index)
        if index != currentIndex {
            currentIndex = index
            onPageChange?(index)
        }
    }

    /// Zoom in around the tapped spot, or back out.
    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        if scrollView.zoomScale > 1.01 {
            scrollView.setZoomScale(1, animated: true)
        } else {
            let point = gesture.location(in: stripView)
            let scale: CGFloat = 2.5
            let size = CGSize(width: scrollView.bounds.width / scale, height: scrollView.bounds.height / scale)
            scrollView.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
        }
    }

    // MARK: Layout

    private func height(for index: Int) -> CGFloat {
        (stripWidth * (loader.aspects[index] ?? loader.estimatedAspect)).rounded()
    }

    /// Recomputes every page's top and resizes the strip for the current zoom.
    /// Bounds and center, not frame: the strip carries the zoom transform.
    private func rebuildStrip() {
        var y: CGFloat = 0
        tops = [0]
        tops.reserveCapacity(loader.pageCount + 1)
        for index in 0 ..< loader.pageCount {
            y += height(for: index)
            tops.append(y)
        }
        let zoom = scrollView.zoomScale
        stripView.bounds = CGRect(x: 0, y: 0, width: stripWidth, height: y)
        stripView.center = CGPoint(x: stripWidth * zoom / 2, y: y * zoom / 2)
        scrollView.contentSize = CGSize(width: stripWidth * zoom, height: y * zoom)
        for (index, pageView) in pageViews {
            pageView.frame = frame(for: index)
        }
        tilePages()
    }

    private func frame(for index: Int) -> CGRect {
        CGRect(x: 0, y: tops[index], width: stripWidth, height: tops[index + 1] - tops[index])
    }

    private func scrollToTop(of index: Int) {
        guard tops.count > index else { return }
        let zoom = scrollView.zoomScale
        let maxY = max(scrollView.contentSize.height - scrollView.bounds.height, 0)
        scrollView.contentOffset.y = min(tops[index] * zoom, maxY)
        tilePages()
    }

    /// The page at `y` in unzoomed strip coordinates.
    private func pageIndex(at y: CGFloat) -> Int {
        guard tops.count > 1 else { return 0 }
        var low = 0
        var high = tops.count - 2
        while low < high {
            let middle = (low + high + 1) / 2
            if tops[middle] <= y { low = middle } else { high = middle - 1 }
        }
        return low
    }

    /// Gives views to the pages within a screen of the visible area and
    /// recycles the rest.
    private func tilePages() {
        guard loader.pageCount > 0, tops.count > 1, scrollView.bounds.height > 0 else { return }
        let zoom = scrollView.zoomScale
        let visibleTop = scrollView.contentOffset.y / zoom
        let visibleHeight = scrollView.bounds.height / zoom
        let first = pageIndex(at: max(visibleTop - visibleHeight, 0))
        let last = pageIndex(at: visibleTop + visibleHeight * 2)
        let wanted = first ... last

        for (index, pageView) in pageViews where !wanted.contains(index) {
            pageView.prepareForReuse()
            pageView.removeFromSuperview()
            reusable.append(pageView)
            pageViews[index] = nil
        }
        for index in wanted where pageViews[index] == nil {
            let pageView = reusable.popLast() ?? ComicStripPageView()
            pageView.frame = frame(for: index)
            stripView.addSubview(pageView)
            pageViews[index] = pageView
            let usedHeight = pageView.frame.height
            pageView.show(index: index, loader: loader) { [weak self] in
                self?.pageDidLoad(index, usedHeight: usedHeight)
            }
        }
    }

    /// Re-measures the strip once a page's real height is known, keeping the
    /// spot under the reader's eye where it is.
    private func pageDidLoad(_ index: Int, usedHeight: CGFloat) {
        guard abs(height(for: index) - usedHeight) > 1 else { return }
        let zoom = scrollView.zoomScale
        let visibleTop = scrollView.contentOffset.y / zoom
        let anchor = pageIndex(at: visibleTop)
        let offsetInAnchor = visibleTop - tops[anchor]
        rebuildStrip()
        scrollView.contentOffset.y = (tops[anchor] + offsetInAnchor) * zoom
    }

    // MARK: UIScrollViewDelegate

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        stripView
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        tilePages()
        let zoom = scrollView.zoomScale
        let middle = (scrollView.contentOffset.y + scrollView.bounds.height / 2) / zoom
        let index = pageIndex(at: middle)
        guard index != currentIndex else { return }
        currentIndex = index
        loader.preload(around: index)
        onPageChange?(index)
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        tilePages()
    }
}

/// One full-width page in the scroll layout.
final class ComicStripPageView: UIView {
    private let pageView = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var index = -1
    private var loadTask: Task<Void, Never>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        pageView.contentMode = .scaleAspectFit
        pageView.frame = bounds
        pageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        pageView.isAccessibilityElement = true
        addSubview(pageView)
        spinner.color = .lightGray
        spinner.translatesAutoresizingMaskIntoConstraints = false
        addSubview(spinner)
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func prepareForReuse() {
        loadTask?.cancel()
        loadTask = nil
        pageView.image = nil
        spinner.stopAnimating()
        index = -1
    }

    func show(index: Int, loader: ComicImageLoader, onLoaded: @escaping () -> Void) {
        self.index = index
        backgroundColor = loader.frameColor
        pageView.accessibilityLabel = "Page \(index + 1)"
        if let cached = loader.cachedImage(at: index) {
            pageView.image = cached
            return
        }
        spinner.startAnimating()
        loadTask = Task { [weak self] in
            guard let image = try? await loader.image(at: index), let self, self.index == index else { return }
            self.spinner.stopAnimating()
            self.pageView.image = image
            onLoaded()
        }
    }
}

// MARK: - SwiftUI bridge

/// Lets SwiftUI (the page slider) reach the comic reader after it's created.
/// Weak, so closing the comic frees the reader.
@MainActor
final class ComicReaderHandle {
    weak var reader: ComicReaderViewController?

    func go(to index: Int) {
        reader?.go(to: index)
    }
}

struct ComicReaderContainer: UIViewControllerRepresentable {
    let source: ComicPageSource
    let initialIndex: Int
    let layout: ComicLayout
    var columns: ReaderColumns = .one
    /// Set once, when the reader opens.
    var frameColor: UIColor = .black
    let handle: ComicReaderHandle
    let onPageChange: (Int) -> Void
    let onCenterTap: () -> Void

    func makeUIViewController(context: Context) -> ComicReaderViewController {
        let reader = ComicReaderViewController(source: source, initialIndex: initialIndex, layout: layout, columns: columns, frameColor: frameColor)
        reader.onPageChange = onPageChange
        reader.onCenterTap = onCenterTap
        handle.reader = reader
        return reader
    }

    func updateUIViewController(_ reader: ComicReaderViewController, context: Context) {
        reader.onPageChange = onPageChange
        reader.onCenterTap = onCenterTap
        handle.reader = reader
        reader.apply(layout, columns: columns)
    }
}
