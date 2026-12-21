import Foundation
import CoreFoundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(JavaScriptCore)
import JavaScriptCore
#endif

struct XQuotedPost: Codable, Hashable, Sendable {
    let postID: String
    let displayName: String
    let handle: String
    let caption: String?
    let previewURL: URL?
}

struct XPostDetails: Codable, Hashable, Sendable {
    let postID: String
    let displayName: String
    let handle: String
    var avatarURL: URL?
    var caption: String?
    var postedAt: Date?
    var replies: String?
    var reposts: String?
    var likes: String?
    var views: String?
    var canUsePublicLookup: Bool = false
    var quotedPost: XQuotedPost? = nil

    static func parse(_ fields: [String: Any], for postID: String) -> Self? {
        guard fields["id"] as? String == postID, let author = parseAuthor(fields) else { return nil }
        let avatar = (fields["avatar"] as? String).flatMap { raw -> URL? in
            guard raw.utf8.count <= 2_048, let url = URL(string: raw),
                  XPostDiscovery.isAuthorAvatarURL(url) else { return nil }
            return url
        }
        return Self(postID: postID, displayName: author.name, handle: author.handle, avatarURL: avatar,
                    caption: text(fields["caption"], limit: 1_200), postedAt: date(fields["postedAt"]),
                    replies: count(fields["replies"]), reposts: count(fields["reposts"]),
                    likes: count(fields["likes"]), views: count(fields["views"]),
                    quotedPost: parseQuote(fields["quote"], parentID: postID))
    }

