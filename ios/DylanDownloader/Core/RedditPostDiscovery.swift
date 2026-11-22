import Foundation

/// Resolves media belonging to one Reddit submission. Comment media, sidebar
/// previews and links inside a text post are outside the submission's media.
enum RedditPostDiscovery {
    private static let postHosts: Set<String> = ["reddit.com", "www.reddit.com", "old.reddit.com",
                                                "new.reddit.com", "m.reddit.com", "sh.reddit.com", "redd.it"]
    private static let imageTypes = ["jpg": "image/jpeg", "jpeg": "image/jpeg", "png": "image/png",
                                     "gif": "image/gif", "webp": "image/webp", "avif": "image/avif",
                                     "heic": "image/heic"]

    private enum Link: Equatable {
        case post(String, community: String?)
        case share(String, community: String)
    }

    static func isWebsiteURL(_ url: URL) -> Bool {
        secureParts(url)?.host.map { postHosts.contains($0.lowercased()) } == true
    }

    static func isPostLink(_ url: URL) -> Bool { link(url) != nil }

    static func postID(for url: URL) -> String? {
        if case .post(let id, _) = link(url) { return id }
        return nil
    }

    static func allowsLookup(from original: URL, to destination: URL) -> Bool {
        guard let source = link(original), let target = link(destination),
              let parts = secureParts(destination),
              !(parts.queryItems ?? []).contains(where: { ["js_challenge", "jsc_token", "solution"].contains($0.name.lowercased()) })
        else { return false }
        switch (source, target) {
        case (.post(let expected, _), .post(let observed, _)): return expected == observed
        case (.share(_, let expected), .post(_, let observed)): return expected == observed
        default: return source == target
        }
    }

    static func lookupURL(for url: URL) throws -> URL {
        guard link(url) != nil, var parts = secureParts(url) else { throw RedditDiscoveryError.choosePost }
        if let id = postID(for: url), parts.path.hasPrefix("/gallery/") {
            return URL(string: "https://www.reddit.com/comments/" + id + "/")!
        }
        parts.query = nil
        parts.fragment = nil
        guard let result = parts.url else { throw RedditDiscoveryError.choosePost }
        return result
    }

    static func metadataURL(for page: URL) -> URL? {
        guard let id = postID(for: page) else { return nil }
        return URL(string: "https://www.reddit.com/comments/" + id + ".json?raw_json=1&limit=1&depth=0")
    }

    static func wrappedImage(for url: URL) -> MediaCandidate? {
        guard let parts = secureParts(url), isWebsiteURL(url), ["/media", "/media/"].contains(parts.path) else { return nil }
        let values = (parts.queryItems ?? []).filter { $0.name == "url" }
        guard values.count == 1 else { return nil }
        return photo(values[0].value, title: "Reddit image", page: nil, unwrap: false)
    }

