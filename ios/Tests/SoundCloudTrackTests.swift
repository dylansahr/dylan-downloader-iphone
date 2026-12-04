import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import DylanDownloaderCore

final class SoundCloudTrackTests: XCTestCase {
    func testSingleTracksAndShortLinksAreRecognizedWithoutRewritingAccessParameters() {
        let full = URL(string: "https://m.soundcloud.com/artist-name/song-name?si=share&utm_source=clipboard")!
        XCTAssertTrue(SoundCloudTrack.accepts(full))
        XCTAssertEqual(SoundCloudTrack.canonicalPage(full)?.absoluteString, "https://soundcloud.com/artist-name/song-name")
        let token = URL(string: "https://soundcloud.com/artist-name/song-name?secret_token=one%2Btwo")!
        XCTAssertEqual(SoundCloudTrack.canonicalPage(token), token)
        XCTAssertTrue(SoundCloudTrack.accepts(URL(string: "https://on.soundcloud.com/example")!))
        let short = URL(string: "https://on.soundcloud.com/example")!
        let redirected = URL(string: "https://soundcloud.com/artist-name/song-name?ref=clipboard&p=i&c=0&si=share&utm_source=clipboard")!
        XCTAssertTrue(SoundCloudTrack.allowsLookup(from: short, to: redirected))
        XCTAssertEqual(SoundCloudTrack.canonicalPage(redirected)?.absoluteString, "https://soundcloud.com/artist-name/song-name")
        XCTAssertFalse(SoundCloudTrack.allowsLookup(from: redirected, to: URL(string: "https://soundcloud.com/artist-name/another-song")!))
        XCTAssertFalse(SoundCloudTrack.allowsLookup(from: short, to: URL(string: "https://other.example/artist-name/song-name")!))
        for source in ["http://soundcloud.com/a/b", "https://soundcloud.com:8443/a/b", "https://user@soundcloud.com/a/b",
                       "https://soundcloud.com/a/sets/example", "https://soundcloud.com/a/likes", "https://soundcloud.com/a",
                       "https://soundcloud.com/a/b%2Fc", "https://soundcloud.com.example.test/a/b"] {
            XCTAssertFalse(SoundCloudTrack.accepts(URL(string: source)!), source)
        }
    }

    func testExactPageReportsDownloadPermissionsBeforeOpeningSoundCloud() throws {
        let url = URL(string: "https://soundcloud.com/artist-name/song-name")!
        let artwork = "https://i1.sndcdn.com/artworks-fixture-large.jpg"
        let cases: [(String, SoundCloudTrack.Availability)] = [
            ("false, \"has_downloads_left\": false", .disabled),
            ("true, \"has_downloads_left\": true", .available),
            ("true, \"has_downloads_left\": false", .limitReached),
            ("null", .unknown)
        ]
        for (permissions, expected) in cases {
            let html = """
            <script>window.__sc_hydration = [
                {"hydratable":"features","data":[true,false]},
                {"hydratable":"sound","data":{"permalink_url":"https://soundcloud.com/artist-name/recommendation","downloadable":true}},
                {"hydratable":"sound","data":{"permalink_url":"\(url)","title":"Exact shared song",
                "artwork_url":"\(artwork)","downloadable":\(permissions)}}
            ];</script>
            """
            let track = try XCTUnwrap(SoundCloudTrack.page(in: Data(html.utf8), at: url))
            XCTAssertEqual(track.availability, expected)
            XCTAssertEqual(track.title, "Exact shared song")
            XCTAssertEqual(track.cover?.absoluteString, artwork)
            let unrelated = URL(string: "https://soundcloud.com/artist-name/other-song")!
            let noMatch = try XCTUnwrap(SoundCloudTrack.page(in: Data(html.utf8), at: unrelated))
            XCTAssertNil(noMatch.title)
            XCTAssertEqual(noMatch.availability, .unknown)
        }
    }

