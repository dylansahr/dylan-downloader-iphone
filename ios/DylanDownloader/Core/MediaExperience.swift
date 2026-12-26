import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

extension MediaCandidate {
    var xOriginalPhotoURL: URL? {
        guard kind == .image, isCover != true, !isAnimation else { return nil }
        return XPostDiscovery.photoVariantURL(for: url, size: "orig")
    }
    var previewImageURL: URL? {
        if let previewURL { return previewURL }
        guard kind == .image else { return nil }
        if isCover != true, !isAnimation,
           let thumbnail = XPostDiscovery.photoVariantURL(for: url, size: "small") { return thumbnail }
        return url
    }
    func isMissingXPhotoOriginal(_ response: URLResponse?) -> Bool {
        guard let http = response as? HTTPURLResponse, http.statusCode == 404 || http.statusCode == 410,
              let original = xOriginalPhotoURL, original != url else { return false }
        return http.url == original
    }
    var canAssembleVideo: Bool { HLSDownloadPolicy.canDownload(self) || RedditPostDiscovery.canDownloadVideo(self) }
    var needsMediaAssembly: Bool { pixivAnimation != nil || youTubeTracks != nil || canAssembleVideo || isInstagramMusicVideo }
    var isInstagramMusicVideo: Bool { kind == .video && instagramPostMusic != nil }
    var canSaveWithInstagramMusic: Bool {
        kind == .image && !isAnimation && isCover != true && instagramPostMusic.map {
            InstagramPostDiscovery.acceptsMusic($0, for: url, on: sourcePageURL)
        } == true
    }
    var instagramMusicVideo: MediaCandidate? {
        guard canSaveWithInstagramMusic else { return nil }
        var video = self
        video.kind = .video
        video.mimeType = "video/mp4"
        video.title += " with music"
        video.byteCount = nil
        return video
    }
    var isDownloadable: Bool { kind != .stream || canAssembleVideo }
    var isAnimation: Bool {
        animated == true || XPostDiscovery.isGIFVideoURL(url) ||
            url.pathExtension.lowercased() == "gif" || DownloadPolicy.mime(mimeType) == "image/gif"
    }
    var canConvertToGIF: Bool { kind == .video || canAssembleVideo }
    var isOriginalGIF: Bool {
        guard kind == .image, isCover != true else { return false }
        let mime = DownloadPolicy.mime(mimeType)
        return url.pathExtension.lowercased() == "gif" && (mime.isEmpty || mime == "image/gif")
            || url.pathExtension.isEmpty && mime == "image/gif"
    }
    var canSaveAsGIF: Bool { canConvertToGIF || isOriginalGIF || pixivAnimation != nil }
    var isVideoAnimation: Bool { isAnimation && canConvertToGIF }
    var savesAsGIFByDefault: Bool { isOriginalGIF || isVideoAnimation || pixivAnimation != nil }
    var animationFileFormat: String { canAssembleVideo ? "MP4" : formatLabel }
    var originalSaveTitle: String {
        if pixivAnimation != nil { return "Create GIF and save to Photos" }
        return isVideoAnimation ? "Save video to Photos" : "Save to Photos"
    }
    var defaultSaveTitle: String { savesAsGIFByDefault ? "Save GIF" : originalSaveTitle }
    var gifSaveTitle: String { pixivAnimation != nil ? "Create GIF" : (isVideoAnimation ? "Save as GIF" : "Convert video to GIF · no audio") }
    var combinedGIFSaveTitle: String { "Save video + GIF" }
    var choiceSubtitle: String {
        if let animation = pixivAnimation { return "\(animation.frames.count) frames · GIF conversion" }
        if savesAsGIFByDefault { return quality?.compactLabel ?? "Original quality" }
        if RedditPostDiscovery.canDownloadVideo(self) { return "Video · MP4" }
        if HLSDownloadPolicy.source(for: self) == .xVideos {
            let resolution = quality?.compactLabel ?? "Stream"
            return resolution + (canAssembleVideo ? " · MP4 stream" : " · Stream unavailable to save")
        }
        if xOriginalPhotoURL != nil { return "Highest available quality" }
        if sourcePageURL.flatMap({ JoyReactorPostDiscovery.postID(for: $0) }) != nil {
            return quality?.compactLabel ?? "Source file from this post"
        }
        return quality?.compactLabel ?? "Original quality"
    }
    /// A cover is an optional second asset, never evidence that a video exists.
    var coverCandidate: MediaCandidate? {
        guard canConvertToGIF, let previewURL,
              let safe = Self.checkedPreview(previewURL.absoluteString),
              safe.port == nil || safe.port == 443,
              ![.video, .audio, .stream].contains(MediaDiscovery.kind(for: safe)) else { return nil }
        return MediaCandidate(url: safe, title: title + " · cover image", kind: .image,
                              sourcePageURL: sourcePageURL, isCover: true)
    }
    /// Original assets keep their order and priority. Optional covers are
    /// separate photos; repeated posters are offered once and never crowd out originals.
    static func selectableAssets(in candidates: [MediaCandidate]) -> [MediaCandidate] {
        var assets = candidates
        var seen = Set(candidates.map(\.id))
        for candidate in candidates {
            guard assets.count < DownloadPolicy.maximumCandidates else { break }
            if let cover = candidate.coverCandidate, seen.insert(cover.id).inserted { assets.append(cover) }
        }
        return assets
    }
    static func checkedPreview(_ raw: String?) -> URL? {
        guard let raw, let url = try? MediaDiscovery.validatedURL(raw), url.scheme == "https",
              ![.video, .stream, .audio].contains(MediaDiscovery.kind(for: url)),
              !MediaDiscovery.isPageLoadingGIF(url) else { return nil }
        return url
    }
}

