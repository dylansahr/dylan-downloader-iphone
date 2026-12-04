import AVFoundation
import UIKit
import WebKit
import XCTest
@testable import DylanDownloader

final class AudioExportTests: XCTestCase {
    @MainActor
    func testSoundCloudObservesTheSelectedPlayersResponseWithoutAMediaElement() async throws {
        let page = URL(string: "https://soundcloud.com/artist/track")!
        let stream = "https://playback.media-streaming.soundcloud.cloud/track/aac_160k/playlist.m3u8?Policy=f%2B1"
        let configuration = SoundCloudDownloadViewController.playerConfiguration()
        let scripts = configuration.userContentController.userScripts
        configuration.userContentController.removeAllUserScripts()
        configuration.userContentController.addUserScript(WKUserScript(source: """
            window.fetch = async () => new Response(JSON.stringify({url: "\(stream)"}), {
                headers: {'Content-Type': 'application/json'}
            });
            """, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        for script in scripts { configuration.userContentController.addUserScript(script) }
        let browser = WKWebView(frame: .zero, configuration: configuration)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        controller.view = browser
        window.frame = scene.coordinateSpace.bounds
        window.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.normal.rawValue + 1)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        defer {
            browser.stopLoading()
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }
        browser.loadHTMLString("""
            <html><body><script>
              window.__sc_hydration = [{hydratable:'sound',data:{id:42,permalink_url:'\(page)',
                sharing:'public',streamable:true,policy:'ALLOW',duration:262000}}];
              window.fetch('https://api-v2.soundcloud.com/media/soundcloud:tracks:42/example/stream/hls');
            </script></body></html>
            """, baseURL: page)
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            if let data = await SoundCloudDownloadViewController.evaluate("window.kimikoSoundCloudPlayback?.()",
                in: browser) as? [String: Any],
               let source = SoundCloudDownloadViewController.playbackSource(data, page: page, trackPage: nil) {
                XCTAssertEqual(source.url.absoluteString, stream)
                XCTAssertEqual(source.duration, 262)
                XCTAssertNil(data["playingDuration"] as? Double)
                let different = URL(string: "https://soundcloud.com/artist/other")!
                XCTAssertNil(SoundCloudDownloadViewController.playbackSource(data, page: different, trackPage: nil))
                return
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("WebKit did not report the exact track's playback URL.")
    }

    func testAudioFormatsProduceTheirOwnContainersAndOriginalIsByteIdentical() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DylanAudioFixture-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = folder.appendingPathComponent("tone.wav")
        try makeTone(at: original)
        let bytes = try Data(contentsOf: original)
        var extensions: [String] = []
        for format in AudioExportFormat.allCases {
            let result = try await AudioExport.export(original, format: format, title: "Fixture tone", artist: "Kimiko fixture",
                                                      cover: nil, includeArtwork: false, temporaryDirectory: folder)
            defer { try? FileManager.default.removeItem(at: result.directory) }
            XCTAssertEqual(result.files.count, 1, format.rawValue)
            let file = try XCTUnwrap(result.files.first)
            let data = try Data(contentsOf: file)
            extensions.append(file.pathExtension)
            XCTAssertGreaterThan(data.count, 40, format.rawValue)
            XCTAssertEqual(file.pathExtension, format == .original ? "wav" : format.extensionName)
            switch format {
            case .original: XCTAssertEqual(data, bytes)
            case .mp3: XCTAssertEqual(data.prefix(3), Data("ID3".utf8))
            case .ogg: XCTAssertEqual(data.prefix(4), Data("OggS".utf8))
            case .flac: XCTAssertEqual(data.prefix(4), Data("fLaC".utf8))
            case .wav: XCTAssertEqual(data.prefix(4), Data("RIFF".utf8))
            case .aiff: XCTAssertEqual(data.prefix(4), Data("FORM".utf8))
            case .aac, .alac:
                XCTAssertEqual(data.dropFirst(4).prefix(4), Data("ftyp".utf8))
                let asset = AVURLAsset(url: file)
                let tracks = try await asset.loadTracks(withMediaType: .audio)
                XCTAssertEqual(tracks.count, 1)
            }
        }
        let evidence = try JSONSerialization.data(withJSONObject: [
            "fixtureOnly": true, "originalBytesUnchanged": true,
            "formats": extensions, "allContainersVerified": true
        ], options: [.sortedKeys])
        print("BROWSER_RUNTIME_REPORT audio-format-export " + String(decoding: evidence, as: UTF8.self))
    }

    @MainActor
    func testSoundCloudAssemblesTheSelectedTracksCompletePublicAAC() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("KimikoAAC-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let page = URL(string: "https://soundcloud.com/artist/track")!
        let url = URL(string: "https://playback.media-streaming.soundcloud.cloud/track/aac_160k/playlist.m3u8?Policy=f%2B1")!
        let metadata: [String: Any] = ["page": page.absoluteString, "activeTrack": page.absoluteString,
            "playing": true, "playingDuration": 0.768, "resources": [url.absoluteString]]
        let expected = SoundCloudTrack.Page(url: page, title: nil, cover: nil, trackID: "42", playbackDuration: 0.768)
        let source = try XCTUnwrap(SoundCloudDownloadViewController.playbackSource(metadata, page: page, trackPage: expected))
        XCTAssertEqual(source.url, url)
        let longer = SoundCloudTrack.Page(url: page, title: nil, cover: nil, trackID: "42", playbackDuration: 100)
        XCTAssertNil(SoundCloudDownloadViewController.playbackSource(metadata, page: page, trackPage: longer))
        let other = URL(string: "https://soundcloud.com/artist/other")!
        XCTAssertNil(SoundCloudDownloadViewController.playbackSource(metadata, page: other, trackPage: expected))

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SoundCloudAACFixtureProtocol.self]
        let file = try await HLSVideoDownload.downloadSoundCloudAudio(source.url, expectedDuration: source.duration,
            directory: folder, configuration: configuration)
        XCTAssertEqual(file.pathExtension, "aac")
        let segment = SoundCloudAACFixtureProtocol.aac
        XCTAssertEqual(try Data(contentsOf: file), segment + segment)
        let asset = AVURLAsset(url: file)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(tracks.count, 1)
        do {
            _ = try await HLSVideoDownload.downloadSoundCloudAudio(source.url, expectedDuration: 60,
                directory: folder, configuration: configuration)
            XCTFail("A preview must not be saved as a full track.")
        } catch HLSVideoDownloadError.incompleteMediaAtStage(let stage) {
            XCTAssertEqual(stage, "SoundCloud playlist duration")
        }
    }

