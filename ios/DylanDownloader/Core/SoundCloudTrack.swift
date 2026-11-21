import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Recognize the user's track link without using a player token or the streaming API.
enum SoundCloudTrack {
    private static let pageHosts: Set<String> = ["soundcloud.com", "www.soundcloud.com", "m.soundcloud.com"]
    private static let shortHosts: Set<String> = ["on.soundcloud.com", "snd.sc", "soundcloud.app.goo.gl"]

    static func accepts(_ url: URL) -> Bool {
        canonicalPage(url) != nil || (secureHost(url).map(shortHosts.contains) == true && url.path.count > 1)
    }

    static func canonicalPage(_ url: URL) -> URL? {
        guard let host = secureHost(url), pageHosts.contains(host),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.percentEncodedPath == parts.path, parts.path.utf8.count <= 500 else { return nil }
        let route = parts.path.split(separator: "/")
        guard route.count == 2,
              !["discover", "search", "stream", "charts", "you", "pages", "upload", "settings"].contains(route[0]),
              !["tracks", "sets", "reposts", "likes", "albums", "popular-tracks", "followers", "following", "download"].contains(route[1]),
              route.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0)
                  || (97...122).contains($0) || $0 == 45 || $0 == 95 } }) else { return nil }
        parts.host = "soundcloud.com"
        parts.port = nil
        parts.path = "/" + route.joined(separator: "/")
        // Keep private share tokens or meaningful parameters intact.
        if (parts.queryItems ?? []).allSatisfy({ $0.name.hasPrefix("utm_") || $0.name == "si" }) { parts.query = nil }
        parts.fragment = nil
        return parts.url
    }

    static func trustedPage(_ url: URL) -> Bool {
        guard let host = secureHost(url) else { return false }
        return host == "soundcloud.com" || host.hasSuffix(".soundcloud.com") || shortHosts.contains(host)
    }

    static func trustedDownloadHost(_ url: URL) -> Bool {
        guard let host = secureHost(url) else { return false }
        return host == "soundcloud.com" || host.hasSuffix(".soundcloud.com") || host.hasSuffix(".sndcdn.com")
    }

    static func isOriginalDownload(_ response: HTTPURLResponse, downloadLink: Bool) -> Bool {
        let attachment = response.value(forHTTPHeaderField: "Content-Disposition")?.lowercased().hasPrefix("attachment") == true
        guard let url = response.url, trustedDownloadHost(url), response.statusCode == 200,
              downloadLink || attachment else { return false }
        let mime = DownloadPolicy.mime(response.mimeType)
        return mime.hasPrefix("audio/") || mime == "application/octet-stream" || mime == "application/ogg"
    }

    static func artworkURL(_ raw: String?) -> URL? {
        guard let raw, raw.utf8.count <= 8_192, let url = URL(string: raw),
              let host = secureHost(url), host.hasSuffix(".sndcdn.com"),
              ["jpg", "jpeg", "png", "webp"].contains(url.pathExtension.lowercased()) else { return nil }
        return url
    }

    private static func secureHost(_ url: URL) -> String? {
        guard url.scheme == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443 else { return nil }
        return url.host?.lowercased()
    }
}
