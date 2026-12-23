import XCTest
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import DylanDownloaderCore

final class CoreTests: XCTestCase {
    func testVideoReferencesRejectHTMLAndKeepOnlyOneCopyOfTheSameHTTPFile() {
        let page = URL(string: "https://example.test/video")!
        let html = """
            <video src="/watch.html"></video>
            <video><source src="/still.jpg" type="video/mp4"><source src="/preview" type="text/html">
            <source src="/movie.mp4?sig=a%2Bb" type="video/mp4"></video>
            <a href="/movie.mp4?sig=a%2Bb#t=5">Same file</a>
            <a href="/movie.mp4?sig=other">Different signed file</a>
            """
        let candidates = MediaDiscovery.candidates(in: html, pageURL: page)
        XCTAssertEqual(Set(candidates.map(\.url.absoluteString)),
                       ["https://example.test/movie.mp4?sig=a%2Bb", "https://example.test/movie.mp4?sig=other"])
    }

    private let page = URL(string: "https://example.com/posts/one/index.html")!
    private let tinyGIF = Data(base64Encoded: "R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7")!

    func testURLValidationRejectsCredentialsSchemesAndPublicHTTP() throws {
        for value in ["javascript:alert(1)", "file:///etc/passwd", "data:image/gif,abc", "blob:https://example.com/id", "https://name:secret@example.com/video.mp4", "http://example.com/video.mp4", "https:///", "https://example.com:70000/a"] {
            XCTAssertThrowsError(try MediaDiscovery.validatedURL(value), value)
        }
        let valid = try MediaDiscovery.validatedURL("  https://example.com/a.gif?token=a%26b#fragment \n")
        XCTAssertEqual(valid.absoluteString, "https://example.com/a.gif?token=a%26b")
    }

    func testStreamsHavePriorityOverMisleadingVideoType() {
        XCTAssertEqual(MediaDiscovery.kind(for: URL(string: "https://example.com/a.m3u8?name=.mp4")!, mimeType: "video/mp4"), .stream)
        XCTAssertEqual(MediaDiscovery.kind(for: URL(string: "https://example.com/a")!, mimeType: "Application/Dash+XML; charset=utf-8"), .stream)
        XCTAssertEqual(MediaDiscovery.kind(for: URL(string: "blob:https://example.com/id")!), .stream)
        XCTAssertEqual(MediaDiscovery.kind(for: URL(string: "https://example.com/get")!, mimeType: "IMAGE/GIF"), .image)
    }

    func testPhotosOnlyHistoryMarkerIsBackwardCompatible() throws {
        let movie = MediaCandidate(url: URL(string: "https://video.twimg.com/tweet_video/FixtureGIF.mp4")!,
                                   title: "X GIF", kind: .video, mimeType: "video/mp4")
        let old = DownloadItem(candidate: movie, status: .completed, filename: "FixtureGIF.mp4")
        let oldData = try JSONEncoder().encode(old)
        let readOld = try JSONDecoder().decode(DownloadItem.self, from: oldData)
        XCTAssertNil(readOld.savedToPhotos)
        var updated = readOld
        updated.savedToPhotos = true
        updated.filename = nil
        let restored = try JSONDecoder().decode(DownloadItem.self, from: JSONEncoder().encode(updated))
        XCTAssertEqual(restored.savedToPhotos, true)
        XCTAssertNil(restored.filename)
        XCTAssertTrue(XPostDiscovery.isGIFVideoURL(movie.url), "X GIF identity is separate from its MP4 file format")
        XCTAssertEqual(movie.formatLabel, "MP4")
    }

    func testAutomaticDownloadPreservesOneDirectFileAndItsSignedURL() {
        let url = URL(string: "https://cdn.example.com/original.gif?sig=a%2Bb%26c&name=original")!
        let candidate = MediaCandidate(url: url, title: "Original GIF", kind: .image, mimeType: "image/gif")
        XCTAssertEqual(MediaDiscovery.automaticDownloadCandidate(in: [candidate], requestedURL: url), candidate)
        // An extensionless link may resolve to a direct file on another host.
        XCTAssertEqual(MediaDiscovery.automaticDownloadCandidate(in: [candidate], requestedURL: URL(string: "https://example.com/download/one")!), candidate)
        XCTAssertEqual(candidate.url.absoluteString, "https://cdn.example.com/original.gif?sig=a%2Bb%26c&name=original")
    }

