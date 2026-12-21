import XCTest
import Foundation
@testable import DylanDownloaderCore

final class SafariPageRecoveryTests: XCTestCase {
    private let post = URL(string: "https://x.com/example/status/2114152161034600804")!

    func testVxTwitterPageLooksUpTheOriginalPostInsteadOfSavingItsPreview() async throws {
        let mirror = try XCTUnwrap(URL(string: "https://vxtwitter.com/example/status/2114152161034600804?a=fixture&s=19"))
        let preview = MediaCandidate(url: URL(string: "https://pbs.twimg.com/media/preview.jpg")!,
                                     title: "Embed preview", kind: .image, sourcePageURL: mirror)
        let snapshot = PageMediaResult(pageURL: mirror, candidates: [preview], mode: .generic,
                                      explanation: "Preview", capped: false)
        let photo = MediaCandidate(url: URL(string: "https://pbs.twimg.com/media/attachment.jpg?name=orig")!,
                                   title: "Post photo", kind: .image, sourcePageURL: post)
        let publicPost = page(candidates: [photo])
        XCTAssertTrue(SafariPageRecovery.needsPublicVideoLookup(snapshot))
        let result = try await SafariPageRecovery.resolve(snapshot) { shared in
            XCTAssertEqual(shared, mirror)
            return publicPost
        }
        XCTAssertEqual(result.pageURL, post)
        XCTAssertEqual(result.mode, .xPost)
        XCTAssertEqual(result.candidates.map(\.url), [photo.url])
    }

    func testYouTubeShareRequiresExactVideoInsteadOfSafariThumbnail() async throws {
        let watch = URL(string: "https://www.youtube.com/watch?v=AbCdEfGh123")!
        let poster = MediaCandidate(url: URL(string: "https://i.ytimg.com/vi/AbCdEfGh123/default.jpg")!,
                                    title: "Thumbnail", kind: .image, sourcePageURL: watch)
        let snapshot = PageMediaResult(pageURL: watch, candidates: [poster], mode: .generic, explanation: "Photos", capped: false)
        let file = MediaCandidate(url: URL(string: "https://rr1---sn-fixture.googlevideo.com/videoplayback?sig=fixture")!,
                                  title: "Video", kind: .video, sourcePageURL: watch, mimeType: "video/mp4")
        let found = PageMediaResult(pageURL: watch, candidates: [file, poster], mode: .generic, explanation: "Video", capped: false)
        let result = try await SafariPageRecovery.resolve(snapshot) { shared in
            XCTAssertEqual(shared, watch)
            return found
        }
        XCTAssertEqual(result.candidates.map(\.url), [file.url])
        do {
            _ = try await SafariPageRecovery.resolve(snapshot) { _ in throw YouTubeDiscoveryError.fileAccessDenied }
            XCTFail("A thumbnail must never hide a refused YouTube video lookup.")
        } catch let error as YouTubeDiscoveryError {
            XCTAssertEqual(error, .fileAccessDenied)
        }
    }

    func testPendingPlayerRecoversOneExactPostFileWithoutChangingSignedURL() async throws {
        let original = pendingPage()
        let signed = URL(string: "https://video.twimg.com/ext_tw_video/42/pu/vid/1280x720/video.mp4?sig=a%2Bb%26c")!
        let recovered = page(candidates: [video(signed)])
        let calls = Calls()
        let result = try await SafariPageRecovery.resolve(original) { url in
            await calls.record(url)
            return recovered
        }
        let requested = await calls.urls
        XCTAssertEqual(requested, [post])
        XCTAssertEqual(result.candidates.map(\.url), [signed])
        XCTAssertEqual(result.pageURL, post)
        XCTAssertEqual(result.candidates.first?.sourcePageURL, post)
    }

    func testUsableMP4AndHLSNeverTriggerAnotherLookup() async throws {
        let calls = Calls()
        let urls = ["https://video.twimg.com/video.mp4?token=untouched", "https://video.twimg.com/playlist.m3u8?token=untouched"]
        for raw in urls {
            let source = URL(string: raw)!
            let original = page(candidates: [video(source, kind: source.pathExtension == "mp4" ? .video : .stream)])
            let result = try await SafariPageRecovery.resolve(original) { url in
                await calls.record(url)
                throw XPostDiscoveryError.unavailable
            }
            XCTAssertEqual(result.candidates, original.candidates)
        }
        let requested = await calls.urls
        XCTAssertTrue(requested.isEmpty)
    }

