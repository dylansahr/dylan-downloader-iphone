import XCTest
import UIKit
import UniformTypeIdentifiers
import SafariServices
import WebKit
@testable import DylanDownloader

final class InstagramPhotoRuntimeTests: XCTestCase {
    @MainActor
    func testAppSafariRouteUsesSystemControlsAndSpacedDisplayName() throws {
        let clipboard = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: clipboard.name) }
        let source = "https://x.com/fixture/status/123?sig=unchanged%2Bvalue"
        clipboard.setItems([[UTType.url.identifier: source]])
        XCTAssertEqual(LinkPasteboard.read(clipboard), source)
        clipboard.setItems([[UTType.url.identifier: Data(source.utf8)]])
        XCTAssertEqual(LinkPasteboard.read(clipboard), source)
        clipboard.url = try XCTUnwrap(URL(string: source))
        XCTAssertEqual(LinkPasteboard.read(clipboard), source)
        clipboard.string = "  " + source + "\n"
        XCTAssertEqual(LinkPasteboard.read(clipboard), source)
        clipboard.items = []
        XCTAssertNil(LinkPasteboard.read(clipboard))
        let browser = SafariBrowserPage.controller(for: URL(string: "https://127.0.0.1:9/fixture")!)
        XCTAssertEqual(browser.dismissButtonStyle, .done)
        XCTAssertFalse(browser.configuration.entersReaderIfAvailable)
        XCTAssertNil(browser.configuration.activityButton)
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String, "Kimiko’s\u{2002}Downloader")
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "CFBundleSpokenName") as? String, "Kimiko’s Downloader")
        report("system-safari-app-route", ["systemSafariController": true, "standardShareControls": true,
            "localizedVisibleSpacePackaged": true, "URLAndTextPasteVerified": true, "physicalHomeScreenAppearanceTested": false])
    }

    @MainActor
    func testSafariSnapshotChoosesFullPortraitInsteadOfInstagramSquarePreview() async throws {
        let page = URL(string: "https://www.instagram.com/p/ExactPost/")!
        let full = "https://scontent-fixture.cdninstagram.com/v/full.webp?sig=preserved%2Bvalue"
        let variants: [[String: Any]] = [["url": full], ["url": full + "&stp=dst-jpg_s640x640"]]
        let post: [String: Any] = ["code": "ExactPost", "media_type": 1,
            "original_width": 1440, "original_height": 1920,
            "caption": "This unrelated text must not leave the page.",
            "image_versions2": ["candidates": variants]]
        let metadata: [String: Any] = ["data": ["post": post]]
        let json = String(decoding: try JSONSerialization.data(withJSONObject: metadata), as: UTF8.self)
        let html = """
        <html><head><meta http-equiv='Content-Security-Policy' content="default-src 'none'">
        <meta property='og:image' content='\(full)&amp;stp=c0.240.1440.1440a_dst-jpg_s640x640'>
        <script type='application/json'>\(json)</script></head><body>Controlled photo post</body></html>
        """
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 393, height: 700), configuration: config)
        defer { web.stopLoading() }
        web.loadHTMLString(html, baseURL: page)
        let deadline = Date().addingTimeInterval(10)
        while (web.isLoading || web.url == nil), Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        let raw = try await web.evaluateJavaScript(PageMediaDiscovery.script())
        let payload = try XCTUnwrap(raw as? [String: Any])
        let result = try PageMediaDiscovery.parse(payload)
        XCTAssertEqual(result.candidates.count, 1)
        XCTAssertEqual(result.candidates.first?.url.absoluteString, full)
        XCTAssertEqual(result.candidates.first?.quality?.width, 1440)
        XCTAssertEqual(result.candidates.first?.quality?.height, 1920)
        let encoded = String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
        XCTAssertFalse(encoded.contains("This unrelated text"))
        report("instagram-full-frame-safari", ["width": 1440, "height": 1920,
            "squarePreviewRejected": true, "signedURLUnchanged": true, "nonMediaTextOmitted": true])
    }

    private func report(_ label: String, _ fields: [String: Any]) {
        var fields = fields; fields["fixtureOnly"] = true
        let data = try! JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
        print("BROWSER_RUNTIME_REPORT " + label + " " + String(decoding: data, as: UTF8.self))
    }
}
