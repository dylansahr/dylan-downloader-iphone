import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum MediaKind: String, Codable, CaseIterable, Sendable {
    case video, audio, image, file, stream
}

enum MediaSaveFormat: Sendable, Equatable {
    case automatic, original, gif, videoAndGIF
    case postDetails, postDetailsGIF, postDetailsVideoAndGIF
    case instagramMusic

    var includesPostDetails: Bool {
        self == .postDetails || self == .postDetailsGIF || self == .postDetailsVideoAndGIF
    }

    var includesGIF: Bool {
        self == .gif || self == .videoAndGIF || self == .postDetailsGIF || self == .postDetailsVideoAndGIF
    }

    var savesVideoWithGIF: Bool { self == .videoAndGIF || self == .postDetailsVideoAndGIF }

    func supports(_ candidate: MediaCandidate) -> Bool {
        switch self {
        case .automatic, .original: return true
        case .gif: return candidate.canSaveAsGIF
        case .videoAndGIF: return candidate.canConvertToGIF
        case .postDetails: return candidate.canSaveWithXPostDetails && (candidate.canConvertToGIF || !candidate.savesAsGIFByDefault)
        case .postDetailsGIF, .postDetailsVideoAndGIF:
            return candidate.canSaveWithXPostDetails && candidate.canConvertToGIF
        case .instagramMusic: return candidate.canSaveWithInstagramMusic
        }
    }

    func supportsBackgroundDownload(_ candidate: MediaCandidate) -> Bool {
        self != .automatic && self != .instagramMusic && supports(candidate)
    }
}

struct MediaCandidate: Identifiable, Hashable, Codable, Sendable {
    var id: String { isInstagramMusicVideo ? "instagram-music:" + url.absoluteString : url.absoluteString }
    let url: URL
    var title: String
    var kind: MediaKind
    var sourcePageURL: URL?
    var mimeType: String?
    var quality: MediaQuality?
    var animated: Bool? = nil
    var previewURL: URL? = nil
    var isCover: Bool? = nil
    var byteCount: Int64? = nil
    // Optional preserves existing saved download records. The archive is
    // rendered into an actual GIF before any Photos save is offered.
    var pixivAnimation: PixivAnimation? = nil
    var youTubeTracks: YouTubeTrackPair? = nil
    // The master is the candidate URL. Keep the exact advertised rendition
    // separately so audio groups can be rechecked when downloading.
    var hlsVariantURL: URL? = nil
    var xPostDetails: XPostDetails? = nil
    var instagramPostMusic: InstagramPostMusic? = nil

    var canSaveWithXPostDetails: Bool {
        guard let xPostDetails, let sourcePageURL,
              XPostDiscovery.postID(for: sourcePageURL) == xPostDetails.postID else { return false }
        return kind == .image || kind == .video || canAssembleVideo
    }

    var formatLabel: String {
        if pixivAnimation != nil { return "UGOIRA → GIF" }
        let mimeLabels = ["video/mp4": "MP4", "video/quicktime": "MOV", "video/webm": "WEBM",
                          "image/gif": "GIF", "image/jpeg": "JPEG", "image/png": "PNG", "image/webp": "WEBP",
                          "image/avif": "AVIF", "image/heic": "HEIC", "audio/mpeg": "MP3", "audio/mp4": "M4A"]
        if let label = mimeLabels[DownloadPolicy.mime(mimeType)] { return label }
        let suffix = url.pathExtension.lowercased()
        let known = Set(["mp4", "m4v", "mov", "webm", "mkv", "avi", "gif", "jpeg", "jpg", "png", "webp", "avif", "heic", "svg", "mp3", "m4a", "aac", "wav", "ogg", "flac", "opus", "pdf", "zip"])
        return known.contains(suffix) ? suffix.uppercased() : kind.rawValue.capitalized
    }
}

enum DownloadStatus: String, Codable, Sendable {
    case queued, downloading, completed, failed, cancelled
}

struct DownloadItem: Identifiable, Codable, Sendable {
    let id: UUID
    var candidate: MediaCandidate
    var status: DownloadStatus
    var receivedBytes: Int64
    var expectedBytes: Int64
    var filename: String?
    var error: String?
    var createdAt: Date
    var downloadedAt: Date? = nil
    // Only job metadata is persisted. Cookies and request headers never go here.
    var taskIdentifier: Int?
    var requiresBrowserSession: Bool = false
    // Optional for backward-compatible decoding of pre-Photos-only history.
    var savedToPhotos: Bool? = nil
    var autoSaveToPhotos: Bool? = nil
    var convertToGIF: Bool? = nil
    var saveOriginalWithGIF: Bool? = nil
    var includeXPostDetails: Bool? = nil
    var originalVideoSavedToPhotos: Bool? = nil
    var measuredMetadata: String? = nil
    var diagnostics: DownloadDiagnostics.Timeline? = nil
    // Persist the one fallback attempt across background session relaunches.
    var useListedXPhoto: Bool? = nil

    var awaitingPhotosSave: Bool {
        status == .completed && autoSaveToPhotos == true && savedToPhotos != true
    }

    var shouldSaveVideoFirst: Bool {
        convertToGIF == true && saveOriginalWithGIF == true && originalVideoSavedToPhotos != true
    }

    var shouldSaveOriginalVideoFirst: Bool { includeXPostDetails != true && shouldSaveVideoFirst }
    var requiresPhotosProcessing: Bool { convertToGIF == true || includeXPostDetails == true }

