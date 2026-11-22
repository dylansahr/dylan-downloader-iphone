import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import DylanDownloaderCore

final class RedditDiscoveryTests: XCTestCase {
    private let share = URL(string: "https://www.reddit.com/r/animation/s/Fixture123?utm_source=share")!
    private let post = URL(string: "https://www.reddit.com/r/animation/comments/abc123/fixture/")!
    private let cdn = "https://v.redd.it/clip123/"

    func testShareRedirectStaysWithTheRedditPostAndIgnoresTracking() throws {
        XCTAssertTrue(RedditPostDiscovery.isPostLink(share))
        XCTAssertNil(RedditPostDiscovery.postID(for: share))
        XCTAssertEqual(try RedditPostDiscovery.lookupURL(for: share).query, nil)
        XCTAssertEqual(RedditPostDiscovery.postID(for: post), "abc123")
        XCTAssertEqual(RedditPostDiscovery.postID(for: url("https://redd.it/abc123")), "abc123")
        XCTAssertEqual(RedditPostDiscovery.postID(for: url("https://www.reddit.com/gallery/abc123")), "abc123")
        XCTAssertTrue(RedditPostDiscovery.allowsLookup(from: share, to: post))
        for link in [
            "https://www.reddit.com/r/other/comments/abc123/fixture/",
            "https://www.reddit.com/r/animation/comments/abc123/fixture/?js_challenge=1",
            "https://www.reddit.com/r/animation/comments/abc123/fixture/?jsc_token=fixture",
            "https://www.reddit.com/r/animation/s/Other123",
            "https://reddit.com.example.test/r/animation/comments/abc123/fixture/",
            "https://www.reddit.com:8080/r/animation/comments/abc123/fixture/",
            "http://www.reddit.com/r/animation/comments/abc123/fixture/",
        ] {
            XCTAssertFalse(RedditPostDiscovery.allowsLookup(from: share, to: url(link)), link)
        }
        XCTAssertFalse(RedditPostDiscovery.allowsLookup(from: post, to: url("https://www.reddit.com/comments/wrong1/")))
        XCTAssertFalse(RedditPostDiscovery.isPostLink(url("https://www.reddit.com/r/animation/comments/abc123/fixture/comment1/")))
    }

    func testPostHTMLUsesItsOwnOriginalImageAndIgnoresCommentMedia() throws {
        let markup = """
        <meta property="og:image" content="https://preview.redd.it/preview.png">
        <shreddit-post id="t3_notit" post-type="image" content-href="https://i.redd.it/outside.png"></shreddit-post>
        <shreddit-post id="t3_abc123" post-type="image" post-title="A &amp; B"
          content-href="https://i.redd.it/photo.avif?sig=a%2Bb&amp;file=1">
          <img id="post-image" src="https://preview.redd.it/preview.png?width=200">
        </shreddit-post>
        <shreddit-comment><img src="https://i.redd.it/comment.gif"></shreddit-comment>
        """
        let choices = try RedditPostDiscovery.candidates(html: Data(markup.utf8), for: post)
        XCTAssertEqual(choices.map(\.url.absoluteString), ["https://i.redd.it/photo.avif?sig=a%2Bb&file=1"])
        XCTAssertEqual(choices.first?.sourcePageURL, post)
        XCTAssertEqual(choices.first?.title, "A & B")
        XCTAssertEqual(choices.first?.mimeType, "image/avif")
        XCTAssertEqual(choices.first?.kind, .image)
        let mediaLink = url("https://www.reddit.com/media?url=https%3A%2F%2Fi.redd.it%2Fanimation.gif")
        let image = try XCTUnwrap(RedditPostDiscovery.wrappedImage(for: mediaLink))
        XCTAssertTrue(image.isOriginalGIF)
        XCTAssertNil(RedditPostDiscovery.wrappedImage(for: url("https://www.reddit.com/media?url=https%3A%2F%2Fexample.test%2Ffile.gif")))
    }

    func testVideoHTMLFindsThePostsManifestAndKeepsItsFormatDistinctFromGIF() throws {
        let html = """
        <shreddit-post post-id="t3_abc123" post-type="video" content-href="https://v.redd.it/clip123">
          <shreddit-player-2 playback-url="https://v.redd.it/clip123/HLSPlaylist.m3u8?f=hd"
            poster="https://preview.redd.it/poster.jpg"></shreddit-player-2>
        </shreddit-post><shreddit-comment><video src="https://v.redd.it/comment123/DASH_360.mp4"></video></shreddit-comment>
        """
        let result = try RedditPostDiscovery.candidates(html: Data(html.utf8), for: post)
        let video = try XCTUnwrap(result.first)
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(video.url.absoluteString, cdn + "DASHPlaylist.mpd")
        XCTAssertEqual(video.kind, .stream)
        XCTAssertTrue(video.isDownloadable)
        XCTAssertTrue(video.canConvertToGIF)
        XCTAssertFalse(video.savesAsGIFByDefault)
        XCTAssertEqual(video.animationFileFormat, "MP4")

        let gif = try XCTUnwrap(RedditPostDiscovery.candidates(html: Data(
            html.replacingOccurrences(of: "post-type=\"video\"", with: "post-type=\"gif\"").utf8), for: post).first)
        XCTAssertTrue(gif.isVideoAnimation)
        XCTAssertEqual(gif.defaultSaveTitle, "Save GIF")
    }

