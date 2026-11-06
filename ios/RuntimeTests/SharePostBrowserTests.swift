import XCTest
import UIKit
import WebKit
@testable import DylanDownloader

/// Actual Share browser/controller and WK scanner, with offline documents.
/// No website account is used and no fixture may fetch its media URLs.
final class SharePostBrowserTests: XCTestCase {
    @MainActor
    func testExactSharedPostMP4ReturnsOneValidatedResult() async throws {
        let media = "https://video.twimg.com/ext_tw_video/fixture/pu/vid/original.mp4?sig=fixture%2Bvalue"
        let fixture = try await SharePostBrowserFixture.make(body: SharePostBrowserFixture.article(
            "<video preload='none' src='\(media)'></video>"))
        defer { fixture.close() }
        try await fixture.waitUntilReady()
        XCTAssertGreaterThan(try fixture.browser().bounds.height, 100)
        XCTAssertEqual(try fixture.address().text, SharePostBrowserFixture.page.absoluteString)
        try fixture.button("DylanPostBrowserFind").sendActions(for: .touchUpInside)
        try await fixture.waitUntil { fixture.results.pages.count == 1 }
        let result = try XCTUnwrap(fixture.results.pages.first)
        XCTAssertEqual(result.mode, .xPost)
        XCTAssertEqual(result.pageURL, SharePostBrowserFixture.page)
        XCTAssertEqual(result.candidates.count, 1)
        XCTAssertEqual(result.candidates.first?.url.absoluteString, media)
        XCTAssertEqual(result.candidates.first?.sourcePageURL, SharePostBrowserFixture.page)
        XCTAssertEqual(result.candidates.first?.kind, .video)
        XCTAssertEqual(fixture.results.cancellations, 0)
        XCTAssertNil(fixture.controller.webView)
        try fixture.button("DylanPostBrowserFind").sendActions(for: .touchUpInside)
        XCTAssertEqual(fixture.results.pages.count, 1)
        report("share-post-browser", ["exactPostVideoAccepted": true,
            "mediaURLUnchanged": true, "callbackCount": 1, "visibleWebView": true])
    }

    @MainActor
    func testSharedPostFragmentNavigationStillReturnsItsMP4WithQueryPreserved() async throws {
        let media = "https://video.twimg.com/ext_tw_video/fixture/pu/vid/fragment-original.mp4?sig=fixture%2Bvalue"
        let destination = URL(string: SharePostBrowserFixture.page.absoluteString + "#video-step%2Bstate")!
        let body = SharePostBrowserFixture.article("""
        <p id='fragment-sentinel'>Offline post fixture</p>
        <a id='post-fragment' href='#video-step%2Bstate'>Next local step</a>
        <video preload='none' src='\(media)'></video>
        """)
        let fixture = try await SharePostBrowserFixture.make(body: body)
        defer { fixture.close() }
        try await fixture.waitUntilReady()
        let browser = try fixture.browser(), address = try fixture.address()
        let find = try fixture.button("DylanPostBrowserFind")

        // Exercise a real same-document WK navigation before running the
        // actual page scanner. CSP blocks all media/network loads in the fixture.
        _ = try await browser.evaluateJavaScript("document.getElementById('post-fragment').click(); true")
        try await fixture.waitUntil {
            browser.url == destination && address.text == destination.absoluteString
                && !browser.isLoading && find.isEnabled
        }
        let retainedDocument = try await browser.evaluateJavaScript("document.getElementById('fragment-sentinel')?.textContent")
        XCTAssertEqual(retainedDocument as? String, "Offline post fixture")
        XCTAssertEqual(browser.url, destination, "The browser must retain the raw fragment-bearing URL.")
        XCTAssertEqual(URLComponents(url: destination, resolvingAgainstBaseURL: false)?.percentEncodedQuery,
                       "test=fixture%2Bquery")

        find.sendActions(for: .touchUpInside)
        try await fixture.waitUntil { fixture.results.pages.count == 1 }
        let result = try XCTUnwrap(fixture.results.pages.first)
        XCTAssertEqual(result.mode, .xPost)
        XCTAssertEqual(result.pageURL, SharePostBrowserFixture.page)
        XCTAssertNil(result.pageURL.fragment)
        XCTAssertEqual(URLComponents(url: result.pageURL, resolvingAgainstBaseURL: false)?.percentEncodedQuery,
                       "test=fixture%2Bquery")
        XCTAssertEqual(result.candidates.count, 1)
        XCTAssertEqual(result.candidates.first?.url.absoluteString, media)
        XCTAssertEqual(result.candidates.first?.sourcePageURL, SharePostBrowserFixture.page)
        XCTAssertEqual(result.candidates.first?.kind, .video)
        XCTAssertEqual(fixture.results.cancellations, 0)
        XCTAssertNil(fixture.controller.webView)
        find.sendActions(for: .touchUpInside)
        XCTAssertEqual(fixture.results.pages.count, 1)
        report("share-post-browser-post-fragment", ["sameDocumentNavigationRetained": true,
            "fragmentPostVideoAccepted": true, "queryPreserved": true,
            "mediaURLUnchanged": true, "callbackCount": 1, "accountSignInTested": false])
    }

