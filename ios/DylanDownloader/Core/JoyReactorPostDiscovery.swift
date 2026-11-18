import Foundation

/// Parse only media belonging to the selected JoyReactor post. This deliberately
/// ignores Open Graph cards, comments, recommended posts and embedded players.
enum JoyReactorPostDiscovery {
    private static let pageHosts = ["joyreactor.com", "www.joyreactor.com", "joyreactor.cc", "www.joyreactor.cc"]
    private static let imageExtensions = Set(["gif", "jpg", "jpeg", "png", "webp"])
    private static let videoExtensions = Set(["mp4", "webm"])

    static func postID(for url: URL) -> String? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil,
              parts.port == nil || parts.port == 443,
              pageHosts.contains(parts.host?.lowercased() ?? ""),
              parts.percentEncodedPath == parts.path else { return nil }
        return capture(#"^/post/([1-9][0-9]{0,19})/?$"#, parts.path)
    }

    static func isSamePost(_ first: URL, _ second: URL) -> Bool {
        guard let firstID = postID(for: first), let secondID = postID(for: second) else { return false }
        return firstID == secondID && siteHost(first) == siteHost(second)
    }

    static func trustedMediaURL(_ raw: String) -> URL? {
        guard raw.utf8.count <= 8_192, let url = try? MediaDiscovery.validatedURL(raw),
              url.absoluteString == raw, url.scheme == "https", url.port == nil || url.port == 443,
              let host = url.host?.lowercased(),
              ["joyreactor.com", "joyreactor.cc"].contains(where: { host == $0 || host.hasSuffix("." + $0) }),
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              !parts.percentEncodedPath.lowercased().contains("%2f"),
              !parts.percentEncodedPath.lowercased().contains("%5c"),
              parts.path.hasPrefix("/pics/post/"),
              !parts.path.split(separator: "/").contains(".."),
              imageExtensions.contains(url.pathExtension.lowercased()) || videoExtensions.contains(url.pathExtension.lowercased()) else {
            return nil
        }
        let components = parts.path.lowercased().split(separator: "/")
        guard !components.contains(where: { ["avatar", "comment", "comments", "thumb", "thumbs", "thumbnail", "preview"].contains(String($0)) }) else {
            return nil
        }
        return url
    }

    /// Snapshot rows must already have been scoped to the exact post in the
    /// DOM. Native validation repeats the post identity and source URL checks.
    static func snapshotCandidates(in snapshot: [String: Any], for pageURL: URL) -> [MediaCandidate] {
        guard let id = postID(for: pageURL), snapshot["postID"] as? String == id,
              let rows = snapshot["items"] as? [[String: Any]], rows.count <= DownloadPolicy.maximumCandidates else { return [] }
        if let raw = snapshot["pageURL"] as? String {
            guard let suppliedPage = URL(string: raw), isSamePost(suppliedPage, pageURL) else { return [] }
        }
        let sourcePage = (try? MediaDiscovery.validatedURL(pageURL.absoluteString)) ?? pageURL
        var output: [MediaCandidate] = [], seen = Set<String>()
        for row in rows {
            guard let raw = row["url"] as? String, let url = trustedMediaURL(raw), seen.insert(raw).inserted else { continue }
            output.append(candidate(url: url, title: row["title"] as? String, pageURL: sourcePage,
                                    quality: MediaQuality.from(payload: row, url: url)))
        }
        return output
    }

