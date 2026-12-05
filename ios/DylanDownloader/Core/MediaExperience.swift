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
    struct Timeline {
        private let start = ProcessInfo.processInfo.systemUptime
        private var events: [String] = []

        mutating func record(_ event: String) {
            let milliseconds = Int(max(0, ProcessInfo.processInfo.systemUptime - start) * 1_000)
            if events.count == 24 { events.removeFirst() }
            events.append("  +\(milliseconds) ms  \(event)")
        }

        var summary: String { events.isEmpty ? "" : "Stage timings:\n" + events.joined(separator: "\n") + "\n" }
    }

    static func report(candidate: MediaCandidate?, sourceURL: URL? = nil, stage: String, bytes: Int64 = 0,
                       expectedBytes: Int64? = nil, status: String? = nil, error: String? = nil,
                       page: PageMediaResult? = nil, timeline: Timeline? = nil) -> String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "development"
        let build = info["CFBundleVersion"] as? String ?? "unknown"
        func summary(_ message: String) -> String {
            let patterns = [#"(?i)\b[a-z][a-z0-9+.-]*://\S+"#,
                            #"(?i)\b(?:cookie|authorization|session|signature|token|password|secret)\s*[:=].*"#]
            let redacted = patterns.reduce(message) { value, pattern in
                value.replacingOccurrences(of: pattern, with: "[redacted]", options: .regularExpression)
            }
            return String(redacted.split(whereSeparator: \.isNewline).joined(separator: " ").prefix(1_500))
        }
        let saveFormat = candidate.map { $0.savesAsGIFByDefault ? "GIF" : $0.animationFileFormat } ?? "No file selected"
        let statusLine = status.map { "Status: \(summary($0))\n" } ?? ""
        let byteLine = expectedBytes.flatMap { $0 > 0 ? " of \($0)" : nil } ?? ""
        let pageHost = (sourceURL?.host ?? candidate?.sourcePageURL?.host).map { "Page host: \($0)\n" } ?? ""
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
            statusLine + pageHost +
            "Source host: \(candidate?.url.host ?? sourceURL?.host ?? "not available")\n" +
            "Default save format: \(saveFormat)\nSource file format: \(candidate?.formatLabel ?? "unknown")\n" +
            "Animation: \(candidate.map { $0.isAnimation ? "yes" : "no" } ?? "unknown")\n" +
            "Transfer: \(transfer)\n" + observed + "Bytes received: \(max(0, bytes))\(byteLine)\n" +
            "Error: \(error.map(summary) ?? "None")\n" + (timeline?.summary ?? "") +
            "Full URLs, cookies, credentials and page content are not included."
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

    func image(for source: MediaPreviewSource) async -> UIImage? {
        guard !Task.isCancelled else { return nil }
        // Use the actual downloaded video before asking the site for a poster.
        if let video = source.video, video.isFileURL, let frame = await videoImage(for: video, referer: nil) {
            return frame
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
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 320,
                    kCGImageSourceCreateThumbnailWithTransform: true
                  ] as CFDictionary) else { return nil }
            return UIImage(cgImage: thumbnail)
        } catch { return nil }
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