    @MainActor
    func testSharedPostHLSAndGIFReachExistingDownloadPolicy() async throws {
        let hls = "https://video.twimg.com/ext_tw_video/fixture/pu/pl/master.m3u8?sig=fixture%2Bvalue"
        let cases: [(String, String, Bool)] = [
            ("<video src='blob:https://x.com/fixture'><source src='\(hls)'></video>", hls, true),
            ("<div data-testid='videoPlayer'><img src='https://pbs.twimg.com/tweet_video_thumb/OwnedGIF.jpg'></div>",
             "https://video.twimg.com/tweet_video/OwnedGIF.mp4", false)
        ]
        for (body, expected, stream) in cases {
            let fixture = try await SharePostBrowserFixture.make(body: SharePostBrowserFixture.article(body))
            defer { fixture.close() }
            try await fixture.waitUntilReady()
            try fixture.button("DylanPostBrowserFind").sendActions(for: .touchUpInside)
            try await fixture.waitUntil { fixture.results.pages.count == 1 }
            let candidate = try XCTUnwrap(fixture.results.pages.first?.candidates.first)
            XCTAssertEqual(candidate.url.absoluteString, expected)
            XCTAssertEqual(candidate.sourcePageURL, SharePostBrowserFixture.page)
            XCTAssertEqual(candidate.kind, stream ? .stream : .video)
            XCTAssertEqual(HLSDownloadPolicy.canDownload(candidate), stream)
        }
        report("share-post-browser-media", ["hlsCanUseExistingAssembler": true,
            "gifIsMP4Animation": true, "cases": 2])
    }

    @MainActor
    func testQuotedPostAndMismatchedNavigationCannotSupplyResult() async throws {
        let quoted = """
        <div data-testid='quoteTweet'><a href='/other/status/987654321'><time>Other</time></a>
        <video preload='none' src='https://video.twimg.com/other.mp4'></video></div>
        """
        let fixture = try await SharePostBrowserFixture.make(body: SharePostBrowserFixture.article(quoted))
        defer { fixture.close() }
        try await fixture.waitUntilReady()
        let find = try fixture.button("DylanPostBrowserFind")
        find.sendActions(for: .touchUpInside)
        try await fixture.waitUntil { find.isEnabled }
        XCTAssertTrue(fixture.results.pages.isEmpty)
        XCTAssertTrue(try fixture.status().text?.contains("did not find") ?? false)

        let other = URL(string: "https://x.com/other/status/987654321")!
        try fixture.load(body: "<article><a href='\(other)'><time>Other</time></a>" +
                         "<video preload='none' src='https://video.twimg.com/other.mp4'></video></article>", at: other)
        try await fixture.waitUntilLoaded()
        XCTAssertFalse(find.isEnabled)
        XCTAssertTrue(try fixture.button("DylanPostBrowserReturn").isEnabled)
        find.sendActions(for: .touchUpInside)
        XCTAssertTrue(fixture.results.pages.isEmpty)
        report("share-post-browser-ownership", ["quotedMediaRejected": true,
            "otherPostRejected": true, "originalPostRetained": true])
    }

