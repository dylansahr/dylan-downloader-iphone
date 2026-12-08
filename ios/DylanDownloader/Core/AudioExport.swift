import AVFoundation
import AudioToolbox
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import KimikoAudioCodecs
import UniformTypeIdentifiers

enum AudioExportFormat: String, CaseIterable, Sendable {
    case original = "Original"
    case mp3 = "MP3"
    case ogg = "Ogg Vorbis"
    case flac = "FLAC"
    case aac = "AAC (M4A)"
    case alac = "Apple Lossless (M4A)"
    case wav = "WAV"
    case aiff = "AIFF"

    var extensionName: String {
        switch self {
        case .original: return ""
        case .ogg: return "ogg"
        case .aac, .alac: return "m4a"
        default: return rawValue.lowercased()
        }
    }
}

enum AudioExport {
    static let maximumSourceBytes = Int64(1_073_741_824)
    private static let maximumArtworkBytes = 4_194_304

    enum Failure: LocalizedError {
        case invalidSource, tooLarge, unsupportedChannels, encodeFailed, invalidCover, coverVideoFailed
        var errorDescription: String? {
            switch self {
            case .invalidSource: return "Choose a complete audio file that this iPhone can read."
            case .tooLarge: return "Choose an audio file under 1 GB."
            case .unsupportedChannels: return "Choose a mono or stereo source for MP3 or Ogg."
            case .encodeFailed: return "Audio export failed. Try another format or save the original."
            case .invalidCover: return "Couldn’t read this SoundCloud cover image."
            case .coverVideoFailed: return "Couldn’t create a complete video with this audio and cover art."
            }
        }
    }

    struct Result: Sendable {
        let directory: URL
        let files: [URL]
        let includedCover: Bool
    }

    struct CoverVideoError: LocalizedError {
        let step: String
        let underlying: Error

        var errorDescription: String? {
            "\(step) failed. \(DownloadDiagnostics.errorCode(underlying))."
        }
    }

    private struct Artwork {
        let jpeg: Data
        let width: Int
        let height: Int

        // FLAC picture block format, also used as a Vorbis picture comment.
        var picture: Data {
            let mime = Data("image/jpeg".utf8)
            var block = Data()
            func append(_ value: Int) {
                var big = UInt32(value).bigEndian
                withUnsafeBytes(of: &big) { block.append(contentsOf: $0) }
            }
            append(3)
            append(mime.count)
            block.append(mime)
            append(0)
            append(width)
            append(height)
            append(24)
            append(0)
            append(jpeg.count)
            block.append(jpeg)
            return block
        }
    }

    static func isAudioFilename(_ filename: String) -> Bool {
        let ext = (filename as NSString).pathExtension.lowercased()
        return !ext.isEmpty && (UTType(filenameExtension: ext)?.conforms(to: .audio) == true ||
            ["ogg", "oga", "flac", "opus", "aif", "aiff", "m4a", "aac", "caf"].contains(ext))
    }

    static func checkSource(_ url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard url.isFileURL, values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size > 0, isAudioFilename(url.lastPathComponent) else { throw Failure.invalidSource }
        guard Int64(size) <= maximumSourceBytes else { throw Failure.tooLarge }
    }

