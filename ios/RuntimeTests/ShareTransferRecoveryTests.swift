import AVFoundation
import ImageIO
import XCTest
import UIKit
import UniformTypeIdentifiers
@testable import DylanDownloader

/// Exercises the same extension transfer/controller sources compiled into
/// this test bundle. All requests are intercepted synthetic fixture traffic;
/// this does not claim that iOS's physical Share-sheet visibility was tested.
final class ShareTransferRecoveryTests: XCTestCase {
    @MainActor
    func testBackgroundWakeWaitsForShareToReleaseTheFinishedFile() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let inbox = try ShareDownloadInbox(group: "fixture", container: directory)
        let batchID = UUID()
        let batch = try ShareDownloadInbox.Batch(id: batchID, directory: inbox.directory.appendingPathComponent(batchID.uuidString))
        var owner = batch.claimSession()
        XCTAssertNotNil(owner)
        let candidate = MediaCandidate(url: URL(string: "https://media.example.com/handoff.gif")!,
                                       title: "Finished GIF", kind: .image)
        var item = DownloadItem(candidate: candidate, status: .completed)
        item.filename = "handoff.gif"
        item.autoSaveToPhotos = true
        item.downloadedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let folder = batch.disk.jobDirectory(item.id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try ShareTransferFixture.gif.write(to: folder.appendingPathComponent("handoff.gif"))
        try batch.disk.save([item])

        let store = DownloadStore.fixtureStore(directory: directory.appendingPathComponent("Private"),
                                               configuration: .ephemeral, shareInbox: inbox)
        defer { store.fixtureClose() }
        store.fixturePhotoContext = (active: false, canAdd: true, processing: false)
        var imports = 0
        var completions = 0
        store.fixtureSavePhoto = { url, date, mayRequestAccess in
            XCTAssertEqual(completions, 0)
            XCTAssertFalse(mayRequestAccess)
            XCTAssertEqual(date, item.downloadedAt)
            XCTAssertEqual(try Data(contentsOf: url), ShareTransferFixture.gif)
            imports += 1
        }
        store.handleBackgroundEvents(identifier: batch.identifier) { completions += 1 }
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertEqual(completions, 0)
        owner = nil
        try await waitUntil { completions == 1 }
        XCTAssertEqual(imports, 1)
        XCTAssertEqual(store.items.first?.savedToPhotos, true)
        XCTAssertTrue(inbox.batches().isEmpty)
        report("share-background-wake-handoff", ["waitedForShareOwner": true,
            "savedDuringBackgroundWake": true, "completedOnce": true, "originalBytesPreserved": true])
    }

    func testPhotosProcessingIdentifierMatchesTheInstalledDeclaration() {
        let original = "app.dylan.downloader.finish-downloads"
        let signedBundle = "app.dylan.downloader.fixture"
        let signed = signedBundle + ".finish-downloads"
        XCTAssertEqual(ShareDownloadInbox.processingIdentifier(bundleIdentifier: signedBundle, permitted: [signed, original]), signed)
        XCTAssertEqual(ShareDownloadInbox.processingIdentifier(bundleIdentifier: signedBundle, permitted: [original]), original)
        XCTAssertNil(ShareDownloadInbox.processingIdentifier(bundleIdentifier: signedBundle, permitted: [signedBundle + ".*"]))
        report("share-background-processing-identifier", ["prefersInstalledBundleDeclaration": true,
            "acceptsExplicitOriginalDeclaration": true, "requiresExplicitProcessingIdentifier": true])
    }

    @MainActor
    func testShareSummarizesRepeatedMemoryWarningsBeforeClosing() async throws {
        let controller = ActionViewController()
        let ending = ShareRequestEndingContext()
        controller.fixtureSharedItems = []
        controller.fixtureEndingContext = ending
        var entries = [String]()
        controller.fixtureRecordMemoryWarning = { entries.append($0) }
        controller.loadViewIfNeeded()
        for _ in 0..<200 { controller.didReceiveMemoryWarning() }
        XCTAssertEqual(entries, ["The Share extension received a memory warning during loading"])
        try button("SafariDownloadClose", in: controller.view).sendActions(for: .touchUpInside)
        XCTAssertEqual(entries, ["The Share extension received a memory warning during loading",
            "Repeated Share memory warnings during loading · 200 total"])
        XCTAssertEqual(ending.completions, 1)
        report("share-memory-warning-burst", ["receivedWarnings": 200,
            "recordsWritten": 2, "firstWarningRecordedImmediately": true, "totalReportedOnClose": true])
    }

