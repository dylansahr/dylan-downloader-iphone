import XCTest
import UIKit
import UniformTypeIdentifiers
import SwiftUI
import WebKit
@testable import DylanDownloader

final class InstagramPhotoRuntimeTests: XCTestCase {
    @MainActor
    func testSystemPasteKeepsAddLinkSelectedAfterSaving() async throws {
        let source = "https://x.com/fixture/status/123?sig=unchanged%2Bvalue"
        for provider in [NSItemProvider(item: URL(string: source)! as NSURL, typeIdentifier: UTType.url.identifier),
                         NSItemProvider(item: ("Shared link: " + source) as NSString, typeIdentifier: UTType.plainText.identifier)] {
            let pasted = try await SharedBrowserInput.pastedLink(from: [provider])
            XCTAssertEqual(pasted.absoluteString, source)
        }
        let mirror = "https://vxtwitter.com/fixture/status/123?a=fixture%2Bvalue&s=19"
        let sharedMirror = "Post link: " + mirror
        XCTAssertEqual(try SharedBrowserInput.link(inSharedText: sharedMirror)?.absoluteString, mirror)
        let mirrorPaste = try await SharedBrowserInput.pastedLink(from: [
            NSItemProvider(item: sharedMirror as NSString, typeIdentifier: UTType.plainText.identifier)
        ])
        XCTAssertEqual(mirrorPaste.absoluteString, mirror)
        XCTAssertEqual(XPostDiscovery.postID(for: mirrorPaste), "123")
        let generic = "https://media.example.test/picture.avif?sig=unchanged%2Bvalue"
        let pasted = try await SharedBrowserInput.pastedLink(from: [NSItemProvider(item: generic as NSString, typeIdentifier: UTType.plainText.identifier)])
        XCTAssertEqual(pasted.absoluteString, generic)
        let copiedPost = "https://www.instagram.com/p/ExactPost/?fqnt=fixture"
        let both = NSItemProvider()
        both.registerItem(forTypeIdentifier: UTType.url.identifier) { callback, _, _ in
            callback?(URL(string: "https://www.instagram.com/p/OtherPost/")! as NSURL, nil)
        }
        both.registerItem(forTypeIdentifier: UTType.plainText.identifier) { callback, _, _ in callback?(copiedPost as NSString, nil) }
        let copied = try await SharedBrowserInput.pastedLink(from: [both])
        XCTAssertEqual(copied, try MediaDiscovery.inputURL(copiedPost))
        let ambiguous = NSItemProvider(item: (source + " " + generic) as NSString, typeIdentifier: UTType.plainText.identifier)
        do { _ = try await SharedBrowserInput.pastedLink(from: [ambiguous]); XCTFail("Paste must not choose between different links.") }
        catch SharedBrowserInput.InputError.tooManyItems {}
        let fixture = try HLSNativeFixture()
        defer { fixture.cleanup() }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HLSFixtureURLProtocol.self]
        let store = DownloadStore.fixtureStore(directory: fixture.directory.appendingPathComponent("MainTabs"), configuration: configuration)
        defer { store.fixtureClose() }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: ContentView().environmentObject(store))
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKeyAndVisible() }
        func tabs(in view: UIView) -> UITabBar? {
            if let bar = view as? UITabBar { return bar }
            for child in view.subviews { if let bar = tabs(in: child) { return bar } }
            return nil
        }
        let expectedTabs = ["Add link", "Downloads", "Diagnostics"]
        let tabDeadline = Date().addingTimeInterval(30)
        while tabs(in: window)?.items?.count != expectedTabs.count, Date() < tabDeadline {
            window.layoutIfNeeded()
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let bar = try XCTUnwrap(tabs(in: window))
        let mainTabs = bar.items?.map { $0.title ?? "" }
        XCTAssertEqual(mainTabs, expectedTabs)
        XCTAssertEqual(bar.selectedItem?.title, "Add link")
        func pasteControl(in view: UIView) -> UIPasteControl? {
            if let paste = view as? UIPasteControl, paste.accessibilityIdentifier == "MainPasteLink" { return paste }
            for child in view.subviews { if let paste = pasteControl(in: child) { return paste } }
            return nil
        }
        let linkToPaste = "https://on.soundcloud.com/fixture"
        let copiedText = "\u{feff}\u{200e}Team Dark: This Machine\n\(linkToPaste)"
        let packedText = NSItemProvider()
        packedText.registerDataRepresentation(forTypeIdentifier: UTType.utf8PlainText.identifier, visibility: .all) { finish in
            finish(Data(copiedText.utf8), nil)
            return nil
        }
        let packedLink = try await SharedBrowserInput.pastedLink(from: [packedText])
        XCTAssertEqual(packedLink.absoluteString, linkToPaste)
        XCTAssertEqual(try SharedBrowserInput.pastedLink(in: [copiedText]).absoluteString, linkToPaste)
        func hasPastedLink(in view: UIView) -> Bool {
            if (view as? UITextView)?.text == linkToPaste || (view as? UITextField)?.text == linkToPaste { return true }
            return view.subviews.contains { hasPastedLink(in: $0) }
        }
        let control = try XCTUnwrap(pasteControl(in: window))
        let target = try XCTUnwrap(control.target)
        let pasteDeadline = Date().addingTimeInterval(30)
        target.paste?(itemProviders: [packedText])
        while !hasPastedLink(in: window), Date() < pasteDeadline {
            window.layoutIfNeeded()
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(hasPastedLink(in: window), "The system Paste control should fill the link field.")
        XCTAssertNil(window.rootViewController?.presentedViewController, "Pasting a SoundCloud link should not open its download sheet.")
        let png = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 3)).pngData { context in
            UIColor.red.setFill(); context.fill(CGRect(x: 0, y: 0, width: 2, height: 3))
        }
        let remote = URL(string: "https://media.example.test/main-tabs-" + UUID().uuidString + ".png")!
        HLSFixtureURLProtocol.register(.data(png, status: 200, headers: ["Content-Type": "image/png"]), for: remote)
        let photo = MediaCandidate(url: remote, title: "Fixture picture", kind: .image)
        let gif = MediaCandidate(url: remote.deletingPathExtension().appendingPathExtension("gif"), title: "Fixture GIF", kind: .image)
        let video = MediaCandidate(url: remote.deletingPathExtension().appendingPathExtension("mp4"), title: "Fixture video", kind: .video)
        XCTAssertTrue(store.offersBackgroundDownload(for: [photo]))
        XCTAssertTrue(store.offersBackgroundDownload(for: [gif]))
        XCTAssertTrue(store.offersBackgroundDownload(for: [video]))
        XCTAssertTrue(store.offersBackgroundDownload(for: [photo, video, gif]))
        XCTAssertFalse(store.offersBackgroundDownload(for: []))
        let saveDeadline = Date().addingTimeInterval(30)
        store.enqueue(photo)
        while store.items.first?.savedToPhotos != true, store.items.first?.status != .failed, Date() < saveDeadline {
            store.resumePhotosSaves()
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(store.items.first?.savedToPhotos, true, store.items.first?.error ?? "Photos save did not finish")
        XCTAssertEqual(bar.selectedItem?.title, "Add link")
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String, "Kimiko’s\u{2002}Downloader")
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "CFBundleSpokenName") as? String, "Kimiko’s Downloader")
        report("app-paste-and-navigation", ["pasteUsesDeliveredProviders": true, "pasteMatchesVisibleCopiedText": true, "mainTabs": mainTabs ?? [],
            "pasteFillsFieldWithoutOpeningDownload": true, "addTabKeptAfterSave": true,
            "pastedSoundCloudTextRepresentation": true,
            "localizedVisibleSpacePackaged": true, "physicalHomeScreenAppearanceTested": false])
    }

    @MainActor
    func testSafariSnapshotChoosesFullPortraitInsteadOfInstagramSquarePreview() async throws {
        let page = URL(string: "https://www.instagram.com/fixture_user/p/ExactPost/")!
        let full = "https://scontent-fixture.cdninstagram.com/v/full.webp?sig=preserved%2Bvalue"
        let audio = "https://scontent-fixture.fbcdn.net/soundtrack.mp4?sig=preserved%2Bvalue"
        let variants: [[String: Any]] = [["url": full], ["url": full + "&stp=dst-jpg_s640x640"]]
        let post: [String: Any] = ["code": "ExactPost", "media_type": 1,
            "original_width": 1440, "original_height": 1920,
            "caption": "This unrelated text must not leave the page.",
            "image_versions2": ["candidates": variants],
            "music_metadata": ["music_info": [
                "music_asset_info": ["progressive_download_url": audio, "title": "This unrelated text must not leave the page."],
                "music_consumption_info": ["audio_asset_start_time_in_ms": 2_000, "overlap_duration_in_ms": 5_000]
            ]]]
        let metadata: [String: Any] = ["data": ["post": post]]
        let json = String(decoding: try JSONSerialization.data(withJSONObject: metadata), as: UTF8.self)
        let html = """
        <html><head><meta http-equiv='Content-Security-Policy' content="default-src 'none'">
        <meta property='og:image' content='\(full)&amp;stp=c0.240.1440.1440a_dst-jpg_s640x640'>
        <script type='application/json'>\(json)</script></head><body>Controlled photo post</body></html>
        """
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 393, height: 700), configuration: config)
        defer { web.stopLoading() }
        web.loadHTMLString(html, baseURL: page)
        let deadline = Date().addingTimeInterval(10)
        while (web.isLoading || web.url == nil), Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        let raw = try await web.evaluateJavaScript(PageMediaDiscovery.script())
        let payload = try XCTUnwrap(raw as? [String: Any])
        let result = try PageMediaDiscovery.parse(payload)
        XCTAssertEqual(result.candidates.count, 1)
        XCTAssertEqual(result.candidates.first?.url.absoluteString, full)
        XCTAssertEqual(result.candidates.first?.quality?.width, 1440)
        XCTAssertEqual(result.candidates.first?.quality?.height, 1920)
        let music = try XCTUnwrap(result.candidates.first?.instagramMusicVideo?.instagramPostMusic)
        XCTAssertEqual(music.url.absoluteString, audio)
        XCTAssertEqual(music.startMilliseconds, 2_000)
        XCTAssertEqual(music.durationMilliseconds, 5_000)
        let encoded = String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
        XCTAssertFalse(encoded.contains("This unrelated text"))
        report("instagram-full-frame-safari", ["width": 1440, "height": 1920,
            "squarePreviewRejected": true, "signedURLUnchanged": true, "nonMediaTextOmitted": true])
    }

    private func report(_ label: String, _ fields: [String: Any]) {
        var fields = fields; fields["fixtureOnly"] = true
        let data = try! JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
        print("BROWSER_RUNTIME_REPORT " + label + " " + String(decoding: data, as: UTF8.self))
    }

    @MainActor
    func testReelSnapshotFindsScopedPolarisVideoMetadataBeforePlayback() async throws {
        let page = URL(string: "https://www.instagram.com/reel/DfxY5MAhjYE/")!
        let signed = "https://scontent-fixture.cdninstagram.com/reel.mp4?sig=unchanged%2Bvalue"
        let video: [String: Any] = ["code": "DfxY5MAhjYE", "media_type": 2,
            "video_versions": [["url": signed]],
            "image_versions2": ["candidates": [["url": "https://scontent-fixture.cdninstagram.com/cover.jpg"]]]]
        let root: [String: Any] = ["data": ["xig_polaris_media": ["code": "DfxY5MAhjYE", "if_not_gated_logged_out": video]]]
        let json = String(decoding: try JSONSerialization.data(withJSONObject: root), as: UTF8.self)
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 393, height: 700))
        defer { web.stopLoading() }
        web.loadHTMLString("<html><head><meta http-equiv='Content-Security-Policy' content=\"default-src 'none'\"><script type='application/json'>\(json)</script></head><body>CONTROLLED REEL FIXTURE</body></html>", baseURL: page)
        let deadline = Date().addingTimeInterval(45)
        while (web.isLoading || web.url == nil), Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertFalse(web.isLoading)
        let raw = try await web.evaluateJavaScript(PageMediaDiscovery.script())
        let payload = try XCTUnwrap(raw as? [String: Any])
        let found = try PageMediaDiscovery.parse(payload)
        XCTAssertEqual(found.mode, .instagramReel)
        XCTAssertEqual(found.candidates.count, 1)
        XCTAssertEqual(found.candidates.first?.url.absoluteString, signed)
        XCTAssertEqual(found.candidates.first?.kind, .video)
        report("instagram-reel-metadata", ["exactReelMatched": true, "videoBeforePlayback": true,
            "coverIgnored": true, "signedURLUnchanged": true])
    }

    @MainActor
    func testStorySafariSnapshotPreservesOnlyTheExactVideo() async throws {
        let story = "4000000000000000123"
        let page = URL(string: "https://www.instagram.com/stories/fixture_user/\(story)/")!
        let signed = "https://scontent-fixture.cdninstagram.com/story.mp4?sig=unchanged%2Bvalue"
        let adjacent = "https://scontent-fixture.cdninstagram.com/adjacent.mp4"
        let html = """
        <html><head><meta http-equiv='Content-Security-Policy' content="default-src 'none'">
        <script type='application/json'>
        {"reels_media":[{"items":[
          {"id":"4000000000000000124_10","media_type":2,"video_url":"\(adjacent)"},
          {"id":"\(story)_10","pk":"\(story)","media_type":2,"user":{"username":"fixture_user"},
           "video_versions":[{"url":"\(signed)","width":720,"height":1280}],"caption":"Fixture caption stays on page"}
        ]}]}
        </script></head><body>
        <video data-story-id="4000000000000000124" src="\(adjacent)"></video>
        <video src="\(adjacent)"></video>
        </body></html>
        """
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 393, height: 700), configuration: config)
        defer { web.stopLoading() }
        web.loadHTMLString(html, baseURL: page)
        let deadline = Date().addingTimeInterval(15)
        while (web.isLoading || web.url == nil), Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertFalse(web.isLoading)
        let raw = try await web.evaluateJavaScript(PageMediaDiscovery.script())
        let payload = try XCTUnwrap(raw as? [String: Any])
        let result = try PageMediaDiscovery.parse(payload)
        XCTAssertEqual(result.mode, .instagramStory)
        XCTAssertEqual(result.candidates.count, 1)
        XCTAssertEqual(result.candidates.first?.kind, .video)
        XCTAssertEqual(result.candidates.first?.url.absoluteString, signed)
        let serialized = String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
        XCTAssertFalse(serialized.contains("Fixture caption"))
        XCTAssertFalse(serialized.contains(adjacent))
        report("instagram-story-safari", ["exactStoryMatched": true, "adjacentVideosExcluded": true,
            "signedURLUnchanged": true, "nonMediaTextOmitted": true])
    }
}
