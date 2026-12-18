import Foundation
import CoreFoundation

struct InstagramPostMusic: Codable, Hashable, Sendable {
    let postID: String
    let url: URL
    let startMilliseconds: Int
    let durationMilliseconds: Int?
}

/// Read exact Instagram attachment metadata. Generic sharing previews are excluded.
/// URLs are selected as supplied: signed crop/resize parameters are not edited.
enum InstagramPostDiscovery {
    // Instagram rotates the parameter names used to identify shared links.
    private static let shareTrackingKeys: Set<String> = [
        "igsh", "igshid", "igsi",
        "avpt", "bqrl", "cnvx", "cplk", "dlrf", "dmpr", "evlk", "exln", "fqnt", "gwpx", "hvrq",
        "jplx", "knvt", "lqvp", "mdxt", "obrf", "psln", "rpxt", "srtk", "vrfl", "xtok",
        "utm_source", "utm_medium", "utm_campaign", "utm_term", "utm_content"
    ]

    enum LookupError: LocalizedError {
        case fullFrameUnavailable, storyUnavailable

        var errorDescription: String? {
            switch self {
            case .fullFrameUnavailable:
                return "Instagram did not expose the full photo or video for this post. A cropped sharing preview was ignored. Open the post in Safari and share it after the media loads."
            case .storyUnavailable:
                return "Kimiko couldn’t find a file for this Instagram Story. If it’s still available, open it in Safari, sign in if Instagram asks, play the video, then share the Safari page with Save with Kimiko."
            }
        }
    }

    struct Story: Equatable {
        let username: String
        let id: String
    }

    private static let hosts: Set<String> = ["instagram.com", "www.instagram.com", "m.instagram.com"]

