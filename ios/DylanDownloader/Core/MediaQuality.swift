import Foundation
import CoreFoundation

/// Descriptive source metadata, never an encoding instruction. URL hints are
/// labeled separately because a filename is not a probe of the downloaded file.
struct MediaQuality: Hashable, Codable, Sendable {
    enum Origin: String, Codable, Sendable { case reported, urlHint }
    var width: Int?
    var height: Int?
    var frameRate: Double?
    var bitrate: Int64?
    var origin: Origin

    var compactLabel: String {
        var parts: [String] = []
        if let width, let height { parts.append("\(width) × \(height)") }
        else if let height { parts.append("\(height)p") }
        if let frameRate { parts.append(Self.number(frameRate) + " fps") }
        if origin == .urlHint, !parts.isEmpty { parts.append("URL hint") }
        return parts.isEmpty ? "Original quality" : parts.joined(separator: " · ")
    }

    var displayLabel: String {
        var parts: [String] = []
        if let width, let height { parts.append("\(width) × \(height)") }
        else if let height { parts.append("\(height)p") }
        else { parts.append("Resolution not reported") }
        if let frameRate { parts.append(Self.number(frameRate) + " fps") }
        if let bitrate {
            parts.append(bitrate >= 1_000_000 ? Self.number(Double(bitrate) / 1_000_000) + " Mbps"
                         : bitrate >= 1_000 ? Self.number(Double(bitrate) / 1_000) + " kbps" : "\(bitrate) bps")
        }
        parts.append(origin == .urlHint ? "URL hint" : "source-reported")
        return parts.joined(separator: " · ")
    }

    private var resolutionRank: Int {
        if let width, let height { return min(width, height) }
        return height ?? 0
    }
    private var area: Int64 { Int64(width ?? 0) * Int64(height ?? 0) }
    private var richness: Int { (width != nil && height != nil ? 8 : height != nil ? 4 : 0) + (frameRate != nil ? 2 : 0) + (bitrate != nil ? 1 : 0) }

    func merged(with other: MediaQuality?) -> MediaQuality {
        guard let other else { return self }
        let first: MediaQuality
        let second: MediaQuality
        if (origin == .urlHint && other.origin == .reported && other.resolutionRank > 0)
            || (origin == other.origin && other.richness > richness) {
            first = other; second = self
        } else { first = self; second = other }
        var result = first
        let compatible = (first.width == nil || second.width == nil || first.width == second.width)
            && (first.height == nil || second.height == nil || first.height == second.height)
        if compatible {
            result.frameRate = first.frameRate ?? second.frameRate
            result.bitrate = first.bitrate ?? second.bitrate
            if first.origin == second.origin {
                result.width = first.width ?? second.width
                result.height = first.height ?? second.height
            }
        }
        return result
    }

