import XCTest
import AVFoundation
import AudioToolbox
import CryptoKit
@testable import DylanDownloader

/// Synthetic H.264 color bars and a 440 Hz AAC tone. No website, account,
/// signed user link, or third-party video is requested by these tests.
final class HLSVideoDownloadTests: XCTestCase {
    func testMasterVODKeepsBestVideoSamplesAndSeparateAudio() async throws {
        let fixture = try HLSNativeFixture()
        defer { fixture.cleanup() }
        let output = try await fixture.download()
        let asset = AVURLAsset(url: output)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(videoTracks.count, 1)
        XCTAssertEqual(audioTracks.count, 1, "The separately advertised AAC track must not be dropped.")
        let video = try XCTUnwrap(videoTracks.first)
        let size = try await video.load(.naturalSize)
        XCTAssertEqual(size.width, 160)
        XCTAssertEqual(size.height, 90)
        let duration = CMTimeGetSeconds(try await asset.load(.duration))
        XCTAssertEqual(duration, 2.026667, accuracy: 0.12)

        let original = try fixture.originalVideo()
        let inputSamples = try await compressedVideoSamples(at: original)
        let outputSamples = try await compressedVideoSamples(at: output)
        XCTAssertEqual(inputSamples.count, 24)
        XCTAssertEqual(outputSamples.count, inputSamples.count)
        XCTAssertEqual(outputSamples.hash, inputSamples.hash,
                       "Passthrough must preserve every compressed video sample, not re-encode it.")
        XCTAssertEqual(outputSamples.codec, inputSamples.codec)
        let audio = try XCTUnwrap(audioTracks.first)
        let descriptions = try await audio.load(.formatDescriptions)
        XCTAssertEqual(descriptions.first.map { CMFormatDescriptionGetMediaSubType($0) }, kAudioFormatMPEG4AAC)

        let requests = HLSFixtureURLProtocol.requests(for: fixture.identifier)
        XCTAssertFalse(requests.contains { $0.url?.lastPathComponent == "low.m3u8" },
                       "The best explicitly advertised rendition should be chosen.")
        XCTAssertTrue(requests.contains { $0.url?.absoluteString == fixture.videoURL.absoluteString },
                      "The signed playlist query must survive unchanged.")
        XCTAssertTrue(requests.contains { $0.url?.lastPathComponent == "audio-2.m4s" },
                      "Every advertised audio segment, including the tail, must be fetched.")
        for request in requests {
            XCTAssertEqual(request.value(forHTTPHeaderField: "Referer"), "https://x.com/")
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path).sorted(),
                       [output.lastPathComponent], "Only the completed MP4 should remain after assembly.")
        let report: [String: Any] = [
            "fixtureOnly": true, "videoTracks": videoTracks.count, "audioTracks": audioTracks.count,
            "width": Int(size.width), "height": Int(size.height), "duration": duration,
            "inputVideoSamples": inputSamples.count, "outputVideoSamples": outputSamples.count,
            "inputEmptyMarkers": inputSamples.markers, "outputEmptyMarkers": outputSamples.markers,
            "inputVideoSampleSHA256": inputSamples.hash, "outputVideoSampleSHA256": outputSamples.hash,
            "videoSamplesUnchanged": inputSamples.hash == outputSamples.hash,
            "highestAdvertisedVariantSelected": !requests.contains { $0.url?.lastPathComponent == "low.m3u8" },
            "allRequestsCredentialFree": requests.allSatisfy {
                $0.value(forHTTPHeaderField: "Cookie") == nil && $0.value(forHTTPHeaderField: "Authorization") == nil
            }
        ]
        let data = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
        print("BROWSER_RUNTIME_REPORT hls-vod-passthrough " + String(decoding: data, as: UTF8.self))
    }

    func testMissingLastVideoSegmentNeverReturnsPartialMovie() async throws {
        let fixture = try HLSNativeFixture()
        defer { fixture.cleanup() }
        HLSFixtureURLProtocol.register(.data(Data("missing".utf8), status: 404, headers: [:]),
                                       for: fixture.url("video-1.m4s"))
        do {
            _ = try await fixture.download()
            XCTFail("A missing segment must fail the whole transfer.")
        } catch {
            guard case DownloaderError.httpStatus(404) = error else { XCTFail("Unexpected error: \(error)"); return }
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path).isEmpty)
    }

    func testTruncatedFragmentNeverReturnsPartialMovie() async throws {
        let fixture = try HLSNativeFixture()
        defer { fixture.cleanup() }
        let complete = try XCTUnwrap(HLSFixtureMedia.data("video-1.m4s"))
        let partial = complete.prefix(complete.count - 17)
        HLSFixtureURLProtocol.register(.data(Data(partial), status: 200,
                                            headers: ["Content-Type": "video/mp4"]),
                                       for: fixture.url("video-1.m4s"))
        do {
            _ = try await fixture.download()
            XCTFail("A truncated ISO-BMFF box must fail the whole transfer.")
        } catch {
            guard case HLSVideoDownloadError.invalidFragment = error else { XCTFail("Unexpected error: \(error)"); return }
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path).isEmpty)
    }

    func testBareVideoOnlyMediaPlaylistDoesNotSilentlyLoseUnknownAudio() async throws {
        let fixture = try HLSNativeFixture()
        defer { fixture.cleanup() }
        do {
            _ = try await fixture.download(url: fixture.videoURL)
            XCTFail("A bare video-only child does not prove the original post is silent.")
        } catch {
            guard case HLSVideoDownloadError.audioNotExposed = error else { XCTFail("Unexpected error: \(error)"); return }
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path).isEmpty)
    }

    func testAdvertisedButMissingAudioCannotBecomeSilentSuccess() async throws {
        let fixture = try HLSNativeFixture()
        defer { fixture.cleanup() }
        let noAudio = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=150000,RESOLUTION=160x90,CODECS="avc1.42c00b,mp4a.40.2"
        video.m3u8?sig=fixture%2Bsignature
        """
        HLSFixtureURLProtocol.register(.data(Data(noAudio.utf8), status: 200, headers: [:]), for: fixture.masterURL)
        do {
            _ = try await fixture.download()
            XCTFail("An audio codec advertisement must be fulfilled.")
        } catch {
            guard case HLSVideoDownloadError.missingAudio = error else { XCTFail("Unexpected error: \(error)"); return }
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path).isEmpty)
    }

    func testCancellationStopsNetworkAndRemovesTemporaryFiles() async throws {
        let fixture = try HLSNativeFixture()
        defer { fixture.cleanup() }
        let started = expectation(description: "A segment request is waiting for data")
        HLSFixtureURLProtocol.register(.stall(started), for: fixture.url("video-0.m4s"))
        let task = Task { try await fixture.download() }
        await fulfillment(of: [started], timeout: 5)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Cancellation must not return a file.")
        } catch {
            XCTAssertTrue(error is CancellationError || (error as NSError).code == NSURLErrorCancelled)
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path).isEmpty)
    }

    func testRedirectOutsideVideoCDNNeverRequestsTarget() async throws {
        let fixture = try HLSNativeFixture()
        defer { fixture.cleanup() }
        let forbidden = URL(string: "https://untrusted.example/\(fixture.identifier)/segment.m4s")!
        HLSFixtureURLProtocol.register(.redirect(forbidden), for: fixture.url("video-0.m4s"))
        do {
            _ = try await fixture.download()
            XCTFail("A segment redirect cannot escape the trusted video hosts.")
        } catch {
            guard case HLSVideoDownloadError.redirectRejected = error else { XCTFail("Unexpected error: \(error)"); return }
        }
        XCTAssertFalse(HLSFixtureURLProtocol.requests(for: fixture.identifier).contains { $0.url == forbidden })
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path).isEmpty)
    }

    func testTransportStreamWithoutMP4InitializationIsNotMislabeledMP4() async throws {
        let fixture = try HLSNativeFixture()
        defer { fixture.cleanup() }
        let playlist = """
        #EXTM3U
        #EXT-X-TARGETDURATION:2
        #EXTINF:2,
        unsupported.ts
        #EXT-X-ENDLIST
        """
        HLSFixtureURLProtocol.register(.data(Data(playlist.utf8), status: 200, headers: [:]), for: fixture.masterURL)
        do {
            _ = try await fixture.download()
            XCTFail("Unsupported MPEG-TS must not be saved under an MP4 name.")
        } catch {
            guard case HLSVideoDownloadError.unsupportedContainer = error else { XCTFail("Unexpected error: \(error)"); return }
        }
        XCTAssertFalse(HLSFixtureURLProtocol.requests(for: fixture.identifier).contains { $0.url?.pathExtension == "ts" })
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path).isEmpty)
    }

    func testByteRangesAssembleEveryRequiredByteWithoutWholeFileFallback() async throws {
        let fixture = try HLSNativeFixture()
        defer { fixture.cleanup() }
        let initialization = try XCTUnwrap(HLSFixtureMedia.data("video-init.mp4"))
        let first = try XCTUnwrap(HLSFixtureMedia.data("video-0.m4s"))
        let second = try XCTUnwrap(HLSFixtureMedia.data("video-1.m4s"))
        let combined = initialization + first + second
        let playlist = """
        #EXTM3U
        #EXT-X-TARGETDURATION:1
        #EXT-X-MAP:URI="combined.mp4",BYTERANGE="\(initialization.count)@0"
        #EXTINF:1,
        #EXT-X-BYTERANGE:\(first.count)@\(initialization.count)
        combined.mp4
        #EXTINF:1,
        #EXT-X-BYTERANGE:\(second.count)
        combined.mp4
        #EXT-X-ENDLIST
        """
        HLSFixtureURLProtocol.register(.data(Data(playlist.utf8), status: 200, headers: [:]), for: fixture.videoURL)
        HLSFixtureURLProtocol.register(.ranged(combined), for: fixture.url("combined.mp4"))
        let output = try await fixture.download()
        let actual = try await compressedVideoSamples(at: output)
        let original = try await compressedVideoSamples(at: fixture.originalVideo())
        XCTAssertEqual(actual.hash, original.hash)
        let requests = HLSFixtureURLProtocol.requests(for: fixture.identifier).filter { $0.url?.lastPathComponent == "combined.mp4" }
        XCTAssertEqual(requests.map { $0.value(forHTTPHeaderField: "Range") ?? "" }, [
            "bytes=0-\(initialization.count - 1)",
            "bytes=\(initialization.count)-\(initialization.count + first.count - 1)",
            "bytes=\(initialization.count + first.count)-\(combined.count - 1)"
        ])
    }

    private func compressedVideoSamples(at url: URL) async throws -> (hash: String, count: Int, codec: FourCharCode, markers: Int) {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let descriptions = try await track.load(.formatDescriptions)
        let codec = CMFormatDescriptionGetMediaSubType(try XCTUnwrap(descriptions.first))
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var hash = SHA256()
        var count = 0
        var markers = 0
        while let sample = output.copyNextSampleBuffer() {
            _ = try XCTUnwrap(CMSampleBufferIsValid(sample) ? sample : nil,
                             "The native reader must not return an invalid sample buffer.")
            let sampleCount = CMSampleBufferGetNumSamples(sample)
            let sampleBytes = CMSampleBufferGetTotalSampleSize(sample)
            let initialBlock = CMSampleBufferGetDataBuffer(sample)
            // AVAssetReader also emits marker-only CMSampleBuffers (for
            // example empty edits or the end of a preceding sample). Apple
            // documents that these contain no media bytes or image buffer.
            // They are not video frames and must not enter the frame digest.
            if sampleCount == 0, sampleBytes == 0, CMSampleBufferGetImageBuffer(sample) == nil,
               initialBlock.map({ CMBlockBufferGetDataLength($0) == 0 }) ?? true {
                XCTAssertTrue(CMSampleBufferDataIsReady(sample), "A valid marker is data-ready despite having no payload.")
                markers += 1
                continue
            }
            if !CMSampleBufferDataIsReady(sample) {
                XCTAssertEqual(CMSampleBufferMakeDataReady(sample), noErr,
                               "A real compressed sample must become data-ready before hashing.")
            }
            XCTAssertTrue(CMSampleBufferDataIsReady(sample))
            XCTAssertGreaterThan(sampleCount, 0)
            XCTAssertGreaterThan(CMSampleBufferGetTotalSampleSize(sample), 0)
            XCTAssertNil(CMSampleBufferGetImageBuffer(sample), "This reader must return compressed bytes, not decoded frames.")
            let block = try XCTUnwrap(CMSampleBufferGetDataBuffer(sample),
                                     "Every real media sample must contain compressed bytes; only validated zero-sample markers may be skipped.")
            let size = CMBlockBufferGetDataLength(block)
            XCTAssertEqual(size, CMSampleBufferGetTotalSampleSize(sample))
            XCTAssertGreaterThan(size, 0)
            var data = Data(count: size)
            let status = data.withUnsafeMutableBytes { storage in
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: size, destination: storage.baseAddress!)
            }
            XCTAssertEqual(status, kCMBlockBufferNoErr)
            hash.update(data: data)
            count += sampleCount
        }
        XCTAssertEqual(reader.status, .completed)
        return (hash.finalize().map { String(format: "%02x", $0) }.joined(), count, codec, markers)
    }
}

// Shared only inside the native test target for HLS and Photos roundtrips.
final class HLSNativeFixture: @unchecked Sendable {
    let identifier = UUID().uuidString
    let directory: URL
    var base: URL { URL(string: "https://video.twimg.com/fixture/\(identifier)/")! }
    var masterURL: URL { url("master.m3u8") }
    var videoURL: URL { url("video.m3u8?sig=fixture%2Bsignature") }

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("DylanHLSFixture-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let master = """
        #EXTM3U
        #EXT-X-VERSION:7
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio",NAME="Tone",DEFAULT=YES,AUTOSELECT=YES,URI="audio.m3u8"
        #EXT-X-STREAM-INF:BANDWIDTH=50000,RESOLUTION=80x46,CODECS="avc1.42c00b,mp4a.40.2",AUDIO="audio"
        low.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=150000,RESOLUTION=160x90,CODECS="avc1.42c00b,mp4a.40.2",AUDIO="audio"
        video.m3u8?sig=fixture%2Bsignature
        """
        HLSFixtureURLProtocol.register(.data(Data(master.utf8), status: 200,
                                            headers: ["Content-Type": "application/vnd.apple.mpegurl"]), for: masterURL)
        for name in HLSFixtureMedia.names {
            guard let data = HLSFixtureMedia.data(name) else { throw HLSVideoDownloadError.invalidFragment }
            let target = name == "video.m3u8" ? videoURL : url(name)
            HLSFixtureURLProtocol.register(.data(data, status: 200, headers: [
                "Content-Type": name.hasSuffix("m3u8") ? "application/vnd.apple.mpegurl" : "video/mp4"
            ]), for: target)
        }
    }

    func url(_ name: String) -> URL { URL(string: name, relativeTo: base)!.absoluteURL }

    func download(url: URL? = nil) async throws -> URL {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HLSFixtureURLProtocol.self]
        let candidate = MediaCandidate(url: url ?? masterURL, title: "Synthetic video", kind: .stream,
                                       sourcePageURL: URL(string: "https://x.com/fixture/status/123456789?private=not-forwarded"),
                                       mimeType: "application/vnd.apple.mpegurl")
        return try await HLSVideoDownload.download(candidate: candidate, directory: directory,
                                                   progress: { _, _ in }, configuration: configuration)
    }

    func originalVideo() throws -> URL {
        // Keep the comparison input outside the engine's output directory so
        // cleanup assertions distinguish only the completed user-facing file.
        let path = directory.deletingLastPathComponent().appendingPathComponent(identifier + "-source.mp4")
        var data = Data()
        for name in ["video-init.mp4", "video-0.m4s", "video-1.m4s"] {
            data.append(try XCTUnwrap(HLSFixtureMedia.data(name)))
        }
        try data.write(to: path)
        return path
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.removeItem(at: directory.deletingLastPathComponent().appendingPathComponent(identifier + "-source.mp4"))
        HLSFixtureURLProtocol.remove(identifier: identifier)
    }
}

private final class HLSFixtureURLProtocol: URLProtocol {
    enum Response {
        case data(Data, status: Int, headers: [String: String])
        case ranged(Data)
        case redirect(URL)
        case stall(XCTestExpectation)
    }
    private static let lock = NSLock()
    private static var routes: [String: Response] = [:]
    private static var recorded: [URLRequest] = []

    static func register(_ response: Response, for url: URL) {
        lock.lock(); defer { lock.unlock() }
        routes[url.absoluteString] = response
    }

    static func requests(for identifier: String) -> [URLRequest] {
        lock.lock(); defer { lock.unlock() }
        return recorded.filter { $0.url?.absoluteString.contains(identifier) == true }
    }

    static func remove(identifier: String) {
        lock.lock(); defer { lock.unlock() }
        routes = routes.filter { !$0.key.contains(identifier) }
        recorded.removeAll { $0.url?.absoluteString.contains(identifier) == true }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock()
        Self.recorded.append(request)
        let route = request.url.flatMap { Self.routes[$0.absoluteString] }
        Self.lock.unlock()
        guard let url = request.url, let route else {
            client?.urlProtocol(self, didFailWithError: URLError(.fileDoesNotExist))
            return
        }
        switch route {
        case .ranged(let data):
            guard let raw = request.value(forHTTPHeaderField: "Range"), raw.hasPrefix("bytes="),
                  let separator = raw.dropFirst(6).firstIndex(of: "-"),
                  let start = Int(raw[raw.index(raw.startIndex, offsetBy: 6)..<separator]),
                  let end = Int(raw[raw.index(after: separator)...]), start >= 0, end >= start, end < data.count else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            let content = data.subdata(in: start..<(end + 1))
            let headers = ["Content-Type": "video/mp4", "Content-Length": String(content.count),
                           "Content-Range": "bytes \(start)-\(end)/\(data.count)"]
            let response = HTTPURLResponse(url: url, statusCode: 206, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: content)
            client?.urlProtocolDidFinishLoading(self)
        case .data(let data, let status, var headers):
            if headers["Content-Length"] == nil { headers["Content-Length"] = String(data.count) }
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            // Deliver multiple chunks to exercise incremental writing, rather
            // than only a one-callback happy path.
            var offset = 0
            while offset < data.count {
                let end = min(offset + 4096, data.count)
                client?.urlProtocol(self, didLoad: data.subdata(in: offset..<end))
                offset = end
            }
            client?.urlProtocolDidFinishLoading(self)
        case .redirect(let target):
            let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": target.absoluteString])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
        case .stall(let started):
            started.fulfill()
        }
    }
    override func stopLoading() {}
}

// Generated locally with ffmpeg from testsrc2 and a 440 Hz sine wave.
// H.264 baseline, 160x90, 12 fps, 2 seconds; AAC mono, 48 kHz.
private enum HLSFixtureMedia {
    private static let encoded: [String: String] = [
        "audio-0.m4s": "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",
        "audio-1.m4s": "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",
        "audio-2.m4s": "AAAAGHN0eXBtc2RoAAAAAG1zZGhtc2l4AAAANHNpZHgBAAAAAAAAAQAAu4AAAAAAAAF4AAAAAAAAAAAAAAAAAQAAAQcAAAMAgAAAAAAAAGRtb29mAAAAEG1maGQAAAAAAAAAAwAAAEx0cmFmAAAAHHRmaGQAAgA4AAAAAQAAAwAAAACbAgAAAAAAABR0ZmR0AQAAAAAAAAAAAXgAAAAAFHRydW4AAAABAAAAAQAAAGwAAACjbWRhdAFINClsMp6Ig6EhnxPtr2mV9d3MSSSSSSSRG9LkgCkjFYW49K8yedp89fclTV19TFCk15+eX2mat6Zq3pZxzaHGnGnGnGnGnGnGnGnGnGnGnGnGnGnGnGnFZtDimKzNMUxWaFtTFMhbhbUxTcLcLcLam4W4W4W4W4W4W1MU3C3C3C2puFuFuE0LZNwtwmhbhbhbhbhbhbJuFuHg",
        "audio-init.mp4": "AAAAHGZ0eXBpc281AAACAGlzbzVpc282bXA0MQAAAuFtb292AAAAbG12aGQAAAAAAAAAAAAAAAAAAAPoAAAAAAABAAABAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAACAAAB43RyYWsAAABcdGtoZAAAAAMAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAAAAAAQEAAAAAAQAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAACRlZHRzAAAAHGVsc3QAAAAAAAAAAQAAAAAAAAAAAAEAAAAAAVttZGlhAAAAIG1kaGQAAAAAAAAAAAAAAAAAALuAAAAAAFXEAAAAAAAtaGRscgAAAAAAAAAAc291bgAAAAAAAAAAAAAAAFNvdW5kSGFuZGxlcgAAAAEGbWluZgAAABBzbWhkAAAAAAAAAAAAAAAkZGluZgAAABxkcmVmAAAAAAAAAAEAAAAMdXJsIAAAAAEAAADKc3RibAAAAH5zdHNkAAAAAAAAAAEAAABubXA0YQAAAAAAAAABAAAAAAAAAAAAAQAQAAAAALuAAAAAAAA2ZXNkcwAAAAADgICAJQABAASAgIAXQBUAAAAAALuAAAC7gAWAgIAFEYhW5QAGgICAAQIAAAAUYnRydAAAAAAAALuAAAC7gAAAABBzdHRzAAAAAAAAAAAAAAAQc3RzYwAAAAAAAAAAAAAAFHN0c3oAAAAAAAAAAAAAAAAAAAAQc3RjbwAAAAAAAAAAAAAAKG12ZXgAAAAgdHJleAAAAAAAAAABAAAAAQAAAAAAAAAAAAAAAAAAAGJ1ZHRhAAAAWm1ldGEAAAAAAAAAIWhkbHIAAAAAAAAAAG1kaXJhcHBsAAAAAAAAAAAAAAAALWlsc3QAAAAlqXRvbwAAAB1kYXRhAAAAAQAAAABMYXZmNjAuMTYuMTAw",
        "audio.m3u8": "I0VYVE0zVQojRVhULVgtVkVSU0lPTjo3CiNFWFQtWC1UQVJHRVREVVJBVElPTjoxCiNFWFQtWC1NRURJQS1TRVFVRU5DRTowCiNFWFQtWC1QTEFZTElTVC1UWVBFOlZPRAojRVhULVgtTUFQOlVSST0iYXVkaW8taW5pdC5tcDQiCiNFWFRJTkY6MS4wMDI2NjcsCmF1ZGlvLTAubTRzCiNFWFRJTkY6MS4wMDI2NjcsCmF1ZGlvLTEubTRzCiNFWFRJTkY6MC4wMjEzMzMsCmF1ZGlvLTIubTRzCiNFWFQtWC1FTkRMSVNUCg==",
        "video-0.m4s": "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",
        "video-1.m4s": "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",
        "video-init.mp4": "AAAAHGZ0eXBpc281AAACAGlzbzVpc282bXA0MQAAAyBtb292AAAAbG12aGQAAAAAAAAAAAAAAAAAAAPoAAAAAAABAAABAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAACAAACInRyYWsAAABcdGtoZAAAAAMAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAEAAAAAAoAAAAFoAAAAAACRlZHRzAAAAHGVsc3QAAAAAAAAAAQAAAAAAAAAAAAEAAAAAAZptZGlhAAAAIG1kaGQAAAAAAAAAAAAAAAAAADAAAAAAAFXEAAAAAAAtaGRscgAAAAAAAAAAdmlkZQAAAAAAAAAAAAAAAFZpZGVvSGFuZGxlcgAAAAFFbWluZgAAABR2bWhkAAAAAQAAAAAAAAAAAAAAJGRpbmYAAAAcZHJlZgAAAAAAAAABAAAADHVybCAAAAABAAABBXN0YmwAAAC5c3RzZAAAAAAAAAABAAAAqWF2YzEAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAAAAoABaAEgAAABIAAAAAAAAAAEVTGF2YzYwLjMxLjEwMiBsaWJ4MjY0AAAAAAAAAAAAAAAY//8AAAAvYXZjQwFCwAz/4QAYZ0LADNkCjfkwEQAAAwABAAADABgPFCpIAQAEaMuMsgAAABBwYXNwAAAAAQAAAAEAAAAUYnRydAAAAAAAAYagAAGGoAAAABBzdHRzAAAAAAAAAAAAAAAQc3RzYwAAAAAAAAAAAAAAFHN0c3oAAAAAAAAAAAAAAAAAAAAQc3RjbwAAAAAAAAAAAAAAKG12ZXgAAAAgdHJleAAAAAAAAAABAAAAAQAAAAAAAAAAAAAAAAAAAGJ1ZHRhAAAAWm1ldGEAAAAAAAAAIWhkbHIAAAAAAAAAAG1kaXJhcHBsAAAAAAAAAAAAAAAALWlsc3QAAAAlqXRvbwAAAB1kYXRhAAAAAQAAAABMYXZmNjAuMTYuMTAw",
        "video.m3u8": "I0VYVE0zVQojRVhULVgtVkVSU0lPTjo3CiNFWFQtWC1UQVJHRVREVVJBVElPTjoxCiNFWFQtWC1NRURJQS1TRVFVRU5DRTowCiNFWFQtWC1QTEFZTElTVC1UWVBFOlZPRAojRVhULVgtTUFQOlVSST0idmlkZW8taW5pdC5tcDQiCiNFWFRJTkY6MS4wMDAwMDAsCnZpZGVvLTAubTRzCiNFWFRJTkY6MS4wMDAwMDAsCnZpZGVvLTEubTRzCiNFWFQtWC1FTkRMSVNUCg==",
    ]
    static var names: [String] { Array(encoded.keys).sorted() }
    static func data(_ name: String) -> Data? { encoded[name].flatMap { Data(base64Encoded: $0) } }
}
