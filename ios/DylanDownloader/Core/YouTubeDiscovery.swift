import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Two complete media files advertised by the same public player response.
struct YouTubeTrackPair: Equatable, Hashable, Codable, Sendable {
    static let maximumBytes: Int64 = 1_073_741_824
    static let maximumDurationMilliseconds: Int64 = 14_400_000

    let audioURL: URL
    let videoBytes: Int64
    let audioBytes: Int64
    let videoDurationMilliseconds: Int64
    let audioDurationMilliseconds: Int64

    var totalBytes: Int64? {
        guard videoBytes > 0, videoBytes < Self.maximumBytes,
              audioBytes > 0, audioBytes <= Self.maximumBytes - videoBytes else { return nil }
        return videoBytes + audioBytes
    }

    var hasAlignedDurations: Bool {
        let allowed = 1...Self.maximumDurationMilliseconds
        guard allowed.contains(videoDurationMilliseconds), allowed.contains(audioDurationMilliseconds) else { return false }
        let tolerance = max(250, min(1_000, videoDurationMilliseconds / 100))
        return abs(videoDurationMilliseconds - audioDurationMilliseconds) <= tolerance
    }
}

/// Resolves complete MP4 files and MP4/AAC track pairs for an exact public video.
enum YouTubeDiscovery {
    static let maximumResponseBytes = DownloadPolicy.maximumHTMLBytes
    static let mobileUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.6 Mobile/15E148 Safari/604.1"
    static let mobileReferer = "https://m.youtube.com/"
    static let watchReferer = "https://www.youtube.com/"
    private static let websiteHosts: Set<String> = [
        "youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com", "youtu.be"
    ]
    private static let mobileFormatLimit = 3
    private struct MissingPlayerResponse: Error {}

    private struct ParsedVideo {
        let page: PageMediaResult
        let mobileCombinedURLs: Set<URL>
        let mobileTrackPairs: [URL: [YouTubeTrackPair]]
        let advertisedQualities: [MediaQuality]
    }

    static func fileExplanation(for candidates: [MediaCandidate]) -> String {
        candidates.contains { $0.youTubeTracks != nil }
            ? "Choose a quality. Kimiko joins separate video and audio tracks into one MP4."
            : "Choose an MP4 with video and audio."
    }

    static func isWebsiteURL(_ url: URL) -> Bool {
        guard let parts = secureParts(url), let host = parts.host?.lowercased() else { return false }
        return websiteHosts.contains(host)
    }

