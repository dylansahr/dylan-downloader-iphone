import XCTest
import Foundation
@testable import DylanDownloaderCore

final class ExperienceTests: XCTestCase {
    func testDiagnosticReportSurvivesAnInterruptedShare() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let request = UUID()
        let operation = UUID()
        let start = Date()
        let writer = try DiagnosticsJournal(directory: directory, includesShare: true)
        writer.append(.init(date: start, source: .share, kind: .openedShare, message: "Share request opened",
                            operation: nil, shareRequest: request, elapsedMilliseconds: nil))
        writer.append(.init(date: start.addingTimeInterval(0.25), source: .share, kind: .stage,
                            message: "Encoding the video with post details", operation: operation,
                            shareRequest: request, elapsedMilliseconds: 250))
        writer.append(.init(date: start.addingTimeInterval(1.5), source: .share, kind: .stage,
                            message: "Importing the post card into Photos", operation: operation,
                            shareRequest: request, elapsedMilliseconds: 1_500))
        let error = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut,
                            userInfo: [NSLocalizedDescriptionKey: "https://example.test/a?token=PRIVATE"])
        let code = DownloadDiagnostics.errorCode(error)
        writer.append(.init(date: start.addingTimeInterval(2), source: .share, kind: .failure,
                            message: code, operation: operation, shareRequest: request, elapsedMilliseconds: 2_000))

        let reader = try DiagnosticsJournal(directory: directory, includesShare: true)
        XCTAssertEqual(reader.recentEntries().map(\.shareRequest), [request, request, request, request])
        let report = reader.report()
        XCTAssertTrue(report.contains("Latest Share request: NSURLErrorDomain -1001"))
        XCTAssertTrue(report.contains("+2000 ms"))
        XCTAssertTrue(report.contains("1250 ms spent in this step"))
        XCTAssertFalse(report.contains("PRIVATE"))
        XCTAssertFalse(report.contains("Finished Share"))

        let next = UUID()
        writer.append(.init(date: start.addingTimeInterval(3), source: .share, kind: .openedShare,
                            message: "Share request opened", operation: nil, shareRequest: next, elapsedMilliseconds: nil))
        writer.append(.init(date: start.addingTimeInterval(4), source: .share, kind: .stage,
                            message: "savedPhotos", operation: nil, shareRequest: next, elapsedMilliseconds: nil))
        writer.append(.init(date: start.addingTimeInterval(5), source: .share, kind: .finishedShare,
                            message: "Requested a normal return to the sharing app", operation: nil, shareRequest: next, elapsedMilliseconds: nil))
        let updatedReport = reader.report()
        XCTAssertTrue(updatedReport.contains("Latest Share request: Saved to Photos"))
        XCTAssertTrue(updatedReport.contains("Earlier error: NSURLErrorDomain -1001"))
        XCTAssertTrue(updatedReport.split(separator: "\n").contains { line in
            line.hasPrefix("Earlier error:") && line.contains("Share \(request.uuidString.prefix(8))")
        })
    }

    func testClearingDiagnosticsRemovesAppAndShareHistoryAndAllowsNewEvents() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let app = try DiagnosticsJournal(directory: directory, includesShare: true)
        let share = try DiagnosticsJournal(directory: directory, includesShare: true)
        let start = Date()
        let request = UUID()
        app.append(.init(date: start, source: .app, kind: .system, message: "Old iOS diagnostic",
                         operation: nil, shareRequest: nil, elapsedMilliseconds: nil))
        share.append(.init(date: start.addingTimeInterval(1), source: .share, kind: .openedShare,
                           message: "Old Share request", operation: nil, shareRequest: request, elapsedMilliseconds: nil))
        share.append(.init(date: start.addingTimeInterval(2), source: .share, kind: .failure,
                           message: "Old Share failure", operation: nil, shareRequest: request, elapsedMilliseconds: nil))
        XCTAssertEqual(app.recentEntries().count, 3)

        try app.clearHistory()
        try app.clearHistory()
        XCTAssertTrue(share.recentEntries().isEmpty)
        let reopened = try DiagnosticsJournal(directory: directory, includesShare: true)
        let emptyReport = reopened.report()
        XCTAssertTrue(emptyReport.contains("Recent events: 0"))
        XCTAssertFalse(emptyReport.contains("Old "))
        XCTAssertFalse(emptyReport.contains("Latest error:"))
        XCTAssertFalse(emptyReport.contains("Latest Share request:"))
        XCTAssertFalse(emptyReport.contains("Latest iOS event:"))

        share.append(.init(date: start.addingTimeInterval(3), source: .share, kind: .activity,
                           message: "New Share activity", operation: nil, shareRequest: nil, elapsedMilliseconds: nil))
        app.append(.init(date: start.addingTimeInterval(4), source: .app, kind: .activity,
                         message: "New app activity", operation: nil, shareRequest: nil, elapsedMilliseconds: nil))
        XCTAssertEqual(reopened.recentEntries().map(\.message), ["New Share activity", "New app activity"])
        app.append(.init(date: start.addingTimeInterval(5), source: .app, kind: .gifBatch,
                         message: "2 converted, 1 failed, 0 stopped · 320 ms",
                         operation: UUID(), shareRequest: nil, elapsedMilliseconds: nil))
        XCTAssertTrue(reopened.report().contains("Latest GIF batch: 2 converted, 1 failed, 0 stopped · 320 ms"))
    }

    func testFailedPostDiagnosticsKeepOnlyTheRecognizedPostLink() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = try DiagnosticsJournal(directory: directory, includesShare: true)
        let post = URL(string: "https://x.com/fixture/status/123456789?a=PRIVATE&s=46#PRIVATE")!
        let cleanPost = "https://x.com/fixture/status/123456789"
        let failure = XPostLookupFailure(pageURL: post, underlying: FxEmbedLookupError.httpStatus(404))
        var timeline = DownloadDiagnostics.Timeline()
        timeline.record("Looking for media")
        timeline.recordFailure(failure)
        let code = DownloadDiagnostics.errorCode(failure)
        XCTAssertEqual(code, "FxEmbedLookupError 404")
        XCTAssertEqual(timeline.postURL?.absoluteString, cleanPost)
        journal.append(.init(date: Date(), source: .share, kind: .failure, message: code,
                             operation: timeline.id, shareRequest: UUID(), elapsedMilliseconds: 100, postURL: post))
        XCTAssertEqual(journal.recentEntries().first?.postURL?.absoluteString, cleanPost)
        let report = journal.report()
        XCTAssertTrue(report.contains("Failed post: " + cleanPost))
        XCTAssertFalse(report.contains("PRIVATE"))
        let copied = DownloadDiagnostics.report(candidate: nil, stage: "Lookup", error: code, timeline: timeline)
        XCTAssertTrue(copied.contains("Failed post: " + cleanPost))
        XCTAssertFalse(copied.contains("PRIVATE"))
        XCTAssertNil(DiagnosticsJournal.postLink(URL(string: "https://video.twimg.com/video.mp4?token=PRIVATE")))
        XCTAssertEqual(DiagnosticsJournal.postLink(URL(string: "https://www.instagram.com/reels/Fixture/?s=46"))?.absoluteString,
                       "https://www.instagram.com/reels/Fixture/")
        XCTAssertEqual(DiagnosticsJournal.postLink(URL(string: "https://www.youtube.com/watch?v=AbCdEfGh123&token=PRIVATE"))?.absoluteString,
                       "https://www.youtube.com/watch?v=AbCdEfGh123")
    }

    func testGIFSelectionAcceptsVideosAndRealGIFsWithoutTreatingCoversAsAnimations() {
        let video = MediaCandidate(url: URL(string: "https://media.example.test/animation.mp4")!, title: "Video", kind: .video)
        let gif = MediaCandidate(url: URL(string: "https://media.example.test/animation.gif")!, title: "GIF", kind: .image, mimeType: "image/gif")
        let opaque = MediaCandidate(url: URL(string: "https://media.example.test/animation")!, title: "GIF", kind: .image, mimeType: "image/gif")
        let cover = MediaCandidate(url: gif.url, title: "Cover", kind: .image, isCover: true)
        let picture = MediaCandidate(url: URL(string: "https://media.example.test/picture.webp")!, title: "Picture", kind: .image)
        XCTAssertTrue([video, gif, opaque].allSatisfy { $0.canSaveAsGIF })
        XCTAssertTrue(gif.isOriginalGIF); XCTAssertFalse(gif.canConvertToGIF)
        XCTAssertFalse(video.isOriginalGIF)
        XCTAssertFalse(cover.canSaveAsGIF); XCTAssertFalse(picture.canSaveAsGIF)
    }
    func testAnimationMetadataRecognizesNonstandardMP4WithoutGuessingNormalVideos() {
        let url = URL(string: "https://video.twimg.com/ext_tw_video/clip.mp4")!
        XCTAssertTrue(MediaCandidate(url: url, title: "Animation", kind: .video, animated: true).canConvertToGIF)
        let ordinary = MediaCandidate(url: url, title: "Ordinary video", kind: .video)
        XCTAssertTrue(ordinary.canConvertToGIF)
        XCTAssertFalse(ordinary.isAnimation, "Conversion eligibility must not mislabel a normal video as an animation.")
        XCTAssertFalse(MediaCandidate(url: URL(string: "https://example.test/a.jpg")!, title: "Photo", kind: .image).canConvertToGIF)
    }
    func testLookupDiagnosticsKeepHostAndMarkUnidentifiedAnimationUnknown() {
        let source = URL(string: "https://x.com/fixture/status/123456789?token=PRIVATE")!
        let blob = MediaCandidate(url: URL(string: "blob:https://x.com/SECRET_PLAYER")!, title: "Secret title", kind: .stream)
        let page = PageMediaResult(pageURL: source, candidates: [blob], mode: .xPost,
            explanation: "Observed player", capped: false, xVideoState: .sourcePending, xVideoCount: 1,
            xDiscovery: XDiscoveryEvidence(resourceAPI: "available", resourceEntries: 8, resourceMasters: 0,
                videoPosters: 0, containerPosters: 0, missingPosters: 1, ambiguousPosters: 0))
        let text = DownloadDiagnostics.report(candidate: nil, sourceURL: source, stage: "lookup",
                                               error: "Public lookup did not expose media", page: page)
        XCTAssertTrue(text.contains("Source host: x.com"))
        XCTAssertTrue(text.contains("Animation: unknown"))
        XCTAssertTrue(text.contains("Failed post: https://x.com/fixture/status/123456789\n"))
        XCTAssertFalse(text.contains("PRIVATE"))
        XCTAssertTrue(text.contains("Players detected: 1"))
        XCTAssertTrue(text.contains("Player source state: sourcePending"))
        XCTAssertTrue(text.contains("browser-only=1"))
        XCTAssertTrue(text.contains("Resource metadata: available; entries=8; master-playlists=0"))
        XCTAssertTrue(text.contains("missing=1"))
        XCTAssertFalse(text.contains("SECRET_PLAYER"))
        XCTAssertFalse(text.contains("Secret title"))
    }
    func testLegacyCandidatesDecodeWithoutNewFields() throws {
        let old = Data(#"{"url":"https://example.test/original.mp4","title":"Old","kind":"video"}"#.utf8)
        let candidate = try JSONDecoder().decode(MediaCandidate.self, from: old)
        XCTAssertNil(candidate.animated)
        XCTAssertNil(candidate.previewURL)
        XCTAssertNil(candidate.byteCount)
        XCTAssertTrue(candidate.isDownloadable)
    }
    func testDiagnosticsRemoveSignedURLsAndDoNotIncludeCredentials() throws {
        let candidate = MediaCandidate(url: URL(string: "https://video.twimg.com/clip.mp4?token=SECRET")!, title: "Private title", kind: .video)
        var timeline = DownloadDiagnostics.Timeline()
        timeline.record("Waiting for server at https://video.twimg.com/clip.mp4?token=SECRET")
        timeline.received(123, expected: 192)
        timeline.record("Writing GIF frames")
        timeline.apply(.frames(7, 19))
        timeline.recordFailure(NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut,
                                       userInfo: [NSLocalizedDescriptionKey: "SECRET https://media.example.test/private"]))
        let reloaded = try JSONDecoder().decode(DownloadDiagnostics.Timeline.self, from: JSONEncoder().encode(timeline))
        let text = DownloadDiagnostics.report(candidate: candidate, stage: "download", bytes: 123,
            error: "Failed https://video.twimg.com/clip.mp4?token=SECRET", timeline: reloaded)
        XCTAssertFalse(text.contains("SECRET"))
        XCTAssertFalse(text.contains("Private title"))
        XCTAssertFalse(text.contains("https://"))
        XCTAssertTrue(text.contains("123"))
        XCTAssertTrue(text.contains("Frame progress: 7 of 19 frames"))
        XCTAssertTrue(text.contains("Failed step and code: Writing GIF frames · NSURLErrorDomain -1001"))
        XCTAssertTrue(text.contains("Transfer progress: 123 of 192 bytes"))
    }
    func testChoiceDiagnosticsDistinguishGIFOutputAndLookupStatusFromErrors() {
        let clip = MediaCandidate(url: URL(string: "https://video.twimg.com/clip.mp4")!,
                                  title: "Animation", kind: .video, animated: true)
        var timeline = DownloadDiagnostics.Timeline()
        timeline.record("Public lookup")
        timeline.record("Choices available")
        let status = "Found this post’s public attachments. Choose the file you want to save."
        let report = DownloadDiagnostics.report(candidate: clip, stage: "choices", bytes: 16, expectedBytes: 32,
                                                status: status, timeline: timeline)
        XCTAssertEqual(clip.defaultSaveTitle, "Save GIF")
        XCTAssertFalse(clip.choiceSubtitle.contains("MP4"))
        XCTAssertTrue(report.contains("Default save format: GIF\nSource file format: MP4"))
        XCTAssertTrue(report.contains("Bytes received: 16 of 32"))
        XCTAssertTrue(report.contains("Status: " + status))
        XCTAssertTrue(report.contains("Error: None"))
        XCTAssertTrue(report.contains("Stage timings:"))
        let failure = DownloadDiagnostics.report(candidate: clip, stage: "failed",
                                                 error: "HTTP 403\nAuthorization: Bearer private-value")
        XCTAssertTrue(failure.contains("Error: HTTP 403"))
        XCTAssertFalse(failure.contains("private-value"))
    }
    func testPreviewRequiresHTTPSWithoutEmbeddedCredentials() {
        XCTAssertNil(MediaCandidate.checkedPreview("http://example.test/a.jpg"))
        XCTAssertNil(MediaCandidate.checkedPreview("https://user:secret@example.test/a.jpg"))
        XCTAssertNotNil(MediaCandidate.checkedPreview("https://pbs.twimg.com/media/preview.jpg"))
    }
    func testPublicResponseCacheExpiresAndKeepsPostIdentitySeparate() async {
        let cache = XPostResponseCache()
        let now = Date()
        await cache.insert(Data([1, 2, 3]), for: "123", now: now)
        let hit = await cache.value(for: "123", now: now.addingTimeInterval(1))
        let other = await cache.value(for: "124", now: now.addingTimeInterval(1))
        let expired = await cache.value(for: "123", now: now.addingTimeInterval(16))
        XCTAssertEqual(hit, Data([1, 2, 3]))
        XCTAssertNil(other)
        XCTAssertNil(expired)
    }
    func testBestVariantOfOnePlayerDoesNotHideDifferentVideos() throws {
        let payload: [String: Any] = ["version": 1, "pageURL": "https://example.test/watch", "title": "Two videos", "mode": "generic", "capped": false,
            "items": [
                ["url": "https://example.test/low.mp4?sig=original", "kind": "video", "assetGroup": "0:0", "quality": ["resolution": "480p"]],
                ["url": "https://example.test/high.mp4?sig=original", "kind": "video", "assetGroup": "0:0", "quality": ["resolution": "1080p"]],
                ["url": "https://example.test/other.mp4", "kind": "video", "assetGroup": "0:1"]
            ]]
        let result = try PageMediaDiscovery.parse(payload)
        XCTAssertEqual(result.candidates.count, 2)
        XCTAssertEqual(result.candidates.first?.url.absoluteString, "https://example.test/high.mp4?sig=original")
        XCTAssertTrue(result.candidates.contains { $0.url.lastPathComponent == "other.mp4" })
    }

    func testPostMetadataMarksAnimationAndRetainsItsPreview() throws {
        let post = URL(string: "https://x.com/fixture/status/123456789")!
        let root: [String: Any] = ["id_str": "123456789", "mediaDetails": [[
            "type": "animated_gif", "media_url_https": "https://pbs.twimg.com/media/thumbnail.jpg",
            "video_info": ["variants": [["url": "https://video.twimg.com/ext_tw_video/animation.mp4", "content_type": "video/mp4"]]]
        ]]]
        let data = try JSONSerialization.data(withJSONObject: root)
        let result = try XPostDiscovery.candidates(in: data, for: post)
        XCTAssertEqual(result.count, 1)
        XCTAssertTrue(try XCTUnwrap(result.first).canConvertToGIF)
        XCTAssertEqual(result.first?.previewURL?.host, "pbs.twimg.com")
    }

}