    static func candidates(in html: String, for pageURL: URL) -> [MediaCandidate] {
        guard html.utf8.count <= DownloadPolicy.maximumHTMLBytes, let id = postID(for: pageURL),
              let nodes = elements(in: html), !nodes.isEmpty else { return [] }

        // Both the older postContainer/post_content and newer content/post-content
        // layouts identify a post. A lone, unscoped content block is insufficient.
        var roots = Set<Int>()
        var linkedIDs: [Int: Set<String>] = [:]
        for (index, node) in nodes.enumerated() where !node.blocked {
            if explicitPostID(node) == id { roots.insert(index) }
            guard node.tag == "a", let raw = node.attributes["href"],
                  let target = resolvedURL(raw, pageURL: pageURL),
                  siteHost(target) == siteHost(pageURL), let targetID = postID(for: target) else { continue }
            var current = node.parent
            while let value = current {
                if isPostContainer(nodes[value]) {
                    linkedIDs[value, default: []].insert(targetID)
                    break
                }
                current = nodes[value].parent
            }
        }
        for (index, ids) in linkedIDs where ids == Set([id]) {
            if let explicit = explicitPostID(nodes[index]), explicit != id { continue }
            roots.insert(index)
        }
        guard !roots.isEmpty, roots.count <= 40 else { return [] }

        let sourcePage = (try? MediaDiscovery.validatedURL(pageURL.absoluteString)) ?? pageURL
        var output: [MediaCandidate] = [], seen = Set<String>()
        for (index, node) in nodes.enumerated() where !node.blocked {
            guard ["a", "img", "video", "source"].contains(node.tag),
                  belongsToPostContent(index, roots: roots, requestedID: id, nodes: nodes) else { continue }
            if node.tag == "img", hasOriginalLinkAncestor(index, roots: roots, nodes: nodes, pageURL: pageURL) {
                continue
            }
            let keys = node.tag == "a" ? ["data-original", "data-full", "href"]
                : ["data-original", "data-full", "data-src", "src"]
            let urls = keys.compactMap { node.attributes[$0] }
                .compactMap { resolvedURL($0, pageURL: pageURL) }
                .compactMap { trustedMediaURL($0.absoluteString) }
            guard let url = urls.first, seen.insert(url.absoluteString).inserted else { continue }
            let quality = MediaQuality.from(attributes: node.attributes, url: url)
            output.append(candidate(url: url, title: node.attributes["alt"] ?? node.attributes["title"],
                                    pageURL: sourcePage, quality: quality))
            if output.count == DownloadPolicy.maximumCandidates { break }
        }
        return output
    }

    private static func candidate(url: URL, title: String?, pageURL: URL, quality: MediaQuality?) -> MediaCandidate {
        let suffix = url.pathExtension.lowercased()
        let video = videoExtensions.contains(suffix)
        let mime = ["gif": "image/gif", "jpg": "image/jpeg", "jpeg": "image/jpeg", "png": "image/png",
                    "webp": "image/webp", "mp4": "video/mp4", "webm": "video/webm"][suffix]
        let fallback = "JoyReactor " + (suffix == "gif" ? "GIF" : video ? "video" : "image")
        return MediaCandidate(url: url, title: DownloadPolicy.cleanTitle(title ?? "", fallback: fallback),
            kind: video ? .video : .image, sourcePageURL: pageURL, mimeType: mime, quality: quality,
            animated: suffix == "gif" ? true : nil, previewURL: video ? nil : url)
    }

    private static func belongsToPostContent(_ index: Int, roots: Set<Int>, requestedID: String,
                                            nodes: [Element]) -> Bool {
        var current: Int? = index
        var hasContent = false
        while let value = current {
            let node = nodes[value]
            if node.blocked { return false }
            if let explicit = explicitPostID(node), explicit != requestedID { return false }
            if isContent(node) { hasContent = true }
            if roots.contains(value) { return hasContent }
            // Nested post containers cannot borrow a parent post's identity.
            if isPostContainer(node), value != index { return false }
            current = node.parent
        }
        return false
    }

    private static func hasOriginalLinkAncestor(_ index: Int, roots: Set<Int>, nodes: [Element], pageURL: URL) -> Bool {
        var current = nodes[index].parent
        while let value = current {
            let node = nodes[value]
            if node.tag == "a" {
                for key in ["data-original", "data-full", "href"] {
                    if let raw = node.attributes[key], let url = resolvedURL(raw, pageURL: pageURL),
                       let source = trustedMediaURL(url.absoluteString), imageExtensions.contains(source.pathExtension.lowercased()) {
                        return true
                    }
                }
            }
            if roots.contains(value) { return false }
            current = node.parent
        }
        return false
    }

