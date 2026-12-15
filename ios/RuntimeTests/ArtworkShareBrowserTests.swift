import XCTest
import UIKit
import WebKit
import UniformTypeIdentifiers
@testable import DylanDownloader

/// Offline HTML and injected AJAX replies exercise the production Share
/// controller. No real Pixiv/JoyReactor page, endpoint or account is accessed.
final class ArtworkShareBrowserTests: XCTestCase {
    @MainActor
    func testGoogleAndArtworkTextSharesPreserveOneExactHTTPSLink() async throws {
        let sources = [
            "https://www.pixiv.net/en/artworks/12345678?source=fixture%2Bshare",
            "https://joyreactor.cc/post/7654321?source=fixture%2Bshare",
            "https://joyreactor.com/post/7654321",
            "https://share.google/fixtureToken?source=fixture%2Bshare",
            "https://search.app/fixtureToken"
        ]
        for source in sources {
            let item = NSExtensionItem()
            item.attributedContentText = NSAttributedString(string: "Shared page: " + source)
            item.attachments = [NSItemProvider(item: (source + "\n" + source) as NSString,
                                               typeIdentifier: UTType.plainText.identifier)]
            guard case .link(let url) = try await SharedBrowserInput.load(items: [item]) else {
                XCTFail("A supported post or Google wrapper must survive plain-text sharing."); continue
            }
            XCTAssertEqual(url.absoluteString, source)
        }
        report("artwork-google-text-input", ["cases": sources.count, "signedQueriesPreserved": true,
            "wrapperNotDecoded": true, "duplicatesCollapsed": true])
    }

    @MainActor
    func testArtworkTextRejectsUnsafeAmbiguousAndOversizedInput() async throws {
        let denied = [
            "http://www.pixiv.net/artworks/12345678",
            "https://user:secret@www.pixiv.net/artworks/12345678",
            "https://www.pixiv.net.evil.test/artworks/12345678",
            "https://www.pixiv.net/users/12345678",
            "https://joyreactor.cc.evil.test/post/7654321",
            "https://joyreactor.cc:444/post/7654321",
            "https://reactor.cc/post/7654321",
            "https://share.google.evil.test/token",
            "https://search.app:444/token",
            "https://share.google/",
            "https://www.pixiv.net/artworks/12345678 https://joyreactor.cc/post/7654321",
            "https://example.test/unrelated"
        ]
        for source in denied {
            XCTAssertThrowsError(try SharedBrowserInput.link(inSharedText: source))
        }
        XCTAssertThrowsError(try SharedBrowserInput.link(inSharedText: String(repeating: "🦊", count: 8_193))) {
            XCTAssertEqual($0 as? SharedBrowserInput.InputError, .textTooLarge)
        }
        report("artwork-text-input-rejection", ["cases": denied.count + 1,
            "unsafeSchemesRejected": true, "ambiguousInputRejected": true])
    }

    @MainActor
    func testArtworkNavigationKeepsDistinctOriginsAndOwnPersistentSessions() throws {
        let pixiv = ArtworkBrowserFixture.pixiv
        let joy = ArtworkBrowserFixture.joy
        for raw in [pixiv.absoluteString, "https://www.pixiv.net/users/4",
                    "https://accounts.pixiv.net/login?return_to=%2Fartworks%2F12345678#step"] {
            XCTAssertTrue(ShareArtworkBrowserViewController.allowsTopLevelURL(URL(string: raw)!, for: pixiv))
        }
        for raw in ["http://www.pixiv.net/artworks/12345678", "https://accounts.pixiv.net.evil.test/login",
                    "https://accounts.google.com/", "https://appleid.apple.com/", joy.absoluteString,
                    "https://user:secret@www.pixiv.net/artworks/12345678", "https://www.pixiv.net:444/artworks/12345678"] {
            XCTAssertFalse(ShareArtworkBrowserViewController.allowsTopLevelURL(URL(string: raw)!, for: pixiv))
        }
        XCTAssertTrue(ShareArtworkBrowserViewController.allowsTopLevelURL(URL(string: "https://www.joyreactor.cc/login")!, for: joy))
        XCTAssertFalse(ShareArtworkBrowserViewController.allowsTopLevelURL(URL(string: "https://joyreactor.com/post/7654321")!, for: joy))
        XCTAssertFalse(ShareArtworkBrowserViewController.samePost(joy, URL(string: "https://joyreactor.com/post/7654321")!))
        XCTAssertFalse(ShareArtworkBrowserViewController.samePost(pixiv, URL(string: "https://www.pixiv.net/artworks/87654321")!))
        XCTAssertFalse(ShareArtworkBrowserViewController.allowsTopLevelURL(URL(string: pixiv.absoluteString + "#" + String(repeating: "a", count: 8_193))!, for: pixiv))
        for page in [pixiv, joy] {
            let configuration = ShareArtworkBrowserViewController.webViewConfiguration(for: page)
            XCTAssertTrue(configuration.websiteDataStore.isPersistent)
            XCTAssertEqual(configuration.mediaTypesRequiringUserActionForPlayback, .all)
            XCTAssertFalse(configuration.preferences.javaScriptCanOpenWindowsAutomatically)
            XCTAssertTrue(configuration.applicationNameForUserAgent?.contains("Safari/604.1 DylanDownloader/") ?? false)
        }
        XCTAssertThrowsError(try ShareArtworkBrowserViewController(postURL: URL(string: "https://www.pixiv.net/users/4")!, onResult: { _ in }, onCancel: {}))
        report("artwork-browser-policy", ["persistentStoresConfigured": true,
            "pixivOwnLoginAllowed": true, "externalOAuthBlocked": true, "joyHostFamiliesSeparated": true])
    }

