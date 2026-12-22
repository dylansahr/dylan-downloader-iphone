import XCTest
import UIKit
import WebKit
import UniformTypeIdentifiers
@testable import DylanDownloader

/// Exercises the production Share-to-owned-X-browser lifecycle with offline
/// HTML and injected public lookup. No real X account or host app is used.
final class SharePostRecoveryTests: XCTestCase {
    @MainActor
    func testTikTokShareExplainsTheMissingDownloadWithoutXDiagnostics() async throws {
        let shared = URL(string: "https://www.tiktok.com/@fixture/video/7278798929410510001")!
        let item = NSExtensionItem()
        item.attachments = [NSItemProvider(item: ("Watch this on TikTok: " + shared.absoluteString) as NSString,
                                           typeIdentifier: UTType.plainText.identifier)]
        let controller = ActionViewController()
        controller.fixtureSharedItems = [item]
        controller.fixtureSharedLinkLookup = { url in
            XCTAssertEqual(url, shared)
            throw TikTokVideoError.downloadNotOffered
        }
        controller.loadViewIfNeeded()
        let primary = try button("SafariDownloadPrimary", in: controller.view)
        try await waitUntil { primary.configuration?.title == "Check shared link again" }
        XCTAssertEqual(label("DylanShareStatus", in: controller.view)?.text,
                       TikTokVideoError.downloadNotOffered.localizedDescription)
        XCTAssertTrue(try XCTUnwrap(label("DylanSafariPageInstructions", in: controller.view)).isHidden)
        try button("SafariCopyDiagnostics", in: controller.view).sendActions(for: .touchUpInside)
        let report = try XCTUnwrap(UIPasteboard.general.string)
        XCTAssertTrue(report.contains("Source host: www.tiktok.com"))
        XCTAssertTrue(report.contains("Error: TikTok showed the video details without a downloadable file"))
        XCTAssertFalse(report.contains("X sign-in route"))
        XCTAssertFalse(report.contains("Artwork page route"))
    }

    @MainActor
    func testYouTubeLookupFailureCanRetryInShareWithoutSafariInstructions() async throws {
        let shared = URL(string: "https://youtube.com/watch?v=AbCdEfGh123")!
        let item = NSExtensionItem()
        item.attachments = [NSItemProvider(item: shared as NSURL, typeIdentifier: UTType.url.identifier)]
        let controller = ActionViewController()
        let ending = ShareRequestEndingContext()
        controller.fixtureSharedItems = [item]
        controller.fixtureEndingContext = ending
        var lookups = 0
        controller.fixtureSharedLinkLookup = { url in
            XCTAssertEqual(url, shared)
            lookups += 1
            throw YouTubeDiscoveryError.fileAccessDenied
        }

        controller.loadViewIfNeeded()
        let primary = try button("SafariDownloadPrimary", in: controller.view)
        try await waitUntil { primary.configuration?.title == "Check shared link again" }
        XCTAssertEqual(label("DylanShareStatus", in: controller.view)?.text,
                       YouTubeDiscoveryError.fileAccessDenied.localizedDescription)
        XCTAssertTrue(try XCTUnwrap(label("DylanSafariPageInstructions", in: controller.view)).isHidden)
        primary.sendActions(for: .touchUpInside)
        try await waitUntil { lookups == 2 && primary.configuration?.title == "Check shared link again" }
        XCTAssertEqual(ending.completions, 0)
        XCTAssertNil(controller.presentedViewController)
    }

