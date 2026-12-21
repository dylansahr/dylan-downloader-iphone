import AVFoundation
import CoreMedia
import CoreVideo
import CoreGraphics
import Foundation
import ImageIO

/// Optional conversion; original MP4 bytes and every source frame are kept.
/// GIF palettes and centisecond timing remain format limitations.
enum XGIFConverter {
    enum ConversionError: LocalizedError {
        case notMovie, noVideo, insufficientSpace, unsupportedTiming, tooLarge, decodeFailed, encodeFailed
        var errorDescription: String? {
            switch self {
            case .notMovie: return "Download an MP4, MOV or M4V video before converting it to GIF."
            case .noVideo: return "The video does not contain readable picture frames."
            case .insufficientSpace: return "There is not enough free storage to finish this GIF. Its original video has not been changed."
            case .unsupportedTiming: return "This video's frame timing could not be represented in the GIF. The original file is available."
            case .tooLarge: return "The video's dimensions exceed what the GIF format can store."
            case .decodeFailed: return "The animation's frames could not be decoded. Its original MP4 has not been changed."
            case .encodeFailed: return "GIF encoding did not finish. Its original MP4 has not been changed."
            }
        }
    }
    struct Result {
        let fileURL: URL
        let frames: Int
        let width: Int
        let height: Int
    }
    private struct Picture: Sendable {
        let frame: GIFFrameWriter.EncodedFrame
        let start: Double
        let duration: Double
    }

    private struct DecodedPicture: @unchecked Sendable {
        let image: CGImage
        let start: Double
        let duration: Double

        func encode() async throws -> Picture {
            try Task.checkCancellation()
            return Picture(frame: try GIFFrameWriter.compressImage(image), start: start, duration: duration)
        }
    }