    @MainActor
    func testPixivGalleryFetchesOnlyOfficialSameOriginEndpointsAfterFind() async throws {
        let replies: [String: Any] = [
            "/ajax/illust/12345678": ["data": ArtworkBrowserFixture.metadata(pageCount: 2)],
            "/ajax/illust/12345678/pages": ["data": ["error": false, "body": [
                ["urls": ["original": ArtworkBrowserFixture.original(0)], "width": 1200, "height": 1600],
                ["urls": ["original": ArtworkBrowserFixture.original(1)], "width": 1200, "height": 1600]
            ]]]
        ]
        let fixture = try await ArtworkBrowserFixture.make(replies: replies)
        defer { fixture.close() }
        try await fixture.waitUntilReady()
        let callsBeforeFind = try await fixture.fetchCount()
        XCTAssertEqual(callsBeforeFind, 0)
        let browser = try fixture.browser()
        XCTAssertGreaterThan(browser.bounds.height, 100)
        try fixture.button("Find").sendActions(for: .touchUpInside)
        try await fixture.waitUntil { fixture.results.pages.count == 1 }
        let page = try XCTUnwrap(fixture.results.pages.first)
        XCTAssertEqual(page.pageURL, ArtworkBrowserFixture.pixiv)
        XCTAssertEqual(Set(page.candidates.map(\.url.absoluteString)), Set([ArtworkBrowserFixture.original(0), ArtworkBrowserFixture.original(1)]))
        XCTAssertTrue(page.candidates.allSatisfy { $0.sourcePageURL == ArtworkBrowserFixture.pixiv })
        XCTAssertFalse(page.candidates.contains { $0.title.contains("PRIVATE_FIXTURE") })
        // The old WebView is retained only by the fixture test after production
        // result delivery stops it. Its already-recorded calls are local data.
        let calls = try await ArtworkBrowserFixture.evaluate("globalThis.__artworkFixtureCalls", in: browser) as? [[String: Any]] ?? []
        XCTAssertEqual(calls.compactMap { $0["path"] as? String }, ["/ajax/illust/12345678", "/ajax/illust/12345678/pages"])
        XCTAssertTrue(calls.allSatisfy { $0["credentials"] as? String == "same-origin" && $0["redirect"] as? String == "error" })
        XCTAssertNil(fixture.controller.webView)
        XCTAssertEqual(fixture.results.cancellations, 0)
        report("artwork-pixiv-gallery", ["calls": calls.count, "explicitFindRequired": true,
            "exactOriginalPages": page.candidates.count, "formAndAccountDataExcluded": true])
    }

    @MainActor
    func testPixivUgoiraKeepsTheOriginalArchiveAndFrameTiming() async throws {
        let zip = "https://i.pximg.net/img-zip-ugoira/img/2026/01/01/00/00/00/12345678_ugoira1920x1080.zip"
        let replies: [String: Any] = [
            "/ajax/illust/12345678": ["data": ArtworkBrowserFixture.metadata(type: 2)],
            "/ajax/illust/12345678/ugoira_meta": ["data": ["error": false, "body": [
                "originalSrc": zip, "src": "https://i.pximg.net/img-zip-ugoira/12345678_ugoira600x600.zip",
                "mime_type": "image/jpeg", "frames": [
                    ["file": "000000.jpg", "delay": 20], ["file": "000001.jpg", "delay": 110],
                    ["file": "000002.jpg", "delay": 50]
                ]
            ]]]
        ]
        let fixture = try await ArtworkBrowserFixture.make(replies: replies)
        defer { fixture.close() }
        try await fixture.waitUntilReady()
        try fixture.button("Find").sendActions(for: .touchUpInside)
        try await fixture.waitUntil { fixture.results.pages.count == 1 }
        let candidates = try XCTUnwrap(fixture.results.pages.first).candidates
        let animation = try XCTUnwrap(candidates.first?.pixivAnimation)
        XCTAssertEqual(candidates.count, 1)
        XCTAssertEqual(animation.zipURL.absoluteString, zip)
        XCTAssertEqual(candidates.first?.url, animation.zipURL)
        XCTAssertEqual(animation.frames.map(\.file), ["000000.jpg", "000001.jpg", "000002.jpg"])
        XCTAssertEqual(animation.frames.map(\.delay), [20, 110, 50])
        report("artwork-pixiv-ugoira", ["originalArchiveSelected": true, "frameTimingsPreserved": true,
            "previewNotSelectedAsAnimation": true, "frames": animation.frames.count])
    }