    private static func parseAuthor(_ fields: [String: Any]) -> (name: String, handle: String)? {
        guard let handle = fields["handle"] as? String, handle.utf8.count <= 30,
              handle.range(of: #"^[A-Za-z0-9_]+$"#, options: .regularExpression) != nil else { return nil }
        let name = text(fields["name"], limit: 100)?.split(whereSeparator: \.isWhitespace).joined(separator: " ") ?? handle
        return (name, handle)
    }

    private static func parseQuote(_ value: Any?, parentID: String) -> XQuotedPost? {
        guard let fields = value as? [String: Any], let id = fields["id"] as? String, id != parentID,
              id.utf8.count <= 20, id.range(of: #"^[1-9][0-9]*$"#, options: .regularExpression) != nil,
              let author = parseAuthor(fields) else { return nil }
        let preview = (fields["preview"] as? String).flatMap { raw -> URL? in
            guard raw.utf8.count <= 2_048, let url = URL(string: raw),
                  XPostDiscovery.isQuotedPreviewURL(url) else { return nil }
            return url
        }
        return XQuotedPost(postID: id, displayName: author.name, handle: author.handle,
                           caption: text(fields["caption"], limit: 1_200), previewURL: preview)
    }

    private static func text(_ value: Any?, limit: Int) -> String? {
        guard let raw = value as? String else { return nil }
        let prefix = String(raw.prefix(limit))
        let clean = prefix.filter { character in
            character.isNewline || !character.unicodeScalars.contains { $0.value < 32 || (127...159).contains($0.value) }
        }.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? nil : clean + (raw.count > limit ? "…" : "")
    }

    private static func count(_ value: Any?) -> String? {
        if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
           let integer = Int64(number.stringValue), integer >= 0 {
            return integer.formatted()
        }
        if let raw = value as? String, raw.utf8.count <= 25,
           raw.range(of: #"^[0-9]{1,19}(?:[.,\u00A0\u202F ][0-9]{1,3}){0,6}[KMBkmb]?$"#,
                     options: .regularExpression) != nil {
            return raw
        }
        return nil
    }

    private static func date(_ value: Any?) -> Date? {
        if let seconds = value as? NSNumber, CFGetTypeID(seconds) != CFBooleanGetTypeID(),
           (1_100_000_000...4_102_444_800).contains(seconds.doubleValue) {
            return Date(timeIntervalSince1970: seconds.doubleValue)
        }
        guard let raw = value as? String, raw.utf8.count <= 64 else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let parsed = iso.date(from: raw) { return parsed }
        iso.formatOptions = [.withInternetDateTime]
        if let parsed = iso.date(from: raw) { return parsed }
        let legacy = DateFormatter()
        legacy.locale = Locale(identifier: "en_US_POSIX")
        legacy.dateFormat = "EEE MMM dd HH:mm:ss Z yyyy"
        return legacy.date(from: raw)
    }
}

/// Resolves attachments belonging to one public X post. It deliberately never
/// substitutes the author's avatar, a quoted post, or a recommended post.
enum XPostDiscovery {
    private static let postHosts: Set<String> = ["x.com", "www.x.com", "mobile.x.com", "twitter.com", "www.twitter.com", "mobile.twitter.com"]
    private static let vxTwitterHosts: Set<String> = ["vxtwitter.com", "www.vxtwitter.com"]
    private static let videoHosts: Set<String> = ["video.twimg.com", "video-s.twimg.com"]
    static let maximumResponseBytes = DownloadPolicy.maximumHTMLBytes

    static func postID(for url: URL) -> String? {
        guard let parts = secureParts(url), let host = parts.host?.lowercased(),
              postHosts.contains(host) || vxTwitterHosts.contains(host),
              parts.percentEncodedPath == parts.path else { return nil }
        let pattern = #"^/(?:[A-Za-z0-9_]{1,30}/status|i/web/status|statuses)/([1-9][0-9]{0,19})(?:/(?:video|photo)/[1-9][0-9]?)?/?$"#
        return firstCapture(pattern, in: parts.path)
    }

    static func isPostURL(_ url: URL) -> Bool { postID(for: url) != nil }

    /// Open the original X post when the link points to a viewer or embed mirror.
    static func browserPostURL(for url: URL) -> URL? {
        guard isPostURL(url), var parts = secureParts(url) else { return nil }
        if let viewer = parts.path.range(of: #"/(?:video|photo)/[1-9][0-9]?/?$"#, options: .regularExpression) {
            parts.path = String(parts.path[..<viewer.lowerBound])
        }
        if vxTwitterHosts.contains(parts.host?.lowercased() ?? "") {
            parts.host = "x.com"
            parts.port = nil
            parts.query = nil
            parts.fragment = nil
        }
        return parts.url
    }

    static func isWebsiteURL(_ url: URL) -> Bool {
        guard url.absoluteString.utf8.count <= 8_192, let parts = secureParts(url),
              let host = parts.host?.lowercased(), postHosts.contains(host) else { return false }
        return true
    }

    /// This only selects contextual help for a known sign-in page. It does
    /// not inspect the sign-in form or infer an account's login/error state.
    static func isLoginURL(_ url: URL) -> Bool {
        guard isWebsiteURL(url), let parts = secureParts(url),
              parts.percentEncodedPath == parts.path else { return false }
        switch parts.path {
        case "/login", "/login/", "/i/flow/login", "/i/flow/login/":
            return true
        case "/i/jf/onboarding/web", "/i/jf/onboarding/web/":
            let modes = (parts.queryItems ?? []).filter { $0.name == "mode" }
            return modes.count == 1 && modes.first?.value == "login"
        default:
            return false
        }
    }

    /// Recognize an X website's attempt to hand navigation to its native app.
    /// Callers cancel this navigation; they must never open or rewrite it.
    static func isAppHandoff(_ appURL: URL, from sourceURL: URL?) -> Bool {
        let raw = appURL.absoluteString
        guard raw.utf8.count <= 8_192,
              !raw.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              let scheme = appURL.scheme?.lowercased(), ["twitter", "x"].contains(scheme),
              raw.lowercased().hasPrefix(scheme + "://"),
              let appHost = appURL.host, !appHost.isEmpty, appURL.user == nil, appURL.password == nil,
              let sourceURL, sourceURL.absoluteString.utf8.count <= 8_192,
              let parts = secureParts(sourceURL), let host = parts.host?.lowercased(), postHosts.contains(host) else { return false }
        return true
    }

    static func isProfileImageURL(_ url: URL) -> Bool {
        guard let parts = secureParts(url), parts.host?.lowercased() == "pbs.twimg.com" else { return false }
        return parts.path.hasPrefix("/profile_images/") || parts.path.hasPrefix("/profile_banners/")
    }

    static func isAuthorAvatarURL(_ url: URL) -> Bool {
        guard let parts = secureParts(url), parts.host?.lowercased() == "pbs.twimg.com" else { return false }
        return parts.path.hasPrefix("/profile_images/")
    }

    static func isQuotedPreviewURL(_ url: URL) -> Bool {
        guard let parts = secureParts(url), parts.host?.lowercased() == "pbs.twimg.com",
              parts.fragment == nil, parts.percentEncodedPath == parts.path else { return false }
        return ["/media/", "/ext_tw_video_thumb/", "/amplify_video_thumb/", "/tweet_video_thumb/"]
            .contains { parts.path.hasPrefix($0) && parts.path.count > $0.count }
    }

    static func isGIFVideoURL(_ url: URL) -> Bool {
        guard let parts = secureParts(url), let host = parts.host?.lowercased(), videoHosts.contains(host),
              parts.percentEncodedPath == parts.path else { return false }
        return firstCapture(#"^/tweet_video/([A-Za-z0-9_-]{1,100})\.mp4$"#, in: parts.path) != nil
    }

    /// Only call this for the observed video.poster inside the selected post.
    /// X's GIF poster and complete MP4 share this ID. Never derive a movie from
    /// a profile image or a generic video thumbnail. Unknown query parameters
    /// are rejected rather than discarding a potential signature.
    static func gifURL(fromPoster url: URL) -> URL? {
        guard let parts = secureParts(url), parts.host?.lowercased() == "pbs.twimg.com",
              parts.percentEncodedPath == parts.path,
              (parts.queryItems ?? []).allSatisfy({ ["format", "name"].contains($0.name) }),
              let id = firstCapture(#"^/tweet_video_thumb/([A-Za-z0-9_-]{1,100})\.(?:jpg|jpeg|png|webp)$"#, in: parts.path) else { return nil }
        return URL(string: "https://video.twimg.com/tweet_video/\(id).mp4")
    }

    static func inspect(_ url: URL) async throws -> [MediaCandidate] {
        try await resolvePublicPost(url, primary: inspectXEmbed, fallback: inspectFxEmbed, backup: inspectVxTwitter)
    }

    /// Only an unavailable public embed can use the secondary public service.
    /// Cancellation, rate limits and invalid inputs never launch another request.
    static func resolvePublicPost(_ url: URL,
        primary: (URL) async throws -> [MediaCandidate],
        fallback: (URL) async throws -> [MediaCandidate],
        backup: (URL) async throws -> [MediaCandidate]) async throws -> [MediaCandidate] {
        guard postID(for: url) != nil else { throw DownloaderError.invalidURL }
        try Task.checkCancellation()
        do { return try await primary(url) }
        catch let error as XPostDiscoveryError {
            guard [.unavailable, .noAttachments, .noDirectVideo].contains(error) else { throw error }
        }
        try Task.checkCancellation()
        do { return try await fallback(url) }
        catch let first as FxEmbedLookupError where first.permitsBackupLookup {
            try Task.checkCancellation()
            do { return try await backup(url) }
            catch {
                try Task.checkCancellation()
                if error is CancellationError || (error as? URLError)?.code == .cancelled { throw error }
                throw XEmbedLookupFailure(fxEmbed: first, vxTwitter: error)
            }
        }
    }

    static func fxEmbedURL(for url: URL) throws -> URL {
        guard let id = postID(for: url), let endpoint = URL(string: "https://api.fxtwitter.com/2/status/" + id) else {
            throw DownloaderError.invalidURL
        }
        return endpoint
    }

    static func vxTwitterURL(for url: URL) throws -> URL {
        guard let id = postID(for: url), let page = browserPostURL(for: url) else {
            throw DownloaderError.invalidURL
        }
        let path = page.path.split(separator: "/")
        let handle = path.count == 3 && path[1] == "status" ? String(path[0]) : "i"
        guard let endpoint = URL(string: "https://api.vxtwitter.com/\(handle)/status/\(id)") else {
            throw DownloaderError.invalidURL
        }
        return endpoint
    }

    private static let fxEmbedCache = XPostResponseCache()
    private static let vxTwitterCache = XPostResponseCache()

    private static func inspectFxEmbed(_ url: URL) async throws -> [MediaCandidate] {
        let endpoint = try fxEmbedURL(for: url)
        guard let id = postID(for: url) else { throw FxEmbedLookupError.unavailable }
        try Task.checkCancellation()
        if let cached = await fxEmbedCache.value(for: id) {
            try Task.checkCancellation()
            return try fxEmbedCandidates(in: cached, for: url)
        }
        let data = try await XPostJSONLoader.fetch(endpoint)
        try Task.checkCancellation()
        let candidates = try fxEmbedCandidates(in: data, for: url)
        await fxEmbedCache.insert(data, for: id)
        return candidates
    }

    private static func inspectVxTwitter(_ url: URL) async throws -> [MediaCandidate] {
        let endpoint = try vxTwitterURL(for: url)
        guard let id = postID(for: url) else { throw DownloaderError.invalidURL }
        try Task.checkCancellation()
        if let cached = await vxTwitterCache.value(for: id) {
            try Task.checkCancellation()
            return try vxTwitterCandidates(in: cached, for: url)
        }
        let data = try await XPostJSONLoader.fetch(endpoint, timeout: 9)
        try Task.checkCancellation()
        let candidates = try vxTwitterCandidates(in: data, for: url)
        await vxTwitterCache.insert(data, for: id)
        return candidates
    }

    private static func fxEmbedStatus(in data: Data, for url: URL) throws -> (id: String, status: [String: Any], author: [String: Any]) {
        guard data.count <= maximumResponseBytes, let requested = postID(for: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let code = root["code"] as? Int else { throw FxEmbedLookupError.unavailable }
        if (400...599).contains(code) { throw FxEmbedLookupError.httpStatus(code) }
        guard code == 200, let status = root["status"] as? [String: Any], status["id"] as? String == requested,
              status["type"] as? String != "tombstone",
              status["provider"] as? String == "twitter",
              let rawPost = status["url"] as? String, let returnedURL = URL(string: rawPost), postID(for: returnedURL) == requested,
              let author = status["author"] as? [String: Any], author["protected"] as? Bool == false else {
            throw FxEmbedLookupError.unavailable
        }
        return (requested, status, author)
    }

    private static func fxEmbedDetails(id: String, status: [String: Any], author: [String: Any]) -> XPostDetails? {
        let fields: [String: Any?] = [
            "id": id, "handle": author["screen_name"], "name": author["name"], "avatar": author["avatar_url"],
            "caption": status["text"], "postedAt": status["created_timestamp"] ?? status["created_at"],
            "replies": status["replies"], "reposts": status["retweets"] ?? status["reposts"], "likes": status["likes"],
            "views": status["views"], "quote": fxEmbedQuote(status["quote"])
        ]
        return XPostDetails.parse(fields.compactMapValues { $0 }, for: id)
    }

    private static func fxEmbedQuote(_ value: Any?) -> [String: Any]? {
        guard let quote = value as? [String: Any], quote["type"] as? String != "tombstone",
              quote["provider"] as? String == "twitter", let id = quote["id"] as? String,
              let raw = quote["url"] as? String, let url = URL(string: raw), postID(for: url) == id,
              let author = quote["author"] as? [String: Any], author["protected"] as? Bool == false else { return nil }
        let media = (quote["media"] as? [String: Any]).flatMap { try? fxEmbedMedia($0) } ?? []
        let preview = media.first.flatMap { item in
            item[item["type"] as? String == "photo" ? "url" : "thumbnail_url"]
        }
        let fields: [String: Any?] = ["id": id, "handle": author["screen_name"], "name": author["name"],
                                     "caption": quote["text"], "preview": preview]
        return fields.compactMapValues { $0 }
    }

    private static func syndicationQuote(_ value: Any?) -> [String: Any]? {
        guard let quote = value as? [String: Any], quote["__typename"] as? String != "TweetTombstone",
              let id = quote["id_str"] as? String,
              let author = quote["user"] as? [String: Any], author["protected"] as? Bool != true else { return nil }
        let preview = (quote["mediaDetails"] as? [[String: Any]])?.first?["media_url_https"]
        let fields: [String: Any?] = ["id": id, "handle": author["screen_name"], "name": author["name"],
                                     "caption": (quote["text"] as? String).map(MediaDiscovery.decodeEntities), "preview": preview]
        return fields.compactMapValues { $0 }
    }

    /// Request missing public counts only when the user chooses a post export.
    /// Details captured from a browser session never activate this lookup.
    static func exportDetails(for candidate: MediaCandidate) async throws -> XPostDetails? {
        guard candidate.canSaveWithXPostDetails, var details = candidate.xPostDetails else { return nil }
        guard details.canUsePublicLookup, (details.replies == nil || details.reposts == nil ||
                details.likes == nil || details.views == nil),
              let page = candidate.sourcePageURL, let endpoint = try? fxEmbedURL(for: page) else { return details }
        do {
            let data: Data
            if let cached = await fxEmbedCache.value(for: details.postID) { data = cached }
            else { data = try await XPostJSONLoader.fetch(endpoint, timeout: 6) }
            let (id, status, author) = try fxEmbedStatus(in: data, for: page)
            await fxEmbedCache.insert(data, for: id)
            if let extra = fxEmbedDetails(id: id, status: status, author: author),
               extra.handle.caseInsensitiveCompare(details.handle) == .orderedSame {
                details.replies = details.replies ?? extra.replies
                details.reposts = details.reposts ?? extra.reposts
                details.likes = details.likes ?? extra.likes
                details.views = details.views ?? extra.views
                details.avatarURL = details.avatarURL ?? extra.avatarURL
                details.postedAt = details.postedAt ?? extra.postedAt
                details.quotedPost = details.quotedPost ?? extra.quotedPost
            }
        } catch {
            try Task.checkCancellation()
        }
        return details
    }

    /// Parse only the requested public post's own media. Quoted/reposted
    /// objects, profiles, proxy URLs and non-X downloads cannot become files.
    static func fxEmbedCandidates(in data: Data, for url: URL) throws -> [MediaCandidate] {
        let (requested, status, author) = try fxEmbedStatus(in: data, for: url)
        guard let media = status["media"] as? [String: Any] else { throw FxEmbedLookupError.noSupportedMedia }
        let own = try fxEmbedMedia(media)
        guard !own.isEmpty else { throw FxEmbedLookupError.noSupportedMedia }
        guard own.count <= DownloadPolicy.maximumCandidates else { throw XPostDiscoveryError.responseTooLarge }
        var attachments: [[String: Any]] = []
        for item in own {
            guard let type = item["type"] as? String else { throw FxEmbedLookupError.unavailable }
            if type == "photo" {
                attachments.append(["type": "photo", "media_url_https": item["url"] as? String ?? ""])
            } else if ["video", "gif", "animated_gif"].contains(type) {
                let formats = item["formats"] as? [[String: Any]] ?? []
                guard formats.count <= DownloadPolicy.maximumCandidates else { throw XPostDiscoveryError.responseTooLarge }
                var variants: [[String: Any]] = formats.compactMap { format in
                    guard let source = format["url"] as? String else { return nil }
                    let mime: String
                    switch format["container"] as? String {
                    case .some("mp4"): mime = "video/mp4"
                    case .some("m3u8"): mime = "application/vnd.apple.mpegurl"
                    case nil where format["container"] == nil && trustedVideoURL(source) != nil:
                        mime = "video/mp4"
                    case nil where format["container"] == nil && trustedHLSURL(source) != nil:
                        mime = "application/vnd.apple.mpegurl"
                    default: return nil
                    }
                    return ["url": source, "content_type": mime,
                            "bitrate": format["bitrate"] as? NSNumber ?? 0]
                }
                if let direct = item["url"] as? String, trustedVideoURL(direct) != nil,
                   !variants.contains(where: { $0["url"] as? String == direct }), variants.count < DownloadPolicy.maximumCandidates {
                    variants.append(["url": direct, "content_type": "video/mp4"])
                }
                attachments.append(["type": type == "video" ? "video" : "animated_gif",
                    "media_url_https": item["thumbnail_url"] as? String ?? "",
                    "video_info": ["variants": variants]])
            } else { throw FxEmbedLookupError.unavailable }
        }
        let translated = try JSONSerialization.data(withJSONObject: ["id_str": requested, "mediaDetails": attachments])
        let found: [MediaCandidate]
        do { found = try candidates(in: translated, for: url) }
        catch let error as XPostDiscoveryError where error == .noAttachments || error == .noDirectVideo {
            throw FxEmbedLookupError.noSupportedMedia
        }
        let details = fxEmbedDetails(id: requested, status: status, author: author)
        return found.map { candidate in
            var result = candidate
            result.title += " · FxEmbed lookup"
            result.xPostDetails = details
            return result
        }
    }

    static func vxTwitterCandidates(in data: Data, for url: URL) throws -> [MediaCandidate] {
        guard data.count <= maximumResponseBytes else { throw XPostDiscoveryError.responseTooLarge }
        guard let id = postID(for: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              root["tweetID"] as? String == id,
              let address = root["tweetURL"] as? String, let returned = URL(string: address), postID(for: returned) == id,
              root["error"] == nil, root["protected"] as? Bool != true, root["user_protected"] as? Bool != true,
              root["retweet"] == nil || root["retweet"] is NSNull,
              (root["retweetURL"] as? String ?? "").isEmpty else { throw VxTwitterLookupError.unavailable }
        guard let media = root["media_extended"] as? [[String: Any]], !media.isEmpty else {
            throw VxTwitterLookupError.noSupportedMedia
        }
        guard media.count <= DownloadPolicy.maximumCandidates else { throw XPostDiscoveryError.responseTooLarge }
        let attachments: [[String: Any]] = try media.map { item in
            guard let type = item["type"] as? String, let raw = item["url"] as? String else {
                throw VxTwitterLookupError.unavailable
            }
            switch type {
            case "image", "photo":
                return ["type": "photo", "media_url_https": raw]
            case "video", "gif", "animated_gif":
                let mime: String
                if trustedVideoURL(raw) != nil { mime = "video/mp4" }
                else if trustedHLSURL(raw) != nil { mime = "application/vnd.apple.mpegurl" }
                else { throw VxTwitterLookupError.noSupportedMedia }
                let thumb = (item["thumbnail_url"] as? String).flatMap { value -> String? in
                    guard let preview = URL(string: value), isQuotedPreviewURL(preview) else { return nil }
                    return value
                }
                var variant = item["size"] as? [String: Any] ?? [:]
                variant["url"] = raw
                variant["content_type"] = mime
                return ["type": type == "video" ? "video" : "animated_gif", "media_url_https": thumb ?? "",
                        "video_info": ["variants": [variant]]]
            default:
                throw VxTwitterLookupError.unavailable
            }
        }
        let normalized = try JSONSerialization.data(withJSONObject: ["id_str": id, "mediaDetails": attachments])
        let found: [MediaCandidate]
        do { found = try candidates(in: normalized, for: url) }
        catch let error as XPostDiscoveryError where error == .noAttachments || error == .noDirectVideo {
            throw VxTwitterLookupError.noSupportedMedia
        }
        let fields: [String: Any?] = [
            "id": id, "handle": root["user_screen_name"], "name": root["user_name"],
            "avatar": root["user_profile_image_url"], "caption": root["text"], "postedAt": root["date_epoch"],
            "replies": root["replies"], "reposts": root["retweets"], "likes": root["likes"]
        ]
        let details = XPostDetails.parse(fields.compactMapValues { $0 }, for: id)
        return found.map { candidate in
            var result = candidate
            result.title += " · vxTwitter lookup"
            result.xPostDetails = details
            return result
        }
    }

    private static func fxEmbedMedia(_ media: [String: Any]) throws -> [[String: Any]] {
        func list(_ key: String) throws -> [[String: Any]] {
            guard let value = media[key], !(value is NSNull) else { return [] }
            guard let items = value as? [[String: Any]] else { throw FxEmbedLookupError.unavailable }
            return items
        }
        let combined = try list("all")
        if !combined.isEmpty { return combined }
        let photos = try list("photos")
        let videos = try list("videos")
        return photos + videos
    }

    private static func inspectXEmbed(_ url: URL) async throws -> [MediaCandidate] {
        guard let id = postID(for: url) else { throw DownloaderError.invalidURL }
        try Task.checkCancellation()
        if let cached = await XPostResponseCache.shared.value(for: id) {
            return try candidates(in: cached, for: url)
        }
        let token = try syndicationToken(for: id)
        var endpoint = URLComponents(string: "https://cdn.syndication.twimg.com/tweet-result")!
        endpoint.queryItems = [URLQueryItem(name: "id", value: id), URLQueryItem(name: "lang", value: "en"), URLQueryItem(name: "token", value: token)]
        guard let requestURL = endpoint.url else { throw XPostDiscoveryError.unavailable }
        let data = try await XPostJSONLoader.fetch(requestURL)
        try Task.checkCancellation()
        let result = try candidates(in: data, for: url)
        await XPostResponseCache.shared.insert(data, for: id)
        return result
    }

    /// This is X's deterministic public embed token, not an account credential.
    /// JavaScriptCore supplies the same Number/base-36 rounding as the web
    /// embed. Only this fixed app-owned function executes; the ID is an argument.
    static func syndicationToken(for postID: String) throws -> String {
        guard postID.utf8.count <= 20, !postID.isEmpty,
              postID.utf8.allSatisfy({ (48...57).contains($0) }) else { throw DownloaderError.invalidURL }
        #if canImport(JavaScriptCore)
        guard let context = JSContext(),
              let function = context.evaluateScript("(function(id) { return ((Number(id) / 1e15) * Math.PI).toString(36).replace(/(0+|\\.)/g, ''); })"),
              let result = function.call(withArguments: [postID]), !result.isUndefined,
              let token = result.toString(), !token.isEmpty, token.utf8.count <= 40,
              token.utf8.allSatisfy({ (48...57).contains($0) || (97...122).contains($0) }) else {
            throw XPostDiscoveryError.unavailable
        }
        return token
        #else
        throw XPostDiscoveryError.tokenUnavailable
        #endif
    }

    static func candidates(in data: Data, for postURL: URL) throws -> [MediaCandidate] {
        guard let requestedID = postID(for: postURL) else { throw DownloaderError.invalidURL }
        guard data.count <= maximumResponseBytes else { throw XPostDiscoveryError.responseTooLarge }
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw XPostDiscoveryError.unavailable
        }
        guard root["tombstone"] == nil, root["error"] == nil, root["errors"] == nil,
              root["__typename"] as? String != "TweetTombstone",
              let returnedID = root["id_str"] as? String, returnedID == requestedID else {
            throw XPostDiscoveryError.unavailable
        }
        guard let attachments = root["mediaDetails"] as? [[String: Any]], !attachments.isEmpty else {
            throw XPostDiscoveryError.noAttachments
        }
        guard attachments.count <= DownloadPolicy.maximumCandidates else { throw XPostDiscoveryError.responseTooLarge }
        let sourcePage = try MediaDiscovery.validatedURL(postURL.absoluteString)
        var output: [MediaCandidate] = []
        var seen: Set<String> = []
        var hasMovie = false
        var missingMovie = false
        for (index, attachment) in attachments.enumerated() {
            let type = attachment["type"] as? String ?? ""
            let suffix = attachments.count > 1 ? " · \(index + 1)" : ""
            if type == "video" || type == "animated_gif" {
                hasMovie = true
                guard let info = attachment["video_info"] as? [String: Any],
                      let variants = info["variants"] as? [[String: Any]] else { missingMovie = true; continue }
                guard variants.count <= DownloadPolicy.maximumCandidates else { throw XPostDiscoveryError.responseTooLarge }
                var best: (url: URL, bitrate: Double, area: Int64, quality: MediaQuality?)?
                var bestStream: (url: URL, bitrate: Double, area: Int64, quality: MediaQuality?)?
                for variant in variants {
                    guard let raw = variant["url"] as? String else { continue }
                    let mime = DownloadPolicy.mime(variant["content_type"] as? String)
                    let isFile = mime == "video/mp4"
                    let isHLS = ["application/x-mpegurl", "application/vnd.apple.mpegurl",
                                 "audio/x-mpegurl", "audio/mpegurl"].contains(mime)
                    guard let url = isFile ? trustedVideoURL(raw) : (isHLS ? trustedHLSURL(raw) : nil) else { continue }
                    let rawBitrate = (variant["bitrate"] as? NSNumber)?.doubleValue ?? 0
                    let bitrate = rawBitrate.isFinite && rawBitrate >= 0 ? rawBitrate : 0
                    let area = pixelArea(in: url)
                    let quality = MediaQuality.from(payload: variant, url: url)
                    if isFile {
                        if best == nil || bitrate > best!.bitrate || (bitrate == best!.bitrate && area > best!.area) {
                            best = (url, bitrate, area, quality)
                        }
                    } else if bestStream == nil || bitrate > bestStream!.bitrate ||
                                (bitrate == bestStream!.bitrate && area > bestStream!.area) {
                        bestStream = (url, bitrate, area, quality)
                    }
                }
                // A URL-only share can expose the same supported HLS manifest
                // as Safari. Keep it a stream; the native assembler must still
                // validate its complete video/audio before any file is saved.
                guard let selected = best ?? bestStream else { missingMovie = true; continue }
                guard seen.insert(selected.url.absoluteString).inserted else { continue }
                let title = (type == "animated_gif" ? "X GIF" : "X video") + " · " + requestedID + suffix
                output.append(MediaCandidate(url: selected.url, title: title, kind: best == nil ? .stream : .video,
                                             sourcePageURL: sourcePage,
                                             mimeType: best == nil ? "application/vnd.apple.mpegurl" : "video/mp4",
                                             quality: selected.quality, animated: type == "animated_gif" ? true : nil,
                                             previewURL: MediaCandidate.checkedPreview(attachment["media_url_https"] as? String)))
            } else if type == "photo" {
                guard let raw = attachment["media_url_https"] as? String,
                      let url = try? MediaDiscovery.validatedURL(raw), let parts = secureParts(url),
                      parts.host?.lowercased() == "pbs.twimg.com", parts.path.hasPrefix("/media/"),
                      !isProfileImageURL(url), seen.insert(url.absoluteString).inserted else { continue }
                // Keep the listed URL for selection and as a transfer fallback.
                output.append(MediaCandidate(url: url, title: "X photo · " + requestedID + suffix, kind: .image, sourcePageURL: sourcePage))
            }
        }
        // Do not silently offer a photo as success when the same post has a
        // movie we failed to resolve. Let the user try the scoped browser path.
        if missingMovie { throw XPostDiscoveryError.noDirectVideo }
        guard !output.isEmpty else { throw hasMovie ? XPostDiscoveryError.noDirectVideo : XPostDiscoveryError.noAttachments }
        if let user = root["user"] as? [String: Any], user["protected"] as? Bool != true {
            let fields: [String: Any?] = [
                "id": requestedID, "handle": user["screen_name"], "name": user["name"],
                "avatar": user["profile_image_url_https"],
                "caption": (root["text"] as? String).map(MediaDiscovery.decodeEntities),
                "postedAt": root["created_at"], "replies": root["conversation_count"] ?? root["reply_count"],
                "reposts": root["retweet_count"], "likes": root["favorite_count"], "views": root["view_count"],
                "quote": syndicationQuote(root["quoted_tweet"])
            ]
            if var details = XPostDetails.parse(fields.compactMapValues { $0 }, for: requestedID) {
                details.canUsePublicLookup = true
                for index in output.indices { output[index].xPostDetails = details }
            }
        }
        return output
    }

    private static func secureParts(_ url: URL) -> URLComponents? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil,
              parts.port == nil || parts.port == 443 else { return nil }
        return parts
    }

    private static let photoFormats = ["jpg": "jpg", "jpeg": "jpg", "png": "png", "webp": "webp"]
    private static let photoSizes: Set<String> = ["orig", "4096x4096", "2048x2048", "900x900", "360x360", "240x240",
                                                  "120x120", "large", "medium", "small", "thumb"]

    /// Only rewrite ordinary size variants of the same X photo and format.
    /// Leave signed URLs, other CDN paths, and unfamiliar parameters verbatim.
    static func photoVariantURL(for url: URL, size: String) -> URL? {
        guard url.host?.lowercased() == "pbs.twimg.com", var parts = secureParts(url),
              parts.fragment == nil, parts.percentEncodedPath.hasPrefix("/media/"),
              parts.percentEncodedQuery?.contains("%") != true else { return nil }
        let path = parts.percentEncodedPath.dropFirst("/media/".count)
        let legacy = path.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...2).contains(legacy.count) else { return nil }
        let filename = legacy[0].split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(filename.count) else { return nil }
        let identifier = filename[0]
        guard (1...128).contains(identifier.utf8.count),
              identifier.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                                          (97...122).contains($0) || $0 == 45 || $0 == 95 }) else { return nil }
        let items = parts.queryItems ?? []
        guard items.count <= 2,
              items.allSatisfy({ ($0.name == "format" || $0.name == "name") && $0.value?.isEmpty == false }),
              Set(items.map(\.name)).count == items.count else { return nil }
        let extensionFormat = filename.count == 2 ? photoFormats[String(filename[1]).lowercased()] : nil
        let queryFormat = items.first(where: { $0.name == "format" })?.value
        let format = queryFormat.flatMap { photoFormats[$0] }
        guard filename.count == 1 || extensionFormat != nil,
              queryFormat == nil || format != nil,
              extensionFormat == nil || format == nil || extensionFormat == format,
              let chosenFormat = format ?? extensionFormat else { return nil }
        let querySize = items.first(where: { $0.name == "name" })?.value
        guard legacy.count == 1 || querySize == nil else { return nil }
        let listedSize = legacy.count == 2 ? String(legacy[1]) : querySize
        guard listedSize.map(photoSizes.contains) ?? true else { return nil }
        if listedSize == size { return url }
        parts.path = "/media/" + String(identifier)
        parts.queryItems = [URLQueryItem(name: "format", value: chosenFormat), URLQueryItem(name: "name", value: size)]
        return parts.url
    }

    private static func trustedVideoURL(_ raw: String) -> URL? {
        guard let url = try? MediaDiscovery.validatedURL(raw), let parts = secureParts(url),
              let host = parts.host?.lowercased(), videoHosts.contains(host),
              url.pathExtension.lowercased() == "mp4", MediaDiscovery.kind(for: url) == .video else { return nil }
        return url
    }

    private static func trustedHLSURL(_ raw: String) -> URL? {
        guard let url = URL(string: raw), url.absoluteString == raw,
              url.pathExtension.lowercased() == "m3u8",
              HLSDownloadPolicy.isTrustedResourceURL(url) else { return nil }
        return url
    }

    private static func pixelArea(in url: URL) -> Int64 {
        for component in url.pathComponents {
            let dimensions = component.split(separator: "x", omittingEmptySubsequences: false)
            guard dimensions.count == 2,
                  dimensions.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy({ (48...57).contains($0) }) }),
                  let width = Int64(dimensions[0]), let height = Int64(dimensions[1]),
                  (1...100_000).contains(width), (1...100_000).contains(height) else { continue }
            return width * height
        }
        return 0
    }

    private static func firstCapture(_ pattern: String, in value: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
              let range = Range(match.range(at: 1), in: value) else { return nil }
        return String(value[range])
    }
}

