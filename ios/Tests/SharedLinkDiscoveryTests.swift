import XCTest
import Foundation
@testable import DylanDownloaderCore

/// The URL-only branch is separate from browser preprocessing. These fixtures
/// never contact a website, request an account or rely on a browser login.
final class SharedLinkDiscoveryTests: XCTestCase {
    private let postID = "2114152161034600804"
    private var post: URL { url("https://x.com/example/status/\(postID)?s=46") }

    func testSharedURLPreservesSignedQueryAndAcceptsOnlyOneWholeHTTPSLink() throws {
        let signed = "https://cdn.example.com/movie.mp4?sig=a%2Bb%26c&one=1&one=2&empty="
        XCTAssertEqual(try SharedLinkDiscovery.sharedURL(from: " \n" + signed + "\t").absoluteString, signed)
        XCTAssertEqual(try SharedLinkDiscovery.sharedURL(from: signed + "#play").absoluteString, signed)
        let invalid = [
            "example.com/video", "//example.com/video", "http://example.com/movie.mp4",
            "http://localhost/movie.mp4", "file:///tmp/movie.mp4", "blob:https://example.com/player",
            "javascript:alert(1)", "twitter://status?id=1", "", " \n\t",
            "Watch this https://example.com/movie.mp4", "https://example.com/one https://example.com/two",
            "https://example.com/one\nhttps://example.com/two", "https://example.com/a b.mp4",
            "https://name:secret@example.com/movie.mp4", "https://example.com:70000/movie.mp4",
            "https://example.com/a\u{0000}b.mp4", "https://example.com/" + String(repeating: "x", count: 8_192)
        ]
        for value in invalid { XCTAssertThrowsError(try SharedLinkDiscovery.sharedURL(from: value), value) }
    }

    func testDirectMP4AndGIFResolveWithoutFetchingOrChangingTheirType() async throws {
        let signed = url("https://cdn.example.com/movie.mp4?sig=a%2Bb%26c")
        let movie = try await SharedLinkDiscovery.inspect(signed)
        XCTAssertEqual(movie.candidates.count, 1)
        XCTAssertEqual(movie.candidates.first?.url, signed)
        XCTAssertEqual(movie.candidates.first?.kind, .video)
        XCTAssertNil(movie.candidates.first?.sourcePageURL)

        let gif = url("https://cdn.example.com/animation.gif?token=original")
        let animation = try await SharedLinkDiscovery.inspect(gif)
        XCTAssertEqual(animation.candidates.first?.url, gif)
        XCTAssertEqual(animation.candidates.first?.kind, .image)
        XCTAssertEqual(animation.mode, .generic)

        let originalPhoto = url("https://cdn.example.com/photo.jpg")
        let directPhoto = try await SharedLinkDiscovery.inspect(originalPhoto)
        XCTAssertEqual(directPhoto.candidates.first?.kind, .image)
        XCTAssertEqual(directPhoto.candidates.first?.url, originalPhoto)
    }

    func testWebpageVideoLookupRejectsCoversAvatarsAndMislabeledImages() throws {
        let page = url("https://example.com/watch")
        let signed = "https://cdn.example.com/movie.mp4?sig=a%2Bb%26c"
        let html = """
        <meta property="og:image" content="https://cdn.example.com/cover.jpg">
        <img src="https://cdn.example.com/avatar.png">
        <video src="https://cdn.example.com/fake.jpg" type="video/mp4"></video>
        <video src="\(signed)" poster="https://cdn.example.com/poster.jpg"></video>
        <audio src="https://cdn.example.com/audio.mp3"></audio>
        <img src="https://cdn.example.com/animation.gif">
        <img src="https://cdn.example.com/misleading.mp4" type="video/mp4">
        """
        let candidates = MediaDiscovery.candidates(in: html, pageURL: page, videosOnly: true)
        let result = try SharedLinkDiscovery.result(from: candidates, requestedURL: page)
        XCTAssertEqual(result.candidates.map(\.url.absoluteString), [signed, "https://cdn.example.com/animation.gif"])
        XCTAssertEqual(result.candidates.map(\.kind), [.video, .image])
        XCTAssertEqual(result.mode, .generic)
        XCTAssertTrue(result.candidates.allSatisfy { $0.sourcePageURL == page })
    }