    func testAutomaticDownloadRequiresExactlyOneSafeCompleteResult() {
        let photo = MediaCandidate(url: URL(string: "https://example.com/photo.jpg")!, title: "Photo", kind: .image)
        let movie = MediaCandidate(url: URL(string: "https://example.com/movie.mp4")!, title: "Movie", kind: .video)
        XCTAssertNil(MediaDiscovery.automaticDownloadCandidate(in: [], requestedURL: page))
        XCTAssertNil(MediaDiscovery.automaticDownloadCandidate(in: [photo, movie], requestedURL: page))
        let rejected = [
            MediaCandidate(url: movie.url, title: "Unsupported", kind: .stream),
            MediaCandidate(url: URL(string: "https://example.com/movie.m3u8")!, title: "Playlist", kind: .video, mimeType: "video/mp4"),
            MediaCandidate(url: movie.url, title: "DASH", kind: .video, mimeType: "application/dash+xml"),
            MediaCandidate(url: URL(string: "blob:https://example.com/player")!, title: "Player", kind: .video),
            MediaCandidate(url: URL(string: "http://example.com/movie.mp4")!, title: "Unsecured", kind: .video),
            MediaCandidate(url: URL(string: "https://name:secret@example.com/movie.mp4")!, title: "Credentials", kind: .video)
        ]
        for candidate in rejected {
            XCTAssertNil(MediaDiscovery.automaticDownloadCandidate(in: [candidate], requestedURL: page), candidate.title)
            // Count all results: a photo cannot substitute for a missing movie.
            XCTAssertNil(MediaDiscovery.automaticDownloadCandidate(in: [photo, candidate], requestedURL: page), candidate.title)
        }
    }

