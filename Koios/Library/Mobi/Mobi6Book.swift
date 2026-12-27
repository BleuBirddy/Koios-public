import Foundation

/// A classic MOBI (version 6 and older): one long HTML document, split into
/// EPUB files with the Mobipocket-only markup fixed up on the way.
///
/// - Each `<mbp:pagebreak>` starts a new file. Readium lays a book out in
///   columns, where CSS page breaks don't work, so a new file is the only way
///   to keep "this starts on a new page".
/// - `<a filepos=N>` links point at byte N of the text. An empty
///   `<span id="fpN">` is put at that byte and the link becomes an ordinary
///   `href`. A span, not an `<a>`, since a target can sit inside a link and
///   HTML closes a link when another one opens.
/// - `<img recindex=N>` becomes a real image path.
/// - Kindle's `height`/`width` on paragraphs (space above, first-line
///   indent) become CSS, and `<font>` becomes a span sized in em, so
///   Readium's text-size setting still scales it.
/// - The table of contents comes from the book's own contents page (the
///   `<guide>` entry of type "toc"), else from headings.
///
/// Chapters are written as plain HTML (`text/html`), not XHTML: MOBI markup
/// is loose (unquoted attributes, unclosed tags), and the web view's HTML
/// parser accepts it where an XML parser would show an error page.
struct Mobi6Book {
    let metadata: EPUBPackage.Metadata
    /// The book's HTML as stored, decompressed. Still raw bytes: `filepos`
    /// links are byte offsets into this, so it's only decoded to text after
    /// the links are resolved.
    let text: [UInt8]
    let encoding: String.Encoding
    let resources: [Int: MobiResource]
    let coverResource: Int?

    init(file: MobiFile, header: MobiHeader) throws {
        metadata = header.metadata(fileName: file.name)
        text = try header.text(in: file)
        encoding = header.encoding
        let found = MobiResource.all(in: file, from: header.firstResource)
        resources = found
        coverResource = header.coverResource.flatMap { found[$0] == nil ? nil : $0 }
    }

    struct Chapter {
        let range: Range<Int>
        var html: [UInt8] = []
        var fileName = ""
        var heading: String?
    }

    func package() -> EPUBPackage {
        let segments = HTMLScanner.segments(text)

        // Body and head.
        var bodyStart = 0, bodyEnd = text.count
        if let body = segments.first(where: { $0.tag?.name == "body" && $0.tag?.isClosing == false }) { bodyStart = body.range.upperBound }
        if let close = segments.last(where: { $0.tag?.name == "body" && $0.tag?.isClosing == true }), close.range.lowerBound >= bodyStart {
            bodyEnd = close.range.lowerBound
        }

        // Link targets, the contents page, and page breaks.
        var targets = Set<Int>()
        var tocTarget: Int?
        var breaks: [Int] = []
        for segment in segments {
            guard let tag = segment.tag, !tag.isClosing else { continue }
            if let position = tag["filepos"].flatMap(Self.number) {
                targets.insert(position)
                if tag.name == "reference", tag["type"]?.lowercased() == "toc" { tocTarget = position }
            }
            if tag.name == "mbp:pagebreak", segment.range.lowerBound > bodyStart, segment.range.lowerBound < bodyEnd {
                breaks.append(segment.range.lowerBound)
            }
        }

        // Breaks are in order and strictly inside the body, so these rise.
        let bounds = [bodyStart] + breaks + [bodyEnd]
        var chapters = zip(bounds, bounds.dropFirst()).map { Chapter(range: $0 ..< $1) }
        if chapters.isEmpty { chapters = [Chapter(range: bodyStart ..< max(bodyStart, bodyEnd))] }
        let sortedTargets = targets.sorted()

        // Pass 1: each chapter's HTML. Links need file names, which depend
        // on which chapters turn out empty, so they get placeholders that
        // pass 2 swaps.
        for index in chapters.indices {
            chapters[index].html = render(chapters[index].range, segments: segments, targets: sortedTargets)
            chapters[index].heading = firstHeading(in: chapters[index].range, segments: segments)
        }
        let kept = chapters.indices.filter { hasContent(chapters[$0].html) }
        let keptChapters = kept.isEmpty ? [0] : kept
        for (number, index) in keptChapters.enumerated() {
            chapters[index].fileName = String(format: "part%04d.html", number + 1)
        }

        /// The file holding byte `position`, or the nearest kept one after it.
        func file(for position: Int) -> String {
            let index = chapters.lastIndex { $0.range.lowerBound <= position } ?? 0
            let next = keptChapters.first { $0 >= index } ?? keptChapters.last!
            return chapters[next].fileName
        }
        func href(for position: Int) -> String {
            let name = file(for: position)
            let inside = chapters.contains { $0.fileName == name && $0.range.contains(position) }
            return inside ? "\(name)#fp\(position)" : name
        }

        var package = EPUBPackage(metadata: metadata)
        package.resources.append(EPUBPackage.File(path: "style.css", data: Data(Self.css.utf8), mediaType: "text/css"))
        for index in keptChapters {
            let html = Self.replaceLinkPlaceholders(chapters[index].html) { href(for: $0) }
            let page = EPUBPackage.htmlDocument(title: chapters[index].heading ?? metadata.title, stylesheets: ["style.css"], body: decode(html))
            package.spine.append(EPUBPackage.File(path: chapters[index].fileName, data: Data(page.utf8), mediaType: "text/html"))
        }
        for (number, resource) in resources.sorted(by: { $0.key < $1.key }) {
            package.resources.append(EPUBPackage.File(path: resource.path(number: number), data: resource.data, mediaType: resource.mediaType, isCover: number == coverResource))
        }

        // A cover page first, unless the text already shows the cover.
        if let cover = coverResource, let image = resources[cover],
           !segments.contains(where: { $0.tag?.name == "img" && $0.tag?["recindex"].flatMap(Self.number) == cover }) {
            package.addCoverPage(imagePath: image.path(number: cover))
        }

        // Table of contents.
        var entries = tocTarget.map { tableOfContents(from: $0, segments: segments, chapters: chapters) } ?? []
        if entries.isEmpty {
            entries = keptChapters.compactMap { index in
                chapters[index].heading.map { ($0, chapters[index].range.lowerBound) }
            }
        }
        package.toc = entries.map { EPUBPackage.TOCEntry(label: $0.label, href: href(for: $0.target)) }
        return package
    }

