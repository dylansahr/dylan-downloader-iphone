import AVFoundation
import CoreMedia
import CoreVideo
import CoreGraphics
import Foundation
import ImageIO

/// Optional conversion; original MP4 bytes and every source frame are kept.
/// GIF palettes and centisecond timing remain format limitations.
enum XGIFConverter {
    static let movieExtensions: Set<String> = ["mp4", "mov", "m4v"]
    private static let parallelPixelLimit = 1280 * 720

    enum ConversionError: LocalizedError {
        case notMovie, noVideo, insufficientSpace, unsupportedTiming, tooLarge, decodeFailed, encodeFailed
        var errorDescription: String? {
            switch self {
            case .notMovie: return "Choose an MP4, MOV or M4V video to convert."
            case .noVideo: return "The video does not contain readable picture frames."
            case .insufficientSpace: return "There is not enough free storage to finish this GIF. Its original video has not been changed."
            case .unsupportedTiming: return "This video's frame timing could not be represented in the GIF. The original file is available."
            case .tooLarge: return "The video's dimensions exceed what the GIF format can store."
            case .decodeFailed: return "The animation's frames could not be decoded. Its original MP4 has not been changed."
            case .encodeFailed: return "GIF encoding did not finish. Its original MP4 has not been changed."
            }
        }
    }
    struct Result: Sendable {
        let fileURL: URL
        let frames: Int
        let width: Int
        let height: Int
    }

    struct Decoration: @unchecked Sendable {
        let overlay: CGImage
        let mediaRect: CGRect
        let fileName: String
    }

    struct Movie: Sendable {
        let url: URL
        fileprivate let asset: AVURLAsset
        fileprivate let track: AVAssetTrack
        fileprivate let duration: CMTime
        fileprivate let displaySize: CGSize
        fileprivate let transform: CGAffineTransform
        fileprivate let bounds: CGRect
        let width: Int
        let height: Int

        var isSmall: Bool { width <= parallelPixelLimit / height }

        init(_ url: URL) async throws {
            try Task.checkCancellation()
            guard url.isFileURL, movieExtensions.contains(url.pathExtension.lowercased()) else { throw ConversionError.notMovie }
            let asset = AVURLAsset(url: url)
            let duration = try await asset.load(.duration)
            guard duration.isNumeric, duration.seconds.isFinite, duration.seconds > 0,
                  let track = try await asset.loadTracks(withMediaType: .video).first else { throw ConversionError.noVideo }
            let (size, transform) = try await track.load(.naturalSize, .preferredTransform)
            let bounds = CGRect(origin: .zero, size: size).applying(transform).standardized
            guard let width = Int(exactly: bounds.width.rounded()),
                  let height = Int(exactly: bounds.height.rounded()), width > 0, height > 0 else {
                throw ConversionError.noVideo
            }
            self.url = url
            self.asset = asset
            self.track = track
            self.duration = duration
            self.displaySize = size
            self.transform = transform
            self.bounds = bounds
            self.width = width
            self.height = height
        }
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
        let comparisonBuffer: CVPixelBuffer?

        func encode(reusing frame: GIFFrameWriter.EncodedFrame? = nil) async throws -> Picture {
            try Task.checkCancellation()
            return Picture(frame: try frame ?? GIFFrameWriter.compressImage(image), start: start, duration: duration)
        }

        func matches(_ other: CVPixelBuffer?) -> Bool {
            guard let first = comparisonBuffer, let second = other,
                  CVPixelBufferGetWidth(first) == CVPixelBufferGetWidth(second),
                  CVPixelBufferGetHeight(first) == CVPixelBufferGetHeight(second),
                  CVPixelBufferLockBaseAddress(first, .readOnly) == kCVReturnSuccess else { return false }
            defer { CVPixelBufferUnlockBaseAddress(first, .readOnly) }
            guard CVPixelBufferLockBaseAddress(second, .readOnly) == kCVReturnSuccess else { return false }
            defer { CVPixelBufferUnlockBaseAddress(second, .readOnly) }
            guard let a = CVPixelBufferGetBaseAddress(first), let b = CVPixelBufferGetBaseAddress(second) else { return false }
            let bytesPerRow = CVPixelBufferGetWidth(first) * 4
            let firstStride = CVPixelBufferGetBytesPerRow(first)
            let secondStride = CVPixelBufferGetBytesPerRow(second)
            guard firstStride >= bytesPerRow, secondStride >= bytesPerRow else { return false }
            for row in 0..<CVPixelBufferGetHeight(first) {
                if memcmp(a.advanced(by: row * firstStride), b.advanced(by: row * secondStride), bytesPerRow) != 0 {
                    return false
                }
            }
            return true
        }
    }

