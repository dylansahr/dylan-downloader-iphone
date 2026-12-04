import Foundation

/// A supported URL is a capability hint, not proof that its playlist or codecs
/// can be saved. Every subsequently fetched resource passes the same boundary.
enum HLSDownloadPolicy {
    static let maximumManifestBytes = 1_048_576
    static let maximumSegments = 4_096
    static let maximumDuration: Double = 14_400
    static let maximumURLBytes = 8_192

    enum Source: Sendable {
        case x, xVideos, soundCloud

        var referer: String {
            switch self {
            case .x: return "https://x.com/"
            case .xVideos: return "https://www.xvideos.com/"
            case .soundCloud: return "https://soundcloud.com/"
            }
        }
    }

    static func source(for candidate: MediaCandidate) -> Source? {
        guard candidate.kind == .stream,
              let page = candidate.sourcePageURL,
              candidate.url.pathExtension.lowercased() == "m3u8" else { return nil }
        if XPostDiscovery.isPostURL(page), isTrustedResourceURL(candidate.url) { return .x }
        if MediaDiscovery.xVideosID(for: page) != nil, isTrustedResourceURL(candidate.url, source: .xVideos) { return .xVideos }
        return nil
    }

    static func canDownload(_ candidate: MediaCandidate) -> Bool {
        switch source(for: candidate) {
        case .x: return true
        case .xVideos: return candidate.hlsVariantURL.map { isTrustedResourceURL($0, source: .xVideos) } == true
        case .soundCloud, nil: return false
        }
    }

    static func isTrustedResourceURL(_ url: URL, source: Source = .x) -> Bool {
        let raw = url.absoluteString
        guard !raw.isEmpty, raw.utf8.count <= maximumURLBytes,
              !raw.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil,
              parts.fragment == nil, parts.port == nil || parts.port == 443,
              let host = parts.host?.lowercased(), !parts.path.isEmpty else { return false }
        switch source {
        case .x: return ["video.twimg.com", "video-s.twimg.com"].contains(host)
        case .xVideos: return MediaDiscovery.isXVideosCDN(url)
        case .soundCloud: return SoundCloudTrack.isPlaybackHost(host)
        }
    }
}

struct HLSByteRange: Sendable, Hashable {
    let offset: Int64
    let length: Int64
}

struct HLSResource: Sendable, Hashable {
    let url: URL
    let byteRange: HLSByteRange?
}

struct HLSSegment: Sendable, Equatable {
    let resource: HLSResource
    let duration: Double
}

struct HLSResolution: Sendable, Equatable {
    let width: Int
    let height: Int
    var pixelArea: Int64 { Int64(width) * Int64(height) }
}

struct HLSVariant: Sendable, Equatable {
    let url: URL
    let bandwidth: Int64
    let averageBandwidth: Int64?
    let resolution: HLSResolution?
    let codecs: String?
    let audioGroup: String?
}

struct HLSAudioRendition: Sendable, Equatable {
    let groupID: String
    let name: String
    /// nil means this rendition is carried in the selected variant itself.
    let url: URL?
    let isDefault: Bool
    let autoselect: Bool
}

struct HLSMediaPlaylist: Sendable, Equatable {
    let initialization: HLSResource?
    let segments: [HLSSegment]
    let duration: Double
}

struct HLSMasterPlaylist: Sendable, Equatable {
    let variants: [HLSVariant]
    let audioRenditions: [HLSAudioRendition]

    var videoVariants: [HLSVariant] {
        variants.filter { variant in
            guard variant.resolution == nil, let codecs = variant.codecs else { return true }
            let audioPrefixes = ["mp4a", "ac-3", "ec-3", "opus", "flac", "alac"]
            let names = codecs.lowercased().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            return !names.allSatisfy { name in audioPrefixes.contains { name == $0 || name.hasPrefix($0 + ".") } }
        }
    }

    /// Resolution is the primary quality signal, followed by declared peak
    /// bitrate, average bitrate and stable manifest order. No URL is guessed.
    func preferredVariant() throws -> HLSVariant {
        guard let selected = videoVariants.enumerated().max(by: { lhs, rhs in
            let l = lhs.element, r = rhs.element
            if (l.resolution?.pixelArea ?? 0) != (r.resolution?.pixelArea ?? 0) {
                return (l.resolution?.pixelArea ?? 0) < (r.resolution?.pixelArea ?? 0)
            }
            if l.bandwidth != r.bandwidth { return l.bandwidth < r.bandwidth }
            if (l.averageBandwidth ?? 0) != (r.averageBandwidth ?? 0) {
                return (l.averageBandwidth ?? 0) < (r.averageBandwidth ?? 0)
            }
            return lhs.offset > rhs.offset
        }) else { throw HLSPlaylistError.noVideoVariant }
        return selected.element
    }

