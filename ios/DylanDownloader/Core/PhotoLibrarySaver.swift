import Foundation
import Photos
import ImageIO
import UniformTypeIdentifiers

enum PhotoLibrarySaveError: LocalizedError {
    case unsupportedFormat, missingFile, permissionDenied, restricted, imageDecodeFailed, imageTooLarge, insufficientStorage, animatedImage, failed(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat:
            return "Photos cannot import this file format. Only videos, GIFs, and supported photos can be saved to Photos."
        case .missingFile:
            return "The completed file is no longer available. Download it again before saving to Photos."
        case .permissionDenied:
            return "Allow Kimiko’s Downloader to add photos in Settings, then try Save to Photos again. The temporary original is available for another attempt."
        case .restricted:
            return "This device does not allow this app to add media to Photos. The original is retained privately for another attempt."
        case .imageDecodeFailed:
            return "This picture could not be decoded or converted to PNG. Its original file is still available for another attempt."
        case .imageTooLarge:
            return "This picture is too large to convert safely at full size. Its original file has been kept without resizing."
        case .insufficientStorage:
            return "There is not enough free storage to create this PNG. Its original file has been kept."
        case .animatedImage:
            return "This picture has animation or multiple pages. Automatic PNG conversion would lose them, so its original file has been kept."
        case .failed(let detail):
            return "Photos could not save this file. " + detail + " The temporary original is available for another attempt."
        }
    }
}

/// Keeps Photos-native originals unchanged. Other decodable still pictures
/// (including WebP and AVIF) are staged as PNG. Videos and GIFs are not re-encoded.
enum PhotoLibrarySaver {
    /// Format eligibility only, so callers can use the same rule before and
    /// after downloading. PhotoKit validates the completed resource on import.
    static func canSave(_ url: URL) -> Bool {
        // X photo URLs can declare their format in the query instead of the path.
        resourceType(for: url) != nil || XPostDiscovery.photoVariantURL(for: url, size: "orig") != nil
    }

    static func requestAddAccessIfNeeded() async -> PHAuthorizationStatus {
        let status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        guard status == .notDetermined else { return status }
        return await withCheckedContinuation { continuation in
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { continuation.resume(returning: $0) }
        }
    }

