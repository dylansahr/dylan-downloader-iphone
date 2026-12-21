import XCTest
import SwiftUI
import UIKit
import WebKit
import UniformTypeIdentifiers
import AVFoundation
@testable import DylanDownloader

// Hosted simulator tests. The runner creates a disposable simulator; these
// tests never sign in, inspect cookies, or record query/fragment/header values.
final class BrowserRuntimeRegressionTests: XCTestCase {
    @MainActor
    func testGenericBrowserSnapshotKeepsStillBackgroundPicturesAndGIFs() async throws {
        let browser = try await RuntimeBrowser.make(mode: .fixture)
        defer { browser.close() }
        let payload = try await mediaFixture(browser, page: "https://example.com/comic/", body: """
            <main>Comic gallery fixture</main>
            <div style="background-image: url('/page-1.jpg?sig=a%2Bb&amp;quality=original')"></div>
            <div style="background-image: url('/page-2.webp')"></div>
            <div style="background-image: url('/bonus.gif')"></div>
            <div style="background-image: url('/handler?name=preview.png')"></div>
            """)
        let result = try PageMediaDiscovery.parse(payload)
        XCTAssertEqual(result.candidates.map(\.url.lastPathComponent), ["page-1.jpg", "page-2.webp", "bonus.gif"])
        XCTAssertEqual(result.candidates.first?.url.absoluteString, "https://example.com/page-1.jpg?sig=a%2Bb&quality=original")
        XCTAssertTrue(result.candidates.allSatisfy { $0.kind == .image })
    }

    @MainActor
    func testProductionSwiftUIViewGivesTheBrowserANonzeroFrame() async throws {
        let browser = try await RuntimeBrowser.make(mode: .production)
        defer { browser.close() }
        let laidOut = await browser.waitUntil(timeout: 5) {
            browser.webView.bounds.width > 100 && browser.webView.bounds.height > 100
        }
        XCTAssertTrue(laidOut, "The production SwiftUI browser must occupy a usable visible area.")
        XCTAssertFalse(browser.window.isHidden)
        XCTAssertNotNil(browser.webView.window)
        try await browser.loadLocalReadinessDocument()
        let agent = try await browser.evaluate("navigator.userAgent") as? String ?? ""
        XCTAssertTrue(agent.contains("AppleWebKit/"))
        XCTAssertTrue(agent.contains("Mobile/"))
        XCTAssertTrue(agent.contains("Safari/604.1"))
        XCTAssertTrue(agent.contains("DylanDownloader/"))
        RuntimeReport.stage("production-layout", "reading-native-user-agent-reference")
        let nativeOverride: String?
        let nativeAgent: String
        do {
            let reference = try await RuntimeBrowser.make(mode: .legacyTransport)
            defer { reference.close() }
            try await reference.loadLocalReadinessDocument()
            nativeOverride = reference.webView.customUserAgent
            nativeAgent = try await reference.evaluate("navigator.userAgent") as? String ?? ""
        }
        // WebKit's getter converts its null internal string to an empty NSString
        // on some runtimes. Compare with an untouched view on this same runtime
        // and verify the actual native UA, rather than requiring a nil sentinel.
        XCTAssertEqual(browser.webView.customUserAgent, nativeOverride,
                       "The custom-UA override must remain identical to an untouched WKWebView.")
        XCTAssertFalse(nativeAgent.isEmpty)
        let appVersion = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        XCTAssertEqual(agent, nativeAgent + " Safari/604.1 DylanDownloader/" + appVersion,
                       "Preserve WebKit's complete native identity and append only the compatibility and app products.")
        attach(browser.report(label: "production-layout", dom: [
            "userAgent": agent, "nativeReferenceUserAgent": nativeAgent,
            "customUserAgentMatchesDefault": browser.webView.customUserAgent == nativeOverride
        ]), name: "production-layout")
    }

    @MainActor
    func testSoundCloudObservesTheSelectedPlayersResponseWithoutAMediaElement() async throws {
        let browser = try await RuntimeBrowser.make(mode: .fixture)
        defer { browser.close() }
        let page = URL(string: "https://soundcloud.com/artist/track")!
        let stream = "https://playback.media-streaming.soundcloud.cloud/track/aac_160k/playlist.m3u8?Policy=f%2B1"
        browser.webView.loadHTMLString("""
            <!doctype html><html><body><main>SoundCloud playback fixture</main><script>
              window.fetch = async () => new Response(JSON.stringify({url: "\(stream)"}), {
                headers: {'Content-Type': 'application/json'}
              });
              window.__sc_hydration = [{hydratable:'sound',data:{id:42,permalink_url:'\(page)',
                sharing:'public',streamable:true,policy:'ALLOW',duration:262000}}];
            </script></body></html>
            """, baseURL: page)
        let committed = await browser.waitUntil(timeout: 30) {
            browser.recorder.commits > 0 && !browser.webView.isLoading
        }
        guard committed else {
            return XCTFail("The local SoundCloud document did not finish loading.")
        }
        let installed = try await browser.evaluate(SoundCloudDownloadViewController.observePlayback
            + "\ntypeof window.kimikoSoundCloudPlayback === 'function'") as? Bool
        XCTAssertEqual(installed, true)
        _ = try await browser.evaluate("""
            window.fetch('https://api-v2.soundcloud.com/media/soundcloud:tracks:42/example/stream/hls');
            true;
            """)

        let deadline = Date().addingTimeInterval(5)
        repeat {
            let result = try await browser.evaluate("window.kimikoSoundCloudPlayback()")
            if let data = result as? [String: Any],
               let source = SoundCloudDownloadViewController.playbackSource(data, page: page, trackPage: nil) {
                XCTAssertEqual(source.url.absoluteString, stream)
                XCTAssertEqual(source.duration, 262)
                XCTAssertNil(data["playingDuration"] as? Double)
                let different = URL(string: "https://soundcloud.com/artist/other")!
                XCTAssertNil(SoundCloudDownloadViewController.playbackSource(data, page: different, trackPage: nil))
                return
            }
            try await Task.sleep(for: .milliseconds(100))
        } while Date() < deadline
        XCTFail("WebKit did not report the exact track's playback URL.")
    }

    @MainActor
    func testUnsupportedNavigationKeepsTheAlreadyRenderedDocument() async throws {
        let browser = try await RuntimeBrowser.make(mode: .fixture)
        defer { browser.close() }
        RuntimeReport.stage("deterministic-cancel-preserves-document", "loading-local-fixture")
        browser.webView.loadHTMLString("""
        <!doctype html><html><head><meta name="viewport" content="width=device-width, initial-scale=1"></head>
        <body style="background:white;color:black;min-height:400px"><main id="fixture">VISIBLE FIXTURE</main></body></html>
        """, baseURL: URL(string: "https://x.com/gummitonic/status/2115090090796228984")!)
        let dom = await browser.waitForDocument(timeout: 10, minimumWait: 0)
        XCTAssertGreaterThan(dom["bodyCharacters"] as? Int ?? 0, 0)
        XCTAssertGreaterThan(browser.recorder.commits, 0)
        let firstCommit = browser.recorder.commits

        let destinations = [
            "dylan-unsupported-fixture://open?token=must_not_be_recorded",
            "x-safari-https://redirect.x.com/gummitonic/status/2115090090796228984?token=must_not_be_recorded"
        ]
        for destination in destinations {
            let previous = browser.recorder.cancelledActions
            let encoded = String(data: try JSONSerialization.data(withJSONObject: [destination]), encoding: .utf8)!
            _ = try? await browser.evaluate("window.location.href = \(encoded)[0]; true;")
            let cancelled = await browser.waitUntil(timeout: 5) { browser.recorder.cancelledActions > previous }
            XCTAssertTrue(cancelled, "An unsupported main-frame scheme must be cancelled.")
            let stillVisible = try await browser.evaluate("document.getElementById('fixture')?.textContent === 'VISIBLE FIXTURE'") as? Bool
            XCTAssertEqual(stillVisible, true, "A cancelled app/browser handoff must not erase the current document.")
        }
        XCTAssertEqual(browser.recorder.commits, firstCommit, "No replacement document should commit.")
        let report = browser.report(label: "deterministic-cancel-preserves-document", dom: await browser.domSnapshot())
        let json = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
        XCTAssertFalse(String(decoding: json, as: UTF8.self).contains("must_not_be_recorded"))
        attach(report, name: "deterministic-cancel-preserves-document")
    }

    private func attach(_ report: [String: Any], name: String) {
        RuntimeReport.attach(report, name: name, to: self)
    }