    // MARK: Rendering

    /// Marks a link to byte N until file names are known: `\u{1}N\u{1}`.
    /// Byte 0x01 never appears in book text.
    private static let placeholder: UInt8 = 0x01

    private func render(_ range: Range<Int>, segments: [HTMLScanner.Segment], targets: [Int]) -> [UInt8] {
        var out: [UInt8] = []
        var nextTarget = targets.firstIndex { $0 >= range.lowerBound } ?? targets.count

        func anchors(before position: Int) {
            while nextTarget < targets.count, targets[nextTarget] < position, targets[nextTarget] < range.upperBound {
                out += Array("<span id=\"fp\(targets[nextTarget])\"></span>".utf8)
                nextTarget += 1
            }
        }

        let first = segments.firstIndex { $0.range.upperBound > range.lowerBound } ?? segments.count
        for segment in segments[first...] {
            guard segment.range.lowerBound < range.upperBound else { break }
            let start = max(segment.range.lowerBound, range.lowerBound)
            let end = min(segment.range.upperBound, range.upperBound)
            if let tag = segment.tag {
                anchors(before: end)
                if let rewritten = rewrite(tag, raw: text[segment.range]) { out += rewritten }
            } else {
                var position = start
                while position < end {
                    // Text up to the next target, then its anchor.
                    var stop = end
                    if nextTarget < targets.count, targets[nextTarget] < end { stop = max(position, targets[nextTarget]) }
                    // Never split a UTF-8 character.
                    if encoding == .utf8 {
                        while stop < end, stop > position, text[stop] & 0xC0 == 0x80 { stop += 1 }
                    }
                    out += text[position ..< stop]
                    position = stop
                    anchors(before: position + 1)
                    if stop == end { break }
                }
            }
        }
        anchors(before: range.upperBound)
        return out
    }

    private static let blockTags: Set<String> = ["p", "div", "blockquote", "h1", "h2", "h3", "h4", "h5", "h6", "li", "ul", "ol", "dl", "dt", "dd"]