    @MainActor
    func testUnloadedPlayerAndNavigationFailureKeepRecoveryControls() async throws {
        let fixture = try await SharePostBrowserFixture.make(body: SharePostBrowserFixture.article("<video></video>"))
        defer { fixture.close() }
        try await fixture.waitUntilReady()
        let find = try fixture.button("DylanPostBrowserFind")
        find.sendActions(for: .touchUpInside)
        try await fixture.waitUntil { find.isEnabled }
        XCTAssertTrue(fixture.results.pages.isEmpty)
        XCTAssertTrue(try fixture.status().text?.contains("player is present") ?? false)
        try fixture.button("KimikoPostBrowserCopyDiagnostics").sendActions(for: .touchUpInside)
        let diagnostic = try XCTUnwrap(UIPasteboard.general.string)
        XCTAssertTrue(diagnostic.contains("Stage: owned X browser"))
        XCTAssertTrue(diagnostic.contains("scans=1"))
        XCTAssertTrue(diagnostic.contains("Players detected: 1"))
        XCTAssertFalse(diagnostic.contains(SharePostBrowserFixture.page.absoluteString))
        let browser = try fixture.browser()
        let completedNavigation = try XCTUnwrap(fixture.controller.fixtureActiveNavigation)
        let cancellation = NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)
        fixture.controller.webView(browser, didFailProvisionalNavigation: completedNavigation, withError: cancellation)
        XCTAssertEqual(fixture.controller.fixtureCommittedURL, SharePostBrowserFixture.page)
        XCTAssertTrue(find.isEnabled)

        // A stale or unassociated cancellation must not settle the new load.
        try fixture.button("DylanPostBrowserReturn").sendActions(for: .touchUpInside)
        let currentNavigation = try XCTUnwrap(fixture.controller.fixtureActiveNavigation)
        XCTAssertFalse(currentNavigation === completedNavigation)
        XCTAssertTrue(try fixture.spinner().isAnimating)
        fixture.controller.webView(browser, didFailProvisionalNavigation: completedNavigation, withError: cancellation)
        fixture.controller.webView(browser, didFailProvisionalNavigation: nil, withError: cancellation)
        XCTAssertTrue(try fixture.spinner().isAnimating)
        XCTAssertTrue(fixture.controller.fixtureActiveNavigation === currentNavigation)
        browser.stopLoading()
        fixture.controller.webView(browser, didFailProvisionalNavigation: currentNavigation, withError: cancellation)
        XCTAssertFalse(try fixture.spinner().isAnimating)
        XCTAssertFalse(find.isEnabled)
        XCTAssertTrue(try fixture.button("DylanPostBrowserReturn").isEnabled)
        try fixture.button("DylanPostBrowserReturn").sendActions(for: .touchUpInside)
        try await fixture.waitUntilReady()

