import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Convert a complete Ugoira frame archive using its supplied frame order and
/// millisecond delays. Neither the poster nor a guessed frame rate is used.
enum UgoiraGIFConverter {
    enum ConversionError: LocalizedError, Equatable {
        case invalidArchive, unsupportedArchive, frameMismatch, unsupportedTiming
        case tooLarge, decodeFailed, unsupportedTransparency, encodeFailed, insufficientSpace

        var errorDescription: String? {
            switch self {
            case .invalidArchive:
                return "The Pixiv animation archive is incomplete or damaged. Download it again."
            case .unsupportedArchive:
                return "This Pixiv frame archive uses an unsupported ZIP format. Only unencrypted, single-part stored or Deflate archives are supported."
            case .frameMismatch:
                return "The Pixiv animation's frame list does not match its archive. Open the artwork again to refresh its animation metadata."
            case .unsupportedTiming:
                return "This animation's frame timing cannot be represented in GIF's hundredths of a second without dropping or extending frames. No replacement timing was used."
            case .tooLarge:
                return "This Pixiv animation exceeds the conversion limit: 1,000 frames, a 128 MiB archive, 32 MiB per frame, 512 MiB expanded data, or 4 megapixels and 4,096 pixels per side."
            case .decodeFailed:
                return "A Pixiv animation frame could not be decoded as a complete PNG or JPEG at the animation's original dimensions."
            case .unsupportedTransparency:
                return "This animation has partially transparent pixels that GIF cannot preserve. No background color was added."
            case .encodeFailed:
                return "GIF encoding did not finish. The original Pixiv frame archive has not been changed."
            case .insufficientSpace:
                return "There is not enough free storage to finish this GIF. Free some space and try again."
            }
        }
    }

    struct Result: Sendable {
        let fileURL: URL
        let frames: Int
        let width: Int
        let height: Int
    }