struct XPostLookupFailure: LocalizedError {
    let pageURL: URL
    let underlying: Error

    var errorDescription: String? { underlying.localizedDescription }
}

enum XPostDiscoveryError: LocalizedError, Equatable {
    case unavailable, noAttachments, noDirectVideo, responseTooLarge, rateLimited, tokenUnavailable, choosePost

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return "X’s public lookup did not return usable media for this post. A post visible in the X app may still require your signed-in session."
        case .noAttachments:
            return "X’s public lookup did not expose this post’s attachments. Sharing a post link does not include the X app’s signed-in session."
        case .noDirectVideo:
            return "X’s public lookup did not expose a supported video file or playlist for this post. Sharing a post link does not include the X app’s signed-in session."
        case .responseTooLarge:
            return "X returned more media information than this app can inspect."
        case .rateLimited:
            return "X is limiting requests. Pause attempts and wait before trying again. The app cannot shorten this limit."
        case .tokenUnavailable:
            return "X post discovery requires the iPhone or Mac build of this app. A direct media-file link can still be used."
        case .choosePost:
            return "Use the link to the individual X post containing your media."
        }
    }
}

/// Delegate delivery caps memory before appending a chunk. This session has
/// no account cookies or credential store, and never follows redirects.
private final class XPostJSONLoader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Data, Error>?
    private var session: URLSession?
    private var cancelled = false
    private var data = Data()
    private var receivedResponse = false
    private var expectedHost = "cdn.syndication.twimg.com"

    static func fetch(_ url: URL, timeout: TimeInterval? = nil) async throws -> Data {
        guard url.scheme == "https", url.user == nil, url.password == nil,
              url.port == nil, let host = url.host?.lowercased(),
              ["cdn.syndication.twimg.com", "api.fxtwitter.com", "api.vxtwitter.com"].contains(host) else {
            throw XPostDiscoveryError.unavailable
        }
        let loader = XPostJSONLoader()
        loader.expectedHost = host
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { loader.start(url, timeout: timeout, continuation: $0) }
        }, onCancel: { loader.cancel() })
    }

    private func start(_ url: URL, timeout: TimeInterval?, continuation: CheckedContinuation<Data, Error>) {
        lock.lock()
        if cancelled { lock.unlock(); continuation.resume(throwing: CancellationError()); return }
        self.continuation = continuation
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout ?? 20
        configuration.timeoutIntervalForResource = timeout ?? 30
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
        self.session = session
        var request = URLRequest(url: url)
        request.setValue("KimikoDownloader/public-media-lookup", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        session.dataTask(with: request).resume()
        lock.unlock()
    }

    private func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
        finish(.failure(CancellationError()))
    }

    private func finish(_ result: Result<Data, Error>) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        let session = self.session
        self.session = nil
        lock.unlock()
        continuation?.resume(with: result)
        session?.invalidateAndCancel()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let response = response as? HTTPURLResponse,
              response.url?.scheme?.lowercased() == "https",
              response.url?.host?.lowercased() == expectedHost else {
            completionHandler(.cancel); finish(.failure(XPostDiscoveryError.unavailable)); return
        }
        let status = response.statusCode
        guard status == 200 else {
            let error: Error
            switch expectedHost {
            case "api.fxtwitter.com": error = FxEmbedLookupError.httpStatus(status)
            case "api.vxtwitter.com": error = VxTwitterLookupError.httpStatus(status)
            default: error = status == 429 ? XPostDiscoveryError.rateLimited : XPostDiscoveryError.unavailable
            }
            completionHandler(.cancel)
            finish(.failure(error))
            return
        }
        guard DownloadPolicy.mime(response.mimeType) == "application/json" else {
            completionHandler(.cancel); finish(.failure(XPostDiscoveryError.unavailable)); return
        }
        guard response.expectedContentLength <= Int64(XPostDiscovery.maximumResponseBytes) else {
            completionHandler(.cancel); finish(.failure(XPostDiscoveryError.responseTooLarge)); return
        }
        receivedResponse = true
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive incoming: Data) {
        guard incoming.count <= XPostDiscovery.maximumResponseBytes - data.count else {
            finish(.failure(XPostDiscoveryError.responseTooLarge)); return
        }
        data.append(incoming)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { finish(.failure(error)); return }
        guard receivedResponse else { finish(.failure(XPostDiscoveryError.unavailable)); return }
        finish(.success(data))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
        finish(.failure(XPostDiscoveryError.unavailable))
    }
}

