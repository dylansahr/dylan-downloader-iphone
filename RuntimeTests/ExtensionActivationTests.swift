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
        XCTAssertEqual(info["CFBundleDisplayName"] as? String, "Save with Dylan")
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
        XCTAssertEqual(activation["NSExtensionActivationUsesStrictMatching"] as? Bool, true)
        XCTAssertEqual(activation["NSExtensionActivationSupportsWebPageWithMaxCount"] as? Int, 1)
        XCTAssertEqual(activation["NSExtensionActivationSupportsWebURLWithMaxCount"] as? Int, 1)
        XCTAssertEqual(Set(activation.keys), Set([
            "NSExtensionActivationDictionaryVersion", "NSExtensionActivationUsesStrictMatching",
            "NSExtensionActivationSupportsWebPageWithMaxCount", "NSExtensionActivationSupportsWebURLWithMaxCount"
        ]), "Eligibility must remain limited to one supported webpage or URL.")
        let preprocessingName = try XCTUnwrap(attributes["NSExtensionJavaScriptPreprocessingFile"] as? String)
        XCTAssertEqual(preprocessingName, "SafariMedia")
        let hostScript = try XCTUnwrap(Bundle.main.url(forResource: preprocessingName, withExtension: "js"))
        let actionScript = actionURL.appendingPathComponent(preprocessingName + ".js")
        XCTAssertEqual(try Data(contentsOf: actionScript), try Data(contentsOf: hostScript),
                       "Safari and the app must ship the same reviewed scanner.")
        try attach(["fixtureOnly": true, "embeddedActionPresent": true, "dictionaryVersion": 2,
                    "extensionPoint": "com.apple.share-services", "iconSource": "containing-app", "appIconName": "AppIcon",
                    "strictMatching": true, "webPageMaxCount": 1, "webURLMaxCount": 1,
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
    func testPreviewOnlyAndTextOnlySharesDoNotBecomeDownloads() async throws {
        let preview = NSItemProvider()
        preview.registerItem(forTypeIdentifier: UTType.png.identifier) { completion, _, _ in
            XCTFail("An image-only preview must never be loaded as download input.")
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

    private func attach(_ report: [String: Any], name: String) throws {
        let data = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
        print("BROWSER_RUNTIME_REPORT \(name) \(String(decoding: data, as: UTF8.self))")
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
