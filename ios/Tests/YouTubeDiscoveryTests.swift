import XCTest
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import DylanDownloaderCore

/// Synthetic public-player response fixtures. No account, player JavaScript,
/// media download, signature transformation or third-party service is used.
final class YouTubeDiscoveryTests: XCTestCase {
    func testYTDownUsesTheExactPublicShareAndOnlyAcceptsItsCompleteMP4() throws {
        let target = try XCTUnwrap(YouTubeDiscovery.YTDown.target(for: url("https://youtu.be/\(id)?si=ignored")))
        XCTAssertEqual(target.videoID, id)
        XCTAssertEqual(target.watchURL.absoluteString, "https://www.youtube.com/watch?v=" + id)
        XCTAssertTrue(YouTubeDiscovery.YTDown.isPage(YouTubeDiscovery.YTDown.page))
        XCTAssertFalse(YouTubeDiscovery.YTDown.isPage(url("https://app.ytdown.to.fixture.test/en38/")))
        XCTAssertNil(YouTubeDiscovery.YTDown.target(for: url("https://www.youtube.com/playlist?list=fixture")))

        let file = "https://files.workercdn.com/w/\(id)/123/file?token=fixture%2Bvalue"
        XCTAssertTrue(YouTubeDiscovery.YTDown.isFile(url(file), for: id))
        for invalid in [file.replacingOccurrences(of: id, with: "ZbCdEfGhI_1"),
                        file.replacingOccurrences(of: "files.workercdn.com", with: "files.workercdn.com.fixture.test"),
                        file.replacingOccurrences(of: "https://", with: "http://"),
                        file.replacingOccurrences(of: "/123/", with: "/%2e%2e/"),
                        file.replacingOccurrences(of: "/w/", with: "/elsewhere/"),
                        file + "#fragment"] {
            XCTAssertFalse(YouTubeDiscovery.YTDown.isFile(url(invalid), for: id), invalid)
        }

        let goodHeaders = ["Content-Type": "video/mp4", "Content-Length": "119445043"]
        let cases: [(Int, [String: String], Bool)] = [
            (200, goodHeaders, true),
            (200, ["Content-Type": "application/octet-stream"], true),
            (200, ["Content-Type": "text/html"], false),
            (200, ["Content-Type": "audio/mp4"], false),
            (200, goodHeaders.merging(["Content-Range": "bytes 0-10/119445043"]) { _, new in new }, false),
            (200, ["Content-Type": "video/mp4", "Content-Length": String(YouTubeTrackPair.maximumBytes + 1)], false),
            (206, goodHeaders, false),
            (403, goodHeaders, false),
        ]
        for (status, headers, expected) in cases {
            let response = try XCTUnwrap(HTTPURLResponse(url: url(file), statusCode: status, httpVersion: nil, headerFields: headers))
            XCTAssertEqual(YouTubeDiscovery.YTDown.isMP4Response(response, for: id), expected)
        }
    }

    func testCDNRedirectMustPreserveExactMobileFileIdentity() {
        let query = "?id=fixture-video&itag=18&c=MWEB&mime=video%2Fmp4&clen=65536&sig=original"
        let address = "https://rr2---sn-fixture.googlevideo.com/videoplayback"
        let original = url("https://rr1---sn-fixture.googlevideo.com/videoplayback" + query)
        XCTAssertTrue(YouTubeDiscovery.isSameMobileFile(url(address + query + "&redirect_counter=1"), as: original))
        for redirect in [address + query + "&id", address + query + "&range=0-8",
                         address + query.replacingOccurrences(of: "itag=18", with: "itag=22"),
                         address + query.replacingOccurrences(of: "id=fixture-video", with: "id=other-video"),
                         "https://googlevideo.com.example.test/videoplayback" + query] {
            XCTAssertFalse(YouTubeDiscovery.isSameMobileFile(url(redirect), as: original))
        }
    }

    private let id = "AbCdEfGhI_1"
    private var post: URL { url("https://www.youtube.com/watch?v=\(id)&si=share") }
    private let signed = "https://rr1---sn-fixture.googlevideo.com/videoplayback?id=fixture&sig=a%2Bb%26c&itag=22&expire=9999999999"

    func testVideoLinksSelectOnlyOneExactYouTubeID() {
        for link in [
            "https://youtube.com/watch?v=\(id)", "https://www.youtube.com/watch?v=\(id)&list=fixture&t=12",
            "https://m.youtube.com/watch?v=\(id)", "https://music.youtube.com/watch?v=\(id)",
            "https://youtu.be/\(id)?si=share", "https://www.youtube.com/shorts/\(id)",
            "https://www.youtube.com/live/\(id)", "https://youtube.com/embed/\(id)/"
        ] {
            XCTAssertTrue(YouTubeDiscovery.isWebsiteURL(url(link)), link)
            XCTAssertEqual(YouTubeDiscovery.videoID(for: url(link)), id, link)
        }
    }

    func testProfilesSearchRedirectsDuplicateIDsAndUnsafeLinksDoNotSelectAVideo() {
        for link in [
            "http://youtube.com/watch?v=\(id)", "https://youtube.com.evil.example/watch?v=\(id)",
            "https://name:secret@youtube.com/watch?v=\(id)", "https://youtube.com:8443/watch?v=\(id)",
            "https://www.youtube.com/", "https://youtube.com/@example", "https://youtube.com/playlist?list=fixture",
            "https://youtube.com/results?search_query=\(id)", "https://youtube.com/redirect?q=https://youtu.be/\(id)",
            "https://youtube.com/watch?v=\(id)&v=\(id)", "https://youtube.com/watch?v=short",
            "https://youtu.be/\(id)/extra", "https://youtube.com/shorts/%41bCdEfGhI_1",
            "https://youtube.com/embed/videoseries?list=fixture", "https://youtube.com/watch?x=\(id)",
            "https://www.youtube-nocookie.com/embed/\(id)", "youtube://watch?v=\(id)"
        ] {
            XCTAssertNil(YouTubeDiscovery.videoID(for: url(link)), link)
        }
    }

