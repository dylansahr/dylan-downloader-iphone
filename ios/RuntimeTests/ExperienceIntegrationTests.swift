import XCTest
import UIKit
@testable import DylanDownloader

final class ExperienceIntegrationTests: XCTestCase {
    @MainActor
    func testAppQueueAssemblesTheSameHLSAndSavesToPhotos() async throws {
        let fixture = try HLSNativeFixture()
        defer { fixture.cleanup() }
        let directory = fixture.directory.appendingPathComponent("AppQueue")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HLSFixtureURLProtocol.self]
        let store = DownloadStore.fixtureStore(directory: directory, configuration: config)
        defer { store.fixtureClose() }
        let candidate = MediaCandidate(url: fixture.masterURL, title: "Synthetic app queue stream", kind: .stream,
            sourcePageURL: URL(string: "https://x.com/fixture/status/123456789"), hlsVariantURL: fixture.videoURL)
        store.enqueue(candidate)
        XCTAssertEqual(store.items.first?.candidate.hlsVariantURL, fixture.videoURL)
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(45)
        while clock.now < deadline {
            if store.items.first?.savedToPhotos == true || store.items.first?.status == .failed { break }
            store.resumePhotosSaves()
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        let item = try XCTUnwrap(store.items.first)
        XCTAssertEqual(item.status, .completed, item.error ?? "queue did not complete")
        XCTAssertEqual(item.savedToPhotos, true, item.error ?? "Photos did not complete")
        XCTAssertNil(store.fileURL(for: item))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("Downloads/" + item.id.uuidString).path))
        XCTAssertNotNil(item.measuredMetadata)
        print("BROWSER_RUNTIME_REPORT app-unified-hls-photos {\"fixtureOnly\":true,\"sharedHLSEngine\":true,\"photosSaved\":true,\"privateOriginalRemovedAfterSave\":true}")
    }

    @MainActor
    func testMainQueueRejectsUnsupportedBlobInsteadOfEnqueuingIt() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DownloadStore.fixtureStore(directory: directory, configuration: .ephemeral)
        defer { store.fixtureClose() }
        store.enqueue(MediaCandidate(url: URL(string: "blob:https://x.com/opaque")!, title: "Unsupported", kind: .stream))
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertNotNil(store.notice)
    }
}