    /// The tag as it goes into the EPUB, or nil to drop it.
    private func rewrite(_ tag: HTMLScanner.Tag, raw: ArraySlice<UInt8>) -> [UInt8]? {
        let name = tag.name
        if name.hasPrefix("mbp:") || ["guide", "reference", "html", "head", "body"].contains(name) {
            return nil
        }
        if tag.isClosing {
            switch name {
            case "font": return Array("</span>".utf8)
            case "img": return nil
            default: return Array(raw)
            }
        }

        switch name {
        case "a":
            guard let position = tag["filepos"].flatMap(Self.number) else { return Array(raw) }
            var attributes = tag.attributes.filter { $0.name != "filepos" && $0.name != "href" }
            attributes.append(("href", "\u{1}\(position)\u{1}"))
            return Self.build("a", attributes, selfClosing: false)

        case "img":
            let number = [tag["recindex"], tag["hirecindex"], tag["lorecindex"]].lazy.compactMap { $0.flatMap(Self.number) }.first
            guard let number, let image = resources[number] else { return nil }
            var attributes = tag.attributes.filter { !["recindex", "hirecindex", "lorecindex", "src", "width", "height"].contains($0.name) }
            attributes.append(("src", image.path(number: number)))
            return Self.build("img", attributes, selfClosing: false)

        case "font":
            var style: [String] = []
            if let size = tag["size"].flatMap(Self.fontSize) { style.append("font-size: \(size)") }
            if let color = tag["color"], Self.isSafeCSSValue(color) { style.append("color: \(color)") }
            return Self.build("span", style.isEmpty ? [] : [("style", style.joined(separator: "; "))], selfClosing: false)

        case _ where Self.blockTags.contains(name) && (tag["height"] != nil || tag["width"] != nil):
            var style: [String] = []
            if let height = tag["height"].flatMap(Self.length) { style.append("margin-top: \(height)") }
            if let width = tag["width"].flatMap(Self.length) { style.append("text-indent: \(width)") }
            var attributes = tag.attributes.filter { $0.name != "height" && $0.name != "width" && $0.name != "style" }
            let all = (tag["style"].map { [$0] } ?? []) + style
            if !all.isEmpty { attributes.append(("style", all.joined(separator: "; "))) }
            return Self.build(name, attributes, selfClosing: tag.selfClosing)

        default:
            return Array(raw)
        }
    }

    /// Swaps each link placeholder for its href.
    static func replaceLinkPlaceholders(_ html: [UInt8], href: (Int) -> String) -> [UInt8] {
        guard html.contains(placeholder) else { return html }
        var out: [UInt8] = []
        out.reserveCapacity(html.count)
        var i = 0
        while i < html.count {
            if html[i] == placeholder, let close = html[(i + 1)...].firstIndex(of: placeholder),
               let position = Int(String(decoding: html[(i + 1) ..< close], as: UTF8.self)) {
                out += Array(href(position).utf8)
                i = close + 1
            } else {
                out.append(html[i])
                i += 1
            }
        }
        return out
    }

    private func hasContent(_ html: [UInt8]) -> Bool {
        let text = decode(html)
        if text.range(of: "<img", options: .caseInsensitive) != nil { return true }
        return !HTMLScanner.plainText(text).trimmingCharacters(in: .whitespacesAndNewlines.union(["\u{A0}"])).isEmpty
    }

    private func firstHeading(in range: Range<Int>, segments: [HTMLScanner.Segment]) -> String? {
        guard let open = segments.firstIndex(where: {
            range.contains($0.range.lowerBound) && ["h1", "h2", "h3"].contains($0.tag?.name ?? "") && $0.tag?.isClosing == false
        }), let name = segments[open].tag?.name,
            let close = segments[open...].firstIndex(where: { $0.tag?.name == name && $0.tag?.isClosing == true })
        else { return nil }
        let label = HTMLScanner.plainText(decode(Array(text[segments[open].range.upperBound ..< segments[close].range.lowerBound])))
        return label.isEmpty ? nil : label
    }

    /// Links on the book's own contents page, from its start to the end of
    /// that page.
    private func tableOfContents(from start: Int, segments: [HTMLScanner.Segment], chapters: [Chapter]) -> [(label: String, target: Int)] {
        let end = chapters.first { $0.range.contains(start) }?.range.upperBound ?? text.count
        var entries: [(label: String, target: Int)] = []
        var open: (target: Int, textStart: Int)?
        for segment in segments where segment.range.lowerBound >= start && segment.range.lowerBound < end {
            guard let tag = segment.tag, tag.name == "a" else { continue }
            if !tag.isClosing, let target = tag["filepos"].flatMap(Self.number) {
                open = (target, segment.range.upperBound)
            } else if tag.isClosing, let current = open {
                let label = HTMLScanner.plainText(decode(Array(text[current.textStart ..< segment.range.lowerBound])))
                if !label.isEmpty { entries.append((label, current.target)) }
                open = nil
            }
        }
        return entries
    }

    /// Book bytes as text. Windows-1252 leaves five byte values undefined,
    /// so a file that uses them falls back to Latin-1 instead of failing.
    func decode(_ bytes: [UInt8]) -> String {
        if encoding == .utf8 { return String(decoding: bytes, as: UTF8.self) }
        return String(bytes: bytes, encoding: encoding) ?? String(bytes: bytes, encoding: .isoLatin1) ?? ""
    }

