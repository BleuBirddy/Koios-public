import WebKit

/// CSS (and a little script) that Koios adds to every EPUB chapter, on top
/// of Readium's own.
///
/// Long words. Readium lays a chapter out as a row of screen-wide columns,
/// one column per page. A word too long for one line has nowhere to wrap, so
/// the browser lets it run sideways out of its column, over the next pages.
/// Fan works do this on purpose ("NopeNopeNope…" with no spaces, 576 letters
/// in "A Hypnotic Nightmare"). Readium's stylesheet only allows breaking long
/// words for Japanese, Chinese and Korean, so Koios turns it on for
/// everything. `break-word` only breaks a word that can't fit on a line by
/// itself, so ordinary text never changes; a book that sets its own
/// `overflow-wrap` still wins.
///
/// Header rows. "Digital Forensics Explained" makes its table header rows
/// `position: sticky`, which is for scrolling web pages: in column pages the
/// row kept its space but its text never drew (checked with and without this
/// rule in the simulator). `static` makes it an ordinary first row.
/// `!important` because books style `thead`/`th` at least as specifically.
///
/// Wide tables. A table never makes a column narrower than its longest word,
/// so a 5-column textbook table (Table 9.1) came out wider than a phone and
/// its last columns were cut off. A table that doesn't fit gets the class
/// `koios-tight` (see `script`), which:
/// - hyphenates cells, so a column can shrink below a whole word
///   ("Commu-nication"), but never splits off fewer than 3 letters;
/// - caps the book's right padding per cell at 0.4em (it was 1em, five times
///   over: ~20 points too wide);
/// - drops the book's hanging indent inside cells, which wastes width and
///   reads as a staircase in a narrow column.
/// Only tables that don't fit: when every table was hyphenated (Nov 7), a
/// 4-column table that fits an iPad mini with whole words got columns one
/// syllable wide ("com- / pany / in- / for-"), because the browser then
/// handed the width to the wordiest columns. `overflow-wrap: anywhere` was
/// tried and rejected: it split words at random letters ("blo gs").
///
/// Opening a table. A squeezed table is still cramped on a phone, so a tap
/// in its middle (outside the outer 30% on each side, which turn pages)
/// sends a copy of it to the app, which shows it full width
/// (`TableViewController`). Its caption says so. The tap is marked handled
/// (`preventDefault`), which makes Readium skip it, so the toolbar doesn't
/// toggle as well.
enum ReaderStyleFixes {
    /// The script message a tapped table arrives under.
    static let tableMessage = "koiosTable"

    static let css = [
        ":root { overflow-wrap: break-word; }",
        "thead, th { position: static !important; }",
        "table.koios-tight td, table.koios-tight th { -webkit-hyphens: auto; hyphens: auto;"
            + " -webkit-hyphenate-limit-before: 3; -webkit-hyphenate-limit-after: 3; hyphenate-limit-chars: 7 3 3;"
            + " padding-right: 0.4em !important; }",
        // Paragraphs only: a list's left margin is where its bullets sit.
        "table.koios-tight td p, table.koios-tight th p { margin-left: 0 !important; text-indent: 0 !important; }",
        "table.koios-tight > caption::after { content: ' \\00B7  Tap to open'; font-style: normal; font-size: 0.8em; opacity: 0.7; }",
    ].joined(separator: " ")

    /// Marks each table that's wider than the page as `koios-tight`, and
    /// re-checks when the layout changes (font size, rotation). Each check
    /// first takes the class off and measures the table at its natural width,
    /// so a table that fits again goes back to normal; the result is the same
    /// every time for the same layout, so the re-check can't loop.
    static let script = """
    (function () {
        function contentWidth(element) {
            var style = getComputedStyle(element);
            return element.clientWidth - parseFloat(style.paddingLeft) - parseFloat(style.paddingRight);
        }
        function fit(table) {
            var parent = table.parentElement;
            if (!parent) { return; }
            table.classList.remove('koios-tight');
            if (table.offsetWidth > contentWidth(parent) + 1) { table.classList.add('koios-tight'); }
        }
        function fitAll() {
            Array.prototype.forEach.call(document.querySelectorAll('table'), fit);
        }
        fitAll();
        if (window.ResizeObserver && document.body) {
            new ResizeObserver(fitAll).observe(document.body);
        }

        // Readium recognises taps from pointer events (down, then up), and
        // skips a pointerup that was marked handled. So: a short, quick tap
        // on a squeezed table opens it and marks its pointerup handled;
        // drags (page swipes) and long presses (text selection) pass through.
        // Capture phase, so these run before Readium's listeners.
        var handler = window.webkit && webkit.messageHandlers && webkit.messageHandlers.\(tableMessage);
        var pressed = null;
        function tableFor(event) {
            var target = event.target instanceof Element ? event.target : event.target && event.target.parentElement;
            var table = target && target.closest('table.koios-tight');
            if (!handler || !table) { return null; }
            if (target.closest('a, button, input, select, textarea, audio, video')) { return null; }
            if (!getSelection().isCollapsed) { return null; }
            var x = event.clientX / window.innerWidth;
            if (x < 0.3 || x > 0.7) { return null; }
            return table;
        }
        function open(table) {
            var copy = table.cloneNode(true);
            copy.classList.remove('koios-tight');
            // The book's own styles, not Readium's (they paginate) or Koios's.
            var css = [];
            Array.prototype.forEach.call(document.styleSheets, function (sheet) {
                if (sheet.ownerNode && sheet.ownerNode.id === 'koios-style') { return; }
                if ((sheet.href || '').indexOf('readium-css') !== -1) { return; }
                try {
                    Array.prototype.forEach.call(sheet.cssRules, function (rule) { css.push(rule.cssText); });
                } catch (error) {}
            });
            handler.postMessage({ html: copy.outerHTML, css: css.join('\\n'), lang: document.documentElement.lang || '' });
        }
        document.addEventListener('pointerdown', function (event) {
            var table = tableFor(event);
            pressed = table ? { table: table, x: event.clientX, y: event.clientY, time: Date.now() } : null;
        }, true);
        document.addEventListener('pointerup', function (event) {
            var press = pressed;
            pressed = null;
            if (!press) { return; }
            var moved = Math.abs(event.clientX - press.x) + Math.abs(event.clientY - press.y);
            if (moved > 10 || Date.now() - press.time > 600) { return; }
            event.preventDefault();
            open(press.table);
        }, true);
        document.addEventListener('pointercancel', function () { pressed = null; }, true);
    })();
    """

    /// Runs as each chapter's HTML is parsed, before Readium measures pages
    /// on the load event, so the page count already includes the fix.
    static var userScript: WKUserScript {
        // JSON-encoded, so the CSS lands in the script as a proper string
        // literal whatever characters it holds.
        let cssLiteral = (try? String(data: JSONEncoder().encode(css), encoding: .utf8)) ?? "\"\""
        let source = """
        (function () {
            var style = document.createElement('style');
            style.id = 'koios-style';
            style.textContent = \(cssLiteral);
            (document.head || document.documentElement).appendChild(style);
        })();
        \(script)
        """
        return WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
    }
}
