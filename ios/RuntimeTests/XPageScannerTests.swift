import XCTest
import UIKit
import WebKit
import UniformTypeIdentifiers
@testable import DylanDownloader

/// These fixtures contain no user media and block every network resource.
final class XPageScannerTests: XCTestCase {
    @MainActor
    func testXPostDetailsComeFromTheVisibleExactPost() async throws {
        let fixture = try await XScannerFixture.make()
        defer { fixture.close() }
        try await fixture.load("""
        <article>
          <a href='/fixture/status/123456789'><time datetime='2026-12-13T20:57:00Z'>Posted</time></a>
          <section data-testid='quoteTweet'>
            <div data-testid='User-Name'><a href='/quoted'>Quoted</a><a href='/quoted'>@quoted</a></div>
            <a href='/quoted/status/987'><time>Quoted at</time></a>
            <p data-testid='tweetText'>Quoted caption</p>
            <video poster='https://pbs.twimg.com/ext_tw_video_thumb/987/pu/img/quote.jpg'
                   src='https://video.twimg.com/quoted.mp4'></video>
            <button data-testid='reply' aria-label='99 Replies. Reply'>99</button>
          </section>
          <a href='/fixture' data-testid='Tweet-User-Avatar'><img src='https://pbs.twimg.com/profile_images/1/fixture.jpg'></a>
          <div data-testid='User-Name'><a href='/fixture'>Fixture Author</a><a href='/fixture'>@fixture</a></div>
          <p data-testid='tweetText'>Selected caption</p>
          <video src='https://video.twimg.com/tweet_video/fixture.mp4'></video>
          <button data-testid='reply' aria-label='0 Replies. Reply'></button>
          <button data-testid='unretweet' aria-label='77 Reposts. Reposted'>77</button>
          <button data-testid='like'>531</button>
          <a href='/fixture/status/123456789/analytics'>12K Views</a>
        </article>
        <article><a href='/unrelated/status/999'><time>Another post</time></a>
          <div data-testid='User-Name'><a href='/unrelated'>Unrelated</a><a href='/unrelated'>@unrelated</a></div>
        </article>
        """)
        let payload = try await fixture.scan()
        let candidates = try PageMediaDiscovery.parse(payload).candidates
        XCTAssertEqual(candidates.count, 1)
        let candidate = try XCTUnwrap(candidates.first)
        XCTAssertEqual(candidate.url.absoluteString, "https://video.twimg.com/tweet_video/fixture.mp4")
        let details = try XCTUnwrap(candidate.xPostDetails)
        XCTAssertTrue(candidate.canSaveWithXPostDetails)
        XCTAssertEqual(details.displayName, "Fixture Author")
        XCTAssertEqual(details.handle, "fixture")
        XCTAssertEqual(details.caption, "Selected caption")
        XCTAssertEqual(details.avatarURL?.absoluteString, "https://pbs.twimg.com/profile_images/1/fixture.jpg")
        XCTAssertEqual(details.postedAt, ISO8601DateFormatter().date(from: "2026-12-13T20:57:00Z"))
        XCTAssertEqual(details.replies, "0")
        XCTAssertEqual(details.reposts, "77")
        XCTAssertEqual(details.likes, "531")
        XCTAssertEqual(details.views, "12K")
        XCTAssertFalse(details.canUsePublicLookup)
        let quote = try XCTUnwrap(details.quotedPost)
        XCTAssertEqual(quote.postID, "987")
        XCTAssertEqual(quote.displayName, "Quoted")
        XCTAssertEqual(quote.handle, "quoted")
        XCTAssertEqual(quote.caption, "Quoted caption")
        XCTAssertEqual(quote.previewURL?.absoluteString, "https://pbs.twimg.com/ext_tw_video_thumb/987/pu/img/quote.jpg")
    }