    @MainActor
    func testDownloadMenusOfferMatchingFormatsAndAdaptToTheSelection() async throws {
        let controller = makeController(browserFixture: SharePostRecoveryBrowserFixture())
        controller.fixturePreviewLoader = { _ in nil }
        controller.fixtureQueueBackground = { _, _ in XCTFail("Opening a menu should not queue a download.") }
        controller.fixtureSharedLinkLookup = { url in
            let details = XPostDetails(postID: "2116279269261500626", displayName: "Fixture Author", handle: "fixture")
            return PageMediaResult(pageURL: url, candidates: [MediaCandidate(url: self.mediaURL,
                title: "Video", kind: .video, sourcePageURL: url, previewURL: URL(string: "https://pbs.twimg.com/media/cover.jpg"),
                xPostDetails: details)],
                mode: .xPost, explanation: "Found this post’s public attachments. Choose the file you want to save.", capped: false)
        }
        controller.loadViewIfNeeded()
        let download = try button("SafariDownloadPrimary", in: controller.view)
        let background = try button("SafariDownloadInBackground", in: controller.view)
        try await waitUntil { download.menu != nil && background.menu != nil }
        let titles = ["Video", "GIF", "Video + GIF", "Video with Post Details", "GIF with Post Details",
                      "Video + GIF with Post Details"]
        XCTAssertEqual(download.menu?.children.map(\.title), titles)
        XCTAssertEqual(background.menu?.children.map(\.title), titles)
        XCTAssertTrue(download.showsMenuAsPrimaryAction)
        XCTAssertTrue(background.showsMenuAsPrimaryAction)
        XCTAssertEqual(download.configuration?.title, "Download")
        XCTAssertEqual(background.configuration?.title, "Download in Background")
        let row = try XCTUnwrap(download.superview as? UIStackView)
        XCTAssertEqual(row.arrangedSubviews.filter { !$0.isHidden }.prefix(2).map { $0 }, [download, background])
        let details = try button("SafariDetails", in: controller.view)
        let close = try button("SafariDownloadClose", in: controller.view)
        XCTAssertFalse(details.isHidden)
        XCTAssertFalse(close.isHidden)
        XCTAssertThrowsError(try button("SafariMoreOptions", in: controller.view))
        controller.view.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        controller.view.layoutIfNeeded()
        let initial = download.convert(download.bounds, to: controller.view).minY
        XCTAssertLessThanOrEqual(download.convert(download.bounds, to: row).maxY,
                                 background.convert(background.bounds, to: row).minY)
        try button("SafariMediaChoice0", in: controller.view).sendActions(for: .touchUpInside)
        try button("SafariMediaChoice1", in: controller.view).sendActions(for: .touchUpInside)
        controller.view.layoutIfNeeded()
        XCTAssertFalse(download.menu?.children.contains { $0.title.contains("GIF") } ?? false)
        XCTAssertFalse(background.menu?.children.contains { $0.title.contains("GIF") } ?? false)
        XCTAssertEqual(download.convert(download.bounds, to: controller.view).minY, initial, accuracy: 1)
        details.sendActions(for: .touchUpInside)
        try button("SafariCopyDiagnostics", in: controller.view).sendActions(for: .touchUpInside)
        let diagnostics = try XCTUnwrap(UIPasteboard.general.string)
        XCTAssertTrue(diagnostics.contains("Status: Found this post’s public attachments."))
        XCTAssertTrue(diagnostics.contains("Error: None"))
        XCTAssertTrue(diagnostics.contains("X sign-in route: available"))
        report("share-download-menus", ["foregroundFormats": 6, "backgroundFormats": 6,
            "opensOnTap": true, "coverExcludesGIF": true, "stablePositionWhenSelectingCover": true,
            "choiceStatusIsNotAnError": true])
    }

    private let postURL = URL(string: "https://x.com/fixture/status/2116279269261500626?s=20")!
    private let mediaURL = URL(string: "https://video.twimg.com/ext_tw_video/12345/pu/vid/avc1/640x360/fixture.mp4?tag=12")!
    private let recoveryTitle = "Browse X Here"

