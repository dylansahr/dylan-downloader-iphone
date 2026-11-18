import XCTest
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import DylanDownloaderCore

/// Synthetic offline fixtures; these tests do not claim access to, or exercise,
/// live Pixiv/JoyReactor posts or an authenticated browser session.
final class ArtworkPostDiscoveryTests: XCTestCase {
    private let pixivPage = URL(string: "https://www.pixiv.net/en/artworks/12345#big_0")!
    private let pixivImage = "https://i.pximg.net/img-original/img/2026/01/01/00/00/00/12345_p0.png?sig=a%2Bb"
    private let pixivZIP = "https://i.pximg.net/img-zip-ugoira/img/2026/01/01/00/00/00/12345_ugoira1920x1080.zip?sig=a%2Bb"
    private let joyPage = URL(string: "https://joyreactor.com/post/12345")!
    private let joyGIF = "https://img10.joyreactor.com/pics/post/full/fixture-12345.gif?sig=a%2Bb"
    private let joyPNG = "https://img10.joyreactor.com/pics/post/full/fixture-23456.png"
    private let joyMP4 = "https://img10.joyreactor.com/pics/post/mp4/fixture-12345.mp4"

    private func json(_ object: Any) throws -> Data { try JSONSerialization.data(withJSONObject: object) }

    private func metadata(type: Int = 0, count: Int = 1, id: String = "12345") -> [String: Any] {
        ["error": false, "body": ["id": id, "illustId": id, "title": "Synthetic artwork", "illustType": type,
            "pageCount": count, "width": 1600, "height": 2400,
            "urls": ["original": pixivImage, "regular": "https://i.pximg.net/img-master/img/2026/01/01/00/00/00/12345_p0_master1200.jpg"]]]
    }

    private func animation(frames: [[String: Any]]? = nil, archive: String? = nil) -> [String: Any] {
        ["error": false, "body": ["originalSrc": archive ?? pixivZIP,
            "src": "https://i.pximg.net/img-zip-ugoira/img/2026/01/01/00/00/00/12345_ugoira600x600.zip",
            "mime_type": "image/jpeg", "frames": frames ?? [["file": "000001.jpg", "delay": 80], ["file": "000000.jpg", "delay": 120]]]]
    }

    private func post(_ content: String, id: String = "12345") -> String {
        "<div class='postContainer' id='postContainer\(id)'><div class='post_content'>\(content)</div></div>"
    }

    func testArtworkURLRecognitionIsExactAndIgnoresFragments() {
        XCTAssertEqual(PixivPostDiscovery.postID(for: pixivPage), "12345")
        XCTAssertEqual(PixivPostDiscovery.postID(for: URL(string: "https://pixiv.net/artworks/12345/?utm_source=share#foo")!), "12345")
        for text in ["http://www.pixiv.net/artworks/12345", "https://pixiv.net.evil.test/artworks/12345",
                     "https://user:pass@www.pixiv.net/artworks/12345", "https://www.pixiv.net:8443/artworks/12345",
                     "https://www.pixiv.net/artworks/12345/other", "https://www.pixiv.net/en%2Fartworks/12345",
                     "https://www.pixiv.net/artworks/012345", "https://www.pixiv.net/users/12345"] {
            XCTAssertNil(PixivPostDiscovery.postID(for: URL(string: text)!), text)
        }
    }

    func testPixivRequestPlanHasOnlyExactOfficialEndpointsAndReferer() throws {
        let request = try PixivPostDiscovery.metadataRequest(for: pixivPage)
        XCTAssertEqual(request.url?.absoluteString, "https://www.pixiv.net/ajax/illust/12345")
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Referer"), "https://www.pixiv.net/artworks/12345")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
        XCTAssertNil(try PixivPostDiscovery.supplementalRequest(for: pixivPage, metadata: json(metadata())))
        XCTAssertEqual(try PixivPostDiscovery.supplementalRequest(for: pixivPage, metadata: json(metadata(count: 2)))?.url?.path,
                       "/ajax/illust/12345/pages")
        XCTAssertEqual(try PixivPostDiscovery.supplementalRequest(for: pixivPage, metadata: json(metadata(type: 2)))?.url?.path,
                       "/ajax/illust/12345/ugoira_meta")
    }

