import Network
import ReadiumShared
import WebKit
import XCTest
@testable import Koios

/// Book pages must not reach the web (`PageNetworkBlock`). These load a chapter
/// in a real web view next to a counting server on 127.0.0.1, so they check what
/// WebKit actually does, not what the rules say. Each test also runs the same
/// page WITHOUT the rules as a control: if that stopped reaching the server, the
/// test could no longer see a leak.
@MainActor
final class PageNetworkBlockTests: XCTestCase {
    func testNativePublicationRequestsAreOffline() async throws {
        let result = await OfflinePublicationClient().stream(request: "https://example.invalid/cover") { _, _ in
            XCTFail("Native publication requests must never deliver remote content")
            return .success(())
        }
        guard case .failure(.offline) = result else {
            return XCTFail("Expected the offline policy to refuse the request")
        }
    }

    func testRulesCompile() async throws {
        let list = try await PageNetworkBlock.prepare()
        XCTAssertEqual(list.identifier, PageNetworkBlock.identifier)
        XCTAssertNotNil(PageNetworkBlock.compiled)
    }

    func testBookPageReachesNothingOnTheWeb() async throws {
        let server = try CountingServer()
        defer { server.stop() }
        let page = TestPage.leaky(port: server.port)

        let control = try await load(page, server: server, rules: false)
        XCTAssertGreaterThan(control.web.count, 5, "control: the unprotected page should reach the server; got \(control.web)")

        let held = try await load(page, server: server, rules: true)
        XCTAssertEqual(held.web, [], "with the rules, nothing reaches the web")
        // The book's own files still load, and its script still runs.
        XCTAssertTrue(held.book.contains("/local.css"), "the book's own stylesheet must still load: \(held.book)")
        XCTAssertTrue(held.book.contains("/local.js"), "the book's own script must still load: \(held.book)")
        XCTAssertEqual(held.title, "local script ran")
    }

    /// A classic MOBI keeps most of its markup when it's turned into an EPUB
    /// (the converter drops an `<img>` that isn't one of the file's own
    /// pictures, but copies scripts, stylesheet links and the rest as they are;
    /// KF8 is copied as it is), so it needs the same protection as any EPUB.
    func testConvertedKindleBookReachesNothingOnTheWeb() async throws {
        let server = try CountingServer()
        defer { server.stop() }
        let web = "http://127.0.0.1:\(server.port)"
        let html = """
        <html><body><p>Hello</p>\
        <img src="\(web)/mobi-img">\
        <script src="\(web)/mobi-script.js"></script>\
        <link rel="stylesheet" href="\(web)/mobi-css.css">\
        <script>fetch("\(web)/mobi-fetch")</script>\
        </body></html>
        """
        let package = try MobiConverter.package(fromMobi: TestMobi.build(html: html))
        let chapter = try XCTUnwrap(package.spine.first)
        let text = String(decoding: chapter.data, as: UTF8.self)
        XCTAssertTrue(text.contains("\(web)/mobi-script.js"), "control: the converter keeps the script: \(text)")

        let page = TestPage(html: text, files: [:])
        let control = try await load(page, server: server, rules: false)
        XCTAssertFalse(control.web.isEmpty, "control: the converted chapter should reach the server unprotected")

        let held = try await load(page, server: server, rules: true)
        XCTAssertEqual(held.web, [])
    }

    // MARK: Harness

    private struct Result {
        /// Paths the counting server saw.
        var web: [String]
        /// Paths served by the book's own scheme (`readium:`).
        var book: [String]
        var title: String
    }

    /// Loads `page` at `readium://x/page.html` (the scheme Readium serves a book from) and reports what was requested.
    private func load(_ page: TestPage, server: CountingServer, rules: Bool) async throws -> Result {
        server.reset()
        let handler = BookScheme(page: page)
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(handler, forURLScheme: "readium")
        if rules {
            configuration.userContentController.add(try await PageNetworkBlock.prepare())
        }
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 300, height: 600), configuration: configuration)
        let waiter = LoadWaiter()
        webView.navigationDelegate = waiter
        webView.load(URLRequest(url: URL(string: "readium://x/page.html")!))
        await waiter.wait()
        // Late requests: stylesheets and scripts still in flight, and anything
        // a script starts after load.
        try await Task.sleep(for: .seconds(2))
        let title = (try? await webView.evaluateJavaScript("document.title") as? String) ?? ""
        webView.stopLoading()
        return Result(web: server.paths, book: handler.paths, title: title)
    }
}