    /// The caller invokes this only for an explicit Save to Photos action.
    /// Cancellation is honored before committing; after PhotoKit starts its
    /// transaction, await and report its real outcome to avoid accidental duplicates.
    static func save(_ url: URL, downloadedAt: Date? = nil, mayRequestAccess: Bool = true) async throws -> String {
        try Task.checkCancellation()
        guard let type = resourceType(for: url) else { throw PhotoLibrarySaveError.unsupportedFormat }
        guard url.isFileURL else { throw PhotoLibrarySaveError.missingFile }
        let staged = try await stageOriginal(url, type: type)
        defer { try? FileManager.default.removeItem(at: staged.directory) }
        try Task.checkCancellation()

        let status: PHAuthorizationStatus
        let currentAccess = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if currentAccess == .notDetermined {
            guard mayRequestAccess else { throw CancellationError() }
            status = await requestAddAccessIfNeeded()
        } else {
            status = currentAccess
        }
        try Task.checkCancellation()
        switch status {
        case .authorized, .limited: break
        case .restricted: throw PhotoLibrarySaveError.restricted
        default: throw PhotoLibrarySaveError.permissionDenied
        }

        let identifier = PhotoSaveIdentifier()
        let originalFilename = staged.file.lastPathComponent
        let imageType: String?
        if type == .photo, let source = CGImageSourceCreateWithURL(staged.file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) {
            imageType = CGImageSourceGetType(source) as String?
        } else { imageType = nil }
        let creationDate = downloadedAt ?? Date()
        // No cancellation handler once this transaction begins: PhotoKit has
        // no cancellation API and may successfully import the resource.
        return try await withCheckedThrowingContinuation { continuation in
            PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                options.originalFilename = originalFilename
                options.uniformTypeIdentifier = imageType
                options.shouldMoveFile = false
                request.addResource(with: type, fileURL: staged.file, options: options)
                // An import can happen after a background transfer finished.
                request.creationDate = creationDate
                identifier.set(request.placeholderForCreatedAsset?.localIdentifier)
            } completionHandler: { success, error in
                if success, let value = identifier.get(), !value.isEmpty {
                    DiagnosticsJournal.record(.activity, "Photos import succeeded. Requested asset date: " + creationDate.ISO8601Format())
                    continuation.resume(returning: value)
                } else {
                    continuation.resume(throwing: PhotoLibrarySaveError.failed(
                        error?.localizedDescription ?? "The import did not finish."))
                }
            }
        }
    }

    private static func resourceType(for url: URL) -> PHAssetResourceType? {
        switch url.pathExtension.lowercased() {
        case "mp4", "m4v", "mov": return .video
        case "gif", "jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "bmp", "webp", "avif": return .photo
        default:
            if let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image),
               (CGImageSourceCopyTypeIdentifiers() as? [String])?.contains(type.identifier) == true { return .photo }
            // Opaque CDN names can still contain a readable picture. Inspect
            // only completed local files; never fetch a remote image here.
            guard url.isFileURL,
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true,
                  let image = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  CGImageSourceGetType(image) != nil else { return nil }
            return .photo
        }
    }

    private static func stageOriginal(_ url: URL, type: PHAssetResourceType) async throws -> (directory: URL, file: URL) {
        let copy = Task.detached(priority: .userInitiated) { () throws -> (directory: URL, file: URL) in
            try Task.checkCancellation()
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  (values.fileSize ?? 0) > 0 else { throw PhotoLibrarySaveError.missingFile }
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("DylanPhotos-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            do {
                let file = directory.appendingPathComponent(url.lastPathComponent)
                // Completed downloads are immutable. A same-volume hard link
                // keeps the import alive independently of cleanup without a
                // second full-file copy. Other volumes fall back to byte copy.
                do { try FileManager.default.linkItem(at: url, to: file) }
                catch { try FileManager.default.copyItem(at: url, to: file) }
                try Task.checkCancellation()
                let prepared: URL
                if type == .photo {
                    prepared = try autoreleasepool { try PhotoImageCompatibility.prepare(file, in: directory) }
                } else { prepared = file }
                return (directory, prepared)
            } catch {
                try? FileManager.default.removeItem(at: directory)
                throw error
            }
        }
        do {
            return try await withTaskCancellationHandler {
                try await copy.value
            } onCancel: {
                copy.cancel()
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as PhotoLibrarySaveError {
            throw error
        } catch {
            throw PhotoLibrarySaveError.failed(error.localizedDescription)
        }
    }
}

enum PhotoImageCompatibility {
    private static let nativeTypes: Set<String> = [UTType.jpeg.identifier, UTType.png.identifier,
        UTType.gif.identifier, UTType.heic.identifier, UTType.heif.identifier,
        UTType.tiff.identifier]

    /// Called off the main actor, within a private staging folder. The input
    /// stays intact, and only one still image is decoded at a time.
    static func prepare(_ original: URL, in directory: URL) throws -> URL {
        try Task.checkCancellation()
        guard let source = CGImageSourceCreateWithURL(original as CFURL,
                [kCGImageSourceShouldCache: false] as CFDictionary),
              let sourceType = CGImageSourceGetType(source) as String? else { throw PhotoLibrarySaveError.imageDecodeFailed }
        if nativeTypes.contains(sourceType) { return original }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { throw PhotoLibrarySaveError.imageDecodeFailed }
        guard count == 1 else { throw PhotoLibrarySaveError.animatedImage }
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0, height > 0, width <= 24_000, height <= 24_000,
              Int64(width) * Int64(height) <= 24_000_000 else { throw PhotoLibrarySaveError.imageTooLarge }
        let requiredBytes = Int64(width) * Int64(height) * 8 + 16 * 1_024 * 1_024
        if let free = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,
           free < requiredBytes { throw PhotoLibrarySaveError.insufficientStorage }
        // Transform EXIF orientation at full source size. Never use an embedded
        // thumbnail or crop a portrait to a sharing preview's dimensions.
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height),
            kCGImageSourceShouldCacheImmediately: true]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw PhotoLibrarySaveError.imageDecodeFailed
        }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let swapsSides = (5...8).contains(orientation)
        guard image.width == (swapsSides ? height : width), image.height == (swapsSides ? width : height) else {
            throw PhotoLibrarySaveError.imageDecodeFailed
        }
        try Task.checkCancellation()
        let preferred = directory.appendingPathComponent(original.deletingPathExtension().lastPathComponent + ".png")
        let png = preferred == original ? directory.appendingPathComponent("Converted-" + UUID().uuidString + ".png") : preferred
        guard !FileManager.default.fileExists(atPath: png.path) else { throw PhotoLibrarySaveError.imageDecodeFailed }
        var complete = false
        defer { if !complete { try? FileManager.default.removeItem(at: png) } }
        guard let destination = CGImageDestinationCreateWithURL(png as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw PhotoLibrarySaveError.imageDecodeFailed
        }
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyOrientation: 1] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw PhotoLibrarySaveError.imageDecodeFailed }
        try Task.checkCancellation()
        guard let check = CGImageSourceCreateWithURL(png as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetType(check) as String? == UTType.png.identifier,
              CGImageSourceGetCount(check) == 1 else { throw PhotoLibrarySaveError.imageDecodeFailed }
        complete = true
        return png
    }
}

/// PhotoKit executes the change and completion blocks on its own queues.
private final class PhotoSaveIdentifier: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?
    func set(_ value: String?) { lock.lock(); self.value = value; lock.unlock() }
    func get() -> String? { lock.lock(); defer { lock.unlock() }; return value }
}