    @MainActor
    func testPixivWrongIdentityAuthRateLimitsAndOversizedRepliesStayUnselected() async throws {
        var wrong = ArtworkBrowserFixture.metadata()
        var body = try XCTUnwrap(wrong["body"] as? [String: Any])
        body["id"] = "87654321"
        wrong["body"] = body
        let cases: [([String: Any], String)] = [
            (["data": wrong], "did not expose"),
            (["status": 403, "data": ["error": true]], "needs sign-in"),
            (["data": ["error": true, "message": "ログインが必要です", "body": NSNull()]], "needs sign-in"),
            (["status": 429, "data": ["error": true]], "limiting requests"),
            (["contentLength": 2_097_153, "data": ArtworkBrowserFixture.metadata()], "safe scan limit")
        ]
        for (response, message) in cases {
            let fixture = try await ArtworkBrowserFixture.make(replies: ["/ajax/illust/12345678": response])
            defer { fixture.close() }
            try await fixture.waitUntilReady()
            try fixture.button("Find").sendActions(for: .touchUpInside)
            try await fixture.waitUntil { fixture.statusText.contains(message) }
            XCTAssertTrue(fixture.results.pages.isEmpty)
            let callCount = try await fixture.fetchCount()
            XCTAssertEqual(callCount, 1)
            XCTAssertTrue(try fixture.button("Find").isEnabled)
        }
        report("artwork-pixiv-scan-rejection", ["cases": cases.count, "wrongArtworkRejected": true,
            "authAndRateLimitsRespected": true, "oversizedResponseRejected": true])
    }

    @MainActor
    func testVisibleLoginAndChallengeNeverTriggerAnArtworkFetch() async throws {
        for (body, message) in [
            ("<form><input type='password' value='PRIVATE_FIXTURE_PASSWORD'></form>", "needs sign-in"),
            ("<div id='challenge-running'>Offline website check</div>", "visible check")
        ] {
            let fixture = try await ArtworkBrowserFixture.make(body: body)
            defer { fixture.close() }
            try await fixture.waitUntilReady()
            try fixture.button("Find").sendActions(for: .touchUpInside)
            try await fixture.waitUntil { fixture.statusText.contains(message) }
            let callCount = try await fixture.fetchCount()
            XCTAssertEqual(callCount, 0)
            XCTAssertTrue(fixture.results.pages.isEmpty)
        }
        report("artwork-login-challenge-guard", ["cases": 2, "endpointCalls": 0,
            "formValuesNotRead": true, "websiteCheckNotBypassed": true])
    }

    @MainActor
    func testWrongArtworkAndLoginPagesDisableScanningAndExternalNavigationIsBlocked() async throws {
        for url in [URL(string: "https://www.pixiv.net/artworks/87654321")!,
                    URL(string: "https://accounts.pixiv.net/login#local-step")!] {
            let fixture = try await ArtworkBrowserFixture.make(baseURL: url,
                body: "<p id='sentinel'>Local document</p><a id='external' href='https://accounts.google.com/'>External account</a>")
            defer { fixture.close() }
            try await fixture.waitUntilLoaded()
            XCTAssertFalse(try fixture.button("Find").isEnabled)
            try fixture.button("Find").sendActions(for: .touchUpInside)
            let callCount = try await fixture.fetchCount()
            XCTAssertEqual(callCount, 0)
            let browser = try fixture.browser()
            _ = try await browser.evaluateJavaScript("document.getElementById('external').click(); true")
            try await fixture.waitUntil { fixture.statusText.contains("External account sign-in is not supported") }
            XCTAssertEqual(browser.url, url)
            let retained = try await browser.evaluateJavaScript("document.getElementById('sentinel').textContent") as? String
            XCTAssertEqual(retained, "Local document")
            XCTAssertTrue(fixture.results.pages.isEmpty)
        }
        report("artwork-browser-exact-page", ["cases": 2, "otherArtworkNotScanned": true,
            "loginPageNotScanned": true, "blockedNavigationRetainsPage": true])
    }

    @MainActor
    func testJoyReactorScanKeepsOnlyTheSharedPostMedia() async throws {
        let original = "https://img10.joyreactor.cc/pics/post/full/fixture-123.gif"
        let body = """
        <img src='https://img10.joyreactor.cc/pics/avatar/user.png'>
        <div class='postContainer' id='postContainer7654321'>
          <a href='/post/7654321'>Shared post</a><div class='post_content'>
          <a href='\(original)'><img src='https://img10.joyreactor.cc/pics/post/fixture-preview-123.jpg'></a>
          <div class='comment'><img src='https://img10.joyreactor.cc/pics/post/comment-image.jpg'></div>
          </div></div>
        <div class='postContainer' id='postContainer9999999'><a href='/post/9999999'>Other post</a>
          <div class='post_content'><img src='https://img10.joyreactor.cc/pics/post/unrelated.gif'></div></div>
        """
        let fixture = try await ArtworkBrowserFixture.make(postURL: ArtworkBrowserFixture.joy, body: body)
        defer { fixture.close() }
        try await fixture.waitUntilReady()
        try fixture.button("Find").sendActions(for: .touchUpInside)
        try await fixture.waitUntil { fixture.results.pages.count == 1 }
        let page = try XCTUnwrap(fixture.results.pages.first)
        XCTAssertEqual(page.candidates.map(\.url.absoluteString), [original])
        XCTAssertEqual(page.candidates.first?.sourcePageURL, ArtworkBrowserFixture.joy)
        XCTAssertEqual(page.candidates.first?.mimeType, "image/gif")
        report("artwork-joy-scoped-scan", ["originalGIFSelected": true,
            "commentsAndRecommendationsExcluded": true, "avatarAndPreviewExcluded": true])
    }

