import CryptoKit
import Foundation

enum HTMLBookError: Error, Equatable {
    case empty

    /// For the import error message ("<name> couldn't be read (<reason>).").
    var reason: String {
        switch self {
        case .empty: "the page has no text or pictures"
        }
    }
}

/// Turns one saved web page (.html / .htm) into an EPUB at import, the way
/// `MobiConverter` does for Kindle books. Koios stores the EPUB, so the
/// reader, covers, search and export all treat it as an ordinary EPUB.
///
/// What happens to the page:
/// - It's split into chapters, since Readium lays out one file at a time and
///   a whole novel in one file is slow to open and turn. AO3 downloads are
///   split at each chapter's heading block (`<h2 class="heading">`); any
///   other page at the biggest heading level that appears more than once.
///   The chapters become the table of contents.
/// - Pictures stored inside the page (`data:` URLs) become real image files.
/// - Nothing in the book can reach the internet: scripts, frames, embedded
///   players and forms are removed, and pictures that live online become a
///   "Picture (online)" link instead, so opening the book never loads
///   anything. (Koios is offline; a page could otherwise track the reader
///   with one tiny remote image.) A Content-Security-Policy in each chapter
///   backs this up in case something slips past the clean-up.
/// - `#links` inside the page are pointed at the chapter file that now holds
///   their target.
///
/// Chapters are plain HTML (`text/html`), not XHTML, like `Mobi6Book`: saved
/// pages are loose HTML, which the web view reads where an XML parser would
/// show an error page.
///
/// The file is untrusted. The tag scanner (`HTMLScanner`) never fails, sizes
/// are capped by the importer (`BookImporter.maxHTMLBytes`) and here.
enum HTMLConverter {
    /// A single embedded picture larger than this is dropped.
    static let maxImageBytes = 40 << 20
    /// More chapters than this are joined into the last one; a page with
    /// thousands of headings is a list, not a book.
    static let maxChapters = 2000

    static func epub(fromHTML data: Data, fileName: String) throws -> Data {
        try package(fromHTML: data, fileName: fileName).zipped()
    }

    static func package(fromHTML data: Data, fileName: String) throws -> EPUBPackage {
        let text = clean(decode(data))
        // Same bytes in, same identifier out, so importing the same page
        // twice is caught as the same book.
        let digest = SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined()
        return try HTMLBook(bytes: Array(text.utf8), fileName: fileName, identifier: "koios-html:\(digest)").package()
    }

    // MARK: Text encoding

