import Foundation

enum SharedLinkDiscoveryError: LocalizedError, Equatable {
    case invalidSharedURL, noVideo, tooManySources

    var errorDescription: String? {
        switch self {
        case .invalidSharedURL:
            return "Share one complete HTTPS webpage or file link. A search, app link, or message containing several links cannot be downloaded."
        case .noVideo:
            return "This link did not expose a downloadable video or picture. Share the individual post and check that it is public."
        case .tooManySources:
            return "This page contains too many sources. Share the individual video or post."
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
        if YouTubeDiscovery.isWebsiteURL(requested) {
            return try await YouTubeDiscovery.inspect(requested)
        }
        if TikTokVideoDiscovery.isWebsiteURL(requested) {
            return try await MediaDiscovery.inspectTikTok(requested)
        }
        if RedditPostDiscovery.isWebsiteURL(requested) {
            return try await MediaDiscovery.inspectReddit(requested)
        }
        let genericSearch = InstagramPostDiscovery.postID(for: requested) == nil
            && InstagramPostDiscovery.story(for: requested) == nil
            && !FacebookPostDiscovery.isMediaPostURL(requested)
            && PixivPostDiscovery.postID(for: requested) == nil && JoyReactorPostDiscovery.postID(for: requested) == nil
        let candidates = try await MediaDiscovery.inspect(requested, forSharedLink: genericSearch)
        try Task.checkCancellation()
        return try result(from: candidates, requestedURL: requested, includePagePictures: genericSearch)
    }

    /// Call only with results from MediaDiscovery.inspect. A nil sourcePageURL
    /// represents a deliberately shared direct file (including a followed
    /// redirect), rather than an image harvested from a webpage.
    static func result(from candidates: [MediaCandidate], requestedURL: URL,
                       includePagePictures: Bool = false) throws -> PageMediaResult {
        let requested = try sharedURL(from: requestedURL.absoluteString)
        try validatePage(requested)
        guard candidates.count <= DownloadPolicy.maximumCandidates else {
            throw SharedLinkDiscoveryError.tooManySources
        }
        let requestedPostID = XPostDiscovery.postID(for: requested)
        let requestedPhotoID = InstagramPostDiscovery.postID(for: requested)
        let requestedStory = InstagramPostDiscovery.story(for: requested)
        let requestedReelID = MediaDiscovery.instagramReelID(for: requested)
        let requestedYouTubeID = YouTubeDiscovery.videoID(for: requested)
        let requestedPixivID = PixivPostDiscovery.postID(for: requested)
        let requestedJoyID = JoyReactorPostDiscovery.postID(for: requested)
        let requestedRule34ID = Rule34PostDiscovery.postID(for: requested)
        let requestedXVideosID = MediaDiscovery.xVideosID(for: requested)
        let redditPost = RedditPostDiscovery.isPostLink(requested)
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
            if let requestedXVideosID,
               candidate.sourcePageURL.flatMap({ MediaDiscovery.xVideosID(for: $0) }) != requestedXVideosID { return nil }
            if let requestedPixivID {
                guard let source = candidate.sourcePageURL, PixivPostDiscovery.postID(for: source) == requestedPixivID,
                      isArtworkAttachment(candidate) else { return nil }
            } else if requestedJoyID != nil {
                guard let source = candidate.sourcePageURL, JoyReactorPostDiscovery.isSamePost(source, requested),
                      isArtworkAttachment(candidate) else { return nil }
            } else if let requestedRule34ID {
                guard candidate.sourcePageURL.flatMap(Rule34PostDiscovery.postID(for:)) == requestedRule34ID,
                      Rule34PostDiscovery.accepts(candidate) else { return nil }
            } else if let requestedPostID {
                guard let source = candidate.sourcePageURL,
                      XPostDiscovery.postID(for: source) == requestedPostID,
                      let attachment = xAttachment(candidate) else { return nil }
                candidate = attachment
            } else if let requestedYouTubeID {
                guard let source = candidate.sourcePageURL,
                      YouTubeDiscovery.videoID(for: source) == requestedYouTubeID,
                      isYouTubeFile(candidate) else { return nil }
            } else if redditPost {
                guard let source = candidate.sourcePageURL,
                      RedditPostDiscovery.allowsLookup(from: requested, to: source),
                      RedditPostDiscovery.isAttachment(candidate) else { return nil }
            } else if let id = FacebookPostDiscovery.photoID(for: requested) {
                guard candidate.sourcePageURL.flatMap({ FacebookPostDiscovery.photoID(for: $0) }) == id,
                      candidate.kind == .image, FacebookPostDiscovery.isMediaURL(candidate.url) else { return nil }
            } else if let id = FacebookPostDiscovery.postID(for: requested) {
                guard candidate.sourcePageURL.flatMap({ FacebookPostDiscovery.postID(for: $0) }) == id,
                      candidate.kind == .image || candidate.kind == .video,
                      FacebookPostDiscovery.isMediaURL(candidate.url) else { return nil }
            } else if let requestedStory {
                guard candidate.sourcePageURL.flatMap(InstagramPostDiscovery.story(for:)) == requestedStory,
                      !candidate.needsMediaAssembly, InstagramPostDiscovery.isStoryFile(fileURL, kind: candidate.kind) else { return nil }
            } else if let requestedPhotoID {
                guard let source = candidate.sourcePageURL, InstagramPostDiscovery.postID(for: source) == requestedPhotoID,
                      candidate.kind == .image || candidate.kind == .video,
                      !InstagramPostDiscovery.isCropped(candidate.url),
                      let host = candidate.url.host?.lowercased(),
                      host.hasSuffix(".cdninstagram.com") || host.hasSuffix(".fbcdn.net") else { return nil }
            } else if let requestedReelID {
                guard let source = candidate.sourcePageURL,
                      InstagramPostDiscovery.mediaID(for: source) == requestedReelID,
                      let video = MediaDiscovery.reelCandidates(in: [candidate], pageURL: requested).first else { return nil }
                candidate = video
            } else if let source = candidate.sourcePageURL {
                if PixivPostDiscovery.postID(for: source) != nil || JoyReactorPostDiscovery.postID(for: source) != nil {
                    guard isArtworkAttachment(candidate) else { return nil }
                } else if Rule34PostDiscovery.postID(for: source) != nil {
                    guard Rule34PostDiscovery.accepts(candidate) else { return nil }
                } else if XPostDiscovery.isPostURL(source) {
                    // A public short link can resolve to an exact X post.
                    guard let attachment = xAttachment(candidate) else { return nil }
                    candidate = attachment
                } else if YouTubeDiscovery.isWebsiteURL(source) {
                    guard YouTubeDiscovery.videoID(for: source) != nil, isYouTubeFile(candidate) else { return nil }
                } else if RedditPostDiscovery.isWebsiteURL(source) {
                    guard RedditPostDiscovery.isAttachment(candidate) else { return nil }
                } else if InstagramPostDiscovery.story(for: source) != nil {
                    guard !candidate.needsMediaAssembly, InstagramPostDiscovery.isStoryFile(fileURL, kind: candidate.kind) else { return nil }
                } else if MediaDiscovery.isInstagramReelURL(source) {
                    guard let video = MediaDiscovery.reelCandidates(in: [candidate], pageURL: source).first else { return nil }
                    candidate = video
                } else if let video = MediaDiscovery.videoSearchCandidate(candidate) {
                    candidate = video
                } else if !includePagePictures || !MediaDiscovery.isSharedPagePicture(candidate) {
                    return nil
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
            if MediaDiscovery.isFacebookVideoURL(requested) || candidate.sourcePageURL.map(MediaDiscovery.isFacebookVideoURL) == true {
                guard let video = MediaDiscovery.reelCandidates(in: [candidate], pageURL: requested).first,
                      video.kind == .video || video.kind == .stream else { return nil }
                candidate = video
            }
            guard seen.insert(candidate.id).inserted else { return nil }
            return candidate
        }
        guard !accepted.isEmpty else {
            if requestedStory != nil { throw InstagramPostDiscovery.LookupError.storyUnavailable }
            throw SharedLinkDiscoveryError.noVideo
        }

        let page = commonSocialPage(in: accepted) ?? requested
        let mode: PageMediaMode
        if XPostDiscovery.isPostURL(page) { mode = .xPost }
        else if MediaDiscovery.isInstagramReelURL(page) { mode = .instagramReel }
        else if InstagramPostDiscovery.story(for: page) != nil { mode = .instagramStory }
        else { mode = .generic }
        let explanation: String
        if accepted.contains(where: { $0.pixivAnimation != nil }) {
            explanation = "Found this Pixiv animation’s frames and timing. Choose GIF to create an animated GIF and save it to Photos. Keep this screen open until saving finishes."
        } else if PixivPostDiscovery.postID(for: page) != nil {
            explanation = "Found this Pixiv artwork’s original images. Choose what to save."
        } else if JoyReactorPostDiscovery.postID(for: page) != nil {
            explanation = "Found the media exposed by this JoyReactor post. Comments and recommendations were excluded. Choose what to save."
        } else if Rule34PostDiscovery.postID(for: page) != nil {
            explanation = "Found the media attached to this post. Choose what to save."
        } else if accepted.allSatisfy({ $0.kind == .stream }), accepted.contains(where: { $0.canAssembleVideo }) {
            explanation = "Found this post’s public video stream. Choose it to check and assemble its exposed video and audio into an MP4 from this Share screen. Keep the screen open until saving finishes."
        } else if accepted.allSatisfy({ $0.kind == .stream }) {
            explanation = "This link exposes a playback stream rather than a complete video file. This version cannot save this stream."
        } else if accepted.allSatisfy({ $0.sourcePageURL == nil }) {
            explanation = "Found the file from your shared link. Choose it, then tap Download file."
        } else if requestedPhotoID != nil {
            explanation = "Found this Instagram post’s full-frame media. Cropped sharing previews were ignored."
        } else if mode == .instagramStory {
            explanation = "Found the media from this Instagram Story. Choose what to save."
        } else if mode == .xPost {
            explanation = "Found this post’s public attachments. Choose the file you want to save."
        } else if YouTubeDiscovery.videoID(for: page) != nil {
            explanation = YouTubeDiscovery.fileExplanation(for: accepted)
        } else {
            explanation = "Found this link’s media. Choose what to save."
        }
        return PageMediaResult(pageURL: page, candidates: accepted, mode: mode,
                               explanation: explanation,
                               capped: candidates.count == DownloadPolicy.maximumCandidates)
    }

    static func message(for error: Error) -> String {
        if let error = error as? XPostLookupFailure { return message(for: error.underlying) }
        if let error = error as? ArtworkLookupFailure { return message(for: error.underlying) }
        if let error = error as? PixivPostDiscovery.LookupError { return error.localizedDescription }
        if let error = error as? SharedLinkDiscoveryError { return error.localizedDescription }
        if let error = error as? FacebookVideoDiscoveryError { return error.localizedDescription }
        if let error = error as? FxEmbedLookupError { return error.localizedDescription }
        if let error = error as? XEmbedLookupFailure { return error.localizedDescription }
        if let error = error as? YouTubeDiscoveryError { return error.localizedDescription }
        if let error = error as? TikTokVideoError { return error.localizedDescription }
        if let error = error as? RedditDiscoveryError { return error.localizedDescription }
        if let error = error as? XPostDiscoveryError {
            switch error {
            case .choosePost, .rateLimited, .responseTooLarge, .tokenUnavailable:
                return error.localizedDescription
            case .noDirectVideo:
                return "X did not return a supported video file or playlist for this shared link. The post may still have a playable video."
            case .unavailable, .noAttachments:
                return "X did not return this post’s media for the shared link. This does not mean the post has no video."
            }
        }
        if let error = error as? InstagramPostDiscovery.LookupError { return error.localizedDescription }
        if error is InstagramReelDiscoveryError {
            return "The public lookup could not find this Reel’s video. Its cover was ignored. Your browser login is not included with a shared link."
        }
        if let error = error as? DownloaderError {
            switch error {
            case .authenticationRequired:
                return "This website requires sign-in or did not allow the public lookup. Your browser login is not included with a shared link."
            case .noMedia:
                return SharedLinkDiscoveryError.noVideo.localizedDescription
            case .unsupportedStream:
                return "This link points to a playback stream without a supported downloadable file. Share the original post to check what it offers."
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
                return "The page took too long to respond. Check your connection."
            }
            return "The public lookup could not connect to this page. Check your connection."
        }
        return "This shared link could not be inspected. No file was downloaded."
    }

    private static func validatePage(_ url: URL) throws {
        if xHosts.contains(url.host?.lowercased() ?? ""), !XPostDiscovery.isPostURL(url) {
            throw XPostDiscoveryError.choosePost
        }
        if YouTubeDiscovery.isWebsiteURL(url), YouTubeDiscovery.videoID(for: url) == nil {
            throw YouTubeDiscoveryError.chooseVideo
        }
        if RedditPostDiscovery.isWebsiteURL(url), !RedditPostDiscovery.isPostLink(url),
           RedditPostDiscovery.wrappedImage(for: url) == nil { throw RedditDiscoveryError.choosePost }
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

    private static func isArtworkAttachment(_ candidate: MediaCandidate) -> Bool {
        guard let source = candidate.sourcePageURL else { return false }
        if PixivPostDiscovery.postID(for: source) != nil {
            guard candidate.kind == .image, PixivPostDiscovery.isMediaURL(candidate.url, for: source) else { return false }
            if let animation = candidate.pixivAnimation {
                return animation.zipURL == candidate.url && animation.frames.count >= 2 && animation.frames.count <= PixivPostDiscovery.maximumFrames
            }
            return MediaDiscovery.kind(for: candidate.url, mimeType: candidate.mimeType) == .image
        }
        return JoyReactorPostDiscovery.postID(for: source) != nil &&
            (candidate.kind == .image || candidate.kind == .video) &&
            JoyReactorPostDiscovery.trustedMediaURL(candidate.url.absoluteString) != nil
    }

    private static func commonSocialPage(in candidates: [MediaCandidate]) -> URL? {
        guard let source = candidates.first?.sourcePageURL else { return nil }
        if let id = RedditPostDiscovery.postID(for: source), candidates.allSatisfy({
            $0.sourcePageURL.flatMap(RedditPostDiscovery.postID(for:)) == id
        }) { return source }
        if let id = PixivPostDiscovery.postID(for: source), candidates.allSatisfy({
            $0.sourcePageURL.flatMap { PixivPostDiscovery.postID(for: $0) } == id
        }) { return source }
        if JoyReactorPostDiscovery.postID(for: source) != nil, candidates.allSatisfy({
            $0.sourcePageURL.map { JoyReactorPostDiscovery.isSamePost(source, $0) } == true
        }) { return source }
        if let postID = XPostDiscovery.postID(for: source), candidates.allSatisfy({
            $0.sourcePageURL.flatMap { XPostDiscovery.postID(for: $0) } == postID
        }) { return source }
        if let id = Rule34PostDiscovery.postID(for: source), candidates.allSatisfy({
            $0.sourcePageURL.flatMap(Rule34PostDiscovery.postID(for:)) == id
        }) { return source }
        if let story = InstagramPostDiscovery.story(for: source), candidates.allSatisfy({
            $0.sourcePageURL.flatMap(InstagramPostDiscovery.story(for:)) == story
        }) { return source }
        if let reelID = MediaDiscovery.instagramReelID(for: source), candidates.allSatisfy({
            $0.sourcePageURL.flatMap { MediaDiscovery.instagramReelID(for: $0) } == reelID
        }) { return source }
        if let videoID = YouTubeDiscovery.videoID(for: source), candidates.allSatisfy({
            $0.sourcePageURL.flatMap { YouTubeDiscovery.videoID(for: $0) } == videoID
        }) { return source }
        return nil
    }

    private static func isYouTubeFile(_ candidate: MediaCandidate) -> Bool {
        if candidate.youTubeTracks != nil { return YouTubeDiscovery.canSavePair(candidate) }
        return candidate.kind == .video && DownloadPolicy.mime(candidate.mimeType) == "video/mp4"
            && (YouTubeDiscovery.isDownloadURL(candidate.url) || YouTubeDiscovery.isMobileFile(candidate))
    }
}
