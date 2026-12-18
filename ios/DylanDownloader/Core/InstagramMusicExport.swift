import AVFoundation
import CoreGraphics
import CoreVideo
import ImageIO

/// Pairs an uncropped still with the portion of the soundtrack used by its post.
enum InstagramMusicExport {
    enum Failure: LocalizedError {
        case unavailable, invalidPhoto, invalidAudio, encode

        var errorDescription: String? {
            switch self {
            case .unavailable: return "Instagram didn’t expose this photo’s music. Open the post in Safari, let the music play, then share the page again."
            case .invalidPhoto: return "Kimiko couldn’t read the Instagram photo for this video."
            case .invalidAudio: return "Kimiko couldn’t read the music clip for this Instagram post. Open the post again to refresh its audio."
            case .encode: return "Kimiko couldn’t finish creating the video with music."
            }
        }
    }

    static func render(photo: URL, audio: URL, music: InstagramPostMusic, stillMovie: URL, output: URL) async throws {
        try Task.checkCancellation()
        let source = AVURLAsset(url: audio, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let audioTracks = try await source.loadTracks(withMediaType: .audio)
        let protected = try await source.load(.hasProtectedContent)
        guard audioTracks.count == 1, let sound = audioTracks.first,
              try await source.loadTracks(withMediaType: .video).isEmpty,
              !protected else { throw Failure.invalidAudio }
        let audioRange = try await sound.load(.timeRange)
        let start = CMTimeAdd(audioRange.start, CMTime(value: Int64(music.startMilliseconds), timescale: 1_000))
        let requestedDuration = CMTime(value: Int64(music.durationMilliseconds ?? 30_000), timescale: 1_000)
        let duration = CMTimeMinimum(requestedDuration, CMTimeSubtract(CMTimeRangeGetEnd(audioRange), start))
        guard duration.isNumeric, duration.seconds > 0 else { throw Failure.invalidAudio }
        try await writeStill(photo, to: stillMovie, duration: duration)

        let still = AVURLAsset(url: stillMovie, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let composition = AVMutableComposition()
        guard let picture = try await still.loadTracks(withMediaType: .video).first,
              let pictureTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let soundTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw Failure.encode
        }
        try pictureTrack.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: picture, at: .zero)
        try soundTrack.insertTimeRange(CMTimeRange(start: start, duration: duration), of: sound, at: .zero)
        try await HLSVideoDownload.exportMP4(composition, to: output)
        try Task.checkCancellation()
        let movie = AVURLAsset(url: output, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let videoTracks = try await movie.loadTracks(withMediaType: .video)
        let musicTracks = try await movie.loadTracks(withMediaType: .audio)
        let resultDuration = try await movie.load(.duration).seconds
        guard videoTracks.count == 1, musicTracks.count == 1, abs(resultDuration - duration.seconds) <= 0.1 else {
            throw Failure.encode
        }
    }

    private static func writeStill(_ photo: URL, to output: URL, duration: CMTime) async throws {
        guard let source = CGImageSourceCreateWithURL(photo as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) == 1,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 1_920
              ] as CFDictionary) else { throw Failure.invalidPhoto }
        let width = image.width + image.width % 2
        let height = image.height + image.height % 2
        let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAllowFrameReorderingKey: false]
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height
        ])
        guard writer.canAdd(input) else { throw Failure.encode }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? Failure.encode }
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)
        let buffer = try pixelBuffer(image, width: width, height: height)
        let rate: Int32 = 2
        // Render slightly past the audio boundary. The composition trims both
        // tracks to the same exact time range, including a fractional frame.
        let frames = Int64(ceil(duration.seconds * Double(rate))) + 1
        let clock = ContinuousClock()
        for frame in 0..<frames {
            try Task.checkCancellation()
            let deadline = clock.now.advanced(by: .seconds(10))
            while !input.isReadyForMoreMediaData, writer.status == .writing, clock.now < deadline {
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            guard input.isReadyForMoreMediaData,
                  adaptor.append(buffer, withPresentationTime: CMTime(value: frame, timescale: rate)) else {
                throw writer.error ?? Failure.encode
            }
        }
        writer.endSession(atSourceTime: CMTime(value: frames, timescale: rate))
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? Failure.encode }
    }

    private static func pixelBuffer(_ image: CGImage, width: Int, height: Int) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferCGImageCompatibilityKey: true, kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attributes, &buffer) == kCVReturnSuccess,
              let buffer, CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { throw Failure.encode }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: base, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: colorSpace,
                                      bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue) else {
            throw Failure.encode
        }
        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return buffer
    }
}
