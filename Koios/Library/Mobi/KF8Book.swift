import Foundation

/// A KF8 book (AZW3, or the second half of a joint .mobi), put back
/// together as the XHTML files and stylesheets it was made from.
///
/// How KF8 stores a book:
/// - The text is one stream cut into "flows" (the FDST record lists where
///   each starts). Flow 0 is the HTML; later flows are CSS or SVG, used as
///   `kindle:flow:NNNN`.
/// - Each XHTML file is a "skeleton" (the outer `<html>…<body>` shell)
///   with "fragments" of body inserted at given positions. The skeleton and
///   fragment indexes say where each piece is.
/// - Links are `kindle:pos:fid:FFFF:off:OOOOOOOOOO`: fragment F, O bytes in.
///   That lands on a tag; its `id` (or, failing that, its Kindle `aid`)
///   becomes the link target.
/// - Images and fonts are `kindle:embed:NNNN`, numbered from the first
///   resource record.
/// - The table of contents is the NCX index.
/// Numbers in links are base 32 (0-9, A-V).
struct KF8Book {
    let metadata: EPUBPackage.Metadata
    let resources: [Int: MobiResource]
    let coverResource: Int?
    let flows: [[UInt8]]
    let parts: [Part]
    let fragments: [Fragment]
    let ncx: [IndexEntry]

    struct Part {
        /// Where the skeleton starts in flow 0, and where its last fragment
        /// ends: positions in this range belong to this file.
        let range: Range<Int>
        var html: [UInt8]
    }

    struct Fragment {
        let insertPosition: Int
        let length: Int
    }

    /// One entry of a Kindle index: its name and numbered tag values.
    struct IndexEntry {
        let name: [UInt8]
        let tags: [UInt8: [Int]]
        /// The index's CNCX strings (labels), by offset.
        let strings: [Int: [UInt8]]
    }

    init(file: MobiFile, header: MobiHeader, resourceStart: Int?) throws {
        guard let skeletonIndex = header.skeletonIndex, let fragmentIndex = header.fragmentIndex else {
            throw MobiError.damaged("KF8 index missing")
        }
        metadata = header.metadata(fileName: file.name)
        let text = try header.text(in: file)

        // Flows.
        var starts = [0]
        if let fdst = header.fdst, let record = file.record(fdst), record.ascii(0, 4) == "FDST" {
            let count = Int(record.be32(8))
            guard count >= 1, count < 10000, 12 + count * 8 <= record.count else { throw MobiError.damaged("flow table") }
            starts = (0 ..< count).map { Int(record.be32(12 + $0 * 8)) }
        }
        var flows: [[UInt8]] = []
        for (index, start) in starts.enumerated() {
            let end = index + 1 < starts.count ? starts[index + 1] : text.count
            guard start <= end, end <= text.count else { throw MobiError.damaged("flow table") }
            flows.append(Array(text[start ..< end]))
        }
        self.flows = flows
        let html = flows[0]

        // Skeletons and fragments → files.
        let skeletons = try Self.readIndex(file, at: skeletonIndex)
        let fragments: [Fragment] = try Self.readIndex(file, at: fragmentIndex).map { entry in
            guard let position = Int(String(decoding: entry.name, as: UTF8.self)),
                  let span = entry.tags[6], span.count >= 2
            else { throw MobiError.damaged("fragment index") }
            return Fragment(insertPosition: position, length: span[1])
        }
        var parts: [Part] = []
        var next = 0
        for skeleton in skeletons {
            guard let count = skeleton.tags[1]?.first, let span = skeleton.tags[6], span.count >= 2 else {
                throw MobiError.damaged("skeleton index")
            }
            let start = span[0], length = span[1]
            guard start >= 0, length >= 0, start + length <= html.count, next + count <= fragments.count else {
                throw MobiError.damaged("skeleton index")
            }
            var shell = Array(html[start ..< start + length])
            var base = start + length
            for fragment in fragments[next ..< next + count] {
                guard base + fragment.length <= html.count else { throw MobiError.damaged("fragment index") }
                let at = min(max(fragment.insertPosition - start, 0), shell.count)
                shell.insert(contentsOf: html[base ..< base + fragment.length], at: at)
                base += fragment.length
            }
            next += count
            parts.append(Part(range: start ..< base, html: shell))
        }
        guard !parts.isEmpty else { throw MobiError.damaged("no files") }
        self.parts = parts
        self.fragments = fragments
        ncx = (try? header.ncxIndex.map { try Self.readIndex(file, at: $0) }) ?? []

        let found = MobiResource.all(in: file, from: resourceStart)
        resources = found
        coverResource = header.coverResource.flatMap { found[$0] == nil ? nil : $0 }
    }