    private static func explicitPostID(_ node: Element) -> String? {
        for key in ["data-post-id", "data-postid"] {
            if let value = node.attributes[key], capture(#"^([1-9][0-9]{0,19})$"#, value) != nil { return value }
        }
        if let value = node.attributes["id"] {
            return capture(#"^(?:postContainer|post[-_]?)([1-9][0-9]{0,19})$"#, value)
        }
        return nil
    }

    private static func isPostContainer(_ node: Element) -> Bool {
        node.tag == "article" || explicitPostID(node) != nil ||
            !classes(node).isDisjoint(with: ["postcontainer", "post", "content"])
    }

    private static func isContent(_ node: Element) -> Bool {
        !classes(node).isDisjoint(with: ["post-content", "post_content"])
    }

    private static func classes(_ node: Element) -> Set<String> {
        Set((node.attributes["class"] ?? "").lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init))
    }

    private static func isExcluded(tag: String, attributes: [String: String]) -> Bool {
        if ["head", "script", "style", "template", "noscript", "iframe", "aside", "nav"].contains(tag) { return true }
        let tokens = ((attributes["class"] ?? "") + " " + (attributes["id"] ?? ""))
            .lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
        return tokens.contains { token in
            token == "sidebar" || token.hasPrefix("recommend") || token == "related" ||
                token.hasPrefix("comment") || token.hasPrefix("post_comment") || token.hasPrefix("post-comment") ||
                token.hasPrefix("related-") || token.hasPrefix("related_")
        }
    }

    private static func resolvedURL(_ raw: String, pageURL: URL) -> URL? {
        guard raw.utf8.count <= 8_192,
              let url = URL(string: MediaDiscovery.decodeEntities(raw), relativeTo: pageURL)?.absoluteURL else { return nil }
        return url
    }

    private static func siteHost(_ url: URL) -> String? {
        guard let host = url.host?.lowercased() else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    private struct Element {
        let tag: String
        let attributes: [String: String]
        let parent: Int?
        let blocked: Bool
    }

    /// A bounded token stack supplies ancestry, without evaluating scripts or
    /// treating HTML-shaped strings inside script/style elements as page media.
    private static func elements(in html: String) -> [Element]? {
        let pattern = #"(?is)<!--.*?-->|<![^>]*>|<(/?)([a-z][a-z0-9:_-]*)\b((?:"[^"]*"|'[^']*'|[^'">])*)>"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        var matches: [NSTextCheckingResult] = []
        regex.enumerateMatches(in: html, range: NSRange(html.startIndex..., in: html)) { match, _, stop in
            if let match { matches.append(match) }
            if matches.count > 30_000 { stop.pointee = true }
        }
        guard matches.count <= 30_000 else { return nil }
        let void = Set(["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr"])
        var nodes: [Element] = [], stack: [Int] = []
        var rawText: String?
        for match in matches {
            guard let tagRange = Range(match.range(at: 2), in: html),
                  let closeRange = Range(match.range(at: 1), in: html),
                  let attributesRange = Range(match.range(at: 3), in: html) else { continue }
            let tag = html[tagRange].lowercased()
            let closing = !html[closeRange].isEmpty
            if let raw = rawText {
                guard closing && tag == raw else { continue }
                rawText = nil
            }
            if closing {
                if let offset = stack.lastIndex(where: { nodes[$0].tag == tag }) { stack.removeSubrange(offset...) }
                continue
            }
            let attributeText = String(html[attributesRange])
            let attributes = attributes(in: attributeText)
            let parent = stack.last
            let blocked = (parent.map { nodes[$0].blocked } ?? false) || isExcluded(tag: tag, attributes: attributes)
            nodes.append(Element(tag: tag, attributes: attributes, parent: parent, blocked: blocked))
            if !void.contains(tag), !attributeText.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("/") {
                guard stack.count < 128 else { return nil }
                stack.append(nodes.count - 1)
                if ["script", "style", "textarea", "title"].contains(tag) { rawText = tag }
            }
        }
        return nodes
    }

    private static func attributes(in text: String) -> [String: String] {
        let pattern = #"([A-Za-z_:][A-Za-z0-9_:.-]*)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+))"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [:] }
        var output: [String: String] = [:]
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).prefix(100) {
            guard let keyRange = Range(match.range(at: 1), in: text) else { continue }
            let key = text[keyRange].lowercased()
            guard key.utf8.count <= 80, output[key] == nil else { continue }
            for group in 2...4 {
                if let range = Range(match.range(at: group), in: text) {
                    let value = String(text[range])
                    if value.utf8.count <= 8_192 { output[key] = value }
                    break
                }
            }
        }
        return output
    }

    private static func capture(_ pattern: String, _ text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }
}