    // MARK: Helpers

    static func number(_ value: String) -> Int? {
        Int(value.trimmingCharacters(in: .whitespaces))
    }

    /// Kindle lengths: "5em", "9pt", "-14pt", "0". Bare numbers are taken as
    /// em. Anything else is dropped rather than copied into CSS.
    static func length(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespaces).lowercased()
        guard let match = trimmed.wholeMatch(of: #/(-?[0-9]{1,4}(?:\.[0-9]{1,3})?)(em|pt|px|%)?/#) else { return nil }
        return "\(match.output.1)\(match.output.2.map(String.init) ?? "em")"
    }

    /// `<font size>`: 1...7 (3 is normal) or +n/-n from normal, as em so the
    /// reader's text size still applies.
    static func fontSize(_ value: String) -> String? {
        let scale: [Double] = [0.63, 0.82, 1, 1.13, 1.5, 2, 3]
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard var size = Int(trimmed.replacingOccurrences(of: "+", with: "")) else { return nil }
        if trimmed.hasPrefix("+") || trimmed.hasPrefix("-") { size += 3 }
        size = min(max(size, 1), 7)
        return size == 3 ? nil : "\(scale[size - 1])em"
    }

    static func isSafeCSSValue(_ value: String) -> Bool {
        value.wholeMatch(of: #/#?[A-Za-z0-9]{1,20}/#) != nil
    }

    static func build(_ name: String, _ attributes: [(name: String, value: String?)], selfClosing: Bool) -> [UInt8] {
        var tag = "<\(name)"
        for attribute in attributes {
            tag += " \(attribute.name)"
            if let value = attribute.value {
                tag += "=\"\(value.replacingOccurrences(of: "\"", with: "&quot;"))\""
            }
        }
        tag += selfClosing ? "/>" : ">"
        return Array(tag.utf8)
    }

    /// Kindle's defaults for MOBI text: no space between paragraphs, a
    /// first-line indent unless a paragraph sets its own.
    static let css = """
    p { margin: 0; text-indent: 1.5em; }
    blockquote { margin: 0 0 0 2em; }
    img { max-width: 100%; height: auto; }
    """
}

// MARK: - Scanning HTML

/// Splits Kindle HTML into text runs and tags. Lenient: unquoted attribute
/// values, attributes without values and stray `<` are all accepted.
/// Positions are byte offsets, which Kindle links depend on.
enum HTMLScanner {
    struct Tag {
        let name: String
        let isClosing: Bool
        let selfClosing: Bool
        let attributes: [(name: String, value: String?)]

        subscript(_ attribute: String) -> String? {
            attributes.first { $0.name == attribute }.flatMap(\.value)
        }
    }

    struct Segment {
        let range: Range<Int>
        /// Nil for text.
        let tag: Tag?
    }

    static func segments(_ bytes: [UInt8]) -> [Segment] {
        var result: [Segment] = []
        var textStart = 0
        var i = 0
        func flushText(upTo end: Int) {
            if end > textStart { result.append(Segment(range: textStart ..< end, tag: nil)) }
        }
        while i < bytes.count {
            guard bytes[i] == UInt8(ascii: "<"), i + 1 < bytes.count else { i += 1; continue }
            let next = bytes[i + 1]
            if next == UInt8(ascii: "!") || next == UInt8(ascii: "?") {
                // Comment, doctype or XML declaration: copied as is.
                let end: Int?
                if bytes[i...].starts(with: Array("<!--".utf8)) {
                    end = find(Array("-->".utf8), in: bytes, from: i + 4).map { $0 + 3 }
                } else {
                    end = bytes[i...].firstIndex(of: UInt8(ascii: ">")).map { $0 + 1 }
                }
                guard let end else { break }
                flushText(upTo: i)
                result.append(Segment(range: i ..< end, tag: Tag(name: "!", isClosing: false, selfClosing: false, attributes: [])))
                i = end
                textStart = end
                continue
            }
            let isLetter = (next | 0x20) >= UInt8(ascii: "a") && (next | 0x20) <= UInt8(ascii: "z")
            guard isLetter || next == UInt8(ascii: "/") else { i += 1; continue }
            guard let (tag, end) = parseTag(bytes, at: i) else { i += 1; continue }
            flushText(upTo: i)
            result.append(Segment(range: i ..< end, tag: tag))
            i = end
            textStart = end
            // Script and style contents are raw text in HTML: a `<` in
            // `if (a<b)` is not a tag, and reading it as one could swallow
            // the closing `</script>`. Everything up to the matching close
            // tag becomes one text run. (Added for HTML import.)
            if !tag.isClosing, !tag.selfClosing, rawTextTags.contains(tag.name) {
                let close = Array("</\(tag.name)".utf8)
                let stop = findIgnoringCase(close, in: bytes, from: end) ?? bytes.count
                i = stop
            }
        }
        flushText(upTo: bytes.count)
        return result
    }

