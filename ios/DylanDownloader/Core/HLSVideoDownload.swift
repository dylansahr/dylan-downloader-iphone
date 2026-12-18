import Foundation
import AVFoundation
import CryptoKit

enum HLSVideoDownloadError: LocalizedError {
    case unsupportedContainer, invalidResponse, invalidFragment, incompleteMedia
    case missingAudio, audioNotExposed, exportUnavailable, exportFailed, tooLarge, insufficientSpace
    case redirectRejected, cancelled
    case incompleteMediaAtStage(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedContainer:
            return "This stream uses a format this update cannot assemble. Supported streams must provide complete, unencrypted fragmented-MP4 video. No partial video was saved."
        case .invalidResponse:
            return "A video-stream request did not return the complete requested data. Open the post again and retry."
        case .invalidFragment:
            return "A stream piece was not a valid fragmented-MP4 file. No partial video was saved."
        case .incompleteMedia:
            return "The assembled video did not contain the complete expected media. No partial video was saved."
        case .incompleteMediaAtStage(let stage):
            return "The complete video could not be verified (\(stage)). No partial video was saved."
        case .missingAudio:
            return "The stream advertised an audio track, but that track could not be included. No silent substitute was saved."
        case .audioNotExposed:
            return "Only a video-only stream was exposed. Share the post’s full player again so its audio can be included. No silent substitute was saved."
        case .exportUnavailable:
            return "iOS cannot save this stream as an MP4 without changing its quality. No converted substitute was saved."
        case .exportFailed:
            return "iOS could not finish assembling the video. No partial video was saved."
        case .tooLarge:
            return "This stream exceeds the current 1 GB assembly limit. No partial video was saved."
        case .insufficientSpace:
            return "There is not enough free iPhone storage to assemble this video at its original quality."
        case .redirectRejected:
            return "The stream redirected outside its supported video host. No file was saved."
        case .cancelled:
            return "The video download was cancelled."
        }
    }
}

/// Downloads trusted streams or complete media tracks and verifies the
/// resulting MP4. Requests are cookie-free and credential-free.
enum HLSVideoDownload {
    private static let maximumTotalBytes: Int64 = 1_073_741_824
    private static let maximumFragmentBytes: Int64 = 268_435_456
    private static let maximumManifestBytes: Int64 = 1_048_576

    static func download(candidate: MediaCandidate, directory: URL,
                         progress: @escaping @Sendable (Int64, Int64) -> Void) async throws -> URL {
        try await download(candidate: candidate, directory: directory, progress: progress,
                           configuration: .ephemeral)
    }