    @MainActor
    func testRule34TextShareAndBrowserFindThePostOriginal() async throws {
        let post = try XCTUnwrap(URL(string: "https://rule34.xxx/index.php?page=post&s=view&id=123456"))
        let original = "https://us.rule34.xxx/images/42/animation.gif"
        XCTAssertEqual(try SharedBrowserInput.link(inSharedText: "Shared post: " + post.absoluteString), post)
        let body = """
        <div id="comments"><div class="link-list"><a href="/images/42/comment.gif">Original image</a></div></div>
        <img id="image" data-src="https://wimg.rule34.xxx/samples/42/sample_animation.jpg">
        <div class="link-list"><a href="\(original)"><strong>Original image</strong></a></div>
        """
        let fixture = try await ArtworkBrowserFixture.make(postURL: post, body: body)
        defer { fixture.close() }
        // This post starts a fresh WebKit process on the hosted simulator.
        try await fixture.waitUntilReady(timeout: 35)
        try fixture.button("Find").sendActions(for: .touchUpInside)
        try await fixture.waitUntil { fixture.results.pages.count == 1 }
        let result = try XCTUnwrap(fixture.results.pages.first)
        XCTAssertEqual(result.candidates.map(\.url.absoluteString), [original])
        XCTAssertEqual(result.candidates.first?.sourcePageURL, post)
        XCTAssertTrue(result.candidates.first?.isOriginalGIF == true)
    }

    @MainActor
    func testReturnAndCloseInvalidateLateScansWithoutDeliveringAResult() async throws {
        let fixture = try await ArtworkBrowserFixture.make(replies: ["/ajax/illust/12345678": ["data": ArtworkBrowserFixture.metadata()]])
        defer { fixture.close() }
        try await fixture.waitUntilReady()
        fixture.controller.fixtureScanCompletionDelayNanoseconds = 300_000_000
        try fixture.button("Find").sendActions(for: .touchUpInside)
        try await fixture.waitUntilAsync { try await fixture.fetchCount() == 1 }
        try fixture.button("Return").sendActions(for: .touchUpInside)
        try await fixture.waitUntilReady()
        try await Task.sleep(nanoseconds: 350_000_000)
        XCTAssertTrue(fixture.results.pages.isEmpty)
        XCTAssertEqual(try fixture.browser().url, ArtworkBrowserFixture.pixiv)
        let close = try fixture.button("Close")
        close.sendActions(for: .touchUpInside)
        close.sendActions(for: .touchUpInside)
        XCTAssertEqual(fixture.results.cancellations, 1)
        XCTAssertTrue(fixture.results.pages.isEmpty)
        XCTAssertNil(fixture.controller.webView)
        report("artwork-browser-cancellation", ["staleScanIgnored": true,
            "originalPageRetained": true, "cancellationCount": 1])
    }

