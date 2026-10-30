import Foundation
import AVFoundation

enum HLSVideoDownloadError: LocalizedError {
    case unsupportedContainer, invalidResponse, invalidFragment, incompleteMedia
    case missingAudio, audioNotExposed, exportUnavailable, exportFailed, tooLarge, insufficientSpace
    case redirectRejected, cancelled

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

/// A foreground, exact-post HLS VOD transfer. The browser supplies only the
/// selected manifest URL. Requests have no cookie or credential store, and no
/// page script, browser session, or website response is executed here.
enum HLSVideoDownload {
    private static let maximumTotalBytes: Int64 = 1_073_741_824
    private static let maximumFragmentBytes: Int64 = 268_435_456
    private static let maximumManifestBytes: Int64 = 1_048_576

    static func download(candidate: MediaCandidate, directory: URL,
                         progress: @escaping @Sendable (Int64, Int64) -> Void) async throws -> URL {
        try await download(candidate: candidate, directory: directory, progress: progress,
                           configuration: .ephemeral)
    }

    /// The configuration seam exists for native fixture URLProtocol tests.
    /// Even an injected configuration has cookies, credentials and caches off.
    static func download(candidate: MediaCandidate, directory: URL,
                         progress: @escaping @Sendable (Int64, Int64) -> Void,
                         configuration: URLSessionConfiguration) async throws -> URL {
        guard HLSDownloadPolicy.canDownload(candidate) else { throw HLSVideoDownloadError.unsupportedContainer }
        try Task.checkCancellation()
        let workspace = directory.appendingPathComponent("HLS-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let output = directory.appendingPathComponent("X-video-" + UUID().uuidString + ".mp4")
        let client = HLSHTTPClient(configuration: configuration)
        defer {
            client.close()
            try? FileManager.default.removeItem(at: workspace)
        }
        do {
            return try await withTaskCancellationHandler(operation: {
                let coordinator = HLSAssemblyCoordinator(client: client, workspace: workspace,
                                                          progress: progress)
                let selection = try await coordinator.select(candidate.url)
                guard selection.video.initialization != nil,
                      selection.audio.map({ $0.initialization != nil }) ?? true else {
                    throw HLSVideoDownloadError.unsupportedContainer
                }
                let video = try await coordinator.assemble(selection.video, name: "video")
                let audio: URL?
                if let playlist = selection.audio {
                    audio = try await coordinator.assemble(playlist, name: "audio")
                } else { audio = nil }
                try Task.checkCancellation()
                try await mux(video: video, audio: audio, selection: selection, output: output)
                try Task.checkCancellation()
                return output
            }, onCancel: { client.cancel() })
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
        let client: HLSHTTPClient
        let workspace: URL
        let progress: @Sendable (Int64, Int64) -> Void
        var totalBytes: Int64 = 0
        var manifestCount = 0
        var visited: Set<URL> = []

        init(client: HLSHTTPClient, workspace: URL,
             progress: @escaping @Sendable (Int64, Int64) -> Void) {
            self.client = client
            self.workspace = workspace
            self.progress = progress
        }

        func playlist(_ url: URL) async throws -> HLSPlaylist {
            try Task.checkCancellation()
            guard manifestCount < 8, visited.insert(url).inserted else {
                throw HLSPlaylistError.invalidManifest("The playlist contains a loop or too many nested playlists.")
            }
            manifestCount += 1
            let path = workspace.appendingPathComponent("manifest-\(manifestCount).m3u8")
            let fetched = try await client.fetch(HLSResource(url: url, byteRange: nil), to: path,
                                                maximumBytes: maximumManifestBytes) { _ in }
            defer { try? FileManager.default.removeItem(at: path) }
            // Relative URLs are resolved against the actual final response URL.
            return try HLSPlaylist.parse(Data(contentsOf: path), url: fetched.responseURL)
        }

        func select(_ initialURL: URL) async throws -> Selection {
            var current = initialURL
            var audioURL: URL?
            var requiresAudio = false
            var allowsSilentVideo = false
            for _ in 0..<4 {
                switch try await playlist(current) {
                case .master(let master):
                    let variant = try master.preferredVariant()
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
                    let audio: HLSMediaPlaylist?
                    if let audioURL {
                        guard case .media(let result) = try await playlist(audioURL) else {
                            throw HLSPlaylistError.unsupported("The selected audio track is not a complete media playlist.")
                        }
                        guard abs(video.duration - result.duration) <= durationTolerance(video.duration) else {
                            throw HLSVideoDownloadError.incompleteMedia
                        }
                        audio = result
                    } else { audio = nil }
                    return Selection(video: video, audio: audio, requiresAudio: requiresAudio,
                                     allowsSilentVideo: allowsSilentVideo && !requiresAudio)
                }
            }
            throw HLSPlaylistError.unsupported("The stream has too many nested playlists.")
        }

        func assemble(_ playlist: HLSMediaPlaylist, name: String) async throws -> URL {
            guard let initialization = playlist.initialization else { throw HLSVideoDownloadError.unsupportedContainer }
            let output = workspace.appendingPathComponent(name + ".mp4")
            guard FileManager.default.createFile(atPath: output.path, contents: nil) else {
                throw DownloaderError.storageUnavailable
            }
            let destination = try FileHandle(forWritingTo: output)
            defer { try? destination.close() }
            let resources = [initialization] + playlist.segments.map(\.resource)
            for (index, resource) in resources.enumerated() {
                try Task.checkCancellation()
                let remaining = maximumTotalBytes - totalBytes
                guard remaining > 0 else { throw HLSVideoDownloadError.tooLarge }
                let temporary = workspace.appendingPathComponent("piece-" + UUID().uuidString)
                defer { try? FileManager.default.removeItem(at: temporary) }
                let priorBytes = totalBytes
                let fetched = try await client.fetch(resource, to: temporary,
                                                    maximumBytes: min(maximumFragmentBytes, remaining)) { count in
                    self.progress(priorBytes + count, -1)
                }
                try validateFragment(at: temporary, initialization: index == 0)
                totalBytes += fetched.byteCount
                try requireStorage(at: workspace, additionalBytes: max(fetched.byteCount * 2, totalBytes + 1_048_576))
                let source = try FileHandle(forReadingFrom: temporary)
                defer { try? source.close() }
                while let chunk = try source.read(upToCount: 65_536), !chunk.isEmpty {
                    try Task.checkCancellation()
                    try destination.write(contentsOf: chunk)
                }
                try source.close()
                try FileManager.default.removeItem(at: temporary)
            }
            try destination.synchronize()
            return output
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

    /// Recognize complete ISO-BMFF top-level boxes before concatenating. An HTML
    /// error, TS segment, truncated box or standalone movie cannot masquerade
    /// as one successfully downloaded video fragment.
    private static func validateFragment(at url: URL, initialization: Bool) throws {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let length = try file.seekToEnd()
        try file.seek(toOffset: 0)
        var offset: UInt64 = 0
        var types: Set<String> = []
        var count = 0
        while offset < length {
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
            guard size >= headerSize, size <= length - offset else { throw HLSVideoDownloadError.invalidFragment }
            types.insert(type)
            offset += size
            try file.seek(toOffset: offset)
        }
        if initialization {
            guard types.contains("ftyp"), types.contains("moov"), !types.contains("moof") else {
                throw HLSVideoDownloadError.invalidFragment
            }
        } else {
            guard types.contains("moof"), types.contains("mdat"), !types.contains("moov") else {
                throw HLSVideoDownloadError.invalidFragment
            }
        }
    }

    private struct TrackInfo {
        let track: AVAssetTrack
        let range: CMTimeRange
        let transform: CGAffineTransform
        let size: CGSize
    }

    private static func videoInfo(_ asset: AVAsset, expectedDuration: Double) async throws -> TrackInfo {
        let protected = try await asset.load(.hasProtectedContent)
        guard !protected else { throw HLSPlaylistError.encrypted }
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard tracks.count == 1, let track = tracks.first else { throw HLSVideoDownloadError.incompleteMedia }
        let range = try await track.load(.timeRange)
        let seconds = CMTimeGetSeconds(range.duration)
        guard CMTimeGetSeconds(range.start).isFinite, seconds.isFinite, seconds > 0,
              abs(seconds - expectedDuration) <= durationTolerance(expectedDuration) else {
            throw HLSVideoDownloadError.incompleteMedia
        }
        let size = try await track.load(.naturalSize)
        guard size.width > 0, size.height > 0 else { throw HLSVideoDownloadError.incompleteMedia }
        return TrackInfo(track: track, range: range,
                         transform: try await track.load(.preferredTransform), size: size)
    }

    private static func mux(video: URL, audio: URL?, selection: Selection, output: URL) async throws {
        let videoAsset = AVURLAsset(url: video)
        let sourceVideoInfo = try await self.videoInfo(videoAsset, expectedDuration: selection.video.duration)
        let audioAsset = audio.map { AVURLAsset(url: $0) } ?? videoAsset
        let audioProtected = try await audioAsset.load(.hasProtectedContent)
        guard !audioProtected else { throw HLSPlaylistError.encrypted }
        let audioTracks = try await audioAsset.loadTracks(withMediaType: .audio)
        guard audioTracks.count <= 1 else { throw HLSVideoDownloadError.unsupportedContainer }
        if selection.requiresAudio && audioTracks.isEmpty { throw HLSVideoDownloadError.missingAudio }
        if audioTracks.isEmpty && !selection.allowsSilentVideo { throw HLSVideoDownloadError.audioNotExposed }
        let audioTrack = audioTracks.first
        let audioRange: CMTimeRange?
        if let audioTrack {
            let range = try await audioTrack.load(.timeRange)
            let expected = selection.audio?.duration ?? selection.video.duration
            let seconds = CMTimeGetSeconds(range.duration)
            guard CMTimeGetSeconds(range.start).isFinite, seconds.isFinite, seconds > 0,
                  abs(seconds - expected) <= durationTolerance(expected) else {
                throw HLSVideoDownloadError.incompleteMedia
            }
            audioRange = range
        } else { audioRange = nil }
        if let audioRange {
            let startDifference = abs(CMTimeGetSeconds(CMTimeSubtract(audioRange.start, sourceVideoInfo.range.start)))
            guard startDifference <= durationTolerance(selection.video.duration) else {
                throw HLSVideoDownloadError.incompleteMedia
            }
        }
        let origin = audioRange.map { CMTimeMinimum(sourceVideoInfo.range.start, $0.start) } ?? sourceVideoInfo.range.start
        let composition = AVMutableComposition()
        guard let outputVideo = composition.addMutableTrack(withMediaType: .video,
                                                            preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw HLSVideoDownloadError.exportUnavailable
        }
        try outputVideo.insertTimeRange(sourceVideoInfo.range, of: sourceVideoInfo.track,
                                        at: CMTimeSubtract(sourceVideoInfo.range.start, origin))
        outputVideo.preferredTransform = sourceVideoInfo.transform
        if let audioTrack, let audioRange {
            guard let outputAudio = composition.addMutableTrack(withMediaType: .audio,
                                                                preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw HLSVideoDownloadError.exportUnavailable
            }
            try outputAudio.insertTimeRange(audioRange, of: audioTrack,
                                            at: CMTimeSubtract(audioRange.start, origin))
        }
        try Task.checkCancellation()
        try requireStorage(at: output.deletingLastPathComponent(), additionalBytes: fileSize(video) + (audio.map(fileSize) ?? 0) + 1_048_576)
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough),
              export.supportedFileTypes.contains(.mp4) else { throw HLSVideoDownloadError.exportUnavailable }
        export.outputURL = output
        export.outputFileType = .mp4
        export.shouldOptimizeForNetworkUse = true
        let operation = HLSExportOperation(export)
        try await withTaskCancellationHandler(operation: {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                operation.start(continuation)
            }
        }, onCancel: { operation.cancel() })
        try Task.checkCancellation()
        let finished = AVURLAsset(url: output)
        let finalVideo = try await self.videoInfo(finished, expectedDuration: selection.video.duration)
        let finalAudio = try await finished.loadTracks(withMediaType: .audio)
        let finalDuration = CMTimeGetSeconds(try await finished.load(.duration))
        if let originalRange = audioRange, let outputAudio = finalAudio.first {
            let outputRange = try await outputAudio.load(.timeRange)
            guard abs(CMTimeGetSeconds(outputRange.duration) - CMTimeGetSeconds(originalRange.duration)) <= 0.1,
                  abs(CMTimeGetSeconds(outputRange.start) - CMTimeGetSeconds(CMTimeSubtract(originalRange.start, origin))) <= 0.1 else {
                throw HLSVideoDownloadError.incompleteMedia
            }
        }
        let expectedDuration = max(selection.video.duration, selection.audio?.duration ?? selection.video.duration)
        guard fileSize(output) > 0, finalVideo.size == sourceVideoInfo.size,
              finalAudio.count == audioTracks.count, finalDuration.isFinite,
              abs(finalDuration - CMTimeGetSeconds(composition.duration)) <= 0.1,
              abs(finalDuration - expectedDuration) <= durationTolerance(expectedDuration) else {
            throw HLSVideoDownloadError.incompleteMedia
        }
    }

    private static func fileSize(_ url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.int64Value ?? 0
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

    init(configuration: URLSessionConfiguration) {
        super.init()
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.httpAdditionalHeaders = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 90
        configuration.httpMaximumConnectionsPerHost = 1
        configuration.waitsForConnectivity = false
        let queue = OperationQueue()
        queue.name = "DylanHLSResponse"
        queue.maxConcurrentOperationCount = 1
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
    }

    func fetch(_ resource: HLSResource, to destination: URL, maximumBytes: Int64,
               progress: @escaping @Sendable (Int64) -> Void) async throws -> Response {
        guard HLSDownloadPolicy.isTrustedResourceURL(resource.url) else { throw HLSPlaylistError.untrustedURL }
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
            do {
                var request = URLRequest(url: resource.url, cachePolicy: .reloadIgnoringLocalCacheData)
                request.httpShouldHandleCookies = false
                request.setValue("https://x.com/", forHTTPHeaderField: "Referer")
                request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
                request.setValue("*/*", forHTTPHeaderField: "Accept")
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
                  HLSDownloadPolicy.isTrustedResourceURL(url) else { throw HLSVideoDownloadError.invalidResponse }
            if response.statusCode == 401 || response.statusCode == 403 { throw DownloaderError.authenticationRequired }
            guard response.statusCode == (state.range == nil ? 200 : 206) else {
                if !(200...299).contains(response.statusCode) { throw DownloaderError.httpStatus(response.statusCode) }
                throw HLSVideoDownloadError.invalidResponse
            }
            let mime = DownloadPolicy.mime(response.mimeType)
            guard mime != "text/html", mime != "application/xhtml+xml", !mime.hasPrefix("image/") else {
                throw HLSVideoDownloadError.invalidResponse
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
        let allowed = state.redirects <= 5 && request.url.map(HLSDownloadPolicy.isTrustedResourceURL) == true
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
        clean.setValue("https://x.com/", forHTTPHeaderField: "Referer")
        clean.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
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
