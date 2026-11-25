import XCTest
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import DylanDownloaderCore

/// Synthetic metadata only. These fixtures do not visit a page or probe media.
final class MediaQualityTests: XCTestCase {
    private let page = URL(string: "https://example.test/watch")!

    func testSourceDimensionsFrameRateAndBitrateAreLabeledAsReported() throws {
        let quality = try XCTUnwrap(MediaQuality.from(attributes: [
            "width": "1920", "height": "1080", "fps": "59.94 fps", "bitrate": "5.2 Mbps"
        ]))
        XCTAssertEqual(quality.width, 1920)
        XCTAssertEqual(quality.height, 1080)
        XCTAssertEqual(quality.frameRate, 59.94)
        XCTAssertEqual(quality.bitrate, 5_200_000)
        XCTAssertEqual(quality.origin, .reported)
        XCTAssertTrue(quality.displayLabel.contains("1920 × 1080"))
        XCTAssertTrue(quality.displayLabel.contains("59.94 fps"))
        XCTAssertTrue(quality.displayLabel.contains("source-reported"))
    }

    func testURLHintsRequireDelimitedDimensionsOrAnExplicitResolutionToken() throws {
        let dimension = try XCTUnwrap(MediaQuality.from(url: url("https://cdn.example.test/1280x720/movie.mp4?token=unchanged%2Bvalue")))
        XCTAssertEqual(dimension.width, 1280)
        XCTAssertEqual(dimension.height, 720)
        XCTAssertEqual(dimension.origin, .urlHint)
        XCTAssertTrue(dimension.displayLabel.contains("URL hint"))
        XCTAssertEqual(MediaQuality.from(url: url("https://cdn.example.test/movie_1080p.mp4"))?.height, 1080)
        XCTAssertNil(MediaQuality.from(url: url("https://cdn.example.test/post1080/video123456.mp4?id=2160&token=1280x720")))
        XCTAssertNil(MediaQuality.from(url: url("https://cdn.example.test/abc1280x720suffix.mp4")))
        XCTAssertNil(MediaQuality.from(attributes: ["label": "HD Original High Quality"]))
    }

    func testMalformedOrImplausibleMetadataIsNotAQualityClaim() {
        XCTAssertNil(MediaQuality.from(attributes: ["width": "99999999999", "height": "1080", "fps": "NaN", "bitrate": "Infinity"]))
        XCTAssertNil(MediaQuality.from(attributes: ["width": "-1920", "height": "1080", "fps": "1001", "bitrate": "-1"]))
        XCTAssertNil(MediaQuality.from(payload: ["width": true, "height": true, "frameRate": true, "bitrate": true]))
        XCTAssertNil(MediaQuality.from(attributes: ["label": String(repeating: "1080p ", count: 100)]))
    }

    func testHTMLLayoutSizeIsIgnoredAndSourceQualityLabelsAreRetained() {
        let html = """
        <title>Same title</title>
        <video width="320" height="180" src="https://cdn.example.test/layout.mp4"></video>
        <video><source src="https://cdn.example.test/high.mp4" type="video/mp4" label="1080p" data-fps="60"></video>
        <video><source src="https://cdn.example.test/medium.mp4" type="video/mp4" data-res="720"></video>
        """
        let found = MediaDiscovery.candidates(in: html, pageURL: page)
        XCTAssertEqual(found.map(\.url.lastPathComponent), ["high.mp4", "medium.mp4", "layout.mp4"])
        XCTAssertEqual(found[0].quality?.height, 1080)
        XCTAssertEqual(found[0].quality?.frameRate, 60)
        XCTAssertEqual(found[1].quality?.height, 720)
        XCTAssertNil(found[2].quality)
    }

