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

    func testOnlyTheExactPageSuppliesTheTrackIDAndArtwork() throws {
        let url = URL(string: "https://soundcloud.com/artist-name/song-name")!
        let artwork = "https://i1.sndcdn.com/artworks-fixture-large.jpg"
        let html = """
        <script>window.__sc_hydration = [
            {"hydratable":"features","data":[true,false]},
            {"hydratable":"sound","data":{"permalink_url":"https://soundcloud.com/artist-name/recommendation","id":101}},
            {"hydratable":"sound","data":{"permalink_url":"\(url)","id":102,"title":"Exact shared song","artwork_url":"\(artwork)"}}
        ];</script>
        """
        let track = try XCTUnwrap(SoundCloudTrack.page(in: Data(html.utf8), at: url))
        XCTAssertEqual(track.trackID, "102")
        XCTAssertEqual(track.title, "Exact shared song")
        XCTAssertEqual(track.cover?.absoluteString, artwork)
        let unrelated = URL(string: "https://soundcloud.com/artist-name/other-song")!
        let noMatch = try XCTUnwrap(SoundCloudTrack.page(in: Data(html.utf8), at: unrelated))
        XCTAssertNil(noMatch.title)
        XCTAssertNil(noMatch.trackID)
    }

    func testSoundCloudLookupUsesBoundedHTMLAndPreservesTheExactTrack() async throws {
        let url = URL(string: "https://m.soundcloud.com/artist-name/song-name?si=shared")!
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SoundCloudFixtureProtocol.self]
        let track = try await MediaDiscovery.inspectSoundCloud(url, configuration: configuration)
        XCTAssertEqual(track.url.absoluteString, "https://soundcloud.com/artist-name/song-name")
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
        XCTAssertEqual(page.playbackDuration, 262)
        let alternate = html.replacingOccurrences(of: "\"ALLOW\",\"duration\":262000,\"full_duration\":262000",
            with: "\"MONETIZE\",\"duration\":262000")
        XCTAssertEqual(SoundCloudTrack.page(in: Data(alternate.utf8), at: url)?.playbackDuration, 262)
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

    func testExactOpenGraphArtworkIsAvailableIndependentlyOfAudio() {
        let cover = "https://i1.sndcdn.com/artworks-fixture-t500x500.jpg?sig=keep%2Bvalue"
        XCTAssertEqual(SoundCloudTrack.artworkURL(cover)?.absoluteString, cover)
        XCTAssertNil(SoundCloudTrack.artworkURL("https://sndcdn.com.example.test/cover.jpg"))
        XCTAssertNil(SoundCloudTrack.artworkURL("https://i1.sndcdn.com/track.mp3"))
        let page = URL(string: "https://soundcloud.com/artist/track")!
        let html = """
        <head><meta content="\(page)" property="og:url">
        <meta property="og:image" content="\(cover)">
        <meta property="og:title" content="Cover fixture"></head>
        """
        let found = SoundCloudTrack.page(in: Data(html.utf8), at: page)
        XCTAssertEqual(found?.cover?.absoluteString, cover)
        XCTAssertEqual(found?.title, "Cover fixture")
        XCTAssertNil(found?.playbackDuration)
        XCTAssertNil(SoundCloudTrack.page(in: Data(html.utf8), at: URL(string: "https://soundcloud.com/artist/other")!)?.cover)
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