    func testPixivUsesSuppliedOriginalAndPreservesSignedQuery() throws {
        let candidates = try PixivPostDiscovery.candidates(metadata: json(metadata()), for: pixivPage)
        XCTAssertEqual(candidates.count, 1)
        XCTAssertEqual(candidates[0].url.absoluteString, pixivImage)
        XCTAssertEqual(candidates[0].kind, .image)
        XCTAssertEqual(candidates[0].quality?.width, 1600)
        XCTAssertEqual(candidates[0].quality?.height, 2400)
        XCTAssertEqual(candidates[0].mimeType, "image/png")
        XCTAssertEqual(candidates[0].sourcePageURL?.absoluteString, "https://www.pixiv.net/en/artworks/12345")
        XCTAssertNil(candidates[0].pixivAnimation)
    }

    func testPixivMangaRequiresEveryExactOriginalPage() throws {
        let second = pixivImage.replacingOccurrences(of: "_p0.png", with: "_p1.jpg")
        let pages: [String: Any] = ["error": false, "body": [
            ["urls": ["original": pixivImage], "width": 1600, "height": 2400],
            ["urls": ["original": second], "width": 2400, "height": 1600]]]
        let found = try PixivPostDiscovery.candidates(metadata: json(metadata(type: 1, count: 2)), pages: json(pages), for: pixivPage)
        XCTAssertEqual(found.map(\.url.absoluteString), [pixivImage, second])
        XCTAssertEqual(found.map(\.quality?.width), [1600, 2400])
        XCTAssertThrowsError(try PixivPostDiscovery.candidates(metadata: json(metadata(count: 2)), for: pixivPage)) {
            XCTAssertEqual($0 as? PixivPostDiscovery.LookupError, .incompletePages)
        }
        let wrong: [String: Any] = ["error": false, "body": [
            ["urls": ["original": pixivImage]],
            ["urls": ["original": second.replacingOccurrences(of: "12345_p1", with: "99999_p1")]]]]
        XCTAssertThrowsError(try PixivPostDiscovery.candidates(metadata: json(metadata(count: 2)), pages: json(wrong), for: pixivPage))
    }

    func testPixivRejectsOtherArtworkAndNeverFallsBackToSharingPreview() throws {
        XCTAssertThrowsError(try PixivPostDiscovery.candidates(metadata: json(metadata(id: "99999")), for: pixivPage)) {
            XCTAssertEqual($0 as? PixivPostDiscovery.LookupError, .mismatchedArtwork)
        }
        var root = metadata()
        var body = root["body"] as! [String: Any]
        body["urls"] = ["regular": "https://i.pximg.net/img-master/img/12345_p0_master1200.jpg"]
        root["body"] = body
        XCTAssertThrowsError(try PixivPostDiscovery.candidates(metadata: json(root), for: pixivPage))
        body["urls"] = ["original": pixivImage.replacingOccurrences(of: "i.pximg.net", with: "i.pximg.net.evil.test")]
        root["body"] = body
        XCTAssertThrowsError(try PixivPostDiscovery.candidates(metadata: json(root), for: pixivPage))
    }

