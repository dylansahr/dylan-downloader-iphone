import Foundation
import zlib

/// The small ZIP subset used by Pixiv's frame archives. Entries are never
/// extracted to paths. Headers are validated before any image is decompressed,
/// and only one bounded frame is materialized at a time.
/// Format: https://pkware.cachefly.net/webdocs/casestudies/APPNOTE.TXT
final class UgoiraZIPArchive {
    enum ArchiveError: Error {
        case malformedArchive, unsupportedArchive, frameMismatch, tooLarge, corruptFrame
    }

    static let maximumArchiveBytes = 128 * 1_024 * 1_024
    static let maximumFrameBytes = 32 * 1_024 * 1_024
    static let maximumTotalFrameBytes = 512 * 1_024 * 1_024
    static let maximumFrames = 1_000
    private static let chunkBytes = 64 * 1_024

    private struct Entry {
        let name: String
        let version: UInt16
        let flags: UInt16
        let method: UInt16
        let time: UInt16
        let date: UInt16
        let checksum: UInt32
        let compressedSize: Int
        let uncompressedSize: Int
        let localOffset: Int
        var dataOffset = 0
    }

    private let handle: FileHandle
    private let fileSize: Int
    private var entries: [String: Entry] = [:]

    init(url: URL, expectedFileNames: [String]) throws {
        try Task.checkCancellation()
        guard url.isFileURL else { throw ArchiveError.malformedArchive }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw ArchiveError.malformedArchive
        }
        guard let size = values.fileSize, size >= 22 else { throw ArchiveError.malformedArchive }
        guard size <= Self.maximumArchiveBytes else { throw ArchiveError.tooLarge }
        guard !expectedFileNames.isEmpty, expectedFileNames.count <= Self.maximumFrames,
              expectedFileNames.allSatisfy(Self.isSafeFrameName),
              Set(expectedFileNames.map { $0.lowercased() }).count == expectedFileNames.count else {
            throw ArchiveError.frameMismatch
        }
        fileSize = size
        handle = try FileHandle(forReadingFrom: url)
        do {
            guard try handle.seekToEnd() == UInt64(size) else { throw ArchiveError.malformedArchive }
            try readDirectory(expectedFileNames: expectedFileNames)
        } catch {
            try? handle.close()
            throw error
        }
    }

    deinit { try? handle.close() }

    static func isSafeFrameName(_ name: String) -> Bool {
        let bytes = Array(name.utf8)
        guard !bytes.isEmpty, bytes.count <= 255, !name.hasPrefix("."), !name.contains(".."),
              bytes.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                  (97...122).contains($0) || $0 == 45 || $0 == 95 || $0 == 46 }) else { return false }
        let suffix = name.split(separator: ".").last?.lowercased() ?? ""
        return ["png", "jpg", "jpeg"].contains(suffix)
    }

    func data(named name: String) throws -> Data {
        try Task.checkCancellation()
        guard let entry = entries[name] else { throw ArchiveError.frameMismatch }
        if entry.method == 8 { return try inflate(entry) }

        var result = Data()
        result.reserveCapacity(entry.uncompressedSize)
        var checksum: uLong = 0
        var offset = 0
        while offset < entry.compressedSize {
            let chunk = try read(at: entry.dataOffset + offset,
                                 count: min(Self.chunkBytes, entry.compressedSize - offset))
            checksum = chunk.withUnsafeBytes { bytes in
                crc32(checksum, bytes.bindMemory(to: Bytef.self).baseAddress, uInt(bytes.count))
            }
            result.append(chunk)
            offset += chunk.count
        }
        guard result.count == entry.uncompressedSize, UInt32(checksum) == entry.checksum else {
            throw ArchiveError.corruptFrame
        }
        return result
    }

    private func readDirectory(expectedFileNames: [String]) throws {
        // EOCD is at the physical end, except for its explicitly sized comment.
        let tailSize = min(fileSize, 22 + 65_535)
        let tail = try read(at: fileSize - tailSize, count: tailSize)
        var endIndex: Int?
        for index in stride(from: tail.count - 22, through: 0, by: -1) {
            if tail.u32(index) == 0x06054b50,
               index + 22 + Int(tail.u16(index + 20)) == tail.count {
                endIndex = index
                break
            }
        }
        guard let endIndex else { throw ArchiveError.malformedArchive }
        let endOffset = fileSize - tailSize + endIndex
        let count = Int(tail.u16(endIndex + 10))
        let centralSize = Int(tail.u32(endIndex + 12))
        let centralOffset = Int(tail.u32(endIndex + 16))
        guard tail.u16(endIndex + 4) == 0, tail.u16(endIndex + 6) == 0,
              tail.u16(endIndex + 8) == tail.u16(endIndex + 10), count != 65_535,
              centralSize != Int(UInt32.max), centralOffset != Int(UInt32.max) else {
            throw ArchiveError.unsupportedArchive
        }
        guard count > 0, count <= Self.maximumFrames else { throw ArchiveError.tooLarge }
        guard count == expectedFileNames.count else { throw ArchiveError.frameMismatch }
        guard centralOffset > 0, centralOffset <= endOffset,
              centralSize == endOffset - centralOffset else { throw ArchiveError.malformedArchive }

        var parsed: [Entry] = []
        var foldedNames: Set<String> = []
        var position = centralOffset
        var totalInflated = 0
        for _ in 0..<count {
            try Task.checkCancellation()
            guard position <= endOffset - 46 else { throw ArchiveError.malformedArchive }
            let header = try read(at: position, count: 46)
            guard header.u32(0) == 0x02014b50 else { throw ArchiveError.malformedArchive }
            let version = header.u16(6), flags = header.u16(8), method = header.u16(10)
            let compressedSize = Int(header.u32(20)), uncompressedSize = Int(header.u32(24))
            let nameLength = Int(header.u16(28)), extraLength = Int(header.u16(30))
            let commentLength = Int(header.u16(32)), localOffset = Int(header.u32(42))
            let attributes = header.u32(38)
            let unixType = (attributes >> 16) & 0xf000
            // Reject encryption, ZIP64, split archives, links, special files,
            // directory records, and compression methods other than store/deflate.
            guard (version == 10 || version == 20), (method == 0 || method == 8),
                  method != 8 || version == 20, flags & ~UInt16(0x080e) == 0,
                  method != 0 || flags & 0x0006 == 0, header.u16(34) == 0,
                  attributes & 0x10 == 0, unixType == 0 || unixType == 0x8000 else {
                throw ArchiveError.unsupportedArchive
            }
            guard compressedSize != Int(UInt32.max), uncompressedSize != Int(UInt32.max),
                  localOffset != Int(UInt32.max) else { throw ArchiveError.unsupportedArchive }
            guard uncompressedSize > 0, compressedSize > 0,
                  uncompressedSize <= Self.maximumFrameBytes,
                  compressedSize <= Self.maximumArchiveBytes,
                  uncompressedSize <= Self.maximumTotalFrameBytes - totalInflated else {
                throw ArchiveError.tooLarge
            }
            guard method != 0 || compressedSize == uncompressedSize else { throw ArchiveError.malformedArchive }
            guard (1...255).contains(nameLength), localOffset < centralOffset,
                  nameLength + extraLength + commentLength <= endOffset - position - 46 else {
                throw ArchiveError.malformedArchive
            }
            let nameData = try read(at: position + 46, count: nameLength)
            guard let name = String(data: nameData, encoding: .utf8), Self.isSafeFrameName(name),
                  foldedNames.insert(name.lowercased()).inserted else { throw ArchiveError.frameMismatch }
            try Self.validateExtra(try read(at: position + 46 + nameLength, count: extraLength))
            parsed.append(Entry(name: name, version: version, flags: flags, method: method,
                time: header.u16(12), date: header.u16(14), checksum: header.u32(16),
                compressedSize: compressedSize, uncompressedSize: uncompressedSize, localOffset: localOffset))
            totalInflated += uncompressedSize
            position += 46 + nameLength + extraLength + commentLength
        }
        guard position == endOffset else { throw ArchiveError.malformedArchive }
        guard Set(parsed.map(\.name)) == Set(expectedFileNames) else { throw ArchiveError.frameMismatch }

        // Exact, non-overlapping coverage also rejects hidden local entries,
        // duplicate offsets, arbitrary prefixes, and payloads inside headers.
        var nextOffset = 0
        for var entry in parsed.sorted(by: { $0.localOffset < $1.localOffset }) {
            try Task.checkCancellation()
            guard entry.localOffset == nextOffset, entry.localOffset <= centralOffset - 30 else {
                throw ArchiveError.malformedArchive
            }
            let header = try read(at: entry.localOffset, count: 30)
            guard header.u32(0) == 0x04034b50, header.u16(4) == entry.version,
                  header.u16(6) == entry.flags, header.u16(8) == entry.method,
                  header.u16(10) == entry.time, header.u16(12) == entry.date else {
                throw ArchiveError.malformedArchive
            }
            let nameLength = Int(header.u16(26)), extraLength = Int(header.u16(28))
            guard nameLength == entry.name.utf8.count,
                  nameLength + extraLength <= centralOffset - entry.localOffset - 30 else {
                throw ArchiveError.malformedArchive
            }
            let name = try read(at: entry.localOffset + 30, count: nameLength)
            guard name == Data(entry.name.utf8) else { throw ArchiveError.frameMismatch }
            try Self.validateExtra(try read(at: entry.localOffset + 30 + nameLength, count: extraLength))
            let hasDescriptor = entry.flags & 0x0008 != 0
            let exactSizes = header.u32(14) == entry.checksum &&
                Int(header.u32(18)) == entry.compressedSize && Int(header.u32(22)) == entry.uncompressedSize
            let emptySizes = header.u32(14) == 0 && header.u32(18) == 0 && header.u32(22) == 0
            guard exactSizes || (hasDescriptor && emptySizes) else { throw ArchiveError.malformedArchive }
            entry.dataOffset = entry.localOffset + 30 + nameLength + extraLength
            guard entry.compressedSize <= centralOffset - entry.dataOffset else { throw ArchiveError.malformedArchive }
            nextOffset = entry.dataOffset + entry.compressedSize
            if hasDescriptor {
                guard nextOffset <= centralOffset - 12 else { throw ArchiveError.malformedArchive }
                let descriptor = try read(at: nextOffset, count: min(16, centralOffset - nextOffset))
                if descriptor.count >= 16, descriptor.u32(0) == 0x08074b50,
                   descriptor.u32(4) == entry.checksum,
                   Int(descriptor.u32(8)) == entry.compressedSize,
                   Int(descriptor.u32(12)) == entry.uncompressedSize {
                    nextOffset += 16
                } else if descriptor.u32(0) == entry.checksum,
                          Int(descriptor.u32(4)) == entry.compressedSize,
                          Int(descriptor.u32(8)) == entry.uncompressedSize {
                    nextOffset += 12
                } else { throw ArchiveError.malformedArchive }
            }
            entries[entry.name] = entry
        }
        guard nextOffset == centralOffset else { throw ArchiveError.malformedArchive }
    }

    private func inflate(_ entry: Entry) throws -> Data {
        var stream = z_stream()
        // ZIP method 8 is raw DEFLATE, without a zlib or gzip wrapper. ZIP's
        // own CRC and both advertised sizes are independently checked below.
        guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw ArchiveError.corruptFrame
        }
        defer { inflateEnd(&stream) }
        // One extra byte detects a lying expanded-size field without allowing
        // an attacker to grow the buffer. The caller receives only frame bytes.
        var result = Data(count: entry.uncompressedSize + 1)
        var written = 0, consumed = 0
        var checksum: uLong = 0
        var ended = false
        try result.withUnsafeMutableBytes { (output: UnsafeMutableRawBufferPointer) in
            let outputBase = output.bindMemory(to: Bytef.self).baseAddress!
            while consumed < entry.compressedSize, !ended {
                try Task.checkCancellation()
                let chunk = try read(at: entry.dataOffset + consumed,
                                     count: min(Self.chunkBytes, entry.compressedSize - consumed))
                consumed += chunk.count
                try chunk.withUnsafeBytes { (input: UnsafeRawBufferPointer) in
                    stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: Bytef.self).baseAddress!)
                    stream.avail_in = uInt(input.count)
                    defer { stream.next_in = nil; stream.avail_in = 0 }
                    while true {
                        try Task.checkCancellation()
                        let capacity = min(Self.chunkBytes, output.count - written)
                        guard capacity > 0 else { throw ArchiveError.corruptFrame }
                        stream.next_out = outputBase.advanced(by: written)
                        stream.avail_out = uInt(capacity)
                        let previousInput = stream.avail_in
                        let status = zlib.inflate(&stream, Z_NO_FLUSH)
                        let produced = capacity - Int(stream.avail_out)
                        guard produced <= entry.uncompressedSize - written else { throw ArchiveError.corruptFrame }
                        if produced > 0 {
                            checksum = crc32(checksum, outputBase.advanced(by: written), uInt(produced))
                            written += produced
                        }
                        if status == Z_STREAM_END {
                            guard stream.avail_in == 0, consumed == entry.compressedSize,
                                  written == entry.uncompressedSize else { throw ArchiveError.corruptFrame }
                            ended = true
                            break
                        }
                        // A depleted input chunk may need the following chunk.
                        // Any other non-progress/error state is malformed data.
                        if status == Z_BUF_ERROR, stream.avail_in == 0, produced == 0 { break }
                        guard status == Z_OK, previousInput > stream.avail_in || produced > 0 else {
                            throw ArchiveError.corruptFrame
                        }
                        if stream.avail_in == 0, stream.avail_out > 0 { break }
                    }
                }
            }
        }
        guard ended, written == entry.uncompressedSize, UInt32(checksum) == entry.checksum else {
            throw ArchiveError.corruptFrame
        }
        result.removeLast()
        return result
    }

    private func read(at offset: Int, count: Int) throws -> Data {
        try Task.checkCancellation()
        guard offset >= 0, count >= 0, offset <= fileSize, count <= fileSize - offset else {
            throw ArchiveError.malformedArchive
        }
        if count == 0 { return Data() }
        try handle.seek(toOffset: UInt64(offset))
        guard let data = try handle.read(upToCount: count), data.count == count else {
            throw ArchiveError.malformedArchive
        }
        return data
    }

    private static func validateExtra(_ data: Data) throws {
        var position = 0
        var seen: Set<UInt16> = []
        while position < data.count {
            guard position <= data.count - 4 else { throw ArchiveError.malformedArchive }
            let identifier = data.u16(position), size = Int(data.u16(position + 2))
            guard size <= data.count - position - 4, seen.insert(identifier).inserted else {
                throw ArchiveError.malformedArchive
            }
            // Do not let alternate path, ZIP64, or encryption metadata override
            // the literal, bounded filename/sizes already validated above.
            guard ![UInt16(0x0001), 0x0017, 0x0018, 0x7075, 0x9901].contains(identifier) else {
                throw ArchiveError.unsupportedArchive
            }
            position += 4 + size
        }
    }
}

private extension Data {
    // Callers establish the containing fixed-header/extra-field bounds first.
    func u16(_ offset: Int) -> UInt16 {
        UInt16(self[offset]) | (UInt16(self[offset + 1]) << 8)
    }
    func u32(_ offset: Int) -> UInt32 {
        UInt32(u16(offset)) | (UInt32(u16(offset + 2)) << 16)
    }
}
