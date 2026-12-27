import ReadiumNavigator
import ReadiumShared
import SwiftUI
import UIKit
import WebKit

/// Hosts Readium's EPUB navigator. Comics (CBR and CBZ) use
/// `ComicReaderViewController` instead.
final class ReaderViewController: UIViewController {
    let navigator: EPUBNavigatorViewController
    var onLocationChange: ((Locator) -> Void)?
    var onCenterTap: (() -> Void)?
    /// Text was selected and Highlight (`withNote` false) or Note… chosen.
    var onHighlight: ((Locator, _ withNote: Bool) -> Void)?
    /// A highlight on the page was tapped: its mark's ID.
    var onMarkTap: ((UUID) -> Void)?

    /// The highlights last handed to Readium, so an unchanged list isn't
    /// sent again on every SwiftUI update.
    private var appliedMarks: [Mark] = []
    /// Readium drops decorations sent before its pages exist (it checks for
    /// them and quietly returns), so nothing is sent until it reports its
    /// first location (see `locationDidChange`). Without this, highlights
    /// didn't show when a book was reopened.
    private var isShowingBook = false
    /// The chapter file on screen, to notice a new one loading.
    private var shownChapter: String?
    private var redrawTask: Task<Void, Never>?
    /// When a highlight was last tapped. Readium reports the same tap to
    /// the page too; for a short moment after, it isn't a center tap.
    private var lastMarkTap = Date.distantPast

    private var appliedTheme: AppTheme
    private var appliedSettings: ReadingSettings
    private let pageTurner = DirectionalNavigationAdapter()

    /// A text-settings change waiting to reach Readium (see `apply`).
    private var pendingSubmit: Task<Void, Never>?

    // MARK: Crossfade over re-layouts
    //
    // Every settings or theme change makes Readium re-lay out the chapter,
    // which takes a few hundred milliseconds and shows as text jumping and
    // reflowing. To hide it, a snapshot of the page is laid over the book just
    // before the change goes in, and fades out once Readium reports the new
    // position (its signal that the new layout is done).

    /// The snapshot covering the book during a re-layout, if any.
    private var cover: UIView?
    /// True between submitting new preferences and Readium's next location report.
    private var awaitingRelayout = false
    private var uncoverTask: Task<Void, Never>?

    /// How long to wait after Readium's location report before fading. The
    /// report can arrive a moment before the new layout is painted; raise this
    /// if you still see the text reflow just as the fade starts.
    private static let settleDelay: Duration = .milliseconds(150)
    /// Fade out anyway after this long, in case no location report comes.
    private static let maxCoverTime: Duration = .milliseconds(1500)
    private static let fadeDuration: TimeInterval = 0.25

    // MARK: Coming back from the background
    //
    // While Koios is in the background, iOS can lay the app out at other sizes
    // (for the app-switcher pictures), and the book's page reflows with it.
    // Readium only re-aligns the page when its JavaScript notices the resize,
    // and page scripts are paused in the background, so on return the book can
    // sit stuck between two pages until something else resizes it (showing and
    // hiding the menu does, which is why a double tap fixed it). So the reader
    // remembers its place on the way out and goes back to it on return.

    /// The last place Readium reported while Koios was in front.
    private var lastLocation: Locator?
    /// The place to go back to; set while Koios is in the background.
    private var locationBeforeBackground: Locator?
    private var sizeBeforeBackground: CGSize = .zero
    private var resizedInBackground = false
    private var restoreTask: Task<Void, Never>?
    /// How long to let Readium settle back to full size before going back to
    /// the saved place. Readium does its own catching up when the app becomes
    /// active; going back before that finishes could be undone by it.
    private static let restoreDelay: Duration = .milliseconds(300)

    /// Blocks every request from book pages to the web (see `PageNetworkBlock`).
    private let offlineRules: WKContentRuleList

    // MARK: Resizing while in front
    //
    // Folding or unfolding an iPhone Duo, turning the phone, and resizing an
    // iPad window all change the reader's size while Koios is in front, and
    // Readium doesn't hold the place through that. Going between an upright
    // and a sideways shape (a Duo's outer and inner screens) makes Readium
    // reload the chapter, which can leave the book on the chapter's first
    // page. When it doesn't reload, it keeps the old scroll distance, which
    // is a different page once pages have a new width. In the iPhone Duo
    // simulator (December 2026) one fold and unfold moved the book back a
    // page, or to the start of the chapter. So the reader does here what it
    // does for the background: it remembers the place when the size changes
    // and goes back to it once the new size has settled.