    /// A referenced group must resolve; absence must never silently produce a
    /// video-only file. A nil rendition URL explicitly denotes in-band audio.
    func audioRendition(for variant: HLSVariant) throws -> HLSAudioRendition? {
        guard let group = variant.audioGroup else { return nil }
        let matching = audioRenditions.filter { $0.groupID == group }
        guard !matching.isEmpty else { throw HLSPlaylistError.missingAudioGroup }
        let defaults = matching.filter(\.isDefault)
        guard defaults.count <= 1 else { throw HLSPlaylistError.invalidManifest("The audio group has multiple default tracks.") }
        return defaults.first ?? matching.first(where: \.autoselect) ?? matching.first
    }
}

enum HLSPlaylistError: LocalizedError, Equatable {
    case invalidManifest(String)
    case unsupported(String)
    case tooLarge
    case untrustedURL
    case livePlaylist
    case encrypted
    case missingAudioGroup
    case noVideoVariant

    var errorDescription: String? {
        switch self {
        case .invalidManifest(let reason):
            return "The video playlist is incomplete or invalid. " + reason
        case .unsupported(let reason):
            return "This video uses a streaming format this version cannot save. " + reason
        case .tooLarge:
            return "This video playlist exceeds the supported size or duration. No file was saved."
        case .untrustedURL:
            return "The video playlist points outside its supported source. No file was saved."
        case .livePlaylist:
            return "This stream is live or has not exposed its complete ending. This version saves completed videos only."
        case .encrypted:
            return "This video stream is encrypted. This version cannot save it."
        case .missingAudioGroup:
            return "The video playlist did not provide its required audio track. No video-only file was saved."
        case .noVideoVariant:
            return "The playlist did not provide a supported video rendition."
        }
    }
}

enum HLSPlaylist: Sendable, Equatable {
    case master(HLSMasterPlaylist)
    case media(HLSMediaPlaylist)

    static func parse(_ data: Data, url: URL, source: HLSDownloadPolicy.Source = .x) throws -> HLSPlaylist {
        guard HLSDownloadPolicy.isTrustedResourceURL(url, source: source) else { throw HLSPlaylistError.untrustedURL }
        guard !data.isEmpty, data.count <= HLSDownloadPolicy.maximumManifestBytes else { throw HLSPlaylistError.tooLarge }
        // Foundation may remove a UTF-8 BOM while decoding. Validate the wire
        // bytes first so that the playlist policy is consistent across hosts.
        guard !data.starts(with: [0xEF, 0xBB, 0xBF]),
              let text = String(data: data, encoding: .utf8),
              !text.unicodeScalars.contains(where: {
                  ($0.value < 32 && $0.value != 10 && $0.value != 13) || $0.value == 127
              }) else { throw invalid("The playlist is not valid UTF-8 text.") }
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        guard !normalized.contains("\r") else { throw invalid("The playlist has invalid line endings.") }
        let lines = normalized.components(separatedBy: "\n")
        guard lines.count <= 16_384, lines.allSatisfy({ $0.utf8.count <= 16_384 }) else { throw HLSPlaylistError.tooLarge }
        guard lines.first == "#EXTM3U" else { throw invalid("The HLS header is missing.") }
        let body = Array(lines.dropFirst())
        guard !body.contains("#EXTM3U") else { throw invalid("The HLS header is repeated.") }
        let master = body.contains { $0.hasPrefix("#EXT-X-STREAM-INF:") || $0.hasPrefix("#EXT-X-MEDIA:") }
        return master ? .master(try parseMaster(body, base: url, source: source))
            : .media(try parseMedia(body, base: url, source: source))
    }