    private static func pageParts(_ url: URL) -> URLComponents? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "https", parts.user == nil, parts.password == nil,
              parts.port == nil || parts.port == 443, hosts.contains(parts.host?.lowercased() ?? ""),
              parts.percentEncodedPath == parts.path else { return nil }
        return parts
    }

    static func story(for url: URL) -> Story? {
        guard let path = pageParts(url)?.path,
              path.range(of: #"^/stories/[A-Za-z0-9._]{1,30}/[1-9][0-9]{0,19}/?$"#, options: .regularExpression) != nil else { return nil }
        let parts = path.split(separator: "/")
        let username = parts[1].lowercased()
        guard username != "highlights" else { return nil }
        return Story(username: username, id: String(parts[2]))
    }

    static func postID(for url: URL) -> String? {
        guard let p = pageParts(url) else { return nil }
        let parts = p.path.split(separator: "/")
        if parts.count == 3,
           parts[0].range(of: #"^[A-Za-z0-9._]{1,30}$"#, options: .regularExpression) == nil { return nil }
        guard parts.count == 2 || parts.count == 3, parts[parts.count - 2] == "p",
              let code = parts.last, code.count <= 100,
              code.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil else { return nil }
        return String(code)
    }

    static func mediaID(for url: URL) -> String? {
        postID(for: url) ?? MediaDiscovery.instagramReelID(for: url)
    }

    private enum AttachmentIdentity {
        case post(String)
        case story(Story)

        init?(url: URL) {
            if let story = InstagramPostDiscovery.story(for: url) { self = .story(story) }
            else if let id = InstagramPostDiscovery.mediaID(for: url) { self = .post(id) }
            else { return nil }
        }

        func matches(_ node: [String: Any]) -> Bool {
            switch self {
            case .post(let id):
                return (node["code"] as? String ?? node["shortcode"] as? String) == id
            case .story(let story):
                let ids = ["pk", "id", "media_id"].compactMap { InstagramPostDiscovery.storyMediaID(node[$0]) }
                guard !ids.isEmpty, ids.allSatisfy({ $0 == story.id }) else { return false }
                let owners = ["user", "owner"].compactMap { (node[$0] as? [String: Any])?["username"] as? String }
                return owners.allSatisfy { $0.lowercased() == story.username }
            }
        }
    }

    private static func storyMediaID(_ raw: Any?) -> String? {
        let value: String
        if let text = raw as? String { value = text }
        else if let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() { value = number.stringValue }
        else { return nil }
        // Keep the media ID as text. Instagram can append the owner ID with "_".
        guard value.utf8.count <= 41,
              value.range(of: #"^[1-9][0-9]{0,19}(?:_[1-9][0-9]{0,19})?$"#, options: .regularExpression) != nil else { return nil }
        return value.split(separator: "_").first.map(String.init)
    }

    private static func containsMedia(_ node: [String: Any], identity: AttachmentIdentity) -> Bool {
        if ["image_versions2", "display_resources", "carousel_media",
            "edge_sidecar_to_children", "video_versions", "video_url"].contains(where: { node[$0] != nil }) { return true }
        if case .story = identity { return node["display_url"] != nil || node["display_uri"] != nil }
        return false
    }

    private static func declaresVideo(_ item: [String: Any]) -> Bool {
        item["is_video"] as? Bool == true || (item["media_type"] as? NSNumber)?.intValue == 2
            || item["video_versions"] != nil || item["video_url"] != nil
    }

    static func candidates(in html: String, for pageURL: URL) -> [MediaCandidate] {
        candidates(in: mediaNodes(inHTML: html, for: pageURL), for: pageURL)
    }

    static func music(in html: String, for pageURL: URL) -> InstagramPostMusic? {
        guard let id = postID(for: pageURL) else { return nil }
        return mediaNodes(inHTML: html, for: pageURL).lazy.compactMap { music(in: $0, postID: id) }.first
    }

    private static func mediaNodes(inHTML html: String, for pageURL: URL) -> [[String: Any]] {
        guard html.utf8.count <= DownloadPolicy.maximumHTMLBytes, AttachmentIdentity(url: pageURL) != nil,
              let regex = try? NSRegularExpression(pattern: #"(?is)<script\b[^>]*\btype\s*=\s*["']application/(?:ld\+)?json["'][^>]*>(.*?)</script\s*>"#) else { return [] }
        var nodes: [[String: Any]] = []
        let matches = regex.matches(in: html, range: NSRange(html.startIndex..., in: html)).prefix(60)
        for match in matches {
            guard let range = Range(match.range(at: 1), in: html),
                  let data = String(html[range]).data(using: .utf8),
                  let root = try? JSONSerialization.jsonObject(with: data) else { continue }
            nodes.append(contentsOf: mediaNodes(in: root, for: pageURL))
        }
        return nodes
    }

    static func mediaNodes(in root: Any, for pageURL: URL) -> [[String: Any]] {
        guard let identity = AttachmentIdentity(url: pageURL) else { return [] }
        let photoPostID = postID(for: pageURL)
        var remaining = 50_000
        var nodes: [[String: Any]] = []
        func walk(_ value: Any, _ depth: Int) {
            guard remaining > 0, depth <= 60, nodes.count < 40 else { return }
            remaining -= 1
            if let node = value as? [String: Any] {
                if identity.matches(node) {
                    if containsMedia(node, identity: identity) {
                        nodes.append(node)
                        return
                    }
                    if let photoPostID, music(in: node, postID: photoPostID) != nil { nodes.append(node) }
                }
                for child in node.values { walk(child, depth + 1) }
            } else if let values = value as? [Any] {
                for child in values { walk(child, depth + 1) }
            }
        }
        walk(root, 0)
        return nodes
    }

    static func candidates(in nodes: [[String: Any]], for pageURL: URL) -> [MediaCandidate] {
        guard let identity = AttachmentIdentity(url: pageURL) else { return [] }
        let isStory = story(for: pageURL) != nil
        let owned = nodes.prefix(40).filter(identity.matches)
        let postMusic = postID(for: pageURL).flatMap { id in owned.lazy.compactMap { music(in: $0, postID: id) }.first }
        let storyHasVideo = isStory && owned.contains(where: declaresVideo)
        var output: [MediaCandidate] = [], seen = Set<String>()
        for node in owned {
            let edges = (node["edge_sidecar_to_children"] as? [String: Any])?["edges"] as? [[String: Any]]
            let items = isStory ? [node] : (node["carousel_media"] as? [[String: Any]] ?? edges?.compactMap { $0["node"] as? [String: Any] } ?? [node])
            guard items.count <= 20 else { continue }
            for (index, item) in items.enumerated() {
                let video = declaresVideo(item)
                if !video, storyHasVideo || MediaDiscovery.isInstagramReelURL(pageURL) { continue }
                if isStory, !video, (item["media_type"] as? NSNumber)?.intValue != 1, item["is_video"] as? Bool != false { continue }
                let dimensions = item["dimensions"] as? [String: Any] ?? [:]
                let originalW = number(item["original_width"] ?? dimensions["width"])
                let originalH = number(item["original_height"] ?? dimensions["height"])
                let image = item["image_versions2"] as? [String: Any] ?? [:]
                var versions = video ? item["video_versions"] as? [[String: Any]] ?? []
                    : image["candidates"] as? [[String: Any]] ?? item["display_resources"] as? [[String: Any]] ?? []
                if !video, let raw = item["display_uri"] as? String ?? item["display_url"] as? String { versions.append(["url": raw]) }
                if video, let raw = item["video_url"] as? String { versions.append(["url": raw]) }
                var best: (url: URL, score: Int64, width: Int?, height: Int?)?
                for version in versions.prefix(100) {
                    guard let raw = version["url"] as? String ?? version["src"] as? String,
                          let url = trustedURL(raw), (video ? MediaDiscovery.kind(for: url) == .video : !isCropped(url)) else { continue }
                    if isStory, !isStoryFile(url, kind: video ? .video : .image) { continue }
                    var width = number(version["width"] ?? version["config_width"])
                    var height = number(version["height"] ?? version["config_height"])
                    let stp = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "stp" }?.value
                    if !video, let w = width, let h = height, let ow = originalW, let oh = originalH,
                       abs((Double(w) / Double(h)) / (Double(ow) / Double(oh)) - 1) > 0.015 { continue }
                    var score = Int64(width ?? 0) * Int64(height ?? 0)
                    if !video, stp == nil, width == nil, height == nil {
                        width = originalW; height = originalH
                        score = Int64(width ?? 0) * Int64(height ?? 0)
                    } else if score == 0, let stp,
                              let expression = try? NSRegularExpression(pattern: #"(?:^|_)p([0-9]+)x([0-9]+)(?:_|$)"#),
                              let match = expression.firstMatch(in: stp, range: NSRange(stp.startIndex..., in: stp)),
                              let range = Range(match.range(at: 1), in: stp), let edge = Int64(stp[range]), edge > 0, edge <= 20000 {
                        score = edge * edge
                    }
                    if best == nil || score > best!.score { best = (url, score, width, height) }
                }
                guard let best, seen.insert(best.url.absoluteString).inserted else { continue }
                let title = (isStory ? "Instagram Story " : "Instagram ") + (video ? "video" : "photo")
                    + (items.count > 1 ? " · \(index + 1)" : "")
                let quality = best.width != nil && best.height != nil
                    ? MediaQuality(width: best.width, height: best.height, frameRate: nil, bitrate: nil, origin: .reported) : nil
                output.append(MediaCandidate(url: best.url, title: title, kind: video ? .video : .image,
                    sourcePageURL: pageURL, mimeType: video ? "video/mp4" : nil, quality: quality,
                    previewURL: video ? nil : best.url, instagramPostMusic: video ? nil : postMusic))
            }
        }
        return Array(output.prefix(20))
    }

    static func isCropped(_ url: URL) -> Bool {
        let stp = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "stp" }?.value ?? ""
        return url.path.range(of: #"/(?:c[0-9]|s[0-9]+x[0-9]+)"#, options: .regularExpression) != nil || stp.range(of: #"(?:^|_)c[0-9]|(?:^|_)s[0-9]+x[0-9]+"#, options: .regularExpression) != nil
    }

    private static func music(in node: [String: Any], postID: String) -> InstagramPostMusic? {
        let containers = [node["music_metadata"] as? [String: Any], node, node["clips_metadata"] as? [String: Any]].compactMap { $0 }
        // The post's start and overlap refer to the full progressive audio
        // asset. Instagram's separate web preview can play a different excerpt.
        if let info = containers.lazy.compactMap({ $0["music_info"] as? [String: Any] }).first {
            let asset = info["music_asset_info"] as? [String: Any]
            guard let timing = info["music_consumption_info"] as? [String: Any],
                  timing["should_mute_audio"] as? Bool != true,
                  let start = milliseconds(timing["audio_asset_start_time_in_ms"], in: 0...maximumMusicStart),
                  let url = musicURL(asset?["progressive_download_url"]) else { return nil }
            let duration = milliseconds(timing["overlap_duration_in_ms"], in: 1...maximumMusicDuration)
            if timing["overlap_duration_in_ms"] is NSNumber, duration == nil { return nil }
            return InstagramPostMusic(postID: postID, url: url, startMilliseconds: start, durationMilliseconds: duration)
        }
        if let original = containers.lazy.compactMap({ $0["original_sound_info"] as? [String: Any] }).first,
           original["should_mute_audio"] as? Bool != true, let url = musicURL(original["progressive_download_url"]) {
            return InstagramPostMusic(postID: postID, url: url, startMilliseconds: 0, durationMilliseconds: nil)
        }
        return nil
    }

    static let maximumMusicDuration = 90_000
    private static let maximumMusicStart = 86_400_000

    static func acceptsMusic(_ music: InstagramPostMusic, for photo: URL, on page: URL?) -> Bool {
        page.flatMap(postID(for:)) == music.postID && musicURL(music.url.absoluteString) == music.url &&
            completeMediaURL(photo.absoluteString) == photo && photo != music.url && !isCropped(photo) &&
            (0...maximumMusicStart).contains(music.startMilliseconds) &&
            (music.durationMilliseconds.map { (1...maximumMusicDuration).contains($0) } ?? true)
    }

    private static func milliseconds(_ raw: Any?, in range: ClosedRange<Int>) -> Int? {
        guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let value = Int(exactly: number.doubleValue), range.contains(value) else { return nil }
        return value
    }

    private static func musicURL(_ raw: Any?) -> URL? {
        guard let raw = raw as? String, let url = completeMediaURL(raw),
              ["", "m4a", "mp4"].contains(url.pathExtension.lowercased()) else { return nil }
        return url
    }

    static func completeMediaURL(_ raw: String) -> URL? {
        guard let url = trustedURL(raw), url.fragment == nil,
              !(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
                .contains(where: { ["bytestart", "byteend", "range"].contains($0.name.lowercased()) }) else { return nil }
        return url
    }

    private static func trustedURL(_ raw: String) -> URL? {
        guard raw.utf8.count <= 8192, let url = try? MediaDiscovery.validatedURL(raw),
              url.absoluteString == raw, url.scheme == "https", url.port == nil || url.port == 443,
              let host = url.host?.lowercased(), host.hasSuffix(".cdninstagram.com") || host.hasSuffix(".fbcdn.net") else { return nil }
        return url
    }

    static func isStoryFile(_ url: URL, kind: MediaKind) -> Bool {
        guard kind == .image || kind == .video, trustedURL(url.absoluteString) == url,
              MediaDiscovery.kind(for: url) == kind else { return false }
        if kind == .image { return !isCropped(url) }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return !query.contains { ["bytestart", "byteend", "range"].contains($0.name.lowercased()) }
    }

    /// Keep an exact post or Story while dropping Instagram’s known share tags.
    static func lookupURL(for url: URL) -> URL {
        guard let parts = pageParts(url) else { return url }
        guard (parts.queryItems ?? []).allSatisfy({ shareTrackingKeys.contains($0.name) }) else { return url }
        if let id = postID(for: url) { return URL(string: "https://www.instagram.com/p/" + id + "/") ?? url }
        if let story = story(for: url) {
            return URL(string: "https://www.instagram.com/stories/\(story.username)/\(story.id)/") ?? url
        }
        return url
    }

    static func embedURL(for post: URL) -> URL? {
        let page = lookupURL(for: post)
        guard postID(for: page) != nil, page.query == nil, page.host == "www.instagram.com" else { return nil }
        return page.appendingPathComponent("embed", isDirectory: true)
    }

    /// Instagram's public single-photo embed carries a separate uncropped
    /// image. Require both exact post links and disregard avatars, carousel
    /// covers, video posters and an embed from another post.
    static func embeddedPhoto(in html: String, from responseURL: URL, for post: URL) -> MediaCandidate? {
        guard html.utf8.count <= DownloadPolicy.maximumHTMLBytes, let embed = embedURL(for: post),
              responseURL == embed, let id = postID(for: post) else { return nil }
        let page = lookupURL(for: post)
        func matchesPost(_ raw: String?) -> Bool {
            guard let raw, let resolved = URL(string: raw, relativeTo: page)?.absoluteURL else { return false }
            return postID(for: resolved) == id
        }
        func containsClass(_ name: String, in attributes: [String: String]) -> Bool {
            attributes["class"]?.split(whereSeparator: \.isWhitespace).contains(Substring(name)) == true
        }
        let markup = html.replacingOccurrences(of: #"(?is)<!--.*?-->|<script\b[^>]*>.*?</script\s*>"#,
                                               with: "", options: .regularExpression)
        guard let divs = try? NSRegularExpression(pattern: #"(?i)<div\b([^>]*\bdata-media-type\s*=[^>]*)>"#),
              let anchors = try? NSRegularExpression(pattern: #"(?is)<a\b([^>]*)>(.*?)</a\s*>"#),
              let images = try? NSRegularExpression(pattern: #"(?i)<img\b([^>]*)>"#) else { return nil }
        let bounds = NSRange(markup.startIndex..., in: markup)
        let roots = divs.matches(in: markup, range: bounds).compactMap { match -> [String: String]? in
            guard let attrs = Range(match.range(at: 1), in: markup) else { return nil }
            let value = MediaDiscovery.htmlAttributes(String(markup[attrs]))
            return containsClass("Embed", in: value) ? value : nil
        }
        guard roots.count == 1, roots[0]["data-media-type"] == "GraphImage",
              matchesPost(roots[0]["data-permalink"]) else { return nil }
        let urls = anchors.matches(in: markup, range: bounds).flatMap { match -> [URL] in
            guard let attrs = Range(match.range(at: 1), in: markup),
                  let contents = Range(match.range(at: 2), in: markup) else { return [] }
            let anchor = MediaDiscovery.htmlAttributes(String(markup[attrs]))
            guard containsClass("EmbeddedMedia", in: anchor), matchesPost(anchor["href"]) else { return [] }
            let body = String(markup[contents])
            return images.matches(in: body, range: NSRange(body.startIndex..., in: body)).compactMap { image in
                guard let attrs = Range(image.range(at: 1), in: body) else { return nil }
                let photo = MediaDiscovery.htmlAttributes(String(body[attrs]))
                guard containsClass("EmbeddedMediaImage", in: photo), let raw = photo["src"],
                      let url = trustedURL(raw), !isCropped(url), MediaDiscovery.kind(for: url) == .image else { return nil }
                return url
            }
        }
        guard urls.count == 1, let photo = urls.first else { return nil }
        return MediaCandidate(url: photo, title: "Instagram photo", kind: .image, sourcePageURL: page, previewURL: photo)
    }

    private static func number(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite, number.doubleValue == Double(number.intValue),
              (1...20000).contains(number.intValue) else { return nil }
        return number.intValue
    }
}
