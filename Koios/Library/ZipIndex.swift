import Compression
import Foundation

enum ZipError: Error {
    case notAZip
    case truncated
    case unsupportedMethod(UInt16)
    case entryTooLarge
    case encryptedEntry
    case inflateFailed
}

/// Minimal read-only ZIP reader for import checks (CBZ image scan, EPUB
/// container and DRM markers). Rendering goes through Readium; this only lists
/// entries and extracts small files like `META-INF/encryption.xml`.
///
/// Koios can't depend on weichsel/ZIPFoundation: Readium 3.x pulls in its own
/// fork (readium/ZIPFoundation) with the same package identity, and SwiftPM
/// refuses to resolve two packages named "zipfoundation".
///
/// Reads through a FileHandle, so large comics are never loaded into memory.
/// Supports stored and deflated entries and ZIP64.
struct ZipIndex {
    struct Entry {
        let path: String
        let method: UInt16
        let flags: UInt16
        let compressedSize: UInt64
        let uncompressedSize: UInt64
        let localHeaderOffset: UInt64

        var isDirectory: Bool { path.hasSuffix("/") }
    }

    let url: URL
    let entries: [Entry]
    private let fileSize: UInt64
    private let indexByLowercasedPath: [String: Int]

    init(url: URL) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        let fileSize = try handle.seekToEnd()
        guard fileSize >= 22 else { throw ZipError.notAZip }

        // End-of-central-directory record: 22 bytes plus a comment of up to 64 KB.
        let tailLength = min(fileSize, 22 + 65_535)
        let tail = try Self.read(handle, at: fileSize - tailLength, count: Int(tailLength))
        guard let eocd = Self.lastIndex(of: 0x0605_4B50, in: tail) else { throw ZipError.notAZip }

        var entryCount = UInt64(tail.u16(eocd + 10))
        var directorySize = UInt64(tail.u32(eocd + 12))
        var directoryOffset = UInt64(tail.u32(eocd + 16))

        let needsZip64 = entryCount == 0xFFFF || directorySize == 0xFFFF_FFFF || directoryOffset == 0xFFFF_FFFF
        if needsZip64, eocd >= 20, tail.u32(eocd - 20) == 0x0706_4B50 {
            let recordOffset = tail.u64(eocd - 20 + 8)
            guard fileSize >= 56, recordOffset <= fileSize - 56 else { throw ZipError.truncated }
            let record = try Self.read(handle, at: recordOffset, count: 56)
            guard record.u32(0) == 0x0606_4B50 else { throw ZipError.notAZip }
            entryCount = record.u64(32)
            directorySize = record.u64(40)
            directoryOffset = record.u64(48)
        }
        guard directorySize <= fileSize, directoryOffset <= fileSize - directorySize else {
            throw ZipError.truncated
        }

        let directory = try Self.read(handle, at: directoryOffset, count: Int(directorySize))
        var entries: [Entry] = []
        entries.reserveCapacity(Int(min(entryCount, 100_000)))

        var cursor = 0
        while cursor + 46 <= directory.count, directory.u32(cursor) == 0x0201_4B50 {
            let flags = directory.u16(cursor + 8)
            let method = directory.u16(cursor + 10)
            var compressedSize = UInt64(directory.u32(cursor + 20))
            var uncompressedSize = UInt64(directory.u32(cursor + 24))
            let nameLength = Int(directory.u16(cursor + 28))
            let extraLength = Int(directory.u16(cursor + 30))
            let commentLength = Int(directory.u16(cursor + 32))
            var localHeaderOffset = UInt64(directory.u32(cursor + 42))

            let nameStart = cursor + 46
            let extraStart = nameStart + nameLength
            let extraEnd = extraStart + extraLength
            let next = extraEnd + commentLength
            guard next <= directory.count else { throw ZipError.truncated }

            let nameBytes = directory.subdata(in: (directory.startIndex + nameStart) ..< (directory.startIndex + extraStart))
            let path = String(data: nameBytes, encoding: .utf8)
                ?? String(data: nameBytes, encoding: .isoLatin1)
                ?? ""

            // ZIP64 extended information (header 0x0001): only the fields that
            // overflowed in the main header are present, in this order.
            var field = extraStart
            while field + 4 <= extraEnd {
                let id = directory.u16(field)
                let size = Int(directory.u16(field + 2))
                let valueEnd = min(field + 4 + size, extraEnd)
                if id == 0x0001 {
                    var value = field + 4
                    if uncompressedSize == 0xFFFF_FFFF, value + 8 <= valueEnd {
                        uncompressedSize = directory.u64(value); value += 8
                    }
                    if compressedSize == 0xFFFF_FFFF, value + 8 <= valueEnd {
                        compressedSize = directory.u64(value); value += 8
                    }
                    if localHeaderOffset == 0xFFFF_FFFF, value + 8 <= valueEnd {
                        localHeaderOffset = directory.u64(value)
                    }
                }
                field += 4 + size
            }

            entries.append(Entry(
                path: path,
                method: method,
                flags: flags,
                compressedSize: compressedSize,
                uncompressedSize: uncompressedSize,
                localHeaderOffset: localHeaderOffset
            ))
            cursor = next
        }