    @MainActor
    func testOwnedSessionReopensAndClearsOnlyAfterLeavingTheWebsite() async throws {
        let store = WKWebsiteDataStore(forIdentifier: UUID())
        let first = try await ArtworkBrowserFixture.make(dataStore: store)
        try await first.waitUntilReady()
        let cookie = try XCTUnwrap(HTTPCookie(properties: [.domain: "www.pixiv.net", .path: "/",
            .name: "KimikoOfflineFixture", .value: "local-only", .secure: "TRUE",
            .expires: Date().addingTimeInterval(600)]))
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            store.httpCookieStore.setCookie(cookie) { continuation.resume() }
        }
        first.close()
        let second = try await ArtworkBrowserFixture.make(dataStore: store)
        defer { second.close() }
        try await second.waitUntilReady()
        let before = await cookies(in: store)
        XCTAssertTrue(before.contains { $0.name == cookie.name })
        try second.button("ClearSignIn").sendActions(for: .touchUpInside)
        XCTAssertFalse(try second.button("Find").isEnabled)
        try await second.waitUntil { second.controller.fixtureResetCompletions == 1 }
        try await second.waitUntilReady()
        let after = await cookies(in: store)
        XCTAssertFalse(after.contains { $0.name == cookie.name })
        XCTAssertTrue(second.controller.fixtureResetAtBlankPage)
        XCTAssertEqual(second.controller.postURL, ArtworkBrowserFixture.pixiv)
        XCTAssertTrue(second.results.pages.isEmpty)
        report("artwork-browser-session", ["localSessionReused": true,
            "leftWebsiteBeforeClearing": true, "localCookieRemoved": true, "originalPageReloaded": true])
    }

    @MainActor
    func testFailedLookupWaitsForExplicitRecoveryAndCloseKeepsTheOriginalPage() async throws {
        for page in [ArtworkBrowserFixture.pixiv, ArtworkBrowserFixture.joy] {
            let controller = try makeAction(postURL: page)
            var opened: [URL] = []
            controller.fixturePrepareArtworkBrowser = { browser in
                opened.append(browser.postURL)
                browser.fixtureHTML = ArtworkBrowserFixture.html("<p>Offline recovery fixture</p>")
            }
            controller.loadViewIfNeeded()
            let primary = try button("SafariDownloadPrimary", in: controller.view)
            try await waitUntil { primary.configuration?.title == "Open page in Kimiko" }
            XCTAssertNil(controller.presentedViewController)
            XCTAssertTrue(opened.isEmpty)
            let host = try await ArtworkBrowserWindow.make(controller)
            defer { host.close() }
            try await waitUntil { controller.view.window != nil }
            XCTAssertNil(controller.presentedViewController)
            primary.sendActions(for: .touchUpInside)
            try await waitUntil { controller.presentedViewController is ShareArtworkBrowserViewController }
            let first = try XCTUnwrap(controller.presentedViewController as? ShareArtworkBrowserViewController)
            let oldPresentation = try XCTUnwrap(first.presentationController)
            XCTAssertEqual(first.postURL, page)
            XCTAssertEqual(opened, [page])
            try button("KimikoArtworkBrowserClose", in: first.view).sendActions(for: .touchUpInside)
            try await waitUntil { controller.presentedViewController == nil }
            XCTAssertEqual(primary.configuration?.title, "Open page in Kimiko")
            XCTAssertTrue(primary.isEnabled)
            XCTAssertTrue(controller.fixtureSavedPhotoIdentifiers.isEmpty)
            primary.sendActions(for: .touchUpInside)
            try await waitUntil { controller.presentedViewController is ShareArtworkBrowserViewController }
            let second = try XCTUnwrap(controller.presentedViewController as? ShareArtworkBrowserViewController)
            controller.presentationControllerDidDismiss(oldPresentation)
            XCTAssertTrue(controller.presentedViewController === second)
            XCTAssertEqual(opened, [page, page])
            try button("SafariDownloadClose", in: controller.view).sendActions(for: .touchUpInside)
            try await waitUntil { controller.presentedViewController == nil }
            XCTAssertFalse(primary.isEnabled)
        }
        report("artwork-share-recovery", ["sites": 2, "explicitButtonRequired": true,
            "originalPageRetainedOnClose": true, "staleDismissalIgnored": true, "dismissalDoesNotSave": true])
    }

    @MainActor
    func testVerifiedArtworkBrowserResultReturnsToShareChoicesWithoutSaving() async throws {
        let controller = try makeAction(postURL: ArtworkBrowserFixture.pixiv)
        let script = try ArtworkBrowserFixture.fetchScript(["/ajax/illust/12345678": ["data": ArtworkBrowserFixture.metadata()]])
        controller.fixturePrepareArtworkBrowser = { browser in
            browser.fixtureHTML = ArtworkBrowserFixture.html("<p>Offline shared artwork</p>")
            browser.fixtureDocumentEndScript = script
        }
        let host = try await ArtworkBrowserWindow.make(controller)
        defer { host.close() }
        let primary = try button("SafariDownloadPrimary", in: controller.view)
        try await waitUntil { primary.configuration?.title == "Open page in Kimiko" && primary.isEnabled }
        primary.sendActions(for: .touchUpInside)
        try await waitUntil { controller.presentedViewController is ShareArtworkBrowserViewController }
        let browser = try XCTUnwrap(controller.presentedViewController as? ShareArtworkBrowserViewController)
        let find = try button("KimikoArtworkBrowserFind", in: browser.view)
        try await waitUntil { find.isEnabled }
        find.sendActions(for: .touchUpInside)
        try await waitUntil { controller.presentedViewController == nil && primary.isEnabled }
        XCTAssertNotNil(findView("SafariMediaChoice0", in: controller.view))
        XCTAssertEqual((findView("DylanSharedInputKind", in: controller.view) as? UILabel)?.text, "Kimiko page scanned")
        XCTAssertTrue(controller.fixtureSavedPhotoIdentifiers.isEmpty)
        XCTAssertNil(browser.webView)
        try button("SafariDownloadClose", in: controller.view).sendActions(for: .touchUpInside)
        report("artwork-share-result", ["verifiedSourceReturnedToChoices": true,
            "browserStoppedAfterResult": true, "automaticDownloadOrSave": false])
    }

    @MainActor
    func testObservedGoogleRedirectRecoveryKeepsOnlyAuthorizedArtworkIdentity() async throws {
        let pixiv = ArtworkBrowserFixture.pixiv, joy = ArtworkBrowserFixture.joy
        let cases: [(URL, URL, URL?)] = [
            (URL(string: "https://share.google/localToken")!, pixiv, pixiv),
            (URL(string: "https://search.app/localToken")!, joy, joy),
            (pixiv, URL(string: "https://www.pixiv.net/artworks/87654321")!, pixiv),
            (joy, URL(string: "https://joyreactor.com/post/7654321")!, joy),
            (URL(string: "https://share.google.evil.test/localToken")!, pixiv, nil),
            (URL(string: "https://example.test/shared-link")!, pixiv, nil),
            (URL(string: "https://share.google/localToken")!, URL(string: "http://www.pixiv.net/artworks/12345678")!, nil)
        ]
        for (original, observed, expected) in cases {
            let controller = try makeAction(postURL: original)
            controller.fixtureSharedLinkLookup = { _ in
                throw ArtworkLookupFailure(pageURL: observed, underlying: SharedLinkDiscoveryError.noVideo)
            }
            var opened: [URL] = []
            controller.fixturePrepareArtworkBrowser = { browser in
                opened.append(browser.postURL)
                browser.fixtureHTML = ArtworkBrowserFixture.html("<p>Offline resolved artwork</p>")
            }
            controller.loadViewIfNeeded()
            let primary = try button("SafariDownloadPrimary", in: controller.view)
            try await waitUntil { primary.isEnabled }
            XCTAssertNil(controller.presentedViewController)
            XCTAssertTrue(opened.isEmpty)
            if let expected {
                XCTAssertEqual(primary.configuration?.title, "Open page in Kimiko")
                let host = try await ArtworkBrowserWindow.make(controller)
                defer { host.close() }
                primary.sendActions(for: .touchUpInside)
                try await waitUntil { controller.presentedViewController is ShareArtworkBrowserViewController }
                let browser = try XCTUnwrap(controller.presentedViewController as? ShareArtworkBrowserViewController)
                XCTAssertEqual(browser.postURL, expected)
                XCTAssertEqual(opened, [expected])
                try button("SafariDownloadClose", in: controller.view).sendActions(for: .touchUpInside)
                try await waitUntil { controller.presentedViewController == nil }
            } else {
                XCTAssertEqual(primary.configuration?.title, "Check shared link again")
                try button("SafariDownloadClose", in: controller.view).sendActions(for: .touchUpInside)
            }
            XCTAssertTrue(controller.fixtureSavedPhotoIdentifiers.isEmpty)
        }
        report("artwork-google-redirect-recovery", ["cases": cases.count,
            "observedGoogleDestinationUsed": true, "originalPostIdentityPreserved": true,
            "lookalikeAndArbitraryOriginsRejected": true, "automaticBrowserPresentation": false])
    }

    @MainActor
    func testMainBrowserUsesTheSamePixivScannerWithoutSelectingPagePreviews() async throws {
        let (model, host) = try await makeMainBrowser(replies: [
            "/ajax/illust/12345678": ["data": ArtworkBrowserFixture.metadata()]
        ])
        defer { model.webView.stopLoading(); model.webView.navigationDelegate = nil; host.close() }
        let before = try await ArtworkBrowserFixture.evaluate("globalThis.__artworkFixtureCalls.length", in: model.webView) as? Int
        XCTAssertEqual(before, 0)
        model.findMedia()
        try await waitUntil { !model.isScanning && model.showCandidates }
        XCTAssertEqual(model.candidates.map(\.url.absoluteString), [ArtworkBrowserFixture.original(0)])
        XCTAssertEqual(model.candidates.first?.sourcePageURL, ArtworkBrowserFixture.pixiv)
        XCTAssertNil(model.errorMessage)
        let calls = try await ArtworkBrowserFixture.evaluate("globalThis.__artworkFixtureCalls.length", in: model.webView) as? Int
        XCTAssertEqual(calls, 1)
        report("artwork-main-browser-scanner", ["explicitFindRequired": true,
            "sameBoundedPixivScanner": true, "originalSelected": true, "pagePreviewsIgnored": true])
    }

    @MainActor
    func testMainBrowserNavigationCancelsThePendingPixivScan() async throws {
        let (model, host) = try await makeMainBrowser(replies: [
            "/ajax/illust/12345678": ["data": ArtworkBrowserFixture.metadata(), "delayMS": 400]
        ])
        defer { model.webView.stopLoading(); model.webView.navigationDelegate = nil; host.close() }
        model.findMedia()
        try await waitUntilAsync {
            let count = try await ArtworkBrowserFixture.evaluate("globalThis.__artworkFixtureCalls.length", in: model.webView) as? Int
            return count == 1
        }
        let other = URL(string: "https://www.pixiv.net/artworks/87654321")!
        model.webView.loadHTMLString(ArtworkBrowserFixture.html("<p>Other offline artwork</p>"), baseURL: other)
        try await waitUntil { model.currentURL == other && !model.isLoading && !model.isScanning }
        try await Task.sleep(nanoseconds: 450_000_000)
        XCTAssertTrue(model.candidates.isEmpty)
        XCTAssertFalse(model.showCandidates)
        XCTAssertEqual(model.currentURL, other)
        report("artwork-main-browser-cancellation", ["pendingRequestCancelled": true,
            "lateResultIgnored": true, "newPageDoesNotReceiveOldMedia": true])
    }

    @MainActor
    private func makeMainBrowser(replies: [String: Any]) async throws -> (MediaBrowserModel, ArtworkBrowserWindow) {
        let model = MediaBrowserModel()
        model.webView.configuration.userContentController.addUserScript(WKUserScript(
            source: try ArtworkBrowserFixture.fetchScript(replies), injectionTime: .atDocumentEnd,
            forMainFrameOnly: true, in: .defaultClient))
        let controller = UIViewController()
        controller.view = model.webView
        let host = try await ArtworkBrowserWindow.make(controller)
        model.webView.loadHTMLString(ArtworkBrowserFixture.html("<img src='https://i.pximg.net/unrelated-preview.jpg'><p>Offline main browser</p>"),
                                    baseURL: ArtworkBrowserFixture.pixiv)
        try await waitUntil { model.currentURL == ArtworkBrowserFixture.pixiv && model.committedURL != nil && !model.isLoading }
        return (model, host)
    }

    @MainActor
    private func makeAction(postURL: URL) throws -> ActionViewController {
        let controller = ActionViewController()
        let item = NSExtensionItem()
        item.attachments = [NSItemProvider(item: postURL as NSURL, typeIdentifier: UTType.url.identifier)]
        controller.fixtureSharedItems = [item]
        controller.fixtureEndingContext = ShareRequestEndingContext()
        controller.fixtureSharedLinkLookup = { _ in throw SharedLinkDiscoveryError.noVideo }
        controller.fixturePreviewLoader = { _ in nil }
        controller.fixtureSizeLookup = { _ in nil }
        return controller
    }

    @MainActor
    private func cookies(in store: WKWebsiteDataStore) async -> [HTTPCookie] {
        await withCheckedContinuation { continuation in
            store.httpCookieStore.getAllCookies { continuation.resume(returning: $0) }
        }
    }

    @MainActor
    private func button(_ identifier: String, in view: UIView) throws -> UIButton {
        try XCTUnwrap(findView(identifier, in: view) as? UIButton)
    }

    @MainActor
    private func findView(_ identifier: String, in view: UIView) -> UIView? {
        if view.accessibilityIdentifier == identifier { return view }
        return view.subviews.lazy.compactMap { self.findView(identifier, in: $0) }.first
    }

    @MainActor
    private func waitUntil(_ predicate: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(12)
        while Date() < deadline {
            if predicate() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("The offline artwork Share flow did not reach its expected state.")
        throw NSError(domain: "ArtworkShareFixture", code: 2)
    }

    @MainActor
    private func waitUntilAsync(_ predicate: () async throws -> Bool) async throws {
        let deadline = Date().addingTimeInterval(12)
        while Date() < deadline {
            if try await predicate() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("The offline main artwork browser did not issue its expected query.")
        throw NSError(domain: "ArtworkShareFixture", code: 3)
    }

    private func report(_ label: String, _ fields: [String: Any]) {
        var result = fields
        result["fixtureOnly"] = true
        result["liveSiteTested"] = false
        guard let data = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]) else { return }
        print("BROWSER_RUNTIME_REPORT " + label + " " + String(decoding: data, as: UTF8.self))
    }
}