    func testAutomaticDownloadLeavesALoneWebpagePreviewForReview() {
        let found = MediaDiscovery.candidates(in: #"<meta property="og:image" content="/logo.jpg">"#, pageURL: page)
        XCTAssertEqual(found.count, 1)
        XCTAssertNil(MediaDiscovery.automaticDownloadCandidate(in: found, requestedURL: page))
        XCTAssertNil(MediaDiscovery.automaticDownloadCandidate(in: found, requestedURL: URL(string: "https://example.com/short")!))
    }

    func testAutomaticDownloadRequiresMetadataForTheRequestedXPost() throws {
        let post = URL(string: "https://x.com/example/status/1234567890123456789")!
        let signedURL = "https://video.twimg.com/tweet_video/FixtureGIF.mp4?sig=a%2Bb%26c"
        let payload: [String: Any] = [
            "id_str": "1234567890123456789",
            "mediaDetails": [["type": "animated_gif", "video_info": ["variants": [[
                "content_type": "video/mp4", "url": signedURL
            ]]]]]
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let found = try XPostDiscovery.candidates(in: data, for: post)
        let selected = try XCTUnwrap(MediaDiscovery.automaticDownloadCandidate(in: found, requestedURL: post))
        XCTAssertEqual(selected.url.absoluteString, signedURL)
        XCTAssertEqual(selected.sourcePageURL, post)
        XCTAssertEqual(MediaDiscovery.automaticDownloadCandidate(in: found, requestedURL: URL(string: "https://twitter.com/example/status/1234567890123456789/video/1")!), selected)
        XCTAssertNil(MediaDiscovery.automaticDownloadCandidate(in: found, requestedURL: URL(string: "https://x.com/example/status/9876543210987654321")!))
        XCTAssertNil(MediaDiscovery.automaticDownloadCandidate(in: found, requestedURL: URL(string: "https://example.com/short")!))

        var unscoped = selected
        unscoped.sourcePageURL = nil
        XCTAssertNil(MediaDiscovery.automaticDownloadCandidate(in: [unscoped], requestedURL: post))
        unscoped.sourcePageURL = URL(string: "https://x.com.example.org/example/status/1234567890123456789")!
        XCTAssertNil(MediaDiscovery.automaticDownloadCandidate(in: [unscoped], requestedURL: post))
    }

    func testInstagramReelRoutesRequireTrustedCanonicalVideoLinks() {
        let accepted = [
            "https://www.instagram.com/reel/DfDWT6axByl/?psln=MTRldjZzbGpzbDV5MA==",
            "https://instagram.com/reel/AbC_123-xyz",
            "https://m.instagram.com/reels/AbC_123-xyz/",
            "https://www.instagram.com:443/reel/AbC123/"
        ]
        for value in accepted { XCTAssertTrue(MediaDiscovery.isInstagramReelURL(URL(string: value)!), value) }
        let rejected = [
            "http://www.instagram.com/reel/AbC123/",
            "https://instagram.com.evil.example/reel/AbC123/",
            "https://name:secret@instagram.com/reel/AbC123/",
            "https://instagram.com:8443/reel/AbC123/",
            "https://www.instagram.com/%72eel/AbC123/",
            "https://www.instagram.com/reel/AbC%31/",
            "https://www.instagram.com/reel/AbC123/embed/",
            "https://www.instagram.com/reels/",
            "https://www.instagram.com/p/AbC123/",
            "https://www.instagram.com/accounts/login/?next=/reel/AbC123/"
        ]
        for value in rejected { XCTAssertFalse(MediaDiscovery.isInstagramReelURL(URL(string: value)!), value) }
    }

    func testInstagramReelCoverOnlyIsNotOfferedAsMedia() {
        let reel = URL(string: "https://www.instagram.com/reel/AbC123/")!
        let html = #"""
        <meta property="og:image" content="https://cdn.example.com/cover.jpg">
        <meta name="twitter:image" content="https://cdn.example.com/social.jpg">
        <video poster="https://cdn.example.com/poster.jpg"></video>
        <img src="https://cdn.example.com/avatar.jpg" srcset="https://cdn.example.com/cover-large.jpg 1600w">
        <img src="https://cdn.example.com/mislabelled-image.m3u8">
        <audio src="https://cdn.example.com/soundtrack.m4a"></audio>
        """#
        XCTAssertTrue(MediaDiscovery.candidates(in: html, pageURL: reel).isEmpty)
    }

    func testInstagramReelImagesCannotExhaustTheCapBeforeItsSignedVideo() {
        let reel = URL(string: "https://www.instagram.com/reel/AbC123/")!
        let signedURL = "https://cdn.example.com/video.mp4?sig=a%2Bb%26c&tag=original"
        let covers = (0..<(DownloadPolicy.maximumCandidates + 20)).map { "<img src=\"https://cdn.example.com/cover-\($0).jpg\"><img src=\"https://cdn.example.com/cover-\($0).m3u8\">" }.joined()
        let html = covers + "<video src=\"https://cdn.example.com/video.mp4?sig=a%2Bb%26c&amp;tag=original\" poster=\"https://cdn.example.com/poster.jpg\"></video>"
        let found = MediaDiscovery.candidates(in: html, pageURL: reel)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.kind, .video)
        XCTAssertEqual(found.first?.url.absoluteString, signedURL)
        XCTAssertEqual(found.first?.sourcePageURL, reel)
        XCTAssertNil(MediaDiscovery.automaticDownloadCandidate(in: found, requestedURL: reel))
    }

    func testInstagramReelKeepsStreamsWithoutSubstitutingCovers() {
        let reel = URL(string: "https://www.instagram.com/reel/AbC123/")!
        let html = #"<meta property="og:image" content="/cover.jpg"><video poster="/poster.jpg"><source src="https://cdn.example.com/master.m3u8?sig=unchanged" type="application/x-mpegURL"></video>"#
        let found = MediaDiscovery.candidates(in: html, pageURL: reel)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.kind, .stream)
        XCTAssertEqual(found.first?.url.absoluteString, "https://cdn.example.com/master.m3u8?sig=unchanged")
        XCTAssertNil(MediaDiscovery.automaticDownloadCandidate(in: found, requestedURL: reel))
        for mime in ["audio/mpegurl", "audio/x-mpegurl"] {
            let alias = MediaCandidate(url: URL(string: "https://cdn.example.com/playlist")!, title: "HLS", kind: .video, mimeType: mime)
            XCTAssertEqual(MediaDiscovery.reelCandidates(in: [alias], pageURL: reel).first?.kind, .stream, mime)
        }
    }

    func testInstagramReelPolicyRejectsMislabelledImagesAndGenericRows() {
        let reel = URL(string: "https://www.instagram.com/reel/AbC123/")!
        let video = MediaCandidate(url: URL(string: "https://cdn.example.com/video.mp4?sig=a%2Bb%26c")!, title: "Video", kind: .video, sourcePageURL: reel, mimeType: "video/mp4")
        let stream = MediaCandidate(url: URL(string: "blob:https://www.instagram.com/player")!, title: "Player", kind: .stream, sourcePageURL: reel)
        let rejected = [
            MediaCandidate(url: URL(string: "https://cdn.example.com/cover.jpg")!, title: "Mislabelled cover", kind: .video, mimeType: "video/mp4"),
            MediaCandidate(url: video.url, title: "Image response", kind: .video, mimeType: "image/jpeg"),
            MediaCandidate(url: video.url, title: "Image origin", kind: .image, mimeType: "video/mp4"),
            MediaCandidate(url: video.url, title: "Generic link", kind: .file, mimeType: "video/mp4"),
            MediaCandidate(url: URL(string: "https://cdn.example.com/audio.m4a")!, title: "Audio", kind: .video),
            MediaCandidate(url: video.url, title: "HTML player", kind: .video, mimeType: "text/html")
        ]
        XCTAssertEqual(MediaDiscovery.reelCandidates(in: rejected + [video, stream], pageURL: reel), [video, stream])
        var unscoped = video
        unscoped.sourcePageURL = nil
        XCTAssertNil(MediaDiscovery.automaticDownloadCandidate(in: [unscoped], requestedURL: reel))
    }

    func testInstagramReelRedirectCannotReturnLoginOrAnotherPostsMedia() {
        let reel = URL(string: "https://www.instagram.com/reel/AbC123/")!
        let html = #"<img src="https://cdn.example.com/avatar.jpg"><video src="https://cdn.example.com/unrelated.mp4"></video>"#
        let login = URL(string: "https://www.instagram.com/accounts/login/?next=/reel/AbC123/")!
        let otherReel = URL(string: "https://www.instagram.com/reel/Other456/")!
        XCTAssertTrue(MediaDiscovery.candidates(in: html, pageURL: login, requestedURL: reel).isEmpty)
        XCTAssertTrue(MediaDiscovery.candidates(in: html, pageURL: otherReel, requestedURL: reel).isEmpty)
        let canonical = URL(string: "https://instagram.com/reels/AbC123/")!
        XCTAssertEqual(MediaDiscovery.candidates(in: html, pageURL: canonical, requestedURL: reel).map(\.kind), [.video])
    }

    func testInstagramPhotoCarouselAndOrdinaryImagesRemainAvailable() {
        let post = URL(string: "https://www.instagram.com/p/Photo123/?img_index=2")!
        let html = #"<script type="application/json">{"code":"Photo123","carousel_media":[{"image_versions2":{"candidates":[{"url":"https://scontent-fixture.cdninstagram.com/one.jpg"}]}},{"is_video":true,"video_url":"https://scontent-fixture.cdninstagram.com/two.mp4"},{"image_versions2":{"candidates":[{"url":"https://scontent-fixture.cdninstagram.com/three.jpg"}]}}]}</script>"#
        let found = MediaDiscovery.candidates(in: html, pageURL: post)
        XCTAssertEqual(found.map(\.kind), [.image, .video, .image])
        XCTAssertEqual(MediaDiscovery.reelCandidates(in: found, pageURL: post), found)
        let image = MediaCandidate(url: URL(string: "https://cdn.example.com/one.jpg?sig=original")!, title: "Photo", kind: .image)
        XCTAssertEqual(MediaDiscovery.automaticDownloadCandidate(in: [image], requestedURL: image.url), image)
    }

    func testPageDiscoveryHandlesActualMediaRelativeURLsAndJSONLD() throws {
        let html = #"""
        <html><head><title>My &amp; clip</title>
        <meta property="og:video" content="/embed/player">
        <meta property="og:video:type" content="text/html">
        <meta property="og:image" content="/poster.jpg">
        <script>const fake = '<video src="/not-real.mp4">';</script>
        <script type="application/ld+json">{"@graph":[{"@type":"VideoObject","name":"Original","contentUrl":"https://cdn.example.com/master.mp4?one=1&two=2"},{"@type":"ImageObject","url":"/full/photo.png"}]}</script>
        </head><body>
        <video poster="/poster.jpg"><source src="../../movie.mp4?a=1&amp;b=2" type="video/mp4"></video>
        <audio src="/sound.m4a"></audio>
        <img src="/thumb.webp" srcset="/medium.webp 800w, /large.webp 1600w" alt="A photo">
        <a href="/stream.m3u8">Stream</a><img src="data:image/png;base64,AA">
        </body></html>
        """#
        let found = MediaDiscovery.candidates(in: html, pageURL: page)
        XCTAssertTrue(found.contains { $0.url.absoluteString == "https://example.com/movie.mp4?a=1&b=2" && $0.kind == .video })
        XCTAssertTrue(found.contains { $0.url.absoluteString == "https://cdn.example.com/master.mp4?one=1&two=2" && $0.title == "Original" })
        XCTAssertTrue(found.contains { $0.url.path == "/sound.m4a" && $0.kind == .audio })
        XCTAssertTrue(found.contains { $0.url.path == "/large.webp" && $0.kind == .image })
        XCTAssertTrue(found.contains { $0.url.path == "/stream.m3u8" && $0.kind == .stream })
        XCTAssertEqual(found.filter { $0.url.path == "/poster.jpg" }.count, 1)
        XCTAssertEqual(found.first { $0.url.path == "/poster.jpg" }?.kind, .image)
        XCTAssertFalse(found.contains { $0.url.path == "/embed/player" || $0.url.path == "/not-real.mp4" })
        XCTAssertTrue(found.allSatisfy { $0.sourcePageURL == page })
    }

    func testBaseURLDeduplicationAndSignedQueries() {
        let html = #"<base href="https://cdn.example.com/album/"><img src="a.gif#one"><img src="a.gif#two"><img src="a.gif?sig=1"><img src="a.gif?sig=2">"#
        let found = MediaDiscovery.candidates(in: html, pageURL: page)
        XCTAssertEqual(found.count, 3)
        XCTAssertEqual(found[0].url.absoluteString, "https://cdn.example.com/album/a.gif")
        XCTAssertEqual(Set(found.map(\.id)).count, 3)
    }

    func testHTMLCandidateAndByteLimits() {
        let many = (0..<500).map { "<img src=\"/\($0).jpg\">" }.joined()
        XCTAssertEqual(MediaDiscovery.candidates(in: many, pageURL: page).count, DownloadPolicy.maximumCandidates)
        let large = String(repeating: "x", count: DownloadPolicy.maximumHTMLBytes + 1)
        XCTAssertTrue(MediaDiscovery.candidates(in: large, pageURL: page).isEmpty)
        XCTAssertEqual(MediaDiscovery.decodeEntities("a&amp;b &#x1F600; &#39;"), "a&b 😀 '")
    }

    func testCookiesRespectHostPathExpiryAndAreNarrowed() throws {
        func cookie(_ domain: String, path: String = "/", expires: Date? = nil, name: String = "session", ports: String? = nil) -> HTTPCookie {
            var properties: [HTTPCookiePropertyKey: Any] = [.domain: domain, .path: path, .name: name, .value: "secret-value"]
            if let expires = expires { properties[.expires] = expires }
            if let ports = ports { properties[.version] = "1"; properties[.port] = ports }
            return HTTPCookie(properties: properties)!
        }
        let url = URL(string: "https://media.example.com/private/movie.mp4")!
        let now = Date()
        let input = [cookie(".example.com", path: "/private"), cookie("evil-example.com"), cookie("example.com.evil"), cookie("example.com"), cookie("media.example.com", path: "/priv"), cookie("media.example.com", expires: now.addingTimeInterval(-60), name: "expired")]
        let result = DownloadPolicy.eligibleCookies(input, for: url, now: now)
        let fixture = input[0]
        var narrowedProperties = fixture.properties ?? [:]
        narrowedProperties[.domain] = "media.example.com"
        narrowedProperties[.secure] = "TRUE"
        let portDescription = fixture.portList.map { String(describing: $0.map(\.intValue)) } ?? "nil"
        // Only synthetic scope metadata is reported, never a cookie value or
        // request header. A Darwin mismatch should fail normally, not trap.
        let diagnostic = "Synthetic fixture: version=\(fixture.version), domain=\(fixture.domain), path=\(fixture.path), ports=\(portDescription), expires=\(String(describing: fixture.expiresDate)), canNarrow=\(HTTPCookie(properties: narrowedProperties) != nil)"
        XCTAssertEqual(result.count, 1, diagnostic)
        let accepted = try XCTUnwrap(result.first, diagnostic)
        XCTAssertEqual(accepted.domain, "media.example.com")
        XCTAssertTrue(accepted.isSecure)
        XCTAssertEqual(accepted.path, "/private")
        XCTAssertTrue(DownloadPolicy.eligibleCookies(input, for: URL(string: "http://media.example.com/private/movie.mp4")!).isEmpty)
        let encoded = URL(string: "https://media.example.com/private%20clips/movie.mp4")!
        XCTAssertEqual(DownloadPolicy.eligibleCookies([cookie("media.example.com", path: "/private%20clips")], for: encoded).count, 1)
        XCTAssertTrue(DownloadPolicy.eligibleCookies([cookie("media.example.com", path: "/private clips")], for: encoded).isEmpty)
        XCTAssertEqual(DownloadPolicy.eligibleCookies([cookie("media.example.com", ports: "443")], for: url).count, 1)
        let restricted = cookie("media.example.com", ports: "8443")
        XCTAssertTrue(DownloadPolicy.eligibleCookies([restricted], for: url).isEmpty)
        XCTAssertEqual(DownloadPolicy.eligibleCookies([restricted], for: URL(string: "https://media.example.com:8443/private/movie.mp4")!).count, 1)
    }

    func testNativeGIFCommitIsByteExactAndDoesNotOverwrite() throws {
        try withStorage { disk, root in
            let item = DownloadItem(candidate: MediaCandidate(url: URL(string: "https://example.com/original.gif")!, title: "Original", kind: .image))
            let response = httpResponse("https://example.com/original.gif", mime: "image/gif", size: tinyGIF.count)
            let first = try disk.commit(temporaryURL: temporary(tinyGIF, under: root), item: item, response: response)
            let second = try disk.commit(temporaryURL: temporary(tinyGIF, under: root), item: item, response: response)
            XCTAssertEqual(first.filename, "original.gif")
            XCTAssertEqual(second.filename, "original (1).gif")
            for saved in [first, second] {
                var record = item
                record.filename = saved.filename
                let url = try XCTUnwrap(disk.fileURL(for: record))
                XCTAssertEqual(try Data(contentsOf: url), tinyGIF)
            }
        }
    }

    func testLongFilenamesKeepExtensionsAndCollisionSuffixesShareable() throws {
        try withStorage { disk, root in
            let item = DownloadItem(candidate: MediaCandidate(url: URL(string: "https://example.com/file")!, title: "Original", kind: .image))
            let longName = String(repeating: "x", count: 230)
            let response = httpResponse("https://example.com/file", mime: "image/gif", size: tinyGIF.count, extra: ["Content-Disposition": "attachment; filename=\"\(longName)\""])
            let first = try disk.commit(temporaryURL: temporary(tinyGIF, under: root), item: item, response: response)
            let second = try disk.commit(temporaryURL: temporary(tinyGIF, under: root), item: item, response: response)
            XCTAssertNotEqual(first.filename, second.filename)
            XCTAssertTrue(second.filename.hasSuffix(" (1).gif"))
            for saved in [first, second] {
                XCTAssertTrue(saved.filename.hasSuffix(".gif"))
                XCTAssertLessThanOrEqual(saved.filename.utf8.count, 180)
                XCTAssertEqual(saved.filename, DownloadDiskStore.safeFilename(saved.filename))
                var record = item
                record.filename = saved.filename
                XCTAssertNotNil(disk.fileURL(for: record))
                XCTAssertEqual(disk.recoveredFile(for: record)?.filename, saved.filename)
            }
            let unicode = DownloadDiskStore.filename(String(repeating: "😀", count: 100), mimeType: "image/gif")
            XCTAssertLessThanOrEqual(unicode.utf8.count, 180)
            XCTAssertTrue(unicode.hasSuffix(".gif"))
            XCTAssertEqual(unicode, DownloadDiskStore.safeFilename(unicode))
            let longExtension = DownloadDiskStore.safeFilename("name." + String(repeating: "z", count: 250))
            XCTAssertLessThanOrEqual(URL(fileURLWithPath: longExtension).pathExtension.utf8.count, 20)
            XCTAssertEqual(longExtension, DownloadDiskStore.safeFilename(longExtension))
        }
    }

    func testValidationRejectsHTMLManifestPlaintextAndTruncatedMedia() throws {
        try withStorage { _, root in
            let rejected: [(String, String)] = [("text/html", "<html>Log in</html>"), ("video/mp4", "<!DOCTYPE html><html>Log in</html>"), ("application/octet-stream", "#EXTM3U\n#EXTINF:2\na.ts"), ("video/mp4", "<?xml version=\"1.0\"?><MPD></MPD>"), ("text/plain", "Access denied"), ("application/json", "{\"error\":\"expired\"}")]
            for (mime, text) in rejected {
                let data = Data(text.utf8)
                XCTAssertThrowsError(try DownloadDiskStore.validate(temporaryURL: temporary(data, under: root), response: httpResponse("https://example.com/video.mp4", mime: mime, size: data.count), expectedKind: .video), text)
            }
            XCTAssertThrowsError(try DownloadDiskStore.validate(temporaryURL: temporary(tinyGIF, under: root), response: httpResponse("https://example.com/a.gif", mime: "image/gif", size: tinyGIF.count + 10), expectedKind: .image))
            XCTAssertThrowsError(try DownloadDiskStore.validate(temporaryURL: temporary(Data(), under: root), response: httpResponse("https://example.com/a.gif", mime: "image/gif", size: 0), expectedKind: .image))
            let textFile = Data("Personal notes".utf8)
            XCTAssertEqual(try DownloadDiskStore.validate(temporaryURL: temporary(textFile, under: root), response: httpResponse("https://example.com/notes.txt", mime: "text/plain", size: textFile.count), expectedKind: .file), Int64(textFile.count))
        }
    }

    func testVideoDownloadRejectsActualImageBytesEvenWithVideoMIME() throws {
        try withStorage { _, root in
            let file = try temporary(tinyGIF, under: root)
            for mime in ["image/gif", "video/mp4"] {
                let response = httpResponse("https://example.com/cover.mp4", mime: mime, size: tinyGIF.count)
                XCTAssertThrowsError(try DownloadDiskStore.validate(temporaryURL: file, response: response, expectedKind: .video), mime)
            }
            let imageResponse = httpResponse("https://example.com/original.gif", mime: "image/gif", size: tinyGIF.count)
            XCTAssertEqual(try DownloadDiskStore.validate(temporaryURL: file, response: imageResponse, expectedKind: .image), Int64(tinyGIF.count))
        }
    }

    func testHTTPFailuresAndManifestsAreRejectedBeforeCommit() throws {
        XCTAssertThrowsError(try DownloadDiskStore.validateHeaders(httpResponse("https://example.com/video.mp4", mime: "video/mp4", status: 403)))
        XCTAssertThrowsError(try DownloadDiskStore.validateHeaders(httpResponse("https://example.com/master.m3u8", mime: "video/mp4")))
        XCTAssertThrowsError(try DownloadDiskStore.validateHeaders(httpResponse("https://example.com/file", mime: "application/dash+xml")))
        XCTAssertThrowsError(try DownloadDiskStore.validateHeaders(httpResponse("http://example.com/a.mp4", mime: "video/mp4")))
    }

    func testPartialContentMustRepresentFullRecoveredFile() throws {
        try withStorage { _, root in
            let file = try temporary(tinyGIF, under: root)
            let good = httpResponse("https://example.com/a.gif", mime: "image/gif", status: 206, extra: ["Content-Range": "bytes 10-\(tinyGIF.count - 1)/\(tinyGIF.count)"])
            XCTAssertEqual(try DownloadDiskStore.validate(temporaryURL: file, response: good, expectedKind: .image), Int64(tinyGIF.count))
            let bad = httpResponse("https://example.com/a.gif", mime: "image/gif", status: 206, extra: ["Content-Range": "bytes 0-9/9999"])
            XCTAssertThrowsError(try DownloadDiskStore.validate(temporaryURL: file, response: bad, expectedKind: .image))
        }
    }

    func testPersistenceAndCrashWindowRecoveryKeepTheOriginal() throws {
        try withStorage { disk, root in
            var item = DownloadItem(candidate: MediaCandidate(url: URL(string: "https://example.com/a.gif?sig=private")!, title: "GIF", kind: .image), status: .downloading, requiresBrowserSession: true)
            item.taskIdentifier = 7
            try disk.save([item])
            let loaded = try disk.load()
            XCTAssertEqual(loaded.count, 1)
            XCTAssertEqual(loaded[0].id, item.id)
            XCTAssertTrue(loaded[0].requiresBrowserSession)
            let saved = try disk.commit(temporaryURL: temporary(tinyGIF, under: root), item: item, response: httpResponse("https://example.com/a.gif", mime: "image/gif", size: tinyGIF.count))
            // Simulate termination after the media move but before queue save.
            XCTAssertNil(try disk.load()[0].filename)
            XCTAssertEqual(disk.recoveredFile(for: loaded[0])?.filename, saved.filename)
            item.savedToPhotos = true
            XCTAssertNil(disk.recoveredFile(for: item))
            try disk.save([])
            XCTAssertTrue(try disk.load().isEmpty)
            XCTAssertTrue(FileManager.default.fileExists(atPath: disk.jobDirectory(item.id).appendingPathComponent(saved.filename).path))
        }
    }

    func testFilenamesCannotTraverseAndSymlinksCannotBeExported() throws {
        XCTAssertEqual(DownloadDiskStore.safeFilename("../../private/clip.gif"), "clip.gif")
        XCTAssertEqual(DownloadDiskStore.safeFilename("C:\\secret\\clip.gif"), "clip.gif")
        XCTAssertFalse(DownloadDiskStore.safeFilename("\u{0}a:b?.gif").contains(":"))
        try withStorage { disk, root in
            var item = DownloadItem(candidate: MediaCandidate(url: URL(string: "https://example.com/a.gif")!, title: "GIF", kind: .image))
            item.filename = "../escape.gif"
            XCTAssertNil(disk.fileURL(for: item))
            try FileManager.default.createDirectory(at: disk.jobDirectory(item.id), withIntermediateDirectories: true)
            let outside = try temporary(tinyGIF, under: root)
            let link = disk.jobDirectory(item.id).appendingPathComponent("linked.gif")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
            item.filename = "linked.gif"
            XCTAssertNil(disk.fileURL(for: item))
        }
    }

    func testSourceFilenamePreservesServerNameAndOriginalNameThroughGenericRedirect() {
        let original = URL(string: "https://example.com/My%20Original%20Video.mp4?token=a%2Bb")!
        let redirected = httpResponse("https://cdn.example.com/download?token=unchanged", mime: "video/mp4")
        XCTAssertEqual(DownloadDiskStore.sourceFilename(response: redirected, originalURL: original, mimeType: nil), "My Original Video.mp4")
        let provided = httpResponse("https://cdn.example.com/download", mime: "video/mp4", extra: ["Content-Disposition": "attachment; filename=\"Creator Original Name.mp4\""])
        XCTAssertEqual(DownloadDiskStore.sourceFilename(response: provided, originalURL: original, mimeType: nil), "Creator Original Name.mp4")
    }

    func testOpaqueSnapchatCDNFilenameGetsAnActualMediaExtensionWithoutLosingItsName() {
        let raw = "yRvGnh3tUg3aEsP74u48C.27.IRZXSOY"
        XCTAssertEqual(DownloadDiskStore.filename(raw, mimeType: "video/mp4"), raw + ".mp4")
        XCTAssertEqual(DownloadDiskStore.filename("Original.MP4", mimeType: "video/mp4"), "Original.MP4")
        XCTAssertEqual(DownloadDiskStore.filename("Animation.GIF", mimeType: "image/gif"), "Animation.GIF")
        XCTAssertEqual(DownloadDiskStore.filename("clip.m4v", mimeType: "video/mp4"), "clip.m4v")
        let source = URL(string: "https://cf-st.sc-cdn.net/d/" + raw)!
        XCTAssertEqual(DownloadDiskStore.sourceFilename(response: httpResponse(source.absoluteString, mime: "video/mp4"), originalURL: source, mimeType: nil), raw + ".mp4")
        XCTAssertEqual(MediaCandidate(url: source, title: "Fixture", kind: .video, mimeType: "video/mp4").formatLabel, "MP4")
        XCTAssertEqual(MediaCandidate(url: source, title: "Fixture", kind: .video).formatLabel, "Video")
    }

    func testAssembledVideoUsesAvailablePlaylistNameOrStablePostID() {
        let post = URL(string: "https://x.com/example/status/2114152161034600804")!
        let named = MediaCandidate(url: URL(string: "https://video.twimg.com/Holiday%20Clip.m3u8?token=a%2Bb")!, title: "Unrelated display title", kind: .stream, sourcePageURL: post)
        let generic = MediaCandidate(url: URL(string: "https://video.twimg.com/master.m3u8?token=secret")!, title: "Title", kind: .stream, sourcePageURL: post)
        XCTAssertEqual(DownloadDiskStore.assembledVideoFilename(for: named), "Holiday Clip.mp4")
        XCTAssertEqual(DownloadDiskStore.assembledVideoFilename(for: generic), "X-video-2114152161034600804.mp4")
    }

    func testValidatedOpaqueFileUsesItsSignatureWhenServerOnlySaysBinaryData() throws {
        try withStorage { disk, root in
            let opaque = URL(string: "https://cdn.example.com/original.27.OPAQUE")!
            let candidate = MediaCandidate(url: opaque, title: "Original", kind: .image)
            let response = httpResponse(opaque.absoluteString, mime: "application/octet-stream", size: tinyGIF.count)
            let saved = try disk.commit(temporaryURL: temporary(tinyGIF, under: root), item: DownloadItem(candidate: candidate), response: response)
            XCTAssertEqual(saved.filename, "original.27.OPAQUE.gif")
            let mp4Header = Data([0, 0, 0, 32]) + Data("ftypisom".utf8) + Data(repeating: 0, count: 20)
            let local = try temporary(mp4Header, under: root)
            XCTAssertEqual(DownloadDiskStore.sourceFilename(response: response, originalURL: opaque, mimeType: nil, fileURL: local), "original.27.OPAQUE.mp4")
        }
    }

    private func httpResponse(_ url: String, mime: String, size: Int? = nil, status: Int = 200, extra: [String: String] = [:]) -> HTTPURLResponse {
        var headers = extra
        headers["Content-Type"] = mime
        if let size = size { headers["Content-Length"] = String(size) }
        return HTTPURLResponse(url: URL(string: url)!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
    }

    private func temporary(_ data: Data, under root: URL) throws -> URL {
        let url = root.appendingPathComponent(UUID().uuidString + ".tmp")
        try data.write(to: url)
        return url
    }

    private func withStorage(_ body: (DownloadDiskStore, URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DylanCoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let disk = try DownloadDiskStore(documentsURL: root.appendingPathComponent("Documents"), applicationSupportURL: root.appendingPathComponent("Support"))
        try body(disk, root)
    }
}