        fixture.controller.webView(browser, didFailProvisionalNavigation: nil,
            withError: NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut))
        XCTAssertFalse(find.isEnabled)
        XCTAssertTrue(try fixture.button("DylanPostBrowserReturn").isEnabled)
        XCTAssertTrue(try fixture.button("DylanPostBrowserClose").isEnabled)
        try fixture.button("DylanPostBrowserReturn").sendActions(for: .touchUpInside)
        try await fixture.waitUntilReady()
        XCTAssertTrue(find.isEnabled)
        fixture.controller.webViewWebContentProcessDidTerminate(browser)
        XCTAssertFalse(find.isEnabled)
        XCTAssertTrue(try fixture.button("DylanPostBrowserReturn").isEnabled)
        XCTAssertTrue(fixture.results.pages.isEmpty)
        report("share-post-browser-recovery", ["pendingPlayerCanRetry": true,
            "navigationFailureCanReload": true, "terminatedPageCanReload": true,
            "activeCancellationStopsLoading": true, "staleCancellationIgnored": true,
            "completedPageSurvivesCancellation": true])
    }

    @MainActor
    func testStopIgnoresPendingScannerCompletion() async throws {
        let fixture = try await SharePostBrowserFixture.make(body: SharePostBrowserFixture.article(
            "<video preload='none' src='https://video.twimg.com/owned.mp4'></video>"))
        defer { fixture.close() }
        fixture.controller.fixtureScanCompletionDelayNanoseconds = 200_000_000
        try await fixture.waitUntilReady()
        try fixture.button("DylanPostBrowserFind").sendActions(for: .touchUpInside)
        fixture.controller.stop()
        fixture.controller.stop()
        try await Task.sleep(nanoseconds: 350_000_000)
        XCTAssertTrue(fixture.results.pages.isEmpty)
        XCTAssertEqual(fixture.results.cancellations, 0)
        XCTAssertNil(fixture.controller.webView)
        for identifier in ["DylanPostBrowserFind", "DylanPostBrowserReturn", "DylanPostBrowserClose"] {
            XCTAssertFalse(try fixture.button(identifier).isEnabled)
        }
        report("share-post-browser-stop", ["lateScannerCompletionIgnored": true,
            "idempotentStop": true, "webViewDetached": true])
    }

    @MainActor
    func testReturnInvalidatesPendingScanAndCloseCancelsOnlyOnce() async throws {
        let fixture = try await SharePostBrowserFixture.make(body: SharePostBrowserFixture.article(
            "<video preload='none' src='https://video.twimg.com/owned.mp4'></video>"))
        defer { fixture.close() }
        fixture.controller.fixtureScanCompletionDelayNanoseconds = 200_000_000
        try await fixture.waitUntilReady()
        try fixture.button("DylanPostBrowserFind").sendActions(for: .touchUpInside)
        // This calls the real Return action, invalidating the old scan before
        // the next document starts. The replacement fixture has no media.
        fixture.controller.fixtureHTML = SharePostBrowserFixture.html(SharePostBrowserFixture.article("<video></video>"))
        fixture.controller.fixtureBaseURL = nil
        try fixture.button("DylanPostBrowserReturn").sendActions(for: .touchUpInside)
        try await fixture.waitUntilReady()
        try await Task.sleep(nanoseconds: 350_000_000)
        XCTAssertEqual(try fixture.browser().url, SharePostBrowserFixture.page)
        XCTAssertTrue(fixture.results.pages.isEmpty)
        XCTAssertEqual(fixture.results.cancellations, 0)
        let close = try fixture.button("DylanPostBrowserClose")
        close.sendActions(for: .touchUpInside)
        close.sendActions(for: .touchUpInside)
        XCTAssertEqual(fixture.results.cancellations, 1)
        XCTAssertTrue(fixture.results.pages.isEmpty)
        XCTAssertNil(fixture.controller.webView)
        report("share-post-browser-lifecycle", ["returnInvalidatesOldScan": true,
            "returnKeepsOriginalPost": true, "cancellationCount": 1])
    }

    @MainActor
    func testLoginFragmentNavigationPreservesTheURLAndKeepsScanningDisabled() async throws {
        let loginURL = URL(string: "https://x.com/i/jf/onboarding/web?mode=login&redirect_after_login=%2Ffixture%2Fstatus%2F123456789")!
        let destination = URL(string: loginURL.absoluteString + "#login-step%2Bstate")!
        let body = """
        <p id='sentinel'>Offline login fixture</p>
        <a id='login-fragment' href='#login-step%2Bstate'>Next local step</a>
        <video preload='none' src='https://video.twimg.com/not-post-media.mp4'></video>
        """
        let fixture = try await SharePostBrowserFixture.make(body: body, baseURL: loginURL)
        defer { fixture.close() }
        try await fixture.waitUntilLoaded()
        let browser = try fixture.browser(), address = try fixture.address(), status = try fixture.status()
        let find = try fixture.button("DylanPostBrowserFind")
        XCTAssertEqual(browser.url, loginURL)
        XCTAssertFalse(find.isEnabled)

        // This is a same-document anchor navigation in a real WKWebView.
        // The existing document must remain present and no account is used.
        _ = try await browser.evaluateJavaScript("document.getElementById('login-fragment').click(); true")
        try await fixture.waitUntil {
            browser.url == destination && address.text == destination.absoluteString
                && !browser.isLoading && (status.text?.contains("Sign in on X here") ?? false)
        }
        let retainedDocument = try await browser.evaluateJavaScript("document.getElementById('sentinel')?.textContent")
        XCTAssertEqual(retainedDocument as? String, "Offline login fixture")
        XCTAssertTrue(status.text?.contains("Sign in on X here") ?? false)
        XCTAssertFalse(find.isEnabled, "A login route remains ineligible for scanning when it has a fragment.")
        find.sendActions(for: .touchUpInside)
        XCTAssertTrue(fixture.results.pages.isEmpty)
        XCTAssertEqual(fixture.results.cancellations, 0)
        XCTAssertEqual(fixture.controller.postURL, SharePostBrowserFixture.page)
        report("share-post-browser-login-fragment", ["sameDocumentNavigationRetained": true,
            "queryAndFragmentUnchanged": true, "loginInstructionsRetained": true,
            "loginScannerDisabled": true, "accountSignInTested": false])
    }

    @MainActor
    func testNavigationSessionAndTransportStayWithinTheIntendedBoundary() async throws {
        let configuration = SharePostBrowserViewController.webViewConfiguration()
        XCTAssertTrue(configuration.websiteDataStore.isPersistent)
        XCTAssertTrue(configuration.applicationNameForUserAgent?.contains("Safari/604.1 DylanDownloader/") ?? false)
        XCTAssertEqual(configuration.mediaTypesRequiringUserActionForPlayback, .all)
        XCTAssertFalse(configuration.preferences.javaScriptCanOpenWindowsAutomatically)
        for raw in ["https://x.com/i/flow/login", "https://twitter.com/login",
                    "https://x.com/i/jf/onboarding/web?mode=login#login-step%2Bstate",
                    SharePostBrowserFixture.page.absoluteString] {
            XCTAssertTrue(SharePostBrowserViewController.allowsTopLevelURL(URL(string: raw)!))
        }
        for raw in ["http://x.com/fixture/status/123456789", "https://x.com.example.com/fixture/status/123456789",
                    "https://user@x.com/fixture/status/123456789", "https://x.com:444/fixture/status/123456789",
                    "x://status/123456789", "x-safari-https://redirect.x.com/", "https://accounts.google.com/",
                    "https://appleid.apple.com/", "data:text/html,test",
                    "http://x.com/i/jf/onboarding/web#step", "https://x.com.example.com/login#step",
                    "https://user:password@x.com/login#step", "https://x.com:444/login#step"] {
            XCTAssertFalse(SharePostBrowserViewController.allowsTopLevelURL(URL(string: raw)!))
        }
        let oversizedFragmentURL = URL(string: SharePostBrowserFixture.page.absoluteString + "#" +
            String(repeating: "a", count: 8_193))!
        XCTAssertGreaterThan(oversizedFragmentURL.absoluteString.utf8.count, 8_192)
        XCTAssertFalse(SharePostBrowserViewController.allowsTopLevelURL(oversizedFragmentURL),
                       "The original full URL must pass the length limit before its fragment is removed.")
        XCTAssertThrowsError(try SharePostBrowserViewController(postURL: URL(string: "https://x.com/home")!,
                                                               onResult: { _ in }, onCancel: {}))
        let loginURL = URL(string: "https://x.com/i/flow/login")!
        let loginBody = """
        <p>Local login fixture</p><a id='google' href='https://accounts.google.com/'>Google</a>
        <a id='apple' href='https://appleid.apple.com/'>Apple</a>
        """
        let fixture = try await SharePostBrowserFixture.make(body: loginBody, baseURL: loginURL)
        defer { fixture.close() }
        try await fixture.waitUntilLoaded()
        let browser = try fixture.browser()
        XCTAssertFalse(browser.configuration.websiteDataStore.isPersistent)
        // Some WebKit runtimes expose an unset override as an empty NSString.
        // Verify its meaning and the effective native UA, not the nil sentinel.
        XCTAssertTrue((browser.customUserAgent ?? "").isEmpty,
                      "The Share browser must not replace WebKit’s native user agent.")
        let userAgentValue = try await browser.evaluateJavaScript("navigator.userAgent")
        let userAgent = try XCTUnwrap(userAgentValue as? String)
        let applicationName = try XCTUnwrap(browser.configuration.applicationNameForUserAgent)
        let appVersion = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        let compatibilitySuffix = " Safari/604.1 DylanDownloader/" + appVersion
        XCTAssertTrue(userAgent.hasPrefix("Mozilla/5.0 ("))
        XCTAssertTrue(userAgent.contains("AppleWebKit/"))
        XCTAssertTrue(userAgent.contains("Mobile/"))
        XCTAssertTrue(applicationName.hasSuffix(compatibilitySuffix))
        XCTAssertTrue(userAgent.hasSuffix(" " + applicationName),
                      "The effective user agent must include the complete configured application suffix.")
        XCTAssertTrue(userAgent.hasSuffix(compatibilitySuffix),
                      "The effective user agent must end with the exact Safari and current Dylan version products.")
        XCTAssertFalse(try fixture.button("DylanPostBrowserFind").isEnabled)
        XCTAssertTrue(try fixture.status().text?.contains("Sign in on X here") ?? false)
        XCTAssertTrue(fixture.results.pages.isEmpty)
        for identifier in ["google", "apple"] {
            // These fixture clicks exercise the real navigation delegate. The
            // off-site request must be canceled before it can leave X.
            try fixture.load(body: loginBody, at: loginURL)
            try await fixture.waitUntilLoaded()
            let browser = try fixture.browser(), status = try fixture.status()
            _ = try await browser.evaluateJavaScript("document.getElementById('\(identifier)').click(); true")
            try await fixture.waitUntil { status.text?.contains("X’s email or username sign-in here") ?? false }
            XCTAssertTrue(status.text?.contains("Google and Apple sign-in are not supported here") ?? false)
            XCTAssertFalse(status.text?.contains("open outside") ?? false)
            XCTAssertEqual(browser.url, loginURL)
            XCTAssertFalse(try fixture.button("DylanPostBrowserFind").isEnabled)
            XCTAssertFalse(try fixture.spinner().isAnimating)
            XCTAssertTrue(fixture.results.pages.isEmpty)
        }
        report("share-post-browser-policy", ["persistentStoreConfigured": true,
            "fixtureStoreNonpersistent": true, "nativeCompatibilityUA": true,
            "onlyXMainFramesAllowed": true, "loginPageNotScanned": true,
            "externalSignInGuidance": true, "accountSignInTested": false])
    }

    @MainActor
    func testOwnedBrowserCapturesMasterBeforeThePageDocumentEnd() async throws {
        let master = "https://video.twimg.com/ext_tw_video/987654321/pu/pl/master.m3u8?sig=fixture%2Bvalue"
        let setup = """
        window.__kimikoWasInstalled = Boolean(window[Symbol.for('app.kimiko.stream-capture.v1')]);
        const request = new XMLHttpRequest();
        request.open('GET', '\(master)');
        """
        let fixture = try await SharePostBrowserFixture.make(body: SharePostBrowserFixture.article(
            "<video preload='none' src='blob:https://x.com/fixture' poster='https://pbs.twimg.com/ext_tw_video_thumb/987654321/pu/img/poster.jpg'></video>"),
            documentEndScript: setup)
        defer { fixture.close() }
        try await fixture.waitUntilReady()
        let installed = try await fixture.browser().evaluateJavaScript("window.__kimikoWasInstalled === true") as? Bool
        XCTAssertEqual(installed, true)
        try fixture.button("DylanPostBrowserFind").sendActions(for: .touchUpInside)
        try await fixture.waitUntil { fixture.results.pages.count == 1 }
        let result = try XCTUnwrap(fixture.results.pages.first)
        XCTAssertEqual(result.candidates.map(\.url.absoluteString), [master])
        XCTAssertEqual(result.xDiscovery?.captureState, "captured")
        XCTAssertEqual(result.xDiscovery?.captureMasters, 1)
        report("owned-x-document-start-capture", ["installedBeforeDocumentEnd": true,
            "exactSignedMasterReturned": true, "diagnosticsPreserved": true, "accountSignInTested": false])
    }

    @MainActor
    func testOwnedSessionSurvivesReopeningAndCanBeClearedAfterLeavingX() async throws {
        let store = WKWebsiteDataStore(forIdentifier: UUID())
        XCTAssertTrue(store.isPersistent)
        let first = try await SharePostBrowserFixture.make(body: "<p>Local fixture</p>", dataStore: store)
        try await first.waitUntilLoaded()
        let cookie = try XCTUnwrap(HTTPCookie(properties: [.domain: "x.com", .path: "/",
            .name: "KimikoLocalFixture", .value: "local-only", .secure: "TRUE",
            .expires: Date().addingTimeInterval(600)]))
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            store.httpCookieStore.setCookie(cookie) { continuation.resume() }
        }
        first.close()
        let second = try await SharePostBrowserFixture.make(body: SharePostBrowserFixture.article("<video></video>"), dataStore: store)
        defer { second.close() }
        try await second.waitUntilReady()
        let before = await cookies(in: store)
        XCTAssertTrue(before.contains(where: { $0.name == cookie.name && $0.value == cookie.value }))
        let clear = try second.button("KimikoPostBrowserClearSignIn")
        clear.sendActions(for: .touchUpInside)
        XCTAssertFalse(try second.button("DylanPostBrowserFind").isEnabled)
        try await second.waitUntil { second.controller.fixtureResetCompletions == 1 }
        try await second.waitUntilReady()
        let after = await cookies(in: store)
        XCTAssertFalse(after.contains(where: { $0.name == cookie.name }))
        XCTAssertTrue(second.controller.fixtureResetAtBlankPage)
        XCTAssertEqual(second.controller.postURL, SharePostBrowserFixture.page)
        XCTAssertTrue(second.results.pages.isEmpty)
        report("owned-x-session-reset", ["persistentStoreConfigured": true,
            "sessionReusedAcrossControllerInstances": true, "fixtureCookieRemoved": true,
            "leftXBeforeClearing": true, "originalPostReloaded": true, "accountSignInTested": false])
    }

    @MainActor
    func testOwnedPostPhotoDoesNotIncludeQuotedPicturesOrAvatars() async throws {
        let photo = "https://pbs.twimg.com/media/OwnedPhoto.jpg?name=orig"
        let body = """
        <img src='https://pbs.twimg.com/profile_images/123/avatar.jpg'>
        <a href='/fixture/status/123456789/photo/1'><img src='\(photo)'></a>
        <div data-testid='quoteTweet'><a href='/other/status/987654321/photo/1'>
        <img src='https://pbs.twimg.com/media/QuotedPhoto.jpg'></a></div>
        """
        let fixture = try await SharePostBrowserFixture.make(body: SharePostBrowserFixture.article(body))
        defer { fixture.close() }
        try await fixture.waitUntilReady()
        try fixture.button("DylanPostBrowserFind").sendActions(for: .touchUpInside)
        try await fixture.waitUntil { fixture.results.pages.count == 1 }
        let candidates = try XCTUnwrap(fixture.results.pages.first).candidates
        XCTAssertEqual(candidates.count, 1)
        XCTAssertEqual(candidates.first?.url.absoluteString, photo)
        XCTAssertEqual(candidates.first?.kind, .image)
        report("owned-x-photo-scope", ["ownedPhotoReturned": true,
            "quotedPhotoRejected": true, "avatarRejected": true, "accountSignInTested": false])
    }

    @MainActor
    private func cookies(in store: WKWebsiteDataStore) async -> [HTTPCookie] {
        await withCheckedContinuation { continuation in
            store.httpCookieStore.getAllCookies { continuation.resume(returning: $0) }
        }
    }

    private func report(_ label: String, _ fields: [String: Any]) {
        var value = fields
        value["fixtureOnly"] = true
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) else { return }
        print("BROWSER_RUNTIME_REPORT " + label + " " + String(decoding: data, as: UTF8.self))
    }
}