    @MainActor
    func testFailedRedirectedXPostCanBeCopiedAndSentToKimiko() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let inbox = try ShareDownloadInbox(group: ShareDownloadInbox.groupIdentifier, container: directory)
        let item = NSExtensionItem()
        let shortLink = URL(string: "https://t.co/fixture")!
        item.attachments = [NSItemProvider(item: shortLink as NSURL, typeIdentifier: UTType.url.identifier)]
        let controller = ActionViewController()
        controller.fixtureSharedItems = [item]
        controller.fixturePostLinkInbox = inbox
        controller.fixtureSharedLinkLookup = { url in
            XCTAssertEqual(url, shortLink)
            throw XPostLookupFailure(pageURL: self.postURL, underlying: FxEmbedLookupError.httpStatus(404))
        }
        let host = try await SharePostRecoveryWindow.make(controller)
        defer { host.close() }
        let send = try button("SafariSendPostLink", in: controller.view)
        try await waitUntil { !send.isHidden && send.isEnabled }
        let expected = "https://x.com/fixture/status/2116279269261500626"
        let browse = try button("SafariDownloadPrimary", in: controller.view)
        XCTAssertEqual(browse.configuration?.title, recoveryTitle)
        XCTAssertEqual(send.configuration?.title, "Send Link to Kimiko")
        try button("SafariCopyDiagnostics", in: controller.view).sendActions(for: .touchUpInside)
        let report = try XCTUnwrap(UIPasteboard.general.string)
        XCTAssertTrue(report.contains("Failed post: " + expected))
        XCTAssertTrue(report.contains("FxEmbedLookupError 404"))
        XCTAssertFalse(report.contains("?s=20"))
        send.sendActions(for: .touchUpInside)
        XCTAssertEqual(try inbox.takePostLink()?.absoluteString, expected)
        XCTAssertNil(try inbox.takePostLink())
    }

    @MainActor
    func testCopyForBackgroundDownloadOffersTheOriginalLinkForAllMedia() async throws {
        let controller = makeController(browserFixture: SharePostRecoveryBrowserFixture())
        controller.fixtureSharedLinkLookup = { url in
            PageMediaResult(pageURL: url, candidates: [
                MediaCandidate(url: self.mediaURL, title: "X video", kind: .video)
            ], mode: .xPost, explanation: "Choose a video", capped: false)
        }
        controller.fixtureSizeLookup = { _ in nil }
        var copied: [URL] = []
        controller.fixtureCopyBackgroundLink = { copied.append($0) }
        controller.loadViewIfNeeded()
        let copyButton = try button("SafariCopyBackgroundLink", in: controller.view)
        try await waitUntil { !copyButton.isHidden }
        XCTAssertEqual(copyButton.configuration?.title, "Copy Link for Background Download")
        copyButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(copied.map(\.absoluteString), ["https://x.com/fixture/status/2116279269261500626"])
        XCTAssertTrue(controller.fixtureSavedPhotoIdentifiers.isEmpty)

        let cases: [(String, MediaKind)] = [("picture.jpg", .image), ("animation.gif", .image), ("video.mp4", .video)]
        for (filename, kind) in cases {
            let source = try XCTUnwrap(URL(string: "https://media.example.test/\(filename)?signature=original%2Bvalue"))
            let item = NSExtensionItem()
            item.attachments = [NSItemProvider(item: source as NSURL, typeIdentifier: UTType.url.identifier)]
            let generic = ActionViewController()
            generic.fixtureSharedItems = [item]
            generic.fixturePreviewLoader = { _ in nil }
            generic.fixtureSizeLookup = { _ in nil }
            generic.fixtureSharedLinkLookup = { url in
                PageMediaResult(pageURL: url, candidates: [
                    MediaCandidate(url: url, title: filename, kind: kind)
                ], mode: .generic, explanation: "", capped: false)
            }
            var shared: URL?
            generic.fixtureCopyBackgroundLink = { shared = $0 }
            generic.loadViewIfNeeded()
            let handoff = try button("SafariCopyBackgroundLink", in: generic.view)
            try await waitUntil { !handoff.isHidden && (try? self.button("SafariMediaChoice0", in: generic.view)) != nil }
            XCTAssertTrue(handoff.isEnabled)
            handoff.sendActions(for: .touchUpInside)
            XCTAssertEqual(shared?.absoluteString, source.absoluteString)
            XCTAssertTrue(generic.fixtureSavedPhotoIdentifiers.isEmpty)
        }
        report("share-x-background-link", ["postLinkCopied": true, "trackingQueryRemoved": true, "shareDidNotSave": true,
            "directPhotoLinkVisible": true, "directGIFLinkVisible": true, "directVideoLinkVisible": true])
    }

    @MainActor
    func testFileSizesAppearBeforeSelectingOrDownloadingEitherSource() async throws {
        let fixture = SharePostRecoveryBrowserFixture()
        let controller = makeController(browserFixture: fixture)
        let otherURL = URL(string: "https://video.twimg.com/other.mp4")!
        controller.fixtureSharedLinkLookup = { url in
            PageMediaResult(pageURL: url, candidates: [
                MediaCandidate(url: self.mediaURL, title: "First", kind: .video),
                MediaCandidate(url: otherURL, title: "Second", kind: .video)
            ], mode: .xPost, explanation: "Choose a video", capped: false)
        }
        var probes: [URL] = []
        controller.fixtureSizeLookup = { candidate in
            probes.append(candidate.url)
            return candidate.url == self.mediaURL ? 1_000_000_000 : nil
        }
        controller.loadViewIfNeeded()
        try await waitUntil { (try? self.button("SafariMediaChoice1", in: controller.view)) != nil }
        let first = try button("SafariMediaChoice0", in: controller.view)
        try await waitUntil { first.configuration?.subtitle?.contains("1 GB") == true }
        let second = try button("SafariMediaChoice1", in: controller.view)
        try await waitUntil { second.configuration?.subtitle?.contains("Size unavailable") == true }
        XCTAssertEqual(probes.count, 2)
        XCTAssertEqual(Set(probes), Set([mediaURL, otherURL]))
        XCTAssertFalse(try button("SafariDownloadPrimary", in: controller.view).isEnabled)
        second.sendActions(for: .touchUpInside)
        XCTAssertTrue(try button("SafariDownloadPrimary", in: controller.view).isEnabled)
        XCTAssertEqual(controller.fixtureSavedPhotoIdentifiers.count, 0)
    }

    @MainActor
    func testNativeXLinkPublicFailureWaitsForAnExplicitOwnedBrowserRequest() async throws {
        let fixture = SharePostRecoveryBrowserFixture()
        let controller = makeController(browserFixture: fixture)
        var lookups = 0
        controller.fixtureSharedLinkLookup = { url in
            lookups += 1
            XCTAssertEqual(url, self.postURL)
            throw XPostDiscoveryError.unavailable
        }
        controller.loadViewIfNeeded()
        let primary = try button("SafariDownloadPrimary", in: controller.view)
        try await waitUntil { primary.configuration?.title == self.recoveryTitle }
        XCTAssertNil(controller.presentedViewController)
        XCTAssertTrue(fixture.requestedURLs.isEmpty)
        let host = try await SharePostRecoveryWindow.make(controller)
        defer { host.close() }
        try await waitUntil { controller.view.window != nil }
        XCTAssertNil(controller.presentedViewController, "Lookup failure must not start another login browser.")
        XCTAssertTrue(fixture.requestedURLs.isEmpty)

        primary.sendActions(for: .touchUpInside)
        let browser = try await presentedBrowser(controller)
        XCTAssertEqual(fixture.requestedURLs, [postURL])
        XCTAssertNotNil(browser.webView)
        XCTAssertEqual(browser.postURL, postURL)
        XCTAssertEqual(lookups, 1)
        XCTAssertEqual(label("DylanSharedInputKind", in: controller.view)?.text, "Link shared")
        let instructions = try XCTUnwrap(label("DylanSafariPageInstructions", in: controller.view)?.text)
        XCTAssertTrue(instructions.contains("Sign in if needed"))
        XCTAssertTrue(instructions.contains("Find media"))
        XCTAssertTrue(instructions.contains("Browse X in this Share sheet"))
        XCTAssertNil(try? button("SafariMediaChoice0", in: controller.view))
        report("share-post-lookup-recovery", ["explicitButtonRequired": true,
            "ownedXBrowserPresented": true,
            "originalURLRequested": true, "publicLookupCount": lookups,
            "browserDismissalIsNotSaveResult": true])
    }

    @MainActor
    func testDoneAndInteractiveDismissalKeepTheOriginalPostAndIgnoreStaleCallbacks() async throws {
        let fixture = SharePostRecoveryBrowserFixture()
        let controller = makeController(browserFixture: fixture)
        var lookups = 0
        controller.fixtureSharedLinkLookup = { _ in lookups += 1; throw XPostDiscoveryError.noAttachments }
        let host = try await SharePostRecoveryWindow.make(controller)
        defer { host.close() }
        let primary = try button("SafariDownloadPrimary", in: controller.view)
        try await waitUntil { primary.configuration?.title == self.recoveryTitle && primary.isEnabled }
        primary.sendActions(for: .touchUpInside)
        let first = try await presentedBrowser(controller)
        let oldPresentation = try XCTUnwrap(first.presentationController)
        try button("DylanPostBrowserClose", in: first.view).sendActions(for: .touchUpInside)
        try await waitUntil { controller.presentedViewController == nil }
        XCTAssertEqual(primary.configuration?.title, recoveryTitle)
        XCTAssertTrue(primary.isEnabled)
        XCTAssertNil(try? button("SafariSaveToFiles", in: controller.view))
        XCTAssertNil(try? button("SafariMediaChoice0", in: controller.view))

        primary.sendActions(for: .touchUpInside)
        let reopened = try await presentedBrowser(controller)
        XCTAssertFalse(reopened === first)
        XCTAssertEqual(fixture.requestedURLs, [postURL, postURL])
        try button("DylanPostBrowserClose", in: first.view).sendActions(for: .touchUpInside)
        controller.presentationControllerDidDismiss(oldPresentation)
        XCTAssertTrue(controller.presentedViewController === reopened,
                      "Late callbacks from the first browser must not dismiss the reopened browser.")

        // Programmatic dismissal does not issue the interactive presentation
        // delegate callback. Supply that public callback after the actual
        // dismissal to exercise the same state transition as a swipe.
        let reopenedPresentation = try XCTUnwrap(reopened.presentationController)
        reopened.dismiss(animated: false)
        try await waitUntil { controller.presentedViewController == nil }
        controller.presentationControllerDidDismiss(reopenedPresentation)
        try button("DylanPostBrowserClose", in: reopened.view).sendActions(for: .touchUpInside)
        XCTAssertEqual(primary.configuration?.title, recoveryTitle)
        XCTAssertTrue(primary.isEnabled)
        XCTAssertTrue(try button("SafariDownloadClose", in: controller.view).isEnabled)
        XCTAssertEqual(lookups, 1)
        XCTAssertNil(try? button("SafariMediaChoice0", in: controller.view))
        report("share-post-reopen", ["sameSharedPostRetained": true,
            "newOwnedBrowserPresented": true, "publicLookupCount": lookups,
            "closeRestoredRecovery": true, "interactiveDismissalCallbackHandled": true,
            "staleCallbacksIgnored": true, "physicalSwipeGestureTested": false])
    }

    @MainActor
    func testClosingTheExtensionIgnoresLateOwnedBrowserCallbacks() async throws {
        let fixture = SharePostRecoveryBrowserFixture()
        let controller = makeController(browserFixture: fixture)
        controller.fixtureSharedLinkLookup = { _ in throw XPostDiscoveryError.unavailable }
        let host = try await SharePostRecoveryWindow.make(controller)
        defer { host.close() }
        let primary = try button("SafariDownloadPrimary", in: controller.view)
        try await waitUntil { primary.configuration?.title == self.recoveryTitle && primary.isEnabled }
        primary.sendActions(for: .touchUpInside)
        let browser = try await presentedBrowser(controller)
        let presentation = try XCTUnwrap(browser.presentationController)
        try button("SafariDownloadClose", in: controller.view).sendActions(for: .touchUpInside)
        try await waitUntil { controller.presentedViewController == nil }
        try button("DylanPostBrowserClose", in: browser.view).sendActions(for: .touchUpInside)
        controller.presentationControllerDidDismiss(presentation)
        XCTAssertFalse(primary.isEnabled)
        XCTAssertFalse(try button("SafariDownloadClose", in: controller.view).isEnabled)
        XCTAssertNil(browser.webView)
        XCTAssertNil(try? button("SafariMediaChoice0", in: controller.view))
        XCTAssertNil(controller.presentedViewController)
        XCTAssertEqual(fixture.requestedURLs, [postURL])
        report("share-post-cancel", ["ownedBrowserDismissed": true,
            "lateCallbacksIgnored": true, "closedUIStayedClosed": true,
            "physicalShareSheetVisibilityTested": false])
    }

    @MainActor
    func testPublicSuccessAndRateLimitDoNotAutomaticallyOpenOrRetryABrowser() async throws {
        for limited in [false, true] {
            let fixture = SharePostRecoveryBrowserFixture()
            let controller = makeController(browserFixture: fixture)
            var lookups = 0
            controller.fixtureSharedLinkLookup = { _ in
                lookups += 1
                if limited { throw XPostDiscoveryError.rateLimited }
                let candidate = MediaCandidate(url: self.mediaURL, title: "Fixture video", kind: .video,
                                               sourcePageURL: self.postURL, mimeType: "video/mp4")
                return PageMediaResult(pageURL: self.postURL, candidates: [candidate], mode: .xPost,
                                       explanation: "Fixture source found", capped: false)
            }
            let host = try await SharePostRecoveryWindow.make(controller)
            defer { host.close() }
            let primary = try button("SafariDownloadPrimary", in: controller.view)
            try await waitUntil { !primary.isHidden && primary.isEnabled }
            XCTAssertNil(controller.presentedViewController)
            XCTAssertTrue(fixture.requestedURLs.isEmpty)
            XCTAssertEqual(lookups, 1)
            XCTAssertEqual(primary.configuration?.title, limited ? recoveryTitle : "Download")
        }
        report("share-post-lookup-policy", ["publicSuccessKeptDirect": true,
            "rateLimitNotAutomaticallyRetried": true, "browserNotAutomaticallyPresented": true, "cases": 2])
    }

    @MainActor
    func testFreshSafariPagePayloadOffersTheCurrentPostsPhotosActionWithoutFilesExport() async throws {
        let currentURL = URL(string: "https://x.com/current/status/2116279269261500999")!
        let payload: [String: Any] = [
            "version": 1, "pageURL": currentURL.absoluteString, "title": "Controlled current post",
            "mode": "xPost", "postID": "2116279269261500999", "matchedPost": true,
            "capped": false, "xVideoState": "sourceAvailable", "xVideoCount": 1,
            "items": [["kind": "video", "url": mediaURL.absoluteString, "poster": ""]]
        ]
        let parsed = try PageMediaDiscovery.parse(payload)
        guard !SafariPageRecovery.needsPublicVideoLookup(parsed) else {
            XCTFail("The fixture must provide a complete source without any live lookup.")
            return
        }
        XCTAssertEqual(parsed.pageURL, currentURL)
        XCTAssertEqual(parsed.candidates.first?.sourcePageURL, currentURL)
        XCTAssertEqual(parsed.candidates.first?.url, mediaURL)

        let provider = NSItemProvider()
        provider.registerItem(forTypeIdentifier: UTType.propertyList.identifier) { completion, _, _ in
            completion?([NSExtensionJavaScriptPreprocessingResultsKey: payload] as NSDictionary, nil)
        }
        let item = NSExtensionItem()
        item.attachments = [provider]
        let fixture = SharePostRecoveryBrowserFixture()
        let controller = makeController(browserFixture: fixture)
        controller.fixtureSharedItems = [item]
        let host = try await SharePostRecoveryWindow.make(controller)
        defer { host.close() }
        let primary = try button("SafariDownloadPrimary", in: controller.view)
        try await waitUntil { primary.configuration?.title == "Download" && primary.isEnabled }
        let choice = try button("SafariMediaChoice0", in: controller.view)
        XCTAssertTrue(choice.isEnabled)
        XCTAssertTrue(choice.accessibilityTraits.contains(.selected))
        XCTAssertNil(try? button("SafariSaveToFiles", in: controller.view))
        XCTAssertEqual(label("DylanSharedInputKind", in: controller.view)?.text, "Open page scanned")
        XCTAssertTrue(try XCTUnwrap(label("DylanSafariPageInstructions", in: controller.view)).isHidden)
        XCTAssertNil(controller.presentedViewController)
        XCTAssertTrue(fixture.requestedURLs.isEmpty)
        report("share-safari-page-handoff", ["freshPagePayloadParsed": true,
            "currentPostOwnershipPreserved": true, "photosActionAvailable": true,
            "filesActionAvailable": false, "explicitDownloadActionRequired": true,
            "browserNotAutomaticallyPresented": true, "physicalShareSheetInvocationTested": false])
    }

    @MainActor
    func testChromeLinkRecoveryReturnsOwnedPageMediaToTheSameSaveScreen() async throws {
        let fixture = SharePostRecoveryBrowserFixture()
        fixture.exposeVideo = true
        let controller = makeController(browserFixture: fixture)
        var lookups = 0
        controller.fixtureSharedLinkLookup = { _ in lookups += 1; throw XPostDiscoveryError.unavailable }
        let host = try await SharePostRecoveryWindow.make(controller)
        defer { host.close() }
        let primary = try button("SafariDownloadPrimary", in: controller.view)
        try await waitUntil { primary.configuration?.title == self.recoveryTitle && primary.isEnabled }
        primary.sendActions(for: .touchUpInside)
        let browser = try await presentedBrowser(controller)
        let find = try button("DylanPostBrowserFind", in: browser.view)
        try await waitUntil { find.isEnabled }
        find.sendActions(for: .touchUpInside)
        try await waitUntil { controller.presentedViewController == nil && primary.configuration?.title == "Download" }
        XCTAssertEqual(fixture.requestedURLs, [postURL])
        XCTAssertEqual(lookups, 1)
        XCTAssertTrue(try button("SafariMediaChoice0", in: controller.view).isEnabled)
        XCTAssertEqual(label("DylanSharedInputKind", in: controller.view)?.text, "Kimiko page scanned")
        XCTAssertNil(browser.webView)
        report("chrome-link-auth-browser", ["linkOnlyInput": true, "originalURLRequested": true,
            "ownedPageReturnedToSaveScreen": true, "extraPublicLookups": 0,
            "hostLoginImported": false, "actualChromeHostTested": false])
    }

    @MainActor
    func testReselectingAnimationKeepsPreviewAndSaveButtonInPlace() async throws {
        let controller = makeController(browserFixture: SharePostRecoveryBrowserFixture())
        var previewRequests = 0
        controller.fixturePreviewLoader = { _ in
            previewRequests += 1
            return UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { context in
                UIColor.red.setFill(); context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
            }
        }
        controller.fixtureSharedLinkLookup = { url in
            PageMediaResult(pageURL: url, candidates: [MediaCandidate(
                url: URL(string: "https://video.twimg.com/tweet_video/controlled-animation.mp4")!,
                title: "Controlled animation", kind: .video, sourcePageURL: url, animated: true,
                previewURL: URL(string: "https://pbs.twimg.com/tweet_video_thumb/controlled.jpg"))],
                mode: .xPost, explanation: "Controlled animation", capped: false)
        }
        let host = try await SharePostRecoveryWindow.make(controller)
        defer { host.close() }
        let primary = try button("SafariDownloadPrimary", in: controller.view)
        try await waitUntil { primary.isEnabled && !primary.isHidden && previewRequests == 1 }
        controller.view.layoutIfNeeded()
        let frame = primary.convert(primary.bounds, to: controller.view)
        let choice = try button("SafariMediaChoice0", in: controller.view)
        for _ in 0..<5 {
            choice.sendActions(for: .touchUpInside)
            XCTAssertFalse(primary.isEnabled)
            choice.sendActions(for: .touchUpInside)
            XCTAssertTrue(primary.isEnabled)
            controller.view.layoutIfNeeded()
            XCTAssertEqual(primary.convert(primary.bounds, to: controller.view), frame)
        }
        XCTAssertEqual(previewRequests, 1)
        XCTAssertTrue(primary.menu?.children.contains { $0.title == "GIF" } == true)
        report("share-selection-stable-layout", ["reselectionCount": 5, "previewLoads": previewRequests,
            "saveButtonFrameUnchanged": true, "animationRemainsSelected": true])
    }

    @MainActor
    func testPosterlessVideoRowsShowThumbnailsBeforeSelectionAndKeepTheLargerPreview() async throws {
        let controller = makeController(browserFixture: SharePostRecoveryBrowserFixture())
        let first = try XCTUnwrap(URL(string: "https://media.example.test/first.mp4"))
        let second = try XCTUnwrap(URL(string: "https://media.example.test/second.mp4"))
        func fixtureImage(for address: URL) -> UIImage {
            UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { context in
                (address == first ? UIColor.red : UIColor.blue).setFill()
                context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
            }
        }
        var thumbnails: [URL: UIImage] = [:]
        controller.fixtureChoiceThumbnailLoader = { address in
            let image = fixtureImage(for: address)
            thumbnails[address] = image
            return image
        }
        var requests: [URL] = []
        controller.fixturePreviewLoader = { address in
            requests.append(address)
            return fixtureImage(for: address)
        }
        controller.fixtureSharedLinkLookup = { url in
            PageMediaResult(pageURL: url, candidates: [first, second].map {
                MediaCandidate(url: $0, title: "Fixture", kind: .video)
            }, mode: .generic, explanation: "Fixture", capped: false)
        }
        let host = try await SharePostRecoveryWindow.make(controller)
        defer { host.close() }
        try await waitUntil { (try? self.button("SafariMediaChoice1", in: controller.view)) != nil }
        func preview(_ identifier: String, in view: UIView) -> UIImageView? {
            if view.accessibilityIdentifier == identifier { return view as? UIImageView }
            return view.subviews.lazy.compactMap { preview(identifier, in: $0) }.first
        }
        let firstButton = try button("SafariMediaChoice0", in: controller.view)
        let secondButton = try button("SafariMediaChoice1", in: controller.view)
        let firstRowImage = try XCTUnwrap(preview("SafariMediaChoiceThumbnail0", in: firstButton))
        let secondRowImage = try XCTUnwrap(preview("SafariMediaChoiceThumbnail1", in: secondButton))
        let selectedImage = try XCTUnwrap(preview("SafariMediaPreview", in: controller.view))
        try await waitUntil { firstRowImage.contentMode == .scaleAspectFill && secondRowImage.contentMode == .scaleAspectFill }
        XCTAssertTrue(firstRowImage.image === thumbnails[first])
        XCTAssertTrue(secondRowImage.image === thumbnails[second])
        XCTAssertTrue(selectedImage.isHidden)
        XCTAssertTrue(requests.isEmpty)
        firstButton.sendActions(for: .touchUpInside)
        try await waitUntil { requests == [first] && !selectedImage.isHidden && selectedImage.image != nil }
        let firstImage = try XCTUnwrap(selectedImage.image)
        secondButton.sendActions(for: .touchUpInside)
        try await waitUntil { requests == [first, second] && !selectedImage.isHidden && selectedImage.image !== firstImage }
        XCTAssertNotNil(selectedImage.image)
    }

    @MainActor
    private func makeController(browserFixture: SharePostRecoveryBrowserFixture) -> ActionViewController {
        let item = NSExtensionItem()
        item.attachments = [NSItemProvider(item: postURL as NSURL, typeIdentifier: UTType.url.identifier)]
        let controller = ActionViewController()
        controller.fixtureSharedItems = [item]
        controller.fixturePreparePostBrowser = { browser in browserFixture.prepare(browser) }
        return controller
    }

    @MainActor
    private func presentedBrowser(_ controller: ActionViewController) async throws -> SharePostBrowserViewController {
        try await waitUntil {
            guard let browser = controller.presentedViewController as? SharePostBrowserViewController else { return false }
            return browser.isViewLoaded && browser.view.window != nil
                && !browser.isBeingPresented && browser.transitionCoordinator == nil
        }
        return try XCTUnwrap(controller.presentedViewController as? SharePostBrowserViewController)
    }

    @MainActor
    private func button(_ identifier: String, in view: UIView) throws -> UIButton {
        if let found = view as? UIButton, found.accessibilityIdentifier == identifier { return found }
        for child in view.subviews { if let found = try? button(identifier, in: child) { return found } }
        throw NSError(domain: "SharePostRecoveryFixture", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "Missing control: " + identifier])
    }

    @MainActor
    private func label(_ identifier: String, in view: UIView) -> UILabel? {
        if let found = view as? UILabel, found.accessibilityIdentifier == identifier { return found }
        return view.subviews.lazy.compactMap { self.label(identifier, in: $0) }.first
    }

    @MainActor
    private func waitUntil(_ predicate: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(12)
        while Date() < deadline {
            if predicate() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("The local Share post recovery did not reach the expected state.")
        throw NSError(domain: "SharePostRecoveryFixture", code: 2)
    }

    private func report(_ label: String, _ fields: [String: Any]) {
        var value = fields
        value["fixtureOnly"] = true
        value["accountSignInAttempted"] = false
        value["liveXDownloadVerified"] = false
        if let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) {
            print("BROWSER_RUNTIME_REPORT " + label + " " + String(decoding: data, as: UTF8.self))
        }
    }
}

