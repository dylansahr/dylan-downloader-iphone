import Foundation

enum TikTokVideoError: LocalizedError, Equatable {
    case chooseVideo, unavailable, signInRequired, downloadNotOffered, downloadsDisabled, httpStatus(Int)

    var errorDescription: String? {
        switch self {
        case .chooseVideo:
            return "Share an individual TikTok video link."
        case .unavailable:
            return "TikTok didn’t return public video details for this post."
        case .signInRequired, .httpStatus(401):
            return "TikTok asked for sign-in before returning the video page."
        case .downloadNotOffered:
            return "TikTok showed the video details without a downloadable file. Check Share → Save video in TikTok."
        case .downloadsDisabled:
            return "TikTok reports that downloads are turned off for this video."
        case .httpStatus(429):
            return "TikTok is limiting requests. Try the link again later."
        case .httpStatus(let status):
            return "TikTok returned HTTP \(status) for the video page."
        }
    }
}

enum TikTokVideoDiscovery {
    private static let watchHosts: Set<String> = ["www.tiktok.com", "tiktok.com", "m.tiktok.com"]
    private static let shortHosts: Set<String> = ["vm.tiktok.com", "vt.tiktok.com"]
    private static let mediaDomains = ["tiktokcdn.com", "tiktokcdn-us.com", "tiktokcdn-eu.com", "tiktokv.com"]

    static func isWebsiteURL(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return watchHosts.contains(host) || shortHosts.contains(host)
    }

    static func postID(for url: URL) -> String? {
        guard let parts = secureComponents(url), watchHosts.contains(parts.host?.lowercased() ?? ""),
              parts.path.range(of: #"^/@[A-Za-z0-9_.]+/video/[0-9]{15,25}/?\z"#, options: .regularExpression) != nil else { return nil }
        return parts.path.split(separator: "/").last.map(String.init)
    }

    static func accepts(_ url: URL) -> Bool {
        if postID(for: url) != nil { return true }
        guard let parts = secureComponents(url), let host = parts.host?.lowercased() else { return false }
        let path = parts.path
        let pattern = shortHosts.contains(host) ? #"^/[A-Za-z0-9]+/?\z"# : #"^/t/[A-Za-z0-9]+/?\z"#
        return isWebsiteURL(url) && path.range(of: pattern, options: .regularExpression) != nil
    }

    static func allowsLookup(from original: URL, to response: URL) -> Bool {
        guard accepts(original), accepts(response) else { return false }
        return postID(for: original).map { postID(for: response) == $0 } ?? true
    }

    static func isSignInURL(_ url: URL) -> Bool {
        guard let parts = secureComponents(url), watchHosts.contains(parts.host?.lowercased() ?? "") else { return false }
        return ["/login", "/login/"].contains(parts.path)
    }

    static func result(in data: Data, for page: URL) throws -> PageMediaResult {
        guard let id = postID(for: page) else { throw TikTokVideoError.chooseVideo }
        guard data.count <= DownloadPolicy.maximumHTMLBytes,
              let html = String(data: data, encoding: .utf8) else { throw TikTokVideoError.unavailable }
        let item: [String: Any]
        if let payload = jsonScript("__UNIVERSAL_DATA_FOR_REHYDRATION__", in: html),
           let scope = payload["__DEFAULT_SCOPE__"] as? [String: Any],
           let detail = scope["webapp.video-detail"] as? [String: Any] {
            guard (detail["statusCode"] as? Int ?? 0) == 0,
                  let info = detail["itemInfo"] as? [String: Any],
                  let selected = info["itemStruct"] as? [String: Any], selected["id"] as? String == id else {
                throw TikTokVideoError.unavailable
            }
            item = selected
        } else if let payload = jsonScript("SIGI_STATE", in: html),
                  let modules = payload["ItemModule"] as? [String: Any],
                  let selected = modules[id] as? [String: Any], selected["id"] as? String == id {
            item = selected
        } else {
            throw TikTokVideoError.unavailable
        }
        guard item["privateItem"] as? Bool != true else { throw TikTokVideoError.unavailable }
        let controls = item["itemControl"] as? [String: Any]
        guard controls?["canDownload"] as? Bool != false else { throw TikTokVideoError.downloadsDisabled }
        guard let video = item["video"] as? [String: Any], let address = video["downloadAddr"] as? String,
              let download = mediaURL(address) else { throw TikTokVideoError.downloadNotOffered }

        let title = DownloadPolicy.cleanTitle(item["desc"] as? String ?? "", fallback: "TikTok video")
        let candidate = MediaCandidate(url: download, title: title, kind: .video, sourcePageURL: page,
                                       mimeType: "video/mp4", quality: MediaQuality.from(payload: video, url: download))
        return PageMediaResult(pageURL: page, candidates: [candidate], mode: .generic,
                               explanation: "TikTok offered a video download for this post.", capped: false)
    }

    private static func mediaURL(_ address: String) -> URL? {
        guard let url = try? MediaDiscovery.validatedURL(address), url.absoluteString == address,
              let parts = secureComponents(url), let host = parts.host?.lowercased() else { return nil }
        let mediaKind = MediaDiscovery.kind(for: url)
        guard mediaKind == .file || (mediaKind == .video && url.pathExtension.lowercased() == "mp4") else { return nil }
        let isCDN = mediaDomains.contains(where: { host == $0 || host.hasSuffix("." + $0) })
        let isDownloadEndpoint = watchHosts.contains(host) && ["/aweme/v1/play/", "/aweme/v1/download/"].contains(parts.path)
        return isCDN || isDownloadEndpoint ? url : nil
    }

    private static func secureComponents(_ url: URL) -> URLComponents? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.scheme == "https",
              parts.user == nil, parts.password == nil, parts.port == nil || parts.port == 443,
              !parts.percentEncodedPath.lowercased().contains("%2f") else { return nil }
        return parts
    }

    private static func jsonScript(_ id: String, in html: String) -> [String: Any]? {
        let pattern = #"(?is)<script\b[^>]*\s+id\s*=\s*(["'])\#(id)\1[^>]*>(.*?)</script\s*>"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let range = Range(match.range(at: 2), in: html),
              let data = html[range].data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}