    @MainActor
    func testSafariPreprocessorUsesOnlyTheExactPostAndMatchesTheAppScanner() async throws {
        let browser = try await RuntimeBrowser.make(mode: .fixture)
        defer { browser.close() }
        let page = "https://x.com/fixture/status/123456789"
        let source = "https://video.twimg.com/ext_tw_video/target/pu/vid/720x1280/target.mp4?tag=12&token=fixture%2Bsignature"
        let body = """
        <main>LOCAL MEDIA FIXTURE</main>
        <input type="password" value="FORM_SECRET_MUST_NOT_LEAVE_PAGE">
        <img src="https://pbs.twimg.com/profile_images/avatar.png">
        <article>
          <a href="/fixture/status/123456789"><time>Target time</time></a>
          <video preload="none" src="\(source.replacingOccurrences(of: "&", with: "&amp;"))"></video>
          <div data-testid="quoteTweet"><video preload="none" src="https://video.twimg.com/quoted.mp4"></video></div>
          <div role="link"><video preload="none" src="https://video.twimg.com/linked.mp4"></video></div>
          <article><a href="/other/status/987654321"><time>Nested time</time></a><video preload="none" src="https://video.twimg.com/nested.mp4"></video></article>
        </article>
        <article><a href="/other/status/987654321"><time>Reply time</time></a><video preload="none" src="https://video.twimg.com/reply.mp4"></video></article>
        """
        let appPayload = try await mediaFixture(browser, page: page, body: body)
        let appResult = try PageMediaDiscovery.parse(appPayload)
        XCTAssertEqual(appResult.pageURL.absoluteString, page)
        XCTAssertEqual(appResult.candidates.count, 1)
        XCTAssertEqual(appResult.candidates.first?.url.absoluteString, source)
        XCTAssertEqual(appResult.candidates.first?.kind, .video)

        let resource = try XCTUnwrap(Bundle.main.url(forResource: "SafariMedia", withExtension: "js"))
        let code = try String(contentsOf: resource, encoding: .utf8)
        let wrapper = "(function () {\n" + code + "\nvar result; ExtensionPreprocessingJS.run({completionFunction: function(value) { result = value; }}); return result; })();"
        let safariValue = try await browser.evaluate(wrapper)
        let safariPayload = try XCTUnwrap(safariValue as? [String: Any])
        let safariResult = try PageMediaDiscovery.parse(safariPayload)
        XCTAssertEqual(safariResult.pageURL, appResult.pageURL)
        XCTAssertEqual(safariResult.candidates, appResult.candidates,
                       "Safari preprocessing and the app must share the same extraction rules.")
        let encoded = try JSONSerialization.data(withJSONObject: safariPayload, options: [.sortedKeys])
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("FORM_SECRET_MUST_NOT_LEAVE_PAGE"))
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("profile_images"))
        attach(["fixtureOnly": true, "candidateCount": safariResult.candidates.count,
                "sharedResultsMatch": safariResult.candidates == appResult.candidates], name: "safari-exact-post-parity")
    }

    @MainActor
    func testSafariPreprocessorMapsTheTargetGIFWithoutSavingItsPoster() async throws {
        let browser = try await RuntimeBrowser.make(mode: .fixture)
        defer { browser.close() }
        let payload = try await mediaFixture(browser, page: "https://x.com/fixture/status/123456789", body: """
        <main>LOCAL GIF FIXTURE</main><article>
          <a href="/fixture/status/123456789"><time>Target time</time></a>
          <video preload="none" src="blob:https://x.com/fixture" poster="https://pbs.twimg.com/tweet_video_thumb/TargetGIF.jpg?format=jpg&amp;name=small"></video>
          <div data-testid="quoteTweet"><video poster="https://pbs.twimg.com/tweet_video_thumb/OtherGIF.jpg"></video></div>
        </article>
        """)
        let result = try PageMediaDiscovery.parse(payload)
        XCTAssertEqual(result.candidates.count, 1)
        XCTAssertEqual(result.candidates.first?.url.absoluteString, "https://video.twimg.com/tweet_video/TargetGIF.mp4")
        XCTAssertEqual(result.candidates.first?.kind, .video)
        attach(["fixtureOnly": true, "candidateCount": result.candidates.count], name: "safari-gif-source")
    }

    @MainActor
    func testSafariPreprocessorRejectsAnAmbiguousPostAndAnXLoginPage() async throws {
        let browser = try await RuntimeBrowser.make(mode: .fixture)
        defer { browser.close() }
        let article = """
        <article><a href="/fixture/status/123456789"><time>Time</time></a>
        <video preload="none" src="https://video.twimg.com/example.mp4"></video></article>
        """
        let fixtures = [
            ("https://x.com/fixture/status/123456789", "<main>AMBIGUOUS</main>" + article + article),
            ("https://x.com/fixture/status/123456789", "<main>NO TARGET ARTICLE</main><video src='https://video.twimg.com/unowned.mp4'></video>"),
            ("https://x.com/i/jf/onboarding/web?mode=login", "<main>LOGIN FIXTURE</main><img src='https://pbs.twimg.com/profile_images/avatar.png'>")
        ]
        for (page, body) in fixtures {
            let payload = try await mediaFixture(browser, page: page, body: body)
            let candidates = (try? PageMediaDiscovery.parse(payload))?.candidates ?? []
            XCTAssertTrue(candidates.isEmpty, "A missing/ambiguous post or login page cannot supply media.")
        }
        attach(["fixtureOnly": true, "cases": fixtures.count], name: "safari-reject-unowned")
    }

    @MainActor
    func testSafariPreprocessorLeavesPlaybackStreamsUnsupported() async throws {
        let browser = try await RuntimeBrowser.make(mode: .fixture)
        defer { browser.close() }
        let payload = try await mediaFixture(browser, page: "https://x.com/fixture/status/123456789", body: """
        <main>LOCAL STREAM FIXTURE</main><article>
          <a href="/fixture/status/123456789"><time>Target time</time></a>
          <video preload="none" src="https://video.twimg.com/ext_tw_video/target/pu/pl/master.m3u8" poster="https://pbs.twimg.com/ext_tw_video_thumb/cover.jpg"></video>
          <video preload="none" src="blob:https://x.com/stream-only"></video>
        </article>
        """)
        let result = try PageMediaDiscovery.parse(payload)
        XCTAssertFalse(result.candidates.isEmpty)
        XCTAssertTrue(result.candidates.allSatisfy { $0.kind == .stream })
        XCTAssertFalse(result.candidates.contains { $0.kind == .image || $0.kind == .video })
        attach(["fixtureOnly": true, "candidateCount": result.candidates.count], name: "safari-stream-only")
    }

    @MainActor
    func testSafariPreprocessorExcludesReelCoversAndPreservesTheVideoURL() async throws {
        let browser = try await RuntimeBrowser.make(mode: .fixture)
        defer { browser.close() }
        let source = "https://media.example.test/source.mp4?signature=fixture%2Btoken&quality=source"
        let payload = try await mediaFixture(browser, page: "https://www.instagram.com/reel/Fixture123/", body: """
        <main>LOCAL REEL FIXTURE</main>
        <img src="https://media.example.test/avatar.jpg">
        <video preload="none" src="\(source.replacingOccurrences(of: "&", with: "&amp;"))" poster="https://media.example.test/cover.jpg"></video>
        """, extraHead: "<meta property='og:image' content='https://media.example.test/og-cover.jpg'>")
        let result = try PageMediaDiscovery.parse(payload)
        XCTAssertEqual(result.candidates.count, 1)
        XCTAssertEqual(result.candidates.first?.url.absoluteString, source)
        XCTAssertEqual(result.candidates.first?.kind, .video)
        attach(["fixtureOnly": true, "candidateCount": result.candidates.count], name: "safari-reel-cover-filter")
    }

    @MainActor
    func testSharedChromeURLItemsPreserveTheOriginalFileLink() async throws {
        let source = "https://media.example.test/movie.mp4?token=fixture%2Bsignature&quality=source"
        let url = try XCTUnwrap(URL(string: source))
        for representation in [url as NSURL, source as NSString] as [NSSecureCoding] {
            let item = NSExtensionItem()
            item.attributedContentText = NSAttributedString(string: "An unrelated preview title")
            item.attachments = [NSItemProvider(item: representation, typeIdentifier: UTType.url.identifier)]
            let ignored = NSExtensionItem()
            ignored.attachments = [NSItemProvider(item: "Preview only" as NSString, typeIdentifier: UTType.plainText.identifier)]
            let input = try await SharedBrowserInput.load(items: [ignored, item])
            guard case .link(let received) = input else { XCTFail("A URL share must enter the link path."); return }
            XCTAssertEqual(received.absoluteString, source)
        }
        attach(["fixtureOnly": true, "representations": 2, "signedURLPreserved": true], name: "shared-url-input")
    }

    @MainActor
    func testSharedPreprocessedPageTakesPrecedenceOverTheURLAttachment() async throws {
        let payload: [String: Any] = [
            "version": 1, "pageURL": "https://example.test/video", "title": "Video fixture",
            "mode": "generic", "capped": false,
            "items": [["url": "https://media.example.test/source.mp4?token=fixture%2Bsignature", "kind": "video"]]
        ]
        let envelope = [NSExtensionJavaScriptPreprocessingResultsKey: payload] as NSDictionary
        let item = NSExtensionItem()
        item.attachments = [
            NSItemProvider(item: NSURL(string: "https://example.test/other")!, typeIdentifier: UTType.url.identifier),
            NSItemProvider(item: envelope, typeIdentifier: UTType.propertyList.identifier)
        ]
        let input = try await SharedBrowserInput.load(items: [item])
        guard case .page(let page) = input else { XCTFail("An exposed page must keep the page-scanner path."); return }
        XCTAssertEqual(page.pageURL.absoluteString, "https://example.test/video")
        XCTAssertEqual(page.candidates.first?.url.absoluteString, "https://media.example.test/source.mp4?token=fixture%2Bsignature")
        attach(["fixtureOnly": true, "candidateCount": page.candidates.count, "pagePreferred": true], name: "shared-page-precedence")
    }

    @MainActor
    func testSharedInputRejectsUnsafeAmbiguousAndMalformedShares() async throws {
        func urlProvider(_ value: String) -> NSItemProvider {
            NSItemProvider(item: value as NSString, typeIdentifier: UTType.url.identifier)
        }
        let sets: [[NSItemProvider]] = [
            [urlProvider("http://example.test/video.mp4")],
            [urlProvider("file:///private/fixture.mp4")],
            [urlProvider("https://name:secret@example.test/video.mp4")],
            [urlProvider("https://example.test/one"), urlProvider("https://example.test/two")],
            [NSItemProvider(item: ["wrong": "payload"] as NSDictionary, typeIdentifier: UTType.propertyList.identifier),
             urlProvider("https://example.test/valid-but-unrelated.mp4")],
            [NSItemProvider(item: "A page title" as NSString, typeIdentifier: UTType.plainText.identifier)]
        ]
        for providers in sets {
            let item = NSExtensionItem()
            item.attachments = providers
            do { _ = try await SharedBrowserInput.load(items: [item]); XCTFail("Invalid input must not become a download.") }
            catch { XCTAssertFalse(error is CancellationError) }
        }
        attach(["fixtureOnly": true, "rejectedCases": sets.count], name: "shared-input-invalid")
    }

    @MainActor
    func testSharedInputCancellationAndTimeoutStopWaitingForTheBrowser() async throws {
        let started = expectation(description: "Provider requested")
        let pendingProvider = NSItemProvider()
        pendingProvider.registerItem(forTypeIdentifier: UTType.url.identifier) { _, _, _ in started.fulfill() }
        let pendingItem = NSExtensionItem()
        pendingItem.attachments = [pendingProvider]
        let task = Task { @MainActor in try await SharedBrowserInput.load(items: [pendingItem]) }
        await fulfillment(of: [started], timeout: 3)
        task.cancel()
        do { _ = try await task.value; XCTFail("Closing the action must stop input loading.") }
        catch { XCTAssertTrue(error is CancellationError) }

        let slowProvider = NSItemProvider()
        slowProvider.registerItem(forTypeIdentifier: UTType.url.identifier) { _, _, _ in }
        let slowItem = NSExtensionItem()
        slowItem.attachments = [slowProvider]
        do { _ = try await SharedBrowserInput.load(items: [slowItem], timeout: 0.1); XCTFail("A stalled browser needs a bounded timeout.") }
        catch { XCTAssertEqual(error as? SharedBrowserInput.InputError, .timedOut) }
        attach(["fixtureOnly": true, "cancelled": true, "timedOut": true], name: "shared-input-cancel")
    }

    @MainActor
    func testSharedLinkFindsVideoAfterManyPagePicturesWithoutChangingItsURL() async throws {
        let page = URL(string: "https://example.test/watch")!
        let source = "https://media.example.test/source.mp4?token=fixture%2Bsignature&quality=original"
        let pictures = (0..<300).map { "<img src='https://media.example.test/preview\($0).jpg'>" }.joined()
        let html = "<html><head><title>Video fixture</title></head><body>" + pictures +
            "<video src='\(source.replacingOccurrences(of: "&", with: "&amp;"))' poster='https://media.example.test/cover.jpg'></video></body></html>"
        let found = MediaDiscovery.candidates(in: html, pageURL: page, videosOnly: true)
        let result = try SharedLinkDiscovery.result(from: found, requestedURL: page)
        XCTAssertEqual(result.candidates.count, 1)
        XCTAssertEqual(result.candidates.first?.url.absoluteString, source)
        XCTAssertEqual(result.candidates.first?.kind, .video)
        attach(["fixtureOnly": true, "ignoredPictures": 300, "candidateCount": result.candidates.count], name: "shared-link-video-policy")
    }

    @MainActor
    private func mediaFixture(_ browser: RuntimeBrowser, page: String, body: String, extraHead: String = "") async throws -> [String: Any] {
        let html = """
        <!doctype html><html><head>
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>Local scanner fixture</title>\(extraHead)</head>
        <body style="background:white;color:black;min-height:400px">\(body)</body></html>
        """
        let oldCommits = browser.recorder.commits
        browser.webView.loadHTMLString(html, baseURL: try XCTUnwrap(URL(string: page)))
        let committed = await browser.waitUntil(timeout: 10) { browser.recorder.commits > oldCommits && !browser.webView.isLoading }
        XCTAssertTrue(committed, "The local test page must finish loading before scanning.")
        let script = try PageMediaDiscovery.script(in: .main)
        let value = try await browser.evaluate(script)
        return try XCTUnwrap(value as? [String: Any])
    }
}

