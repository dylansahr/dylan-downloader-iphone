import XCTest
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import DylanDownloaderCore

/// Synthetic syndication responses exercise post/media association without
/// making network requests or depending on any account's login state.
final class XPostDiscoveryTests: XCTestCase {
    private let postID = "2114152161034600804"
    private var post: URL { URL(string: "https://x.com/example/status/\(postID)?s=46")! }

    func testPublicXDetailsBelongToTheSelectedAttachmentAndSurviveAQueueRoundTrip() throws {
        let payload = try response(media: [
            ["type": "photo", "media_url_https": "https://pbs.twimg.com/media/Fixture.jpg"]
        ], extra: [
            "user": ["screen_name": "example", "name": "Example Artist",
                     "profile_image_url_https": "https://pbs.twimg.com/profile_images/1/avatar_normal.jpg"],
            "created_at": "2026-12-13T20:57:00.000Z", "text": "First line &amp; friends\nSecond line",
            "conversation_count": 0, "favorite_count": 531, "view_count": true,
            "quoted_tweet": ["retweet_count": 99, "id_str": "987", "text": "Quoted &amp; visible",
                "user": ["screen_name": "quoted", "name": "Quoted Artist"],
                "mediaDetails": [["type": "photo", "media_url_https": "https://pbs.twimg.com/media/QuoteFixture.jpg"]]]
        ])
        let candidates = try XPostDiscovery.candidates(in: payload, for: post)
        XCTAssertEqual(candidates.count, 1)
        let candidate = try XCTUnwrap(candidates.first)
        let details = try XCTUnwrap(candidate.xPostDetails)
        XCTAssertTrue(candidate.canSaveWithXPostDetails)
        XCTAssertEqual(details.displayName, "Example Artist")
        XCTAssertEqual(details.handle, "example")
        XCTAssertEqual(details.avatarURL?.host, "pbs.twimg.com")
        XCTAssertEqual(details.caption, "First line & friends\nSecond line")
        XCTAssertEqual(details.postedAt, ISO8601DateFormatter().date(from: "2026-12-13T20:57:00Z"))
        XCTAssertEqual(details.replies, 0.formatted())
        XCTAssertEqual(details.likes, 531.formatted())
        XCTAssertNil(details.reposts)
        XCTAssertNil(details.views)
        XCTAssertTrue(details.canUsePublicLookup)
        XCTAssertEqual(details.quotedPost?.postID, "987")
        XCTAssertEqual(details.quotedPost?.displayName, "Quoted Artist")
        XCTAssertEqual(details.quotedPost?.caption, "Quoted & visible")
        XCTAssertEqual(details.quotedPost?.previewURL?.absoluteString, "https://pbs.twimg.com/media/QuoteFixture.jpg")

        var pending = DownloadItem(candidate: candidate)
        pending.includeXPostDetails = true
        let encoded = try JSONEncoder().encode(pending)
        let decoded = try JSONDecoder().decode(DownloadItem.self, from: encoded)
        XCTAssertEqual(decoded.includeXPostDetails, true)
        XCTAssertEqual(decoded.candidate.xPostDetails, details)
        var priorDetails = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(details)) as? [String: Any])
        priorDetails.removeValue(forKey: "quotedPost")
        let prior = try JSONDecoder().decode(XPostDetails.self, from: JSONSerialization.data(withJSONObject: priorDetails))
        XCTAssertEqual(prior.handle, "example")
        XCTAssertNil(prior.quotedPost)
        var record = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        record.removeValue(forKey: "includeXPostDetails")
        var oldCandidate = try XCTUnwrap(record["candidate"] as? [String: Any])
        oldCandidate.removeValue(forKey: "xPostDetails")
        record["candidate"] = oldCandidate
        let older = try JSONDecoder().decode(DownloadItem.self, from: JSONSerialization.data(withJSONObject: record))
        XCTAssertNil(older.includeXPostDetails)
        XCTAssertFalse(older.candidate.canSaveWithXPostDetails)
    }

    func testPostLinksKeepTheExactLargeID() {
        let accepted = [
            "https://x.com/example/status/\(postID)",
            "https://www.x.com/example/status/\(postID)?s=46",
            "https://twitter.com/example/status/\(postID)/",
            "https://mobile.twitter.com/example/status/\(postID)",
            "https://x.com/i/web/status/\(postID)",
            "https://x.com/i/status/\(postID)",
            "https://x.com/example/status/\(postID)/video/1",
            "https://x.com/example/status/\(postID)/photo/1",
            "https://vxtwitter.com/example/status/\(postID)?a=fixture%2Bvalue&s=19",
            "https://www.vxtwitter.com/example/status/\(postID)/video/1?tracking=fixture#player"
        ]
        for value in accepted {
            XCTAssertEqual(XPostDiscovery.postID(for: URL(string: value)!), postID, value)
        }
        for attachment in ["video/1", "photo/2/"] {
            let viewer = URL(string: "https://x.com/example/status/\(postID)/\(attachment)?s=46#viewer")!
            XCTAssertEqual(XPostDiscovery.browserPostURL(for: viewer), URL(string: accepted[0] + "?s=46#viewer"))
        }
        XCTAssertEqual(XPostDiscovery.browserPostURL(for: post), post)
        for value in accepted.suffix(2) {
            let mirror = URL(string: value)!
            XCTAssertEqual(XPostDiscovery.browserPostURL(for: mirror), URL(string: accepted[0]))
            XCTAssertFalse(XPostDiscovery.isWebsiteURL(mirror))
        }
    }

    func testOnlyRecognizedSecurePostLinksAreResolved() {
        let rejected = [
            "http://x.com/example/status/\(postID)",
            "https://x.com.evil.example/example/status/\(postID)",
            "https://evil-x.com/example/status/\(postID)",
            "https://x.com@evil.example/example/status/\(postID)",
            "https://name:secret@x.com/example/status/\(postID)",
            "https://x.com:8443/example/status/\(postID)",
            "https://x.com:70000/example/status/\(postID)",
            "https://x.com/example",
            "https://x.com/example/status/",
            "https://x.com/example/status/\(postID)extra",
            "https://x.com/example/status/２１１４１５２１６１０３４６００８０４",
            "https://x.com/example/status/\(postID)/likes",
            "http://vxtwitter.com/example/status/\(postID)",
            "https://vxtwitter.com.evil.example/example/status/\(postID)",
            "https://user:secret@vxtwitter.com/example/status/\(postID)",
            "https://vxtwitter.com:8443/example/status/\(postID)",
            "https://vxtwitter.com/example/status/\(postID)/likes",
            "https://video.twimg.com/tweet_video/animation.mp4"
        ]
        for value in rejected {
            guard let url = URL(string: value) else { continue }
            XCTAssertNil(XPostDiscovery.postID(for: url), value)
            XCTAssertNil(XPostDiscovery.browserPostURL(for: url), value)
        }
    }

    func testXProfileRequiresAnIndividualPostBeforeInspectingThePage() async {
        let profile = URL(string: "https://x.com/example")!
        XCTAssertTrue(XPostDiscovery.isWebsiteURL(profile))
        XCTAssertTrue(XPostDiscovery.isWebsiteURL(URL(string: "https://mobile.twitter.com/example")!))
        for value in ["https://x.com.evil.example/example", "https://example.com/", "http://x.com/example", "https://name:secret@x.com/example", "https://x.com:8443/example"] {
            XCTAssertFalse(XPostDiscovery.isWebsiteURL(URL(string: value)!), value)
        }
        do {
            // The known X profile is rejected before an HTTP request is made;
            // its avatar must never be returned as the requested post media.
            _ = try await MediaDiscovery.inspect(profile)
            XCTFail("An X profile must ask for an individual post.")
        } catch XPostDiscoveryError.choosePost {
            // Expected: the direct, actionable profile-specific result.
        } catch {
            XCTFail("Expected choosePost before networking, received \(error).")
        }
    }

    func testSignInHelpRecognizesOnlyTrustedXLoginPages() {
        let accepted = [
            "https://x.com/login",
            "https://www.x.com/login/",
            "https://x.com:443/i/flow/login?redirect_after_login=%2Fhome",
            "https://mobile.twitter.com/i/flow/login",
            "https://x.com/i/jf/onboarding/web?mode=login",
            "https://x.com/i/jf/onboarding/web/?mode=login&redirect_after_login=%2Fhome"
        ]
        for value in accepted {
            XCTAssertTrue(XPostDiscovery.isLoginURL(URL(string: value)!), value)
        }

        let rejected = [
            "http://x.com/login",
            "https://x.com.evil.example/login",
            "https://evil-x.com/login",
            "https://x.com@evil.example/login",
            "https://name:secret@x.com/login",
            "https://x.com:8443/login",
            "https://help.x.com/login",
            "https://x.com/%6Cogin",
            "https://x.com/login/extra",
            "https://x.com/home?next=/login",
            "https://x.com/example/status/\(postID)",
            "https://x.com/i/jf/onboarding/web",
            "https://x.com/i/jf/onboarding/web?mode=signup",
            "https://x.com/i/jf/onboarding/web?mode=login&mode=signup",
            "https://x.com/i/jf/onboarding/web?mode=login&mode=login",
            "https://x.com/i/jf/onboarding/web?mode=loginExtra",
            "https://x.com/i/jf/onboarding/web/extra?mode=login"
        ]
        for value in rejected {
            XCTAssertFalse(XPostDiscovery.isLoginURL(URL(string: value)!), value)
        }
    }

    func testTypedWebsiteAddressesOpenAsHTTPSWithoutLosingTheirQuery() throws {
        let cases = [
            "x.com/example": "https://x.com/example",
            "  x.com/example/status/\(postID)?s=46  ": "https://x.com/example/status/\(postID)?s=46",
            "www.twitter.com/example": "https://www.twitter.com/example",
            "//x.com/example": "https://x.com/example",
            "HTTPS://x.com/example": "https://x.com/example",
            "example.com:8443/clip.mp4?sig=a%2Bb%26c": "https://example.com:8443/clip.mp4?sig=a%2Bb%26c",
            "x.com/example?next=https%3A%2F%2Fexample.com%2Fa&one=1": "https://x.com/example?next=https%3A%2F%2Fexample.com%2Fa&one=1",
            "x.com/example?next=https://example.com/a&one=1": "https://x.com/example?next=https://example.com/a&one=1"
        ]
        for (typed, expected) in cases {
            XCTAssertEqual(try MediaDiscovery.inputURL(typed).absoluteString, expected, typed)
        }
        // Normalization is confined to user input. Network/discovered URLs
        // still have to be complete HTTPS links.
        XCTAssertThrowsError(try MediaDiscovery.validatedURL("x.com/example"))
    }

    func testTypedAddressNormalizationDoesNotUpgradeUnsafeOrInvalidLinks() {
        let invalid = [
            "http://x.com/example", "ftp://example.com/file", "javascript:alert(1)",
            "file:///etc/passwd", "data:text/plain,hello", "twitter://user?screen_name=example",
            "", "   ", "not a website", "x..com/example",
            "https://name:secret@x.com/example", "name:secret@x.com/example",
            "x.com:70000/example", "https://x.com:70000/example", "x.com/example\nother"
        ]
        for value in invalid {
            XCTAssertThrowsError(try MediaDiscovery.inputURL(value), value)
        }
    }

    func testOnlyXAppHandoffsFromAnActualSecureXPageAreSuppressed() {
        let origin = URL(string: "https://x.com/example")!
        let twitter = URL(string: "twitter://user?screen_name=example")!
        XCTAssertTrue(XPostDiscovery.isAppHandoff(twitter, from: origin))
        XCTAssertTrue(XPostDiscovery.isAppHandoff(URL(string: "x://status?id=\(postID)")!,
                                                from: URL(string: "https://mobile.twitter.com/example")!))
        for source in ["https://x.com.evil.example/example", "https://example.com/", "http://x.com/example", "https://x.com:8443/example", "https://name:secret@x.com/example", "https://video.twimg.com/tweet_video/Fixture.mp4"] {
            XCTAssertFalse(XPostDiscovery.isAppHandoff(twitter, from: URL(string: source)!), source)
        }
        XCTAssertFalse(XPostDiscovery.isAppHandoff(twitter, from: nil))
        for appURL in ["twitterauth://callback", "itms-apps://apps.apple.com/app/x", "https://x.com/example", "javascript:alert(1)", "twitter:example", "x:example"] {
            XCTAssertFalse(XPostDiscovery.isAppHandoff(URL(string: appURL)!, from: origin), appURL)
        }
    }

    func testGIFUsesItsMP4EvenWithZeroBitrateAndKeepsTheSignedQuery() throws {
        let original = "https://video.twimg.com/tweet_video/FixtureGIF.mp4?token=a%2Bb%26c&tag=12"
        let data = try response(media: [movie(type: "animated_gif", variants: [mp4(original, bitrate: 0)])], extra: [
            "user": ["profile_image_url_https": "https://pbs.twimg.com/profile_images/123/avatar.jpg"],
            "photos": [["url": "https://pbs.twimg.com/media/unrelated.jpg"]]
        ])
        let found = try XPostDiscovery.candidates(in: data, for: post)
        XCTAssertEqual(found.count, 1)
        let candidate = try XCTUnwrap(found.first)
        XCTAssertEqual(candidate.url.absoluteString, original)
        XCTAssertEqual(candidate.kind, .video)
        XCTAssertEqual(candidate.mimeType, "video/mp4")
        XCTAssertTrue(candidate.title.contains("GIF"))
        XCTAssertEqual(XPostDiscovery.postID(for: try XCTUnwrap(candidate.sourcePageURL)), postID)
    }

    func testBestMP4IsChosenPerAttachmentWithoutTakingAPlaylist() throws {
        let lower = "https://video.twimg.com/ext_tw_video/1/pu/vid/320x180/low.mp4"
        let best = "https://video.twimg.com/ext_tw_video/1/pu/vid/1920x1080/high.mp4?tag=12"
        let second = "https://video-s.twimg.com/amplify_video/2/vid/avc1/1280x720/second.mp4"
        let data = try response(media: [
            movie(variants: [mp4(lower, bitrate: 256_000),
                             ["content_type": "application/x-mpegURL", "url": "https://video.twimg.com/ext_tw_video/1/pu/pl/master.m3u8", "bitrate": 50_000_000],
                             mp4(best, bitrate: 5_000_000)]),
            movie(variants: [mp4(second, bitrate: 2_000_000)])
        ])
        let found = try XPostDiscovery.candidates(in: data, for: post)
        XCTAssertEqual(found.map(\.url.absoluteString), [best, second])
        XCTAssertTrue(found.allSatisfy { $0.kind == .video })
    }

    func testEqualBitratePrefersTheLargerKnownFrameSize() throws {
        let smaller = "https://video.twimg.com/amplify_video/1/vid/avc1/640x360/small.mp4"
        let larger = "https://video.twimg.com/amplify_video/1/vid/avc1/1920x1080/large.mp4"
        let data = try response(media: [movie(variants: [mp4(smaller, bitrate: 1000), mp4(larger, bitrate: 1000)])])
        XCTAssertEqual(try XPostDiscovery.candidates(in: data, for: post).map(\.url.absoluteString), [larger])
    }

    func testPublicHLSFallbackRetainsExactPostAndSignedManifest() throws {
        let original = "https://video.twimg.com/ext_tw_video/123/pu/pl/master.m3u8?sig=a%2Bb%26c&tag=12"
        let data = try response(media: [
            ["type": "photo", "media_url_https": "https://pbs.twimg.com/media/OwnedPhoto.jpg"],
            movie(variants: [["content_type": "application/x-mpegURL", "url": original]])
        ])
        let found = try XPostDiscovery.candidates(in: data, for: post)
        XCTAssertEqual(found.count, 2)
        let stream = try XCTUnwrap(found.last)
        XCTAssertEqual(stream.kind, .stream)
        XCTAssertEqual(stream.url.absoluteString, original)
        XCTAssertEqual(stream.sourcePageURL, post)
        XCTAssertEqual(stream.mimeType, "application/vnd.apple.mpegurl")
        XCTAssertTrue(HLSDownloadPolicy.canDownload(stream))
        XCTAssertNil(MediaDiscovery.automaticDownloadCandidate(in: [stream], requestedURL: post))
    }

    func testPublicHLSFallbackRejectsUnsafeAndNonManifestURLs() throws {
        for value in [
            "http://video.twimg.com/master.m3u8", "https://name:secret@video.twimg.com/master.m3u8",
            "https://video.twimg.com.evil.example/master.m3u8", "https://example.com/master.m3u8",
            "https://video.twimg.com:8443/master.m3u8", "https://video.twimg.com/part.mp4?filename=master.m3u8",
            "https://video.twimg.com/master.m3u8#other", "blob:https://x.com/fixture"
        ] {
            let data = try response(media: [movie(variants: [["content_type": "application/x-mpegURL", "url": value]])])
            XCTAssertThrowsError(try XPostDiscovery.candidates(in: data, for: post), value) { error in
                XCTAssertEqual(error as? XPostDiscoveryError, .noDirectVideo)
            }
        }
    }

    func testPublicVideoRetainsReportedDimensionsFrameRateAndBitrate() throws {
        let original = "https://video.twimg.com/amplify_video/1/vid/avc1/1920x1080/fixture.mp4?sig=unchanged"
        var variant = mp4(original, bitrate: 5_000_000)
        variant["width"] = 1920
        variant["height"] = 1080
        variant["fps"] = 60
        let data = try response(media: [movie(variants: [variant])])
        let video = try XCTUnwrap(XPostDiscovery.candidates(in: data, for: post).first)
        XCTAssertEqual(video.url.absoluteString, original)
        XCTAssertEqual(video.quality?.width, 1920)
        XCTAssertEqual(video.quality?.height, 1080)
        XCTAssertEqual(video.quality?.frameRate, 60)
        XCTAssertEqual(video.quality?.bitrate, 5_000_000)
        XCTAssertEqual(video.quality?.origin, .reported)
    }

    func testOversizedVariantListDoesNotSilentlySelectAnEarlierLowerQualityFile() throws {
        let variant = mp4("https://video.twimg.com/tweet_video/Fixture.mp4", bitrate: 1000)
        let data = try response(media: [movie(variants: Array(repeating: variant, count: DownloadPolicy.maximumCandidates + 1))])
        XCTAssertThrowsError(try XPostDiscovery.candidates(in: data, for: post)) { error in
            XCTAssertEqual(error as? XPostDiscoveryError, .responseTooLarge)
        }
    }

    func testPostPhotosUseTheAttachmentURLAndNotItsAuthorsAvatar() throws {
        let photo = "https://pbs.twimg.com/media/FullPhoto.jpg?format=jpg&name=orig"
        let data = try response(media: [["type": "photo", "media_url_https": photo]], extra: [
            "user": ["profile_image_url_https": "https://pbs.twimg.com/profile_images/123/avatar.jpg"],
            "quoted_tweet": ["id_str": "999", "mediaDetails": [["type": "photo", "media_url_https": "https://pbs.twimg.com/media/quote.jpg"]]]
        ])
        let found = try XPostDiscovery.candidates(in: data, for: post)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.url.absoluteString, photo)
        XCTAssertEqual(found.first?.kind, .image)
        XCTAssertEqual(found.first?.xOriginalPhotoURL?.absoluteString, photo)
    }

    func testOnlyOrdinaryXPhotoURLsRequestTheOriginal() throws {
        let host = "https://pbs.twimg.com"
        let original = URL(string: host + "/media/Photo_1?format=png&name=orig")!
        let preview = URL(string: host + "/media/Photo_1?format=png&name=small")!
        for source in [preview.absoluteString, host + "/media/Photo_1.png:large", host + "/media/Photo_1.png"] {
            let listed = URL(string: source)!
            let candidate = MediaCandidate(url: listed, title: "Photo", kind: MediaDiscovery.kind(for: listed))
            XCTAssertEqual(candidate.kind, .image)
            XCTAssertEqual(candidate.url, listed)
            XCTAssertEqual(candidate.xOriginalPhotoURL, original)
            XCTAssertEqual(candidate.previewImageURL, preview)
            for status in [200, 403, 404, 410, 429, 500] {
                let response = try XCTUnwrap(HTTPURLResponse(url: original, statusCode: status, httpVersion: nil, headerFields: nil))
                XCTAssertEqual(candidate.isMissingXPhotoOriginal(response), [404, 410].contains(status))
            }
            let other = try XCTUnwrap(HTTPURLResponse(url: preview, statusCode: 404, httpVersion: nil, headerFields: nil))
            XCTAssertFalse(candidate.isMissingXPhotoOriginal(other))
        }
        let ineligible = [
            host + "/media/Photo_1.png?name=small&sig=fixture%2Bsecret",
            host + "/media/Photo_1.png?name=small&name=large",
            host + "/media/Photo_1.png?format=jpg&name=small",
            host + "/media/Photo_1.png?name=unknown",
            host + "/media/Photo_1%2Fother.png?name=small",
            host + "/media/Photo_1.gif?name=small",
            host + "/profile_images/123/Avatar.png",
            "https://pbs.twimg.com.example.test/media/Photo_1.png",
            "https://pbs.twimg.com:8443/media/Photo_1.png"
        ]
        for source in ineligible {
            let url = URL(string: source)!
            let candidate = MediaCandidate(url: url, title: "Image", kind: .image)
            XCTAssertNil(candidate.xOriginalPhotoURL, source)
            XCTAssertEqual(candidate.previewImageURL, url)
        }
        XCTAssertNil(MediaCandidate(url: preview, title: "Cover", kind: .image, isCover: true).xOriginalPhotoURL)
    }

    func testAvatarsPostersQuotedPostsAndRepliesCannotStandInForRequestedMedia() throws {
        let unrelatedMovie = movie(variants: [mp4("https://video.twimg.com/tweet_video/Unrelated.mp4", bitrate: 0)])
        let data = try response(media: [], extra: [
            "user": ["profile_image_url_https": "https://pbs.twimg.com/profile_images/123/avatar.jpg"],
            "video": ["poster": "https://pbs.twimg.com/tweet_video_thumb/Poster.jpg"],
            "quoted_tweet": ["id_str": "999", "mediaDetails": [unrelatedMovie]],
            "parent": ["id_str": "998", "mediaDetails": [unrelatedMovie]],
            "conversation": [["id_str": "997", "mediaDetails": [unrelatedMovie]]]
        ])
        XCTAssertThrowsError(try XPostDiscovery.candidates(in: data, for: post))

        let disguisedAvatar = try response(media: [["type": "photo", "media_url_https": "https://pbs.twimg.com/profile_images/123/avatar.jpg"]])
        XCTAssertThrowsError(try XPostDiscovery.candidates(in: disguisedAvatar, for: post))
    }

    func testMissingMovieCannotSilentlyBeReplacedByAnotherPhotoInThePost() throws {
        let data = try response(media: [
            ["type": "photo", "media_url_https": "https://pbs.twimg.com/media/RealPhoto.jpg"],
            movie(variants: [["content_type": "application/dash+xml", "url": "https://video.twimg.com/master.mpd"]])
        ])
        XCTAssertThrowsError(try XPostDiscovery.candidates(in: data, for: post))
    }

    func testMissingOrDifferentPostIdentityCannotReturnAnotherPostsMedia() throws {
        let media = [movie(type: "animated_gif", variants: [mp4("https://video.twimg.com/tweet_video/Fixture.mp4", bitrate: 0)])]
        let invalidIDs: [Any] = ["2114152161034600805", NSNull(), NSNumber(value: UInt64(2_114_152_161_034_600_804))]
        for idValue in invalidIDs {
            let data = try JSONSerialization.data(withJSONObject: ["id_str": idValue, "mediaDetails": media])
            XCTAssertThrowsError(try XPostDiscovery.candidates(in: data, for: post))
        }
        let missing = try JSONSerialization.data(withJSONObject: ["mediaDetails": media])
        XCTAssertThrowsError(try XPostDiscovery.candidates(in: missing, for: post))
    }

    func testUnavailableMalformedAndOversizedResponsesFailClearly() throws {
        let invalid = [
            Data("<html>Sign in</html>".utf8),
            Data("{}".utf8),
            Data("[]".utf8),
            Data("{\"__typename\":\"TweetTombstone\"}".utf8),
            try response(media: [], extra: ["error": "unavailable"]),
            Data(repeating: 0x20, count: DownloadPolicy.maximumHTMLBytes + 1)
        ]
        for data in invalid {
            XCTAssertThrowsError(try XPostDiscovery.candidates(in: data, for: post)) { error in
                XCTAssertFalse(error.localizedDescription.isEmpty)
            }
        }
    }

    func testPublicDiscoveryFailuresKeepTheirSpecificErrorTypes() throws {
        let streamingOnly = movie(variants: [[
            "content_type": "application/dash+xml",
            "url": "https://video.twimg.com/master.mpd"
        ]])
        let cases: [(Data, XPostDiscoveryError)] = [
            (Data("{}".utf8), .unavailable),
            (try response(media: []), .noAttachments),
            (try response(media: [streamingOnly]), .noDirectVideo),
            (Data(repeating: 0x20, count: XPostDiscovery.maximumResponseBytes + 1), .responseTooLarge)
        ]
        for (data, expected) in cases {
            XCTAssertThrowsError(try XPostDiscovery.candidates(in: data, for: post)) { error in
                XCTAssertEqual(error as? XPostDiscoveryError, expected)
            }
        }
    }

    func testUnsupportedOrUntrustedVariantsNeverBecomeAnOriginalDownload() throws {
        let invalidVariants: [[String: Any]] = [
            ["content_type": "application/dash+xml", "url": "https://video.twimg.com/a.mpd"],
            mp4("https://video.twimg.com/a.m3u8?filename=clip.mp4", bitrate: 1000),
            mp4("https://video.twimg.com.evil.example/clip.mp4", bitrate: 1000),
            mp4("https://example.com/clip.mp4", bitrate: 1000),
            mp4("http://video.twimg.com/tweet_video/clip.mp4", bitrate: 1000),
            mp4("https://name:secret@video.twimg.com/tweet_video/clip.mp4", bitrate: 1000),
            mp4("https://video.twimg.com:8443/tweet_video/clip.mp4", bitrate: 1000),
            mp4("blob:https://x.com/id", bitrate: 1000)
        ]
        for variant in invalidVariants {
            let data = try response(media: [movie(variants: [variant])])
            XCTAssertThrowsError(try XPostDiscovery.candidates(in: data, for: post), String(describing: variant["url"]))
        }
    }

    func testCompleteGIFMP4RecognitionExcludesImagesAndUnrelatedHosts() {
        for value in ["https://video.twimg.com/tweet_video/Fixture_1-2.mp4", "https://video-s.twimg.com/tweet_video/Fixture.mp4?tag=12"] {
            XCTAssertTrue(XPostDiscovery.isGIFVideoURL(URL(string: value)!), value)
        }
        for value in ["https://pbs.twimg.com/tweet_video_thumb/Fixture.jpg", "https://video.twimg.com.evil.example/tweet_video/Fixture.mp4", "https://video.twimg.com/tweet_video/Fixture.m3u8", "https://video.twimg.com/tweet_video/segments/0.mp4", "https://video.twimg.com/amplify_video/1/segment.mp4", "http://video.twimg.com/tweet_video/Fixture.mp4"] {
            XCTAssertFalse(XPostDiscovery.isGIFVideoURL(URL(string: value)!), value)
        }
    }

    func testKnownXGIFPosterMapsToTheCompleteMP4() {
        let poster = URL(string: "https://pbs.twimg.com/tweet_video_thumb/HVb6I3lWMAAjmW6.jpg?format=jpg&name=small")!
        XCTAssertEqual(XPostDiscovery.gifURL(fromPoster: poster)?.absoluteString,
                       "https://video.twimg.com/tweet_video/HVb6I3lWMAAjmW6.mp4")
        let plainPoster = URL(string: "https://pbs.twimg.com/tweet_video_thumb/HVb-botWcAE5oiz.png")!
        XCTAssertEqual(XPostDiscovery.gifURL(fromPoster: plainPoster)?.absoluteString,
                       "https://video.twimg.com/tweet_video/HVb-botWcAE5oiz.mp4")
    }

    func testGIFPosterMappingCannotRewriteAvatarsOrSignedForeignURLs() {
        let rejected = [
            "https://pbs.twimg.com/profile_images/123/avatar.jpg",
            "https://pbs.twimg.com.evil.example/tweet_video_thumb/Fixture.jpg",
            "https://name:secret@pbs.twimg.com/tweet_video_thumb/Fixture.jpg",
            "http://pbs.twimg.com/tweet_video_thumb/Fixture.jpg",
            "https://pbs.twimg.com:8443/tweet_video_thumb/Fixture.jpg",
            "https://pbs.twimg.com/tweet_video_thumb/../profile_images/avatar.jpg",
            "https://pbs.twimg.com/tweet_video_thumb/folder/Fixture.jpg",
            "https://pbs.twimg.com/tweet_video_thumb/Fixture.jpg/extra",
            "https://pbs.twimg.com/tweet_video_thumb/Fixture%2Fother.jpg",
            "https://pbs.twimg.com/tweet_video_thumb/Fixture.svg",
            "https://pbs.twimg.com/tweet_video_thumb/Fixture.jpg?token=private&name=small",
            "https://pbs.twimg.com/tweet_video_thumb/Ｆixture.jpg"
        ]
        for value in rejected {
            XCTAssertNil(XPostDiscovery.gifURL(fromPoster: URL(string: value)!), value)
        }
    }

    #if canImport(JavaScriptCore)
    func testPublicSyndicationTokenMatchesJavaScriptForLargeIDs() throws {
        // Public vectors for actual large post IDs and a large-ID boundary.
        // Nondecimal floating-point formatting can differ between JS engines
        // for tiny synthetic IDs; do not force V8's output onto JavaScriptCore.
        // These deterministic lookup values are not account credentials.
        let vectors = [
            "2114152161034600804": "54hsz5bm7f",
            "665052190608723968": "1m1bmpg2m2t",
            "9999999999999999999": "o8nxcsgioad"
        ]
        for (id, expected) in vectors {
            XCTAssertEqual(try XPostDiscovery.syndicationToken(for: id), expected)
        }
        for invalid in ["", "-1", "1.0", "1;throw new Error()", "１２３", "123456789012345678901"] {
            XCTAssertThrowsError(try XPostDiscovery.syndicationToken(for: invalid))
        }
    }
    #endif

    private func response(media: [[String: Any]], extra: [String: Any] = [:]) throws -> Data {
        var object: [String: Any] = ["id_str": postID, "mediaDetails": media]
        for (key, value) in extra { object[key] = value }
        return try JSONSerialization.data(withJSONObject: object)
    }

    private func movie(type: String = "video", variants: [[String: Any]]) -> [String: Any] {
        ["type": type,
         "media_url_https": "https://pbs.twimg.com/tweet_video_thumb/Preview.jpg",
         "video_info": ["variants": variants]]
    }

    private func mp4(_ url: String, bitrate: Int) -> [String: Any] {
        ["content_type": "video/mp4", "url": url, "bitrate": bitrate]
    }
}