private struct TestPage {
    let html: String
    /// Files the page can load from its own scheme: path → (type, body).
    let files: [String: (type: String, body: String)]

    static func leaky(port: UInt16) -> TestPage {
        let web = "http://127.0.0.1:\(port)"
        let html = """
        <html><head><title>start</title>\
        <link rel="stylesheet" href="\(web)/a.css">\
        <link rel="stylesheet" href="local.css">\
        <style>@import url("\(web)/b.css"); @font-face { font-family: P; src: url(\(web)/c.woff2); } \
        body { font-family: P; background: url(\(web)/d.png); }</style>\
        <script src="\(web)/e.js"></script><script src="local.js"></script></head>\
        <body><img src="\(web)/f.png"><iframe src="\(web)/g.html"></iframe>\
        <object data="\(web)/h"></object>\
        <script>\
        fetch("\(web)/i"); var x = new XMLHttpRequest(); x.open("GET", "\(web)/j"); x.send();\
        try { new WebSocket("ws://127.0.0.1:\(port)/k"); } catch (e) {}\
        navigator.sendBeacon("\(web)/l", "x"); new Image().src = "\(web)/m.png";\
        var s = document.createElement("script"); s.src = "\(web)/n.js"; document.head.appendChild(s);\
        </script></body></html>
        """
        return TestPage(html: html, files: [
            "/local.css": ("text/css", "body { color: black; }"),
            "/local.js": ("text/javascript", "document.title = 'local script ran';"),
        ])
    }
}

/// Serves one page and a few files from the `readium:` scheme, as Readium serves a chapter.
private final class BookScheme: NSObject, WKURLSchemeHandler {
    private let page: TestPage
    private(set) var paths: [String] = []

    init(page: TestPage) {
        self.page = page
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        let url = task.request.url!
        paths.append(url.path)
        let (type, body) = url.path == "/page.html" ? ("text/html", page.html) : page.files[url.path] ?? ("text/plain", "")
        task.didReceive(URLResponse(url: url, mimeType: type, expectedContentLength: -1, textEncodingName: "utf-8"))
        task.didReceive(Data(body.utf8))
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}

private final class LoadWaiter: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var finished = false

    func wait() async {
        await withCheckedContinuation { continuation in
            if finished {
                continuation.resume()
            } else {
                self.continuation = continuation
                // Don't hang a test run on a page that never finishes.
                DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in self?.finish() }
            }
        }
    }

    private func finish() {
        finished = true
        continuation?.resume()
        continuation = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finish() }
}

/// A server on 127.0.0.1 that answers every request with a short body and
/// remembers the paths it was asked for.
private final class CountingServer {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "CountingServer")
    private let lock = NSLock()
    private var seen: [String] = []
    private(set) var port: UInt16 = 0

    struct StartError: Error {}

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        listener = try NWListener(using: parameters, on: .any)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready, .failed, .cancelled: ready.signal()
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in self?.serve(connection) }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success, let port = listener.port?.rawValue else { throw StartError() }
        self.port = port
    }

    var paths: [String] {
        lock.lock()
        defer { lock.unlock() }
        return seen
    }

    func reset() {
        lock.lock()
        seen = []
        lock.unlock()
    }

    func stop() { listener.cancel() }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, _ in
            if let data, let request = String(data: data, encoding: .utf8) {
                let path = request.split(separator: " ", maxSplits: 2).dropFirst().first.map(String.init) ?? "?"
                self?.lock.lock()
                self?.seen.append(path)
                self?.lock.unlock()
            }
            let response = "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok"
            connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}