// The ordinary BrowserRuntimeTests scheme skips this class. The optional
// BrowserRuntimeDiagnostics scheme includes it. Live failures are kept apart
// from deterministic regressions: site availability is not under app control.
final class BrowserLiveProbeTests: XCTestCase {
    private let xPost = URL(string: "https://x.com/floofishhb/status/2116279269261500626")!

    @MainActor
    func test00LegacyWKTransportBaselineReportsItsActualOutcome() async throws {
        let browser = try await RuntimeBrowser.make(mode: .legacyTransport)
        defer { browser.close() }
        RuntimeReport.stage("legacy-default-wk-x-baseline", "requesting-navigation")
        browser.webView.load(URLRequest(url: xPost))
        let dom = await browser.waitForDocument(timeout: 35, minimumWait: 5)
        RuntimeReport.attach(browser.report(label: "legacy-default-wk-x-baseline", dom: dom),
                             name: "legacy-default-wk-x-baseline", to: self)
        // Diagnostic only: preserve the real old-UA outcome, whether X returns
        // a custom redirect, ordinary HTML, or a network/server failure today.
        // This method's success does not claim that the X page loaded.
    }

    @MainActor
    func test01ProductionBrowserCommitsAndRendersTheHTTPSControl() async throws {
        let browser = try await RuntimeBrowser.make(mode: .production)
        defer { browser.close() }
        RuntimeReport.stage("production-https-control", "requesting-navigation")
        browser.model?.navigate(to: URL(string: "https://example.com/")!)
        let dom = await browser.waitForDocument(timeout: 25, minimumWait: 2, minimumCharacters: 20)
        RuntimeReport.attach(browser.report(label: "production-https-control", dom: dom),
                             name: "production-https-control", to: self)
        assertVisibleCommittedDocument(browser, dom: dom)
        XCTAssertEqual(browser.recorder.lastMainResponseStatus, 200)
        XCTAssertEqual(dom["title"] as? String, "Example Domain", "The HTTPS control must render its expected document, not an intermediary error page.")
    }

    @MainActor
    func test02ProductionBrowserShowsTheReportedXPostOrSignInAtItsURL() async throws {
        let browser = try await RuntimeBrowser.make(mode: .production)
        defer { browser.close() }
        RuntimeReport.stage("production-reported-x-post", "requesting-navigation")
        browser.model?.navigate(to: xPost)
        let dom = await browser.waitForDocument(timeout: 40, minimumWait: 8, minimumCharacters: 20)
        let signInRequired = signInRequiredAtRequestedPost(browser.model?.committedURL, dom: dom)
        var evidence = browser.report(label: "production-reported-x-post", dom: dom)
        evidence["signInRequiredAtRequestedPost"] = signInRequired
        RuntimeReport.attach(evidence, name: "production-reported-x-post", to: self)
        assertVisibleCommittedDocument(browser, dom: dom)
        XCTAssertTrue(browser.webView.url.map { XPostDiscovery.isWebsiteURL($0) } ?? false,
                      "The committed live page must remain on a recognized HTTPS X/Twitter origin.")
        XCTAssertTrue((200...299).contains(browser.recorder.lastMainResponseStatus ?? -1),
                      "A proxy, rate-limit or server HTTP error is not a successful X page load.")
        let ownPostReady = dom["hasExpectedXArticle"] as? Bool == true
        let restrictedPostReady = dom["hasExpectedXSSRSignInPage"] as? Bool == true
        XCTAssertTrue(ownPostReady || restrictedPostReady || signInRequired,
                      "X must render the post, its own restricted view, or a visible sign-in requirement at the exact post URL.")
        XCTAssertGreaterThanOrEqual(dom["bodyCharacters"] as? Int ?? 0, 20,
                                    "A one-character/loading-only page is not sufficient readiness evidence.")
        // A visible sign-in or unavailable-post page is distinct from the app's
        // blank pre-commit failure. The report records those text classifications
        // without recording the page's user content or signing into an account.
    }

    @MainActor
    func test03ShareBrowserShowsTheReportedXPostOrSignInWithoutLeavingItsScreen() async throws {
        let controller = try SharePostBrowserViewController(postURL: xPost, onResult: { _ in
            XCTFail("The live readiness probe must not trigger a download.")
        }, onCancel: {})
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = scene.coordinateSpace.bounds
        window.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.normal.rawValue + 1)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.layoutIfNeeded()
        defer {
            controller.stop()
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }
        let browser = try XCTUnwrap(controller.webView)
        let started = Date()
        var dom: [String: Any] = [:]
        while Date().timeIntervalSince(started) < 40 {
            dom = await shareBrowserSnapshot(browser)
            if Date().timeIntervalSince(started) >= 8, controller.fixtureCommitCount > 0,
               dom["readyState"] as? String == "complete", dom["visibleBody"] as? Bool == true,
               (dom["bodyCharacters"] as? Int ?? 0) >= 20 { break }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        let exactPost = dom["hasExpectedXArticle"] as? Bool == true
        let exactSignIn = dom["hasExpectedXSSRSignInPage"] as? Bool == true
        let signInRequired = signInRequiredAtRequestedPost(controller.fixtureCommittedURL, dom: dom)
        XCTAssertGreaterThan(controller.fixtureCommitCount, 0)
        XCTAssertEqual(controller.fixtureMainResponseStatus, 200)
        XCTAssertTrue(controller.fixtureCommittedURL.map(XPostDiscovery.isWebsiteURL) ?? false)
        XCTAssertTrue(exactPost || exactSignIn || signInRequired, "X must show the shared post or a visible sign-in requirement for it.")
        XCTAssertEqual(dom["visibleBody"] as? Bool, true)
        XCTAssertGreaterThanOrEqual(dom["bodyCharacters"] as? Int ?? 0, 20)
        XCTAssertGreaterThan(browser.bounds.width, 100)
        XCTAssertGreaterThan(browser.bounds.height, 100)
        XCTAssertNotNil(browser.window)
        RuntimeReport.attach([
            "fixtureOnly": false, "requestedPostID": "2116279269261500626",
            "sameShareBrowserController": true, "commits": controller.fixtureCommitCount,
            "lastMainResponseStatus": controller.fixtureMainResponseStatus as Any? ?? NSNull(),
            "committedURL": RuntimeReport.url(controller.fixtureCommittedURL),
            "exactPostRendered": exactPost, "exactPostSignInViewRendered": exactSignIn,
            "signInRequiredAtRequestedPost": signInRequired,
            "liveDownloadVerified": false, "accountSignInAttempted": false,
            "webViewAttached": browser.window != nil, "dom": dom,
            "privacy": "Only structural readiness flags; no account credentials, cookies or user page content recorded."
        ], name: "share-browser-live-x", to: self)
    }

    private func signInRequiredAtRequestedPost(_ committedURL: URL?, dom: [String: Any]) -> Bool {
        guard let committedURL, let requestedID = XPostDiscovery.postID(for: xPost),
              XPostDiscovery.isWebsiteURL(committedURL), XPostDiscovery.postID(for: committedURL) == requestedID else {
            return false
        }
        // X can return a signed-out page on the original URL without exposing
        // post metadata. Record the sign-in requirement separately.
        return dom["hasRenderedMain"] as? Bool == true && dom["hasVisibleXLoginLink"] as? Bool == true
            && dom["mentionsSignIn"] as? Bool == true && dom["mentionsRateLimit"] as? Bool == false
            && dom["mentionsUnavailable"] as? Bool == false
    }

