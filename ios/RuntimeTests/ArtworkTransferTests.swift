import XCTest
import Foundation
import ImageIO
@testable import DylanDownloader

/// Every URL is intercepted by a private URLProtocol. No artwork, account,
/// website, CDN, or Photos library is contacted by these fixture tests.
final class ArtworkTransferTests: XCTestCase {
    func testArchiveDownloadProducesARealGIFAndRemovesTheSourceZIP() async throws {
        let fixture = try ArtworkTransferFixture()
        defer { fixture.cleanup() }
        fixture.register(.reply(200, ArtworkTransferFixture.archive, ArtworkTransferFixture.headers))
        let result = try await fixture.download()
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(result.fileURL as CFURL, nil))
        XCTAssertEqual(result.frames, 2)
        XCTAssertEqual(result.width, 6)
        XCTAssertEqual(result.height, 4)
        XCTAssertEqual(CGImageSourceGetCount(source), 2)
        for index in 0..<2 {
            let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any])
            let timing = try XCTUnwrap(properties[kCGImagePropertyGIFDictionary] as? [CFString: Any])
            XCTAssertEqual((timing[kCGImagePropertyGIFUnclampedDelayTime] as? NSNumber)?.doubleValue ?? 0,
                           index == 0 ? 0.02 : 0.03, accuracy: 0.0001)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path), [result.fileURL.lastPathComponent])
        XCTAssertEqual(fixture.requests.count, 1)
        assertClean(fixture.requests)
        report("pixiv-animation-download", ["frames": result.frames, "width": result.width, "height": result.height,
            "sourceArchiveRemoved": true, "realAnimatedGIF": true, "credentialFree": true,
            "originRefererOnly": true, "photosLibraryContacted": false])
    }

    func testUntrustedOrMismatchedCandidatesNeverMakeARequest() async throws {
        let fixture = try ArtworkTransferFixture()
        defer { fixture.cleanup() }
        fixture.register(.reply(200, ArtworkTransferFixture.archive, ArtworkTransferFixture.headers))
        var missing = fixture.candidate
        missing.pixivAnimation = nil
        var differentArtwork = fixture.candidate
        differentArtwork.sourcePageURL = URL(string: "https://www.pixiv.net/artworks/654321")!
        var differentArchive = fixture.candidate
        differentArchive.pixivAnimation = PixivAnimation(zipURL: fixture.url.appendingPathExtension("different"),
                                                       mimeType: "image/png", frames: fixture.frames)
        var unrelatedPage = fixture.candidate
        unrelatedPage.sourcePageURL = URL(string: "https://example.test/artworks/123456")!
        for candidate in [missing, differentArtwork, differentArchive, unrelatedPage] {
            do {
                _ = try await fixture.download(candidate: candidate)
                XCTFail("An unverified artwork/archive pair must not start a transfer.")
            } catch {
                guard case DownloaderError.invalidURL = error else { XCTFail("Unexpected validation error: \(error)"); continue }
            }
        }
        XCTAssertTrue(fixture.requests.isEmpty)
        XCTAssertTrue(fixture.isEmpty)
    }

    func testDeniedHTMLCorruptAndAdvertisedOversizeResponsesLeaveNoFiles() async throws {
        let cases: [(ArtworkFixtureURLProtocol.Response, String)] = [
            (.reply(403, ArtworkTransferFixture.archive, ArtworkTransferFixture.headers), "authentication"),
            (.reply(404, ArtworkTransferFixture.archive, ArtworkTransferFixture.headers), "http404"),
            (.reply(200, Data("<html>Sign in</html>".utf8), ["Content-Type": "text/html"]), "html"),
            (.reply(200, Data("not a ZIP archive".utf8), ["Content-Type": "application/zip"]), "archive"),
            (.reply(200, ArtworkTransferFixture.archive, ["Content-Type": "application/zip",
                "Content-Length": String(UgoiraZIPArchive.maximumArchiveBytes + 1)]), "size")
        ]
        for (response, expected) in cases {
            let fixture = try ArtworkTransferFixture()
            defer { fixture.cleanup() }
            fixture.register(response)
            do {
                _ = try await fixture.download()
                XCTFail("A rejected response must not produce a photo/GIF: \(expected)")
            } catch {
                switch (expected, error) {
                case ("authentication", DownloaderError.authenticationRequired),
                     ("http404", DownloaderError.httpStatus(404)),
                     ("html", DownloaderError.htmlInsteadOfFile),
                     ("archive", UgoiraGIFConverter.ConversionError.invalidArchive),
                     ("size", UgoiraGIFConverter.ConversionError.tooLarge): break
                default: XCTFail("Unexpected rejection for \(expected): \(error)")
                }
            }
            XCTAssertTrue(fixture.isEmpty)
            assertClean(fixture.requests)
        }
        let mismatch = try ArtworkTransferFixture()
        defer { mismatch.cleanup() }
        mismatch.register(.reply(200, ArtworkTransferFixture.archive, ArtworkTransferFixture.headers))
        var candidate = mismatch.candidate
        candidate.pixivAnimation = PixivAnimation(zipURL: mismatch.url, mimeType: "image/png",
            frames: [PixivFrame(file: "a.png", delay: 20), PixivFrame(file: "missing.png", delay: 30)])
        do {
            _ = try await mismatch.download(candidate: candidate)
            XCTFail("A failed conversion must discard the already downloaded source ZIP.")
        } catch {
            XCTAssertEqual(error as? UgoiraGIFConverter.ConversionError, .frameMismatch)
        }
        XCTAssertTrue(mismatch.isEmpty)
        report("pixiv-animation-transfer-policy", ["deniedResponseRejected": true, "htmlRejected": true,
            "invalidArchiveRejected": true, "advertisedArchiveLimitBytes": UgoiraZIPArchive.maximumArchiveBytes,
            "failedConversionArchiveRemoved": true, "temporaryFilesRemoved": true])
    }

    func testRedirectsKeepCredentialsOutAndCannotLeaveTheArtworkOrExceedFiveHops() async throws {
        let allowed = try ArtworkTransferFixture()
        defer { allowed.cleanup() }
        let target = allowed.redirectURL(host: "s.pximg.net", step: 1)
        allowed.register(.redirect(target))
        allowed.register(.reply(200, ArtworkTransferFixture.archive, ArtworkTransferFixture.headers), at: target)
        let result = try await allowed.download()
        XCTAssertEqual(result.frames, 2)
        XCTAssertEqual(allowed.requests.count, 2)
        assertClean(allowed.requests)

        for target in [URL(string: "https://outside.example.test/img-zip-ugoira/123456_ugoira1920x1080.zip")!,
                       URL(string: "https://i.pximg.net/img-zip-ugoira/654321_ugoira1920x1080.zip")!] {
            let forbidden = try ArtworkTransferFixture()
            defer { forbidden.cleanup() }
            forbidden.register(.redirect(target))
            forbidden.register(.reply(200, ArtworkTransferFixture.archive, ArtworkTransferFixture.headers), at: target)
            do {
                _ = try await forbidden.download()
                XCTFail("A redirect must stay on the requested artwork's trusted archive CDN.")
            } catch {
                guard case DownloaderError.invalidResponse = error else { XCTFail("Unexpected redirect error: \(error)"); continue }
            }
            XCTAssertTrue(ArtworkFixtureURLProtocol.requests(for: target).isEmpty)
            XCTAssertTrue(forbidden.isEmpty)
        }
        let chain = try ArtworkTransferFixture()
        defer { chain.cleanup() }
        var previous = chain.url
        for step in 1...6 {
            let next = chain.redirectURL(host: "i.pximg.net", step: step)
            chain.register(.redirect(next), at: previous)
            previous = next
        }
        chain.register(.reply(200, ArtworkTransferFixture.archive, ArtworkTransferFixture.headers), at: previous)
        do {
            _ = try await chain.download()
            XCTFail("The sixth redirect must be rejected.")
        } catch {
            guard case DownloaderError.invalidResponse = error else { XCTFail("Unexpected redirect-limit error: \(error)"); return }
        }
        XCTAssertEqual(chain.requests.count, 6, "Only the initial request and five accepted hops may start.")
        XCTAssertTrue(ArtworkFixtureURLProtocol.requests(for: previous).isEmpty)
        XCTAssertTrue(chain.isEmpty)
        report("pixiv-animation-redirects", ["trustedRedirectSucceeded": true, "credentialHeadersStripped": true,
            "untrustedHostRejected": true, "differentArtworkRejected": true, "maximumRedirects": 5])
    }

    func testCancellationAndUnknownLengthOverflowRemoveTemporaryFiles() async throws {
        let before = try ArtworkTransferFixture()
        defer { before.cleanup() }
        before.register(.reply(200, ArtworkTransferFixture.archive, ArtworkTransferFixture.headers))
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await before.download()
        }
        do {
            _ = try await cancelled.value
            XCTFail("A cancelled operation must not start a network request.")
        } catch is CancellationError {}
        XCTAssertTrue(before.requests.isEmpty)
        XCTAssertTrue(before.isEmpty)

        let during = try ArtworkTransferFixture()
        defer { during.cleanup() }
        let started = expectation(description: "Synthetic archive request started")
        let stopped = expectation(description: "Cancellation stopped the archive request")
        stopped.assertForOverFulfill = true
        during.register(.stall(started, stopped))
        let pending = Task { try await during.download() }
        await fulfillment(of: [started], timeout: 5)
        pending.cancel()
        do {
            _ = try await pending.value
            XCTFail("Cancelling the transfer must finish with cancellation.")
        } catch is CancellationError {}
        await fulfillment(of: [stopped], timeout: 5)
        XCTAssertTrue(during.isEmpty)

        // Deliver an unknown-length body in reusable 1 MiB chunks. This tests
        // the running byte cap itself, not only a trusted Content-Length value.
        let oversized = try ArtworkTransferFixture()
        defer { oversized.cleanup() }
        let overflowStopped = expectation(description: "Unknown-length oversized response stopped")
        overflowStopped.assertForOverFulfill = true
        oversized.register(.oversizedUnknownLength(overflowStopped))
        do {
            _ = try await oversized.download()
            XCTFail("Unknown-length downloads must still obey the 128 MiB limit.")
        } catch {
            XCTAssertEqual(error as? UgoiraGIFConverter.ConversionError, .tooLarge)
        }
        await fulfillment(of: [overflowStopped], timeout: 10)
        XCTAssertTrue(oversized.isEmpty)
        report("pixiv-animation-transfer-cancel", ["cancelledBeforeRequest": true,
            "activeRequestStopped": true, "unknownLengthLimitEnforced": true,
            "maximumArchiveBytes": UgoiraZIPArchive.maximumArchiveBytes, "temporaryFilesRemoved": true])
    }

    private func assertClean(_ requests: [URLRequest], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(requests.isEmpty, file: file, line: line)
        for request in requests {
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"), file: file, line: line)
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"), file: file, line: line)
            XCTAssertNil(request.value(forHTTPHeaderField: "Proxy-Authorization"), file: file, line: line)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Referer"), "https://www.pixiv.net/", file: file, line: line)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept-Encoding"), "identity", file: file, line: line)
            XCTAssertEqual(request.httpMethod, "GET", file: file, line: line)
        }
    }

    private func report(_ label: String, _ fields: [String: Any]) {
        var values = fields
        values["fixtureOnly"] = true
        if let data = try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]),
           let text = String(data: data, encoding: .utf8) {
            print("BROWSER_RUNTIME_REPORT \(label) \(text)")
        }
    }
}