    private static func parseMaster(_ lines: [String], base: URL, source: HLSDownloadPolicy.Source) throws -> HLSMasterPlaylist {
        var variants: [HLSVariant] = []
        var renditions: [HLSAudioRendition] = []
        var pending: [String: String]?
        var seenVersion = false
        for line in lines where !line.isEmpty {
            if !line.hasPrefix("#") {
                guard let attributes = pending else { throw invalid("A variant URI has no stream information.") }
                pending = nil
                guard variants.count < 64 else { throw HLSPlaylistError.tooLarge }
                let bandwidth = try positiveInteger(required("BANDWIDTH", attributes))
                let average = try attributes["AVERAGE-BANDWIDTH"].map(positiveInteger)
                let resolution = try attributes["RESOLUTION"].map(parseResolution)
                if let frameRate = attributes["FRAME-RATE"] { _ = try positiveDecimal(frameRate) }
                if attributes["VIDEO"] != nil { throw HLSPlaylistError.unsupported("Separate video rendition groups are unsupported.") }
                let codecs = attributes["CODECS"]
                if let codecs, codecs.isEmpty || codecs.split(separator: ",", omittingEmptySubsequences: false).contains(where: { $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                    throw invalid("The codec list is empty or malformed.")
                }
                if let audio = attributes["AUDIO"], audio.isEmpty { throw invalid("The audio group identifier is empty.") }
                variants.append(HLSVariant(url: try resourceURL(line, base: base, source: source), bandwidth: bandwidth,
                                           averageBandwidth: average, resolution: resolution,
                                           codecs: codecs, audioGroup: attributes["AUDIO"]))
                continue
            }
            guard line.hasPrefix("#EXT") else { continue }
            if line.hasPrefix("#EXT-X-STREAM-INF:") {
                guard pending == nil else { throw invalid("A stream variant is missing its URI.") }
                pending = try attributes(value(line))
            } else if line.hasPrefix("#EXT-X-MEDIA:") {
                guard pending == nil else { throw invalid("A stream variant is missing its URI.") }
                let fields = try attributes(value(line))
                let type = try required("TYPE", fields)
                guard ["AUDIO", "SUBTITLES", "CLOSED-CAPTIONS"].contains(type) else {
                    throw HLSPlaylistError.unsupported("The playlist uses a separate video rendition group.")
                }
                let group = try required("GROUP-ID", fields)
                let name = try required("NAME", fields)
                let uri = try fields["URI"].map { try resourceURL($0, base: base, source: source) }
                if type == "SUBTITLES", uri == nil { throw invalid("A subtitle rendition is missing its URI.") }
                if type == "CLOSED-CAPTIONS", uri != nil { throw invalid("A closed-caption rendition cannot have a URI.") }
                guard type == "AUDIO" else { continue }
                guard renditions.count < 64 else { throw HLSPlaylistError.tooLarge }
                let isDefault = try yesNo(fields["DEFAULT"])
                let autoselect = try yesNo(fields["AUTOSELECT"])
                if isDefault && fields["AUTOSELECT"] != nil && !autoselect {
                    throw invalid("A default audio track cannot explicitly disable automatic selection.")
                }
                if fields["FORCED"] != nil { throw invalid("FORCED is not valid for an audio rendition.") }
                guard !renditions.contains(where: { $0.groupID == group && $0.name == name }) else {
                    throw invalid("An audio rendition is repeated.")
                }
                if isDefault && renditions.contains(where: { $0.groupID == group && $0.isDefault }) {
                    throw invalid("The audio group has multiple default tracks.")
                }
                renditions.append(HLSAudioRendition(groupID: group, name: name, url: uri,
                                                   isDefault: isDefault, autoselect: autoselect))
            } else if line.hasPrefix("#EXT-X-SESSION-KEY:") {
                try validateKey(value(line))
            } else if line.hasPrefix("#EXT-X-VERSION:") {
                guard !seenVersion else { throw invalid("The version tag is repeated.") }
                seenVersion = true
                _ = try positiveInteger(value(line))
            } else if line == "#EXT-X-INDEPENDENT-SEGMENTS" {
                continue
            } else if source == .xVideos && line.hasPrefix("#EXT-X-I-FRAME-STREAM-INF:") {
                guard pending == nil else { throw invalid("A stream variant is missing its URI.") }
                continue
            } else {
                try rejectUnsupportedTag(line)
                throw invalid("A media-playlist tag appeared in a master playlist.")
            }
        }
        guard pending == nil, !variants.isEmpty else { throw invalid("The master playlist is missing a complete variant.") }
        let result = HLSMasterPlaylist(variants: variants, audioRenditions: renditions)
        for variant in variants { _ = try result.audioRendition(for: variant) }
        return result
    }

    private static func parseMedia(_ lines: [String], base: URL, source: HLSDownloadPolicy.Source) throws -> HLSMediaPlaylist {
        var initialization: HLSResource?
        var segments: [HLSSegment] = []
        var pendingDuration: Double?
        var pendingRange: RawRange?
        var targetDuration: Int64?
        var total: Double = 0
        var ended = false
        var singletonTags: Set<String> = []
        for line in lines where !line.isEmpty {
            if !line.hasPrefix("#") {
                guard !ended, let duration = pendingDuration else { throw invalid("A segment URI is missing its duration.") }
                guard segments.count < HLSDownloadPolicy.maximumSegments else { throw HLSPlaylistError.tooLarge }
                let uri = try resourceURL(line, base: base, source: source)
                let range = try resolvedRange(pendingRange, url: uri, previous: segments.last?.resource)
                total += duration
                guard total.isFinite, total <= HLSDownloadPolicy.maximumDuration else { throw HLSPlaylistError.tooLarge }
                segments.append(HLSSegment(resource: HLSResource(url: uri, byteRange: range), duration: duration))
                pendingDuration = nil
                pendingRange = nil
                continue
            }
            guard line.hasPrefix("#EXT") else { continue }
            guard !ended else { throw invalid("Media tags appeared after the playlist ending.") }
            if line.hasPrefix("#EXTINF:") {
                guard pendingDuration == nil else { throw invalid("A media segment is missing its URI.") }
                let fields = value(line).split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false)
                guard fields.count == 2 else { throw invalid("The segment duration separator is missing.") }
                pendingDuration = try positiveDecimal(String(fields[0]))
            } else if line.hasPrefix("#EXT-X-BYTERANGE:") {
                guard pendingRange == nil else { throw invalid("A segment byte range is repeated.") }
                pendingRange = try rawRange(value(line))
            } else if line.hasPrefix("#EXT-X-MAP:") {
                guard pendingDuration == nil, pendingRange == nil else { throw invalid("An initialization map interrupts a segment.") }
                let fields = try attributes(value(line))
                guard Set(fields.keys).isSubset(of: ["URI", "BYTERANGE"]) else { throw invalid("The initialization map has unknown attributes.") }
                let uri = try resourceURL(required("URI", fields), base: base, source: source)
                let raw = try fields["BYTERANGE"].map(rawRange)
                let range = try resolvedRange(raw, url: uri, previous: initialization)
                let resource = HLSResource(url: uri, byteRange: range)
                if let initialization {
                    guard initialization == resource else { throw HLSPlaylistError.unsupported("The stream changes its initialization data.") }
                } else {
                    guard segments.isEmpty else { throw HLSPlaylistError.unsupported("Initialization data begins after the video has started.") }
                    initialization = resource
                }
            } else if line.hasPrefix("#EXT-X-KEY:") {
                try validateKey(value(line))
            } else if line.hasPrefix("#EXT-X-TARGETDURATION:") {
                try unique("TARGETDURATION", in: &singletonTags)
                targetDuration = try positiveInteger(value(line))
                guard targetDuration! <= Int64(HLSDownloadPolicy.maximumDuration) else { throw HLSPlaylistError.tooLarge }
            } else if line.hasPrefix("#EXT-X-MEDIA-SEQUENCE:") {
                try unique("MEDIA-SEQUENCE", in: &singletonTags)
                guard segments.isEmpty else { throw invalid("The media sequence appears after a segment.") }
                _ = try nonnegativeInteger(value(line))
            } else if line.hasPrefix("#EXT-X-PLAYLIST-TYPE:") {
                try unique("PLAYLIST-TYPE", in: &singletonTags)
                guard value(line) == "VOD" else { throw HLSPlaylistError.livePlaylist }
            } else if line.hasPrefix("#EXT-X-VERSION:") {
                try unique("VERSION", in: &singletonTags)
                _ = try positiveInteger(value(line))
            } else if line == "#EXT-X-ENDLIST" {
                guard pendingDuration == nil, pendingRange == nil else { throw invalid("The last media segment is incomplete.") }
                ended = true
            } else if line == "#EXT-X-INDEPENDENT-SEGMENTS" || line.hasPrefix("#EXT-X-PROGRAM-DATE-TIME:") || line.hasPrefix("#EXT-X-DATERANGE:") {
                continue
            } else if line.hasPrefix("#EXT-X-ALLOW-CACHE:") {
                _ = try yesNo(value(line))
            } else {
                try rejectUnsupportedTag(line)
                throw invalid("The playlist contains an unrecognized or misplaced media tag.")
            }
        }
        guard ended else { throw HLSPlaylistError.livePlaylist }
        guard !segments.isEmpty, let targetDuration else { throw invalid("The playlist has no complete media segments or target duration.") }
        guard segments.allSatisfy({ $0.duration.rounded() <= Double(targetDuration) }) else {
            throw invalid("A segment exceeds the declared target duration.")
        }
        return HLSMediaPlaylist(initialization: initialization, segments: segments, duration: total)
    }