    func testPicturesCannotExhaustVideoSearchLimitBeforeTheMovie() throws {
        let page = url("https://example.com/gallery")
        let pictures = (0..<(DownloadPolicy.maximumCandidates + 20)).map {
            "<img src='https://cdn.example.com/picture\($0).jpg'>"
        }.joined()
        let html = pictures + "<video src='https://cdn.example.com/last.mp4'></video>"
        let videos = MediaDiscovery.candidates(in: html, pageURL: page, videosOnly: true)
        XCTAssertEqual(videos.map(\.url.absoluteString), ["https://cdn.example.com/last.mp4"])
        XCTAssertEqual(try SharedLinkDiscovery.result(from: videos, requestedURL: page).candidates.count, 1)
        // The ordinary all-media page inspection retains its existing behavior.
        let allMedia = MediaDiscovery.candidates(in: html, pageURL: page)
        XCTAssertEqual(allMedia.count, DownloadPolicy.maximumCandidates)
        XCTAssertTrue(allMedia.allSatisfy { $0.kind == .image })
    }

    func testSharedComicPageKeepsStillPicturesAlongsideGIFs() throws {
        let page = url("https://example.com/comic/")
        let html = """
        <meta property="og:image" content="/preview.jpg">
        <article>
          <img src="/loader.gif" data-lazy-src="/page-1.jpg">
          <picture><source srcset="/page-2.webp" type="image/webp"><img src="/page-2.webp"></picture>
          <div style="background-image:url('/page-3.png?sig=a%2Bb&amp;quality=original')"></div>
          <img src="/bonus.gif">
          <img src="http://example.com/insecure.png">
        </article>
        """
        let videoSearch = MediaDiscovery.candidates(in: html, pageURL: page, videosOnly: true)
        XCTAssertEqual(videoSearch.map(\.url.lastPathComponent), ["bonus.gif"])

        let candidates = MediaDiscovery.candidates(in: html, pageURL: page, forSharedLink: true)
        let result = try SharedLinkDiscovery.result(from: candidates, requestedURL: page, includePagePictures: true)
        XCTAssertEqual(result.candidates.map(\.url.lastPathComponent), ["bonus.gif", "page-1.jpg", "page-2.webp", "page-3.png"])
        XCTAssertEqual(result.candidates.last?.url.absoluteString, "https://example.com/page-3.png?sig=a%2Bb&quality=original")
        XCTAssertTrue(result.candidates.allSatisfy { $0.kind == .image && $0.sourcePageURL == page })
    }

    func testSharedPicturesRespectTheLimitAndKeepTheVideoChoice() throws {
        let page = url("https://example.com/gallery")
        let pictures = (0..<(DownloadPolicy.maximumCandidates + 20)).map {
            "<img src='/page-\($0).jpg'>"
        }.joined()
        let html = pictures + "<video src='/last.mp4' poster='/poster.jpg'></video>"
        let mixed = MediaDiscovery.candidates(in: html, pageURL: page, forSharedLink: true)
        let result = try SharedLinkDiscovery.result(from: mixed, requestedURL: page, includePagePictures: true)
        XCTAssertEqual(result.candidates.count, DownloadPolicy.maximumCandidates)
        XCTAssertEqual(result.candidates.first?.url.lastPathComponent, "last.mp4")
        XCTAssertEqual(result.candidates.dropFirst().first?.url.lastPathComponent, "page-0.jpg")
        XCTAssertFalse(result.candidates.contains { $0.url.lastPathComponent == "poster.jpg" })

        let stills = MediaDiscovery.candidates(in: pictures, pageURL: page, forSharedLink: true)
        let gallery = try SharedLinkDiscovery.result(from: stills, requestedURL: page, includePagePictures: true)
        XCTAssertEqual(gallery.candidates.count, DownloadPolicy.maximumCandidates)
        XCTAssertTrue(gallery.candidates.allSatisfy { $0.kind == .image })
    }