final class PublicFallbackAndFacebookTests: XCTestCase {
    private let post = URL(string: "https://x.com/fixture/status/123456789?s=46&tracking=discard")!
    private let mp4 = "https://video.twimg.com/amplify_video/987/vid/avc1/720x1080/original.mp4?sig=fixture%2Bvalue"
    private func payload(_ items: [[String: Any]]) -> [String: Any] {
        ["code": 200, "status": ["id": "123456789", "url": "https://x.com/fixture/status/123456789",
            "provider": "twitter", "author": ["protected": false], "media": ["all": items],
            "quoted_status": ["id": "456", "media": ["all": [["type": "video", "url": "https://video.twimg.com/quoted.mp4"]]]]]]
    }
    private func data(_ payload: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: payload) }

    func testFxEmbedSelectsOwnedHighestQualityAndPreservesSignedSource() throws {
        var input = payload([["type": "video", "url": mp4, "formats": [
            ["container": "mp4", "url": "https://video.twimg.com/vid/320x480/small.mp4", "bitrate": 100],
            ["container": "mp4", "url": mp4, "bitrate": 900]]]])
        var status = try XCTUnwrap(input["status"] as? [String: Any])
        status["author"] = ["protected": false, "screen_name": "fixture", "name": "Fixture Author",
                            "avatar_url": "https://pbs.twimg.com/profile_banners/123/banner.jpg"]
        status["created_timestamp"] = 1_785_000_000
        status["likes"] = 20
        status["replies"] = 0
        status["retweets"] = 42
        status["views"] = 12_000
        status["quote"] = ["type": "status", "provider": "twitter", "id": "456", "url": "https://x.com/quoted/status/456",
            "author": ["protected": false, "screen_name": "quoted", "name": "Quoted Author"], "text": "Quoted video",
            "media": ["videos": [["type": "video", "url": "https://video.twimg.com/quoted.mp4",
                "thumbnail_url": "https://pbs.twimg.com/amplify_video_thumb/456/img/quote.jpg"]]]]
        input["status"] = status
        let found = try XPostDiscovery.fxEmbedCandidates(in: data(input), for: post)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.url.absoluteString, mp4)
        XCTAssertEqual(found.first?.sourcePageURL, post)
        XCTAssertTrue(found.first?.title.contains("FxEmbed") == true)
        let details = try XCTUnwrap(found.first?.xPostDetails)
        XCTAssertEqual(details.postedAt, Date(timeIntervalSince1970: 1_785_000_000))
        XCTAssertEqual(details.reposts, 42.formatted())
        XCTAssertEqual(details.views, 12_000.formatted())
        XCTAssertEqual(details.likes, 20.formatted())
        XCTAssertEqual(details.replies, 0.formatted())
        XCTAssertNil(details.avatarURL)
        XCTAssertFalse(details.canUsePublicLookup)
        XCTAssertEqual(details.quotedPost?.postID, "456")
        XCTAssertEqual(details.quotedPost?.caption, "Quoted video")
        XCTAssertEqual(details.quotedPost?.previewURL?.absoluteString, "https://pbs.twimg.com/amplify_video_thumb/456/img/quote.jpg")
        XCTAssertEqual(try XPostDiscovery.fxEmbedURL(for: post).absoluteString, "https://api.fxtwitter.com/2/status/123456789")
    }

    func testFxEmbedRejectsOtherPostsPrivateDataQuotesAndForeignDownloads() throws {
        let good = payload([["type": "video", "url": mp4]])
        for field in ["id", "url", "provider", "author", "media"] {
            var root = good, status = root["status"] as! [String: Any]
            switch field {
            case "id": status[field] = "999"
            case "url": status[field] = "https://x.com/other/status/999"
            case "provider": status[field] = "other"
            case "author": status[field] = ["protected": true]
            default: status[field] = ["all": []]
            }
            root["status"] = status
            XCTAssertThrowsError(try XPostDiscovery.fxEmbedCandidates(in: data(root), for: post), field)
        }
        for source in ["https://evil.example/movie.mp4", "http://video.twimg.com/movie.mp4", "https://video.twimg.com.evil.example/movie.mp4", "https://user:secret@video.twimg.com/movie.mp4"] {
            XCTAssertThrowsError(try XPostDiscovery.fxEmbedCandidates(in: data(payload([["type": "video", "url": source]])), for: post))
        }
    }

    func testFxEmbedRetainsGIFPhotosAndSupportedHLS() throws {
        let playlist = "https://video.twimg.com/ext_tw_video/fixture/pl/master.m3u8?sig=fixture%2Bvalue"
        let found = try XPostDiscovery.fxEmbedCandidates(in: data(payload([
            ["type": "gif", "url": "https://video.twimg.com/tweet_video/Animation.mp4"],
            ["type": "photo", "url": "https://pbs.twimg.com/media/Original.jpg?name=orig"],
            ["type": "video", "formats": [["container": "m3u8", "url": playlist]]]
        ])), for: post)
        XCTAssertEqual(found.count, 3)
        XCTAssertEqual(found.first?.animated, true)
        XCTAssertTrue(found.contains { $0.kind == .stream && $0.url.absoluteString == playlist })
        XCTAssertTrue(found.contains { $0.kind == .image })
    }

    func testFxEmbedUsesSeparateMediaListsAndReportsProviderErrors() throws {
        let photo = "https://pbs.twimg.com/media/Original.jpg?name=orig"
        let video: [String: Any] = ["type": "video", "formats": [["url": mp4]]]
        var root = payload([])
        var status = try XCTUnwrap(root["status"] as? [String: Any])
        status["media"] = ["photos": [["type": "photo", "url": photo]], "videos": [video]]
        root["status"] = status
        let found = try XPostDiscovery.fxEmbedCandidates(in: data(root), for: post)
        XCTAssertEqual(found.map(\.kind), [.image, .video])
        XCTAssertEqual(found.map { $0.url.absoluteString }, [photo, mp4])
        XCTAssertTrue(found.allSatisfy { $0.sourcePageURL == post })

        var media = try XCTUnwrap(status["media"] as? [String: Any])
        let emptyLists: [Any] = [[] as [[String: Any]], NSNull()]
        for empty in emptyLists {
            media["all"] = empty
            status["media"] = media
            root["status"] = status
            XCTAssertEqual(try XPostDiscovery.fxEmbedCandidates(in: data(root), for: post), found)
        }

        root["code"] = 403
        XCTAssertThrowsError(try XPostDiscovery.fxEmbedCandidates(in: data(root), for: post)) { error in
            let response = error as NSError
            XCTAssertEqual(response.domain, "FxEmbedLookupError")
            XCTAssertEqual(response.code, 403)
            XCTAssertTrue(response.localizedDescription.contains("HTTP 403"))
        }
    }

    func testFallbackRunsOnlyAfterUnavailablePublicLookup() async throws {
        let expected = try XPostDiscovery.fxEmbedCandidates(in: data(payload([["type": "video", "url": mp4]])), for: post)
        var calls = 0
        let skipped: (URL) async throws -> [MediaCandidate] = { _ in XCTFail("Backup should be skipped"); return [] }
        _ = try await XPostDiscovery.resolvePublicPost(post, primary: { _ in expected },
            fallback: { _ in calls += 1; return [] }, backup: skipped)
        XCTAssertEqual(calls, 0)
        for error in [XPostDiscoveryError.unavailable, .noAttachments, .noDirectVideo] {
            let found = try await XPostDiscovery.resolvePublicPost(post, primary: { _ in throw error },
                fallback: { _ in calls += 1; return expected }, backup: skipped)
            XCTAssertEqual(found, expected)
        }
        XCTAssertEqual(calls, 3)
    }

    func testFallbackDoesNotRetryRateLimitsCancellationOrInvalidURLs() async {
        var calls = 0
        let counted: (URL) async throws -> [MediaCandidate] = { _ in calls += 1; return [] }
        let unavailable: (URL) async throws -> [MediaCandidate] = { _ in throw XPostDiscoveryError.unavailable }
        for error in [XPostDiscoveryError.rateLimited, .responseTooLarge, .tokenUnavailable] {
            do {
                _ = try await XPostDiscovery.resolvePublicPost(post, primary: { _ in throw error }, fallback: counted, backup: counted)
                XCTFail("Must retain primary error")
            } catch let actual as XPostDiscoveryError { XCTAssertEqual(actual, error) }
            catch { XCTFail("Unexpected error: \(error)") }
        }
        do {
            _ = try await XPostDiscovery.resolvePublicPost(post, primary: { _ in throw CancellationError() }, fallback: counted, backup: counted)
            XCTFail("Must retain cancellation")
        } catch is CancellationError {} catch { XCTFail("Unexpected cancellation: \(error)") }
        do {
            _ = try await XPostDiscovery.resolvePublicPost(URL(string: "https://example.test/not-x")!,
                primary: counted, fallback: counted, backup: counted)
            XCTFail("Must reject invalid input")
        } catch {}
        for code in [400, 401, 403, 410, 429, 451] {
            do {
                _ = try await XPostDiscovery.resolvePublicPost(post, primary: unavailable,
                    fallback: { _ in throw FxEmbedLookupError.httpStatus(code) }, backup: counted)
                XCTFail("Backup must respect HTTP \(code)")
            } catch { XCTAssertEqual((error as NSError).code, code) }
        }
        do {
            _ = try await XPostDiscovery.resolvePublicPost(post, primary: unavailable,
                fallback: { _ in throw FxEmbedLookupError.unavailable }, backup: counted)
            XCTFail("Backup must respect an invalid or private FxEmbed response")
        } catch { XCTAssertEqual((error as NSError).code, 0) }
        XCTAssertEqual(calls, 0)
    }

    private func vxPayload(_ media: [[String: Any]]) -> [String: Any] {
        ["tweetID": "123456789", "tweetURL": "https://twitter.com/fixture/status/123456789",
         "user_screen_name": "fixture", "user_name": "Fixture Author", "likes": 24,
         "retweet": NSNull(), "retweetURL": NSNull(), "media_extended": media]
    }

    func testVxTwitterSendsOnlyThePostPathIncludingIDOnlyLinks() throws {
        XCTAssertEqual(try XPostDiscovery.vxTwitterURL(for: post).absoluteString,
                       "https://api.vxtwitter.com/fixture/status/123456789")
        let viewer = try XCTUnwrap(URL(string: "https://mobile.twitter.com/fixture/status/123456789/video/1?tracking=private"))
        XCTAssertEqual(try XPostDiscovery.vxTwitterURL(for: viewer).absoluteString,
                       "https://api.vxtwitter.com/fixture/status/123456789")
        let mirror = try XCTUnwrap(URL(string: "https://vxtwitter.com/fixture/status/123456789?a=fixture%2Bvalue&s=19"))
        XCTAssertEqual(try XPostDiscovery.vxTwitterURL(for: mirror).absoluteString,
                       "https://api.vxtwitter.com/fixture/status/123456789")
        XCTAssertEqual(try XPostDiscovery.fxEmbedURL(for: mirror), try XPostDiscovery.fxEmbedURL(for: post))
        for path in ["i/web/status/123456789", "statuses/123456789", "i/status/123456789"] {
            let link = try XCTUnwrap(URL(string: "https://x.com/" + path))
            XCTAssertEqual(try XPostDiscovery.vxTwitterURL(for: link).absoluteString,
                           "https://api.vxtwitter.com/i/status/123456789")
        }
        XCTAssertThrowsError(try XPostDiscovery.vxTwitterURL(for: XCTUnwrap(URL(string: "https://example.test/fixture/status/123456789"))))
    }

    func testVxTwitterRetainsOriginalVideoGIFPhotoAndStreamThroughShareSelection() throws {
        let animation = "https://video.twimg.com/tweet_video/Fixture.mp4"
        let thumbnail = "https://pbs.twimg.com/tweet_video_thumb/Fixture.jpg"
        let photo = "https://pbs.twimg.com/media/Fixture.jpg?name=large"
        let playlist = "https://video.twimg.com/ext_tw_video/987/pu/pl/master.m3u8"
        let found = try XPostDiscovery.vxTwitterCandidates(in: data(vxPayload([
            ["type": "gif", "url": animation, "thumbnail_url": thumbnail],
            ["type": "video", "url": mp4, "size": ["width": 720, "height": 1080]],
            ["type": "image", "url": photo, "thumbnail_url": photo],
            ["type": "video", "url": playlist]
        ])), for: post)
        XCTAssertEqual(found.map(\.kind), [.video, .video, .image, .stream])
        XCTAssertEqual(found.map(\.url.absoluteString), [animation, mp4, photo, playlist])
        XCTAssertEqual(found[0].previewURL?.absoluteString, thumbnail)
        XCTAssertTrue(found[0].savesAsGIFByDefault)
        XCTAssertEqual(found[1].quality?.height, 1080)
        XCTAssertEqual(found[2].xOriginalPhotoURL?.absoluteString, "https://pbs.twimg.com/media/Fixture?format=jpg&name=orig")
        XCTAssertTrue(found.allSatisfy { $0.sourcePageURL == post && $0.xPostDetails?.handle == "fixture" })
        let shared = try SharedLinkDiscovery.result(from: found, requestedURL: post)
        XCTAssertEqual(shared.mode, .xPost)
        XCTAssertEqual(shared.candidates.map(\.url), found.map(\.url))
    }

    func testVxTwitterRejectsMismatchesRetweetsAndUntrustedAttachments() throws {
        let valid = vxPayload([["type": "video", "url": mp4]])
        let replacements: [(String, Any)] = [
            ("tweetID", "456"), ("tweetURL", "https://x.com/other/status/456"),
            ("protected", true), ("user_protected", true), ("retweetURL", "https://x.com/other/status/456"),
            ("retweet", ["tweetID": "456"]), ("media_extended", [])
        ]
        for (key, value) in replacements {
            var bad = valid
            bad[key] = value
            bad["qrt"] = vxPayload([["type": "video", "url": mp4]])
            bad["mediaURLs"] = [mp4]
            XCTAssertThrowsError(try XPostDiscovery.vxTwitterCandidates(in: data(bad), for: post), key)
        }
        for source in ["https://example.test/clip.mp4", "https://video.twimg.com.example.test/clip.mp4",
                       "https://user:pass@video.twimg.com/clip.mp4", "https://video.twimg.com/clip.jpg"] {
            var fixture = valid
            fixture["media_extended"] = [["type": "image", "url": "https://pbs.twimg.com/media/Preview.jpg"],
                                         ["type": "video", "url": source]]
            XCTAssertThrowsError(try XPostDiscovery.vxTwitterCandidates(in: data(fixture), for: post))
        }
    }

    func testVxTwitterRecoversFxEmbedErrorsWithTheSamePost() async throws {
        let payload = try data(vxPayload([["type": "gif", "url": "https://video.twimg.com/tweet_video/Fixture.mp4"]]))
        let mirror = try XCTUnwrap(URL(string: "https://vxtwitter.com/fixture/status/123456789?a=fixture%2Bvalue&s=19"))
        for requested in [post, mirror] {
            for error in [FxEmbedLookupError.httpStatus(404), .httpStatus(503), .noSupportedMedia] {
                var calls: [URL] = []
                let found = try await XPostDiscovery.resolvePublicPost(requested, primary: { _ in throw XPostDiscoveryError.unavailable },
                    fallback: { _ in throw error }, backup: { url in
                        calls.append(url)
                        return try XPostDiscovery.vxTwitterCandidates(in: payload, for: url)
                    })
                XCTAssertEqual(calls, [requested])
                XCTAssertEqual(found.first?.sourcePageURL, requested)
                XCTAssertTrue(found.first?.savesAsGIFByDefault == true)
                let result = try SharedLinkDiscovery.result(from: found, requestedURL: requested)
                XCTAssertEqual(result.candidates.map(\.url.absoluteString), ["https://video.twimg.com/tweet_video/Fixture.mp4"])
                XCTAssertEqual(result.mode, .xPost)
            }
        }
    }

    func testVxTwitterFailureKeepsBothProviderErrorsAndHonorsCancellation() async throws {
        let primary: (URL) async throws -> [MediaCandidate] = { _ in throw XPostDiscoveryError.unavailable }
        let fallback: (URL) async throws -> [MediaCandidate] = { _ in throw FxEmbedLookupError.httpStatus(404) }
        do {
            _ = try await XPostDiscovery.resolvePublicPost(post, primary: primary, fallback: fallback,
                backup: { _ in throw VxTwitterLookupError.httpStatus(404) })
            XCTFail("No attachment should be returned")
        } catch {
            var timeline = DownloadDiagnostics.Timeline()
            timeline.identifyPost(post)
            timeline.recordFailure(error)
            XCTAssertEqual(DownloadDiagnostics.errorCode(error), "FxEmbedLookupError 404 · VxTwitterLookupError 404")
            XCTAssertTrue(SharedLinkDiscovery.message(for: error).contains("vxTwitter returned HTTP 404"))
            XCTAssertTrue(timeline.summary.contains("FxEmbedLookupError 404 · VxTwitterLookupError 404"))
            XCTAssertEqual(timeline.postURL?.absoluteString, "https://x.com/fixture/status/123456789")
        }
        do {
            _ = try await XPostDiscovery.resolvePublicPost(post, primary: primary, fallback: fallback,
                backup: { _ in throw CancellationError() })
            XCTFail("Cancellation should be preserved")
        } catch { XCTAssertTrue(error is CancellationError) }
    }

    func testFacebookVideoRoutesAreStrictAndOrdinaryPhotosRemainPhotos() {
        for value in ["https://www.facebook.com/share/r/1C1aR2pMVp/", "https://facebook.com/reel/123/", "https://m.facebook.com/watch/?v=123", "https://fb.watch/AbCd/", "https://www.facebook.com/user/videos/123/"] {
            XCTAssertTrue(MediaDiscovery.isFacebookVideoURL(URL(string: value)!), value)
        }
        for value in ["https://facebook.com.evil.test/reel/123/", "http://facebook.com/reel/123/", "https://user:secret@facebook.com/reel/123/", "https://facebook.com/photo/?fbid=123", "https://facebook.com/watch/?v=123&v=456"] {
            XCTAssertFalse(MediaDiscovery.isFacebookVideoURL(URL(string: value)!), value)
        }
        let photo = URL(string: "https://facebook.com/photo/?fbid=123")!
        XCTAssertEqual(MediaDiscovery.candidates(in: "<meta property='og:image' content='https://scontent.fixture.fbcdn.net/original.jpg'>", pageURL: photo).first?.kind, .image)
    }

    func testVideoCoverIsOptionalSeparatePhotoAndCannotCreateVideo() {
        let page = URL(string: "https://www.facebook.com/reel/123/")!
        let cover = "https://scontent.fixture.fbcdn.net/cover.jpg?sig=fixture%2Bvalue"
        let html = "<meta property='og:image' content='\(cover)'><video src='https://scontent.fixture.fbcdn.net/movie.mp4'></video>"
        let found = MediaDiscovery.candidates(in: html, pageURL: page)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.kind, .video)
        XCTAssertEqual(found.first?.coverCandidate?.url.absoluteString, cover)
        XCTAssertEqual(found.first?.coverCandidate?.kind, .image)
        let assets = MediaCandidate.selectableAssets(in: found)
        XCTAssertEqual(assets.count, 2)
        XCTAssertEqual(assets.map(\.kind), [.video, .image])
        XCTAssertEqual(assets.last?.isCover, true)
        XCTAssertEqual(MediaCandidate.selectableAssets(in: assets).count, 2)
        XCTAssertEqual(MediaCandidate.selectableAssets(in: Array(repeating: found[0], count: DownloadPolicy.maximumCandidates)).count, DownloadPolicy.maximumCandidates)
        for source in ["http://example.test/cover.jpg", "https://example.test/movie.mp4", "https://user:secret@example.test/cover.jpg"] {
            let candidate = MediaCandidate(url: URL(string: mp4)!, title: "Video", kind: .video, previewURL: URL(string: source))
            XCTAssertNil(candidate.coverCandidate)
        }
        let image = MediaCandidate(url: URL(string: cover)!, title: "Cover", kind: .image, previewURL: URL(string: cover))
        XCTAssertNil(image.coverCandidate)
    }

    func testFacebookReelCoverNeverBecomesSuccessfulVideo() throws {
        let reel = URL(string: "https://www.facebook.com/reel/123/")!
        let cover = URL(string: "https://scontent.fixture.fbcdn.net/cover.jpg")!
        let html = "<meta property='og:image' content='\(cover)'><video poster='\(cover)'></video>"
        XCTAssertTrue(MediaDiscovery.candidates(in: html, pageURL: reel).isEmpty)
        let picture = MediaCandidate(url: cover, title: "Cover", kind: .image, sourcePageURL: reel)
        XCTAssertThrowsError(try SharedLinkDiscovery.result(from: [picture], requestedURL: reel))
        let payload: [String: Any] = ["version": 1, "pageURL": reel.absoluteString, "title": "Fixture", "mode": "generic", "capped": false,
            "items": [["url": cover.absoluteString, "kind": "image", "title": "Cover"]]]
        XCTAssertTrue(try PageMediaDiscovery.parse(payload).candidates.isEmpty)
    }

    func testFacebookExactVideoJSONIgnoresRecommendationsAndKeepsURL() throws {
        let reel = URL(string: "https://www.facebook.com/reel/123/")!
        let direct = "https://scontent.fixture.fbcdn.net/v/720x1280/original.mp4?sig=fixture%2Bvalue"
        let json: [String: Any] = ["data": ["own": ["__typename": "Video", "id": "123", "browser_native_hd_url": direct],
            "recommended": ["__typename": "Video", "id": "456", "browser_native_hd_url": "https://scontent.fixture.fbcdn.net/other.mp4"]]]
        let html = "<script type='application/json'>" + String(decoding: try data(json), as: UTF8.self) + "</script>"
        let found = MediaDiscovery.candidates(in: html, pageURL: reel, requestedURL: URL(string: "https://facebook.com/share/r/Fixture/")!)
        XCTAssertEqual(found.map(\.url.absoluteString), [direct])
        XCTAssertEqual(found.first?.kind, .video)
    }

    func testFacebookRedirectedLoginAndWrongPostCannotSupplyMedia() {
        let requested = URL(string: "https://facebook.com/reel/123/")!
        let markup = "<video src='https://scontent.fixture.fbcdn.net/recommended.mp4'></video>"
        for page in ["https://facebook.com/login/", "https://facebook.com/reel/456/", "https://other.example/video"] {
            XCTAssertTrue(MediaDiscovery.candidates(in: markup, pageURL: URL(string: page)!, requestedURL: requested).isEmpty)
        }
    }
}


