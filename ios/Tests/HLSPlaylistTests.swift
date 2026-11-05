import XCTest
import Foundation
@testable import DylanDownloaderCore

/// Synthetic manifests exercise the actual parser. No test fetches an X post,
/// video, credential or network resource.
final class HLSPlaylistTests: XCTestCase {
    private let base = URL(string: "https://video.twimg.com/ext_tw_video/42/pu/pl/master.m3u8?parent=keep%2Bexact")!
    private let post = URL(string: "https://x.com/fixture/status/123456789?s=46")!

    func testCapabilityRequiresExactPostAndTrustedHLSManifest() {
        func candidate(_ raw: String, source: URL? = nil, kind: MediaKind = .stream) -> MediaCandidate {
            MediaCandidate(url: URL(string: raw)!, title: "Synthetic stream", kind: kind, sourcePageURL: source ?? post)
        }
        XCTAssertTrue(HLSDownloadPolicy.canDownload(candidate(base.absoluteString)))
        XCTAssertTrue(HLSDownloadPolicy.canDownload(candidate("https://video-s.twimg.com:443/path/clip.m3u8?sig=a%2Bb")))
        let rejected = [
            "blob:https://x.com/player", "https://video.twimg.com/clip.mpd", "https://video.twimg.com/clip.mp4",
            "http://video.twimg.com/clip.m3u8", "https://video.twimg.com.evil.test/clip.m3u8",
            "https://name:secret@video.twimg.com/clip.m3u8", "https://video.twimg.com:8443/clip.m3u8",
            "https://video.twimg.com/clip.m3u8#part", "https://pbs.twimg.com/clip.m3u8"
        ]
        for value in rejected { XCTAssertFalse(HLSDownloadPolicy.canDownload(candidate(value)), value) }
        XCTAssertFalse(HLSDownloadPolicy.canDownload(candidate(base.absoluteString, kind: .video)))
        for page in ["https://x.com/fixture", "https://x.com/login", "https://example.test/fixture/status/123456789"] {
            XCTAssertFalse(HLSDownloadPolicy.canDownload(candidate(base.absoluteString, source: URL(string: page)!)))
        }
        let unowned = MediaCandidate(url: base, title: "Unowned", kind: .stream)
        XCTAssertFalse(HLSDownloadPolicy.canDownload(unowned))
    }

    func testMasterSelectsHighestResolutionThenBitrateAndPreservesSignedQueries() throws {
        let playlist = try master("""
        #EXTM3U
        #EXT-X-VERSION:6
        #EXT-X-INDEPENDENT-SEGMENTS
        #EXT-X-STREAM-INF:BANDWIDTH=9000000,RESOLUTION=640x360,CODECS="avc1.4d401f,mp4a.40.2"
        low.m3u8?sig=lower%2Bexact
        #EXT-X-STREAM-INF:BANDWIDTH=2500000,AVERAGE-BANDWIDTH=2000000,RESOLUTION=1920x1080,CODECS="avc1.640028,mp4a.40.2"
        ../pl/high.m3u8?sig=a%2Bb%26c&tag=12
        #EXT-X-STREAM-INF:BANDWIDTH=2000000,RESOLUTION=1920x1080
        weaker.m3u8
        """)
        let chosen = try playlist.preferredVariant()
        XCTAssertEqual(chosen.url.absoluteString, "https://video.twimg.com/ext_tw_video/42/pu/pl/high.m3u8?sig=a%2Bb%26c&tag=12")
        XCTAssertEqual(chosen.resolution, HLSResolution(width: 1920, height: 1080))
        XCTAssertEqual(chosen.bandwidth, 2_500_000)
        XCTAssertEqual(chosen.averageBandwidth, 2_000_000)
        XCTAssertEqual(chosen.codecs, "avc1.640028,mp4a.40.2")
        XCTAssertNil(try playlist.audioRendition(for: chosen))
        XCTAssertFalse(playlist.variants[2].url.absoluteString.contains("parent="), "A parent signature is not fabricated on a child URL.")
    }

    func testMasterFallsBackToBitrateAndStableOrderAndIgnoresAudioOnlyVariant() throws {
        let playlist = try master("""
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=10000000,CODECS="mp4a.40.2"
        audio.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=1000000,CODECS="avc1.4d401f,mp4a.40.2"
        first.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=1000000,CODECS="avc1.4d401f,mp4a.40.2"
        second.m3u8
        """)
        XCTAssertEqual(try playlist.preferredVariant().url.lastPathComponent, "first.m3u8")
        let audio = try master("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=100000,CODECS=\"mp4a.40.2\"\naudio.m3u8\n")
        XCTAssertThrowsError(try audio.preferredVariant()) { XCTAssertEqual($0 as? HLSPlaylistError, .noVideoVariant) }
    }