@MainActor
private final class SharePostRecoveryBrowserFixture {
    private(set) var requestedURLs: [URL] = []
    var exposeVideo = false

    func prepare(_ browser: SharePostBrowserViewController) {
        requestedURLs.append(browser.postURL)
        let path = browser.postURL.path
        let video = exposeVideo
            ? "<video preload='none' src='https://video.twimg.com/ext_tw_video/12345/pu/vid/avc1/640x360/fixture.mp4?tag=12'></video>" : "<video></video>"
        // The CSP prevents any fixture element from issuing a live request.
        browser.fixtureHTML = """
        <!doctype html><html><head><meta http-equiv='Content-Security-Policy' content="default-src 'none'; style-src 'unsafe-inline'"></head>
        <body><article><a href='\(path)'><time>Fixture</time></a>\(video)</article></body></html>
        """
    }
}

@MainActor
private final class SharePostRecoveryWindow {
    let window: UIWindow
    private weak var previous: UIWindow?

    static func make(_ controller: ActionViewController) async throws -> SharePostRecoveryWindow {
        let deadline = Date().addingTimeInterval(5)
        while !UIApplication.shared.connectedScenes.contains(where: { $0 is UIWindowScene }), Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        return try SharePostRecoveryWindow(controller)
    }

    init(_ controller: ActionViewController) throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        previous = scene.windows.first { $0.isKeyWindow }
        window = UIWindow(windowScene: scene)
        window.frame = scene.coordinateSpace.bounds
        window.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.normal.rawValue + 1)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.layoutIfNeeded()
    }

    func close() {
        window.rootViewController?.dismiss(animated: false)
        window.isHidden = true
        window.rootViewController = nil
        previous?.makeKey()
    }
}