    /// The place the reader was at before the size changed. Kept after the
    /// jump back, until the reader turns a page: folding and unfolding again
    /// then returns to this same place, instead of creeping a little further
    /// from it on every fold.
    private var placeBeforeResize: Locator?
    /// Where the jump back landed: the page, at the new size, that holds
    /// `placeBeforeResize`. Readium can report it more than once.
    private var landingAfterResize: Locator?
    /// True from a size change until the jump back has landed. Places
    /// reported meanwhile come from the page mid-reflow and are never saved.
    private var isSettlingResize = false
    private var lastLaidOutSize: CGSize = .zero
    private var resizeTask: Task<Void, Never>?
    /// How long the size must stay put before going back. A fold passes
    /// through more than one size, and dragging an iPad window's edge
    /// through many.
    private static let resizeSettleDelay: Duration = .milliseconds(400)
    /// How long to wait for Readium to report where the jump landed.
    private static let landingTimeout: Duration = .milliseconds(1500)

    // The place Readium reports is a fraction of the chapter, and the same
    // fraction falls on slightly different words once the page has a new
    // shape: going back by fraction alone could start the page a paragraph
    // early or late. So the reader also notes the first words on each page
    // and, after a resize, goes to the page those words are on. The fraction
    // stays as the fallback (a page that starts with a picture has no words).

    /// `lastLocation` with the first words on its page added, in the form
    /// Readium jumps to: the quote, a little text before it, and the
    /// paragraph it's in. Nil until the page script has answered.
    private var firstWordsOnPage: Locator?
    /// `firstWordsOnPage` as it was before the size changed; kept and
    /// dropped together with `placeBeforeResize`.
    private var firstWordsBeforeResize: Locator?
    private var firstWordsTask: Task<Void, Never>?
    /// Lets a page turn finish drawing before asking what's on the page,
    /// and skips the asking for pages flipped straight past.
    private static let firstWordsDelay: Duration = .milliseconds(250)

    private struct FirstWords: Decodable {
        let selector: String
        let quote: String
        let before: String
    }

    /// Finds the first words on the page, for `firstWordsOnPage`. It starts
    /// from Readium's own "first paragraph in view" and then finds the first
    /// character in it that isn't on an earlier page: text on earlier pages
    /// sits to the left of the screen, so its right edge is at or below zero.
    /// Answers nothing for right-to-left and vertical books (their pages run
    /// the other way) and fixed-layout ones; those go back by fraction.
    private static let firstWordsScript = """
    (function () {
      try {
        if (!window.readium || readium.isFixedLayout) return null;
        var style = getComputedStyle(document.documentElement);
        if (style.direction === 'rtl') return null;
        if ((style.writingMode || '').indexOf('vertical') === 0) return null;
        var selector = readium.findFirstVisibleLocator().locations.cssSelector;
        var block = selector ? document.querySelector(selector) : null;
        if (!block) return null;
        function reachesPage(range) {
          var rects = range.getClientRects();
          for (var i = 0; i < rects.length; i++) {
            if (rects[i].width > 0 && rects[i].right > 0.5) return true;
          }
          return false;
        }
        var walker = document.createTreeWalker(
          block, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_CDATA_SECTION);
        var range = document.createRange();
        var lengthBefore = 0;
        var node;
        while ((node = walker.nextNode())) {
          var length = node.data.length;
          if (/\\S/.test(node.data)) {
            range.selectNodeContents(node);
            if (reachesPage(range)) {
              // The shortest run from the node's start that reaches the
              // page ends on the first character of the page.
              var low = 1, high = length;
              while (low < high) {
                var middle = (low + high) >> 1;
                range.setStart(node, 0);
                range.setEnd(node, middle);
                if (reachesPage(range)) { high = middle; } else { low = middle + 1; }
              }
              var start = lengthBefore + low - 1;
              var text = block.textContent;
              var quote = text.substr(start, 100);
              if (!/\\S/.test(quote)) return null;
              return JSON.stringify({
                selector: selector,
                quote: quote,
                before: text.substring(Math.max(0, start - 40), start)
              });
            }
          }
          lengthBefore += length;
        }
        return null;
      } catch (error) {
        return null;
      }
    })();
    """