    func testSeparateAudioUsesExplicitDefaultAndQuotedCommaInName() throws {
        let playlist = try master("""
        #EXTM3U
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio",NAME="Commentary, alternate",DEFAULT=NO,AUTOSELECT=NO,URI="commentary.m3u8"
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio",NAME="Original",DEFAULT=YES,AUTOSELECT=YES,URI="audio.m3u8?sig=audio%2Bexact"
        #EXT-X-STREAM-INF:BANDWIDTH=3000000,RESOLUTION=1280x720,CODECS="avc1.64001f,mp4a.40.2",AUDIO="audio"
        video.m3u8
        """)
        let selected = try XCTUnwrap(playlist.audioRendition(for: playlist.preferredVariant()))
        XCTAssertEqual(selected.name, "Original")
        XCTAssertTrue(selected.isDefault)
        XCTAssertEqual(selected.url?.absoluteString, "https://video.twimg.com/ext_tw_video/42/pu/pl/audio.m3u8?sig=audio%2Bexact")
        XCTAssertEqual(playlist.audioRenditions.first?.name, "Commentary, alternate")
    }

    func testAudioFallbackAndInBandAudioRemainExplicit() throws {
        let prefix = "#EXTM3U\n#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"a\",NAME=\"First\",URI=\"first.m3u8\"\n"
        let suffix = "#EXT-X-STREAM-INF:BANDWIDTH=2000000,AUDIO=\"a\"\nvideo.m3u8\n"
        let auto = try master(prefix + "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"a\",NAME=\"Automatic\",AUTOSELECT=YES,URI=\"auto.m3u8\"\n" + suffix)
        XCTAssertEqual(try auto.audioRendition(for: auto.preferredVariant())?.name, "Automatic")
        let fallback = try master(prefix + suffix)
        XCTAssertEqual(try fallback.audioRendition(for: fallback.preferredVariant())?.name, "First")
        let inBand = try master("#EXTM3U\n#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"a\",NAME=\"Embedded\",DEFAULT=YES\n" + suffix)
        let selected = try XCTUnwrap(inBand.audioRendition(for: inBand.preferredVariant()))
        XCTAssertNil(selected.url)
        XCTAssertEqual(selected.name, "Embedded")
    }

    func testMissingOrContradictoryAudioGroupIsNotSilentlyDropped() throws {
        let suffix = "#EXT-X-STREAM-INF:BANDWIDTH=2000000,AUDIO=\"a\"\nvideo.m3u8\n"
        XCTAssertThrowsError(try master("#EXTM3U\n" + suffix)) { XCTAssertEqual($0 as? HLSPlaylistError, .missingAudioGroup) }
        let invalidGroups = [
            "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"a\",NAME=\"One\",DEFAULT=YES,AUTOSELECT=NO,URI=\"a.m3u8\"\n",
            "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"a\",NAME=\"One\",DEFAULT=YES,URI=\"a.m3u8\"\n#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"a\",NAME=\"Two\",DEFAULT=YES,URI=\"b.m3u8\"\n",
            "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"a\",NAME=\"Same\",URI=\"a.m3u8\"\n#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"a\",NAME=\"Same\",URI=\"b.m3u8\"\n",
            "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"a\",NAME=\"One\",FORCED=YES,URI=\"a.m3u8\"\n"
        ]
        for group in invalidGroups { XCTAssertThrowsError(try master("#EXTM3U\n" + group + suffix)) }
    }

    func testFMP4VODPreservesInitializationAndAllSegmentsInOrder() throws {
        let result = try media("""
        #EXTM3U
        #EXT-X-VERSION:6
        #EXT-X-TARGETDURATION:3
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXT-X-MEDIA-SEQUENCE:0
        #EXT-X-KEY:METHOD=NONE
        #EXT-X-MAP:URI="../fmp4/init.mp4?sig=init%2Bsignature"
        #EXTINF:3.003,
        ../fmp4/segment-0.m4s?tag=12&token=a%2Bb%26c
        #EXTINF:2.125,Last segment
        https://video-s.twimg.com/ext_tw_video/42/segment-1.m4s?token=other%2Bsig
        #EXT-X-ENDLIST
        """)
        XCTAssertEqual(result.initialization?.url.absoluteString, "https://video.twimg.com/ext_tw_video/42/pu/fmp4/init.mp4?sig=init%2Bsignature")
        XCTAssertNil(result.initialization?.byteRange)
        XCTAssertEqual(result.segments.count, 2)
        XCTAssertEqual(result.segments[0].resource.url.absoluteString, "https://video.twimg.com/ext_tw_video/42/pu/fmp4/segment-0.m4s?tag=12&token=a%2Bb%26c")
        XCTAssertEqual(result.segments[1].resource.url.host, "video-s.twimg.com")
        XCTAssertEqual(result.duration, 5.128, accuracy: 0.000_001)
    }

