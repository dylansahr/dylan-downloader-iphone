import Foundation
import CoreFoundation

enum PageMediaMode: String, Sendable {
    case xPost, instagramReel, instagramStory, generic
}

/// A player can be visible before X attaches its media source. This describes
/// observed page state; it never authorizes a guessed download URL.
enum XPageVideoState: String, Sendable {
    case none, sourcePending, sourceAvailable
}

/// Count-only browser evidence. No resource names, media IDs or page text.
struct XDiscoveryEvidence: Sendable, Equatable {
    let resourceAPI: String
    let resourceEntries: Int
    let resourceMasters: Int
    let videoPosters: Int
    let containerPosters: Int
    let missingPosters: Int
    let ambiguousPosters: Int
    let captureState: String
    let captureMasters: Int

    init(resourceAPI: String, resourceEntries: Int, resourceMasters: Int, videoPosters: Int,
         containerPosters: Int, missingPosters: Int, ambiguousPosters: Int,
         captureState: String = "unread", captureMasters: Int = 0) {
        self.resourceAPI = resourceAPI; self.resourceEntries = resourceEntries; self.resourceMasters = resourceMasters
        self.videoPosters = videoPosters; self.containerPosters = containerPosters
        self.missingPosters = missingPosters; self.ambiguousPosters = ambiguousPosters
        self.captureState = captureState; self.captureMasters = captureMasters
    }

    static func parse(_ raw: [String: Any]) throws -> XDiscoveryEvidence {
        let keys: Set<String> = ["resourceAPI", "resourceEntries", "resourceMasters", "videoPosters", "containerPosters", "missingPosters", "ambiguousPosters"]
        let fields = Set(raw.keys)
        let hasCapture = fields == keys.union(["captureState", "captureMasters"])
        guard fields == keys || hasCapture, let api = raw["resourceAPI"] as? String,
              ["unread", "available", "unavailable", "failed"].contains(api) else { throw PageMediaDiscoveryError.invalidPayload }
        func count(_ key: String, maximum: Int) throws -> Int {
            guard let value = raw[key] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
                  value.doubleValue == Double(value.intValue), (0...maximum).contains(value.intValue) else {
                throw PageMediaDiscoveryError.invalidPayload
            }
            return value.intValue
        }
        let state = hasCapture ? raw["captureState"] as? String : "unread"
        guard let state, ["unread", "notInstalled", "observing", "unavailable", "invalid", "otherPost", "expired", "captured"].contains(state) else {
            throw PageMediaDiscoveryError.invalidPayload
        }
        let captured = hasCapture ? try count("captureMasters", maximum: 20) : 0
        guard (state == "captured") == (captured > 0) else { throw PageMediaDiscoveryError.invalidPayload }
        let result = try XDiscoveryEvidence(resourceAPI: api,
            resourceEntries: count("resourceEntries", maximum: 500), resourceMasters: count("resourceMasters", maximum: 500),
            videoPosters: count("videoPosters", maximum: 20), containerPosters: count("containerPosters", maximum: 20),
            missingPosters: count("missingPosters", maximum: 20), ambiguousPosters: count("ambiguousPosters", maximum: 20),
            captureState: state, captureMasters: captured)
        guard (["unread", "unavailable"].contains(result.resourceAPI) ? result.resourceEntries == 0 : true),
              result.resourceMasters <= result.resourceEntries,
              result.videoPosters + result.containerPosters + result.missingPosters + result.ambiguousPosters <= 20 else {
            throw PageMediaDiscoveryError.invalidPayload
        }
        return result
    }
}

struct PageMediaResult: Sendable {
    let pageURL: URL
    let candidates: [MediaCandidate]
    let mode: PageMediaMode
    let explanation: String
    let capped: Bool
    let xVideoState: XPageVideoState?
    let xVideoCount: Int
    let xDiscovery: XDiscoveryEvidence?