    // MARK: Writing

    func package() throws -> EPUBPackage {
        var parts = parts
        let names = parts.indices.map { String(format: "part%04d", $0) }

        // Resolve every link target (and NCX entry) first, since targets
        // may need an id added, which moves bytes.
        var insertions: [Int: [Int: [UInt8]]] = [:] // part → position → bytes
        func target(atPosition position: Int) -> (part: Int, id: String?)? {
            guard let index = parts.firstIndex(where: { $0.range.contains(position) }) else { return nil }
            let local = position - parts[index].range.lowerBound
            guard let found = Self.targetTag(in: parts[index].html, at: local) else { return (index, nil) }
            if let id = found.id { return (index, id) }
            // Only an aid: give the tag an id made from it, right after its name.
            let id = "kaid-\(found.aid)"
            insertions[index, default: [:]][found.nameEnd] = Array(" id=\"\(id)\"".utf8)
            return (index, id)
        }
        func target(fid: Int, offset: Int) -> (part: Int, id: String?)? {
            guard fid >= 0, fid < fragments.count else { return nil }
            return target(atPosition: fragments[fid].insertPosition + offset)
        }

        var linkTargets: [String: (part: Int, id: String?)] = [:]
        for part in parts {
            for link in Self.posLinks(in: part.html) where linkTargets[link.key] == nil {
                if let found = target(fid: link.fid, offset: link.offset) { linkTargets[link.key] = found }
            }
        }
        var tocTargets: [(label: String, depth: Int, target: (part: Int, id: String?))] = []
        for entry in ncx {
            guard let labelOffset = entry.tags[3]?.first, let label = entry.strings[labelOffset] else { continue }
            let found: (part: Int, id: String?)?
            if let pair = entry.tags[6], pair.count >= 2 {
                found = target(fid: pair[0], offset: pair[1])
            } else if let position = entry.tags[1]?.first {
                found = target(atPosition: position)
            } else {
                found = nil
            }
            guard let found else { continue }
            let text = HTMLScanner.plainText(String(decoding: label, as: UTF8.self))
            if !text.isEmpty { tocTargets.append((text, entry.tags[4]?.first ?? 0, found)) }
        }

        for (index, list) in insertions {
            for (position, bytes) in list.sorted(by: { $0.key > $1.key }) {
                parts[index].html.insert(contentsOf: bytes, at: min(position, parts[index].html.count))
            }
        }

        // Each file, with its Kindle URLs made ordinary. A file that isn't
        // well-formed XML is written as HTML so the web view still shows it.
        var fileNames: [String] = []
        var documents: [(String, Data, String)] = []
        for (index, part) in parts.enumerated() {
            var text = String(decoding: part.html, as: UTF8.self)
            text = rewriteURLs(text, prefix: "") { key in
                guard let found = linkTargets[key] else { return nil }
                let file = "\(names[found.part]).FILE"
                return found.id.map { "\(file)#\($0)" } ?? file
            }
            text = text.replacing(#/\ssrcset\s*=\s*"[^"]*"/#, with: "")
            let data = Data(text.utf8)
            let isXML = XMLParser(data: data).parse()
            fileNames.append(names[index] + (isXML ? ".xhtml" : ".html"))
            documents.append((text, data, isXML ? "application/xhtml+xml" : "text/html"))
        }

        var package = EPUBPackage(metadata: metadata)
        for (index, document) in documents.enumerated() {
            // Links were written with a placeholder extension until every
            // file's real one was known.
            var text = document.0
            for (other, name) in names.enumerated() {
                text = text.replacingOccurrences(of: "\(name).FILE", with: fileNames[other])
            }
            package.spine.append(EPUBPackage.File(path: fileNames[index], data: Data(text.utf8), mediaType: document.2))
        }

        // Flows 1… as files.
        for (number, flow) in flows.enumerated().dropFirst() {
            let kind = Self.flowKind(flow)
            let text = rewriteURLs(String(decoding: flow, as: UTF8.self), prefix: "../") { _ in nil }
            package.resources.append(EPUBPackage.File(path: Self.flowPath(number, kind: kind), data: Data(text.utf8), mediaType: kind.mediaType))
        }
        for (number, resource) in resources.sorted(by: { $0.key < $1.key }) {
            package.resources.append(EPUBPackage.File(path: resource.path(number: number), data: resource.data, mediaType: resource.mediaType, isCover: number == coverResource))
        }

        if let cover = coverResource, let image = resources[cover] {
            let reference = "kindle:embed:\(Self.base32(cover, width: 4))"
            if !parts.contains(where: { String(decoding: $0.html, as: UTF8.self).contains(reference) }) {
                package.addCoverPage(imagePath: image.path(number: cover))
            }
        }

        package.toc = tocTargets.map { entry in
            let file = fileNames[entry.target.part]
            return EPUBPackage.TOCEntry(label: entry.label, href: entry.target.id.map { "\(file)#\($0)" } ?? file, depth: entry.depth)
        }
        return package
    }

    /// Replaces `kindle:embed`, `kindle:flow` and `kindle:pos` URLs.
    /// `prefix` leads from the file's folder to the content folder.
    private func rewriteURLs(_ text: String, prefix: String, link: (String) -> String?) -> String {
        guard text.contains("kindle:") else { return text }
        var text = text.replacing(#/kindle:embed:([0-9A-Va-v]{4})(\?mime=[A-Za-z0-9.+\/-]*)?/#) { match in
            guard let number = Self.base32(String(match.output.1)), let resource = resources[number] else { return "" }
            return prefix + resource.path(number: number)
        }
        text = text.replacing(#/kindle:flow:([0-9A-Va-v]{4})(\?mime=[A-Za-z0-9.+\/-]*)?/#) { match in
            guard let number = Self.base32(String(match.output.1)), number > 0, number < flows.count else { return "" }
            return prefix + Self.flowPath(number, kind: Self.flowKind(flows[number]))
        }
        text = text.replacing(#/kindle:pos:fid:([0-9A-Va-v]{4}):off:([0-9A-Va-v]{10})/#) { match in
            guard let fid = Self.base32(String(match.output.1)), let offset = Self.base32(String(match.output.2)) else { return "" }
            return link("\(fid):\(offset)") ?? ""
        }
        return text
    }

    // MARK: Finding link targets

    /// The tag a position lands on, or the nearest one before it with an
    /// `id` or `aid`. Matches what Kindle readers do: inside a tag (or on its
    /// `<`) that tag counts; in text, only the tags before it.
    static func targetTag(in html: [UInt8], at position: Int) -> (id: String?, aid: String, nameEnd: Int)? {
        let segments = HTMLScanner.segments(html)
        for segment in segments.reversed() where segment.range.lowerBound <= position {
            guard let tag = segment.tag, !tag.isClosing, tag.name != "!" else { continue }
            if let id = tag["id"], !id.isEmpty { return (id, "", segment.range.lowerBound) }
            if let aid = tag["aid"], !aid.isEmpty {
                return (nil, aid, segment.range.lowerBound + 1 + tag.name.utf8.count)
            }
        }
        return nil
    }

    static func posLinks(in html: [UInt8]) -> [(key: String, fid: Int, offset: Int)] {
        let text = String(decoding: html, as: UTF8.self)
        guard text.contains("kindle:pos:") else { return [] }
        return text.matches(of: #/kindle:pos:fid:([0-9A-Va-v]{4}):off:([0-9A-Va-v]{10})/#).compactMap { match in
            guard let fid = base32(String(match.output.1)), let offset = base32(String(match.output.2)) else { return nil }
            return ("\(fid):\(offset)", fid, offset)
        }
    }

    // MARK: Flows

    enum FlowKind {
        case css, svg

        var mediaType: String { self == .css ? "text/css" : "image/svg+xml" }
        var fileExtension: String { self == .css ? "css" : "svg" }
    }

    static func flowKind(_ flow: [UInt8]) -> FlowKind {
        let head = String(decoding: flow.prefix(256), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return head.hasPrefix("<svg") || (head.hasPrefix("<?xml") && head.contains("<svg")) ? .svg : .css
    }

    static func flowPath(_ number: Int, kind: FlowKind) -> String {
        String(format: "styles/flow%04d.%@", number, kind.fileExtension)
    }

    // MARK: Base 32

    static func base32(_ text: String) -> Int? {
        var value = 0
        for character in text.uppercased().utf8 {
            let digit: Int
            switch character {
            case UInt8(ascii: "0") ... UInt8(ascii: "9"): digit = Int(character - UInt8(ascii: "0"))
            case UInt8(ascii: "A") ... UInt8(ascii: "V"): digit = Int(character - UInt8(ascii: "A")) + 10
            default: return nil
            }
            value = value * 32 + digit
        }
        return value
    }

    static func base32(_ value: Int, width: Int) -> String {
        let digits = Array("0123456789ABCDEFGHIJKLMNOPQRSTUV")
        var value = value, text = ""
        repeat {
            text = String(digits[value % 32]) + text
            value /= 32
        } while value > 0
        return String(repeating: "0", count: max(0, width - text.count)) + text
    }

    // MARK: Indexes

    /// Reads a Kindle index: an INDX header record (with the TAGX table that
    /// says how entries encode their tags), then `count` INDX records of
    /// entries, then the CNCX string records.
    static func readIndex(_ file: MobiFile, at index: Int) throws -> [IndexEntry] {
        guard let header = file.record(index), header.ascii(0, 4) == "INDX" else { throw MobiError.damaged("index") }
        let headerLength = Int(header.be32(4))
        let count = Int(header.be32(24))
        let stringRecords = Int(header.be32(52))
        guard count < 10000, stringRecords < 1000 else { throw MobiError.damaged("index") }

        var strings: [Int: [UInt8]] = [:]
        for j in 0 ..< stringRecords {
            guard let record = file.record(index + count + 1 + j) else { break }
            var offset = 0
            while offset < record.count, record[offset] != 0 {
                let start = offset
                guard let (length, used) = varint(record, at: offset), offset + used + length <= record.count else { break }
                offset += used
                strings[start + j * 0x10000] = Array(record[offset ..< offset + length])
                offset += length
            }
        }

        // TAGX: (tag, values per entry, mask, end-of-control-byte flag).
        guard header.ascii(headerLength, 4) == "TAGX" else { throw MobiError.damaged("index tags") }
        let tagxLength = Int(header.be32(headerLength + 4))
        let controlBytes = Int(header.be32(headerLength + 8))
        guard tagxLength >= 12, headerLength + tagxLength <= header.count, controlBytes < 16 else { throw MobiError.damaged("index tags") }
        var table: [(tag: UInt8, perEntry: Int, mask: UInt8, end: Bool)] = []
        for offset in stride(from: headerLength + 12, to: headerLength + tagxLength - 3, by: 4) {
            table.append((header[offset], Int(header[offset + 1]), header[offset + 2], header[offset + 3] == 1))
        }

        var entries: [IndexEntry] = []
        for recordIndex in index + 1 ..< index + 1 + count {
            guard let record = file.record(recordIndex), record.ascii(0, 4) == "INDX" else { throw MobiError.damaged("index") }
            let idxt = Int(record.be32(20))
            let entryCount = Int(record.be32(24))
            guard idxt + 4 + entryCount * 2 <= record.count else { throw MobiError.damaged("index") }
            var positions = (0 ..< entryCount).map { Int(record.be16(idxt + 4 + $0 * 2)) }
            positions.append(idxt)
            for j in 0 ..< entryCount {
                let start = positions[j], end = positions[j + 1]
                guard start < end, end <= record.count else { throw MobiError.damaged("index entry") }
                let nameLength = Int(record[start])
                guard start + 1 + nameLength + controlBytes <= end else { throw MobiError.damaged("index entry") }
                let name = Array(record[start + 1 ..< start + 1 + nameLength])
                let tags = try readTags(record, from: start + 1 + nameLength, to: end, controlBytes: controlBytes, table: table)
                entries.append(IndexEntry(name: name, tags: tags, strings: strings))
            }
        }
        return entries
    }

    /// An entry's tag values. Each tag's bits in the control byte(s) say how
    /// many values it has; when all of a multi-bit mask is set, a varint
    /// gives the byte length instead of the count.
    private static func readTags(
        _ record: [UInt8], from start: Int, to end: Int, controlBytes: Int,
        table: [(tag: UInt8, perEntry: Int, mask: UInt8, end: Bool)]
    ) throws -> [UInt8: [Int]] {
        var plan: [(tag: UInt8, count: Int?, bytes: Int?, perEntry: Int)] = []
        var controlIndex = 0
        var data = start + controlBytes
        for entry in table {
            if entry.end { controlIndex += 1; continue }
            guard controlIndex < controlBytes, entry.mask != 0 else { continue }
            var value = record[start + controlIndex] & entry.mask
            guard value != 0 else { continue }
            if value == entry.mask {
                if entry.mask.nonzeroBitCount > 1 {
                    guard let (length, used) = varint(record, at: data, end: end) else { throw MobiError.damaged("index entry") }
                    data += used
                    plan.append((entry.tag, nil, length, entry.perEntry))
                } else {
                    plan.append((entry.tag, 1, nil, entry.perEntry))
                }
            } else {
                var mask = entry.mask
                while mask & 1 == 0 { mask >>= 1; value >>= 1 }
                plan.append((entry.tag, Int(value), nil, entry.perEntry))
            }
        }
        var tags: [UInt8: [Int]] = [:]
        for item in plan {
            var values: [Int] = []
            if let count = item.count {
                for _ in 0 ..< min(count * item.perEntry, 1000) {
                    guard let (value, used) = varint(record, at: data, end: end) else { throw MobiError.damaged("index entry") }
                    data += used
                    values.append(value)
                }
            } else if let bytes = item.bytes {
                var consumed = 0
                while consumed < bytes {
                    guard let (value, used) = varint(record, at: data, end: end) else { throw MobiError.damaged("index entry") }
                    data += used
                    consumed += used
                    values.append(value)
                }
            }
            tags[item.tag] = values
        }
        return tags
    }

    /// A Kindle index varint: 7 bits a byte, high bit set on the last byte.
    /// Returns the value and the bytes used.
    static func varint(_ bytes: [UInt8], at offset: Int, end: Int? = nil) -> (Int, Int)? {
        let limit = min(end ?? bytes.count, bytes.count)
        var value = 0
        var used = 0
        while offset + used < limit, used < 5 {
            let byte = bytes[offset + used]
            used += 1
            value = (value << 7) | Int(byte & 0x7F)
            if byte & 0x80 != 0 { return (value, used) }
        }
        return nil
    }
}
