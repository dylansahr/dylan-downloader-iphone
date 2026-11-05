import XCTest
import Foundation
@testable import DylanDownloader

final class SafariRecoveryTests: XCTestCase {
    @MainActor
    func testObservedHLSPlayerSurvivesFailedPublicLookup() throws {
        let snapshot = try PageMediaDiscovery.parse(payload(
            state: "sourceAvailable", count: 1,
            rows: [["kind": "video", "url": "https://video.twimg.com/fixture/master.m3u8", "poster": ""]]))
        let model = MediaBrowserModel()
        model.receivePageSnapshot(snapshot, publicDiscoveryError: XPostDiscoveryError.noAttachments)
        XCTAssertTrue(model.showCandidates)
        XCTAssertNil(model.errorMessage)
        XCTAssertTrue(model.isXScan)
        XCTAssertEqual(model.candidates.count, 1)
        XCTAssertEqual(model.candidates.first?.kind, .stream)
        XCTAssertTrue(HLSDownloadPolicy.canDownload(try XCTUnwrap(model.candidates.first)))
        report("safari-discovery-recovery", ["fixtureOnly": true, "streamCandidatePreserved": true,
            "failedLookupDidNotErasePlayer": true, "observedPlayers": model.observedXVideoCount])
    }

    @MainActor
    func testPendingPlayerKeepsItsObservedStateWithoutInventingAFile() throws {
        let snapshot = try PageMediaDiscovery.parse(payload(state: "sourcePending", count: 1, rows: []))
        let model = MediaBrowserModel()
        model.receivePageSnapshot(snapshot, publicDiscoveryError: XPostDiscoveryError.unavailable)
        XCTAssertTrue(model.showCandidates)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.observedXVideoCount, 1)
        XCTAssertTrue(model.candidates.isEmpty)
        XCTAssertEqual(model.scanDescription, snapshot.explanation)
    }

    @MainActor
    func testEmptyPagePreservesAnActualRateLimit() throws {
        let snapshot = try PageMediaDiscovery.parse(payload(state: "none", count: 0, rows: []))
        let model = MediaBrowserModel()
        model.receivePageSnapshot(snapshot, publicDiscoveryError: XPostDiscoveryError.rateLimited)
        XCTAssertFalse(model.showCandidates)
        XCTAssertTrue(model.candidates.isEmpty)
        XCTAssertEqual(model.errorMessage, XPostDiscoveryError.rateLimited.localizedDescription)
    }

    @MainActor
    func testBlobPlayerIsVisibleWithoutBecomingHLSDownloadable() throws {
        let snapshot = try PageMediaDiscovery.parse(payload(
            state: "sourceAvailable", count: 1,
            rows: [["kind": "video", "url": "blob:https://x.com/fixture-player", "poster": ""]]))
        let model = MediaBrowserModel()
        model.receivePageSnapshot(snapshot, publicDiscoveryError: XPostDiscoveryError.noDirectVideo)
        XCTAssertTrue(model.showCandidates)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.candidates.first?.kind, .stream)
        XCTAssertFalse(HLSDownloadPolicy.canDownload(try XCTUnwrap(model.candidates.first)))
        XCTAssertEqual(model.scanDescription, snapshot.explanation)
    }

    func testMissingExtensionIsDifferentFromIncludedButVisibilityUnknown() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        XCTAssertEqual(SafariShareInstallation.status(pluginsDirectory: nil), .missing)
        XCTAssertEqual(SafariShareInstallation.status(pluginsDirectory: directory), .missing)
    }

    func testIncompleteExtensionIsNotReportedAsIncluded() throws {
        let fixture = try makeExtensionFixture(includeExecutable: false)
        defer { try? FileManager.default.removeItem(at: fixture) }
        XCTAssertEqual(SafariShareInstallation.status(pluginsDirectory: fixture), .incomplete)
    }

    func testIncludedShareBundleChecksItsResourcesWithoutInspectingIOSSettings() throws {
        let fixture = try makeExtensionFixture(includeExecutable: true)
        defer { try? FileManager.default.removeItem(at: fixture) }
        XCTAssertEqual(SafariShareInstallation.status(pluginsDirectory: fixture), .included)
        try FileManager.default.removeItem(at: fixture.appendingPathComponent("DylanDownloaderSafari.appex/SafariMedia.js"))
        XCTAssertEqual(SafariShareInstallation.status(pluginsDirectory: fixture), .incomplete)
        report("safari-extension-installation", ["fixtureOnly": true, "missingIncludedAndIncompleteDistinguished": true,
            "enabledShareDestinationsInspected": false])
    }

    @MainActor
    func testPhotosSaveStatePreventsRepeatedTapsAndRepeatedSuccess() async throws {
        let probe = PhotoSaveProbe()
        let state = DownloadPhotoSaveState(saveOperation: { url in try await probe.save(url) })
        let id = UUID(), another = UUID()
        let file = URL(fileURLWithPath: "/fixture/original.gif")
        state.save(id: id, url: file)
        state.save(id: id, url: file)
        state.save(id: another, url: file)
        try await waitUntil { await probe.count == 1 }
        XCTAssertEqual(state.savingID, id)
        await probe.finish(.success("fixture-asset"))
        try await waitUntil { state.savingID == nil }
        XCTAssertTrue(state.savedIDs.contains(id))
        state.save(id: id, url: file)
        let count = await probe.count
        XCTAssertEqual(count, 1)
        XCTAssertNil(state.errorMessage)
        report("photos-save-ui-state", ["fixtureOnly": true, "duplicateTapsSuppressed": true,
            "successRemembered": true, "photoLibraryAccessed": false])
    }

    @MainActor
    func testPhotosSaveFailureAllowsRetryAndLeavesTheSourceFileAvailable() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".gif")
        try Data("GIF89a-fixture".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let state = DownloadPhotoSaveState(saveOperation: { _ in throw PhotoSaveTestError.denied })
        let id = UUID()
        state.save(id: id, url: file)
        try await waitUntil { state.savingID == nil }
        XCTAssertFalse(state.savedIDs.contains(id))
        XCTAssertNotNil(state.errorMessage)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        state.save(id: id, url: file)
        XCTAssertEqual(state.savingID, id)
        XCTAssertNil(state.errorMessage)
        try await waitUntil { state.savingID == nil }
    }

    private func payload(state: String, count: Int, rows: [[String: Any]]) -> [String: Any] {
        ["version": 1, "pageURL": "https://x.com/fixture/status/1234567890123456789",
         "title": "Synthetic recovery fixture", "mode": "xPost", "postID": "1234567890123456789",
         "matchedPost": true, "items": rows, "capped": false, "xVideoState": state, "xVideoCount": count]
    }

    private func makeExtensionFixture(includeExecutable: Bool) throws -> URL {
        let plugins = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let bundle = plugins.appendingPathComponent("DylanDownloaderSafari.appex", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        let metadata: [String: Any] = ["CFBundleIdentifier": "test.dylan.share." + UUID().uuidString,
            "CFBundlePackageType": "XPC!", "CFBundleExecutable": "DylanDownloaderSafari",
            "NSExtension": ["NSExtensionPointIdentifier": "com.apple.share-services",
                "NSExtensionPrincipalClass": "DylanDownloaderSafari.ActionViewController",
                "NSExtensionAttributes": ["NSExtensionJavaScriptPreprocessingFile": "SafariMedia"]]]
        try PropertyListSerialization.data(fromPropertyList: metadata, format: .xml, options: 0)
            .write(to: bundle.appendingPathComponent("Info.plist"))
        try Data("// Synthetic scanner fixture".utf8).write(to: bundle.appendingPathComponent("SafariMedia.js"))
        if includeExecutable {
            try Data([0xCA, 0xFE]).write(to: bundle.appendingPathComponent("DylanDownloaderSafari"))
        }
        return plugins
    }

    @MainActor
    private func waitUntil(_ condition: () async -> Bool) async throws {
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            if await condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("The local recovery-state operation did not finish.")
    }

    private func report(_ name: String, _ values: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else { return }
        print("BROWSER_RUNTIME_REPORT \(name) \(json)")
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

private enum PhotoSaveTestError: LocalizedError {
    case denied
    var errorDescription: String? { "Photos access was denied in this synthetic fixture." }
}

private actor PhotoSaveProbe {
    private(set) var count = 0
    private var continuation: CheckedContinuation<String, Error>?
    func save(_ url: URL) async throws -> String {
        count += 1
        return try await withCheckedThrowingContinuation { continuation = $0 }
    }
    func finish(_ result: Result<String, Error>) {
        let pending = continuation
        continuation = nil
        pending?.resume(with: result)
    }
}
