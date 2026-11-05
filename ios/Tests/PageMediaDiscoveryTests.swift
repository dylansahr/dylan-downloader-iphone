import XCTest
import Foundation
@testable import DylanDownloaderCore

/// Safari and WKWebView share this trust boundary. All inputs are synthetic;
/// tests neither contact websites nor require an account or Safari cookies.
final class PageMediaDiscoveryTests: XCTestCase {
    private let postID = "2114152161034600804"
    private var post: String { "https://x.com/example/status/\(postID)?s=46" }

    func testExactPostMP4KeepsSignedURLAndRejectsUntrustedRows() throws {
        let signed = "https://video.twimg.com/ext_tw_video/42/pu/vid/1280x720/movie.mp4?token=a%2Bb%26c&tag=12"
        let rows: [[String: Any]] = [
            ["url": signed, "kind": "video"],
            ["url": signed, "kind": "video"],
            ["url": "https://video.twimg.com.evil.example/fake.mp4", "kind": "video"],
            ["url": "https://name:secret@video.twimg.com/fake.mp4", "kind": "video"],
            ["url": "https://video.twimg.com:8443/fake.mp4", "kind": "video"],
            ["url": "https://pbs.twimg.com/profile_images/123/avatar.jpg", "kind": "image"],
            ["url": "https://pbs.twimg.com/media/cover.jpg", "kind": "video"]
        ]
        let result = try PageMediaDiscovery.parse(snapshot(page: post, mode: "xPost", rows: rows))
        XCTAssertEqual(result.mode, .xPost)
        XCTAssertEqual(result.candidates.count, 1)
        XCTAssertEqual(result.candidates.first?.url.absoluteString, signed)
        XCTAssertEqual(result.candidates.first?.sourcePageURL?.absoluteString, post)
        XCTAssertEqual(result.candidates.first?.kind, .video)
    }

    func testOnlyMatchedTargetPlayerCanUseGIFPosterMapping() throws {
        let rows: [[String: Any]] = [[
            "url": "blob:https://x.com/fixture-player",
            "kind": "video",
            "poster": "https://pbs.twimg.com/tweet_video_thumb/FixtureGIF.jpg?format=jpg&name=small"
        ]]
        let payload = snapshot(page: post, mode: "xPost", rows: rows)
        let result = try PageMediaDiscovery.parse(payload)
        XCTAssertEqual(result.candidates.map(\.url.absoluteString), ["https://video.twimg.com/tweet_video/FixtureGIF.mp4"])
        XCTAssertEqual(result.candidates.first?.kind, .video)

        var unmatched = payload
        unmatched["matchedPost"] = false
        XCTAssertTrue(try PageMediaDiscovery.parse(unmatched).candidates.isEmpty)
        var differentPost = payload
        differentPost["postID"] = "999"
        XCTAssertThrowsError(try PageMediaDiscovery.parse(differentPost))
        var missingMatch = payload
        missingMatch.removeValue(forKey: "matchedPost")
        XCTAssertThrowsError(try PageMediaDiscovery.parse(missingMatch))
    }

    func testXLoginProfileAndIncorrectModeNeverFallBackToGenericImages() {
        let avatar: [[String: Any]] = [["url": "https://pbs.twimg.com/profile_images/123/avatar.jpg", "kind": "image"]]
        let pages = [
            "https://x.com/i/jf/onboarding/web?mode=login",
            "https://x.com/example",
            "https://x.com:8443/example/status/\(postID)"
        ]
        for page in pages {
            XCTAssertThrowsError(try PageMediaDiscovery.parse(snapshot(page: page, mode: "generic", rows: avatar)), page)
        }
        XCTAssertThrowsError(try PageMediaDiscovery.parse(snapshot(page: post, mode: "generic", rows: avatar)))
        XCTAssertThrowsError(try PageMediaDiscovery.parse(snapshot(page: "https://example.com/page", mode: "xPost", rows: avatar)))
    }