    static func downloadSoundCloudAudio(_ url: URL, expectedDuration: Double,
                                        directory: URL, configuration: URLSessionConfiguration = .ephemeral,
                                        progress: @escaping @Sendable (Int64, Int64) -> Void = { _, _ in },
                                        diagnostic: @escaping @Sendable (DownloadDiagnostics.Update) -> Void = { _ in }) async throws -> URL {
        guard let ext = SoundCloudTrack.playbackExtension(url), expectedDuration.isFinite,
              expectedDuration > 0, expectedDuration <= HLSDownloadPolicy.maximumDuration else {
            throw HLSPlaylistError.untrustedURL
        }
        try Task.checkCancellation()
        let workspace = directory.appendingPathComponent("KimikoPlayback-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: false)
        let workers = (0..<3).map { _ in
            HLSHTTPClient(configuration: configuration.copy() as! URLSessionConfiguration, source: .hls(.soundCloud))
        }
        defer { for worker in workers { worker.close() } }
        do {
            return try await withTaskCancellationHandler(operation: {
                let coordinator = HLSAssemblyCoordinator(workers: workers, workspace: workspace,
                                                          source: .soundCloud, progress: progress)
                let file: URL
                if ext == "m3u8" {
                    diagnostic(.step("Checking the SoundCloud audio playlist"))
                    let playlist = try await coordinator.selectAudio(url)
                    guard SoundCloudTrack.durationMatches(playlist.duration, expected: expectedDuration) else {
                        throw HLSVideoDownloadError.incompleteMediaAtStage("SoundCloud playlist duration")
                    }
                    diagnostic(.step("Downloading and assembling the audio segments"))
                    let assembled = try await coordinator.assemble(playlist, name: "playback",
                                                                   packedAAC: playlist.initialization == nil)
                    if playlist.initialization != nil {
                        file = assembled.deletingPathExtension().appendingPathExtension("m4a")
                        try FileManager.default.moveItem(at: assembled, to: file)
                    } else { file = assembled }
                } else {
                    diagnostic(.step("Downloading the audio file"))
                    file = workspace.appendingPathComponent("playback").appendingPathExtension(ext)
                    _ = try await workers[0].fetch(HLSResource(url: url, byteRange: nil), to: file,
                                                   maximumBytes: AudioExport.maximumSourceBytes) { progress($0, -1) }
                }
                diagnostic(.step("Verifying that the audio contains the full track"))
                try AudioExport.checkSource(file)
                let asset = AVURLAsset(url: file)
                let protected = try await asset.load(.hasProtectedContent)
                guard !protected else { throw HLSPlaylistError.encrypted }
                let audio = try await asset.loadTracks(withMediaType: .audio)
                let video = try await asset.loadTracks(withMediaType: .video)
                let duration = try await asset.load(.duration).seconds
                guard audio.count == 1, video.isEmpty,
                      SoundCloudTrack.durationMatches(duration, expected: expectedDuration) else {
                    throw HLSVideoDownloadError.incompleteMediaAtStage("SoundCloud audio duration or format")
                }
                try Task.checkCancellation()
                return file
            }, onCancel: { for worker in workers { worker.cancel() } })
        } catch {
            try? FileManager.default.removeItem(at: workspace)
            throw error
        }
    }

    /// The configuration seam exists for native fixture URLProtocol tests.
    /// Even an injected configuration has cookies, credentials and caches off.
    static func download(candidate: MediaCandidate, directory: URL,
                         progress: @escaping @Sendable (Int64, Int64) -> Void,
                         configuration: URLSessionConfiguration,
                         diagnostic: @escaping @Sendable (DownloadDiagnostics.Update) -> Void = { _ in },
                         segmentProgress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }) async throws -> URL {
        if candidate.isInstagramMusicVideo {
            return try await downloadInstagramPhoto(candidate, directory: directory, progress: progress,
                                                     configuration: configuration, diagnostic: diagnostic)
        }
        if RedditPostDiscovery.canDownloadVideo(candidate), let id = RedditPostDiscovery.videoID(for: candidate.url) {
            return try await downloadRedditVideo(candidate.url, id: id, directory: directory,
                                                 progress: progress, configuration: configuration, diagnostic: diagnostic)
        }
        if let pair = candidate.youTubeTracks {
            guard YouTubeDiscovery.canSavePair(candidate), let total = pair.totalBytes else {
                throw YouTubeDiscoveryError.unsupportedPlayback
            }
            return try await downloadYouTubePair(candidate, pair: pair, total: total, directory: directory,
                                                 progress: progress, configuration: configuration, diagnostic: diagnostic)
        }
        guard HLSDownloadPolicy.canDownload(candidate), let source = HLSDownloadPolicy.source(for: candidate) else {
            throw HLSVideoDownloadError.unsupportedContainer
        }
        try Task.checkCancellation()
        let workspace = directory.appendingPathComponent("HLS-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let prefix = source == .x ? "X-video-" : "Video-"
        let output = directory.appendingPathComponent(prefix + UUID().uuidString + ".mp4")
        let workers = (0..<3).map { _ in
            HLSHTTPClient(configuration: configuration.copy() as! URLSessionConfiguration, source: .hls(source))
        }
        defer {
            for worker in workers { worker.close() }
            try? FileManager.default.removeItem(at: workspace)
        }
        do {
            return try await withTaskCancellationHandler(operation: {
                let coordinator = HLSAssemblyCoordinator(workers: workers, workspace: workspace, source: source, progress: progress)
                diagnostic(.step("Reading the video and audio playlists"))
                let selection = try await coordinator.select(candidate.url, rendition: candidate.hlsVariantURL)
                guard selection.video.initialization != nil,
                      selection.audio.map({ $0.initialization != nil }) ?? true else {
                    throw HLSVideoDownloadError.unsupportedContainer
                }
                let videoPieces = selection.video.segments.count + 1
                let audioPieces = selection.audio.map { $0.segments.count + 1 } ?? 0
                let totalSteps = videoPieces + audioPieces + 1
                segmentProgress(0, totalSteps)
                diagnostic(.step("Downloading and assembling video segments"))
                let video = try await coordinator.assemble(selection.video, name: "video") { done in
                    segmentProgress(done, totalSteps)
                }
                let audio: URL?
                if let playlist = selection.audio {
                    diagnostic(.step("Downloading and assembling audio segments"))
                    audio = try await coordinator.assemble(playlist, name: "audio") { done in
                        segmentProgress(videoPieces + done, totalSteps)
                    }
                } else { audio = nil }
                try Task.checkCancellation()
                diagnostic(.step("Joining and verifying the video file"))
                try await mux(video: video, audio: audio, timing: MuxTiming(videoDuration: selection.video.duration,
                    audioDuration: selection.audio?.duration, requiresAudio: selection.requiresAudio,
                    allowsSilentVideo: selection.allowsSilentVideo), output: output)
                try Task.checkCancellation()
                return output
            }, onCancel: { for worker in workers { worker.cancel() } })
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
    }

    private static func downloadInstagramPhoto(_ candidate: MediaCandidate, directory: URL,
                                               progress: @escaping @Sendable (Int64, Int64) -> Void,
                                               configuration: URLSessionConfiguration,
                                               diagnostic: @escaping @Sendable (DownloadDiagnostics.Update) -> Void) async throws -> URL {
        guard let music = candidate.instagramPostMusic,
              InstagramPostDiscovery.acceptsMusic(music, for: candidate.url, on: candidate.sourcePageURL) else {
            throw InstagramMusicExport.Failure.unavailable
        }
        try Task.checkCancellation()
        let workspace = directory.appendingPathComponent("Instagram-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let worker = HLSHTTPClient(configuration: configuration.copy() as! URLSessionConfiguration, source: .instagram)
        let output = directory.appendingPathComponent(DownloadDiskStore.assembledVideoFilename(for: candidate))
        defer {
            worker.close()
            try? FileManager.default.removeItem(at: workspace)
        }
        do {
            return try await withTaskCancellationHandler {
                diagnostic(.step("Downloading the Instagram photo"))
                let photo = workspace.appendingPathComponent("photo")
                let image = try await worker.fetch(HLSResource(url: candidate.url, byteRange: nil),
                    to: photo, maximumBytes: 32 * 1_024 * 1_024) { progress($0, -1) }
                diagnostic(.step("Downloading the Instagram soundtrack"))
                let audio = workspace.appendingPathComponent("soundtrack")
                    .appendingPathExtension(music.url.pathExtension.lowercased() == "mp4" ? "mp4" : "m4a")
                _ = try await worker.fetch(HLSResource(url: music.url, byteRange: nil),
                    to: audio, maximumBytes: 64 * 1_024 * 1_024) { progress(image.byteCount + $0, -1) }
                diagnostic(.step("Creating a video with the post’s music"))
                try await InstagramMusicExport.render(photo: photo, audio: audio, music: music,
                    stillMovie: workspace.appendingPathComponent("still.mp4"), output: output)
                try Task.checkCancellation()
                return output
            } onCancel: { worker.cancel() }
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
    }

    private static func downloadYouTubePair(_ candidate: MediaCandidate, pair: YouTubeTrackPair, total: Int64,
                                            directory: URL, progress: @escaping @Sendable (Int64, Int64) -> Void,
                                            configuration: URLSessionConfiguration,
                                            diagnostic: @escaping @Sendable (DownloadDiagnostics.Update) -> Void) async throws -> URL {
        try Task.checkCancellation()
        let workspace = directory.appendingPathComponent("YouTube-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspace) }
        try requireStorage(at: workspace, additionalBytes: total * 2 + 1_048_576)
        let output = directory.appendingPathComponent("YouTube-video-" + UUID().uuidString + ".mp4")
        let video = workspace.appendingPathComponent("video.mp4")
        let audio = workspace.appendingPathComponent("audio.mp4")
        let tracks = [
            (url: candidate.url, bytes: pair.videoBytes, path: video, mime: "video/mp4"),
            (url: pair.audioURL, bytes: pair.audioBytes, path: audio, mime: "audio/mp4"),
        ]
        let mobileTracks = YouTubeDiscovery.mobileTrackURLs(for: candidate)
        let workers = tracks.map { track in
            HLSHTTPClient(configuration: configuration.copy() as! URLSessionConfiguration,
                          source: .youTube(track.mime, checkedURL: mobileTracks.isEmpty ? nil : track.url,
                                           usesMobileHeaders: mobileTracks.contains(track.url)))
        }
        defer { for worker in workers { worker.close() } }
        let meter = BatchProgress(base: 0, expected: total, report: progress)
        do {
            return try await withTaskCancellationHandler(operation: {
                diagnostic(.step("Downloading separate video and audio files"))
                try await withThrowingTaskGroup(of: Void.self) { group in
                    for (lane, track) in tracks.enumerated() {
                        let worker = workers[lane]
                        group.addTask {
                            let result = try await worker.fetch(HLSResource(url: track.url, byteRange: nil),
                                to: track.path, maximumBytes: track.bytes) { bytes in meter.update(lane: lane, bytes: bytes) }
                            guard result.byteCount == track.bytes else { throw DownloaderError.incompleteFile }
                        }
                    }
                    do {
                        for try await _ in group {}
                    } catch {
                        group.cancelAll()
                        for worker in workers { worker.cancel() }
                        throw error
                    }
                }
                try Task.checkCancellation()
                diagnostic(.step("Joining and verifying video and audio"))
                try await mux(video: video, audio: audio, timing: MuxTiming(
                    videoDuration: Double(pair.videoDurationMilliseconds) / 1_000,
                    audioDuration: Double(pair.audioDurationMilliseconds) / 1_000, requiresAudio: true,
                    allowsSilentVideo: false), output: output)
                try Task.checkCancellation()
                return output
            }, onCancel: { for worker in workers { worker.cancel() } })
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
    }

    private static func downloadRedditVideo(_ manifest: URL, id: String, directory: URL,
                                            progress: @escaping @Sendable (Int64, Int64) -> Void,
                                            configuration: URLSessionConfiguration,
                                            diagnostic: @escaping @Sendable (DownloadDiagnostics.Update) -> Void) async throws -> URL {
        try Task.checkCancellation()
        let workspace = directory.appendingPathComponent("Reddit-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let output = directory.appendingPathComponent("Reddit-video-" + UUID().uuidString + ".mp4")
        let worker = HLSHTTPClient(configuration: configuration.copy() as! URLSessionConfiguration, source: .reddit(id))
        defer {
            worker.close()
            try? FileManager.default.removeItem(at: workspace)
        }
        do {
            return try await withTaskCancellationHandler(operation: {
                let index = workspace.appendingPathComponent("manifest.mpd")
                diagnostic(.step("Reading the Reddit video manifest"))
                let response = try await worker.fetch(HLSResource(url: manifest, byteRange: nil),
                    to: index, maximumBytes: maximumManifestBytes, progress: { _ in })
                let selection = try RedditDASHVideo.select(in: Data(contentsOf: index), at: response.responseURL)
                let audio: URL?
                let audioBytes: Int64
                if let audioURL = selection.audioURL {
                    diagnostic(.step("Downloading audio"))
                    let destination = workspace.appendingPathComponent("audio.mp4")
                    let response = try await worker.fetch(HLSResource(url: audioURL, byteRange: nil),
                        to: destination, maximumBytes: maximumTotalBytes) { bytes in progress(bytes, -1) }
                    audio = destination
                    audioBytes = response.byteCount
                } else {
                    audio = nil
                    audioBytes = 0
                }
                diagnostic(.step("Downloading video"))
                let video = workspace.appendingPathComponent("video.mp4")
                _ = try await worker.fetch(HLSResource(url: selection.videoURL, byteRange: nil),
                    to: video, maximumBytes: maximumTotalBytes - audioBytes) { bytes in progress(audioBytes + bytes, -1) }
                try Task.checkCancellation()
                diagnostic(.step("Joining and verifying the video file"))
                try await mux(video: video, audio: audio, timing: MuxTiming(
                    videoDuration: selection.duration, audioDuration: audio == nil ? nil : selection.duration,
                    requiresAudio: audio != nil, allowsSilentVideo: audio == nil), output: output)
                try Task.checkCancellation()
                return output
            }, onCancel: { worker.cancel() })
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
    }

    private struct Selection {
        let video: HLSMediaPlaylist
        let audio: HLSMediaPlaylist?
        let requiresAudio: Bool
        let allowsSilentVideo: Bool
    }

    private final class HLSAssemblyCoordinator {
        let workers: [HLSHTTPClient]
        let workspace: URL
        let source: HLSDownloadPolicy.Source
        let progress: @Sendable (Int64, Int64) -> Void
        var totalBytes: Int64 = 0
        var manifestCount = 0
        var visited: Set<URL> = []

        init(workers: [HLSHTTPClient], workspace: URL, source: HLSDownloadPolicy.Source,
             progress: @escaping @Sendable (Int64, Int64) -> Void) {
            self.workers = workers
            self.workspace = workspace
            self.source = source
            self.progress = progress
        }

        func playlist(_ url: URL) async throws -> HLSPlaylist {
            try Task.checkCancellation()
            guard manifestCount < 8, visited.insert(url).inserted else {
                throw HLSPlaylistError.invalidManifest("The playlist contains a loop or too many nested playlists.")
            }
            manifestCount += 1
            let path = workspace.appendingPathComponent("manifest-\(manifestCount).m3u8")
            let fetched = try await workers[0].fetch(HLSResource(url: url, byteRange: nil), to: path,
                                                    maximumBytes: maximumManifestBytes) { _ in }
            defer { try? FileManager.default.removeItem(at: path) }
            // Relative URLs are resolved against the actual final response URL.
            return try HLSPlaylist.parse(Data(contentsOf: path), url: fetched.responseURL, source: source)
        }

        func select(_ initialURL: URL, rendition: URL?) async throws -> Selection {
            var current = initialURL
            var requestedRendition = rendition
            var audioURL: URL?
            var requiresAudio = false
            var allowsSilentVideo = false
            for _ in 0..<4 {
                switch try await playlist(current) {
                case .master(let master):
                    let variant: HLSVariant
                    if let requested = requestedRendition {
                        guard let match = master.variants.first(where: { $0.url == requested }) else {
                            throw HLSPlaylistError.noVideoVariant
                        }
                        variant = match
                        requestedRendition = nil
                    } else {
                        variant = try master.preferredVariant()
                    }
                    if let rendition = try master.audioRendition(for: variant) {
                        requiresAudio = true
                        if let existing = audioURL, let next = rendition.url, existing != next {
                            throw HLSPlaylistError.unsupported("Nested playlists advertise conflicting audio tracks.")
                        }
                        audioURL = rendition.url ?? audioURL
                    }
                    if let codecs = variant.codecs?.lowercased(),
                       ["mp4a", "ac-3", "ec-3", "opus", "flac"].contains(where: codecs.contains) {
                        requiresAudio = true
                    }
                    if let codecs = variant.codecs?.lowercased(), variant.audioGroup == nil,
                       ["avc1", "avc3", "hvc1", "hev1", "av01"].contains(where: codecs.contains),
                       !requiresAudio {
                        allowsSilentVideo = true
                    }
                    current = variant.url
                case .media(let video):
                    guard requestedRendition == nil else { throw HLSPlaylistError.noVideoVariant }
                    let audio: HLSMediaPlaylist?
                    if let audioURL {
                        guard case .media(let result) = try await playlist(audioURL) else {
                            throw HLSPlaylistError.unsupported("The selected audio track is not a complete media playlist.")
                        }
                        guard abs(video.duration - result.duration) <= durationTolerance(video.duration) else {
                            throw HLSVideoDownloadError.incompleteMediaAtStage("playlist audio/video duration")
                        }
                        audio = result
                    } else { audio = nil }
                    return Selection(video: video, audio: audio, requiresAudio: requiresAudio,
                                     allowsSilentVideo: allowsSilentVideo && !requiresAudio)
                }
            }
            throw HLSPlaylistError.unsupported("The stream has too many nested playlists.")
        }

        func selectAudio(_ initialURL: URL) async throws -> HLSMediaPlaylist {
            var current = initialURL
            for _ in 0..<4 {
                switch try await playlist(current) {
                case .media(let playlist): return playlist
                case .master(let master):
                    let compatible = master.variants.filter {
                        $0.resolution == nil && $0.audioGroup == nil
                            && ($0.codecs?.lowercased().hasPrefix("mp4a.") ?? true)
                    }
                    guard let best = compatible.max(by: {
                        ($0.averageBandwidth ?? $0.bandwidth) < ($1.averageBandwidth ?? $1.bandwidth)
                    }) else { throw HLSVideoDownloadError.unsupportedContainer }
                    current = best.url
                }
            }
            throw HLSPlaylistError.unsupported("SoundCloud returned too many nested playlists.")
        }

        func assemble(_ playlist: HLSMediaPlaylist, name: String, packedAAC: Bool = false,
                      didAssemble: (Int) -> Void = { _ in }) async throws -> URL {
            if !packedAAC && playlist.initialization == nil { throw HLSVideoDownloadError.unsupportedContainer }
            let output = workspace.appendingPathComponent(name + (packedAAC ? ".aac" : ".mp4"))
            guard FileManager.default.createFile(atPath: output.path, contents: nil) else {
                throw DownloaderError.storageUnavailable
            }
            let destination = try FileHandle(forWritingTo: output)
            defer { try? destination.close() }
            var timeline = HLSFragmentTimeline(stage: "source " + name)
            let resources = (playlist.initialization.map { [$0] } ?? []) + playlist.segments.map(\.resource)
            var next = 0
            while next < resources.count {
                try Task.checkCancellation()
                let remaining = maximumTotalBytes - totalBytes
                guard remaining > 0 else { throw HLSVideoDownloadError.tooLarge }
                // Validate initialization first. Reserve each parallel piece's
                // maximum length under the existing total transfer limit.
                let slotsWithinBudget = max(1, Int(remaining / maximumFragmentBytes))
                let count = next == 0 ? 1 : min(workers.count, slotsWithinBudget, resources.count - next)
                let start = next
                let prior = totalBytes
                let paths = (0..<count).map { _ in workspace.appendingPathComponent("piece-" + UUID().uuidString) }
                defer { for path in paths { try? FileManager.default.removeItem(at: path) } }
                let meter = BatchProgress(base: prior, report: progress)
                let fetched = try await withThrowingTaskGroup(of: (Int, Int64).self) { group in
                    for lane in 0..<count {
                        let resource = resources[start + lane]
                        let worker = workers[lane]
                        let path = paths[lane]
                        group.addTask {
                            let result = try await worker.fetch(resource, to: path,
                                maximumBytes: min(maximumFragmentBytes, remaining)) { bytes in meter.update(lane: lane, bytes: bytes) }
                            return (lane, result.byteCount)
                        }
                    }
                    var sizes = Array(repeating: Int64(0), count: count)
                    do {
                        for try await (lane, size) in group { sizes[lane] = size }
                    } catch {
                        // Capture the failed request before cancelling its peers.
                        group.cancelAll()
                        for worker in workers { worker.cancel() }
                        throw error
                    }
                    return sizes
                }
                for lane in 0..<count {
                    if !packedAAC { try timeline.validateFragment(at: paths[lane], initialization: start + lane == 0) }
                    totalBytes += fetched[lane]
                    try requireStorage(at: workspace, additionalBytes: max(fetched[lane] * 2, totalBytes + 1_048_576))
                    let source = try FileHandle(forReadingFrom: paths[lane])
                    defer { try? source.close() }
                    if packedAAC { try seekToAACFrames(in: source) }
                    while let chunk = try source.read(upToCount: 65_536), !chunk.isEmpty {
                        try Task.checkCancellation()
                        try destination.write(contentsOf: chunk)
                    }
                    try source.close()
                    try FileManager.default.removeItem(at: paths[lane])
                }
                next += count
                didAssemble(next)
            }
            try destination.synchronize()
            return output
        }

        // Packed AAC segments can carry an ID3 timestamp before their ADTS frames.
        private func seekToAACFrames(in file: FileHandle) throws {
            let header = Array(try file.read(upToCount: 10) ?? Data())
            var offset: UInt64 = 0
            if header.starts(with: [0x49, 0x44, 0x33]) {
                guard header.count == 10, header[6...9].allSatisfy({ $0 < 128 }) else {
                    throw HLSVideoDownloadError.unsupportedContainer
                }
                let size = header[6...9].reduce(UInt64(0)) { ($0 << 7) | UInt64($1) }
                offset = 10 + size + (header[5] & 0x10 == 0 ? 0 : 10)
            }
            try file.seek(toOffset: offset)
            let sync = Array(try file.read(upToCount: 7) ?? Data())
            guard sync.count == 7, sync[0] == 0xff, sync[1] & 0xf6 == 0xf0 else {
                throw HLSVideoDownloadError.unsupportedContainer
            }
            try file.seek(toOffset: offset)
        }
    }

    private static func durationTolerance(_ duration: Double) -> Double {
        max(0.25, min(1.0, duration * 0.01))
    }

    private static func requireStorage(at directory: URL, additionalBytes: Int64) throws {
        if let attributes = try? FileManager.default.attributesOfFileSystem(forPath: directory.path),
           let available = (attributes[.systemFreeSize] as? NSNumber)?.int64Value,
           available < additionalBytes {
            throw HLSVideoDownloadError.insufficientSpace
        }
    }

    private final class BatchProgress: @unchecked Sendable {
        let base: Int64
        let expected: Int64
        let report: @Sendable (Int64, Int64) -> Void
        private let lock = NSLock()
        private var lanes: [Int: Int64] = [:]
        private var progressGate = DownloadProgressGate()
        init(base: Int64, expected: Int64 = -1, report: @escaping @Sendable (Int64, Int64) -> Void) {
            self.base = base
            self.expected = expected
            self.report = report
        }
        func update(lane: Int, bytes: Int64) {
            lock.lock(); defer { lock.unlock() }
            lanes[lane] = max(lanes[lane] ?? 0, bytes)
            let received = base + lanes.values.reduce(0, +)
            if progressGate.shouldReport(received: received, expected: expected) { report(received, expected) }
        }
    }

    private struct TrackInfo {
        let track: AVAssetTrack
        let range: CMTimeRange
        let transform: CGAffineTransform
        let size: CGSize
        let samples: SampleSummary
    }

    private struct SampleSummary {
        let range: CMTimeRange
        let count: Int
        let bytes: Int64
        let digest: SHA256.Digest
        let presentationDigest: SHA256.Digest
        let codec: FourCharCode
        let tick: Double
    }

    /// A track's container range may include an empty leading edit or the
    /// absolute origin of its first fragment. Measure the actual media instead.
    /// nil outputSettings reads compressed samples in decode order; nothing is
    /// decoded, re-encoded, or retained beyond one sample and a 64 KiB hash block.
    /// Output timing accounts for AAC trim attachments and B-frame presentation
    /// order. Zero-sample edit markers are not frames or audio packets.
    private static func sampleSummary(_ asset: AVAsset, track: AVAssetTrack,
                                      stage: String) async throws -> SampleSummary {
        func failure(_ detail: String) -> HLSVideoDownloadError {
            .incompleteMediaAtStage(stage + ": " + detail)
        }
        let scale = try await track.load(.naturalTimeScale)
        guard scale > 0 else { throw failure("invalid media timescale") }
        let tick = 1.0 / Double(scale) + 0.000001
        let descriptions = try await track.load(.formatDescriptions)
        guard let description = descriptions.first else { throw failure("missing format") }
        let codec = CMFormatDescriptionGetMediaSubType(description)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw failure("unreadable track") }
        reader.add(output)
        guard reader.startReading() else { throw failure("unreadable samples") }
        defer { if reader.status == .reading { reader.cancelReading() } }
        var count = 0
        var bytes: Int64 = 0
        var hasher = SHA256()
        var presentationHasher = SHA256()
        var presentationOrigin: CMTime?
        var first: CMTime?
        var end: CMTime?
        var previousDecode: CMTime?

        while let buffer = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard CMSampleBufferIsValid(buffer) else { throw failure("invalid sample") }
            let number = CMSampleBufferGetNumSamples(buffer)
            let payload = CMSampleBufferGetTotalSampleSize(buffer)
            if number == 0, payload == 0, CMSampleBufferGetImageBuffer(buffer) == nil,
               CMSampleBufferGetDataBuffer(buffer).map({ CMBlockBufferGetDataLength($0) == 0 }) ?? true {
                guard CMSampleBufferDataIsReady(buffer) else { throw failure("invalid edit marker") }
                continue
            }
            guard number > 0, payload > 0, CMSampleBufferGetImageBuffer(buffer) == nil else {
                throw failure("missing compressed media")
            }
            if !CMSampleBufferDataIsReady(buffer), CMSampleBufferMakeDataReady(buffer) != noErr {
                throw failure("sample data unavailable")
            }
            for index in 0..<number {
                try autoreleasepool {
                    try Task.checkCancellation()
                    let sample: CMSampleBuffer
                    if number == 1 { sample = buffer }
                    else {
                        var single: CMSampleBuffer?
                        guard CMSampleBufferCopySampleBufferForRange(allocator: kCFAllocatorDefault,
                            sampleBuffer: buffer, sampleRange: CFRange(location: index, length: 1),
                            sampleBufferOut: &single) == noErr, let single else {
                            throw failure("unreadable sample timing")
                        }
                        sample = single
                    }
                    guard CMSampleBufferDataIsReady(sample),
                          let block = CMSampleBufferGetDataBuffer(sample),
                          let format = CMSampleBufferGetFormatDescription(sample),
                          CMFormatDescriptionGetMediaSubType(format) == codec else {
                        throw failure("missing or changed sample format")
                    }
                    let size = CMBlockBufferGetDataLength(block)
                    guard size > 0, size == CMSampleBufferGetTotalSampleSize(sample),
                          Int64(size) <= maximumTotalBytes - bytes else { throw failure("invalid sample size") }
                    var offset = 0
                    while offset < size {
                        try Task.checkCancellation()
                        let length = min(65_536, size - offset)
                        var data = Data(count: length)
                        let status = data.withUnsafeMutableBytes { storage in
                            CMBlockBufferCopyDataBytes(block, atOffset: offset, dataLength: length,
                                                       destination: storage.baseAddress!)
                        }
                        guard status == kCMBlockBufferNoErr else { throw failure("incomplete sample bytes") }
                        hasher.update(data: data)
                        offset += length
                    }
                    bytes += Int64(size)
                    count += 1
                    let duration = CMSampleBufferGetDuration(sample)
                    let decode = CMSampleBufferGetDecodeTimeStamp(sample)
                    guard duration.isNumeric, CMTimeGetSeconds(duration) > 0 else {
                        throw failure("invalid sample duration")
                    }
                    if decode.isNumeric {
                        if let previousDecode {
                            guard CMTimeCompare(decode, previousDecode) > 0 else {
                                throw failure("non-increasing decode timestamps")
                            }
                        }
                        previousDecode = decode
                    } else { previousDecode = nil }
                    let presentation = CMSampleBufferGetOutputPresentationTimeStamp(sample)
                    let presentedDuration = CMSampleBufferGetOutputDuration(sample)
                    let seconds = CMTimeGetSeconds(presentedDuration)
                    guard presentation.isNumeric, seconds.isFinite, seconds >= 0 else {
                        throw failure("invalid presentation timing")
                    }
                    // AVAssetReader may report a nominal frame duration for
                    // VFR/B-frame media. It is not the trun decode duration.
                    // Raw fragment decode continuity is checked independently
                    // before opening this asset. Preserve every frame's actual
                    // presentation timestamp through the passthrough export.
                    if presentationOrigin == nil { presentationOrigin = presentation }
                    let relative = CMTimeSubtract(presentation, presentationOrigin!)
                    guard relative.isNumeric, relative.timescale > 0 else {
                        throw failure("invalid relative presentation timestamp")
                    }
                    var a = relative.value.magnitude
                    var b = UInt64(relative.timescale)
                    while b != 0 { let remainder = a % b; a = b; b = remainder }
                    let divisor = Int64(a)
                    var numerator = (relative.value / divisor).bigEndian
                    var denominator = (Int64(relative.timescale) / divisor).bigEndian
                    withUnsafeBytes(of: &numerator) { presentationHasher.update(data: Data($0)) }
                    withUnsafeBytes(of: &denominator) { presentationHasher.update(data: Data($0)) }
                    let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                        as? [[CFString: Any]]
                    let hidden = attachments?.first?[kCMSampleAttachmentKey_DoNotDisplay] as? Bool == true
                    if seconds > 0, !hidden {
                        let sampleEnd = CMTimeAdd(presentation, presentedDuration)
                        first = first.map { CMTimeMinimum($0, presentation) } ?? presentation
                        end = end.map { CMTimeMaximum($0, sampleEnd) } ?? sampleEnd
                    }
                }
            }
        }
        guard reader.status == .completed, count > 0, bytes > 0, let first, let end else {
            throw failure("incomplete sample read")
        }
        let range = CMTimeRange(start: first, end: end)
        let span = CMTimeGetSeconds(range.duration)
        guard span.isFinite, span > 0 else {
            throw failure("incomplete presentation timeline")
        }
        return SampleSummary(range: range, count: count, bytes: bytes,
                             digest: hasher.finalize(), presentationDigest: presentationHasher.finalize(),
                             codec: codec, tick: tick)
    }

    private static func videoInfo(_ asset: AVAsset, expectedDuration: Double,
                                  stage: String) async throws -> TrackInfo {
        let protected = try await asset.load(.hasProtectedContent)
        guard !protected else { throw HLSPlaylistError.encrypted }
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard tracks.count == 1, let track = tracks.first else {
            throw HLSVideoDownloadError.incompleteMediaAtStage(stage + ": missing video track")
        }
        let samples = try await sampleSummary(asset, track: track, stage: stage)
        let range = samples.range
        let seconds = CMTimeGetSeconds(range.duration)
        guard CMTimeGetSeconds(range.start).isFinite, seconds.isFinite, seconds > 0,
              abs(seconds - expectedDuration) <= durationTolerance(expectedDuration) else {
            throw HLSVideoDownloadError.incompleteMediaAtStage(stage + ": playlist duration")
        }
        let size = try await track.load(.naturalSize)
        guard size.width > 0, size.height > 0 else {
            throw HLSVideoDownloadError.incompleteMediaAtStage(stage + ": video dimensions")
        }
        return TrackInfo(track: track, range: range,
                         transform: try await track.load(.preferredTransform), size: size, samples: samples)
    }

    private static func verifyPreserved(_ original: SampleSummary, _ finished: SampleSummary,
                                        origin: CMTime, stage: String) throws {
        let tick = max(original.tick, finished.tick)
        #if DEBUG
        print("HLS_NATIVE_TIMING stage=\(stage) sourceStart=\(CMTimeGetSeconds(original.range.start)) " +
              "sourceDuration=\(CMTimeGetSeconds(original.range.duration)) " +
              "savedStart=\(CMTimeGetSeconds(finished.range.start)) " +
              "savedDuration=\(CMTimeGetSeconds(finished.range.duration)) origin=\(CMTimeGetSeconds(origin)) " +
              "sourceCount=\(original.count) savedCount=\(finished.count) " +
              "sourceBytes=\(original.bytes) savedBytes=\(finished.bytes) tolerance=\(tick)")
        #endif
        guard original.count == finished.count, original.bytes == finished.bytes,
              original.digest == finished.digest, original.codec == finished.codec else {
            throw HLSVideoDownloadError.incompleteMediaAtStage(stage + ": compressed samples changed")
        }
        guard original.presentationDigest == finished.presentationDigest else {
            throw HLSVideoDownloadError.incompleteMediaAtStage(stage + ": frame timestamps changed")
        }
        let durationDifference = CMTimeGetSeconds(CMTimeSubtract(finished.range.duration, original.range.duration))
        let startDifference = CMTimeGetSeconds(CMTimeSubtract(finished.range.start,
            CMTimeSubtract(original.range.start, origin)))
        guard durationDifference.isFinite, startDifference.isFinite,
              abs(durationDifference) <= tick, abs(startDifference) <= tick else {
            throw HLSVideoDownloadError.incompleteMediaAtStage(stage + ": sample timing changed")
        }
    }

    /// One exact time grid must represent both tracks before editing. Using
    /// only the video's scale can round a 48 kHz audio endpoint even though
    /// every encoded packet survives a passthrough export.
    private static func commonTimeScale(_ scales: [CMTimeScale]) throws -> CMTimeScale {
        func gcd(_ lhs: Int64, _ rhs: Int64) -> Int64 {
            var a = lhs, b = rhs
            while b != 0 { let remainder = a % b; a = b; b = remainder }
            return a
        }
        var common: Int64 = 1
        for scale in scales {
            guard scale > 0 else { throw HLSVideoDownloadError.exportUnavailable }
            let value = Int64(scale)
            let result = (common / gcd(common, value)).multipliedReportingOverflow(by: value)
            guard !result.overflow, result.partialValue <= Int64(Int32.max) else {
                throw HLSVideoDownloadError.exportUnavailable
            }
            common = result.partialValue
        }
        return CMTimeScale(common)
    }

    private struct MuxTiming {
        let videoDuration: Double
        let audioDuration: Double?
        let requiresAudio: Bool
        let allowsSilentVideo: Bool
    }

    private static func mux(video: URL, audio: URL?, timing: MuxTiming, output: URL) async throws {
        let options = [AVURLAssetPreferPreciseDurationAndTimingKey: true]
        let videoAsset = AVURLAsset(url: video, options: options)
        let sourceVideoInfo = try await self.videoInfo(videoAsset, expectedDuration: timing.videoDuration,
                                                     stage: "source video")
        let audioAsset = audio.map { AVURLAsset(url: $0, options: options) } ?? videoAsset
        let audioProtected = try await audioAsset.load(.hasProtectedContent)
        guard !audioProtected else { throw HLSPlaylistError.encrypted }
        let audioTracks = try await audioAsset.loadTracks(withMediaType: .audio)
        guard audioTracks.count <= 1 else { throw HLSVideoDownloadError.unsupportedContainer }
        if timing.requiresAudio && audioTracks.isEmpty { throw HLSVideoDownloadError.missingAudio }
        if audioTracks.isEmpty && !timing.allowsSilentVideo { throw HLSVideoDownloadError.audioNotExposed }
        let audioTrack = audioTracks.first
        let audioRange: CMTimeRange?
        let sourceAudioSamples: SampleSummary?
        if let audioTrack {
            let samples = try await sampleSummary(audioAsset, track: audioTrack, stage: "source audio")
            let range = samples.range
            let expected = timing.audioDuration ?? timing.videoDuration
            let seconds = CMTimeGetSeconds(range.duration)
            guard CMTimeGetSeconds(range.start).isFinite, seconds.isFinite, seconds > 0,
                  abs(seconds - expected) <= durationTolerance(expected) else {
                throw HLSVideoDownloadError.incompleteMediaAtStage("source audio: expected duration")
            }
            audioRange = range
            sourceAudioSamples = samples
        } else { audioRange = nil; sourceAudioSamples = nil }
        if let audioRange {
            let startDifference = abs(CMTimeGetSeconds(CMTimeSubtract(audioRange.start, sourceVideoInfo.range.start)))
            guard startDifference <= durationTolerance(timing.videoDuration) else {
                throw HLSVideoDownloadError.incompleteMediaAtStage("source audio/video alignment")
            }
        }
        let origin = audioRange.map { CMTimeMinimum(sourceVideoInfo.range.start, $0.start) } ?? sourceVideoInfo.range.start
        var scales = [try await sourceVideoInfo.track.load(.naturalTimeScale),
                      sourceVideoInfo.range.start.timescale, sourceVideoInfo.range.duration.timescale]
        if let audioTrack, let audioRange {
            scales += [try await audioTrack.load(.naturalTimeScale),
                       audioRange.start.timescale, audioRange.duration.timescale]
        }
        let editingTimeScale = try commonTimeScale(scales)
        #if DEBUG
        print("HLS_NATIVE_EDIT_GRID sourceScales=\(scales) commonTimeScale=\(editingTimeScale)")
        debugMovieStructure(at: video, stage: "source video")
        if let audio { debugMovieStructure(at: audio, stage: "source audio") }
        #endif
        let composition = AVMutableComposition()
        guard let outputVideo = composition.addMutableTrack(withMediaType: .video,
                                                            preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw HLSVideoDownloadError.exportUnavailable
        }
        outputVideo.naturalTimeScale = editingTimeScale
        try outputVideo.insertTimeRange(sourceVideoInfo.range, of: sourceVideoInfo.track,
                                        at: CMTimeSubtract(sourceVideoInfo.range.start, origin))
        outputVideo.preferredTransform = sourceVideoInfo.transform
        if let audioTrack, let audioRange {
            guard let outputAudio = composition.addMutableTrack(withMediaType: .audio,
                                                                preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw HLSVideoDownloadError.exportUnavailable
            }
            outputAudio.naturalTimeScale = editingTimeScale
            try outputAudio.insertTimeRange(audioRange, of: audioTrack,
                                            at: CMTimeSubtract(audioRange.start, origin))
        }
        try Task.checkCancellation()
        try requireStorage(at: output.deletingLastPathComponent(), additionalBytes: fileSize(video) + (audio.map(fileSize) ?? 0) + 1_048_576)
        try await exportMP4(composition, to: output)
        try Task.checkCancellation()
        #if DEBUG
        debugMovieStructure(at: output, stage: "saved movie")
        #endif
        let finished = AVURLAsset(url: output, options: options)
        let finalVideo = try await self.videoInfo(finished, expectedDuration: timing.videoDuration,
                                                stage: "saved video")
        try verifyPreserved(sourceVideoInfo.samples, finalVideo.samples, origin: origin, stage: "saved video")
        let finalAudio = try await finished.loadTracks(withMediaType: .audio)
        let finalDuration = CMTimeGetSeconds(try await finished.load(.duration))
        if let sourceAudioSamples, let outputAudio = finalAudio.first {
            let finalSamples = try await sampleSummary(finished, track: outputAudio, stage: "saved audio")
            try verifyPreserved(sourceAudioSamples, finalSamples, origin: origin, stage: "saved audio")
        }
        let expectedDuration = max(timing.videoDuration, timing.audioDuration ?? timing.videoDuration)
        guard fileSize(output) > 0, finalVideo.size == sourceVideoInfo.size,
              finalAudio.count == audioTracks.count, finalDuration.isFinite,
              abs(finalDuration - CMTimeGetSeconds(composition.duration)) <= 0.1,
              abs(finalDuration - expectedDuration) <= durationTolerance(expectedDuration) else {
            throw HLSVideoDownloadError.incompleteMediaAtStage("saved movie duration or tracks")
        }
    }

    static func exportMP4(_ composition: AVComposition, to output: URL) async throws {
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough),
              export.supportedFileTypes.contains(.mp4) else { throw HLSVideoDownloadError.exportUnavailable }
        export.outputURL = output
        export.outputFileType = .mp4
        export.shouldOptimizeForNetworkUse = true
        let operation = HLSExportOperation(export)
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                operation.start(continuation)
            }
        } onCancel: { operation.cancel() }
    }

    private static func fileSize(_ url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.int64Value ?? 0
    }

    #if DEBUG
    /// Bounded, numeric-only diagnostics for the synthetic native tests. No
    /// source URL, media bytes, metadata text, or credential is logged.
    private static func debugMovieStructure(at url: URL, stage: String) {
        guard let file = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? file.close() }
        guard let data = try? file.read(upToCount: 1_048_576) else { return }
        var values: [[String: Any]] = []
        var visited = 0
        func integer(_ position: Int, _ size: Int) -> UInt64 {
            data[position..<(position + size)].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        }
        func boxes(_ start: Int, _ end: Int, _ parent: String, _ depth: Int) {
            guard depth < 6 else { return }
            var position = start
            while position + 8 <= end, visited < 1_000 {
                visited += 1
                let size = Int(integer(position, 4))
                guard size >= 8, size <= end - position else { return }
                let type = String(decoding: data[(position + 4)..<(position + 8)], as: UTF8.self)
                let path = parent + "/" + type
                if ["moov", "trak", "mdia", "edts"].contains(type) {
                    boxes(position + 8, position + size, path, depth + 1)
                } else if ["mvhd", "mdhd"].contains(type), size >= 32 {
                    let version = data[position + 8]
                    let offset = version == 1 ? 28 : 20
                    let width = version == 1 ? 8 : 4
                    if version <= 1, offset + 4 + width <= size {
                        values.append(["atom": path, "timescale": integer(position + offset, 4),
                                       "duration": integer(position + offset + 4, width)])
                    }
                } else if type == "elst", size >= 16 {
                    let version = data[position + 8]
                    let width = version == 1 ? 8 : 4
                    let entries = Int(integer(position + 12, 4))
                    if version <= 1, entries <= 16, 16 + entries * (width * 2 + 4) <= size {
                        for index in 0..<entries {
                            let field = position + 16 + index * (width * 2 + 4)
                            let rawTime = integer(field + width, width)
                            let mediaTime = width == 8 ? Int64(bitPattern: rawTime) : Int64(Int32(bitPattern: UInt32(rawTime)))
                            values.append(["atom": path, "index": index, "duration": integer(field, width),
                                           "mediaTime": mediaTime])
                        }
                    }
                }
                position += size
            }
        }
        boxes(0, data.count, "", 0)
        if let record = try? JSONSerialization.data(withJSONObject: ["stage": stage, "atoms": values], options: [.sortedKeys]) {
            print("HLS_NATIVE_CONTAINER " + String(decoding: record, as: UTF8.self))
        }
    }
    #endif
}

/// Check the encoded fragment timeline before AVFoundation can normalize a
/// later tfdt by extending the preceding sample. This downloader supports
/// uninterrupted media, so a raw decode gap or overlap is a completeness
/// failure even when a general ISO-BMFF reader can play that edit.
private struct HLSFragmentTimeline {
    private static let maximumMetadataBytes: UInt64 = 4_194_304
    private let stage: String
    private var defaultDurations: [UInt32: UInt32]?
    private var nextDecodeTime: [UInt32: UInt64] = [:]

    init(stage: String) { self.stage = stage }

    /// Retain the complete top-level-box checks, read only bounded moov/moof
    /// metadata, and seek past media payloads rather than retaining them.
    mutating func validateFragment(at url: URL, initialization: Bool) throws {
        guard initialization == (defaultDurations == nil) else {
            throw HLSVideoDownloadError.invalidFragment
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let length = try file.seekToEnd()
        try file.seek(toOffset: 0)
        var offset: UInt64 = 0
        var types: Set<String> = []
        var count = 0
        var samples: UInt64 = 0
        while offset < length {
            try Task.checkCancellation()
            guard count < 10_000, length - offset >= 8,
                  let header = try file.read(upToCount: 8), header.count == 8 else {
                throw HLSVideoDownloadError.invalidFragment
            }
            count += 1
            let size32 = header.prefix(4).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            let type = String(decoding: header.suffix(4), as: UTF8.self)
            var size = size32
            var headerSize: UInt64 = 8
            if size32 == 1 {
                guard let extended = try file.read(upToCount: 8), extended.count == 8 else {
                    throw HLSVideoDownloadError.invalidFragment
                }
                size = extended.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
                headerSize = 16
            } else if size32 == 0 { size = length - offset }
            guard size >= headerSize, size <= length - offset else {
                throw HLSVideoDownloadError.invalidFragment
            }
            if type == "moov" || type == "moof" {
                guard (type == "moov") == initialization else {
                    throw HLSVideoDownloadError.invalidFragment
                }
                guard size <= Self.maximumMetadataBytes else { throw HLSVideoDownloadError.tooLarge }
                let payloadSize = Int(size - headerSize)
                guard let metadata = try file.read(upToCount: payloadSize), metadata.count == payloadSize else {
                    throw HLSVideoDownloadError.invalidFragment
                }
                if initialization {
                    try readInitialization(metadata)
                } else {
                    // Each supported compressed sample must have media bytes.
                    // This also bounds zero-row-stride trun sample counts.
                    samples += try readMovieFragment(metadata, maximumSamples: length - samples)
                }
            }
            types.insert(type)
            offset += size
            try file.seek(toOffset: offset)
        }
        if initialization {
            guard types.contains("ftyp"), types.contains("moov"), !types.contains("moof"),
                  defaultDurations != nil else { throw HLSVideoDownloadError.invalidFragment }
        } else {
            guard types.contains("moof"), types.contains("mdat"), !types.contains("moov"), samples > 0 else {
                throw HLSVideoDownloadError.invalidFragment
            }
        }
    }

    private mutating func readInitialization(_ data: Data) throws {
        guard defaultDurations == nil else { throw HLSVideoDownloadError.invalidFragment }
        var metadata = Metadata(data: data)
        let boxes = try metadata.children(in: 0..<data.count)
        var trackIDs: Set<UInt32> = []
        for track in boxes where track.type == "trak" {
            let children = try metadata.children(in: track.payload)
            let headers = children.filter { $0.type == "tkhd" }
            guard headers.count == 1 else { throw HLSVideoDownloadError.invalidFragment }
            var header = metadata.cursor(for: headers[0])
            let version = try header.uint32() >> 24
            guard version <= 1, headers[0].payload.count >= (version == 1 ? 96 : 84) else {
                throw HLSVideoDownloadError.invalidFragment
            }
            try header.skip(version == 1 ? 16 : 8)
            let trackID = try header.uint32()
            guard trackID > 0, trackIDs.insert(trackID).inserted else {
                throw HLSVideoDownloadError.invalidFragment
            }
        }
        let extensions = boxes.filter { $0.type == "mvex" }
        guard !trackIDs.isEmpty, extensions.count == 1 else { throw HLSVideoDownloadError.invalidFragment }
        let children = try metadata.children(in: extensions[0].payload)
        var durations: [UInt32: UInt32] = [:]
        for box in children where box.type == "trex" {
            var cursor = metadata.cursor(for: box)
            guard try cursor.uint32() == 0 else { throw HLSVideoDownloadError.invalidFragment }
            let trackID = try cursor.uint32()
            let descriptionIndex = try cursor.uint32()
            let duration = try cursor.uint32()
            try cursor.skip(8) // Default sample size and sample flags.
            guard cursor.remaining == 0, descriptionIndex > 0, trackIDs.contains(trackID),
                  durations[trackID] == nil else { throw HLSVideoDownloadError.invalidFragment }
            durations[trackID] = duration
        }
        guard Set(durations.keys) == trackIDs else { throw HLSVideoDownloadError.invalidFragment }
        defaultDurations = durations
    }

    private mutating func readMovieFragment(_ data: Data, maximumSamples: UInt64) throws -> UInt64 {
        guard let defaultDurations else { throw HLSVideoDownloadError.invalidFragment }
        var metadata = Metadata(data: data)
        let boxes = try metadata.children(in: 0..<data.count)
        let headers = boxes.filter { $0.type == "mfhd" }
        let tracks = boxes.filter { $0.type == "traf" }
        guard headers.count == 1, !tracks.isEmpty else { throw HLSVideoDownloadError.invalidFragment }
        var movieHeader = metadata.cursor(for: headers[0])
        guard try movieHeader.uint32() == 0 else { throw HLSVideoDownloadError.invalidFragment }
        try movieHeader.skip(4) // Sequence numbers do not replace decode-time validation.
        guard movieHeader.remaining == 0 else { throw HLSVideoDownloadError.invalidFragment }
        var samples: UInt64 = 0
        for track in tracks {
            try Task.checkCancellation()
            let children = try metadata.children(in: track.payload)
            let headers = children.filter { $0.type == "tfhd" }
            let decodeTimes = children.filter { $0.type == "tfdt" }
            let runs = children.filter { $0.type == "trun" }
            // HLS fMP4 requires tfdt in every traf, even when an ordinary MP4
            // parser could infer its timestamp from preceding fragments.
            guard headers.count == 1, decodeTimes.count == 1 else { throw HLSVideoDownloadError.invalidFragment }
            var header = metadata.cursor(for: headers[0])
            let versionFlags = try header.uint32()
            let flags = versionFlags & 0x00ff_ffff
            guard versionFlags >> 24 == 0, flags & ~UInt32(0x03003b) == 0 else {
                throw HLSVideoDownloadError.invalidFragment
            }
            guard flags & 0x010000 == 0 else { throw HLSVideoDownloadError.unsupportedContainer }
            let trackID = try header.uint32()
            guard let trackDefault = defaultDurations[trackID], !runs.isEmpty else {
                throw HLSVideoDownloadError.invalidFragment
            }
            if flags & 0x000001 != 0 { try header.skip(8) }
            if flags & 0x000002 != 0 {
                guard try header.uint32() > 0 else { throw HLSVideoDownloadError.invalidFragment }
            }
            // Presence, not a nonzero value, selects the tfhd override.
            let duration = flags & 0x000008 != 0 ? try header.uint32() : trackDefault
            if flags & 0x000010 != 0 { try header.skip(4) }
            if flags & 0x000020 != 0 { try header.skip(4) }
            guard header.remaining == 0 else { throw HLSVideoDownloadError.invalidFragment }

            var time = metadata.cursor(for: decodeTimes[0])
            let timeVersionFlags = try time.uint32()
            let version = timeVersionFlags >> 24
            guard version <= 1, timeVersionFlags & 0x00ff_ffff == 0 else {
                throw HLSVideoDownloadError.invalidFragment
            }
            let start = version == 1 ? try time.uint64() : UInt64(try time.uint32())
            guard time.remaining == 0 else { throw HLSVideoDownloadError.invalidFragment }
            var totalDuration: UInt64 = 0
            for run in runs {
                let result = try readRun(metadata.cursor(for: run), defaultDuration: duration,
                                         maximumSamples: maximumSamples - samples)
                samples += result.samples // readRun bounds this against the remaining file-byte limit.
                totalDuration = try Self.add(totalDuration, result.duration)
            }
            let end = try Self.add(start, totalDuration)
            if let expected = nextDecodeTime[trackID], start != expected {
                throw HLSVideoDownloadError.incompleteMediaAtStage(stage + ": raw fragment decode gap or overlap")
            }
            nextDecodeTime[trackID] = end
        }
        return samples
    }

    private func readRun(_ input: Cursor, defaultDuration: UInt32,
                         maximumSamples: UInt64) throws -> (samples: UInt64, duration: UInt64) {
        var cursor = input
        let versionFlags = try cursor.uint32()
        let flags = versionFlags & 0x00ff_ffff
        guard versionFlags >> 24 <= 1, flags & ~UInt32(0x000f05) == 0,
              flags & 0x000004 == 0 || flags & 0x000400 == 0 else {
            throw HLSVideoDownloadError.invalidFragment
        }
        let count = UInt64(try cursor.uint32())
        guard count > 0 else { throw HLSVideoDownloadError.unsupportedContainer }
        guard count <= maximumSamples else { throw HLSVideoDownloadError.invalidFragment }
        if flags & 0x000001 != 0 { try cursor.skip(4) }
        if flags & 0x000004 != 0 { try cursor.skip(4) }
        let fields = [UInt32(0x100), 0x200, 0x400, 0x800].filter { flags & $0 != 0 }.count
        let stride = fields * 4
        let tableBytes = try Self.multiply(count, UInt64(stride))
        guard tableBytes == UInt64(cursor.remaining) else { throw HLSVideoDownloadError.invalidFragment }
        if flags & 0x000100 == 0 {
            guard defaultDuration > 0 else { throw HLSVideoDownloadError.invalidFragment }
            return (count, try Self.multiply(count, UInt64(defaultDuration)))
        }
        var duration: UInt64 = 0
        // The bounded metadata table proves this conversion and loop are small.
        for index in 0..<Int(count) {
            if index % 1_024 == 0 { try Task.checkCancellation() }
            let value = try cursor.uint32()
            guard value > 0 else { throw HLSVideoDownloadError.invalidFragment }
            duration = try Self.add(duration, UInt64(value))
            try cursor.skip(stride - 4) // Size, flags and CTS never change decode duration.
        }
        return (count, duration)
    }

    private static func add(_ lhs: UInt64, _ rhs: UInt64) throws -> UInt64 {
        let result = lhs.addingReportingOverflow(rhs)
        guard !result.overflow else { throw HLSVideoDownloadError.invalidFragment }
        return result.partialValue
    }

    private static func multiply(_ lhs: UInt64, _ rhs: UInt64) throws -> UInt64 {
        let result = lhs.multipliedReportingOverflow(by: rhs)
        guard !result.overflow else { throw HLSVideoDownloadError.invalidFragment }
        return result.partialValue
    }

    private struct Box {
        let type: String
        let payload: Range<Int>
    }

    private struct Metadata {
        let data: Data
        private var visited = 0

        init(data: Data) { self.data = data }

        func cursor(for box: Box) -> Cursor {
            Cursor(data: data, position: box.payload.lowerBound, end: box.payload.upperBound)
        }

        mutating func children(in range: Range<Int>) throws -> [Box] {
            var cursor = Cursor(data: data, position: range.lowerBound, end: range.upperBound)
            var boxes: [Box] = []
            while cursor.remaining > 0 {
                guard visited < 10_000 else { throw HLSVideoDownloadError.invalidFragment }
                visited += 1
                let start = cursor.position
                let size32 = try cursor.uint32()
                let rawType = try cursor.uint32()
                let type = String(decoding: [UInt8(truncatingIfNeeded: rawType >> 24),
                    UInt8(truncatingIfNeeded: rawType >> 16), UInt8(truncatingIfNeeded: rawType >> 8),
                    UInt8(truncatingIfNeeded: rawType)], as: UTF8.self)
                var size = UInt64(size32)
                if size32 == 1 { size = try cursor.uint64() }
                else if size32 == 0 { size = UInt64(range.upperBound - start) }
                guard size >= UInt64(cursor.position - start), size <= UInt64(range.upperBound - start) else {
                    throw HLSVideoDownloadError.invalidFragment
                }
                let end = start + Int(size)
                boxes.append(Box(type: type, payload: cursor.position..<end))
                try cursor.skip(end - cursor.position)
            }
            return boxes
        }
    }

    private struct Cursor {
        let data: Data
        var position: Int
        let end: Int
        var remaining: Int { end - position }

        mutating func uint32() throws -> UInt32 {
            guard remaining >= 4 else { throw HLSVideoDownloadError.invalidFragment }
            let value = data[position..<(position + 4)].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            position += 4
            return value
        }

        mutating func uint64() throws -> UInt64 {
            let high = UInt64(try uint32())
            return (high << 32) | UInt64(try uint32())
        }

        mutating func skip(_ count: Int) throws {
            guard count >= 0, count <= remaining else { throw HLSVideoDownloadError.invalidFragment }
            position += count
        }
    }
}

/// Serialize starting and cancelling the native export. Calling cancel before
/// exportAsynchronously starts must not accidentally start new work afterward.
private final class HLSExportOperation: @unchecked Sendable {
    private let export: AVAssetExportSession
    private let lock = NSLock()
    private var cancelled = false

    init(_ export: AVAssetExportSession) { self.export = export }

    func start(_ continuation: CheckedContinuation<Void, Error>) {
        lock.lock()
        guard !cancelled else {
            lock.unlock()
            continuation.resume(throwing: CancellationError())
            return
        }
        export.exportAsynchronously { [export] in
            switch export.status {
            case .completed: continuation.resume()
            case .cancelled: continuation.resume(throwing: CancellationError())
            default: continuation.resume(throwing: HLSVideoDownloadError.exportFailed)
            }
        }
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        cancelled = true
        export.cancelExport()
        lock.unlock()
    }
}

/// A single sequential response writes directly to disk. The response byte
/// bound applies while data arrives, including chunked/unknown-length replies.
private final class HLSHTTPClient: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    enum Source {
        case hls(HLSDownloadPolicy.Source)
        case youTube(String, checkedURL: URL?, usesMobileHeaders: Bool)
        case reddit(String)
        case instagram

        var referrer: String {
            switch self {
            case .hls(let source): return source.referer
            case .youTube(_, _, let usesMobileHeaders):
                return usesMobileHeaders ? YouTubeDiscovery.mobileReferer : YouTubeDiscovery.watchReferer
            case .reddit: return "https://www.reddit.com/"
            case .instagram: return "https://www.instagram.com/"
            }
        }

        var userAgent: String? {
            if case .youTube(_, _, true) = self { return YouTubeDiscovery.mobileUserAgent }
            return nil
        }

        var fullFile: Bool {
            if case .hls = self { return false }
            return true
        }
    }

    private let source: Source
    struct Response {
        let responseURL: URL
        let byteCount: Int64
    }

    private final class RequestState {
        let task: URLSessionDataTask
        let file: FileHandle
        let destination: URL
        let maximumBytes: Int64
        let range: HLSByteRange?
        let progress: @Sendable (Int64) -> Void
        let continuation: CheckedContinuation<Response, Error>
        var response: HTTPURLResponse?
        var received: Int64 = 0
        var expected: Int64 = -1
        var redirects = 0

        init(task: URLSessionDataTask, file: FileHandle, destination: URL,
             maximumBytes: Int64, range: HLSByteRange?, progress: @escaping @Sendable (Int64) -> Void,
             continuation: CheckedContinuation<Response, Error>) {
            self.task = task; self.file = file; self.destination = destination
            self.maximumBytes = maximumBytes; self.range = range
            self.progress = progress; self.continuation = continuation
        }
    }

    private let lock = NSLock()
    private var session: URLSession!
    private var current: RequestState?
    private var cancelled = false

    init(configuration: URLSessionConfiguration, source: Source) {
        self.source = source
        super.init()
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.httpAdditionalHeaders = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = source.fullFile ? 1_800 : 90
        configuration.httpMaximumConnectionsPerHost = 1
        configuration.waitsForConnectivity = false
        let queue = OperationQueue()
        queue.name = "DylanHLSResponse"
        queue.maxConcurrentOperationCount = 1
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
    }

    private func accepts(_ url: URL) -> Bool {
        switch source {
        case .hls(let scope): return HLSDownloadPolicy.isTrustedResourceURL(url, source: scope)
        case .youTube(_, let checkedURL, let usesMobileHeaders):
            guard let checkedURL else { return YouTubeDiscovery.isDownloadURL(url) }
            return usesMobileHeaders ? YouTubeDiscovery.isSameMobileFile(url, as: checkedURL) : url == checkedURL
        case .reddit(let id):
            return RedditPostDiscovery.videoID(for: url) == id
                && (RedditPostDiscovery.isManifestURL(url) || RedditPostDiscovery.isTrackURL(url))
        case .instagram: return InstagramPostDiscovery.completeMediaURL(url.absoluteString) == url
        }
    }

    func fetch(_ resource: HLSResource, to destination: URL, maximumBytes: Int64,
               progress: @escaping @Sendable (Int64) -> Void) async throws -> Response {
        guard accepts(resource.url) else { throw HLSPlaylistError.untrustedURL }
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
            do {
                var request = URLRequest(url: resource.url, cachePolicy: .reloadIgnoringLocalCacheData)
                request.httpShouldHandleCookies = false
                request.setValue(source.referrer, forHTTPHeaderField: "Referer")
                request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
                request.setValue("*/*", forHTTPHeaderField: "Accept")
                if let userAgent = source.userAgent { request.setValue(userAgent, forHTTPHeaderField: "User-Agent") }
                if let range = resource.byteRange {
                    guard range.length > 0, range.offset >= 0,
                          range.length <= maximumBytes,
                          range.offset <= Int64.max - range.length else { throw HLSVideoDownloadError.tooLarge }
                    request.setValue("bytes=\(range.offset)-\(range.offset + range.length - 1)", forHTTPHeaderField: "Range")
                }
                guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
                    throw DownloaderError.storageUnavailable
                }
                let file = try FileHandle(forWritingTo: destination)
                lock.lock()
                guard !cancelled, current == nil else {
                    lock.unlock()
                    try? file.close()
                    try? FileManager.default.removeItem(at: destination)
                    continuation.resume(throwing: CancellationError())
                    return
                }
                let task = session.dataTask(with: request)
                current = RequestState(task: task, file: file, destination: destination,
                                       maximumBytes: maximumBytes, range: resource.byteRange,
                                       progress: progress, continuation: continuation)
                lock.unlock()
                task.resume()
            } catch { continuation.resume(throwing: error) }
        }
    }

