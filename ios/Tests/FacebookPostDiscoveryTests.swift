import XCTest
import Foundation
@testable import DylanDownloaderCore

final class FacebookPostDiscoveryTests: XCTestCase {
    private let page = URL(string: "https://www.facebook.com/person/posts/pfbidFixture123/")!
    private let movie = "https://video.fixture.fbcdn.net/full.mp4?sig=keep%2Bthis"
    private let picture = "https://scontent.fixture.fbcdn.net/full.avif?sig=keep%2Bthis"

    func testProfileVideoTitlesAndVideoPHPSelectOneIDAndUseTheRegularPlayer() throws {
        for raw in ["https://www.facebook.com/person/videos/a-video-title/123/",
                    "https://www.facebook.com/person/videos/a%20video/123/",
                    "https://m.facebook.com/video.php?v=123", "https://facebook.com/watch/?v=123"] {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertTrue(MediaDiscovery.isFacebookVideoURL(url))
            XCTAssertEqual(MediaDiscovery.facebookVideoID(for: url), "123")
            let endpoint = try MediaDiscovery.facebookEmbedURL(for: url)
            let parts = try XCTUnwrap(URLComponents(url: endpoint, resolvingAgainstBaseURL: false))
            XCTAssertEqual(parts.queryItems?.first { $0.name == "href" }?.value, "https://www.facebook.com/watch/?v=123")
        }
        for raw in ["https://facebook.com.evil.test/person/videos/title/123/", "https://user:secret@facebook.com/video.php?v=123",
                    "https://facebook.com/video.php?v=123&v=456", "https://facebook.com/person/videos/a%2Fb/123/"] {
            XCTAssertNil(MediaDiscovery.facebookVideoID(for: URL(string: raw)!))
        }
        let profile = URL(string: "https://facebook.com/person/videos/title/123/")!
        for direct in [movie, movie + "&opaque=a&amp;b"] {
            let metadata = try html(video("123", url: direct)) + "<video src='https://video.fixture.fbcdn.net/recommended.mp4'></video>"
            XCTAssertEqual(MediaDiscovery.candidates(in: metadata, pageURL: profile).map(\.url.absoluteString), [direct])
        }
    }

    func testStoryAttachmentsKeepTheirDifferentVideoIDAndIgnoreRecommendations() throws {
        let own: [String: Any] = ["__typename": "Story", "url": page.absoluteString,
            "comet_sections": ["content": ["story": ["attachments": [["media": video("777", url: movie)]]]]],
            "feedback": ["attachments": [["media": video("888", url: movie + "&unrelated=1")]]]]
        let other: [String: Any] = ["__typename": "Story", "post_id": "pfbidOther",
            "attachments": [["media": video("999", url: movie + "&other=1")]]]
        let found = FacebookPostDiscovery.media(in: try html([own, other]), for: page)
        XCTAssertEqual(found.videoIDs, ["777"])
        XCTAssertEqual(found.candidates.map(\.url.absoluteString), [movie])
        XCTAssertEqual(found.candidates.first?.sourcePageURL, page)
        let shared = try SharedLinkDiscovery.result(from: found.candidates, requestedURL: page)
        XCTAssertEqual(shared.candidates.map(\.kind), [.video])
    }

    func testPhotoPostsKeepLargestFullFrameAVIFAndAreAcceptedByShare() throws {
        let photoPage = URL(string: "https://www.facebook.com/photo/?fbid=321")!
        let object: [String: Any] = ["__typename": "Photo", "id": "321",
            "image": ["uri": picture, "width": 1600, "height": 2400],
            "images": [["source": picture + "&stp=c0.0.2000.2000", "width": 2000, "height": 2000]]]
        let metadata = try html([object, ["__typename": "Photo", "id": "999",
            "image": ["uri": picture + "&unrelated=1", "width": 4000, "height": 4000]]])
        let candidates = MediaDiscovery.candidates(in: metadata, pageURL: photoPage, requestedURL: photoPage, videosOnly: true)
        XCTAssertEqual(candidates.map(\.url.absoluteString), [picture])
        XCTAssertEqual(candidates.first?.kind, .image)
        let result = try SharedLinkDiscovery.result(from: candidates, requestedURL: photoPage)
        XCTAssertEqual(result.candidates.count, 1)
    }