private final class ArtworkTransferFixture: @unchecked Sendable {
    let directory: URL
    let url: URL
    let frames = [PixivFrame(file: "a.png", delay: 20), PixivFrame(file: "b.png", delay: 30)]
    private var registered: Set<URL> = []

    init() throws {
        let id = UUID().uuidString
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("KimikoArtworkTransfer-\(id)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        url = URL(string: "https://i.pximg.net/img-zip-ugoira/\(id)/123456_ugoira1920x1080.zip?sig=fixture%2Barchive")!
    }

    var candidate: MediaCandidate {
        var candidate = MediaCandidate(url: url, title: "Synthetic Pixiv animation", kind: .image,
            sourcePageURL: URL(string: "https://www.pixiv.net/artworks/123456?private=not-forwarded")!,
            mimeType: "application/zip", animated: true)
        candidate.pixivAnimation = PixivAnimation(zipURL: url, mimeType: "image/png", frames: frames)
        return candidate
    }
    var requests: [URLRequest] { registered.flatMap { ArtworkFixtureURLProtocol.requests(for: $0) } }
    var isEmpty: Bool { (try? FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty) == true }

    func register(_ response: ArtworkFixtureURLProtocol.Response, at target: URL? = nil) {
        let target = target ?? url
        registered.insert(target)
        ArtworkFixtureURLProtocol.register(response, for: target)
    }
    func redirectURL(host: String, step: Int) -> URL {
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        parts.host = host
        parts.percentEncodedQuery = "hop=\(step)&sig=fixture%2Bredirect"
        return parts.url!
    }
    func download(candidate: MediaCandidate? = nil) async throws -> UgoiraGIFConverter.Result {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ArtworkFixtureURLProtocol.self]
        configuration.httpAdditionalHeaders = ["Cookie": "fixture=must-not-forward",
            "Authorization": "Bearer synthetic-fixture", "Proxy-Authorization": "synthetic-fixture",
            "Referer": "https://example.test/private?fixture=must-not-forward"]
        return try await PixivAnimationDownload.download(candidate: candidate ?? self.candidate,
            directory: directory, progress: { _, _ in }, configuration: configuration)
    }
    func cleanup() {
        for url in registered { ArtworkFixtureURLProtocol.remove(url) }
        try? FileManager.default.removeItem(at: directory)
    }

