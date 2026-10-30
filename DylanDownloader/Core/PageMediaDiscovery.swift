import Foundation
import CoreFoundation

enum PageMediaMode: String, Sendable {
    case xPost, instagramReel, generic
}

/// A player can be visible before X attaches its media source. This describes
/// observed page state; it never authorizes a guessed download URL.
enum XPageVideoState: String, Sendable {
    case none, sourcePending, sourceAvailable
}

struct PageMediaResult: Sendable {
    let pageURL: URL
    let candidates: [MediaCandidate]
    let mode: PageMediaMode
    let explanation: String
    let capped: Bool
    let xVideoState: XPageVideoState?
    let xVideoCount: Int

    init(pageURL: URL, candidates: [MediaCandidate], mode: PageMediaMode,
         explanation: String, capped: Bool, xVideoState: XPageVideoState? = nil,
         xVideoCount: Int = 0) {
        self.pageURL = pageURL
        self.candidates = candidates
        self.mode = mode
        self.explanation = explanation
        self.capped = capped
        self.xVideoState = xVideoState
        self.xVideoCount = xVideoCount
    }
}

enum PageMediaDiscoveryError: LocalizedError, Equatable {
    case invalidPayload, unsupportedPage, missingScript

    var errorDescription: String? {
        switch self {
        case .invalidPayload:
            return "The page did not return usable media information. Open the original page in Safari, let it finish loading, then share it again."
        case .unsupportedPage:
            return "Open the individual post or media page in Safari first. A sign-in page, profile, or app link cannot be downloaded as a video."
        case .missingScript:
            return "The page scanner is missing from this installation. Reinstall the complete Dylan Downloader update."
        }
    }
}

/// A bounded snapshot of media already exposed by the current page. The same
/// parser is used by the app's browser and the user-invoked Safari action.
/// Safari credentials are neither requested nor transported in this payload.
enum PageMediaDiscovery {
    private static let xHosts: Set<String> = ["x.com", "www.x.com", "mobile.x.com", "twitter.com", "www.twitter.com", "mobile.twitter.com"]
    private static let instagramHosts: Set<String> = ["instagram.com", "www.instagram.com", "m.instagram.com"]

    /// The resource is also Safari's NSExtensionJavaScriptPreprocessingFile.
    /// A function scope keeps its one required Safari global local in WKWebView.
    static func script(in bundle: Bundle = .main) throws -> String {
        guard let file = bundle.url(forResource: "SafariMedia", withExtension: "js"),
              let source = try? String(contentsOf: file, encoding: .utf8),
              !source.isEmpty, source.utf8.count <= 100_000 else {
            throw PageMediaDiscoveryError.missingScript
        }
        return "(function () {\n" + source + "\nreturn ExtensionPreprocessingJS.scan();\n})()"
    }