    static func convert(_ mp4: URL, into directory: URL? = nil, throttleProgress: Bool = false,
                        diagnostic: @escaping @Sendable (DownloadDiagnostics.Update) -> Void = { _ in },
                        progress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }) async throws -> Result {
        try Task.checkCancellation()
        guard mp4.isFileURL, ["mp4", "mov", "m4v"].contains(mp4.pathExtension.lowercased()) else { throw ConversionError.notMovie }
        let outputDirectory = directory ?? FileManager.default.temporaryDirectory
        let conversion = Task.detached(priority: .userInitiated) { () async throws -> Result in
            try Task.checkCancellation()
            diagnostic(.step("Reading video size and duration"))
            let asset = AVURLAsset(url: mp4)
            let duration = try await asset.load(.duration)
            guard duration.isNumeric, duration.seconds.isFinite, duration.seconds > 0 else { throw ConversionError.noVideo }
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw ConversionError.noVideo }
            let (size, transform) = try await track.load(.naturalSize, .preferredTransform)
            let bounds = CGRect(origin: .zero, size: size).applying(transform).standardized
            guard let width = Int(exactly: bounds.width.rounded()),
                  let height = Int(exactly: bounds.height.rounded()), width > 0, height > 0 else {
                throw ConversionError.noVideo
            }
            guard width <= GIFFrameWriter.maximumDimension, height <= GIFFrameWriter.maximumDimension else {
                throw ConversionError.tooLarge
            }
            let probe = try AVAssetReader(asset: asset)
            let compressed = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            compressed.alwaysCopiesSampleData = false
            probe.add(compressed)
            guard probe.startReading() else { throw ConversionError.decodeFailed }
            defer { if probe.status == .reading { probe.cancelReading() } }
            diagnostic(.step("Counting source video frames"))
            // Count compressed samples without keeping a timeline in memory.
            var expectedFrames = 0
            while try autoreleasepool(invoking: { () throws -> Bool in
                try Task.checkCancellation()
                guard let sample = compressed.copyNextSampleBuffer() else { return false }
                if CMSampleBufferGetNumSamples(sample) == 0 { return true }
                guard CMSampleBufferGetNumSamples(sample) == 1 else { throw ConversionError.decodeFailed }
                let stamp = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                guard stamp.isFinite else { throw ConversionError.decodeFailed }
                expectedFrames += 1
                return true
            }) {}
            guard probe.status == .completed, expectedFrames > 0 else { throw ConversionError.decodeFailed }
            let gif = outputDirectory.appendingPathComponent(mp4.deletingPathExtension().lastPathComponent + ".gif")
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
            ])
            output.alwaysCopiesSampleData = false
            reader.add(output)
            let writer = try GIFFrameWriter(url: gif, width: width, height: height)
            var succeeded = false
            defer {
                if reader.status == .reading { reader.cancelReading() }
                if !succeeded { try? FileManager.default.removeItem(at: gif) }
            }
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
            let orientationCanvas: CGContext?
            if transform.isIdentity { orientationCanvas = nil }
            else {
                guard let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: colorSpace, bitmapInfo: info) else {
                    throw ConversionError.decodeFailed
                }
                orientationCanvas = canvas
            }
            guard reader.startReading() else { throw ConversionError.decodeFailed }
            diagnostic(.step("Decoding and writing \(expectedFrames) GIF frames at \(width) × \(height)"))
            var written = 0
            var ticksWritten = 0.0
            var progressGate = DownloadProgressGate()
            _ = progressGate.shouldReport(received: 0, expected: Int64(expectedFrames))
            progress(0, expectedFrames)
            func write(_ picture: Picture, endingAt end: Double, first: Double) throws {
                let endTicks = ((end - first) * 100).rounded()
                // Use cumulative rounding and give every picture a visible delay.
                guard end >= picture.start, endTicks.isFinite,
                      let delay = Int(exactly: max(1, endTicks - ticksWritten)) else {
                    throw ConversionError.unsupportedTiming
                }
                try writer.addVideoFrame(picture.frame, delayCentiseconds: delay)
                ticksWritten += Double(delay)
                written += 1
                if !throttleProgress || progressGate.shouldReport(received: Int64(written), expected: Int64(expectedFrames)) {
                    progress(written, expectedFrames)
                }
            }
            func nextPicture() throws -> DecodedPicture? {
                try autoreleasepool {
                    while true {
                        try Task.checkCancellation()
                        guard let sample = output.copyNextSampleBuffer() else { return nil }
                        if CMSampleBufferGetNumSamples(sample) == 0 { continue }
                        let start = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                        guard CMSampleBufferGetNumSamples(sample) == 1, start.isFinite,
                              let buffer = CMSampleBufferGetImageBuffer(sample) else { throw ConversionError.decodeFailed }
                        let image = try frameImage(buffer, transform: transform, bounds: bounds, colorSpace: colorSpace,
                                                   bitmapInfo: info, orientationCanvas: orientationCanvas)
                        guard image.width == width, image.height == height else { throw ConversionError.decodeFailed }
                        return DecodedPicture(image: image, start: start, duration: CMSampleBufferGetDuration(sample).seconds)
                    }
                }
            }
            var first: Double?
            var pending: Picture?
            func append(_ picture: Picture) throws {
                let firstTimestamp = first ?? picture.start
                first = firstTimestamp
                if let previous = pending {
                    try write(previous, endingAt: picture.start, first: firstTimestamp)
                }
                guard written < expectedFrames, picture.start >= firstTimestamp else { throw ConversionError.decodeFailed }
                pending = picture
            }
            // Parallel palette encoding for modest unrotated pictures. Larger
            // pictures release each decoder buffer before reading the next.
            let parallelEncoding = transform.isIdentity && width * height <= 1280 * 720
                && ProcessInfo.processInfo.activeProcessorCount > 1
            while let picture = try nextPicture() {
                if parallelEncoding, let next = try nextPicture() {
                    async let encoded = picture.encode()
                    async let encodedNext = next.encode()
                    try await append(encoded)
                    try await append(encodedNext)
                } else {
                    try await append(picture.encode())
                }
            }
            try Task.checkCancellation()
            guard reader.status == .completed, let first, let last = pending,
                  written + 1 == expectedFrames else { throw ConversionError.decodeFailed }
            let end = last.duration.isFinite && last.duration > 0 ? last.start + last.duration : first + duration.seconds
            try write(last, endingAt: end, first: first)
            pending = nil
            diagnostic(.step("Finalizing and verifying the GIF"))
            try writer.finish()
            guard let inspect = CGImageSourceCreateWithURL(gif as CFURL,
                    [kCGImageSourceShouldCache: false] as CFDictionary),
                  CGImageSourceGetCount(inspect) == writer.frames,
                  autoreleasepool(invoking: {
                      CGImageSourceCreateImageAtIndex(inspect, 0, [kCGImageSourceShouldCache: false] as CFDictionary) != nil
                  }) else { throw ConversionError.encodeFailed }
            try Task.checkCancellation()
            succeeded = true
            return Result(fileURL: gif, frames: writer.frames, width: width, height: height)
        }
        let result = try await withTaskCancellationHandler {
            try await conversion.value
        } onCancel: { conversion.cancel() }
        if Task.isCancelled {
            try? FileManager.default.removeItem(at: result.fileURL)
            throw CancellationError()
        }
        return result
    }

    private static func frameImage(_ buffer: CVPixelBuffer, transform: CGAffineTransform,
                                   bounds: CGRect, colorSpace: CGColorSpace, bitmapInfo: UInt32,
                                   orientationCanvas: CGContext?) throws -> CGImage {
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { throw ConversionError.decodeFailed }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        let (size, overflow) = rowBytes.multipliedReportingOverflow(by: height)
        guard !overflow, size > 0, rowBytes >= 4 * width,
              let base = CVPixelBufferGetBaseAddress(buffer) else {
            CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
            throw ConversionError.decodeFailed
        }
        // Borrow the decoder's BGRA frame. CoreGraphics retains and unlocks
        // it with the data provider, so no full-frame CGContext snapshot is
        // needed before the local palette encoder consumes the pixels.
        let owner = Unmanaged.passRetained(buffer)
        guard let provider = CGDataProvider(dataInfo: owner.toOpaque(), data: base, size: size,
                                            releaseData: { pointer, _, _ in
            guard let pointer else { return }
            let frame = Unmanaged<CVPixelBuffer>.fromOpaque(pointer).takeRetainedValue()
            CVPixelBufferUnlockBaseAddress(frame, .readOnly)
        }) else {
            owner.release()
            CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
            throw ConversionError.decodeFailed
        }
        guard let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                 bytesPerRow: rowBytes, space: colorSpace, bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
                                 provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            throw ConversionError.decodeFailed
        }
        guard let oriented = orientationCanvas else { return image }
        oriented.clear(CGRect(x: 0, y: 0, width: CGFloat(oriented.width), height: CGFloat(oriented.height)))
        oriented.saveGState()
        defer { oriented.restoreGState() }
        oriented.translateBy(x: -bounds.minX, y: -bounds.minY)
        oriented.concatenate(transform)
        oriented.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
        guard let result = oriented.makeImage() else { throw ConversionError.decodeFailed }
        return result
    }
}