    // Independently encoded with Python zipfile: two original 6x4 PNGs, raw
    // DEFLATE, standard local/central headers and CRC-32 for both pictures.
    static let archive = Data(base64Encoded: "UEsDBBQAAAAIAAAAIVDP3ow4RgAAAEsAAAAFAAAAYS5wbmfrDPBz5+WS4mJgYOD19HAJAtJsQMzCASLXsvg5AykhTxfHkIo5yT/OH/ggL522YB4LQ3i3/sWsW5/agbIMnq5+LuucEpoAUEsDBBQAAAAIAAAAIVA85LE1RQAAAEoAAAAFAAAAYi5wbmfrDPBz5+WS4mJgYOD19HAJAtJsQMzCASLXsvg5AylBTxfHkIo5yQkJP/7LWy+bxcKgvlv/4rbLxblASQZPVz+XdU4JTQBQSwECFAMUAAAACAAAACFQz96MOEYAAABLAAAABQAAAAAAAAAAAAAAgIEAAAAAYS5wbmdQSwECFAMUAAAACAAAACFQPOSxNUUAAABKAAAABQAAAAAAAAAAAAAAgIFpAAAAYi5wbmdQSwUGAAAAAAIAAgBmAAAA0QAAAAAA")!
    static var headers: [String: String] { ["Content-Type": "application/zip", "Content-Length": String(archive.count)] }
}

