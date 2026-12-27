import Foundation

enum MobiError: Error, Equatable {
    case notAMobi
    case drmProtected
    /// A real Kindle book Koios can't turn into an EPUB yet; the text says why.
    case unsupported(String)
    case damaged(String)

    /// For the import error message ("<name> couldn't be read (<reason>).").
    var reason: String {
        switch self {
        case .notAMobi: "not a MOBI or Kindle book"
        case .drmProtected: "DRM-protected"
        case let .unsupported(why): why
        case let .damaged(what): "damaged: \(what)"
        }
    }
}

/// Turns a Kindle book (.mobi, .azw3) into an EPUB at import. Readium
/// doesn't read either, so Koios stores the EPUB and every other part of the
/// app (reader, covers, search, export, sync) treats the book as an EPUB.
///
/// Two layouts share the same container:
/// - MOBI 6, the classic Mobipocket book: one long HTML document
///   (`Mobi6Book`).
/// - KF8, the newer Kindle format (AZW3): XHTML files and CSS cut into
///   pieces and indexed (`KF8Book`).
/// A "joint" .mobi, as kindlegen and Calibre write them, holds both, split by
/// a BOUNDARY record. KF8 keeps the book's own styling, so it's preferred;
/// if that half can't be read, the MOBI 6 half is used.
///
/// Refused with a reason: DRM and Amazon's HUFF/CDIC compression.
///
/// The file is untrusted: every offset and length is checked, and the
/// decompressed text is capped, so a hostile file fails instead of crashing
/// or eating memory.
enum MobiConverter {
    /// No novel comes near this; it stops a file that claims a huge text.
    static let maxTextBytes = 64 << 20

    static func epub(fromMobi data: Data) throws -> Data {
        try package(fromMobi: data).zipped()
    }

    static func package(fromMobi data: Data) throws -> EPUBPackage {
        let file = try MobiFile(data: data)
        let first = try file.header(at: 0)
        if first.isKF8 {
            return try KF8Book(file: file, header: first, resourceStart: first.firstResource).package()
        }
        if let start = first.kf8Start(in: file), let kf8 = try? file.header(at: start), kf8.isKF8,
           // Joint file: images are shared, numbered from the MOBI 6 header.
           let package = try? KF8Book(file: file, header: kf8, resourceStart: first.firstResource).package() {
            return package
        }
        return try Mobi6Book(file: file, header: first).package()
    }
}

// MARK: - The container

/// A Palm database: a table of records. Every Kindle book is one.
struct MobiFile {
    let bytes: [UInt8]
    let records: [Range<Int>]
    /// The database name, the last fallback for a title.
    let name: String
    let isPalmDOC: Bool

    init(data: Data) throws {
        let file = [UInt8](data)
        guard file.count >= 86 else { throw MobiError.notAMobi }
        let type = String(decoding: file[60 ..< 68], as: UTF8.self)
        guard type == "BOOKMOBI" || type == "TEXtREAd" else { throw MobiError.notAMobi }
        isPalmDOC = type == "TEXtREAd"

        let count = Int(file.be16(76))
        guard count > 1, 78 + count * 8 <= file.count else { throw MobiError.damaged("record table") }
        var starts = (0 ..< count).map { Int(file.be32(78 + $0 * 8)) }
        starts.append(file.count)
        var records: [Range<Int>] = []
        for i in 0 ..< count {
            guard starts[i] <= starts[i + 1], starts[i + 1] <= file.count else { throw MobiError.damaged("record table") }
            records.append(starts[i] ..< starts[i + 1])
        }
        bytes = file
        self.records = records
        name = String(decoding: file[0 ..< 32].prefix { $0 != 0 }, as: UTF8.self)
    }

    var count: Int { records.count }

    /// Record `index`, or nil when there's no such record.
    func record(_ index: Int) -> [UInt8]? {
        guard index >= 0, index < records.count else { return nil }
        return Array(bytes[records[index]])
    }

    func header(at index: Int) throws -> MobiHeader {
        try MobiHeader(file: self, at: index)
    }
}

/// Record 0 of a book (or of the KF8 half of a joint file): PalmDOC header,
/// MOBI header and EXTH metadata.
struct MobiHeader {
    /// Record number of this header. Record numbers inside it count from here.
    let start: Int
    let compression: UInt16
    let textRecordCount: Int
    let encoding: String.Encoding
    let extraFlags: UInt16
    let version: UInt32
    let uniqueID: UInt32
    let fullName: String?
    let exth: [UInt32: [[UInt8]]]
    /// Absolute record numbers; nil when the header has none.
    let firstResource: Int?
    let fdst: Int?
    let skeletonIndex: Int?
    let fragmentIndex: Int?
    let ncxIndex: Int?

