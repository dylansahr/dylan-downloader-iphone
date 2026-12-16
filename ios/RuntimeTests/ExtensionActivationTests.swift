import XCTest
import UIKit
import UniformTypeIdentifiers
@testable import DylanDownloader

/// Tests the installed host's actual embedded action and the representations
/// the shared input reader can consume. These do not invoke iOS's private
/// activation matcher or prove visibility in a physical Safari Share sheet.
final class ExtensionActivationTests: XCTestCase {
    func testInstalledAppContainsTheVersionTwoShareExtensionAndMatchingPreprocessor() throws {
        let plugins = try XCTUnwrap(Bundle.main.builtInPlugInsURL)
        let actionURL = plugins.appendingPathComponent("DylanDownloaderSafari.appex", isDirectory: true)
        let infoData = try Data(contentsOf: actionURL.appendingPathComponent("Info.plist"))
        let info = try XCTUnwrap(PropertyListSerialization.propertyList(from: infoData, options: [], format: nil) as? [String: Any])
        XCTAssertEqual(info["CFBundleDisplayName"] as? String, "Save with Kimiko")
        XCTAssertEqual(info["CFBundleIdentifier"] as? String, "app.dylan.downloader.safari-action")
        XCTAssertEqual(info["CFBundleShortVersionString"] as? String,
                       Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        XCTAssertEqual(info["CFBundleVersion"] as? String,
                       Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String)
        let executable = try XCTUnwrap(info["CFBundleExecutable"] as? String)
        XCTAssertTrue(FileManager.default.fileExists(atPath: actionURL.appendingPathComponent(executable).path))

        let configuration = try XCTUnwrap(info["NSExtension"] as? [String: Any])
        XCTAssertEqual(configuration["NSExtensionPointIdentifier"] as? String, "com.apple.share-services")
        for key in ["CFBundleIconFile", "CFBundleIconFiles", "CFBundleIcons", "CFBundleSymbolName"] {
            XCTAssertNil(info[key], "A Share extension uses the containing app's icon; an override must not be introduced.")
        }
        let hostIcons = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any])
        let hostPrimaryIcon = try XCTUnwrap(hostIcons["CFBundlePrimaryIcon"] as? [String: Any])
        XCTAssertEqual(hostPrimaryIcon["CFBundleIconName"] as? String, "AppIcon")
        XCTAssertEqual(configuration["NSExtensionPrincipalClass"] as? String,
                       "DylanDownloaderSafari.ActionViewController")
        let attributes = try XCTUnwrap(configuration["NSExtensionAttributes"] as? [String: Any])
        let activation = try XCTUnwrap(attributes["NSExtensionActivationRule"] as? [String: Any])
        // Apple's version 1 requires every offered asset type to be supported.
        // Version 2 permits a supported URL alongside unused preview formats.
        XCTAssertEqual(activation["NSExtensionActivationDictionaryVersion"] as? Int, 2)
        XCTAssertEqual(activation["NSExtensionActivationUsesStrictMatching"] as? Bool, false)
        XCTAssertEqual(activation["NSExtensionActivationSupportsWebPageWithMaxCount"] as? Int, 1)
        XCTAssertEqual(activation["NSExtensionActivationSupportsWebURLWithMaxCount"] as? Int, 1)
        XCTAssertEqual(activation["NSExtensionActivationSupportsText"] as? Bool, true)
        XCTAssertEqual(activation["NSExtensionActivationSupportsMovieWithMaxCount"] as? Int, 1)
        XCTAssertEqual(activation["NSExtensionActivationSupportsImageWithMaxCount"] as? Int, 1)
        XCTAssertEqual(Set(activation.keys), Set([
            "NSExtensionActivationDictionaryVersion", "NSExtensionActivationUsesStrictMatching",
            "NSExtensionActivationSupportsWebPageWithMaxCount", "NSExtensionActivationSupportsWebURLWithMaxCount",
            "NSExtensionActivationSupportsText", "NSExtensionActivationSupportsMovieWithMaxCount",
            "NSExtensionActivationSupportsImageWithMaxCount"
        ]), "Eligibility supports one webpage, link, movie, image, or bounded text attachment.")
        let preprocessingName = try XCTUnwrap(attributes["NSExtensionJavaScriptPreprocessingFile"] as? String)
        XCTAssertEqual(preprocessingName, "SafariMedia")
        let hostScript = try XCTUnwrap(Bundle.main.url(forResource: preprocessingName, withExtension: "js"))
        let actionScript = actionURL.appendingPathComponent(preprocessingName + ".js")
        XCTAssertEqual(try Data(contentsOf: actionScript), try Data(contentsOf: hostScript),
                       "Safari and the app must ship the same reviewed scanner.")
        try attach(["fixtureOnly": true, "embeddedActionPresent": true, "dictionaryVersion": 2,
                    "extensionPoint": "com.apple.share-services", "iconSource": "containing-app", "appIconName": "AppIcon",
                    "strictMatching": false, "webPageMaxCount": 1, "webURLMaxCount": 1, "supportsText": true,
                    "supportsMovieFiles": true, "supportsImageFiles": true,
                    "preprocessingResourcesMatch": true, "physicalShareSheetVisibilityTested": false],
                   name: "share-action-configuration")
    }

    @MainActor
    func testURLProviderWithPreviewRepresentationsKeepsTheExactURLWithoutReadingPreviews() async throws {
        let source = "https://media.example.test/movie.mp4?token=fixture%2Bsignature&quality=source"
        let provider = NSItemProvider(item: try XCTUnwrap(URL(string: source)) as NSURL,
                                      typeIdentifier: UTType.url.identifier)
        let previewsRequested = expectation(description: "Unused preview representations must not be requested")
        previewsRequested.isInverted = true
        for type in [UTType.plainText.identifier, UTType.png.identifier] {
            provider.registerItem(forTypeIdentifier: type) { completion, _, _ in
                previewsRequested.fulfill()
                completion?(nil, NSError(domain: "DylanUnusedPreviewFixture", code: 1))
            }
        }
        XCTAssertTrue(provider.hasItemConformingToTypeIdentifier(UTType.url.identifier))
        XCTAssertTrue(provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier))
        XCTAssertTrue(provider.hasItemConformingToTypeIdentifier(UTType.image.identifier))
        let item = NSExtensionItem()
        item.attachments = [provider]
        let input = try await SharedBrowserInput.load(items: [item])
        guard case .link(let received) = input else { XCTFail("The supported URL representation must be read."); return }
        XCTAssertEqual(received.absoluteString, source)
        await fulfillment(of: [previewsRequested], timeout: 0.1)
        try attach(["fixtureOnly": true, "representations": provider.registeredTypeIdentifiers.count, "signedURLPreserved": true,
                    "unusedPreviewsRequested": false], name: "shared-mixed-representations")
    }

    @MainActor
    func testPreprocessedPageWithPreviewAttachmentsStillUsesThePagePayload() async throws {
        let pageURL = "https://example.test/watch"
        let source = "https://media.example.test/movie.mp4?signature=fixture%2Bsource"
        let payload: [String: Any] = [
            "version": 1, "pageURL": pageURL, "title": "Local preview fixture",
            "mode": "generic", "capped": false,
            "items": [["url": source, "kind": "video"]]
        ]
        let pageProvider = NSItemProvider(item: [NSExtensionJavaScriptPreprocessingResultsKey: payload] as NSDictionary,
                                          typeIdentifier: UTType.propertyList.identifier)
        let unusedRequested = expectation(description: "Page payload must supersede URL and preview loads")
        unusedRequested.isInverted = true
        let urlProvider = NSItemProvider()
        urlProvider.registerItem(forTypeIdentifier: UTType.url.identifier) { completion, _, _ in
            unusedRequested.fulfill()
            completion?(nil, NSError(domain: "DylanUnusedURLFixture", code: 1))
        }
        let previewProvider = NSItemProvider()
        for type in [UTType.plainText.identifier, UTType.png.identifier] {
            previewProvider.registerItem(forTypeIdentifier: type) { completion, _, _ in
                unusedRequested.fulfill()
                completion?(nil, NSError(domain: "DylanUnusedPreviewFixture", code: 1))
            }
        }
        let item = NSExtensionItem()
        item.attachments = [previewProvider, urlProvider, pageProvider]
        let input = try await SharedBrowserInput.load(items: [item])
        guard case .page(let page) = input else { XCTFail("The Safari page payload must retain priority."); return }
        XCTAssertEqual(page.pageURL.absoluteString, pageURL)
        XCTAssertEqual(page.candidates.count, 1)
        XCTAssertEqual(page.candidates.first?.url.absoluteString, source)
        await fulfillment(of: [unusedRequested], timeout: 0.1)
        try attach(["fixtureOnly": true, "pagePreferred": true, "candidateCount": 1,
                    "unusedAttachmentsRequested": false], name: "shared-page-with-previews")
    }

    @MainActor
    func testChromeCompleteMovieAndUnavailablePreviewFallsBackToLink() async throws {
        let fixture = FileManager.default.temporaryDirectory
            .appendingPathComponent("DylanChromeMovie-" + UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: fixture) }
        // Minimal MP4 signature for testing the share-provider boundary, not a
        // video decoder or an authenticated website download.
        try Data([0, 0, 0, 24] + Array("ftypisom".utf8) + Array(repeating: 0, count: 64)).write(to: fixture)
        let attachedVideo = NSItemProvider()
        attachedVideo.registerFileRepresentation(forTypeIdentifier: UTType.mpeg4Movie.identifier,
                                                 fileOptions: [], visibility: .all) { completion in
            completion(fixture, false, nil)
            return nil
        }
        let item = NSExtensionItem()
        item.attachments = [attachedVideo]
        guard case .localFile(let imported, .video) = try await SharedBrowserInput.load(items: [item]) else {
            XCTFail("An explicitly shared movie file should be copied while its provider URL is valid.")
            return
        }
        defer { try? FileManager.default.removeItem(at: imported.deletingLastPathComponent()) }
        XCTAssertEqual(try Data(contentsOf: imported), try Data(contentsOf: fixture))

        let sharedURL = try XCTUnwrap(URL(string: "https://x.com/fixture/status/1234567890123456789"))
        let preview = NSItemProvider(item: sharedURL as NSURL, typeIdentifier: UTType.url.identifier)
        preview.registerFileRepresentation(forTypeIdentifier: UTType.mpeg4Movie.identifier,
                                          fileOptions: [], visibility: .all) { completion in
            completion(nil, false, NSError(domain: "DylanUnavailableMoviePreview", code: 1))
            return nil
        }
        let second = NSExtensionItem()
        second.attachments = [preview]
        guard case .link(let recovered) = try await SharedBrowserInput.load(items: [second]) else {
            XCTFail("An unreadable movie preview must fall back to the exact shared link.")
            return
        }
        XCTAssertEqual(recovered, sharedURL)
        try attach(["fixtureOnly": true, "directMovieCopied": true,
                    "brokenMoviePreviewFallsBackToURL": true,
                    "browserCookiesImported": false], name: "shared-chrome-file-fallback")
    }

    @MainActor
    func testHTMLPreviewsAndUnrelatedTextDoNotBecomeDownloads() async throws {
        let preview = NSItemProvider()
        preview.registerItem(forTypeIdentifier: UTType.html.identifier) { completion, _, _ in
            XCTFail("An HTML preview must never be loaded as download input.")
            completion?(nil, NSError(domain: "DylanUnusedPreviewFixture", code: 1))
        }
        let text = NSItemProvider(item: "https://example.test/a-title-that-looks-like-a-link" as NSString,
                                  typeIdentifier: UTType.plainText.identifier)
        for providers in [[preview], [text], [preview, text]] {
            let item = NSExtensionItem()
            item.attachments = providers
            do {
                _ = try await SharedBrowserInput.load(items: [item])
                XCTFail("Unsupported preview/text-only input must not become a download.")
            } catch {
                XCTAssertEqual(error as? SharedBrowserInput.InputError, .noLink)
            }
        }
        try attach(["fixtureOnly": true, "rejectedCases": 3], name: "shared-previews-rejected")
    }

    @MainActor
    func testNativeAppPlainTextAndContentTextPreserveOneExactSocialLink() async throws {
        let x = "https://x.com/fixture/status/1234567890123456789?s=20&sig=fixture%2Bsource"
        let youtube = "https://youtu.be/AbCdEfGh123?si=fixture%2Bsource"
        let facebook = "https://www.facebook.com/person/videos/title/123/?sig=fixture%2Bsource"
        let photo = "https://www.facebook.com/photo/?fbid=321"
        let post = "https://www.facebook.com/person/posts/pfbidFixture123/"
        let instagram = "https://www.instagram.com/p/Fixture123/"
        let cases: [(String, String, NSSecureCoding)] = [
            (x, UTType.plainText.identifier, ("Shared post:\n" + x) as NSString),
            (youtube, UTType.text.identifier, ("Shared video: " + youtube) as NSString),
            (youtube, UTType.utf8PlainText.identifier, Data(("Video\n" + youtube).utf8) as NSData),
            (x, UTType.plainText.identifier, try XCTUnwrap(("Post\n" + x).data(using: .utf16)) as NSData),
            (facebook, UTType.plainText.identifier, ("Video: " + facebook) as NSString),
            (photo, UTType.plainText.identifier, ("Photo: " + photo) as NSString),
            (post, UTType.plainText.identifier, ("Post: " + post) as NSString),
            (instagram, UTType.plainText.identifier, ("Photo: " + instagram) as NSString)
        ]
        for (expected, type, representation) in cases {
            let item = NSExtensionItem()
            item.attachments = [NSItemProvider(item: representation, typeIdentifier: type)]
            guard case .link(let result) = try await SharedBrowserInput.load(items: [item]) else {
                XCTFail("Native-app text must resolve its one explicit social link."); continue
            }
            XCTAssertEqual(result.absoluteString, expected)
        }
        let content = NSExtensionItem()
        content.attributedContentText = NSAttributedString(string: "Watch this video (" + youtube + ").")
        guard case .link(let result) = try await SharedBrowserInput.load(items: [content]) else {
            XCTFail("A content-text link must be supported without preview attachments."); return
        }
        XCTAssertEqual(result.absoluteString, youtube)
        try attach(["fixtureOnly": true, "representations": cases.count + 1, "signedQueryPreserved": true,
                    "contentTextSupported": true, "facebookMediaLinksVerified": true,
                    "instagramPhotoLinksVerified": true], name: "shared-native-text-link")
    }

    @MainActor
    func testTypedURLPrecedesConflictingInlineAndProviderText() async throws {
        let source = "https://media.example.test/original.mp4?signature=fixture%2Bsource"
        let unused = expectation(description: "A typed URL must not load text previews")
        unused.isInverted = true
        let text = NSItemProvider()
        text.registerItem(forTypeIdentifier: UTType.plainText.identifier) { completion, _, _ in
            unused.fulfill()
            completion?("https://youtu.be/AbCdEfGh123" as NSString, nil)
        }
        let item = NSExtensionItem()
        item.attributedContentText = NSAttributedString(string: "https://x.com/fixture/status/2222222222222222222")
        item.attachments = [text, NSItemProvider(item: try XCTUnwrap(URL(string: source)) as NSURL,
                                               typeIdentifier: UTType.url.identifier)]
        guard case .link(let received) = try await SharedBrowserInput.load(items: [item]) else {
            XCTFail("The explicitly typed URL must retain priority."); return
        }
        XCTAssertEqual(received.absoluteString, source)
        await fulfillment(of: [unused], timeout: 0.1)
        try attach(["fixtureOnly": true, "typedURLPreferred": true, "textPreviewLoaded": false,
                    "signedQueryPreserved": true], name: "shared-native-text-precedence")
    }

    @MainActor
    func testPlainTextRejectsAmbiguousUnsafeAndUnrelatedLinks() async throws {
        let x = "https://x.com/fixture/status/1234567890123456789"
        let youtube = "https://youtu.be/AbCdEfGh123"
        let rejected = [
            x + " " + youtube,
            "https://x.com.evil.test/fixture/status/1234567890123456789",
            "https://youtube.com.evil.test/watch?v=AbCdEfGh123",
            "https://name:secret@youtu.be/AbCdEfGh123",
            "http://youtu.be/AbCdEfGh123",
            "youtube://watch?v=AbCdEfGh123",
            "https://youtube.com/redirect?q=" + youtube,
            "https://youtube.com/@fixture",
            "https://x.com/fixture",
            "https://media.example.test/a-preview.jpg",
            "An unrelated shared title",
            "file:///private/fixture.mp4"
        ]
        for value in rejected {
            let item = NSExtensionItem()
            item.attachments = [NSItemProvider(item: value as NSString, typeIdentifier: UTType.plainText.identifier)]
            do {
                _ = try await SharedBrowserInput.load(items: [item])
                XCTFail("Unsupported or ambiguous text must not select an unrelated download.")
            } catch {
                XCTAssertTrue(error as? SharedBrowserInput.InputError == .noLink
                              || error as? SharedBrowserInput.InputError == .tooManyItems)
            }
        }
        try attach(["fixtureOnly": true, "rejectedCases": rejected.count,
                    "lookalikeHostsRejected": true, "multipleLinksRejected": true], name: "shared-native-text-rejected")
    }

    @MainActor
    func testPlainTextBoundsAndRepeatedIdenticalLinks() async throws {
        let source = "https://youtu.be/AbCdEfGh123?si=fixture%2Bsource"
        let item = NSExtensionItem()
        item.attributedContentText = NSAttributedString(string: "Video: " + source)
        item.attachments = [NSItemProvider(item: (source + "\n" + source) as NSString,
                                           typeIdentifier: UTType.plainText.identifier)]
        guard case .link(let result) = try await SharedBrowserInput.load(items: [item]) else {
            XCTFail("Identical text representations should identify one link."); return
        }
        XCTAssertEqual(result.absoluteString, source)
        let large = NSExtensionItem()
        large.attachments = [NSItemProvider(item: (String(repeating: "🦊", count: 8_193) + source) as NSString,
                                            typeIdentifier: UTType.plainText.identifier)]
        do {
            _ = try await SharedBrowserInput.load(items: [large])
            XCTFail("The shared-text limit is measured in UTF-8 bytes.")
        } catch { XCTAssertEqual(error as? SharedBrowserInput.InputError, .textTooLarge) }
        let ambiguous = NSExtensionItem()
        ambiguous.attachments = [source, "https://x.com/fixture/status/1234567890123456789"].map {
            NSItemProvider(item: $0 as NSString, typeIdentifier: UTType.plainText.identifier)
        }
        do {
            _ = try await SharedBrowserInput.load(items: [ambiguous])
            XCTFail("Distinct text providers must not silently choose one video.")
        } catch { XCTAssertEqual(error as? SharedBrowserInput.InputError, .tooManyItems) }
        try attach(["fixtureOnly": true, "maximumTextBytes": 32_768,
                    "duplicatesCollapsed": true, "crossProviderAmbiguityRejected": true], name: "shared-native-text-bounds")
    }

    @MainActor
    func testPlainTextCancellationAndTimeoutPermitTheNextShare() async throws {
        let source = "https://youtu.be/AbCdEfGh123"
        let started = expectation(description: "Plain-text provider requested")
        let late = expectation(description: "Cancelled provider delivered a late callback")
        let provider = NSItemProvider()
        provider.registerItem(forTypeIdentifier: UTType.plainText.identifier) { completion, _, _ in
            started.fulfill()
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) {
                completion?(source as NSString, nil)
                late.fulfill()
            }
        }
        let item = NSExtensionItem()
        item.attachments = [provider]
        let operation = Task { @MainActor in try await SharedBrowserInput.load(items: [item]) }
        await fulfillment(of: [started], timeout: 3)
        operation.cancel()
        do { _ = try await operation.value; XCTFail("A cancelled share must stop reading.") }
        catch { XCTAssertTrue(error is CancellationError) }
        await fulfillment(of: [late], timeout: 3)

        let stalled = NSItemProvider()
        stalled.registerItem(forTypeIdentifier: UTType.plainText.identifier) { _, _, _ in }
        item.attachments = [stalled]
        do {
            _ = try await SharedBrowserInput.load(items: [item], timeout: 0.05)
            XCTFail("A stalled native-app provider must time out.")
        } catch { XCTAssertEqual(error as? SharedBrowserInput.InputError, .timedOut) }
        item.attachments = [NSItemProvider(item: source as NSString, typeIdentifier: UTType.plainText.identifier)]
        guard case .link(let fresh) = try await SharedBrowserInput.load(items: [item]) else {
            XCTFail("The next share must start independently."); return
        }
        XCTAssertEqual(fresh.absoluteString, source)
        try attach(["fixtureOnly": true, "cancelled": true, "timedOut": true,
                    "nextShareSucceeded": true], name: "shared-native-text-cancellation")
    }

    private func attach(_ report: [String: Any], name: String) throws {
        let data = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
        print("BROWSER_RUNTIME_REPORT \(name) \(String(decoding: data, as: UTF8.self))")
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