/// Short-lived public response data only; no cookies or persisted account state.
actor XPostResponseCache {
    static let shared = XPostResponseCache()
    private var entries: [String: (Date, Data)] = [:]
    func value(for id: String, now: Date = Date()) -> Data? {
        entries = entries.filter { now.timeIntervalSince($0.value.0) < 15 }
        return entries[id]?.1
    }
    func insert(_ data: Data, for id: String, now: Date = Date()) {
        guard data.count <= XPostDiscovery.maximumResponseBytes else { return }
        if entries.count >= 16 { entries.removeAll() }
        entries[id] = (now, data)
    }
}

enum DownloadDiagnostics {
    enum Update: Sendable {
        case step(String)
        case frames(Int, Int?)
        case connection(String)
    }

    struct Timeline: Codable, Sendable {
        private struct Event: Codable, Sendable {
            let milliseconds: Int
            let stage: String
        }

        private let start: Date
        let id: UUID
        private let shareRequest: UUID?
        var networkTaskID: Int?
        private(set) var postURL: URL?
        private var events: [Event] = []
        private var networkStart: Int?
        private var lastByteTime: Int?
        private var firstBytes: Int64 = 0
        private var receivedBytes: Int64 = 0
        private var totalBytes: Int64?
        private var framesDone: Int?
        private var totalFrames: Int?
        private var lastFrameTime: Int?
        private var failure: String?
        private var connection: String?
        private var lastJournalProgress: Int?

        init(shareRequest: UUID? = nil) {
            start = Date()
            id = UUID()
            self.shareRequest = shareRequest
        }

        mutating func apply(_ update: Update) {
            switch update {
            case .step(let stage): record(stage)
            case .frames(let done, let total): countFrames(done, total: total)
            case .connection(let timing): recordConnection(timing)
            }
        }

        var currentStep: String? { events.last?.stage }
        var framesSummary: String? {
            guard let framesDone else { return nil }
            let count = totalFrames.map { "\(framesDone) of \($0)" } ?? "\(framesDone)"
            return "\(count) frames"
        }

        private var elapsed: Int {
            let wallMilliseconds = max(0, min(Date().timeIntervalSince(start) * 1_000, Double(Int32.max)))
            return max(Int(wallMilliseconds), events.last?.milliseconds ?? 0)
        }

        mutating func record(_ stage: String) {
            let event = Event(milliseconds: elapsed, stage: DownloadDiagnostics.summary(stage))
            guard event.stage != currentStep else { return }
            if events.count == 32 { events.remove(at: 1) }
            events.append(event)
            lastJournalProgress = nil
            log(.stage, event.stage, elapsed: event.milliseconds)
        }

        mutating func received(_ bytes: Int64, expected: Int64) {
            if expected > 0 { totalBytes = expected }
            guard bytes > receivedBytes else { return }
            let time = elapsed
            if networkStart == nil {
                networkStart = time
                firstBytes = bytes
            }
            receivedBytes = bytes
            lastByteTime = time
            let total = totalBytes.map { " of \($0)" } ?? ""
            logProgress("\(bytes)\(total) bytes received", at: time, complete: totalBytes == bytes)
        }

