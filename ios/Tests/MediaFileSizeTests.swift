import XCTest
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import DylanDownloaderCore

final class MediaFileSizeTests: XCTestCase {
    private let url = URL(string: "https://media.example.test/video.mp4?signature=keep")!

    func testAcceptsExactLargeIdentityFileSize() throws {
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
            headerFields: ["Content-Length": "1073741824", "Content-Type": "video/mp4"]))
        XCTAssertEqual(MediaFileSize.bytes(from: response), 1_073_741_824)
    }

    func testRejectsMissingPartialCompressedAndNonMediaSize() throws {
        for (status, headers) in [
            (200, ["Content-Length": "0"]),
            (200, ["Content-Length": "-1"]),
            (200, ["Content-Length": "999999999999999999999999"]),
            (200, ["Content-Type": "video/mp4"]),
            (206, ["Content-Length": "1", "Content-Range": "bytes 0-0/1000000"]),
            (403, ["Content-Length": "1000"]),
            (200, ["Content-Length": "1000", "Content-Encoding": "gzip"]),
            (200, ["Content-Length": "1000", "Content-Type": "text/html"]),
            (200, ["Content-Length": "1000", "Content-Type": "application/vnd.apple.mpegurl"])
        ] {
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers))
            XCTAssertNil(MediaFileSize.bytes(from: response), "\(status) \(headers)")
        }
    }

    func testSizesUseMBAndGBAndUnknownStaysExplicit() {
        XCTAssertTrue(MediaFileSize.label(12_000_000).contains("MB"))
        XCTAssertTrue(MediaFileSize.label(1_000_000_000).contains("GB"))
        XCTAssertEqual(MediaFileSize.label(nil), "Size unavailable")
        XCTAssertEqual(MediaFileSize.label(-1), "Size unavailable")
    }

    func testProbeUsesHEADAndOnlyAnOriginReferer() async {
        let requestSeen = expectation(description: "HEAD request inspected")
        MediaSizeFixtureProtocol.configure { request in
            XCTAssertEqual(request.httpMethod, "HEAD")
            XCTAssertEqual(request.url, self.url)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Referer"), "https://x.com/")
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            requestSeen.fulfill()
        }
        let candidate = MediaCandidate(url: url, title: "Video", kind: .video,
            sourcePageURL: URL(string: "https://x.com/private/status/123?secret=private"))
        let size = await MediaFileSizeProbe.lookup(candidate, configuration: configuration())
        XCTAssertEqual(size, 1_000_000_000)
        await fulfillment(of: [requestSeen], timeout: 2)
    }

    func testCancellationFinishesAStalledHeaderCheck() async {
        let started = expectation(description: "Stalled HEAD started")
        let stopped = expectation(description: "Stalled HEAD cancelled")
        MediaSizeFixtureProtocol.configure(onStop: { stopped.fulfill() }) { _ in started.fulfill() }
        let candidate = MediaCandidate(url: URL(string: "https://media.example.test/stall")!, title: "Video", kind: .video)
        let configuration = configuration()
        let task = Task { await MediaFileSizeProbe.lookup(candidate, configuration: configuration) }
        await fulfillment(of: [started], timeout: 2)
        task.cancel()
        let size = await task.value
        XCTAssertNil(size)
        await fulfillment(of: [stopped], timeout: 2)
    }

    func testStreamPlaylistSizeIsNeverShownAsVideoSize() async {
        MediaSizeFixtureProtocol.configure { _ in XCTFail("A playlist's byte length is not a movie size.") }
        let stream = MediaCandidate(url: URL(string: "https://video.twimg.com/master.m3u8")!, title: "Stream", kind: .stream)
        let size = await MediaFileSizeProbe.lookup(stream, configuration: configuration())
        XCTAssertNil(size)
    }

    func testProgressGateLimitsUpdatesAndKeepsTotalsAndCompletion() {
        var gate = DownloadProgressGate()
        XCTAssertTrue(gate.shouldReport(received: 1, expected: -1, now: 0))
        for tick in 1...100 {
            XCTAssertFalse(gate.shouldReport(received: Int64(tick + 1), expected: -1, now: Double(tick) / 1_000))
        }
        XCTAssertTrue(gate.shouldReport(received: 200, expected: -1, now: 0.16))
        XCTAssertTrue(gate.shouldReport(received: 200, expected: 1000, now: 0.17))
        XCTAssertFalse(gate.shouldReport(received: 250, expected: 1000, now: 0.18))
        XCTAssertTrue(gate.shouldReport(received: 1000, expected: 1000, now: 0.19))
    }

    private func configuration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MediaSizeFixtureProtocol.self]
        return config
    }
}

private final class MediaSizeFixtureProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var onStart: ((URLRequest) -> Void)?
    private static var onStop: (() -> Void)?
    private var stopped: (() -> Void)?

    static func configure(onStop: (() -> Void)? = nil, onStart: @escaping (URLRequest) -> Void) {
        lock.lock()
        self.onStart = onStart
        self.onStop = onStop
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock()
        let callback = Self.onStart
        stopped = Self.onStop
        Self.lock.unlock()
        callback?(request)
        guard let url = request.url, url.lastPathComponent != "stall" else { return }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
            headerFields: ["Content-Length": "1000000000", "Content-Type": "video/mp4"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { stopped?() }
}