    func testMediaWithoutInitializationIsDescribedWithoutClaimingNativeSupport() throws {
        let result = try media(vod("#EXTINF:3,\nsegment.ts\n"))
        XCTAssertNil(result.initialization)
        XCTAssertEqual(result.segments.first?.resource.url.pathExtension, "ts")
    }

    func testExplicitAndImplicitRangesRequireSameResourceAndPreserveOffsets() throws {
        let result = try media(vod("""
        #EXT-X-MAP:URI="init.mp4",BYTERANGE="80@0"
        #EXTINF:3,
        #EXT-X-BYTERANGE:100@80
        combined.m4s?sig=a%2Bb
        #EXTINF:3,
        #EXT-X-BYTERANGE:70
        combined.m4s?sig=a%2Bb
        """ + "\n"))
        XCTAssertEqual(result.initialization?.byteRange, HLSByteRange(offset: 0, length: 80))
        XCTAssertEqual(result.segments.map(\.resource.byteRange), [HLSByteRange(offset: 80, length: 100), HLSByteRange(offset: 180, length: 70)])
        let failures = [
            "#EXTINF:3,\n#EXT-X-BYTERANGE:100\ncombined.m4s\n",
            "#EXTINF:3,\ncombined.m4s\n#EXTINF:3,\n#EXT-X-BYTERANGE:70\ncombined.m4s\n",
            "#EXTINF:3,\n#EXT-X-BYTERANGE:100@0\na.m4s\n#EXTINF:3,\n#EXT-X-BYTERANGE:70\nb.m4s\n",
            "#EXTINF:3,\n#EXT-X-BYTERANGE:100@0\na.m4s?sig=one\n#EXTINF:3,\n#EXT-X-BYTERANGE:70\na.m4s?sig=two\n",
            "#EXTINF:3,\n#EXT-X-BYTERANGE:2@9223372036854775806\na.m4s\n",
            "#EXTINF:3,\n#EXT-X-BYTERANGE:0@0\na.m4s\n",
            "#EXTINF:3,\n#EXT-X-BYTERANGE:10@-1\na.m4s\n",
            "#EXT-X-MAP:URI=\"init.mp4\",BYTERANGE=\"80\"\n#EXTINF:3,\na.m4s\n"
        ]
        for body in failures { XCTAssertThrowsError(try media(vod(body)), body) }
    }

    func testRepeatedIdenticalInitializationIsAllowedButChangesAreRejected() throws {
        let first = "#EXT-X-MAP:URI=\"init.mp4\"\n#EXTINF:3,\na.m4s\n"
        let identical = try media(vod(first + "#EXT-X-MAP:URI=\"init.mp4\"\n#EXTINF:3,\nb.m4s\n"))
        XCTAssertEqual(identical.segments.count, 2)
        XCTAssertThrowsError(try media(vod(first + "#EXT-X-MAP:URI=\"other.mp4\"\n#EXTINF:3,\nb.m4s\n")))
        XCTAssertThrowsError(try media(vod("#EXTINF:3,\na.m4s\n#EXT-X-MAP:URI=\"init.mp4\"\n#EXTINF:3,\nb.m4s\n")))
    }

    func testEncryptedLiveAndIncompleteManifestsFail() {
        let keys = ["METHOD=AES-128,URI=\"key.bin\"", "METHOD=SAMPLE-AES,URI=\"key.bin\"", "METHOD=SAMPLE-AES-CTR,URI=\"key.bin\""]
        for key in keys {
            XCTAssertThrowsError(try media(vod("#EXT-X-KEY:" + key + "\n#EXTINF:3,\na.m4s\n"))) {
                XCTAssertEqual($0 as? HLSPlaylistError, .encrypted)
            }
        }
        XCTAssertThrowsError(try media(vod("#EXT-X-KEY:METHOD=NONE,URI=\"key.bin\"\n#EXTINF:3,\na.m4s\n")))
        XCTAssertThrowsError(try media("#EXTM3U\n#EXT-X-TARGETDURATION:3\n#EXTINF:3,\na.m4s\n")) {
            XCTAssertEqual($0 as? HLSPlaylistError, .livePlaylist)
        }
        for body in ["#EXTINF:3,\n", "#EXT-X-BYTERANGE:5@0\n", "a.m4s\n", "", "#EXTINF:3,\n#EXTINF:3,\na.m4s\n"] {
            XCTAssertThrowsError(try media(vod(body)), body)
        }
        XCTAssertThrowsError(try media(vod("#EXTINF:3,\na.m4s\n") + "#EXTINF:3,\nb.m4s\n"))
    }

