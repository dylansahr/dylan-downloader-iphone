import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum MediaDiscovery {
    /// Friendly normalization for text the user enters. Redirects, discovered
    /// media, and download URLs must keep using the strict validator below.
    static func inputURL(_ text: String) throws -> URL {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.count <= 8_192,
              !value.unicodeScalars.contains(where: {
                  CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0)
              }) else { throw DownloaderError.invalidURL }
        let lower = value.lowercased()
        let explicitScheme = value.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*://"#, options: .regularExpression) != nil
        if explicitScheme || lower.hasPrefix("https:") || lower.hasPrefix("http:") {
            // Explicit schemes stay explicit: never upgrade an HTTP URL or
            // reinterpret an app/deep link as a public website address.
            return try validatedURL(value)
        }
        let normalized = value.hasPrefix("//") ? "https:" + value : "https://" + value
        guard let parts = URLComponents(string: normalized), let host = parts.host,
              parts.user == nil, parts.password == nil, isUnambiguousHostname(host) else {
            throw DownloaderError.invalidURL
        }
        return try validatedURL(normalized)
    }

    private static func isUnambiguousHostname(_ host: String) -> Bool {
        guard host.utf8.count <= 253, host.contains(".") else { return false }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        return labels.count >= 2 && labels.allSatisfy { label in
            !label.isEmpty && label.utf8.count <= 63 && label.first != "-" && label.last != "-" &&
            label.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 }
        }
    }

    static func validatedURL(_ text: String) throws -> URL {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.utf8.count <= 8_192, !trimmed.isEmpty,
              !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              var parts = URLComponents(string: trimmed),
              let scheme = parts.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil,
              parts.port.map({ (1...65_535).contains($0) }) ?? true else {
            throw DownloaderError.invalidURL
        }
        if scheme != "https" {
            #if DEBUG
            let loopback = ["localhost", "127.0.0.1", "::1", "[::1]"]
            guard loopback.contains(host.lowercased()) else { throw DownloaderError.insecureURL }
            #else
            throw DownloaderError.insecureURL
            #endif
        }
        parts.scheme = scheme
        parts.fragment = nil
        guard let url = parts.url else { throw DownloaderError.invalidURL }
        return url
    }

    static func kind(for url: URL, mimeType: String? = nil) -> MediaKind {
        let mime = DownloadPolicy.mime(mimeType)
        let ext = url.pathExtension.lowercased()
        if url.scheme?.lowercased() == "blob" || ["m3u", "m3u8", "mpd"].contains(ext) ||
            ["application/vnd.apple.mpegurl", "application/x-mpegurl", "audio/mpegurl", "audio/x-mpegurl", "application/dash+xml"].contains(mime) { return .stream }
        if mime.hasPrefix("video/") { return .video }
        if mime.hasPrefix("audio/") { return .audio }
        if mime.hasPrefix("image/") { return .image }
        if ["mp4", "m4v", "mov", "webm", "mkv", "avi", "mpeg", "mpg", "3gp"].contains(ext) { return .video }
        if ["mp3", "m4a", "m4b", "aac", "wav", "flac", "ogg", "opus", "aiff"].contains(ext) { return .audio }
        if ["gif", "jpg", "jpeg", "png", "webp", "avif", "heic", "heif", "tiff", "tif", "bmp", "svg"].contains(ext) { return .image }
        if XPostDiscovery.photoVariantURL(for: url, size: "orig") != nil { return .image }
        return .file
    }

    static func isPlausibleVideoReference(_ url: URL, mimeType: String?) -> Bool {
        let mime = DownloadPolicy.mime(mimeType)
        let pathKind = kind(for: url)
        return !["text/html", "application/xhtml+xml"].contains(mime)
            && !["htm", "html", "xhtml"].contains(url.pathExtension.lowercased())
            && ![.image, .audio].contains(pathKind)
            && !mime.hasPrefix("image/") && (!mime.hasPrefix("audio/") || kind(for: url, mimeType: mimeType) == .stream)
    }

    static func isInstagramReelURL(_ url: URL) -> Bool { instagramReelID(for: url) != nil }

    static func isFacebookVideoURL(_ url: URL) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "https", parts.user == nil, parts.password == nil,
              parts.port == nil || parts.port == 443,
              !parts.percentEncodedPath.lowercased().contains("%2f"), !parts.percentEncodedPath.lowercased().contains("%5c"),
              let host = parts.host?.lowercased() else { return false }
        if ["fb.watch", "www.fb.watch"].contains(host) {
            return firstCapture(pattern: #"^/([A-Za-z0-9_-]{1,128})/?$"#, in: parts.path) != nil
        }
        guard ["facebook.com", "www.facebook.com", "m.facebook.com", "mbasic.facebook.com", "web.facebook.com"].contains(host) else { return false }
        return facebookVideoID(for: url) != nil || firstCapture(pattern: #"^/share/([rv])/[A-Za-z0-9_-]{1,128}/?$"#, in: parts.path) != nil
    }

    static func facebookVideoID(for url: URL) -> String? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "https", parts.user == nil, parts.password == nil,
              parts.port == nil || parts.port == 443,
              !parts.percentEncodedPath.lowercased().contains("%2f"), !parts.percentEncodedPath.lowercased().contains("%5c"),
              ["facebook.com", "www.facebook.com", "m.facebook.com", "mbasic.facebook.com", "web.facebook.com"].contains(parts.host?.lowercased() ?? "") else { return nil }
        let path = parts.percentEncodedPath
        if let id = firstCapture(pattern: #"^/reels?/([1-9][0-9]{0,19})/?$"#, in: path) { return id }
        if let id = firstCapture(pattern: #"^/(?:[A-Za-z0-9._-]+/)?videos/(?:[^/]{1,300}/)?([1-9][0-9]{0,19})/?$"#, in: path) { return id }
        if ["/watch", "/watch/", "/video.php"].contains(path) {
            let ids = (parts.queryItems ?? []).filter { $0.name == "v" }
            if ids.count == 1, let value = ids.first?.value,
               firstCapture(pattern: #"^([1-9][0-9]{0,19})$"#, in: value) != nil { return value }
        }
        return nil
    }

    /// Only inspect JSON objects belonging to the exact canonical Reel/video.
    /// Never collect URLs from recommendations or evaluate page scripts.
    private static func facebookVideoSources(in html: String, pageURL: URL) -> [String] {
        guard let id = facebookVideoID(for: pageURL) else { return [] }
        return FacebookPostDiscovery.videoSources(in: html, id: id)
    }

    static func facebookEmbedURL(for pageURL: URL) throws -> URL {
        guard let id = facebookVideoID(for: pageURL) else { throw FacebookVideoDiscoveryError.noVideo }
        var parts = URLComponents(string: "https://www.facebook.com/plugins/video.php")!
        let source = pageURL.path.hasPrefix("/reel") ? "https://www.facebook.com/reel/" + id + "/"
            : "https://www.facebook.com/watch/?v=" + id
        parts.queryItems = [URLQueryItem(name: "href", value: source),
                            URLQueryItem(name: "show_text", value: "false"), URLQueryItem(name: "width", value: "560")]
        return parts.url!
    }

    /// Parse the public embedded player's data literals without running any
    /// website JavaScript. Only a literal belonging to this exact video is usable.
    static func facebookEmbedCandidates(in html: String, for pageURL: URL, previewURL: URL? = nil) -> [MediaCandidate] {
        guard html.utf8.count <= DownloadPolicy.maximumHTMLBytes, let id = facebookVideoID(for: pageURL) else { return [] }
        var found: [MediaCandidate] = [], seen: Set<String> = []
        func accept(_ data: Data) {
            guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  object["video_id"] as? String == id,
                  object["is_hls"] as? Bool == false, object["is_live_stream"] as? Bool == false,
                  object["stream_type"] as? String == "progressive",
                  let rawPage = object["video_url"] as? String, let sourcePage = URL(string: rawPage),
                  facebookVideoID(for: sourcePage) == id else { return }
            for key in ["hd_src", "sd_src"] {
                guard let raw = object[key] as? String, raw.utf8.count <= 8_192,
                      let url = try? validatedURL(raw), url.scheme == "https", url.port == nil || url.port == 443,
                      let host = url.host?.lowercased(),
                      host.hasSuffix(".fbcdn.net") || host.hasSuffix(".fbsbx.com"),
                      url.pathExtension.lowercased() == "mp4" else { continue }
                if seen.insert(raw).inserted {
                    found.append(MediaCandidate(url: url, title: "Facebook video · " + (key == "hd_src" ? "HD source" : "SD source"),
                        kind: .video, sourcePageURL: pageURL, mimeType: "video/mp4", quality: MediaQuality.from(url: url),
                        previewURL: previewURL))
                }
                // The public player supplies the preferred complete HD file,
                // with SD used only if HD is absent or invalid.
                break
            }
        }
        var attempts = 0
        for match in matches(pattern: "(?is)<script\\b[^>]*>(.*?)</script\\s*>", in: html).prefix(80) {
            guard let body = capture(match, 1, in: html) else { continue }
            let bytes = Array(body.utf8)
            var starts: [Int] = [], marked: Set<Int> = []
            var quote: UInt8?, escaped = false, lineComment = false, blockComment = false, index = 0
            while index < bytes.count, attempts < 64, found.count < 20 {
                let byte = bytes[index], next = index + 1 < bytes.count ? bytes[index + 1] : 0
                if lineComment { if byte == 10 || byte == 13 { lineComment = false }; index += 1; continue }
                if blockComment { if byte == 42 && next == 47 { blockComment = false; index += 1 }; index += 1; continue }
                if let delimiter = quote {
                    if escaped { escaped = false }
                    else if byte == 92 { escaped = true }
                    else if byte == delimiter { quote = nil }
                    index += 1; continue
                }
                if byte == 47 && next == 47 { lineComment = true; index += 2; continue }
                if byte == 47 && next == 42 { blockComment = true; index += 2; continue }
                if byte == 34 || byte == 39 || byte == 96 {
                    if byte == 34, let start = starts.last, index + 10 <= bytes.count,
                       bytes[index..<(index + 10)].elementsEqual(Array("\"video_id\"".utf8)) {
                        var cursor = index + 10
                        while cursor < bytes.count, [9, 10, 13, 32].contains(bytes[cursor]) { cursor += 1 }
                        if cursor < bytes.count, bytes[cursor] == 58 { marked.insert(start) }
                    }
                    quote = byte
                } else if byte == 123 {
                    guard starts.count < 128 else { break }
                    starts.append(index)
                } else if byte == 125, let start = starts.popLast(), marked.remove(start) != nil {
                    attempts += 1
                    accept(Data(bytes[start...index]))
                }
                index += 1
            }
        }
        return found
    }

    private static func inspectFacebookEmbed(_ pageURL: URL, coverHTML: String) async throws -> [MediaCandidate] {
        try Task.checkCancellation()
        let endpoint = try facebookEmbedURL(for: pageURL)
        let fetched = try await BoundedPageLoader.fetch(endpoint)
        try Task.checkCancellation()
        guard !fetched.isDirectFile, let returned = fetched.response.url,
              returned.scheme == "https", returned.host?.lowercased() == "www.facebook.com",
              returned.path == "/plugins/video.php",
              let parts = URLComponents(url: returned, resolvingAgainstBaseURL: false),
              let hrefs = parts.queryItems?.filter({ $0.name == "href" }), hrefs.count == 1,
              let href = hrefs.first?.value, let embeddedPage = URL(string: href),
              facebookVideoID(for: embeddedPage) == facebookVideoID(for: pageURL) else { throw FacebookVideoDiscoveryError.noVideo }
        var cover: URL?
        for tag in matches(pattern: "(?is)<meta\\b([^>]*)>", in: coverHTML) {
            let attrs = htmlAttributes(capture(tag, 1, in: coverHTML) ?? "")
            if attrs["property"]?.lowercased() == "og:image", let raw = attrs["content"],
               let url = resolve(raw, relativeTo: pageURL), url.scheme == "https" { cover = url; break }
        }
        let html = String(decoding: fetched.data, as: UTF8.self)
        let found = facebookEmbedCandidates(in: html, for: pageURL, previewURL: cover)
        guard !found.isEmpty else { throw FacebookVideoDiscoveryError.noVideo }
        return found
    }

    static func isSnapchatVideoURL(_ url: URL) -> Bool {
        guard url.absoluteString.utf8.count <= 8_192,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil,
              parts.port == nil || parts.port == 443,
              let host = parts.host?.lowercased(), ["snapchat.com", "www.snapchat.com", "story.snapchat.com"].contains(host),
              parts.percentEncodedPath == parts.path else { return false }
        return firstCapture(pattern: #"^/(?:spotlight|t)/([A-Za-z0-9_-]{1,128})/?$"#, in: parts.path) != nil
    }

    static func instagramReelID(for url: URL) -> String? {
        guard url.absoluteString.utf8.count <= 8_192,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil,
              parts.port == nil || parts.port == 443,
              let host = parts.host?.lowercased(), ["instagram.com", "www.instagram.com", "m.instagram.com"].contains(host),
              parts.percentEncodedPath == parts.path else { return nil }
        return firstCapture(pattern: #"^/(?:reel|reels)/([A-Za-z0-9_-]{1,100})/?$"#, in: parts.path)
    }

    /// A known Reel page must never offer its cover, avatars or other images
    /// as the requested video. Other pages, including photo carousels, retain
    /// their complete result list. The original signed media URLs are kept.
    static func reelCandidates(in candidates: [MediaCandidate], pageURL: URL) -> [MediaCandidate] {
        guard isInstagramReelURL(pageURL) || isSnapchatVideoURL(pageURL) || isFacebookVideoURL(pageURL) else { return candidates }
        return candidates.compactMap { reelCandidate($0) }
    }

    private static func reelCandidate(_ candidate: MediaCandidate) -> MediaCandidate? {
        guard candidate.kind == .video || candidate.kind == .stream else { return nil }
        let urlKind = kind(for: candidate.url)
        let mime = DownloadPolicy.mime(candidate.mimeType)
        let isPlaybackStream = kind(for: candidate.url, mimeType: candidate.mimeType) == .stream
        guard urlKind != .image, urlKind != .audio,
              !mime.hasPrefix("image/"), !mime.hasPrefix("audio/") || isPlaybackStream,
              !["text/html", "application/xhtml+xml"].contains(mime) else { return nil }
        if candidate.url.scheme?.lowercased() == "blob" {
            var stream = candidate
            stream.kind = .stream
            return stream
        }
        guard let url = try? validatedURL(candidate.url.absoluteString),
              url.scheme == "https", url == candidate.url else { return nil }
        if isPlaybackStream {
            var stream = candidate
            stream.kind = .stream
            return stream
        }
        return candidate
    }

    /// Link-only video searches skip static previews before they consume the
    /// page's candidate limit. Directly shared files do not use this filter.
    static func videoSearchCandidate(_ candidate: MediaCandidate) -> MediaCandidate? {
        if candidate.kind == .image {
            let mime = DownloadPolicy.mime(candidate.mimeType)
            let suffix = candidate.url.pathExtension.lowercased()
            guard (suffix == "gif" && (mime.isEmpty || mime == "image/gif")) ||
                  (suffix.isEmpty && mime == "image/gif"),
                  let url = try? validatedURL(candidate.url.absoluteString),
                  url.scheme == "https", url == candidate.url else { return nil }
            return candidate
        }
        return reelCandidate(candidate)
    }

    static func isSharedPagePicture(_ candidate: MediaCandidate) -> Bool {
        let mime = DownloadPolicy.mime(candidate.mimeType)
        guard candidate.kind == .image, candidate.isCover != true,
              let url = try? validatedURL(candidate.url.absoluteString), url == candidate.url, url.scheme == "https",
              mime.isEmpty || mime.hasPrefix("image/") else { return false }
        let urlKind = kind(for: url)
        return urlKind == .image || (urlKind == .file && (url.pathExtension.isEmpty || mime.hasPrefix("image/")))
    }

    private static func inspectPixiv(_ pageURL: URL) async throws -> [MediaCandidate] {
        do {
            try Task.checkCancellation()
            let request = try PixivPostDiscovery.metadataRequest(for: pageURL)
            let metadata = try await BoundedPageLoader.fetchJSON(request).data
            try Task.checkCancellation()
            let extra = try PixivPostDiscovery.supplementalRequest(for: pageURL, metadata: metadata)
            let data: Data?
            if let extra { data = try await BoundedPageLoader.fetchJSON(extra).data }
            else { data = nil }
            try Task.checkCancellation()
            return try PixivPostDiscovery.candidates(metadata: metadata,
                pages: extra?.url?.path.hasSuffix("/pages") == true ? data : nil,
                ugoira: extra?.url?.path.hasSuffix("/ugoira_meta") == true ? data : nil, for: pageURL)
        } catch {
            throw ArtworkLookupFailure.wrapping(error, for: pageURL)
        }
    }

    static func inspectSoundCloud(_ url: URL, configuration: URLSessionConfiguration? = nil) async throws -> SoundCloudTrack.Page {
        try Task.checkCancellation()
        guard SoundCloudTrack.accepts(url) else { throw DownloaderError.invalidURL }
        let start = SoundCloudTrack.canonicalPage(url) ?? url
        let fetched = try await BoundedPageLoader.fetchSoundCloud(start, configuration: configuration)
        guard let finalURL = fetched.response.url, let track = SoundCloudTrack.page(in: fetched.data, at: finalURL) else {
            throw DownloaderError.invalidResponse
        }
        try Task.checkCancellation()
        return track
    }

    static func inspectTikTok(_ url: URL, configuration: URLSessionConfiguration? = nil) async throws -> PageMediaResult {
        try Task.checkCancellation()
        guard TikTokVideoDiscovery.accepts(url) else { throw TikTokVideoError.chooseVideo }
        let fetched = try await BoundedPageLoader.fetchTikTok(url, configuration: configuration)
        try Task.checkCancellation()
        guard let page = fetched.response.url, TikTokVideoDiscovery.postID(for: page) != nil else {
            throw TikTokVideoError.unavailable
        }
        return try TikTokVideoDiscovery.result(in: fetched.data, for: page)
    }

    static func inspectReddit(_ url: URL, configuration: URLSessionConfiguration? = nil) async throws -> PageMediaResult {
        try Task.checkCancellation()
        if let image = RedditPostDiscovery.wrappedImage(for: url) {
            return PageMediaResult(pageURL: url, candidates: [image], mode: .generic, explanation: "Choose what to save.", capped: false)
        }
        let start = try RedditPostDiscovery.lookupURL(for: url)
        let fetched = try await BoundedPageLoader.fetchReddit(start, scope: .post(url), configuration: configuration)
        guard let finalURL = fetched.response.url, RedditPostDiscovery.postID(for: finalURL) != nil else {
            throw RedditDiscoveryError.unavailable
        }
        let page = try RedditPostDiscovery.lookupURL(for: finalURL)
        try Task.checkCancellation()
        var media = try RedditPostDiscovery.candidates(html: fetched.data, for: page)
        if media.isEmpty, let metadata = RedditPostDiscovery.metadataURL(for: page) {
            let response = try await BoundedPageLoader.fetchReddit(metadata, scope: .metadata(metadata), configuration: configuration)
            media = try RedditPostDiscovery.candidates(metadata: response.data, for: page)
        }
        try Task.checkCancellation()
        guard !media.isEmpty else { throw RedditDiscoveryError.noAttachments }
        return PageMediaResult(pageURL: page, candidates: media, mode: .generic,
                               explanation: "Choose what to save.", capped: media.count == DownloadPolicy.maximumCandidates)
    }

    static func inspect(_ url: URL, videosOnly: Bool = false, forSharedLink: Bool = false) async throws -> [MediaCandidate] {
        let safeURL = try validatedURL(url.absoluteString)
        let requestedStory = InstagramPostDiscovery.story(for: safeURL)
        let requestedReelURL = isInstagramReelURL(safeURL) ? safeURL : nil
        let requestedSnapchatURL = isSnapchatVideoURL(safeURL) ? safeURL : nil
        let requestedFacebookURL = isFacebookVideoURL(safeURL) ? safeURL : nil
        if videosOnly || forSharedLink, PageMediaDiscovery.isInstagramSignInURL(safeURL) {
            throw DownloaderError.authenticationRequired
        }
        // An X post needs its own attachment lookup. Generic page images can
        // be avatars or previews and must never stand in for the post's GIF.
        if XPostDiscovery.isWebsiteURL(safeURL) && !XPostDiscovery.isPostURL(safeURL) {
            throw XPostDiscoveryError.choosePost
        }
        if XPostDiscovery.isPostURL(safeURL) {
            return try await XPostDiscovery.inspect(safeURL)
        }
        if YouTubeDiscovery.isWebsiteURL(safeURL) {
            return try await YouTubeDiscovery.inspect(safeURL).candidates
        }
        if TikTokVideoDiscovery.isWebsiteURL(safeURL) {
            return try await inspectTikTok(safeURL).candidates
        }
        if RedditPostDiscovery.isWebsiteURL(safeURL) {
            return try await inspectReddit(safeURL).candidates
        }
        if PixivPostDiscovery.postID(for: safeURL) != nil {
            return try await inspectPixiv(safeURL)
        }
        let directKind = kind(for: safeURL)
        if directKind == .stream { throw DownloaderError.unsupportedStream }
        let fileExtensions = ["pdf", "zip", "gz", "7z", "rar", "txt", "csv", "json", "epub", "doc", "docx", "xlsx", "pptx"]
        if directKind != .file || fileExtensions.contains(safeURL.pathExtension.lowercased()) {
            return [MediaCandidate(url: safeURL, title: title(for: safeURL), kind: directKind,
                                   quality: directKind == .video || safeURL.pathExtension.lowercased() == "gif" ? MediaQuality.from(url: safeURL) : nil)]
        }
        let fetched: PageFetchResult
        do { fetched = try await BoundedPageLoader.fetch(InstagramPostDiscovery.lookupURL(for: safeURL)) }
        catch is CancellationError { throw CancellationError() }
        catch {
            if requestedStory != nil, let error = error as? DownloaderError {
                switch error {
                case .authenticationRequired, .httpStatus(404), .httpStatus(410):
                    throw InstagramPostDiscovery.LookupError.storyUnavailable
                default: break
                }
            }
            // A profile video's public page can refuse the lookup while its
            // own public embedded player still exposes the complete file.
            guard facebookVideoID(for: safeURL) != nil,
                  let failure = error as? DownloaderError, case .authenticationRequired = failure else { throw error }
            return try await inspectFacebookEmbed(safeURL, coverHTML: "")
        }
        guard let finalURL = fetched.response.url else { throw DownloaderError.invalidResponse }
        let returnedStory = InstagramPostDiscovery.story(for: finalURL)
        if let requestedStory, returnedStory != requestedStory || fetched.isDirectFile {
            throw InstagramPostDiscovery.LookupError.storyUnavailable
        }
        if returnedStory != nil, fetched.isDirectFile { throw InstagramPostDiscovery.LookupError.storyUnavailable }
        if JoyReactorPostDiscovery.postID(for: safeURL) != nil,
           !JoyReactorPostDiscovery.isSamePost(safeURL, finalURL) {
            throw ArtworkLookupFailure.wrapping(DownloaderError.noMedia, for: safeURL)
        }
        if PixivPostDiscovery.postID(for: finalURL) != nil {
            guard requestedFacebookURL == nil, requestedSnapchatURL == nil, requestedReelURL == nil else {
                throw DownloaderError.noMedia
            }
            return try await inspectPixiv(finalURL)
        }
        if videosOnly || forSharedLink, PageMediaDiscovery.isInstagramSignInURL(finalURL) {
            throw DownloaderError.authenticationRequired
        }
        // Apply the same rule after a short link redirects onto X.
        if XPostDiscovery.isWebsiteURL(finalURL) || XPostDiscovery.isPostURL(finalURL) {
            guard requestedFacebookURL == nil else { throw FacebookVideoDiscoveryError.noVideo }
            guard requestedSnapchatURL == nil else { throw DownloaderError.noMedia }
            guard requestedReelURL == nil else { throw InstagramReelDiscoveryError.noVideo }
            guard XPostDiscovery.isPostURL(finalURL) else { throw XPostDiscoveryError.choosePost }
            do { return try await XPostDiscovery.inspect(finalURL) }
            catch {
                try Task.checkCancellation()
                throw XPostLookupFailure(pageURL: finalURL, underlying: error)
            }
        }
        if YouTubeDiscovery.isWebsiteURL(finalURL) {
            guard requestedFacebookURL == nil else { throw FacebookVideoDiscoveryError.noVideo }
            guard requestedSnapchatURL == nil else { throw DownloaderError.noMedia }
            guard requestedReelURL == nil else { throw InstagramReelDiscoveryError.noVideo }
            return try YouTubeDiscovery.result(in: fetched.data, for: finalURL).candidates
        }
        if fetched.isDirectFile {
            // An artwork page itself returning binary data cannot establish
            // ownership of an original. Keep its page available for recovery.
            if JoyReactorPostDiscovery.postID(for: finalURL) != nil || Rule34PostDiscovery.postID(for: finalURL) != nil {
                throw ArtworkLookupFailure.wrapping(DownloaderError.noMedia, for: finalURL)
            }
            let detectedKind = kind(for: finalURL, mimeType: fetched.response.mimeType)
            let resolvedKind = detectedKind == .file ? (DownloadDiskStore.sniffKind(fetched.data) ?? .file) : detectedKind
            let reelPageURL = requestedReelURL ?? requestedSnapchatURL ?? requestedFacebookURL
                ?? (isInstagramReelURL(finalURL) || isSnapchatVideoURL(finalURL) || isFacebookVideoURL(finalURL) ? finalURL : nil)
            let candidate = MediaCandidate(url: finalURL,
                                           title: DownloadPolicy.cleanTitle(fetched.response.suggestedFilename ?? title(for: finalURL)),
                                           kind: resolvedKind, sourcePageURL: reelPageURL, mimeType: fetched.response.mimeType,
                                           quality: resolvedKind == .video || finalURL.pathExtension.lowercased() == "gif" ? MediaQuality.from(url: finalURL) : nil,
                                           byteCount: MediaFileSize.bytes(from: fetched.response))
            if let reelPageURL {
                let found = reelCandidates(in: [candidate], pageURL: reelPageURL)
                guard !found.isEmpty else {
                    if isInstagramReelURL(reelPageURL) { throw InstagramReelDiscoveryError.noVideo }
                    if isFacebookVideoURL(reelPageURL) { throw FacebookVideoDiscoveryError.noVideo }
                    throw DownloaderError.noMedia
                }
                return found
            }
            return [candidate]
        }
        let encoding: String.Encoding = fetched.response.textEncodingName?.lowercased() == "iso-8859-1" ? .isoLatin1 : .utf8
        let html = String(data: fetched.data, encoding: encoding) ?? String(decoding: fetched.data, as: UTF8.self)
        if let id = FacebookPostDiscovery.postID(for: safeURL), FacebookPostDiscovery.postID(for: finalURL) != id { throw DownloaderError.noMedia }
        if let id = FacebookPostDiscovery.photoID(for: safeURL), FacebookPostDiscovery.photoID(for: finalURL) != id { throw DownloaderError.noMedia }
        let facebookPost = FacebookPostDiscovery.isMediaPostURL(safeURL)
            && (FacebookPostDiscovery.postID(for: finalURL) != nil || FacebookPostDiscovery.photoID(for: finalURL) != nil)
            ? FacebookPostDiscovery.media(in: html, for: finalURL) : nil
        let found = facebookPost?.candidates ?? candidates(in: html, pageURL: finalURL, requestedURL: safeURL,
                                                          videosOnly: videosOnly, forSharedLink: forSharedLink)
        if found.isEmpty {
            if returnedStory != nil { throw InstagramPostDiscovery.LookupError.storyUnavailable }
            if let postID = FacebookPostDiscovery.postID(for: safeURL),
               FacebookPostDiscovery.postID(for: finalURL) == postID {
                if let media = facebookPost, media.videoIDs.count == 1, let id = media.videoIDs.first,
                   let page = URL(string: "https://www.facebook.com/watch/?v=" + id) {
                    do {
                        return try await inspectFacebookEmbed(page, coverHTML: "").map { candidate in
                            var candidate = candidate; candidate.sourcePageURL = finalURL; return candidate
                        }
                    } catch is CancellationError { throw CancellationError() }
                    catch { throw FacebookVideoDiscoveryError.noVideo }
                }
            }
            if requestedFacebookURL != nil || isFacebookVideoURL(finalURL) {
                guard facebookVideoID(for: finalURL) != nil else { throw FacebookVideoDiscoveryError.noVideo }
                do { return try await inspectFacebookEmbed(finalURL, coverHTML: html) }
                catch is CancellationError { throw CancellationError() }
                catch { throw FacebookVideoDiscoveryError.noVideo }
            }
            if let id = InstagramPostDiscovery.postID(for: safeURL) {
                if InstagramPostDiscovery.postID(for: finalURL) == id,
                   let embed = InstagramPostDiscovery.embedURL(for: safeURL) {
                    do {
                        let photo = try await BoundedPageLoader.fetch(embed)
                        if !photo.isDirectFile, let responseURL = photo.response.url,
                           var candidate = InstagramPostDiscovery.embeddedPhoto(in: String(decoding: photo.data, as: UTF8.self),
                                                                              from: responseURL, for: safeURL) {
                            candidate.instagramPostMusic = InstagramPostDiscovery.music(in: html, for: finalURL)
                            return [candidate]
                        }
                    } catch is CancellationError { throw CancellationError() }
                    catch { try Task.checkCancellation() }
                }
                throw InstagramPostDiscovery.LookupError.fullFrameUnavailable
            }
            if requestedReelURL != nil || isInstagramReelURL(finalURL) { throw InstagramReelDiscoveryError.noVideo }
            throw ArtworkLookupFailure.wrapping(DownloaderError.noMedia, for: finalURL)
        }
        guard let id = xVideosID(for: finalURL) else { return found }
        return try await resolveXVideosQuality(in: found, pageID: id)
    }

    static func resolveBrowserPageQuality(_ page: PageMediaResult,
                                          configuration: URLSessionConfiguration? = nil) async throws -> PageMediaResult {
        guard let id = xVideosID(for: page.pageURL) else { return page }
        var candidates = page.candidates
        if !candidates.contains(where: {
            HLSDownloadPolicy.source(for: $0) == .xVideos && $0.sourcePageURL.flatMap(xVideosID(for:)) == id
        }) {
            do {
                let lookup = try await SharedLinkDiscovery.inspect(page.pageURL)
                try Task.checkCancellation()
                if xVideosID(for: lookup.pageURL) == id {
                    let discovered = Dictionary(uniqueKeysWithValues: lookup.candidates.map { ($0.id, $0) })
                    candidates = candidates.map { observed in
                        guard let publicSource = discovered[observed.id] else { return observed }
                        var candidate = observed
                        candidate.previewURL = candidate.previewURL ?? publicSource.previewURL
                        candidate.quality = candidate.quality.map { $0.merged(with: publicSource.quality) } ?? publicSource.quality
                        return candidate
                    }
                    let observed = Set(candidates.map(\.id))
                    candidates += lookup.candidates.filter { !observed.contains($0.id) }
                        .prefix(max(0, DownloadPolicy.maximumCandidates - candidates.count))
                }
            } catch is CancellationError { throw CancellationError() }
            catch { try Task.checkCancellation() }
        } else {
            candidates = try await resolveXVideosQuality(in: candidates, pageID: id, configuration: configuration)
        }
        return PageMediaResult(pageURL: page.pageURL, candidates: candidates, mode: page.mode,
                               explanation: page.explanation, capped: page.capped)
    }

    private static func resolveXVideosQuality(in candidates: [MediaCandidate], pageID: String,
                                             configuration: URLSessionConfiguration? = nil) async throws -> [MediaCandidate] {
        guard let master = candidates.first(where: {
            HLSDownloadPolicy.source(for: $0) == .xVideos && $0.hlsVariantURL == nil
                && $0.sourcePageURL.flatMap(xVideosID(for:)) == pageID
        }) else { return candidates }
        do {
            let response = try await BoundedPageLoader.fetchXVideosManifest(master.url, configuration: configuration)
            guard let url = response.response.url else { return candidates }
            let parsed = try HLSPlaylist.parse(response.data, url: url, source: .xVideos)
            guard case .master(let playlist) = parsed else { return candidates }
            let ordered = xVideosRenditions(in: playlist, original: master)
            // The existing MP4 assembler requires fragmented MP4 VOD. A
            // master can also advertise MPEG-TS, live or encrypted variants.
            let checked = Array(ordered.prefix(3))
            let supported = await withTaskGroup(of: Int?.self, returning: Set<Int>.self) { group in
                for (index, candidate) in checked.enumerated() {
                    guard let videoURL = candidate.hlsVariantURL,
                          let variant = playlist.variants.first(where: { $0.url == videoURL }) else { continue }
                    group.addTask {
                        do {
                            guard try await xVideosFMP4Playlist(videoURL, configuration: configuration),
                                  try await xVideosFMP4Playlist(playlist.audioRendition(for: variant)?.url,
                                                                configuration: configuration) else { return nil }
                            return index
                        } catch { return nil }
                    }
                }
                var accepted: Set<Int> = []
                for await index in group { if let index { accepted.insert(index) } }
                return accepted
            }
            try Task.checkCancellation()
            if let index = supported.min() {
                var results = candidates.map { $0.id == master.id ? checked[index] : $0 }
                // Preserve evidence of a higher advertised rendition even
                // when the lower one is the best that can be saved here.
                if index != 0, let highest = ordered.first, let address = highest.hlsVariantURL,
                   !results.contains(where: { $0.url == address }), results.count < DownloadPolicy.maximumCandidates {
                    results.append(MediaCandidate(url: address, title: highest.title, kind: .stream,
                                                  sourcePageURL: highest.sourcePageURL, mimeType: highest.mimeType,
                                                  quality: highest.quality, previewURL: highest.previewURL))
                }
                return MediaQuality.orderedCandidates(results)
            }
            // List the reported resolution even if Kimiko cannot save its
            // container. Other complete sources remain selectable.
            if var highest = ordered.first {
                highest.hlsVariantURL = nil
                return MediaQuality.orderedCandidates(candidates.map { $0.id == master.id ? highest : $0 })
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
        }
        return candidates
    }

    private static func xVideosRenditions(in playlist: HLSMasterPlaylist, original: MediaCandidate) -> [MediaCandidate] {
        let candidates = playlist.videoVariants.map { variant -> MediaCandidate in
            var candidate = original
            candidate.hlsVariantURL = variant.url
            if let resolution = variant.resolution {
                candidate.quality = MediaQuality(width: resolution.width, height: resolution.height, frameRate: nil,
                                                 bitrate: variant.averageBandwidth ?? variant.bandwidth, origin: .reported)
            } else {
                candidate.quality = MediaQuality.from(url: variant.url)
            }
            return candidate
        }
        return MediaQuality.orderedCandidates(candidates)
    }

    private static func xVideosFMP4Playlist(_ address: URL?, configuration: URLSessionConfiguration?) async throws -> Bool {
        guard let address else { return true }
        let response = try await BoundedPageLoader.fetchXVideosManifest(address, configuration: configuration)
        guard let url = response.response.url,
              case .media(let playlist) = try HLSPlaylist.parse(response.data, url: url, source: .xVideos) else { return false }
        return playlist.initialization != nil
    }

    /// Use only after a successful `inspect` call, never for browser DOM rows.
    /// A page's lone image may be a logo or preview. Only direct-file results
    /// and metadata belonging to the exact requested X post can skip review.
    static func automaticDownloadCandidate(in candidates: [MediaCandidate], requestedURL: URL) -> MediaCandidate? {
        guard candidates.count == 1, let candidate = candidates.first,
              let requestedURL = try? validatedURL(requestedURL.absoluteString),
              let fileURL = try? validatedURL(candidate.url.absoluteString),
              fileURL.scheme == "https", fileURL == candidate.url,
              candidate.kind != .stream, kind(for: fileURL, mimeType: candidate.mimeType) != .stream else { return nil }
        if let requestedPostID = XPostDiscovery.postID(for: requestedURL) {
            guard let sourcePageURL = candidate.sourcePageURL,
                  XPostDiscovery.postID(for: sourcePageURL) == requestedPostID else { return nil }
            return candidate
        }
        guard !XPostDiscovery.isWebsiteURL(requestedURL), !isInstagramReelURL(requestedURL),
              candidate.sourcePageURL == nil else { return nil }
        return candidate
    }

    static func candidates(in html: String, pageURL: URL, requestedURL: URL? = nil,
                           videosOnly: Bool = false, forSharedLink: Bool = false) -> [MediaCandidate] {
        guard html.utf8.count <= DownloadPolicy.maximumHTMLBytes,
              let safePageURL = try? validatedURL(pageURL.absoluteString) else { return [] }
        let story = InstagramPostDiscovery.story(for: safePageURL)
        if let requestedStory = requestedURL.flatMap(InstagramPostDiscovery.story(for:)), story != requestedStory { return [] }
        if let requestedURL, Rule34PostDiscovery.postID(for: requestedURL) != nil,
           !Rule34PostDiscovery.isSamePost(requestedURL, safePageURL) { return [] }
        if let requestedURL, let id = xVideosID(for: requestedURL),
           xVideosID(for: safePageURL) != id { return [] }
        if let requestedURL, let id = PixivPostDiscovery.postID(for: requestedURL),
           PixivPostDiscovery.postID(for: safePageURL) != id { return [] }
        if let requestedURL, JoyReactorPostDiscovery.postID(for: requestedURL) != nil,
           !JoyReactorPostDiscovery.isSamePost(requestedURL, safePageURL) { return [] }
        if JoyReactorPostDiscovery.postID(for: safePageURL) != nil {
            return JoyReactorPostDiscovery.candidates(in: html, for: safePageURL)
        }
        if Rule34PostDiscovery.postID(for: safePageURL) != nil {
            let sources = Rule34PostDiscovery.candidates(in: html, for: safePageURL)
            return videosOnly ? sources.compactMap(videoSearchCandidate) : sources
        }
        // Pixiv thumbnails and recommendations are never substitutes for its
        // exact-artwork JSON response or its animation archive and timings.
        if PixivPostDiscovery.postID(for: safePageURL) != nil { return [] }
        if let requestedURL, let id = FacebookPostDiscovery.photoID(for: requestedURL),
           FacebookPostDiscovery.photoID(for: safePageURL) != id { return [] }
        if let requestedURL, let id = FacebookPostDiscovery.postID(for: requestedURL),
           FacebookPostDiscovery.postID(for: safePageURL) != id { return [] }
        if FacebookPostDiscovery.photoID(for: safePageURL) != nil || FacebookPostDiscovery.postID(for: safePageURL) != nil {
            return FacebookPostDiscovery.media(in: html, for: safePageURL).candidates
        }
        if let requestedURL, let requestedID = InstagramPostDiscovery.mediaID(for: requestedURL),
           InstagramPostDiscovery.mediaID(for: safePageURL) != requestedID { return [] }
        if story != nil {
            let scoped = InstagramPostDiscovery.candidates(in: html, for: InstagramPostDiscovery.lookupURL(for: safePageURL))
            return videosOnly ? scoped.filter { $0.kind == .video } : scoped
        }
        if InstagramPostDiscovery.mediaID(for: safePageURL) != nil {
            let scoped = InstagramPostDiscovery.candidates(in: html, for: safePageURL)
            let videoOnly = isInstagramReelURL(safePageURL) || requestedURL.map(isInstagramReelURL) == true
            if InstagramPostDiscovery.postID(for: safePageURL) != nil || !scoped.isEmpty {
                return videoOnly ? scoped.filter { $0.kind == .video } : scoped
            }
        }
        // A login wall or another post reached by redirect is not the supplied
        // Reel. Do not inspect its avatars or unrelated players as a success.
        if let requestedURL, let requestedID = instagramReelID(for: requestedURL),
           instagramReelID(for: safePageURL) != requestedID { return [] }
        if let requestedURL, isFacebookVideoURL(requestedURL) {
            guard isFacebookVideoURL(safePageURL) else { return [] }
            if let id = facebookVideoID(for: requestedURL), facebookVideoID(for: safePageURL) != id { return [] }
        }
        let isReelPage = isInstagramReelURL(safePageURL)
        let isVideoPage = isReelPage || isFacebookVideoURL(safePageURL) || requestedURL.map(isFacebookVideoURL) == true || isSnapchatVideoURL(safePageURL)
            || requestedURL.map(isSnapchatVideoURL) == true
        let includePagePictures = forSharedLink && !videosOnly && !isVideoPage && xVideosID(for: safePageURL) == nil
        let rawMarkup = replacing(pattern: "(?is)<!--.*?-->", in: html, with: "")
        let markup = replacing(pattern: "(?is)<(script|style)\\b[^>]*>.*?</\\1\\s*>", in: rawMarkup, with: "")
        let pageTitle = firstCapture(pattern: "(?is)<title\\b[^>]*>(.*?)</title\\s*>", in: markup)
            .map { DownloadPolicy.cleanTitle(decodeEntities($0), fallback: title(for: safePageURL)) } ?? title(for: safePageURL)
        let tagMatches = matches(pattern: "(?is)<(/?)([a-z][a-z0-9:-]*)\\b([^<>]*?)>", in: markup)
        var baseURL = safePageURL
        for tag in tagMatches where capture(tag, 2, in: markup)?.lowercased() == "base" {
            let attrs = htmlAttributes(capture(tag, 3, in: markup) ?? "")
            if let href = attrs["href"], let base = resolve(href, relativeTo: safePageURL) { baseURL = base; break }
        }
        var output: [MediaCandidate] = []
        var seen: [String: Int] = [:]
        var pictures: [MediaCandidate] = []
        var seenPictures: Set<String> = []
        func append(_ raw: String?, kind suggestedKind: MediaKind?, mime: String? = nil,
                    title candidateTitle: String? = nil, quality: MediaQuality? = nil,
                    preview: URL? = nil, dimensions: (Int?, Int?) = (nil, nil),
                    literalURL: URL? = nil, pagePicture: Bool = false) {
            if isVideoPage, suggestedKind == .image || suggestedKind == .audio { return }
            guard let resolved = literalURL ?? raw.flatMap({ resolve($0, relativeTo: baseURL) }) else { return }
            let inferred = kind(for: resolved, mimeType: mime)
            let resolvedKind = inferred == .stream ? MediaKind.stream : (suggestedKind ?? inferred)
            if resolvedKind == .video, !isPlausibleVideoReference(resolved, mimeType: mime) { return }
            if resolvedKind == .image, isPageLoadingGIF(resolved, mimeType: mime, width: dimensions.0, height: dimensions.1) { return }
            var candidate = MediaCandidate(url: resolved,
                                           title: DownloadPolicy.cleanTitle(candidateTitle ?? pageTitle, fallback: title(for: resolved)),
                                           kind: resolvedKind, sourcePageURL: safePageURL, mimeType: mime,
                                           quality: resolvedKind == .video || resolvedKind == .stream || resolved.pathExtension.lowercased() == "gif"
                                            ? (quality ?? MediaQuality.from(url: resolved)) : nil, previewURL: preview)
            if isVideoPage {
                // Filter before inserting or counting a row. Covers and page
                // images cannot exhaust the cap before the video is reached.
                guard let accepted = reelCandidate(candidate) else { return }
                candidate = accepted
            }
            if videosOnly || forSharedLink {
                guard let accepted = videoSearchCandidate(candidate) else {
                    // Reserve the existing video/GIF slots. Page pictures fill
                    // the remaining choices after the scan, in document order.
                    if includePagePictures, pagePicture, isSharedPagePicture(candidate),
                       pictures.count < DownloadPolicy.maximumCandidates,
                       seenPictures.insert(candidate.id).inserted {
                        pictures.append(candidate)
                    }
                    return
                }
                candidate = accepted
            }
            if let index = seen[candidate.id] {
                let richer = output[index].quality.map { $0.merged(with: candidate.quality) } ?? candidate.quality
                let poster = output[index].previewURL ?? candidate.previewURL
                if output[index].kind == .file && candidate.kind != .file { output[index] = candidate }
                output[index].quality = richer
                output[index].previewURL = poster
                return
            }
            guard output.count < DownloadPolicy.maximumCandidates else { return }
            seen[candidate.id] = output.count
            output.append(candidate)
        }

        var metadata: [String: [String]] = [:]
        for tag in tagMatches where capture(tag, 2, in: markup)?.lowercased() == "meta" {
            let attrs = htmlAttributes(capture(tag, 3, in: markup) ?? "")
            if let key = attrs["property"] ?? attrs["name"], let value = attrs["content"] {
                metadata[key.lowercased(), default: []].append(value)
            }
        }
        let mediaTitle = metadata["og:title"]?.first ?? pageTitle
        let pagePoster = (metadata["og:image:secure_url"] ?? []) + (metadata["og:image"] ?? [])
            + (metadata["og:image:url"] ?? []) + (metadata["twitter:image"] ?? [])
        let ogPoster = pagePoster.lazy.compactMap { previewURL($0, relativeTo: baseURL) }.first
        if xVideosID(for: safePageURL) != nil {
            let player = xVideosPlayer(in: rawMarkup, pageURL: safePageURL)
            for url in player.sources {
                append(nil, kind: kind(for: url), title: mediaTitle, preview: player.poster ?? ogPoster, literalURL: url)
            }
        }
        let facebookSources = facebookVideoSources(in: html, pageURL: safePageURL)
        for source in facebookSources {
            // These are decoded JSON strings, not HTML attributes. A second
            // HTML-entity decode could change a signed query containing &amp;.
            guard let url = URL(string: source), seen[source] == nil else { continue }
            seen[source] = output.count
            output.append(MediaCandidate(url: url, title: DownloadPolicy.cleanTitle(mediaTitle), kind: .video,
                sourcePageURL: safePageURL, mimeType: "video/mp4", quality: MediaQuality.from(url: url)))
        }
        let ogVideoURLs = Set(["og:video", "og:video:url", "og:video:secure_url"].flatMap { metadata[$0] ?? [] })
        let ogQuality = ogVideoURLs.count == 1 ? MediaQuality.from(attributes: [
            "width": metadata["og:video:width"]?.first ?? "", "height": metadata["og:video:height"]?.first ?? ""
        ]) : nil
        for key in ["og:video", "og:video:url", "og:video:secure_url", "twitter:player:stream"] {
            let mime = key.hasPrefix("twitter") ? metadata["twitter:player:stream:content_type"]?.first : metadata["og:video:type"]?.first
            if ["text/html", "application/xhtml+xml"].contains(DownloadPolicy.mime(mime)) { continue }
            for value in metadata[key] ?? [] {
                // og:video frequently points at an HTML embed player. Only a
                // declared media type or actual media extension earns a row.
                guard let url = resolve(value, relativeTo: baseURL) else { continue }
                let inferred = kind(for: url, mimeType: mime)
                if inferred == .video || inferred == .stream {
                    append(value, kind: inferred, mime: mime, title: mediaTitle,
                           quality: key.hasPrefix("og:") ? ogQuality : nil, preview: ogPoster)
                }
            }
        }
        for key in ["og:audio", "og:audio:url", "og:audio:secure_url"] {
            let mime = metadata["og:audio:type"]?.first
            for value in metadata[key] ?? [] { append(value, kind: .audio, mime: mime, title: mediaTitle) }
        }
        for key in ["og:image", "og:image:url", "og:image:secure_url", "twitter:image", "twitter:image:src"] {
            for value in metadata[key] ?? [] { append(value, kind: .image, mime: metadata["og:image:type"]?.first, title: mediaTitle) }
        }

        var mediaContext: MediaKind?
        var mediaPoster: URL?
        for tag in tagMatches {
            guard let name = capture(tag, 2, in: markup)?.lowercased() else { continue }
            let closing = capture(tag, 1, in: markup) == "/"
            if closing {
                if name == "video" || name == "audio" { mediaContext = nil; mediaPoster = nil }
                continue
            }
            let attrs = htmlAttributes(capture(tag, 3, in: markup) ?? "")
            switch name {
            case "video", "audio":
                mediaContext = name == "video" ? .video : .audio
                mediaPoster = name == "video" ? previewURL(attrs["poster"], relativeTo: baseURL) : nil
                // HTML width/height on <video> describe its layout, not the
                // coded source. Explicit data-quality metadata is separate.
                let qualityAttrs = attrs.filter { !["width", "height"].contains($0.key) }
                append(attrs["src"], kind: mediaContext, mime: attrs["type"],
                       quality: MediaQuality.from(attributes: qualityAttrs), preview: mediaPoster)
                if name == "video" { append(attrs["poster"], kind: .image, title: pageTitle + " · poster") }
            case "source":
                append(attrs["src"], kind: mediaContext, mime: attrs["type"],
                       quality: MediaQuality.from(attributes: attrs), preview: mediaPoster)
                for source in srcset(attrs["data-srcset"] ?? attrs["srcset"]) {
                    append(source, kind: .image, mime: attrs["type"], pagePicture: mediaContext == nil)
                }
            case "img":
                let imageTitle = attrs["alt"].flatMap { $0.isEmpty ? nil : $0 } ?? pageTitle
                for key in ["data-original", "data-full", "data-gif", "data-lazy-src", "data-src"] {
                    append(attrs[key], kind: .image, title: imageTitle, pagePicture: true)
                }
                for source in srcset(attrs["data-srcset"] ?? attrs["srcset"]) {
                    append(source, kind: .image, title: imageTitle, pagePicture: true)
                }
                append(attrs["src"], kind: .image, title: imageTitle,
                       dimensions: (attrs["width"].flatMap { Int($0) }, attrs["height"].flatMap { Int($0) }), pagePicture: true)
            case "link":
                let rel = (attrs["rel"] ?? "").lowercased().split(separator: " ")
                if rel.contains("image_src") { append(attrs["href"], kind: .image) }
                if rel.contains("enclosure") { append(attrs["href"], kind: nil, mime: attrs["type"], quality: MediaQuality.from(attributes: attrs)) }
            case "a":
                if let href = attrs["href"], let url = resolve(href, relativeTo: baseURL), kind(for: url) != .file {
                    append(href, kind: nil, title: attrs["title"], quality: MediaQuality.from(attributes: attrs), pagePicture: true)
                }
            default: break
            }
            if let style = attrs["style"], style.utf8.count <= 8_192 {
                let references = matches(pattern: #"(?i)\burl\(\s*(?:"([^"]+)"|'([^']+)'|([^()\s]+))\s*\)"#, in: style)
                for reference in references.prefix(8) {
                    guard let raw = capture(reference, 1, in: style) ?? capture(reference, 2, in: style) ?? capture(reference, 3, in: style),
                          let url = resolve(raw, relativeTo: baseURL), kind(for: url) == .image else { continue }
                    append(nil, kind: .image, mime: url.pathExtension.lowercased() == "gif" ? "image/gif" : nil,
                           literalURL: url, pagePicture: true)
                }
            }
        }

        func walkJSON(_ value: Any, depth: Int = 0) {
            guard depth < 16, output.count < DownloadPolicy.maximumCandidates else { return }
            if let list = value as? [Any] { for child in list.prefix(500) { walkJSON(child, depth: depth + 1) }; return }
            guard let object = value as? [String: Any] else { return }
            let types = (object["@type"] as? [String]) ?? (object["@type"] as? String).map { [$0] } ?? []
            let type = types.joined(separator: " ").lowercased()
            let candidateKind: MediaKind? = type.contains("videoobject") ? .video : type.contains("audioobject") ? .audio : type.contains("imageobject") ? .image : nil
            let candidateTitle = object["name"] as? String ?? object["headline"] as? String ?? pageTitle
            let mime = object["encodingFormat"] as? String
            let quality = MediaQuality.from(payload: object)
            let thumbnail = (object["thumbnailUrl"] as? [String]) ?? (object["thumbnailUrl"] as? String).map { [$0] } ?? []
            let poster = candidateKind == .video ? thumbnail.prefix(8).lazy.compactMap { previewURL($0, relativeTo: baseURL) }.first : nil
            let content = object["contentUrl"] ?? object["contentURL"]
            if let value = content as? String { append(value, kind: candidateKind, mime: mime, title: candidateTitle, quality: quality, preview: poster) }
            if let values = content as? [String] { for value in values { append(value, kind: candidateKind, mime: mime, title: candidateTitle, quality: quality, preview: poster) } }
            if candidateKind == .image, let url = object["url"] as? String { append(url, kind: .image, mime: mime, title: candidateTitle) }
            for key in object.keys.sorted() {
                if let child = object[key], child is [String: Any] || child is [Any] { walkJSON(child, depth: depth + 1) }
            }
        }
        for script in matches(pattern: "(?is)<script\\b([^>]*)>(.*?)</script\\s*>", in: rawMarkup).prefix(40) {
            let attrs = htmlAttributes(capture(script, 1, in: rawMarkup) ?? "")
            guard DownloadPolicy.mime(attrs["type"]) == "application/ld+json",
                  let body = capture(script, 2, in: rawMarkup), let data = body.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { continue }
            walkJSON(json)
        }
        // Facebook OG images are retained only as optional covers attached to
        // an actual exposed video. A cover-only response still has no results.
        if !facebookSources.isEmpty {
            let ownFiles = Set(facebookSources)
            output.removeAll { !ownFiles.contains($0.url.absoluteString) }
        }
        if isFacebookVideoURL(safePageURL),
           let raw = metadata["og:image"]?.first,
           let cover = resolve(raw, relativeTo: baseURL) {
            for index in output.indices where output[index].kind == .video || output[index].kind == .stream {
                output[index].previewURL = cover
            }
        }
        let remainingSlots = max(0, DownloadPolicy.maximumCandidates - output.count)
        output.append(contentsOf: pictures.lazy.filter { seen[$0.id] == nil }.prefix(remainingSlots))
        return MediaQuality.orderedCandidates(output)
    }

    static func facebookPhotoOpenGraph(in html: String, for page: URL) -> MediaCandidate? {
        guard html.utf8.count <= DownloadPolicy.maximumHTMLBytes, let id = FacebookPostDiscovery.photoID(for: page) else { return nil }
        let metadata = openGraphMetadata(in: html, properties: ["og:url", "og:image"])
        if let canonical = metadata["og:url"] {
            guard let url = resolve(canonical, relativeTo: page), FacebookPostDiscovery.photoID(for: url) == id else { return nil }
        }
        guard let raw = metadata["og:image"], let url = resolve(raw, relativeTo: page),
              FacebookPostDiscovery.isMediaURL(url), !InstagramPostDiscovery.isCropped(url),
              !(url.host?.hasPrefix("static.") ?? false), !(url.host?.hasPrefix("external.") ?? false),
              !url.path.hasPrefix("/rsrc.php"),
              kind(for: url) != .video, kind(for: url) != .stream else { return nil }
        return MediaCandidate(url: url, title: "Facebook photo", kind: .image, sourcePageURL: page)
    }

    static func openGraphMetadata(in html: String, properties: Set<String>) -> [String: String] {
        var metadata: [String: String] = [:]
        for tag in matches(pattern: "(?is)<meta\\b([^>]*)>", in: html) {
            let attrs = htmlAttributes(capture(tag, 1, in: html) ?? "")
            if let key = attrs["property"]?.lowercased(), properties.contains(key), let value = attrs["content"] {
                metadata[key] = value
            }
        }
        return metadata
    }

    static func xVideosID(for url: URL) -> String? {
        guard url.scheme == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443,
              ["xvideos.com", "www.xvideos.com", "m.xvideos.com"].contains(url.host?.lowercased() ?? ""),
              let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath else { return nil }
        return firstCapture(pattern: #"^/video\.?([a-zA-Z0-9]{1,40})(?:/[^/]{0,400})?/?$"#, in: path)
    }

    static func isXVideosCDN(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased(), host == "xvideos-cdn.com" || host.hasSuffix(".xvideos-cdn.com") else { return false }
        return url.absoluteString.utf8.count <= 8_192
            && url.scheme == "https" && url.user == nil && url.password == nil
            && (url.port == nil || url.port == 443) && url.fragment == nil
    }

    private static func xVideosPlayer(in html: String, pageURL: URL) -> (sources: [URL], poster: URL?) {
        let calls = #"\bhtml5player\s*\.\s*(setVideoUrlHigh|setVideoUrlLow|setVideoHLS|setThumbUrl)\s*\(\s*(?:"((?:[^"\\\r\n]|\\.)*)"|'((?:[^'\\\r\n]|\\.)*)')\s*\)"#
        var fields: [String: Set<URL>] = [:]
        for script in matches(pattern: "(?is)<script\\b[^>]*>(.*?)</script\\s*>", in: html).prefix(80) {
            guard let body = capture(script, 1, in: html), body.utf8.count <= 524_288 else { continue }
            for call in matches(pattern: calls, in: body).prefix(32) {
                guard let key = capture(call, 1, in: body),
                      let raw = capture(call, 2, in: body) ?? capture(call, 3, in: body),
                      raw.utf8.count <= 8_192 else { continue }
                let value = raw.replacingOccurrences(of: #"\/"#, with: "/")
                    .replacingOccurrences(of: #"\u0026"#, with: "&", options: .caseInsensitive)
                guard !value.isEmpty, !value.contains("\\"),
                      let url = URL(string: value, relativeTo: pageURL)?.absoluteURL,
                      let checked = try? validatedURL(url.absoluteString), isXVideosCDN(checked) else { continue }
                fields[key, default: []].insert(checked)
            }
        }
        func unique(_ key: String) -> URL? {
            guard let values = fields[key], values.count == 1 else { return nil }
            return values.first
        }
        let videos = ["setVideoUrlHigh", "setVideoUrlLow"].compactMap(unique).filter { $0.pathExtension.lowercased() == "mp4" }
        let hls = unique("setVideoHLS").flatMap { $0.pathExtension.lowercased() == "m3u8" ? $0 : nil }
        let poster = unique("setThumbUrl").flatMap { MediaCandidate.checkedPreview($0.absoluteString) }
        return (videos + (hls.map { [$0] } ?? []), poster)
    }

    static func isPageLoadingGIF(_ url: URL, mimeType: String? = nil, width: Int? = nil, height: Int? = nil) -> Bool {
        guard url.pathExtension.lowercased() == "gif" || DownloadPolicy.mime(mimeType) == "image/gif" else { return false }
        if let width, let height, (1...2).contains(width), (1...2).contains(height) { return true }
        let name = url.deletingPathExtension().lastPathComponent.lowercased()
        return name.range(of: #"^(?:(?:(?:ajax|image|img|video)[-_])?(?:loading|loader|spinner|preloader|placeholder)(?:[-_]?(?:[0-9]+|small|large|dark|light|white|black))?|(?:1x1|spacer|blank|transparent|pixel|tracking[-_]pixel))$"#,
                          options: .regularExpression) != nil
    }

    private static func previewURL(_ raw: String?, relativeTo base: URL) -> URL? {
        guard let raw, let url = resolve(raw, relativeTo: base) else { return nil }
        return MediaCandidate.checkedPreview(url.absoluteString)
    }

    static func title(for url: URL) -> String {
        DownloadPolicy.cleanTitle(url.lastPathComponent.isEmpty ? (url.host ?? "Download") : url.lastPathComponent)
    }

    private static func resolve(_ raw: String, relativeTo base: URL) -> URL? {
        let decoded = decodeEntities(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !decoded.isEmpty, !decoded.hasPrefix("#"),
              let url = URL(string: decoded, relativeTo: base)?.absoluteURL else { return nil }
        return try? validatedURL(url.absoluteString)
    }

    private static func srcset(_ value: String?) -> [String] {
        guard let value = value else { return [] }
        var remaining = value[...]
        var output: [String] = []
        while !remaining.isEmpty && output.count < DownloadPolicy.maximumCandidates {
            remaining = remaining.drop(while: { $0.isWhitespace || $0 == "," })
            let token = remaining.prefix(while: { !$0.isWhitespace })
            guard !token.isEmpty else { break }
            remaining = remaining.dropFirst(token.count)
            var url = token
            if url.hasSuffix(",") {
                while url.hasSuffix(",") { url = url.dropLast() }
            } else {
                // Descriptors end at a comma. Commas inside a URL (such as
                // image-CDN transformation paths) are part of that URL.
                remaining = remaining.drop(while: { $0 != "," })
            }
            if !url.isEmpty { output.append(String(url)) }
        }
        return output
    }

    static func htmlAttributes(_ source: String) -> [String: String] {
        var result: [String: String] = [:]
        let pattern = #"([a-zA-Z_:][a-zA-Z0-9_:.-]*)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+))"#
        for match in matches(pattern: pattern, in: source) {
            guard let key = capture(match, 1, in: source)?.lowercased(), result[key] == nil else { continue }
            let value = capture(match, 2, in: source) ?? capture(match, 3, in: source) ?? capture(match, 4, in: source) ?? ""
            result[key] = decodeEntities(value)
        }
        return result
    }

    static func decodeEntities(_ source: String) -> String {
        let named = ["amp": "&", "quot": "\"", "apos": "'", "lt": "<", "gt": ">", "nbsp": " "]
        var result = source
        for match in matches(pattern: "&(#x[0-9a-fA-F]+|#[0-9]+|amp|quot|apos|lt|gt|nbsp);", in: source).reversed() {
            guard let token = capture(match, 1, in: source), let range = Range(match.range, in: result) else { continue }
            var replacement = named[token]
            if token.hasPrefix("#x"), let number = UInt32(token.dropFirst(2), radix: 16), let scalar = UnicodeScalar(number) { replacement = String(scalar) }
            else if token.hasPrefix("#"), let number = UInt32(token.dropFirst()), let scalar = UnicodeScalar(number) { replacement = String(scalar) }
            if let replacement = replacement { result.replaceSubrange(range, with: replacement) }
        }
        return result
    }

    private static func matches(pattern: String, in source: String) -> [NSTextCheckingResult] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: source, range: NSRange(source.startIndex..., in: source))
    }

    private static func capture(_ match: NSTextCheckingResult, _ group: Int, in source: String) -> String? {
        guard group < match.numberOfRanges, let range = Range(match.range(at: group), in: source) else { return nil }
        return String(source[range])
    }

    private static func firstCapture(pattern: String, in source: String) -> String? {
        matches(pattern: pattern, in: source).first.flatMap { capture($0, 1, in: source) }
    }

    private static func replacing(pattern: String, in source: String, with replacement: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return source }
        return regex.stringByReplacingMatches(in: source, range: NSRange(source.startIndex..., in: source), withTemplate: replacement)
    }
}

enum InstagramReelDiscoveryError: LocalizedError {
    case noVideo

    var errorDescription: String? {
        "Instagram did not expose this Reel’s video. Check that the Reel is public and try sharing its link again."
    }
}

private struct PageFetchResult {
    let response: HTTPURLResponse
    let data: Data
    let isDirectFile: Bool
}

private enum RedditPageRequest {
    case post(URL)
    case metadata(URL)

    var accept: String {
        switch self {
        case .post: return "text/html,application/xhtml+xml"
        case .metadata: return "application/json"
        }
    }

    var readsHTML: Bool {
        if case .post = self { return true }
        return false
    }

    func allows(_ url: URL, redirecting: Bool = false) -> Bool {
        switch self {
        case .post(let initial): return RedditPostDiscovery.allowsLookup(from: initial, to: url)
        case .metadata(let expected): return !redirecting && url == expected
        }
    }
}

/// Uses delegate delivery rather than data(for:) so a page cannot allocate an
/// unbounded response in memory. A binary response is cancelled after headers
/// (or a small identifying prefix); the actual file uses a disk-backed task.
private final class BoundedPageLoader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<PageFetchResult, Error>?
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var cancelled = false
    private var response: HTTPURLResponse?
    private var data = Data()
    private var redirects = 0
    private var requiredJSONRequest: URLRequest?
    private var redditRequest: RedditPageRequest?
    private var soundCloudScope: URL?
    private var tikTokScope: URL?
    private var readsXVideosManifest = false
    private var artworkContext = ArtworkLookupFailure.Context()

    static func fetch(_ url: URL) async throws -> PageFetchResult {
        let loader = BoundedPageLoader()
        try loader.observeArtworkURL(url)
        var request = URLRequest(url: url)
        request.setValue("text/html,application/xhtml+xml,video/*,audio/*,image/*;q=0.9,*/*;q=0.5", forHTTPHeaderField: "Accept")
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { loader.start(request, continuation: $0) }
        }, onCancel: { loader.cancel() })
    }

    static func fetchJSON(_ request: URLRequest) async throws -> PageFetchResult {
        let loader = BoundedPageLoader()
        loader.requiredJSONRequest = request
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { loader.start(request, continuation: $0) }
        }, onCancel: { loader.cancel() })
    }

    static func fetchXVideosManifest(_ url: URL, configuration: URLSessionConfiguration?) async throws -> PageFetchResult {
        guard HLSDownloadPolicy.isTrustedResourceURL(url, source: .xVideos) else { throw HLSPlaylistError.untrustedURL }
        let loader = BoundedPageLoader()
        loader.readsXVideosManifest = true
        var request = URLRequest(url: url)
        request.setValue(HLSDownloadPolicy.Source.xVideos.referer, forHTTPHeaderField: "Referer")
        request.setValue("application/vnd.apple.mpegurl,application/x-mpegURL,*/*;q=0.3", forHTTPHeaderField: "Accept")
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation {
                loader.start(request, configuration: configuration, continuation: $0)
            }
        }, onCancel: { loader.cancel() })
    }

    static func fetchReddit(_ url: URL, scope: RedditPageRequest,
                            configuration: URLSessionConfiguration?) async throws -> PageFetchResult {
        let loader = BoundedPageLoader()
        loader.redditRequest = scope
        var request = URLRequest(url: url)
        request.setValue(scope.accept, forHTTPHeaderField: "Accept")
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation {
                loader.start(request, configuration: configuration, continuation: $0)
            }
        }, onCancel: { loader.cancel() })
    }

    static func fetchSoundCloud(_ url: URL, configuration: URLSessionConfiguration?) async throws -> PageFetchResult {
        let loader = BoundedPageLoader()
        loader.soundCloudScope = url
        var request = URLRequest(url: url)
        request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation {
                loader.start(request, configuration: configuration, continuation: $0)
            }
        }, onCancel: { loader.cancel() })
    }

    static func fetchTikTok(_ url: URL, configuration: URLSessionConfiguration?) async throws -> PageFetchResult {
        let loader = BoundedPageLoader()
        loader.tikTokScope = url
        var request = URLRequest(url: url)
        request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation {
                loader.start(request, configuration: configuration, continuation: $0)
            }
        }, onCancel: { loader.cancel() })
    }

    private func start(_ supplied: URLRequest, configuration suppliedConfiguration: URLSessionConfiguration? = nil,
                       continuation: CheckedContinuation<PageFetchResult, Error>) {
        lock.lock()
        if cancelled { lock.unlock(); continuation.resume(throwing: CancellationError()); return }
        self.continuation = continuation
        let configuration = (suppliedConfiguration?.copy() as? URLSessionConfiguration) ?? .ephemeral
        configuration.timeoutIntervalForRequest = readsXVideosManifest ? 5 : (soundCloudScope == nil ? 25 : 8)
        configuration.timeoutIntervalForResource = readsXVideosManifest ? 7 : (soundCloudScope == nil ? 45 : 12)
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.httpAdditionalHeaders = nil
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
        self.session = session
        var request = supplied
        request.httpShouldHandleCookies = false
        request.setValue("DylanDownloader/0.1", forHTTPHeaderField: "User-Agent")
        self.task = session.dataTask(with: request)
        self.task?.resume()
        lock.unlock()
    }

    private func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
        finish(.failure(CancellationError()))
    }

    private func finish(_ result: Result<PageFetchResult, Error>) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        let session = self.session
        self.session = nil
        self.task = nil
        let artworkURL = artworkContext.pageURL
        lock.unlock()
        continuation?.resume(with: result.mapError { ArtworkLookupFailure.wrapping($0, for: artworkURL) })
        session?.invalidateAndCancel()
    }

    private func observeArtworkURL(_ url: URL) throws {
        lock.lock()
        defer { lock.unlock() }
        try artworkContext.observe(url)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let response = response as? HTTPURLResponse, let url = response.url else {
            completionHandler(.cancel); finish(.failure(DownloaderError.invalidResponse)); return
        }
        do {
            _ = try MediaDiscovery.validatedURL(url.absoluteString)
            if readsXVideosManifest, !HLSDownloadPolicy.isTrustedResourceURL(url, source: .xVideos) {
                throw HLSPlaylistError.untrustedURL
            }
            if requiredJSONRequest == nil { try observeArtworkURL(url) }
        }
        catch { completionHandler(.cancel); finish(.failure(error)); return }
        if let requiredJSONRequest {
            do { try PixivPostDiscovery.validateResponse(response, for: requiredJSONRequest) }
            catch { completionHandler(.cancel); finish(.failure(error)); return }
        }
        if let redditRequest {
            do {
                guard redditRequest.allows(url) else { throw RedditDiscoveryError.unavailable }
                if response.statusCode == 429 { throw RedditDiscoveryError.rateLimited }
                guard response.statusCode == 200 else { throw RedditDiscoveryError.unavailable }
                let mime = DownloadPolicy.mime(response.mimeType)
                guard redditRequest.accept.split(separator: ",").contains(where: { $0 == mime }) else {
                    throw RedditDiscoveryError.unavailable
                }
            } catch {
                completionHandler(.cancel); finish(.failure(error)); return
            }
        }
        if let tikTokScope {
            guard TikTokVideoDiscovery.allowsLookup(from: tikTokScope, to: url) else {
                completionHandler(.cancel); finish(.failure(TikTokVideoError.unavailable)); return
            }
            guard response.statusCode == 200 else {
                completionHandler(.cancel); finish(.failure(TikTokVideoError.httpStatus(response.statusCode))); return
            }
            guard ["text/html", "application/xhtml+xml"].contains(DownloadPolicy.mime(response.mimeType)) else {
                completionHandler(.cancel); finish(.failure(TikTokVideoError.unavailable)); return
            }
        }
        if response.statusCode == 401 || response.statusCode == 403 {
            completionHandler(.cancel); finish(.failure(DownloaderError.authenticationRequired)); return
        }
        guard response.statusCode == 200 else {
            completionHandler(.cancel); finish(.failure(DownloaderError.httpStatus(response.statusCode))); return
        }
        self.response = response
        let mime = DownloadPolicy.mime(response.mimeType)
        let kind = MediaDiscovery.kind(for: url, mimeType: mime)
        let isHTML = mime == "text/html" || mime == "application/xhtml+xml"
        if let soundCloudScope, !isHTML || !SoundCloudTrack.allowsLookup(from: soundCloudScope, to: url)
            || SoundCloudTrack.canonicalPage(url) == nil {
            completionHandler(.cancel); finish(.failure(DownloaderError.invalidResponse)); return
        }
        if readsXVideosManifest {
            guard !isHTML, !mime.hasPrefix("image/"),
                  response.expectedContentLength <= Int64(HLSDownloadPolicy.maximumManifestBytes) else {
                completionHandler(.cancel); finish(.failure(DownloaderError.invalidResponse)); return
            }
            completionHandler(.allow)
            return
        }
        let attachment = response.value(forHTTPHeaderField: "Content-Disposition")?.lowercased().hasPrefix("attachment") == true
        if redditRequest == nil && !isHTML && (kind != .file || attachment || ["application/octet-stream", "application/pdf", "application/zip"].contains(mime)) {
            completionHandler(.cancel)
            finish(.success(PageFetchResult(response: response, data: Data(), isDirectFile: true)))
            return
        }
        if redditRequest?.readsHTML != true && response.expectedContentLength > Int64(DownloadPolicy.maximumHTMLBytes) {
            completionHandler(.cancel); finish(.failure(DownloaderError.pageTooLarge)); return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive incoming: Data) {
        if !readsXVideosManifest, requiredJSONRequest == nil, redditRequest == nil, let response = response, data.isEmpty, DownloadDiskStore.sniffKind(incoming) != nil {
            finish(.success(PageFetchResult(response: response, data: incoming.prefix(24), isDirectFile: true)))
            return
        }
        let limit = readsXVideosManifest ? HLSDownloadPolicy.maximumManifestBytes : DownloadPolicy.maximumHTMLBytes
        let remaining = limit - data.count
        if redditRequest?.readsHTML == true, let response, incoming.count >= remaining {
            // The post precedes the discussion. Keep a bounded prefix so a
            // long comment thread cannot prevent reading its exact media tags.
            data.append(incoming.prefix(remaining))
            finish(.success(PageFetchResult(response: response, data: data, isDirectFile: false)))
            return
        }
        guard incoming.count <= remaining else { finish(.failure(DownloaderError.pageTooLarge)); return }
        data.append(incoming)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = error { finish(.failure(error)); return }
        guard let response = response else { finish(.failure(DownloaderError.invalidResponse)); return }
        finish(.success(PageFetchResult(response: response, data: data, isDirectFile: false)))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        if requiredJSONRequest != nil {
            let signIn = request.url?.host?.lowercased() == "accounts.pixiv.net" ||
                (["pixiv.net", "www.pixiv.net"].contains(request.url?.host?.lowercased() ?? "") && request.url?.path == "/login.php")
            let error: Error = signIn ? DownloaderError.authenticationRequired : PixivPostDiscovery.LookupError.unavailable
            completionHandler(nil); finish(.failure(error)); return
        }
        redirects += 1
        do {
            if let observed = response.url { try observeArtworkURL(observed) }
            guard let url = request.url else { throw DownloaderError.invalidResponse }
            if readsXVideosManifest, !HLSDownloadPolicy.isTrustedResourceURL(url, source: .xVideos) {
                throw HLSPlaylistError.untrustedURL
            }
            if let redditRequest, !redditRequest.allows(url, redirecting: true) {
                throw RedditDiscoveryError.unavailable
            }
            if let soundCloudScope {
                guard SoundCloudTrack.allowsLookup(from: soundCloudScope, to: url) else { throw DownloaderError.invalidResponse }
                if let track = SoundCloudTrack.canonicalPage(url) { self.soundCloudScope = track }
            }
            if let tikTokScope {
                if TikTokVideoDiscovery.isSignInURL(url) { throw TikTokVideoError.signInRequired }
                guard TikTokVideoDiscovery.allowsLookup(from: tikTokScope, to: url) else { throw TikTokVideoError.unavailable }
                if TikTokVideoDiscovery.postID(for: url) != nil { self.tikTokScope = url }
            }
            _ = try MediaDiscovery.validatedURL(url.absoluteString)
            try observeArtworkURL(url)
            guard redirects <= 10 else { throw DownloaderError.invalidResponse }
        } catch {
            completionHandler(nil); finish(.failure(error)); return
        }
        var safe = request
        safe.httpShouldHandleCookies = false
        safe.setValue(nil, forHTTPHeaderField: "Cookie")
        safe.setValue(nil, forHTTPHeaderField: "Authorization")
        completionHandler(safe)
    }
}

enum FacebookVideoDiscoveryError: LocalizedError {
    case noVideo
    var errorDescription: String? {
        "Facebook did not expose a downloadable video for this post. Share the individual video link and check that it is public. A shared link does not include your Facebook sign-in."
    }
}