    @MainActor
    func testShareQueuesAnOriginalAndClosesBeforeItFinishes() async throws {
        let response = SharePhotoResponseGate()
        let png = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32)).image { drawing in
            UIColor.red.setFill()
            drawing.cgContext.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        }.pngData())
        let fixture = try ShareTransferFixture(responses: [.heldPhoto(png, gate: response)], isPhoto: true)
        defer { fixture.cleanup() }
        defer { response.release() }
        let inbox = try ShareDownloadInbox(group: "fixture", container: fixture.directory)
        let controller = fixture.controller()
        let ending = ShareRequestEndingContext()
        controller.fixtureEndingContext = ending
        controller.fixtureQueueBackground = { candidates, output in
            XCTAssertEqual(candidates.map(\.url), [fixture.url])
            XCTAssertEqual(output, .original)
            try inbox.enqueue(candidates, output: output, configuration: fixture.configuration())
        }

        controller.loadViewIfNeeded()
        let background = try button("SafariDownloadInBackground", in: controller.view)
        try await waitUntil { !background.isHidden && background.isEnabled }
        XCTAssertTrue(try button("SafariCopyBackgroundLink", in: controller.view).isHidden)
        background.sendActions(for: .touchUpInside)
        try await waitUntil { fixture.requestCount == 1 && ending.completions == 1 }
        let batch = try XCTUnwrap(inbox.batches().first)
        let active = try XCTUnwrap(batch.disk.load().first)
        XCTAssertEqual(active.status, .downloading)
        XCTAssertNil(active.downloadedAt)
        XCTAssertTrue(fixture.credentialFree)

        let releasedAt = Date()
        response.release()
        try await waitUntil { (try? batch.disk.load().first?.status) == .completed }
        let saved = try XCTUnwrap(batch.disk.load().first)
        let downloadedAt = try XCTUnwrap(saved.downloadedAt)
        XCTAssertGreaterThanOrEqual(downloadedAt, releasedAt)
        XCTAssertEqual(saved.autoSaveToPhotos, true)

        let privateDirectory = fixture.directory.appendingPathComponent("PrivateQueue")
        let store = DownloadStore.fixtureStore(directory: privateDirectory, configuration: .ephemeral, shareInbox: inbox)
        defer { store.fixtureClose() }
        var photoImports = 0
        var eventsCompleted = 0
        var finishPhotoImport: CheckedContinuation<Void, Never>?
        defer { finishPhotoImport?.resume() }
        store.fixtureSavePhoto = { file, timestamp, _ in
            photoImports += 1
            XCTAssertEqual(timestamp, downloadedAt)
            XCTAssertEqual(try Data(contentsOf: file), png)
            await withCheckedContinuation { finishPhotoImport = $0 }
        }
        store.handleBackgroundEvents(identifier: batch.identifier) { [weak store] in
            XCTAssertEqual(store?.items.first?.savedToPhotos, true)
            eventsCompleted += 1
        }
        try await waitUntil { finishPhotoImport != nil }
        XCTAssertEqual(eventsCompleted, 0, "The app must keep the download wake until the Photos import returns.")
        store.resumePendingWork()
        XCTAssertEqual(ending.completions, 1)
        XCTAssertEqual(store.items.map(\.id), [active.id])
        let imported = try XCTUnwrap(store.items.first)
        XCTAssertEqual(imported.downloadedAt, downloadedAt)
        let privateFile = try XCTUnwrap(store.fileURL(for: imported))
        XCTAssertEqual(try Data(contentsOf: privateFile), png)
        XCTAssertTrue(inbox.batches().isEmpty)
        XCTAssertEqual(store.pendingShareDownloads, 0)
        finishPhotoImport?.resume()
        finishPhotoImport = nil
        try await waitUntil { eventsCompleted == 1 }
        XCTAssertEqual(photoImports, 1)
        XCTAssertEqual(store.items.first?.savedToPhotos, true)
        XCTAssertNil(store.fileURL(for: imported))
        report("share-direct-background-download", ["closedBeforeResponse": true,
            "originalBytesPreserved": true, "downloadTimePreserved": true,
            "importedOnce": true, "credentialFree": true, "photosSavedBeforeEventCompletion": true,
            "physicalDeviceTested": false])
    }

    @MainActor
    func testShareRecoveryImportsCommittedBytesAndMarksMissingTaskInterrupted() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let inbox = try ShareDownloadInbox(group: "fixture", container: directory)
        let id = UUID()
        let batch = try ShareDownloadInbox.Batch(id: id, directory: inbox.directory.appendingPathComponent(id.uuidString))
        var owner = batch.claimSession()
        XCTAssertNotNil(owner)
        XCTAssertNil(batch.claimSession())
        let candidate = MediaCandidate(url: URL(string: "https://media.example.com/original.gif")!,
                                       title: "Fixture GIF", kind: .image)
        let finished = DownloadItem(candidate: candidate, status: .downloading, taskIdentifier: 1)
        let missing = DownloadItem(candidate: candidate, status: .downloading, receivedBytes: 14, taskIdentifier: 2)
        try batch.disk.save([finished, missing])
        let completedFolder = batch.disk.jobDirectory(finished.id)
        try FileManager.default.createDirectory(at: completedFolder, withIntermediateDirectories: true)
        try ShareTransferFixture.gif.write(to: completedFolder.appendingPathComponent("original.gif"))

        let store = DownloadStore.fixtureStore(directory: directory.appendingPathComponent("Private"), configuration: .ephemeral, shareInbox: inbox)
        defer { store.fixtureClose() }
        store.resumePendingWork(recoverShareSessions: true)
        XCTAssertEqual(store.activeDownloadCount, 0)
        XCTAssertEqual(store.pendingShareDownloads, 2)
        XCTAssertTrue(store.items.isEmpty)
        owner = nil
        store.resumePendingWork(recoverShareSessions: true)
        try await waitUntil { store.items.count == 2 }
        let recovered = try XCTUnwrap(store.items.first { $0.id == finished.id })
        XCTAssertEqual(recovered.status, .completed)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(store.fileURL(for: recovered))), ShareTransferFixture.gif)
        let failed = try XCTUnwrap(store.items.first { $0.id == missing.id })
        XCTAssertEqual(failed.status, .failed)
        XCTAssertEqual(failed.error, DownloaderError.interrupted.localizedDescription)
        XCTAssertEqual(store.activeDownloadCount, 0)
        XCTAssertEqual(store.pendingShareDownloads, 0)
        XCTAssertTrue(inbox.batches().isEmpty)
        report("share-background-reconciliation", ["respectedExtensionOwner": true,
            "pendingWasNotActive": true, "recoveredCompletedFile": true,
            "missingTaskBecameRetryable": true, "noStaleBadge": true])
    }

    @MainActor
    func testShareBackgroundGIFAndVideoPlusGIFSaveWithNoForeground() async throws {
        let fixture = try HLSNativeFixture()
        defer { fixture.cleanup() }
        let original = try Data(contentsOf: await fixture.download())
        let identifier = UUID().uuidString
        defer { HLSFixtureURLProtocol.remove(identifier: identifier) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HLSFixtureURLProtocol.self]
        let url = URL(string: "https://media.example.com/\(identifier)/video.mp4")!
        HLSFixtureURLProtocol.register(.data(original, status: 200, headers: ["Content-Type": "video/mp4"]), for: url)
        let post = URL(string: "https://x.com/fixture/status/123456789")!
        let details = XPostDetails(postID: "123456789", displayName: "Fixture Author", handle: "fixture", caption: "Background card")
        let candidate = MediaCandidate(url: url, title: "Fixture video", kind: .video, sourcePageURL: post, xPostDetails: details)
        for output in [ShareDownloadInbox.Output.gif, .videoAndGIF, .postDetails, .postDetailsGIF, .postDetailsVideoAndGIF] {
            let folder = fixture.directory.appendingPathComponent(UUID().uuidString)
            let inbox = try ShareDownloadInbox(group: "fixture", container: folder)
            let checkEarlySave: ((URL, Date?) async throws -> Void)?
            if output.includesPostDetails {
                checkEarlySave = { _, _ in XCTFail("A post-details job saved the undecorated original.") }
            } else {
                checkEarlySave = nil
            }
            try inbox.enqueue([candidate], output: output, configuration: config, saveOriginalInShare: checkEarlySave)
            let batch = try XCTUnwrap(inbox.batches().first)
            try await waitUntil { (try? batch.disk.load().first?.status) == .completed }
            let saved = try XCTUnwrap(batch.disk.load().first)
            XCTAssertEqual(saved.convertToGIF == true, output.includesGIF)
            XCTAssertEqual(saved.saveOriginalWithGIF == true, output.savesVideoWithGIF)
            XCTAssertEqual(saved.includeXPostDetails == true, output.includesPostDetails)

            let store = DownloadStore.fixtureStore(directory: folder.appendingPathComponent("Private"), configuration: .ephemeral, shareInbox: inbox)
            defer { store.fixtureClose() }
            store.fixturePhotoContext = (active: false, canAdd: true, processing: false)
            var imports: [String] = []
            var failFirstGIF = output == .postDetailsVideoAndGIF
            store.fixtureSavePhoto = { file, timestamp, mayRequestAccess in
                XCTAssertFalse(mayRequestAccess)
                XCTAssertEqual(timestamp, saved.downloadedAt)
                if output.includesPostDetails { XCTAssertTrue(file.lastPathComponent.hasPrefix("Kimiko-X-123456789")) }
                if file.pathExtension == "mp4" {
                    if output.includesPostDetails {
                        let asset = AVURLAsset(url: file)
                        let tracks = try await asset.loadTracks(withMediaType: .video)
                        let track = try XCTUnwrap(tracks.first)
                        let size = try await track.load(.naturalSize)
                        XCTAssertEqual(size.width, 720)
                        XCTAssertGreaterThan(size.height, 540)
                        XCTAssertNotEqual(try Data(contentsOf: file), original)
                    } else {
                        XCTAssertEqual(try Data(contentsOf: file), original)
                    }
                } else {
                    let source = try XCTUnwrap(CGImageSourceCreateWithURL(file as CFURL, nil))
                    XCTAssertEqual(CGImageSourceGetCount(source), 24)
                    let frame = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
                    XCTAssertEqual(frame.width, output.includesPostDetails ? 720 : 160)
                    if failFirstGIF {
                        failFirstGIF = false
                        throw NSError(domain: "Fixture Photos failure", code: 1)
                    }
                }
                imports.append(file.pathExtension)
            }
            var deliveryFinished = false
            store.handleBackgroundEvents(identifier: batch.identifier) { deliveryFinished = true }
            try await waitUntil { deliveryFinished && store.items.first?.awaitingPhotosSave == true }
            XCTAssertEqual(imports, output == .videoAndGIF ? ["mp4"] : [])
            let item = try XCTUnwrap(store.items.first)
            let source = try XCTUnwrap(store.fileURL(for: item))
            let oldWork = source.deletingLastPathComponent().appendingPathComponent("GIF-Conversion")
            try FileManager.default.createDirectory(at: oldWork, withIntermediateDirectories: true)
            try Data("partial GIF from an interrupted worker".utf8)
                .write(to: oldWork.appendingPathComponent("video.gif"))
            store.fixturePhotoContext = (active: false, canAdd: true, processing: true)
            store.resumePendingWork()
            if output == .postDetailsVideoAndGIF {
                try await waitUntil { store.items.first?.error != nil && store.savingPhotoID == nil }
                XCTAssertEqual(imports, ["mp4"])
                store.saveWithXPostDetails(item.id)
            }
            try await waitUntil { store.items.first?.savedToPhotos == true }
            XCTAssertEqual(imports, output.savesVideoWithGIF ? ["mp4", "gif"] : output.includesGIF ? ["gif"] : ["mp4"])
            XCTAssertFalse(FileManager.default.fileExists(atPath: oldWork.path))
            XCTAssertNil(store.fileURL(for: item))
        }

        let literal = URL(string: "https://media.example.com/\(identifier)/original.gif")!
        HLSFixtureURLProtocol.register(.data(ShareTransferFixture.gif, status: 200, headers: ["Content-Type": "image/gif"]), for: literal)
        let inbox = try ShareDownloadInbox(group: "fixture", container: fixture.directory.appendingPathComponent("ExtensionPhotos"))
        var extensionImports = 0
        try inbox.enqueue([MediaCandidate(url: literal, title: "Original GIF", kind: .image)], output: .gif, configuration: config,
                          saveOriginalInShare: { file, _ in
            XCTAssertEqual(try Data(contentsOf: file), ShareTransferFixture.gif)
            extensionImports += 1
        })
        let originalBatch = try XCTUnwrap(inbox.batches().first)
        try await waitUntil { (try? originalBatch.disk.load().first?.savedToPhotos) == true }
        let store = DownloadStore.fixtureStore(directory: fixture.directory.appendingPathComponent("ImportedPhotos"),
                                               configuration: .ephemeral, shareInbox: inbox)
        defer { store.fixtureClose() }
        store.fixtureSavePhoto = { _, _, _ in XCTFail("The already-saved original must not be imported twice.") }
        store.resumePendingWork(recoverShareSessions: true)
        XCTAssertEqual(store.items.first?.savedToPhotos, true)
        XCTAssertEqual(extensionImports, 1)
        XCTAssertTrue(inbox.batches().isEmpty)
        report("share-background-gif-processing", ["gifOnly": true, "videoAndGIF": true,
            "videoSavedDuringTransferWake": true, "conversionDeferredToProcessingWindow": true,
            "gifFrames": 24, "recoveredPartialOutput": true, "originalVideoSavedOnce": true,
            "originalGIFSavedByExtension": true, "originalGIFBytesPreserved": true,
            "postDetailsFormats": 3, "postDetailsCanvasVerified": true, "postDetailsGIFRetriedWithoutSavingVideoTwice": true,
            "physicalDeviceTested": false])
    }

    @MainActor
    func testAutoCloseWaitsForSaveSuccessAndLeavesFailuresOpenForRetry() async throws {
        let fixture = try ShareTransferFixture(responses: [.reply(200)])
        defer { fixture.cleanup() }
        let controller = fixture.controller()
        controller.fixtureDisableAutomaticPhotoSave = false
        let context = ShareRequestEndingContext()
        controller.fixtureEndingContext = context
        var fail = true
        var releaseSave: CheckedContinuation<Void, Never>?
        defer { releaseSave?.resume() }
        controller.fixtureSaveOriginal = { url in
            XCTAssertEqual(try Data(contentsOf: url), ShareTransferFixture.gif)
            if fail { throw NSError(domain: "Controlled Photos save failure", code: 1) }
            await withCheckedContinuation { releaseSave = $0 }
            return "saved-fixture"
        }
        controller.loadViewIfNeeded()
        let choice = try await waitForChoice(controller)
        if !choice.accessibilityTraits.contains(.selected) { choice.sendActions(for: .touchUpInside) }
        XCTAssertTrue(choice.accessibilityTraits.contains(.selected))
        let primary = try button("SafariDownloadPrimary", in: controller.view)
        XCTAssertTrue(primary.isEnabled)
        primary.sendActions(for: .touchUpInside)
        try await waitUntil { primary.configuration?.title == "Save original to Photos" && primary.isEnabled }
        XCTAssertEqual(context.completions, 0, "A failed save must leave the menu open.")
        fail = false
        XCTAssertTrue(primary.isEnabled)
        primary.sendActions(for: .touchUpInside)
        try await waitUntil { releaseSave != nil }
        XCTAssertEqual(context.completions, 0, "A pending save must leave the menu open.")
        releaseSave?.resume()
        releaseSave = nil
        try await waitUntil { context.completions == 1 }
        XCTAssertEqual(controller.fixtureSavedPhotoIdentifiers, ["saved-fixture"])
        XCTAssertFalse(primary.isEnabled)
        try button("SafariDownloadClose", in: controller.view).sendActions(for: .touchUpInside)
        XCTAssertEqual(context.completions, 1)
        XCTAssertTrue(fixture.isEmpty)
        report("share-auto-close-after-save", ["failureKeptOpen": true, "pendingKeptOpen": true,
            "successClosedOnce": true, "temporaryMediaRemoved": true])
    }

    @MainActor
    func testFailedTransferReleasesItsSessionAndTheNextTransferPreservesOriginalBytes() async throws {
        let fixture = try ShareTransferFixture(responses: [.reply(503), .reply(200)])
        defer { fixture.cleanup() }
        let candidate = fixture.candidate
        let firstDone = expectation(description: "First transfer reports failure once")
        firstDone.assertForOverFulfill = true
        let firstResult = ShareTransferResults()
        var first: SafariDownloadTransfer? = try SafariDownloadTransfer(candidate: candidate,
            configuration: fixture.configuration(), temporaryDirectory: fixture.directory,
            progress: { _, _ in }, completion: { result in firstResult.append(result); firstDone.fulfill() })
        weak var released = first
        first?.start()
        await fulfillment(of: [firstDone], timeout: 5)
        guard case .failure(let error) = try XCTUnwrap(firstResult.values.first) else {
            XCTFail("The first fixture response must fail."); return
        }
        guard case DownloaderError.httpStatus(503) = error else { XCTFail("Unexpected fixture failure: \(error)"); return }
        first?.cancel()
        first = nil
        try await waitUntil { released == nil && fixture.isEmpty }
        XCTAssertEqual(firstResult.values.count, 1)

        let secondDone = expectation(description: "A new transfer completes once")
        secondDone.assertForOverFulfill = true
        let secondResult = ShareTransferResults()
        let second = try SafariDownloadTransfer(candidate: candidate,
            configuration: fixture.configuration(), temporaryDirectory: fixture.directory,
            progress: { _, _ in }, completion: { result in secondResult.append(result); secondDone.fulfill() })
        second.start()
        await fulfillment(of: [secondDone], timeout: 5)
        let file = try XCTUnwrap(secondResult.values.first).get()
        XCTAssertEqual(try Data(contentsOf: file.url), ShareTransferFixture.gif)
        XCTAssertEqual(file.byteCount, Int64(ShareTransferFixture.gif.count))
        XCTAssertEqual(file.url.lastPathComponent, "original.gif")
        XCTAssertEqual(secondResult.values.count, 1)
        second.cleanup()
        second.cleanup()
        XCTAssertTrue(fixture.isEmpty)
        XCTAssertEqual(fixture.requestCount, 2)
        XCTAssertTrue(fixture.credentialFree)
        report("share-transfer-recovery", ["failureReleased": true, "nextOriginalBytesPreserved": true,
            "completionCounts": [firstResult.values.count, secondResult.values.count], "credentialFree": true])
    }

    @MainActor
    func testXPhotoTransfersChooseOriginalAndOnlyRetryMissingVariants() async throws {
        let fixture = try ShareTransferFixture(responses: [])
        defer { fixture.cleanup() }
        let path = "https://pbs.twimg.com/media/" + UUID().uuidString
        let original = URL(string: path + "?format=png&name=orig")!
        let listed = URL(string: path + "?format=png&name=small")!
        let candidate = MediaCandidate(url: listed, title: "Photo", kind: .image,
            sourcePageURL: URL(string: "https://x.com/fixture/status/123456789"), mimeType: "image/png")
        let sizes = [CGSize(width: 64, height: 64), CGSize(width: 8, height: 8)]
        let bytes = try sizes.map { size in
            try XCTUnwrap(UIGraphicsImageRenderer(size: size).image { context in
                UIColor.red.setFill()
                context.cgContext.fill(CGRect(origin: .zero, size: size))
            }.pngData())
        }
        defer { ShareRecoveryURLProtocol.remove(original); ShareRecoveryURLProtocol.remove(listed) }
        for status in [200, 404, 403] {
            ShareRecoveryURLProtocol.register([.photo(bytes[0], status: status)], url: original)
            ShareRecoveryURLProtocol.register([.photo(bytes[1], status: 200)], url: listed)
            let done = expectation(description: "Share photo request completes once for HTTP \(status)")
            let results = ShareTransferResults()
            let transfer = try SafariDownloadTransfer(candidate: candidate,
                configuration: fixture.configuration(), temporaryDirectory: fixture.directory,
                progress: { _, _ in }, completion: { result in results.append(result); done.fulfill() })
            defer { transfer.cleanup() }
            transfer.start()
            await fulfillment(of: [done], timeout: 5)
            let result = try XCTUnwrap(results.values.first)
            if status == 403 {
                guard case .failure(let error) = result,
                      case .authenticationRequired? = error as? DownloaderError else {
                    XCTFail("X refused access to this version."); return
                }
            } else {
                XCTAssertEqual(try Data(contentsOf: result.get().url), bytes[status == 200 ? 0 : 1])
            }
            XCTAssertEqual(ShareRecoveryURLProtocol.requests(for: original).count, 1)
            XCTAssertEqual(ShareRecoveryURLProtocol.requests(for: listed).count, status == 404 ? 1 : 0)
            XCTAssertEqual(results.values.count, 1)
        }

        ShareRecoveryURLProtocol.register([.photo(bytes[0], status: 410)], url: original)
        ShareRecoveryURLProtocol.register([.photo(bytes[1], status: 200)], url: listed)
        let queueDirectory = fixture.directory.appendingPathComponent("XPhotoQueue")
        let store = DownloadStore.fixtureStore(directory: queueDirectory, configuration: fixture.configuration())
        defer { store.fixtureClose() }
        store.enqueue(candidate)
        try await waitUntil { store.items.first?.status == .completed || store.items.first?.status == .failed }
        let item = try XCTUnwrap(store.items.first)
        XCTAssertEqual(item.status, .completed, item.error ?? "X photo transfer did not complete")
        XCTAssertEqual(item.candidate.url, listed)
        XCTAssertEqual(item.useListedXPhoto, true)
        XCTAssertEqual(item.receivedBytes, Int64(bytes[1].count))
        XCTAssertEqual(ShareRecoveryURLProtocol.requests(for: original).count, 1)
        XCTAssertEqual(ShareRecoveryURLProtocol.requests(for: listed).count, 1)
        report("x-photo-original-transfer", ["originalBytesPreserved": true, "missingOriginalRetriedOnce": true,
            "noRetryWhenAccessDenied": true, "appAndShareUseSamePolicy": true])
    }

    @MainActor
    func testClosingTheShareControllerCancelsItsTransferAndKeepsTheClosedState() async throws {
        let started = expectation(description: "Fixture transfer started")
        let stopped = expectation(description: "Closing the extension stopped its active request")
        let fixture = try ShareTransferFixture(responses: [.stall(started, stopped)])
        defer { fixture.cleanup() }
        var controller: ActionViewController? = fixture.controller()
        var copied: URL?
        controller?.fixtureCopyBackgroundLink = { copied = $0 }
        weak var released = controller
        controller?.loadViewIfNeeded()
        let view = try XCTUnwrap(controller?.view)
        try await waitUntil { (try? self.button("SafariMediaChoice0", in: view)) != nil }
        let choice = try button("SafariMediaChoice0", in: view)
        try await waitUntil { !choice.isHidden && choice.isEnabled }
        if !choice.accessibilityTraits.contains(.selected) { choice.sendActions(for: .touchUpInside) }
        XCTAssertTrue(choice.accessibilityTraits.contains(.selected))
        let primary = try button("SafariDownloadPrimary", in: view)
        XCTAssertTrue(primary.isEnabled)
        primary.sendActions(for: .touchUpInside)
        await fulfillment(of: [started], timeout: 5)
        let handoff = try button("SafariCopyBackgroundLink", in: view)
        XCTAssertFalse(handoff.isHidden)
        handoff.sendActions(for: .touchUpInside)
        XCTAssertEqual(copied?.absoluteString, "https://example.test/watch")
        let close = try button("SafariDownloadClose", in: view)
        close.sendActions(for: .touchUpInside)
        await fulfillment(of: [stopped], timeout: 5)
        XCTAssertFalse(primary.isEnabled)
        XCTAssertFalse(close.isEnabled)
        XCTAssertTrue(fixture.isEmpty)
        controller = nil
        try await waitUntil { released == nil }
        report("share-extension-cancel", ["requestStopped": true, "temporaryFilesRemoved": true,
            "closedUIStayedClosed": true, "physicalShareSheetVisibilityTested": false])
    }

    @MainActor
    func testFailedDownloadCanRetryInTheSameShareControllerWithoutRepeatingLookupOrSavingPhotos() async throws {
        let fixture = try ShareTransferFixture(responses: [.reply(503), .reply(200)])
        defer { fixture.cleanup() }
        var controller: ActionViewController? = fixture.controller()
        weak var released = controller
        controller?.loadViewIfNeeded()
        let view = try XCTUnwrap(controller?.view)
        try await waitUntil { (try? self.button("SafariMediaChoice0", in: view)) != nil }
        let choice = try button("SafariMediaChoice0", in: view)
        try await waitUntil { !choice.isHidden && choice.isEnabled }
        if !choice.accessibilityTraits.contains(.selected) { choice.sendActions(for: .touchUpInside) }
        XCTAssertTrue(choice.accessibilityTraits.contains(.selected))
        let primary = try button("SafariDownloadPrimary", in: view)
        primary.sendActions(for: .touchUpInside)
        try await waitUntil { primary.configuration?.title == "Try download again" && primary.isEnabled }
        XCTAssertTrue(fixture.isEmpty)
        XCTAssertEqual(fixture.requestCount, 1)
        primary.sendActions(for: .touchUpInside)
        try await waitUntil { primary.configuration?.title == "Save original to Photos" && primary.isEnabled }
        XCTAssertEqual(fixture.requestCount, 2)
        XCTAssertEqual(fixture.inputReadCount, 1)
        XCTAssertNil(try? button("SafariSaveToFiles", in: view), "Photos-only should have no Files action")
        let directories = try FileManager.default.contentsOfDirectory(at: fixture.directory, includingPropertiesForKeys: nil)
        XCTAssertEqual(directories.count, 1)
        let file = try XCTUnwrap(directories.first).appendingPathComponent("original.gif")
        XCTAssertEqual(try Data(contentsOf: file), ShareTransferFixture.gif)
        controller = nil
        try await waitUntil { released == nil && fixture.isEmpty }
        report("share-extension-retry", ["freshTransferAfterFailure": true, "requestCount": 2,
            "inputReadCount": 1, "filesDestinationRemoved": true, "originalBytesPreserved": true,
            "physicalShareSheetVisibilityTested": false])
    }

    @MainActor
    func testClosingEmptySharesCompletesTheHostOnceWithoutReportingAPhotosSave() async throws {
        for _ in 0..<2 {
            let context = ShareRequestEndingContext()
            let item = NSExtensionItem()
            item.attachments = [NSItemProvider(item: URL(string: "https://example.test/watch")! as NSURL,
                                               typeIdentifier: UTType.url.identifier)]
            var controller: ActionViewController? = ActionViewController()
            weak var released = controller
            controller?.fixtureSharedItems = [item]
            controller?.fixtureEndingContext = context
            controller?.fixtureSharedLinkLookup = { url in
                PageMediaResult(pageURL: url, candidates: [], mode: .generic,
                                explanation: "Controlled empty page", capped: false)
            }
            controller?.loadViewIfNeeded()
            let view = try XCTUnwrap(controller?.view)
            let primary = try button("SafariDownloadPrimary", in: view)
            try await waitUntil { primary.isEnabled }
            let close = try button("SafariDownloadClose", in: view)
            close.sendActions(for: .touchUpInside)
            close.sendActions(for: .touchUpInside)
            XCTAssertEqual(context.completions, 1)
            XCTAssertTrue(context.cancellationErrors.isEmpty)
            controller = nil
            try await waitUntil { released == nil }
        }
        report("share-empty-close-complete", ["freshInvocations": 2, "completedOncePerInvocation": true,
            "photosSavesClaimed": 0, "controllersReleased": true,
            "physicalSafariShareSheetTested": false])
    }

    @MainActor
    func testBatchFailureRetriesOnlyTheUnsavedOriginal() async throws {
        let first = try ShareTransferFixture(responses: [.reply(200)])
        let second = try ShareTransferFixture(responses: [.reply(503), .reply(200)])
        defer { first.cleanup(); second.cleanup() }
        let controller = batchController([first, second])
        var saves = 0
        controller.fixtureSaveOriginal = { file in
            XCTAssertEqual(try Data(contentsOf: file), ShareTransferFixture.gif)
            saves += 1
            return UUID().uuidString
        }
        controller.loadViewIfNeeded()
        let all = try button("SafariSelectAll", in: controller.view)
        try await waitUntil { !all.isHidden && all.isEnabled }
        all.sendActions(for: .touchUpInside)
        controller.fixtureChooseFormat(.automatic)
        let primary = try button("SafariDownloadPrimary", in: controller.view)
        try await waitUntil { primary.configuration?.title == "Try download again" && primary.isEnabled }
        XCTAssertEqual(saves, 1)
        XCTAssertEqual(first.requestCount, 1)
        XCTAssertEqual(second.requestCount, 1)
        primary.sendActions(for: .touchUpInside)
        let close = try button("SafariDownloadClose", in: controller.view)
        try await waitUntil { close.configuration?.title == "Done" }
        XCTAssertEqual(saves, 2)
        XCTAssertEqual(first.requestCount, 1, "Retry must not download or save the first original again.")
        XCTAssertEqual(second.requestCount, 2)
        XCTAssertTrue(first.isEmpty)
        report("share-batch-retry", ["savedItems": 2, "firstRequests": 1, "secondRequests": 2,
            "alreadySavedNotRepeated": true])
    }

    @MainActor
    func testPhotoBatchDownloadsInParallelAndReusesCompletedDownloadsAfterRetry() async throws {
        let bytes = try (1...5).map { number in
            let size = CGSize(width: number * 16, height: 16)
            return try XCTUnwrap(UIGraphicsImageRenderer(size: size).image { drawing in
                UIColor.red.setFill()
                drawing.cgContext.fill(CGRect(origin: .zero, size: size))
            }.pngData())
        }
        let firstResponse = SharePhotoResponseGate()
        let fixtures = try [
            ShareTransferFixture(responses: [.heldPhoto(bytes[0], gate: firstResponse)], isPhoto: true),
            ShareTransferFixture(responses: [.photo(bytes[1], status: 503), .photo(bytes[1], status: 200)], isPhoto: true),
            ShareTransferFixture(responses: [.photo(bytes[2], status: 200)], isPhoto: true),
            ShareTransferFixture(responses: [.photo(bytes[3], status: 200)], isPhoto: true),
            ShareTransferFixture(responses: [.photo(bytes[4], status: 200)], isPhoto: true)
        ]
        defer { fixtures.forEach { $0.cleanup() } }
        let controller = batchController(fixtures)
        let ending = ShareRequestEndingContext()
        controller.fixtureEndingContext = ending
        var saves: [Data] = []
        controller.fixtureSaveOriginal = { url in
            if saves.isEmpty {
                try await self.waitUntil { fixtures[3].requestCount == 1 }
                XCTAssertEqual(fixtures[4].requestCount, 0)
            }
            saves.append(try Data(contentsOf: url))
            return UUID().uuidString
        }
        controller.loadViewIfNeeded()
        let all = try button("SafariSelectAll", in: controller.view)
        try await waitUntil { !all.isHidden && all.isEnabled }
        all.sendActions(for: .touchUpInside)
        controller.fixtureChooseFormat(.automatic)
        try await waitUntil { fixtures.prefix(3).allSatisfy { $0.requestCount == 1 } }
        XCTAssertEqual(fixtures.map(\.requestCount), [1, 1, 1, 0, 0])
        XCTAssertTrue(saves.isEmpty)
        firstResponse.release()
        let retry = try button("SafariDownloadPrimary", in: controller.view)
        try await waitUntil { retry.configuration?.title == "Try download again" && retry.isEnabled }
        XCTAssertEqual(saves, [bytes[0]])
        XCTAssertEqual(ending.completions, 0)
        retry.sendActions(for: .touchUpInside)
        try await waitUntil { ending.completions == 1 }
        XCTAssertEqual(saves, bytes)
        XCTAssertEqual(fixtures.map(\.requestCount), [1, 2, 1, 1, 1])
        XCTAssertTrue(fixtures[0].isEmpty)
        report("share-parallel-photo-batch", ["initialConcurrentDownloads": 3, "photosSavedInOrder": true,
            "completedDownloadsReused": true, "closedAfterAllSaves": true, "refilledDuringSave": true])
    }

    @MainActor
    func testClosingSelectedPhotoBatchStopsEveryInFlightRequest() async throws {
        let started = expectation(description: "All selected photo requests started")
        let stopped = expectation(description: "All selected photo requests stopped")
        started.expectedFulfillmentCount = 3
        stopped.expectedFulfillmentCount = 3
        let fixtures = try (1...4).map { _ in
            try ShareTransferFixture(responses: [.stall(started, stopped)], isPhoto: true)
        }
        defer { fixtures.forEach { $0.cleanup() } }
        let controller = batchController(fixtures)
        let ending = ShareRequestEndingContext()
        controller.fixtureEndingContext = ending
        controller.loadViewIfNeeded()
        _ = try await waitForChoice(controller)
        for index in 0..<3 {
            try button("SafariMediaChoice\(index)", in: controller.view).sendActions(for: .touchUpInside)
        }
        try button("SafariDownloadPrimary", in: controller.view).sendActions(for: .touchUpInside)
        await fulfillment(of: [started], timeout: 5)
        let close = try button("SafariDownloadClose", in: controller.view)
        close.sendActions(for: .touchUpInside)
        close.sendActions(for: .touchUpInside)
        await fulfillment(of: [stopped], timeout: 5)
        XCTAssertEqual(fixtures.map(\.requestCount), [1, 1, 1, 0])
        XCTAssertEqual(ending.completions, 1)
        XCTAssertTrue(controller.fixtureSavedPhotoIdentifiers.isEmpty)
        XCTAssertTrue(fixtures[0].isEmpty)
        report("share-parallel-photo-cancel", ["activeDownloadsStopped": 3, "unselectedRequests": 0,
            "temporaryFilesRemoved": true, "closedOnce": true])
    }

    @MainActor
    func testClosingABatchCancelsItsActiveTransferAndCompletesOnce() async throws {
        let started = expectation(description: "Second batch file started")
        let stopped = expectation(description: "Second batch file stopped")
        let first = try ShareTransferFixture(responses: [.reply(200)])
        let second = try ShareTransferFixture(responses: [.stall(started, stopped)])
        defer { first.cleanup(); second.cleanup() }
        let controller = batchController([first, second])
        let context = ShareRequestEndingContext()
        controller.fixtureEndingContext = context
        var saves = 0
        controller.fixtureSaveOriginal = { _ in saves += 1; return UUID().uuidString }
        controller.loadViewIfNeeded()
        let all = try button("SafariSelectAll", in: controller.view)
        try await waitUntil { !all.isHidden && all.isEnabled }
        all.sendActions(for: .touchUpInside)
        controller.fixtureChooseFormat(.automatic)
        await fulfillment(of: [started], timeout: 5)
        try await waitUntil { saves == 1 }
        let close = try button("SafariDownloadClose", in: controller.view)
        close.sendActions(for: .touchUpInside)
        close.sendActions(for: .touchUpInside)
        await fulfillment(of: [stopped], timeout: 5)
        XCTAssertEqual(saves, 1)
        XCTAssertEqual(context.completions, 1)
        XCTAssertTrue(context.cancellationErrors.isEmpty)
        XCTAssertTrue(first.isEmpty)
        report("share-batch-cancel", ["savedItems": 1, "activeTransferStopped": true,
            "temporaryFilesRemoved": true, "completedOnce": true])
    }

    @MainActor
    func testSuccessfulSelectionClosesEvenWhenAnotherSourceRemains() async throws {
        let first = try ShareTransferFixture(responses: [.reply(200)])
        let second = try ShareTransferFixture(responses: [.reply(200)])
        defer { first.cleanup(); second.cleanup() }
        let controller = batchController([first, second])
        let context = ShareRequestEndingContext()
        controller.fixtureEndingContext = context
        var saves = 0
        controller.fixtureSaveOriginal = { _ in saves += 1; return UUID().uuidString }
        controller.loadViewIfNeeded()
        let firstChoice = try await waitForChoice(controller)
        firstChoice.sendActions(for: .touchUpInside)
        let primary = try button("SafariDownloadPrimary", in: controller.view)
        primary.sendActions(for: .touchUpInside)
        try await waitUntil { context.completions == 1 }
        XCTAssertEqual(saves, 1)
        XCTAssertEqual(first.requestCount, 1)
        XCTAssertEqual(second.requestCount, 0, "Unselected sources must not be saved.")
        primary.sendActions(for: .touchUpInside)
        try button("SafariDownloadClose", in: controller.view).sendActions(for: .touchUpInside)
        XCTAssertEqual(context.completions, 1)
        XCTAssertEqual(saves, 1)
        XCTAssertFalse(primary.isEnabled)
        report("share-selected-auto-close", ["itemsSaved": 1, "unselectedRequests": 0,
            "completedOnce": true, "savedControlsDisabled": true])
    }

    @MainActor
    func testCancellingSelectedGIFBatchStopsTheNextTransferWithoutRepeatingTheFirstSave() async throws {
        let started = expectation(description: "Second selected GIF starts")
        let stopped = expectation(description: "Second selected GIF stops")
        let first = try ShareTransferFixture(responses: [.reply(200)])
        let second = try ShareTransferFixture(responses: [.stall(started, stopped)])
        defer { first.cleanup(); second.cleanup() }
        let controller = batchController([first, second])
        let ending = ShareRequestEndingContext()
        controller.fixtureEndingContext = ending
        var saves = 0
        controller.fixtureSaveOriginal = { url in
            XCTAssertEqual(try Data(contentsOf: url), ShareTransferFixture.gif)
            saves += 1
            return UUID().uuidString
        }
        controller.loadViewIfNeeded()
        _ = try await waitForChoice(controller)
        try button("SafariMediaChoice0", in: controller.view).sendActions(for: .touchUpInside)
        try button("SafariMediaChoice1", in: controller.view).sendActions(for: .touchUpInside)
        let download = try button("SafariDownloadPrimary", in: controller.view)
        XCTAssertTrue(download.isEnabled)
        XCTAssertEqual(download.configuration?.title, "Download")
        XCTAssertNil(download.menu, "A batch of original GIFs has a single download format.")
        download.sendActions(for: .touchUpInside)
        await fulfillment(of: [started], timeout: 10)
        try await waitUntil { saves == 1 }
        XCTAssertEqual(saves, 1); XCTAssertEqual(ending.completions, 0)
        let close = try button("SafariDownloadClose", in: controller.view)
        close.sendActions(for: .touchUpInside)
        close.sendActions(for: .touchUpInside)
        await fulfillment(of: [stopped], timeout: 5)
        XCTAssertEqual(saves, 1); XCTAssertEqual(ending.completions, 1)
        XCTAssertEqual(first.requestCount, 1); XCTAssertEqual(second.requestCount, 1)
        XCTAssertTrue(first.isEmpty)
        report("share-batch-gif-cancel", ["savedItems": 1, "nextTransferStopped": true,
            "alreadySavedNotRepeated": true, "completedOnce": true])
    }

    @MainActor
    private func batchController(_ fixtures: [ShareTransferFixture]) -> ActionViewController {
        let controller = ActionViewController()
        let item = NSExtensionItem()
        let page = URL(string: "https://example.test/batch")!
        item.attachments = [NSItemProvider(item: page as NSURL, typeIdentifier: UTType.url.identifier)]
        controller.fixtureSharedItems = [item]
        controller.fixtureSessionConfiguration = fixtures[0].configuration()
        controller.fixtureTemporaryDirectory = fixtures[0].directory
        controller.fixturePreviewLoader = { _ in nil }
        controller.fixtureSharedLinkLookup = { url in
            PageMediaResult(pageURL: url, candidates: fixtures.map(\.candidate), mode: .generic,
                            explanation: "Synthetic original files", capped: false)
        }
        return controller
    }

    @MainActor
    private func waitForChoice(_ controller: ActionViewController) async throws -> UIButton {
        try await waitUntil { (try? self.button("SafariMediaChoice0", in: controller.view)) != nil }
        return try button("SafariMediaChoice0", in: controller.view)
    }

    @MainActor
    private func button(_ identifier: String, in view: UIView) throws -> UIButton {
        if let button = view as? UIButton, button.accessibilityIdentifier == identifier { return button }
        for child in view.subviews {
            if let found = try? button(identifier, in: child) { return found }
        }
        throw NSError(domain: "ShareControllerFixture", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "Missing expected control: " + identifier])
    }

    @MainActor
    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("The local Share recovery fixture did not reach its expected state.")
        throw NSError(domain: "ShareControllerFixture", code: 2)
    }

    private func report(_ label: String, _ fields: [String: Any]) {
        var value = fields
        value["fixtureOnly"] = true
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) else { return }
        print("BROWSER_RUNTIME_REPORT " + label + " " + String(decoding: data, as: UTF8.self))
    }
}