    @MainActor
    func testFacebookReelScannerRejectsCoverOnlyAndRetainsVideoPoster() async throws {
        let fixture = try await XScannerFixture.make()
        defer { fixture.close() }
        let page = URL(string: "https://www.facebook.com/reel/123/")!
        let cover = "https://scontent.fixture.fbcdn.net/cover.jpg?sig=fixture%2Bvalue"
        let movie = "https://scontent.fixture.fbcdn.net/movie.mp4?sig=fixture%2Bvalue"
        try await fixture.load("<meta property='og:image' content='\(cover)'><video poster='\(cover)'></video>", pageURL: page)
        let empty = try await fixture.scan()
        XCTAssertTrue(try PageMediaDiscovery.parse(empty).candidates.isEmpty)
        try await fixture.load("<meta property='og:image' content='\(cover)'><video poster='\(cover)' src='\(movie)'></video>", pageURL: page)
        let exposed = try await fixture.scan()
        let found = try PageMediaDiscovery.parse(exposed).candidates
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.url.absoluteString, movie)
        XCTAssertEqual(found.first?.coverCandidate?.url.absoluteString, cover)
        report("facebook-reel-cover-policy", ["coverRejected": true, "exposedVideoRetained": true,
            "sourceQueryPreserved": true, "optionalCoverPreserved": true, "physicalFacebookDownloadTested": false])
    }

    @MainActor
    func testSafariFinalizeAllowsSameDocumentCloseSaveAndRepeatSave() async throws {
        let fixture = try await XScannerFixture.make()
        defer { fixture.close() }
        let media = try HLSNativeFixture()
        defer { media.cleanup() }
        let movie = try await media.download()
        let original = try Data(contentsOf: movie)
        let remote = URL(string: "https://video.twimg.com/ext_tw_video/fixture/pu/vid/repeated.mp4")!
        HLSFixtureURLProtocol.register(.data(original, status: 200, headers: ["Content-Type": "video/mp4"]), for: remote)
        try await fixture.load(fixture.article("<video src='\(remote.absoluteString)'></video>"))
        let before = try await fixture.documentSnapshot()
        var saved = 0
        for iteration in 0..<3 {
            let payload = try await fixture.run(reusePreprocessor: iteration > 0)
            XCTAssertEqual(try PageMediaDiscovery.parse(payload).candidates.first?.url, remote)
            let item = NSExtensionItem()
            item.attachments = [NSItemProvider(item: [NSExtensionJavaScriptPreprocessingResultsKey: payload] as NSDictionary,
                typeIdentifier: UTType.propertyList.identifier)]
            let controller = ActionViewController()
            let ending = ShareRequestEndingContext()
            controller.fixtureSharedItems = [item]
            controller.fixtureEndingContext = ending
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [HLSFixtureURLProtocol.self]
            controller.fixtureSessionConfiguration = config
            controller.fixturePreviewLoader = { _ in nil }
            controller.fixtureSaveOriginal = { file in
                XCTAssertEqual(try Data(contentsOf: file), original)
                saved += 1
                return "fixture-save-\(saved)"
            }
            controller.loadViewIfNeeded()
            let primary = try fixture.button("SafariDownloadPrimary", in: controller.view)
            let close = try fixture.button("SafariDownloadClose", in: controller.view)
            let deadline = Date().addingTimeInterval(10)
            while !primary.isEnabled, Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
            XCTAssertTrue(primary.isEnabled)
            if iteration > 0 {
                primary.sendActions(for: .touchUpInside)
                while close.configuration?.title != "Done", Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
                XCTAssertEqual(close.configuration?.title, "Done")
            }
            close.sendActions(for: .touchUpInside)
            close.sendActions(for: .touchUpInside)
            XCTAssertEqual(ending.completions, 1)
            let returned = try XCTUnwrap(ending.returnedItems.first as? NSExtensionItem)
            let provider = try XCTUnwrap(returned.attachments?.first)
            let arguments: [String: Any] = try await withCheckedThrowingContinuation { continuation in
                provider.loadItem(forTypeIdentifier: UTType.propertyList.identifier, options: nil) { value, error in
                    if let error { continuation.resume(throwing: error); return }
                    guard let values = value as? [String: Any],
                          let args = values[NSExtensionJavaScriptFinalizeArgumentKey] as? [String: Any] else {
                        continuation.resume(throwing: NSError(domain: "SafariFinalizeFixture", code: 1)); return
                    }
                    continuation.resume(returning: args)
                }
            }
            XCTAssertEqual(Set(arguments.keys), ["version", "closed"])
            XCTAssertEqual(arguments["closed"] as? Bool, true)
            try await fixture.finalize(arguments)
            try await fixture.finalize(arguments)
            let after = try await fixture.documentSnapshot()
            let count = try await fixture.completionCount()
            XCTAssertEqual(after, before)
            XCTAssertEqual(count, 1)
        }
        XCTAssertEqual(saved, 2)
        report("safari-repeat-finalization", ["invocations": 3, "sameDocumentWithoutReload": true,
            "closeAndSaveCompletedOnce": true, "sameOriginalSavedTwice": true,
            "finalizePayloadMinimal": true, "documentUnchanged": true,
            "physicalShareSheetVisibilityTested": false])
    }

    @MainActor
    func testAttachedHLSBeatsBlobAndMP4RetainsFirstPriority() async throws {
        let fixture = try await XScannerFixture.make()
        defer { fixture.close() }
        let hls = "https://video.twimg.com/ext_tw_video/fixture/pu/pl/master.m3u8?tag=12&sig=fixture%2Bvalue"
        let mp4 = "https://video.twimg.com/ext_tw_video/fixture/pu/vid/source.mp4?sig=fixture%2Bvalue"
        for direct in [false, true] {
            let sources = "<source src='\(hls.replacingOccurrences(of: "&", with: "&amp;"))'>" +
                (direct ? "<source src='\(mp4)'>" : "")
            try await fixture.load(fixture.article("<video src='blob:https://x.com/fixture'>\(sources)</video>"))
            let payload = try await fixture.scan()
            let result = try PageMediaDiscovery.parse(payload)
            XCTAssertEqual(result.candidates.count, 1)
            XCTAssertEqual(result.candidates.first?.url.absoluteString, direct ? mp4 : hls)
            XCTAssertEqual(result.candidates.first?.kind, direct ? .video : .stream)
            XCTAssertEqual(payload["xVideoCount"] as? Int, 1)
            XCTAssertEqual(payload["xVideoState"] as? String, "sourceAvailable")
        }
        report("x-source-precedence", ["cases": 2, "signedQueryPreserved": true])
    }

    @MainActor
    func testLazyGIFThumbnailAndUnloadedVideoKeepTheirOwnedPlayerState() async throws {
        let fixture = try await XScannerFixture.make()
        defer { fixture.close() }
        try await fixture.load(fixture.article("""
        <div data-testid="videoComponent"><div data-testid="videoPlayer">
          <img src="https://pbs.twimg.com/tweet_video_thumb/OwnGIF.jpg?format=jpg&amp;name=small">
        </div></div>
        <div data-testid="quoteTweet"><div data-testid="videoPlayer">
          <img src="https://pbs.twimg.com/tweet_video_thumb/QuotedGIF.jpg">
        </div></div>
        """))
        let gifPayload = try await fixture.scan()
        let gif = try PageMediaDiscovery.parse(gifPayload)
        XCTAssertEqual(gif.candidates.map(\.url.absoluteString), ["https://video.twimg.com/tweet_video/OwnGIF.mp4"])
        XCTAssertEqual(gifPayload["xVideoCount"] as? Int, 1)

        try await fixture.load(fixture.article("""
        <input type="password" value="FORM_SECRET_MUST_NOT_LEAVE_PAGE">
        <div data-testid="videoComponent"><div data-testid="videoPlayer"><video></video></div></div>
        <div data-testid="quoteTweet"><video src="https://video.twimg.com/quoted.mp4"></video></div>
        <div role="link"><video src="https://video.twimg.com/linked.mp4"></video></div>
        """))
        let pending = try await fixture.scan()
        XCTAssertEqual(pending["xVideoState"] as? String, "sourcePending")
        XCTAssertEqual(pending["xVideoCount"] as? Int, 1)
        XCTAssertTrue(try PageMediaDiscovery.parse(pending).candidates.isEmpty)
        let json = try JSONSerialization.data(withJSONObject: pending)
        XCTAssertFalse(String(decoding: json, as: UTF8.self).contains("FORM_SECRET_MUST_NOT_LEAVE_PAGE"))
        report("x-lazy-player", ["cases": 2, "quotedPlayersExcluded": true, "passwordExcluded": true])
    }

    @MainActor
    func testHiddenDuplicateAndNestedArticlesKeepExactPostOwnership() async throws {
        let fixture = try await XScannerFixture.make()
        defer { fixture.close() }
        let target = fixture.article("<video src='https://video.twimg.com/target.mp4'></video>")
        try await fixture.load(target + "<div hidden>" + target + "</div>")
        let visible = try await fixture.scan()
        XCTAssertEqual(visible["matchedPost"] as? Bool, true)
        XCTAssertEqual(try PageMediaDiscovery.parse(visible).candidates.count, 1)

        for wrapped in [
            "<article><a href='/other/status/987654321'><time>Other</time></a>" + target + "</article>",
            "<div data-testid='quoteTweet'>" + target + "</div>",
            target + target,
            "<article><video src='https://video.twimg.com/unowned.mp4'></video></article>"
        ] {
            try await fixture.load(wrapped)
            let payload = try await fixture.scan()
            XCTAssertEqual(payload["matchedPost"] as? Bool, false)
            XCTAssertEqual(payload["xVideoCount"] as? Int, 0)
            XCTAssertTrue(try PageMediaDiscovery.parse(payload).candidates.isEmpty)
        }
        report("x-post-ownership", ["cases": 5, "hiddenDuplicateHandled": true])
    }

    @MainActor
    func testSafariRetryFindsADelayedSourceAndCompletesOnce() async throws {
        let fixture = try await XScannerFixture.make()
        defer { fixture.close() }
        try await fixture.load(fixture.article("<div data-testid='videoPlayer'><video id='player'></video></div>"))
        let payload = try await fixture.run("""
        setTimeout(function () {
          document.getElementById('player').setAttribute('src',
            'https://video.twimg.com/ext_tw_video/fixture/pu/pl/late.m3u8?sig=fixture%2Bvalue');
        }, 250);
        """)
        let result = try PageMediaDiscovery.parse(payload)
        XCTAssertEqual(result.candidates.first?.url.absoluteString,
                       "https://video.twimg.com/ext_tw_video/fixture/pu/pl/late.m3u8?sig=fixture%2Bvalue")
        try await Task.sleep(nanoseconds: 300_000_000)
        let completions = try await fixture.completionCount()
        XCTAssertEqual(completions, 1)
        report("x-delayed-source", ["candidateCount": result.candidates.count, "completionCount": 1])
    }

    @MainActor
    func testSafariRetryEndsForPendingPlayersAndNeverSwitchesPosts() async throws {
        let fixture = try await XScannerFixture.make()
        defer { fixture.close() }
        let original = fixture.article("<div data-testid='videoPlayer'><video></video></div>")
        try await fixture.load(original)
        let started = Date()
        let pending = try await fixture.run()
        XCTAssertLessThan(Date().timeIntervalSince(started), 4.5)
        XCTAssertEqual(pending["xVideoState"] as? String, "sourcePending")
        XCTAssertTrue(try PageMediaDiscovery.parse(pending).candidates.isEmpty)
        let pendingCompletions = try await fixture.completionCount()
        XCTAssertEqual(pendingCompletions, 1)

        try await fixture.load(original)
        let moved = try await fixture.run("""
        setTimeout(function () {
          history.replaceState(null, '', '/other/status/987654321');
          document.body.innerHTML = "<article><a href='/other/status/987654321'><time>Other</time></a><video src='https://video.twimg.com/other.mp4'></video></article>";
        }, 80);
        """)
        XCTAssertEqual(moved["pageURL"] as? String, XScannerFixture.page)
        XCTAssertEqual(moved["matchedPost"] as? Bool, false)
        let movedEvidence = try XCTUnwrap(moved["xDiscovery"] as? [String: Any])
        XCTAssertEqual(movedEvidence["resourceAPI"] as? String, "unread")
        XCTAssertEqual(movedEvidence["captureState"] as? String, "unread")
        for key in ["resourceEntries", "resourceMasters", "videoPosters", "containerPosters", "missingPosters", "ambiguousPosters", "captureMasters"] {
            XCTAssertEqual(movedEvidence[key] as? Int, 0, key)
        }
        XCTAssertTrue(try PageMediaDiscovery.parse(moved).candidates.isEmpty)
        let movedCompletions = try await fixture.completionCount()
        XCTAssertEqual(movedCompletions, 1)
        report("x-bounded-retry", ["cases": 2, "navigationKeptOriginalPost": true])
    }

    @MainActor
    func testGenericChoicesRetainResolutionFPSAndUnknownQualityWithoutChangingURLs() async throws {
        let fixture = try await XScannerFixture.make()
        defer { fixture.close() }
        let high = "https://media.example.test/alpha.mp4?sig=fixture%2Bvalue"
        try await fixture.load("""
        <input type="password" value="QUALITY_FORM_SECRET_MUST_NOT_LEAVE_PAGE">
        <video title="Same clip"><source src="https://media.example.test/bravo.mp4" type="video/mp4" data-res="720"></video>
        <video title="Same clip"><source src="\(high)" type="video/mp4" label="1080p"></video>
        <video title="Same clip"><source src="\(high)" type="video/mp4" data-fps="60"></video>
        <video title="Same clip"><source src="https://media.example.test/charlie.mp4" type="video/mp4" label="480p"></video>
        <video title="Same clip" src="https://media.example.test/delta.mp4" width="320" height="180"></video>
        <img src="https://media.example.test/animation.gif" alt="Same clip">
        """, pageURL: URL(string: "https://example.test/quality-choices")!)
        let payload = try await fixture.scan()
        let result = try PageMediaDiscovery.parse(payload)
        XCTAssertEqual(result.candidates.count, 5)
        XCTAssertEqual(result.candidates.filter { $0.kind == .video }.count, 4)
        let best = try XCTUnwrap(result.candidates.first)
        XCTAssertEqual(best.url.absoluteString, high, "Signed source URLs remain unchanged while duplicate metadata is merged.")
        XCTAssertEqual(best.quality?.height, 1080)
        XCTAssertEqual(best.quality?.frameRate, 60)
        XCTAssertEqual(result.candidates[1].quality?.height, 720)
        XCTAssertEqual(result.candidates[2].quality?.height, 480)
        let unknown = try XCTUnwrap(result.candidates.first { $0.url.lastPathComponent == "delta.mp4" })
        XCTAssertNil(unknown.quality, "HTML layout width/height are not video resolution.")
        XCTAssertNotNil(result.candidates.first { $0.url.lastPathComponent == "animation.gif" })
        let encoded = try JSONSerialization.data(withJSONObject: payload)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("QUALITY_FORM_SECRET_MUST_NOT_LEAVE_PAGE"))
        report("generic-quality-choices", [
            "candidateCount": result.candidates.count, "videoCount": 4, "knownResolutions": [1080, 720, 480],
            "mergedFPS": 60, "layoutDimensionsIgnored": true, "signedQueryPreserved": true
        ])
    }


    private func report(_ name: String, _ values: [String: Any]) {
        var report = values
        report["fixtureOnly"] = true
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]) {
            print("BROWSER_RUNTIME_REPORT " + name + " " + String(decoding: data, as: UTF8.self))
        }
    }
}