enum FxEmbedLookupError: LocalizedError, CustomNSError {
    case unavailable
    case noSupportedMedia
    case httpStatus(Int)

    var permitsBackupLookup: Bool {
        switch self {
        case .noSupportedMedia, .httpStatus(404), .httpStatus(500...599): return true
        default: return false
        }
    }

    static let errorDomain = "FxEmbedLookupError"
    var errorCode: Int {
        switch self {
        case .unavailable: return 0
        case .noSupportedMedia: return 1
        case .httpStatus(let code): return code
        }
    }
    var errorUserInfo: [String: Any] {
        [NSLocalizedDescriptionKey: errorDescription ?? "FxEmbed lookup failed."]
    }

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return "FxEmbed did not return a usable public response."
        case .noSupportedMedia:
            return "FxEmbed found the post but did not return a supported file."
        case .httpStatus(429):
            return "FxEmbed is limiting requests. Wait before retrying the public lookup."
        case .httpStatus(let code):
            return "FxEmbed returned HTTP \(code) for this post."
        }
    }
}

enum VxTwitterLookupError: LocalizedError, CustomNSError, Equatable {
    case unavailable
    case noSupportedMedia
    case httpStatus(Int)

    static let errorDomain = "VxTwitterLookupError"
    var errorCode: Int {
        switch self {
        case .unavailable: return 0
        case .noSupportedMedia: return 1
        case .httpStatus(let code): return code
        }
    }
    var errorUserInfo: [String: Any] {
        [NSLocalizedDescriptionKey: errorDescription ?? "vxTwitter lookup failed."]
    }
    var errorDescription: String? {
        switch self {
        case .unavailable: return "vxTwitter did not return a usable public response."
        case .noSupportedMedia: return "vxTwitter found the post but did not return a supported file."
        case .httpStatus(429): return "vxTwitter is limiting requests. Wait before retrying."
        case .httpStatus(let code): return "vxTwitter returned HTTP \(code) for this post."
        }
    }
}

struct XEmbedLookupFailure: LocalizedError {
    let fxEmbed: FxEmbedLookupError
    let vxTwitter: Error

    var errorDescription: String? {
        let backup = (vxTwitter as? VxTwitterLookupError)?.localizedDescription ?? "The backup X lookup could not complete."
        return fxEmbed.localizedDescription + " " + backup
    }
}
