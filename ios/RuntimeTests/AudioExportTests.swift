import AVFoundation
import XCTest
@testable import DylanDownloader

final class AudioExportTests: XCTestCase {
    @MainActor
    func testSoundCloudOriginalUsesAudioTypeWhenTheServerLeavesOffTheExtension() {
        let file = URL(string: "https://download.sndcdn.com/track")!
        func response(_ mime: String, disposition: String? = nil) -> HTTPURLResponse {
            var headers = ["Content-Type": mime]
            headers["Content-Disposition"] = disposition
            return HTTPURLResponse(url: file, statusCode: 200, httpVersion: nil, headerFields: headers)!
        }
        let attachment = "attachment; filename=track"
        let original = response("audio/mpeg", disposition: attachment)
        XCTAssertEqual(SoundCloudDownloadViewController.originalFilename(original, suggestion: "track", userDownload: false), "track.mp3")
        let wav = response("audio/wav", disposition: "attachment; filename=mix.wav")
        XCTAssertEqual(SoundCloudDownloadViewController.originalFilename(wav, suggestion: "mix.wav", userDownload: false), "mix.wav")
        let playback = response("audio/mpeg")
        XCTAssertNil(SoundCloudDownloadViewController.originalFilename(playback, suggestion: "track", userDownload: false))
        let webpage = response("text/html", disposition: attachment)
        XCTAssertNil(SoundCloudDownloadViewController.originalFilename(webpage, suggestion: "track", userDownload: true))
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