@MainActor
private final class ArtworkBrowserResults {
    var pages: [PageMediaResult] = []
    var cancellations = 0
}

@MainActor
private final class ArtworkBrowserFixture {
    static let pixiv = URL(string: "https://www.pixiv.net/en/artworks/12345678?from=fixture%2Bshare")!
    static let joy = URL(string: "https://joyreactor.cc/post/7654321")!
    let controller: ShareArtworkBrowserViewController
    let results = ArtworkBrowserResults()
    private var host: ArtworkBrowserWindow?

    static func original(_ index: Int) -> String {
        "https://i.pximg.net/img-original/img/2026/01/01/00/00/00/12345678_p\(index).jpg"
    }

    static func metadata(type: Int = 0, pageCount: Int = 1) -> [String: Any] {
        ["error": false, "body": ["id": "12345678", "title": "Local artwork", "illustType": type,
            "pageCount": pageCount, "width": 1200, "height": 1600,
            "urls": ["original": original(0)], "userName": "PRIVATE_FIXTURE_ACCOUNT",
            "description": "PRIVATE_FIXTURE_DESCRIPTION"]]
    }

    static func make(postURL: URL = pixiv, baseURL: URL? = nil,
                     body: String = "<p>Offline artwork fixture</p>", replies: [String: Any] = [:],
                     dataStore: WKWebsiteDataStore? = nil) async throws -> ArtworkBrowserFixture {
        let fixture = try ArtworkBrowserFixture(postURL: postURL, baseURL: baseURL,
            body: body, replies: replies, dataStore: dataStore)
        fixture.host = try await ArtworkBrowserWindow.make(fixture.controller)
        return fixture
    }