    func testPixivUgoiraRetainsArchiveFrameOrderAndUnequalTiming() throws {
        let found = try PixivPostDiscovery.candidates(metadata: json(metadata(type: 2)), ugoira: json(animation()), for: pixivPage)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found[0].url.absoluteString, pixivZIP)
        XCTAssertEqual(found[0].pixivAnimation?.zipURL.absoluteString, pixivZIP)
        XCTAssertEqual(found[0].pixivAnimation?.frames.map(\.file), ["000001.jpg", "000000.jpg"])
        XCTAssertEqual(found[0].pixivAnimation?.frames.map(\.delay), [80, 120])
        XCTAssertEqual(found[0].pixivAnimation?.mimeType, "image/jpeg")
        XCTAssertEqual(found[0].animated, true)
        XCTAssertNil(found[0].quality, "Archive dimensions are not necessarily original artwork dimensions")
        let roundTrip = try JSONDecoder().decode(MediaCandidate.self, from: JSONEncoder().encode(found[0]))
        XCTAssertEqual(roundTrip.pixivAnimation, found[0].pixivAnimation)
    }

    func testPixivAnimationWithoutTimingNeverBecomesAStillImage() throws {
        XCTAssertThrowsError(try PixivPostDiscovery.candidates(metadata: json(metadata(type: 2)), for: pixivPage)) {
            XCTAssertEqual($0 as? PixivPostDiscovery.LookupError, .invalidAnimation)
        }
        let invalidFrames: [[[String: Any]]] = [[], [["file": "000000.jpg"]], [["file": "../000000.jpg", "delay": 80]],
            [["file": "000000.jpg", "delay": 0]], [["file": "000000.jpg", "delay": true]],
            [["file": "000000.jpg", "delay": 12.5]], [["file": "000000.jpg", "delay": 655_351]],
            [["file": "000000.jpg", "delay": 80], ["file": "000000.jpg", "delay": 120]]]
        for frames in invalidFrames {
            XCTAssertThrowsError(try PixivPostDiscovery.animation(in: json(animation(frames: frames)), for: pixivPage))
        }
        let invalidFirstFrames: [[String: Any]] = [["file": "../000000.jpg", "delay": 80], ["file": "000000.jpg", "delay": 0],
            ["file": "000000.jpg", "delay": true], ["file": "000000.jpg", "delay": 12.5],
            ["file": "000000.jpg", "delay": 655_351], ["file": "000000.webp", "delay": 80], ["file": "000000.gif", "delay": 80]]
        for invalidFrame in invalidFirstFrames {
            let frames = [invalidFrame, ["file": "000001.jpg", "delay": 120]]
            XCTAssertThrowsError(try PixivPostDiscovery.animation(in: json(animation(frames: frames)), for: pixivPage))
        }
    }

    func testPixivAnimationRequiresExactTrustedArchiveAndHonorsFrameLimit() throws {
        for archive in [pixivZIP.replacingOccurrences(of: "12345_", with: "99999_"),
                        pixivZIP.replacingOccurrences(of: "https:", with: "http:"),
                        pixivZIP.replacingOccurrences(of: "i.pximg.net", with: "evil.test"),
                        pixivZIP.replacingOccurrences(of: "/img-zip-ugoira/", with: "/img-original/")] {
            XCTAssertThrowsError(try PixivPostDiscovery.animation(in: json(animation(archive: archive)), for: pixivPage))
        }
        let frames = (0...PixivPostDiscovery.maximumFrames).map { ["file": String(format: "%06d.jpg", $0), "delay": 80] as [String: Any] }
        XCTAssertThrowsError(try PixivPostDiscovery.animation(in: json(animation(frames: frames)), for: pixivPage)) {
            XCTAssertEqual($0 as? PixivPostDiscovery.LookupError, .responseTooLarge)
        }
    }

    func testPixivSnapshotMustBindOfficialMetadataToSelectedArtwork() throws {
        let snapshot: [String: Any] = ["artworkID": "12345", "metadata": metadata(type: 2), "ugoira": animation(),
            "items": [["url": "https://evil.test/unrelated.gif"]]]
        XCTAssertEqual(try PixivPostDiscovery.snapshotCandidates(in: snapshot, for: pixivPage).first?.url.absoluteString, pixivZIP)
        var wrong = snapshot
        wrong["artworkID"] = "99999"
        XCTAssertThrowsError(try PixivPostDiscovery.snapshotCandidates(in: wrong, for: pixivPage))
        wrong["artworkID"] = "12345"
        wrong["metadata"] = metadata(type: 2, id: "99999")
        XCTAssertThrowsError(try PixivPostDiscovery.snapshotCandidates(in: wrong, for: pixivPage))
    }

    func testPixivAuthenticationAndMalformedResponsesStayExplicit() throws {
        XCTAssertThrowsError(try PixivPostDiscovery.candidates(metadata: json(["error": true, "message": "Login required", "body": NSNull()]), for: pixivPage)) {
            guard case DownloaderError.authenticationRequired = $0 else { return XCTFail("Expected authenticationRequired, got \($0)") }
        }
        var numericFlag = metadata()
        numericFlag["error"] = 0
        XCTAssertThrowsError(try PixivPostDiscovery.candidates(metadata: json(numericFlag), for: pixivPage))
        XCTAssertThrowsError(try PixivPostDiscovery.candidates(metadata: Data(repeating: 32, count: PixivPostDiscovery.maximumResponseBytes + 1), for: pixivPage)) {
            XCTAssertEqual($0 as? PixivPostDiscovery.LookupError, .responseTooLarge)
        }
        let request = try PixivPostDiscovery.metadataRequest(for: pixivPage)
        let valid = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        XCTAssertNoThrow(try PixivPostDiscovery.validateResponse(valid, for: request))
        let denied = HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: nil, headerFields: nil)!
        XCTAssertThrowsError(try PixivPostDiscovery.validateResponse(denied, for: request)) {
            guard case DownloaderError.authenticationRequired = $0 else { return XCTFail("Expected authenticationRequired") }
        }
        let login = HTTPURLResponse(url: URL(string: "https://accounts.pixiv.net/login")!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/html"])!
        XCTAssertThrowsError(try PixivPostDiscovery.validateResponse(login, for: request)) {
            guard case DownloaderError.authenticationRequired = $0 else { return XCTFail("Expected authenticationRequired") }
        }
    }

    func testJoyReactorURLIdentityIncludesHostFamily() {
        XCTAssertEqual(JoyReactorPostDiscovery.postID(for: joyPage), "12345")
        XCTAssertTrue(JoyReactorPostDiscovery.isSamePost(joyPage, URL(string: "https://www.joyreactor.com/post/12345#comment")!))
        XCTAssertFalse(JoyReactorPostDiscovery.isSamePost(joyPage, URL(string: "https://joyreactor.cc/post/12345")!))
        for text in ["http://joyreactor.com/post/12345", "https://joyreactor.com.evil.test/post/12345",
                     "https://joyreactor.com:8443/post/12345", "https://joyreactor.com/post/12345/other",
                     "https://joyreactor.com/post%2F12345", "https://joyreactor.com/post/012345",
                     "https://joyreactor.com/tag/art", "https://reactor.cc/post/12345"] {
            XCTAssertNil(JoyReactorPostDiscovery.postID(for: URL(string: text)!), text)
        }
    }

    func testJoyReactorSelectsOriginalGIFLazyImagesAndMP4OnlyFromRequestedPost() {
        let webp = joyPNG.replacingOccurrences(of: ".png", with: ".webp")
        let jpeg = joyPNG.replacingOccurrences(of: ".png", with: ".jpeg")
        let html = post("<img src='\(joyPNG)?other=1'>", id: "99999")
            + post("<a href='\(joyGIF)'><img src='https://img10.joyreactor.com/pics/post/preview.jpg'></a>"
                + "<img data-original='\(joyPNG)' src='https://img10.joyreactor.com/pics/post/preview2.jpg'>"
                + "<img data-full='\(webp)' src='placeholder'>"
                + "<img data-src='\(jpeg)' src='placeholder'>"
                + "<video poster='\(joyPNG)?poster=1'><source src='\(joyMP4)' type='video/mp4'></video>"
                + "<div class='comment'><img src='\(joyPNG)?comment=1'></div>")
            + "<div class='recommendations'>" + post("<img src='\(joyPNG)?recommended=1'>") + "</div>"
        let found = JoyReactorPostDiscovery.candidates(in: html, for: joyPage)
        XCTAssertEqual(found.map(\.url.absoluteString), [joyGIF, joyPNG, webp, jpeg, joyMP4])
        XCTAssertEqual(found.map(\.kind), [.image, .image, .image, .image, .video])
        XCTAssertEqual(found[0].animated, true)
        XCTAssertEqual(found.last?.mimeType, "video/mp4")
    }

    func testJoyReactorModernContentMustHaveOwnExactPermalink() {
        let html = "<div class='content'><div class='post-content'><img data-src='\(joyGIF)'></div>"
            + "<div class='post-footer'><a href='/post/12345'>post</a></div></div>"
            + "<div class='content'><div class='post-content'><img src='\(joyPNG)'></div><a href='/post/99999'>other</a></div>"
        XCTAssertEqual(JoyReactorPostDiscovery.candidates(in: html, for: joyPage).map(\.url.absoluteString), [joyGIF])
        let ambiguous = "<div class='content'><div class='post-content'><img src='\(joyGIF)'></div>"
            + "<a href='/post/12345'>one</a><a href='/post/99999'>another</a></div>"
        XCTAssertTrue(JoyReactorPostDiscovery.candidates(in: ambiguous, for: joyPage).isEmpty)
    }

    func testJoyReactorCannotBorrowIdentityFromCommentOrNestedOtherPost() {
        let unscoped = "<div class='content'><div class='post-content'><img src='\(joyGIF)'></div>"
            + "<div class='comment'><a href='/post/12345'>quoted post</a></div></div>"
        XCTAssertTrue(JoyReactorPostDiscovery.candidates(in: unscoped, for: joyPage).isEmpty)
        let nested = post("<img src='\(joyGIF)'>" + post("<img src='\(joyPNG)'>", id: "99999"))
        XCTAssertEqual(JoyReactorPostDiscovery.candidates(in: nested, for: joyPage).map(\.url.absoluteString), [joyGIF])
        let falseLink = post("<img src='\(joyPNG)'><a href='/post/12345'>quoted post</a>", id: "99999")
        XCTAssertTrue(JoyReactorPostDiscovery.candidates(in: falseLink, for: joyPage).isEmpty)
    }

    func testJoyReactorIgnoresOpenGraphScriptsAndCommentMedia() {
        let onlyPreview = "<meta property='og:image' content='\(joyPNG)'><div class='post-content'><img src='\(joyGIF)'></div>"
        XCTAssertTrue(JoyReactorPostDiscovery.candidates(in: onlyPreview, for: joyPage).isEmpty)
        let html = post("<script>const x = \"<img src='\(joyPNG)'>\";</script>"
            + "<!-- <img src='\(joyPNG)?comment=1'> -->"
            + "<img src='\(joyGIF)'><div id='comments'><img src='\(joyPNG)?comments=1'></div>")
        XCTAssertEqual(JoyReactorPostDiscovery.candidates(in: html, for: joyPage).map(\.url.absoluteString), [joyGIF])
    }

    func testJoyReactorTrustedSourcesRejectUnsafeHostsSchemesAndCommentPaths() {
        XCTAssertEqual(JoyReactorPostDiscovery.trustedMediaURL(joyGIF)?.absoluteString, joyGIF)
        XCTAssertNotNil(JoyReactorPostDiscovery.trustedMediaURL("https://img0.joyreactor.cc/pics/post/full/fixture.png"))
        for raw in [joyGIF.replacingOccurrences(of: "https:", with: "http:"),
                    joyGIF.replacingOccurrences(of: "img10.joyreactor.com", with: "joyreactor.com.evil.test"),
                    joyGIF.replacingOccurrences(of: "/pics/post/", with: "/pics/comment/"),
                    joyGIF.replacingOccurrences(of: "/full/", with: "/thumb/"),
                    "https://user:pass@img10.joyreactor.com/pics/post/full/file.gif",
                    "https://img10.joyreactor.com:8443/pics/post/full/file.gif",
                    "https://img10.joyreactor.com/pics/post/full/file.svg"] {
            XCTAssertNil(JoyReactorPostDiscovery.trustedMediaURL(raw), raw)
        }
    }

    func testJoyReactorSnapshotKeepsGIFAndStillKindsAndRejectsWrongIdentity() {
        let payload: [String: Any] = ["postID": "12345", "pageURL": joyPage.absoluteString, "items": [
            ["url": joyGIF, "kind": "video"], ["url": joyPNG, "width": 1200, "height": 1600],
            ["url": joyMP4], ["url": "https://evil.test/unrelated.gif"], ["url": joyGIF]]]
        let found = JoyReactorPostDiscovery.snapshotCandidates(in: payload, for: joyPage)
        XCTAssertEqual(found.map(\.kind), [.image, .image, .video])
        XCTAssertEqual(found[1].quality?.height, 1600)
        var wrong = payload
        wrong["postID"] = "99999"
        XCTAssertTrue(JoyReactorPostDiscovery.snapshotCandidates(in: wrong, for: joyPage).isEmpty)
        wrong["postID"] = "12345"
        wrong["pageURL"] = "https://joyreactor.cc/post/12345"
        XCTAssertTrue(JoyReactorPostDiscovery.snapshotCandidates(in: wrong, for: joyPage).isEmpty)
    }

    func testJoyReactorBoundsHTMLSizeAndNesting() {
        let huge = String(repeating: " ", count: DownloadPolicy.maximumHTMLBytes + 1) + post("<img src='\(joyGIF)'>")
        XCTAssertTrue(JoyReactorPostDiscovery.candidates(in: huge, for: joyPage).isEmpty)
        let nested = String(repeating: "<div>", count: 130) + post("<img src='\(joyGIF)'>")
        XCTAssertTrue(JoyReactorPostDiscovery.candidates(in: nested, for: joyPage).isEmpty)
    }

    func testJoyReactorHTMLIntegrationKeepsScopedImagesInVideoOnlySearch() throws {
        let html = post("<img data-original='\(joyPNG)'><img src='\(joyGIF)'>")
        let found = MediaDiscovery.candidates(in: html, pageURL: joyPage, requestedURL: joyPage, videosOnly: true)
        XCTAssertEqual(found.map(\.url.absoluteString), [joyPNG, joyGIF])
        XCTAssertEqual(found.map(\.kind), [.image, .image])
        let shared = try SharedLinkDiscovery.result(from: found, requestedURL: joyPage)
        XCTAssertEqual(shared.candidates.map(\.kind), [.image, .image])
        XCTAssertTrue(MediaDiscovery.candidates(in: html, pageURL: URL(string: "https://joyreactor.com/post/99999")!,
                                               requestedURL: joyPage, videosOnly: true).isEmpty)
        XCTAssertTrue(MediaDiscovery.candidates(in: html, pageURL: URL(string: "https://joyreactor.cc/post/12345")!,
                                               requestedURL: joyPage, videosOnly: true).isEmpty)
    }

    func testPixivHTMLIntegrationNeverFallsBackToUnrelatedImages() {
        let html = "<meta property='og:image' content='\(pixivImage)'><img src='\(pixivImage)'>"
            + "<video src='https://evil.test/recommendation.mp4'></video>"
        XCTAssertTrue(MediaDiscovery.candidates(in: html, pageURL: pixivPage, requestedURL: pixivPage).isEmpty)
        XCTAssertTrue(MediaDiscovery.candidates(in: html, pageURL: pixivPage, requestedURL: pixivPage, videosOnly: true).isEmpty)
    }

    func testSharedPixivAnimationRetainsTimingAndRejectsDifferentArtworkSource() throws {
        let found = try PixivPostDiscovery.candidates(metadata: json(metadata(type: 2)), ugoira: json(animation()), for: pixivPage)
        let result = try SharedLinkDiscovery.result(from: found, requestedURL: pixivPage)
        XCTAssertEqual(result.candidates.first?.pixivAnimation, found.first?.pixivAnimation)
        XCTAssertEqual(result.candidates.first?.kind, .image)
        XCTAssertTrue(result.explanation.contains("GIF"))
        XCTAssertThrowsError(try SharedLinkDiscovery.result(from: found,
            requestedURL: URL(string: "https://www.pixiv.net/artworks/99999")!))
    }

    func testSharedPixivImageCannotClaimAnotherArtworkByChangingItsSourcePage() throws {
        let wrongURL = URL(string: pixivImage.replacingOccurrences(of: "12345_p0", with: "99999_p0"))!
        let forged = MediaCandidate(url: wrongURL, title: "Unrelated artwork", kind: .image,
            sourcePageURL: URL(string: "https://www.pixiv.net/artworks/12345")!, mimeType: "image/png")
        XCTAssertFalse(PixivPostDiscovery.isMediaURL(wrongURL, for: pixivPage))
        XCTAssertThrowsError(try SharedLinkDiscovery.result(from: [forged], requestedURL: pixivPage))
    }

    func testJoyReactorPageSnapshotUsesNestedScopedRowsAndIgnoresInjectedGenericAvatar() throws {
        var payload: [String: Any] = ["version": 1, "pageURL": joyPage.absoluteString, "title": "Synthetic post",
            "mode": "generic", "capped": false,
            "items": [["url": "https://img10.joyreactor.com/pics/avatar/user/fixture.jpg", "kind": "image"],
                      ["url": joyMP4, "kind": "video"]],
            "joyReactor": ["postID": "12345", "items": [["url": joyGIF], ["url": joyPNG]]]]
        let result = try PageMediaDiscovery.parse(payload)
        XCTAssertEqual(result.candidates.map(\.url.absoluteString), [joyGIF, joyPNG])
        XCTAssertEqual(result.candidates.map(\.kind), [.image, .image])
        payload["joyReactor"] = ["postID": "99999", "items": [["url": joyGIF]]]
        XCTAssertTrue(try PageMediaDiscovery.parse(payload).candidates.isEmpty)
        payload.removeValue(forKey: "joyReactor")
        XCTAssertTrue(try PageMediaDiscovery.parse(payload).candidates.isEmpty)
    }

    func testArtworkFailureContextUsesObservedRedirectsAndKeepsExactArtwork() throws {
        var context = ArtworkLookupFailure.Context()
        let wrapper = URL(string: "https://share.google/fixture?url=https%3A%2F%2Fwww.pixiv.net%2Fartworks%2F99999")!
        try context.observe(wrapper)
        XCTAssertNil(context.pageURL, "A wrapper query is not an observed artwork redirect")
        try context.observe(pixivPage)
        XCTAssertEqual(context.pageURL?.absoluteString, "https://www.pixiv.net/en/artworks/12345")
        let canonical = URL(string: "https://pixiv.net/artworks/12345")!
        try context.observe(canonical)
        XCTAssertEqual(context.pageURL, canonical)
        for target in ["https://www.pixiv.net/artworks/99999", "https://joyreactor.com/post/12345",
                       "https://example.test/unrelated", "https://share.google/another-wrapper"] {
            XCTAssertThrowsError(try context.observe(URL(string: target)!)) { error in
                XCTAssertEqual((error as? ArtworkLookupFailure)?.pageURL, canonical)
            }
            XCTAssertEqual(context.pageURL, canonical)
        }
        XCTAssertThrowsError(try context.observe(URL(string: "https://accounts.pixiv.net/login")!)) { error in
            guard let failure = error as? ArtworkLookupFailure,
                  case DownloaderError.authenticationRequired = failure.underlying else {
                return XCTFail("Expected exact artwork context with an authentication failure")
            }
            XCTAssertEqual(failure.pageURL, canonical)
        }
        var joyContext = ArtworkLookupFailure.Context()
        try joyContext.observe(joyPage)
        let joyAlias = URL(string: "https://www.joyreactor.com/post/12345")!
        try joyContext.observe(joyAlias)
        XCTAssertEqual(joyContext.pageURL, joyAlias)
        XCTAssertThrowsError(try joyContext.observe(URL(string: "https://joyreactor.cc/post/12345")!)) { error in
            XCTAssertEqual((error as? ArtworkLookupFailure)?.pageURL, joyAlias)
        }
    }

    func testArtworkFailurePreservesCauseWithoutWrappingCancellationOrWrappingTwice() throws {
        let cause = DownloaderError.authenticationRequired
        let failure = try XCTUnwrap(ArtworkLookupFailure.wrapping(cause, for: pixivPage) as? ArtworkLookupFailure)
        XCTAssertEqual(failure.pageURL.absoluteString, "https://www.pixiv.net/en/artworks/12345")
        XCTAssertEqual(failure.localizedDescription, cause.localizedDescription)
        let unchanged = try XCTUnwrap(ArtworkLookupFailure.wrapping(failure, for: joyPage) as? ArtworkLookupFailure)
        XCTAssertEqual(unchanged.pageURL, failure.pageURL)
        XCTAssertFalse(unchanged.underlying is ArtworkLookupFailure)
        guard case DownloaderError.authenticationRequired = unchanged.underlying else {
            return XCTFail("The original failure must remain available")
        }
        XCTAssertTrue(ArtworkLookupFailure.wrapping(CancellationError(), for: pixivPage) is CancellationError)
        let cancelled = ArtworkLookupFailure.wrapping(URLError(.cancelled), for: pixivPage)
        XCTAssertFalse(cancelled is ArtworkLookupFailure)
        XCTAssertEqual((cancelled as NSError).domain, NSURLErrorDomain)
        XCTAssertEqual((cancelled as NSError).code, NSURLErrorCancelled)
        XCTAssertFalse(ArtworkLookupFailure.wrapping(cause, for: nil) is ArtworkLookupFailure)
        let guessed = URL(string: "https://search.app/fixture?target=https%3A%2F%2Fjoyreactor.com%2Fpost%2F12345")!
        XCTAssertFalse(ArtworkLookupFailure.wrapping(cause, for: guessed) is ArtworkLookupFailure)
    }
}
