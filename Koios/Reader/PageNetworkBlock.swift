import WebKit

/// Keeps book pages offline.
///
/// A book is a set of web pages, so a chapter can ask for a stylesheet, a
/// picture, a font, a frame or a script on the internet, and the book's own
/// scripts can call `fetch`, `XMLHttpRequest`, `WebSocket` or `sendBeacon`.
/// Any of those tells whoever runs that server that the book was opened, and
/// from where. (Found on 2026-12-05 with a probe EPUB; saved web pages were
/// already cleaned at import, EPUBs were not.)
///
/// WebKit has no switch for "no network", so this is a content rule list: a
/// list WebKit itself checks before it makes any request, whatever asked for
/// it (markup, CSS, script, a worker, a frame). It is written as a block-all
/// with the book's own schemes let back in one by one (WebKit's pattern
/// syntax has no `a|b`), so a scheme nobody thought of
/// (`ftp:`, `ws:`, a custom one) is blocked as well:
/// - `readium:` is how Readium serves the book and its own CSS and fonts;
/// - `data:` and `blob:` can't reach the network (inline fonts and images,
///   the table viewer's page);
/// - `about:` is the blank page.
///
/// It does not touch a link the reader taps: Readium cancels that navigation
/// and hands the address to the system, which opens it in the browser.
///
/// What it cannot do is stop a book's own scripts from running. Readium
/// drives each page with scripts it injects into that same page, and both
/// ways of turning the book's scripts off failed when tried (2026-12-06,
/// simulator):
/// - WebKit's "page JavaScript off" (`allowsContentJavaScript`) also stopped
///   an injected script in a test web view, so it would stop Readium's; and
///   Readium creates the web views, so Koios couldn't set it anyway.
/// - A Content-Security-Policy added by an injected script at document start
///   did not stop the probe book's script.
/// So a book's script still runs, with the network shut: it can change its
/// own page and nothing leaves the device.
enum PageNetworkBlock {
    /// Bump when the rules change, so a list stored by an older Koios isn't reused.
    static let identifier = "koios-offline-pages-1"

    static let rules = """
    [
      { "trigger": { "url-filter": ".*" }, "action": { "type": "block" } },
      { "trigger": { "url-filter": "^readium:" }, "action": { "type": "ignore-previous-rules" } },
      { "trigger": { "url-filter": "^data:" }, "action": { "type": "ignore-previous-rules" } },
      { "trigger": { "url-filter": "^blob:" }, "action": { "type": "ignore-previous-rules" } },
      { "trigger": { "url-filter": "^about:" }, "action": { "type": "ignore-previous-rules" } }
    ]
    """

    /// The compiled list. Compiling is asynchronous, so the reader waits for
    /// `prepare()` before opening a book (`ReaderView`): without it a chapter would
    /// load unprotected. A failure is passed on, and the book is not opened.
    @MainActor
    @discardableResult
    static func prepare() async throws -> WKContentRuleList {
        if let list = compiled { return list }
        let list = try await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: identifier, encodedContentRuleList: rules
        )
        guard let list else { throw CompileError.noList }
        compiled = list
        return list
    }

    /// The list once `prepare()` has finished; nil before, which callers
    /// treat as "don't open the book".
    @MainActor private(set) static var compiled: WKContentRuleList?

    enum CompileError: LocalizedError {
        case noList
        var errorDescription: String? { "Koios couldn't set up the offline protection for book pages." }
    }
}
