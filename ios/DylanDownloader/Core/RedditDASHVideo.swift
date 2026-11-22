import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// Reddit's on-demand MPDs can describe complete MP4 files with SegmentBase
/// indexes. Download the whole selected files, then combine the encoded tracks.
enum RedditDASHVideo {
    struct Selection: Equatable {
        let videoURL: URL
        let audioURL: URL?
        let duration: Double
    }

    static func select(in data: Data, at manifest: URL) throws -> Selection {
        guard RedditPostDiscovery.isManifestURL(manifest), let mediaID = RedditPostDiscovery.videoID(for: manifest),
              data.count <= 1_048_576, let xml = String(data: data, encoding: .utf8),
              xml.range(of: "<!DOCTYPE", options: .caseInsensitive) == nil,
              xml.range(of: "<!ENTITY", options: .caseInsensitive) == nil else {
            throw RedditDiscoveryError.unsupportedVideo
        }
        let reader = Manifest()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        guard parser.parse(), !reader.unsupported, reader.periods == 1,
              let duration = reader.duration, duration > 0 else { throw RedditDiscoveryError.unsupportedVideo }

        let tracks = reader.representations.compactMap { representation -> Track? in
            guard let raw = representation.baseURL?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
                  let url = URL(string: raw, relativeTo: manifest)?.absoluteURL,
                  RedditPostDiscovery.videoID(for: url) == mediaID, RedditPostDiscovery.isTrackURL(url) else { return nil }
            let kind = role(representation.attributes)
            let mime = DownloadPolicy.mime(representation.attributes["mimeType"])
            let codecs = representation.attributes["codecs"]?.lowercased() ?? ""
            switch kind {
            case "video":
                guard mime.isEmpty || mime == "video/mp4",
                      url.pathExtension.lowercased() == "mp4",
                      codecs.isEmpty || codecs.hasPrefix("avc1.") || codecs.hasPrefix("avc3.") else { return nil }
            case "audio":
                guard mime.isEmpty || mime == "audio/mp4",
                      codecs.isEmpty || codecs.hasPrefix("mp4a.") else { return nil }
            default:
                return nil
            }
            let width = dimension(representation.attributes["width"])
            let height = dimension(representation.attributes["height"])
            return Track(url: url, role: kind, pixels: width * height,
                         bandwidth: Int64(representation.attributes["bandwidth"] ?? "") ?? 0)
        }
        let video = tracks.filter { $0.role == "video" }.max {
            ($0.pixels, $0.bandwidth) < ($1.pixels, $1.bandwidth)
        }
        let audio = tracks.filter { $0.role == "audio" }.max { $0.bandwidth < $1.bandwidth }
        guard let video, !reader.advertisedAudio || audio != nil, video.url != audio?.url else {
            throw RedditDiscoveryError.unsupportedVideo
        }
        return Selection(videoURL: video.url, audioURL: audio?.url, duration: duration)
    }

    private struct Track {
        let url: URL
        let role: String
        let pixels: Int64
        let bandwidth: Int64
    }

    private static func role(_ attributes: [String: String]) -> String {
        attributes["contentType"]?.lowercased()
            ?? DownloadPolicy.mime(attributes["mimeType"]).split(separator: "/").first.map(String.init) ?? ""
    }

    private static func dimension(_ raw: String?) -> Int64 {
        guard let raw, let value = Int64(raw), (1...32_768).contains(value) else { return 0 }
        return value
    }

    private static func seconds(_ raw: String?) -> Double? {
        guard let raw, let expression = try? NSRegularExpression(
            pattern: #"^PT(?:(\d+)H)?(?:(\d+)M)?(?:(\d+(?:\.\d+)?)S)?$"#),
              let match = expression.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)) else { return nil }
        func number(_ index: Int) -> Double {
            Range(match.range(at: index), in: raw).flatMap { Double(raw[$0]) } ?? 0
        }
        let value = number(1) * 3_600 + number(2) * 60 + number(3)
        return value.isFinite && value >= 0 ? value : nil
    }

    private struct Representation {
        let attributes: [String: String]
        var baseURL: String?
    }

    private final class Manifest: NSObject, XMLParserDelegate {
        var representations: [Representation] = []
        var periods = 0
        var duration: Double?
        var advertisedAudio = false
        var unsupported = false
        private var elements: [String] = []
        private var adaptation: [String: String] = [:]
        private var representation: Representation?
        private var baseText: String?

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String]) {
            elements.append(name)
            if elements.count > 32 || ["ContentProtection", "SegmentTemplate", "SegmentList"].contains(name) {
                unsupported = true
                parser.abortParsing()
                return
            }
            switch name {
            case "MPD":
                unsupported = elements.count != 1 || (attributes["type"] ?? "static") != "static"
                duration = RedditDASHVideo.seconds(attributes["mediaPresentationDuration"])
            case "Period":
                periods += 1
                if let start = attributes["start"], RedditDASHVideo.seconds(start) != 0 { unsupported = true }
                if duration == nil { duration = RedditDASHVideo.seconds(attributes["duration"]) }
            case "SegmentBase":
                if let offset = attributes["presentationTimeOffset"], Int64(offset) != 0 { unsupported = true }
            case "AdaptationSet":
                adaptation = attributes
                advertisedAudio = advertisedAudio || RedditDASHVideo.role(adaptation) == "audio"
            case "Representation":
                guard elements == ["MPD", "Period", "AdaptationSet", "Representation"],
                      representations.count < DownloadPolicy.maximumCandidates else {
                    unsupported = true
                    parser.abortParsing()
                    return
                }
                let merged = adaptation.merging(attributes) { _, specific in specific }
                advertisedAudio = advertisedAudio || RedditDASHVideo.role(merged) == "audio"
                representation = Representation(attributes: merged)
            case "BaseURL":
                // Full media files must be explicitly listed by the selected
                // rendition. Multiple or inherited bases are ambiguous here.
                if elements == ["MPD", "Period", "AdaptationSet", "Representation", "BaseURL"] {
                    if representation?.baseURL != nil { unsupported = true }
                    baseText = ""
                } else {
                    unsupported = true
                }
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if baseText != nil { baseText?.append(string) }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            if name == "BaseURL", let baseText {
                representation?.baseURL = baseText
                self.baseText = nil
            } else if name == "Representation", let representation {
                representations.append(representation)
                self.representation = nil
            } else if name == "AdaptationSet" {
                adaptation.removeAll()
            }
            _ = elements.popLast()
        }
    }
}