private final class ShareTransferResults: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [Result<SafariDownloadedFile, Error>] = []
    var values: [Result<SafariDownloadedFile, Error>] { lock.lock(); defer { lock.unlock() }; return recorded }
    func append(_ value: Result<SafariDownloadedFile, Error>) { lock.lock(); recorded.append(value); lock.unlock() }
}

private final class ShareTransferFixture: @unchecked Sendable {
    let directory: URL
    let url: URL
    private let lock = NSLock()
    private var reads = 0

    init(responses: [ShareRecoveryURLProtocol.Response], isPhoto: Bool = false) throws {
        let identifier = UUID().uuidString
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("DylanShareRecovery-" + identifier)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let ext = isPhoto ? "png" : "gif"
        url = URL(string: "https://media.example.test/\(identifier)/original.\(ext)?sig=fixture%2Bsource")!
        ShareRecoveryURLProtocol.register(responses, url: url)
    }

    var candidate: MediaCandidate { MediaCandidate(url: url, title: "Synthetic original", kind: .image,
                                                   sourcePageURL: URL(string: "https://example.test/watch"), mimeType: "image/" + url.pathExtension) }
    var isEmpty: Bool { (try? FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty) == true }
    var requestCount: Int { ShareRecoveryURLProtocol.requests(for: url).count }
    var credentialFree: Bool { ShareRecoveryURLProtocol.requests(for: url).allSatisfy {
        $0.value(forHTTPHeaderField: "Cookie") == nil && $0.value(forHTTPHeaderField: "Authorization") == nil
    } }
    var inputReadCount: Int { lock.lock(); defer { lock.unlock() }; return reads }