    static func export(_ source: URL, format: AudioExportFormat, title: String?, artist: String?,
                       cover: URL?, includeArtwork: Bool, temporaryDirectory: URL = FileManager.default.temporaryDirectory)
        async throws -> Result {
        let work = Task.detached(priority: .userInitiated) {
            try checkSource(source)
            try Task.checkCancellation()
            let asset = AVURLAsset(url: source)
            guard let tracks = try? await asset.loadTracks(withMediaType: .audio), !tracks.isEmpty else {
                throw Failure.invalidSource
            }
            let tags = (try? await asset.load(.commonMetadata)) ?? []
            let embeddedTitle = await metadataString(.commonIdentifierTitle, in: tags)
            let embeddedArtist = await metadataString(.commonIdentifierArtist, in: tags)
            let name = clean(title ?? embeddedTitle ?? source.deletingPathExtension().lastPathComponent)
            let performer = clean(artist ?? embeddedArtist ?? "", fallback: "")
            var artwork: Artwork?
            if includeArtwork {
                if let cover, SoundCloudTrack.artworkURL(cover.absoluteString) == cover,
                   let image = try? await downloadCover(cover) {
                    artwork = prepareArtwork(image)
                }
                if artwork == nil, let tag = tags.first(where: { $0.identifier == .commonIdentifierArtwork }),
                   let data = try? await tag.load(.dataValue) {
                    artwork = prepareArtwork(data)
                }
            }
            try Task.checkCancellation()
            let directory = temporaryDirectory.appendingPathComponent("KimikoAudio-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            do {
                let ext = format == .original ? source.pathExtension.lowercased() : format.extensionName
                let output = directory.appendingPathComponent(name).appendingPathExtension(ext)
                switch format {
                case .original:
                    try FileManager.default.copyItem(at: source, to: output)
                case .mp3, .ogg:
                    try encodePortable(source, to: output, format: format, title: name, artist: performer, artwork: artwork)
                case .aac:
                    try await encodeAAC(asset, to: output, title: name, artist: performer, artwork: artwork)
                case .flac where artwork != nil:
                    let encoded = directory.appendingPathComponent("audio-" + UUID().uuidString + ".flac")
                    defer { try? FileManager.default.removeItem(at: encoded) }
                    try encodeNative(source, to: encoded, format: format)
                    if let artwork { try attachFLACPicture(artwork.picture, to: encoded, output: output) }
                default:
                    try encodeNative(source, to: output, format: format)
                }
                try Task.checkCancellation()
                try checkSource(output)
                var files = [output]
                if let artwork {
                    let image = directory.appendingPathComponent(name + " — Cover.jpg")
                    try artwork.jpeg.write(to: image, options: .atomic)
                    files.append(image)
                }
                return Result(directory: directory, files: files, includedCover: artwork != nil)
            } catch {
                try? FileManager.default.removeItem(at: directory)
                throw error
            }
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    private static func clean(_ value: String, fallback: String = "Audio track") -> String {
        let safe = DownloadPolicy.cleanTitle(value, fallback: fallback)
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
            .replacingOccurrences(of: ":", with: " -")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return safe.isEmpty ? fallback : String(safe.prefix(55))
    }

    static func exportCover(_ url: URL, title: String) async throws -> Result {
        let bytes = try await downloadCover(url)
        try Task.checkCancellation()
        guard let image = CGImageSourceCreateWithData(bytes as CFData, nil), CGImageSourceGetCount(image) > 0,
              let identifier = CGImageSourceGetType(image), let type = UTType(identifier as String),
              type.conforms(to: .image), let suffix = type.preferredFilenameExtension else { throw Failure.invalidCover }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KimikoCover-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        do {
            let file = directory.appendingPathComponent(clean(title) + " — Cover")
                .appendingPathExtension(type == .jpeg ? "jpg" : suffix)
            try bytes.write(to: file, options: .atomic)
            return Result(directory: directory, files: [file], includedCover: true)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    static func exportCoverVideo(_ source: URL, title: String, cover: URL, previewArtwork: Data? = nil,
                                 progress: @escaping @Sendable (String) -> Void = { _ in }) async throws -> Result {
        progress("Fetching cover art")
        let artwork: Data
        do { artwork = try await downloadCover(cover) }
        catch {
            try Task.checkCancellation()
            guard let previewArtwork else { throw CoverVideoError(step: "Fetching cover art", underlying: error) }
            artwork = previewArtwork
            progress("Using the loaded cover preview")
        }
        return try await renderCoverVideo(source, title: title, artwork: artwork, progress: progress)
    }

    static func renderCoverVideo(_ source: URL, title: String, artwork: Data,
                                 temporaryDirectory: URL = FileManager.default.temporaryDirectory,
                                 progress: @escaping @Sendable (String) -> Void = { _ in }) async throws -> Result {
        let work = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let directory = temporaryDirectory.appendingPathComponent("KimikoCoverVideo-" + UUID().uuidString, isDirectory: true)
            var step = "Preparing audio for MP4"
            progress(step)
            do {
                try checkSource(source)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
                let audioFile = directory.appendingPathComponent("audio.caf")
                let original = AVURLAsset(url: source, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
                let prepared: AVURLAsset
                let decodedDuration: CMTime?
                do {
                    decodedDuration = try prepareCoverAudio(source, to: audioFile)
                    prepared = AVURLAsset(url: audioFile, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
                } catch {
                    try Task.checkCancellation()
                    try? FileManager.default.removeItem(at: audioFile)
                    progress("Trying the system audio reader (\(DownloadDiagnostics.errorCode(error)))")
                    decodedDuration = nil
                    prepared = original
                }
                guard let audio = try await prepared.loadTracks(withMediaType: .audio).first else { throw Failure.invalidSource }
                var audioRange = try await audio.load(.timeRange)
                guard audioRange.isValid, audioRange.duration.isNumeric, audioRange.duration > .zero else {
                    throw Failure.invalidSource
                }
                if let decodedDuration {
                    guard abs(decodedDuration.seconds - audioRange.duration.seconds) <= 0.001 else {
                        throw Failure.invalidSource
                    }
                    audioRange = await coverAudioPresentationRange(of: original, decodedRange: audioRange,
                                                                   sampleRate: decodedDuration.timescale)
                }
                try Task.checkCancellation()
                let duration = audioRange.duration
                let still = directory.appendingPathComponent("cover.mov")
                let output = directory.appendingPathComponent(clean(title)).appendingPathExtension("mp4")
                step = "Encoding the cover image"
                progress(step)
                let videoDuration = CMTimeConvertScale(duration, timescale: 60_000, method: .roundAwayFromZero)
                try await writeCoverMovie(artwork, duration: videoDuration, to: still)

                step = "Joining the audio and cover image"
                progress(step)
                let movie = AVURLAsset(url: still, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
                let composition = AVMutableComposition()
                guard let video = try await movie.loadTracks(withMediaType: .video).first,
                      let videoTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
                      let audioTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                    throw Failure.coverVideoFailed
                }
                let videoRange = try await video.load(.timeRange)
                guard videoRange.isValid, videoRange.duration.isNumeric, videoRange.duration > .zero else { throw Failure.coverVideoFailed }
                let stillRange = CMTimeRange(start: videoRange.start, duration: CMTimeMinimum(videoRange.duration, duration))
                videoTrack.naturalTimeScale = videoDuration.timescale
                audioTrack.naturalTimeScale = audioRange.duration.timescale
                try videoTrack.insertTimeRange(stillRange, of: video, at: .zero)
                if stillRange.duration != duration {
                    videoTrack.scaleTimeRange(CMTimeRange(start: .zero, duration: stillRange.duration), toDuration: duration)
                }
                try audioTrack.insertTimeRange(CMTimeRange(start: audioRange.start, duration: duration), of: audio, at: .zero)
                guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality),
                      session.supportedFileTypes.contains(.mp4) else { throw Failure.coverVideoFailed }
                session.outputURL = output
                session.outputFileType = .mp4
                session.timeRange = CMTimeRange(start: .zero, duration: duration)
                try await finishExport(session, failure: .coverVideoFailed)

                step = "Checking audio, video, and duration in the MP4"
                progress(step)
                let finished = AVURLAsset(url: output, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
                let outputAudio = try await finished.loadTracks(withMediaType: .audio)
                let outputVideo = try await finished.loadTracks(withMediaType: .video)
                guard let image = outputVideo.first, let sound = outputAudio.first else { throw Failure.coverVideoFailed }
                let imageRange = try await image.load(.timeRange)
                let soundRange = try await sound.load(.timeRange)
                let tolerance = 0.04
                guard abs(imageRange.end.seconds - duration.seconds) <= tolerance,
                      abs(soundRange.end.seconds - duration.seconds) <= tolerance,
                      abs(soundRange.end.seconds - imageRange.end.seconds) <= tolerance else { throw Failure.coverVideoFailed }
                try FileManager.default.removeItem(at: still)
                if decodedDuration != nil { try FileManager.default.removeItem(at: audioFile) }
                return Result(directory: directory, files: [output], includedCover: true)
            } catch {
                try? FileManager.default.removeItem(at: directory)
                try Task.checkCancellation()
                throw CoverVideoError(step: step, underlying: error)
            }
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    private static func prepareCoverAudio(_ source: URL, to output: URL) throws -> CMTime {
        // Decode to a seekable PCM timeline so the final MP4 export handles
        // AAC encoder delay once, with the cover and audio on the same timeline.
        let input = try AVAudioFile(forReading: source, commonFormat: .pcmFormatFloat32, interleaved: true)
        let format = input.processingFormat
        guard (8_000...192_000).contains(format.sampleRate), format.channelCount > 0 else { throw Failure.invalidSource }
        let normalized = try AVAudioFile(forWriting: output, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount, AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false
        ], commonFormat: .pcmFormatFloat32, interleaved: true)
        var frames: AVAudioFramePosition = 0
        try readPCM(input) { buffer in
            try normalized.write(from: buffer)
            frames += AVAudioFramePosition(buffer.frameLength)
        }
        return CMTime(value: frames, timescale: CMTimeScale(format.sampleRate.rounded()))
    }

    private static func coverAudioPresentationRange(of original: AVURLAsset, decodedRange: CMTimeRange,
                                                    sampleRate: CMTimeScale) async -> CMTimeRange {
        // An ADTS reader can return PCM with the AAC priming samples still attached.
        // Match the original asset's playable range when it reports that exact delay.
        guard ["aac", "adts"].contains(original.url.pathExtension.lowercased()),
              let track = try? await original.loadTracks(withMediaType: .audio).first,
              let range = try? await track.load(.timeRange),
              range.isValid, range.duration.isNumeric, range.duration > .zero else { return decodedRange }
        let padding = CMTimeSubtract(decodedRange.duration, range.duration)
        let priming = CMTime(value: 2_112, timescale: sampleRate)
        guard abs(padding.seconds - priming.seconds) <= 1 / Double(sampleRate) else { return decodedRange }
        return CMTimeRange(start: CMTimeAdd(decodedRange.start, padding), duration: range.duration)
    }

    private static func writeCoverMovie(_ artwork: Data, duration: CMTime, to url: URL) async throws {
        let edge = 720
        let buffer = try coverPixelBuffer(artwork, edge: edge)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.movieTimeScale = duration.timescale
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: edge,
            AVVideoHeightKey: edge,
            AVVideoCompressionPropertiesKey: [AVVideoAllowFrameReorderingKey: false, AVVideoExpectedSourceFrameRateKey: 1]
        ])
        input.mediaTimeScale = duration.timescale
        guard writer.canAdd(input) else { throw Failure.coverVideoFailed }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? Failure.coverVideoFailed }
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)

        var description: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault,
            imageBuffer: buffer, formatDescriptionOut: &description) == noErr, let description else {
            throw Failure.coverVideoFailed
        }
        let step = CMTime(value: 1, timescale: 1)
        var start = CMTime.zero
        while start < duration {
            try Task.checkCancellation()
            while !input.isReadyForMoreMediaData, writer.status == .writing {
                try await Task.sleep(for: .milliseconds(10))
            }
            guard writer.status == .writing else { throw writer.error ?? Failure.coverVideoFailed }
            // Hold the same artwork throughout and give the last frame the remaining audio time.
            let end = CMTimeMinimum(CMTimeAdd(start, step), duration)
            var timing = CMSampleTimingInfo(duration: CMTimeSubtract(end, start),
                presentationTimeStamp: start, decodeTimeStamp: .invalid)
            var frame: CMSampleBuffer?
            guard CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer,
                formatDescription: description, sampleTiming: &timing, sampleBufferOut: &frame) == noErr,
                let frame, input.append(frame) else { throw writer.error ?? Failure.coverVideoFailed }
            start = end
        }
        writer.endSession(atSourceTime: duration)
        input.markAsFinished()
        await writer.finishWriting()
        try Task.checkCancellation()
        guard writer.status == .completed else { throw writer.error ?? Failure.coverVideoFailed }
    }

