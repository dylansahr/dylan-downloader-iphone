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
        for source in ["http://soundcloud.com/a/b", "https://soundcloud.com:8443/a/b", "https://user@soundcloud.com/a/b",
                       "https://soundcloud.com/a/sets/example", "https://soundcloud.com/a/likes", "https://soundcloud.com/a",
                       "https://soundcloud.com/a/b%2Fc", "https://soundcloud.com.example.test/a/b"] {
            XCTAssertFalse(SoundCloudTrack.accepts(URL(string: source)!), source)
        }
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