    func testStreamingOnlyXPlayerStaysUnsupported() throws {
        let rows: [[String: Any]] = [
            ["url": "blob:https://x.com/fixture", "kind": "video", "poster": "https://pbs.twimg.com/ext_tw_video_thumb/1/pu/img/cover.jpg"],
            ["url": "https://video.twimg.com/ext_tw_video/1/pu/pl/master.m3u8?tag=12", "kind": "video"]
        ]
        let result = try PageMediaDiscovery.parse(snapshot(page: post, mode: "xPost", rows: rows))
        XCTAssertEqual(result.candidates.count, 2)
        XCTAssertTrue(result.candidates.allSatisfy { $0.kind == .stream })
        XCTAssertFalse(result.candidates.contains(where: { $0.kind == .image }))
    }

    func testGenericPagePreservesReviewableSourcesAndRejectsUnsafeURLs() throws {
        let page = "https://example.com/page"
        let signed = "https://cdn.example.com/movie.mp4?signature=x%2By%26z"
        let rows: [[String: Any]] = [
            ["url": signed, "kind": "video", "title": "A\nmovie", "sourceURL": page],
            ["url": "https://cdn.example.com/photo.gif", "kind": "image"],
            ["url": "https://cdn.example.com/download?id=42", "kind": "file"],
            ["url": "javascript:alert(1)", "kind": "video"],
            ["url": "http://cdn.example.com/movie.mp4", "kind": "video"],
            ["url": "https://name:secret@cdn.example.com/movie.mp4", "kind": "video"]
        ]
        let result = try PageMediaDiscovery.parse(snapshot(page: page, mode: "generic", rows: rows))
        XCTAssertEqual(result.mode, .generic)
        XCTAssertEqual(result.candidates.map(\.kind), [.video, .image, .file])
        XCTAssertEqual(result.candidates.first?.url.absoluteString, signed)
        XCTAssertEqual(result.candidates.first?.title, "A movie")
        XCTAssertNil(MediaDiscovery.automaticDownloadCandidate(in: result.candidates, requestedURL: URL(string: page)!))
    }

    func testReelKeepsOnlyVideoAndStreamSources() throws {
        let page = "https://www.instagram.com/reel/FixtureReel/?share=1"
        let signed = "https://cdn.example.com/reel.mp4?sig=a%2Bb%26c"
        let rows: [[String: Any]] = [
            ["url": "https://cdn.example.com/cover.jpg", "kind": "video", "mime": "video/mp4"],
            ["url": "https://cdn.example.com/misleading.mp4", "kind": "image", "mime": "video/mp4"],
            ["url": "https://cdn.example.com/audio.m4a", "kind": "audio"],
            ["url": signed, "kind": "video", "mime": "video/mp4"],
            ["url": "https://cdn.example.com/master.m3u8", "kind": "video", "mime": "audio/x-mpegurl"],
            ["url": "blob:https://www.instagram.com/player", "kind": "stream"]
        ]
        let result = try PageMediaDiscovery.parse(snapshot(page: page, mode: "instagramReel", rows: rows))
        XCTAssertEqual(result.mode, .instagramReel)
        XCTAssertEqual(result.candidates.map(\.kind), [.video, .stream, .stream])
        XCTAssertEqual(result.candidates.first?.url.absoluteString, signed)
        XCTAssertThrowsError(try PageMediaDiscovery.parse(snapshot(page: page, mode: "generic", rows: rows)))
    }

    func testInstagramLoginIsRejectedButPhotoPostsRemainReviewable() throws {
        let photo: [[String: Any]] = [["url": "https://cdn.example.com/photo.jpg", "kind": "image"]]
        XCTAssertThrowsError(try PageMediaDiscovery.parse(snapshot(page: "https://www.instagram.com/accounts/login/?next=/reel/Fixture/", mode: "generic", rows: photo)))
        var payload = snapshot(page: "https://www.instagram.com/p/Fixture/", mode: "generic", rows: photo)
        XCTAssertTrue(try PageMediaDiscovery.parse(payload).candidates.isEmpty, "Generic previews do not establish post ownership.")
        payload["instagramMedia"] = [["code": "Fixture", "original_width": 16, "original_height": 24,
            "image_versions2": ["candidates": [["url": "https://scontent-fixture.cdninstagram.com/photo.jpg"]]]]]
        let result = try PageMediaDiscovery.parse(payload)
        XCTAssertEqual(result.candidates.first?.kind, .image)
    }

