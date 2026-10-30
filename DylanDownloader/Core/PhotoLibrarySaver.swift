import Foundation
import Photos

enum PhotoLibrarySaveError: LocalizedError {
    case unsupportedFormat, missingFile, permissionDenied, restricted, failed(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat:
            return "Photos cannot import this file format. You can keep the original file in Files."
        case .missingFile:
            return "The completed file is no longer available. Download it again before saving to Photos."
        case .permissionDenied:
            return "Allow Dylan Downloader to add photos in Settings, then try Save to Photos again. The downloaded file is still available."
        case .restricted:
            return "This device does not allow this app to add media to Photos. You can save the original file to Files."
        case .failed(let detail):
            return "Photos could not save this file. " + detail + " The downloaded file is still available."
        }
    }
}

/// Imports the existing original resource. This path never renders an image,
/// converts a GIF, re-encodes a video, or reads the user's Photos library.
enum PhotoLibrarySaver {
    /// Format eligibility only, so callers can use the same rule before and
    /// after downloading. PhotoKit validates the completed resource on import.
    static func canSave(_ url: URL) -> Bool { resourceType(for: url) != nil }

    /// The caller invokes this only for an explicit Save to Photos action.
    /// Cancellation is honored before committing; after PhotoKit starts its
    /// transaction, await and report its real outcome to avoid accidental duplicates.
    static func save(_ url: URL) async throws -> String {
        try Task.checkCancellation()
        guard let type = resourceType(for: url) else { throw PhotoLibrarySaveError.unsupportedFormat }
        guard url.isFileURL else { throw PhotoLibrarySaveError.missingFile }
        let staged = try await stageOriginal(url)
        defer { try? FileManager.default.removeItem(at: staged.directory) }
        try Task.checkCancellation()

        let status: PHAuthorizationStatus
        if PHPhotoLibrary.authorizationStatus(for: .addOnly) == .notDetermined {
            status = await withCheckedContinuation { continuation in
                PHPhotoLibrary.requestAuthorization(for: .addOnly) { continuation.resume(returning: $0) }
            }
        } else {
            status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        }
        try Task.checkCancellation()
        switch status {
        case .authorized, .limited: break
        case .restricted: throw PhotoLibrarySaveError.restricted
        default: throw PhotoLibrarySaveError.permissionDenied
        }

        let identifier = PhotoSaveIdentifier()
        let originalFilename = url.lastPathComponent
        // No cancellation handler once this transaction begins: PhotoKit has
        // no cancellation API and may successfully import the resource.
        return try await withCheckedThrowingContinuation { continuation in
            PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                options.originalFilename = originalFilename
                options.shouldMoveFile = false
                request.addResource(with: type, fileURL: staged.file, options: options)
                identifier.set(request.placeholderForCreatedAsset?.localIdentifier)
            } completionHandler: { success, error in
                if success, let value = identifier.get(), !value.isEmpty {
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
        case "gif", "jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "bmp", "webp": return .photo
        default: return nil
        }
    }

    private static func stageOriginal(_ url: URL) async throws -> (directory: URL, file: URL) {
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
                try FileManager.default.copyItem(at: url, to: file)
                try Task.checkCancellation()
                return (directory, file)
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

/// PhotoKit executes the change and completion blocks on its own queues.
private final class PhotoSaveIdentifier: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?
    func set(_ value: String?) { lock.lock(); self.value = value; lock.unlock() }
    func get() -> String? { lock.lock(); defer { lock.unlock() }; return value }
}