    func testOnlyImagesOnAWebpageDoNotBecomeASuccessfulVideoDownload() {
        let page = url("https://example.com/watch")
        let images = [
            candidate("https://cdn.example.com/cover.jpg", .image, source: page),
            candidate("https://cdn.example.com/avatar.png", .image, source: page),
            candidate("https://cdn.example.com/cover.jpg", .video, source: page, mime: "video/mp4"),
            candidate("https://cdn.example.com/movie.mp4", .video, source: page, mime: "image/jpeg")
        ]
        XCTAssertThrowsError(try SharedLinkDiscovery.result(from: images, requestedURL: page)) { error in
            XCTAssertEqual(error as? SharedLinkDiscoveryError, .noVideo)
        }
    }

    func testXResultsRequireTheRequestedPostAndTrustedAttachments() throws {
        let signed = "https://video.twimg.com/tweet_video/Fixture.mp4?token=a%2Bb%26c"
        let otherPost = url("https://x.com/other/status/999")
        let rows = [
            candidate(signed, .video, source: post, mime: "video/mp4"),
            candidate("https://pbs.twimg.com/media/photo.jpg?name=orig", .image, source: post),
            candidate("https://pbs.twimg.com/profile_images/avatar.jpg", .image, source: post),
            candidate("https://video.twimg.com/tweet_video/Other.mp4", .video, source: otherPost),
            candidate("https://video.twimg.com.evil.example/fake.mp4", .video, source: post),
            candidate("https://video.twimg.com/tweet_video/Unowned.mp4", .video),
            candidate("https://video.twimg.com:8443/tweet_video/Port.mp4", .video, source: post),
            candidate("https://pbs.twimg.com/media/cover.jpg", .video, source: post)
        ]
        let result = try SharedLinkDiscovery.result(from: rows, requestedURL: post)
        XCTAssertEqual(result.mode, .xPost)
        XCTAssertEqual(result.pageURL, post)
        XCTAssertEqual(result.candidates.map(\.url.absoluteString), [signed, "https://pbs.twimg.com/media/photo.jpg?name=orig"])
    }

    func testAnXShortLinkRetainsTheResolvedExactPostIdentity() throws {
        let rows = [candidate("https://video.twimg.com/tweet_video/Fixture.mp4", .video, source: post)]
        let result = try SharedLinkDiscovery.result(from: rows, requestedURL: url("https://t.co/fixture"))
        XCTAssertEqual(result.mode, .xPost)
        XCTAssertEqual(result.pageURL, post)
        XCTAssertEqual(result.candidates.first?.sourcePageURL, post)
    }

    func testReelResultKeepsItsIdentityAndCannotUseAnotherReelOrLoginPage() throws {
        let requested = url("https://www.instagram.com/reel/FixtureReel/?share=1")
        let canonical = url("https://instagram.com/reels/FixtureReel/")
        let signed = "https://cdn.example.com/reel.mp4?sig=a%2Bb%26c"
        let rows = [
            candidate(signed, .video, source: canonical, mime: "video/mp4"),
            candidate("https://cdn.example.com/cover.jpg", .image, source: requested),
            candidate("https://cdn.example.com/other.mp4", .video, source: url("https://www.instagram.com/reel/Different/")),
            candidate("https://cdn.example.com/login.mp4", .video, source: url("https://www.instagram.com/accounts/login/")),
            candidate("https://cdn.example.com/unowned.mp4", .video)
        ]
        let result = try SharedLinkDiscovery.result(from: rows, requestedURL: requested)
        XCTAssertEqual(result.mode, .instagramReel)
        XCTAssertEqual(result.candidates.map(\.url.absoluteString), [signed])
        XCTAssertEqual(result.pageURL, canonical)

        let html = "<video src='https://cdn.example.com/other.mp4'></video>"
        XCTAssertTrue(MediaDiscovery.candidates(in: html, pageURL: url("https://www.instagram.com/reel/Different/"),
                                                 requestedURL: requested, videosOnly: true).isEmpty)
    }