        mutating func countFrames(_ done: Int, total: Int? = nil) {
            framesDone = max(0, done)
            totalFrames = total
            lastFrameTime = elapsed
            let expected = total.map { " of \($0)" } ?? ""
            logProgress("\(framesDone ?? 0)\(expected) frames processed", at: elapsed, complete: total == done)
        }

        mutating func recordConnection(_ timing: String) {
            connection = DownloadDiagnostics.summary(timing)
            if let connection { log(.timing, connection, elapsed: elapsed) }
        }

        mutating func recordFailure(_ error: Error) {
            if let error = error as? XPostLookupFailure { identifyPost(error.pageURL) }
            if let error = error as? ArtworkLookupFailure { identifyPost(error.pageURL) }
            recordFailureCode(DownloadDiagnostics.errorCode(error))
        }

        mutating func identifyPost(_ url: URL?) {
            if let link = DiagnosticsJournal.postLink(url) { postURL = link }
        }

        mutating func recordFailureCode(_ code: String) {
            let phase = currentStep ?? "Starting the operation"
            failure = "\(phase) · \(DownloadDiagnostics.summary(code))"
            if let failure { log(.failure, failure, elapsed: elapsed) }
            record("Operation failed")
        }

        mutating func clearFailure() { failure = nil }

        private mutating func logProgress(_ message: String, at time: Int, complete: Bool) {
            if let lastJournalProgress, time - lastJournalProgress < 5_000, !complete { return }
            lastJournalProgress = time
            log(.transfer, message, elapsed: time)
        }

        private func log(_ kind: DiagnosticsJournal.Kind, _ message: String, elapsed: Int) {
            DiagnosticsJournal.record(kind, message, operation: id, shareRequest: shareRequest,
                                      elapsedMilliseconds: elapsed, postURL: kind == .failure ? postURL : nil)
        }

        var activeSummary: String {
            guard let current = events.last else { return "" }
            let now = elapsed
            var lines = ["Current step: \(current.stage) · \(now - current.milliseconds) ms elapsed"]
            if let lastByteTime { lines.append("Last byte update: \(max(0, now - lastByteTime)) ms ago") }
            if let lastFrameTime { lines.append("Last frame update: \(max(0, now - lastFrameTime)) ms ago") }
            return lines.joined(separator: "\n") + "\n"
        }

        var summary: String {
            guard !events.isEmpty else { return "" }
            let steps = events.enumerated().map { index, event in
                let duration = events.indices.contains(index + 1)
                    ? " (\(events[index + 1].milliseconds - event.milliseconds) ms)" : ""
                return "  +\(event.milliseconds) ms  \(event.stage)\(duration)"
            }
            var lines = ["Stage timings:"] + steps
            if let networkStart, let lastByteTime {
                let expected = totalBytes.map { " of \($0)" } ?? ""
                lines.append("Transfer progress: \(receivedBytes)\(expected) bytes · first at +\(networkStart) ms · last at +\(lastByteTime) ms")
                if lastByteTime > networkStart {
                    let rate = Double(receivedBytes - firstBytes) * 1_000 / Double(lastByteTime - networkStart)
                    lines.append("Mean transfer rate: \(String(format: "%.1f", rate / 1_024)) KiB/s")
                }
            }
            if let framesSummary, let lastFrameTime { lines.append("Frame progress: \(framesSummary) at +\(lastFrameTime) ms") }
            if let connection { lines.append("Connection timing: \(connection)") }
            if let failure { lines.append("Failed step and code: \(failure)") }
            return lines.joined(separator: "\n") + "\n"
        }
    }

    static func connectionTiming(_ metrics: URLSessionTaskMetrics) -> String {
        guard let transaction = metrics.transactionMetrics.last else { return "No HTTP transaction timing reported by iOS" }
        func part(_ title: String, _ start: Date?, _ end: Date?) -> String? {
            guard let start, let end, end >= start else { return nil }
            return "\(title) \(Int(end.timeIntervalSince(start) * 1_000)) ms"
        }
        let status = (transaction.response as? HTTPURLResponse).map { "HTTP \($0.statusCode)" }
        let reused = transaction.isReusedConnection ? "Reused connection" : nil
        return [status, part("Total request", transaction.fetchStartDate, transaction.responseEndDate),
                reused, part("DNS", transaction.domainLookupStartDate, transaction.domainLookupEndDate),
                part("Connect", transaction.connectStartDate, transaction.connectEndDate),
                part("TLS", transaction.secureConnectionStartDate, transaction.secureConnectionEndDate),
                part("Server response", transaction.requestEndDate, transaction.responseStartDate),
                part("Response body", transaction.responseStartDate, transaction.responseEndDate),
                "Redirects: \(metrics.redirectCount)"].compactMap { $0 }.joined(separator: " · ")
    }