    func testCompleteMP4KeepsSignedURLReportedQualityAndAudioWithoutExecutingScript() throws {
        var response = player(formats: [format(signed, width: 1920, height: 1080, fps: 60)])
        response["videoDetails"] = ["videoId": id, "isLiveContent": true,
                                    "title": "Fixture braces { } and escaped \" quotes"]
        for assignment in ["var ytInitialPlayerResponse", "window[\"ytInitialPlayerResponse\"]", "window.ytInitialPlayerResponse"] {
            let result = try YouTubeDiscovery.result(in: page(response, assignment: assignment), for: post)
            let found = try XCTUnwrap(result.candidates.first)
            XCTAssertEqual(result.candidates.count, 1)
            XCTAssertEqual(found.url.absoluteString, signed)
            XCTAssertEqual(found.kind, .video)
            XCTAssertEqual(found.mimeType, "video/mp4")
            XCTAssertEqual(found.sourcePageURL, post)
            XCTAssertEqual(found.quality?.width, 1920)
            XCTAssertEqual(found.quality?.height, 1080)
            XCTAssertEqual(found.quality?.frameRate, 60)
            XCTAssertEqual(found.quality?.origin, .reported)
            XCTAssertTrue(found.title.contains("Video + audio"))
            XCTAssertNil(MediaDiscovery.automaticDownloadCandidate(in: result.candidates, requestedURL: post))
        }
    }

    func testAllCompleteQualityChoicesRemainVisibleAndHigherSeparateQualityIsDisclosed() throws {
        let low = format(signed + "&choice=360", width: 640, height: 360, fps: 30)
        let medium = format(signed + "&choice=720", width: 1280, height: 720, fps: 30)
        var response = player(formats: [low, medium])
        response["streamingData"] = ["formats": [low, medium], "adaptiveFormats": [
            ["itag": 299, "mimeType": "video/mp4; codecs=\"avc1.64002a\"", "width": 1920, "height": 1080, "fps": 60]
        ]]
        let result = try YouTubeDiscovery.result(in: page(response), for: post)
        XCTAssertEqual(result.candidates.map { $0.quality?.height }, [720, 360])
        XCTAssertEqual(result.candidates.map { $0.quality?.frameRate }, [30, 30])
        XCTAssertTrue(result.explanation.contains("higher qualities for playback only"))
        XCTAssertFalse(result.candidates.contains { $0.quality?.height == 1080 })
    }

    func testExactVideoTitleAndValidCompleteFileSizeAreRetained() throws {
        let values: [(String, Int64?)] = [("12345678", 12_345_678), ("0", nil), ("-1", nil),
                                        ("1.5", nil), ("999999999999999999999999", nil), ("unknown", nil)]
        for (raw, expected) in values {
            var entry = format(signed)
            entry["contentLength"] = raw
            var response = player(formats: [entry])
            response["videoDetails"] = ["videoId": id, "title": " My\nYouTube video "]
            let result = try YouTubeDiscovery.result(in: page(response), for: post)
            let candidate = try XCTUnwrap(result.candidates.first)
            XCTAssertEqual(candidate.title, "My YouTube video · Video + audio")
            XCTAssertEqual(candidate.byteCount, expected)
            XCTAssertEqual(candidate.url.absoluteString, signed)
        }
    }

    func testObservedPublicSABRResponseShapeReportsUnsupportedInsteadOfInventingAMediaURL() throws {
        // Shape observed from the public documentation example and first-video
        // samples: exact ID, OK status, adaptive metadata without file URLs,
        // and a separate player transport endpoint. This is not an MP4 URL.
        let observedID = "jNQXAC9IVRw"
        let response: [String: Any] = [
            "videoDetails": ["videoId": observedID, "isLiveContent": false],
            "playabilityStatus": ["status": "OK"],
            "streamingData": [
                "expiresInSeconds": "21540",
                "adaptiveFormats": [["itag": 134, "mimeType": "video/mp4; codecs=\"avc1.4D400C\"", "height": 240, "fps": 15]],
                "serverAbrStreamingUrl": "https://rr1---sn-fixture.googlevideo.com/videoplayback?transport=fixture"
            ]
        ]
        XCTAssertThrowsError(try YouTubeDiscovery.result(in: page(response), for: url("https://youtu.be/\(observedID)"))) { error in
            XCTAssertEqual(error as? YouTubeDiscoveryError, .playerStreamOnly)
            XCTAssertFalse(SharedLinkDiscovery.message(for: error).contains("no video"))
        }
    }

    func testCipherAndChallengeURLsReturnSpecificPlayerProcessingFailure() throws {
        var cipher = format(signed)
        cipher.removeValue(forKey: "url")
        cipher["signatureCipher"] = "url=fixture&s=encrypted"
        for entry in [cipher, format(signed + "&n=needs-player-transform"), format(signed + "&s=needs-decipher")] {
            XCTAssertThrowsError(try YouTubeDiscovery.result(in: page(player(formats: [entry])), for: post)) { error in
                XCTAssertEqual(error as? YouTubeDiscoveryError, .playerProcessingRequired)
            }
        }
    }

    func testPairsCompleteAdaptiveVideoWithDefaultAACAndPreservesQualityAndSignedURLs() throws {
        let combined = format(signed, width: 640, height: 360, fps: 30)
        var video = adaptiveVideo()
        video["initRange"] = ["start": "0", "end": "719"]
        video["indexRange"] = ["start": "720", "end": "965"]
        let audio = adaptiveAudio()
        var dubbed = adaptiveAudio()
        dubbed["url"] = signed + "&track=dub"
        dubbed["audioTrack"] = ["audioIsDefault": false, "id": "es.2"]
        dubbed["bitrate"] = 256_000
        let response = adaptivePlayer(video: video, audio: [dubbed, audio], combined: [combined])
        let result = try YouTubeDiscovery.result(in: page(response), for: post)
        XCTAssertEqual(result.candidates.map(\.quality?.height), [1080, 360])
        let choice = try XCTUnwrap(result.candidates.first)
        let pair = try XCTUnwrap(choice.youTubeTracks)
        XCTAssertEqual(choice.quality?.frameRate, 60)
        XCTAssertEqual(choice.url.absoluteString, video["url"] as? String)
        XCTAssertEqual(pair.audioURL.absoluteString, audio["url"] as? String)
        XCTAssertEqual(choice.byteCount, 2_128_000)
        XCTAssertTrue(YouTubeDiscovery.canSavePair(choice))
        XCTAssertTrue(result.explanation.contains("joins separate video and audio"))
        XCTAssertEqual(try SharedLinkDiscovery.result(from: [choice], requestedURL: post).candidates, [choice])
        XCTAssertEqual(try JSONDecoder().decode(MediaCandidate.self, from: JSONEncoder().encode(choice)), choice)
        XCTAssertEqual(DownloadDiskStore.assembledVideoFilename(for: choice), "YouTube-\(id).mp4")
        XCTAssertNil(result.candidates.last?.youTubeTracks)
        XCTAssertNil(MediaDiscovery.automaticDownloadCandidate(in: [choice], requestedURL: post))
    }