    private func makeTone(at file: URL) throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100))
        pcm.frameLength = pcm.frameCapacity
        let samples = try XCTUnwrap(pcm.floatChannelData?[0])
        for frame in 0..<Int(pcm.frameLength) { samples[frame] = 0.3 * sin(Float(frame) * 2 * .pi * 440 / 44_100) }
        let output = try AVAudioFile(forWriting: file, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false
        ])
        try output.write(from: pcm)
    }
}

private final class SoundCloudAACFixtureProtocol: URLProtocol {
    // Locally generated 480 Hz tone with six intact ADTS frames at 16 kHz.
    static let aac = Data(base64Encoded: "//FgQB2//N4CAExhdmM2MS4xOS4xMDEAAkCjWqisskrrunv37eWolTEkSTlESBpLRuktG9rdq95es81dw91dwz1TNPUzN0w09TNtYjl7dLahOg5Fv+lcfgw7zG5phdWxdVXLVVluU7WsbirjZqzPVmxTtanY5q/NX5S2fWz62Uqu3ww0YaMPDtx1YyTSTSTPM8ztJNI0jSTSTPM80k0k0jSNIzs7OzzSNI0jSTSTPM8ztJNJNJNJNJNFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFw//FgQBs//AESmNnaYXZdQy1l1CTi8Wf/Sf8641d61r5//u6/87F61rx//d1/7aF61rx/6ev+vkl6vQ3/Adjw2jAwMDCxbPe33pvi2d7T8NdI6OqMDQdw7r23CcB0q3hUdo3GJpMsJlBSCAdH0eo+jKKPpzsFFH0+iR9KKPp9OcAa6KPp9PMAa16i+u4MO+ZMC2u7dz7TguG6N/atZaEUqi0mh1Opi0oNelBr0soMSvPLKDA155ZZQYGJXndFLKDAwNefPL3epcw38JqueVy8qiiiiiiiiiiijv/xYEAV//wA/vGoJDszDKaDf61Xmp/6f49vf9Zl1dxckkkXKuwTZ12L774zDP7+50pExO6MqetrMWLQ6OQOVABq864uxamvXtnU06kAn///Pkwc2xxxxY2f39yyfGYZ/eEZPjMHfeEZPhsZ/eEZPhsZ/eEZPhsZ/eEZPhsZ/eEZPhsZ/cg/8GGf3hD/w2M/vCMnxrGf3AOFLf2grLxBTTjQUE9YUFLcaCqcKbdxoLz/8WBAE5/8AOYxkJA5FA0gYkCZHid+Z6//5f5/+2p44nPtf6V/n9P31/H+P0/n+9f9f/hxQCdMzTJPuU0z71+9x1mj0D959tP1r6T1AdPQV96v4r96/efefeXNNNNNNNM+C5pppppnexTvNNNM7vuc000wSEhIS+Tu4SEhISEvG7uEhISEhIT38AAxAkJCQkrdCXtABkAEu6AMAcD/8WBAEt/8AOwxiJZWEUTEgTI5rfTx//S/7/6ealzv4v+OP5/4/63+n8/x/j/Wf9f+m+MH0+jz1MDzzJmyZvT29TlkzM8Ia9zqZv7nMAL7by5232vPPIeeeeeeeeBw888888AdQDzzzwAY88899Pp9OcOAD6fT6fT6BYA+n0+n0+n0n3ABhBISEhISEpX+AAZwBLugCof/8WBAE7/8ATAxmSU0O96yqr5+q1d3EiREiREBjhjgzs7OzmRkZGRkZGTVnauNtJHPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPOGBgYGBgYGBgYGBha8GBgYGBgYGBgYGBgYGBgYGBgYGBgYGBgYGBgYGBgYGBgYGBgYGBgYGBgYGBnA")!

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        XCTAssertEqual(url.host, "playback.media-streaming.soundcloud.cloud")
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        let data: Data
        let type: String
        if url.pathExtension == "m3u8" {
            XCTAssertTrue(url.absoluteString.hasSuffix("?Policy=f%2B1"))
            type = "application/vnd.apple.mpegurl"
            data = Data("""
            #EXTM3U
            #EXT-X-TARGETDURATION:1
            #EXTINF:0.384,
            first.aac?Signature=keep%2B1
            #EXTINF:0.384,
            second.aac?Signature=keep%2B1
            #EXT-X-ENDLIST
            """.utf8)
        } else {
            XCTAssertTrue(url.absoluteString.hasSuffix("?Signature=keep%2B1"))
            type = "audio/aac"
            data = Data([0x49, 0x44, 0x33, 4, 0, 0, 0, 0, 0, 0]) + Self.aac
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
            headerFields: ["Content-Type": type, "Content-Length": String(data.count)])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