final class FacebookPublicEmbedTests: XCTestCase {
    private let page = URL(string: "https://www.facebook.com/reel/123456789/")!
    private let hd = "https://video.fixture.fbcdn.net/original-hd.mp4?sig=fixture%2Bvalue&tag=hd"
    private let sd = "https://video.fixture.fbcdn.net/original-sd.mp4?sig=fixture%2Bvalue"
    private func object(id: String = "123456789") -> [String: Any] {
        ["video_id": id, "video_url": "https://www.facebook.com/reel/" + id + "/",
         "is_hls": false, "is_live_stream": false, "stream_type": "progressive", "hd_src": hd, "sd_src": sd]
    }
    private func literal(_ value: [String: Any]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), as: UTF8.self)
    }
    private func html(_ value: [String: Any]) throws -> String {
        "<script>requireLazy(['VideoConfig'],function(config){config.init({\"videoData\":[" + (try literal(value)) + "]});});</script>"
    }
    func testPublicEmbedExtractsOwnedHDDataWithoutEvaluatingItsWrapper() throws {
        let cover = URL(string: "https://scontent.fixture.fbcdn.net/cover.jpg")!
        let found = MediaDiscovery.facebookEmbedCandidates(in: try html(object()), for: page, previewURL: cover)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.url.absoluteString, hd)
        XCTAssertEqual(found.first?.kind, .video)
        XCTAssertEqual(found.first?.sourcePageURL, page)
        XCTAssertEqual(found.first?.coverCandidate?.url, cover)
        let endpoint = try MediaDiscovery.facebookEmbedURL(for: page)
        let parts = try XCTUnwrap(URLComponents(url: endpoint, resolvingAgainstBaseURL: false))
        XCTAssertEqual(parts.host, "www.facebook.com")
        XCTAssertEqual(parts.path, "/plugins/video.php")
        XCTAssertEqual(parts.queryItems?.first(where: { $0.name == "href" })?.value, page.absoluteString)
        XCTAssertThrowsError(try MediaDiscovery.facebookEmbedURL(for: URL(string: "https://facebook.com/share/r/opaque/")!))
    }
    func testPublicEmbedFallsBackToSDAndRejectsWrongPostAndForeignSources() throws {
        var invalidHD = object(); invalidHD["hd_src"] = "https://foreign.example/wrong.mp4"
        XCTAssertEqual(MediaDiscovery.facebookEmbedCandidates(in: try html(invalidHD), for: page).first?.url.absoluteString, sd)
        let mixed = "<script>const recommendations=" + (try literal(object(id: "987"))) + ";use(" + (try literal(object())) + ");</script>"
        XCTAssertEqual(MediaDiscovery.facebookEmbedCandidates(in: mixed, for: page).map(\.url.absoluteString), [hd])
        for value in ["https://video.fixture.fbcdn.net.evil.example/movie.mp4", "http://video.fixture.fbcdn.net/movie.mp4",
                      "https://user:secret@video.fixture.fbcdn.net/movie.mp4", "https://video.fixture.fbcdn.net/cover.jpg"] {
            var row = object(); row["hd_src"] = value; row["sd_src"] = value
            XCTAssertTrue(MediaDiscovery.facebookEmbedCandidates(in: try html(row), for: page).isEmpty)
        }
        XCTAssertTrue(MediaDiscovery.facebookEmbedCandidates(in: try html(object(id: "987")), for: page).isEmpty)
    }
    func testPublicEmbedRejectsLiveStreamsAndConflictingCanonicalContext() throws {
        for (field, value) in [("is_hls", true as Any), ("is_live_stream", true as Any),
                               ("stream_type", "live" as Any), ("video_url", "https://facebook.com/reel/987/" as Any)] {
            var row = object(); row[field] = value
            XCTAssertTrue(MediaDiscovery.facebookEmbedCandidates(in: try html(row), for: page).isEmpty)
        }
        XCTAssertTrue(MediaDiscovery.facebookEmbedCandidates(in: try html(object()), for: URL(string: "https://facebook.com/login/")!).isEmpty)
    }
    func testPublicEmbedIgnoresQuotedAndCommentedDataAndBoundsInput() throws {
        let row = try literal(object())
        let quoted = String(decoding: try JSONSerialization.data(withJSONObject: [row]), as: UTF8.self)
        for script in ["/* " + row + " */", "// " + row + "\n", "const caption=" + quoted + ";",
                       "const template=`" + row + "`;", "use({video_id:'123456789',hd_src:runCode()});"] {
            XCTAssertTrue(MediaDiscovery.facebookEmbedCandidates(in: "<script>" + script + "</script>", for: page).isEmpty)
        }
        var rowWithBraces = object(); rowWithBraces["caption"] = "quotes \\\" and braces } { are data"
        XCTAssertEqual(MediaDiscovery.facebookEmbedCandidates(in: try html(rowWithBraces), for: page).first?.url.absoluteString, hd)
        XCTAssertTrue(MediaDiscovery.facebookEmbedCandidates(in: String(repeating: " ", count: DownloadPolicy.maximumHTMLBytes + 1), for: page).isEmpty)
    }
}