    @MainActor
    func test04ReportsTheActualSoundCloudPlaybackOutcome() async throws {
        let track = URL(string: "https://soundcloud.com/faded_boo/shadow-team-this-machine")!
        let lookup = Task { try? await MediaDiscovery.inspectSoundCloud(track) }
        defer { lookup.cancel() }
        let hosted = try await RuntimeBrowser.make(mode: .soundCloudPlayback)
        defer { hosted.close() }
        let browser = hosted.webView
        browser.load(URLRequest(url: track))
        let publicPage = await lookup.value
        let coverCheck = Task {
            guard let page = publicPage, let cover = page.cover,
                  let result = try? await AudioExport.exportCover(cover, title: page.title ?? "SoundCloud track") else { return false }
            defer { try? FileManager.default.removeItem(at: result.directory) }
            return result.files.count == 1 && result.includedCover
        }
        let deadline = Date().addingTimeInterval(24)
        var attemptedPlay = false
        var played = false
        var observedSources = 0
        var transfer = "source-unavailable"
        while Date() < deadline {
            if browser.url.flatMap(SoundCloudTrack.canonicalPage)?.path == track.path {
                if !attemptedPlay {
                    let status = await SoundCloudDownloadViewController.evaluate("""
                        (() => {
                            const button = document.querySelector('.soundTitle__playButton .playButton, .soundTitle__playButton button, .soundTitle .playButton');
                            if (!button || button.closest('[aria-hidden="true"]')) return false;
                            button.click();
                            return true;
                        })()
                        """, in: browser)
                    attemptedPlay = status as? Bool == true
                }
                if let data = await SoundCloudDownloadViewController.evaluate("window.kimikoSoundCloudPlayback?.()",
                    in: browser) as? [String: Any] {
                    played = played || data["playing"] as? Bool == true
                    observedSources = (data["responses"] as? [[String: String]])?.count ?? 0
                    if let source = SoundCloudDownloadViewController.playbackSource(data, page: track, trackPage: publicPage) {
                        transfer = await withTaskGroup(of: String.self) { group in
                            group.addTask {
                                do {
                                    let file = try await HLSVideoDownload.downloadSoundCloudAudio(source.url,
                                        expectedDuration: source.duration, directory: FileManager.default.temporaryDirectory)
                                    try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
                                    return "complete-audio-verified"
                                } catch HLSPlaylistError.encrypted {
                                    return "protected-playback"
                                } catch HLSVideoDownloadError.incompleteMediaAtStage(_) {
                                    return "incomplete-playback"
                                } catch {
                                    let failure = error as NSError
                                    return "transfer-error-\(failure.code)"
                                }
                            }
                            group.addTask {
                                try? await Task.sleep(for: .seconds(30))
                                return "transfer-timeout"
                            }
                            let result = await group.next() ?? "transfer-error"
                            group.cancelAll()
                            return result
                        }
                        break
                    }
                }
            }
            try await Task.sleep(for: .milliseconds(400))
        }
        RuntimeReport.attach([
            "fixtureOnly": false, "exactTrackPage": browser.url.flatMap(SoundCloudTrack.canonicalPage)?.path == track.path,
            "publicTrackMetadata": publicPage?.playbackDuration != nil, "coverAvailable": publicPage?.cover != nil,
            "standaloneCoverSaved": await coverCheck.value, "pressedPlay": attemptedPlay,
            "observedPlayback": played, "playbackResponses": observedSources, "transfer": transfer
        ], name: "soundcloud-reported-playback", to: self)
    }

    func test05ReportsLiveYouTubeVideoAndAudio() async throws {
        let requested = URL(string: "https://youtu.be/H-suhWQppog")!
        let publicSample = URL(string: "https://youtu.be/jNQXAC9IVRw")!
        let original = await Self.probeYouTube(requested)
        var report: [String: Any] = ["fixtureOnly": false, "outcome": original.outcome,
                                     "reportedVideo": original.fields]
        if ["unavailable", "unsupportedPlayback", "playerStreamOnly", "playerProcessingRequired",
            "pageAccessDenied", "mobileFileUnavailable", "fileAccessDenied"].contains(original.outcome) {
            let sample = await Self.probeYouTube(publicSample)
            report["publicSample"] = sample.fields
            report["outcome"] = sample.outcome
        }
        RuntimeReport.attach(report, name: "youtube-live-audio-video", to: self)
    }

    private struct YouTubeProbe: Sendable {
        let outcome: String
        var bytes: Int64 = 0
        var videoTracks = 0
        var audioTracks = 0
        var seconds: Double = 0

        var fields: [String: Any] {
            ["outcome": outcome, "bytes": bytes, "videoTracks": videoTracks,
             "audioTracks": audioTracks, "seconds": seconds]
        }
    }

    private static func probeYouTube(_ url: URL) async -> YouTubeProbe {
        await withTaskGroup(of: YouTubeProbe.self) { group in
            group.addTask {
                do {
                    let page = try await SharedLinkDiscovery.inspect(url)
                    guard let candidate = page.candidates.first(where: \.isDownloadable) else {
                        return YouTubeProbe(outcome: "no-file")
                    }
                    let (events, delivery) = AsyncStream<Result<SafariDownloadedFile, Error>>.makeStream()
                    let transfer = try SafariDownloadTransfer(candidate: candidate, progress: { _, _ in },
                                                               completion: { result in
                        delivery.yield(result)
                        delivery.finish()
                    })
                    defer { transfer.cleanup() }
                    transfer.start()
                    guard let event = await events.first(where: { _ in true }) else {
                        return YouTubeProbe(outcome: "cancelled")
                    }
                    let file = try event.get()
                    let asset = AVURLAsset(url: file.url)
                    let video = try await asset.loadTracks(withMediaType: .video)
                    let audio = try await asset.loadTracks(withMediaType: .audio)
                    let duration = try await asset.load(.duration).seconds
                    let seconds = duration.isFinite ? duration : 0
                    let valid = file.byteCount > 0 && !video.isEmpty && !audio.isEmpty && seconds > 0
                    return YouTubeProbe(outcome: valid ? "video-and-audio-verified" : "incomplete-file",
                                        bytes: file.byteCount, videoTracks: video.count,
                                        audioTracks: audio.count, seconds: seconds)
                } catch let error as YouTubeDiscoveryError {
                    return YouTubeProbe(outcome: String(describing: error))
                } catch {
                    let failure = error as NSError
                    return YouTubeProbe(outcome: "transfer-or-network-error-\(failure.code)")
                }
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(36))
                return YouTubeProbe(outcome: "timed-out")
            }
            let first = await group.next() ?? YouTubeProbe(outcome: "no-result")
            group.cancelAll()
            return first
        }
    }

    @MainActor
    private func shareBrowserSnapshot(_ webView: WKWebView) async -> [String: Any] {
        let value = try? await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Any?, Error>) in
            let completion = JavaScriptCompletion(continuation: continuation, mode: "share-browser-live-x")
            completion.startTimeout()
            webView.evaluateJavaScript(RuntimeBrowser.readinessScript) { value, error in
                if let error { completion.finish(.failure(error)) }
                else { completion.finish(.success(value)) }
            }
        }
        return value as? [String: Any] ?? [:]
    }

    @MainActor
    private func assertVisibleCommittedDocument(_ browser: RuntimeBrowser, dom: [String: Any]) {
        XCTAssertGreaterThan(browser.recorder.commits, 0, "No main document committed; inspect the sanitized navigation history.")
        XCTAssertGreaterThan(dom["bodyCharacters"] as? Int ?? 0, 0, "The committed page had no visible body text within the bounded wait.")
        XCTAssertEqual(dom["visibleBody"] as? Bool, true)
        XCTAssertGreaterThan(browser.webView.bounds.width, 100)
        XCTAssertGreaterThan(browser.webView.bounds.height, 100)
        XCTAssertFalse(browser.window.isHidden)
        XCTAssertNotNil(browser.webView.window)
    }
}

@MainActor
private final class RuntimeBrowser {
    enum Mode: String { case production, fixture, legacyTransport, soundCloudPlayback }
    let mode: Mode
    let model: MediaBrowserModel?
    let webView: WKWebView
    let recorder: NavigationRecorder
    let window: UIWindow
    private weak var previousKeyWindow: UIWindow?