private final class ArtworkFixtureURLProtocol: URLProtocol, @unchecked Sendable {
    enum Response {
        case reply(Int, Data, [String: String])
        case redirect(URL)
        case stall(XCTestExpectation, XCTestExpectation)
        case oversizedUnknownLength(XCTestExpectation)
    }
    private static let lock = NSLock()
    private static var routes: [URL: Response] = [:]
    private static var recorded: [URL: [URLRequest]] = [:]
    private let stateLock = NSLock()
    private var stopped = false
    private var stoppedExpectation: XCTestExpectation?

    static func register(_ response: Response, for url: URL) {
        lock.lock(); defer { lock.unlock() }
        routes[url] = response
        recorded[url] = []
    }
    static func remove(_ url: URL) {
        lock.lock(); routes[url] = nil; recorded[url] = nil; lock.unlock()
    }
    static func requests(for url: URL) -> [URLRequest] {
        lock.lock(); defer { lock.unlock() }
        return recorded[url] ?? []
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return }
        Self.lock.lock()
        Self.recorded[url, default: []].append(request)
        let response = Self.routes[url]
        Self.lock.unlock()
        guard let response else {
            client?.urlProtocol(self, didFailWithError: URLError(.fileDoesNotExist))
            return
        }
        switch response {
        case .reply(let status, let bytes, let headers):
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: bytes)
            client?.urlProtocolDidFinishLoading(self)
        case .redirect(let target):
            let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1",
                                           headerFields: ["Location": target.absoluteString])!
            var redirected = URLRequest(url: target)
            redirected.setValue("fixture=must-not-forward", forHTTPHeaderField: "Cookie")
            redirected.setValue("Bearer synthetic-fixture", forHTTPHeaderField: "Authorization")
            redirected.setValue("synthetic-fixture", forHTTPHeaderField: "Proxy-Authorization")
            redirected.setValue("https://example.test/private", forHTTPHeaderField: "Referer")
            client?.urlProtocol(self, wasRedirectedTo: redirected, redirectResponse: response)
        case .stall(let started, let stop):
            stateLock.lock(); stoppedExpectation = stop; stateLock.unlock()
            started.fulfill()
        case .oversizedUnknownLength(let stop):
            stateLock.lock(); stoppedExpectation = stop; stateLock.unlock()
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": "application/zip"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            sendChunk(remaining: 129)
        }
    }

    private func sendChunk(remaining: Int) {
        stateLock.lock(); let active = !stopped; stateLock.unlock()
        guard active else { return }
        if remaining == 0 { client?.urlProtocolDidFinishLoading(self); return }
        client?.urlProtocol(self, didLoad: Self.chunk)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.005) { [weak self] in
            self?.sendChunk(remaining: remaining - 1)
        }
    }

    override func stopLoading() {
        stateLock.lock()
        stopped = true
        let expectation = stoppedExpectation
        stoppedExpectation = nil
        stateLock.unlock()
        expectation?.fulfill()
    }

    private static let chunk: Data = {
        var data = Data(repeating: 0, count: 1_024 * 1_024)
        data.replaceSubrange(0..<4, with: [0x50, 0x4b, 0x03, 0x04])
        return data
    }()
}
