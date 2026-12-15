import Foundation
import CoreFoundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A failed lookup can retain the artwork actually observed in a redirect.
/// This is recovery context, not permission to infer a URL from wrapper text.
struct ArtworkLookupFailure: LocalizedError {
    let pageURL: URL
    let underlying: Error

    var errorDescription: String? { underlying.localizedDescription }

    static func wrapping(_ error: Error, for pageURL: URL?) -> Error {
        if error is ArtworkLookupFailure || error is CancellationError { return error }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return error }
        guard let pageURL, let checked = artworkURL(pageURL) else { return error }
        return ArtworkLookupFailure(pageURL: checked, underlying: error)
    }

    /// Feed only the initial request URL, observed redirect URLs and the final
    /// response URL. Once an artwork is observed, another page cannot replace it.
    struct Context {
        private(set) var pageURL: URL?

        mutating func observe(_ url: URL) throws {
            let next = ArtworkLookupFailure.artworkURL(url)
            if let current = pageURL {
                guard let next, ArtworkLookupFailure.isSameArtwork(current, next) else {
                    let host = url.host?.lowercased() ?? ""
                    let signIn = host == "accounts.pixiv.net" ||
                        (["pixiv.net", "www.pixiv.net"].contains(host) && url.path == "/login.php")
                    let error: Error
                    if signIn {
                        error = DownloaderError.authenticationRequired
                    } else if PixivPostDiscovery.postID(for: current) != nil {
                        error = PixivPostDiscovery.LookupError.unavailable
                    } else {
                        error = DownloaderError.noMedia
                    }
                    throw ArtworkLookupFailure(pageURL: current, underlying: error)
                }
                pageURL = next
            } else {
                pageURL = next
            }
        }
    }

    private static func artworkURL(_ url: URL) -> URL? {
        guard PixivPostDiscovery.postID(for: url) != nil || JoyReactorPostDiscovery.postID(for: url) != nil
                || Rule34PostDiscovery.postID(for: url) != nil else { return nil }
        return try? MediaDiscovery.validatedURL(url.absoluteString)
    }

    private static func isSameArtwork(_ first: URL, _ second: URL) -> Bool {
        if let id = PixivPostDiscovery.postID(for: first) { return PixivPostDiscovery.postID(for: second) == id }
        return JoyReactorPostDiscovery.isSamePost(first, second) || Rule34PostDiscovery.isSamePost(first, second)
    }
}

/// Frame names and durations come from Pixiv's ugoira metadata. A ZIP alone
/// does not carry the playback order or timing needed to reproduce an animation.
struct PixivFrame: Hashable, Codable, Sendable {
    let file: String
    let delay: Int

    init(file: String, delay: Int) {
        self.file = file
        self.delay = delay
    }
}

struct PixivAnimation: Hashable, Codable, Sendable {
    let zipURL: URL
    let mimeType: String?
    let frames: [PixivFrame]

    init(zipURL: URL, mimeType: String? = nil, frames: [PixivFrame]) {
        self.zipURL = zipURL
        self.mimeType = mimeType
        self.frames = frames
    }
}

/// Exact-artwork parsing only. The caller owns bounded HTTP reads, redirects,
/// cookies and cancellation; these helpers never make a network request.
enum PixivPostDiscovery {
    static let maximumResponseBytes = 2 * 1_024 * 1_024
    static let maximumFrames = 1_000

    enum LookupError: LocalizedError, Equatable {
        case unavailable
        case mismatchedArtwork
        case incompletePages
        case invalidAnimation
        case responseTooLarge

        var errorDescription: String? {
            switch self {
            case .unavailable:
                return "Pixiv did not expose the original media for this artwork. Open it in the browser and sign in if required; the account must already have access."
            case .mismatchedArtwork:
                return "Pixiv returned metadata for a different artwork. Open the requested artwork again and retry."
            case .incompletePages:
                return "Pixiv did not provide all original pages for this artwork. No preview or partial page set was selected."
            case .invalidAnimation:
                return "Pixiv did not provide a usable animation archive and frame timings. A still preview cannot be saved as this animation."
            case .responseTooLarge:
                return "This Pixiv artwork has more metadata, pages or frames than this version can safely process."
            }
        }
    }