    func testMalformedAndOversizedSnapshotsAreRejected() {
        let good = snapshot(page: post, mode: "xPost", rows: [])
        let invalidValues: [(String, Any)] = [
            ("version", 2), ("version", true), ("version", "1"),
            ("pageURL", "http://x.com/example/status/\(postID)"),
            ("pageURL", "https://name:secret@x.com/example/status/\(postID)"),
            ("title", String(repeating: "x", count: 1_201)),
            ("mode", "unknown"), ("items", "not rows"), ("capped", 1), ("matchedPost", 1),
            ("items", Array(repeating: ["url": "https://video.twimg.com/a.mp4", "kind": "video"], count: 21))
        ]
        for (key, value) in invalidValues {
            var invalid = good
            invalid[key] = value
            XCTAssertThrowsError(try PageMediaDiscovery.parse(invalid), key)
        }
        var huge = good
        huge["extra"] = String(repeating: "x", count: DownloadPolicy.maximumHTMLBytes + 1)
        XCTAssertThrowsError(try PageMediaDiscovery.parse(huge))
    }

    func testCaptureEvidenceAllowsAnEmptyResourceTimeline() throws {
        let raw: [String: Any] = ["resourceAPI": "available", "resourceEntries": 0, "resourceMasters": 0,
            "videoPosters": 1, "containerPosters": 0, "missingPosters": 0, "ambiguousPosters": 0,
            "captureState": "captured", "captureMasters": 1]
        let value = try XDiscoveryEvidence.parse(raw)
        XCTAssertEqual(value.resourceEntries, 0)
        XCTAssertEqual(value.captureState, "captured")
        XCTAssertEqual(value.captureMasters, 1)
    }

    func testCaptureEvidenceRejectsIncoherentCountsAndUnmatchedPosts() throws {
        let raw: [String: Any] = ["resourceAPI": "unread", "resourceEntries": 0, "resourceMasters": 0,
            "videoPosters": 0, "containerPosters": 0, "missingPosters": 0, "ambiguousPosters": 0,
            "captureState": "captured", "captureMasters": 1]
        for (key, value) in [("captureMasters", 0 as Any), ("captureMasters", 21 as Any), ("captureMasters", true as Any),
                             ("captureState", "observing" as Any), ("captureState", "unknown" as Any), ("rawURL", "SECRET" as Any)] {
            var invalid = raw; invalid[key] = value
            XCTAssertThrowsError(try XDiscoveryEvidence.parse(invalid))
        }
        var payload = snapshot(page: post, mode: "xPost", rows: [])
        payload["matchedPost"] = false
        payload["xDiscovery"] = raw
        XCTAssertThrowsError(try PageMediaDiscovery.parse(payload))
    }

    func testDiscoveryEvidenceRetainsOnlyKnownBoundedCounts() throws {
        var payload = snapshot(page: post, mode: "xPost", rows: [])
        let evidence: [String: Any] = ["resourceAPI": "available", "resourceEntries": 8, "resourceMasters": 1,
            "videoPosters": 0, "containerPosters": 1, "missingPosters": 0, "ambiguousPosters": 0]
        payload["xVideoState"] = "sourcePending"
        payload["xVideoCount"] = 1
        payload["xDiscovery"] = evidence
        let result = try PageMediaDiscovery.parse(payload)
        XCTAssertEqual(result.xDiscovery?.resourceEntries, 8)
        XCTAssertEqual(result.xDiscovery?.containerPosters, 1)
        let invalidChanges: [(String, Any)] = [("resourceEntries", 501), ("resourceMasters", 9), ("missingPosters", true),
                                      ("containerPosters", 21), ("resourceAPI", "unknown"), ("rawURL", "https://example.test/secret")]
        for change in invalidChanges {
            var invalid = evidence
            invalid[change.0] = change.1
            payload["xDiscovery"] = invalid
            XCTAssertThrowsError(try PageMediaDiscovery.parse(payload))
        }
    }