    func testPhotoMetadataDoesNotBecomeAVideoAndWrongCanonicalPhotoIsRejected() throws {
        let photo = URL(string: "https://facebook.com/photo.php?fbid=321")!
        let metadata = "<meta property='og:image' content='\(picture)'>"
        XCTAssertEqual(MediaDiscovery.candidates(in: metadata, pageURL: photo).first?.kind, .image)
        let wrong = metadata + "<meta property='og:url' content='https://facebook.com/photo/?fbid=999'>"
        XCTAssertTrue(MediaDiscovery.candidates(in: wrong, pageURL: photo).isEmpty)
        let reel = URL(string: "https://facebook.com/reel/321/")!
        XCTAssertTrue(MediaDiscovery.candidates(in: metadata, pageURL: reel).isEmpty)
    }

    func testWrongPostRedirectLoginAvatarAndUnsafeSourceAreRejected() throws {
        let metadata = try html(["__typename": "Story", "url": page.absoluteString,
            "attachments": [["media": video("777", url: "https://video.fixture.fbcdn.net.evil.test/full.mp4")]],
            "actor": ["__typename": "Photo", "image": ["uri": picture]]])
        XCTAssertTrue(FacebookPostDiscovery.media(in: metadata, for: page).candidates.isEmpty)
        for other in ["https://facebook.com/person/posts/pfbidOther/", "https://facebook.com/login/"] {
            XCTAssertTrue(MediaDiscovery.candidates(in: metadata, pageURL: URL(string: other)!, requestedURL: page).isEmpty)
        }
        let foreign = MediaCandidate(url: URL(string: movie)!, title: "Wrong post", kind: .video,
            sourcePageURL: URL(string: "https://facebook.com/person/posts/pfbidOther/"))
        XCTAssertThrowsError(try SharedLinkDiscovery.result(from: [foreign], requestedURL: page))
    }

    func testSingleExposedVideoIdentityCanUseFallbackWithoutInventingAFile() throws {
        let metadata = try html(["__typename": "Story", "post_id": "pfbidFixture123",
            "attachments": [["media": ["__typename": "Video", "id": "777"]]]])
        let found = FacebookPostDiscovery.media(in: metadata, for: page)
        XCTAssertEqual(found.videoIDs, ["777"])
        XCTAssertTrue(found.candidates.isEmpty)
        XCTAssertTrue(FacebookPostDiscovery.media(in: String(repeating: " ", count: DownloadPolicy.maximumHTMLBytes + 1), for: page).videoIDs.isEmpty)
    }

    func testPostAndPhotoRoutesRejectAmbiguityAndForeignHosts() {
        XCTAssertEqual(FacebookPostDiscovery.postID(for: URL(string: "https://m.facebook.com/story.php?story_fbid=pfbidFixture123&id=42")!), "pfbidFixture123")
        XCTAssertTrue(FacebookPostDiscovery.isMediaPostURL(URL(string: "https://www.facebook.com/share/p/AbCd/")!))
        for raw in ["https://facebook.com/photo/?fbid=123&fbid=456", "https://facebook.com.evil.test/photo/?fbid=123", "http://facebook.com/photo/?fbid=123"] {
            XCTAssertFalse(FacebookPostDiscovery.isMediaPostURL(URL(string: raw)!))
        }
    }

    private func video(_ id: String, url: String) -> [String: Any] {
        ["__typename": "Video", "id": id, "videoDeliveryLegacyFields": ["browser_native_hd_url": url]]
    }

    private func html(_ value: Any) throws -> String {
        "<script type='application/json'>" + String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), as: UTF8.self) + "</script>"
    }
}