    static func errorCode(_ error: Error) -> String {
        if let error = error as? XPostLookupFailure { return errorCode(error.underlying) }
        if let error = error as? XEmbedLookupFailure { return errorCode(error.fxEmbed) + " · " + errorCode(error.vxTwitter) }
        let value = error as NSError
        let domain = value.domain.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
            ? String(value.domain.prefix(120)) : "System error"
        let code = "\(domain) \(value.code)"
        if let underlying = value.userInfo[NSUnderlyingErrorKey] as? NSError, underlying !== value {
            let validDomain = underlying.domain.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
            return "\(code) · underlying \(validDomain ? String(underlying.domain.prefix(120)) : "system error") \(underlying.code)"
        }
        return code
    }

    private static func summary(_ message: String) -> String {
        let patterns = [#"(?i)\b[a-z][a-z0-9+.-]*://\S+"#,
                        #"(?i)\b(?:cookie|authorization|session|signature|token|password|secret)\s*[:=].*"#,
                        #"(?:^|\s)/(?:private|var|Users|tmp)/\S+"#]
        let redacted = patterns.reduce(message) { value, pattern in
            value.replacingOccurrences(of: pattern, with: "[redacted]", options: .regularExpression)
        }
        return String(redacted.split(whereSeparator: \.isNewline).joined(separator: " ").prefix(1_500))
    }

    static func report(candidate: MediaCandidate?, sourceURL: URL? = nil, stage: String, bytes: Int64 = 0,
                       expectedBytes: Int64? = nil, status: String? = nil, error: String? = nil,
                       page: PageMediaResult? = nil, timeline: Timeline? = nil,
                       operation: String? = nil, outputFormat: String? = nil, isActive: Bool = false) -> String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "development"
        let build = info["CFBundleVersion"] as? String ?? "unknown"
        let saveFormat = outputFormat.map(summary)
            ?? candidate.map { $0.savesAsGIFByDefault ? "GIF" : $0.animationFileFormat } ?? "No file selected"
        let statusLine = status.map { "Status: \(summary($0))\n" } ?? ""
        let byteLine = expectedBytes.flatMap { $0 > 0 ? " of \($0)" : nil } ?? ""
        let pageHost = (sourceURL?.host ?? candidate?.sourcePageURL?.host).map { "Page host: \($0)\n" } ?? ""
        let post = DiagnosticsJournal.postLink(timeline?.postURL ?? page?.pageURL ?? candidate?.sourcePageURL ?? sourceURL)
        let postLine = (error != nil ? post : nil).map { "Failed post: \($0.absoluteString)\n" } ?? ""
        let observed = page.map { value in
            let blobs = value.candidates.filter { $0.url.scheme == "blob" }.count
            let hls = value.candidates.filter { HLSDownloadPolicy.canDownload($0) }.count
            let files = value.candidates.filter { $0.kind == .video && !$0.isAnimation }.count
            let animations = value.candidates.filter(\.savesAsGIFByDefault).count
            let photos = value.candidates.filter { $0.kind == .image && !$0.savesAsGIFByDefault }.count
            let evidence = value.xDiscovery.map { info in
                "Resource metadata: \(info.resourceAPI); entries=\(info.resourceEntries); master-playlists=\(info.resourceMasters)\n" +
                "Player posters: video=\(info.videoPosters), container=\(info.containerPosters), missing=\(info.missingPosters), ambiguous=\(info.ambiguousPosters)\n" +
                "Video helper: \(info.captureState); master-playlists=\(info.captureMasters)\n"
            } ?? "Resource metadata: not reported by page scanner\n"
            return evidence + "Players detected: \(value.xVideoCount)\nPlayer source state: \(value.xVideoState?.rawValue ?? "unknown")\n" +
                "Observed sources: browser-only=\(blobs), supported-HLS=\(hls), videos=\(files), GIF choices=\(animations), photos=\(photos)\n"
        } ?? ""
        let transfer: String
        if candidate?.pixivAnimation != nil { transfer = "Animate frame archive" }
        else if candidate?.youTubeTracks != nil { transfer = "Download video and audio tracks, then join them" }
        else if let candidate, HLSDownloadPolicy.canDownload(candidate) { transfer = "Assemble HLS" }
        else { transfer = candidate == nil ? "Lookup" : "Download source file" }
        return "Kimiko’s Downloader \(version) (\(build))\nStage: \(stage)\n" +
            statusLine + pageHost + postLine +
            "Source host: \(candidate?.url.host ?? sourceURL?.host ?? "not available")\n" +
            "Default save format: \(saveFormat)\nSource file format: \(candidate?.formatLabel ?? "unknown")\n" +
            "Animation: \(candidate.map { $0.isAnimation ? "yes" : "no" } ?? "unknown")\n" +
            "Transfer: \(operation.map(summary) ?? transfer)\n" + observed + "Bytes received: \(max(0, bytes))\(byteLine)\n" +
            "Error: \(error.map(summary) ?? "None")\n" + (timeline?.summary ?? "") +
            (isActive ? (timeline?.activeSummary ?? "") : "") +
            "Failed post links omit tracking parameters. Reports exclude media URLs, cookies, credentials and page content."
    }
}