    func testAdaptiveVideoWithoutACompleteMatchingDefaultAudioTrackStaysUnavailable() throws {
        let video = adaptiveVideo()
        let audio = adaptiveAudio()
        var unrelated = audio
        unrelated["approxDurationMs"] = "9300"
        var rejectedAudio = [(unrelated, YouTubeDiscoveryError.unsupportedPlayback)]
        let changes: [(String, Any, YouTubeDiscoveryError)] = [
            ("url", signed + "&range=0-100", .unsupportedPlayback),
            ("url", "https://media.example/videoplayback?itag=140", .unsupportedPlayback),
            ("url", signed + "&n=challenge", .playerProcessingRequired),
            ("url", try XCTUnwrap(video["url"]), .unsupportedPlayback),
            ("contentLength", "1073741824", .unsupportedPlayback),
            ("audioTrack", ["audioIsDefault": false], .unsupportedPlayback),
            ("isDrc", true, .unsupportedPlayback),
            ("drmFamilies", ["WIDEVINE"], .unsupportedPlayback),
            ("signatureCipher", "s=unresolved", .playerProcessingRequired)
        ]
        for (field, value, error) in changes {
            var rejected = audio
            rejected[field] = value
            rejectedAudio.append((rejected, error))
        }
        for (rejected, expected) in rejectedAudio {
            let html = try page(adaptivePlayer(video: video, audio: [rejected]))
            XCTAssertThrowsError(try YouTubeDiscovery.result(in: html, for: post)) {
                XCTAssertEqual($0 as? YouTubeDiscoveryError, expected)
            }
        }
        var shortVideo = video
        shortVideo["approxDurationMs"] = "1100"
        let shortPair = try page(adaptivePlayer(video: shortVideo, audio: [audio]))
        XCTAssertThrowsError(try YouTubeDiscovery.result(in: shortPair, for: post))
    }

    func testYouTubeVerificationAndCDNDenialAreSeparateFromOrdinarySignIn() throws {
        let verification: [String: Any] = ["playabilityStatus": [
            "status": "LOGIN_REQUIRED", "reason": "Sign in to confirm you’re not a bot"
        ]]
        XCTAssertThrowsError(try YouTubeDiscovery.result(in: page(verification), for: post)) {
            XCTAssertEqual($0 as? YouTubeDiscoveryError, .verificationRequired)
        }
        let blocked = try XCTUnwrap(HTTPURLResponse(url: url(signed), statusCode: 403,
            httpVersion: nil, headerFields: ["Content-Type": "text/html"]))
        XCTAssertThrowsError(try DownloadDiskStore.validateHeaders(blocked)) {
            XCTAssertEqual($0 as? YouTubeDiscoveryError, .fileAccessDenied)
        }
    }

    func testSignInAndUnavailableResultsRemainSpecific() throws {
        let cases: [([String: Any], YouTubeDiscoveryError)] = [
            (["playabilityStatus": ["status": "LOGIN_REQUIRED"]], .signInRequired),
            (["videoDetails": ["videoId": id], "playabilityStatus": ["status": "UNPLAYABLE"]], .unavailable),
            (["videoDetails": ["videoId": id, "isPrivate": true], "playabilityStatus": ["status": "OK"]], .signInRequired)
        ]
        for (response, expected) in cases {
            XCTAssertThrowsError(try YouTubeDiscovery.result(in: page(response), for: post)) { error in
                XCTAssertEqual(error as? YouTubeDiscoveryError, expected)
            }
        }
    }

    func testAdsAndRelatedPlayersCannotReplaceTheSelectedVideo() throws {
        var other = player(formats: [format(signed + "&video=other")])
        other["videoDetails"] = ["videoId": "ZyXwVuTsR_2"]
        other["relatedPlayerResponse"] = player(formats: [format(signed)])
        XCTAssertThrowsError(try YouTubeDiscovery.result(in: page(other), for: post)) { error in
            XCTAssertEqual(error as? YouTubeDiscoveryError, .unavailable)
        }
        let own = try page(player(formats: [format(signed)]))
        let combined = try page(other) + own
        let result = try YouTubeDiscovery.result(in: combined, for: post)
        XCTAssertEqual(result.candidates.map(\.url.absoluteString), [signed])
        other["playabilityStatus"] = ["status": "LOGIN_REQUIRED"]
        XCTAssertThrowsError(try YouTubeDiscovery.result(in: page(other), for: post)) { error in
            XCTAssertEqual(error as? YouTubeDiscoveryError, .unavailable,
                           "Another video's sign-in state cannot describe the selected video.")
        }
    }

    func testConflictingExactVideoResponsesAreNotSilentlySelected() throws {
        let first = try page(player(formats: [format(signed + "&version=one")]))
        let second = try page(player(formats: [format(signed + "&version=two")]))
        XCTAssertThrowsError(try YouTubeDiscovery.result(in: first + second, for: post)) { error in
            XCTAssertEqual(error as? YouTubeDiscoveryError, .unavailable)
        }
    }

    func testUnsafePartialProtectedOrVideoOnlyFormatsCannotBecomeCompleteDownloads() throws {
        var entries = [
            "http://rr1.googlevideo.com/videoplayback?sig=x",
            "https://rr1.googlevideo.com.evil.example/videoplayback?sig=x",
            "https://example.com/videoplayback?sig=x",
            "https://name:secret@rr1.googlevideo.com/videoplayback?sig=x",
            "https://rr1.googlevideo.com:8443/videoplayback?sig=x",
            "https://rr1.googlevideo.com/segment.mp4?sig=x",
            signed + "&range=0-999", signed + "&sq=1", signed + "#fragment"
        ].map { format($0) }
        var videoOnly = format(signed)
        videoOnly["mimeType"] = "video/mp4; codecs=\"avc1.640028\""
        entries.append(videoOnly)
        var protected = format(signed)
        protected["drmFamilies"] = ["WIDEVINE"]
        entries.append(protected)
        var fragment = format(signed)
        fragment["initRange"] = ["start": "0", "end": "100"]
        entries.append(fragment)
        for entry in entries {
            XCTAssertThrowsError(try YouTubeDiscovery.result(in: page(player(formats: [entry])), for: post)) { error in
                XCTAssertEqual(error as? YouTubeDiscoveryError, .unsupportedPlayback)
            }
        }
    }

