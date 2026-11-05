import Foundation
import Darwin
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// ImageIO receives ONE picture per destination. Only the resulting palette
/// and LZW image block are appended to the animation; decoded past frames are
/// never retained by a multi-image ImageIO destination until finalization.
final class GIFFrameWriter {
    private let handle: FileHandle
    private let width: Int
    private let height: Int
    private var bytes = 0
    private(set) var frames = 0
    private var finished = false
    private let maximumBytes = 268_435_456

    init(url: URL, width: Int, height: Int) throws {
        guard (1...4096).contains(width), (1...4096).contains(height) else {
            throw XGIFConverter.ConversionError.encodeFailed
        }
        let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else { throw XGIFConverter.ConversionError.encodeFailed }
        self.width = width
        self.height = height
        handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        // Every frame has its own local color table. No global palette can
        // accidentally recolor the next frame when ImageIO chooses new colors.
        var header = Data("GIF89a".utf8)
        header.append(contentsOf: Self.word(width) + Self.word(height) + [0x70, 0, 0])
        header.append(contentsOf: [0x21, 0xff, 11])
        header.append(Data("NETSCAPE2.0".utf8))
        header.append(contentsOf: [3, 1, 0, 0, 0])
        try append(header)
    }

    deinit { try? handle.close() }

    func add(_ image: CGImage, delayCentiseconds: Int) throws {
        guard !finished, image.width == width, image.height == height else {
            throw XGIFConverter.ConversionError.encodeFailed
        }
        try autoreleasepool {
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, UTType.gif.identifier as CFString, 1, nil) else {
                throw XGIFConverter.ConversionError.encodeFailed
            }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { throw XGIFConverter.ConversionError.encodeFailed }
            let encoded = data as Data
            let frame = try Self.frameBlock(encoded, width: width, height: height)
            let delay = min(65_535, max(2, delayCentiseconds))
            // Keep a frame's transparency flag/index; use disposal 1 because
            // every video picture covers the entire logical screen.
            var control = Data([0x21, 0xf9, 4, 0x04 | frame.transparencyFlag])
            control.append(contentsOf: Self.word(delay) + [frame.transparentIndex, 0])
            try append(control)
            try append(frame.block)
        }
        frames += 1
    }

    func finish() throws {
        guard !finished, frames > 0 else { throw XGIFConverter.ConversionError.encodeFailed }
        try append(Data([0x3b]))
        try handle.synchronize()
        try handle.close()
        finished = true
    }

    private func append(_ data: Data) throws {
        guard data.count <= maximumBytes - bytes else { throw XGIFConverter.ConversionError.tooLarge }
        try handle.write(contentsOf: data)
        bytes += data.count
    }

    private static func word(_ value: Int) -> [UInt8] { [UInt8(value & 255), UInt8((value >> 8) & 255)] }

    private static func frameBlock(_ data: Data, width: Int, height: Int) throws
        -> (block: Data, transparencyFlag: UInt8, transparentIndex: UInt8) {
        // Parse only the single-frame GIF produced by Apple's encoder. Reject
        // unknown/truncated blocks rather than emitting a partially valid GIF.
        let input = [UInt8](data)
        func invalid() -> XGIFConverter.ConversionError { .encodeFailed }
        guard input.count >= 14,
              ["GIF87a", "GIF89a"].contains(String(bytes: input[0..<6], encoding: .ascii) ?? ""),
              (Int(input[6]) | (Int(input[7]) << 8)) == width,
              (Int(input[8]) | (Int(input[9]) << 8)) == height else { throw invalid() }
        var position = 13
        var globalPalette: [UInt8] = []
        if input[10] & 0x80 != 0 {
            let count = 3 * (1 << (Int(input[10] & 7) + 1))
            guard position + count <= input.count else { throw invalid() }
            globalPalette = Array(input[position..<position + count]); position += count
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
                let palette: [UInt8]
                if descriptor[9] & 0x80 != 0 {
                    let count = 3 * (1 << (Int(descriptor[9] & 7) + 1))
                    guard position + count < input.count else { throw invalid() }
                    palette = Array(input[position..<position + count]); position += count
                } else {
                    guard !globalPalette.isEmpty else { throw invalid() }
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
                var block = Data(descriptor)
                block.append(contentsOf: palette)
                block.append(contentsOf: input[imageStart..<position])
                return (block, transparencyFlag, transparentIndex)
            } else { throw invalid() }
        }
        throw invalid()
    }
}