    static func convert(input: URL, animation: PixivAnimation, into directory: URL? = nil,
                        diagnostic: @escaping @Sendable (DownloadDiagnostics.Update) -> Void = { _ in },
                        progress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }) async throws -> Result {
        try Task.checkCancellation()
        let delays = try validatedDelays(animation.frames)
        let outputDirectory = directory ?? FileManager.default.temporaryDirectory
        let conversion = Task.detached(priority: .userInitiated) { () throws -> Result in
            try Task.checkCancellation()
            do {
                diagnostic(.step("Checking the downloaded frame archive"))
                let archive = try UgoiraZIPArchive(url: input, expectedFileNames: animation.frames.map(\.file))
                let gif = outputDirectory.appendingPathComponent("ugoira-\(UUID().uuidString).gif")
                guard !FileManager.default.fileExists(atPath: gif.path) else { throw ConversionError.encodeFailed }
                var succeeded = false
                defer { if !succeeded { try? FileManager.default.removeItem(at: gif) } }
                var writer: GIFFrameWriter?
                var width = 0, height = 0
                let total = Int64(animation.frames.count)
                var gate = DownloadProgressGate()
                diagnostic(.step("Writing the archive frames to GIF"))
                diagnostic(.frames(0, animation.frames.count))
                _ = gate.shouldReport(received: 0, expected: total)
                progress(0, animation.frames.count)
                for (index, frame) in animation.frames.enumerated() {
                    try autoreleasepool {
                        try Task.checkCancellation()
                        let bytes = try archive.data(named: frame.file)
                        let image = try decodeFrame(bytes)
                        if let writer {
                            guard image.width == width, image.height == height else { throw ConversionError.decodeFailed }
                            try writer.add(image, delayCentiseconds: delays[index], restoreBackground: true)
                        } else {
                            width = image.width
                            height = image.height
                            let newWriter = try GIFFrameWriter(url: gif, width: width, height: height)
                            writer = newWriter
                            try newWriter.add(image, delayCentiseconds: delays[index], restoreBackground: true)
                        }
                        if gate.shouldReport(received: Int64(index + 1), expected: total) {
                            diagnostic(.frames(index + 1, animation.frames.count))
                        }
                        progress(index + 1, animation.frames.count)
                    }
                }
                try Task.checkCancellation()
                guard let writer, writer.frames == animation.frames.count else { throw ConversionError.encodeFailed }
                diagnostic(.step("Finalizing and verifying the GIF"))
                try writer.finish()
                guard let inspect = CGImageSourceCreateWithURL(gif as CFURL,
                        [kCGImageSourceShouldCache: false] as CFDictionary),
                      CGImageSourceGetType(inspect) as String? == UTType.gif.identifier,
                      CGImageSourceGetCount(inspect) == animation.frames.count else { throw ConversionError.encodeFailed }
                try Task.checkCancellation()
                succeeded = true
                return Result(fileURL: gif, frames: animation.frames.count, width: width, height: height)
            } catch let error as UgoiraZIPArchive.ArchiveError {
                switch error {
                case .malformedArchive, .corruptFrame: throw ConversionError.invalidArchive
                case .unsupportedArchive: throw ConversionError.unsupportedArchive
                case .frameMismatch: throw ConversionError.frameMismatch
                case .tooLarge: throw ConversionError.tooLarge
                }
            } catch let error as XGIFConverter.ConversionError {
                switch error {
                case .insufficientSpace: throw ConversionError.insufficientSpace
                case .unsupportedTiming: throw ConversionError.unsupportedTiming
                default: throw ConversionError.encodeFailed
                }
            }
        }
        let result = try await withTaskCancellationHandler {
            try await conversion.value
        } onCancel: { conversion.cancel() }
        // Cover cancellation racing a successfully finalized detached worker.
        if Task.isCancelled {
            try? FileManager.default.removeItem(at: result.fileURL)
            throw CancellationError()
        }
        return result
    }

    private static func validatedDelays(_ frames: [PixivFrame]) throws -> [Int] {
        guard frames.count <= UgoiraZIPArchive.maximumFrames else { throw ConversionError.tooLarge }
        guard frames.count >= 2, frames.allSatisfy({ UgoiraZIPArchive.isSafeFrameName($0.file) }),
              Set(frames.map { $0.file.lowercased() }).count == frames.count else { throw ConversionError.frameMismatch }
        var milliseconds: Int64 = 0, previousTicks: Int64 = 0
        return try frames.map { frame in
            guard (1...655_350).contains(frame.delay) else { throw ConversionError.unsupportedTiming }
            milliseconds += Int64(frame.delay)
            // Round cumulative endpoints, so 16/17/17 ms remains 50 ms rather
            // than becoming 60 ms. Every source picture still gets one frame.
            let ticks = (milliseconds + 5) / 10
            let delay = ticks - previousTicks
            guard (1...65_535).contains(delay) else { throw ConversionError.unsupportedTiming }
            previousTicks = ticks
            return Int(delay)
        }
    }

    private static func decodeFrame(_ bytes: Data) throws -> CGImage {
        try Task.checkCancellation()
        guard let source = CGImageSourceCreateWithData(bytes as CFData,
                [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(source) as String?,
              type == UTType.png.identifier || type == UTType.jpeg.identifier,
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let rawWidth = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let rawHeight = properties[kCGImagePropertyPixelHeight] as? NSNumber else { throw ConversionError.decodeFailed }
        let pixelWidth = rawWidth.doubleValue, pixelHeight = rawHeight.doubleValue
        guard pixelWidth.isFinite, pixelHeight.isFinite, pixelWidth > 0, pixelHeight > 0,
              pixelWidth.rounded() == pixelWidth, pixelHeight.rounded() == pixelHeight else {
            throw ConversionError.decodeFailed
        }
        guard pixelWidth <= 4_096, pixelHeight <= 4_096, pixelWidth * pixelHeight <= 4_000_000 else {
            throw ConversionError.tooLarge
        }
        let width = Int(pixelWidth), height = Int(pixelHeight)
        // A rotated EXIF image would need different displayed dimensions. Ugoira
        // frames normally have no orientation; never silently rotate/crop them.
        if let orientation = properties[kCGImagePropertyOrientation] as? NSNumber, orientation.intValue != 1 {
            throw ConversionError.decodeFailed
        }
        guard let decoded = CGImageSourceCreateImageAtIndex(source, 0,
                [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              decoded.width == width, decoded.height == height,
              CGImageSourceGetStatus(source) == .statusComplete,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: space,
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw ConversionError.decodeFailed
        }
        context.setBlendMode(.copy)
        context.interpolationQuality = .none
        context.draw(decoded, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.data else { throw ConversionError.decodeFailed }
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        for row in 0..<height {
            if row % 64 == 0 { try Task.checkCancellation() }
            for column in 0..<width {
                let alpha = pixels[row * context.bytesPerRow + column * 4 + 3]
                guard alpha == 0 || alpha == 255 else { throw ConversionError.unsupportedTransparency }
            }
        }
        guard let image = context.makeImage() else { throw ConversionError.decodeFailed }
        return image
    }
}