    func testMetadataDistinguishesAHostedVideoFromALoopingMP4AndRejectsWrongOwnership() throws {
        let native = ["dash_url": cdn + "DASHPlaylist.mpd?token=a%2Bb",
                      "fallback_url": cdn + "DASH_720.mp4?source=fallback&amp;x=1", "height": 720, "width": 1280] as [String: Any]
        for animated in [false, true] {
            var media = native
            media["is_gif"] = animated
            let response = try listing(["secure_media": ["reddit_video": media]])
            let candidate = try XCTUnwrap(RedditPostDiscovery.candidates(metadata: response, for: post).first)
            XCTAssertEqual(candidate.url.absoluteString, cdn + (animated ? "DASH_720.mp4?source=fallback&x=1" : "DASHPlaylist.mpd?token=a%2Bb"))
            XCTAssertEqual(candidate.kind, animated ? .video : .stream)
            XCTAssertEqual(candidate.savesAsGIFByDefault, animated)
            XCTAssertEqual(candidate.quality?.height, animated ? 720 : nil)
            XCTAssertTrue(RedditPostDiscovery.isAttachment(candidate))
        }
        XCTAssertThrowsError(try RedditPostDiscovery.candidates(metadata: listing(["id": "notit"]), for: post))
        let original = try XCTUnwrap(RedditPostDiscovery.candidates(
            metadata: listing(["media": ["reddit_video": native]]), for: post).first)
        var other = original
        other.sourcePageURL = url("https://www.reddit.com/r/animation/comments/other/")
        let result = try SharedLinkDiscovery.result(from: [other, original], requestedURL: post)
        XCTAssertEqual(result.candidates, [original])
        XCTAssertEqual(try SharedLinkDiscovery.result(from: [original], requestedURL: share).pageURL, post)
    }

    func testGalleryKeepsTheListedOrderAndUsesTheDeclaredFullFiles() throws {
        let files = [
            "first": ["status": "valid", "e": "Image", "s": ["u": "https://preview.redd.it/original.png?width=2048&amp;s=a%2Bb"]],
            "second": ["status": "valid", "e": "AnimatedImage", "s": [
                "gif": "https://i.redd.it/animation.gif", "mp4": cdn + "DASH_360.mp4"]],
            "stranger": ["status": "valid", "e": "Image", "s": ["u": "https://i.redd.it/unlisted.jpg"]]
        ]
        let found = try RedditPostDiscovery.candidates(metadata: listing([
            "gallery_data": ["items": [["media_id": "second"], ["media_id": "first"]]],
            "media_metadata": files,
        ]), for: post)
        XCTAssertEqual(found.map(\.url.absoluteString), ["https://i.redd.it/animation.gif",
                                                         "https://preview.redd.it/original.png?width=2048&s=a%2Bb"])
        XCTAssertTrue(try XCTUnwrap(found.first).isOriginalGIF)
    }

