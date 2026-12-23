import XCTest
import Foundation
@testable import DylanDownloaderCore

final class InstagramPostDiscoveryTests: XCTestCase {
    let page = URL(string: "https://www.instagram.com/p/ExactPost/?signed=keep%2Bvalue")!
    let full = "https://scontent-fixture.cdninstagram.com/v/full.webp?sig=keep%2Bvalue"
    func media(_ code: String = "ExactPost", variants: [[String: Any]]? = nil) -> [String: Any] {
        ["code": code, "original_width": 1440, "original_height": 1920, "media_type": 1,
         "image_versions2": ["candidates": variants ?? [["url": full], ["url": full + "&stp=c0.240.1440.1440a_dst-webp_s640x640"]]]]
    }
    func markup(_ node: [String: Any]) throws -> String {
        "<meta property='og:image' content='\(full)&amp;stp=c0.0.640.640a_dst-jpg_s640x640'><script type='application/json'>" + String(decoding: try JSONSerialization.data(withJSONObject: ["data": ["post": node]]), as: UTF8.self) + "</script>"
    }
    func testExplicitFullImageBeatsSquarePreviewWithoutURLRewriting() throws {
        let found = MediaDiscovery.candidates(in: try markup(media()), pageURL: page)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.url.absoluteString, full)
        XCTAssertEqual(found.first?.quality?.width, 1440)
        XCTAssertEqual(found.first?.quality?.height, 1920)
        XCTAssertEqual(found.first?.kind, .image)
    }
    func testOpenGraphPreviewAloneIsNotOfferedAsACompletePhoto() {
        XCTAssertTrue(MediaDiscovery.candidates(in: "<meta property='og:image' content='\(full)&amp;stp=dst-jpg_s640x640'>", pageURL: page).isEmpty)
    }

    func testTrackingLinkAndManualURLUseTheSameVerifiedSinglePhotoEmbed() throws {
        let canonical = URL(string: "https://www.instagram.com/p/ExactPost/")!
        let embed = canonical.appendingPathComponent("embed", isDirectory: true)
        let sharedLinks = [
            canonical.absoluteString + "?fqnt=example&igsh=example",
            canonical.absoluteString + "?evlk=Zml4dHVyZQ==",
            canonical.absoluteString + "?evlk=Zml4dHVyZTEy",
            canonical.absoluteString + "?evlk=Zml4dHVyZQ%3D%3D&utm_source=ig_web_copy_link",
            canonical.absoluteString + "?lqvp=Zml4dHVyZTEy"
        ]
        XCTAssertEqual(InstagramPostDiscovery.lookupURL(for: page), page)
        let signedShare = URL(string: page.absoluteString + "&evlk=Zml4dHVyZQ==")!
        XCTAssertEqual(InstagramPostDiscovery.lookupURL(for: signedShare), signedShare)
        XCTAssertNil(InstagramPostDiscovery.embedURL(for: signedShare))
        let carousel = URL(string: canonical.absoluteString + "?img_index=2&evlk=Zml4dHVyZQ==")!
        XCTAssertEqual(InstagramPostDiscovery.lookupURL(for: carousel), carousel)
        XCTAssertNil(InstagramPostDiscovery.embedURL(for: carousel))
        let source = full.replacingOccurrences(of: "&", with: "&amp;")
        let html = """
        <div class="Embed" data-media-type="GraphImage" data-permalink="/p/ExactPost/">
          <img class="Avatar" src="https://scontent-fixture.cdninstagram.com/avatar.jpg">
          <a class="EmbeddedMedia" href="/p/ExactPost/?utm_source=ig_embed">
            <img class="EmbeddedMediaImage" src="\(source)">
          </a>
        </div>
        """
        for raw in sharedLinks {
            let shared = try SharedLinkDiscovery.sharedURL(from: raw)
            XCTAssertEqual(try MediaDiscovery.inputURL(raw), shared)
            XCTAssertEqual(InstagramPostDiscovery.lookupURL(for: shared), canonical, raw)
            XCTAssertEqual(InstagramPostDiscovery.embedURL(for: shared), embed, raw)
            guard let photo = InstagramPostDiscovery.embeddedPhoto(in: html, from: embed, for: shared) else {
                XCTFail("The same-post embed should expose its full image: \(raw)")
                continue
            }
            XCTAssertEqual(photo.url.absoluteString, full)
            XCTAssertEqual(photo.sourcePageURL, canonical)
            XCTAssertEqual(try SharedLinkDiscovery.result(from: [photo], requestedURL: shared).candidates, [photo])
        }
        XCTAssertNil(InstagramPostDiscovery.embeddedPhoto(in: html, from: page, for: canonical))
        XCTAssertNil(InstagramPostDiscovery.embeddedPhoto(in: html.replacingOccurrences(of: "GraphImage", with: "GraphVideo"),
                                                         from: embed, for: canonical))
        XCTAssertNil(InstagramPostDiscovery.embeddedPhoto(in: html.replacingOccurrences(of: "/p/ExactPost/", with: "/p/Other/"),
                                                         from: embed, for: canonical))
        XCTAssertNil(InstagramPostDiscovery.embeddedPhoto(in: html.replacingOccurrences(of: source, with: source + "&amp;stp=c0.0.640.640a"),
                                                         from: embed, for: canonical))
    }
    func testAnotherPostAndRedirectedLoginCannotSupplyThePhoto() throws {
        XCTAssertTrue(MediaDiscovery.candidates(in: try markup(media("DifferentPost")), pageURL: page).isEmpty)
        XCTAssertTrue(MediaDiscovery.candidates(in: try markup(media()), pageURL: URL(string: "https://www.instagram.com/accounts/login/")!, requestedURL: page).isEmpty)
    }
    func testLargerSquareVariantIsRejectedAgainstPortraitDimensions() {
        let nodes = [media(variants: [["url": full + "&large=1", "width": 2000, "height": 2000],
                                    ["url": full + "&portrait=1", "width": 1080, "height": 1440]])]
        let found = InstagramPostDiscovery.candidates(in: nodes, for: page)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.url.query, "sig=keep%2Bvalue&portrait=1")
    }
    func testCarouselRetainsDistinctPhotosAndIgnoresRecommendations() throws {
        let urls = (1...3).map { full + "&slide=\($0)" }
        let heights = [1911, 1910, 1911]
        let slides = zip(urls, heights).map { url, height in
            media(variants: [["url": url, "width": 1440, "height": height]])
        }
        let carouselTypes: [[String: Any]] = [
            ["carousel_media": slides],
            ["edge_sidecar_to_children": ["edges": slides.map { ["node": $0] }]],
        ]
        for carousel in carouselTypes {
            let post = media().merging(carousel) { _, carouselValue in carouselValue }
            let html = try markup(["recommendations": [media("WrongPost")], "selected": post])
            let images = MediaDiscovery.candidates(in: html, pageURL: page)
            XCTAssertEqual(images.map { $0.url.absoluteString }, urls)
            let shared = try SharedLinkDiscovery.result(from: images, requestedURL: page)
            for candidates in [images, shared.candidates] {
                let choices = MediaCandidate.selectableAssets(in: MediaQuality.orderedCandidates(candidates))
                XCTAssertEqual(choices.map { $0.url.absoluteString }, urls)
                XCTAssertEqual(choices.map { $0.quality?.height }, heights.map { Optional($0) })
            }
        }
    }
    func testSharedInstagramPhotoRemainsAnImageFromTheExactPost() throws {
        let candidates = InstagramPostDiscovery.candidates(in: [media()], for: page)
        let result = try SharedLinkDiscovery.result(from: candidates, requestedURL: page)
        XCTAssertEqual(result.candidates.first?.kind, .image)
        XCTAssertEqual(result.candidates.first?.url.absoluteString, full)
        XCTAssertEqual(result.candidates.first?.sourcePageURL, page)
    }

    func testMusicFromTheExactPostUsesTheSelectedClipAndKeepsTheOriginalPhoto() throws {
        let share = URL(string: "https://www.instagram.com/fixture_user/p/ExactPost/?gwpx=fixture")!
        let soundtrack = "https://scontent-fixture.fbcdn.net/audio.mp4?sig=original%2Btoken"
        let info: [String: Any] = [
            "music_asset_info": ["progressive_download_url": soundtrack, "web_30s_preview_download_url": soundtrack + "&preview=1"],
            "music_consumption_info": ["audio_asset_start_time_in_ms": 12_345, "overlap_duration_in_ms": 18_250]
        ]
        let musicOnly: [String: Any] = ["code": "ExactPost", "music_metadata": ["music_info": info]]
        let root = ["nodes": [media(), musicOnly]]
        let html = try markup(root)
        let found = MediaDiscovery.candidates(in: html, pageURL: share)
        let photo = try XCTUnwrap(SharedLinkDiscovery.result(from: found, requestedURL: share).candidates.first)
        XCTAssertEqual(photo.url.absoluteString, full)
        XCTAssertEqual(photo.kind, .image)
        XCTAssertFalse(photo.needsMediaAssembly)
        let video = try XCTUnwrap(photo.instagramMusicVideo)
        XCTAssertTrue(video.isInstagramMusicVideo)
        XCTAssertTrue(video.needsMediaAssembly)
        XCTAssertNotEqual(video.id, photo.id)
        XCTAssertEqual(video.instagramPostMusic, InstagramPostMusic(postID: "ExactPost", url: URL(string: soundtrack)!,
            startMilliseconds: 12_345, durationMilliseconds: 18_250))
        let payload: [String: Any] = ["version": 1, "pageURL": share.absoluteString, "mode": "generic",
            "title": "Fixture", "items": [], "capped": false, "instagramMedia": [media(), musicOnly]]
        XCTAssertEqual(try PageMediaDiscovery.parse(payload).candidates.first?.instagramMusicVideo, video)
    }

    func testWrongPostMutedOrIncompleteAudioCannotBecomeAMusicExport() throws {
        let soundtrack = "https://scontent-fixture.fbcdn.net/audio.m4a"
        let original: [String: Any] = ["original_sound_info": ["progressive_download_url": soundtrack]]
        XCTAssertNotNil(InstagramPostDiscovery.candidates(in: [media().merging(original) { _, new in new }], for: page)
            .first?.instagramMusicVideo)
        let wrong = media("DifferentPost").merging(original) { _, new in new }
        XCTAssertNil(InstagramPostDiscovery.candidates(in: [media(), wrong], for: page).first?.instagramMusicVideo)
        for url in [soundtrack, soundtrack + "?bytestart=100", "https://untrusted.example/audio.mp4", "https://scontent-fixture.fbcdn.net/master.m3u8"] {
            let info: [String: Any] = ["music_asset_info": ["progressive_download_url": url],
                "music_consumption_info": ["audio_asset_start_time_in_ms": 1_000, "should_mute_audio": url == soundtrack]]
            let photo = try XCTUnwrap(InstagramPostDiscovery.candidates(in: [media().merging(["music_info": info]) { _, new in new }],
                                                                      for: page).first)
            XCTAssertNil(photo.instagramMusicVideo, url)
            XCTAssertFalse(photo.needsMediaAssembly)
        }
    }
    func testSafariPayloadUsesScopedMetadataAndRejectsOldGenericPreviewRows() throws {
        var payload: [String: Any] = ["version": 1, "pageURL": page.absoluteString, "title": "Fixture", "mode": "generic", "capped": false,
            "items": [["url": full + "&stp=dst-jpg_s640x640", "kind": "image"]]]
        XCTAssertTrue(try PageMediaDiscovery.parse(payload).candidates.isEmpty)
        payload["instagramMedia"] = [media()]
        XCTAssertEqual(try PageMediaDiscovery.parse(payload).candidates.first?.url.absoluteString, full)
    }
    func testUntrustedHostsAndCroppedOnlyMediaFailClosed() {
        XCTAssertNil(InstagramPostDiscovery.postID(for: URL(string: "https://instagram.com.evil.test/p/ExactPost/")!))
        XCTAssertTrue(InstagramPostDiscovery.candidates(in: [media(variants: [["url": "https://evil.test/original.jpg"]])], for: page).isEmpty)
        XCTAssertTrue(InstagramPostDiscovery.candidates(in: [media(variants: [["url": full + "&stp=c0.240.1440.1440a_dst-webp_s640x640"]])], for: page).isEmpty)
    }

    func testReelReadsExactPolarisLoggedOutVideoInsteadOfItsCoverOrRecommendations() throws {
        let reel = URL(string: "https://www.instagram.com/reel/DfxY5MAhjYE/")!
        let mp4 = "https://scontent-fixture.cdninstagram.com/video.mp4?sig=keep%2Bvalue&literal=one&amp;two"
        let video: [String: Any] = ["code": "DfxY5MAhjYE", "media_type": 2,
            "image_versions2": ["candidates": [["url": full]]],
            "video_versions": [["type": 101, "url": mp4], ["type": 102, "url": mp4]]]
        let root: [String: Any] = ["require": [["__bbox": ["result": ["data": [
            "xig_polaris_media": ["__typename": "XIGPolarisVideoMedia", "code": "DfxY5MAhjYE",
                "if_not_gated_logged_out": video]]]]]], "recommended": media("OtherReel")]
        let html = "<meta property='og:image' content='\(full)'><script type='application/json'>"
            + String(decoding: try JSONSerialization.data(withJSONObject: root), as: UTF8.self) + "</script>"
        let found = MediaDiscovery.candidates(in: html, pageURL: reel, requestedURL: reel)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.url.absoluteString, mp4)
        XCTAssertEqual(found.first?.kind, .video)
        XCTAssertEqual(try SharedLinkDiscovery.result(from: found, requestedURL: reel).candidates.first?.url.absoluteString, mp4)
    }

    func testVideoURLOnlyPostsAndReelAliasesKeepTheirExactSource() throws {
        let reel = URL(string: "https://www.instagram.com/reels/ExactPost/")!
        let node: [String: Any] = ["shortcode": "ExactPost", "video_url": "https://scontent-fixture.cdninstagram.com/original.mp4?sig=keep%2Bvalue"]
        let html = try markup(node)
        let sharedPost = try SharedLinkDiscovery.sharedURL(from: "https://www.instagram.com/p/ExactPost/?evlk=Zml4dHVyZQ==")
        let cleanPost = InstagramPostDiscovery.lookupURL(for: sharedPost)
        let postVideos = MediaDiscovery.candidates(in: html, pageURL: cleanPost, requestedURL: sharedPost)
        let sharedVideo = try XCTUnwrap(SharedLinkDiscovery.result(from: postVideos, requestedURL: sharedPost).candidates.first)
        XCTAssertEqual(sharedVideo.url.absoluteString, node["video_url"] as? String)
        XCTAssertEqual(sharedVideo.kind, .video)
        XCTAssertEqual(MediaDiscovery.candidates(in: html, pageURL: reel).first?.kind, .video)
        let found = MediaDiscovery.candidates(in: html, pageURL: page, requestedURL: reel)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(try SharedLinkDiscovery.result(from: found, requestedURL: reel).candidates.first?.kind, .video)
        XCTAssertTrue(MediaDiscovery.candidates(in: html,
            pageURL: URL(string: "https://www.instagram.com/reel/Other/")!, requestedURL: reel).isEmpty)
    }

    func testReelCannotUsePhotoMetadataOrAnImageMasqueradingAsVideo() {
        let reel = URL(string: "https://www.instagram.com/reel/ExactPost/")!
        XCTAssertTrue(InstagramPostDiscovery.candidates(in: [media()], for: reel).isEmpty)
        for raw in [full, "https://evil.test/video.mp4", "https://cdninstagram.com.evil.test/video.mp4"] {
            let node: [String: Any] = ["code": "ExactPost", "media_type": 2, "video_versions": [["url": raw]]]
            XCTAssertTrue(InstagramPostDiscovery.candidates(in: [node], for: reel).isEmpty)
        }
    }

    func testReelBrowserSnapshotPrefersOwnedMetadataOverUnrelatedGenericVideo() throws {
        let reel = URL(string: "https://www.instagram.com/reel/ExactPost/")!
        let signed = "https://scontent-fixture.cdninstagram.com/owned.mp4?sig=a%2Bb"
        let node: [String: Any] = ["code": "ExactPost", "media_type": 2, "video_versions": [["url": signed]]]
        let payload: [String: Any] = ["version": 1, "pageURL": reel.absoluteString,
            "title": "Fixture", "mode": "instagramReel", "capped": false,
            "items": [["url": "https://cdn.example.test/other.mp4", "kind": "video"]], "instagramMedia": [node]]
        let result = try PageMediaDiscovery.parse(payload)
        XCTAssertEqual(result.candidates.count, 1)
        XCTAssertEqual(result.candidates.first?.url.absoluteString, signed)
    }

    private let storyID = "4000000000000000123"
    private let storyVideo = "https://scontent-fixture.cdninstagram.com/story.mp4?sig=keep%2Bvalue"
    private var storyPage: URL { URL(string: "https://www.instagram.com/stories/fixture_user/\(storyID)/")! }

    func testStoryLinkKeepsTheExactIDAndOnlyRemovesShareTags() throws {
        let shared = try XCTUnwrap(URL(string: "https://m.instagram.com/stories/Fixture_User/\(storyID)?utm_source=ig_story_item_share&lqvp=fixture"))
        let story = try XCTUnwrap(InstagramPostDiscovery.story(for: shared))
        XCTAssertEqual(story.username, "fixture_user")
        XCTAssertEqual(story.id, storyID)
        XCTAssertEqual(InstagramPostDiscovery.lookupURL(for: shared), storyPage)
        let signed = try XCTUnwrap(URL(string: storyPage.absoluteString + "?token=keep%2Bvalue"))
        XCTAssertEqual(InstagramPostDiscovery.lookupURL(for: signed), signed)
        for text in ["https://www.instagram.com/stories/fixture_user/",
                     "https://www.instagram.com/stories/highlights/\(storyID)/",
                     "https://www.instagram.com.evil.test/stories/fixture_user/\(storyID)/",
                     "https://www.instagram.com:8080/stories/fixture_user/\(storyID)/",
                     "https://www.instagram.com/stories/fixture_user/\(storyID)/next"] {
            XCTAssertNil(InstagramPostDiscovery.story(for: try XCTUnwrap(URL(string: text))), text)
        }
    }

    func testStoryLookupKeepsTheOriginalAndRejectsOtherStoriesAndPreviews() throws {
        let poster = ["candidates": [["url": full]]]
        let video: [String: Any] = ["id": storyID + "_100", "media_type": 2, "video_versions": [
            ["url": storyVideo + "&byteend=345", "width": 1920, "height": 2560],
            ["url": storyVideo, "width": 720, "height": 1280]
        ], "image_versions2": poster]
        let wrongOwner: [String: Any] = ["pk": storyID, "user": ["username": "elsewhere"],
            "video_url": "https://scontent-fixture.cdninstagram.com/wrong-owner.mp4"]
        let adjacent: [String: Any] = ["pk": "4000000000000000124", "video_url": storyVideo]
        let conflicting: [String: Any] = ["id": storyID + "_100", "pk": "4000000000000000124", "video_url": storyVideo]
        let html = try markup(["stories": [video, wrongOwner, adjacent, conflicting]])
        let found = MediaDiscovery.candidates(in: html, pageURL: storyPage, requestedURL: storyPage)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.kind, .video)
        XCTAssertEqual(found.first?.url.absoluteString, storyVideo)
        XCTAssertEqual(found.first?.quality?.height, 1280)
        let result = try SharedLinkDiscovery.result(from: found, requestedURL: storyPage)
        XCTAssertEqual(result.mode, .instagramStory)
        XCTAssertEqual(result.pageURL, storyPage)

        let otherPage = try XCTUnwrap(URL(string: "https://www.instagram.com/stories/fixture_user/4000000000000000124/"))
        XCTAssertTrue(MediaDiscovery.candidates(in: html, pageURL: otherPage, requestedURL: storyPage).isEmpty)
        XCTAssertThrowsError(try SharedLinkDiscovery.result(from: found, requestedURL: otherPage))
        let posterOnly: [String: Any] = ["pk": storyID, "media_type": 2, "image_versions2": poster]
        let onlyPreviews = try markup(["items": [wrongOwner, adjacent, conflicting, posterOnly]])
            + "<video src='\(storyVideo)'></video>"
        XCTAssertTrue(MediaDiscovery.candidates(in: onlyPreviews, pageURL: storyPage).isEmpty)
        let photo: [String: Any] = ["pk": storyID, "media_type": 1, "image_versions2": poster]
        let pictures = MediaDiscovery.candidates(in: try markup(photo), pageURL: storyPage)
        XCTAssertEqual(pictures.first?.kind, .image)
        XCTAssertEqual(pictures.first?.url.absoluteString, full)
        XCTAssertTrue(InstagramPostDiscovery.candidates(in: [posterOnly, photo], for: storyPage).isEmpty)
    }

    func testStorySnapshotValidatesTheStoryAndRequiresABoundPlayer() throws {
        let matching: [String: Any] = ["pk": storyID, "media_type": 2, "video_url": storyVideo]
        var payload: [String: Any] = ["version": 1, "pageURL": storyPage.absoluteString, "title": "Fixture",
            "mode": "instagramStory", "capped": false, "storyID": storyID, "items": [], "instagramMedia": []]
        let empty = try PageMediaDiscovery.parse(payload)
        XCTAssertTrue(empty.candidates.isEmpty)
        XCTAssertTrue(empty.explanation.contains("open it in Safari"))
        payload["instagramStoryPlayer"] = matching
        XCTAssertEqual(try PageMediaDiscovery.parse(payload).candidates.first?.url.absoluteString, storyVideo)
        payload["instagramStoryPlayer"] = ["pk": "4000000000000000124", "video_url": storyVideo]
        XCTAssertTrue(try PageMediaDiscovery.parse(payload).candidates.isEmpty)
        payload["items"] = [["kind": "video", "url": storyVideo]]
        XCTAssertThrowsError(try PageMediaDiscovery.parse(payload))
        payload["items"] = []
        payload["storyID"] = "4000000000000000124"
        XCTAssertThrowsError(try PageMediaDiscovery.parse(payload))
    }
}