    private struct RawRange { let length: Int64; let offset: Int64? }

    private static func rawRange(_ value: String) throws -> RawRange {
        let parts = value.split(separator: "@", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count) else { throw invalid("A byte range is malformed.") }
        let length = try positiveInteger(String(parts[0]))
        let offset = parts.count == 2 ? try nonnegativeInteger(String(parts[1])) : nil
        return RawRange(length: length, offset: offset)
    }

    private static func resolvedRange(_ raw: RawRange?, url: URL, previous: HLSResource?) throws -> HLSByteRange? {
        guard let raw else { return nil }
        let offset: Int64
        if let explicit = raw.offset { offset = explicit }
        else {
            guard let previous, previous.url.absoluteString == url.absoluteString, let range = previous.byteRange else {
                throw invalid("An implicit byte range has no previous range on the same resource.")
            }
            let next = range.offset.addingReportingOverflow(range.length)
            guard !next.overflow else { throw invalid("A byte range overflows its resource offset.") }
            offset = next.partialValue
        }
        // Both the inclusive HTTP range end and the next implicit offset must
        // fit Int64, so range construction cannot overflow in the fetcher.
        guard !offset.addingReportingOverflow(raw.length).overflow else { throw invalid("A byte range overflows its resource offset.") }
        return HLSByteRange(offset: offset, length: raw.length)
    }

