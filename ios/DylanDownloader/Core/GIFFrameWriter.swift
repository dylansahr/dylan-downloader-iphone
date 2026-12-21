import Foundation
import Darwin
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// ImageIO receives ONE picture per destination. Only the resulting palette
/// and LZW image block are appended to the animation; decoded past frames are
/// never retained by a multi-image ImageIO destination until finalization.
final class GIFFrameWriter {
    static let maximumDimension = Int(UInt16.max)
    private static let maximumDelay = Int(UInt16.max)
    private static let bufferLimit = 128 * 1_024
    struct EncodedFrame: Sendable {
        fileprivate let bytes: Data
        fileprivate let descriptor: [UInt8]
        fileprivate let palette: Range<Int>
        fileprivate let imageData: Range<Int>
        fileprivate let transparencyFlag: UInt8
        fileprivate let transparentIndex: UInt8
    }

    private let handle: FileHandle
    private let width: Int
    private let height: Int
    private var bytesSinceCapacityCheck = 0
    private var writeBuffer = Data()
    private let outputDirectory: URL
    private let availableBytes: (URL) throws -> Int64?
    private(set) var frames = 0
    private var finished = false

    init(url: URL, width: Int, height: Int,
         availableBytes: ((URL) throws -> Int64?)? = nil) throws {
        guard (1...Self.maximumDimension).contains(width), (1...Self.maximumDimension).contains(height) else {
            throw XGIFConverter.ConversionError.encodeFailed
        }
        var header = Data("GIF89a".utf8)
        header.append(contentsOf: Self.word(width) + Self.word(height) + [0x70, 0, 0])
        header.append(contentsOf: [0x21, 0xff, 11])
        header.append(Data("NETSCAPE2.0".utf8))
        header.append(contentsOf: [3, 1, 0, 0, 0])
        outputDirectory = url.deletingLastPathComponent()
        let capacity = availableBytes ?? Self.freeBytes
        self.availableBytes = capacity
        if let free = try capacity(outputDirectory), free < Int64(header.count + 1) {
            throw XGIFConverter.ConversionError.insufficientSpace
        }
        let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else {
            if errno == ENOSPC || errno == EDQUOT { throw XGIFConverter.ConversionError.insufficientSpace }
            throw XGIFConverter.ConversionError.encodeFailed
        }
        self.width = width
        self.height = height
        handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        // Every frame has its own local color table. No global palette can
        // accidentally recolor the next frame when ImageIO chooses new colors.
        writeBuffer = header
    }

    deinit { try? handle.close() }

    func add(_ image: CGImage, delayCentiseconds: Int, restoreBackground: Bool = false) throws {
        guard (1...Self.maximumDelay).contains(delayCentiseconds) else {
            throw XGIFConverter.ConversionError.unsupportedTiming
        }
        guard image.width == width, image.height == height else { throw XGIFConverter.ConversionError.encodeFailed }
        try appendFrame(Self.compressImage(image), delayCentiseconds: delayCentiseconds, restoreBackground: restoreBackground)
    }

