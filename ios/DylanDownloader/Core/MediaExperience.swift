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
        return isVideoAnimation ? "Save original animation (\(animationFileFormat))" : "Save to Photos"
    }
    var defaultSaveTitle: String { savesAsGIFByDefault ? "Save GIF" : originalSaveTitle }
    var gifSaveTitle: String { pixivAnimation != nil ? "Create GIF" : (isVideoAnimation ? "Save as GIF" : "Convert video to GIF · no audio") }
    var combinedGIFSaveTitle: String { isVideoAnimation ? "Save \(animationFileFormat) + GIF" : "Save video + GIF" }
    var choiceSubtitle: String {
        if let animation = pixivAnimation { return "\(animation.frames.count) frames · GIF conversion" }
        if RedditPostDiscovery.canDownloadVideo(self) { return isVideoAnimation ? "MP4 animation" : "Video · MP4" }
        if xOriginalPhotoURL != nil { return "Highest available quality" }
        if sourcePageURL.flatMap({ JoyReactorPostDiscovery.postID(for: $0) }) != nil {
            return quality?.compactLabel ?? "Source file from this post"
        }
        let qualityText = quality?.compactLabel ?? "Original quality"
        return isVideoAnimation ? "\(animationFileFormat) animation · \(qualityText)" : qualityText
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
        guard let raw, let url = try? MediaDiscovery.validatedURL(raw), url.scheme == "https" else { return nil }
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
    static func report(candidate: MediaCandidate?, sourceURL: URL? = nil, stage: String, bytes: Int64 = 0, error: String? = nil, page: PageMediaResult? = nil) -> String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "development"
        let build = info["CFBundleVersion"] as? String ?? "unknown"
        let cleanError = (error ?? "None").replacingOccurrences(of: #"(?i)(?:https?://|file://)\S+"#,
                                                                 with: "[link removed]", options: .regularExpression)
        let observed = page.map { value in
            let blobs = value.candidates.filter { $0.url.scheme == "blob" }.count
            let hls = value.candidates.filter { HLSDownloadPolicy.canDownload($0) }.count
            let files = value.candidates.filter { $0.kind == .video }.count
            let evidence = value.xDiscovery.map { info in
                "Resource metadata: \(info.resourceAPI); entries=\(info.resourceEntries); master-playlists=\(info.resourceMasters)\n" +
                "Player posters: video=\(info.videoPosters), container=\(info.containerPosters), missing=\(info.missingPosters), ambiguous=\(info.ambiguousPosters)\n" +
                "Video helper: \(info.captureState); master-playlists=\(info.captureMasters)\n"
            } ?? "Resource metadata: not reported by page scanner\n"
            return evidence + "Players detected: \(value.xVideoCount)\nPlayer source state: \(value.xVideoState?.rawValue ?? "unknown")\n" +
                "Observed sources: browser-only=\(blobs), supported-HLS=\(hls), video-files=\(files)\n"
        } ?? ""
        return "Kimiko’s Downloader \(version) (\(build))\nStage: \(stage)\n" +
            "Source host: \(candidate?.url.host ?? sourceURL?.host ?? "not available")\n" +
            "Format: \(candidate?.formatLabel ?? "unknown")\n" +
            "Animation: \(candidate.map { $0.isAnimation ? "yes" : "no" } ?? "unknown")\n" +
            "Transfer: \(candidate.map { $0.pixivAnimation != nil ? "Ugoira frames → GIF" : (HLSDownloadPolicy.canDownload($0) ? "HLS passthrough" : "original file") } ?? "lookup")\n" +
            observed + "Bytes received: \(max(0, bytes))\nError: \(String(cleanError.prefix(1500)))\n" +
            "Full URLs, cookies, credentials and page content are not included."
    }
}

#if canImport(UIKit)
import UIKit
import ImageIO

/// Downsample static previews; never decode an entire full-resolution animation.
actor MediaPreviewLoader {
    static let shared = MediaPreviewLoader()
    private var images: [URL: UIImage] = [:]
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 10
        return URLSession(configuration: config)
    }()
    func image(for url: URL) async -> UIImage? {
        guard url.scheme == "https", url.user == nil, url.password == nil else { return nil }
        if let image = images[url] { return image }
        do {
            var request = URLRequest(url: url)
            if PixivPostDiscovery.trustedMediaURL(url.absoluteString) != nil {
                request.setValue("https://www.pixiv.net/", forHTTPHeaderField: "Referer")
            }
            let (file, response) = try await session.download(for: request)
            defer { try? FileManager.default.removeItem(at: file) }
            try Task.checkCancellation()
            guard response.url?.scheme == "https", let http = response as? HTTPURLResponse,
                  http.statusCode == 200, (http.mimeType ?? "").hasPrefix("image/"),
                  let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  size > 0, size <= 4_194_304,
                  let source = CGImageSourceCreateWithURL(file as CFURL, nil),
                  let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 320,
                    kCGImageSourceCreateThumbnailWithTransform: true
                  ] as CFDictionary) else { return nil }
            let image = UIImage(cgImage: thumbnail)
            if images.count >= 24 { images.removeAll() }
            images[url] = image
            return image
        } catch { return nil }
    }
}
#endif