    /// The page as text: byte-order mark first, then the charset the page
    /// declares, then UTF-8, then Windows-1252 (what browsers assume for old
    /// pages that say nothing).
    static func decode(_ data: Data) -> String {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { return String(decoding: data.dropFirst(3), as: UTF8.self) }
        if data.starts(with: [0xFF, 0xFE]), let text = String(data: data, encoding: .utf16LittleEndian) { return text }
        if data.starts(with: [0xFE, 0xFF]), let text = String(data: data, encoding: .utf16BigEndian) { return text }

        let start = String(decoding: data.prefix(4096), as: UTF8.self).lowercased()
        if let match = start.firstMatch(of: #/charset\s*=\s*["']?([a-z0-9_\-:.]{1,40})/#) {
            let name = String(match.output.1)
            let cfEncoding = CFStringConvertIANACharSetNameToEncoding(name as CFString)
            if cfEncoding != kCFStringEncodingInvalidId {
                var encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cfEncoding))
                // Browsers read "ISO-8859-1" as Windows-1252, which gives
                // curly quotes their proper characters.
                if encoding == .isoLatin1 { encoding = .windowsCP1252 }
                if encoding != .utf8, let text = String(data: data, encoding: encoding) { return text }
            }
        }
        if let text = String(data: data, encoding: .utf8) { return text }
        return String(data: data, encoding: .windowsCP1252) ?? String(decoding: data, as: UTF8.self)
    }

    /// Removes control characters. HTML forbids them, and byte 0x01 marks
    /// link placeholders while chapters are built.
    static func clean(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { $0.value < 0x20 && $0 != "\n" && $0 != "\r" && $0 != "\t" }) else { return text }
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: text.unicodeScalars.filter { $0.value >= 0x20 || $0 == "\n" || $0 == "\r" || $0 == "\t" })
        return String(scalars)
    }

    // MARK: Keeping the book offline

    /// Stylesheet text with every way to load something removed: `@import`,
    /// and `url(...)` / `image-set(...)` unless it's a `data:` URL.
    static func offlineCSS(_ css: String) -> String {
        var result = css.replacing(#/(?i)@import[^;]*;?/#, with: "")
        result = result.replacing(#/(?i)url\(\s*(["']?)([^)"']*)\1\s*\)/#) { match in
            match.output.2.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("data:") ? String(match.output.0) : "none"
        }
        result = result.replacing(#/(?i)image-set\(/#, with: "koios-removed(")
        // CSS escapes (`u\72l(`) could spell `url(` past the checks above.
        // No real stylesheet needs them in a property, so they're dropped.
        return result.replacingOccurrences(of: "\\", with: "")
    }

    /// Belt and braces for the clean-up: even if a remote picture, frame or
    /// plugin got through, the web view refuses to load it.
    static let contentSecurityPolicy = "img-src 'self' data:; media-src 'self' data:; frame-src 'none'; object-src 'none'"
}

/// One page being turned into chapters. Works on UTF-8 bytes, which is what
/// `HTMLScanner` reads.
private struct HTMLBook {
    let bytes: [UInt8]
    let fileName: String
    let identifier: String
    let segments: [HTMLScanner.Segment]

    init(bytes: [UInt8], fileName: String, identifier: String) {
        self.bytes = bytes
        self.fileName = fileName
        self.identifier = identifier
        segments = HTMLScanner.segments(bytes)
    }

    /// Removed together with everything inside them.
    static let droppedWithContents: Set<String> = [
        "head", "title", "script", "style", "noscript", "template", "iframe", "frame", "frameset",
        "object", "embed", "applet", "video", "audio", "canvas", "select", "textarea", "button", "dialog",
    ]
    /// The tag goes, what's inside stays.
    static let droppedTags: Set<String> = ["html", "body", "link", "meta", "base", "form", "input", "source", "track", "param", "portal"]
    /// Never have a closing tag.
    static let voidTags: Set<String> = ["area", "br", "col", "hr", "img", "wbr", "image"]
    /// Starting one of these closes an open `<p>`, as the browser does.
    static let closesParagraph: Set<String> = [
        "address", "article", "aside", "blockquote", "div", "dl", "fieldset", "figure", "footer", "h1", "h2", "h3",
        "h4", "h5", "h6", "header", "hr", "main", "nav", "ol", "p", "pre", "section", "table", "ul",
    ]
    /// Attributes that load something or run something.
    static let droppedAttributes: Set<String> = ["srcset", "sizes", "background", "poster", "ping", "formaction", "action", "integrity", "crossorigin", "loading", "lowsrc", "dynsrc", "longdesc"]

    func text(_ range: Range<Int>) -> String { String(decoding: bytes[range], as: UTF8.self) }

    /// The text inside the element whose start tag is `segments[open]`.
    func innerText(from open: Int) -> String {
        guard let name = segments[open].tag?.name else { return "" }
        var depth = 0
        var end = segments.count
        for index in (open + 1) ..< segments.count {
            guard let tag = segments[index].tag, tag.name == name else { continue }
            if tag.isClosing {
                if depth == 0 { end = index; break }
                depth -= 1
            } else if !tag.selfClosing {
                depth += 1
            }
        }
        guard end > open + 1 else { return "" }
        return HTMLScanner.plainText(text(segments[open].range.upperBound ..< segments[end - 1].range.upperBound))
    }

    // MARK: Metadata

    func metadata() -> EPUBPackage.Metadata {
        var title: String?, firstHeading: String?, author: String?, description: String?, language: String?
        for (index, segment) in segments.enumerated() {
            guard let tag = segment.tag, !tag.isClosing else { continue }
            switch tag.name {
            case "title" where title == nil:
                title = innerText(from: index)
            case "h1" where firstHeading == nil:
                firstHeading = innerText(from: index)
            case "meta":
                let name = (tag["name"] ?? tag["property"])?.lowercased()
                let content = tag["content"].map(HTMLScanner.plainText)
                if ["author", "dc.creator", "dcterms.creator"].contains(name), author == nil { author = content }
                if ["description", "og:description"].contains(name), description == nil { description = content }
                if name == "og:title", title == nil { title = content }
            case "a" where tag["rel"]?.lowercased() == "author" && author == nil:
                author = innerText(from: index)
            case "html":
                language = tag["lang"] ?? tag["xml:lang"]
            default:
                break
            }
        }
        // AO3 titles read "Work - Author - Fandom"; the page's own heading is
        // just the work's name, so it wins when the title starts with it.
        if let heading = firstHeading, !heading.isEmpty, title.map({ $0.isEmpty || $0.hasPrefix(heading) }) ?? true {
            title = heading
        }
        let fallback = (fileName as NSString).deletingPathExtension
        return EPUBPackage.Metadata(
            title: title.flatMap { $0.isEmpty ? nil : $0 } ?? fallback,
            authors: author.flatMap { $0.isEmpty ? nil : [$0] } ?? [],
            description: description.flatMap { $0.isEmpty ? nil : $0 },
            language: language.flatMap { $0.isEmpty ? nil : $0 },
            identifier: identifier
        )
    }

    // MARK: Chapters

    struct Chapter {
        /// Segment indexes.
        var range: Range<Int>
        var heading: String?
        var html = ""
        var fileName = ""
        var hasContent = false
    }

    /// Where chapters start (segment indexes), with each one's heading.
    func chapterStarts() -> [(index: Int, heading: String)] {
        var headings: [(index: Int, level: Int, ao3: Bool)] = []
        for (index, segment) in segments.enumerated() {
            guard let tag = segment.tag, !tag.isClosing, tag.name.count == 2, tag.name.first == "h",
                  let level = Int(tag.name.dropFirst()), (1 ... 6).contains(level) else { continue }
            let classes = (tag["class"] ?? "").lowercased().split(separator: " ")
            // AO3's hidden "Preface"/"Afterword" headings, there for Calibre.
            if classes.contains("toc-heading") { continue }
            headings.append((index, level, classes.contains("heading")))
        }

        var chosen = headings.filter(\.ao3)
        if chosen.count < 2 {
            // The biggest level used more than once (one <h1> is the title).
            let level = (1 ... 3).first { level in headings.filter { $0.level == level }.count >= 2 }
            chosen = level.map { level in headings.filter { $0.level == level } } ?? []
        }
        var starts = chosen.prefix(HTMLConverter.maxChapters).map { (index: moveBack($0.index), heading: innerText(from: $0.index)) }

        // AO3's end notes for the whole work ("Afterword") get their own page.
        if !headings.filter(\.ao3).isEmpty,
           let afterword = segments.firstIndex(where: { $0.tag?.isClosing == false && $0.tag?["id"] == "afterword" }),
           afterword > (starts.last?.index ?? 0) {
            starts.append((afterword, "Afterword"))
        }
        return starts
    }

    /// Moves a chapter start back over start tags and white space that come
    /// right before the heading (AO3 wraps each heading in two `<div>`s), so
    /// those wrappers open in the new chapter instead of being left empty at
    /// the end of the previous one.
    func moveBack(_ index: Int) -> Int {
        var start = index
        while start > 0 {
            let previous = segments[start - 1]
            if let tag = previous.tag {
                guard !tag.isClosing, tag.name != "!" || text(previous.range).hasPrefix("<!--"),
                      !Self.voidTags.contains(tag.name), !Self.droppedWithContents.contains(tag.name),
                      !Self.droppedTags.contains(tag.name) else { break }
            } else if !text(previous.range).allSatisfy(\.isWhitespace) {
                break
            }
            start -= 1
        }
        return start
    }

    func package() throws -> EPUBPackage {
        let metadata = metadata()
        let starts = chapterStarts()

        var chapters: [Chapter] = []
        let bounds = [0] + Set(starts.map(\.index).filter { $0 > 0 && $0 < segments.count }).sorted() + [segments.count]
        for (lower, upper) in zip(bounds, bounds.dropFirst()) where upper > lower {
            chapters.append(Chapter(range: lower ..< upper, heading: starts.first { $0.index == lower }?.heading))
        }
        if chapters.isEmpty { chapters = [Chapter(range: 0 ..< segments.count)] }

        // Which chapter holds each id, for `#links`.
        var targets: [String: Int] = [:]
        for (number, chapter) in chapters.enumerated() {
            for segment in segments[chapter.range] {
                guard let tag = segment.tag, !tag.isClosing else { continue }
                for key in ["id", "name"] {
                    if let id = tag[key], !id.isEmpty, targets[id] == nil { targets[id] = number }
                }
            }
        }

        var renderer = Renderer(book: self, targets: targets)
        for index in chapters.indices {
            let (html, hasContent) = renderer.render(chapters[index].range)
            chapters[index].html = html
            chapters[index].hasContent = hasContent
        }

        let kept = chapters.indices.filter { chapters[$0].hasContent }
        guard !kept.isEmpty else { throw HTMLBookError.empty }
        for (number, index) in kept.enumerated() {
            chapters[index].fileName = String(format: "part%04d.html", number + 1)
        }
        /// The file for chapter `number`, or the nearest kept one after it.
        func file(for number: Int) -> String {
            chapters[kept.first { $0 >= number } ?? kept.last!].fileName
        }

        var package = EPUBPackage(metadata: metadata)
        package.resources.append(EPUBPackage.File(path: "style.css", data: Data((Self.css + "\n" + renderer.stylesheet).utf8), mediaType: "text/css"))
        package.resources += renderer.images
        for index in kept {
            let body = String(decoding: Mobi6Book.replaceLinkPlaceholders(Array(chapters[index].html.utf8)) { file(for: $0) }, as: UTF8.self)
            let page = """
            <!DOCTYPE html>
            <html\(metadata.language.map { " lang=\"\(EPUBPackage.xml($0))\"" } ?? "")><head><meta charset="utf-8"/>\
            <meta http-equiv="Content-Security-Policy" content="\(HTMLConverter.contentSecurityPolicy)"/>\
            <title>\(EPUBPackage.xml(chapters[index].heading ?? metadata.title))</title>\
            <link rel="stylesheet" type="text/css" href="style.css"/></head>
            <body>\(body)</body></html>
            """
            package.spine.append(EPUBPackage.File(path: chapters[index].fileName, data: Data(page.utf8), mediaType: "text/html"))
        }

        // Contents: the opening pages (AO3's title, tags and summary) under
        // the book's title, then each chapter by its heading.
        package.toc = kept.compactMap { index in
            let label = chapters[index].heading.flatMap { $0.isEmpty ? nil : $0 } ?? (index == kept.first ? metadata.title : nil)
            return label.map { EPUBPackage.TOCEntry(label: $0, href: chapters[index].fileName) }
        }
        return package
    }

    /// Readable defaults for pages that bring no styling of their own.
    static let css = """
    img { max-width: 100%; height: auto; }
    a.koios-online-picture { display: inline-block; margin: 0.5em 0; }
    """
}

// MARK: - Rendering

/// Writes chapters one after another, keeping track of which elements are
/// open, so a chapter that starts inside a `<div>` reopens it and one that
/// ends inside it closes it: every chapter file is balanced on its own.
private struct Renderer {
    let book: HTMLBook
    let targets: [String: Int]

    /// Elements open where the previous chapter stopped: name and the start
    /// tag as written, without its `id` (an id must stay unique).
    var open: [(name: String, reopen: String)] = []
    var images: [EPUBPackage.File] = []
    var stylesheet = ""
    /// Each embedded picture written once, even when the page repeats it.
    var imagePaths: [String: String] = [:]

    init(book: HTMLBook, targets: [String: Int]) {
        self.book = book
        self.targets = targets
        // Stylesheets from anywhere in the page, made offline. Print-only
        // ones are skipped.
        for (index, segment) in book.segments.enumerated() {
            guard let tag = segment.tag, tag.name == "style", !tag.isClosing,
                  !(tag["media"]?.lowercased().contains("print") ?? false) && !(tag["media"]?.lowercased() == "speech"),
                  index + 1 < book.segments.count, book.segments[index + 1].tag == nil else { continue }
            stylesheet += HTMLConverter.offlineCSS(book.text(book.segments[index + 1].range)) + "\n"
        }
    }

    mutating func render(_ range: Range<Int>) -> (html: String, hasContent: Bool) {
        var out = open.map(\.reopen).joined()
        var hasContent = false
        var skipping: (name: String, depth: Int)?

        for index in range {
            let segment = book.segments[index]
            guard let tag = segment.tag else {
                if skipping == nil {
                    let text = book.text(segment.range)
                    out += text
                    if !hasContent, !HTMLScanner.plainText(text).trimmingCharacters(in: .whitespacesAndNewlines.union(["\u{A0}"])).isEmpty {
                        hasContent = true
                    }
                }
                continue
            }

            if let current = skipping {
                // A page that never closes <head> still starts its text at <body>.
                if current.name == "head", tag.name == "body", !tag.isClosing {
                    skipping = nil
                    continue
                }
                if tag.name == current.name, !tag.selfClosing {
                    if tag.isClosing {
                        skipping = current.depth == 0 ? nil : (current.name, current.depth - 1)
                    } else {
                        skipping = (current.name, current.depth + 1)
                    }
                }
                continue
            }
            if tag.name == "!" { continue } // comments and doctype
            if HTMLBook.droppedWithContents.contains(tag.name) {
                if !tag.isClosing, !tag.selfClosing { skipping = (tag.name, 0) }
                continue
            }
            if HTMLBook.droppedTags.contains(tag.name) { continue }

            if tag.isClosing {
                // A close tag with nothing open to close is a stray; skip it.
                guard let position = open.lastIndex(where: { $0.name == tag.name }) else { continue }
                for element in open[position...].reversed() { out += "</\(element.name)>" }
                open.removeSubrange(position...)
                continue
            }

            if tag.name == "img" || tag.name == "image" {
                if let picture = picture(tag) { out += picture; hasContent = true }
                continue
            }

            // What the browser would close by itself.
            if HTMLBook.closesParagraph.contains(tag.name), open.last?.name == "p" {
                open.removeLast()
                out += "</p>"
            }
            if tag.name == "li", let position = open.lastIndex(where: { $0.name == "li" }),
               !open[position...].contains(where: { $0.name == "ul" || $0.name == "ol" }) {
                for element in open[position...].reversed() { out += "</\(element.name)>" }
                open.removeSubrange(position...)
            }

            let attributes = safeAttributes(tag)
            let isVoid = HTMLBook.voidTags.contains(tag.name)
            out += Self.build(tag.name, attributes)
            if isVoid { continue }
            if tag.selfClosing {
                // `<div/>` from an XHTML page: an HTML parser would leave it
                // open, so close it here.
                out += "</\(tag.name)>"
                continue
            }
            open.append((tag.name, Self.build(tag.name, attributes.filter { $0.name != "id" && $0.name != "name" })))
        }

        // A dropped element left open at the end of the chapter (a stray
        // `<script>` with no end) stays skipped only within this chapter.
        for element in open.reversed() { out += "</\(element.name)>" }
        return (out, hasContent)
    }

    /// Attributes kept on an element: nothing that runs script or loads a
    /// file, and `#links` pointed at their chapter.
    func safeAttributes(_ tag: HTMLScanner.Tag) -> [(name: String, value: String?)] {
        var kept: [(name: String, value: String?)] = []
        for attribute in tag.attributes {
            let name = attribute.name
            if name.hasPrefix("on") || HTMLBook.droppedAttributes.contains(name) || name.contains(":") && name != "xml:lang" { continue }
            let value = attribute.value.map(Self.decodeEntities)
            switch name {
            case "href":
                guard let value else { continue }
                if value.hasPrefix("#") {
                    let id = String(value.dropFirst())
                    // A placeholder for the chapter's file, swapped once
                    // empty chapters are dropped (`replaceLinkPlaceholders`).
                    if let number = targets[id] { kept.append((name, "\u{1}\(number)\u{1}#\(id)")) }
                } else if tag.name == "a", let scheme = URL(string: value)?.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) {
                    // Links out open in Safari when tapped; they load nothing on their own.
                    kept.append((name, value))
                }
                // Anything else (relative paths to files Koios doesn't have, javascript:) goes.
            case "src", "data", "codebase", "cite", "xmlns", "manifest":
                continue
            case "style":
                if let value { kept.append((name, HTMLConverter.offlineCSS(value))) }
            default:
                kept.append((name, value))
            }
        }
        return kept
    }

    /// An embedded picture becomes a file in the EPUB. One that lives online
    /// becomes a link to it, which the reader can tap to open in Safari.
    mutating func picture(_ tag: HTMLScanner.Tag) -> String? {
        let source = (tag["src"] ?? tag["href"] ?? tag["xlink:href"]).map(Self.decodeEntities)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let alt = tag["alt"].map(Self.decodeEntities).flatMap { $0.isEmpty ? nil : $0 }
        var kept = safeAttributes(tag).filter { !["width", "height", "alt"].contains($0.name) }
        if source.lowercased().hasPrefix("data:") {
            guard let path = embeddedImage(source) else { return alt.map(EPUBPackage.xml) }
            kept.append(("src", path))
            kept.append(("alt", alt ?? ""))
            return Self.build("img", kept)
        }
        if let url = URL(string: source), ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            let label = alt.map { "Picture (online): \($0)" } ?? "Picture (online)"
            return Self.build("a", [("class", "koios-online-picture"), ("href", source)]) + EPUBPackage.xml(label) + "</a>"
        }
        return alt.map(EPUBPackage.xml)
    }

    /// `data:image/png;base64,...` → `images/00001.png`.
    mutating func embeddedImage(_ url: String) -> String? {
        if let path = imagePaths[url] { return path }
        guard let comma = url.firstIndex(of: ",") else { return nil }
        let header = url[url.index(url.startIndex, offsetBy: 5) ..< comma].lowercased()
        let parts = header.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        let extensions = ["image/jpeg": "jpg", "image/jpg": "jpg", "image/png": "png", "image/gif": "gif", "image/webp": "webp", "image/svg+xml": "svg", "image/avif": "avif"]
        guard let type = parts.first, let ext = extensions[type] else { return nil }
        let payload = url[url.index(after: comma)...]
        let data: Data?
        if parts.contains("base64") {
            data = Data(base64Encoded: payload.filter { !$0.isWhitespace }, options: .ignoreUnknownCharacters)
        } else {
            data = payload.removingPercentEncoding.map { Data($0.utf8) }
        }
        guard let data, !data.isEmpty, data.count <= HTMLConverter.maxImageBytes else { return nil }
        let path = String(format: "images/%05d.%@", images.count + 1, ext)
        images.append(EPUBPackage.File(path: path, data: data, mediaType: type == "image/jpg" ? "image/jpeg" : type))
        imagePaths[url] = path
        return path
    }

    /// Attribute values arrive as written; `build` writes them escaped, so
    /// entities are decoded first to avoid `&amp;amp;`.
    static func decodeEntities(_ value: String) -> String {
        guard value.contains("&") else { return value }
        var text = value
        for (entity, character) in [("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", "\u{A0}")] {
            text = text.replacingOccurrences(of: entity, with: character)
        }
        text = text.replacing(#/&#(x?)([0-9A-Fa-f]{1,6});/#) { match in
            let number = UInt32(match.output.2, radix: match.output.1.isEmpty ? 10 : 16)
            return number.flatMap(Unicode.Scalar.init).map { String(Character($0)) } ?? ""
        }
        return text.replacingOccurrences(of: "&amp;", with: "&")
    }

    static func build(_ name: String, _ attributes: [(name: String, value: String?)]) -> String {
        var tag = "<\(name)"
        for attribute in attributes {
            tag += " \(attribute.name)"
            if let value = attribute.value {
                tag += "=\"\(value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;"))\""
            }
        }
        return tag + ">"
    }
}
