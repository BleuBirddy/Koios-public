import Foundation

/// Builds a ZIP in memory. Used to write the EPUB a MOBI is turned into
/// (`MobiConverter`), so it only needs what an EPUB needs: stored entries
/// (the `mimetype` file must be first and uncompressed) and deflated ones.
/// No ZIP64: a converted book is far below 4 GB.
struct ZipWriter {
    private var body = Data()
    private var central = Data()
    private var count = 0

    /// `compress` deflates the entry; leave it off for `mimetype` and for
    /// images, which are already compressed.
    mutating func add(_ path: String, _ data: Data, compress: Bool = true) {
        let name = Data(path.utf8)
        let crc = Self.crc32(data)
        var method: UInt16 = 0
        var stored = data
        // Apple's .zlib is raw DEFLATE, which is what ZIP method 8 holds.
        if compress, let deflated = try? (data as NSData).compressed(using: .zlib) as Data, deflated.count < data.count {
            method = 8
            stored = deflated
        }

        let offset = UInt32(body.count)
        var local = Data()
        local.le32(0x0403_4B50)
        local.le16(20) // version needed
        local.le16(0x0800) // flags: names are UTF-8
        local.le16(method)
        local.le16(0) // time
        local.le16(0x21) // date: 1980-01-01
        local.le32(crc)
        local.le32(UInt32(stored.count))
        local.le32(UInt32(data.count))
        local.le16(UInt16(name.count))
        local.le16(0) // extra length
        body += local + name + stored

        var entry = Data()
        entry.le32(0x0201_4B50)
        entry.le16(20) // version made by
        entry.le16(20)
        entry.le16(0x0800)
        entry.le16(method)
        entry.le16(0)
        entry.le16(0x21)
        entry.le32(crc)
        entry.le32(UInt32(stored.count))
        entry.le32(UInt32(data.count))
        entry.le16(UInt16(name.count))
        entry.le16(0) // extra
        entry.le16(0) // comment
        entry.le16(0) // disk
        entry.le16(0) // internal attributes
        entry.le32(0) // external attributes
        entry.le32(offset)
        central += entry + name
        count += 1
    }

    func finished() -> Data {
        var end = Data()
        end.le32(0x0605_4B50)
        end.le16(0)
        end.le16(0)
        end.le16(UInt16(count))
        end.le16(UInt16(count))
        end.le32(UInt32(central.count))
        end.le32(UInt32(body.count))
        end.le16(0)
        return body + central + end
    }

    private static let crcTable: [UInt32] = (0 ..< 256).map { n in
        var c = UInt32(n)
        for _ in 0 ..< 8 { c = c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data { crc = crcTable[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
        return crc ^ 0xFFFF_FFFF
    }
}

private extension Data {
    mutating func le16(_ value: UInt16) { Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) } }
    mutating func le32(_ value: UInt32) { Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) } }
}