    var isKF8: Bool { version >= 8 }

    init(file: MobiFile, at start: Int) throws {
        guard let r0 = file.record(start), r0.count >= 16 else { throw MobiError.damaged("header") }
        self.start = start
        compression = r0.be16(0)
        textRecordCount = Int(r0.be16(8))
        guard r0.be16(12) == 0 else { throw MobiError.drmProtected }
        switch compression {
        case 1, 2: break
        case 17480: throw MobiError.unsupported("it uses Amazon's HUFF/CDIC compression, which Koios can't read yet")
        default: throw MobiError.damaged("unknown compression \(compression)")
        }

        var encoding = String.Encoding.windowsCP1252
        var extraFlags: UInt16 = 0
        var version: UInt32 = 0
        var uniqueID: UInt32 = 0
        var fullName: String?
        var exth: [UInt32: [[UInt8]]] = [:]
        var indexes: [Int: Int] = [:]

        /// A record number in the header, made absolute; nil if it's unset
        /// or past the end.
        func recordNumber(_ offset: Int) -> Int? {
            let value = r0.be32(offset)
            guard value != 0xFFFF_FFFF, Int(value) + start < file.count else { return nil }
            return Int(value) + start
        }

        if !file.isPalmDOC, r0.count >= 24, r0.ascii(16, 4) == "MOBI" {
            let headerLength = Int(r0.be32(20))
            let mobiEnd = 16 + headerLength
            guard headerLength >= 24, mobiEnd <= r0.count else { throw MobiError.damaged("MOBI header") }
            if r0.be32(28) == 65001 { encoding = .utf8 }
            uniqueID = r0.be32(32)
            version = r0.be32(36)
            if mobiEnd >= 0x70 {
                if let first = recordNumber(0x6C), first > start { indexes[0x6C] = first }
                let nameOffset = Int(r0.be32(0x54)), nameLength = Int(r0.be32(0x58))
                if nameLength > 0, nameLength < 4096, nameOffset + nameLength <= r0.count {
                    fullName = String(bytes: r0[nameOffset ..< nameOffset + nameLength], encoding: encoding)
                }
            }
            if mobiEnd >= 0xE4 { extraFlags = r0.be16(0xF2) }
            if mobiEnd >= 0x84, r0.be32(0x80) & 0x40 != 0 { exth = Self.readEXTH(r0, at: mobiEnd) }
            if version >= 8, mobiEnd >= 0x108 {
                for offset in [0xC0, 0xF4, 0xF8, 0xFC] {
                    if let number = recordNumber(offset), number > start { indexes[offset] = number }
                }
            }
        }
        self.encoding = encoding
        self.extraFlags = extraFlags
        self.version = version
        self.uniqueID = uniqueID
        self.fullName = fullName
        self.exth = exth
        firstResource = indexes[0x6C]
        fdst = indexes[0xC0]
        ncxIndex = indexes[0xF4]
        fragmentIndex = indexes[0xF8]
        skeletonIndex = indexes[0xFC]
    }

    /// Where the KF8 half of a joint file starts: EXTH 121, or the record
    /// after BOUNDARY.
    func kf8Start(in file: MobiFile) -> Int? {
        if let raw = exth[121]?.first, raw.count >= 4 {
            let value = Int(raw.be32(0))
            if value > start, value < file.count { return value }
        }
        for index in start + 1 ..< file.count where file.bytes[file.records[index]].starts(with: Array("BOUNDARY".utf8)) {
            return index + 1 < file.count ? index + 1 : nil
        }
        return nil
    }

    /// The text records, decompressed and joined. Still raw bytes: Kindle
    /// links are byte offsets into this.
    func text(in file: MobiFile) throws -> [UInt8] {
        guard textRecordCount >= 1, start + textRecordCount < file.count else { throw MobiError.damaged("text records") }
        var text: [UInt8] = []
        for i in start + 1 ... start + textRecordCount {
            let record = MobiFile.trimTrailingEntries(file.record(i) ?? [], flags: extraFlags)
            text += compression == 2 ? try MobiFile.palmDOCDecompress(record) : record
            guard text.count <= MobiConverter.maxTextBytes else { throw MobiError.damaged("text too long") }
        }
        return text
    }