    init(pageURL: URL, candidates: [MediaCandidate], mode: PageMediaMode,
         explanation: String, capped: Bool, xVideoState: XPageVideoState? = nil,
         xVideoCount: Int = 0, xDiscovery: XDiscoveryEvidence? = nil) {
        self.pageURL = pageURL
        self.candidates = candidates
        self.mode = mode
        self.explanation = explanation
        self.capped = capped
        self.xVideoState = xVideoState
        self.xVideoCount = xVideoCount
        self.xDiscovery = xDiscovery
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
            return "The page scanner is missing from this installation. Reinstall the complete Kimiko’s Downloader update."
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
        } else if InstagramPostDiscovery.story(for: pageURL) != nil {
            expectedMode = .instagramStory
        } else {
            expectedMode = MediaDiscovery.isInstagramReelURL(pageURL) ? .instagramReel : .generic
        }
        guard mode == expectedMode else { throw PageMediaDiscoveryError.invalidPayload }

        let candidates: [MediaCandidate]
        var matchedXPost: Bool?
        var xVideoState: XPageVideoState?
        var xVideoCount = 0
        var xDiscovery: XDiscoveryEvidence?
        if mode == .xPost {
            guard rows.count <= 20,
                  let postID = XPostDiscovery.postID(for: pageURL),
                  payload["postID"] as? String == postID,
                  let matchedPost = boolean(payload["matchedPost"]) else {
                throw PageMediaDiscoveryError.invalidPayload
            }
            matchedXPost = matchedPost
            if let raw = payload["xDiscovery"] {
                guard let dictionary = raw as? [String: Any] else { throw PageMediaDiscoveryError.invalidPayload }
                let evidence = try XDiscoveryEvidence.parse(dictionary)
                guard matchedPost || (evidence.resourceAPI == "unread" && evidence.resourceEntries == 0 &&
                    evidence.captureState == "unread" && evidence.captureMasters == 0 &&
                    evidence.videoPosters + evidence.containerPosters + evidence.missingPosters + evidence.ambiguousPosters == 0) else {
                    throw PageMediaDiscoveryError.invalidPayload
                }
                xDiscovery = evidence
            }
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
            if let evidence = xDiscovery {
                let posters = evidence.videoPosters + evidence.containerPosters + evidence.missingPosters + evidence.ambiguousPosters
                guard posters <= xVideoCount, xVideoCount > 0 || (evidence.resourceAPI == "unread" && evidence.captureState == "unread") else {
                    throw PageMediaDiscoveryError.invalidPayload
                }
            }
            // A missing/ambiguous article is an honest empty result. Rows from
            // such a snapshot are never allowed to fall back to generic media.
            let details = (payload["xPostDetails"] as? [String: Any]).flatMap { XPostDetails.parse($0, for: postID) }
            candidates = matchedPost ? parseXRows(rows, pageURL: pageURL, postID: postID, details: details) : []
        } else if PixivPostDiscovery.postID(for: pageURL) != nil {
            if let snapshot = payload["pixiv"] as? [String: Any] {
                candidates = try PixivPostDiscovery.snapshotCandidates(in: snapshot, for: pageURL)
            } else { candidates = [] }
        } else if JoyReactorPostDiscovery.postID(for: pageURL) != nil {
            if let snapshot = payload["joyReactor"] as? [String: Any] {
                candidates = JoyReactorPostDiscovery.snapshotCandidates(in: snapshot, for: pageURL)
            } else { candidates = [] }
        } else if let postID = Rule34PostDiscovery.postID(for: pageURL) {
            guard payload["postID"] as? String == postID else { throw PageMediaDiscoveryError.invalidPayload }
            candidates = Rule34PostDiscovery.candidates(from: rows, for: pageURL)
        } else if mode == .instagramStory {
            guard rows.isEmpty, let story = InstagramPostDiscovery.story(for: pageURL),
                  payload["storyID"] as? String == story.id,
                  let nodes = payload["instagramMedia"] as? [[String: Any]], nodes.count <= 40 else {
                throw PageMediaDiscoveryError.invalidPayload
            }
            let source = InstagramPostDiscovery.lookupURL(for: pageURL)
            let exact = InstagramPostDiscovery.candidates(in: nodes, for: source)
            if exact.isEmpty, let player = payload["instagramStoryPlayer"] as? [String: Any] {
                candidates = InstagramPostDiscovery.candidates(in: [player], for: source).filter { $0.kind == .video }
            } else {
                candidates = exact
            }
        } else if InstagramPostDiscovery.postID(for: pageURL) != nil {
            let nodes = payload["instagramMedia"] as? [[String: Any]] ?? []
            guard nodes.count <= 40 else { throw PageMediaDiscoveryError.invalidPayload }
            candidates = InstagramPostDiscovery.candidates(in: nodes, for: pageURL)
        } else if MediaDiscovery.isInstagramReelURL(pageURL) {
            let nodes = payload["instagramMedia"] as? [[String: Any]] ?? []
            guard nodes.count <= 40 else { throw PageMediaDiscoveryError.invalidPayload }
            let scoped = InstagramPostDiscovery.candidates(in: nodes, for: pageURL).filter { $0.kind == .video }
            candidates = scoped.isEmpty ? parseGenericRows(rows, pageURL: pageURL, reelOnly: true) : scoped
        } else {
            candidates = parseGenericRows(rows, pageURL: pageURL,
                                          reelOnly: mode == .instagramReel || MediaDiscovery.isSnapchatVideoURL(pageURL) || MediaDiscovery.isFacebookVideoURL(pageURL))
        }
        var explanation = explanation(for: candidates, mode: mode, pageURL: pageURL,
                                      matchedXPost: matchedXPost, xVideoState: xVideoState)
        if mode == .xPost, xVideoCount > 0, !candidates.contains(where: { $0.isDownloadable }),
           let evidence = xDiscovery, evidence.captureState != "unread" {
            if evidence.captureState == "notInstalled" {
                explanation = "The video is visible, but Safari did not share its stream address. Enable Kimiko Video Helper in Settings → Apps → Safari → Extensions, allow it on X, then open this post in the Safari app itself, reload it, play its video and share again. The helper requires iOS 18 or newer."
            } else {
                explanation = "The video is visible, but no matching supported stream was captured. In the Safari app itself, reload the individual post with Kimiko Video Helper enabled, play it and share again. If it still fails, copy diagnostics."
            }
        }
        if InstagramPostDiscovery.postID(for: pageURL) != nil {
            explanation = candidates.isEmpty
                ? "Instagram did not expose this post’s full-frame media. Its square sharing preview was ignored. Open the post in Safari and share it again after it loads."
                : "Found this Instagram post’s full-frame media. Cropped sharing previews were ignored."
        }
        if PixivPostDiscovery.postID(for: pageURL) != nil {
            explanation = candidates.isEmpty
                ? "Pixiv artwork needs its original-media metadata. Open this page in Kimiko and tap Find media. Sign in there if Pixiv requires it; a shared link does not include your Google or Chrome login."
                : candidates.contains(where: { $0.pixivAnimation != nil })
                    ? "Found the Pixiv animation’s frames and timing. Choose GIF to create an animated GIF and save it to Photos."
                    : "Found this Pixiv artwork’s original images. Choose what to save."
        } else if JoyReactorPostDiscovery.postID(for: pageURL) != nil {
            explanation = candidates.isEmpty
                ? "This JoyReactor post has not exposed a supported image or video yet. Let the post finish loading and tap Find media again."
                : "Found media in this JoyReactor post. Comments and recommendations were excluded."
        } else if Rule34PostDiscovery.postID(for: pageURL) != nil {
            explanation = candidates.isEmpty
                ? "Kimiko couldn’t find the file for this post. Open the page in Kimiko or share the Original image link."
                : "Found the media attached to this post. Choose what to save."
        }
        if capped, mode != .xPost { explanation += " The source limit was reached." }
        return PageMediaResult(pageURL: pageURL, candidates: candidates, mode: mode,
                               explanation: explanation, capped: capped,
                               xVideoState: xVideoState, xVideoCount: xVideoCount, xDiscovery: xDiscovery)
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
            if kind == .video, !MediaDiscovery.isPlausibleVideoReference(url, mimeType: mime) { continue }
            let title = DownloadPolicy.cleanTitle(String((row["title"] as? String ?? "").prefix(300)))
            let source = (row["sourceURL"] as? String).flatMap { try? MediaDiscovery.validatedURL($0) } ?? pageURL
            if kind == .image, MediaDiscovery.isPageLoadingGIF(url, mimeType: mime) { continue }
            let quality = kind == .video || kind == .stream || url.pathExtension.lowercased() == "gif"
                ? MediaQuality.from(payload: row["quality"] as? [String: Any] ?? [:], url: url) : nil
            let candidate = MediaCandidate(url: url, title: title, kind: kind, sourcePageURL: source, mimeType: mime, quality: quality,
                                           previewURL: MediaCandidate.checkedPreview(row["poster"] as? String))
            if let index = seen[url.absoluteString] {
                let richer = result[index].quality.map { $0.merged(with: quality) } ?? quality
                let preview = result[index].previewURL ?? candidate.previewURL
                if result[index].kind == .file && candidate.kind != .file {
                    result[index] = candidate
                }
                result[index].quality = richer
                result[index].previewURL = preview
                continue
            }
            seen[url.absoluteString] = result.count
            result.append(candidate)
        }
        let ordered = MediaQuality.orderedCandidates(MediaDiscovery.reelCandidates(in: result, pageURL: pageURL))
        var groups: [String: String] = [:]
        for row in rows {
            if let raw = row["url"] as? String, let group = row["assetGroup"] as? String,
               !group.isEmpty, group.utf8.count <= 100 { groups[raw] = group }
        }
        var chosenGroups: Set<String> = []
        return ordered.filter { candidate in
            guard let group = groups[candidate.url.absoluteString] else { return true }
            // Keep the master alongside the current MP4 until its actual
            // renditions can be checked. The direct file remains a fallback.
            if HLSDownloadPolicy.source(for: candidate) == .xVideos { return true }
            // Unsupported blob/DASH rows must not hide a usable file for the same player.
            if !candidate.isDownloadable, ordered.contains(where: { groups[$0.url.absoluteString] == group && $0.isDownloadable }) { return false }
            return chosenGroups.insert(group).inserted
        }
    }

    private static func parseXRows(_ rows: [[String: Any]], pageURL: URL, postID: String,
                                   details: XPostDetails?) -> [MediaCandidate] {
        var seen: Set<String> = []
        var output: [MediaCandidate] = []
        var currentPreview: URL?
        func append(_ url: URL, kind: MediaKind, title: String, mime: String?) {
            guard seen.insert(url.absoluteString).inserted else { return }
            output.append(MediaCandidate(url: url, title: title, kind: kind, sourcePageURL: pageURL,
                                         mimeType: mime, previewURL: currentPreview, xPostDetails: details))
        }
        for row in rows {
            currentPreview = MediaCandidate.checkedPreview(row["poster"] as? String)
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
        for index in output.indices {
            if let row = rows.first(where: { ($0["url"] as? String) == output[index].url.absoluteString }) {
                output[index].previewURL = MediaCandidate.checkedPreview(row["poster"] as? String)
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
                return "This post has a video player or playback stream. Save with Kimiko in Safari can assemble supported HLS streams; an in-browser-only player may still need to expose a downloadable source."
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
        case .instagramStory:
            return candidates.isEmpty
                ? InstagramPostDiscovery.LookupError.storyUnavailable.localizedDescription
                : "Found the media from this Instagram Story. Choose what to save."
        case .generic:
            let pageName = pageURL.host ?? "this page"
            let count = candidates.count
            return count == 0
                ? "Nothing downloadable was exposed by \(pageName) in this scan."
                : "\(count) source\(count == 1 ? "" : "s") found on \(pageName). Choose the file you want."
        }
    }
}