@MainActor
private final class SharePostBrowserResults {
    var pages: [PageMediaResult] = []
    var cancellations = 0
}

@MainActor
private final class SharePostBrowserFixture {
    static let page = URL(string: "https://x.com/fixture/status/123456789?test=fixture%2Bquery")!
    let controller: SharePostBrowserViewController
    let results: SharePostBrowserResults
    let window: UIWindow
    private weak var previousKeyWindow: UIWindow?

    static func make(body: String, baseURL: URL? = nil, dataStore: WKWebsiteDataStore? = nil,
                     documentEndScript: String? = nil) async throws -> SharePostBrowserFixture {
        let deadline = Date().addingTimeInterval(5)
        while !UIApplication.shared.connectedScenes.contains(where: { $0 is UIWindowScene }), Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            throw NSError(domain: "SharePostBrowserFixture", code: 1)
        }
        return try SharePostBrowserFixture(scene: scene, body: body, baseURL: baseURL,
                                           dataStore: dataStore, documentEndScript: documentEndScript)
    }

    private init(scene: UIWindowScene, body: String, baseURL: URL?, dataStore: WKWebsiteDataStore?,
                 documentEndScript: String?) throws {
        results = SharePostBrowserResults()
        let values = results
        controller = try SharePostBrowserViewController(postURL: Self.page,
            onResult: { values.pages.append($0) }, onCancel: { values.cancellations += 1 })
        controller.fixtureHTML = Self.html(body)
        controller.fixtureBaseURL = baseURL
        controller.fixtureWebsiteDataStore = dataStore
        controller.fixtureDocumentEndScript = documentEndScript
        previousKeyWindow = scene.windows.first(where: { $0.isKeyWindow })
        window = UIWindow(windowScene: scene)
        window.frame = scene.coordinateSpace.bounds
        window.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.normal.rawValue + 1)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        controller.view.layoutIfNeeded()
    }

    static func article(_ body: String) -> String {
        "<article><a href='/fixture/status/123456789'><time>Fixture</time></a>" + body + "</article>"
    }

    static func html(_ body: String) -> String {
        """
        <!doctype html><html><head><meta name='viewport' content='width=device-width,initial-scale=1'>
        <meta http-equiv='Content-Security-Policy' content="default-src 'none'; style-src 'unsafe-inline'">
        <title>Offline shared post fixture</title></head><body>\(body)</body></html>
        """
    }

    func load(body: String, at url: URL) throws {
        controller.fixtureHTML = Self.html(body)
        controller.fixtureBaseURL = url
        try button("DylanPostBrowserReturn").sendActions(for: .touchUpInside)
    }

    func close() {
        controller.stop()
        window.isHidden = true
        window.rootViewController = nil
        previousKeyWindow?.makeKey()
    }

    func browser() throws -> WKWebView { try XCTUnwrap(controller.webView) }
    func address() throws -> UILabel { try label("DylanPostBrowserAddress") }
    func status() throws -> UILabel { try label("DylanPostBrowserStatus") }
    func spinner() throws -> UIActivityIndicatorView {
        try XCTUnwrap(find("DylanPostBrowserSpinner", in: controller.view) as? UIActivityIndicatorView)
    }

    func button(_ identifier: String) throws -> UIButton {
        try XCTUnwrap(find(identifier, in: controller.view) as? UIButton)
    }

    private func label(_ identifier: String) throws -> UILabel {
        try XCTUnwrap(find(identifier, in: controller.view) as? UILabel)
    }

    private func find(_ identifier: String, in view: UIView) -> UIView? {
        if view.accessibilityIdentifier == identifier { return view }
        for child in view.subviews {
            if let match = find(identifier, in: child) { return match }
        }
        return nil
    }

    func waitUntilReady() async throws {
        let find = try button("DylanPostBrowserFind")
        try await waitUntil { find.isEnabled }
    }

    func waitUntilLoaded() async throws {
        let browser = try browser(), status = try status()
        try await waitUntil { !browser.isLoading && !(status.text ?? "").hasPrefix("Loading") }
    }

    func waitUntil(_ predicate: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(12)
        while Date() < deadline {
            if predicate() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("The offline Share browser did not reach its expected state.")
        throw NSError(domain: "SharePostBrowserFixture", code: 2)
    }
}