    init(publication: Publication, initialLocation: Locator?, theme: AppTheme, settings: ReadingSettings) throws {
        // No list, no book: a chapter opened without it could reach the web.
        guard let offlineRules = PageNetworkBlock.compiled else { throw PageNetworkBlock.CompileError.noList }
        self.offlineRules = offlineRules
        appliedTheme = theme
        appliedSettings = settings
        navigator = try EPUBNavigatorViewController(
            publication: publication,
            initialLocation: initialLocation,
            config: EPUBNavigatorViewController.Configuration(
                preferences: settings.preferences(theme: theme),
                // Highlight and Note… join Copy, Look Up, Translate and
                // Share in the menu over selected text. iOS sends the
                // chosen action up the responder chain, which reaches this
                // view controller (the navigator's parent).
                editingActions: EditingAction.defaultActions + [
                    EditingAction(title: "Highlight", action: #selector(highlightSelection)),
                    EditingAction(title: "Note\u{2026}", action: #selector(noteSelection)),
                ],
                fontFamilyDeclarations: ReaderFont.bundledFontDeclarations
            )
        )
        super.init(nibName: nil, bundle: nil)
        navigator.delegate = self
        lastLocation = initialLocation

        // Background, not "resign active": pulling down Control Center or a
        // notification also resigns active but never resizes the app.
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
        pendingSubmit?.cancel()
        uncoverTask?.cancel()
        restoreTask?.cancel()
        resizeTask?.cancel()
        firstWordsTask?.cancel()
        redrawTask?.cancel()
    }

    @objc private func didEnterBackground() {
        restoreTask?.cancel()
        // iOS may resize the page while Koios is away.
        firstWordsTask?.cancel()
        // From here the return from the background does the going back.
        // `lastLocation` is still the place before any resize, because
        // places reported while a resize settles are never kept.
        resizeTask?.cancel()
        isSettlingResize = false
        // Keep the first saved place if iOS sends this twice.
        if locationBeforeBackground == nil {
            locationBeforeBackground = lastLocation
            sizeBeforeBackground = view.bounds.size
            resizedInBackground = false
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let size = view.bounds.size
        let previous = lastLaidOutSize
        lastLaidOutSize = size
        if locationBeforeBackground != nil {
            if size != sizeBeforeBackground { resizedInBackground = true }
            return
        }
        // The first layout, and layouts with no size yet, aren't a resize.
        guard previous.width > 0, previous.height > 0,
              size.width > 0, size.height > 0,
              size != previous
        else { return }
        returnToPlaceAfterResize()
    }

    /// Starts (or restarts) the wait for the new size to settle, then goes
    /// back to the place the reader was at before the size changed.
    private func returnToPlaceAfterResize() {
        // An answer still on its way would describe the page mid-reflow.
        firstWordsTask?.cancel()
        // Keep the first place when several sizes come in a row.
        if placeBeforeResize == nil {
            placeBeforeResize = lastLocation
            firstWordsBeforeResize = firstWordsOnPage
        }
        // Nothing reported yet: the book is still opening, and Readium is
        // already heading for the saved place.
        guard let place = placeBeforeResize else { return }
        let words = firstWordsBeforeResize
        isSettlingResize = true
        resizeTask?.cancel()
        resizeTask = Task { [weak self] in
            try? await Task.sleep(for: Self.resizeSettleDelay)
            guard !Task.isCancelled, let self else { return }
            // A jump asked for while Readium is still reloading the chapter
            // isn't lost: Readium keeps it and makes it once the page is up.
            var foundWords = false
            if let words, await self.navigator.go(to: words, options: .none) {
                foundWords = await self.isOnPage(with: words)
            }
            guard !Task.isCancelled else { return }
            if !foundWords {
                _ = await self.navigator.go(to: place, options: .none)
            }
            guard !Task.isCancelled else { return }
            // Readium reports where the jump landed a moment after it.
            self.landingAfterResize = nil
            let deadline = ContinuousClock.now + Self.landingTimeout
            while self.landingAfterResize == nil, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled else { return }
            }
            self.isSettlingResize = false
        }
    }

    /// Readium's jump doesn't say whether it found the words (when it
    /// doesn't, it leaves the page wherever it was). Asking the page script
    /// for the same jump again does: it answers true or false, and moves
    /// nothing if the first jump already landed there.
    private func isOnPage(with words: Locator) async -> Bool {
        guard let json = try? words.jsonString() else { return false }
        let result = await navigator.evaluateJavaScript("readium.scrollToLocator(\(json), false);")
        if case let .success(value) = result { return (value as? Bool) ?? false }
        return false
    }

    /// Asks the page for its first words, a moment after `location` was
    /// reported, and keeps them with it in `firstWordsOnPage`.
    private func noteFirstWords(at location: Locator) {
        firstWordsOnPage = nil
        firstWordsTask?.cancel()
        firstWordsTask = Task { [weak self] in
            try? await Task.sleep(for: Self.firstWordsDelay)
            guard !Task.isCancelled, let self else { return }
            let result = await self.navigator.evaluateJavaScript(Self.firstWordsScript)
            // A resize that began while the script ran cancels this, so the
            // words are only ever those of a settled page.
            guard !Task.isCancelled, !self.isSettlingResize,
                  case let .success(value) = result,
                  let data = (value as? String)?.data(using: .utf8),
                  let found = try? JSONDecoder().decode(FirstWords.self, from: data)
            else { return }
            self.firstWordsOnPage = location.copy(
                locations: { $0.otherLocations["cssSelector"] = .string(found.selector) },
                text: { $0 = Locator.Text(before: found.before, highlight: found.quote) }
            )
        }
    }

    @objc private func didBecomeActive() {
        // A fold can make Koios inactive for a moment without sending it to
        // the background, and Readium puts off its chapter reload until the
        // app is active again. Start the wait over, so the jump back comes
        // after that reload and isn't undone by it.
        if locationBeforeBackground == nil, isSettlingResize {
            returnToPlaceAfterResize()
        }
        guard let saved = locationBeforeBackground else { return }
        restoreTask?.cancel()
        restoreTask = Task { [weak self] in
            try? await Task.sleep(for: Self.restoreDelay)
            guard !Task.isCancelled, let self else { return }
            _ = await self.navigator.go(to: saved, options: .none)
            // Cleared only after the jump, so the stray locations Readium
            // reports while the page settles are never saved as progress.
            self.locationBeforeBackground = nil
            self.resizedInBackground = false
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = appliedTheme.readiumPageBackground

        addChild(navigator)
        view.addSubviewInsideHorizontalSafeArea(navigator.view)
        navigator.didMove(toParent: self)

        // Edge taps and arrow keys turn pages; bound first so a center tap is
        // the only thing that toggles the reader chrome.
        pageTurner.bind(to: navigator)
        navigator.addObserver(.tap { [weak self] _ in
            guard let self else { return true }
            // Wait a moment: a tap on a highlight also arrives here, and the
            // highlight's report can come just after this one.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(120))
                guard Date().timeIntervalSince(self.lastMarkTap) > 0.5 else { return }
                self.onCenterTap?()
            }
            return true
        })
        navigator.observeDecorationInteractions(inGroup: EPUBMarks.decorationGroup) { [weak self] event in
            guard let self, let id = UUID(uuidString: event.decoration.id) else { return }
            self.lastMarkTap = Date()
            self.onMarkTap?(id)
        }
    }

    // MARK: Marks

    @objc func highlightSelection() { takeSelection(withNote: false) }
    @objc func noteSelection() { takeSelection(withNote: true) }

    private func takeSelection(withNote: Bool) {
        guard let selection = navigator.currentSelection else { return }
        navigator.clearSelection()
        onHighlight?(selection.locator, withNote)
    }

    /// Draws the book's highlights. Readium keeps them and draws each one
    /// when its chapter is on screen; only the changes are sent on.
    func apply(marks: [Mark]) {
        let highlights = marks.filter { $0.kind == .highlight && !$0.isDeleted }
        guard highlights != appliedMarks else { return }
        appliedMarks = highlights
        if isShowingBook { sendMarks() }
    }

    private func redrawMarks() {
        redrawTask?.cancel()
        redrawTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled, let self, !self.appliedMarks.isEmpty else { return }
            _ = await self.navigator.evaluateJavaScript(
                "readium.getDecorations('\(EPUBMarks.decorationGroup)').requestLayout()"
            )
        }
    }

    private func sendMarks() {
        navigator.apply(decorations: EPUBMarks.decorations(for: appliedMarks), in: EPUBMarks.decorationGroup)
    }

    /// Jumps to a mark from the list.
    func go(to locator: Locator) async {
        _ = await navigator.go(to: locator, options: .none)
    }

    /// Re-applies theme and text settings. Readium re-lays out the book and
    /// keeps the reader's place.
    ///
    /// Text-settings changes wait 0.25 s first: each submit re-lays out the
    /// whole book, so five fast taps on "A+" would mean five re-layouts. A newer
    /// change cancels the waiting one, so a burst becomes one re-layout. Theme
    /// changes skip the wait, since they're single taps.
    func apply(theme: AppTheme, settings: ReadingSettings) {
        guard theme != appliedTheme || settings != appliedSettings else { return }
        let themeChanged = theme != appliedTheme
        appliedTheme = theme
        appliedSettings = settings

        let preferences = settings.preferences(theme: theme)
        pendingSubmit?.cancel()
        pendingSubmit = Task { [weak self] in
            if !themeChanged {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
            }
            self?.submit(preferences, theme: theme)
        }
    }

    private func submit(_ preferences: EPUBPreferences, theme: AppTheme) {
        coverPage()
        view.backgroundColor = theme.readiumPageBackground
        awaitingRelayout = true
        navigator.submitPreferences(preferences)
        uncover(after: Self.maxCoverTime)
    }

    /// Lays a snapshot of the current page over the book. If a cover is already
    /// up (a second change mid-fade), it stays: a new snapshot now would capture
    /// the half-finished re-layout.
    private func coverPage() {
        guard cover == nil,
              let snapshot = navigator.view.snapshotView(afterScreenUpdates: false)
        else { return }
        snapshot.frame = navigator.view.frame
        snapshot.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        // Taps pass through to the book underneath.
        snapshot.isUserInteractionEnabled = false
        view.addSubview(snapshot)
        cover = snapshot
    }

    /// Fades the cover out after `delay`. A later call replaces an earlier one.
    private func uncover(after delay: Duration) {
        uncoverTask?.cancel()
        uncoverTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, let cover = self.cover else { return }
            self.cover = nil
            self.awaitingRelayout = false
            UIView.animate(
                withDuration: Self.fadeDuration,
                animations: { cover.alpha = 0 },
                completion: { _ in cover.removeFromSuperview() }
            )
        }
    }

