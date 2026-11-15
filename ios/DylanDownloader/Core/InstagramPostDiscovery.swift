import Foundation
import CoreFoundation

/// Read only exact-post media metadata, never a generic Open Graph thumbnail.
/// URLs are selected as supplied: signed crop/resize parameters are not edited.
enum InstagramPostDiscovery {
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

    private static func number(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite, number.doubleValue == Double(number.intValue),
              (1...20000).contains(number.intValue) else { return nil }
        return number.intValue
    }
}