    /// Text with tags removed, common entities decoded, and runs of white
    /// space collapsed. For labels only.
    static func plainText(_ html: String) -> String {
        var text = html.replacing(#/<[^>]*>/#, with: "")
        for (entity, character) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'")] {
            text = text.replacingOccurrences(of: entity, with: character)
        }
        text = text.replacing(#/&#(x?)([0-9A-Fa-f]{1,6});/#) { match in
            let number = UInt32(match.output.2, radix: match.output.1.isEmpty ? 10 : 16)
            return number.flatMap(Unicode.Scalar.init).map { String(Character($0)) } ?? ""
        }
        text = text.replacingOccurrences(of: "&amp;", with: "&")
        return text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// Elements whose contents the browser never reads as tags.
    static let rawTextTags: Set<String> = ["script", "style", "textarea", "title"]

    /// `needle` must be lowercase ASCII.
    private static func findIgnoringCase(_ needle: [UInt8], in bytes: [UInt8], from start: Int) -> Int? {
        var i = start
        while i + needle.count <= bytes.count {
            if bytes[i] == needle[0], (0 ..< needle.count).allSatisfy({ bytes[i + $0] | (needle[$0] >= 0x61 ? 0x20 : 0) == needle[$0] }) { return i }
            i += 1
        }
        return nil
    }

    private static func find(_ needle: [UInt8], in bytes: [UInt8], from start: Int) -> Int? {
        guard needle.count <= bytes.count else { return nil }
        var i = start
        while i + needle.count <= bytes.count {
            if bytes[i] == needle[0], bytes[i ..< i + needle.count].elementsEqual(needle) { return i }
            i += 1
        }
        return nil
    }

    /// Parses the tag starting at `<`; returns it and the index after `>`.
    private static func parseTag(_ bytes: [UInt8], at start: Int) -> (Tag, Int)? {
        var i = start + 1
        let closing = bytes[i] == UInt8(ascii: "/")
        if closing { i += 1 }
        func isSpace(_ b: UInt8) -> Bool { b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D || b == 0x0C }
        func isNameEnd(_ b: UInt8) -> Bool { isSpace(b) || b == UInt8(ascii: ">") || b == UInt8(ascii: "/") }
        func text(_ range: Range<Int>) -> String { String(decoding: bytes[range], as: UTF8.self) }

        let nameStart = i
        while i < bytes.count, !isNameEnd(bytes[i]) { i += 1 }
        guard i > nameStart, i - nameStart < 64 else { return nil }
        let name = text(nameStart ..< i).lowercased()

        var attributes: [(name: String, value: String?)] = []
        var selfClosing = false
        while i < bytes.count {
            while i < bytes.count, isSpace(bytes[i]) { i += 1 }
            guard i < bytes.count else { return nil }
            if bytes[i] == UInt8(ascii: ">") {
                return (Tag(name: name, isClosing: closing, selfClosing: selfClosing, attributes: attributes), i + 1)
            }
            if bytes[i] == UInt8(ascii: "/") { selfClosing = true; i += 1; continue }
            selfClosing = false
            let keyStart = i
            while i < bytes.count, !isNameEnd(bytes[i]), bytes[i] != UInt8(ascii: "=") { i += 1 }
            let key = text(keyStart ..< i).lowercased()
            while i < bytes.count, isSpace(bytes[i]) { i += 1 }
            var value: String?
            if i < bytes.count, bytes[i] == UInt8(ascii: "=") {
                i += 1
                while i < bytes.count, isSpace(bytes[i]) { i += 1 }
                guard i < bytes.count else { return nil }
                let quote = bytes[i]
                if quote == UInt8(ascii: "\"") || quote == UInt8(ascii: "'") {
                    guard let close = bytes[(i + 1)...].firstIndex(of: quote) else { return nil }
                    value = text(i + 1 ..< close)
                    i = close + 1
                } else {
                    let valueStart = i
                    while i < bytes.count, !isSpace(bytes[i]), bytes[i] != UInt8(ascii: ">") { i += 1 }
                    value = text(valueStart ..< i)
                }
            }
            if !key.isEmpty { attributes.append((key, value)) }
            if i == keyStart { i += 1 } // never stall on an odd byte
        }
        return nil
    }
}