    func metadata(fileName: String) -> EPUBPackage.Metadata {
        func string(_ bytes: [UInt8]) -> String? {
            let value = String(bytes: bytes, encoding: encoding) ?? String(bytes: bytes, encoding: .isoLatin1)
            let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed?.isEmpty == false ? trimmed : nil
        }
        func first(_ type: UInt32) -> String? { exth[type]?.first.flatMap(string) }

        let identifier: String
        if let isbn = first(104) {
            identifier = "urn:isbn:\(isbn)"
        } else if let asin = first(113) {
            identifier = asin
        } else {
            identifier = "mobi:\(uniqueID)" // stable across re-imports
        }
        return EPUBPackage.Metadata(
            title: first(503) ?? fullName ?? fileName,
            authors: (exth[100] ?? []).compactMap(string),
            publisher: first(101),
            description: first(103),
            language: first(524),
            date: first(106),
            identifier: identifier
        )
    }

    /// Resource number (1-based) of the cover, from EXTH 201.
    var coverResource: Int? {
        guard let raw = exth[201]?.first, raw.count >= 4 else { return nil }
        let offset = raw.be32(0)
        return offset == 0xFFFF_FFFF ? nil : Int(offset) + 1
    }

    private static func readEXTH(_ r0: [UInt8], at start: Int) -> [UInt32: [[UInt8]]] {
        var result: [UInt32: [[UInt8]]] = [:]
        guard start + 12 <= r0.count, r0.ascii(start, 4) == "EXTH" else { return result }
        let count = Int(r0.be32(start + 8))
        var position = start + 12
        for _ in 0 ..< min(count, 10000) {
            guard position + 8 <= r0.count else { break }
            let type = r0.be32(position)
            let length = Int(r0.be32(position + 4))
            guard length >= 8, position + length <= r0.count else { break }
            result[type, default: []].append(Array(r0[position + 8 ..< position + length]))
            position += length
        }
        return result
    }
}

// MARK: - Decompression

extension MobiFile {
    /// Text records can end with extra data (indexing hints) that isn't text.
    /// Each set bit in the flags above bit 0 adds one entry, whose size is
    /// written backwards at its end; bit 0 adds the bytes of a multibyte
    /// character that runs over into the next record.
    static func trimTrailingEntries(_ record: [UInt8], flags: UInt16) -> [UInt8] {
        var end = record.count
        var bits = flags >> 1
        while bits != 0 {
            if bits & 1 == 1 {
                var size = 0
                for byte in record[max(0, end - 4) ..< end] {
                    if byte & 0x80 != 0 { size = 0 }
                    size = (size << 7) | Int(byte & 0x7F)
                }
                end = max(0, end - size)
            }
            bits >>= 1
        }
        if flags & 1 == 1, end > 0 {
            end = max(0, end - Int(record[end - 1] & 3) - 1)
        }
        return Array(record[0 ..< end])
    }

    /// PalmDOC's LZ77 variant. A record is at most 4096 bytes uncompressed;
    /// the cap leaves room for slack but stops a runaway.
    static func palmDOCDecompress(_ input: [UInt8]) throws -> [UInt8] {
        var output: [UInt8] = []
        output.reserveCapacity(4096)
        var i = 0
        while i < input.count {
            let c = input[i]
            i += 1
            switch c {
            case 0x01 ... 0x08:
                // The next c bytes are literal.
                guard i + Int(c) <= input.count else { throw MobiError.damaged("text") }
                output += input[i ..< i + Int(c)]
                i += Int(c)
            case 0x00, 0x09 ... 0x7F:
                output.append(c)
            case 0xC0 ... 0xFF:
                // A space and a character.
                output.append(0x20)
                output.append(c ^ 0x80)
            default:
                // 0x80...0xBF: copy 3...10 bytes from up to 2047 bytes back.
                guard i < input.count else { throw MobiError.damaged("text") }
                let pair = (Int(c) << 8) | Int(input[i])
                i += 1
                let distance = (pair >> 3) & 0x7FF
                let length = (pair & 7) + 3
                guard distance > 0, distance <= output.count else { throw MobiError.damaged("text") }
                for _ in 0 ..< length {
                    output.append(output[output.count - distance])
                }
            }
            guard output.count <= 16384 else { throw MobiError.damaged("text") }
        }
        return output
    }
}

// MARK: - Images and fonts