    func testDiscontinuityGapsDeltaIFramesAndPartialSegmentsAreNotIgnored() {
        let tags = [
            "#EXT-X-DISCONTINUITY", "#EXT-X-DISCONTINUITY-SEQUENCE:0", "#EXT-X-GAP", "#EXT-X-SKIP:SKIPPED-SEGMENTS=1",
            "#EXT-X-I-FRAMES-ONLY", "#EXT-X-PART:DURATION=0.5,URI=\"part.m4s\"", "#EXT-X-PART-INF:PART-TARGET=0.5",
            "#EXT-X-PRELOAD-HINT:TYPE=PART,URI=\"future.m4s\"", "#EXT-X-DEFINE:NAME=\"value\",VALUE=\"other\""
        ]
        for tag in tags {
            XCTAssertThrowsError(try media(vod(tag + "\n#EXTINF:3,\na.m4s\n")), tag) {
                guard let failure = $0 as? HLSPlaylistError else { return XCTFail("Expected a playlist error.") }
                guard case .unsupported = failure else { return XCTFail("Expected an unsupported-feature error.") }
            }
        }
        XCTAssertThrowsError(try master("#EXTM3U\n#EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=123,URI=\"iframe.m3u8\"\n#EXT-X-STREAM-INF:BANDWIDTH=100000\nvideo.m3u8\n"))
    }

    func testChildURLsCannotEscapeTrustedCDNsAtAnyLevel() {
        let unsafe = [
            "http://video.twimg.com/segment.m4s", "https://evil.test/segment.m4s", "//evil.test/segment.m4s",
            "https://video.twimg.com.evil.test/a.m4s", "https://user:secret@video.twimg.com/a.m4s",
            "https://video.twimg.com:8443/a.m4s", "https://video.twimg.com/a.m4s#part", "file:///tmp/a.m4s",
            "blob:https://x.com/a", "part with spaces.m4s", "https:\\evil.test\\a.m4s",
            "a.m4s?sig=bad%GG", "a.m4s?sig=unfinished%", "{$unresolved}/a.m4s"
        ]
        for url in unsafe {
            XCTAssertThrowsError(try media(vod("#EXTINF:3,\n" + url + "\n")), url)
            XCTAssertThrowsError(try media(vod("#EXT-X-MAP:URI=\"" + url + "\"\n#EXTINF:3,\na.m4s\n")), url)
            XCTAssertThrowsError(try master("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1000\n" + url + "\n"), url)
            XCTAssertThrowsError(try master("#EXTM3U\n#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"a\",NAME=\"Audio\",URI=\"" + url + "\"\n#EXT-X-STREAM-INF:BANDWIDTH=1000,AUDIO=\"a\"\nvideo.m3u8\n"), url)
        }
        XCTAssertThrowsError(try HLSPlaylist.parse(Data(vod("#EXTINF:3,\na.m4s\n").utf8), url: URL(string: "https://evil.test/master.m3u8")!))
    }

    func testAttributeAndNumericSyntaxFailuresDoNotProducePartialResults() {
        let malformed = [
            "BANDWIDTH=1000,BANDWIDTH=2000", "BANDWIDTH=1000,", "BANDWIDTH=1000, CODECS=\"avc1\"",
            "BANDWIDTH=-1", "BANDWIDTH=NaN", "BANDWIDTH=9223372036854775808", "BANDWIDTH=1000,RESOLUTION=0x720",
            "BANDWIDTH=1000,RESOLUTION=1280x", "BANDWIDTH=1000,CODECS=\"avc1,\"", "BANDWIDTH=1000,CODECS=\"unterminated"
        ]
        for fields in malformed { XCTAssertThrowsError(try master("#EXTM3U\n#EXT-X-STREAM-INF:" + fields + "\nvideo.m3u8\n"), fields) }
        for duration in ["NaN", "inf", "-1", "0", "1e3", "3.", ".3", "3..1"] {
            XCTAssertThrowsError(try media(vod("#EXTINF:" + duration + ",\na.m4s\n")), duration)
        }
        XCTAssertThrowsError(try media(vod("#EXTINF:3\na.m4s\n")))
        XCTAssertThrowsError(try media(vod("#EXTINF:3.6,\na.m4s\n")))
        XCTAssertThrowsError(try master("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1000\n"))
        XCTAssertThrowsError(try master("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1000\n#EXT-X-STREAM-INF:BANDWIDTH=2000\na.m3u8\n"))
    }