    init(id: UUID = UUID(), candidate: MediaCandidate, status: DownloadStatus = .queued,
         receivedBytes: Int64 = 0, expectedBytes: Int64 = -1, filename: String? = nil,
         error: String? = nil, createdAt: Date = Date(), taskIdentifier: Int? = nil,
         requiresBrowserSession: Bool = false) {
        self.id = id
        self.candidate = candidate
        self.status = status
        self.receivedBytes = receivedBytes
        self.expectedBytes = expectedBytes
        self.filename = filename
        self.error = error
        self.createdAt = createdAt
        self.taskIdentifier = taskIdentifier
        self.requiresBrowserSession = requiresBrowserSession
    }
}

enum DownloaderError: LocalizedError {
    case invalidURL
    case insecureURL
    case unsupportedStream
    case noMedia
    case pageTooLarge
    case invalidResponse
    case httpStatus(Int)
    case authenticationRequired
    case htmlInsteadOfFile
    case invalidMedia
    case emptyFile
    case incompleteFile
    case insufficientSpace
    case storageUnavailable
    case interrupted

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Paste a complete HTTPS link without a username or password in it."
        case .insecureURL:
            return "This version requires a secure HTTPS link. Try the site's HTTPS address or choose a secure media link in the browser."
        case .unsupportedStream:
            return "This download list accepts complete source files. For a supported X video stream, play the post in Safari and choose the Kimiko icon from Share. Other streams and protected players may remain unavailable."
        case .noMedia:
            return "No downloadable original was found in this page's HTML. Try the in-app browser, start the video, and inspect the page again. Some sites only provide unsupported streams."
        case .pageTooLarge:
            return "This page is too large to inspect safely. Try the in-app browser or paste the media file's own HTTPS link."
        case .invalidResponse:
            return "The website did not return a usable HTTP response. Try a fresh link."
        case .httpStatus(let status):
            if status == 404 || status == 410 {
                return "This link has expired or the file no longer exists. Choose the media again from its page."
            }
            if status == 429 {
                return "This website is limiting requests. Wait a while before trying again."
            }
            return "The website returned HTTP \(status). Try again later or choose a fresh media link."
        case .authenticationRequired:
            return "The website denied access. Sign in in the in-app browser, then select the media again. Your account must already have access; some sites do not allow direct downloads."
        case .htmlInsteadOfFile:
            return "The link returned a webpage or sign-in screen instead of a file. Share the individual picture, video or post link."
        case .invalidMedia:
            return "The response was not a usable media file. The link may have expired or returned a website error. Choose the media again."
        case .emptyFile:
            return "The website returned an empty file. No download was saved."
        case .incompleteFile:
            return "The file was incomplete. Retry, or select a fresh link if this one has expired."
        case .insufficientSpace:
            return "There is not enough free space for this original. Free some iPhone storage and retry; the app does not reduce the media's quality."
        case .storageUnavailable:
            return "The app could not save its download data. Check the iPhone's available storage. Downloaded media is kept privately until it is saved to Photos."
        case .interrupted:
            return "The transfer was interrupted and iOS no longer has an active task for it. Retry to start again. If it needs a login, select it again in the browser."
        }
    }
}

enum DownloadPolicy {
    static let maximumHTMLBytes = 2 * 1_024 * 1_024
    static let maximumCandidates = 150
    static let maximumRecords = 300
    static let maximumConcurrentDownloads = 3

    static func cleanTitle(_ text: String, fallback: String = "Download") -> String {
        let parts = text.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : String($0) }
        let value = parts.joined().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return value.isEmpty ? fallback : String(value.prefix(160))
    }

    static func mime(_ value: String?) -> String {
        (value ?? "").split(separator: ";", maxSplits: 1).first.map(String.init)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
    }

    /// RFC-style domain/path boundaries, expiry, and Secure are all checked.
    /// Imported domain cookies are narrowed to the selected resource host and
    /// made Secure. URLSession, not a hand-written Cookie header, scopes them
    /// again on each request and redirect.
    static func eligibleCookies(_ cookies: [HTTPCookie], for url: URL, now: Date = Date()) -> [HTTPCookie] {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return [] }
        let encodedPath = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? ""
        let requestPath = encodedPath.isEmpty ? "/" : encodedPath
        return cookies.compactMap { cookie in
            let rawDomain = cookie.domain.lowercased()
            let domain = rawDomain.hasPrefix(".") ? String(rawDomain.dropFirst()) : rawDomain
            guard !domain.isEmpty,
                  host == domain || (rawDomain.hasPrefix(".") && host.hasSuffix("." + domain)),
                  cookie.expiresDate.map({ $0 > now }) ?? true,
                  cookie.portList.map({ ports in
                      // Port is only a valid attribute for version 1+ cookies.
                      // An empty version-0 list therefore means no restriction,
                      // just like nil. Never relax a populated port restriction.
                      (ports.isEmpty && cookie.version == 0) || ports.contains(NSNumber(value: url.port ?? 443))
                  }) ?? true else { return nil }
            let path = cookie.path.isEmpty ? "/" : cookie.path
            guard requestPath == path || (requestPath.hasPrefix(path) && (path.hasSuffix("/") || requestPath.dropFirst(path.count).hasPrefix("/"))) else { return nil }
            guard var properties = cookie.properties else { return nil }
            properties[.domain] = host
            properties[.secure] = "TRUE"
            return HTTPCookie(properties: properties)
        }
    }
}