    static func videoID(for url: URL) -> String? {
        guard isWebsiteURL(url), let parts = secureParts(url),
              parts.percentEncodedPath == parts.path else { return nil }
        let id: String?
        if parts.host?.lowercased() == "youtu.be" {
            id = capture(#"^/([A-Za-z0-9_-]{11})/?$"#, in: parts.path)
        } else if parts.path == "/watch" || parts.path == "/watch/" {
            let values = (parts.queryItems ?? []).filter { $0.name == "v" }
            guard values.count == 1 else { return nil }
            id = values[0].value
        } else {
            id = capture(#"^/(?:shorts|live|embed)/([A-Za-z0-9_-]{11})/?$"#, in: parts.path)
        }
        guard let id, id.utf8.count == 11,
              id.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0)
                  || (97...122).contains($0) || $0 == 45 || $0 == 95 }) else { return nil }
        // These embed routes select a playlist or a channel's current live
        // stream. Their eleven-character names are not an exact video ID.
        if parts.path.hasPrefix("/embed/"), ["videoseries", "live_stream"].contains(id) {
            return nil
        }
        return id
    }

    static func inspect(_ url: URL, configuration: URLSessionConfiguration? = nil) async throws -> PageMediaResult {
        try Task.checkCancellation()
        guard let id = videoID(for: url) else { throw YouTubeDiscoveryError.chooseVideo }
        // Resolve the selected video, not a playlist, related recommendation or
        // a redirect embedded in a share query. Media URLs are never rewritten.
        let watch = URL(string: "https://www.youtube.com/watch?v=" + id)!
        let mobile = URL(string: "https://m.youtube.com/watch?v=" + id + "&app=m")!
        // The YouTube app commonly shares a short URL. Overlap the exact
        // mobile page lookup while keeping the desktop results first.
        async let prefetchedMobile: Data? = url.host?.lowercased() == "youtu.be"
            ? YouTubePageLoader.fetch(mobile, configuration: configuration) : nil
        let desktop: ParsedVideo?
        let desktopError: YouTubeDiscoveryError?
        do {
            let data = try await YouTubePageLoader.fetch(watch, configuration: configuration)
            try Task.checkCancellation()
            let parsed = try parse(in: data, for: url, mobilePage: nil)
            guard higherSeparateQualityReported(in: parsed.advertisedQualities, than: parsed.page.candidates) else {
                return parsed.page
            }
            desktop = parsed
            desktopError = nil
        } catch let error as YouTubeDiscoveryError
                    where [.playerStreamOnly, .playerProcessingRequired, .responseTooLarge].contains(error) {
            desktop = nil
            desktopError = error
        } catch is MissingPlayerResponse {
            desktop = nil
            desktopError = .unavailable
        }

        do {
            let mobileData: Data
            if let prefetched = try await prefetchedMobile { mobileData = prefetched }
            else { mobileData = try await YouTubePageLoader.fetch(mobile, configuration: configuration) }
            let resolved = try await inspectMobile(mobileData, for: url, mobilePage: mobile,
                                                  originalError: desktopError, configuration: configuration)
            guard let desktop else { return resolved.page }
            return resolvedPage(desktop.page.pageURL,
                                candidates: desktop.page.candidates + resolved.page.candidates,
                                advertisedQualities: desktop.advertisedQualities + resolved.advertisedQualities,
                                capped: desktop.page.capped || resolved.page.capped)
        } catch {
            try Task.checkCancellation()
            // A failed mobile lookup must leave a usable desktop source available.
            if let desktop { return desktop.page }
            throw error
        }
    }

    private static func inspectMobile(_ data: Data, for url: URL, mobilePage: URL,
                                      originalError: YouTubeDiscoveryError?,
                                      configuration: URLSessionConfiguration?) async throws
        -> (page: PageMediaResult, advertisedQualities: [MediaQuality]) {
        try Task.checkCancellation()
        let parsed: ParsedVideo
        do {
            parsed = try parse(in: data, for: url, mobilePage: mobilePage)
        } catch is MissingPlayerResponse {
            throw originalError ?? YouTubeDiscoveryError.unavailable
        } catch let error as YouTubeDiscoveryError where [.playerStreamOnly, .playerProcessingRequired, .unsupportedPlayback].contains(error) {
            throw originalError ?? error
        }

        let result = parsed.page
        var candidates = result.candidates.filter {
            !parsed.mobileCombinedURLs.contains($0.url) && parsed.mobileTrackPairs[$0.url] == nil
        }
        do {
            let file = try await checkedMobileCandidate(in: parsed, configuration: configuration)
            candidates.append(file)
        } catch is YouTubeDiscoveryError where !candidates.isEmpty {
            // An unavailable mobile file cannot invalidate an existing direct source.
        }
        let page = resolvedPage(result.pageURL, candidates: candidates, advertisedQualities: parsed.advertisedQualities,
                                capped: result.capped)
        return (page, parsed.advertisedQualities)
    }

    private static func checkedMobileCandidate(in parsed: ParsedVideo,
                                               configuration: URLSessionConfiguration?) async throws -> MediaCandidate {
        var checks: [URL: MediaFileSizeProbe.Result] = [:]
        func checkedBytes(_ url: URL, mimeType: String, bytes: Int64?) async throws -> Int64? {
            try Task.checkCancellation()
            let response: MediaFileSizeProbe.Result
            if let previous = checks[url] {
                response = previous
            } else {
                response = await MediaFileSizeProbe.checkYouTubeMP4(url, mimeType: mimeType, bytes: bytes,
                                                                    configuration: configuration)
                try Task.checkCancellation()
                if response == .rateLimited { throw YouTubeDiscoveryError.rateLimited }
                checks[url] = response
            }
            guard let confirmed = response.byteCount, bytes == nil || bytes == confirmed else { return nil }
            return confirmed
        }

        let combined = parsed.page.candidates.lazy.filter { parsed.mobileCombinedURLs.contains($0.url) }.prefix(mobileFormatLimit)
        let videos = parsed.page.candidates.lazy.filter { parsed.mobileTrackPairs[$0.url] != nil }.prefix(mobileFormatLimit)
        for var file in MediaQuality.orderedCandidates(Array(combined) + Array(videos)) {
            if let pairs = parsed.mobileTrackPairs[file.url], let first = pairs.first {
                guard try await checkedBytes(file.url, mimeType: "video/mp4", bytes: first.videoBytes) != nil else { continue }
                for pair in pairs where try await checkedBytes(pair.audioURL, mimeType: "audio/mp4", bytes: pair.audioBytes) != nil {
                    file.byteCount = pair.totalBytes
                    file.youTubeTracks = pair
                    return file
                }
            } else if let bytes = try await checkedBytes(file.url, mimeType: "video/mp4", bytes: file.byteCount) {
                file.byteCount = bytes
                return file
            }
        }
        throw checks.values.contains(.accessDenied) ? YouTubeDiscoveryError.fileAccessDenied : .mobileFileUnavailable
    }

    static func result(in data: Data, for pageURL: URL) throws -> PageMediaResult {
        do { return try parse(in: data, for: pageURL, mobilePage: nil).page }
        catch is MissingPlayerResponse { throw YouTubeDiscoveryError.unavailable }
    }

    private static func parse(in data: Data, for pageURL: URL, mobilePage: URL?) throws -> ParsedVideo {
        guard let requestedID = videoID(for: pageURL) else { throw YouTubeDiscoveryError.chooseVideo }
        guard data.count <= maximumResponseBytes else { throw YouTubeDiscoveryError.responseTooLarge }
        guard let html = String(data: data, encoding: .utf8) else { throw YouTubeDiscoveryError.unavailable }
        let responses = try playerResponses(in: html)
        guard !responses.isEmpty else { throw MissingPlayerResponse() }
        // A public page can contain ads and recommendations. Their player
        // objects cannot substitute for this exact video's response.
        let matching = responses.filter { ($0["videoDetails"] as? [String: Any])?["videoId"] as? String == requestedID }
        guard matching.count <= 1 else { throw YouTubeDiscoveryError.unavailable }
        guard let response = matching.first else {
            if responses.count == 1,
               (responses[0]["videoDetails"] as? [String: Any])?["videoId"] as? String == nil,
               let status = responses[0]["playabilityStatus"] as? [String: Any],
               status["status"] as? String == "LOGIN_REQUIRED" {
                throw signInError(status)
            }
            throw YouTubeDiscoveryError.unavailable
        }
        let status = response["playabilityStatus"] as? [String: Any] ?? [:]
        if status["status"] as? String == "LOGIN_REQUIRED" { throw signInError(status) }
        guard status["status"] as? String == "OK" else { throw YouTubeDiscoveryError.unavailable }
        let details = response["videoDetails"] as? [String: Any] ?? [:]
        if details["isPrivate"] as? Bool == true { throw YouTubeDiscoveryError.signInRequired }
        guard details["isLive"] as? Bool != true, details["isUpcoming"] as? Bool != true else {
            throw YouTubeDiscoveryError.unsupportedPlayback
        }
        guard let streaming = response["streamingData"] as? [String: Any] else { throw YouTubeDiscoveryError.unsupportedPlayback }
        if hasProtection(streaming) { throw YouTubeDiscoveryError.unsupportedPlayback }
        let formats = streaming["formats"] as? [[String: Any]] ?? []
        let adaptive = streaming["adaptiveFormats"] as? [[String: Any]] ?? []
        guard formats.count <= DownloadPolicy.maximumCandidates, adaptive.count <= DownloadPolicy.maximumCandidates else {
            throw YouTubeDiscoveryError.responseTooLarge
        }
        let sourcePage = try MediaDiscovery.validatedURL(pageURL.absoluteString)
        let videoTitle = DownloadPolicy.cleanTitle(details["title"] as? String ?? "", fallback: "YouTube video · " + requestedID)
        var output: [MediaCandidate] = []
        var mobileCombinedURLs: Set<URL> = []
        var seen: Set<String> = []
        var needsPlayerProcessing = false
        for format in formats {
            if format["signatureCipher"] != nil || format["cipher"] != nil {
                needsPlayerProcessing = true
                continue
            }
            guard !hasProtection(format), format["initRange"] == nil, format["indexRange"] == nil,
                  format["type"] as? String != "FORMAT_STREAM_TYPE_OTF",
                  let mime = format["mimeType"] as? String, hasCompleteMP4Codecs(mime),
                  let raw = format["url"] as? String, let url = URL(string: raw) else { continue }
            let bytes = completeFileSize(format["contentLength"])
            let mobileFile = mobilePage != nil && (
                isSignedMobileMP4URL(url, mimeType: "video/mp4", bytes: bytes) ||
                (format["contentLength"] == nil && format["itag"] as? Int == 18 && isMobileMP4WithoutLength(url))
            )
            if hasPlayerChallenge(url) && !mobileFile { needsPlayerProcessing = true; continue }
            guard isDownloadURL(url) || mobileFile, url.absoluteString == raw, seen.insert(raw).inserted else { continue }
            if mobileFile { mobileCombinedURLs.insert(url) }
            var metadata = format
            if metadata["quality"] == nil { metadata["quality"] = format["qualityLabel"] }
            output.append(MediaCandidate(url: url, title: videoTitle + " · Video + audio",
                                         kind: .video, sourcePageURL: mobileFile ? mobilePage : sourcePage, mimeType: "video/mp4",
                                         quality: MediaQuality.from(payload: metadata, url: url),
                                         byteCount: bytes))
        }
        let tracks = separatedCandidates(in: adaptive, details: details, sourcePage: sourcePage, mobilePage: mobilePage,
                                         title: videoTitle, seen: &seen)
        output += tracks.candidates
        guard !output.isEmpty else {
            if streaming["serverAbrStreamingUrl"] is String { throw YouTubeDiscoveryError.playerStreamOnly }
            let adaptiveNeedsProcessing = adaptive.contains { format in
                if format["signatureCipher"] != nil || format["cipher"] != nil { return true }
                return (format["url"] as? String).flatMap { URL(string: $0) }.map(hasPlayerChallenge) == true
            }
            throw needsPlayerProcessing || adaptiveNeedsProcessing
                ? YouTubeDiscoveryError.playerProcessingRequired : .unsupportedPlayback
        }
        if let poster = thumbnailURL(in: details, for: requestedID) {
            for index in output.indices { output[index].previewURL = poster }
        }
        let advertised = adaptive.compactMap { format -> MediaQuality? in
            guard DownloadPolicy.mime(format["mimeType"] as? String).hasPrefix("video/") else { return nil }
            return MediaQuality.from(payload: format)
        }
        let page = resolvedPage(sourcePage, candidates: output, advertisedQualities: advertised)
        return ParsedVideo(page: page, mobileCombinedURLs: mobileCombinedURLs,
                           mobileTrackPairs: tracks.mobilePairs, advertisedQualities: advertised)
    }

    private static func resolvedPage(_ page: URL, candidates: [MediaCandidate], advertisedQualities: [MediaQuality],
                                     capped: Bool = false) -> PageMediaResult {
        var urls: Set<String> = []
        let ordered = MediaQuality.orderedCandidates(candidates.filter { urls.insert($0.url.absoluteString).inserted })
        var explanation = fileExplanation(for: ordered)
        if higherSeparateQualityReported(in: advertisedQualities, than: ordered) {
            explanation += " YouTube lists some higher qualities for playback only."
        }
        return PageMediaResult(pageURL: page, candidates: Array(ordered.prefix(DownloadPolicy.maximumCandidates)),
                               mode: .generic, explanation: explanation, capped: capped || ordered.count > DownloadPolicy.maximumCandidates)
    }

    static func canSavePair(_ candidate: MediaCandidate) -> Bool {
        guard let pair = candidate.youTubeTracks, let page = candidate.sourcePageURL,
              videoID(for: page) != nil, candidate.kind == .video,
              DownloadPolicy.mime(candidate.mimeType) == "video/mp4",
              let total = pair.totalBytes, candidate.byteCount == total, pair.hasAlignedDurations,
              candidate.url != pair.audioURL else { return false }
        let mobile = mobileTrackURLs(for: candidate)
        return (mobile.contains(candidate.url) || isDownloadURL(candidate.url))
            && (mobile.contains(pair.audioURL) || isDownloadURL(pair.audioURL))
    }

    static func mobileTrackURLs(for candidate: MediaCandidate) -> Set<URL> {
        guard let pair = candidate.youTubeTracks, let page = candidate.sourcePageURL,
              page.host == "m.youtube.com", videoID(for: page) != nil else { return [] }
        var urls: Set<URL> = []
        if isSignedMobileMP4URL(candidate.url, mimeType: "video/mp4", bytes: pair.videoBytes) {
            urls.insert(candidate.url)
        }
        if isSignedMobileMP4URL(pair.audioURL, mimeType: "audio/mp4", bytes: pair.audioBytes) {
            urls.insert(pair.audioURL)
        }
        return urls
    }

    static func isMobileFile(_ candidate: MediaCandidate) -> Bool {
        guard let page = candidate.sourcePageURL, page.host == "m.youtube.com",
              videoID(for: page) != nil, candidate.youTubeTracks == nil, candidate.kind == .video,
              DownloadPolicy.mime(candidate.mimeType) == "video/mp4", let bytes = candidate.byteCount, bytes > 0 else { return false }
        return isSignedMobileMP4URL(candidate.url, mimeType: "video/mp4", bytes: bytes)
            || (bytes <= YouTubeTrackPair.maximumBytes && isMobileMP4WithoutLength(candidate.url))
    }

    static func isSignedMobileMP4URL(_ url: URL, mimeType: String, bytes: Int64?) -> Bool {
        guard let bytes, bytes > 0 else { return false }
        return signedMobileMP4Parameters(url, mimeType: mimeType)?["clen"] == [String(bytes)]
    }

    // The public mobile player can omit the length for its combined MP4 (itag 18).
    static func isMobileMP4WithoutLength(_ url: URL) -> Bool {
        guard let fields = signedMobileMP4Parameters(url, mimeType: "video/mp4"),
              fields["clen"] == nil, fields["itag"] == ["18"],
              let ids = fields["id"], ids.count == 1, ids[0]?.isEmpty == false else { return false }
        return true
    }

    private static func signedMobileMP4Parameters(_ url: URL, mimeType: String) -> [String: [String?]]? {
        guard mimeType == "video/mp4" || mimeType == "audio/mp4",
              isMediaEndpoint(url),
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        let fields = Dictionary(grouping: items, by: { $0.name.lowercased() }).mapValues { $0.map(\.value) }
        let signatures = (fields["sig"] ?? []) + (fields["signature"] ?? [])
        guard Set(fields.keys).isDisjoint(with: ["s", "cipher", "signaturecipher", "sabr", "ump"]),
              fields["c"] == ["MWEB"], fields["mime"] == [mimeType],
              signatures.count == 1, signatures[0]?.isEmpty == false else { return nil }
        return fields
    }

    /// A CDN may relocate a media file. Accept the server's supplied URL
    /// only for the same video ID, format, media type and advertised length.
    static func isSameMobileFile(_ url: URL, as original: URL) -> Bool {
        if url == original { return true }
        guard let old = URLComponents(url: original, resolvingAgainstBaseURL: false)?.queryItems,
              let new = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return false }
        func value(_ key: String, in items: [URLQueryItem]) -> String? {
            let values = items.filter { $0.name.lowercased() == key }.map(\.value)
            guard values.count == 1, let value = values[0], !value.isEmpty else { return nil }
            return value
        }
        guard let id = value("id", in: old), let format = value("itag", in: old),
              let mime = value("mime", in: old), let size = value("clen", in: old).flatMap(Int64.init),
              isSignedMobileMP4URL(original, mimeType: mime, bytes: size),
              isSignedMobileMP4URL(url, mimeType: mime, bytes: size) else { return false }
        return value("id", in: new) == id && value("itag", in: new) == format
    }

    private static func thumbnailURL(in details: [String: Any], for videoID: String) -> URL? {
        guard let data = details["thumbnail"] as? [String: Any],
              let thumbnails = data["thumbnails"] as? [[String: Any]] else { return nil }
        let options: [(url: URL, width: Int)] = thumbnails.prefix(12).compactMap { entry in
            guard let raw = entry["url"] as? String, let url = URL(string: raw),
                  let parts = secureParts(url), parts.host == "i.ytimg.com", parts.fragment == nil,
                  parts.percentEncodedPath == parts.path,
                  let width = entry["width"] as? Int, (1...4096).contains(width),
                  ["jpg", "jpeg", "webp"].contains(url.pathExtension.lowercased()) else { return nil }
            let path = url.pathComponents
            guard path.count == 4, ["vi", "vi_webp"].contains(path[1]), path[2] == videoID else { return nil }
            return (url, width)
        }
        return options.filter { $0.width >= 320 }.min(by: { $0.width < $1.width })?.url
            ?? options.max(by: { $0.width < $1.width })?.url
    }

    private struct AdaptiveFile {
        let url: URL
        let bytes: Int64
        let durationMilliseconds: Int64
        let isMobile: Bool
    }

    private static func separatedCandidates(in formats: [[String: Any]], details: [String: Any],
                                            sourcePage: URL, mobilePage: URL?, title: String,
                                            seen: inout Set<String>) -> (candidates: [MediaCandidate], mobilePairs: [URL: [YouTubeTrackPair]]) {
        // Compare both advertised track durations with the video’s full length.
        guard let duration = completeFileSize(details["lengthSeconds"]),
              duration <= YouTubeTrackPair.maximumDurationMilliseconds / 1_000 else { return ([], [:]) }
        let fullMilliseconds = duration * 1_000
        let audioFormats = formats.filter { format in
            guard format["isDrc"] as? Bool != true else { return false }
            if let track = format["audioTrack"] as? [String: Any] {
                return track["audioIsDefault"] as? Bool == true
            }
            return format["audioTrack"] == nil
        }.sorted { ($0["bitrate"] as? Int ?? 0) > ($1["bitrate"] as? Int ?? 0) }
        let audios = audioFormats.compactMap {
            adaptiveFile($0, mime: "audio/mp4", codec: "mp4a.", fullMilliseconds: fullMilliseconds,
                         allowMobile: mobilePage != nil)
        }
        guard !audios.isEmpty else { return ([], [:]) }
        var mobilePairs: [URL: [YouTubeTrackPair]] = [:]
        let candidates: [MediaCandidate] = formats.compactMap { format in
            guard let video = adaptiveFile(format, mime: "video/mp4", codec: "avc1.", fullMilliseconds: fullMilliseconds,
                                           allowMobile: mobilePage != nil),
                  !seen.contains(video.url.absoluteString) else { return nil }
            var directPair: YouTubeTrackPair?
            var pairs: [YouTubeTrackPair] = []
            var seenAudio: Set<URL> = []
            for audio in audios where audio.url != video.url {
                let pair = YouTubeTrackPair(audioURL: audio.url, videoBytes: video.bytes, audioBytes: audio.bytes,
                                            videoDurationMilliseconds: video.durationMilliseconds,
                                            audioDurationMilliseconds: audio.durationMilliseconds)
                guard pair.totalBytes != nil, pair.hasAlignedDurations, seenAudio.insert(audio.url).inserted else { continue }
                if !video.isMobile && !audio.isMobile {
                    directPair = pair
                    break
                }
                if pairs.count < mobileFormatLimit { pairs.append(pair) }
                if video.isMobile && pairs.count == mobileFormatLimit { break }
            }
            guard let pair = directPair ?? pairs.first else { return nil }
            if directPair == nil { mobilePairs[video.url] = pairs }
            seen.insert(video.url.absoluteString)
            return MediaCandidate(url: video.url, title: title + " · Video + audio", kind: .video,
                                  sourcePageURL: directPair == nil ? mobilePage : sourcePage, mimeType: "video/mp4",
                                  quality: MediaQuality.from(payload: format, url: video.url),
                                  byteCount: pair.totalBytes, youTubeTracks: pair)
        }
        return (candidates, mobilePairs)
    }

    private static func adaptiveFile(_ format: [String: Any], mime: String, codec: String,
                                     fullMilliseconds: Int64, allowMobile: Bool) -> AdaptiveFile? {
        guard !hasProtection(format), format["signatureCipher"] == nil, format["cipher"] == nil,
              format["type"] as? String != "FORMAT_STREAM_TYPE_OTF",
              let declared = format["mimeType"] as? String, DownloadPolicy.mime(declared) == mime,
              let codecs = codecList(declared), codecs.count == 1, codecs[0].hasPrefix(codec),
              let raw = format["url"] as? String, let url = URL(string: raw), url.absoluteString == raw,
              let size = completeFileSize(format["contentLength"]),
              size <= YouTubeTrackPair.maximumBytes,
              let duration = completeFileSize(format["approxDurationMs"]),
              duration <= YouTubeTrackPair.maximumDurationMilliseconds,
              abs(duration - fullMilliseconds) <= 1_500 else { return nil }
        let isMobile = allowMobile && isSignedMobileMP4URL(url, mimeType: mime, bytes: size)
        guard isMobile || isDownloadURL(url) else { return nil }
        return AdaptiveFile(url: url, bytes: size, durationMilliseconds: duration, isMobile: isMobile)
    }

    private static func signInError(_ status: [String: Any]) -> YouTubeDiscoveryError {
        let reason = (status["reason"] as? String ?? "").lowercased()
        return reason.contains("not a bot") ? .verificationRequired : .signInRequired
    }

    private static func completeFileSize(_ value: Any?) -> Int64? {
        guard let raw = value as? String, !raw.isEmpty,
              raw.utf8.allSatisfy({ (48...57).contains($0) }),
              let bytes = Int64(raw), bytes > 0 else { return nil }
        return bytes
    }

    /// Used only to recheck results from the exact-video resolver. A URL found
    /// in arbitrary page HTML is not enough to establish video ownership.
    static func isDownloadURL(_ url: URL) -> Bool {
        isMediaEndpoint(url) && !hasPlayerChallenge(url)
    }

    static func isMediaEndpoint(_ url: URL) -> Bool {
        guard let parts = secureParts(url), parts.fragment == nil,
              parts.percentEncodedPath == "/videoplayback", let host = parts.host?.lowercased(),
              host == "googlevideo.com" || host.hasSuffix(".googlevideo.com"),
              !host.hasPrefix("."), !host.contains("..") else { return false }
        let partialKeys: Set<String> = ["range", "sq", "begin", "start", "end"]
        return !(parts.queryItems ?? []).contains { partialKeys.contains($0.name.lowercased()) }
    }

    private static func secureParts(_ url: URL) -> URLComponents? {
        let raw = url.absoluteString
        guard !raw.isEmpty, raw.utf8.count <= 8_192,
              !raw.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil,
              parts.port == nil || parts.port == 443 else { return nil }
        return parts
    }

    private static func hasPlayerChallenge(_ url: URL) -> Bool {
        let names = Set((URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { $0.name.lowercased() })
        return !names.isDisjoint(with: ["n", "s", "cipher", "signaturecipher"])
    }

    private static func hasProtection(_ value: [String: Any]) -> Bool {
        for key in ["drmFamilies", "licenseInfos", "drmTrackType"] {
            if let item = value[key], !(item is NSNull) { return true }
        }
        return false
    }

    private static func hasCompleteMP4Codecs(_ mime: String) -> Bool {
        guard DownloadPolicy.mime(mime) == "video/mp4", let codecs = codecList(mime) else { return false }
        return codecs.count == 2 && codecs.contains(where: { $0.hasPrefix("avc1.") })
            && codecs.contains(where: { $0.hasPrefix("mp4a.") })
    }

    private static func codecList(_ mime: String) -> [String]? {
        guard let list = capture(#"(?i)(?:^|;)\s*codecs\s*=\s*"([^"]+)""#, in: mime) else { return nil }
        return list.lowercased().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func higherSeparateQualityReported(in qualities: [MediaQuality], than candidates: [MediaCandidate]) -> Bool {
        func area(_ quality: MediaQuality?) -> Int64 {
            Int64(quality?.width ?? 0) * Int64(quality?.height ?? 0)
        }
        let maximumArea = candidates.map { area($0.quality) }.max() ?? 0
        let maximumFPS = candidates.filter { area($0.quality) == maximumArea }.compactMap { $0.quality?.frameRate }.max() ?? 0
        return qualities.contains { quality in
            return area(quality) > maximumArea || (area(quality) == maximumArea && (quality.frameRate ?? 0) > maximumFPS)
        }
    }

    private static func playerResponses(in html: String) throws -> [[String: Any]] {
        let scripts = try NSRegularExpression(pattern: #"(?is)<script\b[^>]*>(.*?)</script\s*>"#)
        let marker = try NSRegularExpression(pattern: #"(?:^|[;\r\n])\s*(?:(?:var|let|const)\s+)?(?:ytInitialPlayerResponse|window\s*\.\s*ytInitialPlayerResponse|window\s*\[\s*["']ytInitialPlayerResponse["']\s*\])\s*=\s*(?=\{)"#)
        var output: [[String: Any]] = []
        var count = 0
        for match in scripts.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            guard let range = Range(match.range(at: 1), in: html) else { continue }
            let script = String(html[range])
            for assignment in marker.matches(in: script, range: NSRange(script.startIndex..., in: script)) {
                count += 1
                guard count <= 8 else { throw YouTubeDiscoveryError.responseTooLarge }
                guard let location = Range(NSRange(location: assignment.range.location + assignment.range.length, length: 0), in: script)?.lowerBound,
                      let json = jsonObject(startingAt: location, in: script),
                      let data = json.data(using: .utf8),
                      let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
                output.append(object)
            }
        }
        return output
    }

    private static func jsonObject(startingAt start: String.Index, in source: String) -> String? {
        var depth = 0
        var quoted = false
        var escaped = false
        var cursor = start
        while cursor < source.endIndex {
            let character = source[cursor]
            if quoted {
                if escaped { escaped = false }
                else if character == "\\" { escaped = true }
                else if character == "\"" { quoted = false }
            } else if character == "\"" { quoted = true }
            else if character == "{" || character == "[" {
                depth += 1
                if depth > 64 { return nil }
            } else if character == "}" || character == "]" {
                depth -= 1
                if depth == 0 { return character == "}" ? String(source[start...cursor]) : nil }
                if depth < 0 { return nil }
            }
            source.formIndex(after: &cursor)
        }
        return nil
    }

    private static func capture(_ pattern: String, in text: String) -> String? {
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }
}

enum YouTubeDiscoveryError: LocalizedError, Equatable {
    case chooseVideo, unavailable, signInRequired, verificationRequired, playerStreamOnly
    case unsupportedPlayback, playerProcessingRequired, pageAccessDenied, fileAccessDenied, mobileFileUnavailable, responseTooLarge, rateLimited

    var errorDescription: String? {
        switch self {
        case .chooseVideo:
            return "Share one YouTube video link, such as a watch, Shorts or youtu.be link. A channel, playlist alone or search page does not select one video."
        case .unavailable:
            return "YouTube did not return a usable public player response for this video."
        case .signInRequired:
            return "YouTube requires sign-in to play this video."
        case .verificationRequired:
            return "YouTube asked for verification before providing this video."
        case .playerStreamOnly:
            return "This video uses YouTube’s player-only streaming. Kimiko needs an MP4 or downloadable video and audio tracks."
        case .unsupportedPlayback:
            return "This YouTube video uses an unsupported playback format."
        case .playerProcessingRequired:
            return "YouTube requires its player to prepare this video’s links."
        case .pageAccessDenied:
            return "YouTube refused the public request for this video page (HTTP 403)."
        case .fileAccessDenied:
            return "YouTube refused a video or audio file request. Kimiko couldn’t download a complete copy with sound."
        case .mobileFileUnavailable:
            return "Kimiko couldn’t verify a complete video with sound from the files YouTube offered."
        case .responseTooLarge:
            return "YouTube returned more player information than this version can inspect. No file was saved."
        case .rateLimited:
            return "YouTube is limiting public requests. Wait before trying this link again."
        }
    }
}

/// One capped anonymous HTTPS response. A consent, account or other redirect
/// is reported rather than followed. The page's JavaScript never executes.
private final class YouTubePageLoader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Data, Error>?
    private var session: URLSession?
    private var expectedVideoID: String?
    private var expectedHost: String?
    private var cancelled = false
    private var data = Data()
    private var receivedResponse = false

    static func fetch(_ url: URL, configuration: URLSessionConfiguration?) async throws -> Data {
        let loader = YouTubePageLoader()
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { loader.start(url, configuration: configuration, continuation: $0) }
        }, onCancel: { loader.cancel() })
    }

    private func start(_ url: URL, configuration supplied: URLSessionConfiguration?,
                       continuation: CheckedContinuation<Data, Error>) {
        lock.lock()
        if cancelled { lock.unlock(); continuation.resume(throwing: CancellationError()); return }
        self.continuation = continuation
        expectedVideoID = YouTubeDiscovery.videoID(for: url)
        expectedHost = url.host
        let configuration = (supplied?.copy() as? URLSessionConfiguration) ?? .ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.httpAdditionalHeaders = nil
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
        self.session = session
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        request.setValue(expectedHost == "m.youtube.com" ? YouTubeDiscovery.mobileUserAgent : "DylanDownloader/0.1.11",
                         forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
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

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let response = response as? HTTPURLResponse, let url = response.url,
              url.host?.lowercased() == expectedHost, expectedVideoID != nil,
              YouTubeDiscovery.videoID(for: url) == expectedVideoID else {
            completionHandler(.cancel); finish(.failure(YouTubeDiscoveryError.unavailable)); return
        }
        if response.statusCode == 429 {
            completionHandler(.cancel); finish(.failure(YouTubeDiscoveryError.rateLimited)); return
        }
        if response.statusCode == 403 {
            completionHandler(.cancel); finish(.failure(YouTubeDiscoveryError.pageAccessDenied)); return
        }
        if response.statusCode == 401 {
            completionHandler(.cancel); finish(.failure(YouTubeDiscoveryError.signInRequired)); return
        }
        guard response.statusCode == 200, ["text/html", "application/xhtml+xml"].contains(DownloadPolicy.mime(response.mimeType)) else {
            completionHandler(.cancel); finish(.failure(YouTubeDiscoveryError.unavailable)); return
        }
        guard response.expectedContentLength <= Int64(YouTubeDiscovery.maximumResponseBytes) else {
            completionHandler(.cancel); finish(.failure(YouTubeDiscoveryError.responseTooLarge)); return
        }
        receivedResponse = true
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive incoming: Data) {
        guard incoming.count <= YouTubeDiscovery.maximumResponseBytes - data.count else {
            finish(.failure(YouTubeDiscoveryError.responseTooLarge)); return
        }
        data.append(incoming)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { finish(.failure(error)); return }
        guard receivedResponse else { finish(.failure(YouTubeDiscoveryError.unavailable)); return }
        finish(.success(data))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
        let host = request.url?.host?.lowercased() ?? ""
        if host == "www.google.com", request.url?.path == "/sorry/index" {
            finish(.failure(YouTubeDiscoveryError.rateLimited))
            return
        }
        let loginHosts: Set<String> = ["accounts.google.com", "consent.google.com", "consent.youtube.com"]
        finish(.failure(loginHosts.contains(host) ? YouTubeDiscoveryError.signInRequired : .unavailable))
    }
}
