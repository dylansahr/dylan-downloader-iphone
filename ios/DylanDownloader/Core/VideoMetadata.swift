import AVFoundation
import Foundation

/// Source-reported labels are not always available from a shared URL. Once
/// the actual bytes have arrived, this reads metadata from the file itself.
enum VideoMetadata {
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
