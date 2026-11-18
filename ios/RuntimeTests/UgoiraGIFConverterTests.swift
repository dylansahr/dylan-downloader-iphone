import XCTest
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import DylanDownloader

final class UgoiraGIFConverterTests: XCTestCase {
    func testStoredAndDeflatedFramesKeepMetadataOrderDimensionsTimingAndLoop() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        // ZIP order and central-directory order both deliberately differ from
        // the animation metadata. The compressed fixtures are raw DEFLATE,
        // generated independently with Python's zlib, not this ZIP reader.
        let archive = makeArchive([
            File(name: "blue.png", bytes: Self.blue, compressed: Self.blueDeflate, descriptor: .signed),
            File(name: "green.png", bytes: Self.green, compressed: Self.greenDeflate, descriptor: .unsigned),
            File(name: "red.png", bytes: Self.red)
        ], centralOrder: [2, 0, 1])
        let input = directory.appendingPathComponent("original.zip")
        try archive.write(to: input)
        let frames = [PixivFrame(file: "red.png", delay: 16), PixivFrame(file: "blue.png", delay: 17),
                      PixivFrame(file: "green.png", delay: 17)]
        let result = try await UgoiraGIFConverter.convert(input: input, animation: animation(frames), into: directory)
        XCTAssertEqual(result.frames, 3)
        XCTAssertEqual(result.width, 6)
        XCTAssertEqual(result.height, 4)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(result.fileURL as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.gif.identifier)
        XCTAssertEqual(CGImageSourceGetCount(source), 3)
        let properties = try XCTUnwrap(CGImageSourceCopyProperties(source, nil) as? [CFString: Any])
        let loop = try XCTUnwrap(properties[kCGImagePropertyGIFDictionary] as? [CFString: Any])
        XCTAssertEqual((loop[kCGImagePropertyGIFLoopCount] as? NSNumber)?.intValue, 0)
        for index in 0..<3 {
            let frame = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, index, nil))
            XCTAssertEqual(frame.width, 6)
            XCTAssertEqual(frame.height, 4)
            let pixel = try sample(frame, x: 2, y: 2)
            let color = [0, 2, 1][index]
            XCTAssertGreaterThan(pixel[color], 240, "Frame order must come from metadata, not ZIP filenames or offsets.")
            for channel in 0..<3 where channel != color { XCTAssertLessThan(pixel[channel], 15) }
            let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any])
            let timing = try XCTUnwrap(properties[kCGImagePropertyGIFDictionary] as? [CFString: Any])
            let delay = try XCTUnwrap(timing[kCGImagePropertyGIFUnclampedDelayTime] as? NSNumber).doubleValue
            XCTAssertEqual(delay, [0.02, 0.01, 0.02][index], accuracy: 0.0001)
        }
        XCTAssertEqual(try Data(contentsOf: input), archive)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).count, 2,
                       "Only the original archive and final GIF should exist; frames are never extracted.")
        report("pixiv-ugoira-gif", ["frames": 3, "width": 6, "height": 4, "loopCount": 0,
            "frameDelaysMilliseconds": [20, 10, 20], "metadataOrderKept": true,
            "storedAndRawDeflate": true, "signedAndUnsignedDescriptors": true, "originalBytesPreserved": true])
    }

    func testBinaryTransparencyClearsPreviousFrameAndFractionalAlphaIsRejected() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let binary = try makePNG(width: 6, height: 4, alpha: 1, transparentLeftHalf: true)
        let files = [File(name: "a.png", bytes: Self.red), File(name: "b.png", bytes: binary)]
        let input = directory.appendingPathComponent("alpha.zip")
        try makeArchive(files).write(to: input)
        let result = try await UgoiraGIFConverter.convert(input: input, animation: animation(), into: directory)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(result.fileURL as CFURL, nil))
        let frame = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 1, nil))
        XCTAssertEqual(try sample(frame, x: 1, y: 1)[3], 0, "A transparent pixel must not retain the prior red frame.")
        let opaque = try sample(frame, x: 4, y: 1)
        XCTAssertGreaterThan(opaque[2], 240)
        XCTAssertEqual(opaque[3], 255)
        try FileManager.default.removeItem(at: result.fileURL)

        let partial = try makePNG(width: 6, height: 4, alpha: 0.5)
        try await assertRejected(makeArchive([files[0], File(name: "b.png", bytes: partial)]),
                                 expected: .unsupportedTransparency, in: directory)
        report("pixiv-ugoira-transparency", ["binaryAlphaPreserved": true,
            "previousFrameCleared": true, "fractionalAlphaRejectedWithoutFlattening": true])
    }

    func testCorruptAndUnsafeArchivesFailWithoutReplacingTheOriginalOrLeavingGIFs() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let a = File(name: "a.png", bytes: Self.red)
        let b = File(name: "b.png", bytes: Self.blue, compressed: Self.blueDeflate)
        var badCRC = b
        badCRC.checksumOverride = Self.checksum(Self.blue) ^ 1
        var traversal = b
        traversal.name = "../b.png"
        var duplicate = b
        duplicate.name = "a.png"
        var encrypted = b
        encrypted.flags = 1
        var link = b
        link.attributes = UInt32(0o120777) << 16
        var overlapping = b
        overlapping.localOffsetOverride = 0
        var wrongName = b
        wrongName.localName = "c.png"
        var extraCompressedBytes = b
        extraCompressedBytes.compressed?.append(0)
        var truncatedStream = b
        truncatedStream.compressed?.removeLast()
        var understated = b
        understated.declaredSize = Self.blue.count - 1
        var overstated = b
        overstated.declaredSize = Self.blue.count + 1
        var wrongLocalCRC = makeArchive([a, b])
        wrongLocalCRC[14] ^= 1
        let cases: [(Data, UgoiraGIFConverter.ConversionError)] = [
            (makeArchive([a, badCRC]), .invalidArchive),
            (makeArchive([a, traversal]), .frameMismatch),
            (makeArchive([a, duplicate]), .frameMismatch),
            (makeArchive([a, encrypted]), .unsupportedArchive),
            (makeArchive([a, link]), .unsupportedArchive),
            (makeArchive([a, overlapping]), .invalidArchive),
            (makeArchive([a, wrongName]), .frameMismatch),
            (makeArchive([a, extraCompressedBytes]), .invalidArchive),
            (makeArchive([a, truncatedStream]), .invalidArchive),
            (makeArchive([a, understated]), .invalidArchive),
            (makeArchive([a, overstated]), .invalidArchive),
            (wrongLocalCRC, .invalidArchive),
            (Data(makeArchive([a, b]).dropLast()), .invalidArchive)
        ]
        for (bytes, expected) in cases { try await assertRejected(bytes, expected: expected, in: directory) }
        report("pixiv-ugoira-invalid-archives", ["rejectedCases": cases.count,
            "crcAndSizeChecked": true, "traversalAndLinksRejected": true,
            "localAndCentralHeadersCrossChecked": true, "trailingDeflateBytesRejected": true,
            "partialOutputAbsent": true, "originalBytesPreserved": true])
    }

    func testTimingImageAndArchiveBoundsAreRejectedBeforeUnboundedWork() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = [File(name: "a.png", bytes: Self.red), File(name: "b.png", bytes: Self.blue)]
        let normal = makeArchive(files)
        for delays in [[0, 20], [-1, 20], [1, 20], [5, 5], [655_351, 20]] {
            let frames = zip(["a.png", "b.png"], delays).map { PixivFrame(file: $0.0, delay: $0.1) }
            try await assertRejected(normal, frames: frames, expected: .unsupportedTiming, in: directory)
        }
        let duplicates = [PixivFrame(file: "a.png", delay: 20), PixivFrame(file: "a.png", delay: 20)]
        try await assertRejected(normal, frames: duplicates, expected: .frameMismatch, in: directory)
        let missing = [PixivFrame(file: "a.png", delay: 20), PixivFrame(file: "missing.png", delay: 20)]
        try await assertRejected(normal, frames: missing, expected: .frameMismatch, in: directory)
        let tooMany = (0...UgoiraZIPArchive.maximumFrames).map { PixivFrame(file: "\($0).png", delay: 20) }
        try await assertRejected(normal, frames: tooMany, expected: .tooLarge, in: directory)

        var oversizedFrame = File(name: "b.png", bytes: Self.blue, compressed: Self.blueDeflate)
        oversizedFrame.declaredSize = UgoiraZIPArchive.maximumFrameBytes + 1
        try await assertRejected(makeArchive([files[0], oversizedFrame]), expected: .tooLarge, in: directory)
        let inflatedFiles = (0..<17).map { index -> File in
            var file = File(name: "\(index).png", bytes: Self.red, compressed: Self.redDeflate)
            file.declaredSize = UgoiraZIPArchive.maximumFrameBytes
            return file
        }
        try await assertRejected(makeArchive(inflatedFiles),
            frames: inflatedFiles.map { PixivFrame(file: $0.name, delay: 20) }, expected: .tooLarge, in: directory)
        let tooWide = try makePNG(width: 4_097, height: 1, alpha: 1)
        try await assertRejected(makeArchive([File(name: "a.png", bytes: tooWide), files[1]]),
                                 expected: .tooLarge, in: directory)
        let mismatched = try makePNG(width: 6, height: 5, alpha: 1)
        try await assertRejected(makeArchive([files[0], File(name: "b.png", bytes: mismatched)]),
                                 expected: .decodeFailed, in: directory)

        let sparse = directory.appendingPathComponent("oversized.zip")
        XCTAssertTrue(FileManager.default.createFile(atPath: sparse.path, contents: nil))
        let handle = try FileHandle(forWritingTo: sparse)
        try handle.truncate(atOffset: UInt64(UgoiraZIPArchive.maximumArchiveBytes + 1))
        try handle.close()
        do {
            _ = try await UgoiraGIFConverter.convert(input: sparse, animation: animation(), into: directory)
            XCTFail("The archive size limit must be checked before loading ZIP contents.")
        } catch {
            XCTAssertEqual(error as? UgoiraGIFConverter.ConversionError, .tooLarge)
        }
        try assertNoGIF(in: directory)
        report("pixiv-ugoira-resource-policy", ["invalidDelaysRejectedWithoutClamping": true,
            "missingAndDuplicateFramesRejected": true, "frameCountBounded": true,
            "compressedAndInflatedBytesBounded": true, "pixelDimensionsCheckedBeforeDecode": true,
            "differentFrameDimensionsRejected": true])
    }

    func testRawDeflateCanCrossInputAndOutputChunkBoundaries() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let bytes = Data((0..<196_609).map { UInt8(truncatingIfNeeded: ($0 &* 73) ^ ($0 >> 7)) })
        let archive = makeArchive([File(name: "a.png", bytes: bytes, compressed: Self.rawStoredDeflate(bytes)),
                                   File(name: "b.png", bytes: Self.blue)])
        let input = directory.appendingPathComponent("chunk-boundaries.zip")
        try archive.write(to: input)
        let reader = try UgoiraZIPArchive(url: input, expectedFileNames: ["a.png", "b.png"])
        XCTAssertEqual(try reader.data(named: "a.png"), bytes)
        XCTAssertEqual(try reader.data(named: "b.png"), Self.blue)
    }

    func testCancellationBeforeAndDuringConversionKeepsArchiveAndRemovesPartialGIF() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let input = directory.appendingPathComponent("cancellation.zip")
        let original = makeArchive([File(name: "a.png", bytes: Self.red), File(name: "b.png", bytes: Self.blue)])
        try original.write(to: input)
        let metadata = animation()
        let alreadyCancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await UgoiraGIFConverter.convert(input: input, animation: metadata, into: directory)
        }
        do {
            _ = try await alreadyCancelled.value
            XCTFail("An already cancelled conversion must not start.")
        } catch is CancellationError {}
        try assertNoGIF(in: directory)
        do {
            _ = try await UgoiraGIFConverter.convert(input: input, animation: metadata, into: directory) { done, _ in
                if done == 1 { withUnsafeCurrentTask { $0?.cancel() } }
            }
            XCTFail("Cancellation after writing a real frame must remove the partial GIF.")
        } catch is CancellationError {}
        XCTAssertEqual(try Data(contentsOf: input), original)
        try assertNoGIF(in: directory)
        report("pixiv-ugoira-cancellation", ["cancelledBeforeDecode": true, "cancelledAfterOneEncodedFrame": true,
            "partialOutputAbsent": true, "originalBytesPreserved": true])
    }

    private func animation(_ frames: [PixivFrame]? = nil) -> PixivAnimation {
        PixivAnimation(zipURL: URL(string: "https://i.pximg.net/img-zip-ugoira/fixture.zip")!, mimeType: "image/png",
                       frames: frames ?? [PixivFrame(file: "a.png", delay: 20), PixivFrame(file: "b.png", delay: 30)])
    }

    private func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ugoira-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        return directory
    }

    private func assertRejected(_ bytes: Data, frames: [PixivFrame]? = nil,
                                expected: UgoiraGIFConverter.ConversionError, in directory: URL,
                                file: StaticString = #filePath, line: UInt = #line) async throws {
        let input = directory.appendingPathComponent("rejected-\(UUID().uuidString).zip")
        try bytes.write(to: input)
        do {
            _ = try await UgoiraGIFConverter.convert(input: input, animation: animation(frames), into: directory)
            XCTFail("Invalid animation unexpectedly converted.", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? UgoiraGIFConverter.ConversionError, expected, "Unexpected error: \(error)", file: file, line: line)
        }
        XCTAssertEqual(try Data(contentsOf: input), bytes, file: file, line: line)
        try assertNoGIF(in: directory, file: file, line: line)
    }

    private func assertNoGIF(in directory: URL, file: StaticString = #filePath, line: UInt = #line) throws {
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        XCTAssertTrue(files.filter { $0.pathExtension == "gif" }.isEmpty, "Failed/cancelled conversions must remove partial GIFs.", file: file, line: line)
    }

    private func makePNG(width: Int, height: Int, alpha: CGFloat, transparentLeftHalf: Bool = false) throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: alpha))
        let start = transparentLeftHalf ? width / 2 : 0
        context.fill(CGRect(x: start, y: 0, width: width - start, height: height))
        let bytes = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(bytes as CFMutableData, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return bytes as Data
    }

    private func sample(_ image: CGImage, x: Int, y: Int) throws -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        try pixels.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        let offset = (y * image.width + x) * 4
        return Array(pixels[offset..<offset + 4])
    }

    private enum Descriptor: Equatable { case signed, unsigned }
    private struct File {
        var name: String
        var bytes: Data
        var compressed: Data? = nil
        var descriptor: Descriptor? = nil
        var declaredSize: Int? = nil
        var checksumOverride: UInt32? = nil
        var flags: UInt16 = 0
        var attributes: UInt32 = 0
        var localName: String? = nil
        var localOffsetOverride: Int? = nil
    }

    private func makeArchive(_ files: [File], centralOrder: [Int]? = nil) -> Data {
        var result = Data()
        var central: [Data] = []
        for file in files {
            let offset = result.count
            let payload = file.compressed ?? file.bytes
            let checksum = file.checksumOverride ?? Self.checksum(file.bytes)
            let flags = file.flags | (file.descriptor == nil ? 0 : 8)
            let method: UInt16 = file.compressed == nil ? 0 : 8
            let size = file.declaredSize ?? file.bytes.count
            let localName = Data((file.localName ?? file.name).utf8)
            Self.append32(0x04034b50, to: &result)
            for number in [UInt16(20), flags, method, 0, 0] { Self.append16(number, to: &result) }
            Self.append32(file.descriptor == nil ? checksum : 0, to: &result)
            Self.append32(file.descriptor == nil ? UInt32(payload.count) : 0, to: &result)
            Self.append32(file.descriptor == nil ? UInt32(size) : 0, to: &result)
            Self.append16(UInt16(localName.count), to: &result)
            Self.append16(0, to: &result)
            result.append(localName)
            result.append(payload)
            if let descriptor = file.descriptor {
                if descriptor == .signed { Self.append32(0x08074b50, to: &result) }
                Self.append32(checksum, to: &result)
                Self.append32(UInt32(payload.count), to: &result)
                Self.append32(UInt32(size), to: &result)
            }
            let name = Data(file.name.utf8)
            var record = Data()
            Self.append32(0x02014b50, to: &record)
            for number in [UInt16(0x0314), 20, flags, method, 0, 0] { Self.append16(number, to: &record) }
            Self.append32(checksum, to: &record)
            Self.append32(UInt32(payload.count), to: &record)
            Self.append32(UInt32(size), to: &record)
            for number in [UInt16(name.count), 0, 0, 0, 0] { Self.append16(number, to: &record) }
            Self.append32(file.attributes, to: &record)
            Self.append32(UInt32(file.localOffsetOverride ?? offset), to: &record)
            record.append(name)
            central.append(record)
        }
        let centralOffset = result.count
        for index in centralOrder ?? Array(files.indices) { result.append(central[index]) }
        let centralSize = result.count - centralOffset
        Self.append32(0x06054b50, to: &result)
        for number in [UInt16(0), 0, UInt16(files.count), UInt16(files.count)] { Self.append16(number, to: &result) }
        Self.append32(UInt32(centralSize), to: &result)
        Self.append32(UInt32(centralOffset), to: &result)
        Self.append16(0, to: &result)
        return result
    }

    private static func append16(_ value: UInt16, to data: inout Data) {
        data.append(contentsOf: [UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8)])
    }
    private static func append32(_ value: UInt32, to data: inout Data) {
        append16(UInt16(truncatingIfNeeded: value), to: &data)
        append16(UInt16(truncatingIfNeeded: value >> 16), to: &data)
    }
    private static func checksum(_ bytes: Data) -> UInt32 {
        var checksum = UInt32.max
        for byte in bytes {
            checksum ^= UInt32(byte)
            for _ in 0..<8 { checksum = checksum & 1 == 0 ? checksum >> 1 : (checksum >> 1) ^ 0xedb88320 }
        }
        return ~checksum
    }
    private static func rawStoredDeflate(_ data: Data) -> Data {
        var result = Data(), position = 0
        while position < data.count {
            let count = min(65_535, data.count - position)
            result.append(position + count == data.count ? 1 : 0)
            append16(UInt16(count), to: &result)
            append16(~UInt16(count), to: &result)
            result.append(data.subdata(in: position..<position + count))
            position += count
        }
        return result
    }

    private static let red = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAYAAAAECAYAAACtBE5DAAAAEklEQVR4nGP4z8DwHxtmoJ4EAFeLL9Fq2vKHAAAAAElFTkSuQmCC")!
    private static let blue = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAYAAAAECAYAAACtBE5DAAAAEUlEQVR4nGNgYPj/HzummgQAJ7sv0bbTc20AAAAASUVORK5CYII=")!
    private static let green = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAYAAAAECAYAAACtBE5DAAAAD0lEQVR4nGNg+I8DUk8CAD+jL9HG0dIZAAAAAElFTkSuQmCC")!
    private static let redDeflate = Data(base64Encoded: "6wzwc+flkuJiYGDg9fRwCQLSbEDMwgEi17L4OQMpIU8Xx5CKOck/zh/4IC+dtmAeC0N4t/7FrFuf2oGyDJ6ufi7rnBKaAA==")!
    private static let blueDeflate = Data(base64Encoded: "6wzwc+flkuJiYGDg9fRwCQLSbEDMwgEi17L4OQMpQU8Xx5CKOckJCT/+y1svm8XCoL5b/+K2y8W5QEkGT1c/l3VOCU0A")!
    private static let greenDeflate = Data(base64Encoded: "6wzwc+flkuJiYGDg9fRwCQLSbEDMwgEi17L4OQMpfk8Xx5CKOckJP/qZg/yZGOwX6188dvGSJFCKwdPVz2WdU0ITAA==")!

    private func report(_ label: String, _ fields: [String: Any]) {
        var fields = fields
        fields["fixtureOnly"] = true
        if let data = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]),
           let text = String(data: data, encoding: .utf8) {
            print("BROWSER_RUNTIME_REPORT \(label) \(text)")
        }
    }
}