    func testLookupFailureRetainsObservedPlayerAndDoesNotRetryRateLimit() async throws {
        let original = pendingPage()
        let calls = Calls()
        let result = try await SafariPageRecovery.resolve(original) { url in
            await calls.record(url)
            throw XPostDiscoveryError.rateLimited
        }
        let requested = await calls.urls
        XCTAssertEqual(requested.count, 1)
        XCTAssertTrue(result.explanation.contains(SharedLinkDiscovery.message(for: XPostDiscoveryError.rateLimited)))
        XCTAssertEqual(result.xVideoState, .sourcePending)
        XCTAssertEqual(result.xVideoCount, 1)
        XCTAssertTrue(result.explanation.hasPrefix(original.explanation))
        XCTAssertTrue(result.candidates.isEmpty)
    }

    func testOtherPostsUntrustedSourcesAndThumbnailsCannotReplacePlayer() async throws {
        let original = pendingPage()
        let other = URL(string: "https://x.com/other/status/999")!
        let source = URL(string: "https://video.twimg.com/video.mp4")!
        let responses = [
            PageMediaResult(pageURL: other, candidates: [MediaCandidate(url: source, title: "Other post", kind: .video, sourcePageURL: other)], mode: .xPost, explanation: "other", capped: false),
            page(candidates: [MediaCandidate(url: source, title: "Other source", kind: .video, sourcePageURL: other)]),
            page(candidates: [video(URL(string: "https://video.twimg.com.evil.example/video.mp4")!)]),
            page(candidates: [MediaCandidate(url: URL(string: "https://pbs.twimg.com/media/cover.jpg")!, title: "Photo", kind: .image, sourcePageURL: post)])
        ]
        for response in responses {
            let result = try await SafariPageRecovery.resolve(original) { _ in response }
            XCTAssertTrue(result.candidates.isEmpty)
            XCTAssertEqual(result.xVideoState, .sourcePending)
            XCTAssertTrue(result.explanation.hasPrefix(original.explanation))
        }
    }

    func testCancellationIsNotConvertedIntoAnEmptyVideoResult() async {
        do {
            _ = try await SafariPageRecovery.resolve(pendingPage()) { _ in throw CancellationError() }
            XCTFail("Expected cancellation to reach the action lifecycle")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }

    func testPhotoOnlyAndGenericPagesDoNotGetAnUnrelatedPublicLookup() async throws {
        let photo = MediaCandidate(url: URL(string: "https://pbs.twimg.com/media/photo.jpg")!, title: "Photo", kind: .image, sourcePageURL: post)
        let originals = [page(candidates: [photo]), PageMediaResult(pageURL: URL(string: "https://example.com/page")!, candidates: [], mode: .generic, explanation: "Empty", capped: false)]
        let calls = Calls()
        for original in originals {
            let result = try await SafariPageRecovery.resolve(original) { url in
                await calls.record(url)
                throw XPostDiscoveryError.unavailable
            }
            XCTAssertEqual(result.candidates, original.candidates)
        }
        let requested = await calls.urls
        XCTAssertTrue(requested.isEmpty)
    }

    private func page(candidates: [MediaCandidate]) -> PageMediaResult {
        PageMediaResult(pageURL: post, candidates: candidates, mode: .xPost, explanation: "Fixture", capped: false)
    }

    private func pendingPage() -> PageMediaResult {
        PageMediaResult(pageURL: post, candidates: [], mode: .xPost,
                        explanation: "A video player was found; its source is still loading.", capped: false,
                        xVideoState: .sourcePending, xVideoCount: 1)
    }

    private func video(_ url: URL, kind: MediaKind = .video) -> MediaCandidate {
        MediaCandidate(url: url, title: "Exact-post video", kind: kind, sourcePageURL: post)
    }

    private actor Calls {
        var urls: [URL] = []
        func record(_ url: URL) { urls.append(url) }
    }
}