    func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ShareRecoveryURLProtocol.self]
        return configuration
    }

    @MainActor
    func controller() -> ActionViewController {
        let payload: [String: Any] = ["version": 1, "pageURL": "https://example.test/watch",
            "title": "Synthetic Share recovery", "mode": "generic", "capped": false,
            "items": [["url": url.absoluteString, "kind": "image", "mimeType": "image/" + url.pathExtension]]]
        let provider = NSItemProvider()
        provider.registerItem(forTypeIdentifier: UTType.propertyList.identifier) { [self] completion, _, _ in
            lock.lock(); reads += 1; lock.unlock()
            completion?([NSExtensionJavaScriptPreprocessingResultsKey: payload] as NSDictionary, nil)
        }
        let item = NSExtensionItem()
        item.attachments = [provider]
        let controller = ActionViewController()
        controller.fixtureSharedItems = [item]
        controller.fixtureSessionConfiguration = configuration()
        controller.fixtureTemporaryDirectory = directory
        controller.fixturePreviewLoader = { _ in nil }
        controller.fixtureDisableAutomaticPhotoSave = true
        return controller
    }

    func cleanup() {
        ShareRecoveryURLProtocol.remove(url)
        try? FileManager.default.removeItem(at: directory)
    }

    // Same locally authored 3-frame GIF used by the original-resource fixture.
    static let gif = Data(base64Encoded: "R0lGODlhEAAQAIEAAP8AUAAAAAAAAAAAACH/C05FVFNDQVBFMi4wAwEAAAAh+QQICgAAACwAAAAAEAAQAAAIHQABCBxIsKDBgwgTKlzIsKHDhxAjSpxIsaLFgQEBACH5BAgUAAAALAAAAAAQABAAgQCq/wAAAAAAAAAAAAgdAAEIHEiwoMGDCBMqXMiwocOHECNKnEixosWBAQEAIfkECB4AAAAsAAAAABAAEACB/9IAAAAAAAAAAAAACB0AAQgcSLCgwYMIEypcyLChw4cQI0qcSLGixYEBAQA7")!
}