    func testDiscoveryEvidenceCannotClaimAnUnmatchedPost() throws {
        var payload = snapshot(page: post, mode: "xPost", rows: [])
        payload["matchedPost"] = false
        payload["xDiscovery"] = ["resourceAPI": "available", "resourceEntries": 1, "resourceMasters": 1,
            "videoPosters": 1, "containerPosters": 0, "missingPosters": 0, "ambiguousPosters": 0]
        XCTAssertThrowsError(try PageMediaDiscovery.parse(payload))
        payload.removeValue(forKey: "xDiscovery")
        XCTAssertNil(try PageMediaDiscovery.parse(payload).xDiscovery)
    }

    private func snapshot(page: String, mode: String, rows: [[String: Any]]) -> [String: Any] {
        ["version": 1, "pageURL": page, "title": "Fixture", "mode": mode,
         "postID": postID, "matchedPost": true, "items": rows, "capped": false]
    }

    func testObservedPlayerWithoutSourceRemainsVisibleEvidenceWithoutGuessedURL() throws {
        var payload = snapshot(page: post, mode: "xPost", rows: [])
        payload["xVideoState"] = "sourcePending"
        payload["xVideoCount"] = 1
        let result = try PageMediaDiscovery.parse(payload)
        XCTAssertEqual(result.xVideoState, .sourcePending)
        XCTAssertEqual(result.xVideoCount, 1)
        XCTAssertTrue(result.candidates.isEmpty)
        XCTAssertTrue(result.explanation.contains("video player was found"))
        XCTAssertTrue(SafariPageRecovery.needsPublicVideoLookup(result))
    }

    func testUnusablePlayerSourceIsNotClaimedToBeAMissingVideo() throws {
        var payload = snapshot(page: post, mode: "xPost", rows: [[
            "url": "https://untrusted.example/player", "kind": "video"
        ]])
        payload["xVideoState"] = "sourceAvailable"
        payload["xVideoCount"] = 1
        let result = try PageMediaDiscovery.parse(payload)
        XCTAssertEqual(result.xVideoState, .sourceAvailable)
        XCTAssertTrue(result.candidates.isEmpty)
        XCTAssertTrue(result.explanation.contains("video player was found"))
    }

    func testPlayerDiagnosticsAreBoundedAndCannotClaimAnotherPost() throws {
        var good = snapshot(page: post, mode: "xPost", rows: [])
        good["xVideoState"] = "sourcePending"
        good["xVideoCount"] = 1
        let invalidCounts: [Any] = [true, -1, 0, 1.5, 21, "1"]
        for badCount in invalidCounts {
            var bad = good
            bad["xVideoCount"] = badCount
            XCTAssertThrowsError(try PageMediaDiscovery.parse(bad))
        }
        for change in ["unknown", "none"] {
            var bad = good
            bad["xVideoState"] = change
            XCTAssertThrowsError(try PageMediaDiscovery.parse(bad))
        }
        var unmatched = good
        unmatched["matchedPost"] = false
        XCTAssertThrowsError(try PageMediaDiscovery.parse(unmatched))
        for missing in ["xVideoState", "xVideoCount"] {
            var bad = good
            bad.removeValue(forKey: missing)
            XCTAssertThrowsError(try PageMediaDiscovery.parse(bad))
        }
    }

    func testMissingArticleAndLegacySnapshotRemainDistinctFromObservedPlayer() throws {
        var unmatched = snapshot(page: post, mode: "xPost", rows: [])
        unmatched["matchedPost"] = false
        unmatched["xVideoState"] = "none"
        unmatched["xVideoCount"] = 0
        let unknown = try PageMediaDiscovery.parse(unmatched)
        XCTAssertEqual(unknown.xVideoState, XPageVideoState.none)
        XCTAssertEqual(unknown.xVideoCount, 0)
        XCTAssertTrue(unknown.explanation.contains("could not identify"))
        let legacy = try PageMediaDiscovery.parse(snapshot(page: post, mode: "xPost", rows: []))
        XCTAssertNil(legacy.xVideoState)
        XCTAssertTrue(legacy.candidates.isEmpty)
    }
}