    func testDuplicateExactURLsKeepRicherMetadataWithoutChangingSignedURL() throws {
        let source = "https://cdn.example.test/original.mp4?signature=a%2Bb&quality=source"
        let escaped = source.replacingOccurrences(of: "&", with: "&amp;")
        let html = """
        <title>Same title</title><video src="\(escaped)"></video>
        <video><source src="\(escaped)" type="video/mp4" data-resolution="1920x1080" data-fps="30"></video>
        """
        let found = MediaDiscovery.candidates(in: html, pageURL: page)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.url.absoluteString, source)
        XCTAssertEqual(found.first?.quality?.width, 1920)
        XCTAssertEqual(found.first?.quality?.height, 1080)
        XCTAssertEqual(found.first?.quality?.frameRate, 30)
    }

    func testBrowserPayloadDuplicatesKeepQualityAndDistinctMoviesStayDistinct() throws {
        let source = "https://cdn.example.test/one.mp4?token=fixture%2Bsigned"
        let payload: [String: Any] = [
            "version": 1, "pageURL": page.absoluteString, "title": "Same title", "mode": "generic", "capped": false,
            "items": [
                ["url": source, "kind": "video", "title": "Same title"],
                ["url": source, "kind": "video", "title": "Same title", "quality": ["width": 1920, "height": 1080, "frameRate": 60]],
                ["url": "https://cdn.example.test/two.mp4", "kind": "video", "title": "Same title", "quality": ["height": 720, "width": 1280]]
            ]
        ]
        let found = try PageMediaDiscovery.parse(payload).candidates
        XCTAssertEqual(found.count, 2)
        XCTAssertEqual(found[0].url.absoluteString, source)
        XCTAssertEqual(found[0].quality?.width, 1920)
        XCTAssertEqual(found[0].quality?.frameRate, 60)
        XCTAssertEqual(found[1].url.lastPathComponent, "two.mp4")
    }

    func testStableQualityOrderingRetainsUnknownsAndDoesNotEnableAutomaticSelection() {
        func candidate(_ name: String, _ attrs: [String: String] = [:]) -> MediaCandidate {
            MediaCandidate(url: url("https://cdn.example.test/\(name).mp4"), title: "Same title", kind: .video,
                           sourcePageURL: page, quality: MediaQuality.from(attributes: attrs))
        }
        let inputs = [candidate("unknown-a"), candidate("720", ["data-quality": "720p"]),
                      candidate("1080-30", ["width": "1920", "height": "1080", "fps": "30"]),
                      candidate("1080-60", ["width": "1920", "height": "1080", "fps": "60"]), candidate("unknown-b")]
        let found = MediaQuality.orderedCandidates(inputs)
        XCTAssertEqual(found.map(\.url.lastPathComponent), ["1080-60.mp4", "1080-30.mp4", "720.mp4", "unknown-a.mp4", "unknown-b.mp4"])
        XCTAssertEqual(Set(found.map(\.url)), Set(inputs.map(\.url)))
        XCTAssertNil(MediaDiscovery.automaticDownloadCandidate(in: found, requestedURL: page))
        XCTAssertNil(MediaDiscovery.automaticDownloadCandidate(in: [found[0]], requestedURL: page))
    }

    func testStructuredVideoMetadataProvidesDimensionsWithoutRenamingTheSource() {
        let html = """
        <title>Video</title><script type="application/ld+json">
        {"@type":"VideoObject","name":"Video","contentUrl":"https://cdn.example.test/source.mp4","width":1280,"height":720,"frameRate":29.97}
        </script>
        """
        let found = MediaDiscovery.candidates(in: html, pageURL: page)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.quality?.width, 1280)
        XCTAssertEqual(found.first?.quality?.height, 720)
        XCTAssertEqual(found.first?.quality?.frameRate, 29.97)
        XCTAssertEqual(found.first?.url.absoluteString, "https://cdn.example.test/source.mp4")
    }

    func testPageGIFsAndVideoPostersAreBoundToTheirSources() {
        let html = """
        <video poster="/first.webp">
          <source src="/clip/1080p.mp4" label="1080p">
          <source src="/clip/360p.mp4" label="360p">
        </video>
        <video src="/other.mp4" poster="/other.jpg"></video>
        <img src="/ajax-loader.gif" data-gif="/art/animated.gif">
        <img src="/unnamed.gif" width="1" height="1">
        <div style="background-image:url('/art/banner.gif')"></div>
        <img src="/art/loading-screen.gif">
        """
        let candidates = MediaDiscovery.candidates(in: html, pageURL: page, videosOnly: true)
        XCTAssertEqual(candidates.filter { $0.kind == .video }.map(\.previewImageURL?.lastPathComponent), ["first.webp", "first.webp", "other.jpg"])
        XCTAssertEqual(candidates.filter(\.isOriginalGIF).map(\.url.lastPathComponent), ["animated.gif", "banner.gif", "loading-screen.gif"])
    }

    func testPlayerLiteralsAndVerifiedHigherRendition() async throws {
        let page = url("https://www.xvideos.com/video.fixture123/sample")
        let master = url("https://hls-fixture.xvideos-cdn.com/fixture/index.m3u8?sig=master%2Bexact")
        let html = """
        <script>
        html5player.setVideoUrlHigh('https://hls-fixture.xvideos-cdn.com/fixture/movie-360p.mp4');
        html5player.setVideoUrlLow('https://hls-fixture.xvideos-cdn.com/fixture/movie-240p.mp4');
        html5player.setVideoHLS('\(master.absoluteString)');
        html5player.setThumbUrl('https://hls-fixture.xvideos-cdn.com/fixture/poster.jpg');
        </script>
        <img src="/spinner.gif" data-lazy-src="/gallery/scene.gif">
        """
        let found = MediaDiscovery.candidates(in: html, pageURL: page, videosOnly: true)
        XCTAssertEqual(found.filter { $0.kind == .video }.compactMap(\.quality?.height), [360, 240])
        XCTAssertEqual(found.first { $0.kind == .stream }?.url, master)
        XCTAssertEqual(found.first?.previewURL?.lastPathComponent, "poster.jpg")
        XCTAssertEqual(found.filter(\.isOriginalGIF).map(\.url.lastPathComponent), ["scene.gif"])
        XCTAssertTrue(MediaDiscovery.candidates(in: html, pageURL: page, requestedURL: url("https://www.xvideos.com/video.other/sample")).isEmpty)
        XCTAssertFalse(MediaDiscovery.candidates(in: html, pageURL: self.page).contains(where: { $0.url == master }))

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RenditionFixtureProtocol.self]
        let result = try await MediaDiscovery.resolveBrowserPageQuality(
            PageMediaResult(pageURL: page, candidates: found, mode: .generic, explanation: "Fixture", capped: false),
            configuration: config)
        let stream = try XCTUnwrap(result.candidates.first(where: \.canAssembleVideo))
        XCTAssertEqual(stream.quality?.height, 720)
        XCTAssertEqual(stream.hlsVariantURL?.absoluteString, "https://hls-fixture.xvideos-cdn.com/fixture/hd.m3u8?sig=keep%2Bthis")
        XCTAssertEqual(stream.previewURL?.lastPathComponent, "poster.jpg")
        XCTAssertEqual(result.candidates.first?.quality?.height, 1080)
        XCTAssertFalse(try XCTUnwrap(result.candidates.first).isDownloadable, "The higher transport-stream rendition cannot be saved by the MP4 assembler.")
        let linkResult = try SharedLinkDiscovery.result(from: result.candidates, requestedURL: page)
        XCTAssertEqual(linkResult.candidates.first(where: \.canAssembleVideo), stream)
    }

    func testSnapchatVideoRecognitionIsRestrictedToExactHostsAndVideoPaths() {
        for text in ["https://snapchat.com/t/Fixture123", "https://www.snapchat.com/spotlight/fixture-id?share=1", "https://story.snapchat.com/spotlight/fixture-id"] {
            XCTAssertTrue(MediaDiscovery.isSnapchatVideoURL(url(text)))
        }
        for text in ["http://snapchat.com/t/Fixture123", "https://snapchat.com/add/fixture", "https://snapchat.com/settings", "https://snapchat.com.evil.test/t/Fixture123", "https://user:password@snapchat.com/t/Fixture123", "https://snapchat.com/t/%46ixture123", "https://snapchat.com/t/fixture/more"] {
            XCTAssertFalse(MediaDiscovery.isSnapchatVideoURL(url(text)))
        }
    }

    func testSnapchatVideoPageIgnoresAnImageFloodAndKeepsAnOpaqueVideoSource() {
        let pictures = (0..<400).map { "<img src='https://cdn.example.test/avatar\($0).jpg'>" }.joined()
        let html = """
        <title>Clip</title><meta property="og:image" content="https://cdn.example.test/cover.jpg">
        \(pictures)
        <video poster="https://cdn.example.test/poster.jpg" src="https://cdn.example.test/original.IRZXSOY" type="video/mp4"></video>
        <video src="https://cdn.example.test/cover.png" type="video/mp4"></video>
        <audio src="https://cdn.example.test/waveform.mp3"></audio>
        <script type="application/ld+json">{"@type":"ImageObject","contentUrl":"https://cdn.example.test/not-video.mp4","encodingFormat":"video/mp4"}</script>
        """
        let found = MediaDiscovery.candidates(in: html, pageURL: url("https://www.snapchat.com/spotlight/FixtureVideo"))
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.url.absoluteString, "https://cdn.example.test/original.IRZXSOY")
        XCTAssertEqual(found.first?.kind, .video)
    }

    func testRequestedSnapchatShortLinkKeepsVideoFilteringAfterRedirect() {
        let html = "<img src='https://cdn.example.test/avatar.jpg'><video src='https://cdn.example.test/movie.mp4'></video>"
        let found = MediaDiscovery.candidates(in: html, pageURL: page, requestedURL: url("https://snapchat.com/t/FixtureShort"))
        XCTAssertEqual(found.map(\.kind), [.video])
        XCTAssertEqual(found.first?.url.lastPathComponent, "movie.mp4")
    }

    func testSnapchatProfilesAndOrdinaryPagesRetainTheirImageDiscovery() {
        let html = "<img src='https://cdn.example.test/avatar.jpg'><video src='https://cdn.example.test/movie.mp4'></video>"
        for target in [url("https://www.snapchat.com/add/fixture"), page] {
            let found = MediaDiscovery.candidates(in: html, pageURL: target)
            XCTAssertEqual(Set(found.map(\.kind)), Set([.image, .video]))
        }
    }

    func testExactURLCanGainRicherMetadataAfterDistinctCandidateLimitIsReached() {
        let videos = (0..<DownloadPolicy.maximumCandidates).map { "<video src='https://cdn.example.test/clip\($0).mp4'></video>" }.joined()
        let html = videos + "<video><source src='https://cdn.example.test/clip0.mp4' label='1080p' type='video/mp4'></video>"
        let found = MediaDiscovery.candidates(in: html, pageURL: page)
        XCTAssertEqual(found.count, DownloadPolicy.maximumCandidates)
        XCTAssertEqual(found.first(where: { $0.url.lastPathComponent == "clip0.mp4" })?.quality?.height, 1080)
    }

    private func url(_ text: String) -> URL { URL(string: text)! }
}

private final class RenditionFixtureProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        XCTAssertEqual(url.host, "hls-fixture.xvideos-cdn.com")
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        let body: String
        switch url.lastPathComponent {
        case "index.m3u8":
            body = """
            #EXTM3U
            #EXT-X-STREAM-INF:BANDWIDTH=2000000,RESOLUTION=1280x720
            hd.m3u8?sig=keep%2Bthis
            #EXT-X-STREAM-INF:BANDWIDTH=4000000,RESOLUTION=1920x1080
            transport.m3u8
            """
        case "hd.m3u8":
            XCTAssertEqual(url.query, "sig=keep%2Bthis")
            body = """
            #EXTM3U
            #EXT-X-TARGETDURATION:2
            #EXT-X-MAP:URI="init.mp4"
            #EXTINF:2.0,
            first.m4s
            #EXT-X-ENDLIST
            """
        case "transport.m3u8":
            body = """
            #EXTM3U
            #EXT-X-TARGETDURATION:2
            #EXTINF:2.0,
            first.ts
            #EXT-X-ENDLIST
            """
        default:
            XCTFail("Discovery must request only the advertised playlists.")
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/vnd.apple.mpegurl"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