    static func parse(_ payload: [String: Any]) throws -> PageMediaResult {
        guard let version = payload["version"] as? NSNumber,
              CFGetTypeID(version) != CFBooleanGetTypeID(), version.doubleValue == 1,
              let rawPage = payload["pageURL"] as? String, rawPage.utf8.count <= 8_192,
              let pageURL = try? MediaDiscovery.validatedURL(rawPage), pageURL.scheme == "https",
              let modeName = payload["mode"] as? String, let mode = PageMediaMode(rawValue: modeName),
              let rows = payload["items"] as? [[String: Any]], rows.count <= 250,
              let title = payload["title"] as? String, title.utf8.count <= 1_200,
              let capped = boolean(payload["capped"]),
              JSONSerialization.isValidJSONObject(payload),
              let encoded = try? JSONSerialization.data(withJSONObject: payload),
              encoded.count <= DownloadPolicy.maximumHTMLBytes else {
            throw PageMediaDiscoveryError.invalidPayload
        }
        let host = pageURL.host?.lowercased() ?? ""
        let expectedMode: PageMediaMode
        if xHosts.contains(host) {
            guard XPostDiscovery.isPostURL(pageURL) else { throw PageMediaDiscoveryError.unsupportedPage }
            expectedMode = .xPost
        } else if isInstagramSignInURL(pageURL) {
            throw PageMediaDiscoveryError.unsupportedPage
        } else {
            expectedMode = MediaDiscovery.isInstagramReelURL(pageURL) ? .instagramReel : .generic
        }
        guard mode == expectedMode else { throw PageMediaDiscoveryError.invalidPayload }

        let candidates: [MediaCandidate]
        var matchedXPost: Bool?
        var xVideoState: XPageVideoState?
        var xVideoCount = 0
        if mode == .xPost {
            guard rows.count <= 20,
                  let postID = XPostDiscovery.postID(for: pageURL),
                  payload["postID"] as? String == postID,
                  let matchedPost = boolean(payload["matchedPost"]) else {
                throw PageMediaDiscoveryError.invalidPayload
            }
            matchedXPost = matchedPost
            // Older snapshots do not have player diagnostics. If supplied,
            // both fields must be well-formed and belong to the matched post.
            if payload["xVideoState"] != nil || payload["xVideoCount"] != nil {
                guard let rawState = payload["xVideoState"] as? String,
                      let state = XPageVideoState(rawValue: rawState),
                      let count = payload["xVideoCount"] as? NSNumber,
                      CFGetTypeID(count) != CFBooleanGetTypeID(),
                      count.doubleValue == Double(count.intValue),
                      (0...20).contains(count.intValue),
                      (state == .none) == (count.intValue == 0),
                      matchedPost || (state == .none && count.intValue == 0) else {
                    throw PageMediaDiscoveryError.invalidPayload
                }
                xVideoState = state
                xVideoCount = count.intValue
            }
            // A missing/ambiguous article is an honest empty result. Rows from
            // such a snapshot are never allowed to fall back to generic media.
            candidates = matchedPost ? parseXRows(rows, pageURL: pageURL, postID: postID) : []
        } else {
            candidates = parseGenericRows(rows, pageURL: pageURL,
                                          reelOnly: mode == .instagramReel || MediaDiscovery.isSnapchatVideoURL(pageURL))
        }
        var explanation = explanation(for: candidates, mode: mode, pageURL: pageURL,
                                      matchedXPost: matchedXPost, xVideoState: xVideoState)
        if capped, mode != .xPost { explanation += " Showing the first 250 sources." }
        return PageMediaResult(pageURL: pageURL, candidates: candidates, mode: mode,
                               explanation: explanation, capped: capped,
                               xVideoState: xVideoState, xVideoCount: xVideoCount)
    }

    static func isInstagramSignInURL(_ url: URL) -> Bool {
        guard url.absoluteString.utf8.count <= 8_192,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil,
              parts.port == nil || parts.port == 443,
              let host = parts.host?.lowercased(), instagramHosts.contains(host),
              parts.percentEncodedPath == parts.path else { return false }
        return parts.path == "/accounts/login" || parts.path == "/accounts/login/"
    }