    func cancel() {
        lock.lock(); cancelled = true; lock.unlock()
        finish(.failure(CancellationError()))
    }

    func close() {
        cancel()
        session.invalidateAndCancel()
    }

    private func finish(_ result: Result<Response, Error>) {
        lock.lock()
        guard let state = current else { lock.unlock(); return }
        current = nil
        var final = result
        do { try state.file.close() }
        catch { final = .failure(error) }
        lock.unlock()
        if case .failure = final {
            state.task.cancel()
            try? FileManager.default.removeItem(at: state.destination)
        }
        state.continuation.resume(with: final)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        do {
            lock.lock()
            guard let state = current, state.task === dataTask else {
                lock.unlock(); completionHandler(.cancel); return
            }
            defer { lock.unlock() }
            guard let response = response as? HTTPURLResponse, let url = response.url,
                  accepts(url) else { throw HLSVideoDownloadError.invalidResponse }
            if response.statusCode == 401 || response.statusCode == 403 {
                if case .youTube = source { throw YouTubeDiscoveryError.fileAccessDenied }
                if case .reddit = source { throw RedditDiscoveryError.unavailable }
                throw DownloaderError.authenticationRequired
            }
            guard response.statusCode == (state.range == nil ? 200 : 206) else {
                if !(200...299).contains(response.statusCode) { throw DownloaderError.httpStatus(response.statusCode) }
                throw HLSVideoDownloadError.invalidResponse
            }
            let mime = DownloadPolicy.mime(response.mimeType)
            if case .instagram = source {
                guard mime.isEmpty || mime.hasPrefix("image/") ||
                      ["audio/mp4", "audio/x-m4a", "video/mp4", "application/octet-stream"].contains(mime) else {
                    throw HLSVideoDownloadError.invalidResponse
                }
            } else if mime == "text/html" || mime == "application/xhtml+xml" || mime.hasPrefix("image/") {
                throw HLSVideoDownloadError.invalidResponse
            }
            if source.fullFile, response.value(forHTTPHeaderField: "Content-Range") != nil {
                throw HLSVideoDownloadError.invalidResponse
            }
            if case .youTube(let expectedMIME, _, _) = source, mime != expectedMIME && mime != "application/octet-stream" {
                throw HLSVideoDownloadError.invalidResponse
            }
            if case .reddit = source {
                let allowed = RedditPostDiscovery.isManifestURL(url)
                    ? ["application/dash+xml", "application/xml", "text/xml", "application/octet-stream"]
                    : ["video/mp4", "audio/mp4", "application/octet-stream"]
                guard allowed.contains(mime) else { throw HLSVideoDownloadError.invalidResponse }
            }
            if let range = state.range {
                let expected = "bytes \(range.offset)-\(range.offset + range.length - 1)/"
                guard let header = response.value(forHTTPHeaderField: "Content-Range"), header.hasPrefix(expected) else {
                    throw HLSVideoDownloadError.invalidResponse
                }
                let total = String(header.dropFirst(expected.count))
                guard total == "*" || (total.utf8.allSatisfy { (48...57).contains($0) } &&
                    Int64(total).map { $0 >= range.offset + range.length } == true) else {
                    throw HLSVideoDownloadError.invalidResponse
                }
                state.expected = range.length
            } else { state.expected = response.expectedContentLength }
            guard state.expected <= state.maximumBytes else { throw HLSVideoDownloadError.tooLarge }
            state.response = response
            completionHandler(.allow)
        } catch {
            completionHandler(.cancel)
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        do {
            lock.lock()
            guard let state = current, state.task === dataTask else { lock.unlock(); return }
            let bytes: Int64
            do {
                guard state.response != nil, Int64(data.count) <= state.maximumBytes - state.received else {
                    throw HLSVideoDownloadError.tooLarge
                }
                if state.expected >= 0, Int64(data.count) > state.expected - state.received {
                    throw HLSVideoDownloadError.invalidResponse
                }
                try state.file.write(contentsOf: data)
                state.received += Int64(data.count)
                bytes = state.received
            } catch { lock.unlock(); throw error }
            let progress = state.progress
            lock.unlock()
            progress(bytes)
        } catch { finish(.failure(error)) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        guard let state = current, state.task === task else { lock.unlock(); return }
        let result: Result<Response, Error>
        if let error { result = .failure(error) }
        else if let url = state.response?.url, state.received > 0,
                state.expected < 0 || state.received == state.expected {
            result = .success(Response(responseURL: url, byteCount: state.received))
        } else { result = .failure(HLSVideoDownloadError.invalidResponse) }
        lock.unlock()
        finish(result)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        lock.lock()
        guard let state = current, state.task === task else { lock.unlock(); completionHandler(nil); return }
        state.redirects += 1
        let allowed = state.redirects <= 5 && request.url.map(accepts) == true
        let range = state.range
        lock.unlock()
        guard allowed else {
            completionHandler(nil)
            finish(.failure(HLSVideoDownloadError.redirectRejected))
            return
        }
        var clean = request
        clean.httpShouldHandleCookies = false
        for header in ["Cookie", "Authorization", "Proxy-Authorization"] { clean.setValue(nil, forHTTPHeaderField: header) }
        clean.setValue(source.referrer, forHTTPHeaderField: "Referer")
        clean.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if let userAgent = source.userAgent { clean.setValue(userAgent, forHTTPHeaderField: "User-Agent") }
        if let range {
            clean.setValue("bytes=\(range.offset)-\(range.offset + range.length - 1)", forHTTPHeaderField: "Range")
        }
        completionHandler(clean)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            completionHandler(.performDefaultHandling, nil)
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            finish(.failure(DownloaderError.authenticationRequired))
        }
    }
}
