import XCTest
import AVFoundation
import AudioToolbox
import CryptoKit
@testable import DylanDownloader

/// Synthetic H.264 color bars and a 440 Hz AAC tone. No website, account,
/// signed user link, or third-party video is requested by these tests.
final class HLSVideoDownloadTests: XCTestCase {
    func testMasterVODKeepsBestVideoSamplesAndSeparateAudio() async throws {
        let fixture = try HLSNativeFixture()
        defer { fixture.cleanup() }
        let original = try fixture.originalVideo()
        let originalAudio = try fixture.originalAudio()
        let inputVideoTimeline = try await compressedTimeline(at: original, type: .video)
        let inputAudioTimeline = try await compressedTimeline(at: originalAudio, type: .audio)
        let output = try await fixture.download()
        let asset = AVURLAsset(url: output)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(videoTracks.count, 1)
        XCTAssertEqual(audioTracks.count, 1, "The separately advertised AAC track must not be dropped.")
        let video = try XCTUnwrap(videoTracks.first)
        let size = try await video.load(.naturalSize)
        XCTAssertEqual(size.width, 160)
        XCTAssertEqual(size.height, 90)
        let duration = CMTimeGetSeconds(try await asset.load(.duration))
        XCTAssertEqual(duration, 2.026667, accuracy: 0.12)

        let inputSamples = try await compressedVideoSamples(at: original)
        let outputSamples = try await compressedVideoSamples(at: output)
        XCTAssertEqual(inputSamples.count, 24)
        XCTAssertEqual(outputSamples.count, inputSamples.count)
        XCTAssertEqual(outputSamples.hash, inputSamples.hash,
                       "Passthrough must preserve every compressed video sample, not re-encode it.")
        XCTAssertEqual(outputSamples.codec, inputSamples.codec)
        let audio = try XCTUnwrap(audioTracks.first)
        let descriptions = try await audio.load(.formatDescriptions)
        XCTAssertEqual(descriptions.first.map { CMFormatDescriptionGetMediaSubType($0) }, kAudioFormatMPEG4AAC)
        let outputVideoTimeline = try await compressedTimeline(at: output, type: .video)
        let outputAudioTimeline = try await compressedTimeline(at: output, type: .audio)
        let origin = min(inputVideoTimeline.firstPresentation, inputAudioTimeline.firstPresentation)
        let videoTimingMatches = timelineMatches(inputVideoTimeline, outputVideoTimeline, origin: origin)
        let audioTimingMatches = timelineMatches(inputAudioTimeline, outputAudioTimeline, origin: origin)
        XCTAssertEqual(outputVideoTimeline.count, inputVideoTimeline.count)
        XCTAssertEqual(outputVideoTimeline.bytes, inputVideoTimeline.bytes)
        XCTAssertEqual(outputVideoTimeline.hash, inputVideoTimeline.hash)
        XCTAssertEqual(inputAudioTimeline.count, 95)
        XCTAssertEqual(outputAudioTimeline.count, inputAudioTimeline.count)
        XCTAssertEqual(outputAudioTimeline.bytes, inputAudioTimeline.bytes)
        XCTAssertEqual(outputAudioTimeline.hash, inputAudioTimeline.hash,
                       "Every original AAC packet must survive, including priming and the final packet.")
        XCTAssertTrue(videoTimingMatches,
                      "Every video presentation timestamp and duration must survive the common timeline shift.")
        XCTAssertTrue(audioTimingMatches,
                      "Every AAC presentation timestamp and duration must retain its original trims and synchronization.")
        let outputMovieTimeScale = try movieTimeScale(at: output)

        let requests = HLSFixtureURLProtocol.requests(for: fixture.identifier)
        XCTAssertFalse(requests.contains { $0.url?.lastPathComponent == "low.m3u8" },
                       "The best explicitly advertised rendition should be chosen.")
        XCTAssertTrue(requests.contains { $0.url?.absoluteString == fixture.videoURL.absoluteString },
                      "The signed playlist query must survive unchanged.")
        XCTAssertTrue(requests.contains { $0.url?.lastPathComponent == "audio-2.m4s" },
                      "Every advertised audio segment, including the tail, must be fetched.")
        for request in requests {
            XCTAssertEqual(request.value(forHTTPHeaderField: "Referer"), "https://x.com/")
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path).sorted(),
                       [output.lastPathComponent], "Only the completed MP4 should remain after assembly.")
        let report: [String: Any] = [
            "fixtureOnly": true, "videoTracks": videoTracks.count, "audioTracks": audioTracks.count,
            "width": Int(size.width), "height": Int(size.height), "duration": duration,
            "inputVideoSamples": inputSamples.count, "outputVideoSamples": outputSamples.count,
            "inputEmptyMarkers": inputSamples.markers, "outputEmptyMarkers": outputSamples.markers,
            "inputVideoSampleSHA256": inputSamples.hash, "outputVideoSampleSHA256": outputSamples.hash,
            "videoSamplesUnchanged": inputSamples.hash == outputSamples.hash,
            "inputVideoBytes": inputVideoTimeline.bytes, "outputVideoBytes": outputVideoTimeline.bytes,
            "inputAudioSamples": inputAudioTimeline.count, "outputAudioSamples": outputAudioTimeline.count,
            "inputAudioBytes": inputAudioTimeline.bytes, "outputAudioBytes": outputAudioTimeline.bytes,
            "inputAudioSampleSHA256": inputAudioTimeline.hash, "outputAudioSampleSHA256": outputAudioTimeline.hash,
            "audioSamplesUnchanged": inputAudioTimeline.hash == outputAudioTimeline.hash,
            "inputVideoStart": inputVideoTimeline.firstPresentation, "outputVideoStart": outputVideoTimeline.firstPresentation,
            "inputAudioStart": inputAudioTimeline.firstPresentation, "outputAudioStart": outputAudioTimeline.firstPresentation,
            "inputVideoDuration": inputVideoTimeline.duration, "outputVideoDuration": outputVideoTimeline.duration,
            "inputAudioDuration": inputAudioTimeline.duration, "outputAudioDuration": outputAudioTimeline.duration,
            "sourceOrigin": origin, "outputMovieTimeScale": outputMovieTimeScale,
            "videoTimestampsPreserved": videoTimingMatches, "audioTimestampsPreserved": audioTimingMatches,
            "highestAdvertisedVariantSelected": !requests.contains { $0.url?.lastPathComponent == "low.m3u8" },
            "allRequestsCredentialFree": requests.allSatisfy {
                $0.value(forHTTPHeaderField: "Cookie") == nil && $0.value(forHTTPHeaderField: "Authorization") == nil
            }
        ]
        let data = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
        print("BROWSER_RUNTIME_REPORT hls-vod-passthrough " + String(decoding: data, as: UTF8.self))
    }

    func testYouTubeVideoAndAudioDownloadAsOneCompleteMP4() async throws {
        try await verifyYouTubeTrackPair(mobileVideo: false, mobileAudio: false)
        try await verifyYouTubeTrackPair(mobileVideo: true, mobileAudio: true)
        try await verifyYouTubeTrackPair(mobileVideo: true, mobileAudio: false)
        try await verifyYouTubeTrackPair(mobileVideo: false, mobileAudio: true)
    }

    func testSelectedAdvertisedRenditionKeepsCompleteVideoAndAudio() async throws {
        let fixture = try HLSNativeFixture()
        defer { fixture.cleanup() }
        let base = try XCTUnwrap(URL(string: "https://hls-fixture.xvideos-cdn.com/fixtures/\(fixture.identifier)/"))
        let master = base.appendingPathComponent("master.m3u8")
        let rendition = try XCTUnwrap(URL(string: "video.m3u8?sig=fixture%2Bsignature", relativeTo: base)?.absoluteURL)
        let manifest = """
        #EXTM3U
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio",NAME="Tone",DEFAULT=YES,URI="audio.m3u8"
        #EXT-X-STREAM-INF:BANDWIDTH=200000,RESOLUTION=320x180
        unavailable.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=150000,RESOLUTION=160x90,AUDIO="audio"
        video.m3u8?sig=fixture%2Bsignature
        """
        HLSFixtureURLProtocol.register(.data(Data(manifest.utf8), status: 200,
                                            headers: ["Content-Type": "application/vnd.apple.mpegurl"]), for: master)
        for name in HLSFixtureMedia.names {
            let data = try XCTUnwrap(HLSFixtureMedia.data(name))
            let url = name == "video.m3u8" ? rendition : base.appendingPathComponent(name)
            HLSFixtureURLProtocol.register(.data(data, status: 200, headers: [
                "Content-Type": name.hasSuffix("m3u8") ? "application/vnd.apple.mpegurl" : "video/mp4"
            ]), for: url)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HLSFixtureURLProtocol.self]
        let candidate = MediaCandidate(url: master, title: "Fixture", kind: .stream,
                                       sourcePageURL: URL(string: "https://www.xvideos.com/video.fixture123/sample"),
                                       hlsVariantURL: rendition)
        let output = try await HLSVideoDownload.download(candidate: candidate, directory: fixture.directory,
                                                         progress: { _, _ in }, configuration: configuration)
        let movie = AVURLAsset(url: output)
        let video = try await movie.loadTracks(withMediaType: .video)
        let audio = try await movie.loadTracks(withMediaType: .audio)
        let firstVideo = try XCTUnwrap(video.first)
        let size = try await firstVideo.load(.naturalSize)
        XCTAssertEqual(size, CGSize(width: 160, height: 90))
        XCTAssertEqual(audio.count, 1)
        let requests = HLSFixtureURLProtocol.requests(for: fixture.identifier).filter { $0.url?.host == base.host }
        XCTAssertTrue(requests.contains { $0.url == rendition })
        XCTAssertFalse(requests.contains { $0.url?.lastPathComponent == "unavailable.m3u8" })
        XCTAssertTrue(requests.allSatisfy { $0.value(forHTTPHeaderField: "Cookie") == nil })
    }

    private func verifyYouTubeTrackPair(mobileVideo: Bool, mobileAudio: Bool) async throws {
        let fixture = try HLSNativeFixture()
        defer { fixture.cleanup() }
        let videoFile = try fixture.originalVideo()
        let audioFile = try fixture.originalAudio()
        let videoData = try Data(contentsOf: videoFile)
        let audioData = try Data(contentsOf: audioFile)
        let base = "https://rr1---sn-fixture.googlevideo.com/videoplayback?id=" + fixture.identifier
        let videoQuery = mobileVideo ? "&c=MWEB&mime=video%2Fmp4&clen=\(videoData.count)&n=video%2Bfixture" : ""
        let audioQuery = mobileAudio ? "&c=MWEB&mime=audio%2Fmp4&clen=\(audioData.count)&n=audio%2Bfixture" : ""
        let videoURL = try XCTUnwrap(URL(string: base + "&itag=137&sig=video%2Bfixture" + videoQuery))
        let audioURL = try XCTUnwrap(URL(string: base + "&itag=140&sig=audio%2Bfixture" + audioQuery))
        HLSFixtureURLProtocol.register(.data(videoData, status: 200, headers: ["Content-Type": "video/mp4"]), for: videoURL)
        HLSFixtureURLProtocol.register(.data(audioData, status: 200, headers: ["Content-Type": "audio/mp4"]), for: audioURL)
        let pair = YouTubeTrackPair(audioURL: audioURL, videoBytes: Int64(videoData.count),
                                   audioBytes: Int64(audioData.count), videoDurationMilliseconds: 2_000,
                                   audioDurationMilliseconds: 2_027)
        let watch = mobileVideo || mobileAudio ? "https://m.youtube.com/watch?v=AbCdEfGhI_1&app=m" : "https://youtu.be/AbCdEfGhI_1"
        let candidate = MediaCandidate(url: videoURL, title: "Synthetic YouTube fixture", kind: .video,
                                       sourcePageURL: URL(string: watch),
                                       mimeType: "video/mp4", byteCount: pair.totalBytes, youTubeTracks: pair)
        XCTAssertTrue(YouTubeDiscovery.canSavePair(candidate))
        let mobileTracks = YouTubeDiscovery.mobileTrackURLs(for: candidate)
        XCTAssertEqual(mobileTracks.contains(videoURL), mobileVideo)
        XCTAssertEqual(mobileTracks.contains(audioURL), mobileAudio)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HLSFixtureURLProtocol.self]
        let output = try await HLSVideoDownload.download(candidate: candidate, directory: fixture.directory,
                                                         progress: { _, _ in }, configuration: configuration)
        let inputVideo = try await compressedTimeline(at: videoFile, type: .video)
        let inputAudio = try await compressedTimeline(at: audioFile, type: .audio)
        let savedVideo = try await compressedTimeline(at: output, type: .video)
        let savedAudio = try await compressedTimeline(at: output, type: .audio)
        let origin = min(inputVideo.firstPresentation, inputAudio.firstPresentation)
        let videoUnchanged = inputVideo.count > 0 && inputVideo.count == savedVideo.count && inputVideo.hash == savedVideo.hash
        let audioUnchanged = inputAudio.count > 0 && inputAudio.count == savedAudio.count && inputAudio.hash == savedAudio.hash
        let timingUnchanged = timelineMatches(inputVideo, savedVideo, origin: origin)
            && timelineMatches(inputAudio, savedAudio, origin: origin)
        XCTAssertTrue(videoUnchanged)
        XCTAssertTrue(audioUnchanged)
        XCTAssertTrue(timingUnchanged)

        let requests = HLSFixtureURLProtocol.requests(for: fixture.identifier)
        let signedURLsPreserved = requests.compactMap { $0.url?.absoluteString }.sorted()
            == [videoURL.absoluteString, audioURL.absoluteString].sorted()
        XCTAssertTrue(signedURLsPreserved)
        for request in requests {
            let usesMobileHeaders = request.url == videoURL ? mobileVideo : mobileAudio
            let referer = usesMobileHeaders ? YouTubeDiscovery.mobileReferer : YouTubeDiscovery.watchReferer
            XCTAssertEqual(request.value(forHTTPHeaderField: "Referer"), referer)
            XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent") == YouTubeDiscovery.mobileUserAgent,
                           usesMobileHeaders)
            XCTAssertNil(request.value(forHTTPHeaderField: "Range"))
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        }
        let originalOutput = try Data(contentsOf: output)
        let shortAudio = Data(audioData.dropLast())
        HLSFixtureURLProtocol.register(.data(shortAudio, status: 200, headers: ["Content-Type": "audio/mp4"]), for: audioURL)
        do {
            _ = try await HLSVideoDownload.download(candidate: candidate, directory: fixture.directory,
                                                    progress: { _, _ in }, configuration: configuration)
            XCTFail("A short audio file must fail even when its HTTP response agrees with that shorter size.")
            return
        } catch DownloaderError.incompleteFile {}
        XCTAssertEqual(try Data(contentsOf: output), originalOutput)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path), [output.lastPathComponent])
        let report: [String: Any] = [
            "fixtureOnly": true, "videoSamplesUnchanged": videoUnchanged, "audioSamplesUnchanged": audioUnchanged,
            "bothTimelinesPreserved": timingUnchanged, "exactSignedURLsPreserved": signedURLsPreserved,
            "truncatedAudioRejected": true,
        ]
        if mobileVideo == mobileAudio {
            let data = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
            let label = mobileVideo ? "youtube-mobile-paired-download" : "youtube-paired-download"
            print("BROWSER_RUNTIME_REPORT " + label + " " + String(decoding: data, as: UTF8.self))
        }
    }

    func testRedditDASHKeepsBothEncodedTracksAndRejectsMissingAudio() async throws {
        let fixture = try HLSNativeFixture()
        defer { fixture.cleanup() }
        let id = fixture.identifier.replacingOccurrences(of: "-", with: "").lowercased().prefix(20)
        let base = "https://v.redd.it/\(id)/"
        let query = "?fixture=" + fixture.identifier + "&sig=a%2Bb"
        let manifestURL = try XCTUnwrap(URL(string: base + "DASHPlaylist.mpd" + query))
        let videoURL = try XCTUnwrap(URL(string: base + "DASH_720.mp4" + query))
        let audioURL = try XCTUnwrap(URL(string: base + "DASH_AUDIO_128.mp4" + query))
        let escapedQuery = query.replacingOccurrences(of: "&", with: "&amp;")
        let manifest = """
        <MPD type="static" mediaPresentationDuration="PT2.026667S">
          <Period>
            <AdaptationSet mimeType="video/mp4">
              <Representation codecs="avc1.42c00b" height="720" width="1280">
                <BaseURL>DASH_720.mp4\(escapedQuery)</BaseURL><SegmentBase indexRange="100-240"/>
              </Representation>
            </AdaptationSet>
            <AdaptationSet mimeType="audio/mp4">
              <Representation codecs="mp4a.40.2" bandwidth="128000"><BaseURL>DASH_AUDIO_128.mp4\(escapedQuery)</BaseURL></Representation>
            </AdaptationSet>
          </Period>
        </MPD>
        """
        let videoFile = try fixture.originalVideo()
        let audioFile = try fixture.originalAudio()
        HLSFixtureURLProtocol.register(.data(Data(manifest.utf8), status: 200,
            headers: ["Content-Type": "application/dash+xml"]), for: manifestURL)
        HLSFixtureURLProtocol.register(.data(try Data(contentsOf: videoFile), status: 200,
            headers: ["Content-Type": "video/mp4"]), for: videoURL)
        HLSFixtureURLProtocol.register(.data(try Data(contentsOf: audioFile), status: 200,
            headers: ["Content-Type": "audio/mp4"]), for: audioURL)
        let candidate = MediaCandidate(url: manifestURL, title: "Synthetic Reddit video", kind: .stream,
            sourcePageURL: URL(string: "https://www.reddit.com/r/fixture/comments/abc123/fixture/"),
            mimeType: "application/dash+xml")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HLSFixtureURLProtocol.self]
        let output = try await HLSVideoDownload.download(candidate: candidate, directory: fixture.directory,
            progress: { _, _ in }, configuration: config)
        let video = try await compressedTimeline(at: videoFile, type: .video)
        let audio = try await compressedTimeline(at: audioFile, type: .audio)
        let savedVideo = try await compressedTimeline(at: output, type: .video)
        let savedAudio = try await compressedTimeline(at: output, type: .audio)
        let origin = min(video.firstPresentation, audio.firstPresentation)
        let videoKept = video.count > 0 && video.count == savedVideo.count && video.hash == savedVideo.hash
        let audioKept = audio.count > 0 && audio.count == savedAudio.count && audio.hash == savedAudio.hash
        let timingKept = timelineMatches(video, savedVideo, origin: origin) && timelineMatches(audio, savedAudio, origin: origin)
        XCTAssertTrue(videoKept)
        XCTAssertTrue(audioKept)
        XCTAssertTrue(timingKept)
        let requests = HLSFixtureURLProtocol.requests(for: fixture.identifier)
        let exactRequests = requests.compactMap { $0.url?.absoluteString } ==
            [manifestURL, audioURL, videoURL].map(\.absoluteString)
        XCTAssertTrue(exactRequests)
        for request in requests {
            XCTAssertEqual(request.value(forHTTPHeaderField: "Referer"), "https://www.reddit.com/")
            XCTAssertNil(request.value(forHTTPHeaderField: "Range"))
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        }
        HLSFixtureURLProtocol.register(.data(Data(), status: 404, headers: [:]), for: audioURL)
        do {
            _ = try await HLSVideoDownload.download(candidate: candidate, directory: fixture.directory,
                progress: { _, _ in }, configuration: config)
            XCTFail("A missing audio track cannot become a silent saved MP4.")
            return
        } catch DownloaderError.httpStatus(404) {}
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path), [output.lastPathComponent])
        let report: [String: Any] = [
            "fixtureOnly": true, "videoSamplesUnchanged": videoKept, "audioSamplesUnchanged": audioKept,
            "bothTimelinesPreserved": timingKept, "exactSignedURLsPreserved": exactRequests,
            "missingAudioRejected": true,
        ]
        let data = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
        print("BROWSER_RUNTIME_REPORT reddit-dash-download " + String(decoding: data, as: UTF8.self))
    }

    func testMissingLastVideoSegmentNeverReturnsPartialMovie() async throws {
        let fixture = try HLSNativeFixture()
        defer { fixture.cleanup() }
        HLSFixtureURLProtocol.register(.data(Data("missing".utf8), status: 404, headers: [:]),
                                       for: fixture.url("video-1.m4s"))
        do {
            _ = try await fixture.download()
            XCTFail("A missing segment must fail the whole transfer.")
        } catch {
            guard case DownloaderError.httpStatus(404) = error else { XCTFail("Unexpected error: \(error)"); return }
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path).isEmpty)
    }

    func testTruncatedFragmentNeverReturnsPartialMovie() async throws {
        let fixture = try HLSNativeFixture()
        defer { fixture.cleanup() }
        let complete = try XCTUnwrap(HLSFixtureMedia.data("video-1.m4s"))
        let partial = complete.prefix(complete.count - 17)
        HLSFixtureURLProtocol.register(.data(Data(partial), status: 200,
                                            headers: ["Content-Type": "video/mp4"]),
                                       for: fixture.url("video-1.m4s"))
        do {
            _ = try await fixture.download()
            XCTFail("A truncated ISO-BMFF box must fail the whole transfer.")
        } catch {
            guard case HLSVideoDownloadError.invalidFragment = error else { XCTFail("Unexpected error: \(error)"); return }
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path).isEmpty)
    }

    func testBareVideoOnlyMediaPlaylistDoesNotSilentlyLoseUnknownAudio() async throws {
        let fixture = try HLSNativeFixture()
        defer { fixture.cleanup() }
        do {
            _ = try await fixture.download(url: fixture.videoURL)
            XCTFail("A bare video-only child does not prove the original post is silent.")
        } catch {
            guard case HLSVideoDownloadError.audioNotExposed = error else { XCTFail("Unexpected error: \(error)"); return }
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path).isEmpty)
    }

    func testAdvertisedButMissingAudioCannotBecomeSilentSuccess() async throws {
        let fixture = try HLSNativeFixture()
        defer { fixture.cleanup() }
        let noAudio = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=150000,RESOLUTION=160x90,CODECS="avc1.42c00b,mp4a.40.2"
        video.m3u8?sig=fixture%2Bsignature
        """
        HLSFixtureURLProtocol.register(.data(Data(noAudio.utf8), status: 200, headers: [:]), for: fixture.masterURL)
        do {
            _ = try await fixture.download()
            XCTFail("An audio codec advertisement must be fulfilled.")
        } catch {
            guard case HLSVideoDownloadError.missingAudio = error else { XCTFail("Unexpected error: \(error)"); return }
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path).isEmpty)
    }

    func testCancellationStopsNetworkAndRemovesTemporaryFiles() async throws {
        let fixture = try HLSNativeFixture()
        defer { fixture.cleanup() }
        let started = expectation(description: "A segment request is waiting for data")
        HLSFixtureURLProtocol.register(.stall(started), for: fixture.url("video-0.m4s"))
        let task = Task { try await fixture.download() }
        await fulfillment(of: [started], timeout: 5)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Cancellation must not return a file.")
        } catch {
            XCTAssertTrue(error is CancellationError || (error as NSError).code == NSURLErrorCancelled)
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path).isEmpty)
    }

    func testRedirectOutsideVideoCDNNeverRequestsTarget() async throws {
        let fixture = try HLSNativeFixture()
        defer { fixture.cleanup() }
        let forbidden = URL(string: "https://untrusted.example/\(fixture.identifier)/segment.m4s")!
        HLSFixtureURLProtocol.register(.redirect(forbidden), for: fixture.url("video-0.m4s"))
        do {
            _ = try await fixture.download()
            XCTFail("A segment redirect cannot escape the trusted video hosts.")
        } catch {
            guard case HLSVideoDownloadError.redirectRejected = error else { XCTFail("Unexpected error: \(error)"); return }
        }
        XCTAssertFalse(HLSFixtureURLProtocol.requests(for: fixture.identifier).contains { $0.url == forbidden })
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path).isEmpty)
    }

    func testTransportStreamWithoutMP4InitializationIsNotMislabeledMP4() async throws {
        let fixture = try HLSNativeFixture()
        defer { fixture.cleanup() }
        let playlist = """
        #EXTM3U
        #EXT-X-TARGETDURATION:2
        #EXTINF:2,
        unsupported.ts
        #EXT-X-ENDLIST
        """
        HLSFixtureURLProtocol.register(.data(Data(playlist.utf8), status: 200, headers: [:]), for: fixture.masterURL)
        do {
            _ = try await fixture.download()
            XCTFail("Unsupported MPEG-TS must not be saved under an MP4 name.")
        } catch {
            guard case HLSVideoDownloadError.unsupportedContainer = error else { XCTFail("Unexpected error: \(error)"); return }
        }
        XCTAssertFalse(HLSFixtureURLProtocol.requests(for: fixture.identifier).contains { $0.url?.pathExtension == "ts" })
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path).isEmpty)
    }

    func testByteRangesAssembleEveryRequiredByteWithoutWholeFileFallback() async throws {
        let fixture = try HLSNativeFixture()
        defer { fixture.cleanup() }
        let initialization = try XCTUnwrap(HLSFixtureMedia.data("video-init.mp4"))
        let first = try XCTUnwrap(HLSFixtureMedia.data("video-0.m4s"))
        let second = try XCTUnwrap(HLSFixtureMedia.data("video-1.m4s"))
        let combined = initialization + first + second
        let playlist = """
        #EXTM3U
        #EXT-X-TARGETDURATION:1
        #EXT-X-MAP:URI="combined.mp4",BYTERANGE="\(initialization.count)@0"
        #EXTINF:1,
        #EXT-X-BYTERANGE:\(first.count)@\(initialization.count)
        combined.mp4
        #EXTINF:1,
        #EXT-X-BYTERANGE:\(second.count)
        combined.mp4
        #EXT-X-ENDLIST
        """
        HLSFixtureURLProtocol.register(.data(Data(playlist.utf8), status: 200, headers: [:]), for: fixture.videoURL)
        HLSFixtureURLProtocol.register(.ranged(combined), for: fixture.url("combined.mp4"))
        let output = try await fixture.download()
        let actual = try await compressedVideoSamples(at: output)
        let original = try await compressedVideoSamples(at: fixture.originalVideo())
        XCTAssertEqual(actual.hash, original.hash)
        let requests = HLSFixtureURLProtocol.requests(for: fixture.identifier).filter { $0.url?.lastPathComponent == "combined.mp4" }
        XCTAssertEqual(requests.count, 3)
        XCTAssertEqual(Set(requests.map { $0.value(forHTTPHeaderField: "Range") ?? "" }), Set([
            "bytes=0-\(initialization.count - 1)",
            "bytes=\(initialization.count)-\(initialization.count + first.count - 1)",
            "bytes=\(initialization.count + first.count)-\(combined.count - 1)"
        ]))
    }

    func testNonzeroOriginBFramesFractionalFPSAndAACRemainComplete() async throws {
        let fixture = try HLSNativeFixture(offsetBFrames: true)
        defer { fixture.cleanup() }
        let sourceVideo = try fixture.originalVideo()
        let sourceAudio = try fixture.originalAudio()
        let originalVideo = try await compressedTimeline(at: sourceVideo, type: .video)
        let originalAudio = try await compressedTimeline(at: sourceAudio, type: .audio)
        XCTAssertEqual(originalVideo.count, 60)
        XCTAssertGreaterThan(originalVideo.firstPresentation, 7)
        XCTAssertTrue(zip(originalVideo.times, originalVideo.times.dropFirst()).contains { pair in pair.1.0 < pair.0.0 },
                      "This fixture must exercise presentation-reordered B frames.")
        let output = try await fixture.download()
        let savedVideo = try await compressedTimeline(at: output, type: .video)
        let savedAudio = try await compressedTimeline(at: output, type: .audio)
        let origin = min(originalVideo.firstPresentation, originalAudio.firstPresentation)
        let videoTimingMatches = timelineMatches(originalVideo, savedVideo, origin: origin)
        let audioTimingMatches = timelineMatches(originalAudio, savedAudio, origin: origin)
        XCTAssertEqual(savedVideo.count, originalVideo.count)
        XCTAssertEqual(savedVideo.hash, originalVideo.hash, "Every original encoded B frame must be preserved.")
        XCTAssertEqual(savedAudio.count, originalAudio.count)
        XCTAssertEqual(savedAudio.hash, originalAudio.hash, "AAC packets must not be dropped or re-encoded.")
        XCTAssertTrue(videoTimingMatches, "Every video presentation timestamp and duration must preserve the fractional frame rate.")
        XCTAssertTrue(audioTimingMatches, "Audio trims and synchronization must survive the common timeline shift.")
        XCTAssertEqual(savedVideo.duration, 2.002, accuracy: 0.0001)
        XCTAssertEqual(Double(savedVideo.count) / savedVideo.duration, 30_000.0 / 1_001.0, accuracy: 0.001)
        let asset = AVURLAsset(url: output)
        let videos = try await asset.loadTracks(withMediaType: .video)
        let video = try XCTUnwrap(videos.first)
        let size = try await video.load(.naturalSize)
        XCTAssertEqual(size, CGSize(width: 160, height: 90))
        let report: [String: Any] = [
            "fixtureOnly": true, "sourceOrigin": origin, "videoFrames": savedVideo.count,
            "frameRate": Double(savedVideo.count) / savedVideo.duration, "videoDuration": savedVideo.duration,
            "inputVideoSampleSHA256": originalVideo.hash, "outputVideoSampleSHA256": savedVideo.hash,
            "inputAudioSampleSHA256": originalAudio.hash, "outputAudioSampleSHA256": savedAudio.hash,
            "inputVideoSamples": originalVideo.count, "outputVideoSamples": savedVideo.count,
            "inputAudioSamples": originalAudio.count, "outputAudioSamples": savedAudio.count,
            "inputVideoBytes": originalVideo.bytes, "outputVideoBytes": savedVideo.bytes,
            "inputAudioBytes": originalAudio.bytes, "outputAudioBytes": savedAudio.bytes,
            "inputVideoStart": originalVideo.firstPresentation, "outputVideoStart": savedVideo.firstPresentation,
            "inputAudioStart": originalAudio.firstPresentation, "outputAudioStart": savedAudio.firstPresentation,
            "inputVideoDuration": originalVideo.duration, "outputVideoDuration": savedVideo.duration,
            "inputAudioDuration": originalAudio.duration, "outputAudioDuration": savedAudio.duration,
            "videoSamplesUnchanged": originalVideo.hash == savedVideo.hash,
            "audioSamplesUnchanged": originalAudio.hash == savedAudio.hash,
            "videoTimestampsPreserved": videoTimingMatches, "audioTimestampsPreserved": audioTimingMatches,
            "width": Int(size.width), "height": Int(size.height)
        ]
        let data = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
        print("BROWSER_RUNTIME_REPORT hls-offset-bframes-passthrough " + String(decoding: data, as: UTF8.self))
    }

    func testVariableFrameTimingPreservesAllFramesWithoutTreatingNominalDurationAsDecodeDuration() async throws {
        let fixture = try HLSNativeFixture(variableBFrames: true)
        defer { fixture.cleanup() }
        let source = try fixture.originalVideo()
        let original = try await compressedTimeline(at: source, type: .video)
        XCTAssertEqual(original.count, 60)
        let asset = AVURLAsset(url: source)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let reader = try AVAssetReader(asset: asset)
        let packets = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(packets)
        XCTAssertTrue(reader.startReading())
        var priorEnd: CMTime?
        var nominalMismatch = false
        let tick = 1.0 / Double(try await track.load(.naturalTimeScale)) + 0.000001
        while let packet = packets.copyNextSampleBuffer() {
            guard CMSampleBufferGetNumSamples(packet) > 0 else { continue }
            let decode = CMSampleBufferGetDecodeTimeStamp(packet)
            let duration = CMSampleBufferGetDuration(packet)
            if decode.isNumeric, duration.isNumeric {
                if let priorEnd, abs(CMTimeGetSeconds(CMTimeSubtract(decode, priorEnd))) > tick {
                    nominalMismatch = true
                }
                priorEnd = CMTimeAdd(decode, duration)
            }
        }
        XCTAssertEqual(reader.status, .completed)
        XCTAssertTrue(nominalMismatch, "The regression must reproduce the old nominal-duration rejection on Apple's reader.")
        let output = try await fixture.download()
        let saved = try await compressedTimeline(at: output, type: .video)
        let originalAudio = try await compressedTimeline(at: fixture.originalAudio(), type: .audio)
        let savedAudio = try await compressedTimeline(at: output, type: .audio)
        let origin = min(original.firstPresentation, originalAudio.firstPresentation)
        XCTAssertEqual(saved.count, original.count)
        XCTAssertEqual(saved.hash, original.hash)
        XCTAssertEqual(saved.bytes, original.bytes)
        XCTAssertEqual(saved.times.count, original.times.count)
        for (before, after) in zip(original.times, saved.times) {
            XCTAssertEqual(after.0, before.0 - origin, accuracy: tick)
        }
        XCTAssertEqual(saved.duration, original.duration, accuracy: tick)
        XCTAssertEqual(savedAudio.count, originalAudio.count)
        XCTAssertEqual(savedAudio.hash, originalAudio.hash)
        let report: [String: Any] = ["fixtureOnly": true, "nominalDurationMismatchReproduced": nominalMismatch,
            "frames": saved.count, "videoSamplesUnchanged": saved.hash == original.hash,
            "audioSamplesUnchanged": savedAudio.hash == originalAudio.hash,
            "frameTimestampsPreserved": true, "rawFragmentContinuityRetained": true]
        let data = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
        print("BROWSER_RUNTIME_REPORT hls-variable-frame-timing " + String(decoding: data, as: UTF8.self))
    }

    func testThreeStreamPiecesCanBeInFlightAndCancelTogether() async throws {
        let fixture = try HLSNativeFixture()
        defer { fixture.cleanup() }
        let started = expectation(description: "All three disk-backed segment requests start")
        started.expectedFulfillmentCount = 3
        for name in ["audio-0.m4s", "audio-1.m4s", "audio-2.m4s"] {
            HLSFixtureURLProtocol.register(.stall(started), for: fixture.url(name))
        }
        let task = Task { try await fixture.download() }
        await fulfillment(of: [started], timeout: 5)
        task.cancel()
        do { _ = try await task.value; XCTFail("Cancelled parallel transfer must not publish media.") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path).isEmpty)
        print("BROWSER_RUNTIME_REPORT hls-parallel-cancel {\"fixtureOnly\":true,\"concurrentPieces\":3,\"cancelledTogether\":true,\"partialFilesRemoved\":true}")
    }

    func testCompleteFragmentBoxesCannotHideMissingTailMedia() async throws {
        let fixture = try HLSNativeFixture()
        defer { fixture.cleanup() }
        // A successful HTTP response and valid boxes are insufficient: the
        // server returns the first segment again instead of the advertised tail.
        let first = try XCTUnwrap(HLSFixtureMedia.data("video-0.m4s"))
        HLSFixtureURLProtocol.register(.data(first, status: 200, headers: ["Content-Type": "video/mp4"]),
                                       for: fixture.url("video-1.m4s"))
        do {
            _ = try await fixture.download()
            XCTFail("Repeated earlier media must not masquerade as a complete ending.")
        } catch {
            guard case HLSVideoDownloadError.incompleteMediaAtStage = error else {
                XCTFail("Expected a staged completeness failure, got \(error)"); return
            }
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path).isEmpty)
    }

    func testSmallFragmentTimestampGapOrOverlapCannotPassDurationTolerance() async throws {
        for offset in [Int64(1_228), -1_228] {
            let fixture = try HLSNativeFixture()
            defer { fixture.cleanup() }
            let second = try XCTUnwrap(HLSFixtureMedia.data("video-1.m4s"))
            let changed = try shiftedDecodeTime(second, ticks: offset)
            HLSFixtureURLProtocol.register(.data(changed, status: 200, headers: ["Content-Type": "video/mp4"]),
                                           for: fixture.url("video-1.m4s"))
            do {
                _ = try await fixture.download()
                XCTFail("A roughly 0.1-second gap/overlap must fail even though total duration is within the old 0.25-second tolerance.")
            } catch {
                guard case HLSVideoDownloadError.incompleteMediaAtStage = error else {
                    XCTFail("Expected a staged completeness failure, got \(error)"); return
                }
            }
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path).isEmpty)
        }
    }

    private struct CompressedTimeline {
        let hash: String
        let count: Int
        let bytes: Int
        let times: [(Double, Double)]
        let firstPresentation: Double
        let duration: Double
    }

    private func compressedTimeline(at url: URL, type: AVMediaType) async throws -> CompressedTimeline {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let tracks = try await asset.loadTracks(withMediaType: type)
        let track = try XCTUnwrap(tracks.first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var hasher = SHA256()
        var count = 0
        var bytes = 0
        var times: [(Double, Double)] = []
        var first = Double.infinity
        var end = -Double.infinity
        while let buffer = output.copyNextSampleBuffer() {
            XCTAssertTrue(CMSampleBufferIsValid(buffer))
            let number = CMSampleBufferGetNumSamples(buffer)
            let initialBlock = CMSampleBufferGetDataBuffer(buffer)
            if number == 0, CMSampleBufferGetTotalSampleSize(buffer) == 0,
               CMSampleBufferGetImageBuffer(buffer) == nil,
               initialBlock.map({ CMBlockBufferGetDataLength($0) == 0 }) ?? true {
                XCTAssertTrue(CMSampleBufferDataIsReady(buffer))
                continue
            }
            if !CMSampleBufferDataIsReady(buffer) {
                XCTAssertEqual(CMSampleBufferMakeDataReady(buffer), noErr)
            }
            XCTAssertGreaterThan(number, 0)
            for index in 0..<number {
                let sample: CMSampleBuffer
                if number == 1 { sample = buffer }
                else {
                    var single: CMSampleBuffer?
                    XCTAssertEqual(CMSampleBufferCopySampleBufferForRange(allocator: kCFAllocatorDefault,
                        sampleBuffer: buffer, sampleRange: CFRange(location: index, length: 1),
                        sampleBufferOut: &single), noErr)
                    sample = try XCTUnwrap(single)
                }
                let block = try XCTUnwrap(CMSampleBufferGetDataBuffer(sample))
                let size = CMBlockBufferGetDataLength(block)
                XCTAssertGreaterThan(size, 0)
                XCTAssertEqual(size, CMSampleBufferGetTotalSampleSize(sample))
                var data = Data(count: size)
                let status = data.withUnsafeMutableBytes {
                    CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: size, destination: $0.baseAddress!)
                }
                XCTAssertEqual(status, kCMBlockBufferNoErr)
                hasher.update(data: data)
                count += 1
                bytes += size
                let presentation = CMTimeGetSeconds(CMSampleBufferGetOutputPresentationTimeStamp(sample))
                let duration = CMTimeGetSeconds(CMSampleBufferGetOutputDuration(sample))
                times.append((presentation, duration))
                let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                    as? [[CFString: Any]]
                let hidden = attachments?.first?[kCMSampleAttachmentKey_DoNotDisplay] as? Bool == true
                if duration > 0, !hidden {
                    first = min(first, presentation)
                    end = max(end, presentation + duration)
                }
            }
        }
        XCTAssertEqual(reader.status, .completed)
        XCTAssertTrue(first.isFinite && end.isFinite)
        return CompressedTimeline(hash: hasher.finalize().map { String(format: "%02x", $0) }.joined(),
                                  count: count, bytes: bytes, times: times, firstPresentation: first, duration: end - first)
    }

    private func timelineMatches(_ input: CompressedTimeline, _ output: CompressedTimeline, origin: Double) -> Bool {
        input.times.count == output.times.count && zip(input.times, output.times).allSatisfy { pair in
            abs(pair.0.0 - origin - pair.1.0) < 0.0001 && abs(pair.0.1 - pair.1.1) < 0.0001
        }
    }

    private func movieTimeScale(at url: URL) throws -> Int {
        let data = try Data(contentsOf: url)
        func integer(_ position: Int, _ length: Int) -> UInt64 {
            data[position..<(position + length)].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        }
        func find(_ start: Int, _ end: Int) throws -> Int? {
            var position = start
            while position < end {
                guard end - position >= 8 else { throw HLSVideoDownloadError.invalidFragment }
                var size = integer(position, 4)
                var header = 8
                if size == 1 {
                    guard end - position >= 16 else { throw HLSVideoDownloadError.invalidFragment }
                    size = integer(position + 8, 8)
                    header = 16
                } else if size == 0 {
                    size = UInt64(end - position)
                }
                guard size >= UInt64(header), size <= UInt64(end - position) else {
                    throw HLSVideoDownloadError.invalidFragment
                }
                let boxEnd = position + Int(size)
                let payload = position + header
                let type = String(decoding: data[(position + 4)..<(position + 8)], as: UTF8.self)
                if type == "mvhd" {
                    guard payload + 4 <= boxEnd, data[payload] <= 1 else {
                        throw HLSVideoDownloadError.invalidFragment
                    }
                    let scalePosition = payload + (data[payload] == 1 ? 20 : 12)
                    guard scalePosition + 4 <= boxEnd else { throw HLSVideoDownloadError.invalidFragment }
                    let scale = integer(scalePosition, 4)
                    guard scale > 0 else { throw HLSVideoDownloadError.invalidFragment }
                    return Int(scale)
                }
                if type == "moov", let scale = try find(payload, boxEnd) { return scale }
                position = boxEnd
            }
            return nil
        }
        return try XCTUnwrap(try find(0, data.count), "The output MP4 must declare its movie timescale.")
    }

    private func shiftedDecodeTime(_ data: Data, ticks: Int64) throws -> Data {
        var output = data
        var changed = 0
        func integer(_ position: Int, _ length: Int) -> UInt64 {
            output[position..<(position + length)].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        }
        func boxes(_ start: Int, _ end: Int) throws {
            var position = start
            while position < end {
                guard end - position >= 8 else { throw HLSVideoDownloadError.invalidFragment }
                let size = Int(integer(position, 4))
                guard size >= 8, size <= end - position else { throw HLSVideoDownloadError.invalidFragment }
                let type = String(decoding: output[(position + 4)..<(position + 8)], as: UTF8.self)
                if type == "moof" || type == "traf" { try boxes(position + 8, position + size) }
                else if type == "tfdt" {
                    let length = output[position + 8] == 1 ? 8 : 4
                    let field = position + 12
                    guard field + length <= position + size else { throw HLSVideoDownloadError.invalidFragment }
                    let shifted = Int64(integer(field, length)) + ticks
                    guard shifted >= 0 else { throw HLSVideoDownloadError.invalidFragment }
                    for byte in 0..<length { output[field + byte] = UInt8(truncatingIfNeeded: UInt64(shifted) >> ((length - byte - 1) * 8)) }
                    changed += 1
                }
                position += size
            }
        }
        try boxes(0, output.count)
        XCTAssertEqual(changed, 1)
        return output
    }

    private func compressedVideoSamples(at url: URL) async throws -> (hash: String, count: Int, codec: FourCharCode, markers: Int) {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let descriptions = try await track.load(.formatDescriptions)
        let codec = CMFormatDescriptionGetMediaSubType(try XCTUnwrap(descriptions.first))
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var hash = SHA256()
        var count = 0
        var markers = 0
        while let sample = output.copyNextSampleBuffer() {
            _ = try XCTUnwrap(CMSampleBufferIsValid(sample) ? sample : nil,
                             "The native reader must not return an invalid sample buffer.")
            let sampleCount = CMSampleBufferGetNumSamples(sample)
            let sampleBytes = CMSampleBufferGetTotalSampleSize(sample)
            let initialBlock = CMSampleBufferGetDataBuffer(sample)
            // AVAssetReader also emits marker-only CMSampleBuffers (for
            // example empty edits or the end of a preceding sample). Apple
            // documents that these contain no media bytes or image buffer.
            // They are not video frames and must not enter the frame digest.
            if sampleCount == 0, sampleBytes == 0, CMSampleBufferGetImageBuffer(sample) == nil,
               initialBlock.map({ CMBlockBufferGetDataLength($0) == 0 }) ?? true {
                XCTAssertTrue(CMSampleBufferDataIsReady(sample), "A valid marker is data-ready despite having no payload.")
                markers += 1
                continue
            }
            if !CMSampleBufferDataIsReady(sample) {
                XCTAssertEqual(CMSampleBufferMakeDataReady(sample), noErr,
                               "A real compressed sample must become data-ready before hashing.")
            }
            XCTAssertTrue(CMSampleBufferDataIsReady(sample))
            XCTAssertGreaterThan(sampleCount, 0)
            XCTAssertGreaterThan(CMSampleBufferGetTotalSampleSize(sample), 0)
            XCTAssertNil(CMSampleBufferGetImageBuffer(sample), "This reader must return compressed bytes, not decoded frames.")
            let block = try XCTUnwrap(CMSampleBufferGetDataBuffer(sample),
                                     "Every real media sample must contain compressed bytes; only validated zero-sample markers may be skipped.")
            let size = CMBlockBufferGetDataLength(block)
            XCTAssertEqual(size, CMSampleBufferGetTotalSampleSize(sample))
            XCTAssertGreaterThan(size, 0)
            var data = Data(count: size)
            let status = data.withUnsafeMutableBytes { storage in
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: size, destination: storage.baseAddress!)
            }
            XCTAssertEqual(status, kCMBlockBufferNoErr)
            hash.update(data: data)
            count += sampleCount
        }
        XCTAssertEqual(reader.status, .completed)
        return (hash.finalize().map { String(format: "%02x", $0) }.joined(), count, codec, markers)
    }
}

// Shared only inside the native test target for HLS and Photos roundtrips.
final class HLSNativeFixture: @unchecked Sendable {
    let identifier = UUID().uuidString
    let directory: URL
    var base: URL { URL(string: "https://video.twimg.com/fixture/\(identifier)/")! }
    var masterURL: URL { url("master.m3u8") }
    var videoURL: URL { url("video.m3u8?sig=fixture%2Bsignature") }
    private let offsetBFrames: Bool
    private let variableBFrames: Bool

    init(offsetBFrames: Bool = false, variableBFrames: Bool = false) throws {
        self.variableBFrames = variableBFrames
        self.offsetBFrames = offsetBFrames
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("DylanHLSFixture-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let videoCodec = offsetBFrames ? "avc1.64000c" : "avc1.42c00b"
        let master = """
        #EXTM3U
        #EXT-X-VERSION:7
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio",NAME="Tone",DEFAULT=YES,AUTOSELECT=YES,URI="audio.m3u8"
        #EXT-X-STREAM-INF:BANDWIDTH=50000,RESOLUTION=80x46,CODECS="avc1.42c00b,mp4a.40.2",AUDIO="audio"
        low.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=150000,RESOLUTION=160x90,CODECS="\(videoCodec),mp4a.40.2",AUDIO="audio"
        video.m3u8?sig=fixture%2Bsignature
        """
        HLSFixtureURLProtocol.register(.data(Data(master.utf8), status: 200,
                                            headers: ["Content-Type": "application/vnd.apple.mpegurl"]), for: masterURL)
        let names = variableBFrames ? HLSVariableFixtureMedia.names : (offsetBFrames ? HLSOffsetFixtureMedia.names : HLSFixtureMedia.names)
        for name in names {
            guard let data = mediaData(name) else { throw HLSVideoDownloadError.invalidFragment }
            let target = name == "video.m3u8" ? videoURL : url(name)
            HLSFixtureURLProtocol.register(.data(data, status: 200, headers: [
                "Content-Type": name.hasSuffix("m3u8") ? "application/vnd.apple.mpegurl" : "video/mp4"
            ]), for: target)
        }
    }

    func url(_ name: String) -> URL { URL(string: name, relativeTo: base)!.absoluteURL }

    private func mediaData(_ name: String) -> Data? {
        variableBFrames ? HLSVariableFixtureMedia.data(name) : (offsetBFrames ? HLSOffsetFixtureMedia.data(name) : HLSFixtureMedia.data(name))
    }

    func download(url: URL? = nil) async throws -> URL {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HLSFixtureURLProtocol.self]
        let candidate = MediaCandidate(url: url ?? masterURL, title: "Synthetic video", kind: .stream,
                                       sourcePageURL: URL(string: "https://x.com/fixture/status/123456789?private=not-forwarded"),
                                       mimeType: "application/vnd.apple.mpegurl")
        do {
            return try await HLSVideoDownload.download(candidate: candidate, directory: directory,
                                                       progress: { _, _ in }, configuration: configuration)
        } catch {
            // Record the original transfer failure before the caller's deferred
            // fixture cleanup can produce unrelated Foundation diagnostics.
            let stage: String
            if case HLSVideoDownloadError.incompleteMediaAtStage(let failedStage) = error {
                stage = failedStage
            } else {
                stage = String(reflecting: error)
            }
            let nativeError = error as NSError
            print("HLS_FIXTURE_DOWNLOAD_FAILURE fixtureOnly=true offsetBFrames=\(offsetBFrames) " +
                  "domain=\(nativeError.domain) code=\(nativeError.code) stage=\(stage) " +
                  "localizedDescription=\(nativeError.localizedDescription)")
            throw error
        }
    }

    func originalVideo() throws -> URL {
        // Keep the comparison input outside the engine's output directory so
        // cleanup assertions distinguish only the completed user-facing file.
        let path = directory.deletingLastPathComponent().appendingPathComponent(identifier + "-source.mp4")
        var data = Data()
        for name in ["video-init.mp4", "video-0.m4s", "video-1.m4s"] {
            data.append(try XCTUnwrap(mediaData(name)))
        }
        try data.write(to: path)
        return path
    }

    func originalAudio() throws -> URL {
        let path = directory.deletingLastPathComponent().appendingPathComponent(identifier + "-source-audio.mp4")
        var data = Data()
        for name in (variableBFrames ? ["audio-init.mp4"] + HLSVariableFixtureMedia.names.filter { $0.hasPrefix("audio-") && $0.hasSuffix(".m4s") }.sorted() : ["audio-init.mp4", "audio-0.m4s", "audio-1.m4s", "audio-2.m4s"]) {
            data.append(try XCTUnwrap(mediaData(name)))
        }
        try data.write(to: path)
        return path
    }

    func cleanup() {
        let paths = [
            directory,
            directory.deletingLastPathComponent().appendingPathComponent(identifier + "-source.mp4"),
            directory.deletingLastPathComponent().appendingPathComponent(identifier + "-source-audio.mp4")
        ]
        // Comparison sources are created only by tests that need them.
        for path in paths where FileManager.default.fileExists(atPath: path.path) {
            do {
                try FileManager.default.removeItem(at: path)
            } catch {
                XCTFail("Could not remove HLS fixture \(path.lastPathComponent): \(error.localizedDescription)")
            }
        }
        HLSFixtureURLProtocol.remove(identifier: identifier)
    }
}

final class HLSFixtureURLProtocol: URLProtocol {
    enum Response {
        case data(Data, status: Int, headers: [String: String])
        case ranged(Data)
        case redirect(URL)
        case stall(XCTestExpectation)
    }
    private static let lock = NSLock()
    private static var routes: [String: Response] = [:]
    private static var recorded: [URLRequest] = []

    static func register(_ response: Response, for url: URL) {
        lock.lock(); defer { lock.unlock() }
        routes[url.absoluteString] = response
    }

    static func requests(for identifier: String) -> [URLRequest] {
        lock.lock(); defer { lock.unlock() }
        return recorded.filter { $0.url?.absoluteString.contains(identifier) == true }
    }

    static func remove(identifier: String) {
        lock.lock(); defer { lock.unlock() }
        routes = routes.filter { !$0.key.contains(identifier) }
        recorded.removeAll { $0.url?.absoluteString.contains(identifier) == true }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock()
        Self.recorded.append(request)
        let route = request.url.flatMap { Self.routes[$0.absoluteString] }
        Self.lock.unlock()
        guard let url = request.url, let route else {
            client?.urlProtocol(self, didFailWithError: URLError(.fileDoesNotExist))
            return
        }
        switch route {
        case .ranged(let data):
            guard let raw = request.value(forHTTPHeaderField: "Range"), raw.hasPrefix("bytes="),
                  let separator = raw.dropFirst(6).firstIndex(of: "-"),
                  let start = Int(raw[raw.index(raw.startIndex, offsetBy: 6)..<separator]),
                  let end = Int(raw[raw.index(after: separator)...]), start >= 0, end >= start, end < data.count else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            let content = data.subdata(in: start..<(end + 1))
            let headers = ["Content-Type": "video/mp4", "Content-Length": String(content.count),
                           "Content-Range": "bytes \(start)-\(end)/\(data.count)"]
            let response = HTTPURLResponse(url: url, statusCode: 206, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: content)
            client?.urlProtocolDidFinishLoading(self)
        case .data(let data, let status, var headers):
            if headers["Content-Length"] == nil { headers["Content-Length"] = String(data.count) }
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            // Deliver multiple chunks to exercise incremental writing, rather
            // than only a one-callback happy path.
            var offset = 0
            while offset < data.count {
                let end = min(offset + 4096, data.count)
                client?.urlProtocol(self, didLoad: data.subdata(in: offset..<end))
                offset = end
            }
            client?.urlProtocolDidFinishLoading(self)
        case .redirect(let target):
            let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": target.absoluteString])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
        case .stall(let started):
            started.fulfill()
        }
    }
    override func stopLoading() {}
}

// Generated locally with ffmpeg from testsrc2 and a 440 Hz sine wave.
// H.264 baseline, 160x90, 12 fps, 2 seconds; AAC mono, 48 kHz.
private enum HLSFixtureMedia {
    private static let encoded: [String: String] = [
        "audio-0.m4s": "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",
        "audio-1.m4s": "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",
        "audio-2.m4s": "AAAAGHN0eXBtc2RoAAAAAG1zZGhtc2l4AAAANHNpZHgBAAAAAAAAAQAAu4AAAAAAAAF4AAAAAAAAAAAAAAAAAQAAAQcAAAMAgAAAAAAAAGRtb29mAAAAEG1maGQAAAAAAAAAAwAAAEx0cmFmAAAAHHRmaGQAAgA4AAAAAQAAAwAAAACbAgAAAAAAABR0ZmR0AQAAAAAAAAAAAXgAAAAAFHRydW4AAAABAAAAAQAAAGwAAACjbWRhdAFINClsMp6Ig6EhnxPtr2mV9d3MSSSSSSSRG9LkgCkjFYW49K8yedp89fclTV19TFCk15+eX2mat6Zq3pZxzaHGnGnGnGnGnGnGnGnGnGnGnGnGnGnGnGnFZtDimKzNMUxWaFtTFMhbhbUxTcLcLcLam4W4W4W4W4W4W1MU3C3C3C2puFuFuE0LZNwtwmhbhbhbhbhbhbJuFuHg",
        "audio-init.mp4": "AAAAHGZ0eXBpc281AAACAGlzbzVpc282bXA0MQAAAuFtb292AAAAbG12aGQAAAAAAAAAAAAAAAAAAAPoAAAAAAABAAABAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAACAAAB43RyYWsAAABcdGtoZAAAAAMAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAAAAAAQEAAAAAAQAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAACRlZHRzAAAAHGVsc3QAAAAAAAAAAQAAAAAAAAAAAAEAAAAAAVttZGlhAAAAIG1kaGQAAAAAAAAAAAAAAAAAALuAAAAAAFXEAAAAAAAtaGRscgAAAAAAAAAAc291bgAAAAAAAAAAAAAAAFNvdW5kSGFuZGxlcgAAAAEGbWluZgAAABBzbWhkAAAAAAAAAAAAAAAkZGluZgAAABxkcmVmAAAAAAAAAAEAAAAMdXJsIAAAAAEAAADKc3RibAAAAH5zdHNkAAAAAAAAAAEAAABubXA0YQAAAAAAAAABAAAAAAAAAAAAAQAQAAAAALuAAAAAAAA2ZXNkcwAAAAADgICAJQABAASAgIAXQBUAAAAAALuAAAC7gAWAgIAFEYhW5QAGgICAAQIAAAAUYnRydAAAAAAAALuAAAC7gAAAABBzdHRzAAAAAAAAAAAAAAAQc3RzYwAAAAAAAAAAAAAAFHN0c3oAAAAAAAAAAAAAAAAAAAAQc3RjbwAAAAAAAAAAAAAAKG12ZXgAAAAgdHJleAAAAAAAAAABAAAAAQAAAAAAAAAAAAAAAAAAAGJ1ZHRhAAAAWm1ldGEAAAAAAAAAIWhkbHIAAAAAAAAAAG1kaXJhcHBsAAAAAAAAAAAAAAAALWlsc3QAAAAlqXRvbwAAAB1kYXRhAAAAAQAAAABMYXZmNjAuMTYuMTAw",
        "audio.m3u8": "I0VYVE0zVQojRVhULVgtVkVSU0lPTjo3CiNFWFQtWC1UQVJHRVREVVJBVElPTjoxCiNFWFQtWC1NRURJQS1TRVFVRU5DRTowCiNFWFQtWC1QTEFZTElTVC1UWVBFOlZPRAojRVhULVgtTUFQOlVSST0iYXVkaW8taW5pdC5tcDQiCiNFWFRJTkY6MS4wMDI2NjcsCmF1ZGlvLTAubTRzCiNFWFRJTkY6MS4wMDI2NjcsCmF1ZGlvLTEubTRzCiNFWFRJTkY6MC4wMjEzMzMsCmF1ZGlvLTIubTRzCiNFWFQtWC1FTkRMSVNUCg==",
        "video-0.m4s": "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",
        "video-1.m4s": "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",
        "video-init.mp4": "AAAAHGZ0eXBpc281AAACAGlzbzVpc282bXA0MQAAAyBtb292AAAAbG12aGQAAAAAAAAAAAAAAAAAAAPoAAAAAAABAAABAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAACAAACInRyYWsAAABcdGtoZAAAAAMAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAEAAAAAAoAAAAFoAAAAAACRlZHRzAAAAHGVsc3QAAAAAAAAAAQAAAAAAAAAAAAEAAAAAAZptZGlhAAAAIG1kaGQAAAAAAAAAAAAAAAAAADAAAAAAAFXEAAAAAAAtaGRscgAAAAAAAAAAdmlkZQAAAAAAAAAAAAAAAFZpZGVvSGFuZGxlcgAAAAFFbWluZgAAABR2bWhkAAAAAQAAAAAAAAAAAAAAJGRpbmYAAAAcZHJlZgAAAAAAAAABAAAADHVybCAAAAABAAABBXN0YmwAAAC5c3RzZAAAAAAAAAABAAAAqWF2YzEAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAAAAoABaAEgAAABIAAAAAAAAAAEVTGF2YzYwLjMxLjEwMiBsaWJ4MjY0AAAAAAAAAAAAAAAY//8AAAAvYXZjQwFCwAz/4QAYZ0LADNkCjfkwEQAAAwABAAADABgPFCpIAQAEaMuMsgAAABBwYXNwAAAAAQAAAAEAAAAUYnRydAAAAAAAAYagAAGGoAAAABBzdHRzAAAAAAAAAAAAAAAQc3RzYwAAAAAAAAAAAAAAFHN0c3oAAAAAAAAAAAAAAAAAAAAQc3RjbwAAAAAAAAAAAAAAKG12ZXgAAAAgdHJleAAAAAAAAAABAAAAAQAAAAAAAAAAAAAAAAAAAGJ1ZHRhAAAAWm1ldGEAAAAAAAAAIWhkbHIAAAAAAAAAAG1kaXJhcHBsAAAAAAAAAAAAAAAALWlsc3QAAAAlqXRvbwAAAB1kYXRhAAAAAQAAAABMYXZmNjAuMTYuMTAw",
        "video.m3u8": "I0VYVE0zVQojRVhULVgtVkVSU0lPTjo3CiNFWFQtWC1UQVJHRVREVVJBVElPTjoxCiNFWFQtWC1NRURJQS1TRVFVRU5DRTowCiNFWFQtWC1QTEFZTElTVC1UWVBFOlZPRAojRVhULVgtTUFQOlVSST0idmlkZW8taW5pdC5tcDQiCiNFWFRJTkY6MS4wMDAwMDAsCnZpZGVvLTAubTRzCiNFWFRJTkY6MS4wMDAwMDAsCnZpZGVvLTEubTRzCiNFWFQtWC1FTkRMSVNUCg==",
    ]
    static var names: [String] { Array(encoded.keys).sorted() }
    static func data(_ name: String) -> Data? { encoded[name].flatMap { Data(base64Encoded: $0) } }
}

// Generated locally from FFmpeg testsrc2 and a sine wave; no user video.
// H.264 High with two B frames, 160x90, 30000/1001 fps, 60 frames;
// separate 48 kHz AAC, output_ts_offset=7.25, one-second fMP4 HLS segments.
// The absolute presentation origin and AAC encoder trims are intentional.
private enum HLSOffsetFixtureMedia {
    private static let encoded: [String: String] = [
        "audio-0.m4s": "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",
        "audio-1.m4s": "AAAAGHN0eXBtc2RoAAAAAG1zZGhtc2l4AAAANHNpZHgBAAAAAAAAAQAAu4AAAAAAAAC8AAAAAAAAAAAAAAAAAQAAIG8AALwAgAAAAAAAASBtb29mAAAAEG1maGQAAAAAAAAAAgAAAQh0cmFmAAAAHHRmaGQAAgA4AAAAAQAABAAAAACdAgAAAAAAABR0ZmR0AQAAAAAAAAAAALwAAAAA0HRydW4AAAIBAAAALwAAASgAAACdAAAAwAAAAIkAAACMAAAAygAAAMQAAACuAAAAxAAAAJoAAACWAAAAtwAAAK4AAACUAAAArwAAAKEAAACXAAAAyQAAAK8AAACsAAAApgAAANEAAACfAAAAsgAAAJYAAAC9AAAApAAAALUAAAC2AAAAigAAAKEAAADBAAAApwAAAJ4AAACvAAAAuAAAAJgAAADEAAAAlgAAANIAAACPAAAAogAAAKYAAADMAAAAngAAALsAAACfAAAAgAAAH09tZGF0AOQ1LOyURoWHoVHoUDphDoX5r/X/t/v/z5ziZxMvc1Wso/roySsI3NhDaSXK7Yf4RosSqDuHbN7qk6DEs8uyqiqgUDIZ5YqQYWJYGbSZl0csuo5QMD9qMBlM+1LhWy+Jfw45akvT083uHYNAJUiWgQ1XwqYNcAQFAC6ER3ieJcxJFNI5raTcHZxcatwTF9PnNrdVl2r7hDfrXc1E+ADoNSzsZEMNSaFT6FR6J71+3/7f5/2+E4X3a5WpMm0p+JVTLZMqhbWKrSy6oqN6E1UWL0/QatPC7PM82qiTrkmk0YaJAmY5DglDmhqUTNptZ5Dpjpgmad6K9HNoSqB6liuipFao37AbiY4UtPHWI6YGZnmmOiuFPffsqMJTuKTxSnUy5c5lNTiK5sRxq0L3xRK4tNTxmmUUi4MFqCmkU1vnfDUympu83ADN1a1nmmk1JBbQnbFLbrlU6xsmFTSwHADgNSzsVGaFB6Ew6FQ6Eg6h89/x/6f7f+0b9qxqLyuObyARFUmUiih6z8NEZGcsSZ79o3BAT4xsdhNKG9JNhTupK+tiQ4deBi31bW30QCAmSV7hrKGcRLG8p097Bn8R2SZ8LPd59t3Rxj537IPDy8faLI8Pcz9i3L4vvXbHMtcRUcZJAwOzjzwcAN41KM0tDAdCwdIodS/a/9f/p+v/n8efn8PWq4uRZUBm6srM1VsA5V9zMg805m66RUPoeoneVULsuMvZ+1m8d+3eoGRkZGSgsLbZ27SQluzCy6tbIa2m4/Qt1mRwxSvokpw24Z0fty6+c3I575Hu+4YIOlSIzICQLoH+xhONN7pJYDU3w01fidTXNbgA4jUs8GQsBYuhgSl0LBMWiUWifx7f2//i/5/317OOeMprfnaQ/U3vjvrbxIpgPMgHzlN82I/3bv+nW8OrtMK5lN0J7GPrKu0GAsiGgWxpwMDAwNDNU6YzPWDITzDkEIilU6wyKSxZx1glIsPyeXam2FbgC+QUQ98s0dSzmLMaEwRoQxEzbdD6KYcqeudISEl3mk6rXLo5Xx4fpiLjUyJMWDPF753fTxRjpz47vIAhBKz3jkuXJbL30nGFYrvJ8dFQXcWxdGBwtsBwAOI1LOj1foVFoVC939v/T/T/fyXbd650l1NpV5dVVa3H/N1Bo3bz9f1U6aF8dfsqM6o690E8dX0L/L/l0N+pfmvk29yyygQ9H77mZd7lAVCgfvpTcuPlcvJdelet4906lU07CxwqdxHPh1T0oMRNyW5W6dfClOFRiNp1NlTTN7TmZvl36quGeUlssOVspScuLqkmkp1yJsiKggtQEIqcaq5qZuOY5c5CDbYUbiU00kCbXCKi2bq44uRRcI0kHClrRUypLgDkNSzpBg6FV6Ig6IQvtX2//i/z/v1TyJLyb87zh+bVbd1NzCmDY3GrU7YNGKkSACRrvBW5X3VJ6iEhP9Z+U/rIT9ZqBISEw7IcDNMpZhJzmoS9NPRmCaIiYJF2+I9UjQYk+kJ55mOixSLmma5I4Y6aGyllzVXUplyucLuesvh1SqbWhJKRV0xEUTVavlbVqbQYatYUxdVPGsXysTYuwDTFizigRGdai6o4SotO7gDkNSztFUaFB6JBaEgvVf9P/Hx/+l6dVyacJvWXtdbsf9XUUzYxHRUBkqvdrG8h5D/85AGnMzOu+u/z+z39nvvtvgCYjIyOAi8gKUldiveyGLRCiYlFcKSkcGPONZMFBHyOeJKSpOp26jByTdXz3xdN7LLm57eNo+nu76Wu85ndXYhNorFqRcxMXHOJRbbdTTNLHDi4pqLWjq5bunoRYYN+veZuB3PL+KrDB6Bd8X9JVzNcXgGTPTe1+EybXZjGbyWtRhwA4jUs6PUWhUehMehUejEOifbn9P/w/z/75TpV11hvrJT+YolSqk32CcSOoMbA72XakiYCCtSvmixQwuBgf0Mj8j1mLugYGBgfwPpP2NG6ZMseHa9GwWA0VUOVyOFa83Dqm01NX1s8+mp6Em03NoqKZcAgBa1Z7G3dGULXT7C+ze+r+zDKSnFWnGumuW4itIhNyEkMhJzQLIDgAOI1LOxEUw9CwtIwdCodKotC+1/9P+n+n+/nnzrxxTjnVxUj+pVUpV1GKDCs4vM0q/UAZvf8rM6q6/0A8yig0S8auPpOTelvk00walSznjySab4Yeg0amQHDzKl4yoUTIu6tq0sYmqheQiXAn0sQAiwQqlUTMO60q4MENIGTkJBQpakJ41fHHGO4rttwSWu45puqHAuuAOQ1LO0NEo9Cp9M8c/p//Z/6/7+db6mZxTWWuoBxhhRVVMShsXi6K01BaaQ2KJ2/TMELkjaSrQ2GiSbydfbThT246qXR2dpJhSSHOvGtpZgpeCZ5RQ0BH3uCoLVwHXwmkmrmKPuH4r1X6u+PQ4Eqcsz0c+w869tTbotMaSRc90nq7pze0cXTxxMdNtxddHF1xF5pVX5RTdctt8btCLnmHNzvdz1Y7uNxNXmopw5zY4GaxalU64hwAOI1LOxUWpNEp9CItG/Nf6/6/j/1dVqt3rO/aIXuj+qYl0d3kocbdIsTlgUimSNrLBy+Vr7ZYgKndTXr7qcErpfLITd1SRASuDhLDRX7zdvkah0XdusfuYa7/itC9mK7eONvptcK7SrquUxyKEptu6Oqi55prlqcJRBSmk0XVMyskjnBdTS3Awm5mCMRVTc9scuPR1LvfFd75yLg5uFxE4p75mlkZVL9KVvk75uAAN41LOkFDoUFokLqH29fp/6f4/9r4q53rTGl1UgFVloVuJiUMo8GnMcKbkZ7/o/BgScNWxRPQ5J9M/bfzn+r6YWzvXtWfXNaBnvXrxYteqpLjfLgQckLZ/uJ+SP/9Nu4ZRU5eDnXOvfGO65KfhZ9ZhWlpc7sxdkpOgwqP/s7d61a3vfXFUrXempW1vcexPbW8Sl2fADmNSztHQqHQqHQoHQsHQqPTOef4//b/T/m7+NbrNTWXKlH45azLnNxNyUGzH7gkOGWWJRAIJWJPTdAzecQBiXq9Oz+8uyeWc55UFBSWJWGiWfs+NWyyDQIlhfosFB3B3yw6DCoF2miprRUPJGikLQmvIn9KZ87zy6awbfYm3CpT0xnN2t7naBtPGqFSIFVaEFVfExlFNotrG3CoutVOXDq5Wi+mY6nK46261+F4vgA3DUs7R0KC0Sm079r/+P+3/l/p7Jpu98WzUySA4pUyVKTED89+9WnDZWwQjZalcGdwdB71VpBmk0SeHb4atGqaSZ0dJEFhQaHSqihkndhodBg2FRCtJKBgUFBS0a0eKkLwrvvCxFpF26h7T+P791z1ChD95y2hFzqVcOuKDTTgddRY7OLiVKFXPCF1FKcjbdzzCmrm2Iu+FKcIm73fImuXADoNSzwVmaFhaJQ6Fg6NQ6Z71/b/p/P/lxr19a8TWRpdVb8yFVCskyAtnEmF3O2bjcRyyQEOfCNjVSUQkZSxUaplLsaVEp0c3Z2rYGhCSu8WdnAjJq83NDcg5gDq7OD3DYlBSufkLhfJAheFidhlfsJJQoABYjcixvnNNB3u574OHvm00LIQvK9ECiziRYnQ4IxrKvTE1wA5DUs8FZ+iYKEUeiQOifaf2/9Pv/+krjrKjc6FSMj9pu1Ve6pAubPL1OZIyOy1hkSTQ7VDD1Aa4FpYbCTqLGhTwQ520xfB3LC2sRuclkayptpZSs1C7w1pzywbrBkPI6BA5Fj/DkjTI0Xky7iDepX5FOUMGg2nJABiYxcJD2MPbcbkO1BtmoqU3MGqM9j43Odd7Pwe6UeIdl73vnrnVoej1vce3EXXPf7e1LnnNuF8ia6Kduto41KvfyzUFoKcr3SIn94345SyLgA4DUs7FSGhVGhMehfnf7f/T9//vrNS+71GWvdXVRAEypMVe6BjpxO0NcEN7zif77Vzz7I45TiyfOeWeWbO7MYeDCyTZuWBwSEHqzYwTWOJQ0MSQQF0uGD7UXoQZZ9NbSr13o79hWfOyzHw5t09WGD5PSRaJXHNYW1cWwlGnDioREwnjBpFrQUpOpFpRbEauZgmy9uQvgZSiEGpIpLYaTRhxcM95T3O7NaFJLUrIscANo1LO0dCwtEg9Co9EQdG/i//H/0/9v9vxz4/DdcbdIVIHUSmZdF7wH5GigLLaq3dwbYu/G3r178d42NVMKcPVpokoqmFhYUFHSWBYQCgwlQYC4UXYKOlUBeCKigCJclJ0GApoCi4SF1BU1IVs0DQoiCoBigraxBuN89z8n9zSdzPPafLssSPOIpa+dD2WjgiLm44t309cKu4qu2+QvNu9pGGzyjNsIjrv67uADkNSzQVFqbQqPQqPTPfP2//s/9f8/eVrmLuZGsTLbfsXm0TEDY3GrugsGplF96c3sdvlq/3SngtEpMzotJlKE7IElSpxKAiy3wkJCThz02skoUYK9Fu8R3+DjhPjeecbzqmXgbjddqDPlnm5VZrFU5urn029LgW2jUyE23EXy3Gi0TPOqYKQnjfNPOriHZ5qrtFMJuNTblUkIt0ORd7OLKONWY4W4A4DUs7RUmhVKD0L5r9v/w9v/043prF8y1ibrW4AuYqUlKHcPp0BjqjddTmoScs3QzwArfzdSm2nu113104dfKm6muy2kmI0vcCUpQW0yAryO28Dg4CLSAmtODd53ATQm9b1PPBXmEDpNxRWkGOczEIMJq964vGY+/Gwu1oBbMq5cWy2Guc0yimK1xbiL6ZjF15ydFxE5rBF5TmRTNauMRFcrleahdVyKcjne0ROT0xmrTtspSLUu5MWpgsq4qwXW7Lb40Hgnm1x4VeuvkFDHz4ADeNSzsVEqbRGfQiLRv0v+3/0/X/z1w4rm9c9bu75jnSAqZKtWAKW2uwOewNFsvhKM/09CrrLSIVl2d2fVty23WXAYGRAwPYaOP0EBI2i2PQIowMwdAwcXmqitL9TpRLFaxGipIQRz6aYQUUqrqdviVrLqoXU1YdSavaSWo4ISrXgxztapw3vSXCtoxh3Lbl2EMtnlK1yIsRPmlW/vnwADgNSztBQ6FR6JBqPSCHQvy/v/9P+f+rzq6vxd3mq63lP+1KKRUx4gmLUry2H/VBuw1vs7zrbejFcQiqfT1fXjL1aZ6okn0oKAgzrCpVNE9SCgo8C3BhZYdL0quUmZZ14wSmiH1K9kZKU40vxpm+m3VMVrV543T0b6A5XPFCLPE95TOez/2D38Cpe7bePwNY2v10rtRkWptGpjjiYhy4sV0V4yitU6K6Kjig+/lV1vSCpwA4DUs7HQ6j0KC0Sj0Kj0z9p/T/8P9P+vx3x1WXGLXvVQDIubvcomRQ7V7yWVqGzEbxFpoAXGF+zcdmZ0km1TatGE0k0iPM8wzS6CHdC0tmbNqiA3Nxo5SRmyosngfZnXctVRVd6zsZMHVZbh4NTQ5buK1zQlBCSS1VdMFWkiORwFxpNRiK4xxKVNXmuQcEzeaRNHlF3wA6jUszRQuhU+iQWid7/j/0/x/n73Lq+brVLRgPomIyUyCeqdd0RiUisukriyuGTyq/kZyx3Y7uu3rr12s9NePczmTOhTEbxUD3kxGZk06OZHadbOA3uZLZNeyBQYdRTU0Kgu/+N71YvJym8z3XOWUp/Dm+M9JZZhmvyS3VKuExNSirpypBbV9nFxK1aLzrxxfS5Ui+mm26mARuoqOJXDMnDM25VyLuLcJ6aYYOXCjVClFhluNP241smqeE/AA3jUs7JRGhQWjUWhUehEWiEL/x9fp/+H4/+2cZ1ivO6tXXNSAUUishzZg4x5+NMhccPfz+s7qL5UX3A71O5brN/ZdzSyL4vi8lI7lnWcCp968GXiRL79eDM/KLcJ8MvdsfGDsPxNyi+NnS+QCTYvnZSgHVuZaYqU8qE3vigcLHLny3WBUQio0OGpm8xO61XIXu2KulIPNZdBQvGKc/ZmwSkneLgDiNSztHQqPQqPQoPQmLRCF+Z/f/4/0/87urm9LSrlKf1VCVijnSqDxMaRbilNma0iFij+hv0rgcE5S5LPnlLOMSzmiws6wMVXLcttmTxVEsVXDDqKVQNxz1IpPCodIOcOgJ3lpipTQ0NKAcYyyim4I01c27kFuFNwAjiXXdMopMRU26EIzXbxWOFQrHPkdlEhhB7ktH/fPWrU+eep/elapRvj9kytVFMpCN9HQ/BdnGHas03AA4jUs7KVeiU2hMWhMOhfnn9P/w/3/36jgvLbrVo71R/yVVt5WlUNHa1VmyrNkvo5tS2PifX/0HmUUqok41TSTyTSTCktCzCg0O1VBpRA5mJTByMzGIxE5Wic9ajqlj7evt70N1GsfGlLSkzx6InFyRJExtyOd0U6TMjdK4tx0oLcOLcLzQ6OcnTQpBTdSQmphPF3I59m4l285w6ePKiuRd1QHVNlWBIjr8VtPa9F+/pcuXA9ZXgDmNSzpHQmPRGLQmPTPev2//s/9/88NaVXCs85My35VZS1XlVe7BmHSTTBoxp5D99cveFuLqyqjtIG1t/Vv+N8m0NoY2SRA3U/VifJgbOygDaRRd2qyJEiegjfOzmxeF8a/X8H7+azC4p2YIM4lWUs5TUkqn32rDh2L0537PvL6tdTWgopwSPZ04ADoNSzs+BaFR6JA6Jg6FQ6ZzX9//p8f/uzU4k9cXecZWofm7wzm9ZWpkoKesGJUbkbgrLwLkHlfIQzK9AVJU2893O33V0258rMDIyMgKUlM9SwJGBoqc+rW9hGRornF4ER0y4NELwIdIOuhKSU/AXIT3navwvPfVlKvs1OeN8X8ZgX3ItN782Ck6DDJv/ZBjaEwTcxqSOSpTnV1JhPx8NVwANw1LO0FboTFo38b+f/r+P/mXntUrV5M4VVVrFGmKgeaUEk7oRsDG7FP/nI//lrpfshbEIshcrMrMpYsuGL4NFRaLKxh0qI2WLIIhiZFnWBi2Gg0lM0ve8FKUD32ssXe0RvvRbd7SZvwqO5Gp1JFsIzPTEUp22RBxnYanFjabRKp3EhEzUW0lO61xvEZcrK7/dwl4o6pt4zHRjdT3TVEYvfGe5V8uaLzcS6eOKTcJ2ipIb81LVrDgznO117cv9N2/ADeNSzo9haFV6JQ6N/D9v/p/v/1358a6ppWueqiQDN2qKRkqqgzTxUueWxG4nmDglUvzPvKHA2F/mpZZfucsaOUzLvSNFpOWuio4136lGp5c68v7tQ1CW0tJgpktFsYljnnM4uCYWIQQkOBSTPKJUuIuSEXFlTSEGFoN1BF54qTUitc+Ga0i4qsGE0sRTKam03yxE3Mxmr4yLGrqpB3crvBciiOWs3wAOg1LOx0Oo9EYdGotCo9EgdG57/j/6f8/7+Zz1xmTPbbOubx90lGsyVdUULaxWDUy6oqN4s7qzDg5Ml7RVpHmkZ8cJpOvDww0STK0jOl3yamHapEzJAnTlY5bSKnvHoTMM8k+Tt2gqDknxWaXi0hFLRbDfGImON0jXZjw1fGEUw1XKYiuXXGa5bjnfZ5rL5W2mpLq/X20yoqfGrsnY8A4jUs7R0Sj0Ki0Kj0TB0b83/2/4/f/16xZxVZq6tmn82zLii8gHGvbzC5qVz0bItw4IKUAnNHMLU204X1410lfWxUklcz0uw0xeV5KBgZHFLsPB2tMiKHpJXmQyiSl1MSDnfBu5KE17fEFxDha4+CCq52JOrlsKKsjUyiJ43lHdV8dWquBN9O/CXbNommc8uM748uM3WuLi6fOwm44VqpM1f7+GlwQQgIE149zV28AN41LO0dCY9Ch9CotCIdC+2/2//b7//N+cvvyU0lWj/3VZqqSkVlBlLgqhHcApd6+6UZdINYlU2kgr99l1ltlwEZZwoHF8GQkyLBuZASk1ylfasWQdpuZGNiDB3S2nF7iG6JkVjg50fxPX9QzapOeRf6mZh+yLr+6/lw44S3/LtrY+P/Ed/fezeN+jrnr7EGGRynRo1vez7YHoe/kW5075ZMro4P/43GLheaXGg2JstU8XC8exFlOADkNSzsVFGbRILQqPRKHRvtv9v/H+n+/V11tK1rmybnOp4fteVKSqAcUaH1hbdBvJc92cq6g1dphXlCKoq2aZ5blhRjenJj03VDNF/nLDyUtx1Z5LyylMcm9sFKj0UZr631YtZH+oy3Jynan1QsJ5U5qWGRHnFJ6+dnPuzGE22m+Uxnjrmu81MuHGAimUpoPNaEpCU9V7vgAOQ1LPBGYrdCYtG+2ft/6f7f5+sfG8zhJUkpu2ay8Jj+KBiutllxLL+F5RhsyI/Ie81MujiJLJKtc6tnadEk0iVGKCgtJAwM76BQEGApAH0ClSDA0VCqANSPvGYQsQD7rpSnZuN686WmtJJrxqe5CBaFUp62inQA58O5FRMTqk87XGWLrixa1zN1xrFTThvt82i4F9nnCsWmFYMM0xFpxGmr5cZnj0TFX0pzjfnqxmmGEppHZy2vpu7xXXw8XA0NL1Hs+ADiNSzsVGaIw6Ew6EzaIQ6N+a/t/x/p/5VxWlVrOMqa2P6qilLrFJQdxessTtd02mYlq4mUtptj/0F1CVPdjXjhjh14Uv9ZKlQkJ+siTnHgm0SUu55HLe9C7oa17abi7f73Y4vVm5nNNoeg/fKccJONm0aQ/aNJP+gje1Ec1qUpk2r6VeL//U7aVf6KKqkeE8snQnePTgDmNSztJV6FR6FQvT+//p9//z3nXWb1YupeWqbvdqjH7KUFO4dOcZXulGes8jykH8wNWN8DI7r+Vlt++y04MhtvA7Tc3vJilJQMgIHW3SB2mQEsKTWs5xbFkKFBL3XuUPCgloeAIqPbKSiFeeMa7klVdp13U1P8cSYYCDfhuBqZrkaQiUpucFsqubYRE5Z81JvkVXLzXfSmJwg5rpE4qOKE8+Uxt4Zmq1zdccPPoyXNudk7iLe7hVVd8KrmW4FITQIuPnrNua7i03VCsouNHNKUOADeNSzsVFKLRGHRmLQoPRKHRv0r+//x/t/1041WLiZrC4A3UqlXUlYAoXOka3ZT5mKRD97WpHzsNYQliyfPqzyqyzuAzJEiBy7Cx9DR3eJ85jAWNRgYERxM5Wz0XBr4VFxnd1G3jc2W9fUa8MLleA0Ev2oTWmkt7rK/v9HGvTIdW+GbFFFg/2FvCKBCO5N8AOA1Kah2HAdEotEwtCwdMYdC9/f+n/0/9v9/atXc9ca7u5rm9P+vfUq6qVvqqvdDoXpNNeZd1Fpbnu3sXh+cS3Bx5EslfCLpRohetKWS2MxybRAaueaslg3zVM27JfLhYl1qQo9DoEUIvkL1G/Ccx32lc8IILjhPCiektB6VOcqrA1ENo2HHMnBb3ITDRrqMJhALhYI5Dvea2ivSrDuvPFeAAOQ1LO0dEotEgtCo9CYdI+z+n/1/6/7/e/fznWTjcXKqP5uXjKkqVlqGxeLmlqitNG82sPVFoCjy8js1Pb+7tJNJMLO2rGTW8ws7SU1zyLXS7KzxVSKDxIJWeBEgc71NhCikQrmBPC1TBQYaIfoZJJMfPVUtpBJ5ry6n0cK7f8Sx6ud/WXY4Wc2Ec0xPOtxd9Mx3Vw4+FKqCYi52pPZy1dtN48spwADiNSzsZEqbQqfQoLQiHQvl/b/x+v/yji8qpEupWs3qP7CZKpTdDjbpGBQGjtcsufuDXWidyH+MXMRUvTbr36+U3dTXe99wnkN1oqF8DdS3SLHv2hPa3BYlLfqaLu3CfbfqqorDoxn7zm1e7ZL4WyAuUdBxj6p5J27kVEK96EcUVGZ5pqLYcuc8qxccr3xZK4I25Z8ZrVO6ZrR3VwqNTScRlPOO6tc98Zqu3cdV1XhE2ikXVzmcMfrxtd8O71lnnYYSrW9TLRpG04QVOADgNSzsVFMEzaEzaERaN+k/p/9P8f+qV7by7l41u6bMkA1Va2b0oJF0opuSR7AZ9vx39uk4Ct1Q1qcWEvf2XWWnFhYYGQDINGBnpXiV4FPckvEi9cY/u3BmzFrTIOKudo6dPqiNq1nGdgyKehLCWwVFOLY2737T+iNNLT7kqWRnrK1ydbl9n5bV+DClMEP3xh4Z3t5PiVXWMKLHbB7+AN41LO0VRoVHoVFo3vz/f/8P/L/Pxl63qsvNZwZrmTEIEhiVBZP478kOGVWZsBomUGdSdA8rqmyJaNNHTq6bM6Kp1nl0SzrCo8GgzLOKXoKVACCIpehwJHCxJQCHelIoQiHBoQWGgeLL5IIitXG4nnk7qFCdToT6WS3C1hrlSCYJtKajC7c3MIuqmm0U744cRq80lw6uVsZOM0i+Exhy5orhTNdDwLE91Xc7bp9vDYcF5RbIWIoRc9yL4ADkNSzo5T6JRaFR6ExaIQvff9P+37/+XV70m71x3LmNypj9aViVu5Wxo7ZrihrqkEzYUWqde47/0arbz8pCdE6J+U6J0T85mOJQk55v69ok8EQJdM5BsKSk13NHXGk3yPRjgWlFuxFJQjKLUsAWpNz1XIbAXaak1anFXFRckXXOSJEi4yipxC81N3ThQWtFoXT3za10GURi06/b6sYlRwEKNSzQhIax765/7f4+9N+1Xty88yIQH8hAgUjl9gUW1METit85MDUBVXss3X5Em+xDXYl21MppRKvBeq4CS0NL6hSVyKTV31PTBZHULI6gZXIpK5FIOA6hZHULIwFJXIpK5FIOR1CyOoWR5JK5FJXIzZ0ahZHULY5UsSKSvRw4",
        "audio-2.m4s": "AAAAGHN0eXBtc2RoAAAAAG1zZGhtc2l4AAAANHNpZHgBAAAAAAAAAQAAu4AAAAAAAAF4AAAAAAAAAAAAAAAAAQAAAP0AAANggAAAAAAAAGRtb29mAAAAEG1maGQAAAAAAAAAAwAAAEx0cmFmAAAAHHRmaGQAAgA4AAAAAQAAA2AAAACRAgAAAAAAABR0ZmR0AQAAAAAAAAAAAXgAAAAAFHRydW4AAAABAAAAAQAAAGwAAACZbWRhdAEqNSzUlkaFia58+c9+pfHPtzVt68fFNeoD5SWiEEBv3DHlpzNhetfbnf9du0teWvG4aP3ngmcL2LV9I41ArI55MKmIkM1SS2sxeppiSm7V13CxCxS+G7Pw7rJsLKML6MKZ5NeXb13auu4WIWIWvowpiSmJKYkxtqxtqmrWatZq1mwvowvowpnkpiSm6TG2rHg=",
        "audio-init.mp4": "AAAAHGZ0eXBpc281AAACAGlzbzVpc282bXA0MQAAAu1tb292AAAAbG12aGQAAAAAAAAAAAAAAAAAAAPoAAAAAAABAAABAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAACAAAB73RyYWsAAABcdGtoZAAAAAMAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAAAAAAQEAAAAAAQAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAADBlZHRzAAAAKGVsc3QAAAAAAAAAAgAAHDz/////AAEAAAAAAAAAAAAAAAEAAAAAAVttZGlhAAAAIG1kaGQAAAAAAAAAAAAAAAAAALuAAAAAAFXEAAAAAAAtaGRscgAAAAAAAAAAc291bgAAAAAAAAAAAAAAAFNvdW5kSGFuZGxlcgAAAAEGbWluZgAAABBzbWhkAAAAAAAAAAAAAAAkZGluZgAAABxkcmVmAAAAAAAAAAEAAAAMdXJsIAAAAAEAAADKc3RibAAAAH5zdHNkAAAAAAAAAAEAAABubXA0YQAAAAAAAAABAAAAAAAAAAAAAQAQAAAAALuAAAAAAAA2ZXNkcwAAAAADgICAJQABAASAgIAXQBUAAAAAAPoAAAD6AAWAgIAFEYhW5QAGgICAAQIAAAAUYnRydAAAAAAAAPoAAAD6AAAAABBzdHRzAAAAAAAAAAAAAAAQc3RzYwAAAAAAAAAAAAAAFHN0c3oAAAAAAAAAAAAAAAAAAAAQc3RjbwAAAAAAAAAAAAAAKG12ZXgAAAAgdHJleAAAAAAAAAABAAAAAQAAAAAAAAAAAAAAAAAAAGJ1ZHRhAAAAWm1ldGEAAAAAAAAAIWhkbHIAAAAAAAAAAG1kaXJhcHBsAAAAAAAAAAAAAAAALWlsc3QAAAAlqXRvbwAAAB1kYXRhAAAAAQAAAABMYXZmNjAuMTYuMTAw",
        "audio.m3u8": "I0VYVE0zVQojRVhULVgtVkVSU0lPTjo3CiNFWFQtWC1UQVJHRVREVVJBVElPTjoxCiNFWFQtWC1NRURJQS1TRVFVRU5DRTowCiNFWFQtWC1QTEFZTElTVC1UWVBFOlZPRAojRVhULVgtTUFQOlVSST0iYXVkaW8taW5pdC5tcDQiCiNFWFRJTkY6MS4wMDI2NjcsCmF1ZGlvLTAubTRzCiNFWFRJTkY6MS4wMDI2NjcsCmF1ZGlvLTEubTRzCiNFWFRJTkY6MC4wMjEzMzMsCmF1ZGlvLTIubTRzCiNFWFQtWC1FTkRMSVNUCg==",
        "video-0.m4s": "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",
        "video-1.m4s": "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",
        "video-init.mp4": "AAAAHGZ0eXBpc281AAACAGlzbzVpc282bXA0MQAAAx5tb292AAAAbG12aGQAAAAAAAAAAAAAAAAAAAPoAAAAAAABAAABAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAACAAACIHRyYWsAAABcdGtoZAAAAAMAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAEAAAAAAoAAAAFoAAAAAADBlZHRzAAAAKGVsc3QAAAAAAAAAAgAAHFL/////AAEAAAAAAAAAAAfSAAEAAAAAAYxtZGlhAAAAIG1kaGQAAAAAAAAAAAAAAAAAAHUwAAAAAFXEAAAAAAAtaGRscgAAAAAAAAAAdmlkZQAAAAAAAAAAAAAAAFZpZGVvSGFuZGxlcgAAAAE3bWluZgAAABR2bWhkAAAAAQAAAAAAAAAAAAAAJGRpbmYAAAAcZHJlZgAAAAAAAAABAAAADHVybCAAAAABAAAA93N0YmwAAACrc3RzZAAAAAAAAAABAAAAm2F2YzEAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAAAAoABaAEgAAABIAAAAAAAAAAEVTGF2YzYwLjMxLjEwMiBsaWJ4MjY0AAAAAAAAAAAAAAAY//8AAAA1YXZjQwFkAAv/4QAYZ2QAC6zZQo35MBEAAAMD6QAA6mAPFCmWAQAGaOviSyLA/fj4AAAAABBwYXNwAAAAAQAAAAEAAAAQc3R0cwAAAAAAAAAAAAAAEHN0c2MAAAAAAAAAAAAAABRzdHN6AAAAAAAAAAAAAAAAAAAAEHN0Y28AAAAAAAAAAAAAAChtdmV4AAAAIHRyZXgAAAAAAAAAAQAAAAEAAAAAAAAAAAAAAAAAAABidWR0YQAAAFptZXRhAAAAAAAAACFoZGxyAAAAAAAAAABtZGlyYXBwbAAAAAAAAAAAAAAAAC1pbHN0AAAAJal0b28AAAAdZGF0YQAAAAEAAAAATGF2ZjYwLjE2LjEwMA==",
        "video.m3u8": "I0VYVE0zVQojRVhULVgtVkVSU0lPTjo3CiNFWFQtWC1UQVJHRVREVVJBVElPTjoxCiNFWFQtWC1NRURJQS1TRVFVRU5DRTowCiNFWFQtWC1QTEFZTElTVC1UWVBFOlZPRAojRVhULVgtSU5ERVBFTkRFTlQtU0VHTUVOVFMKI0VYVC1YLU1BUDpVUkk9InZpZGVvLWluaXQubXA0IgojRVhUSU5GOjEuMDAxMDAwLAp2aWRlby0wLm00cwojRVhUSU5GOjEuMDAxMDAwLAp2aWRlby0xLm00cwojRVhULVgtRU5ETElTVAo=",
    ]
    static var names: [String] { Array(encoded.keys).sorted() }
    static func data(_ name: String) -> Data? { encoded[name].flatMap { Data(base64Encoded: $0) } }
}