    private static func coverPixelBuffer(_ artwork: Data, edge: Int) throws -> CVPixelBuffer {
        guard artwork.count <= maximumArtworkBytes,
              let source = CGImageSourceCreateWithData(artwork as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: edge
              ] as CFDictionary) else { throw Failure.invalidCover }
        var pixelBuffer: CVPixelBuffer?
        let attributes: [String: Any] = [kCVPixelBufferCGImageCompatibilityKey as String: true,
                          kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
                          kCVPixelBufferIOSurfacePropertiesKey as String: [:]]
        guard CVPixelBufferCreate(kCFAllocatorDefault, edge, edge, kCVPixelFormatType_32BGRA,
                                  attributes as CFDictionary, &pixelBuffer) == kCVReturnSuccess,
              let pixelBuffer, CVPixelBufferLockBaseAddress(pixelBuffer, []) == kCVReturnSuccess else {
            throw Failure.coverVideoFailed
        }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer),
              let context = CGContext(data: base, width: edge, height: edge, bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer), space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue) else {
            throw Failure.coverVideoFailed
        }
        let canvas = CGRect(x: 0, y: 0, width: CGFloat(edge), height: CGFloat(edge))
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(canvas)
        let scale = CGFloat(edge) / CGFloat(max(image.width, image.height))
        let width = CGFloat(image.width) * scale
        let height = CGFloat(image.height) * scale
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: (canvas.width - width) / 2, y: (canvas.height - height) / 2,
                                      width: width, height: height))
        return pixelBuffer
    }

    private static func metadataString(_ key: AVMetadataIdentifier, in values: [AVMetadataItem]) async -> String? {
        guard let value = values.first(where: { $0.identifier == key }) else { return nil }
        return try? await value.load(.stringValue)
    }

    private static func downloadCover(_ url: URL) async throws -> Data {
        guard SoundCloudTrack.artworkURL(url.absoluteString) == url else { throw Failure.invalidCover }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForResource = 15
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let (file, response) = try await session.download(from: url)
        defer { try? FileManager.default.removeItem(at: file) }
        guard let res = response as? HTTPURLResponse, res.statusCode == 200,
              SoundCloudTrack.artworkURL(res.url?.absoluteString) != nil, res.mimeType?.hasPrefix("image/") == true,
              let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size > 0, size <= maximumArtworkBytes else { throw Failure.invalidCover }
        return try Data(contentsOf: file)
    }

    private static func prepareArtwork(_ data: Data) -> Artwork? {
        guard !data.isEmpty, data.count <= maximumArtworkBytes,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        for edge in [720, 520, 360, 240] {
            let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: edge] as CFDictionary
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
            let bytes = NSMutableData()
            guard let writer = CGImageDestinationCreateWithData(bytes as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(writer, image, [kCGImageDestinationLossyCompressionQuality: 0.84] as CFDictionary)
            if CGImageDestinationFinalize(writer), bytes.length <= 120_000 {
                return Artwork(jpeg: bytes as Data, width: image.width, height: image.height)
            }
        }
        return nil
    }

    private static func readPCM(_ input: AVAudioFile, consume: (AVAudioPCMBuffer) throws -> Void) throws {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 8192) else { throw Failure.encodeFailed }
        var wroteAudio = false
        while input.framePosition < input.length {
            try Task.checkCancellation()
            try input.read(into: buffer)
            if buffer.frameLength == 0 { break }
            try consume(buffer)
            wroteAudio = true
        }
        guard wroteAudio else { throw Failure.invalidSource }
    }

    private static func encodePortable(_ src: URL, to dest: URL, format: AudioExportFormat,
                                       title: String, artist: String, artwork: Artwork?) throws {
        let input = try AVAudioFile(forReading: src, commonFormat: .pcmFormatFloat32, interleaved: true)
        let pcm = input.processingFormat
        guard (1...2).contains(pcm.channelCount) else { throw Failure.unsupportedChannels }
        guard pcm.sampleRate.isFinite, (8000...192000).contains(pcm.sampleRate) else { throw Failure.invalidSource }
        let jpeg = artwork?.jpeg ?? Data()
        let vorbis = format == .ogg
        let picture = vorbis ? artwork?.picture.base64EncodedString() : nil
        let opened = jpeg.withUnsafeBytes { data in
            // The MP3 encoder's simple title and artist setters use Latin-1.
            let mp3Title = title.utf8.allSatisfy { $0 < 128 } ? title : ""
            let mp3Artist = artist.utf8.allSatisfy { $0 < 128 } ? artist : ""
            return kimiko_encoder_open(dest.path, vorbis ? 1 : 0, Int32(pcm.sampleRate), Int32(pcm.channelCount),
                vorbis ? title : mp3Title, vorbis ? artist : mp3Artist, data.bindMemory(to: UInt8.self).baseAddress,
                data.count, picture ?? "")
        }
        guard let encoder = opened else { throw Failure.encodeFailed }
        defer { kimiko_encoder_close(encoder) }
        try readPCM(input) { buffer in
            guard let samples = buffer.floatChannelData?[0],
                  kimiko_encoder_write(encoder, samples, Int32(buffer.frameLength)) == 0 else { throw Failure.encodeFailed }
        }
        guard kimiko_encoder_finish(encoder) == 0 else { throw Failure.encodeFailed }
    }

    private static func encodeNative(_ src: URL, to dest: URL, format: AudioExportFormat) throws {
        let input = try AVAudioFile(forReading: src, commonFormat: .pcmFormatFloat32, interleaved: true)
        let pcm = input.processingFormat
        let codec: AudioFormatID = format == .flac ? kAudioFormatFLAC : format == .alac ? kAudioFormatAppleLossless : kAudioFormatLinearPCM
        let bits = input.fileFormat.streamDescription.pointee.mBitsPerChannel == 16 ? 16 : 24
        var settings: [String: Any] = [AVFormatIDKey: codec, AVSampleRateKey: pcm.sampleRate, AVNumberOfChannelsKey: pcm.channelCount]
        if codec == kAudioFormatLinearPCM {
            settings[AVLinearPCMBitDepthKey] = bits
            settings[AVLinearPCMIsBigEndianKey] = format == .aiff
            settings[AVLinearPCMIsFloatKey] = false
            settings[AVLinearPCMIsNonInterleaved] = false
        } else { settings[AVEncoderBitDepthHintKey] = bits }
        let output = try AVAudioFile(forWriting: dest, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: true)
        try readPCM(input) { try output.write(from: $0) }
    }

    private static func encodeAAC(_ asset: AVAsset, to dest: URL, title: String, artist: String, artwork: Artwork?) async throws {
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else { throw Failure.encodeFailed }
        session.outputURL = dest
        session.outputFileType = .m4a
        let nameTag = AVMutableMetadataItem()
        nameTag.identifier = .commonIdentifierTitle; nameTag.value = title as NSString
        let artistTag = AVMutableMetadataItem()
        artistTag.identifier = .commonIdentifierArtist; artistTag.value = artist as NSString
        var metadata: [AVMetadataItem] = [nameTag, artistTag]
        if let artwork {
            let tag = AVMutableMetadataItem()
            tag.identifier = .commonIdentifierArtwork
            tag.value = artwork.jpeg as NSData
            tag.dataType = kCMMetadataBaseDataType_JPEG as String
            metadata.append(tag)
        }
        session.metadata = metadata
        try await finishExport(session, failure: .encodeFailed)
    }

    private static func finishExport(_ session: AVAssetExportSession, failure: Failure) async throws {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                session.exportAsynchronously { continuation.resume() }
            }
        } onCancel: { session.cancelExport() }
        try Task.checkCancellation()
        guard session.status == .completed else { throw session.error ?? failure }
    }

    private static func attachFLACPicture(_ picture: Data, to input: URL, output: URL) throws {
        let file = try FileHandle(forReadingFrom: input)
        defer { try? file.close() }
        guard var header = try file.read(upToCount: 8), header.count == 8,
              header.prefix(4).elementsEqual("fLaC".utf8), header[4] & 0x7f == 0, header[5] == 0, header[6] == 0, header[7] == 34,
              let streamInfo = try file.read(upToCount: 34), streamInfo.count == 34,
              FileManager.default.createFile(atPath: output.path, contents: nil) else { throw Failure.encodeFailed }
        let target = try FileHandle(forWritingTo: output)
        defer { try? target.close() }
        let last = header[4] & 0x80
        header[4] = 0
        try target.write(contentsOf: header)
        try target.write(contentsOf: streamInfo)
        let count = picture.count
        try target.write(contentsOf: Data([last | 6, UInt8((count >> 16) & 255), UInt8((count >> 8) & 255), UInt8(count & 255)]))
        try target.write(contentsOf: picture)
        while let data = try file.read(upToCount: 262_144), !data.isEmpty {
            try Task.checkCancellation()
            try target.write(contentsOf: data)
        }
        try target.close()
    }
}