    static func convert(_ mp4: URL, into directory: URL? = nil, throttleProgress: Bool = false,
                        decoration: Decoration? = nil,
                        diagnostic: @escaping @Sendable (DownloadDiagnostics.Update) -> Void = { _ in },
                        progress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }) async throws -> Result {
        try Task.checkCancellation()
        diagnostic(.step("Reading video size and duration"))
        let movie = try await Movie(mp4)
        return try await convert(movie, into: directory, throttleProgress: throttleProgress, decoration: decoration,
                                 diagnostic: diagnostic, progress: progress)
    }

    static func convert(_ movie: Movie, into directory: URL? = nil, throttleProgress: Bool = false,
                        decoration: Decoration? = nil, filename: String? = nil,
                        diagnostic: @escaping @Sendable (DownloadDiagnostics.Update) -> Void = { _ in },
                        progress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }) async throws -> Result {
        let outputDirectory = directory ?? FileManager.default.temporaryDirectory
        let conversion = Task.detached(priority: .userInitiated) { () async throws -> Result in
            try Task.checkCancellation()
            let asset = movie.asset, track = movie.track, duration = movie.duration
            let transform = movie.transform
            let sourceWidth = movie.width, sourceHeight = movie.height
            let width = decoration?.overlay.width ?? sourceWidth
            let height = decoration?.overlay.height ?? sourceHeight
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
            let stem = decoration?.fileName ?? movie.url.deletingPathExtension().lastPathComponent
            let gif = outputDirectory.appendingPathComponent(filename ?? stem + ".gif")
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
            func makeCanvas(width: Int, height: Int) throws -> CGContext {
                guard let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: colorSpace, bitmapInfo: info) else {
                    throw ConversionError.decodeFailed
                }
                return canvas
            }
            var displayCanvas: CGContext?
            let cardCanvas = try decoration.map { _ in try makeCanvas(width: width, height: height) }
            let displayBounds = CGRect(x: 0, y: 0, width: sourceWidth, height: sourceHeight)
            // Keep the same memory limit for concurrent palette encoding.
            let canReuseFrames = transform.isIdentity && movie.isSmall && width <= parallelPixelLimit / height
            let parallelEncoding = canReuseFrames && ProcessInfo.processInfo.activeProcessorCount > 1
            guard reader.startReading() else { throw ConversionError.decodeFailed }
            diagnostic(.step("Decoding and writing \(expectedFrames) GIF frames at \(width) × \(height)"))
            var written = 0
            var loggedDisplayAdjustment = false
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
                        var image = try frameImage(buffer, colorSpace: colorSpace, bitmapInfo: info)
                        let pixelWidth = image.width, pixelHeight = image.height
                        let pixels = CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight)
                        let cleanRect = CVImageBufferGetCleanRect(buffer)
                        let aperture = !cleanRect.isEmpty && pixels.contains(cleanRect) ? cleanRect : pixels
                        let fitsDisplay = aperture == pixels && pixels.size == movie.displaySize
                        if !fitsDisplay, !loggedDisplayAdjustment {
                            loggedDisplayAdjustment = true
                            diagnostic(.step("Adjusting decoded \(pixelWidth) × \(pixelHeight) pixels to \(sourceWidth) × \(sourceHeight) display"))
                        }
                        if let decoration, let cardCanvas {
                            image = try drawCardFrame(image, aperture: aperture, movie: movie,
                                                      decoration: decoration, canvas: cardCanvas)
                        } else if !transform.isIdentity || !fitsDisplay {
                            // AVAssetReader can return the coded pixel dimensions
                            // while the track describes a different display size.
                            let canvas = try displayCanvas ?? makeCanvas(width: sourceWidth, height: sourceHeight)
                            displayCanvas = canvas
                            canvas.clear(displayBounds)
                            drawVideo(image, aperture: aperture, movie: movie, in: displayBounds, on: canvas)
                            guard let frame = canvas.makeImage() else { throw ConversionError.decodeFailed }
                            image = frame
                        }
                        guard image.width == width, image.height == height else { throw ConversionError.decodeFailed }
                        let comparePixels = canReuseFrames && aperture == pixels && pixelWidth <= parallelPixelLimit / pixelHeight
                        return DecodedPicture(image: image, start: start, duration: CMSampleBufferGetDuration(sample).seconds,
                                              comparisonBuffer: comparePixels ? buffer : nil)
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
            var reusedFrames = 0
            var previousPixels: CVPixelBuffer?
            while let picture = try nextPicture() {
                let previousEncoding = picture.matches(previousPixels) ? pending?.frame : nil
                if previousEncoding != nil { reusedFrames += 1 }
                // Release the previous decoder buffer before reading ahead.
                previousPixels = nil
                if parallelEncoding, picture.comparisonBuffer != nil, let next = try nextPicture() {
                    if picture.matches(next.comparisonBuffer) {
                        let encoded = try await picture.encode(reusing: previousEncoding)
                        try append(encoded)
                        try append(Picture(frame: encoded.frame, start: next.start, duration: next.duration))
                        reusedFrames += 1
                    } else {
                        async let encoded = picture.encode(reusing: previousEncoding)
                        async let encodedNext = next.encode()
                        try await append(encoded)
                        try await append(encodedNext)
                    }
                    previousPixels = next.comparisonBuffer
                } else {
                    try await append(picture.encode(reusing: previousEncoding))
                    previousPixels = picture.comparisonBuffer
                }
            }
            try Task.checkCancellation()
            guard reader.status == .completed, let first, let last = pending,
                  written + 1 == expectedFrames else {
                let count = written + (pending == nil ? 0 : 1)
                let cause = reader.error.map { " · " + DownloadDiagnostics.errorCode($0) } ?? ""
                diagnostic(.step("Video reader returned \(count) of \(expectedFrames) frames" + cause))
                throw ConversionError.decodeFailed
            }
            let end = last.duration.isFinite && last.duration > 0 ? last.start + last.duration : first + duration.seconds
            try write(last, endingAt: end, first: first)
            pending = nil
            if reusedFrames > 0 { diagnostic(.step("Reused palette encoding for \(reusedFrames) identical GIF frames")) }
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

    private static func drawCardFrame(_ image: CGImage, aperture: CGRect, movie: Movie,
                                      decoration: Decoration, canvas: CGContext) throws -> CGImage {
        let bounds = CGRect(x: 0, y: 0, width: canvas.width, height: canvas.height)
        let media = decoration.mediaRect
        let target = CGRect(x: media.minX, y: bounds.height - media.maxY, width: media.width, height: media.height)
        canvas.setBlendMode(.copy)
        canvas.draw(decoration.overlay, in: bounds)
        canvas.setBlendMode(.destinationOver)
        drawVideo(image, aperture: aperture, movie: movie, in: target, on: canvas)
        canvas.setFillColor(CGColor(gray: 0, alpha: 1))
        canvas.fill(bounds)
        guard let frame = canvas.makeImage() else { throw ConversionError.decodeFailed }
        return frame
    }

    private static func drawVideo(_ image: CGImage, aperture: CGRect, movie: Movie,
                                  in target: CGRect, on canvas: CGContext) {
        canvas.saveGState()
        defer { canvas.restoreGState() }
        canvas.interpolationQuality = .medium
        let bounds = movie.bounds
        canvas.translateBy(x: target.minX, y: target.minY)
        canvas.scaleBy(x: target.width / bounds.width, y: target.height / bounds.height)
        canvas.translateBy(x: -bounds.minX, y: -bounds.minY)
        canvas.concatenate(movie.transform)

        canvas.clip(to: CGRect(origin: .zero, size: movie.displaySize))
        let scaleX = movie.displaySize.width / aperture.width
        let scaleY = movie.displaySize.height / aperture.height
        canvas.draw(image, in: CGRect(x: -aperture.minX * scaleX, y: -aperture.minY * scaleY,
                                      width: CGFloat(image.width) * scaleX, height: CGFloat(image.height) * scaleY))
    }

    private static func frameImage(_ buffer: CVPixelBuffer, colorSpace: CGColorSpace,
                                   bitmapInfo: UInt32) throws -> CGImage {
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
        return image
    }
}