    static func from(payload: [String: Any], url: URL? = nil) -> MediaQuality? {
        var attributes: [String: String] = [:]
        let keys = ["width", "height", "frameRate", "framerate", "frame-rate", "fps", "bitrate", "resolution", "quality",
                    "data-width", "data-height", "data-video-width", "data-video-height", "data-resolution", "data-res", "res",
                    "data-quality", "size", "label", "data-fps", "data-frame-rate", "data-bitrate", "bps"]
        for key in keys {
            guard let value = payload[key] else { continue }
            if let string = value as? String, string.utf8.count <= 200 { attributes[key] = string }
            else if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
                attributes[key] = number.stringValue
            }
        }
        return from(attributes: attributes, url: url)
    }

    static func from(attributes: [String: String] = [:], url: URL? = nil) -> MediaQuality? {
        var values: [String: String] = [:]
        for (key, value) in attributes where key.utf8.count <= 80 && value.utf8.count <= 200 {
            values[key.lowercased()] = value
        }
        func value(_ keys: [String]) -> String? { keys.compactMap { values[$0] }.first }
        let width = integer(value(["width", "data-width", "data-video-width"]), maximum: 32_768)
        let height = integer(value(["height", "data-height", "data-video-height"]), maximum: 32_768)
        var dimensions: (Int?, Int?) = width != nil && height != nil ? (width, height) : (nil, nil)
        if dimensions.1 == nil {
            for key in ["resolution", "data-resolution", "data-res", "res", "data-quality", "quality", "size", "label"] {
                if let text = values[key], let found = resolution(in: text, allowBareHeight: key != "label") {
                    dimensions = found; break
                }
            }
        }
        let fps = rate(value(["framerate", "frame-rate", "data-frame-rate", "data-fps", "fps"]))
        let bitrate = bits(value(["bitrate", "data-bitrate", "bps"]))
        if dimensions.1 != nil {
            return MediaQuality(width: dimensions.0, height: dimensions.1, frameRate: fps, bitrate: bitrate, origin: .reported)
        }
        if var hinted = url.flatMap(urlQuality) {
            hinted.frameRate = fps; hinted.bitrate = bitrate
            return hinted
        }
        guard fps != nil || bitrate != nil else { return nil }
        return MediaQuality(width: nil, height: nil, frameRate: fps, bitrate: bitrate, origin: .reported)
    }

    /// Keep Instagram post attachments in slide order. Rank other sources by
    /// quality while retaining distinct URLs and candidates of unknown quality.
    static func orderedCandidates(_ candidates: [MediaCandidate]) -> [MediaCandidate] {
        let enriched = candidates.map { candidate -> MediaCandidate in
            var item = candidate
            if item.quality == nil, item.kind == .video || item.kind == .stream || item.url.pathExtension.lowercased() == "gif" {
                item.quality = from(url: item.url)
            }
            return item
        }
        // Instagram discovery already selects the best rendition for each slide.
        if let page = enriched.first?.sourcePageURL,
           let postID = InstagramPostDiscovery.postID(for: page),
           enriched.allSatisfy({ $0.sourcePageURL.flatMap(InstagramPostDiscovery.postID(for:)) == postID }) {
            return enriched
        }
        return enriched.enumerated().sorted { left, right in
            let l = left.element.quality, r = right.element.quality
            if (l?.resolutionRank ?? 0) != (r?.resolutionRank ?? 0) { return (l?.resolutionRank ?? 0) > (r?.resolutionRank ?? 0) }
            if (l?.area ?? 0) != (r?.area ?? 0) { return (l?.area ?? 0) > (r?.area ?? 0) }
            if (l?.frameRate ?? 0) != (r?.frameRate ?? 0) { return (l?.frameRate ?? 0) > (r?.frameRate ?? 0) }
            if (l?.bitrate ?? 0) != (r?.bitrate ?? 0) { return (l?.bitrate ?? 0) > (r?.bitrate ?? 0) }
            return left.offset < right.offset
        }.map(\.element)
    }

    private static func urlQuality(_ url: URL) -> MediaQuality? {
        guard url.absoluteString.utf8.count <= 8_192 else { return nil }
        var texts = [url.path]
        if let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            texts += (parts.queryItems ?? []).prefix(40).compactMap { item in
                ["quality", "resolution", "res"].contains(item.name.lowercased()) ? item.value : nil
            }
        }
        for text in texts {
            if let pair = resolution(in: text, allowBareHeight: false) {
                return MediaQuality(width: pair.0, height: pair.1, frameRate: nil, bitrate: nil, origin: .urlHint)
            }
        }
        return nil
    }

    private static func resolution(in text: String, allowBareHeight: Bool) -> (Int?, Int?)? {
        guard text.utf8.count <= 8_192 else { return nil }
        if let groups = captures(#"(?i)(?:^|[/_.\s-])([1-9][0-9]{1,4})\s*[x×]\s*([1-9][0-9]{1,4})(?=$|[/_.\s-])"#, text),
           let width = integer(groups[0], maximum: 32_768), let height = integer(groups[1], maximum: 32_768) {
            return (width, height)
        }
        let known = [144, 240, 360, 480, 540, 576, 720, 1080, 1440, 2160, 4320]
        if let group = captures(#"(?i)(?:^|[/_.\s-])([1-9][0-9]{2,3})p(?=$|[/_.\s-])"#, text)?.first,
           let height = Int(group), known.contains(height) { return (nil, height) }
        if allowBareHeight, let height = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)), known.contains(height) {
            return (nil, height)
        }
        return nil
    }

    private static func integer(_ text: String?, maximum: Int) -> Int? {
        guard let text, let value = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)), value > 0, value <= maximum else { return nil }
        return value
    }
    private static func rate(_ text: String?) -> Double? {
        guard let text, let match = captures(#"(?i)^\s*([0-9]+(?:\.[0-9]+)?)(?:\s*fps)?\s*$"#, text),
              let value = Double(match[0]), value.isFinite, value > 0, value <= 1000 else { return nil }
        return value
    }
    private static func bits(_ text: String?) -> Int64? {
        guard let text, let match = captures(#"(?i)^\s*([0-9]+(?:\.[0-9]+)?)\s*(bps|kbps|mbps)?\s*$"#, text),
              let value = Double(match[0]), value.isFinite else { return nil }
        let multiplier: Double = match[1].lowercased() == "mbps" ? 1_000_000 : match[1].lowercased() == "kbps" ? 1_000 : 1
        let count = value * multiplier
        guard count > 0, count <= 2_000_000_000 else { return nil }
        return Int64(count.rounded())
    }
    private static func captures(_ pattern: String, _ text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
        }
    }
    private static func number(_ value: Double) -> String {
        let formatted = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), value)
        return formatted.replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression)
    }
}