    func testManifestEncodingHeaderAndSingletonTagsAreValidated() throws {
        let good = vod("#EXTINF:3,\na.m4s\n")
        XCTAssertEqual(try media(good.replacingOccurrences(of: "\n", with: "\r\n")).segments.count, 1)
        let malformed = [
            ("UTF-8 byte-order mark", "\u{FEFF}" + good),
            ("Leading empty line", "\n" + good),
            ("Repeated header", "#EXTM3U\n" + good),
            ("Bare carriage returns", good.replacingOccurrences(of: "\n", with: "\r")),
            ("NUL character", good + "\u{0}")
        ]
        for (reason, source) in malformed {
            XCTAssertThrowsError(try media(source), reason)
        }
        XCTAssertThrowsError(try HLSPlaylist.parse(Data([0xff, 0xfe, 0x00]), url: base))
        XCTAssertThrowsError(try media(vod("#EXT-X-TARGETDURATION:3\n#EXTINF:3,\na.m4s\n")))
        XCTAssertThrowsError(try media(vod("#EXT-X-VERSION:6\n#EXT-X-VERSION:6\n#EXTINF:3,\na.m4s\n")))
        XCTAssertThrowsError(try media("#EXTM3U\n#EXTINF:3,\na.m4s\n#EXT-X-ENDLIST\n"))
        XCTAssertThrowsError(try media(vod("#EXT-X-PLAYLIST-TYPE:EVENT\n#EXTINF:3,\na.m4s\n")))
    }

    func testManifestSegmentURLAndDurationLimitsHaveExplicitBoundaries() throws {
        let segments = (0..<HLSDownloadPolicy.maximumSegments).map { "#EXTINF:1,\ns\($0).m4s\n" }.joined()
        let atLimit = try media(vod(segments))
        XCTAssertEqual(atLimit.segments.count, HLSDownloadPolicy.maximumSegments)
        XCTAssertThrowsError(try media(vod(segments + "#EXTINF:1,\nextra.m4s\n"))) { XCTAssertEqual($0 as? HLSPlaylistError, .tooLarge) }
        XCTAssertThrowsError(try HLSPlaylist.parse(Data(repeating: 65, count: HLSDownloadPolicy.maximumManifestBytes + 1), url: base)) {
            XCTAssertEqual($0 as? HLSPlaylistError, .tooLarge)
        }
        XCTAssertThrowsError(try media(vod("#EXTINF:3,\n" + String(repeating: "x", count: HLSDownloadPolicy.maximumURLBytes + 1) + "\n")))
        let long = "#EXTM3U\n#EXT-X-TARGETDURATION:7200\n#EXTINF:7200,\na.m4s\n#EXTINF:7200,\nb.m4s\n"
        XCTAssertEqual(try media(long + "#EXT-X-ENDLIST\n").duration, HLSDownloadPolicy.maximumDuration)
        XCTAssertThrowsError(try media(long + "#EXTINF:0.1,\nc.m4s\n#EXT-X-ENDLIST\n")) {
            XCTAssertEqual($0 as? HLSPlaylistError, .tooLarge)
        }
    }

    private func vod(_ body: String) -> String {
        "#EXTM3U\n#EXT-X-TARGETDURATION:3\n" + body + "#EXT-X-ENDLIST\n"
    }

    private func master(_ source: String) throws -> HLSMasterPlaylist {
        guard case .master(let playlist) = try HLSPlaylist.parse(Data(source.utf8), url: base) else {
            throw HLSPlaylistError.invalidManifest("The test expected a master playlist.")
        }
        return playlist
    }

    private func media(_ source: String) throws -> HLSMediaPlaylist {
        guard case .media(let playlist) = try HLSPlaylist.parse(Data(source.utf8), url: base) else {
            throw HLSPlaylistError.invalidManifest("The test expected a media playlist.")
        }
        return playlist
    }
}
