import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Recognize the user's track link without using a player token or the streaming API.
enum SoundCloudTrack {
    private static let pageHosts: Set<String> = ["soundcloud.com", "www.soundcloud.com", "m.soundcloud.com"]
    private static let shortHosts: Set<String> = ["on.soundcloud.com", "snd.sc", "soundcloud.app.goo.gl"]

    struct Page {
        let url: URL
        let title: String?
        let cover: URL?
        let trackID: String?
        let playbackDuration: Double?
    }

    static func accepts(_ url: URL) -> Bool {
        canonicalPage(url) != nil || isShortLink(url)
    }

    private static func isShortLink(_ url: URL) -> Bool {
        secureHost(url).map(shortHosts.contains) == true && url.path.count > 1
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
        let attribution: Set<String> = ["si", "ref", "p", "c"]
        if (parts.queryItems ?? []).allSatisfy({ $0.name.hasPrefix("utm_") || attribution.contains($0.name) }) { parts.query = nil }
        parts.fragment = nil
        return parts.url
    }

    static func allowsLookup(from source: URL, to destination: URL) -> Bool {
        if let source = canonicalPage(source) { return canonicalPage(destination)?.path == source.path }
        return isShortLink(source) && accepts(destination)
    }

    static func page(in data: Data, at url: URL) -> Page? {
        guard let url = canonicalPage(url) else { return nil }
        guard data.count <= DownloadPolicy.maximumHTMLBytes, let html = String(data: data, encoding: .utf8) else {
            return Page(url: url, title: nil, cover: nil, trackID: nil, playbackDuration: nil)
        }
        let head = html.range(of: "</head", options: .caseInsensitive).map { String(html[..<$0.lowerBound]) } ?? html
        let metadata = MediaDiscovery.openGraphMetadata(in: head, properties: ["og:url", "og:title", "og:image", "og:image:secure_url"])
        let canonical = metadata["og:url"].flatMap { URL(string: $0) }.flatMap(canonicalPage)
        let track = hydratedTrack(in: html, at: url)
        let title = track?.title ?? (canonical?.path == url.path ? metadata["og:title"] : nil)
        let cover = canonical?.path == url.path ? artworkURL(metadata["og:image:secure_url"]) ?? artworkURL(metadata["og:image"]) : nil
        let duration = track.flatMap { publicPlaybackDuration(sharing: $0.sharing, streamable: $0.streamable,
            policy: $0.policy, access: $0.access, duration: $0.duration, fullDuration: $0.fullDuration) }
        return Page(url: url, title: title.map { DownloadPolicy.cleanTitle($0, fallback: "") }.flatMap { $0.isEmpty ? nil : $0 },
                    cover: cover ?? artworkURL(track?.artwork), trackID: track?.id.flatMap { $0 > 0 ? String($0) : nil },
                    playbackDuration: duration)
    }

    private static func hydratedTrack(in html: String, at url: URL) -> Track? {
        guard let script = html.range(of: #"(?is)<script\b[^>]*>\s*window\.__sc_hydration\s*=\s*\[.*?</script\s*>"#,
                                      options: .regularExpression),
              let marker = html[script].range(of: "window.__sc_hydration", options: .caseInsensitive),
              let start = html[marker.upperBound..<script.upperBound].firstIndex(of: "["),
              let end = html[script].lastIndex(of: "]"), start <= end,
              let entries = try? JSONDecoder().decode([HydrationEntry].self, from: Data(html[start...end].utf8)) else {
            return nil
        }
        let matching = entries.compactMap(\.track).filter { track in
            guard let permalink = URL(string: track.permalink), let candidate = canonicalPage(permalink) else { return false }
            return candidate.path == url.path
        }
        return matching.count == 1 ? matching.first : nil
    }

    private struct HydrationEntry: Decodable {
        let track: Track?
        private enum CodingKeys: String, CodingKey { case hydratable, data }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            track = (try? fields.decode(String.self, forKey: .hydratable)) == "sound"
                ? try? fields.decode(Track.self, forKey: .data) : nil
        }
    }

    private struct Track: Decodable {
        let permalink: String
        let id: Int64?
        let title: String?
        let artwork: String?
        let sharing: String?
        let streamable: Bool?
        let policy: String?
        let access: String?
        let duration: Double?
        let fullDuration: Double?

        private enum CodingKeys: String, CodingKey {
            case permalink = "permalink_url"
            case id, title
            case artwork = "artwork_url"
            case sharing, streamable, policy, access, duration
            case fullDuration = "full_duration"
        }
    }

    static func publicPlaybackDuration(sharing: String?, streamable: Bool?, policy: String?, access: String?,
                                       duration: Double?, fullDuration: Double?) -> Double? {
        let playablePolicy = policy == "ALLOW" || policy == "MONETIZE"
        guard sharing == "public", streamable != false,
              policy == nil || playablePolicy, access == nil || access == "playable" else { return nil }
        let fullLength = fullDuration ?? (playablePolicy || access == "playable" ? duration : nil)
        guard let fullLength, fullLength.isFinite else { return nil }
        let seconds = fullLength / 1_000
        guard seconds > 0, seconds <= HLSDownloadPolicy.maximumDuration,
              duration.map({ durationMatches($0 / 1_000, expected: seconds) }) ?? true else { return nil }
        return seconds
    }

    static func durationMatches(_ actual: Double, expected: Double) -> Bool {
        actual.isFinite && actual > 0 && expected.isFinite && expected > 0
            && abs(actual - expected) <= min(4, max(1, expected * 0.01))
    }

    static func isPlaybackHost(_ host: String) -> Bool {
        host == "playback.media-streaming.soundcloud.cloud" || [
            "cf-hls-aac-media.sndcdn.com", "ec-hls-aac-media.sndcdn.com",
            "cf-hls-media.sndcdn.com", "ec-hls-media.sndcdn.com",
            "cf-media.sndcdn.com", "ec-media.sndcdn.com"
        ].contains(host)
    }

    static func playbackExtension(_ url: URL) -> String? {
        guard HLSDownloadPolicy.isTrustedResourceURL(url, source: .soundCloud) else { return nil }
        let ext = url.pathExtension.lowercased()
        return ["m3u8", "m4a", "aac", "mp3"].contains(ext) ? ext : nil
    }

    static func trustedPage(_ url: URL) -> Bool {
        guard let host = secureHost(url) else { return false }
        return host == "soundcloud.com" || host.hasSuffix(".soundcloud.com") || shortHosts.contains(host)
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
