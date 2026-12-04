import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Recognize the user's track link without using a player token or the streaming API.
enum SoundCloudTrack {
    private static let pageHosts: Set<String> = ["soundcloud.com", "www.soundcloud.com", "m.soundcloud.com"]
    private static let shortHosts: Set<String> = ["on.soundcloud.com", "snd.sc", "soundcloud.app.goo.gl"]

    enum Availability: Equatable {
        case available, disabled, limitReached, unknown

        init(downloadable: Bool?, hasDownloadsLeft: Bool?) {
            switch (downloadable, hasDownloadsLeft) {
            case (false?, _): self = .disabled
            case (true?, false?): self = .limitReached
            case (true?, _): self = .available
            default: self = .unknown
            }
        }

        var message: String {
            switch self {
            case .available: return "Open SoundCloud, sign in if asked, then choose More → Download file."
            case .disabled: return "SoundCloud doesn’t offer a free file download for this track."
            case .limitReached: return "This track has reached its SoundCloud download limit."
            case .unknown: return "Open SoundCloud to check whether this track offers Download file."
            }
        }
    }

    struct Page {
        let url: URL
        let title: String?
        let cover: URL?
        let availability: Availability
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
        let unknown = Page(url: url, title: nil, cover: nil, availability: .unknown, playbackDuration: nil)
        guard data.count <= DownloadPolicy.maximumHTMLBytes, let html = String(data: data, encoding: .utf8),
              let script = html.range(of: #"(?is)<script\b[^>]*>\s*window\.__sc_hydration\s*=\s*\[.*?</script\s*>"#,
                                      options: .regularExpression),
              let marker = html[script].range(of: "window.__sc_hydration", options: .caseInsensitive),
              let start = html[marker.upperBound..<script.upperBound].firstIndex(of: "["),
              let end = html[script].lastIndex(of: "]"), start <= end,
              let entries = try? JSONDecoder().decode([HydrationEntry].self, from: Data(html[start...end].utf8)) else {
            return unknown
        }
        let matching = entries.compactMap(\.track).filter { track in
            guard let permalink = URL(string: track.permalink), let candidate = canonicalPage(permalink) else { return false }
            return candidate.path == url.path
        }
        guard matching.count == 1, let track = matching.first else { return unknown }
        let availability = Availability(downloadable: track.downloadable, hasDownloadsLeft: track.hasDownloadsLeft)
        let title = track.title.map { DownloadPolicy.cleanTitle($0, fallback: "") }.flatMap { $0.isEmpty ? nil : $0 }
        let duration = publicPlaybackDuration(sharing: track.sharing, streamable: track.streamable,
            policy: track.policy, access: track.access, duration: track.duration, fullDuration: track.fullDuration)
        return Page(url: url, title: title, cover: artworkURL(track.artwork), availability: availability,
                    playbackDuration: duration)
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
        let title: String?
        let artwork: String?
        let downloadable: Bool?
        let hasDownloadsLeft: Bool?
        let sharing: String?
        let streamable: Bool?
        let policy: String?
        let access: String?
        let duration: Double?
        let fullDuration: Double?

        private enum CodingKeys: String, CodingKey {
            case permalink = "permalink_url"
            case title
            case artwork = "artwork_url"
            case downloadable
            case hasDownloadsLeft = "has_downloads_left"
            case sharing, streamable, policy, access, duration
            case fullDuration = "full_duration"
        }
    }

    static func publicPlaybackDuration(sharing: String?, streamable: Bool?, policy: String?, access: String?,
                                       duration: Double?, fullDuration: Double?) -> Double? {
        guard sharing == "public", streamable == true, policy == nil || policy == "ALLOW",
              access == nil || access == "playable", let fullDuration, fullDuration.isFinite else { return nil }
        let seconds = fullDuration / 1_000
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