    func testNativeLookupChecksThePostThenItsJSONAndStopsWhenRedditDeniesAccess() async throws {
        let original = try listing(["url_overridden_by_dest": "https://i.redd.it/original.png"])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RedditLookupFixtureProtocol.self]
        let finalPage = post
        let metadata = try XCTUnwrap(RedditPostDiscovery.metadataURL(for: post))
        for status in [200, 403] {
            RedditLookupFixtureProtocol.configure { request in
                XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                XCTAssertEqual(request.httpMethod, "GET")
                if request.url == metadata {
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
                    return (metadata, 200, "application/json", original)
                }
                XCTAssertNil(request.url?.query)
                return (finalPage, status, "text/html", Data("<html><title>Reddit</title></html>".utf8))
            }
            do {
                let result = try await MediaDiscovery.inspectReddit(share, configuration: configuration)
                XCTAssertEqual(status, 200)
                XCTAssertEqual(result.pageURL, post)
                XCTAssertEqual(result.candidates.first?.url.absoluteString, "https://i.redd.it/original.png")
            } catch {
                XCTAssertEqual(status, 403)
                XCTAssertEqual(error as? RedditDiscoveryError, .unavailable)
            }
            XCTAssertEqual(RedditLookupFixtureProtocol.requests,
                           status == 200 ? [try RedditPostDiscovery.lookupURL(for: share), metadata] :
                                           [try RedditPostDiscovery.lookupURL(for: share)])
        }
        let largePage = "<shreddit-post id=\"t3_abc123\" post-type=\"image\" content-href=\"https://i.redd.it/early.png\"></shreddit-post>"
            + String(repeating: "x", count: DownloadPolicy.maximumHTMLBytes)
        RedditLookupFixtureProtocol.configure { request in
            XCTAssertNotEqual(request.url, metadata)
            return (finalPage, 200, "text/html", Data(largePage.utf8))
        }
        let fromHTML = try await MediaDiscovery.inspectReddit(share, configuration: configuration)
        XCTAssertEqual(fromHTML.candidates.first?.url.absoluteString, "https://i.redd.it/early.png")
        XCTAssertEqual(RedditLookupFixtureProtocol.requests.count, 1)
        XCTAssertThrowsError(try RedditPostDiscovery.candidates(html: Data(
            "<html><script>const next = '?js_challenge=1'</script></html>".utf8), for: post)) { error in
            XCTAssertEqual(error as? RedditDiscoveryError, .unavailable)
        }
    }

    func testDASHChoosesTheBestCompleteH264FileAndAACOnTheSameVideo() throws {
        let audio = """
        <AdaptationSet mimeType="audio/mp4">
          <Representation id="audio" codecs="mp4a.40.2" bandwidth="128000"><BaseURL>DASH_AUDIO_128.mp4?sig=a%2Bb&amp;x=1</BaseURL></Representation>
        </AdaptationSet>
        """
        let result = try RedditDASHVideo.select(in: Data(manifest(audio).utf8), at: url(cdn + "DASHPlaylist.mpd"))
        XCTAssertEqual(result.videoURL.absoluteString, cdn + "DASH_1080.mp4")
        XCTAssertEqual(result.audioURL?.absoluteString, cdn + "DASH_AUDIO_128.mp4?sig=a%2Bb&x=1")
        XCTAssertEqual(result.duration, 2.026667, accuracy: 0.000001)
    }

    func testDASHRejectsAProtectedOrIncompleteVideoAndNeverDropsAdvertisedAudio() throws {
        let manifestURL = url(cdn + "DASHPlaylist.mpd")
        XCTAssertNil(try RedditDASHVideo.select(in: Data(manifest("").utf8), at: manifestURL).audioURL)
        for track in ["https://example.test/audio.mp4", "../otherclip/audio.mp4", "audio.mp4?range=0-25"] {
            let audio = "<AdaptationSet contentType=\"audio\"><Representation><BaseURL>\(track)</BaseURL></Representation></AdaptationSet>"
            XCTAssertThrowsError(try RedditDASHVideo.select(in: Data(manifest(audio).utf8), at: manifestURL))
        }
        for document in [manifest("<ContentProtection/>"), manifest("<SegmentTemplate/>"),
                         manifest("<SegmentBase presentationTimeOffset=\"1000\"/>"),
                         manifest("").replacingOccurrences(of: "static", with: "dynamic"),
                         "<!DOCTYPE MPD [<!ENTITY sample SYSTEM 'https://example.test/remote'>]>" + manifest("")] {
            XCTAssertThrowsError(try RedditDASHVideo.select(in: Data(document.utf8), at: manifestURL))
        }
    }

    private func listing(_ payload: [String: Any]) throws -> Data {
        let post = ["id": "abc123", "title": "Fixture"].merging(payload) { _, new in new }
        return try JSONSerialization.data(withJSONObject: [
            ["data": ["children": [["kind": "t3", "data": post]]]],
            ["data": ["children": [["kind": "t1", "data": ["id": "notit", "url": "https://i.redd.it/comment.gif"]]]]],
        ])
    }

    private func manifest(_ additional: String) -> String {
        """
        <MPD xmlns="urn:mpeg:dash:schema:mpd:2011" type="static" mediaPresentationDuration="PT2.026667S">
          <Period><AdaptationSet mimeType="video/mp4">
            <Representation id="low" codecs="avc1.42001e" width="640" height="360" bandwidth="400000"><BaseURL>DASH_360.mp4</BaseURL></Representation>
            <Representation id="high" codecs="avc1.64002a" width="1920" height="1080" bandwidth="2200000">
              <BaseURL>DASH_1080.mp4</BaseURL><SegmentBase indexRange="100-240"><Initialization range="0-99"/></SegmentBase>
            </Representation>
            <Representation id="vp9" codecs="vp09.00.51.08" width="3840" height="2160"><BaseURL>DASH_2160.mp4</BaseURL></Representation>
          </AdaptationSet>\(additional)</Period>
        </MPD>
        """
    }

    private func url(_ value: String) -> URL { URL(string: value)! }
}

private final class RedditLookupFixtureProtocol: URLProtocol {
    typealias Response = (URL, Int, String, Data)
    private static let lock = NSLock()
    private static var recorded: [URL] = []
    private static var handler: ((URLRequest) -> Response)?

    static var requests: [URL] {
        lock.lock(); defer { lock.unlock() }
        return recorded
    }

    static func configure(_ respond: @escaping (URLRequest) -> Response) {
        lock.lock(); defer { lock.unlock() }
        recorded.removeAll()
        handler = respond
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return }
        Self.lock.lock()
        Self.recorded.append(url)
        let respond = Self.handler
        Self.lock.unlock()
        guard let (finalURL, status, type, body) = respond?(request),
              let response = HTTPURLResponse(url: finalURL, statusCode: status, httpVersion: nil,
                                             headerFields: ["Content-Type": type]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