    static func compressImage(_ image: CGImage) throws -> EncodedFrame {
        return try autoreleasepool {
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, UTType.gif.identifier as CFString, 1, nil) else {
                throw XGIFConverter.ConversionError.encodeFailed
            }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { throw XGIFConverter.ConversionError.encodeFailed }
            return try Self.parseFrame(data as Data, width: image.width, height: image.height)
        }
    }

    func addVideoFrame(_ frame: EncodedFrame, delayCentiseconds: Int) throws {
        guard delayCentiseconds > 0 else { throw XGIFConverter.ConversionError.unsupportedTiming }
        // GIF stores a 16-bit delay. Split long holds without re-encoding the picture.
        var remaining = delayCentiseconds
        while remaining > 0 {
            try Task.checkCancellation()
            let delay = min(remaining, Self.maximumDelay)
            try appendFrame(frame, delayCentiseconds: delay, restoreBackground: false)
            remaining -= delay
        }
    }

    private func appendFrame(_ frame: EncodedFrame, delayCentiseconds: Int, restoreBackground: Bool) throws {
        guard !finished else { throw XGIFConverter.ConversionError.encodeFailed }
        // Independent Ugoira pictures clear the previous frame's transparent pixels.
        var header = Data([0x21, 0xf9, 4, (restoreBackground ? 0x08 : 0x04) | frame.transparencyFlag])
        header.append(contentsOf: Self.word(delayCentiseconds) + [frame.transparentIndex, 0])
        header.append(contentsOf: frame.descriptor)
        header.append(frame.bytes[frame.palette])
        try append(header, imageData: frame.bytes[frame.imageData])
        frames += 1
    }

    func finish() throws {
        guard !finished, frames > 0 else { throw XGIFConverter.ConversionError.encodeFailed }
        try append(Data([0x3b]))
        try flush()
        do { try handle.synchronize() }
        catch { throw Self.outputError(error) }
        try handle.close()
        finished = true
    }

    private func append(_ data: Data, imageData: Data? = nil) throws {
        let count = data.count + (imageData?.count ?? 0)
        if bytesSinceCapacityCheck + count >= 1_024 * 1_024 {
            if let free = try availableBytes(outputDirectory), free < Int64(writeBuffer.count) + Int64(count) {
                throw XGIFConverter.ConversionError.insufficientSpace
            }
            bytesSinceCapacityCheck = 0
        }
        if count >= Self.bufferLimit {
            try flush()
            try write(data)
            if let imageData { try write(imageData) }
        } else {
            if writeBuffer.count + count > Self.bufferLimit { try flush() }
            writeBuffer.append(data)
            if let imageData { writeBuffer.append(imageData) }
        }
        bytesSinceCapacityCheck += count
    }

    private func flush() throws {
        guard !writeBuffer.isEmpty else { return }
        try write(writeBuffer)
        writeBuffer.removeAll(keepingCapacity: true)
    }

    private func write(_ data: Data) throws {
        do { try handle.write(contentsOf: data) }
        catch { throw Self.outputError(error) }
    }

    private static func outputError(_ error: Error) -> Error {
        let issue = error as NSError
        if (issue.domain == NSCocoaErrorDomain && issue.code == CocoaError.fileWriteOutOfSpace.rawValue)
            || (issue.domain == NSPOSIXErrorDomain && (issue.code == Int(ENOSPC) || issue.code == Int(EDQUOT))) {
            return XGIFConverter.ConversionError.insufficientSpace
        }
        return error
    }

    private static func freeBytes(_ directory: URL) throws -> Int64? {
        let values = try directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        return values.volumeAvailableCapacityForImportantUsage ?? values.volumeAvailableCapacity.map(Int64.init)
    }

    private static func word(_ value: Int) -> [UInt8] { [UInt8(value & 255), UInt8((value >> 8) & 255)] }

    private static func parseFrame(_ data: Data, width: Int, height: Int) throws -> EncodedFrame {
        // Parse only the single-frame GIF produced by Apple's encoder. Reject
        // unknown/truncated blocks rather than emitting a partially valid GIF.
        // Borrow ImageIO's encoded bytes. Copying the entire frame into a
        // second byte array adds avoidable allocation and memory traffic.
        return try data.withUnsafeBytes { (input: UnsafeRawBufferPointer) in
            func invalid() -> XGIFConverter.ConversionError { .encodeFailed }
            guard input.count >= 14,
                  ["GIF87a", "GIF89a"].contains(String(bytes: input[0..<6], encoding: .ascii) ?? ""),
                  (Int(input[6]) | (Int(input[7]) << 8)) == width,
                  (Int(input[8]) | (Int(input[9]) << 8)) == height else { throw invalid() }
            var position = 13
            var globalPalette: Range<Int>? = nil
            if input[10] & 0x80 != 0 {
                let count = 3 * (1 << (Int(input[10] & 7) + 1))
                guard position + count <= input.count else { throw invalid() }
                globalPalette = position..<position + count; position += count
            }
            var transparencyFlag: UInt8 = 0, transparentIndex: UInt8 = 0
            while position < input.count {
                if input[position] == 0x21 {
                    guard position + 2 < input.count else { throw invalid() }
                    if input[position + 1] == 0xf9 {
                        guard position + 8 <= input.count, input[position + 2] == 4,
                              input[position + 7] == 0 else { throw invalid() }
                        transparencyFlag = input[position + 3] & 1
                        transparentIndex = input[position + 6]
                    }
                    position += 2
                    while true {
                        guard position < input.count else { throw invalid() }
                        let count = Int(input[position]); position += 1
                        guard position + count <= input.count else { throw invalid() }
                        position += count
                        if count == 0 { break }
                    }
                } else if input[position] == 0x2c {
                    guard position + 10 < input.count,
                          input[position + 1] == 0, input[position + 2] == 0,
                          input[position + 3] == 0, input[position + 4] == 0,
                          (Int(input[position + 5]) | (Int(input[position + 6]) << 8)) == width,
                          (Int(input[position + 7]) | (Int(input[position + 8]) << 8)) == height else { throw invalid() }
                    var descriptor = Array(input[position..<position + 10])
                    position += 10
                    let palette: Range<Int>
                    if descriptor[9] & 0x80 != 0 {
                        let count = 3 * (1 << (Int(descriptor[9] & 7) + 1))
                        guard position + count < input.count else { throw invalid() }
                        palette = position..<position + count; position += count
                    } else {
                        guard let globalPalette else { throw invalid() }
                        palette = globalPalette
                        descriptor[9] = (descriptor[9] & 0x40) | 0x80 | (input[10] & 7)
                    }
                    let imageStart = position
                    guard input[position] >= 2, input[position] <= 8 else { throw invalid() }
                    position += 1
                    while true {
                        guard position < input.count else { throw invalid() }
                        let count = Int(input[position]); position += 1
                        guard position + count <= input.count else { throw invalid() }
                        position += count
                        if count == 0 { break }
                    }
                    guard position + 1 == input.count, input[position] == 0x3b else { throw invalid() }
                    return EncodedFrame(bytes: data, descriptor: descriptor, palette: palette, imageData: imageStart..<position,
                                        transparencyFlag: transparencyFlag, transparentIndex: transparentIndex)
                } else { throw invalid() }
            }
            throw invalid()
        }
    }
}
