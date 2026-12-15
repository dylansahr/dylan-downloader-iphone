import Foundation

enum Rule34PostDiscovery {
    private static let hosts = ["rule34.xxx", "www.rule34.xxx"]
    private static let mimeTypes = ["gif": "image/gif", "jpg": "image/jpeg", "jpeg": "image/jpeg", "png": "image/png",
                                    "webp": "image/webp", "avif": "image/avif", "mp4": "video/mp4", "webm": "video/webm"]

    static func isWebsiteURL(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.user == nil && url.password == nil
            && (url.port == nil || url.port == 443) && hosts.contains(url.host?.lowercased() ?? "")
    }

    static func postID(for url: URL) -> String? {
        guard isWebsiteURL(url), let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.percentEncodedPath == "/index.php" || parts.percentEncodedPath == "/" else { return nil }
        let query = parts.queryItems ?? []
        func value(_ name: String) -> String? {
            let fields = query.filter { $0.name == name }
            return fields.count == 1 ? fields[0].value : nil
        }
        guard value("page") == "post", value("s") == "view", let id = value("id"),
              let first = id.utf8.first, (49...57).contains(first), id.utf8.count <= 20,
              id.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return id
    }

    static func isSamePost(_ first: URL, _ second: URL) -> Bool {
        guard let id = postID(for: first) else { return false }
        return postID(for: second) == id
    }

    static func accepts(_ candidate: MediaCandidate) -> Bool {
        guard let mime = mediaType(for: candidate.url) else { return false }
        return candidate.kind == (mime.hasPrefix("video/") ? .video : .image)
    }

    static func candidates(from rows: [[String: Any]], for page: URL) -> [MediaCandidate] {
        candidates(from: rows.compactMap { $0["url"] as? String }, for: page)
    }

    static func candidates(in html: String, for page: URL) -> [MediaCandidate] {
        guard html.utf8.count <= DownloadPolicy.maximumHTMLBytes, postID(for: page) != nil else { return [] }
        let markup = html.replacingOccurrences(of: #"(?is)<!--.*?-->|<(script|style|template|textarea|noscript|iframe)\b[^>]*>.*?</\1\s*>"#,
                                               with: "", options: .regularExpression)
        let pattern = #"(?is)<(/?)([a-z][a-z0-9:-]*)\b((?:"[^"]*"|'[^']*'|[^'">])*)>"#
        guard let tags = try? NSRegularExpression(pattern: pattern) else { return [] }
        let voidTags = Set(["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr"])
        var scopes: [(tag: String, options: Bool, player: Bool, comments: Bool)] = []
        var original: [String] = [], video: [String] = [], image: [String] = []
        var anchor: (url: String, labelStart: String.Index)?
        for match in tags.matches(in: markup, range: NSRange(markup.startIndex..., in: markup)) {
            guard let full = Range(match.range, in: markup), let closing = Range(match.range(at: 1), in: markup),
                  let name = Range(match.range(at: 2), in: markup), let attrs = Range(match.range(at: 3), in: markup) else { continue }
            let tag = markup[name].lowercased()
            if !closing.isEmpty {
                if tag == "a", let link = anchor {
                    let text = String(markup[link.labelStart..<full.lowerBound])
                        .replacingOccurrences(of: #"<[^>]*>"#, with: "", options: .regularExpression)
                    let label = MediaDiscovery.decodeEntities(text).split(whereSeparator: \.isWhitespace).joined(separator: " ")
                    if ["original image", "original video"].contains(label.lowercased()) { original.append(link.url) }
                    anchor = nil
                }
                if let offset = scopes.lastIndex(where: { $0.tag == tag }) { scopes.removeSubrange(offset...) }
                continue
            }
            let attributes = MediaDiscovery.htmlAttributes(String(markup[attrs]))
            let classes = (attributes["class"] ?? "").split(whereSeparator: \.isWhitespace)
            let id = attributes["id"] ?? ""
            let comments = scopes.last?.comments == true || ["comment", "comments", "comment-list"].contains(id)
                || classes.contains("comment") || classes.contains("comments")
            let options = !comments && (scopes.last?.options == true || classes.contains("link-list"))
            let player = !comments && (scopes.last?.player == true || ["gelcomVideoPlayer", "gelcomVideoContainer"].contains(id))
            if tag == "a" {
                anchor = options ? attributes["href"].map { ($0, full.upperBound) } : nil
            } else if player && (tag == "video" || tag == "source") {
                video += ["data-original", "data-src", "src"].compactMap { attributes[$0] }
            } else if !comments && tag == "img" && id == "image" {
                image += ["data-original", "data-full", "data-gif", "data-lazy-src", "data-src", "src"].compactMap { attributes[$0] }
            }
            if !voidTags.contains(tag), !markup[attrs].trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("/") {
                scopes.append((tag, options, player, comments))
            }
        }
        let originals = candidates(from: original, for: page)
        if !originals.isEmpty { return originals }
        let players = candidates(from: video, for: page).filter { $0.kind == .video }
        if !players.isEmpty { return Array(players.prefix(1)) }
        return Array(candidates(from: image, for: page).filter { $0.kind == .image }.prefix(1))
    }

    private static func candidates(from sources: [String], for page: URL) -> [MediaCandidate] {
        var seen: Set<URL> = []
        var result: [MediaCandidate] = []
        for raw in sources {
            let address = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !address.isEmpty, address.utf8.count <= 8_192,
                  let resolved = URL(string: address, relativeTo: page)?.absoluteURL,
                  let url = try? MediaDiscovery.validatedURL(resolved.absoluteString), let mime = mediaType(for: url),
                  !MediaDiscovery.isPageLoadingGIF(url, mimeType: mime), seen.insert(url).inserted else { continue }
            let kind: MediaKind = mime.hasPrefix("video/") ? .video : .image
            let type = mime == "image/gif" ? "GIF" : kind == .video ? "video" : "image"
            result.append(MediaCandidate(url: url, title: "Post " + type, kind: kind, sourcePageURL: page,
                                         mimeType: mime, quality: MediaQuality.from(url: url)))
            if result.count == DownloadPolicy.maximumCandidates { break }
        }
        return result
    }

    private static func mediaType(for url: URL) -> String? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "https", parts.user == nil, parts.password == nil, parts.port == nil || parts.port == 443,
              let host = parts.host?.lowercased(), host == "rule34.xxx" || host.hasSuffix(".rule34.xxx") else { return nil }
        let encodedPath = parts.percentEncodedPath.lowercased()
        let path = parts.path.split(separator: "/")
        guard !encodedPath.contains("%2f"), !encodedPath.contains("%5c"), !path.contains(".."),
              let directory = path.first?.lowercased(), directory == "images" || directory == "samples", path.count > 1 else { return nil }
        return mimeTypes[url.pathExtension.lowercased()]
    }
}