    static func make(mode: Mode) async throws -> RuntimeBrowser {
        RuntimeReport.stage(mode.rawValue, "waiting-for-window-scene")
        let deadline = Date().addingTimeInterval(5)
        while !UIApplication.shared.connectedScenes.contains(where: { $0 is UIWindowScene }), Date() < deadline {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        RuntimeReport.stage(mode.rawValue, "creating-browser")
        let browser = try RuntimeBrowser(mode: mode)
        RuntimeReport.stage(mode.rawValue, "browser-created")
        return browser
    }

    init(mode: Mode) throws {
        self.mode = mode
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            throw NSError(domain: "BrowserRuntimeHarness", code: 1, userInfo: [NSLocalizedDescriptionKey: "The hosted app did not create a UIWindowScene."])
        }
        previousKeyWindow = scene.windows.first(where: { $0.isKeyWindow })
        let controller: UIViewController
        if mode == .soundCloudPlayback {
            model = nil
            let configuration = SoundCloudDownloadViewController.playerConfiguration()
            configuration.mediaTypesRequiringUserActionForPlayback = []
            webView = WKWebView(frame: .zero, configuration: configuration)
            controller = UIViewController()
        } else if mode == .legacyTransport {
            model = nil
            let configuration = WKWebViewConfiguration()
            // This probe compares the old UA transport. Its temporary store
            // prevents the baseline from seeding X data in the production store.
            // The simulator itself is new, so no whole-store deletion is needed.
            configuration.websiteDataStore = .nonPersistent()
            configuration.allowsInlineMediaPlayback = true
            configuration.mediaTypesRequiringUserActionForPlayback = .all
            configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
            configuration.defaultWebpagePreferences.preferredContentMode = .mobile
            // Deliberately keep the platform's default application-name/UA,
            // reproducing the 0.1.1 transport configuration, not the new fix.
            webView = WKWebView(frame: .zero, configuration: configuration)
            controller = UIViewController()
        } else {
            let productionModel = MediaBrowserModel()
            model = productionModel
            webView = productionModel.webView
            if mode == .production {
                controller = UIHostingController(rootView:
                    NavigationStack { MediaBrowserView(model: productionModel, onQueued: {}) }
                        .environmentObject(DownloadStore.shared))
            } else {
                // In-memory fixtures exercise the real model's policy without
                // depending on a remote HTTPS origin or the start-page overlay.
                controller = UIViewController()
            }
        }
        recorder = NavigationRecorder(model: model)
        webView.navigationDelegate = recorder
        window = UIWindow(windowScene: scene)
        window.frame = scene.coordinateSpace.bounds
        window.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.normal.rawValue + 1)
        window.rootViewController = controller
        if mode != .production {
            controller.view.backgroundColor = .white
            webView.translatesAutoresizingMaskIntoConstraints = false
            controller.view.addSubview(webView)
            NSLayoutConstraint.activate([
                webView.leadingAnchor.constraint(equalTo: controller.view.leadingAnchor),
                webView.trailingAnchor.constraint(equalTo: controller.view.trailingAnchor),
                webView.topAnchor.constraint(equalTo: controller.view.safeAreaLayoutGuide.topAnchor),
                webView.bottomAnchor.constraint(equalTo: controller.view.safeAreaLayoutGuide.bottomAnchor)
            ])
        }
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        controller.view.layoutIfNeeded()
    }

    func close() {
        webView.stopLoading()
        webView.navigationDelegate = nil
        window.isHidden = true
        window.rootViewController = nil
        previousKeyWindow?.makeKey()
    }

    func loadLocalReadinessDocument() async throws {
        // A visible frame can exist before WebContent starts. Initialize both
        // UA-comparison views with an offline document before querying JS.
        // Both navigation policies explicitly allow this about:blank load.
        RuntimeReport.stage(mode.rawValue, "loading-local-readiness-document")
        let previousCommits = recorder.commits
        webView.loadHTMLString("""
        <!doctype html><html><head><meta name="viewport" content="width=device-width, initial-scale=1"></head>
        <body><main>WEBKIT READINESS FIXTURE</main></body></html>
        """, baseURL: nil)
        // On a fresh CI simulator WebContent may restart after the live
        // probes. Keep a finite cold-start allowance without accepting an
        // earlier page or skipping any of the layout/UA assertions.
        let ready = await waitUntil(timeout: 30) {
            self.recorder.commits > previousCommits && !self.webView.isLoading
        }
        guard ready else {
            throw NSError(domain: "BrowserRuntimeHarness", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "The local WebKit readiness document did not finish loading."])
        }
        let exactFixture = try await evaluate("document.readyState === 'complete' && document.querySelector('main')?.textContent === 'WEBKIT READINESS FIXTURE'") as? Bool
        guard exactFixture == true else {
            throw NSError(domain: "BrowserRuntimeHarness", code: 4,
                          userInfo: [NSLocalizedDescriptionKey: "WebKit did not render the exact offline readiness fixture."])
        }
        RuntimeReport.stage(mode.rawValue, "local-readiness-document-ready")
    }

    func evaluate(_ script: String) async throws -> Any? {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Any?, Error>) in
            let completion = JavaScriptCompletion(continuation: continuation, mode: mode.rawValue)
            completion.startTimeout()
            webView.evaluateJavaScript(script) { value, error in
                if let error { completion.finish(.failure(error)) }
                else { completion.finish(.success(value)) }
            }
        }
    }

    func waitUntil(timeout: TimeInterval, condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return condition()
    }

    func waitForDocument(timeout: TimeInterval, minimumWait: TimeInterval, minimumCharacters: Int = 1) async -> [String: Any] {
        RuntimeReport.stage(mode.rawValue, "waiting-for-document")
        let started = Date()
        var last: [String: Any] = [:]
        while Date().timeIntervalSince(started) < timeout {
            last = await domSnapshot()
            let elapsed = Date().timeIntervalSince(started)
            if elapsed >= minimumWait, recorder.commits > 0,
               last["visibleBody"] as? Bool == true,
               (last["bodyCharacters"] as? Int ?? 0) >= minimumCharacters,
               last["readyState"] as? String == "complete" { break }
            if elapsed >= max(minimumWait, 5), recorder.commits == 0,
               (recorder.cancelledActions > 0 || recorder.failures > 0), !webView.isLoading { break }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        RuntimeReport.stage(mode.rawValue, "document-wait-finished")
        return last
    }

    // Counts, structural tags and coarse page-state flags only. No post
    // text, HTML attributes, links, inputs, cookies or storage are returned.
    static let readinessScript = #"""
        (() => {
          const body = document.body;
          const text = body ? (body.innerText || '').trim() : '';
          const rect = body ? body.getBoundingClientRect() : {width:0,height:0};
          const style = body ? getComputedStyle(body) : null;
          const expectedPostID = '2116279269261500626';
          const xHosts = ['x.com','www.x.com','mobile.x.com','twitter.com','www.twitter.com','mobile.twitter.com'];
          const secureXURL = raw => {
            if (typeof raw !== 'string' || !raw || raw.length > 8192) return null;
            try {
              const url = new URL(raw, document.baseURI || document.location.href);
              if (url.protocol !== 'https:' || url.username || url.password || url.port ||
                  !xHosts.includes(url.hostname.toLowerCase())) return null;
              return url;
            } catch (_) { return null; }
          };
          const postID = raw => {
            const url = secureXURL(raw);
            if (!url) return null;
            const match = url.pathname.match(/^\/(?:[A-Za-z0-9_]{1,30}\/status|i\/web\/status|statuses)\/([1-9][0-9]{0,19})(?:\/(?:photo|video)\/[1-9][0-9]?)?\/?$/);
            return match ? match[1] : null;
          };
          const visible = element => {
            if (!element || !element.isConnected) return false;
            const bounds = element.getBoundingClientRect();
            if (bounds.width <= 0 || bounds.height <= 0) return false;
            for (let node = element; node; node = node.parentElement) {
              const css = getComputedStyle(node);
              if (css.display === 'none' || css.visibility === 'hidden' ||
                  css.visibility === 'collapse' || Number(css.opacity) === 0) return false;
            }
            return true;
          };
          const ownTimestamp = (time, article) => {
            if (article.parentElement?.closest('article,[data-testid="quoteTweet"],[role="link"]')) return false;
            for (let node = time; node && node !== article; node = node.parentElement) {
              if (node.tagName === 'ARTICLE' || node.getAttribute('data-testid') === 'quoteTweet') return false;
              if (node.tagName !== 'A' && node.getAttribute('role') === 'link') return false;
              if (node.tagName === 'A') {
                const linkedID = postID(node.getAttribute('href'));
                if (linkedID && linkedID !== expectedPostID) return false;
              }
              if (node.parentElement === article) return true;
            }
            return false;
          };
          const hasExpectedXArticle = Array.from(document.querySelectorAll('article time')).slice(0,500).some(time => {
            const link = time.closest('a[href]');
            const article = time.closest('article');
            return !!link && !!article && postID(link.getAttribute('href')) === expectedPostID &&
              visible(article) && visible(time) && ownTimestamp(time, article);
          });
          const meta = property => document.querySelector('meta[property="' + property + '"]')?.getAttribute('content') || '';
          const hasExpectedXCanonical = postID(document.querySelector('link[rel~="canonical"]')?.getAttribute('href')) === expectedPostID;
          const hasExpectedXOpenGraphURL = postID(meta('og:url')) === expectedPostID;
          const hasXSiteIdentity = ['x','twitter','x (formerly twitter)'].includes(meta('og:site_name').trim().toLowerCase()) &&
            meta('og:type').trim().toLowerCase() === 'article';
          const visibleMains = Array.from(document.querySelectorAll('main,[role="main"]')).slice(0,20).filter(visible);
          const hasRenderedMain = visibleMains.length > 0;
          const hasVisibleXLoginLink = visibleMains.some(main =>
            Array.from(main.querySelectorAll('a[href]')).slice(0,100).some(link => {
              const url = secureXURL(link.getAttribute('href'));
              return !!url && url.origin === document.location.origin &&
                /^\/(?:i\/flow\/login|login)\/?$/.test(url.pathname) && visible(link);
            }));
          const hasExpectedXSSRSignInPage = hasExpectedXCanonical && hasExpectedXOpenGraphURL &&
            hasXSiteIdentity && hasRenderedMain && hasVisibleXLoginLink;
          const hasExpectedSSRConversationID = Array.from(document.querySelectorAll('[id*="conversation:"]')).slice(0,100).some(element =>
            Array.from(element.id.matchAll(/conversation:([0-9]+)/g))
              .some(match => match[1] === expectedPostID));
          return {
            readyState: document.readyState,
            title: ['X','Twitter','Example Domain','Log in to X / X','Log in to Twitter / Twitter'].includes(document.title) ? document.title : '[nonstandard title omitted]',
            titleCharacters: (document.title || '').length,
            userAgent: navigator.userAgent,
            bodyCharacters: text.length,
            visibleBody: !!body && rect.width > 0 && rect.height > 0 && style.display !== 'none' && style.visibility !== 'hidden',
            bodyWidth: Math.round(rect.width), bodyHeight: Math.round(rect.height),
            bodyChildCount: body ? body.children.length : 0,
            structuralSnippet: body ? Array.from(body.children).slice(0,12).map(e => '<' + e.tagName.toLowerCase() + '>').join(' ') : '',
            videoCount: document.querySelectorAll('video').length,
            hasReactRoot: !!document.getElementById('react-root'),
            hasExpectedXArticle, hasExpectedXCanonical, hasExpectedXOpenGraphURL,
            hasXSiteIdentity, hasRenderedMain, hasVisibleXLoginLink,
            hasExpectedXSSRSignInPage, hasExpectedSSRConversationID,
            mentionsSignIn: /sign in|log in/i.test(text),
            mentionsUnavailable: /not available|doesn.t exist|something went wrong/i.test(text),
            mentionsRateLimit: /rate limit|too many requests/i.test(text)
          };
        })();
        """#
    func domSnapshot() async -> [String: Any] {
        guard var value = (try? await evaluate(Self.readinessScript)) as? [String: Any] else {
            return ["readyState": "unreadable", "bodyCharacters": 0, "visibleBody": false]
        }
        value["title"] = RuntimeReport.cleanText(value["title"] as? String ?? "")
        return value
    }

    func report(label: String, dom: [String: Any]) -> [String: Any] {
        let rendered = recorder.commits > 0 && (dom["bodyCharacters"] as? Int ?? 0) > 0 && dom["visibleBody"] as? Bool == true
        let outcome = rendered ? "committed-visible-document"
            : recorder.commits == 0 && recorder.cancelledActions > 0 ? "blocked-before-document-commit"
            : recorder.failures > 0 ? "navigation-or-network-failure" : "no-visible-document-within-bound"
        return [
            "label": label, "mode": mode.rawValue, "outcome": outcome,
            "webViewFrame": ["width": Double(webView.bounds.width), "height": Double(webView.bounds.height)],
            "windowVisible": !window.isHidden, "webViewAttached": webView.window != nil,
            "currentURL": RuntimeReport.url(webView.url),
            "committedURL": RuntimeReport.url(model?.committedURL),
            "uiMessage": RuntimeReport.cleanText(model?.errorMessage ?? ""),
            "commits": recorder.commits, "cancelledActions": recorder.cancelledActions,
            "lastMainResponseStatus": recorder.lastMainResponseStatus as Any? ?? NSNull(),
            "failures": recorder.failures, "isLoading": webView.isLoading,
            "dom": dom, "navigation": recorder.events,
            "privacy": "No cookies, account credentials, request headers, query values, fragments or page user content recorded."
        ]
    }
}

// WebKit may never deliver a JavaScript callback if its process cannot start.
// A single MainActor owner resolves the continuation exactly once; a late
// callback is ignored. An unstructured watchdog avoids waiting for a stalled
// callback through task-group cancellation. The DOM poll can overrun its own
// deadline by at most this five-second evaluation allowance plus one poll.
@MainActor
private final class JavaScriptCompletion {
    private var continuation: CheckedContinuation<Any?, Error>?
    private var timeoutTask: Task<Void, Never>?
    private let mode: String

    init(continuation: CheckedContinuation<Any?, Error>, mode: String) {
        self.continuation = continuation
        self.mode = mode
    }

    func startTimeout() {
        // Retain the holder until this finite watchdog finishes even if WebKit
        // discards its callback. finish() breaks the task/holder reference cycle.
        timeoutTask = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: 5_000_000_000) }
            catch { return }
            guard self.continuation != nil else { return }
            RuntimeReport.stage(self.mode, "javascript-evaluation-timed-out")
            self.finish(.failure(NSError(domain: "BrowserRuntimeHarness", code: 2,
                                         userInfo: [NSLocalizedDescriptionKey: "Timed out waiting for WebKit JavaScript."])))
        }
    }

    func finish(_ result: Result<Any?, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        continuation.resume(with: result)
    }
}

@MainActor
private final class NavigationRecorder: NSObject, WKNavigationDelegate {
    let model: MediaBrowserModel?
    private let started = Date()
    private(set) var events: [[String: Any]] = []
    private(set) var commits = 0
    private(set) var failures = 0
    private(set) var cancelledActions = 0
    private(set) var lastMainResponseStatus: Int?

    init(model: MediaBrowserModel?) { self.model = model }

    private func record(_ kind: String, fields: [String: Any] = [:]) {
        guard events.count < 120 else { return }
        var entry = fields
        entry["kind"] = kind
        entry["elapsedMilliseconds"] = Int(Date().timeIntervalSince(started) * 1000)
        events.append(entry)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let origin = action.sourceFrame.securityOrigin
        let fields: [String: Any] = [
            "url": RuntimeReport.url(action.request.url),
            "sourceURL": RuntimeReport.url(action.sourceFrame.request.url),
            "sourceOrigin": ["scheme": origin.`protocol`, "host": origin.host, "port": origin.port],
            "sourceMainFrame": action.sourceFrame.isMainFrame,
            "targetMainFrame": action.targetFrame.map { $0.isMainFrame as Any } ?? NSNull(),
            "targetFrameMissing": action.targetFrame == nil,
            "navigationType": action.navigationType.rawValue
        ]
        let finish: (WKNavigationActionPolicy) -> Void = { [weak self] policy in
            var completed = fields
            completed["policy"] = policy == .allow ? "allow" : policy == .cancel ? "cancel" : "other"
            if policy == .cancel { self?.cancelledActions += 1 }
            self?.record("action", fields: completed)
            decisionHandler(policy)
        }
        if let model {
            model.webView(webView, decidePolicyFor: action, decisionHandler: finish)
        } else {
            // Baseline only: the old default WK transport plus its strict
            // unsupported-scheme cancellation. No rewriting or app launch.
            let url = action.request.url
            let allowed = url.map { $0.absoluteString == "about:blank" || $0.absoluteString == "about:srcdoc" || (try? MediaDiscovery.validatedURL($0.absoluteString)) != nil } ?? false
            finish(allowed ? .allow : .cancel)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if response.isForMainFrame { lastMainResponseStatus = (response.response as? HTTPURLResponse)?.statusCode }
        let fields: [String: Any] = ["url": RuntimeReport.url(response.response.url),
                                      "mainFrame": response.isForMainFrame,
                                      "status": (response.response as? HTTPURLResponse)?.statusCode ?? -1,
                                      "mime": response.response.mimeType ?? ""]
        let finish: (WKNavigationResponsePolicy) -> Void = { [weak self] policy in
            var completed = fields
            completed["policy"] = policy == .allow ? "allow" : "cancel"
            self?.record("response", fields: completed)
            decisionHandler(policy)
        }
        if let model { model.webView(webView, decidePolicyFor: response, decisionHandler: finish) }
        else { finish(.allow) }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        record("start", fields: ["url": RuntimeReport.url(webView.url)])
        model?.webView(webView, didStartProvisionalNavigation: navigation)
    }

    func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
        record("server-redirect", fields: ["url": RuntimeReport.url(webView.url)])
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        commits += 1
        record("commit", fields: ["url": RuntimeReport.url(webView.url)])
        model?.webView(webView, didCommit: navigation)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        record("finish", fields: ["url": RuntimeReport.url(webView.url)])
        model?.webView(webView, didFinish: navigation)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        recordFailure("failure", error: error)
        model?.webView(webView, didFail: navigation, withError: error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        recordFailure("provisional-failure", error: error)
        model?.webView(webView, didFailProvisionalNavigation: navigation, withError: error)
    }

    private func recordFailure(_ kind: String, error: Error) {
        failures += 1
        let value = error as NSError
        record(kind, fields: ["errorDomain": value.domain, "errorCode": value.code])
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        failures += 1
        record("web-content-process-terminated")
        model?.webViewWebContentProcessDidTerminate(webView)
    }
}

private enum RuntimeReport {
    static func stage(_ label: String, _ stage: String) {
        // Callers supply constant labels only: never a URL or page content.
        print("BROWSER_RUNTIME_STAGE \(label) \(stage)")
    }

    static func url(_ value: URL?) -> [String: Any] {
        guard let value, let components = URLComponents(url: value, resolvingAgainstBaseURL: false) else { return ["present": false] }
        let safeSegments: Set<String> = ["gummitonic", "floofishhb", "status", "2115090090796228984", "2116279269261500626", "example", "i", "flow", "login", "redirect", "open", "blank", "srcdoc"]
        let path = components.path.split(separator: "/", omittingEmptySubsequences: false).prefix(10)
            .map { part in part.isEmpty || safeSegments.contains(String(part)) ? String(part) : "[segment]" }.joined(separator: "/")
        return ["present": true, "scheme": components.scheme ?? "", "host": components.host ?? "",
                "port": components.port as Any? ?? NSNull(), "path": path,
                "queryPresent": components.query != nil, "fragmentPresent": components.fragment != nil,
                "credentialsPresent": components.user != nil || components.password != nil]
    }

    static func cleanText(_ text: String) -> String {
        var value = String(text.prefix(400))
        for pattern in [#"(?i)\b[a-z][a-z0-9+.-]*://\S+"#, #"\b[^\s@]+@[^\s@]+\.[^\s@]+\b"#,
                        #"(?i)\b(?:token|authorization|session|signature|secret|password|sig)\s*[=:]\s*\S+"#] {
            value = value.replacingOccurrences(of: pattern, with: "[redacted]", options: .regularExpression)
        }
        return value
    }

    static func attach(_ report: [String: Any], name: String, to test: XCTestCase) {
        guard let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: data, encoding: .utf8) else {
            XCTFail("The sanitized runtime report could not be encoded.")
            return
        }
        let attachment = XCTAttachment(string: text)
        attachment.name = name + ".json"
        attachment.lifetime = .keepAlways
        test.add(attachment)
        if let compactData = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]),
           let compact = String(data: compactData, encoding: .utf8) {
            print("BROWSER_RUNTIME_REPORT \(name) \(compact)")
        }
    }
}


final class XStreamDiscoveryRuntimeTests: XCTestCase {
    private let page = URL(string: "https://x.com/fixture/status/123456789")!

    @MainActor
    func testBlobWaitsForLateHLSInsteadOfCompletingImmediately() async throws {
        let browser = try await RuntimeBrowser.make(mode: .fixture)
        defer { browser.close() }
        await load(browser, player: "<video preload='none' src='blob:https://x.com/local-player'></video>")
        let before = try PageMediaDiscovery.parse(await snapshot(browser))
        XCTAssertEqual(before.xVideoState, .sourcePending)
        let source = "https://video.twimg.com/ext_tw_video/987654321/pu/pl/master.m3u8?sig=fixture%2Bsignature"
        let encoded = String(decoding: try JSONSerialization.data(withJSONObject: [source]), as: UTF8.self)
        let code = try resourceCode()
        _ = try await browser.evaluate("""
        (function(){
        \(code)
        window.__lateSnapshot = null;
        setTimeout(function(){ document.querySelector('video').setAttribute('src', \(encoded)[0]); }, 350);
        ExtensionPreprocessingJS.run({completionFunction:function(value){window.__lateSnapshot=value;}});
        return true;
        })()
        """)
        let deadline = Date().addingTimeInterval(5)
        var value: [String: Any]?
        while Date() < deadline {
            value = try await browser.evaluate("window.__lateSnapshot") as? [String: Any]
            if value != nil { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let result = try PageMediaDiscovery.parse(XCTUnwrap(value))
        XCTAssertEqual(result.candidates.map(\.url.absoluteString), [source])
        XCTAssertEqual(result.xVideoState, .sourceAvailable)
        report("x-late-hls-source", ["blobInitiallyPending": true, "lateHLSPreserved": true])
    }

    @MainActor
    func testLoadedMasterRequiresExactOwnedPosterAndPreservesSignedURL() async throws {
        let browser = try await RuntimeBrowser.make(mode: .fixture)
        defer { browser.close() }
        for family in ["ext_tw_video", "amplify_video"] {
            let prefix = family == "ext_tw_video" ? "pu/pl/" : "pl/"
            let source = "https://video.twimg.com/\(family)/987654321/\(prefix)master.m3u8?sig=fixture%2Bsignature&tag=12"
            let poster = "https://pbs.twimg.com/\(family)_thumb/987654321/pu/img/poster.jpg"
            for shell in [false, true] {
                let player = shell
                    ? "<div data-testid='videoPlayer'><img src='\(poster)'></div>"
                    : "<video preload='none' src='blob:https://x.com/player' poster='\(poster)'></video>"
                let names = ["https://video.twimg.com/\(family)/111/\(prefix)unrelated.m3u8", source,
                             "https://video.twimg.com/\(family)/987654321/\(prefix)avc1/variant.m3u8", "not-a-url"]
                await load(browser, player: player, head: try timeline(names))
                let result = try PageMediaDiscovery.parse(await snapshot(browser))
                XCTAssertEqual(result.candidates.map(\.url.absoluteString), [source])
                XCTAssertTrue(HLSDownloadPolicy.canDownload(try XCTUnwrap(result.candidates.first)))
            }
        }
        report("x-poster-bound-master", ["masterRecovered": true, "signedURLPreserved": true,
            "playerShellCovered": true, "bothMediaFamiliesCovered": true])
    }

    @MainActor
    func testUnrelatedResourcesAndChildPlaylistsCannotSupplyAPlayerSource() async throws {
        let browser = try await RuntimeBrowser.make(mode: .fixture)
        defer { browser.close() }
        let names = [
            "https://video.twimg.com/ext_tw_video/111/pu/pl/other.m3u8",
            "https://video.twimg.com.evil.example/ext_tw_video/987654321/pu/pl/master.m3u8",
            "https://user:secret@video.twimg.com/ext_tw_video/987654321/pu/pl/master.m3u8",
            "https://video.twimg.com/ext_tw_video/987654321/pu/pl/avc1/video-only.m3u8",
            "https://video.twimg.com/ext_tw_video/987654321/pu/pl/audio/companion.m3u8",
            "https://video.twimg.com/ext_tw_video/987654321/pu/vid/720x1280/init.mp4"
        ]
        await load(browser, player: "<video preload='none' src='blob:https://x.com/player' poster='https://pbs.twimg.com/ext_tw_video_thumb/987654321/pu/img/poster.jpg'></video>", head: try timeline(names))
        let result = try PageMediaDiscovery.parse(await snapshot(browser))
        XCTAssertEqual(result.candidates.count, 1)
        XCTAssertEqual(result.candidates.first?.url.scheme, "blob")
        XCTAssertFalse(result.candidates.contains(where: HLSDownloadPolicy.canDownload))
        XCTAssertEqual(result.xVideoState, .sourcePending)
        report("x-resource-scope-reject", ["unrelatedRejected": true, "untrustedRejected": true,
            "childPlaylistsRejected": true, "partialMP4Rejected": true])
    }

    @MainActor
    func testPlayerRecoversOnlyItsCompleteLoadedMP4() async throws {
        let browser = try await RuntimeBrowser.make(mode: .fixture)
        defer { browser.close() }
        let prefix = "https://video.twimg.com/ext_tw_video/987654321/pu/vid"
        let complete = "\(prefix)/avc1/720x1280/complete.mp4?sig=fixture%2Btoken"
        let resources: [[String: Any]] = [
            ["name": complete, "responseStatus": 200],
            ["name": "\(prefix)/1080x1920/init.mp4"],
            ["name": "\(prefix)/1080x1920/partial.mp4", "responseStatus": 206],
            ["name": "\(prefix)/1080x1920/ranged.mp4?range=0-8192"],
            ["name": "https://video.twimg.com/ext_tw_video/111/pu/vid/1080x1920/other.mp4"],
        ]
        let encoded = String(decoding: try JSONSerialization.data(withJSONObject: resources), as: UTF8.self)
        let head = "<script>Object.defineProperty(performance,'getEntriesByType',{value:()=>\(encoded)});</script>"
        let poster = "https://pbs.twimg.com/ext_tw_video_thumb/987654321/pu/img/poster.jpg"
        for player in ["<video preload='none' src='blob:https://x.com/player' poster='\(poster)'></video>",
                       "<div data-testid='videoPlayer'><img src='\(poster)'></div>"] {
            await load(browser, player: player, head: head)
            let result = try PageMediaDiscovery.parse(await snapshot(browser))
            XCTAssertEqual(result.xVideoState, .sourceAvailable)
            XCTAssertEqual(result.candidates.map(\.url.absoluteString), [complete])
        }
        report("x-poster-bound-mp4", ["completeMP4Recovered": true, "partialAndForeignRejected": true, "shellCovered": true])
    }

    @MainActor
    func testDirectPlayerSourceDoesNotReadResourceTimeline() async throws {
        let browser = try await RuntimeBrowser.make(mode: .fixture)
        defer { browser.close() }
        let source = "https://video.twimg.com/ext_tw_video/987654321/pu/vid/720x1280/source.mp4?sig=fixture%2Btoken"
        await load(browser, player: "<video preload='none' src='\(source)' poster='https://pbs.twimg.com/ext_tw_video_thumb/987654321/pu/img/poster.jpg'></video>", head: try timeline([]))
        let result = try PageMediaDiscovery.parse(await snapshot(browser))
        XCTAssertEqual(result.candidates.map(\.url.absoluteString), [source])
        let count = try await browser.evaluate("window.__resourceReads") as? Int
        XCTAssertEqual(count, 0)
        report("x-direct-source-minimal-read", ["directSourcePreserved": true, "timelineNotRead": true])
    }

    @MainActor
    func testMountedBlobPlayerFindsItsSingleContainerPoster() async throws {
        let browser = try await RuntimeBrowser.make(mode: .fixture)
        defer { browser.close() }
        let source = "https://video.twimg.com/ext_tw_video/987654321/pu/pl/master.m3u8?sig=fixture%2Bquery"
        let player = "<div data-testid='videoPlayer'><img src='https://pbs.twimg.com/ext_tw_video_thumb/987654321/pu/img/poster.jpg'><div data-testid='videoComponent'><video preload='none' src='blob:https://x.com/player'></video></div><div data-testid='quoteTweet'><img src='https://pbs.twimg.com/ext_tw_video_thumb/111/pu/img/quoted.jpg'></div></div>"
        await load(browser, player: player, head: try timeline([source]))
        let result = try PageMediaDiscovery.parse(await snapshot(browser))
        XCTAssertEqual(result.candidates.map(\.url.absoluteString), [source])
        XCTAssertEqual(result.xDiscovery?.videoPosters, 0)
        XCTAssertEqual(result.xDiscovery?.containerPosters, 1)
        XCTAssertEqual(result.xDiscovery?.resourceMasters, 1)
        XCTAssertTrue(HLSDownloadPolicy.canDownload(try XCTUnwrap(result.candidates.first)))
        report("x-container-poster-recovery", ["mountedBlobRecovered": true, "quotedPosterIgnored": true, "countsPreserved": true])
    }

    @MainActor
    func testMissingAmbiguousAndUnavailableEvidenceRemainDistinct() async throws {
        let browser = try await RuntimeBrowser.make(mode: .fixture)
        defer { browser.close() }
        let source = "https://video.twimg.com/ext_tw_video/987654321/pu/pl/master.m3u8"
        let image = "<img src='https://pbs.twimg.com/ext_tw_video_thumb/987654321/pu/img/poster.jpg'>"
        let video = "<video preload='none' src='blob:https://x.com/player'></video>"
        await load(browser, player: "<div data-testid='videoPlayer'>\(video)</div>", head: try timeline([source]))
        var result = try PageMediaDiscovery.parse(await snapshot(browser))
        XCTAssertEqual(result.xDiscovery?.missingPosters, 1)
        XCTAssertEqual(result.xDiscovery?.resourceMasters, 1)
        XCTAssertFalse(result.candidates.contains(where: HLSDownloadPolicy.canDownload))
        await load(browser, player: "<div data-testid='videoPlayer'>\(image)<img src='https://pbs.twimg.com/ext_tw_video_thumb/111/pu/img/other.jpg'>\(video)</div>", head: try timeline([source]))
        result = try PageMediaDiscovery.parse(await snapshot(browser))
        XCTAssertEqual(result.xDiscovery?.ambiguousPosters, 1)
        XCTAssertFalse(result.candidates.contains(where: HLSDownloadPolicy.canDownload))
        for status in ["unavailable", "failed"] {
            let replacement = status == "unavailable" ? "undefined" : "function(){throw new Error('controlled fixture');}"
            await load(browser, player: "<div data-testid='videoPlayer'>\(image)\(video)</div>", head: "<script>Object.defineProperty(performance,'getEntriesByType',{value:\(replacement)});</script>")
            result = try PageMediaDiscovery.parse(await snapshot(browser))
            XCTAssertEqual(result.xDiscovery?.resourceAPI, status)
            XCTAssertEqual(result.xDiscovery?.containerPosters, 1)
            XCTAssertFalse(result.candidates.contains(where: HLSDownloadPolicy.canDownload))
        }
        report("x-resource-failure-evidence", ["missingDistinguished": true, "ambiguousRejected": true, "unavailableDistinguished": true, "failedDistinguished": true])
    }


    @MainActor
    func testCaptureRecoversWithAnEmptyTimelineAcrossContentWorlds() async throws {
        let browser = try await RuntimeBrowser.make(mode: .fixture)
        defer { browser.close() }
        let source = "https://video.twimg.com/ext_tw_video/987654321/pu/pl/master.m3u8?sig=fixture%2Bsignature&tag=12"
        await load(browser, player: "<video preload='none' src='blob:https://x.com/player' poster='https://pbs.twimg.com/ext_tw_video_thumb/987654321/pu/img/poster.jpg'></video>", head: "<script>window.__fixturePromise=Promise.resolve(true);window.fetch=function(){return window.__fixturePromise;};</script>")
        let before = try PageMediaDiscovery.parse(await isolatedSnapshot(browser))
        XCTAssertEqual(before.xDiscovery?.resourceEntries, 0)
        XCTAssertEqual(before.xDiscovery?.captureState, "notInstalled")
        XCTAssertFalse(before.candidates.contains(where: HLSDownloadPolicy.canDownload))
        _ = try await browser.evaluate(captureCode())
        let encoded = String(decoding: try JSONSerialization.data(withJSONObject: [source]), as: UTF8.self)
        let preserved = try await browser.evaluate("fetch(\(encoded)[0]) === window.__fixturePromise") as? Bool
        XCTAssertEqual(preserved, true)
        let result = try PageMediaDiscovery.parse(await isolatedSnapshot(browser))
        XCTAssertEqual(result.xDiscovery?.resourceEntries, 0)
        XCTAssertEqual(result.xDiscovery?.captureState, "captured")
        XCTAssertEqual(result.xDiscovery?.captureMasters, 1)
        XCTAssertEqual(result.candidates.map(\.url.absoluteString), [source])
        report("x-capture-empty-timeline", ["emptyTimelineRecovered": true, "isolatedWorldBridge": true, "exactSignedURLPreserved": true])
    }

    @MainActor
    func testCaptureHooksNativeXHRAndPreservesFetchArgumentsResultsAndErrors() async throws {
        let browser = try await RuntimeBrowser.make(mode: .fixture)
        defer { browser.close() }
        let source = "https://video.twimg.com/amplify_video/987654321/pl/master.m3u8?sig=fixture%2Bsignature"
        await load(browser, player: "<video preload='none' src='blob:https://x.com/player' poster='https://pbs.twimg.com/amplify_video_thumb/987654321/img/poster.jpg'></video>", head: "<script>window.__calls=[];window.__promise=Promise.resolve(true);window.__error=new Error('fixture');window.fetch=function(input,options){if(input==='THROW')throw window.__error;window.__calls.push([input,options,this]);return window.__promise;};</script>")
        _ = try await browser.evaluate(captureCode())
        let encoded = String(decoding: try JSONSerialization.data(withJSONObject: [source]), as: UTF8.self)
        let preserved = try await browser.evaluate("""
        (function(){
          const input = new Request(\(encoded)[0]);
          const options = {method:'GET'};
          const promise = window.fetch.call(window,input,options);
          let identicalError=false;try{window.fetch('THROW');}catch(error){identicalError=error===window.__error;}
          const xhr = new XMLHttpRequest();
          const result = xhr.open('GET',\(encoded)[0]);
          return promise===window.__promise && window.__calls[0][0]===input && window.__calls[0][1]===options && window.__calls[0][2]===window && identicalError && result===undefined;
        })()
        """) as? Bool
        XCTAssertEqual(preserved, true)
        _ = try await browser.evaluate("window.__installedFetch = window.fetch; true;")
        _ = try await browser.evaluate(captureCode())
        let installedOnce = try await browser.evaluate("window.__installedFetch === window.fetch") as? Bool
        XCTAssertEqual(installedOnce, true)
        let result = try PageMediaDiscovery.parse(await isolatedSnapshot(browser))
        XCTAssertEqual(result.candidates.map(\.url.absoluteString), [source])
        XCTAssertEqual(result.xDiscovery?.captureMasters, 1)
        report("x-capture-hook-transparency", ["nativeXHROpenCovered": true, "fetchIdentityPreserved": true, "errorsPreserved": true, "installationIdempotent": true])
    }

    @MainActor
    func testCaptureRejectsForeignHostsChildPlaylistsAndDifferentPosterIDs() async throws {
        let browser = try await RuntimeBrowser.make(mode: .fixture)
        defer { browser.close() }
        await load(browser, player: "<video preload='none' src='blob:https://x.com/player' poster='https://pbs.twimg.com/ext_tw_video_thumb/987654321/pu/img/poster.jpg'></video>")
        _ = try await browser.evaluate(captureCode())
        let sources = ["https://video.twimg.com.evil.example/ext_tw_video/987654321/pu/pl/master.m3u8",
            "https://user:secret@video.twimg.com/ext_tw_video/987654321/pu/pl/master.m3u8",
            "https://video.twimg.com/ext_tw_video/987654321/pu/pl/avc1/child.m3u8",
            "https://video.twimg.com/ext_tw_video/987654321/pu/vid/720x1280/init.mp4",
            "https://video.twimg.com/ext_tw_video/111/pu/pl/master.m3u8"]
        let encoded = String(decoding: try JSONSerialization.data(withJSONObject: sources), as: UTF8.self)
        _ = try await browser.evaluate("\(encoded).forEach(function(url){const xhr=new XMLHttpRequest();xhr.open('GET',url);});true;")
        let result = try PageMediaDiscovery.parse(await isolatedSnapshot(browser))
        XCTAssertEqual(result.xDiscovery?.captureMasters, 1)
        XCTAssertEqual(result.xVideoState, .sourcePending)
        XCTAssertFalse(result.candidates.contains(where: HLSDownloadPolicy.canDownload))
        report("x-capture-scope-rejection", ["foreignHostsRejected": true, "childPlaylistsRejected": true, "differentMediaIDRejected": true])
    }

    @MainActor
    func testCaptureClearsNavigationBoundsMemoryAndRejectsExpiredBridgeEntries() async throws {
        let browser = try await RuntimeBrowser.make(mode: .fixture)
        defer { browser.close() }
        await load(browser, player: "<video preload='none' src='blob:https://x.com/player' poster='https://pbs.twimg.com/ext_tw_video_thumb/987654321/pu/img/poster.jpg'></video>")
        _ = try await browser.evaluate(captureCode())
        _ = try await browser.evaluate("for(let n=0;n<25;n++){const xhr=new XMLHttpRequest();xhr.open('GET','https://video.twimg.com/ext_tw_video/987654321/pu/pl/master'+n+'.m3u8');}true;")
        var result = try PageMediaDiscovery.parse(await isolatedSnapshot(browser))
        XCTAssertEqual(result.xDiscovery?.captureMasters, 20)
        let bridge = "data-kimiko-stream-capture-v1"
        _ = try await browser.evaluate("(function(){const root=document.documentElement;const data=JSON.parse(root.getAttribute('\(bridge)'));data.masters.forEach(value=>value.at=Date.now()-300001);root.setAttribute('\(bridge)',JSON.stringify(data));return true;})()")
        result = try PageMediaDiscovery.parse(await isolatedSnapshot(browser))
        XCTAssertEqual(result.xDiscovery?.captureState, "expired")
        XCTAssertFalse(result.candidates.contains(where: HLSDownloadPolicy.canDownload))
        _ = try await browser.evaluate("(function(){const root=document.documentElement;const data=JSON.parse(root.getAttribute('\(bridge)'));data.postID='987';root.setAttribute('\(bridge)',JSON.stringify(data));return true;})()")
        result = try PageMediaDiscovery.parse(await isolatedSnapshot(browser))
        XCTAssertEqual(result.xDiscovery?.captureState, "otherPost")
        _ = try await browser.evaluate("history.replaceState(null,'','/other/status/111');const xhr=new XMLHttpRequest();xhr.open('GET','https://video.twimg.com/ext_tw_video/111/pu/pl/new.m3u8');true;")
        let fresh = try await browser.evaluate("(function(){const data=JSON.parse(document.documentElement.getAttribute('\(bridge)'));return data.postID==='111' && data.masters.length===1 && data.masters[0].url.includes('/111/');})()") as? Bool
        XCTAssertEqual(fresh, true)
        report("x-capture-bounds-navigation", ["boundedToTwenty": true, "expiredRejected": true, "otherPostRejected": true, "navigationClearsPreviousSources": true])
    }

    private func captureCode() throws -> String {
        try String(contentsOf: XCTUnwrap(Bundle.main.url(forResource: "KimikoCapture", withExtension: "js")), encoding: .utf8)
    }

    @MainActor
    private func isolatedSnapshot(_ browser: RuntimeBrowser) async throws -> [String: Any] {
        let script = try PageMediaDiscovery.script(in: .main)
        let result: Any? = try await withCheckedThrowingContinuation { continuation in
            browser.webView.evaluateJavaScript(script, in: nil, in: .defaultClient) { result in
                continuation.resume(with: result.map { Optional($0) })
            }
        }
        return try XCTUnwrap(result as? [String: Any])
    }

    private func resourceCode() throws -> String {
        try String(contentsOf: XCTUnwrap(Bundle.main.url(forResource: "SafariMedia", withExtension: "js")), encoding: .utf8)
    }

    private func timeline(_ names: [String]) throws -> String {
        let encoded = String(decoding: try JSONSerialization.data(withJSONObject: names.map { ["name": $0] }), as: UTF8.self)
        return "<script>window.__resourceReads=0;Object.defineProperty(performance,'getEntriesByType',{value:function(){window.__resourceReads++;return \(encoded);}});</script>"
    }

    @MainActor
    private func load(_ browser: RuntimeBrowser, player: String, head: String = "") async {
        let previous = browser.recorder.commits
        browser.webView.loadHTMLString("<!doctype html><html><head><meta http-equiv='Content-Security-Policy' content=\"default-src 'none'; script-src 'unsafe-inline'\">\(head)</head><body><main>CONTROLLED VIDEO FIXTURE</main><article><a href='/fixture/status/123456789'><time>Selected post</time></a>\(player)</article></body></html>", baseURL: page)
        // A fresh WebContent process can take more than 30 seconds to launch
        // on a busy CI simulator. Wait for this exact document to commit and
        // finish; keep all source/poster assertions and a finite startup limit.
        let committed = await browser.waitUntil(timeout: 45) { browser.recorder.commits > previous && !browser.webView.isLoading }
        XCTAssertTrue(committed, "The isolated fixture document must finish loading before scanning.")
    }

    @MainActor
    private func snapshot(_ browser: RuntimeBrowser) async throws -> [String: Any] {
        let value = try await browser.evaluate(PageMediaDiscovery.script(in: .main))
        return try XCTUnwrap(value as? [String: Any])
    }

    private func report(_ name: String, _ values: [String: Bool]) {
        var fields: [String: Any] = values
        fields["fixtureOnly"] = true
        fields["physicalSafariTested"] = false
        if let data = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]) {
            print("BROWSER_RUNTIME_REPORT " + name + " " + String(decoding: data, as: UTF8.self))
        }
    }
}