    static func postID(for url: URL) -> String? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil,
              parts.port == nil || parts.port == 443,
              ["pixiv.net", "www.pixiv.net"].contains(parts.host?.lowercased() ?? ""),
              parts.percentEncodedPath == parts.path else { return nil }
        return capture(#"^/(?:en/)?artworks/([1-9][0-9]{0,19})/?$"#, parts.path)
    }

    static func metadataRequest(for pageURL: URL) throws -> URLRequest {
        try request(for: pageURL, suffix: "")
    }

    /// At most one additional request is needed after the artwork metadata.
    /// A still image never causes a probe for guessed filenames or extensions.
    static func supplementalRequest(for pageURL: URL, metadata: Data) throws -> URLRequest? {
        let body = try metadataBody(metadata, for: pageURL)
        let type = try artworkType(body)
        if type == 2 { return try request(for: pageURL, suffix: "/ugoira_meta") }
        let count = try pageCount(body)
        return count > 1 ? try request(for: pageURL, suffix: "/pages") : nil
    }

    /// The bounded loader can call this before accepting an HTTP response.
    /// Redirects to sign-in pages and changes to the requested endpoint fail.
    static func validateResponse(_ response: HTTPURLResponse, for request: URLRequest) throws {
        if response.statusCode == 401 || response.statusCode == 403 { throw DownloaderError.authenticationRequired }
        guard (200...299).contains(response.statusCode) else { throw DownloaderError.httpStatus(response.statusCode) }
        if let received = response.url,
           received.host?.lowercased() == "accounts.pixiv.net" ||
            (["pixiv.net", "www.pixiv.net"].contains(received.host?.lowercased() ?? "") && received.path == "/login.php") {
            throw DownloaderError.authenticationRequired
        }
        guard let expected = request.url, let received = response.url,
              let parts = URLComponents(url: received, resolvingAgainstBaseURL: false),
              parts.scheme == "https", parts.user == nil, parts.password == nil,
              parts.port == nil || parts.port == 443,
              parts.host?.lowercased() == "www.pixiv.net",
              parts.percentEncodedPath == expected.path, parts.query == nil,
              DownloadPolicy.mime(response.mimeType) == "application/json" else { throw LookupError.unavailable }
    }

    static func candidates(metadata: Data, pages: Data? = nil, ugoira: Data? = nil,
                           for pageURL: URL) throws -> [MediaCandidate] {
        guard let id = postID(for: pageURL) else { throw DownloaderError.invalidURL }
        let body = try metadataBody(metadata, for: pageURL)
        let type = try artworkType(body)
        let sourcePage = try MediaDiscovery.validatedURL(pageURL.absoluteString)
        let title = DownloadPolicy.cleanTitle(body["title"] as? String ?? body["illustTitle"] as? String ?? "",
                                             fallback: "Pixiv artwork " + id)
        if type == 2 {
            guard let ugoira else { throw LookupError.invalidAnimation }
            let animation = try animation(in: ugoira, for: pageURL)
            let urls = body["urls"] as? [String: Any] ?? [:]
            let preview = ["original", "regular"].compactMap { urls[$0] as? String }
                .compactMap { trustedPreviewURL($0, artworkID: id) }.first
            var candidate = MediaCandidate(url: animation.zipURL, title: title + " · Animation",
                kind: .image, sourcePageURL: sourcePage, mimeType: "application/zip", quality: nil,
                animated: true, previewURL: preview)
            candidate.pixivAnimation = animation
            return [candidate]
        }

        let count = try pageCount(body)
        let records: [[String: Any]]
        if count == 1 {
            records = [body]
        } else {
            guard let pages, let values = try envelopeBody(pages) as? [[String: Any]],
                  values.count == count else { throw LookupError.incompletePages }
            records = values
        }
        var output: [MediaCandidate] = []
        var seen = Set<String>()
        for (index, record) in records.enumerated() {
            guard let urls = record["urls"] as? [String: Any], let raw = urls["original"] as? String,
                  let url = trustedOriginalURL(raw, artworkID: id, page: index),
                  seen.insert(url.absoluteString).inserted else { throw LookupError.incompletePages }
            let width = integer(record["width"], range: 1...32_768)
            let height = integer(record["height"], range: 1...32_768)
            let quality = width != nil && height != nil
                ? MediaQuality(width: width, height: height, frameRate: nil, bitrate: nil, origin: .reported) : nil
            output.append(MediaCandidate(url: url, title: title + (count > 1 ? " · \(index + 1)" : ""),
                kind: .image, sourcePageURL: sourcePage, mimeType: imageMIME(url.pathExtension),
                quality: quality, animated: url.pathExtension.lowercased() == "gif" ? true : nil,
                previewURL: url))
        }
        return output
    }