    /// Jumps to a chapter from the table of contents.
    func go(to link: ReadiumShared.Link) async {
        _ = await navigator.go(to: link, options: .none)
    }
}

extension ReaderViewController: EPUBNavigatorDelegate {
    func navigator(_ navigator: Navigator, locationDidChange locator: Locator) {
        if locationBeforeBackground != nil {
            // Once iOS has resized the reader while away, reported places come
            // from the out-of-shape page; saving one would move the bookmark.
            // Before that they're real: a page turn still finishing as the
            // reader leaves, so it becomes the place to go back to.
            guard !resizedInBackground else { return }
            locationBeforeBackground = locator
        }
        if isSettlingResize {
            // The page is mid-reflow after a size change, or Readium is
            // reloading the chapter (it reports the chapter's first page
            // then). Saving one of these would move the bookmark. The last
            // one, after the jump back, is where the reader landed.
            landingAfterResize = locator
            return
        }
        if placeBeforeResize != nil {
            // Readium repeating where the jump back landed: nothing new.
            if let landing = landingAfterResize,
               landing.href.string == locator.href.string,
               landing.locations.progression == locator.locations.progression
            {
                return
            }
            // Anything else is the reader turning a page: that's the place now.
            placeBeforeResize = nil
            firstWordsBeforeResize = nil
            landingAfterResize = nil
        }
        lastLocation = locator
        noteFirstWords(at: locator)
        if !isShowingBook {
            isShowingBook = true
            // A moment later still: the first report comes before the page
            // is fully laid out, and highlights sent then only appeared
            // after the first page turn (seen in the simulator).
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(500))
                self?.sendMarks()
            }
        }
        // Each newly loaded chapter (the first included) gets one redraw:
        // Readium places highlights before the page has settled, and on the
        // first page they only showed after a page turn.
        let chapter = locator.href.string
        if chapter != shownChapter {
            shownChapter = chapter
            redrawMarks()
        }
        onLocationChange?(locator)
        // Readium reports the position again once the new layout is done.
        if awaitingRelayout {
            uncover(after: Self.settleDelay)
        }
    }

    func navigator(_ navigator: Navigator, presentError error: NavigatorError) {
        // Only raised for copy restrictions on protected books, which v1 never opens.
    }

    /// Readium calls this for each new chapter web view, before it loads.
    func navigator(_ navigator: EPUBNavigatorViewController, setupUserScripts userContentController: WKUserContentController) {
        // Before the chapter's first request goes out: Readium only starts the
        // load (an asynchronous one) in its web view's init, which has already
        // returned by now.
        userContentController.add(offlineRules)
        userContentController.addUserScript(ReaderStyleFixes.userScript)
        // Each chapter gets a fresh web view and controller, so this is
        // added once per controller.
        userContentController.add(WeakScriptMessageHandler(self), name: ReaderStyleFixes.tableMessage)
    }
}

