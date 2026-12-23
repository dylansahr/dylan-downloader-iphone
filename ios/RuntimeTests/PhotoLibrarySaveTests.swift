import XCTest
import UIKit
import UniformTypeIdentifiers
import Photos
import ImageIO
import CryptoKit
import AVFoundation
@testable import DylanDownloader

/// Only synthetic files are imported. The CI runner owns and discards the
/// fresh simulator; no existing assets are enumerated, modified or deleted.
final class PhotoLibrarySaveTests: XCTestCase {
    @MainActor
    func testLocalVideoGIFBatchPreservesFramesAndSavesSuccessfulMoviesToPhotos() async throws {
        try await requireFixtureLibraryAccess()
        let fixture = try HLSNativeFixture()
        defer { fixture.cleanup() }
        let movie = try await fixture.download()
        let original = try Data(contentsOf: movie)
        let selectedFile = fixture.directory.appendingPathComponent("Local clip.MP4")
        try original.write(to: selectedFile)

        // Photos may supply a temporary movie without a filename extension.
        let photoRepresentation = fixture.directory.appendingPathComponent("Local clip")
        try original.write(to: photoRepresentation)
        let inputs = [
            LocalGIFBatch.Input(title: selectedFile.lastPathComponent) {
                let imported = try await LocalGIFVideo.importFromFiles(selectedFile)
                XCTAssertNotEqual(imported.file, selectedFile)
                XCTAssertEqual(try Data(contentsOf: imported.file), original)
                return imported
            },
            LocalGIFBatch.Input(title: "Unavailable video") {
                throw LocalGIFVideo.ImportError.unreadableVideo
            },
            LocalGIFBatch.Input(title: "Video 3") {
                try LocalGIFVideo(copying: photoRepresentation, fromPhotos: true)
            }
        ]
        var results: [Int: Result<LocalGIFOutput, Error>] = [:]
        await LocalGIFBatch.convert(inputs) { index, result in
            results[index] = result
        }
        XCTAssertEqual(results.count, 3)
        XCTAssertThrowsError(try XCTUnwrap(results[1]).get())
        for index in [0, 2] {
            let output = try XCTUnwrap(results[index]).get()
            let result = output.result
            let filename = "\(index + 1) - Local clip.gif"
            XCTAssertEqual(result.frames, 24)
            XCTAssertEqual(result.width, 160)
            XCTAssertEqual(result.height, 90)
            XCTAssertEqual(result.fileURL.lastPathComponent, filename)

            let id = try await output.saveToPhotos()
            let (asset, resource, bytes) = try await readOriginal(id, type: .photo, directory: fixture.directory)
            XCTAssertEqual(resource.originalFilename, filename)
            XCTAssertEqual(bytes, try Data(contentsOf: result.fileURL))
            XCTAssertEqual(asset.pixelWidth, 160)
            XCTAssertEqual(asset.pixelHeight, 90)
            let image = try XCTUnwrap(CGImageSourceCreateWithData(bytes as CFData, nil))
            XCTAssertEqual(CGImageSourceGetCount(image), 24)
            let properties = try XCTUnwrap(CGImageSourceCopyProperties(image, nil) as? [CFString: Any])
            let gif = try XCTUnwrap(properties[kCGImagePropertyGIFDictionary] as? [CFString: Any])
            XCTAssertEqual((gif[kCGImagePropertyGIFLoopCount] as? NSNumber)?.intValue, 0)
        }
        XCTAssertEqual(try Data(contentsOf: selectedFile), original)
        XCTAssertEqual(try Data(contentsOf: photoRepresentation), original)
        report("app-local-video-gif", ["frames": 24, "infiniteLoop": true, "inputFilesPreserved": true,
            "extensionlessPhotoMovieConverted": true, "photosGIFBytesVerified": true,
            "selectedVideos": 3, "gifFiles": 2, "failedVideos": 1, "duplicateNamesHandled": true])
    }

    @MainActor
    func testSharedPictureFileSavesToPhotosWhenTheShareHasNoPostLink() async throws {
        try await requireFixtureLibraryAccess()
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let bounds = CGRect(x: 0, y: 0, width: 16, height: 24)
        let original = UIGraphicsImageRenderer(bounds: bounds, format: format).pngData { context in
            UIColor.systemBlue.setFill()
            context.fill(bounds)
        }
        let picture = directory.appendingPathComponent("provided-picture")
        try original.write(to: picture)
        let provider = NSItemProvider()
        provider.suggestedName = "Shared fixture picture"
        provider.registerFileRepresentation(forTypeIdentifier: UTType.png.identifier,
            fileOptions: [], visibility: .all) { completion in
            completion(picture, false, nil)
            return nil
        }

        let post = try XCTUnwrap(URL(string: "https://x.com/fixture/status/2132583518840799636/photo/1?s=46"))
        let postShare = NSExtensionItem()
        postShare.attachments = [provider, NSItemProvider(item: post as NSURL, typeIdentifier: UTType.url.identifier)]
        guard case .link(let sharedURL) = try await SharedBrowserInput.load(items: [postShare]) else {
            XCTFail("An explicit post link should take precedence over an attached preview.")
            return
        }
        XCTAssertEqual(sharedURL, post)

        let pictureShare = NSExtensionItem()
        pictureShare.attachments = [
            provider,
            NSItemProvider(item: picture as NSURL, typeIdentifier: UTType.url.identifier)
        ]
        let ending = ShareRequestEndingContext()
        let controller = ActionViewController()
        controller.fixtureSharedItems = [pictureShare]
        controller.fixtureEndingContext = ending
        controller.fixtureSharedLinkLookup = { _ in
            XCTFail("A shared picture should reach Photos without a public lookup.")
            throw SharedBrowserInput.InputError.noLink
        }
        controller.loadViewIfNeeded()
        let save = try shareButton("SafariDownloadPrimary", in: controller.view)
        let deadline = Date().addingTimeInterval(15)
        while (save.isHidden || !save.isEnabled || save.configuration?.title != "Save to Photos"), Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        guard !save.isHidden, save.isEnabled, save.configuration?.title == "Save to Photos" else {
            XCTFail("The shared picture did not reach the ready-to-save state. Button title: \(save.configuration?.title ?? "none").")
            return
        }
        save.sendActions(for: .touchUpInside)
        try await waitForBatchCompletion(ending)
        let identifier = try XCTUnwrap(controller.fixtureSavedPhotoIdentifiers.first)
        let (asset, resource, bytes) = try await readOriginal(identifier, type: .photo, directory: directory)
        XCTAssertEqual(asset.pixelWidth, 16)
        XCTAssertEqual(asset.pixelHeight, 24)
        XCTAssertEqual(resource.originalFilename, "Shared fixture picture.png")
        XCTAssertEqual(bytes, original)
    }

    @MainActor
    func testFxEmbedFallbackShareSavesExactOriginalIntoPhotos() async throws {
        try await verifyPublicXShareSave(reportLabel: "x-fxembed-share-photos") { post, remote in
            let json = try JSONSerialization.data(withJSONObject: ["code": 200, "status": ["id": "123456789",
                "url": "https://x.com/fixture/status/123456789", "provider": "twitter",
                "author": ["protected": false, "name": "Fixture Author", "screen_name": "fixture"],
                "media": ["all": [["type": "video", "url": remote.absoluteString]]]]])
            return try await XPostDiscovery.resolvePublicPost(post,
                primary: { _ in throw XPostDiscoveryError.unavailable }, fallback: { requested in
                    XCTAssertEqual(requested, post)
                    XCTAssertEqual(try XPostDiscovery.fxEmbedURL(for: requested).absoluteString, "https://api.fxtwitter.com/2/status/123456789")
                    return try XPostDiscovery.fxEmbedCandidates(in: json, for: requested)
                }, backup: { _ in
                    XCTFail("The backup should be skipped when FxEmbed succeeds.")
                    throw VxTwitterLookupError.unavailable
                })
        }
    }

    @MainActor
    func testVxTwitterFallbackAfterFxEmbed404SavesAnOriginalFromShare() async throws {
        try await verifyPublicXShareSave(reportLabel: "x-vxtwitter-share-photos") { post, remote in
            let json = try JSONSerialization.data(withJSONObject: ["tweetID": "123456789",
                "tweetURL": "https://twitter.com/fixture/status/123456789",
                "user_screen_name": "fixture", "user_name": "Fixture Author",
                "media_extended": [["type": "video", "url": remote.absoluteString]]])
            return try await XPostDiscovery.resolvePublicPost(post,
                primary: { _ in throw XPostDiscoveryError.unavailable },
                fallback: { _ in throw FxEmbedLookupError.httpStatus(404) },
                backup: { requested in
                    XCTAssertEqual(requested, post)
                    XCTAssertEqual(try XPostDiscovery.vxTwitterURL(for: requested).absoluteString, "https://api.vxtwitter.com/fixture/status/123456789")
                    return try XPostDiscovery.vxTwitterCandidates(in: json, for: requested)
                })
        }
    }