    /// Browser scripts pass only the three official response envelopes and the
    /// selected artwork ID. Generic page images and recommendations are ignored.
    static func snapshotCandidates(in snapshot: [String: Any], for pageURL: URL) throws -> [MediaCandidate] {
        guard let id = postID(for: pageURL), snapshot["artworkID"] as? String == id else {
            throw LookupError.mismatchedArtwork
        }
        guard let metadata = snapshot["metadata"] as? [String: Any] else { throw LookupError.unavailable }
        let metadataData = try boundedJSON(metadata)
        let pages = try (snapshot["pages"] as? [String: Any]).map(boundedJSON)
        let ugoira = try (snapshot["ugoira"] as? [String: Any]).map(boundedJSON)
        return try candidates(metadata: metadataData, pages: pages, ugoira: ugoira, for: pageURL)
    }

    static func animation(in data: Data, for pageURL: URL) throws -> PixivAnimation {
        guard let id = postID(for: pageURL) else { throw DownloaderError.invalidURL }
        guard let body = try envelopeBody(data) as? [String: Any],
              let raw = body["originalSrc"] as? String,
              let zipURL = trustedMediaURL(raw), zipURL.path.contains("/img-zip-ugoira/"),
              capture("^(" + id + #"_ugoira(?:[0-9]+x[0-9]+)?\.zip)$"#, zipURL.lastPathComponent) != nil,
              let values = body["frames"] as? [[String: Any]], values.count >= 2 else { throw LookupError.invalidAnimation }
        guard values.count <= maximumFrames else { throw LookupError.responseTooLarge }
        var names = Set<String>()
        var frames: [PixivFrame] = []
        for value in values {
            guard let file = value["file"] as? String, file.utf8.count <= 128,
                  !file.contains(".."),
                  capture(#"^([A-Za-z0-9][A-Za-z0-9._-]*\.(?:jpg|jpeg|png))$"#, file) != nil,
                  names.insert(file).inserted,
                  let delay = integer(value["delay"], range: 1...655_350) else { throw LookupError.invalidAnimation }
            frames.append(PixivFrame(file: file, delay: delay))
        }
        let mime = DownloadPolicy.mime(body["mime_type"] as? String)
        guard mime.isEmpty || ["image/jpeg", "image/png"].contains(mime) else {
            throw LookupError.invalidAnimation
        }
        return PixivAnimation(zipURL: zipURL, mimeType: mime.isEmpty ? nil : mime, frames: frames)
    }

    static func trustedMediaURL(_ raw: String) -> URL? {
        guard raw.utf8.count <= 8_192, let url = try? MediaDiscovery.validatedURL(raw),
              url.absoluteString == raw, url.scheme == "https", url.port == nil || url.port == 443,
              let host = url.host?.lowercased(), host.hasSuffix(".pximg.net"),
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.percentEncodedPath == parts.path,
              !parts.path.split(separator: "/").contains("..") else { return nil }
        return url
    }

    /// Recheck ownership at the share boundary, including candidates restored
    /// from history. A trusted CDN hostname alone cannot identify an artwork.
    static func isMediaURL(_ url: URL, for pageURL: URL) -> Bool {
        guard let id = postID(for: pageURL), trustedMediaURL(url.absoluteString) != nil else { return false }
        if url.path.contains("/img-zip-ugoira/") {
            return capture("^(" + id + #"_ugoira(?:[0-9]+x[0-9]+)?\.zip)$"#, url.lastPathComponent) != nil
        }
        guard let rawPage = capture("^" + id + #"_p([0-9]{1,3})$"#, url.deletingPathExtension().lastPathComponent),
              let page = Int(rawPage), page < DownloadPolicy.maximumCandidates else { return false }
        return trustedOriginalURL(url.absoluteString, artworkID: id, page: page) != nil
    }

    private static func request(for pageURL: URL, suffix: String) throws -> URLRequest {
        guard let id = postID(for: pageURL),
              let endpoint = URL(string: "https://www.pixiv.net/ajax/illust/" + id + suffix) else {
            throw DownloaderError.invalidURL
        }
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("https://www.pixiv.net/artworks/" + id, forHTTPHeaderField: "Referer")
        return request
    }

    private static func metadataBody(_ data: Data, for pageURL: URL) throws -> [String: Any] {
        guard let id = postID(for: pageURL) else { throw DownloaderError.invalidURL }
        guard let body = try envelopeBody(data) as? [String: Any] else { throw LookupError.unavailable }
        let ids = [body["id"], body["illustId"]].compactMap { $0 as? String }
        guard !ids.isEmpty, ids.allSatisfy({ $0 == id }) else { throw LookupError.mismatchedArtwork }
        return body
    }

    private static func envelopeBody(_ data: Data) throws -> Any {
        guard data.count <= maximumResponseBytes else { throw LookupError.responseTooLarge }
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let error = root["error"] as? NSNumber, CFGetTypeID(error) == CFBooleanGetTypeID() else {
            throw LookupError.unavailable
        }
        if error.boolValue {
            let message = String((root["message"] as? String ?? "").prefix(500)).lowercased()
            if ["login", "log in", "sign in", "authentication", "permission", "access denied", "not authorized", "ログイン", "権限"]
                .contains(where: { message.contains($0) }) { throw DownloaderError.authenticationRequired }
            throw LookupError.unavailable
        }
        guard let body = root["body"], !(body is NSNull) else { throw LookupError.unavailable }
        return body
    }

    private static func artworkType(_ body: [String: Any]) throws -> Int {
        guard let type = integer(body["illustType"], range: 0...2) else { throw LookupError.unavailable }
        return type
    }

    private static func pageCount(_ body: [String: Any]) throws -> Int {
        guard let count = integer(body["pageCount"], range: 1...DownloadPolicy.maximumCandidates) else {
            if let count = body["pageCount"] as? NSNumber, count.doubleValue > Double(DownloadPolicy.maximumCandidates) {
                throw LookupError.responseTooLarge
            }
            throw LookupError.incompletePages
        }
        return count
    }

    private static func trustedOriginalURL(_ raw: String, artworkID: String, page: Int) -> URL? {
        guard let url = trustedMediaURL(raw), url.path.contains("/img-original/"),
              imageMIME(url.pathExtension) != nil,
              url.deletingPathExtension().lastPathComponent == artworkID + "_p" + String(page) else { return nil }
        return url
    }

    private static func trustedPreviewURL(_ raw: String, artworkID: String) -> URL? {
        guard let url = trustedMediaURL(raw), imageMIME(url.pathExtension) != nil,
              capture("^(" + artworkID + #"_(?:p0|ugoira0)(?:_master[0-9]+)?)$"#,
                      url.deletingPathExtension().lastPathComponent) != nil else { return nil }
        return url
    }

    private static func boundedJSON(_ value: [String: Any]) throws -> Data {
        guard JSONSerialization.isValidJSONObject(value) else { throw LookupError.unavailable }
        let data = try JSONSerialization.data(withJSONObject: value)
        guard data.count <= maximumResponseBytes else { throw LookupError.responseTooLarge }
        return data
    }

    private static func integer(_ value: Any?, range: ClosedRange<Int>) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite, range.contains(number.intValue),
              number.doubleValue == Double(number.intValue) else { return nil }
        return number.intValue
    }

    private static func imageMIME(_ suffix: String) -> String? {
        ["jpg": "image/jpeg", "jpeg": "image/jpeg", "png": "image/png", "gif": "image/gif", "webp": "image/webp"][suffix.lowercased()]
    }

    private static func capture(_ pattern: String, _ text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }
}