    private static func resourceURL(_ raw: String, base: URL, source: HLSDownloadPolicy.Source) throws -> URL {
        guard !raw.isEmpty, raw.utf8.count <= HLSDownloadPolicy.maximumURLBytes,
              !raw.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }),
              !raw.contains("\\"), !raw.contains("{$"), validPercentEscapes(raw),
              let url = URL(string: raw, relativeTo: base)?.absoluteURL,
              HLSDownloadPolicy.isTrustedResourceURL(url, source: source) else { throw HLSPlaylistError.untrustedURL }
        // Foundation resolves relative paths under RFC 3986. Queries explicitly
        // present in the URI survive unchanged; a parent signature is never
        // invented or appended to an unrelated child resource.
        return url
    }

    private static func validPercentEscapes(_ raw: String) -> Bool {
        let bytes = Array(raw.utf8)
        func hex(_ byte: UInt8) -> Bool {
            (48...57).contains(byte) || (65...70).contains(byte) || (97...102).contains(byte)
        }
        for index in bytes.indices where bytes[index] == 37 {
            if index + 2 >= bytes.count || !hex(bytes[index + 1]) || !hex(bytes[index + 2]) { return false }
        }
        return true
    }

    private static func attributes(_ value: String) throws -> [String: String] {
        let bytes = Array(value.utf8)
        guard !bytes.isEmpty else { throw invalid("An attribute list is empty.") }
        var cursor = 0
        var result: [String: String] = [:]
        while cursor < bytes.count {
            let keyStart = cursor
            while cursor < bytes.count && ((65...90).contains(bytes[cursor]) || (48...57).contains(bytes[cursor]) || bytes[cursor] == 45) { cursor += 1 }
            guard cursor > keyStart, cursor < bytes.count, bytes[cursor] == 61 else { throw invalid("An attribute name is malformed.") }
            let key = String(decoding: bytes[keyStart..<cursor], as: UTF8.self)
            cursor += 1
            guard cursor < bytes.count else { throw invalid("An attribute value is missing.") }
            let content: String
            if bytes[cursor] == 34 {
                cursor += 1
                let start = cursor
                while cursor < bytes.count && bytes[cursor] != 34 { cursor += 1 }
                guard cursor < bytes.count else { throw invalid("A quoted attribute is unterminated.") }
                content = String(decoding: bytes[start..<cursor], as: UTF8.self)
                cursor += 1
            } else {
                let start = cursor
                while cursor < bytes.count && bytes[cursor] != 44 { cursor += 1 }
                content = String(decoding: bytes[start..<cursor], as: UTF8.self)
                guard !content.isEmpty, !content.contains("\""), !content.contains(where: { $0.isWhitespace }) else {
                    throw invalid("An unquoted attribute is malformed.")
                }
            }
            guard result[key] == nil, result.count < 32 else { throw invalid("An attribute is repeated or there are too many attributes.") }
            result[key] = content
            if cursor < bytes.count {
                guard bytes[cursor] == 44 else { throw invalid("An attribute separator is missing.") }
                cursor += 1
                guard cursor < bytes.count else { throw invalid("An attribute list ends with an empty attribute.") }
            }
        }
        return result
    }

    private static func validateKey(_ value: String) throws {
        let fields = try attributes(value)
        guard try required("METHOD", fields) == "NONE" else { throw HLSPlaylistError.encrypted }
        guard fields.count == 1 else { throw invalid("METHOD=NONE cannot include encryption attributes.") }
    }

    private static func rejectUnsupportedTag(_ line: String) throws {
        let tag = line.split(separator: ":", maxSplits: 1).first.map(String.init) ?? line
        let unsupported = ["#EXT-X-DISCONTINUITY", "#EXT-X-DISCONTINUITY-SEQUENCE", "#EXT-X-GAP", "#EXT-X-SKIP",
                           "#EXT-X-I-FRAMES-ONLY", "#EXT-X-I-FRAME-STREAM-INF", "#EXT-X-PART", "#EXT-X-PART-INF",
                           "#EXT-X-PRELOAD-HINT", "#EXT-X-SERVER-CONTROL", "#EXT-X-RENDITION-REPORT",
                           "#EXT-X-DEFINE", "#EXT-X-CONTENT-STEERING", "#EXT-X-START"]
        if unsupported.contains(tag) { throw HLSPlaylistError.unsupported("The playlist requires unsupported segment handling.") }
    }

    private static func parseResolution(_ raw: String) throws -> HLSResolution {
        let parts = raw.split(separator: "x", omittingEmptySubsequences: false)
        guard parts.count == 2 else { throw invalid("A video resolution is malformed.") }
        let width = try positiveInteger(String(parts[0])), height = try positiveInteger(String(parts[1]))
        guard width <= 100_000, height <= 100_000 else { throw invalid("A video resolution is out of range.") }
        return HLSResolution(width: Int(width), height: Int(height))
    }

    private static func positiveInteger(_ raw: String) throws -> Int64 {
        let result = try nonnegativeInteger(raw)
        guard result > 0 else { throw invalid("A required positive number is zero.") }
        return result
    }

    private static func nonnegativeInteger(_ raw: String) throws -> Int64 {
        guard !raw.isEmpty, raw.utf8.allSatisfy({ (48...57).contains($0) }), let result = Int64(raw) else {
            throw invalid("An integer is invalid or out of range.")
        }
        return result
    }

    private static func positiveDecimal(_ raw: String) throws -> Double {
        let components = raw.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(components.count), components.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let number = Double(raw), number.isFinite, number > 0 else { throw invalid("A media duration or rate is invalid.") }
        return number
    }

    private static func yesNo(_ value: String?) throws -> Bool {
        guard let value else { return false }
        guard value == "YES" || value == "NO" else { throw invalid("A YES/NO attribute is malformed.") }
        return value == "YES"
    }

    private static func required(_ key: String, _ fields: [String: String]) throws -> String {
        guard let value = fields[key], !value.isEmpty else { throw invalid("A required playlist attribute is missing.") }
        return value
    }

    private static func unique(_ key: String, in set: inout Set<String>) throws {
        guard set.insert(key).inserted else { throw invalid("A singleton playlist tag is repeated.") }
    }

    private static func value(_ line: String) -> String {
        guard let colon = line.firstIndex(of: ":") else { return "" }
        return String(line[line.index(after: colon)...])
    }

    private static func invalid(_ reason: String) -> HLSPlaylistError { .invalidManifest(reason) }
}
