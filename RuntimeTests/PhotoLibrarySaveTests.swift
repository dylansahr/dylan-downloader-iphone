import XCTest
import Photos
import ImageIO
import CryptoKit
@testable import DylanDownloader

/// Only synthetic files are imported. The CI runner owns and discards the
/// fresh simulator; no existing assets are enumerated, modified or deleted.
final class PhotoLibrarySaveTests: XCTestCase {
    func testAnimatedGIFOriginalBytesFilenameAndFramesSurvivePhotosImport() async throws {
        try await requireFixtureLibraryAccess()
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("Fixture Animation 2026-10-30.gif")
        let original = try XCTUnwrap(Data(base64Encoded: Self.gif))
        try original.write(to: source)
        XCTAssertTrue(PhotoLibrarySaver.canSave(source))
        let identifier = try await PhotoLibrarySaver.save(source)
        let (asset, resource, returned) = try await readOriginal(identifier, type: .photo, directory: directory)
        XCTAssertEqual(resource.originalFilename, source.lastPathComponent)
        XCTAssertEqual(returned, original, "The original GIF resource, including every frame and delay, must be unchanged.")
        XCTAssertEqual(try Data(contentsOf: source), original, "Saving to Photos must not move or replace the downloaded file.")
        XCTAssertEqual(asset.pixelWidth, 16)
        XCTAssertEqual(asset.pixelHeight, 16)
        let image = try XCTUnwrap(CGImageSourceCreateWithData(returned as CFData, nil))
        XCTAssertEqual(CGImageSourceGetCount(image), 3)
        let durations = try (0..<3).map { index -> Double in
            let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(image, index, nil) as? [CFString: Any])
            let gif = try XCTUnwrap(properties[kCGImagePropertyGIFDictionary] as? [CFString: Any])
            return try XCTUnwrap(gif[kCGImagePropertyGIFDelayTime] as? NSNumber).doubleValue
        }
        XCTAssertEqual(durations[0], 0.1, accuracy: 0.001)
        XCTAssertEqual(durations[1], 0.2, accuracy: 0.001)
        XCTAssertEqual(durations[2], 0.3, accuracy: 0.001)
        report("photos-gif-original", [
            "bytes": original.count, "sha256": hash(original), "originalBytesPreserved": returned == original,
            "originalFilenamePreserved": resource.originalFilename == source.lastPathComponent,
            "frames": CGImageSourceGetCount(image), "frameDelays": durations, "sourceStillExists": true
        ])
    }

    func testMP4OriginalBytesFilenameDimensionsAndDurationSurvivePhotosImport() async throws {
        try await requireFixtureLibraryAccess()
        let fixture = try HLSNativeFixture()
        defer { fixture.cleanup() }
        let assembled = try await fixture.download()
        let source = fixture.directory.appendingPathComponent("Fixture Video 2026-10-30.mp4")
        try FileManager.default.copyItem(at: assembled, to: source)
        let original = try Data(contentsOf: source)
        let identifier = try await PhotoLibrarySaver.save(source)
        let (asset, resource, returned) = try await readOriginal(identifier, type: .video, directory: fixture.directory)
        XCTAssertEqual(resource.originalFilename, source.lastPathComponent)
        XCTAssertEqual(returned, original, "Photos must retain the entire original MP4 resource without transcoding.")
        XCTAssertEqual(try Data(contentsOf: source), original)
        XCTAssertEqual(asset.pixelWidth, 160)
        XCTAssertEqual(asset.pixelHeight, 90)
        XCTAssertEqual(asset.duration, 2, accuracy: 0.12)
        report("photos-video-original", [
            "bytes": original.count, "sha256": hash(original), "originalBytesPreserved": returned == original,
            "originalFilenamePreserved": resource.originalFilename == source.lastPathComponent,
            "width": asset.pixelWidth, "height": asset.pixelHeight, "duration": asset.duration,
            "sourceStillExists": true
        ])
    }

    func testUnsupportedRemoteAndCancelledSavesDoNotCommit() async throws {
        XCTAssertTrue(PhotoLibrarySaver.canSave(URL(string: "https://example.test/movie.mp4?signature=fixture")!))
        XCTAssertTrue(PhotoLibrarySaver.canSave(URL(string: "https://example.test/animation.GIF")!))
        XCTAssertFalse(PhotoLibrarySaver.canSave(URL(string: "https://example.test/movie.webm")!))
        XCTAssertFalse(PhotoLibrarySaver.canSave(URL(string: "https://example.test/master.m3u8")!))
        do {
            _ = try await PhotoLibrarySaver.save(URL(string: "https://example.test/movie.mp4")!)
            XCTFail("A remote address must not reach Photos.")
        } catch let error as PhotoLibrarySaveError {
            guard case .missingFile = error else { XCTFail("Expected missing local file error."); return }
        }

        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("Cancelled Fixture.gif")
        let bytes = try XCTUnwrap(Data(base64Encoded: Self.gif))
        try bytes.write(to: source)
        let operation = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await PhotoLibrarySaver.save(source)
        }
        do {
            _ = try await operation.value
            XCTFail("Cancellation before the save must be honored.")
        } catch is CancellationError {
            XCTAssertEqual(try Data(contentsOf: source), bytes)
        }
        report("photos-save-policy", ["remoteImportRejected": true, "cancelledBeforeCommit": true])
    }

    private func requireFixtureLibraryAccess() async throws {
        #if targetEnvironment(simulator)
        let environment = ProcessInfo.processInfo.environment
        let simulator = environment["SIMULATOR_UDID"] ?? ""
        let bundle = Bundle.main.bundleIdentifier ?? ""
        guard UUID(uuidString: simulator) != nil, bundle == "app.dylan.downloader" else {
            throw NSError(domain: "PhotosFixturePermissions", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "The Photos fixture must run in its expected simulator test host."])
        }
        var readStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        var addStatus = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        let requestedWhileRunning = readStatus != .authorized || addStatus != .authorized
        let request: [String: Any] = ["fixtureOnly": true, "simulatorUDID": simulator,
            "bundleIdentifier": bundle, "readWriteStatus": readStatus.rawValue, "addOnlyStatus": addStatus.rawValue]
        let data = try JSONSerialization.data(withJSONObject: request, options: [.sortedKeys])
        print("DYLAN_PHOTOS_FIXTURE_AUTH_REQUEST " + String(decoding: data, as: UTF8.self))
        if requestedWhileRunning {
            // The CI watcher grants full Photos access to this exact running
            // test host. It never edits TCC storage or widens production access.
            let deadline = Date().addingTimeInterval(45)
            repeat {
                try await Task.sleep(nanoseconds: 200_000_000)
                readStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
                addStatus = PHPhotoLibrary.authorizationStatus(for: .addOnly)
                if readStatus == .authorized && addStatus == .authorized { break }
            } while Date() < deadline
        }
        XCTAssertEqual(readStatus, .authorized, "The running disposable test host must have full Photos fixture access.")
        XCTAssertEqual(addStatus, .authorized, "Full Photos fixture access must also permit the production add-only save path.")
        guard readStatus == .authorized, addStatus == .authorized else {
            throw NSError(domain: "PhotosFixturePermissions", code: 1)
        }
        report("photos-fixture-authorization", ["readWriteStatus": readStatus.rawValue,
            "addOnlyStatus": addStatus.rawValue, "requestedWhileRunning": requestedWhileRunning])
        #else
        throw NSError(domain: "PhotosFixturePermissions", code: 2,
                      userInfo: [NSLocalizedDescriptionKey: "Photos fixtures require the disposable simulator."])
        #endif
    }

    private func fixtureDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("DylanPhotosFixture-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func readOriginal(_ identifier: String, type: PHAssetResourceType, directory: URL) async throws
        -> (PHAsset, PHAssetResource, Data) {
        let deadline = Date().addingTimeInterval(5)
        var created: PHAsset?
        repeat {
            created = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil).firstObject
            if created != nil { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        } while Date() < deadline
        let asset = try XCTUnwrap(created, "Only the newly created fixture identifier is fetched.")
        let resource = try XCTUnwrap(PHAssetResource.assetResources(for: asset).first { $0.type == type })
        let returned = directory.appendingPathComponent("readback-" + UUID().uuidString)
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = false
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHAssetResourceManager.default().writeData(for: resource, toFile: returned, options: options) { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            }
        }
        return (asset, resource, try Data(contentsOf: returned))
    }

    private func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func report(_ name: String, _ values: [String: Any]) {
        var report = values
        report["fixtureOnly"] = true
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]) {
            print("BROWSER_RUNTIME_REPORT " + name + " " + String(decoding: data, as: UTF8.self))
        }
    }

    // Three 16x16 solid-color frames, 0.1/0.2/0.3s, authored locally with Pillow.
    private static let gif = "R0lGODlhEAAQAIEAAP8AUAAAAAAAAAAAACH/C05FVFNDQVBFMi4wAwEAAAAh+QQICgAAACwAAAAAEAAQAAAIHQABCBxIsKDBgwgTKlzIsKHDhxAjSpxIsaLFgQEBACH5BAgUAAAALAAAAAAQABAAgQCq/wAAAAAAAAAAAAgdAAEIHEiwoMGDCBMqXMiwocOHECNKnEixosWBAQEAIfkECB4AAAAsAAAAABAAEACB/9IAAAAAAAAAAAAACB0AAQgcSLCgwYMIEypcyLChw4cQI0qcSLGixYEBAQA7"
}