    func testProfileAndKnownLoginLinksAreRejectedBeforeAnyNetworkRequest() async {
        for value in ["https://x.com/example", "https://x.com/i/flow/login", "https://x.com:8443/example/status/\(postID)"] {
            do {
                _ = try await SharedLinkDiscovery.inspect(url(value))
                XCTFail("Expected an individual-post requirement.")
            } catch XPostDiscoveryError.choosePost {
                // No network request is needed to reject this input.
            } catch { XCTFail("Unexpected error: \(error)") }
        }
        do {
            _ = try await SharedLinkDiscovery.inspect(url("https://www.instagram.com/accounts/login/?next=/reel/Fixture/"))
            XCTFail("Expected sign-in page rejection before networking.")
        } catch DownloaderError.authenticationRequired {
            // The login page is never inspected for avatars or preview images.
        } catch { XCTFail("Unexpected error: \(error)") }
    }

    func testPlaylistsRemainUnsupportedInsteadOfBecomingMP4Files() async throws {
        let page = url("https://example.com/watch")
        let playlist = "https://cdn.example.com/master.m3u8?signature=original"
        let result = try SharedLinkDiscovery.result(from: [candidate(playlist, .video, source: page, mime: "audio/x-mpegurl")],
                                                    requestedURL: page)
        XCTAssertEqual(result.candidates.count, 1)
        let stream = try XCTUnwrap(result.candidates.first)
        XCTAssertEqual(stream.kind, .stream)
        XCTAssertEqual(stream.url.absoluteString, playlist)
        XCTAssertTrue(result.explanation.contains("playback stream"))
        XCTAssertTrue(result.explanation.contains("complete video file"))
        // Safari's supported X-stream path does not make a generic playlist
        // eligible for native HLS saving or automatic complete-file downloads.
        XCTAssertFalse(HLSDownloadPolicy.canDownload(stream))
        XCTAssertNil(MediaDiscovery.automaticDownloadCandidate(in: result.candidates, requestedURL: page))
        do {
            _ = try await SharedLinkDiscovery.inspect(url(playlist))
            XCTFail("A direct playlist must not be downloaded as a complete video.")
        } catch DownloaderError.unsupportedStream {
            // Unsupported before any network request.
        }
    }

    func testExactXPostHLSCanBeChosenDirectlyFromTheNativeShareResult() throws {
        let original = "https://video.twimg.com/ext_tw_video/123/pu/pl/master.m3u8?sig=a%2Bb%26c"
        let result = try SharedLinkDiscovery.result(from: [candidate(original, .stream, source: post, mime: "application/x-mpegurl")],
                                                    requestedURL: post)
        let stream = try XCTUnwrap(result.candidates.first)
        XCTAssertEqual(stream.kind, .stream)
        XCTAssertEqual(stream.url.absoluteString, original)
        XCTAssertEqual(stream.sourcePageURL, post)
        XCTAssertTrue(HLSDownloadPolicy.canDownload(stream))
        XCTAssertTrue(result.explanation.contains("this Share screen"))
        XCTAssertFalse(result.explanation.contains("Safari"))
        XCTAssertNil(MediaDiscovery.automaticDownloadCandidate(in: result.candidates, requestedURL: post))
    }

