import Foundation

/// Public metadata only. A post may have a different ID from its attached
/// videos/photos, so establish ownership at the Story before reading attachments.
enum FacebookPostDiscovery {
    static func isWebsiteURL(_ url: URL) -> Bool { parts(url) != nil }

    static func photoID(for url: URL) -> String? {
        guard let value = parts(url) else { return nil }
        if ["/photo", "/photo/", "/photo.php"].contains(value.path) {
            return queryID("fbid", in: value, opaque: false)
        }
        return capture(#"^/[A-Za-z0-9._-]+/photos/(?:[^/]+/)?([1-9][0-9]{0,19})/?$"#, value.path)
    }

    static func postID(for url: URL) -> String? {
        guard let value = parts(url) else { return nil }
        if ["/permalink.php", "/story.php"].contains(value.path) {
            return queryID("story_fbid", in: value, opaque: true)
        }
        return capture(#"^/(?:[A-Za-z0-9._-]+/)?posts/((?:pfbid[A-Za-z0-9]{1,200})|(?:[1-9][0-9]{0,19}))/?$"#, value.path)
    }

    static func isShareURL(_ url: URL) -> Bool {
        guard let value = parts(url) else { return false }
        return capture(#"^/share/(?:p/)?([A-Za-z0-9_-]{1,128})/?$"#, value.path) != nil
    }

    static func isMediaPostURL(_ url: URL) -> Bool {
        photoID(for: url) != nil || postID(for: url) != nil || isShareURL(url)
    }

    static func isMediaURL(_ url: URL) -> Bool {
        guard url.scheme == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, let host = url.host?.lowercased() else { return false }
        return host.hasSuffix(".fbcdn.net") || host.hasSuffix(".fbsbx.com")
    }

    struct Result {
        var candidates: [MediaCandidate] = []
        var videoIDs: Set<String> = []
    }

    static func media(in html: String, for page: URL) -> Result {
        guard html.utf8.count <= DownloadPolicy.maximumHTMLBytes,
              let post = postID(for: page) ?? photoID(for: page) else { return Result() }
        let isPhoto = photoID(for: page) != nil
        var result = Result(), seen: Set<String> = []
        func append(_ candidate: MediaCandidate) {
            if result.candidates.count < DownloadPolicy.maximumCandidates, seen.insert(candidate.id).inserted {
                result.candidates.append(candidate)
            }
        }
        func attachment(_ node: Any, depth: Int) {
            guard depth <= 16, result.candidates.count < DownloadPolicy.maximumCandidates else { return }
            if let object = node as? [String: Any] {
                switch object["__typename"] as? String {
                case "Video":
                    guard let id = object["id"] as? String, validID(id, opaque: false),
                          object["is_live_stream"] as? Bool != true else { return }
                    result.videoIDs.insert(id)
                    for url in videoURLs(in: object) {
                        append(MediaCandidate(url: url, title: "Facebook video", kind: .video,
                            sourcePageURL: page, mimeType: "video/mp4", quality: MediaQuality.from(url: url)))
                    }
                    return
                case "Photo":
                    if let candidate = photo(in: object, page: page) { append(candidate) }
                    return
                default: break
                }
                // Never descend into related stories, avatars or feedback.
                for key in ["attachments", "all_subattachments", "subattachments", "nodes", "edges", "node", "media", "target", "story"] {
                    if let child = object[key] { attachment(child, depth: depth + 1) }
                }
            } else if let array = node as? [Any] {
                for child in array.prefix(DownloadPolicy.maximumCandidates) { attachment(child, depth: depth + 1) }
            }
        }
        for root in jsonRoots(in: html) {
            visit(root) { object in
                if isPhoto {
                    if object["__typename"] as? String == "Photo", object["id"] as? String == post,
                       let candidate = photo(in: object, page: page) { append(candidate) }
                } else if object["__typename"] as? String == "Story" {
                    let linked = ["url", "permalink_url"].compactMap { object[$0] as? String }
                        .compactMap(URL.init(string:)).contains { postID(for: $0) == post }
                    guard linked || object["post_id"] as? String == post else { return }
                    if let attachments = object["attachments"] { attachment(attachments, depth: 0) }
                    if let sections = object["comet_sections"] as? [String: Any], let content = sections["content"] {
                        attachment(content, depth: 0)
                    }
                }
            }
        }
        if isPhoto, result.candidates.isEmpty, let photo = MediaDiscovery.facebookPhotoOpenGraph(in: html, for: page) {
            append(photo)
        }
        result.candidates = MediaQuality.orderedCandidates(result.candidates)
        return result
    }

    static func videoSources(in html: String, id: String) -> [String] {
        var output: [String] = [], seen: Set<String> = []
        for root in jsonRoots(in: html) {
            visit(root) { object in
                guard object["__typename"] as? String == "Video", object["id"] as? String == id,
                      object["is_live_stream"] as? Bool != true else { return }
                for url in videoURLs(in: object) where seen.insert(url.absoluteString).inserted {
                    if output.count < DownloadPolicy.maximumCandidates { output.append(url.absoluteString) }
                }
            }
        }
        return output
    }

    private static func videoURLs(in object: [String: Any]) -> [URL] {
        let rows = [object, object["videoDeliveryLegacyFields"] as? [String: Any] ?? [:]]
        return rows.flatMap { row in
            ["browser_native_hd_url", "playable_url_quality_hd", "hd_src", "browser_native_sd_url", "playable_url", "sd_src"].compactMap { key in
                guard let raw = row[key] as? String, let url = try? MediaDiscovery.validatedURL(raw),
                      isMediaURL(url), url.pathExtension.lowercased() == "mp4" else { return nil as URL? }
                return url
            }
        }
    }

    private static func photo(in object: [String: Any], page: URL) -> MediaCandidate? {
        var images: [(URL, Int64)] = []
        func image(_ value: Any) {
            guard let row = value as? [String: Any],
                  let raw = (row["uri"] ?? row["url"] ?? row["source"]) as? String,
                  let url = try? MediaDiscovery.validatedURL(raw), isMediaURL(url), !InstagramPostDiscovery.isCropped(url),
                  MediaDiscovery.kind(for: url) != .video, MediaDiscovery.kind(for: url) != .stream else { return }
            let width = (row["width"] as? NSNumber)?.int64Value ?? 0
            let height = (row["height"] as? NSNumber)?.int64Value ?? 0
            let area = width > 0 && height > 0 && width <= 100_000 && height <= 100_000 ? width * height : 0
            images.append((url, area))
        }
        for key in ["image", "photo_image", "large_share_image", "largest_image"] {
            if let value = object[key] { image(value) }
        }
        if let rows = object["images"] as? [Any] { for row in rows.prefix(40) { image(row) } }
        guard let chosen = images.max(by: { $0.1 < $1.1 }) else { return nil }
        return MediaCandidate(url: chosen.0, title: "Facebook photo", kind: .image, sourcePageURL: page)
    }

    private static func jsonRoots(in html: String) -> [Any] {
        guard html.utf8.count <= DownloadPolicy.maximumHTMLBytes,
              let regex = try? NSRegularExpression(pattern: #"(?is)<script\b[^>]*>(.*?)</script\s*>"#) else { return [] }
        return regex.matches(in: html, range: NSRange(html.startIndex..., in: html)).prefix(80).compactMap { match in
            guard let range = Range(match.range(at: 1), in: html),
                  let data = String(html[range]).data(using: .utf8) else { return nil }
            return try? JSONSerialization.jsonObject(with: data)
        }
    }

    private static func visit(_ root: Any, body: ([String: Any]) -> Void) {
        var remaining = 10_000
        func walk(_ node: Any, depth: Int) {
            guard depth <= 32, remaining > 0 else { return }
            remaining -= 1
            if let object = node as? [String: Any] {
                body(object)
                for key in object.keys.sorted() { if let child = object[key] { walk(child, depth: depth + 1) } }
            } else if let array = node as? [Any] {
                for child in array.prefix(10_000) { walk(child, depth: depth + 1) }
            }
        }
        walk(root, depth: 0)
    }

    private static func parts(_ url: URL) -> URLComponents? {
        guard url.absoluteString.utf8.count <= 8_192, let value = URLComponents(url: url, resolvingAgainstBaseURL: false),
              value.scheme == "https", value.user == nil, value.password == nil,
              value.port == nil || value.port == 443, value.percentEncodedPath == value.path,
              ["facebook.com", "www.facebook.com", "m.facebook.com", "mbasic.facebook.com", "web.facebook.com"].contains(value.host?.lowercased() ?? "") else { return nil }
        return value
    }

    private static func queryID(_ key: String, in parts: URLComponents, opaque: Bool) -> String? {
        let values = (parts.queryItems ?? []).filter { $0.name == key }
        guard values.count == 1, let id = values.first?.value, validID(id, opaque: opaque) else { return nil }
        return id
    }

    private static func validID(_ id: String, opaque: Bool) -> Bool {
        capture(opaque ? #"^((?:pfbid[A-Za-z0-9]{1,200})|(?:[1-9][0-9]{0,19}))$"# : #"^([1-9][0-9]{0,19})$"#, id) != nil
    }

    private static func capture(_ pattern: String, _ value: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
              let range = Range(match.range(at: 1), in: value) else { return nil }
        return String(value[range])
    }
}