extension ReaderViewController: WKScriptMessageHandler {
    /// A squeezed table was tapped: show it full width.
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == ReaderStyleFixes.tableMessage,
              let table = TableViewController.Table(message: message.body),
              presentedViewController == nil
        else { return }
        let viewer = TableViewController(
            table: table, theme: appliedTheme, textScale: appliedSettings.fontSize, offlineRules: offlineRules
        )
        let navigation = UINavigationController(rootViewController: viewer)
        navigation.modalPresentationStyle = .fullScreen
        navigation.overrideUserInterfaceStyle = appliedTheme == .dark ? .dark : .light
        present(navigation, animated: true)
    }
}

/// Lets SwiftUI (the chapter list) reach the reader after it's created.
/// Weak, so closing the book frees the reader.
@MainActor
final class EPUBReaderHandle {
    weak var reader: ReaderViewController?

    func go(to link: ReadiumShared.Link) {
        Task { await reader?.go(to: link) }
    }

    func go(to locator: Locator) {
        Task { await reader?.go(to: locator) }
    }
}

/// SwiftUI bridge for `ReaderViewController`.
struct ReaderContainer: UIViewControllerRepresentable {
    let publication: Publication
    let initialLocation: Locator?
    let theme: AppTheme
    let settings: ReadingSettings
    let handle: EPUBReaderHandle
    let marks: [Mark]
    let onLocationChange: (Locator) -> Void
    let onCenterTap: () -> Void
    let onHighlight: (Locator, Bool) -> Void
    let onMarkTap: (UUID) -> Void

    func makeUIViewController(context: Context) -> UIViewController {
        do {
            let reader = try ReaderViewController(
                publication: publication,
                initialLocation: initialLocation,
                theme: theme,
                settings: settings
            )
            reader.onLocationChange = onLocationChange
            reader.onCenterTap = onCenterTap
            reader.onHighlight = onHighlight
            reader.onMarkTap = onMarkTap
            reader.apply(marks: marks)
            handle.reader = reader
            return reader
        } catch {
            return UIHostingController(rootView: ReaderMessageView(
                symbol: "exclamationmark.triangle",
                message: "Koios couldn't display this file. (\(error.localizedDescription))",
                theme: theme
            ))
        }
    }

    func updateUIViewController(_ controller: UIViewController, context: Context) {
        guard let reader = controller as? ReaderViewController else { return }
        reader.onLocationChange = onLocationChange
        reader.onCenterTap = onCenterTap
        reader.onHighlight = onHighlight
        reader.onMarkTap = onMarkTap
        handle.reader = reader
        reader.apply(theme: theme, settings: settings)
        reader.apply(marks: marks)
    }
}
