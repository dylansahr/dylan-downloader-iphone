import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Source-reported labels are not always available from a shared URL. Once
/// the actual bytes have arrived, this reads metadata from the file itself.
enum VideoMetadata {
    static func gifFrameCount(for localURL: URL) async -> Int? {
        guard localURL.isFileURL, localURL.pathExtension.lowercased() == "gif",
              let source = CGImageSourceCreateWithURL(localURL as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetType(source) as String? == UTType.gif.identifier else { return nil }
        let count = CGImageSourceGetCount(source)
        return count > 0 ? count : nil
    }

    static func displayLabel(for localURL: URL) async -> String? {
        guard localURL.isFileURL,
              ["mp4", "m4v", "mov"].contains(localURL.pathExtension.lowercased()) else { return nil }
        let asset = AVURLAsset(url: localURL)
        guard let video = try? await asset.loadTracks(withMediaType: .video).first,
              let dimensions = try? await video.load(.naturalSize) else { return nil }
        let transform = (try? await video.load(.preferredTransform)) ?? .identity
        let rotated = dimensions.applying(transform)
        let width = Int(abs(rotated.width).rounded())
        let height = Int(abs(rotated.height).rounded())
        guard width > 0, height > 0 else { return nil }
        let fps = (try? await video.load(.nominalFrameRate)) ?? 0
        if fps > 0, fps.isFinite {
            return "\(width) × \(height) · \(String(format: "%.2f", fps)) fps · measured from file"
        }
        return "\(width) × \(height) · frame rate not reported · measured from file"
    }
}
