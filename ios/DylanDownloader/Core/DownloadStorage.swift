import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct SavedDownload: Sendable {
    let filename: String
    let size: Int64
}

/// Disk operations do not decode/re-encode media. A finished URLSession file is
/// moved into its job directory, so the original representation is retained.
struct DownloadDiskStore {
    let downloadsURL: URL
    let stateURL: URL
    private let files = FileManager.default

    init(documentsURL: URL, applicationSupportURL: URL) throws {
        downloadsURL = documentsURL.appendingPathComponent("Downloads", isDirectory: true)
        let support = applicationSupportURL.appendingPathComponent("DylanDownloader", isDirectory: true)
        stateURL = support.appendingPathComponent("queue.json", isDirectory: false)
        try files.createDirectory(at: downloadsURL, withIntermediateDirectories: true)
        try files.createDirectory(at: support, withIntermediateDirectories: true)
        protect(downloadsURL)
        protect(support)
    }

    static func applicationStore() throws -> DownloadDiskStore {
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first,
              let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            throw DownloaderError.storageUnavailable
        }
        // The user's completed originals stay accessible to the app but are
        // not published in Files. Move, do not delete, existing Documents data.
        let privateStore = try DownloadDiskStore(documentsURL: support, applicationSupportURL: support)
        privateStore.migrateLegacyDownloads(from: documents.appendingPathComponent("Downloads", isDirectory: true))
        return privateStore
    }

    /// Non-destructive, one-job-at-a-time move from the previous Files-visible
    /// Documents folder. Never overwrite an existing destination. On failure,
    /// leave legacy data intact; older downloads are not destroyed.
    private func migrateLegacyDownloads(from old: URL) {
        guard old != downloadsURL, let entries = try? files.contentsOfDirectory(at: old,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]) else { return }
        for entry in entries {
            guard UUID(uuidString: entry.lastPathComponent) != nil,
                  let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  values.isDirectory == true, values.isSymbolicLink != true else { continue }
            let destination = downloadsURL.appendingPathComponent(entry.lastPathComponent, isDirectory: true)
            guard !files.fileExists(atPath: destination.path) else { continue }
            try? files.moveItem(at: entry, to: destination)
        }
        // Remove only the empty legacy directory; never delete user media.
        if (try? files.contentsOfDirectory(atPath: old.path))?.isEmpty == true {
            try? files.removeItem(at: old)
        }
    }

    private struct Snapshot: Codable {
        let version: Int
        let items: [DownloadItem]
    }

    func load() throws -> [DownloadItem] {
        guard files.fileExists(atPath: stateURL.path) else { return [] }
        let size = (try files.attributesOfItem(atPath: stateURL.path)[.size] as? NSNumber)?.int64Value ?? 0
        guard size <= 8 * 1_024 * 1_024 else { throw DownloaderError.storageUnavailable }
        let data = try Data(contentsOf: stateURL)
        let snapshot = try JSONDecoder().decode(Snapshot.self, from: data)
        guard snapshot.version == 1, snapshot.items.count <= DownloadPolicy.maximumRecords else {
            throw DownloaderError.storageUnavailable
        }
        var seen = Set<UUID>()
        return snapshot.items.filter { seen.insert($0.id).inserted }
    }

    func save(_ items: [DownloadItem]) throws {
        let data = try JSONEncoder().encode(Snapshot(version: 1, items: items))
        try data.write(to: stateURL, options: .atomic)
        protect(stateURL)
    }

    func jobDirectory(_ id: UUID) -> URL {
        downloadsURL.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    func fileURL(for item: DownloadItem) -> URL? {
        guard let filename = item.filename, filename == Self.safeFilename(filename) else { return nil }
        guard !isSymbolicLink(jobDirectory(item.id)) else { return nil }
        let url = jobDirectory(item.id).appendingPathComponent(filename, isDirectory: false)
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
        return url
    }

    /// Also recovers the narrow crash window between moving the original and
    /// saving the queue JSON. The job folder contains only finished originals.
    func recoveredFile(for item: DownloadItem) -> SavedDownload? {
        guard item.savedToPhotos != true else { return nil }
        if let url = fileURL(for: item), let size = Self.fileSize(url), size > 0 {
            return SavedDownload(filename: url.lastPathComponent, size: size)
        }
        guard item.filename == nil,
              !isSymbolicLink(jobDirectory(item.id)),
              let urls = try? files.contentsOfDirectory(at: jobDirectory(item.id), includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: .skipsHiddenFiles) else { return nil }
        for url in urls.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard url.lastPathComponent == Self.safeFilename(url.lastPathComponent),
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true,
                  let size = Self.fileSize(url), size > 0 else { continue }
            return SavedDownload(filename: url.lastPathComponent, size: size)
        }
        return nil
    }

    func commit(temporaryURL: URL, item: DownloadItem, response: HTTPURLResponse) throws -> SavedDownload {
        let expectedMP4Bytes = YouTubeDiscovery.isMobileFile(item.candidate) ? item.candidate.byteCount : nil
        let size = try Self.validate(temporaryURL: temporaryURL, response: response, expectedKind: item.candidate.kind,
                                     expectedMP4Bytes: expectedMP4Bytes)
        // Background URLSession follows redirects. Without a signed length
        // there is no complete identity to match against a different URL.
        if expectedMP4Bytes != nil, YouTubeDiscovery.isMobileMP4WithoutLength(item.candidate.url),
           response.url != item.candidate.url {
            throw DownloaderError.invalidResponse
        }
        let directory = jobDirectory(item.id)
        guard !isSymbolicLink(directory) else { throw DownloaderError.storageUnavailable }
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        protect(directory)
        let suggested = Self.sourceFilename(response: response, originalURL: item.candidate.url,
                                            mimeType: item.candidate.mimeType, fileURL: temporaryURL)
        let source = URL(fileURLWithPath: suggested)
        let ext = source.pathExtension
        let stem = ext.isEmpty ? suggested : String(suggested.dropLast(ext.count + 1))
        for number in 0..<10_000 {
            let name = number == 0 ? suggested : Self.fittedName(stem: stem, extension: ext, suffix: " (\(number))")
            let destination = directory.appendingPathComponent(name, isDirectory: false)
            if files.fileExists(atPath: destination.path) { continue }
            do {
                // moveItem fails instead of overwriting an existing destination.
                try files.moveItem(at: temporaryURL, to: destination)
                protect(destination)
                return SavedDownload(filename: name, size: size)
            } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileWriteFileExistsError {
                continue
            }
        }
        throw DownloaderError.storageUnavailable
    }

    /// The Share session already verified the transfer. Move the complete job
    /// into private storage, including recovery after a move-before-save crash.
    func takeSharedFile(for item: DownloadItem, from source: DownloadDiskStore) throws -> SavedDownload {
        if let recovered = recoveredFile(for: item) { return recovered }
        guard let url = source.fileURL(for: item), let size = Self.fileSize(url), size > 0 else {
            throw DownloaderError.incompleteFile
        }
        let destination = jobDirectory(item.id)
        guard !files.fileExists(atPath: destination.path), !isSymbolicLink(destination) else {
            throw DownloaderError.storageUnavailable
        }
        try files.moveItem(at: source.jobDirectory(item.id), to: destination)
        protect(destination)
        return SavedDownload(filename: url.lastPathComponent, size: size)
    }

    static func fileSize(_ url: URL) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
    }

    func availableBytes() -> Int64? {
        (try? files.attributesOfFileSystem(forPath: downloadsURL.path)[.systemFreeSize] as? NSNumber)?.int64Value
    }

    static func validateHeaders(_ response: HTTPURLResponse) throws {
        guard let finalURL = response.url else { throw DownloaderError.invalidResponse }
        _ = try MediaDiscovery.validatedURL(finalURL.absoluteString)
        switch response.statusCode {
        case 200, 206: break
        case 401, 403:
            if YouTubeDiscovery.isMediaEndpoint(finalURL) { throw YouTubeDiscoveryError.fileAccessDenied }
            throw DownloaderError.authenticationRequired
        default: throw DownloaderError.httpStatus(response.statusCode)
        }
        let mime = DownloadPolicy.mime(response.mimeType)
        if mime == "text/html" || mime == "application/xhtml+xml" { throw DownloaderError.htmlInsteadOfFile }
        if MediaDiscovery.kind(for: finalURL, mimeType: mime) == .stream { throw DownloaderError.unsupportedStream }
    }

    static func validate(temporaryURL: URL, response: HTTPURLResponse, expectedKind: MediaKind,
                         expectedMP4Bytes: Int64? = nil) throws -> Int64 {
        try validateHeaders(response)
        guard let size = fileSize(temporaryURL), size > 0 else { throw DownloaderError.emptyFile }
        if let expectedMP4Bytes {
            guard let url = response.url, YouTubeDiscovery.isMediaEndpoint(url) else { throw DownloaderError.invalidResponse }
            guard size == expectedMP4Bytes else { throw DownloaderError.incompleteFile }
            if YouTubeDiscovery.isMobileMP4WithoutLength(url),
               !MediaFileSize.isFullMP4Response(response, mimeType: "video/mp4") {
                throw DownloaderError.incompleteFile
            }
        }
        let handle = try FileHandle(forReadingFrom: temporaryURL)
        defer { try? handle.close() }
        let prefix = try handle.read(upToCount: 8_192) ?? Data()
        if expectedMP4Bytes != nil, prefix.dropFirst(4).prefix(4) != Data("ftyp".utf8) {
            throw DownloaderError.invalidMedia
        }
        let text = String(decoding: prefix, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}"))).lowercased()
        if text.hasPrefix("<!doctype html") || text.hasPrefix("<html") || text.hasPrefix("<head") || text.hasPrefix("<body") || text.prefix(512).contains("<html") {
            throw DownloaderError.htmlInsteadOfFile
        }
        if text.hasPrefix("#extm3u") || (text.hasPrefix("<") && text.contains("<mpd")) {
            throw DownloaderError.unsupportedStream
        }
        if expectedKind == .stream { throw DownloaderError.unsupportedStream }
        // A cover image must never be saved as a successful video, even when
        // a page or server labels that image with a video URL or MIME type.
        if expectedKind == .video && (sniffKind(prefix) == .image || DownloadPolicy.mime(response.mimeType).hasPrefix("image/")) {
            throw DownloaderError.invalidMedia
        }
        if expectedKind != .file && (text.hasPrefix("{") || text.hasPrefix("[")) && sniffKind(prefix) == nil {
            throw DownloaderError.invalidMedia
        }
        if expectedKind != .file && DownloadPolicy.mime(response.mimeType) == "text/plain" && sniffKind(prefix) == nil {
            throw DownloaderError.invalidMedia
        }
        if expectedKind != .file, sniffKind(prefix) == nil,
           let readable = String(data: prefix, encoding: .utf8),
           readable.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) || CharacterSet.whitespacesAndNewlines.contains($0) }),
           !(expectedKind == .image && text.contains("<svg")) {
            throw DownloaderError.invalidMedia
        }
        let encoding = response.value(forHTTPHeaderField: "Content-Encoding")?.lowercased() ?? "identity"
        if response.statusCode == 206 {
            // A system-resumed download can have a 206 final response, while its
            // temporary file contains the entire resource. Require the total.
            guard let range = response.value(forHTTPHeaderField: "Content-Range"), range.lowercased().hasPrefix("bytes ") else {
                throw DownloaderError.incompleteFile
            }
            let halves = range.dropFirst(6).split(separator: "/")
            let bounds = halves.first?.split(separator: "-") ?? []
            guard halves.count == 2, bounds.count == 2,
                  let start = Int64(bounds[0]), let end = Int64(bounds[1]), let total = Int64(halves[1]),
                  start >= 0, end >= start, total == size, end == total - 1 else {
                throw DownloaderError.incompleteFile
            }
        } else if encoding == "identity", response.expectedContentLength >= 0, response.expectedContentLength != size {
            throw DownloaderError.incompleteFile
        }
        return size
    }

    static func sniffKind(_ data: Data) -> MediaKind? {
        let bytes = [UInt8](data.prefix(24))
        func starts(_ signature: [UInt8]) -> Bool { bytes.starts(with: signature) }
        if starts([0x47, 0x49, 0x46, 0x38]) || starts([0x89, 0x50, 0x4e, 0x47]) || starts([0xff, 0xd8, 0xff]) || starts([0x49, 0x49, 0x2a, 0x00]) || starts([0x4d, 0x4d, 0x00, 0x2a]) { return .image }
        if bytes.count >= 12, String(bytes: bytes[0..<4], encoding: .ascii) == "RIFF" {
            let type = String(bytes: bytes[8..<12], encoding: .ascii)
            if type == "WEBP" { return .image }
            if type == "WAVE" { return .audio }
            if type == "AVI " { return .video }
        }
        if bytes.count >= 12, String(bytes: bytes[4..<8], encoding: .ascii) == "ftyp" {
            let brand = String(bytes: bytes[8..<12], encoding: .ascii) ?? ""
            if ["avif", "avis", "heic", "heix", "hevc", "hevx", "mif1"].contains(brand) { return .image }
            if ["M4A ", "M4B ", "M4P "].contains(brand) { return .audio }
            return .video
        }
        if starts([0x1a, 0x45, 0xdf, 0xa3]) { return .video }
        if starts([0x49, 0x44, 0x33]) || starts([0x66, 0x4c, 0x61, 0x43]) || starts([0x4f, 0x67, 0x67, 0x53]) || (bytes.count >= 2 && bytes[0] == 0xff && bytes[1] & 0xe0 == 0xe0) { return .audio }
        return nil
    }

    /// A provided filename wins. A generic redirect endpoint must not erase
    /// the useful filename carried by the original media URL.
    static func sourceFilename(response: HTTPURLResponse, originalURL: URL, mimeType: String?, fileURL: URL? = nil) -> String {
        let responseMIME = DownloadPolicy.mime(response.mimeType)
        let effectiveMIME = fileURL.flatMap { detectedMIME(at: $0) }
            ?? (["", "application/octet-stream", "binary/octet-stream"].contains(responseMIME) ? mimeType : response.mimeType)
        let disposition = response.value(forHTTPHeaderField: "Content-Disposition") ?? ""
        let hasProvidedName = disposition.range(of: #"(?:^|;)\s*filename\*?\s*="#,
                                                options: [.regularExpression, .caseInsensitive]) != nil
        if hasProvidedName, let provided = response.suggestedFilename,
           !provided.isEmpty, provided.lowercased() != "unknown" {
            return filename(provided, mimeType: effectiveMIME)
        }
        let original = originalURL.lastPathComponent
        let final = response.url?.lastPathComponent ?? ""
        let raw: String
        if !original.isEmpty, isGenericEndpointName(final), !isGenericEndpointName(original) {
            raw = original
        } else {
            raw = final.isEmpty ? original : final
        }
        return filename(raw.isEmpty ? "download" : raw, mimeType: effectiveMIME)
    }

    /// Only identify unambiguous signatures from an already validated local
    /// file. This reads a few bytes and never transforms the media.
    private static func detectedMIME(at url: URL) -> String? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard let prefix = try? file.read(upToCount: 32) else { return nil }
        let bytes = [UInt8](prefix)
        if bytes.starts(with: [0x47, 0x49, 0x46, 0x38]) { return "image/gif" }
        if bytes.starts(with: [0x89, 0x50, 0x4e, 0x47]) { return "image/png" }
        if bytes.starts(with: [0xff, 0xd8, 0xff]) { return "image/jpeg" }
        if bytes.count >= 12, String(bytes: bytes[0..<4], encoding: .ascii) == "RIFF",
           String(bytes: bytes[8..<12], encoding: .ascii) == "WEBP" { return "image/webp" }
        if bytes.count >= 12, String(bytes: bytes[4..<8], encoding: .ascii) == "ftyp" {
            let brand = String(bytes: bytes[8..<12], encoding: .ascii) ?? ""
            if brand == "qt  " { return "video/quicktime" }
            if ["avif", "avis"].contains(brand) { return "image/avif" }
            if ["heic", "heix", "hevc", "hevx", "mif1"].contains(brand) { return "image/heic" }
            if ["M4A ", "M4B "].contains(brand) { return "audio/mp4" }
            if ["isom", "iso2", "iso3", "iso4", "iso5", "iso6", "avc1", "mp41", "mp42", "M4V "].contains(brand) { return "video/mp4" }
        }
        return nil
    }

    /// HLS has a playlist rather than an original complete-file name. Preserve
    /// a descriptive playlist stem; use the exact post ID for generic names.
    static func assembledVideoFilename(for candidate: MediaCandidate) -> String {
        if candidate.isInstagramMusicVideo, let postID = candidate.sourcePageURL.flatMap(InstagramPostDiscovery.postID(for:)) {
            return "Instagram-" + postID + "-with-music.mp4"
        }
        if let id = candidate.sourcePageURL.flatMap(RedditPostDiscovery.postID(for:)) {
            return "Reddit-" + id + ".mp4"
        }
        if let id = candidate.sourcePageURL.flatMap(YouTubeDiscovery.videoID(for:)) {
            return "YouTube-" + id + ".mp4"
        }
        let raw = candidate.url.deletingPathExtension().lastPathComponent
        let stem: String
        if isGenericEndpointName(raw) {
            let postID = candidate.sourcePageURL.flatMap { XPostDiscovery.postID(for: $0) }
            stem = postID.map { "X-video-" + $0 } ?? "video"
        } else {
            stem = raw.lowercased().hasSuffix(".mp4") ? String(raw.dropLast(4)) : raw
        }
        return safeFilename(stem + ".mp4")
    }

    private static func isGenericEndpointName(_ raw: String) -> Bool {
        let stem = URL(fileURLWithPath: raw).deletingPathExtension().lastPathComponent.lowercased()
        return raw.isEmpty || ["download", "file", "video", "media", "stream", "master", "playlist", "index", "unknown"].contains(stem)
    }

    static func safeFilename(_ original: String) -> String {
        let basename = original.replacingOccurrences(of: "\\", with: "/").split(separator: "/").last.map(String.init) ?? "download"
        let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "<>:\"/\\|?*"))
        var name = basename.unicodeScalars.map { forbidden.contains($0) ? "_" : String($0) }.joined()
        name = name.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        if name.isEmpty { name = "download" }
        let ext = URL(fileURLWithPath: name).pathExtension
        if !ext.isEmpty {
            return fittedName(stem: String(name.dropLast(ext.count + 1)), extension: ext)
        }
        return fittedName(stem: name, extension: "")
    }

    static func filename(_ original: String, mimeType: String?) -> String {
        var name = safeFilename(original)
        let extensions = ["video/mp4": "mp4", "video/quicktime": "mov", "video/webm": "webm", "image/gif": "gif", "image/png": "png", "image/jpeg": "jpg", "image/webp": "webp", "image/avif": "avif", "image/heic": "heic", "audio/mpeg": "mp3", "audio/mp4": "m4a", "audio/aac": "aac", "audio/flac": "flac", "audio/ogg": "ogg", "audio/wav": "wav", "application/pdf": "pdf", "application/zip": "zip"]
        if let ext = extensions[DownloadPolicy.mime(mimeType)] {
            let current = URL(fileURLWithPath: name).pathExtension.lowercased()
            let compatible: Set<String>
            switch ext {
            case "mp4": compatible = ["mp4", "m4v"]
            case "jpg": compatible = ["jpg", "jpeg"]
            case "mov": compatible = ["mov", "qt"]
            case "heic": compatible = ["heic", "heif"]
            default: compatible = [ext]
            }
            if !compatible.contains(current) {
                // CDN identifiers often contain dots without a real media
                // extension. Keep that complete name and append its type.
                name = fittedName(stem: name, extension: ext)
            }
        }
        return name
    }

    private static func fittedName(stem: String, extension ext: String, suffix: String = "") -> String {
        var boundedExtension = ext
        while boundedExtension.utf8.count > 20 { boundedExtension.removeLast() }
        let ending = suffix + (boundedExtension.isEmpty ? "" : "." + boundedExtension)
        var body = stem.isEmpty ? "download" : stem
        while body.utf8.count + ending.utf8.count > 180 && !body.isEmpty { body.removeLast() }
        return body + ending
    }

    private func isSymbolicLink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
    }

    private func protect(_ url: URL) {
        #if os(iOS)
        try? files.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path)
        #endif
    }
}