    private init(postURL: URL, baseURL: URL?, body: String, replies: [String: Any], dataStore: WKWebsiteDataStore?) throws {
        let values = results
        controller = try ShareArtworkBrowserViewController(postURL: postURL,
            onResult: { values.pages.append($0) }, onCancel: { values.cancellations += 1 })
        controller.fixtureHTML = Self.html(body)
        controller.fixtureBaseURL = baseURL
        controller.fixtureWebsiteDataStore = dataStore
        controller.fixtureDocumentEndScript = try Self.fetchScript(replies)
    }

    static func html(_ body: String) -> String {
        """
        <!doctype html><html><head><meta name='viewport' content='width=device-width,initial-scale=1'>
        <meta http-equiv='Content-Security-Policy' content="default-src 'none'; style-src 'unsafe-inline'">
        <title>Offline artwork fixture</title></head><body>\(body)</body></html>
        """
    }

    static func fetchScript(_ replies: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: replies, options: [.sortedKeys])
        let encoded = String(decoding: data, as: UTF8.self)
        return """
        globalThis.__artworkFixtureCalls = [];
        globalThis.fetch = async (raw, options) => {
          const url = new URL(raw), replies = \(encoded);
          globalThis.__artworkFixtureCalls.push({path:url.pathname,credentials:options.credentials,redirect:options.redirect});
          const reply = replies[url.pathname];
          if (!reply) throw new Error('An unconfigured offline endpoint was requested');
          if (reply.delayMS) await new Promise((resolve, reject) => {
            const timer = setTimeout(resolve, reply.delayMS);
            options.signal.addEventListener('abort', () => {clearTimeout(timer); reject(new Error('Offline scan cancelled'));}, {once:true});
          });
          const status = reply.status || 200;
          const headers = new Headers({'content-type':'application/json'});
          if (reply.contentLength) headers.set('content-length', String(reply.contentLength));
          return {url:url.href,status:status,ok:status >= 200 && status < 300,headers:headers,
            body:new Response(JSON.stringify(reply.data || {})).body};
        };
        """
    }

    static func evaluate(_ source: String, in browser: WKWebView) async throws -> Any {
        try await withCheckedThrowingContinuation { continuation in
            browser.evaluateJavaScript(source, in: nil, in: .defaultClient) { continuation.resume(with: $0) }
        }
    }

    func close() { controller.stop(); host?.close(); host = nil }
    func browser() throws -> WKWebView { try XCTUnwrap(controller.webView) }
    func button(_ suffix: String) throws -> UIButton {
        try XCTUnwrap(findView("KimikoArtworkBrowser" + suffix, in: controller.view) as? UIButton)
    }
    var statusText: String { (findView("KimikoArtworkBrowserStatus", in: controller.view) as? UILabel)?.text ?? "" }
    func fetchCount() async throws -> Int {
        let value = try await Self.evaluate("globalThis.__artworkFixtureCalls.length", in: browser())
        return try XCTUnwrap(value as? Int)
    }
    private func findView(_ identifier: String, in view: UIView) -> UIView? {
        if view.accessibilityIdentifier == identifier { return view }
        return view.subviews.lazy.compactMap { self.findView(identifier, in: $0) }.first
    }
    func waitUntilReady(timeout: TimeInterval = 12) async throws {
        let find = try button("Find")
        try await waitUntil(timeout: timeout) { find.isEnabled }
    }
    func waitUntilLoaded() async throws {
        let browser = try browser()
        try await waitUntil { !browser.isLoading && !statusText.hasPrefix("Loading") }
    }
    func waitUntil(timeout: TimeInterval = 12, _ predicate: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if predicate() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("The offline artwork browser did not reach its expected state: \(statusText)")
        throw NSError(domain: "ArtworkBrowserFixture", code: 2)
    }
    func waitUntilAsync(_ predicate: () async throws -> Bool) async throws {
        let deadline = Date().addingTimeInterval(12)
        while Date() < deadline {
            if try await predicate() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("The offline artwork browser did not finish its expected query.")
        throw NSError(domain: "ArtworkBrowserFixture", code: 3)
    }
}

@MainActor
private final class ArtworkBrowserWindow {
    let window: UIWindow
    private weak var previous: UIWindow?
    static func make(_ controller: UIViewController) async throws -> ArtworkBrowserWindow {
        let deadline = Date().addingTimeInterval(5)
        while !UIApplication.shared.connectedScenes.contains(where: { $0 is UIWindowScene }), Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        return ArtworkBrowserWindow(scene: scene, controller: controller)
    }
    private init(scene: UIWindowScene, controller: UIViewController) {
        previous = scene.windows.first { $0.isKeyWindow }
        window = UIWindow(windowScene: scene)
        window.frame = scene.coordinateSpace.bounds
        window.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.normal.rawValue + 1)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        controller.view.layoutIfNeeded()
    }
    func close() {
        window.isHidden = true
        window.rootViewController = nil
        previous?.makeKey()
    }
}
