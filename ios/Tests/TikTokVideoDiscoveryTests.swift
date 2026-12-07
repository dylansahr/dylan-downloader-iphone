import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import DylanDownloaderCore

final class TikTokVideoDiscoveryTests: XCTestCase {
    fileprivate static let id = "7278798929410510001"
    fileprivate static let post = URL(string: "https://www.tiktok.com/@fixture/video/" + id)!
    fileprivate static let download = "https://v16.tiktokcdn-us.com/download/fixture.mp4?sig=original%2Bvalue"

    func testRecognizesVideoAndShareLinksWithoutChangingTheSelectedPost() {
        let short = URL(string: "https://vm.tiktok.com/ZFixture/")!
        XCTAssertEqual(TikTokVideoDiscovery.postID(for: Self.post), Self.id)
        XCTAssertTrue(TikTokVideoDiscovery.allowsLookup(from: short, to: Self.post))
        XCTAssertTrue(TikTokVideoDiscovery.accepts(URL(string: "https://www.tiktok.com/t/ZFixture/")!))
        for link in [
            "https://www.tiktok.com/@fixture",
            "https://www.tiktok.com/@fixture/photo/" + Self.id,
            "https://www.tiktok.com/@fixture/video/" + Self.id + "2",
            "https://www.tiktok.com.evil.example/@fixture/video/" + Self.id,
            "https://www.tiktok.com:8443/@fixture/video/" + Self.id,
            "https://www.tiktok.com/@fixture%2Fvideo/" + Self.id
        ] {
            XCTAssertFalse(TikTokVideoDiscovery.allowsLookup(from: Self.post, to: URL(string: link)!))
        }
    }

    func testSelectsTheAdvertisedFileForTheExactPost() throws {
        let data = try Self.page(item: ["id": Self.id, "desc": "Fixture",
            "video": ["downloadAddr": Self.download, "playAddr": "https://v16.tiktokcdn-us.com/unrelated.mp4",
                      "width": 720, "height": 1280]])
        let page = try TikTokVideoDiscovery.result(in: data, for: Self.post)
        XCTAssertEqual(page.pageURL, Self.post)
        XCTAssertEqual(page.candidates.count, 1)
        let video = try XCTUnwrap(page.candidates.first)
        XCTAssertEqual(video.url.absoluteString, Self.download)
        XCTAssertEqual(video.sourcePageURL, Self.post)
        XCTAssertEqual(video.kind, .video)
        XCTAssertEqual(video.mimeType, "video/mp4")
    }

    func testRejectsPlaybackOnlyAndRespectsDownloadRestrictions() throws {
        let fixtures: [([String: Any], TikTokVideoError)] = [
            (["id": Self.id, "video": ["playAddr": Self.download]], .downloadNotOffered),
            (["id": Self.id, "video": ["downloadAddr": Self.download],
              "itemControl": ["canDownload": false]], .downloadsDisabled),
            (["id": Self.id, "video": ["downloadAddr": Self.download], "privateItem": true], .unavailable),
            (["id": Self.id + "2", "video": ["downloadAddr": Self.download]], .unavailable),
            (["id": Self.id, "video": ["downloadAddr": "https://v16.tiktokcdn-us.com.example.test/download.mp4"]],
             .downloadNotOffered)
        ]
        for (item, reason) in fixtures {
            let page = try Self.page(item: item)
            XCTAssertThrowsError(try TikTokVideoDiscovery.result(in: page, for: Self.post)) { error in
                XCTAssertEqual(error as? TikTokVideoError, reason)
            }
        }
    }

    func testLegacyPageUsesOnlyTheRequestedPost() throws {
        let json = try JSONSerialization.data(withJSONObject: ["ItemModule": [
            Self.id + "2": ["id": Self.id + "2", "video": ["downloadAddr": "https://v16.tiktokcdn-us.com/other.mp4"]],
            Self.id: ["id": Self.id, "video": ["downloadAddr": Self.download]]
        ]])
        let html = "<script type='application/json' id='SIGI_STATE'>" + String(decoding: json, as: UTF8.self) + "</script>"
        let result = try TikTokVideoDiscovery.result(in: Data(html.utf8), for: Self.post)
        XCTAssertEqual(result.candidates.map { $0.url.absoluteString }, [Self.download])
    }

    func testPublicLookupUsesTikTokSpecificHTTPStatus() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TikTokVideoFixtureProtocol.self]
        let found = try await MediaDiscovery.inspectTikTok(Self.post, configuration: configuration)
        XCTAssertEqual(found.candidates.first?.url.absoluteString, Self.download)
        let denied = URL(string: Self.post.absoluteString + "?fixture=denied")!
        do {
            _ = try await MediaDiscovery.inspectTikTok(denied, configuration: configuration)
            XCTFail("An HTTP rejection cannot produce a download.")
        } catch {
            XCTAssertEqual(error as? TikTokVideoError, .httpStatus(403))
            XCTAssertTrue(SharedLinkDiscovery.message(for: error).contains("HTTP 403"))
        }
    }

    fileprivate static func page(item: [String: Any]) throws -> Data {
        let json = try JSONSerialization.data(withJSONObject: ["__DEFAULT_SCOPE__": [
            "webapp.video-detail": ["statusCode": 0, "itemInfo": ["itemStruct": item]]
        ]])
        let html = "<script id=\"__UNIVERSAL_DATA_FOR_REHYDRATION__\" type=\"application/json\">"
            + String(decoding: json, as: UTF8.self) + "</script>"
        return Data(html.utf8)
    }
}

private final class TikTokVideoFixtureProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, TikTokVideoDiscovery.postID(for: url) == TikTokVideoDiscoveryTests.id,
              let html = try? TikTokVideoDiscoveryTests.page(item: ["id": TikTokVideoDiscoveryTests.id,
                "video": ["downloadAddr": TikTokVideoDiscoveryTests.download]]),
              let response = HTTPURLResponse(url: url, statusCode: url.query == nil ? 200 : 403, httpVersion: "HTTP/1.1",
                                             headerFields: ["Content-Type": "text/html"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: html)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
