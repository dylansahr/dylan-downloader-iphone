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
            case .unsupportedTiming: return "This video's frame timing cannot be represented in GIF's hundredths of a second without dropping or extending frames. Save the original video for its exact timing."
            case .tooLarge: return "This animation exceeds the per-frame GIF conversion limit (4 megapixels and 4,096 pixels per side). Its original video remains available."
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
            guard bounds.width.isFinite, bounds.height.isFinite, bounds.width > 0, bounds.height > 0,
                  bounds.width <= 4096, bounds.height <= 4096 else { throw ConversionError.tooLarge }
            let width = Int(bounds.width.rounded()), height = Int(bounds.height.rounded())
            guard width > 0, height > 0, width <= 4096, height <= 4096,
                  Int64(width) * Int64(height) <= 4_000_000 else { throw ConversionError.tooLarge }
            let probe = try AVAssetReader(asset: asset)
            let compressed = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            compressed.alwaysCopiesSampleData = false
            probe.add(compressed)
            guard probe.startReading() else { throw ConversionError.decodeFailed }
            defer { if probe.status == .reading { probe.cancelReading() } }
            diagnostic(.step("Counting source video frames"))
            // Count compressed samples without keeping a timeline in memory.
            // Decoding below retains only the current and next picture.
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
            guard probe.status == .completed, expectedFrames > 1 else { throw ConversionError.decodeFailed }
            let gif = outputDirectory.appendingPathComponent(mp4.deletingPathExtension().lastPathComponent + ".gif")
            guard !FileManager.default.fileExists(atPath: gif.path) else { throw ConversionError.encodeFailed }
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
            ])
            output.alwaysCopiesSampleData = false
            reader.add(output)
            var succeeded = false
            defer {
                if reader.status == .reading { reader.cancelReading() }
                if !succeeded { try? FileManager.default.removeItem(at: gif) }
            }
            let writer = try GIFFrameWriter(url: gif, width: width, height: height)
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
            var progressGate = DownloadProgressGate()
            _ = progressGate.shouldReport(received: 0, expected: Int64(expectedFrames))
            progress(0, expectedFrames)
            func nextPicture() throws -> CMSampleBuffer? {
                while let sample = output.copyNextSampleBuffer() {
                    try Task.checkCancellation()
                    if CMSampleBufferGetNumSamples(sample) == 0 { continue }
                    guard CMSampleBufferGetNumSamples(sample) == 1,
                          CMSampleBufferGetImageBuffer(sample) != nil,
                          CMSampleBufferGetPresentationTimeStamp(sample).seconds.isFinite else {
                        throw ConversionError.decodeFailed
                    }
                    return sample
                }
                return nil
            }
            var current = try nextPicture()
            guard let first = current.map({ CMSampleBufferGetPresentationTimeStamp($0).seconds }) else { throw ConversionError.decodeFailed }
            while let sample = current {
                current = try autoreleasepool {
                    try Task.checkCancellation()
                    guard written < expectedFrames,
                          let buffer = CMSampleBufferGetImageBuffer(sample) else { throw ConversionError.decodeFailed }
                    let next = try nextPicture()
                    let start = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                    let sampleDuration = CMSampleBufferGetDuration(sample).seconds
                    let finalEnd = sampleDuration.isFinite && sampleDuration > 0 ? start + sampleDuration : first + duration.seconds
                    let end = next.map { CMSampleBufferGetPresentationTimeStamp($0).seconds } ?? finalEnd
                    let startTicks = ((start - first) * 100).rounded()
                    let endTicks = ((end - first) * 100).rounded()
                    // GIF stores a 16-bit delay per picture in hundredths.
                    // Refuse unrepresentable timing instead of dropping frames
                    // or silently slowing every fast frame to 20 milliseconds.
                    let ticks = endTicks - startTicks
                    guard start >= first, end > start, ticks.isFinite,
                          ticks >= 1, ticks <= 65_535 else { throw ConversionError.unsupportedTiming }
                    let image = try frameImage(buffer, transform: transform, bounds: bounds, colorSpace: colorSpace,
                                               bitmapInfo: info, orientationCanvas: orientationCanvas)
                    try writer.add(image, delayCentiseconds: Int(ticks))
                    written += 1
                    if !throttleProgress || progressGate.shouldReport(received: Int64(written), expected: Int64(expectedFrames)) {
                        progress(written, expectedFrames)
                    }
                    return next
                }
            }
            try Task.checkCancellation()
            guard reader.status == .completed, written == expectedFrames else { throw ConversionError.decodeFailed }
            diagnostic(.step("Finalizing and verifying the GIF"))
            try writer.finish()
            guard let inspect = CGImageSourceCreateWithURL(gif as CFURL,
                    [kCGImageSourceShouldCache: false] as CFDictionary),
                  CGImageSourceGetCount(inspect) == written else { throw ConversionError.encodeFailed }
            succeeded = true
            return Result(fileURL: gif, frames: written, width: width, height: height)
        }
        return try await withTaskCancellationHandler {
            try await conversion.value
        } onCancel: { conversion.cancel() }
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
