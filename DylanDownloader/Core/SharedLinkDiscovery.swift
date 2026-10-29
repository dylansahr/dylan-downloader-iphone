import Foundation

enum SharedLinkDiscoveryError: LocalizedError, Equatable {
    case invalidSharedURL, noVideo, tooManySources

    var errorDescription: String? {
        switch self {
        case .invalidSharedURL:
            return "Share one complete HTTPS webpage or file link. A search, app link, or message containing several links cannot be downloaded."
        case .noVideo:
            return "This link did not expose a downloadable video or GIF. Pictures and page previews were ignored. Open the original page, play the video, then share the open page again."
        case .tooManySources:
            return "The page returned too many sources to inspect. Open the individual video or post, then share that page."
        }
    }
}

/// Fallback for a host that shares only its URL. It reuses bounded, anonymous
/// discovery; it never imports a browser's account, cookies or page session.
/// A preprocessing snapshot from the open page is still the preferred route.
enum SharedLinkDiscovery {
    private static let xHosts: Set<String> = [
        "x.com", "www.x.com", "mobile.x.com", "twitter.com", "www.twitter.com", "mobile.twitter.com"
    ]

    /// Accept an entire URL rather than extracting a plausible link from prose.
    /// Do not upgrade HTTP, decode signed queries or normalize app deep links.
    static func sharedURL(from text: String) throws -> URL {
        guard text.utf8.count <= 8_192 else { throw SharedLinkDiscoveryError.invalidSharedURL }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.count <= 8_192,
              value.lowercased().hasPrefix("https://"),
              !value.unicodeScalars.contains(where: {
                  CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0)
              }),
              let url = try? MediaDiscovery.validatedURL(value), url.scheme == "https" else {
            throw SharedLinkDiscoveryError.invalidSharedURL
        }
        return url
    }

    static func inspect(_ url: URL) async throws -> PageMediaResult {
        try Task.checkCancellation()
        let requested = try sharedURL(from: url.absoluteString)
        try validatePage(requested)
        let candidates = try await MediaDiscovery.inspect(requested, videosOnly: true)
        try Task.checkCancellation()
        return try result(from: candidates, requestedURL: requested)
    }

    /// Call only with results from MediaDiscovery.inspect. A nil sourcePageURL
    /// represents a deliberately shared direct file (including a followed
    /// redirect), rather than an image harvested from a webpage.
    static func result(from candidates: [MediaCandidate], requestedURL: URL) throws -> PageMediaResult {
        let requested = try sharedURL(from: requestedURL.absoluteString)
        try validatePage(requested)
        guard candidates.count <= DownloadPolicy.maximumCandidates else {
            throw SharedLinkDiscoveryError.tooManySources
        }
        let requestedPostID = XPostDiscovery.postID(for: requested)
        let requestedReelID = MediaDiscovery.instagramReelID(for: requested)
        var seen: Set<String> = []
        let accepted: [MediaCandidate] = candidates.compactMap { original in
            guard let fileURL = try? sharedURL(from: original.url.absoluteString), fileURL == original.url else { return nil }
            let mime = DownloadPolicy.mime(original.mimeType)
            guard !["text/html", "application/xhtml+xml"].contains(mime) else { return nil }
            var candidate = original
            if let source = candidate.sourcePageURL {
                guard let checked = try? sharedURL(from: source.absoluteString), checked == source,
                      (try? validatePage(source)) != nil else { return nil }
            }
            if let requestedPostID {
                guard let source = candidate.sourcePageURL,
                      XPostDiscovery.postID(for: source) == requestedPostID,
                      let attachment = xAttachment(candidate) else { return nil }
                candidate = attachment
            } else if let requestedReelID {
                guard let source = candidate.sourcePageURL,
                      MediaDiscovery.instagramReelID(for: source) == requestedReelID,
                      let video = MediaDiscovery.reelCandidates(in: [candidate], pageURL: requested).first else { return nil }
                candidate = video
            } else if let source = candidate.sourcePageURL {
                if XPostDiscovery.isPostURL(source) {
                    // A public short link can resolve to an exact X post.
                    guard let attachment = xAttachment(candidate) else { return nil }
                    candidate = attachment
                } else if MediaDiscovery.isInstagramReelURL(source) {
                    guard let video = MediaDiscovery.reelCandidates(in: [candidate], pageURL: source).first else { return nil }
                    candidate = video
                } else {
                    guard let video = MediaDiscovery.videoSearchCandidate(candidate) else { return nil }
                    candidate = video
                }
            } else {
                // Direct files preserve their original type. A playlist stays
                // visibly unsupported; an image is never relabelled a video.
                let inferred = MediaDiscovery.kind(for: fileURL, mimeType: candidate.mimeType)
                if inferred == .stream { candidate.kind = .stream }
                if candidate.kind == .video {
                    guard let video = MediaDiscovery.videoSearchCandidate(candidate) else { return nil }
                    candidate = video
                }
            }
            guard seen.insert(candidate.id).inserted else { return nil }
            return candidate
        }
        guard !accepted.isEmpty else { throw SharedLinkDiscoveryError.noVideo }

        let page = commonSocialPage(in: accepted) ?? requested
        let mode: PageMediaMode = XPostDiscovery.isPostURL(page) ? .xPost :
            (MediaDiscovery.isInstagramReelURL(page) ? .instagramReel : .generic)
        let explanation: String
        if accepted.allSatisfy({ $0.kind == .stream }) {
            explanation = "This link exposes only playback streams. This version cannot save them as a complete video."
        } else if accepted.allSatisfy({ $0.sourcePageURL == nil }) {
            explanation = "Found the file from your shared link. Choose it, then tap Download file."
        } else if mode == .xPost {
            explanation = "Found this post’s public attachments. Choose the file you want to save."
        } else {
            explanation = "Found video or GIF sources through your shared link. A page can contain several videos; choose the one you want to save."
        }
        return PageMediaResult(pageURL: page, candidates: accepted, mode: mode,
                               explanation: explanation,
                               capped: candidates.count == DownloadPolicy.maximumCandidates)
    }

    static func message(for error: Error) -> String {
        if let error = error as? SharedLinkDiscoveryError { return error.localizedDescription }
        if let error = error as? XPostDiscoveryError {
            switch error {
            case .choosePost, .rateLimited, .responseTooLarge, .tokenUnavailable:
                return error.localizedDescription
            case .noDirectVideo:
                return "X did not expose a complete video file through this link. Open the exact post, play the media, then share the open page again. Streaming-only playback may remain unsupported."
            case .unavailable, .noAttachments:
                return "X did not expose a downloadable file through this link. This lookup cannot use your browser login. Open the exact post, play the media, then share the open page again. You can also try the Safari page-sharing route."
            }
        }
        if error is InstagramReelDiscoveryError {
            return "Instagram did not expose a video through this Reel link. Its cover was ignored. Open the Reel, play it, then share the open page again; you can also try the Safari page-sharing route."
        }
        if let error = error as? DownloaderError {
            switch error {
            case .authenticationRequired:
                return "The website requires sign-in or did not allow this link lookup. This lookup cannot use your browser login. Open the original page, play the video, then share the open page again; you can also try Safari."
            case .noMedia:
                return SharedLinkDiscoveryError.noVideo.localizedDescription
            case .unsupportedStream:
                return "This is a playback stream, not a complete video file. This version cannot save it."
            case .invalidURL, .insecureURL:
                return SharedLinkDiscoveryError.invalidSharedURL.localizedDescription
            default:
                return error.localizedDescription
            }
        }
        if error is CancellationError { return "Link lookup cancelled. No file was saved." }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            if nsError.code == NSURLErrorTimedOut {
                return "The page took too long to respond. Check your connection, then share the page again."
            }
            return "The shared page could not be opened on this connection. Check that it still opens in your browser, then share it again."
        }
        return "This shared link could not be inspected. Open the individual video or post and share the open page again."
    }

    private static func validatePage(_ url: URL) throws {
        if xHosts.contains(url.host?.lowercased() ?? ""), !XPostDiscovery.isPostURL(url) {
            throw XPostDiscoveryError.choosePost
        }
        if PageMediaDiscovery.isInstagramSignInURL(url) { throw DownloaderError.authenticationRequired }
    }

    private static func xAttachment(_ candidate: MediaCandidate) -> MediaCandidate? {
        guard candidate.url.port == nil || candidate.url.port == 443 else { return nil }
        let host = candidate.url.host?.lowercased() ?? ""
        if candidate.kind == .image {
            guard host == "pbs.twimg.com", candidate.url.path.hasPrefix("/media/"),
                  !XPostDiscovery.isProfileImageURL(candidate.url),
                  !DownloadPolicy.mime(candidate.mimeType).hasPrefix("video/") else { return nil }
            return candidate
        }
        guard ["video.twimg.com", "video-s.twimg.com"].contains(host),
              let video = MediaDiscovery.videoSearchCandidate(candidate),
              video.kind == .stream || candidate.url.pathExtension.lowercased() == "mp4" else { return nil }
        return video
    }

    private static func commonSocialPage(in candidates: [MediaCandidate]) -> URL? {
        guard let source = candidates.first?.sourcePageURL else { return nil }
        if let postID = XPostDiscovery.postID(for: source), candidates.allSatisfy({
            $0.sourcePageURL.flatMap { XPostDiscovery.postID(for: $0) } == postID
        }) { return source }
        if let reelID = MediaDiscovery.instagramReelID(for: source), candidates.allSatisfy({
            $0.sourcePageURL.flatMap { MediaDiscovery.instagramReelID(for: $0) } == reelID
        }) { return source }
        return nil
    }
}
