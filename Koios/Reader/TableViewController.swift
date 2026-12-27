import SwiftUI
import UIKit
import WebKit

/// One table from an EPUB, full screen: as wide as its columns need, scrolled
/// sideways when that's wider than the screen, header row kept in view while
/// scrolling down, pinch to zoom. Opened by tapping a table the reader had to
/// squeeze to fit the page (see `ReaderStyleFixes`).
///
/// What it shows comes from the book: the table's HTML and the book's own
/// CSS, copied out of the page. JavaScript is off here, since a table needs
/// none, and nothing in it is loaded relative to the book (no base URL), so
/// images inside a table don't show. The reading theme's colours win over
/// the book's text colours, as they do in the reader. Nothing in it can reach
/// the web: the same blocking list as the reader (`PageNetworkBlock`), and a
/// Content-Security-Policy in the page itself.
final class TableViewController: UIViewController {
    struct Table {
        let html: String
        let css: String
        let language: String

        /// The message the page script posts; nil if it isn't one.
        init?(message body: Any) {
            guard let dict = body as? [String: Any], let html = dict["html"] as? String else { return nil }
            self.html = html
            css = dict["css"] as? String ?? ""
            language = dict["lang"] as? String ?? ""
        }
    }

    private let table: Table
    private let theme: AppTheme
    /// The reader's text size (1.0 = 100%), so the table opens at the size
    /// being read.
    private let textScale: Double
    private let webView: WKWebView

    init(table: Table, theme: AppTheme, textScale: Double, offlineRules: WKContentRuleList) {
        self.table = table
        self.theme = theme
        self.textScale = textScale
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        // The book's CSS can name web fonts and background pictures, and a
        // cell can hold an `<img>` (hidden here, but still fetched).
        configuration.userContentController.add(offlineRules)
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = theme.uiBackground
        webView.isOpaque = false
        webView.backgroundColor = theme.uiBackground
        webView.scrollView.backgroundColor = theme.uiBackground
        webView.frame = view.bounds
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(webView)

        navigationItem.title = "Table"
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) }
        )
        webView.loadHTMLString(page, baseURL: nil)
    }

    /// The book's CSS first, then Koios's on top: columns at least 8em wide
    /// so words stay whole, the table free to be wider than the screen, and
    /// the theme's colours.
    private var page: String {
        let background = Self.css(theme.background)
        let text = Self.css(theme.foreground)
        let accent = Self.css(theme.accent)
        let size = Int((17 * textScale).rounded())
        // `</style` inside the book's CSS would end the style element early
        // and turn the rest into page content.
        let bookCSS = table.css.replacingOccurrences(of: "</style", with: "<\\/style", options: .caseInsensitive)
        let language = table.language.filter { $0.isLetter || $0.isNumber || $0 == "-" }
        return """
        <!doctype html>
        <html lang="\(language)">
        <head>
        <meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:">
        <meta name="viewport" content="width=device-width, initial-scale=1, minimum-scale=0.5, maximum-scale=5">
        <style>\(bookCSS)</style>
        <style>
        html, body { margin: 0; background: \(background) !important; }
        body { padding: 16px; font-size: \(size)px; -webkit-text-size-adjust: 100%; }
        body, body * { color: \(text) !important; border-color: \(text) !important; }
        a, a * { color: \(accent) !important; }
        table { width: auto !important; min-width: 100% !important; max-width: none !important; margin: 0 !important; font-size: 1em !important; }
        caption { text-align: left !important; margin-left: 0 !important; text-indent: 0 !important; padding-bottom: 0.5em; }
        td, th { min-width: 8em; vertical-align: top; -webkit-hyphens: manual; hyphens: manual; padding-right: 0.8em !important; }
        thead th, thead td { position: sticky !important; top: 0; background: \(background) !important; z-index: 1; box-shadow: inset 0 -1px 0 \(text); }
        img { display: none; }
        </style>
        </head>
        <body>\(table.html)</body>
        </html>
        """
    }

    private static func css(_ color: SwiftUI.Color) -> String {
        var (r, g, b, a): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        return "rgb(\(Int(r * 255)), \(Int(g * 255)), \(Int(b * 255)))"
    }
}

/// `WKUserContentController` keeps its message handlers alive, so the reader
/// registers this instead of itself; otherwise a closed book would never be
/// freed.
final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var target: WKScriptMessageHandler?

    init(_ target: WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}