    private static func boolean(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    private static func parseGenericRows(_ rows: [[String: Any]], pageURL: URL, reelOnly: Bool) -> [MediaCandidate] {
        var seen: [String: Int] = [:]
        var result: [MediaCandidate] = []
        for row in rows {
            // Preserve source origin before MIME/extension inference: a Reel
            // cover cannot become a movie through a misleading nearby hint.
            if reelOnly, let hint = row["kind"] as? String, ["image", "audio"].contains(hint) { continue }
            guard let rawURL = row["url"] as? String, rawURL.utf8.count <= 8_192,
                  !rawURL.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
                  let parsed = URL(string: rawURL) else { continue }
            let isBlob = parsed.scheme?.lowercased() == "blob"
            let url: URL
            if isBlob {
                url = parsed
            } else {
                guard let safe = try? MediaDiscovery.validatedURL(rawURL), safe.scheme == "https" else { continue }
                url = safe
            }
            let mime = (row["mime"] as? String).map { String($0.prefix(150)) }
            var kind = MediaDiscovery.kind(for: url, mimeType: mime)
            if isBlob { kind = .stream }
            if kind == .file, let hint = row["kind"] as? String,
               let hintedKind = MediaKind(rawValue: hint), hintedKind != .stream {
                kind = hintedKind
            }
            let title = DownloadPolicy.cleanTitle(String((row["title"] as? String ?? "").prefix(300)))
            let source = (row["sourceURL"] as? String).flatMap { try? MediaDiscovery.validatedURL($0) } ?? pageURL
            let quality = kind == .video || kind == .stream || url.pathExtension.lowercased() == "gif"
                ? MediaQuality.from(payload: row["quality"] as? [String: Any] ?? [:], url: url) : nil
            var candidate = MediaCandidate(url: url, title: title, kind: kind, sourcePageURL: source, mimeType: mime, quality: quality)
            if let index = seen[url.absoluteString] {
                let richer = result[index].quality.map { $0.merged(with: quality) } ?? quality
                if result[index].kind == .file && candidate.kind != .file {
                    candidate.quality = richer
                    result[index] = candidate
                } else { result[index].quality = richer }
                continue
            }
            seen[url.absoluteString] = result.count
            result.append(candidate)
        }
        return MediaQuality.orderedCandidates(MediaDiscovery.reelCandidates(in: result, pageURL: pageURL))
    }

    private static func parseXRows(_ rows: [[String: Any]], pageURL: URL, postID: String) -> [MediaCandidate] {
        var seen: Set<String> = []
        var output: [MediaCandidate] = []
        func append(_ url: URL, kind: MediaKind, title: String, mime: String?) {
            guard seen.insert(url.absoluteString).inserted else { return }
            output.append(MediaCandidate(url: url, title: title, kind: kind, sourcePageURL: pageURL, mimeType: mime))
        }
        for row in rows {
            let raw = row["url"] as? String ?? ""
            let parsed = raw.utf8.count <= 8_192 ? (try? MediaDiscovery.validatedURL(raw)) : nil
            let safe = parsed.flatMap { url in
                url.scheme?.lowercased() == "https" && (url.port == nil || url.port == 443) ? url : nil
            }
            let host = safe?.host?.lowercased()
            let videoHost = host == "video.twimg.com" || host == "video-s.twimg.com"
            if row["kind"] as? String == "video" {
                if let url = safe, videoHost, url.pathExtension.lowercased() == "mp4" {
                    let title = XPostDiscovery.isGIFVideoURL(url) ? "X GIF · \(postID)" : "X video · player file"
                    append(url, kind: .video, title: title, mime: "video/mp4")
                    continue
                }
                // Only a video.poster from the uniquely matched post reaches
                // this mapping; generic thumbnails are never guessed as MP4s.
                if let poster = row["poster"] as? String, poster.utf8.count <= 8_192,
                   let posterURL = URL(string: poster), let gifURL = XPostDiscovery.gifURL(fromPoster: posterURL) {
                    append(gifURL, kind: .video, title: "X GIF · \(postID)", mime: "video/mp4")
                    continue
                }
                if let url = safe, videoHost, MediaDiscovery.kind(for: url) == .stream {
                    append(url, kind: .stream, title: "X video · playback stream", mime: nil)
                } else if raw.utf8.count <= 8_192, let url = URL(string: raw), url.scheme?.lowercased() == "blob" {
                    append(url, kind: .stream, title: "X video · in-browser player", mime: nil)
                }
            } else if row["kind"] as? String == "image", let url = safe,
                      host == "pbs.twimg.com", url.path.hasPrefix("/media/"),
                      !XPostDiscovery.isProfileImageURL(url) {
                append(url, kind: .image, title: "X photo · \(postID)", mime: nil)
            }
        }
        return output
    }

    private static func explanation(for candidates: [MediaCandidate], mode: PageMediaMode, pageURL: URL,
                                    matchedXPost: Bool? = nil, xVideoState: XPageVideoState? = nil) -> String {
        switch mode {
        case .xPost:
            if candidates.isEmpty {
                if matchedXPost == false {
                    return "The scanner could not identify this post’s media on the page yet. Let the individual post finish loading, play the video, then share the Safari page again."
                }
                if xVideoState == .sourcePending {
                    return "A video player was found in this post, but X has not exposed its source yet. Close this panel, play the video in Safari for a moment, then share the page again."
                }
                if xVideoState == .sourceAvailable {
                    return "A video player was found in this post, but its current source is not a supported downloadable file. Play it in Safari, then share the page again."
                }
                return "No downloadable source was exposed in this scan. If this post shows a video, play it in Safari, then share the page again."
            }
            if !candidates.contains(where: { $0.kind != .stream }) {
                return "This post has a video player or playback stream. Save with Dylan in Safari can assemble supported HLS streams; an in-browser-only player may still need to expose a downloadable source."
            }
            if candidates.contains(where: { $0.kind == .video && !XPostDiscovery.isGIFVideoURL($0.url) }) {
                return "Found this post’s player file. This is the exposed source; a higher-quality version may exist."
            }
            return "Found media in this post’s player. Profile pictures and other posts were ignored."
        case .instagramReel:
            if candidates.isEmpty { return "The app found no downloadable Reel video on this page." }
            if candidates.contains(where: { $0.kind == .video }) {
                return "Video sources found on this page. Other videos may appear; choose the Reel’s video before downloading."
            }
            return "Only unsupported playback streams were exposed. This version cannot save them as a Reel video."
        case .generic:
            let pageName = pageURL.host ?? "this page"
            let count = candidates.count
            return count == 0
                ? "Nothing downloadable was exposed by \(pageName) in this scan."
                : "\(count) source\(count == 1 ? "" : "s") found on \(pageName). Choose the file you want."
        }
    }
}
