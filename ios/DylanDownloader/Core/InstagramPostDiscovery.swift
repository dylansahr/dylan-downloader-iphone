import Foundation
import CoreFoundation

/// Read only exact-post media metadata, never a generic Open Graph thumbnail.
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
        case fullFrameUnavailable
        var errorDescription: String? { "Instagram did not expose the full photo or video for this post. A cropped sharing preview was ignored. Open the post in Safari and share it after the media loads." }
    }
    static func postID(for url: URL) -> String? {
        guard let p = URLComponents(url: url, resolvingAgainstBaseURL: false),
              p.scheme == "https", p.user == nil, p.password == nil,
              p.port == nil || p.port == 443,
              ["instagram.com", "www.instagram.com", "m.instagram.com"].contains(p.host?.lowercased() ?? ""),
              p.percentEncodedPath == p.path else { return nil }
        let parts = p.path.split(separator: "/")
        guard parts.count == 2, parts[0] == "p", parts[1].count <= 100,
              String(parts[1]).range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil else { return nil }
        return String(parts[1])
    }

    static func mediaID(for url: URL) -> String? {
        postID(for: url) ?? MediaDiscovery.instagramReelID(for: url)
    }

    static func candidates(in html: String, for pageURL: URL) -> [MediaCandidate] {
        guard html.utf8.count <= DownloadPolicy.maximumHTMLBytes, mediaID(for: pageURL) != nil,
              let regex = try? NSRegularExpression(pattern: #"(?is)<script\b[^>]*\btype\s*=\s*["']application/(?:ld\+)?json["'][^>]*>(.*?)</script\s*>"#) else { return [] }
        var nodes: [[String: Any]] = []
        let matches = regex.matches(in: html, range: NSRange(html.startIndex..., in: html)).prefix(60)
        for match in matches {
            guard let range = Range(match.range(at: 1), in: html),
                  let data = String(html[range]).data(using: .utf8),
                  let root = try? JSONSerialization.jsonObject(with: data) else { continue }
            nodes.append(contentsOf: mediaNodes(in: root, for: pageURL))
        }
        return candidates(in: nodes, for: pageURL)
    }

    static func mediaNodes(in root: Any, for pageURL: URL) -> [[String: Any]] {
        guard let id = mediaID(for: pageURL) else { return [] }
        var remaining = 50_000
        var nodes: [[String: Any]] = []
        func walk(_ value: Any, _ depth: Int) {
            guard remaining > 0, depth <= 60, nodes.count < 40 else { return }
            remaining -= 1
            if let node = value as? [String: Any] {
                if (node["code"] as? String ?? node["shortcode"] as? String) == id,
                   node["image_versions2"] != nil || node["display_resources"] != nil || node["carousel_media"] != nil || node["edge_sidecar_to_children"] != nil || node["video_versions"] != nil || node["video_url"] != nil {
                    nodes.append(node)
                    return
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
        guard let id = mediaID(for: pageURL) else { return [] }
        var output: [MediaCandidate] = [], seen = Set<String>()
        for node in nodes.prefix(40) {
            guard (node["code"] as? String ?? node["shortcode"] as? String) == id else { continue }
            let edges = (node["edge_sidecar_to_children"] as? [String: Any])?["edges"] as? [[String: Any]]
            let items = node["carousel_media"] as? [[String: Any]] ?? edges?.compactMap { $0["node"] as? [String: Any] } ?? [node]
            guard items.count <= 20 else { continue }
            for (index, item) in items.enumerated() {
                let video = item["is_video"] as? Bool == true || (item["media_type"] as? NSNumber)?.intValue == 2
                    || item["video_versions"] != nil || item["video_url"] != nil
                if MediaDiscovery.isInstagramReelURL(pageURL), !video { continue }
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
                let title = "Instagram " + (video ? "video" : "photo") + (items.count > 1 ? " · \(index + 1)" : "")
                let quality = best.width != nil && best.height != nil
                    ? MediaQuality(width: best.width, height: best.height, frameRate: nil, bitrate: nil, origin: .reported) : nil
                output.append(MediaCandidate(url: best.url, title: title, kind: video ? .video : .image,
                    sourcePageURL: pageURL, mimeType: video ? "video/mp4" : nil, quality: quality,
                    previewURL: video ? nil : best.url))
            }
        }
        return Array(output.prefix(20))
    }

    static func isCropped(_ url: URL) -> Bool {
        let stp = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "stp" }?.value ?? ""
        return url.path.range(of: #"/(?:c[0-9]|s[0-9]+x[0-9]+)"#, options: .regularExpression) != nil || stp.range(of: #"(?:^|_)c[0-9]|(?:^|_)s[0-9]+x[0-9]+"#, options: .regularExpression) != nil
    }

    private static func trustedURL(_ raw: String) -> URL? {
        guard raw.utf8.count <= 8192, let url = try? MediaDiscovery.validatedURL(raw),
              url.absoluteString == raw, url.scheme == "https", url.port == nil || url.port == 443,
              let host = url.host?.lowercased(), host.hasSuffix(".cdninstagram.com") || host.hasSuffix(".fbcdn.net") else { return nil }
        return url
    }

    /// Use the same exact public post for a field entry and a shared tracking link.
    static func lookupURL(for url: URL) -> URL {
        guard let id = postID(for: url),
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        guard (parts.queryItems ?? []).allSatisfy({ shareTrackingKeys.contains($0.name) }) else { return url }
        return URL(string: "https://www.instagram.com/p/" + id + "/") ?? url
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