@MainActor
private final class XScannerFixture: NSObject, WKNavigationDelegate {
    static let page = "https://x.com/fixture/status/123456789"
    let webView: WKWebView
    let window: UIWindow
    private weak var previousKeyWindow: UIWindow?
    private var didFinish = false
    private var navigationError: Error?

    static func make() async throws -> XScannerFixture {
        let deadline = Date().addingTimeInterval(5)
        while !UIApplication.shared.connectedScenes.contains(where: { $0 is UIWindowScene }), Date() < deadline {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            throw NSError(domain: "XScannerFixture", code: 1)
        }
        return XScannerFixture(scene: scene)
    }

    private init(scene: UIWindowScene) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.mediaTypesRequiringUserActionForPlayback = .all
        webView = WKWebView(frame: .zero, configuration: config)
        window = UIWindow(windowScene: scene)
        super.init()
        previousKeyWindow = scene.windows.first(where: { $0.isKeyWindow })
        let controller = UIViewController()
        window.rootViewController = controller
        window.frame = scene.coordinateSpace.bounds
        window.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.normal.rawValue + 1)
        webView.frame = window.bounds
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        controller.view.addSubview(webView)
        webView.navigationDelegate = self
        window.makeKeyAndVisible()
    }

    func close() {
        webView.stopLoading()
        webView.navigationDelegate = nil
        window.isHidden = true
        window.rootViewController = nil
        previousKeyWindow?.makeKey()
    }

    func article(_ content: String) -> String {
        "<article><a href='/fixture/status/123456789'><time>Fixture time</time></a>" + content + "</article>"
    }

    func load(_ body: String, pageURL: URL? = nil) async throws {
        didFinish = false
        navigationError = nil
        let fixtureID = UUID().uuidString
        let html = """
        <!doctype html><html><head><meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
        <meta name="kimiko-scanner-fixture" content="\(fixtureID)">
        <title>Local X scanner fixture</title></head><body>\(body)</body></html>
        """
        webView.loadHTMLString(html, baseURL: pageURL ?? URL(string: Self.page)!)
        // A fresh WebContent process can take longer after the preceding
        // browser fixtures. Allow the same finite cold-start bound as the
        // offline readiness fixture, without accepting an earlier document.
        let deadline = Date().addingTimeInterval(30)
        while (!didFinish || webView.isLoading), navigationError == nil, Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        if let navigationError { throw navigationError }
        guard didFinish, !webView.isLoading else {
            throw NSError(domain: "XScannerFixture", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "The exact offline scanner fixture did not finish loading within 30 seconds."])
        }
        let exactDocument = try await evaluate("document.readyState === 'complete' && document.querySelector('meta[name=kimiko-scanner-fixture]')?.content === '\(fixtureID)'") as? Bool
        guard exactDocument == true else {
            throw NSError(domain: "XScannerFixture", code: 4,
                          userInfo: [NSLocalizedDescriptionKey: "WebKit did not render the exact requested scanner fixture."])
        }
    }

    func scan() async throws -> [String: Any] {
        let value = try await evaluate(PageMediaDiscovery.script(in: .main))
        return try XCTUnwrap(value as? [String: Any])
    }

    func run(_ mutation: String = "", reusePreprocessor: Bool = false) async throws -> [String: Any] {
        let resource = try XCTUnwrap(Bundle.main.url(forResource: "SafariMedia", withExtension: "js"))
        let script = try String(contentsOf: resource, encoding: .utf8)
        _ = try await evaluate("""
        (function () {
          \(reusePreprocessor ? "" : script + "\nwindow.__kimikoPreprocessor = ExtensionPreprocessingJS;")
          window.__dylanFixtureResult = null;
          window.__dylanFixtureCount = 0;
          \(mutation)
          window.__kimikoPreprocessor.run({completionFunction: function(value) {
            window.__dylanFixtureResult = value;
            window.__dylanFixtureCount++;
          }});
          return true;
        })();
        """)
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if let result = try await evaluate("window.__dylanFixtureResult") as? [String: Any] { return result }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw NSError(domain: "XScannerFixture", code: 3)
    }

    func completionCount() async throws -> Int {
        try await evaluate("window.__dylanFixtureCount") as? Int ?? -1
    }

    func documentSnapshot() async throws -> String {
        let value = try await evaluate("document.documentElement.outerHTML")
        return try XCTUnwrap(value as? String)
    }

    func finalize(_ arguments: [String: Any]) async throws {
        let data = try JSONSerialization.data(withJSONObject: arguments, options: [.sortedKeys])
        _ = try await evaluate("window.__kimikoPreprocessor.finalize(\(String(decoding: data, as: UTF8.self))); true;")
    }

    func button(_ identifier: String, in view: UIView) throws -> UIButton {
        if let button = view as? UIButton, button.accessibilityIdentifier == identifier { return button }
        for child in view.subviews {
            if let found = try? button(identifier, in: child) { return found }
        }
        throw NSError(domain: "SafariFinalizeFixture", code: 2, userInfo: [NSLocalizedDescriptionKey: identifier])
    }

    private func evaluate(_ script: String) async throws -> Any? {
        try await withCheckedThrowingContinuation { continuation in
            webView.evaluateJavaScript(script, in: nil, in: .defaultClient) { result in
                switch result {
                case .success(let value): continuation.resume(returning: value)
                case .failure(let error): continuation.resume(throwing: error)
                }
            }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { didFinish = true }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { navigationError = error }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { navigationError = error }
}