    func testActiveLiveVideoAndOversizedPlayerListsDoNotProducePartialChoices() throws {
        var live = player(formats: [format(signed)])
        live["videoDetails"] = ["videoId": id, "isLive": true]
        XCTAssertThrowsError(try YouTubeDiscovery.result(in: page(live), for: post)) { error in
            XCTAssertEqual(error as? YouTubeDiscoveryError, .unsupportedPlayback)
        }
        let tooMany = player(formats: Array(repeating: format(signed), count: DownloadPolicy.maximumCandidates + 1))
        XCTAssertThrowsError(try YouTubeDiscovery.result(in: page(tooMany), for: post)) { error in
            XCTAssertEqual(error as? YouTubeDiscoveryError, .responseTooLarge)
        }
        XCTAssertThrowsError(try YouTubeDiscovery.result(in: Data(repeating: 32, count: YouTubeDiscovery.maximumResponseBytes + 1), for: post)) { error in
            XCTAssertEqual(error as? YouTubeDiscoveryError, .responseTooLarge)
        }
    }

    func testMalformedAndNonScriptPlayerTextIsNotExecutableOrUsableMedia() throws {
        for body in [
            "<script>var ytInitialPlayerResponse = {\"videoDetails\":</script>",
            "<div>var ytInitialPlayerResponse = {\"videoDetails\":{\"videoId\":\"\(id)\"}}</div>",
            "<script>var ytInitialPlayerResponse = JSON.parse(\"ignored\");</script>",
            "<html><img src=\"https://i.ytimg.com/vi/\(id)/default.jpg\"></html>"
        ] {
            XCTAssertThrowsError(try YouTubeDiscovery.result(in: Data(body.utf8), for: post)) { error in
                XCTAssertEqual(error as? YouTubeDiscoveryError, .unavailable)
            }
        }
    }

    func testNonVideoYouTubeLinksAreRejectedBeforeGenericPageDiscovery() async {
        let channel = url("https://www.youtube.com/@example")
        do {
            _ = try await SharedLinkDiscovery.inspect(channel)
            XCTFail("A channel cannot select a video.")
        } catch { XCTAssertEqual(error as? YouTubeDiscoveryError, .chooseVideo) }
        do {
            _ = try await MediaDiscovery.inspect(channel)
            XCTFail("Generic discovery must not harvest channel previews.")
        } catch { XCTAssertEqual(error as? YouTubeDiscoveryError, .chooseVideo) }
    }

    func testCancelledYouTubeLookupNeverStartsAPublicRequest() async {
        let target = post
        let task = Task<PageMediaResult, Error> {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await YouTubeDiscovery.inspect(target)
        }
        do {
            _ = try await task.value
            XCTFail("A cancelled lookup must stop before requesting the page.")
        } catch is CancellationError {
            // Cancellation is checked before the URLSession loader is created.
        } catch { XCTFail("Unexpected error: \(error)") }
    }