#if canImport(UIKit)
import UIKit
import ImageIO
import AVFoundation

struct MediaPreviewSource: Hashable, Sendable {
    let poster: URL?
    let video: URL?
    let referer: String?

    init(_ candidate: MediaCandidate, localVideo: URL? = nil, allowRemoteVideo: Bool = true) {
        poster = candidate.previewImageURL
        referer = MediaFileSize.refererOrigin(for: candidate)
        let address = localVideo ?? candidate.url
        video = (candidate.kind == .video || localVideo != nil && candidate.canAssembleVideo)
            && ["mp4", "m4v", "mov"].contains(address.pathExtension.lowercased())
            && (localVideo?.isFileURL == true || allowRemoteVideo && candidate.youTubeTracks == nil && address.scheme == "https")
            ? address : nil
    }
}

/// Downsample static previews; never decode an entire full-resolution animation.
actor MediaPreviewLoader {
    static let shared = MediaPreviewLoader()
    private struct Key: Hashable {
        let url: URL
        let referer: String?
        let isVideo: Bool
        var cacheKey: NSString { "\(isVideo)\n\(url.absoluteString)\n\(referer ?? "")" as NSString }
    }
    private let images: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 48
        cache.totalCostLimit = 12 * 1_024 * 1_024
        return cache
    }()
    private var loading: [Key: Task<UIImage?, Never>] = [:]
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 7
        return URLSession(configuration: config)
    }()

    func discardCachedImages() {
        images.removeAllObjects()
    }

    func image(for source: MediaPreviewSource) async -> UIImage? {
        guard !Task.isCancelled else { return nil }
        // Use the actual downloaded video before asking the site for a poster.
        if let video = source.video, video.isFileURL, let frame = await videoImage(for: video, referer: nil) {
            return frame
        }
        if let poster = source.poster, poster.isFileURL {
            return await cachedImage(for: Key(url: poster, referer: nil, isVideo: false)) {
                guard let image = CGImageSourceCreateWithURL(poster as CFURL, nil) else { return nil }
                return Self.thumbnail(from: image)
            }
        }
        if let poster = source.poster, let image = await image(for: poster, referer: source.referer) { return image }
        guard let video = source.video, !video.isFileURL else { return nil }
        return await videoImage(for: video, referer: source.referer)
    }

    func image(for url: URL, referer: String? = nil) async -> UIImage? {
        guard url.scheme == "https", url.user == nil, url.password == nil else { return nil }
        let origin = PixivPostDiscovery.trustedMediaURL(url.absoluteString) != nil ? "https://www.pixiv.net/" : referer
        return await cachedImage(for: Key(url: url, referer: origin, isVideo: false)) {
            await self.loadPoster(at: url, referer: origin)
        }
    }

    private func videoImage(for url: URL, referer: String?) async -> UIImage? {
        await cachedImage(for: Key(url: url, referer: referer, isVideo: true)) {
            if url.isFileURL { return await Self.videoFrame(url) }
            guard let file = await self.previewFile(for: url, referer: referer) else { return nil }
            defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
            return await Self.videoFrame(file)
        }
    }

    private func cachedImage(for key: Key, load: @escaping @Sendable () async -> UIImage?) async -> UIImage? {
        guard !Task.isCancelled else { return nil }
        let cacheKey = key.cacheKey
        if let image = images.object(forKey: cacheKey) { return image }
        if let task = loading[key] {
            let image = await task.value
            return Task.isCancelled ? nil : image
        }
        // A selection change can cancel a caller while another view still
        // needs the same preview. The shared request has its own timeout.
        let task = Task { await load() }
        loading[key] = task
        let image = await task.value
        loading[key] = nil
        if let image, let pixels = image.cgImage {
            images.setObject(image, forKey: cacheKey, cost: pixels.bytesPerRow * pixels.height)
        }
        return Task.isCancelled ? nil : image
    }

    private func loadPoster(at url: URL, referer: String?) async -> UIImage? {
        do {
            var request = URLRequest(url: url)
            request.httpShouldHandleCookies = false
            request.setValue(referer, forHTTPHeaderField: "Referer")
            let (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            let limit = 4_194_304
            guard let http = response as? HTTPURLResponse, let final = http.url, final.scheme == "https",
                  (try? MediaDiscovery.validatedURL(final.absoluteString)) == final,
                  http.statusCode == 200, DownloadPolicy.mime(http.mimeType).hasPrefix("image/"),
                  http.expectedContentLength <= Int64(limit),
                  let data = try await Self.boundedBytes(bytes, limit: limit, expected: http.expectedContentLength),
                  let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            return Self.thumbnail(from: source)
        } catch { return nil }
    }

    private static func thumbnail(from source: CGImageSource) -> UIImage? {
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 320,
            kCGImageSourceCreateThumbnailWithTransform: true
        ] as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    private func previewFile(for url: URL, referer: String?) async -> URL? {
        let limit = 1_048_576
        guard (try? MediaDiscovery.validatedURL(url.absoluteString)) == url else { return nil }
        do {
            var request = URLRequest(url: url)
            request.httpShouldHandleCookies = false
            request.setValue(referer, forHTTPHeaderField: "Referer")
            request.setValue("bytes=0-\(limit - 1)", forHTTPHeaderField: "Range")
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            let (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse, let final = http.url,
                  final.scheme == "https", (try? MediaDiscovery.validatedURL(final.absoluteString)) == final,
                  [200, 206].contains(http.statusCode), http.expectedContentLength <= Int64(limit),
                  (http.value(forHTTPHeaderField: "Content-Encoding") ?? "identity").lowercased() == "identity",
                  DownloadPolicy.mime(http.mimeType).hasPrefix("video/") || DownloadPolicy.mime(http.mimeType) == "application/octet-stream",
                  http.statusCode == 200 || http.value(forHTTPHeaderField: "Content-Range")?.hasPrefix("bytes 0-") == true else { return nil }
            guard let data = try await Self.boundedBytes(bytes, limit: limit, expected: http.expectedContentLength),
                  data.count >= 12, data.dropFirst(4).prefix(4).elementsEqual("ftyp".utf8) else { return nil }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("KimikoPreview-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let file = folder.appendingPathComponent("preview." + url.pathExtension)
            do {
                try data.write(to: file)
                return file
            } catch {
                try? FileManager.default.removeItem(at: folder)
                return nil
            }
        } catch { return nil }
    }

    private static func boundedBytes(_ bytes: URLSession.AsyncBytes, limit: Int, expected: Int64) async throws -> Data? {
        var data = Data(capacity: Int(min(Int64(limit), max(0, expected))))
        for try await byte in bytes {
            guard data.count < limit else { return nil }
            data.append(byte)
        }
        try Task.checkCancellation()
        return data.isEmpty ? nil : data
    }

    private static func videoFrame(_ url: URL) async -> UIImage? {
        let asset = AVURLAsset(url: url)
        guard (try? await asset.load(.hasProtectedContent)) == false, !Task.isCancelled else { return nil }
        let duration = (try? await asset.load(.duration))?.seconds ?? 0
        let start = duration.isFinite && duration > 0 ? min(1.5, duration * 0.15) : 0.5
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 640)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.15, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
        for time in [CMTime(seconds: start, preferredTimescale: 600), .zero] {
            if let result = try? await generator.image(at: time), !Task.isCancelled {
                return UIImage(cgImage: result.image)
            }
            if Task.isCancelled { break }
        }
        return nil
    }
}
#endif
