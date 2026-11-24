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

    func testSizeAppearsWhenServerOnlySupportsRangedGET() async {
        let checked = expectation(description: "HEAD and one-byte GET")
        checked.expectedFulfillmentCount = 2
        MediaSizeFixtureProtocol.configure { request in
            if request.httpMethod == "GET" {
                XCTAssertEqual(request.value(forHTTPHeaderField: "Range"), "bytes=0-0")
            } else { XCTAssertEqual(request.httpMethod, "HEAD") }
            checked.fulfill()
        }
        let candidate = MediaCandidate(url: URL(string: "https://media.example.test/range-only")!, title: "Photo", kind: .image)
        let size = await MediaFileSizeProbe.lookup(candidate, configuration: configuration())
        XCTAssertEqual(size, 41_375)
        await fulfillment(of: [checked], timeout: 2)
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

    func testConcurrentSizeChecksShareOneProbeEvenWhenAWaiterIsCancelled() async {
        let started = expectation(description: "Shared probe started")
        let probe = HeldSizeLookup(started: started)
        let cache = MediaFileSizeCache(lookup: { _ in await probe.lookup() })
        let candidate = MediaCandidate(url: url, title: "Video", kind: .video)
        let first = Task { await cache.bytes(for: candidate) }
        await fulfillment(of: [started], timeout: 2)
        let second = Task { await cache.bytes(for: candidate) }
        first.cancel()
        await probe.finish(4_000_000)
        let cancelled = await first.value
        let remaining = await second.value
        let cached = await cache.bytes(for: candidate)
        let calls = await probe.calls
        XCTAssertNil(cancelled)
        XCTAssertEqual(remaining, 4_000_000)
        XCTAssertEqual(cached, 4_000_000)
        XCTAssertEqual(calls, 1)
    }

    func testPositiveAndUnavailableSizesExpireWithoutRepeatedRequests() async {
        let clock = SizeCacheClock()
        let probe = CountingSizeLookup(value: 1_000)
        let cache = MediaFileSizeCache(now: { clock.now }, lookup: { _ in await probe.lookup() })
        let candidate = MediaCandidate(url: url, title: "Video", kind: .video)
        let first = await cache.bytes(for: candidate)
        clock.advance(to: 59)
        await probe.setValue(2_000)
        let cached = await cache.bytes(for: candidate)
        clock.advance(to: 60)
        let refreshed = await cache.bytes(for: candidate)
        let successfulCalls = await probe.calls
        XCTAssertEqual([first, cached, refreshed], [1_000, 1_000, 2_000])
        XCTAssertEqual(successfulCalls, 2)

        let unavailable = CountingSizeLookup(value: nil)
        let unknownCache = MediaFileSizeCache(now: { clock.now }, lookup: { _ in await unavailable.lookup() })
        let missing = await unknownCache.bytes(for: candidate)
        await unavailable.setValue(3_000)
        clock.advance(to: 64)
        let stillCached = await unknownCache.bytes(for: candidate)
        clock.advance(to: 65)
        let recovered = await unknownCache.bytes(for: candidate)
        let unavailableCalls = await unavailable.calls
        XCTAssertNil(missing)
        XCTAssertNil(stillCached)
        XCTAssertEqual(recovered, 3_000)
        XCTAssertEqual(unavailableCalls, 2)
    }

    func testSizeCacheSeparatesSignedURLsAndRequestingOrigins() async {
        let probe = CountingSizeLookup(value: 1_000)
        let cache = MediaFileSizeCache(lookup: { _ in await probe.lookup() })
        for (link, page) in [
            (url, "https://x.com/first/status/123?private=one"),
            (url, "https://x.com/second/status/456?private=two"),
            (url, "https://example.test/post"),
            (URL(string: url.absoluteString + "&signature=other")!, "https://x.com/post")
        ] {
            let value = await cache.bytes(for: MediaCandidate(url: link, title: "Video", kind: .video,
                sourcePageURL: URL(string: page)))
            XCTAssertEqual(value, 1_000)
        }
        let calls = await probe.calls
        XCTAssertEqual(calls, 3, "Page paths share their origin; signatures and different origins stay separate.")
    }

    func testMetadataSizesAvoidRequestsAndPlaylistsNeverUseManifestSize() async {
        let probe = CountingSizeLookup(value: 2_000)
        let cache = MediaFileSizeCache(lookup: { _ in await probe.lookup() })
        let known = MediaCandidate(url: url, title: "Video", kind: .video, byteCount: 1_000)
        let playlist = MediaCandidate(url: URL(string: "https://video.twimg.com/master.m3u8")!,
            title: "Stream", kind: .stream, byteCount: 200)
        let size = await cache.bytes(for: known)
        let streamSize = await cache.bytes(for: playlist)
        let calls = await probe.calls
        XCTAssertEqual(size, 1_000)
        XCTAssertNil(streamSize)
        XCTAssertEqual(calls, 0)
    }

    private func configuration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MediaSizeFixtureProtocol.self]
        return config
    }
}

private actor HeldSizeLookup {
    let started: XCTestExpectation
    private(set) var calls = 0
    private var continuation: CheckedContinuation<Int64?, Never>?
    init(started: XCTestExpectation) { self.started = started }
    func lookup() async -> Int64? {
        calls += 1
        return await withCheckedContinuation {
            continuation = $0
            started.fulfill()
        }
    }
    func finish(_ value: Int64?) { continuation?.resume(returning: value); continuation = nil }
}

private actor CountingSizeLookup {
    private var value: Int64?
    private(set) var calls = 0
    init(value: Int64?) { self.value = value }
    func lookup() -> Int64? { calls += 1; return value }
    func setValue(_ value: Int64?) { self.value = value }
}

private final class SizeCacheClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: TimeInterval = 0
    var now: TimeInterval { lock.lock(); defer { lock.unlock() }; return value }
    func advance(to value: TimeInterval) { lock.lock(); self.value = value; lock.unlock() }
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
        let status: Int
        let headers: [String: String]
        if url.lastPathComponent == "range-only" {
            status = request.httpMethod == "GET" ? 206 : 405
            headers = ["Content-Type": "image/png", "Content-Length": "1", "Content-Range": "bytes 0-0/41375"]
        } else {
            status = 200
            headers = ["Content-Length": "1000000000", "Content-Type": "video/mp4"]
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { stopped?() }
}