    func testYouTubeShareResultsRetainOnlyTheSelectedVideoAndCompleteTrustedFiles() throws {
        let page = url("https://youtu.be/AbCdEfGhI_1?si=share")
        let original = "https://rr1---sn-fixture.googlevideo.com/videoplayback?id=fixture&sig=a%2Bb%26c"
        let other = url("https://youtube.com/watch?v=ZyXwVuTsR_2")
        let rows = [
            candidate(original, .video, source: page, mime: "video/mp4"),
            candidate(original + "&other=1", .video, source: other, mime: "video/mp4"),
            candidate("https://example.com/unrelated.mp4", .video, source: page, mime: "video/mp4"),
            candidate(original + "&n=player-processing", .video, source: page, mime: "video/mp4"),
            candidate(original + "&videoOnly=1", .stream, source: page, mime: "video/mp4")
        ]
        let result = try SharedLinkDiscovery.result(from: rows, requestedURL: page)
        XCTAssertEqual(result.candidates.map(\.url.absoluteString), [original])
        XCTAssertEqual(result.pageURL, page)
        XCTAssertTrue(result.explanation.contains("video and audio"))
        XCTAssertEqual(result.explanation, "Choose an MP4 with video and audio.")
        XCTAssertNil(MediaDiscovery.automaticDownloadCandidate(in: result.candidates, requestedURL: page))
    }

    func testNativeSocialShareErrorsDoNotRequireSafariOrClaimTheVideoIsAbsent() {
        for error in [YouTubeDiscoveryError.unsupportedPlayback, .playerProcessingRequired, .signInRequired,
                      .playerStreamOnly, .verificationRequired, .fileAccessDenied] {
            let message = SharedLinkDiscovery.message(for: error)
            XCTAssertTrue(message.contains("YouTube"))
            XCTAssertFalse(message.contains("Safari"))
            XCTAssertFalse(message.lowercased().contains("no video"))
        }
        for failure in [XPostDiscoveryError.unavailable, .noAttachments, .noDirectVideo] {
            let message = SharedLinkDiscovery.message(for: failure)
            XCTAssertFalse(message.contains("Safari"))
            XCTAssertTrue(message.contains("shared link"))
            XCTAssertFalse(message.contains("login is not included"),
                           "An empty public result does not establish why X withheld the media.")
        }
    }

    func testUnsafeSourcesAndOversizedResultArraysAreRejected() {
        let page = url("https://example.com/watch")
        let invalid = [
            candidate("http://cdn.example.com/movie.mp4", .video, source: page),
            candidate("https://name:secret@cdn.example.com/movie.mp4", .video, source: page),
            candidate("blob:https://example.com/player", .video, source: page),
            candidate("https://cdn.example.com/movie.mp4", .video, source: url("https://x.com/login")),
            candidate("https://cdn.example.com/movie.mp4", .video, source: url("http://example.com/watch")),
            candidate("https://cdn.example.com/movie.mp4", .video, mime: "text/html")
        ]
        XCTAssertThrowsError(try SharedLinkDiscovery.result(from: invalid, requestedURL: page))
        let repeated = Array(repeating: candidate("https://cdn.example.com/a.mp4", .video), count: DownloadPolicy.maximumCandidates + 1)
        XCTAssertThrowsError(try SharedLinkDiscovery.result(from: repeated, requestedURL: page)) { error in
            XCTAssertEqual(error as? SharedLinkDiscoveryError, .tooManySources)
        }
    }

    func testCancelledLookupNeverStartsResolvingTheSharedLink() async {
        let task = Task<PageMediaResult, Error> {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await SharedLinkDiscovery.inspect(URL(string: "https://example.com/would-require-network")!)
        }
        do {
            _ = try await task.value
            XCTFail("Cancelled lookup must stop before discovery.")
        } catch is CancellationError {
            // Deterministic self-cancellation, with no networking.
        } catch { XCTFail("Unexpected error: \(error)") }
    }

    private func url(_ string: String) -> URL { URL(string: string)! }

    private func candidate(_ string: String, _ kind: MediaKind, source: URL? = nil, mime: String? = nil) -> MediaCandidate {
        MediaCandidate(url: url(string), title: "Fixture", kind: kind, sourcePageURL: source, mimeType: mime)
    }
}