    static func candidates(html: Data, for page: URL) throws -> [MediaCandidate] {
        guard let id = postID(for: page) else { throw RedditDiscoveryError.unavailable }
        let document = String(decoding: html, as: UTF8.self)
        let markup = document.replacingOccurrences(of: #"(?is)<!--.*?-->|<script\b[^>]*>.*?</script\s*>"#,
                                                   with: "", options: .regularExpression)
        let selected = captures(#"(?is)<shreddit-post(?=[\s>])([^>]*)>(.*?)</shreddit-post\s*>"#, in: markup)
            .compactMap { groups -> (attributes: [String: String], body: String)? in
                let attributes = MediaDiscovery.htmlAttributes(groups[0])
                guard attributes["id"] == "t3_" + id || attributes["post-id"] == "t3_" + id else { return nil }
                return (attributes, groups[1])
            }
        guard selected.count == 1, let post = selected.first else {
            if document.range(of: "blocked by network security", options: .caseInsensitive) != nil
                || document.contains("jsc_token") || document.contains("js_challenge") {
                throw RedditDiscoveryError.unavailable
            }
            return []
        }
        guard post.body.range(of: "<shreddit-post", options: .caseInsensitive) == nil else { return [] }
        let title = DownloadPolicy.cleanTitle(post.attributes["post-title"] ?? "", fallback: "Reddit post")
        let source = post.attributes["content-href"]
        switch post.attributes["post-type"]?.lowercased() {
        case "image", "gif":
            if let image = photo(source, title: title, page: page) { return [image] }
            if post.attributes["post-type"]?.lowercased() == "image" {
                // Current Reddit also puts the post image in its own media slot.
                return tags("img", in: post.body)
                    .filter { $0["slot"] == "post-media-container" || $0["id"] == "post-image" }
                    .compactMap { photo($0["src"], title: title, page: page) }
                    .prefix(1).map { $0 }
            }
            return htmlVideo(source: source, body: post.body, animated: true, title: title, page: page)
        case "video":
            return htmlVideo(source: source, body: post.body, animated: false, title: title, page: page)
        case "gallery":
            let gallery = captures(#"(?is)<gallery-carousel\b[^>]*>(.*?)</gallery-carousel\s*>"#, in: post.body)
            guard gallery.count == 1, let body = gallery.first?.first else { return [] }
            return uniquePhotos(tags("img", in: body).compactMap { photo($0["src"], title: title, page: page) })
        default:
            // Some clients label a direct upload as a link. Only the
            // submission's declared first-party image is accepted there.
            return photo(source, title: title, page: page).map { [$0] } ?? []
        }
    }

    static func candidates(metadata: Data, for page: URL) throws -> [MediaCandidate] {
        guard let id = postID(for: page),
              let listings = try JSONSerialization.jsonObject(with: metadata) as? [[String: Any]],
              let listing = listings.first?["data"] as? [String: Any],
              let children = listing["children"] as? [[String: Any]] else { throw RedditDiscoveryError.unavailable }
        let matching = children.compactMap { child -> [String: Any]? in
            guard child["kind"] as? String == "t3", let post = child["data"] as? [String: Any],
                  post["id"] as? String == id else { return nil }
            return post
        }
        guard matching.count == 1, let post = matching.first,
              post["removed_by_category"] == nil || post["removed_by_category"] is NSNull else {
            throw RedditDiscoveryError.unavailable
        }
        let title = DownloadPolicy.cleanTitle(post["title"] as? String ?? "", fallback: "Reddit post")
        for key in ["secure_media", "media"] {
            guard let container = post[key] as? [String: Any],
                  let entry = container["reddit_video"] as? [String: Any],
                  let video = videoCandidate(
                    manifest: decodedURL(entry["dash_url"] as? String),
                    fallback: decodedURL(entry["fallback_url"] as? String),
                    animated: entry["is_gif"] as? Bool == true,
                    quality: MediaQuality.from(payload: entry), title: title, page: page
                  ) else { continue }
            return [video]
        }
        if let gallery = post["gallery_data"] as? [String: Any],
           let items = gallery["items"] as? [[String: Any]],
           let metadata = post["media_metadata"] as? [String: [String: Any]] {
            return uniquePhotos(items.prefix(DownloadPolicy.maximumCandidates).compactMap { item in
                guard let id = item["media_id"] as? String, let row = metadata[id],
                      row["status"] as? String != "failed", let original = row["s"] as? [String: Any] else { return nil }
                if let gif = photo(original["gif"] as? String, title: title, page: page) { return gif }
                if row["e"] as? String == "AnimatedImage",
                   let video = videoCandidate(manifest: nil, fallback: decodedURL(original["mp4"] as? String),
                                              animated: true, quality: nil, title: title, page: page) { return video }
                return photo(original["u"] as? String, title: title, page: page)
            })
        }
        let original = (post["url_overridden_by_dest"] ?? post["url"]) as? String
        return photo(original, title: title, page: page).map { [$0] } ?? []
    }

    static func isAttachment(_ candidate: MediaCandidate) -> Bool {
        guard let page = candidate.sourcePageURL, postID(for: page) != nil else { return false }
        if canDownloadVideo(candidate) { return true }
        if candidate.kind == .image { return imageMime(candidate.url) != nil }
        return candidate.kind == .video && candidate.animated == true && isTrackURL(candidate.url)
    }

    static func canDownloadVideo(_ candidate: MediaCandidate) -> Bool {
        candidate.kind == .stream && candidate.sourcePageURL.flatMap(postID(for:)) != nil
            && DownloadPolicy.mime(candidate.mimeType) == "application/dash+xml" && isManifestURL(candidate.url)
    }

    static func videoID(for url: URL) -> String? {
        guard let parts = secureParts(url), parts.host?.lowercased() == "v.redd.it", parts.fragment == nil,
              parts.percentEncodedPath == parts.path else { return nil }
        let path = parts.path.split(separator: "/")
        guard (1...2).contains(path.count), let id = path.first, validIdentifier(String(id)) else { return nil }
        return String(id)
    }

    static func isManifestURL(_ url: URL) -> Bool {
        videoID(for: url) != nil && url.lastPathComponent == "DASHPlaylist.mpd"
    }

    static func isTrackURL(_ url: URL) -> Bool {
        guard videoID(for: url) != nil,
              let parts = secureParts(url), parts.path.split(separator: "/").count == 2,
              ["mp4", "m4a"].contains(url.pathExtension.lowercased()) else { return false }
        return !(parts.queryItems ?? []).contains { ["range", "start", "end"].contains($0.name.lowercased()) }
    }

    private static func link(_ url: URL) -> Link? {
        guard isWebsiteURL(url), let parts = secureParts(url), parts.percentEncodedPath == parts.path else { return nil }
        let path = parts.path.split(separator: "/").map(String.init)
        if parts.host?.lowercased() == "redd.it" {
            return path.count == 1 && validIdentifier(path[0]) ? .post(path[0], community: nil) : nil
        }
        if path.count >= 4, path[0] == "r", validCommunity(path[1]) {
            let community = path[1].lowercased()
            if path.count <= 5, path[2] == "comments", validIdentifier(path[3]) { return .post(path[3], community: community) }
            if path.count == 4, path[2] == "s", path[3].range(of: #"^[A-Za-z0-9]{1,32}$"#, options: .regularExpression) != nil {
                return .share(path[3], community: community)
            }
        }
        if path.count >= 2, path.count <= 3, ["comments", "gallery"].contains(path[0]), validIdentifier(path[1]) {
            return .post(path[1], community: nil)
        }
        return nil
    }

    private static func htmlVideo(source: String?, body: String, animated: Bool, title: String, page: URL) -> [MediaCandidate] {
        let sources = tags("shreddit-player(?:-2)?", in: body).flatMap { [$0["playback-url"], $0["src"], $0["dash-url"]] }
        let urls = ([source] + sources).compactMap { decodedURL($0) }.filter {
            let leaf = $0.lastPathComponent
            return videoID(for: $0) == leaf || isManifestURL($0) || isTrackURL($0) || $0.pathExtension.lowercased() == "m3u8"
        }
        let ids = Set(urls.compactMap(videoID(for:)))
        guard ids.count == 1, let id = ids.first else { return [] }
        let playlist = urls.first(where: isManifestURL) ?? manifestURL(id)
        return videoCandidate(manifest: playlist, fallback: urls.first(where: isTrackURL), animated: animated,
                              quality: nil, title: title, page: page).map { [$0] } ?? []
    }

    private static func videoCandidate(manifest: URL?, fallback: URL?, animated: Bool, quality: MediaQuality?,
                                       title: String, page: URL) -> MediaCandidate? {
        let file = fallback.flatMap { isTrackURL($0) && $0.pathExtension.lowercased() == "mp4" ? $0 : nil }
        let playlist = manifest.flatMap { isManifestURL($0) ? $0 : nil }
        if let file, let playlist, videoID(for: file) != videoID(for: playlist) { return nil }
        if animated, let file {
            return MediaCandidate(url: file, title: title, kind: .video, sourcePageURL: page,
                                  mimeType: "video/mp4", quality: quality, animated: true)
        }
        guard let source = playlist ?? file.flatMap({ videoID(for: $0).flatMap(manifestURL) }) else { return nil }
        return MediaCandidate(url: source, title: title, kind: .stream, sourcePageURL: page,
                              mimeType: "application/dash+xml", animated: animated)
    }

    private static func manifestURL(_ id: String) -> URL? {
        URL(string: "https://v.redd.it/" + id + "/DASHPlaylist.mpd")
    }

    private static func photo(_ value: String?, title: String, page: URL?, unwrap: Bool = true) -> MediaCandidate? {
        guard let url = decodedURL(value) else { return nil }
        if unwrap, var wrapped = wrappedImage(for: url) {
            wrapped.title = title
            wrapped.sourcePageURL = page
            return wrapped
        }
        guard let mime = imageMime(url) else { return nil }
        return MediaCandidate(url: url, title: title, kind: .image, sourcePageURL: page,
                              mimeType: mime, animated: mime == "image/gif")
    }

    private static func imageMime(_ url: URL) -> String? {
        guard let parts = secureParts(url), let host = parts.host?.lowercased(),
              ["i.redd.it", "preview.redd.it"].contains(host), parts.fragment == nil,
              parts.percentEncodedPath == parts.path, parts.path.split(separator: "/").count == 1 else { return nil }
        return imageTypes[url.pathExtension.lowercased()]
    }

    private static func uniquePhotos(_ media: [MediaCandidate]) -> [MediaCandidate] {
        var seen = Set<String>()
        return media.filter { seen.insert($0.url.deletingPathExtension().lastPathComponent).inserted }
            .prefix(DownloadPolicy.maximumCandidates).map { $0 }
    }

    private static func decodedURL(_ raw: String?) -> URL? {
        guard let raw else { return nil }
        return try? MediaDiscovery.validatedURL(MediaDiscovery.decodeEntities(raw))
    }

    private static func secureParts(_ url: URL) -> URLComponents? {
        guard url.absoluteString.utf8.count <= 8_192,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil,
              parts.port == nil || parts.port == 443 else { return nil }
        return parts
    }

    private static func validIdentifier(_ value: String) -> Bool {
        value.range(of: #"^[a-z0-9]{1,24}$"#, options: .regularExpression) != nil
    }

    private static func validCommunity(_ value: String) -> Bool {
        value.range(of: #"^[A-Za-z0-9_]{1,32}$"#, options: .regularExpression) != nil
    }

    private static func tags(_ name: String, in markup: String) -> [[String: String]] {
        captures("(?is)<" + name + #"(?=[\s>])([^>]*)>"#, in: markup)
            .compactMap { $0.first.map(MediaDiscovery.htmlAttributes) }
    }

    private static func captures(_ pattern: String, in markup: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: markup, range: NSRange(markup.startIndex..., in: markup)).map { match in
            (1..<match.numberOfRanges).compactMap { index in
                Range(match.range(at: index), in: markup).map { String(markup[$0]) }
            }
        }
    }
}

enum RedditDiscoveryError: LocalizedError, Equatable {
    case choosePost, unavailable, noAttachments, unsupportedVideo, rateLimited

    var errorDescription: String? {
        switch self {
        case .choosePost: return "Share an individual Reddit post or image."
        case .unavailable: return "Reddit didn’t make this post available to Kimiko."
        case .noAttachments: return "This Reddit post didn’t provide a downloadable photo, GIF or video."
        case .unsupportedVideo: return "Reddit didn’t provide a complete supported video stream."
        case .rateLimited: return "Reddit is limiting requests. Try the post again later."
        }
    }
}
