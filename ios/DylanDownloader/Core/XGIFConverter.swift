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
        case notMovie, noVideo, tooLong, tooManyFrames, tooLarge, decodeFailed, encodeFailed
        var errorDescription: String? {
            switch self {
            case .notMovie: return "Download an MP4, MOV or M4V video before converting it to GIF."
            case .noVideo: return "The video does not contain readable picture frames."
            case .tooLong: return "This animation exceeds the 30-second GIF conversion limit. Its original MP4 remains available."
            case .tooManyFrames: return "This animation exceeds the 1,500-frame GIF conversion limit. Its original MP4 remains available."
            case .tooLarge: return "This animation exceeds the GIF conversion size limit. Its original MP4 remains available."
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

    static func convert(_ mp4: URL, into directory: URL? = nil,
                        progress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }) async throws -> Result {
        try Task.checkCancellation()
        guard mp4.isFileURL, ["mp4", "mov", "m4v"].contains(mp4.pathExtension.lowercased()) else { throw ConversionError.notMovie }
        let outputDirectory = directory ?? FileManager.default.temporaryDirectory
        let conversion = Task.detached(priority: .userInitiated) { () async throws -> Result in
            try Task.checkCancellation()
            let asset = AVURLAsset(url: mp4)
            let duration = try await asset.load(.duration)
            guard duration.isNumeric, duration.seconds > 0 else { throw ConversionError.noVideo }
            guard duration.seconds <= 30 else { throw ConversionError.tooLong }
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw ConversionError.noVideo }
            let size = try await track.load(.naturalSize)
            let transform = try await track.load(.preferredTransform)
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
            var timestamps: [Double] = []
            while try autoreleasepool(invoking: { () throws -> Bool in
                try Task.checkCancellation()
                guard let sample = compressed.copyNextSampleBuffer() else { return false }
                if CMSampleBufferGetNumSamples(sample) == 0 { return true }
                guard CMSampleBufferGetNumSamples(sample) == 1 else { throw ConversionError.decodeFailed }
                let stamp = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                guard stamp.isFinite else { throw ConversionError.decodeFailed }
                timestamps.append(stamp)
                guard timestamps.count <= 1500 else { throw ConversionError.tooManyFrames }
                return true
            }) {}
            guard probe.status == .completed, timestamps.count > 1 else { throw ConversionError.decodeFailed }
            timestamps.sort()
            let first = timestamps[0]
            let fullDuration = max(duration.seconds, timestamps.last! - first)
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
            guard reader.startReading() else { throw ConversionError.decodeFailed }
            var written = 0
            progress(0, timestamps.count)
            while try autoreleasepool(invoking: { () throws -> Bool in
                try Task.checkCancellation()
                guard let sample = output.copyNextSampleBuffer() else { return false }
                if CMSampleBufferGetNumSamples(sample) == 0 { return true }
                guard written < timestamps.count, CMSampleBufferGetNumSamples(sample) == 1,
                      let buffer = CMSampleBufferGetImageBuffer(sample) else { throw ConversionError.decodeFailed }
                let image = try frameImage(buffer, transform: transform, bounds: bounds)
                let end = written + 1 < timestamps.count ? timestamps[written + 1] : first + fullDuration
                let startCS = Int(((timestamps[written] - first) * 100).rounded())
                let endCS = Int(((end - first) * 100).rounded())
                try writer.add(image, delayCentiseconds: max(2, endCS - startCS))
                written += 1
                progress(written, timestamps.count)
                return true
            }) {}
            try Task.checkCancellation()
            guard reader.status == .completed, written == timestamps.count else { throw ConversionError.decodeFailed }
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

    private static func frameImage(_ buffer: CVPixelBuffer, transform: CGAffineTransform, bounds: CGRect) throws -> CGImage {
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { throw ConversionError.decodeFailed }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info), let image = context.makeImage() else {
            throw ConversionError.decodeFailed
        }
        if transform.isIdentity { return image }
        guard let oriented = CGContext(data: nil, width: Int(bounds.width.rounded()), height: Int(bounds.height.rounded()),
                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info) else {
            throw ConversionError.decodeFailed
        }
        oriented.translateBy(x: -bounds.minX, y: -bounds.minY)
        oriented.concatenate(transform)
        oriented.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
        guard let result = oriented.makeImage() else { throw ConversionError.decodeFailed }
        return result
    }
}