/// An image or font record, numbered from the first resource record (1-based):
/// MOBI 6 `recindex` and KF8 `kindle:embed` both count this way.
struct MobiResource {
    let data: Data
    let fileExtension: String
    let mediaType: String

    var folder: String { mediaType.hasPrefix("image/") ? "images" : "fonts" }

    /// Path inside the EPUB's content folder.
    func path(number: Int) -> String {
        String(format: "%@/%05d.%@", folder, number, fileExtension)
    }

    /// Fonts can't be bigger than this once unpacked.
    static let maxFontBytes = 32 << 20

    /// Recognized by its first bytes. Non-resource records (FLIS, FCIS,
    /// indexes…) give nil.
    init?(_ record: [UInt8]) {
        var bytes = record
        if bytes.starts(with: Array("CRES".utf8)), bytes.count > 12 {
            // High-resolution image: a 12-byte header, then the image.
            bytes = Array(bytes[12...])
        }
        if bytes.starts(with: Array("FONT".utf8)) {
            guard let font = Self.unpackFont(bytes) else { return nil }
            bytes = font
        }
        let kind: (String, String)
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) {
            kind = ("jpg", "image/jpeg")
        } else if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) {
            kind = ("png", "image/png")
        } else if bytes.starts(with: Array("GIF8".utf8)) {
            kind = ("gif", "image/gif")
        } else if bytes.starts(with: Array("BM".utf8)), bytes.count > 54 {
            kind = ("bmp", "image/bmp")
        } else if record.starts(with: Array("FONT".utf8)), bytes.starts(with: Array("OTTO".utf8)) {
            kind = ("otf", "font/otf")
        } else if record.starts(with: Array("FONT".utf8)), bytes.starts(with: [0, 1, 0, 0]) || bytes.starts(with: Array("true".utf8)) {
            kind = ("ttf", "font/ttf")
        } else {
            return nil
        }
        data = Data(bytes)
        fileExtension = kind.0
        mediaType = kind.1
    }

    /// A KF8 font record: "FONT", unpacked size, flags (1 = zlib, 2 = the
    /// first 1040 bytes XORed with a key), data offset, key length, key offset.
    private static func unpackFont(_ record: [UInt8]) -> [UInt8]? {
        guard record.count >= 24 else { return nil }
        let size = Int(record.be32(4)), flags = record.be32(8), dataStart = Int(record.be32(12))
        let keyLength = Int(record.be32(16)), keyStart = Int(record.be32(20))
        guard dataStart <= record.count, size <= maxFontBytes else { return nil }
        var font = Array(record[dataStart...])
        if flags & 2 != 0 {
            guard keyLength > 0, keyStart + keyLength <= record.count else { return nil }
            let key = record[keyStart ..< keyStart + keyLength]
            for n in 0 ..< min(font.count, 1040) {
                font[n] ^= key[key.startIndex + n % keyLength]
            }
        }
        if flags & 1 != 0 {
            // zlib: a 2-byte header, then raw DEFLATE, which is Apple's .zlib.
            guard font.count > 2,
                  let inflated = try? (Data(font[2...]) as NSData).decompressed(using: .zlib) as Data,
                  inflated.count <= maxFontBytes
            else { return nil }
            font = [UInt8](inflated)
        }
        return font
    }

    /// Every resource from `start` until the end of the file or a BOUNDARY.
    static func all(in file: MobiFile, from start: Int?) -> [Int: MobiResource] {
        guard let start else { return [:] }
        var result: [Int: MobiResource] = [:]
        for index in start ..< file.count {
            let range = file.records[index]
            if file.bytes[range].starts(with: Array("BOUNDARY".utf8)) { break }
            if let resource = MobiResource(Array(file.bytes[range])) {
                result[index - start + 1] = resource
            }
        }
        return result
    }
}

// MARK: - Byte helpers

extension Array where Element == UInt8 {
    func be16(_ offset: Int) -> UInt16 {
        guard offset >= 0, offset + 2 <= count else { return 0 }
        return UInt16(self[offset]) << 8 | UInt16(self[offset + 1])
    }

    func be32(_ offset: Int) -> UInt32 {
        guard offset >= 0, offset + 4 <= count else { return 0 }
        return self[offset ..< offset + 4].reduce(0) { $0 << 8 | UInt32($1) }
    }

    func ascii(_ offset: Int, _ length: Int) -> String {
        guard offset >= 0, offset + length <= count else { return "" }
        return String(decoding: self[offset ..< offset + length], as: UTF8.self)
    }
}
