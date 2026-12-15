import Foundation
import XCTest
@testable import DylanDownloaderCore

final class Rule34PostDiscoveryTests: XCTestCase {
    private let post = URL(string: "https://rule34.xxx/index.php?s=view&page=post&id=123456")!

    func testSharedPostPrefersTheOriginalGIFOverTheSampleAndOtherPageMedia() throws {
        let unrelated = (0..<160).map { "<a href='https://ads.example.test/ad-\($0).gif'>Preview</a>" }.joined()
        let markup = unrelated + """
        <img id="image" data-src="https://wimg.rule34.xxx/samples/42/sample_animation.jpg">
        <a href="/images/42/unrelated.gif">Original image</a>
        <div class="link-list">
          <div><a href="/index.php?page=post&amp;s=edit&amp;id=123456">Edit</a></div>
          <div><a href="//us.rule34.xxx/images//42/animation.gif?token=a%2Bb&amp;download=1">
            <strong>Original&nbsp;image</strong>
          </a></div>
        </div>
        <div id="comments"><div class="link-list"><a href="/images/42/comment.gif">Original image</a></div></div>
        """
        let candidates = MediaDiscovery.candidates(in: markup, pageURL: post, requestedURL: post, forSharedLink: true)
        let result = try SharedLinkDiscovery.result(from: candidates, requestedURL: post)
        let original = try XCTUnwrap(result.candidates.first)
        XCTAssertEqual(result.candidates.count, 1)
        XCTAssertEqual(original.url.absoluteString, "https://us.rule34.xxx/images//42/animation.gif?token=a%2Bb&download=1")
        XCTAssertEqual(original.sourcePageURL, post)
        XCTAssertEqual(original.mimeType, "image/gif")
        XCTAssertTrue(original.isOriginalGIF)
    }

    func testOriginalImageLinkCanContainAnMP4AndLazyPlayerIsTheFallback() throws {
        let player = """
        <div id="gelcomVideoContainer">
          <video id="gelcomVideoPlayer">
            <source data-src="//ahrimp4.rule34.xxx/samples/42/animation.mp4" type="video/mp4">
          </video>
        </div>
        <video src="https://ads.example.test/ad.mp4"></video>
        """
        let options = """
        <ul class="link-list"><li><a href="//api-cdn-mp4.rule34.xxx/images/42/animation.mp4">
          <b>Original image</b>
        </a></li></ul>
        """
        let original = try XCTUnwrap(MediaDiscovery.candidates(in: player + options, pageURL: post, forSharedLink: true).first)
        XCTAssertEqual(original.url.absoluteString, "https://api-cdn-mp4.rule34.xxx/images/42/animation.mp4")
        XCTAssertEqual(original.kind, .video)
        XCTAssertEqual(original.mimeType, "video/mp4")
        XCTAssertFalse(original.isOriginalGIF)
        let fallback = MediaDiscovery.candidates(in: player, pageURL: post, forSharedLink: true)
        XCTAssertEqual(fallback.map(\.url.absoluteString), ["https://ahrimp4.rule34.xxx/samples/42/animation.mp4"])
        XCTAssertTrue(fallback.first?.canConvertToGIF == true)
    }

    func testSnapshotAndLinkLookupAreBoundToTheSharedPostAndMediaHost() throws {
        let original = "https://us.rule34.xxx/images/42/animation.gif"
        let other = URL(string: "https://rule34.xxx/index.php?page=post&s=view&id=123457")!
        var payload: [String: Any] = ["version": 1, "pageURL": post.absoluteString, "title": "Animation fixture",
            "mode": "generic", "postID": "123456", "capped": false, "items": [
                ["url": "https://wimg.rule34.xxx/thumbnails/42/preview.gif"],
                ["url": "https://us.rule34.xxx.example.test/images/42/ad.gif"],
                ["url": original]
            ]]
        let snapshot = try PageMediaDiscovery.parse(payload)
        XCTAssertEqual(snapshot.candidates.map(\.url.absoluteString), [original])
        XCTAssertTrue(snapshot.candidates.first?.isOriginalGIF == true)
        XCTAssertThrowsError(try SharedLinkDiscovery.result(from: snapshot.candidates, requestedURL: other))
        let markup = "<div class='link-list'><a href='\(original)'>Original image</a></div>"
        XCTAssertTrue(MediaDiscovery.candidates(in: markup, pageURL: other, requestedURL: post).isEmpty)
        payload["postID"] = "123457"
        XCTAssertThrowsError(try PageMediaDiscovery.parse(payload)) {
            XCTAssertEqual($0 as? PageMediaDiscoveryError, .invalidPayload)
        }
        let duplicate = URL(string: post.absoluteString + "&id=123457")!
        XCTAssertNil(Rule34PostDiscovery.postID(for: duplicate))
    }
}