    @MainActor
    private func verifyPublicXShareSave(reportLabel: String,
        lookup: @escaping @MainActor (URL, URL) async throws -> [MediaCandidate]) async throws {
        try await requireFixtureLibraryAccess()
        let fixture = try HLSNativeFixture()
        defer { fixture.cleanup() }
        let movie = try await fixture.download()
        let original = try Data(contentsOf: movie)
        let remote = URL(string: "https://video.twimg.com/amplify_video/987/vid/avc1/160x90/fixture.mp4?sig=fixture%2Bvalue")!
        HLSFixtureURLProtocol.register(.data(original, status: 200, headers: ["Content-Type": "video/mp4"]), for: remote)
        let post = URL(string: "https://x.com/fixture/status/123456789?s=46")!
        let item = NSExtensionItem()
        item.attachments = [NSItemProvider(item: post as NSURL, typeIdentifier: UTType.url.identifier)]
        let controller = ActionViewController()
        let ending = ShareRequestEndingContext()
        controller.fixtureSharedItems = [item]
        controller.fixtureEndingContext = ending
        controller.fixturePreviewLoader = { _ in nil }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HLSFixtureURLProtocol.self]
        controller.fixtureSessionConfiguration = config
        var lookupCompleted = false
        controller.fixtureSharedLinkLookup = { url in
            XCTAssertEqual(url, post)
            let candidates = try await lookup(url, remote)
            lookupCompleted = true
            return try SharedLinkDiscovery.result(from: candidates, requestedURL: url)
        }
        controller.loadViewIfNeeded()
        let primary = try shareButton("SafariDownloadPrimary", in: controller.view)
        let done = try shareButton("SafariDownloadClose", in: controller.view)
        let deadline = Date().addingTimeInterval(30)
        while !primary.isEnabled, Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(primary.isEnabled)
        XCTAssertTrue(primary.menu?.children.contains { $0.title == "Video with Post Details" } == true)
        let started = Date()
        primary.sendActions(for: .touchUpInside)
        while done.configuration?.title != "Done", Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(done.configuration?.title, "Done")
        XCTAssertEqual(ending.completions, 1)
        let id = try XCTUnwrap(controller.fixtureSavedPhotoIdentifiers.first)
        let (asset, _, returned) = try await readOriginal(id, type: .video, directory: fixture.directory)
        let creation = try XCTUnwrap(asset.creationDate)
        XCTAssertGreaterThanOrEqual(creation, started.addingTimeInterval(-1))
        XCTAssertLessThanOrEqual(creation, Date().addingTimeInterval(1))
        XCTAssertEqual(returned, original)
        XCTAssertTrue(lookupCompleted)
        done.sendActions(for: .touchUpInside)
        XCTAssertEqual(ending.completions, 1)
        report(reportLabel, ["fallbackUsed": lookupCompleted, "exactPostPreserved": true,
            "originalBytesPreserved": true, "photosAssetVerified": true, "photosUsesDownloadTime": true,
            "noHostLoginImported": true, "physicalXShareInvocationTested": false])
    }

    @MainActor
    func testSharingXWithPostDetailsSavesAPhotoAndAPlayableVideoWithAudio() async throws {
        try await requireFixtureLibraryAccess()
        let fixture = try HLSNativeFixture()
        defer { fixture.cleanup() }
        let movie = try await fixture.download()
        let sourceFrames = AVAssetImageGenerator(asset: AVURLAsset(url: movie))
        sourceFrames.requestedTimeToleranceBefore = .zero
        sourceFrames.requestedTimeToleranceAfter = .zero
        let size = CGSize(width: 80, height: 60)
        let still = UIGraphicsImageRenderer(size: size).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        let photoBytes = try XCTUnwrap(still.pngData())
        let post = URL(string: "https://x.com/fixture/status/123456789")!
        let details = XPostDetails(postID: "123456789", displayName: "Fixture Author", handle: "fixture",
                                   caption: "A caption with the card", postedAt: Date(timeIntervalSince1970: 1_785_000_000),
                                   replies: "16", reposts: "77", likes: "531", views: "12K")
        let inputs: [(url: URL, kind: MediaKind, mime: String, bytes: Data)] = [
            (URL(string: "https://pbs.twimg.com/media/XPostCardFixture?format=png&name=orig")!, .image, "image/png", photoBytes),
            (URL(string: "https://video.twimg.com/amplify_video/987/vid/avc1/160x90/postcard-fixture.mp4")!,
                .video, "video/mp4", try Data(contentsOf: movie))
        ]
        let saves: [(Int, MediaSaveFormat, String)] = [(0, .postDetails, "Photo with Post Details"),
            (1, .postDetails, "Video with Post Details"), (1, .postDetailsGIF, "GIF with Post Details"),
            (1, .postDetailsVideoAndGIF, "Video + GIF with Post Details")]
        for (index, format, label) in saves {
            let input = inputs[index]
            HLSFixtureURLProtocol.register(.data(input.bytes, status: 200, headers: ["Content-Type": input.mime]), for: input.url)
            let candidate = MediaCandidate(url: input.url, title: "Fixture", kind: input.kind, sourcePageURL: post,
                                           mimeType: input.mime, xPostDetails: details)
            XCTAssertTrue(PhotoLibrarySaver.canSave(input.url))
            XCTAssertTrue(ShareDownloadInbox.supports(candidate))
            let item = NSExtensionItem()
            item.attachments = [NSItemProvider(item: post as NSURL, typeIdentifier: UTType.url.identifier)]
            let controller = ActionViewController()
            controller.fixtureSharedItems = [item]
            controller.fixtureEndingContext = ShareRequestEndingContext()
            controller.fixturePreviewLoader = { _ in nil }
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [HLSFixtureURLProtocol.self]
            controller.fixtureSessionConfiguration = config
            controller.fixtureSharedLinkLookup = { requested in
                try SharedLinkDiscovery.result(from: [candidate], requestedURL: requested)
            }
            controller.loadViewIfNeeded()
            let save = try shareButton("SafariDownloadPrimary", in: controller.view)
            let choiceDeadline = Date().addingTimeInterval(10)
            while (save.isHidden || !save.isEnabled), Date() < choiceDeadline {
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            guard !save.isHidden, save.isEnabled else {
                XCTFail("The post details action did not appear for the selected \(input.kind) attachment.")
                return
            }
            XCTAssertTrue(save.menu?.children.contains { $0.title == label } == true)
            let started = Date()
            controller.fixtureChooseFormat(format)
            let saveDeadline = started.addingTimeInterval(45)
            let expectedTypes: [PHAssetResourceType] = input.kind == .image || format == .postDetailsGIF ? [.photo]
                : format.savesVideoWithGIF ? [.video, .photo] : [.video]
            while controller.fixtureSavedPhotoIdentifiers.count < expectedTypes.count, Date() < saveDeadline {
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            XCTAssertEqual(controller.fixtureSavedPhotoIdentifiers.count, expectedTypes.count)
            for (id, type) in zip(controller.fixtureSavedPhotoIdentifiers, expectedTypes) {
                let (asset, resource, bytes) = try await readOriginal(id, type: type, directory: fixture.directory)
                XCTAssertTrue(resource.originalFilename.hasPrefix("Kimiko-X-123456789"))
                XCTAssertNotEqual(bytes, input.bytes)
                XCTAssertEqual(asset.pixelWidth, input.kind == .image ? 1_080 : 720)
                XCTAssertGreaterThan(asset.pixelHeight, input.kind == .image ? 750 : 540)
                XCTAssertGreaterThanOrEqual(try XCTUnwrap(asset.creationDate), started.addingTimeInterval(-1))
                if input.kind == .image {
                    XCTAssertTrue(bytes.starts(with: [0x89, 0x50, 0x4e, 0x47]))
                } else if type == .photo {
                    let frames = try XCTUnwrap(CGImageSourceCreateWithData(bytes as CFData, nil))
                    XCTAssertTrue(bytes.starts(with: Array("GIF89a".utf8)))
                    XCTAssertEqual(CGImageSourceGetCount(frames), 24)
                    let firstFrame = try XCTUnwrap(CGImageSourceCreateImageAtIndex(frames, 0, nil))
                    XCTAssertEqual(firstFrame.width, 720)
                    XCTAssertEqual(firstFrame.height, asset.pixelHeight)
                } else {
                    let url = fixture.directory.appendingPathComponent("post-card-readback.mp4")
                    try bytes.write(to: url)
                    let exported = AVURLAsset(url: url)
                    let audio = try await exported.loadTracks(withMediaType: .audio)
                    XCTAssertFalse(audio.isEmpty)
                    XCTAssertEqual(asset.duration, 2, accuracy: 0.14)
                    let generator = AVAssetImageGenerator(asset: exported)
                    generator.requestedTimeToleranceBefore = .zero
                    generator.requestedTimeToleranceAfter = .zero
                    for time in [CMTime(value: 1, timescale: 2), CMTime(value: 3, timescale: 2)] {
                        let (frame, actualTime) = try await generator.image(at: time)
                        let original = try await sourceFrames.image(at: actualTime).image
                        XCTAssertEqual(frame.width, 720)
                        XCTAssertEqual(frame.height, asset.pixelHeight)
                        // The 720px card has 28px side insets and a 128px footer below the 16:9 video.
                        let media = CGRect(x: 28, y: CGFloat(frame.height) - 128 - 373.5, width: 664, height: 373.5)
                        let accent = try sampleColor(frame, in: CGRect(x: 43, y: 24, width: 2, height: 1))
                        XCTAssertGreaterThan(accent[1], 180, "The post header should appear throughout playback.")
                        for (x, y) in [(0.25, 0.25), (0.75, 0.25), (0.25, 0.75), (0.75, 0.75)] as [(CGFloat, CGFloat)] {
                            let sourceRect = CGRect(x: CGFloat(original.width) * (x - 0.04), y: CGFloat(original.height) * (y - 0.04),
                                                    width: CGFloat(original.width) * 0.08, height: CGFloat(original.height) * 0.08)
                            let cardRect = CGRect(x: media.minX + media.width * (x - 0.04), y: media.minY + media.height * (y - 0.04),
                                                  width: media.width * 0.08, height: media.height * 0.08)
                            let source = try sampleColor(original, in: sourceRect)
                            let saved = try sampleColor(frame, in: cardRect)
                            for (before, after) in zip(source.prefix(3), saved.prefix(3)) {
                                XCTAssertLessThanOrEqual(abs(Int(before) - Int(after)), 50, "The video should stay upright inside its frame.")
                            }
                        }
                    }
                }
            }
        }
        report("share-post-details-formats", ["postDetailsFormats": 4, "savedPhotosAssets": 5,
            "videosRetainedAudio": true, "GIFsHadAll24Frames": true, "postDetailsCanvasVerified": true,
            "postSnapshotAndVideoPixelsVerified": true])
    }

    @MainActor
    func testXPostExportRendersQuotedPreviewBelowSourcePhoto() async throws {
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let bounds = CGRect(x: 0, y: 0, width: 80, height: 45)
        let renderer = UIGraphicsImageRenderer(bounds: bounds)
        let photo = renderer.pngData { context in
            UIColor.blue.setFill()
            context.fill(bounds)
        }
        let preview = try XCTUnwrap(renderer.image { context in
            UIColor.red.setFill()
            context.fill(bounds)
        }.cgImage)
        let source = directory.appendingPathComponent("selected.png")
        try photo.write(to: source)
        var details = XPostDetails(postID: "123", displayName: "Main Author", handle: "main", caption: "Main caption")
        let plain = try await XPostExport.render(source, asPhoto: true, details: details)
        defer { try? FileManager.default.removeItem(at: plain.deletingLastPathComponent()) }
        details.quotedPost = XQuotedPost(postID: "456", displayName: "Quoted Author", handle: "quoted",
            caption: "Quoted caption", previewURL: nil)
        let quoted = try await XPostExport.render(source, asPhoto: true, details: details, quotedPreview: preview)
        defer { try? FileManager.default.removeItem(at: quoted.deletingLastPathComponent()) }
        let base = try XCTUnwrap(CGImageSourceCreateWithURL(plain as CFURL, nil))
        let baseImage = try XCTUnwrap(CGImageSourceCreateImageAtIndex(base, 0, nil))
        let composite = try XCTUnwrap(CGImageSourceCreateWithURL(quoted as CFURL, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(composite, 0, nil))
        XCTAssertEqual(image.width, baseImage.width)
        XCTAssertGreaterThan(image.height, baseImage.height + 400)
        let point = CGRect(x: image.width / 2, y: image.height - 256, width: 1, height: 1)
        let pixel = try sampleColor(image, in: point)
        XCTAssertGreaterThan(pixel[0], 200)
        XCTAssertLessThan(pixel[1], 40)
        XCTAssertLessThan(pixel[2], 40)
    }

    private func sampleColor(_ image: CGImage, in rect: CGRect) throws -> [UInt8] {
        let sample = try XCTUnwrap(image.cropping(to: rect.integral))
        var pixel = [UInt8](repeating: 0, count: 4)
        try pixel.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: 1, height: 1,
                bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return pixel
    }

    @MainActor
    func testYouTubeAppShareSavesTheCheckedMobileMP4WithAudioAfterAnEmptyWatchPage() async throws {
        try await requireFixtureLibraryAccess()
        let fixture = try HLSNativeFixture()
        defer { fixture.cleanup() }
        let movie = try await fixture.download()
        let original = try Data(contentsOf: movie)
        let id = String(fixture.identifier.prefix(11))
        defer { HLSFixtureURLProtocol.remove(identifier: id) }
        let shared = try XCTUnwrap(URL(string: "https://youtu.be/\(id)?si=fixture"))
        let watch = try XCTUnwrap(URL(string: "https://www.youtube.com/watch?v=\(id)"))
        let mobile = try XCTUnwrap(URL(string: "https://m.youtube.com/watch?v=\(id)&app=m"))
        let address = "https://rr1---sn-fixture.googlevideo.com/videoplayback?id=\(id)"
        let remote = try XCTUnwrap(URL(string: address + "&c=MWEB&mime=video%2Fmp4&clen=\(original.count)&sig=a%2Bb&n=fixture"))
        let refused = try XCTUnwrap(URL(string: remote.absoluteString + "&format=refused"))
        func player(_ streamingData: [String: Any]) throws -> Data {
            let json = try JSONSerialization.data(withJSONObject: [
                "videoDetails": ["videoId": id, "title": "YouTube share fixture"],
                "playabilityStatus": ["status": "OK"],
                "streamingData": streamingData,
            ])
            return Data("<script>var ytInitialPlayerResponse = \(String(decoding: json, as: UTF8.self));</script>".utf8)
        }
        let desktopPage = Data("<html><body>Watch page without a player response</body></html>".utf8)
        let availableFormat: [String: Any] = [
            "url": remote.absoluteString, "contentLength": String(original.count), "width": 160, "height": 90,
            "mimeType": "video/mp4; codecs=\"avc1.42001e, mp4a.40.2\"",
        ]
        var refusedFormat = availableFormat
        refusedFormat["url"] = refused.absoluteString
        refusedFormat["width"] = 320
        refusedFormat["height"] = 180
        let mobilePage = try player(["formats": [refusedFormat, availableFormat]])
        HLSFixtureURLProtocol.register(.data(desktopPage, status: 200, headers: ["Content-Type": "text/html"]), for: watch)
        HLSFixtureURLProtocol.register(.data(mobilePage, status: 200, headers: ["Content-Type": "text/html"]), for: mobile)
        HLSFixtureURLProtocol.register(.data(Data(), status: 403, headers: ["Content-Type": "text/html"]), for: refused)
        HLSFixtureURLProtocol.register(.data(original, status: 200, headers: ["Content-Type": "video/mp4"]), for: remote)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HLSFixtureURLProtocol.self]
        let item = NSExtensionItem()
        item.attachments = [NSItemProvider(item: ("Watch this video: " + shared.absoluteString) as NSString,
                                            typeIdentifier: UTType.plainText.identifier)]
        let controller = ActionViewController()
        let ending = ShareRequestEndingContext()
        controller.fixtureSharedItems = [item]
        controller.fixtureEndingContext = ending
        controller.fixtureSessionConfiguration = config
        controller.fixtureSharedLinkLookup = { url in
            XCTAssertEqual(url, shared)
            return try await YouTubeDiscovery.inspect(url, configuration: config)
        }
        controller.loadViewIfNeeded()
        let primary = try shareButton("SafariDownloadPrimary", in: controller.view)
        let done = try shareButton("SafariDownloadClose", in: controller.view)
        let deadline = Date().addingTimeInterval(30)
        while !primary.isEnabled, Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(primary.isEnabled)
        XCTAssertEqual(primary.configuration?.title, "Download")
        primary.sendActions(for: .touchUpInside)
        while done.configuration?.title != "Done", Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(done.configuration?.title, "Done")
        XCTAssertEqual(ending.completions, 1)
        XCTAssertTrue(ending.returnedItems.isEmpty, "The native share invocation should not receive Safari finalization output.")
        let saved = try XCTUnwrap(controller.fixtureSavedPhotoIdentifiers.first)
        let (asset, _, returned) = try await readOriginal(saved, type: .video, directory: fixture.directory)
        XCTAssertEqual(asset.mediaType, .video)
        XCTAssertEqual(returned, original)
        let audio = try await AVURLAsset(url: movie).loadTracks(withMediaType: .audio)
        XCTAssertFalse(audio.isEmpty)
        let mediaRequests = HLSFixtureURLProtocol.requests(for: id)
        XCTAssertEqual(mediaRequests.filter { $0.url == refused }.count, 1)
        let requests = mediaRequests.filter { $0.url == remote }
        XCTAssertEqual(requests.map(\.httpMethod), ["GET", "GET"])
        for request in requests {
            XCTAssertEqual(request.value(forHTTPHeaderField: "Referer"), "https://m.youtube.com/")
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        }
        report("youtube-app-share-photos", ["shareTextAccepted": true, "signedGETUsedForCheckAndDownload": true,
            "originalBytesPreserved": true, "audioTrackPreserved": true, "shareClosedAfterSave": true,
            "refusedFormatRecovered": true, "physicalYouTubeAppShareTested": false])
    }

    @MainActor
    func testIndependentVideoCoverAndCombinedSelectionsSaveOnlyChosenOriginals() async throws {
        try await requireFixtureLibraryAccess()
        let fixture = try HLSNativeFixture()
        defer { fixture.cleanup() }
        let movie = try await fixture.download()
        let original = try Data(contentsOf: movie)
        let picture = try XCTUnwrap(Data(base64Encoded: Self.gif))
        for mode in ["video", "cover", "both", "retry-cover"] {
            let remote = URL(string: "https://media.example.test/cover-\(UUID().uuidString).mp4")!
            let cover = URL(string: "https://media.example.test/cover-\(UUID().uuidString).gif?sig=fixture%2Bvalue")!
            HLSFixtureURLProtocol.register(.data(original, status: 200, headers: ["Content-Type": "video/mp4"]), for: remote)
            HLSFixtureURLProtocol.register(.data(picture, status: mode == "retry-cover" ? 500 : 200, headers: ["Content-Type": "image/gif"]), for: cover)
            let page = URL(string: "https://www.facebook.com/reel/123/")!
            let item = NSExtensionItem()
            item.attachments = [NSItemProvider(item: page as NSURL, typeIdentifier: UTType.url.identifier)]
            let controller = ActionViewController()
            let ending = ShareRequestEndingContext()
            controller.fixtureSharedItems = [item]
            controller.fixtureEndingContext = ending
            controller.fixturePreviewLoader = { _ in nil }
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [HLSFixtureURLProtocol.self]
            controller.fixtureSessionConfiguration = config
            controller.fixtureSharedLinkLookup = { url in
                PageMediaResult(pageURL: url, candidates: [MediaCandidate(url: remote, title: "Video", kind: .video,
                    sourcePageURL: url, previewURL: cover)], mode: .generic, explanation: "Fixture", capped: false)
            }
            controller.loadViewIfNeeded()
            let primary = try shareButton("SafariDownloadPrimary", in: controller.view)
            let done = try shareButton("SafariDownloadClose", in: controller.view)
            let deadline = Date().addingTimeInterval(30)
            while !primary.isEnabled, Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
            XCTAssertTrue(primary.isEnabled)
            let videoChoice = try shareButton("SafariMediaChoice0", in: controller.view)
            let coverChoice = try shareButton("SafariMediaChoice1", in: controller.view)
            XCTAssertTrue(videoChoice.accessibilityTraits.contains(.selected))
            XCTAssertFalse(coverChoice.accessibilityTraits.contains(.selected))
            if mode == "cover" {
                videoChoice.sendActions(for: .touchUpInside)
                XCTAssertFalse(primary.isEnabled)
            }
            if mode != "video" { coverChoice.sendActions(for: .touchUpInside) }
            XCTAssertEqual(videoChoice.accessibilityTraits.contains(.selected), mode != "cover")
            XCTAssertEqual(coverChoice.accessibilityTraits.contains(.selected), mode != "video")
            primary.sendActions(for: .touchUpInside)
            if mode == "retry-cover" {
                while controller.fixtureSavedPhotoIdentifiers.count != 1 || !primary.isEnabled || coverChoice.isHidden, Date() < deadline {
                    try await Task.sleep(nanoseconds: 20_000_000)
                }
                XCTAssertEqual(controller.fixtureSavedPhotoIdentifiers.count, 1)
                XCTAssertFalse(videoChoice.isEnabled)
                HLSFixtureURLProtocol.register(.data(picture, status: 200, headers: ["Content-Type": "image/gif"]), for: cover)
                primary.sendActions(for: .touchUpInside)
            }
            while done.configuration?.title != "Done", Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
            XCTAssertEqual(done.configuration?.title, "Done")
            let ids = controller.fixtureSavedPhotoIdentifiers
            XCTAssertEqual(ids.count, mode == "video" || mode == "cover" ? 1 : 2)
            if mode != "cover" {
                let (_, _, video) = try await readOriginal(XCTUnwrap(ids.first), type: .video, directory: fixture.directory)
                XCTAssertEqual(video, original)
            }
            if mode != "video" {
                let (_, _, image) = try await readOriginal(XCTUnwrap(ids.last), type: .photo, directory: fixture.directory)
                XCTAssertEqual(image, picture)
            }
            XCTAssertEqual(ending.completions, 1)
            done.sendActions(for: .touchUpInside)
            XCTAssertEqual(ending.completions, 1)
        }
        report("share-video-and-cover", ["bothAssetsVerified": true, "originalBytesPreserved": true,
            "coverBytesPreserved": true, "coverRetryDoesNotDuplicateVideo": true, "singleInvocation": true,
            "videoOnlyVerified": true, "coverOnlyVerified": true, "independentSelections": true])
    }

    @MainActor
    func testFacebookPublicEmbedSourceSavesOriginalVideoAndAudioIntoPhotos() async throws {
        try await requireFixtureLibraryAccess()
        let fixture = try HLSNativeFixture()
        defer { fixture.cleanup() }
        let movie = try await fixture.download()
        let original = try Data(contentsOf: movie)
        let audio = try await AVURLAsset(url: movie).loadTracks(withMediaType: .audio)
        XCTAssertEqual(audio.count, 1)
        let remote = URL(string: "https://video.fixture.fbcdn.net/hd.mp4?sig=fixture%2Bvalue")!
        HLSFixtureURLProtocol.register(.data(original, status: 200, headers: ["Content-Type": "video/mp4"]), for: remote)
        let page = URL(string: "https://www.facebook.com/reel/123456789/")!
        let shared = URL(string: "https://www.facebook.com/share/r/Fixture/")!
        let json = try JSONSerialization.data(withJSONObject: ["video_id": "123456789", "video_url": page.absoluteString,
            "is_hls": false, "is_live_stream": false, "stream_type": "progressive", "hd_src": remote.absoluteString,
            "sd_src": "https://video.fixture.fbcdn.net/other-sd.mp4"])
        let markup = "<script>requireLazy(['VideoConfig'],function(v){v.init({\"videoData\":[" + String(decoding: json, as: UTF8.self) + "]});});</script>"
        let item = NSExtensionItem()
        item.attachments = [NSItemProvider(item: shared as NSURL, typeIdentifier: UTType.url.identifier)]
        let controller = ActionViewController()
        let ending = ShareRequestEndingContext()
        controller.fixtureSharedItems = [item]
        controller.fixtureEndingContext = ending
        controller.fixturePreviewLoader = { _ in nil }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HLSFixtureURLProtocol.self]
        controller.fixtureSessionConfiguration = config
        controller.fixtureSharedLinkLookup = { requested in
            let candidates = MediaDiscovery.facebookEmbedCandidates(in: markup, for: page)
            XCTAssertEqual(candidates.first?.url, remote)
            return try SharedLinkDiscovery.result(from: candidates, requestedURL: requested)
        }
        controller.loadViewIfNeeded()
        let primary = try shareButton("SafariDownloadPrimary", in: controller.view)
        let done = try shareButton("SafariDownloadClose", in: controller.view)
        let deadline = Date().addingTimeInterval(30)
        while !primary.isEnabled, Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(primary.isEnabled)
        primary.sendActions(for: .touchUpInside)
        while done.configuration?.title != "Done", Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(done.configuration?.title, "Done")
        let id = try XCTUnwrap(controller.fixtureSavedPhotoIdentifiers.first)
        let (_, _, returned) = try await readOriginal(id, type: .video, directory: fixture.directory)
        XCTAssertEqual(returned, original)
        XCTAssertEqual(ending.completions, 1)
        done.sendActions(for: .touchUpInside)
        XCTAssertEqual(ending.completions, 1)
        report("facebook-public-embed-photos", ["exactPostOnly": true, "HDSelected": true,
            "originalBytesPreserved": true, "audioTrackPreserved": true, "photosAssetVerified": true,
            "hostLoginImported": false, "physicalFacebookAppShareTested": false])
    }

    func testAnimatedGIFOriginalBytesFilenameAndFramesSurvivePhotosImport() async throws {
        try await requireFixtureLibraryAccess()
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("Fixture Animation 2026-10-30.gif")
        let original = try XCTUnwrap(Data(base64Encoded: Self.gif))
        try original.write(to: source)
        XCTAssertTrue(PhotoLibrarySaver.canSave(source))
        let identifier = try await PhotoLibrarySaver.save(source)
        let (asset, resource, returned) = try await readOriginal(identifier, type: .photo, directory: directory)
        XCTAssertEqual(resource.originalFilename, source.lastPathComponent)
        XCTAssertEqual(returned, original, "The original GIF resource, including every frame and delay, must be unchanged.")
        XCTAssertEqual(try Data(contentsOf: source), original, "Saving to Photos must not move or replace the downloaded file.")
        XCTAssertEqual(asset.pixelWidth, 16)
        XCTAssertEqual(asset.pixelHeight, 16)
        let image = try XCTUnwrap(CGImageSourceCreateWithData(returned as CFData, nil))
        XCTAssertEqual(CGImageSourceGetCount(image), 3)
        let durations = try (0..<3).map { index -> Double in
            let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(image, index, nil) as? [CFString: Any])
            let gif = try XCTUnwrap(properties[kCGImagePropertyGIFDictionary] as? [CFString: Any])
            return try XCTUnwrap(gif[kCGImagePropertyGIFDelayTime] as? NSNumber).doubleValue
        }
        XCTAssertEqual(durations[0], 0.1, accuracy: 0.001)
        XCTAssertEqual(durations[1], 0.2, accuracy: 0.001)
        XCTAssertEqual(durations[2], 0.3, accuracy: 0.001)
        report("photos-gif-original", [
            "bytes": original.count, "sha256": hash(original), "originalBytesPreserved": returned == original,
            "originalFilenamePreserved": resource.originalFilename == source.lastPathComponent,
            "frames": CGImageSourceGetCount(image), "frameDelays": durations, "sourceStillExists": true
        ])
    }

    func testMP4OriginalBytesFilenameDimensionsAndDurationSurvivePhotosImport() async throws {
        try await requireFixtureLibraryAccess()
        let fixture = try HLSNativeFixture()
        defer { fixture.cleanup() }
        let assembled = try await fixture.download()
        let source = fixture.directory.appendingPathComponent("Fixture Video 2026-10-30.mp4")
        try FileManager.default.copyItem(at: assembled, to: source)
        let original = try Data(contentsOf: source)
        let identifier = try await PhotoLibrarySaver.save(source)
        let (asset, resource, returned) = try await readOriginal(identifier, type: .video, directory: fixture.directory)
        XCTAssertEqual(resource.originalFilename, source.lastPathComponent)
        XCTAssertEqual(returned, original, "Photos must retain the entire original MP4 resource without transcoding.")
        XCTAssertEqual(try Data(contentsOf: source), original)
        XCTAssertEqual(asset.pixelWidth, 160)
        XCTAssertEqual(asset.pixelHeight, 90)
        XCTAssertEqual(asset.duration, 2, accuracy: 0.12)
        report("photos-video-original", [
            "bytes": original.count, "sha256": hash(original), "originalBytesPreserved": returned == original,
            "originalFilenamePreserved": resource.originalFilename == source.lastPathComponent,
            "width": asset.pixelWidth, "height": asset.pixelHeight, "duration": asset.duration,
            "sourceStillExists": true
        ])
    }

    func testPhotosUsesSaveTimeForDatedPicturesVideosAndGIFs() async throws {
        try await requireFixtureLibraryAccess()
        let fixture = try HLSNativeFixture()
        defer { fixture.cleanup() }
        let directory = fixture.directory
        let video = try await fixture.download()
        let gif = directory.appendingPathComponent("Dated animation.gif")
        let gifBytes = try XCTUnwrap(Data(base64Encoded: Self.gif))
        try gifBytes.write(to: gif)

        let jpeg = directory.appendingPathComponent("Dated photo.jpg")
        let imageSource = try XCTUnwrap(CGImageSourceCreateWithData(gifBytes as CFData, nil))
        let frame = try XCTUnwrap(CGImageSourceCreateImageAtIndex(imageSource, 0, nil))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(jpeg as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let sourceDate = "2001:02:03 04:05:06"
        let metadata: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: sourceDate],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFDateTime: sourceDate]
        ]
        CGImageDestinationAddImage(destination, frame, metadata as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let datedPhoto = try XCTUnwrap(CGImageSourceCreateWithURL(jpeg as CFURL, nil))
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(datedPhoto, 0, nil) as? [CFString: Any])
        let exif = try XCTUnwrap(properties[kCGImagePropertyExifDictionary] as? [CFString: Any])
        XCTAssertEqual(exif[kCGImagePropertyExifDateTimeOriginal] as? String, sourceDate)

        let oldFileDate = Date(timeIntervalSince1970: 981_173_106)
        // MP4 stores movie creation time in seconds since 1904. Put an old
        // upload date inside the synthetic video as well as on its file.
        var movie = try Data(contentsOf: video)
        let movieHeader = try XCTUnwrap(movie.range(of: Data("mvhd".utf8)))
        let timeOffset = movieHeader.upperBound + 4
        let movieDate = UInt64(oldFileDate.timeIntervalSince1970 + 2_082_844_800)
        let version = movie[movieHeader.upperBound]
        XCTAssertTrue(version == 0 || version == 1)
        let timeWidth = version == 1 ? 8 : 4
        let oldMP4Time = (0..<timeWidth).reversed().map { UInt8(truncatingIfNeeded: movieDate >> ($0 * 8)) }
        movie.replaceSubrange(timeOffset..<(timeOffset + timeWidth), with: oldMP4Time)
        try movie.write(to: video)

        let earlierDownload = Date().addingTimeInterval(-120)
        let files: [(URL, PHAssetResourceType)] = [(jpeg, .photo), (video, .video), (gif, .photo)]
        for (file, resourceType) in files {
            try FileManager.default.setAttributes([.creationDate: oldFileDate, .modificationDate: oldFileDate],
                                                  ofItemAtPath: file.path)
            let original = try Data(contentsOf: file)
            let started = Date()
            let downloadedAt = resourceType == .video ? earlierDownload : nil
            let identifier = try await PhotoLibrarySaver.save(file, downloadedAt: downloadedAt)
            let finished = Date()
            let (asset, _, savedBytes) = try await readOriginal(identifier, type: resourceType, directory: directory)
            let creation = try XCTUnwrap(asset.creationDate)
            XCTAssertGreaterThanOrEqual(creation, (downloadedAt ?? started).addingTimeInterval(-1), file.lastPathComponent)
            XCTAssertLessThanOrEqual(creation, (downloadedAt ?? finished).addingTimeInterval(1), file.lastPathComponent)
            XCTAssertEqual(savedBytes, original, file.lastPathComponent)
        }
    }

    func testUnsupportedRemoteAndCancelledSavesDoNotCommit() async throws {
        XCTAssertTrue(PhotoLibrarySaver.canSave(URL(string: "https://example.test/movie.mp4?signature=fixture")!))
        XCTAssertTrue(PhotoLibrarySaver.canSave(URL(string: "https://example.test/animation.GIF")!))
        XCTAssertFalse(PhotoLibrarySaver.canSave(URL(string: "https://example.test/movie.webm")!))
        XCTAssertFalse(PhotoLibrarySaver.canSave(URL(string: "https://example.test/master.m3u8")!))
        do {
            _ = try await PhotoLibrarySaver.save(URL(string: "https://example.test/movie.mp4")!)
            XCTFail("A remote address must not reach Photos.")
        } catch let error as PhotoLibrarySaveError {
            guard case .missingFile = error else { XCTFail("Expected missing local file error."); return }
        }

        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("Cancelled Fixture.gif")
        let bytes = try XCTUnwrap(Data(base64Encoded: Self.gif))
        try bytes.write(to: source)
        let operation = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await PhotoLibrarySaver.save(source)
        }
        do {
            _ = try await operation.value
            XCTFail("Cancellation before the save must be honored.")
        } catch is CancellationError {
            XCTAssertEqual(try Data(contentsOf: source), bytes)
        }
        report("photos-save-policy", ["remoteImportRejected": true, "cancelledBeforeCommit": true])
    }

    @MainActor
    func testCombinedVideoAndGIFSaveAndGIFRetryKeepOriginalWithoutDuplicates() async throws {
        try await requireFixtureLibraryAccess()
        let fixture = try HLSNativeFixture()
        defer { fixture.cleanup() }
        let movie = try await fixture.download()
        let original = try Data(contentsOf: movie)
        for failFirstGIF in [false, true] {
            let remote = URL(string: "https://media.example.test/both-\(UUID().uuidString).mp4")!
            HLSFixtureURLProtocol.register(.data(original, status: 200, headers: ["Content-Type": "video/mp4"]), for: remote)
            let page = URL(string: "https://example.test/both")!
            let item = NSExtensionItem()
            item.attachments = [NSItemProvider(item: page as NSURL, typeIdentifier: UTType.url.identifier)]
            let controller = ActionViewController()
            let ending = ShareRequestEndingContext()
            controller.fixtureEndingContext = ending
            controller.fixtureSharedItems = [item]
            controller.fixturePreviewLoader = { _ in nil }
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [HLSFixtureURLProtocol.self]
            controller.fixtureSessionConfiguration = config
            controller.fixtureSharedLinkLookup = { url in
                PageMediaResult(pageURL: url, candidates: [MediaCandidate(url: remote, title: "Controlled movie", kind: .video,
                    sourcePageURL: url)], mode: .generic, explanation: "Controlled movie", capped: false)
            }
            var blockedOutput: URL?
            if failFirstGIF {
                controller.fixtureSaveOriginal = { url in
                    XCTAssertEqual(try Data(contentsOf: url), original)
                    let identifier = try await PhotoLibrarySaver.save(url)
                    let blocker = url.deletingPathExtension().appendingPathExtension("gif")
                    try Data("fixture collision".utf8).write(to: blocker)
                    blockedOutput = blocker
                    return identifier
                }
            }
            controller.loadViewIfNeeded()
            let download = try shareButton("SafariDownloadPrimary", in: controller.view)
            let deadline = Date().addingTimeInterval(30)
            while !download.isEnabled, Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
            XCTAssertTrue(download.menu?.children.contains { $0.title == "Video + GIF" } == true)
            controller.fixtureChooseFormat(.videoAndGIF)
            let done = try shareButton("SafariDownloadClose", in: controller.view)
            if failFirstGIF {
                let retry = try shareButton("SafariDownloadPrimary", in: controller.view)
                while (controller.fixtureSavedPhotoIdentifiers.count < 1 || retry.isHidden || !retry.isEnabled), Date() < deadline {
                    try await Task.sleep(nanoseconds: 20_000_000)
                }
                XCTAssertEqual(controller.fixtureSavedPhotoIdentifiers.count, 1)
                XCTAssertFalse(retry.isHidden); XCTAssertTrue(retry.isEnabled)
                XCTAssertEqual(retry.configuration?.title, "Retry GIF")
                XCTAssertEqual(ending.completions, 0)
                try FileManager.default.removeItem(at: XCTUnwrap(blockedOutput))
                retry.sendActions(for: .touchUpInside)
            }
            while done.configuration?.title != "Done", Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
            XCTAssertEqual(done.configuration?.title, "Done")
            XCTAssertEqual(ending.completions, 1)
            let identifiers = controller.fixtureSavedPhotoIdentifiers
            XCTAssertEqual(identifiers.count, 2)
            XCTAssertNotEqual(identifiers.first, identifiers.last, "Video and GIF must be distinct Photos assets.")
            let (_, _, video) = try await readOriginal(XCTUnwrap(identifiers.first), type: .video, directory: fixture.directory)
            XCTAssertEqual(video, original)
            let (_, _, gif) = try await readOriginal(XCTUnwrap(identifiers.last), type: .photo, directory: fixture.directory)
            let source = try XCTUnwrap(CGImageSourceCreateWithData(gif as CFData, nil))
            XCTAssertEqual(CGImageSourceGetCount(source), 24)
            done.sendActions(for: .touchUpInside)
            XCTAssertEqual(ending.completions, 1)
        }
        report("share-video-and-gif", ["invocations": 2, "photoAssetsPerInvocation": 2,
            "originalVideoBytesPreserved": true, "gifFrames": 24,
            "partialFailureKeepsSavedVideo": true, "retryDoesNotDuplicateVideo": true,
            "staysOpenUntilBothPhotosSaves": true, "autoClosesAfterBothSaved": true])
    }

    @MainActor
    func testDownloadsCombinedSaveRetriesOnlyGIFAfterOriginalSuccess() async throws {
        let fixture = try HLSNativeFixture()
        defer { fixture.cleanup() }
        let movie = try await fixture.download()
        let original = try Data(contentsOf: movie)
        let probe = CombinedSaveProbe()
        let state = DownloadPhotoSaveState(saveOperation: { url in try await probe.save(url) })
        let id = UUID()
        var originals = 0, completed = false
        state.save(id: id, url: movie, asGIF: true, withOriginalVideo: true,
            onOriginalSaved: { originals += 1 }, onSaved: { completed = true })
        let deadline = Date().addingTimeInterval(20)
        while state.savingID != nil, Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertFalse(completed)
        XCTAssertEqual(originals, 1)
        XCTAssertTrue(state.errorMessage?.contains("Original file saved to Photos. GIF not saved.") == true)
        state.save(id: id, url: movie, asGIF: true, withOriginalVideo: true,
            onOriginalSaved: { originals += 1 }, onSaved: { completed = true })
        while state.savingID != nil, Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        let calls = await probe.extensions
        XCTAssertEqual(calls, ["mp4", "gif", "gif"])
        XCTAssertTrue(completed)
        XCTAssertEqual(originals, 1)
        XCTAssertEqual(try Data(contentsOf: movie), original)
        report("app-video-and-gif-retry", ["saveCalls": ["mp4", "gif", "gif"],
            "originalSavedOnce": true, "GIFRetriedInSameSession": true, "sourceBytesPreserved": true])
    }

    @MainActor
    func testShareGIFButtonConvertsAnimationsOrdinaryVideosAndSharedMoviesIntoPhotos() async throws {
        try await requireFixtureLibraryAccess()
        let fixture = try HLSNativeFixture()
        defer { fixture.cleanup() }
        let movie = try await fixture.download()
        let original = try Data(contentsOf: movie)
        let remote = URL(string: "https://video.twimg.com/ext_tw_video/fixture/pu/vid/controlled-photos.mp4")!
        HLSFixtureURLProtocol.register(.data(original, status: 200, headers: ["Content-Type": "video/mp4"]), for: remote)
        let pageURL = URL(string: "https://x.com/fixture/status/123456789")!
        for inputKind in 0..<3 {
            let animation = inputKind == 0
            let item = NSExtensionItem()
            if inputKind == 2 {
                let provider = NSItemProvider()
                provider.registerFileRepresentation(forTypeIdentifier: UTType.mpeg4Movie.identifier,
                    fileOptions: [], visibility: .all) { completion in
                    completion(movie, false, nil)
                    return nil
                }
                item.attachments = [provider]
            } else {
                item.attachments = [NSItemProvider(item: pageURL as NSURL, typeIdentifier: UTType.url.identifier)]
            }
            let controller = ActionViewController()
            let ending = ShareRequestEndingContext()
            controller.fixtureEndingContext = ending
            controller.fixtureSharedItems = [item]
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [HLSFixtureURLProtocol.self]
            controller.fixtureSessionConfiguration = config
            controller.fixtureSharedLinkLookup = { url in
                PageMediaResult(pageURL: url, candidates: [MediaCandidate(url: remote, title: "Controlled animation", kind: .video,
                    sourcePageURL: url, animated: animation)], mode: .xPost, explanation: "Controlled video", capped: false)
            }
            controller.loadViewIfNeeded()
            let download = try shareButton("SafariDownloadPrimary", in: controller.view)
            let deadline = Date().addingTimeInterval(20)
            while (download.isHidden || !download.isEnabled), Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
            XCTAssertEqual(download.menu?.children.map(\.title), ["Video", "GIF", "Video + GIF"])
            controller.fixtureChooseFormat(animation ? .automatic : .gif)
            let done = try shareButton("SafariDownloadClose", in: controller.view)
            while done.configuration?.title != "Done", Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
            XCTAssertEqual(done.configuration?.title, "Done", "The GIF save must finish successfully before automatic dismissal.")
            let identifier = try XCTUnwrap(controller.fixtureSavedPhotoIdentifier)
            let (asset, resource, bytes) = try await readOriginal(identifier, type: .photo, directory: fixture.directory)
            XCTAssertEqual(asset.mediaType, .image)
            XCTAssertTrue(resource.originalFilename.hasSuffix(".gif"))
            let image = try XCTUnwrap(CGImageSourceCreateWithData(bytes as CFData, nil))
            XCTAssertEqual(CGImageSourceGetCount(image), 24)
            XCTAssertEqual(try Data(contentsOf: movie), original)
            done.sendActions(for: .touchUpInside)
            XCTAssertEqual(ending.completions, 1)
            XCTAssertTrue(ending.cancellationErrors.isEmpty)
        }
        report("share-gif-photos-roundtrip", ["freshInvocations": 3, "framesPerGIF": 24,
            "photoAssetCreated": true, "gifResourceVerified": true, "originalMP4Preserved": true,
            "staysOpenUntilPhotosSuccess": true, "autoClosesAfterSuccess": true, "ordinaryVideoConversionVerified": true, "sharedLocalVideoConverted": true, "animationFormatChoicesClear": true])
    }

    @MainActor
    func testShareBatchSavesVideoAndGIFOriginalBytesInOneInvocation() async throws {
        try await requireFixtureLibraryAccess()
        let fixture = try HLSNativeFixture()
        defer { fixture.cleanup() }
        let movie = try await fixture.download()
        let videoBytes = try Data(contentsOf: movie)
        let gifBytes = try XCTUnwrap(Data(base64Encoded: Self.gif))
        let urls = [URL(string: "https://media.example.test/batch-\(UUID().uuidString).mp4")!,
                    URL(string: "https://media.example.test/batch-\(UUID().uuidString).gif")!]
        HLSFixtureURLProtocol.register(.data(videoBytes, status: 200, headers: ["Content-Type": "video/mp4"]), for: urls[0])
        HLSFixtureURLProtocol.register(.data(gifBytes, status: 200, headers: ["Content-Type": "image/gif"]), for: urls[1])
        let page = URL(string: "https://example.test/batch")!
        let item = NSExtensionItem()
        item.attachments = [NSItemProvider(item: page as NSURL, typeIdentifier: UTType.url.identifier)]
        let controller = ActionViewController()
        let context = ShareRequestEndingContext()
        controller.fixtureEndingContext = context
        controller.fixtureSharedItems = [item]
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HLSFixtureURLProtocol.self]
        controller.fixtureSessionConfiguration = config
        controller.fixtureTemporaryDirectory = fixture.directory
        controller.fixtureSharedLinkLookup = { url in
            PageMediaResult(pageURL: url, candidates: [
                MediaCandidate(url: urls[0], title: "Video", kind: .video, sourcePageURL: url),
                MediaCandidate(url: urls[1], title: "GIF", kind: .image, sourcePageURL: url)
            ], mode: .generic, explanation: "Two original files", capped: false)
        }
        controller.loadViewIfNeeded()
        let all = try shareButton("SafariSelectAll", in: controller.view)
        let deadline = Date().addingTimeInterval(25)
        while all.isHidden, Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertFalse(all.isHidden)
        all.sendActions(for: .touchUpInside)
        controller.fixtureChooseFormat(.automatic)
        let close = try shareButton("SafariDownloadClose", in: controller.view)
        while close.configuration?.title != "Done", Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(close.configuration?.title, "Done")
        XCTAssertEqual(controller.fixtureSavedPhotoIdentifiers.count, 2)
        guard controller.fixtureSavedPhotoIdentifiers.count == 2 else { return }
        let video = try await readOriginal(controller.fixtureSavedPhotoIdentifiers[0], type: .video, directory: fixture.directory)
        let gif = try await readOriginal(controller.fixtureSavedPhotoIdentifiers[1], type: .photo, directory: fixture.directory)
        XCTAssertEqual(video.2, videoBytes)
        XCTAssertEqual(gif.2, gifBytes)
        XCTAssertEqual(context.completions, 1, "The completed batch must close automatically after both saves.")
        close.sendActions(for: .touchUpInside)
        close.sendActions(for: .touchUpInside)
        XCTAssertEqual(context.completions, 1)
        XCTAssertTrue(context.cancellationErrors.isEmpty)
        report("share-batch-originals", ["itemsSaved": 2, "videoBytesUnchanged": true,
            "gifBytesUnchanged": true, "singleInvocation": true, "completedOnce": true])
    }

    @MainActor
    private func shareButton(_ identifier: String, in view: UIView) throws -> UIButton {
        if let button = view as? UIButton, button.accessibilityIdentifier == identifier { return button }
        for child in view.subviews { if let result = try? shareButton(identifier, in: child) { return result } }
        throw NSError(domain: "GIFShareFixture", code: 1)
    }

    func testWebPPhotoSavesFullSizePNGAndKeepsItsOriginalFile() async throws {
        try await requireFixtureLibraryAccess()
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = try XCTUnwrap(Data(base64Encoded: "UklGRh4AAABXRUJQVlA4TBEAAAAvD8AFAAdQqC41sv+BiOh/AAA="))
        let file = directory.appendingPathComponent("Full portrait fixture.webp")
        try original.write(to: file)
        let identifier = try await PhotoLibrarySaver.save(file)
        let (asset, resource, returned) = try await readOriginal(identifier, type: .photo, directory: directory)
        XCTAssertEqual(asset.pixelWidth, 16); XCTAssertEqual(asset.pixelHeight, 24)
        XCTAssertEqual(resource.originalFilename, "Full portrait fixture.png")
        XCTAssertTrue(returned.starts(with: [0x89, 0x50, 0x4e, 0x47]))
        XCTAssertEqual(try Data(contentsOf: file), original)
        report("photos-webp-full-frame", ["width": 16, "height": 24,
            "sourceBytesPreserved": true, "convertedToPNG": true, "pngFilenameVerified": true])
    }

    @MainActor
    func testFacebookAVIFPhotoShareSavesPNGAndClosesAfterPhotosSuccess() async throws {
        try await requireFixtureLibraryAccess()
        let fixture = try HLSNativeFixture()
        defer { fixture.cleanup() }
        let picture = try XCTUnwrap(Data(base64Encoded: "AAAAIGZ0eXBhdmlmAAAAAGF2aWZtaWYxbWlhZk1BMUEAAAGGbWV0YQAAAAAAAAAhaGRscgAAAAAAAAAAcGljdAAAAAAAAAAAAAAAAAAAAAAOcGl0bQAAAAAAAQAAACxpbG9jAAAAAEQAAAIAAQAAAAEAAAHDAAAALAACAAAAAQAAAa4AAAAVAAAAQmlpbmYAAAAAAAIAAAAaaW5mZQIAAAAAAQAAYXYwMUNvbG9yAAAAABppbmZlAgAAAAACAABhdjAxQWxwaGEAAAAAGmlyZWYAAAAAAAAADmF1eGwAAgABAAEAAADDaXBycAAAAJ1pcGNvAAAAFGlzcGUAAAAAAAAAEAAAABgAAAAQcGl4aQAAAAADCAgIAAAADGF2MUOBIAAAAAAAE2NvbHJuY2x4AAEADQAGgAAAAA5waXhpAAAAAAEIAAAADGF2MUOBABwAAAAAOGF1eEMAAAAAdXJuOm1wZWc6bXBlZ0I6Y2ljcDpzeXN0ZW1zOmF1eGlsaWFyeTphbHBoYQAAAAAeaXBtYQAAAAAAAAACAAEEAQKDBAACBAEFhgcAAABJbWRhdBIACgUYDT7sKjIKRAAAT7DzUL1aQBIACgg4DT7sICGg0jIeRAAA2mP7RvcZnz1WVRUUNbmS2SPbj5XhAq0lnzSQ"))
        let remote = URL(string: "https://scontent.fixture.fbcdn.net/facebook-photo.avif?sig=unchanged%2Bvalue")!
        let page = URL(string: "https://www.facebook.com/photo/?fbid=321")!
        HLSFixtureURLProtocol.register(.data(picture, status: 200, headers: ["Content-Type": "image/avif"]), for: remote)
        let item = NSExtensionItem()
        item.attachments = [NSItemProvider(item: page as NSURL, typeIdentifier: UTType.url.identifier)]
        let controller = ActionViewController()
        let ending = ShareRequestEndingContext()
        controller.fixtureSharedItems = [item]
        controller.fixtureEndingContext = ending
        controller.fixturePreviewLoader = { _ in nil }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HLSFixtureURLProtocol.self]
        controller.fixtureSessionConfiguration = configuration
        controller.fixtureSharedLinkLookup = { url in
            let object: [String: Any] = ["__typename": "Photo", "id": "321",
                "image": ["uri": remote.absoluteString, "width": 16, "height": 24]]
            let html = "<script type='application/json'>" + String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self) + "</script>"
            let candidates = MediaDiscovery.candidates(in: html, pageURL: url, requestedURL: url)
            return try SharedLinkDiscovery.result(from: candidates, requestedURL: url)
        }
        controller.loadViewIfNeeded()
        let save = try shareButton("SafariDownloadPrimary", in: controller.view)
        let deadline = Date().addingTimeInterval(30)
        while !save.isEnabled, Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(save.isEnabled)
        save.sendActions(for: .touchUpInside)
        while ending.completions == 0, Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(ending.completions, 1)
        let identifier = try XCTUnwrap(controller.fixtureSavedPhotoIdentifiers.first)
        let (asset, resource, returned) = try await readOriginal(identifier, type: .photo, directory: fixture.directory)
        XCTAssertEqual(asset.pixelWidth, 16); XCTAssertEqual(asset.pixelHeight, 24)
        XCTAssertTrue(resource.originalFilename.hasSuffix(".png"))
        let decoded = try XCTUnwrap(CGImageSourceCreateWithData(returned as CFData, nil))
        XCTAssertEqual(CGImageSourceGetType(decoded) as String?, UTType.png.identifier)
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(decoded, 0, nil))
        var pixels = [UInt8](repeating: 0, count: 16 * 24 * 4)
        try pixels.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: 16, height: 24,
                bitsPerComponent: 8, bytesPerRow: 16 * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: 16, height: 24))
        }
        let alpha = stride(from: 3, to: pixels.count, by: 4).map { pixels[$0] }
        XCTAssertTrue(alpha.contains(0)); XCTAssertTrue(alpha.contains(255))
        report("photos-avif-share-png", ["width": 16, "height": 24, "pngResourceVerified": true,
            "exactPhotoLookup": true, "closedAfterPhotosSuccess": true, "alphaPreserved": true])
    }

    func testOtherStillImagesConvertAndAnimatedOrBrokenImagesKeepTheirOriginals() async throws {
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let bmp = try XCTUnwrap(Data(base64Encoded: "Qk02BgAAAAAAADYAAAAoAAAAEAAAABgAAAABACAAAAAAAAAGAADEDgAAxA4AAAAAAAAAAAAARrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/8B4U//AeFP/wHhT/8B4U/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA//AeFP/wHhT/8B4U//AeFP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP/wHhT/8B4U//AeFP/wHhT/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/8B4U//AeFP/wHhT/8B4U/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA//AeFP/wHhT/8B4U//AeFP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/xQK3AAUCtwAFArcABQK3ABGtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP8UCtwAFArcABQK3AAUCtwARrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/FArcABQK3AAUCtwAFArcAEa0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/xQK3AAUCtwAFArcABQK3ABGtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP8UCtwAFArcABQK3AAUCtwARrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/RrQA/0a0AP9GtAD/"))
        let bitmap = directory.appendingPathComponent("picture.opaque")
        try bmp.write(to: bitmap)
        XCTAssertTrue(PhotoLibrarySaver.canSave(bitmap))
        let converted = try PhotoImageCompatibility.prepare(bitmap, in: directory)
        XCTAssertEqual(converted.pathExtension, "png")
        XCTAssertTrue(try Data(contentsOf: converted).starts(with: [0x89, 0x50, 0x4e, 0x47]))
        XCTAssertEqual(try Data(contentsOf: bitmap), bmp)
        let animation = try XCTUnwrap(Data(base64Encoded: "UklGRqQAAABXRUJQVlA4WAoAAAASAAAADwAAFwAAQU5JTQYAAAAAAAAAAABBTk1GSAAAAAAAAAAAAA8AABcAAFAAAAJWUDhMLwAAAC8PwAUQFyAQSOKdb9ihEAgk0Q075fwHrB0Ism0uWcmJXiGi/zF8AAAAAAAAAHQDAEFOTUYoAAAAAAAAAAAADwAAFwAAeAAAAFZQOEwPAAAALw/ABQAHENH//gciov8BAA=="))
        let animated = directory.appendingPathComponent("animation.webp")
        try animation.write(to: animated)
        do { _ = try await PhotoLibrarySaver.save(animated); XCTFail("An animated WebP must not be flattened to one PNG.") }
        catch PhotoLibrarySaveError.animatedImage {}
        XCTAssertEqual(try Data(contentsOf: animated), animation)
        let broken = directory.appendingPathComponent("broken.avif")
        let invalid = Data("This is not an image".utf8)
        try invalid.write(to: broken)
        do { _ = try await PhotoLibrarySaver.save(broken); XCTFail("A corrupt image cannot be claimed as saved.") }
        catch PhotoLibrarySaveError.imageDecodeFailed {}
        XCTAssertEqual(try Data(contentsOf: broken), invalid)
        report("photos-png-conversion-policy", ["otherStillFormatConverted": true,
            "animationNotFlattened": true, "brokenInputRejected": true, "originalsUnchanged": true])
    }

    @MainActor
    func testInstagramReelMetadataDownloadsMP4AndClosesAfterPhotosSuccess() async throws {
        try await requireFixtureLibraryAccess()
        let fixture = try HLSNativeFixture()
        defer { fixture.cleanup() }
        let movie = try await fixture.download()
        let original = try Data(contentsOf: movie)
        let remote = URL(string: "https://scontent-fixture.cdninstagram.com/reel-photos.mp4?sig=keep%2Bvalue")!
        let page = URL(string: "https://www.instagram.com/reel/DfxY5MAhjYE/")!
        HLSFixtureURLProtocol.register(.data(original, status: 200, headers: ["Content-Type": "video/mp4"]), for: remote)
        let item = NSExtensionItem()
        item.attachments = [NSItemProvider(item: page as NSURL, typeIdentifier: UTType.url.identifier)]
        let controller = ActionViewController()
        let ending = ShareRequestEndingContext()
        controller.fixtureEndingContext = ending
        controller.fixtureSharedItems = [item]
        controller.fixturePreviewLoader = { _ in nil }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HLSFixtureURLProtocol.self]
        controller.fixtureSessionConfiguration = config
        controller.fixtureSharedLinkLookup = { url in
            let video: [String: Any] = ["code": "DfxY5MAhjYE", "media_type": 2, "video_versions": [["url": remote.absoluteString]]]
            let root: [String: Any] = ["data": ["xig_polaris_media": ["code": "DfxY5MAhjYE", "if_not_gated_logged_out": video]]]
            let html = "<script type='application/json'>" + String(decoding: try JSONSerialization.data(withJSONObject: root), as: UTF8.self) + "</script>"
            return try SharedLinkDiscovery.result(from: MediaDiscovery.candidates(in: html, pageURL: url, requestedURL: url), requestedURL: url)
        }
        controller.loadViewIfNeeded()
        let save = try shareButton("SafariDownloadPrimary", in: controller.view)
        let deadline = Date().addingTimeInterval(30)
        while !save.isEnabled, Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(save.configuration?.title, "Download")
        XCTAssertTrue(save.isEnabled)
        save.sendActions(for: .touchUpInside)
        while ending.completions == 0, Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(ending.completions, 1)
        let identifier = try XCTUnwrap(controller.fixtureSavedPhotoIdentifiers.first)
        let (_, resource, returned) = try await readOriginal(identifier, type: .video, directory: fixture.directory)
        XCTAssertTrue(resource.originalFilename.hasSuffix(".mp4"))
        XCTAssertEqual(returned, original)
        report("instagram-reel-photos", ["exactReelMatched": true, "MP4BytesUnchanged": true,
            "photosSaved": true, "closedAfterPhotosSuccess": true])
    }

    @MainActor
    func testInstagramPhotoSavesTheSelectedSoundtrackClipAsAVideo() async throws {
        try await requireFixtureLibraryAccess()
        let directory = try fixtureDirectory()
        let tag = UUID().uuidString
        defer {
            try? FileManager.default.removeItem(at: directory)
            HLSFixtureURLProtocol.remove(identifier: tag)
        }
        let page = URL(string: "https://www.instagram.com/fixture_user/p/MusicFixture/")!
        let image = URL(string: "https://scontent-fixture.cdninstagram.com/\(tag).png")!
        let audio = URL(string: "https://scontent-fixture.fbcdn.net/\(tag).m4a?sig=unchanged%2Bvalue")!
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 96), format: format)
        let photoBytes = renderer.pngData { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 96))
        }
        let source = directory.appendingPathComponent("source.m4a")
        do {
            let file = try AVAudioFile(forWriting: source, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1
            ])
            let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 132_300))
            let samples = try XCTUnwrap(pcm.floatChannelData?[0])
            pcm.frameLength = 132_300
            for index in 0..<Int(pcm.frameLength) {
                let seconds = Double(index) / 44_100
                samples[index] = seconds < 1 ? 0 : Float(0.6 * sin(seconds * 440 * 2 * .pi))
            }
            try file.write(from: pcm)
        }
        HLSFixtureURLProtocol.register(.data(photoBytes, status: 200, headers: ["Content-Type": "image/png"]), for: image)
        HLSFixtureURLProtocol.register(.data(try Data(contentsOf: source), status: 200, headers: ["Content-Type": "audio/mp4"]), for: audio)

        let item = NSExtensionItem()
        item.attachments = [NSItemProvider(item: page as NSURL, typeIdentifier: UTType.url.identifier)]
        let controller = ActionViewController()
        let ending = ShareRequestEndingContext()
        controller.fixtureEndingContext = ending
        controller.fixtureSharedItems = [item]
        controller.fixturePreviewLoader = { _ in nil }
        controller.fixtureChoiceThumbnailLoader = { _ in nil }
        controller.fixtureSizeLookup = { _ in nil }
        controller.fixtureTemporaryDirectory = directory
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HLSFixtureURLProtocol.self]
        controller.fixtureSessionConfiguration = config
        controller.fixtureSharedLinkLookup = { url in
            let post: [String: Any] = ["code": "MusicFixture", "media_type": 1, "display_resources": [["url": image.absoluteString]],
                "music_info": ["music_asset_info": ["progressive_download_url": audio.absoluteString],
                    "music_consumption_info": ["audio_asset_start_time_in_ms": 1_000, "overlap_duration_in_ms": 1_250]]]
            let candidates = InstagramPostDiscovery.candidates(in: [post], for: url)
            return try SharedLinkDiscovery.result(from: candidates, requestedURL: url)
        }
        controller.loadViewIfNeeded()
        let download = try shareButton("SafariDownloadPrimary", in: controller.view)
        let choiceDeadline = Date().addingTimeInterval(10)
        while !download.isEnabled, Date() < choiceDeadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(download.menu?.children.contains { $0.title == "Video with Music" } == true)
        controller.fixtureChooseFormat(.instagramMusic)
        let saveDeadline = Date().addingTimeInterval(30)
        while ending.completions == 0, Date() < saveDeadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(ending.completions, 1)
        let id = try XCTUnwrap(controller.fixtureSavedPhotoIdentifiers.first)
        let (asset, _, bytes) = try await readOriginal(id, type: .video, directory: directory)
        XCTAssertEqual(asset.pixelWidth, 64)
        XCTAssertEqual(asset.pixelHeight, 96)
        XCTAssertEqual(asset.duration, 1.25, accuracy: 0.1)
        let exported = directory.appendingPathComponent("saved-with-music.mp4")
        try bytes.write(to: exported)
        let movie = AVURLAsset(url: exported)
        let tracks = try await movie.loadTracks(withMediaType: .audio)
        let sound = try XCTUnwrap(tracks.first)
        let reader = try AVAssetReader(asset: movie)
        reader.timeRange = CMTimeRange(start: CMTime(value: 1, timescale: 5), duration: CMTime(value: 1, timescale: 5))
        let decoder = AVAssetReaderTrackOutput(track: sound, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false
        ])
        reader.add(decoder)
        XCTAssertTrue(reader.startReading())
        let sample = try XCTUnwrap(decoder.copyNextSampleBuffer())
        let buffer = try XCTUnwrap(CMSampleBufferGetDataBuffer(sample))
        var pcm = Data(count: CMBlockBufferGetDataLength(buffer))
        let status = pcm.withUnsafeMutableBytes { bytes in
            CMBlockBufferCopyDataBytes(buffer, atOffset: 0, dataLength: bytes.count, destination: bytes.baseAddress!)
        }
        XCTAssertEqual(status, kCMBlockBufferNoErr)
        let peak = pcm.withUnsafeBytes { samples in samples.bindMemory(to: Int16.self).map { abs(Int($0)) }.max() ?? 0 }
        XCTAssertGreaterThan(peak, 500, "The exported clip should begin after the source’s silent opening.")
        let requests = HLSFixtureURLProtocol.requests(for: tag)
        XCTAssertEqual(requests.compactMap(\.url), [image, audio])
        XCTAssertTrue(requests.allSatisfy { $0.value(forHTTPHeaderField: "Cookie") == nil })
    }

    @MainActor
    func testSelectedVideoBatchConvertsEachGIFAndIgnoresUnselectedVideosAndCovers() async throws {
        try await requireFixtureLibraryAccess()
        let fixture = try HLSNativeFixture()
        let tag = UUID().uuidString
        defer { fixture.cleanup(); HLSFixtureURLProtocol.remove(identifier: tag) }
        let bytes = try Data(contentsOf: await fixture.download())
        let urls = (0..<3).map { URL(string: "https://video.twimg.com/tweet_video/\(tag)-\($0).mp4")! }
        for url in urls { HLSFixtureURLProtocol.register(.data(bytes, status: 200, headers: ["Content-Type": "video/mp4"]), for: url) }
        let candidates = urls.enumerated().map { i, url in MediaCandidate(url: url, title: "Animation", kind: .video, animated: true,
            previewURL: URL(string: "https://pbs.twimg.com/media/\(tag)-\(i).jpg")) }
        let (controller, ending) = gifBatchController(candidates)
        try await selectBatch([0, 1], in: controller)
        let download = try shareButton("SafariDownloadPrimary", in: controller.view)
        XCTAssertEqual(download.menu?.children.map(\.title), ["Video", "GIF", "Video + GIF"])
        controller.fixtureChooseFormat(.automatic)
        try await waitForBatchCompletion(ending)
        XCTAssertEqual(controller.fixtureSavedPhotoIdentifiers.count, 2)
        for identifier in controller.fixtureSavedPhotoIdentifiers {
            let (asset, resource, returned) = try await readOriginal(identifier, type: .photo, directory: fixture.directory)
            XCTAssertEqual(asset.mediaType, .image); XCTAssertTrue(resource.originalFilename.hasSuffix(".gif"))
            let image = try XCTUnwrap(CGImageSourceCreateWithData(returned as CFData, nil))
            XCTAssertEqual(CGImageSourceGetCount(image), 24)
        }
        let requests = HLSFixtureURLProtocol.requests(for: tag)
        XCTAssertEqual(requests.count, 2)
        XCTAssertFalse(requests.contains { $0.url == urls[2] || $0.url?.pathExtension == "jpg" })
        report("share-batch-gif", ["selectedItems": 2, "GIFAssets": 2, "framesPerGIF": 24, "recognizedAnimationsSaveAsGIFByDefault": true,
            "unselectedRequests": 0, "closedAfterAllSaves": true])
    }

    @MainActor
    func testCombinedBatchRetriesOnlyTheFailedGIFAndContinuesRemainingPairs() async throws {
        try await requireFixtureLibraryAccess()
        let fixture = try HLSNativeFixture()
        let tag = UUID().uuidString
        defer { fixture.cleanup(); HLSFixtureURLProtocol.remove(identifier: tag) }
        let bytes = try Data(contentsOf: await fixture.download())
        let urls = (0..<3).map { URL(string: "https://video.twimg.com/tweet_video/\(tag)-\($0).mp4")! }
        for url in urls { HLSFixtureURLProtocol.register(.data(bytes, status: 200, headers: ["Content-Type": "video/mp4"]), for: url) }
        let (controller, ending) = gifBatchController(urls.map { MediaCandidate(url: $0, title: "Animation", kind: .video, animated: true) })
        var originals = 0
        var blocker: URL?
        controller.fixtureSaveOriginal = { file in
            if originals == 0 {
                let until = Date().addingTimeInterval(5)
                while HLSFixtureURLProtocol.requests(for: tag).count < 3, Date() < until {
                    try await Task.sleep(nanoseconds: 20_000_000)
                }
                XCTAssertEqual(Set(HLSFixtureURLProtocol.requests(for: tag).compactMap(\.url)), Set(urls))
            }
            let id = try await PhotoLibrarySaver.save(file)
            originals += 1
            if originals == 2 {
                let collision = file.deletingPathExtension().appendingPathExtension("gif")
                try Data("Controlled collision".utf8).write(to: collision)
                blocker = collision
            }
            return id
        }
        try await selectBatch([0, 1, 2], in: controller)
        controller.fixtureChooseFormat(.videoAndGIF)
        let retry = try shareButton("SafariDownloadPrimary", in: controller.view)
        let deadline = Date().addingTimeInterval(30)
        while controller.fixtureSavedPhotoIdentifiers.count < 3 || !retry.isEnabled, Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(ending.completions, 0)
        XCTAssertEqual(controller.fixtureSavedPhotoIdentifiers.count, 3)
        XCTAssertEqual(retry.configuration?.title, "Retry GIF")
        try FileManager.default.removeItem(at: XCTUnwrap(blocker))
        retry.sendActions(for: .touchUpInside)
        try await waitForBatchCompletion(ending)
        XCTAssertEqual(originals, 3)
        XCTAssertEqual(controller.fixtureSavedPhotoIdentifiers.count, 6)
        for (i, id) in controller.fixtureSavedPhotoIdentifiers.enumerated() {
            let (_, _, data) = try await readOriginal(id, type: i.isMultiple(of: 2) ? .video : .photo, directory: fixture.directory)
            if i.isMultiple(of: 2) { XCTAssertEqual(data, bytes) }
            else { XCTAssertEqual(CGImageSourceGetCount(try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))), 24) }
        }
        for url in urls { XCTAssertEqual(HLSFixtureURLProtocol.requests(for: tag).filter { $0.url == url }.count, 1) }
        report("share-batch-combined-retry", ["selectedItems": 3, "separateAssets": 6, "nextVideoStartsBeforeGIFConversion": true,
            "allThreeStartedBeforeGIFConversion": true,
            "originalsSavedOnce": true, "earlierItemsNotRepeated": true, "remainingPairsContinued": true, "closedAfterAllSaves": true])
    }

    @MainActor
    func testGIFBatchPreservesRealGIFBytesAndConvertsOnlyItsVideo() async throws {
        try await requireFixtureLibraryAccess()
        let fixture = try HLSNativeFixture()
        let tag = UUID().uuidString
        defer { fixture.cleanup(); HLSFixtureURLProtocol.remove(identifier: tag) }
        let gifBytes = try XCTUnwrap(Data(base64Encoded: Self.gif))
        let videoBytes = try Data(contentsOf: await fixture.download())
        let urls = ["first.gif", "video.mp4", "last.gif"].map { URL(string: "https://media.example.test/\(tag)/" + $0)! }
        for (i, url) in urls.enumerated() {
            HLSFixtureURLProtocol.register(.data(i == 1 ? videoBytes : gifBytes, status: 200,
                headers: ["Content-Type": i == 1 ? "video/mp4" : "image/gif"]), for: url)
        }
        let candidates = urls.enumerated().map { i, url in MediaCandidate(url: url, title: "Animation",
            kind: i == 1 ? .video : .image, mimeType: i == 1 ? "video/mp4" : "image/gif") }
        let (controller, ending) = gifBatchController(candidates)
        try await selectBatch([0, 1, 2], in: controller)
        let download = try shareButton("SafariDownloadPrimary", in: controller.view)
        XCTAssertEqual(download.menu?.children.map(\.title), ["Originals", "GIF"])
        controller.fixtureChooseFormat(.gif)
        try await waitForBatchCompletion(ending)
        XCTAssertEqual(controller.fixtureSavedPhotoIdentifiers.count, 3)
        for (i, id) in controller.fixtureSavedPhotoIdentifiers.enumerated() {
            let (_, _, data) = try await readOriginal(id, type: .photo, directory: fixture.directory)
            if i != 1 { XCTAssertEqual(data, gifBytes) }
            else { XCTAssertEqual(CGImageSourceGetCount(try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))), 24) }
        }
        report("share-batch-gif-originals", ["selectedItems": 3, "originalGIFsUnchanged": 2,
            "convertedVideos": 1, "allAssetsAnimated": true, "closedAfterAllSaves": true])
    }

    @MainActor
    func testMainAppQueueBatchConvertsVideosAndPreservesRealGIFs() async throws {
        try await requireFixtureLibraryAccess()
        let fixture = try HLSNativeFixture()
        let tag = UUID().uuidString
        defer { fixture.cleanup(); HLSFixtureURLProtocol.remove(identifier: tag) }
        let video = try Data(contentsOf: await fixture.download())
        let gif = try XCTUnwrap(Data(base64Encoded: Self.gif))
        let urls = ["first.mp4", "second.mp4", "original.gif"].map { URL(string: "https://media.example.test/\(tag)/" + $0)! }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HLSFixtureURLProtocol.self]
        let queueDirectory = fixture.directory.appendingPathComponent("BatchQueue")
        let store = DownloadStore.fixtureStore(directory: queueDirectory, configuration: config)
        defer { store.fixtureClose() }
        let candidates = urls.enumerated().map { i, url in
            HLSFixtureURLProtocol.register(.data(i == 2 ? gif : video, status: 200,
                headers: ["Content-Type": i == 2 ? "image/gif" : "video/mp4"]), for: url)
            return MediaCandidate(url: url, title: "Animation", kind: i == 2 ? .image : .video,
                mimeType: i == 2 ? "image/gif" : "video/mp4", animated: i == 0)
        }
        let queuedAt = Date()
        store.enqueue(candidates[0])
        store.enqueue([candidates[1], candidates[2], candidates[1]], asGIF: true)
        let deadline = Date().addingTimeInterval(40)
        while store.items.filter({ $0.savedToPhotos == true }).count != 3, Date() < deadline {
            store.resumePhotosSaves()
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(store.items.count, 3)
        XCTAssertTrue(store.items.allSatisfy { $0.savedToPhotos == true && $0.error == nil })
        let stored = try DownloadDiskStore(documentsURL: queueDirectory, applicationSupportURL: queueDirectory).load()
        XCTAssertEqual(stored.count, 3)
        for item in stored {
            let downloadedAt = try XCTUnwrap(item.downloadedAt)
            XCTAssertGreaterThanOrEqual(downloadedAt, queuedAt)
            XCTAssertLessThanOrEqual(downloadedAt, Date())
        }
        XCTAssertEqual(store.items.filter { $0.convertToGIF == true }.count, 2)
        XCTAssertEqual(store.items.first(where: { $0.candidate.url == urls[2] })?.convertToGIF, false)
        for url in urls { XCTAssertEqual(HLSFixtureURLProtocol.requests(for: tag).filter { $0.url == url }.count, 1) }
        report("app-batch-gif", ["savedItems": 3, "convertedVideos": 2, "recognizedAnimationAutoConverted": true,
            "originalGIFNotReconverted": true, "allPhotosSavesSucceeded": true])
    }

    @MainActor
    private func gifBatchController(_ candidates: [MediaCandidate]) -> (ActionViewController, ShareRequestEndingContext) {
        let controller = ActionViewController()
        let ending = ShareRequestEndingContext()
        let item = NSExtensionItem()
        item.attachments = [NSItemProvider(item: URL(string: "https://example.test/batch-gif")! as NSURL, typeIdentifier: UTType.url.identifier)]
        controller.fixtureSharedItems = [item]
        controller.fixtureEndingContext = ending
        controller.fixturePreviewLoader = { _ in nil }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HLSFixtureURLProtocol.self]
        controller.fixtureSessionConfiguration = config
        controller.fixtureSharedLinkLookup = { url in PageMediaResult(pageURL: url, candidates: candidates, mode: .generic,
            explanation: "Controlled animation batch", capped: false) }
        controller.loadViewIfNeeded()
        return (controller, ending)
    }

    @MainActor
    private func selectBatch(_ indices: [Int], in controller: ActionViewController) async throws {
        let last = try XCTUnwrap(indices.last)
        let deadline = Date().addingTimeInterval(20)
        while (try? shareButton("SafariMediaChoice\(last)", in: controller.view)) == nil, Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        for index in indices {
            let button = try shareButton("SafariMediaChoice\(index)", in: controller.view)
            if !button.accessibilityTraits.contains(.selected) { button.sendActions(for: .touchUpInside) }
        }
    }

    @MainActor
    private func waitForBatchCompletion(_ ending: ShareRequestEndingContext) async throws {
        let deadline = Date().addingTimeInterval(30)
        while ending.completions == 0, Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(ending.completions, 1)
        XCTAssertTrue(ending.cancellationErrors.isEmpty)
    }

    private func requireFixtureLibraryAccess() async throws {
        #if targetEnvironment(simulator)
        let environment = ProcessInfo.processInfo.environment
        let simulator = environment["SIMULATOR_UDID"] ?? ""
        let bundle = Bundle.main.bundleIdentifier ?? ""
        let fixture = Bundle.main.object(forInfoDictionaryKey: "DylanPhotosFixture") as? [String: Any]
        let expectedSimulator = fixture?["simulatorUDID"] as? String ?? ""
        let fixtureOnly = fixture?["fixtureOnly"] as? Bool == true
        guard let actualUUID = UUID(uuidString: simulator),
              let expectedUUID = UUID(uuidString: expectedSimulator), actualUUID == expectedUUID,
              fixtureOnly, bundle == "app.dylan.downloader" else {
            report("photos-fixture-authorization", [
                "bundleIdentifier": bundle, "simulatorUDID": simulator,
                "expectedSimulatorUDID": expectedSimulator, "fixtureMarkerPresent": fixtureOnly,
                "identityMatched": false
            ])
            throw NSError(domain: "PhotosFixturePermissions", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "The Photos fixture must run in the marked host on the exact disposable simulator selected by its driver."])
        }
        // A separate UI preparation test accepts the real full-access prompt
        // before this host launches. Check the resulting app authorization;
        // a lost grant still fails after a bounded public PhotoKit request.
        let initialReadStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        let initialAddStatus = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        let requestedReadAccess = initialReadStatus != .authorized
        report("photos-fixture-authorization-before", [
            "bundleIdentifier": bundle, "simulatorUDID": simulator,
            "expectedSimulatorUDID": expectedSimulator, "fixtureMarkerPresent": true,
            "identityMatched": true, "readWriteStatus": initialReadStatus.rawValue,
            "addOnlyStatus": initialAddStatus.rawValue, "readWriteRequestNeeded": requestedReadAccess
        ])
        if requestedReadAccess {
            let authorization = expectation(description: "PhotoKit resolves fixture read/write authorization")
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { _ in authorization.fulfill() }
            await fulfillment(of: [authorization], timeout: 20)
        }
        let readStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        let addStatus = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        report("photos-fixture-authorization", [
            "bundleIdentifier": bundle, "simulatorUDID": simulator,
            "expectedSimulatorUDID": expectedSimulator, "fixtureMarkerPresent": true,
            "identityMatched": true, "initialReadWriteStatus": initialReadStatus.rawValue,
            "initialAddOnlyStatus": initialAddStatus.rawValue,
            "readWriteStatus": readStatus.rawValue, "addOnlyStatus": addStatus.rawValue,
            "readWriteRequestUsed": requestedReadAccess,
            "authorizationMode": "serial-system-ui-preparation-and-host-status-verification"
        ])
        XCTAssertEqual(readStatus, .authorized, "The marked disposable test host must have full Photos fixture access.")
        XCTAssertEqual(addStatus, .authorized, "Full Photos fixture access must also permit the production add-only save path.")
        guard readStatus == .authorized, addStatus == .authorized else {
            throw NSError(domain: "PhotosFixturePermissions", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Photos fixture authorization did not resolve after the prelaunch grants and bounded public request."])
        }
        #else
        throw NSError(domain: "PhotosFixturePermissions", code: 2,
                      userInfo: [NSLocalizedDescriptionKey: "Photos fixtures require the disposable simulator."])
        #endif
    }

    private func fixtureDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("DylanPhotosFixture-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func readOriginal(_ identifier: String, type: PHAssetResourceType, directory: URL) async throws
        -> (PHAsset, PHAssetResource, Data) {
        let deadline = Date().addingTimeInterval(5)
        var created: PHAsset?
        repeat {
            created = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil).firstObject
            if created != nil { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        } while Date() < deadline
        let asset = try XCTUnwrap(created, "Only the newly created fixture identifier is fetched.")
        let resource = try XCTUnwrap(PHAssetResource.assetResources(for: asset).first { $0.type == type })
        let returned = directory.appendingPathComponent("readback-" + UUID().uuidString)
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = false
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHAssetResourceManager.default().writeData(for: resource, toFile: returned, options: options) { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            }
        }
        return (asset, resource, try Data(contentsOf: returned))
    }

    private func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func report(_ name: String, _ values: [String: Any]) {
        var report = values
        report["fixtureOnly"] = true
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]) {
            print("BROWSER_RUNTIME_REPORT " + name + " " + String(decoding: data, as: UTF8.self))
        }
    }

    // Three 16x16 solid-color frames, 0.1/0.2/0.3s, authored locally with Pillow.
    private static let gif = "R0lGODlhEAAQAIEAAP8AUAAAAAAAAAAAACH/C05FVFNDQVBFMi4wAwEAAAAh+QQICgAAACwAAAAAEAAQAAAIHQABCBxIsKDBgwgTKlzIsKHDhxAjSpxIsaLFgQEBACH5BAgUAAAALAAAAAAQABAAgQCq/wAAAAAAAAAAAAgdAAEIHEiwoMGDCBMqXMiwocOHECNKnEixosWBAQEAIfkECB4AAAAsAAAAABAAEACB/9IAAAAAAAAAAAAACB0AAQgcSLCgwYMIEypcyLChw4cQI0qcSLGixYEBAQA7"
}


private actor CombinedSaveProbe {
    private(set) var extensions: [String] = []
    func save(_ url: URL) throws -> String {
        extensions.append(url.pathExtension)
        if extensions == ["mp4", "gif"] { throw NSError(domain: "CombinedSaveFixture", code: 1) }
        return "fixture-\(extensions.count)"
    }
}