        var index: [String: Int] = [:]
        for (position, entry) in entries.enumerated() where index[entry.path.lowercased()] == nil {
            index[entry.path.lowercased()] = position
        }

        self.url = url
        self.entries = entries
        self.fileSize = fileSize
        indexByLowercasedPath = index
    }

    /// Case-insensitive lookup, so a sloppy `meta-inf/` still counts.
    func entry(at path: String) -> Entry? {
        indexByLowercasedPath[path.lowercased()].map { entries[$0] }
    }

    /// Extracts one entry. Capped at `maxSize` because this is only meant for
    /// small metadata files.
    func contents(of entry: Entry, maxSize: Int = 4 * 1024 * 1024) throws -> Data {
        guard entry.flags & 0x1 == 0 else { throw ZipError.encryptedEntry }
        guard entry.compressedSize <= UInt64(maxSize), entry.uncompressedSize <= UInt64(maxSize) else {
            throw ZipError.entryTooLarge
        }
        guard entry.localHeaderOffset <= fileSize, fileSize - entry.localHeaderOffset >= 30 else {
            throw ZipError.truncated
        }

        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        let header = try Self.read(handle, at: entry.localHeaderOffset, count: 30)
        guard header.u32(0) == 0x0403_4B50 else { throw ZipError.notAZip }
        let dataOffset = entry.localHeaderOffset + 30 + UInt64(header.u16(26)) + UInt64(header.u16(28))
        guard dataOffset <= fileSize, fileSize - dataOffset >= entry.compressedSize else {
            throw ZipError.truncated
        }
        let raw = try Self.read(handle, at: dataOffset, count: Int(entry.compressedSize))

        switch entry.method {
        case 0:
            return raw
        case 8:
            return try Self.inflate(raw, expectedSize: Int(entry.uncompressedSize))
        default:
            throw ZipError.unsupportedMethod(entry.method)
        }
    }

    /// Streams one entry to `destination` (a new file) without loading it
    /// into memory: for unzipping whole books out of a .zip. Stops with
    /// `entryTooLarge` as soon as more than `maxSize` bytes come out, or more
    /// than the entry claimed: sizes in a ZIP are written by whoever made it,
    /// so the real output is counted rather than trusted.
    func extract(_ entry: Entry, to destination: URL, maxSize: UInt64) throws {
        guard entry.flags & 0x1 == 0 else { throw ZipError.encryptedEntry }
        guard entry.uncompressedSize <= maxSize else { throw ZipError.entryTooLarge }
        guard entry.localHeaderOffset <= fileSize, fileSize - entry.localHeaderOffset >= 30 else {
            throw ZipError.truncated
        }
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        let header = try Self.read(input, at: entry.localHeaderOffset, count: 30)
        guard header.u32(0) == 0x0403_4B50 else { throw ZipError.notAZip }
        let dataOffset = entry.localHeaderOffset + 30 + UInt64(header.u16(26)) + UInt64(header.u16(28))
        guard dataOffset <= fileSize, fileSize - dataOffset >= entry.compressedSize else {
            throw ZipError.truncated
        }
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        try input.seek(toOffset: dataOffset)

        let limit = min(maxSize, entry.uncompressedSize)
        let chunk = 1 << 20
        var remaining = entry.compressedSize
        var written: UInt64 = 0
        func write(_ data: Data) throws {
            written += UInt64(data.count)
            guard written <= limit else { throw ZipError.entryTooLarge }
            try output.write(contentsOf: data)
        }

        switch entry.method {
        case 0:
            while remaining > 0 {
                let count = Int(min(UInt64(chunk), remaining))
                guard let data = try input.read(upToCount: count), data.count == count else { throw ZipError.truncated }
                remaining -= UInt64(count)
                try write(data)
            }
        case 8:
            // Raw DEFLATE, streamed through Compression's stream API.
            let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
            defer { stream.deallocate() }
            guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
                throw ZipError.inflateFailed
            }
            defer { compression_stream_destroy(stream) }
            let outBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunk)
            defer { outBuffer.deallocate() }
            var finished = false
            while !finished {
                let count = Int(min(UInt64(chunk), remaining))
                let data = count > 0 ? (try input.read(upToCount: count) ?? Data()) : Data()
                guard data.count == count else { throw ZipError.truncated }
                remaining -= UInt64(count)
                let isLast = remaining == 0
                try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                    stream.pointee.src_ptr = raw.bindMemory(to: UInt8.self).baseAddress ?? UnsafePointer(outBuffer)
                    stream.pointee.src_size = data.count
                    // Keep calling until the decoder ends, or (before the
                    // last piece) has used this input and has room left,
                    // meaning it wants more. With FINALIZE it can take
                    // several calls to flush; a few calls in a row with no
                    // progress at all means a broken stream, not a loop.
                    var stalls = 0
                    while true {
                        stream.pointee.dst_ptr = outBuffer
                        stream.pointee.dst_size = chunk
                        let before = stream.pointee.src_size
                        let flags = isLast ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
                        let status = compression_stream_process(stream, flags)
                        guard status != COMPRESSION_STATUS_ERROR else { throw ZipError.inflateFailed }
                        let produced = chunk - stream.pointee.dst_size
                        if produced > 0 { try write(Data(bytes: outBuffer, count: produced)) }
                        if status == COMPRESSION_STATUS_END { finished = true; return }
                        if !isLast && stream.pointee.src_size == 0 && stream.pointee.dst_size > 0 { return }
                        if produced == 0 && stream.pointee.src_size == before {
                            stalls += 1
                            guard stalls < 4 else { throw ZipError.inflateFailed }
                        } else {
                            stalls = 0
                        }
                    }
                }
                if isLast && !finished { throw ZipError.inflateFailed }
            }
        default:
            throw ZipError.unsupportedMethod(entry.method)
        }
        guard written == entry.uncompressedSize else { throw ZipError.truncated }
    }

    // MARK: Helpers

    private static func read(_ handle: FileHandle, at offset: UInt64, count: Int) throws -> Data {
        try handle.seek(toOffset: offset)
        let data = (count == 0) ? Data() : (try handle.read(upToCount: count) ?? Data())
        guard data.count == count else { throw ZipError.truncated }
        return data
    }

    private static func lastIndex(of signature: UInt32, in data: Data) -> Int? {
        guard data.count >= 22 else { return nil }
        for position in stride(from: data.count - 22, through: 0, by: -1) where data.u32(position) == signature {
            return position
        }
        return nil
    }

    /// Raw DEFLATE (what ZIP uses) via Apple's Compression framework;
    /// COMPRESSION_ZLIB there means raw RFC 1951 data.
    private static func inflate(_ data: Data, expectedSize: Int) throws -> Data {
        if expectedSize == 0 { return Data() }
        guard !data.isEmpty else { throw ZipError.inflateFailed }

        var output = Data(count: expectedSize)
        let written = output.withUnsafeMutableBytes { (destination: UnsafeMutableRawBufferPointer) -> Int in
            data.withUnsafeBytes { (source: UnsafeRawBufferPointer) -> Int in
                guard let destinationBase = destination.bindMemory(to: UInt8.self).baseAddress,
                      let sourceBase = source.bindMemory(to: UInt8.self).baseAddress
                else { return 0 }
                return compression_decode_buffer(
                    destinationBase, expectedSize,
                    sourceBase, data.count,
                    nil, COMPRESSION_ZLIB
                )
            }
        }
        guard written == expectedSize else { throw ZipError.inflateFailed }
        return output
    }
}

/// Little-endian reads that return 0 instead of trapping when out of range.
private extension Data {
    func littleEndian(_ offset: Int, bytes: Int) -> UInt64 {
        guard offset >= 0, offset + bytes <= count else { return 0 }
        var value: UInt64 = 0
        for byte in 0 ..< bytes {
            value |= UInt64(self[startIndex + offset + byte]) << (8 * UInt64(byte))
        }
        return value
    }

    func u16(_ offset: Int) -> UInt16 { UInt16(littleEndian(offset, bytes: 2)) }
    func u32(_ offset: Int) -> UInt32 { UInt32(littleEndian(offset, bytes: 4)) }
    func u64(_ offset: Int) -> UInt64 { littleEndian(offset, bytes: 8) }
}
