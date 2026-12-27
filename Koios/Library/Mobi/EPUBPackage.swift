import Foundation

/// An EPUB 3 to be written: what `Mobi6Book` and `KF8Book` produce. All
/// paths are inside the content folder (`OEBPS/`).
struct EPUBPackage {
    struct Metadata {
        var title: String
        var authors: [String] = []
        var publisher: String?
        var description: String?
        var language: String?
        var date: String?
        var identifier: String
    }

    struct File {
        let path: String
        let data: Data
        let mediaType: String
        var isCover = false
    }

    struct TOCEntry {
        let label: String
        let href: String
        /// 0 for top level.
        var depth = 0
    }

    var metadata: Metadata
    /// Reading order.
    var spine: [File] = []
    /// Images, fonts, stylesheets.
    var resources: [File] = []
    var toc: [TOCEntry] = []

    /// A page showing the cover image, put first in the reading order.
    /// Used when the book's text doesn't show the cover itself.
    mutating func addCoverPage(imagePath: String) {
        let page = Self.htmlDocument(title: "Cover", stylesheets: [], body: """
        <div style="text-align: center"><img src="\(Self.xml(imagePath))" alt="Cover" style="max-width: 100%; max-height: 95vh"/></div>
        """)
        spine.insert(File(path: "cover.html", data: Data(page.utf8), mediaType: "text/html"), at: 0)
    }

    func zipped() -> Data {
        var zip = ZipWriter()
        zip.add("mimetype", Data("application/epub+zip".utf8), compress: false)
        zip.add("META-INF/container.xml", Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
        </container>
        """.utf8))

        var manifest: [String] = []
        var itemrefs: [String] = []
        for (index, file) in spine.enumerated() {
            zip.add("OEBPS/\(file.path)", file.data)
            manifest.append(#"<item id="s\#(index)" href="\#(Self.xml(file.path))" media-type="\#(file.mediaType)"/>"#)
            itemrefs.append(#"<itemref idref="s\#(index)"/>"#)
        }
        for (index, file) in resources.enumerated() {
            // Images and fonts are already compressed.
            zip.add("OEBPS/\(file.path)", file.data, compress: !file.mediaType.hasPrefix("image/") && !file.mediaType.hasPrefix("font/"))
            let id = file.isCover ? "cover-image" : "r\(index)"
            manifest.append(#"<item id="\#(id)" href="\#(Self.xml(file.path))" media-type="\#(file.mediaType)"\#(file.isCover ? #" properties="cover-image""# : "")/>"#)
        }

        zip.add("OEBPS/nav.xhtml", Data(navDocument().utf8))
        manifest.append(#"<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>"#)

        var meta = [
            "<dc:identifier id=\"bookid\">\(Self.xml(metadata.identifier))</dc:identifier>",
            "<dc:title>\(Self.xml(metadata.title))</dc:title>",
            "<dc:language>\(Self.xml(metadata.language ?? "und"))</dc:language>",
            "<meta property=\"dcterms:modified\">2000-01-01T00:00:00Z</meta>",
        ]
        meta += metadata.authors.map { "<dc:creator>\(Self.xml($0))</dc:creator>" }
        if let value = metadata.publisher { meta.append("<dc:publisher>\(Self.xml(value))</dc:publisher>") }
        if let value = metadata.description { meta.append("<dc:description>\(Self.xml(value))</dc:description>") }
        if let value = metadata.date { meta.append("<dc:date>\(Self.xml(value))</dc:date>") }
        if resources.contains(where: \.isCover) { meta.append(#"<meta name="cover" content="cover-image"/>"#) }

        zip.add("OEBPS/content.opf", Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="bookid">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            \(meta.joined(separator: "\n    "))
          </metadata>
          <manifest>
            \(manifest.joined(separator: "\n    "))
          </manifest>
          <spine>
            \(itemrefs.joined(separator: "\n    "))
          </spine>
        </package>
        """.utf8))
        return zip.finished()
    }

    /// Nested lists from the entries' depths. A jump of more than one level
    /// is treated as one level, so the lists always nest properly.
    private func navDocument() -> String {
        var entries = toc
        if entries.isEmpty, let first = spine.first {
            entries = [TOCEntry(label: metadata.title, href: first.path)]
        }
        var html = "<ol>"
        var depth = 0
        for (index, entry) in entries.enumerated() {
            let target = index == 0 ? 0 : min(max(entry.depth, 0), depth + 1)
            if index > 0 {
                if target > depth {
                    html += "<ol>"
                } else {
                    html += "</li>" + String(repeating: "</ol></li>", count: depth - target)
                }
            }
            depth = target
            html += "\n<li><a href=\"\(Self.xml(entry.href))\">\(Self.xml(entry.label))</a>"
        }
        html += "</li>" + String(repeating: "</ol></li>", count: depth) + "</ol>"
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
        <head><title>\(Self.xml(metadata.title))</title></head>
        <body><nav epub:type="toc" id="toc">\(html)</nav></body>
        </html>
        """
    }

    static func htmlDocument(title: String, stylesheets: [String], body: String) -> String {
        let links = stylesheets.map { #"<link rel="stylesheet" type="text/css" href="\#(xml($0))"/>"# }.joined()
        return """
        <!DOCTYPE html>
        <html><head><meta charset="utf-8"/><title>\(xml(title))</title>\(links)</head>
        <body>\(body)</body></html>
        """
    }

    static func xml(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
