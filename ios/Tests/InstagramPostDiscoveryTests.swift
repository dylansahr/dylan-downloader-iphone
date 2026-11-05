import XCTest
import Foundation
@testable import DylanDownloaderCore

final class InstagramPostDiscoveryTests: XCTestCase {
    let page = URL(string: "https://www.instagram.com/p/ExactPost/?signed=keep%2Bvalue")!
    let full = "https://scontent-fixture.cdninstagram.com/v/full.webp?sig=keep%2Bvalue"
    func media(_ code: String = "ExactPost", variants: [[String: Any]]? = nil) -> [String: Any] {
        ["code": code, "original_width": 1440, "original_height": 1920, "media_type": 1,
         "image_versions2": ["candidates": variants ?? [["url": full], ["url": full + "&stp=c0.240.1440.1440a_dst-webp_s640x640"]]]]
    }
    func markup(_ node: [String: Any]) throws -> String {
        "<meta property='og:image' content='\(full)&amp;stp=c0.0.640.640a_dst-jpg_s640x640'><script type='application/json'>" + String(decoding: try JSONSerialization.data(withJSONObject: ["data": ["post": node]]), as: UTF8.self) + "</script>"
    }
    func testExplicitFullImageBeatsSquarePreviewWithoutURLRewriting() throws {
        let found = MediaDiscovery.candidates(in: try markup(media()), pageURL: page)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.url.absoluteString, full)
        XCTAssertEqual(found.first?.quality?.width, 1440)
        XCTAssertEqual(found.first?.quality?.height, 1920)
        XCTAssertEqual(found.first?.kind, .image)
    }
    func testOpenGraphPreviewAloneIsNotOfferedAsACompletePhoto() {
        XCTAssertTrue(MediaDiscovery.candidates(in: "<meta property='og:image' content='\(full)&amp;stp=dst-jpg_s640x640'>", pageURL: page).isEmpty)
    }
    func testAnotherPostAndRedirectedLoginCannotSupplyThePhoto() throws {
        XCTAssertTrue(MediaDiscovery.candidates(in: try markup(media("DifferentPost")), pageURL: page).isEmpty)
        XCTAssertTrue(MediaDiscovery.candidates(in: try markup(media()), pageURL: URL(string: "https://www.instagram.com/accounts/login/")!, requestedURL: page).isEmpty)
    }
    func testLargerSquareVariantIsRejectedAgainstPortraitDimensions() {
        let nodes = [media(variants: [["url": full + "&large=1", "width": 2000, "height": 2000],
                                    ["url": full + "&portrait=1", "width": 1080, "height": 1440]])]
        let found = InstagramPostDiscovery.candidates(in: nodes, for: page)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.url.query, "sig=keep%2Bvalue&portrait=1")
    }
    func testCarouselRetainsDistinctPhotosAndIgnoresRecommendations() throws {
        var root = media(); root["carousel_media"] = [media(), media(variants: [["url": full + "&second=1"]])]
        let json: [String: Any] = ["recommendations": [media("WrongPost")], "selected": root]
        let nodes = InstagramPostDiscovery.mediaNodes(in: json, for: page)
        XCTAssertEqual(InstagramPostDiscovery.candidates(in: nodes, for: page).count, 2)
    }
    func testSharedInstagramPhotoRemainsAnImageFromTheExactPost() throws {
        let candidates = InstagramPostDiscovery.candidates(in: [media()], for: page)
        let result = try SharedLinkDiscovery.result(from: candidates, requestedURL: page)
        XCTAssertEqual(result.candidates.first?.kind, .image)
        XCTAssertEqual(result.candidates.first?.url.absoluteString, full)
        XCTAssertEqual(result.candidates.first?.sourcePageURL, page)
    }
    func testSafariPayloadUsesScopedMetadataAndRejectsOldGenericPreviewRows() throws {
        var payload: [String: Any] = ["version": 1, "pageURL": page.absoluteString, "title": "Fixture", "mode": "generic", "capped": false,
            "items": [["url": full + "&stp=dst-jpg_s640x640", "kind": "image"]]]
        XCTAssertTrue(try PageMediaDiscovery.parse(payload).candidates.isEmpty)
        payload["instagramMedia"] = [media()]
        XCTAssertEqual(try PageMediaDiscovery.parse(payload).candidates.first?.url.absoluteString, full)
    }
    func testUntrustedHostsAndCroppedOnlyMediaFailClosed() {
        XCTAssertNil(InstagramPostDiscovery.postID(for: URL(string: "https://instagram.com.evil.test/p/ExactPost/")!))
        XCTAssertTrue(InstagramPostDiscovery.candidates(in: [media(variants: [["url": "https://evil.test/original.jpg"]])], for: page).isEmpty)
        XCTAssertTrue(InstagramPostDiscovery.candidates(in: [media(variants: [["url": full + "&stp=c0.240.1440.1440a_dst-webp_s640x640"]])], for: page).isEmpty)
    }
}