    func testSoundCloudLookupUsesBoundedHTMLAndPreservesTheExactTrack() async throws {
        let url = URL(string: "https://m.soundcloud.com/artist-name/song-name?si=shared")!
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SoundCloudFixtureProtocol.self]
        let track = try await MediaDiscovery.inspectSoundCloud(url, configuration: configuration)
        XCTAssertEqual(track.url.absoluteString, "https://soundcloud.com/artist-name/song-name")
        XCTAssertEqual(track.availability, .available)
        XCTAssertEqual(track.title, "Fixture song")
    }

    func testFullPublicPlaybackIsIndependentOfTheOriginalFileOption() throws {
        let url = URL(string: "https://soundcloud.com/artist-name/song-name")!
        let html = """
        <script>window.__sc_hydration = [
            {"hydratable":"sound","data":{"permalink_url":"\(url)","downloadable":false,"sharing":"public",
            "streamable":true,"policy":"ALLOW","duration":262000,"full_duration":262000}}
        ];</script>
        """
        let page = try XCTUnwrap(SoundCloudTrack.page(in: Data(html.utf8), at: url))
        XCTAssertEqual(page.availability, .disabled)
        XCTAssertEqual(page.playbackDuration, 262)
        for (from, to) in [("\"public\"", "\"private\""), ("262000,\"full", "30000,\"full"),
                           ("\"ALLOW\"", "\"BLOCK\""), ("\"streamable\":true", "\"streamable\":false")] {
            let restricted = html.replacingOccurrences(of: from, with: to)
            XCTAssertNil(SoundCloudTrack.page(in: Data(restricted.utf8), at: url)?.playbackDuration)
        }
        let playlist = URL(string: "https://playback.media-streaming.soundcloud.cloud/track/aac_160k/playlist.m3u8?Policy=a%2Bb")!
        XCTAssertEqual(SoundCloudTrack.playbackExtension(playlist), "m3u8")
        XCTAssertNil(SoundCloudTrack.playbackExtension(URL(string: "https://cf-preview-media.sndcdn.com/preview.mp3")!))
        XCTAssertNil(SoundCloudTrack.playbackExtension(URL(string: "https://cf-hls-media.sndcdn.com.example/playlist.m3u8")!))
    }

    func testArtworkAndOnlyExplicitAudioDownloadsAreAccepted() {
        let cover = "https://i1.sndcdn.com/artworks-fixture-t500x500.jpg?sig=keep%2Bvalue"
        XCTAssertEqual(SoundCloudTrack.artworkURL(cover)?.absoluteString, cover)
        XCTAssertNil(SoundCloudTrack.artworkURL("https://sndcdn.com.example.test/cover.jpg"))
        XCTAssertNil(SoundCloudTrack.artworkURL("https://i1.sndcdn.com/track.mp3"))
        XCTAssertTrue(SoundCloudTrack.trustedDownloadHost(URL(string: "https://download.sndcdn.com/track.wav")!))
        XCTAssertFalse(SoundCloudTrack.trustedDownloadHost(URL(string: "https://sndcdn.com.example.test/track.wav")!))
        XCTAssertFalse(SoundCloudTrack.trustedDownloadHost(URL(string: "https://user@soundcloud.com/track.wav")!))
        let file = URL(string: "https://download.sndcdn.com/track.wav")!
        func response(_ headers: [String: String], _ status: Int = 200) -> HTTPURLResponse {
            HTTPURLResponse(url: file, statusCode: status, httpVersion: nil, headerFields: headers)!
        }
        let audio = ["Content-Type": "audio/wav"]
        XCTAssertFalse(SoundCloudTrack.isOriginalDownload(response(audio), downloadLink: false))
        XCTAssertTrue(SoundCloudTrack.isOriginalDownload(response(audio), downloadLink: true))
        let attachment = audio.merging(["Content-Disposition": "attachment; filename=track.wav"]) { inside, _ in inside }
        XCTAssertTrue(SoundCloudTrack.isOriginalDownload(response(attachment), downloadLink: false))
        XCTAssertFalse(SoundCloudTrack.isOriginalDownload(response(attachment, 403), downloadLink: true))
        XCTAssertFalse(SoundCloudTrack.isOriginalDownload(response(["Content-Type": "text/html"]), downloadLink: true))
    }
}

private final class SoundCloudFixtureProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = URL(string: "https://soundcloud.com/artist-name/song-name")!
        XCTAssertEqual(request.url, url)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "text/html,application/xhtml+xml")
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        let html = """
        <script>window.__sc_hydration = [
            {"hydratable":"sound","data":{"permalink_url":"\(url)","title":"Fixture song","downloadable":true}}
        ];</script>
        """
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Type": "text/html"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(html.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