    func testPlayerOnlyWatchChecksTheOriginalPublicMobileMP4BeforeOfferingIt() async throws {
        let signedMobile = signed + "&c=MWEB&mime=video%2Fmp4&clen=12345678&n=original%2Bvalue"
        var desktop = player(formats: [])
        desktop["streamingData"] = ["serverAbrStreamingUrl": signed + "&sabr=1"]
        let desktopPage = try page(desktop)
        var mp4 = format(signedMobile, width: 640, height: 360)
        mp4["contentLength"] = "12345678"
        let mobilePage = try page(player(formats: [mp4]))
        let mobileWatch = url("https://m.youtube.com/watch?v=\(id)&app=m")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [YouTubeWatchFixtureProtocol.self]
        let shortFile = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: shortFile) }
        let mp4Header = Data([0, 0, 0, 24] + Array("ftypisom".utf8))
        try mp4Header.write(to: shortFile)
        let expectedRequests = [
            "GET https://www.youtube.com/watch?v=\(id)",
            "GET \(mobileWatch.absoluteString)",
            "GET \(signedMobile)",
        ]
        let cases: [(Int, String?, Data, YouTubeDiscoveryError?)] = [
            (200, "12345678", mp4Header, nil),
            (200, nil, mp4Header, nil),
            (403, "12345678", mp4Header, .fileAccessDenied),
            (429, "12345678", mp4Header, .rateLimited),
            (206, "12345678", mp4Header, .mobileFileUnavailable),
            (200, "12345677", mp4Header, .mobileFileUnavailable),
            (200, "12345678", Data("<html>Access denied</html>".utf8), .mobileFileUnavailable),
            (200, "12345678", mp4Header.prefix(8), .mobileFileUnavailable),
        ]
        for (status, length, body, expectedError) in cases {
            YouTubeWatchFixtureProtocol.configure { request in
                XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                switch (request.httpMethod, request.url?.host) {
                case ("GET", "www.youtube.com"): return (200, ["Content-Type": "text/html"], desktopPage)
                case ("GET", "m.youtube.com"):
                    XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), YouTubeDiscovery.mobileUserAgent)
                    return (200, ["Content-Type": "text/html"], mobilePage)
                case ("GET", "rr1---sn-fixture.googlevideo.com"):
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Referer"), "https://m.youtube.com/")
                    XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), YouTubeDiscovery.mobileUserAgent)
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Accept-Encoding"), "identity")
                    var headers = ["Content-Type": "video/mp4"]
                    headers["Content-Length"] = length
                    return (status, headers, body)
                default:
                    XCTFail("Unexpected request")
                    return (404, [:], Data())
                }
            }
            do {
                let result = try await YouTubeDiscovery.inspect(post, configuration: configuration)
                XCTAssertNil(expectedError)
                let found = try XCTUnwrap(result.candidates.first)
                XCTAssertEqual(result.candidates.count, 1)
                XCTAssertEqual(result.pageURL, post)
                XCTAssertEqual(found.sourcePageURL, mobileWatch)
                XCTAssertEqual(found.url.absoluteString, signedMobile)
                XCTAssertEqual(found.byteCount, 12_345_678)
                XCTAssertEqual(found.quality?.height, 360)
                XCTAssertTrue(YouTubeDiscovery.isMobileFile(found))
                XCTAssertEqual(try SharedLinkDiscovery.result(from: [found], requestedURL: post).candidates, [found])
                let fullResponse = try XCTUnwrap(HTTPURLResponse(url: found.url, statusCode: 200, httpVersion: nil,
                    headerFields: ["Content-Type": "video/mp4", "Content-Length": "12345678"]))
                XCTAssertThrowsError(try DownloadDiskStore.validate(temporaryURL: shortFile, response: fullResponse,
                    expectedKind: found.kind, expectedMP4Bytes: found.byteCount)) { error in
                    guard case DownloaderError.incompleteFile = error else { return XCTFail("Expected a short-file error.") }
                }
            } catch {
                XCTAssertNotNil(expectedError)
                XCTAssertEqual(error as? YouTubeDiscoveryError, expectedError)
            }
            XCTAssertEqual(YouTubeWatchFixtureProtocol.requests, expectedRequests)
        }
    }

    func testYouTubeAppShareVerifiesCombinedMP4WhenThePlayerOmitsItsLength() async throws {
        let shared = url("https://youtu.be/\(id)?si=fixture")
        let watch = url("https://www.youtube.com/watch?v=\(id)")
        let mobile = url("https://m.youtube.com/watch?v=\(id)&app=m")
        let raw = signed.replacingOccurrences(of: "itag=22", with: "itag=18")
            + "&c=MWEB&mime=video%2Fmp4&n=original%2Bvalue"
        let combined = url(raw)
        let redirected = url(raw.replacingOccurrences(of: "rr1---", with: "rr2---"))
        XCTAssertFalse(YouTubeDiscovery.isSameMobileFile(redirected, as: combined))

        var desktop = player(formats: [])
        desktop["streamingData"] = ["serverAbrStreamingUrl": signed + "&sabr=1"]
        let desktopPage = try page(desktop)
        var mp4 = format(raw, width: 640, height: 268)
        mp4["itag"] = 18
        let mobilePage = try page(player(formats: [mp4]))
        let sample = Data([0, 0, 0, 24] + Array("ftypisom".utf8)) + Data(repeating: 0, count: 32)
        let complete = ["Content-Type": "video/mp4", "Content-Length": String(sample.count)]
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [YouTubeWatchFixtureProtocol.self]
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let disk = try DownloadDiskStore(documentsURL: root, applicationSupportURL: root)
        defer { try? FileManager.default.removeItem(at: root) }

        let cases: [(Int, [String: String], Data, YouTubeDiscoveryError?)] = [
            (200, complete, sample, nil),
            (403, ["Content-Type": "text/html"], Data(), .fileAccessDenied),
            (200, ["Content-Type": "video/mp4"], sample, .mobileFileUnavailable),
            (200, ["Content-Type": "video/mp4", "Content-Length": "11"], sample, .mobileFileUnavailable),
            (200, ["Content-Type": "video/mp4", "Content-Length": String(YouTubeTrackPair.maximumBytes + 1)],
             sample, .mobileFileUnavailable),
            (200, ["Content-Type": "audio/mp4", "Content-Length": String(sample.count)], sample, .mobileFileUnavailable),
            (206, ["Content-Type": "video/mp4", "Content-Range": "bytes 0-11/44", "Content-Length": "12"],
             sample.prefix(12), .mobileFileUnavailable),
            (200, complete, Data("<html>Access denied</html>".utf8), .mobileFileUnavailable),
        ]
        for (status, headers, body, expectedError) in cases {
            YouTubeWatchFixtureProtocol.configure { request in
                XCTAssertEqual(request.httpMethod, "GET")
                switch request.url {
                case watch: return (200, ["Content-Type": "text/html"], desktopPage)
                case mobile: return (200, ["Content-Type": "text/html"], mobilePage)
                case combined:
                    XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
                    XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                    XCTAssertNil(request.value(forHTTPHeaderField: "Range"))
                    return (status, headers, body)
                default:
                    XCTFail("Unexpected source")
                    return (404, [:], Data())
                }
            }
            do {
                let result = try await YouTubeDiscovery.inspect(shared, configuration: configuration)
                XCTAssertNil(expectedError)
                let found = try XCTUnwrap(result.candidates.first)
                XCTAssertEqual(result.candidates.count, 1)
                XCTAssertEqual(found.url, combined)
                XCTAssertEqual(found.sourcePageURL, mobile)
                XCTAssertNil(found.youTubeTracks)
                XCTAssertEqual(found.byteCount, Int64(sample.count))
                XCTAssertTrue(YouTubeDiscovery.isMobileFile(found))
                XCTAssertEqual(try SharedLinkDiscovery.result(from: [found], requestedURL: shared).candidates, [found])

                let file = root.appendingPathComponent("video.mp4")
                try sample.write(to: file)
                let item = DownloadItem(candidate: found)
                var partialHeaders = complete
                partialHeaders["Content-Range"] = "bytes 0-\(sample.count - 1)/\(sample.count)"
                let partial = try XCTUnwrap(HTTPURLResponse(url: combined, statusCode: 206, httpVersion: nil, headerFields: partialHeaders))
                XCTAssertThrowsError(try DownloadDiskStore.validate(temporaryURL: file, response: partial,
                    expectedKind: found.kind, expectedMP4Bytes: found.byteCount))
                let replacement = try XCTUnwrap(HTTPURLResponse(url: redirected, statusCode: 200, httpVersion: nil, headerFields: complete))
                XCTAssertThrowsError(try disk.commit(temporaryURL: file, item: item, response: replacement))
                let response = try XCTUnwrap(HTTPURLResponse(url: combined, statusCode: 200, httpVersion: nil, headerFields: complete))
                XCTAssertEqual(try disk.commit(temporaryURL: file, item: item, response: response).size, Int64(sample.count))
            } catch {
                XCTAssertNotNil(expectedError)
                XCTAssertEqual(error as? YouTubeDiscoveryError, expectedError)
            }
            XCTAssertEqual(YouTubeWatchFixtureProtocol.requests.sorted(), [watch, mobile, combined].map { "GET " + $0.absoluteString }.sorted())
        }
    }

    func testYouTubeAppShareKeepsDesktopQualityAndRecoversAnOversizedPage() async throws {
        let shared = url("https://youtu.be/\(id)?si=share")
        let mobilePage = try page(player(formats: [format(signed + "&file=mobile", width: 640, height: 360)]))
        let desktopPage = try page(player(formats: [format(signed + "&file=desktop")]))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [YouTubeWatchFixtureProtocol.self]

        for desktopOversized in [false, true] {
            YouTubeWatchFixtureProtocol.configure { request in
                guard let url = request.url else { return (404, [:], Data()) }
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertEqual(YouTubeDiscovery.videoID(for: url), self.id)
                XCTAssertFalse(url.absoluteString.contains("si=share"))
                if url.host == "www.youtube.com" {
                    var headers = ["Content-Type": "text/html"]
                    if desktopOversized { headers["Content-Length"] = String(YouTubeDiscovery.maximumResponseBytes + 1) }
                    return (200, headers, desktopOversized ? Data() : desktopPage)
                }
                XCTAssertEqual(url.absoluteString, "https://m.youtube.com/watch?v=\(self.id)&app=m")
                return (200, ["Content-Type": "text/html"], mobilePage)
            }

            let result = try await YouTubeDiscovery.inspect(shared, configuration: configuration)
            XCTAssertEqual(result.pageURL, shared)
            XCTAssertEqual(result.candidates.map(\.quality?.height), [desktopOversized ? 360 : 720])
            if desktopOversized {
                XCTAssertEqual(Set(YouTubeWatchFixtureProtocol.requests), [
                    "GET https://www.youtube.com/watch?v=\(id)",
                    "GET https://m.youtube.com/watch?v=\(id)&app=m",
                ])
            }
        }
    }

    func testYouTubeAppShareChecksHigherMobileTracksBeforeACombinedFile() async throws {
        let shared = url("https://youtu.be/\(id)?is=share")
        let desktopURL = signed + "&file=desktop"
        let combinedURL = signed + "&c=MWEB&mime=video%2Fmp4&clen=128000&n=combined"
        let videoURL = signed + "&c=MWEB&mime=video%2Fmp4&clen=2000000&n=high-video"
        let audioURL = signed + "&c=MWEB&mime=audio%2Fmp4&clen=128000&n=audio"
        let desktopFile = format(desktopURL, width: 640, height: 268)
        var combined = format(combinedURL, width: 640, height: 268)
        combined["contentLength"] = "128000"
        var video = adaptiveVideo()
        video["url"] = videoURL
        video["width"] = 3440
        video["height"] = 1440
        var audio = adaptiveAudio()
        audio["url"] = audioURL
        var playbackOnly = video
        playbackOnly.removeValue(forKey: "url")
        let desktopPage = try page(adaptivePlayer(video: playbackOnly, audio: [], combined: [desktopFile]))
        let mobilePage = try page(adaptivePlayer(video: video, audio: [audio], combined: [combined]))
        let header = Data([0, 0, 0, 24] + Array("ftypisom".utf8))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [YouTubeWatchFixtureProtocol.self]

        for status in [200, 403] {
            YouTubeWatchFixtureProtocol.configure { request in
                XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                switch request.url?.absoluteString {
                case "https://www.youtube.com/watch?v=\(self.id)":
                    return (200, ["Content-Type": "text/html"], desktopPage)
                case "https://m.youtube.com/watch?v=\(self.id)&app=m":
                    return (200, ["Content-Type": "text/html"], mobilePage)
                case videoURL:
                    return (status, ["Content-Type": "video/mp4", "Content-Length": "2000000"], header)
                case audioURL:
                    return (status, ["Content-Type": "audio/mp4", "Content-Length": "128000"], header)
                case combinedURL:
                    return (403, ["Content-Type": "text/html"], Data())
                default:
                    XCTFail("Unexpected request for a different source.")
                    return (404, [:], Data())
                }
            }

            let result = try await YouTubeDiscovery.inspect(shared, configuration: configuration)
            XCTAssertEqual(result.candidates.map(\.url.absoluteString), status == 200 ? [videoURL, desktopURL] : [desktopURL])
            let checked = try XCTUnwrap(result.candidates.first)
            if status == 200 {
                XCTAssertEqual(checked.quality?.width, 3440)
                XCTAssertEqual(checked.quality?.height, 1440)
                XCTAssertEqual(checked.quality?.frameRate, 60)
                XCTAssertEqual(checked.youTubeTracks?.audioURL.absoluteString, audioURL)
                XCTAssertTrue(YouTubeDiscovery.canSavePair(checked))
                XCTAssertFalse(result.explanation.contains("playback only"))
                XCTAssertFalse(YouTubeWatchFixtureProtocol.requests.contains("GET " + combinedURL))
                XCTAssertEqual(try SharedLinkDiscovery.result(from: result.candidates, requestedURL: shared).candidates, result.candidates)
            } else {
                XCTAssertTrue(result.explanation.contains("playback only"))
            }
        }
    }

    func testMobileShareChecksSeparateVideoAndAudioWhenTheCombinedFileIsUnavailable() async throws {
        enum Expected { case combined, pair, unavailable }
        let shared = url("https://youtu.be/\(id)?si=fixture")
        let watch = url("https://www.youtube.com/watch?v=\(id)")
        let mobile = url("https://m.youtube.com/watch?v=\(id)&app=m")
        let combinedURL = signed + "&c=MWEB&mime=video%2Fmp4&clen=128000&n=combined"
        let mobileVideoURL = signed + "&c=MWEB&mime=video%2Fmp4&clen=2000000&n=video%2Bsource"
        let mobileAudioURL = signed + "&c=MWEB&mime=audio%2Fmp4&clen=128000&n=audio%2Bsource"
        var combined = format(combinedURL, width: 1920, height: 1080, fps: 60)
        combined["contentLength"] = "128000"
        var desktop = player(formats: [])
        desktop["streamingData"] = ["serverAbrStreamingUrl": signed + "&sabr=1"]
        let desktopPage = try page(desktop)
        let sample = Data([0, 0, 0, 24] + Array("ftypisom".utf8))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [YouTubeWatchFixtureProtocol.self]

        let cases: [(hasCombined: Bool, combinedStatus: Int, mobileVideo: Bool, mobileAudio: Bool,
                     audioType: String, expected: Expected)] = [
            (true, 200, true, true, "audio/mp4", .combined),
            (true, 403, true, true, "audio/mp4", .pair),
            (false, 404, true, true, "audio/mp4", .pair),
            (false, 404, true, false, "audio/mp4", .pair),
            (false, 404, false, true, "audio/mp4", .pair),
            (true, 404, true, false, "video/mp4", .unavailable),
        ]
        for (hasCombined, combinedStatus, mobileVideo, mobileAudio, audioType, expected) in cases {
            let videoURL = mobileVideo ? mobileVideoURL : signed + "&track=video"
            let audioURL = mobileAudio ? mobileAudioURL : signed + "&track=audio"
            var video = adaptiveVideo()
            video["url"] = videoURL
            var audio = adaptiveAudio()
            audio["url"] = audioURL
            let mobilePage = try page(adaptivePlayer(video: video, audio: [audio], combined: hasCombined ? [combined] : []))
            YouTubeWatchFixtureProtocol.configure { request in
                XCTAssertEqual(request.httpMethod, "GET")
                if request.url == watch { return (200, ["Content-Type": "text/html"], desktopPage) }
                if request.url == mobile { return (200, ["Content-Type": "text/html"], mobilePage) }
                let requiresMobileHeaders = [combinedURL, mobileVideoURL, mobileAudioURL].contains(request.url?.absoluteString ?? "")
                let referer = requiresMobileHeaders ? YouTubeDiscovery.mobileReferer : YouTubeDiscovery.watchReferer
                XCTAssertEqual(request.value(forHTTPHeaderField: "Referer"), referer)
                XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent") == YouTubeDiscovery.mobileUserAgent,
                               requiresMobileHeaders)
                XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                switch request.url?.absoluteString {
                case combinedURL: return (combinedStatus, ["Content-Type": "video/mp4", "Content-Length": "128000"], sample)
                case videoURL: return (200, ["Content-Type": "video/mp4", "Content-Length": "2000000"], sample)
                case audioURL: return (200, ["Content-Type": audioType, "Content-Length": "128000"], sample)
                default:
                    XCTFail("Unexpected URL")
                    return (404, [:], Data())
                }
            }
            do {
                let result = try await YouTubeDiscovery.inspect(shared, configuration: configuration)
                XCTAssertEqual(result.pageURL, shared)
                XCTAssertEqual(result.candidates.count, 1)
                let found = try XCTUnwrap(result.candidates.first)
                XCTAssertEqual(found.sourcePageURL, mobile)
                XCTAssertEqual(try SharedLinkDiscovery.result(from: [found], requestedURL: shared).candidates, [found])
                switch expected {
                case .combined:
                    XCTAssertEqual(found.url.absoluteString, combinedURL)
                    XCTAssertNil(found.youTubeTracks)
                case .pair:
                    let pair = try XCTUnwrap(found.youTubeTracks)
                    XCTAssertEqual(found.url.absoluteString, videoURL)
                    XCTAssertEqual(pair.audioURL.absoluteString, audioURL)
                    XCTAssertEqual(found.byteCount, 2_128_000)
                    XCTAssertEqual(found.quality?.frameRate, 60)
                    let mobileTracks = YouTubeDiscovery.mobileTrackURLs(for: found)
                    XCTAssertEqual(mobileTracks.contains(found.url), mobileVideo)
                    XCTAssertEqual(mobileTracks.contains(pair.audioURL), mobileAudio)
                    XCTAssertTrue(YouTubeDiscovery.canSavePair(found))
                    var unrelated = found
                    unrelated.sourcePageURL = shared
                    XCTAssertFalse(YouTubeDiscovery.canSavePair(unrelated))
                case .unavailable:
                    XCTFail("An audio response with the wrong media type must not offer a video.")
                }
            } catch {
                XCTAssertEqual(expected, .unavailable)
                XCTAssertEqual(error as? YouTubeDiscoveryError, .mobileFileUnavailable)
            }

            var expectedRequests = ["GET \(watch.absoluteString)", "GET \(mobile.absoluteString)"]
            if hasCombined { expectedRequests.append("GET \(combinedURL)") }
            if expected != .combined { expectedRequests += ["GET \(videoURL)", "GET \(audioURL)"] }
            XCTAssertEqual(YouTubeWatchFixtureProtocol.requests.sorted(), expectedRequests.sorted())
        }
    }

    func testMobileShareUsesAlternateVideoAndDefaultAudioAfterMediaRequestsAreRefused() async throws {
        let watch = url("https://www.youtube.com/watch?v=\(id)")
        let mobile = url("https://m.youtube.com/watch?v=\(id)&app=m")
        let videoURL = signed + "&c=MWEB&mime=video%2Fmp4&clen=2000000&n=blocked-video"
        let secondVideoURL = signed + "&c=MWEB&mime=video%2Fmp4&clen=1000000&n=working-video"
        let audioURL = signed + "&c=MWEB&mime=audio%2Fmp4&clen=128000&n=blocked-audio"
        let secondAudioURL = signed + "&c=MWEB&mime=audio%2Fmp4&clen=64000&n=working-audio"
        var video = adaptiveVideo()
        video["url"] = videoURL
        var secondVideo = video
        secondVideo["url"] = secondVideoURL
        secondVideo["width"] = 1280
        secondVideo["height"] = 720
        secondVideo["contentLength"] = "1000000"
        var audio = adaptiveAudio()
        audio["url"] = audioURL
        var secondAudio = audio
        secondAudio["url"] = secondAudioURL
        secondAudio["bitrate"] = 64_000
        secondAudio["contentLength"] = "64000"
        var desktop = player(formats: [])
        desktop["streamingData"] = ["serverAbrStreamingUrl": signed + "&sabr=1"]
        let desktopPage = try page(desktop)
        var response = adaptivePlayer(video: video, audio: [audio, secondAudio])
        response["streamingData"] = ["adaptiveFormats": [video, secondVideo, audio, secondAudio]]
        let mobilePage = try page(response)
        let header = Data([0, 0, 0, 24] + Array("ftypisom".utf8))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [YouTubeWatchFixtureProtocol.self]
        YouTubeWatchFixtureProtocol.configure { request in
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            if request.url == watch { return (200, ["Content-Type": "text/html"], desktopPage) }
            if request.url == mobile { return (200, ["Content-Type": "text/html"], mobilePage) }
            switch request.url?.absoluteString {
            case videoURL, audioURL: return (403, ["Content-Type": "text/html"], Data())
            case secondVideoURL: return (200, ["Content-Type": "video/mp4", "Content-Length": "1000000"], header)
            case secondAudioURL: return (200, ["Content-Type": "audio/mp4", "Content-Length": "64000"], header)
            default:
                XCTFail("Unexpected source \(request.url?.host ?? "without a host").")
                return (404, [:], Data())
            }
        }

        let result = try await YouTubeDiscovery.inspect(post, configuration: configuration)
        let selected = try XCTUnwrap(result.candidates.first)
        XCTAssertEqual(result.candidates.count, 1)
        XCTAssertEqual(selected.url.absoluteString, secondVideoURL)
        XCTAssertEqual(selected.youTubeTracks?.audioURL.absoluteString, secondAudioURL)
        XCTAssertEqual(selected.byteCount, 1_064_000)
        XCTAssertTrue(YouTubeDiscovery.canSavePair(selected))
        XCTAssertEqual(YouTubeWatchFixtureProtocol.requests, [watch.absoluteString, mobile.absoluteString,
            videoURL, secondVideoURL, audioURL, secondAudioURL].map { "GET " + $0 })
    }

    func testPublicMobileFileCannotBeReplacedByAPartialMismatchedOrUnverifiedAddress() async throws {
        let raw = signed + "&c=MWEB&mime=video%2Fmp4&clen=12345678&n=original"
        var desktop = player(formats: [])
        desktop["streamingData"] = ["serverAbrStreamingUrl": signed + "&sabr=1"]
        let desktopPage = try page(desktop)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [YouTubeWatchFixtureProtocol.self]
        for link in [raw + "&range=0-20", raw + "&s=unprocessed", raw + "&c", raw + "&signature",
                     raw.replacingOccurrences(of: "clen=12345678", with: "clen=99"),
                     raw.replacingOccurrences(of: ".googlevideo.com", with: ".example.test")] {
            var mp4 = format(link)
            mp4["contentLength"] = "12345678"
            let mobilePage = try page(player(formats: [mp4]))
            XCTAssertThrowsError(try YouTubeDiscovery.result(in: mobilePage, for: post))
            YouTubeWatchFixtureProtocol.configure { request in
                XCTAssertEqual(request.httpMethod, "GET")
                return (200, ["Content-Type": "text/html"], request.url?.host == "m.youtube.com" ? mobilePage : desktopPage)
            }
            do {
                _ = try await YouTubeDiscovery.inspect(post, configuration: configuration)
                XCTFail("An unrelated or incomplete file cannot be offered.")
            } catch { XCTAssertEqual(error as? YouTubeDiscoveryError, .playerStreamOnly) }
            XCTAssertEqual(YouTubeWatchFixtureProtocol.requests.count, 2)
        }
    }

    private func format(_ raw: String, width: Int = 1280, height: Int = 720, fps: Int = 30) -> [String: Any] {
        ["url": raw, "mimeType": "video/mp4; codecs=\"avc1.64001F, mp4a.40.2\"",
         "width": width, "height": height, "fps": fps, "bitrate": 2_000_000,
         "audioQuality": "AUDIO_QUALITY_MEDIUM", "audioSampleRate": "44100"]
    }

    private func player(formats: [[String: Any]]) -> [String: Any] {
        ["videoDetails": ["videoId": id, "isLiveContent": false],
         "playabilityStatus": ["status": "OK"], "streamingData": ["formats": formats]]
    }

    private func adaptiveVideo() -> [String: Any] {
        ["url": signed + "&track=video", "mimeType": "video/mp4; codecs=\"avc1.64002a\"",
         "width": 1920, "height": 1080, "fps": 60, "contentLength": "2000000", "approxDurationMs": "9990"]
    }

    private func adaptiveAudio() -> [String: Any] {
        ["url": signed + "&track=audio", "mimeType": "audio/mp4; codecs=\"mp4a.40.2\"",
         "bitrate": 128_000, "contentLength": "128000", "approxDurationMs": "10000",
         "audioTrack": ["audioIsDefault": true, "id": "en.1"]]
    }

    private func adaptivePlayer(video: [String: Any], audio: [[String: Any]], combined: [[String: Any]] = []) -> [String: Any] {
        ["videoDetails": ["videoId": id, "title": "Exact fixture", "lengthSeconds": "10"],
         "playabilityStatus": ["status": "OK"], "streamingData": ["formats": combined, "adaptiveFormats": [video] + audio]]
    }

    private func page(_ response: [String: Any], assignment: String = "var ytInitialPlayerResponse") throws -> Data {
        let json = try JSONSerialization.data(withJSONObject: response, options: [.sortedKeys])
        let body = "<html><script>\(assignment) = \(String(decoding: json, as: UTF8.self)); neverExecuteRemoteCode();</script></html>"
        return Data(body.utf8)
    }

    private func url(_ raw: String) -> URL { URL(string: raw)! }
}

private final class YouTubeWatchFixtureProtocol: URLProtocol {
    typealias Response = (Int, [String: String], Data)
    private static let lock = NSLock()
    private static var recorded: [String] = []
    private static var handler: ((URLRequest) -> Response)?

    static var requests: [String] {
        lock.lock(); defer { lock.unlock() }
        return recorded
    }

    static func configure(_ handler: @escaping (URLRequest) -> Response) {
        lock.lock(); defer { lock.unlock() }
        recorded.removeAll()
        self.handler = handler
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return }
        Self.lock.lock()
        Self.recorded.append((request.httpMethod ?? "") + " " + url.absoluteString)
        let handle = Self.handler
        Self.lock.unlock()
        guard let (status, headers, body) = handle?(request),
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers) else {
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !body.isEmpty { client?.urlProtocol(self, didLoad: body) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