private final class SharePhotoResponseGate: @unchecked Sendable {
    private let lock = NSLock()
    private var response: (() -> Void)?
    private var released = false

    func whenReleased(_ response: @escaping () -> Void) {
        lock.lock()
        if released {
            lock.unlock()
            response()
        } else {
            self.response = response
            lock.unlock()
        }
    }

    func release() {
        lock.lock()
        let pending = response
        response = nil
        released = true
        lock.unlock()
        pending?()
    }
}

private final class ShareRecoveryURLProtocol: URLProtocol {
    enum Response {
        case reply(Int), photo(Data, status: Int), heldPhoto(Data, gate: SharePhotoResponseGate)
        case stall(XCTestExpectation, XCTestExpectation)
    }
    private static let lock = NSLock()
    private static var routes: [URL: [Response]] = [:]
    private static var recorded: [URL: [URLRequest]] = [:]
    private var stopped: XCTestExpectation?

    static func register(_ responses: [Response], url: URL) {
        lock.lock(); defer { lock.unlock() }
        routes[url] = responses
        recorded[url] = []
    }
    static func requests(for url: URL) -> [URLRequest] { lock.lock(); defer { lock.unlock() }; return recorded[url] ?? [] }
    static func remove(_ url: URL) { lock.lock(); routes[url] = nil; recorded[url] = nil; lock.unlock() }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let url = request.url
        var response: Response?
        if let url {
            Self.recorded[url, default: []].append(request)
            if var queue = Self.routes[url], !queue.isEmpty {
                response = queue.removeFirst()
                Self.routes[url] = queue
            }
        }
        Self.lock.unlock()
        guard let url, let response else {
            client?.urlProtocol(self, didFailWithError: URLError(.fileDoesNotExist)); return
        }
        switch response {
        case .reply(let code):
            let bytes = ShareTransferFixture.gif
            let headers = ["Content-Type": "image/gif", "Content-Length": String(bytes.count),
                           "Content-Disposition": "attachment; filename=\"original.gif\""]
            let value = HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: value, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: bytes)
            client?.urlProtocolDidFinishLoading(self)
        case .photo(let bytes, let status):
            sendPhoto(bytes, status: status, for: url)
        case .heldPhoto(let bytes, let gate):
            gate.whenReleased { [weak self] in self?.sendPhoto(bytes, status: 200, for: url) }
        case .stall(let started, let stopped):
            self.stopped = stopped
            started.fulfill()
        }
    }

    private func sendPhoto(_ bytes: Data, status: Int, for url: URL) {
        let headers = ["Content-Type": "image/png", "Content-Length": String(bytes.count)]
        let value = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: value, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: bytes)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {
        let pending = stopped
        stopped = nil
        pending?.fulfill()
    }
}
