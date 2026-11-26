import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum MediaFileSize {
    static func knownBytes(for candidate: MediaCandidate) -> Int64? {
        guard candidate.kind != .stream, candidate.xOriginalPhotoURL == nil,
              let count = candidate.byteCount, count > 0 else { return nil }
        return count
    }

    static func needsLookup(_ candidate: MediaCandidate) -> Bool {
        candidate.isDownloadable && candidate.kind != .stream && knownBytes(for: candidate) == nil
    }

    static func label(_ bytes: Int64?) -> String {
        guard let bytes, bytes > 0 else { return "Size unavailable" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    static func bytes(from response: HTTPURLResponse) -> Int64? {
        guard response.statusCode == 200, isMediaResponse(response),
              response.value(forHTTPHeaderField: "Content-Range") == nil,
              let raw = response.value(forHTTPHeaderField: "Content-Length"),
              let count = Int64(raw.trimmingCharacters(in: .whitespaces)), count > 0 else { return nil }
        return count
    }

    static func bytes(fromFirstByte response: HTTPURLResponse) -> Int64? {
        if response.statusCode == 200 { return bytes(from: response) }
        guard response.statusCode == 206, isMediaResponse(response),
              let range = response.value(forHTTPHeaderField: "Content-Range"), range.hasPrefix("bytes 0-0/"),
              let count = Int64(range.dropFirst("bytes 0-0/".count)), count > 0,
              response.value(forHTTPHeaderField: "Content-Length").map({ $0 == "1" }) ?? true else { return nil }
        return count
    }

    static func isFullMP4Response(_ response: HTTPURLResponse, mimeType: String) -> Bool {
        response.statusCode == 200 && DownloadPolicy.mime(response.mimeType) == mimeType
            && response.value(forHTTPHeaderField: "Content-Range") == nil
            && (response.value(forHTTPHeaderField: "Content-Encoding") ?? "identity").lowercased() == "identity"
    }

    fileprivate static func isMediaResponse(_ response: HTTPURLResponse) -> Bool {
        guard let url = response.url,
              url.scheme == "https", url.user == nil, url.password == nil,
              (response.value(forHTTPHeaderField: "Content-Encoding") ?? "identity").lowercased() == "identity",
              !["text/html", "application/xhtml+xml"].contains(DownloadPolicy.mime(response.mimeType)),
              MediaDiscovery.kind(for: url, mimeType: response.mimeType) != .stream else { return false }
        return true
    }

    static func refererOrigin(for candidate: MediaCandidate) -> String? {
        guard let page = candidate.sourcePageURL, page.scheme == "https", page.user == nil, page.password == nil,
              var parts = URLComponents(url: page, resolvingAgainstBaseURL: false) else { return nil }
        parts.path = "/"
        parts.query = nil
        parts.fragment = nil
        return parts.url?.absoluteString
    }
}

/// Share one bounded HEAD request between views. Briefly cache unavailable
/// sizes too, so repeated selections do not keep retrying the same server.
/// Signed URLs and requesting origins stay distinct; nothing is persisted.
actor MediaFileSizeCache {
    static let shared = MediaFileSizeCache()
    static let parallelism = 3
    private struct Key: Hashable { let url: String; let referer: String? }
    private struct Entry { let expires: TimeInterval; let bytes: Int64? }
    private struct Pending { let id: UUID; let task: Task<Int64?, Never> }
    private var entries: [Key: Entry] = [:]
    private var pending: [Key: Pending] = [:]
    private var queues = [Task<Int64?, Never>?](repeating: nil, count: parallelism)
    private var nextQueue = 0
    private let now: @Sendable () -> TimeInterval
    private let lookup: @Sendable (MediaCandidate) async -> Int64?

    init(now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         lookup: @escaping @Sendable (MediaCandidate) async -> Int64? = { await MediaFileSizeProbe.lookup($0) }) {
        self.now = now
        self.lookup = lookup
    }

    func bytes(for candidate: MediaCandidate) async -> Int64? {
        guard !Task.isCancelled, candidate.kind != .stream,
              MediaDiscovery.kind(for: candidate.url, mimeType: candidate.mimeType) != .stream else { return nil }
        if let size = MediaFileSize.knownBytes(for: candidate) { return size }
        let address = candidate.xOriginalPhotoURL ?? candidate.url
        let key = Key(url: address.absoluteString, referer: MediaFileSize.refererOrigin(for: candidate))
        entries = entries.filter { $0.value.expires > now() }
        if let cached = entries[key] { return cached.bytes }
        let request: Pending
        if let existing = pending[key] { request = existing }
        else {
            guard pending.count < DownloadPolicy.maximumCandidates else { return nil }
            let lookup = self.lookup
            // A deselected row must not cancel a check another row is using.
            // The probe itself has an eight-second resource timeout.
            let predecessor = queues[nextQueue]
            let task = Task {
                _ = await predecessor?.value
                return await lookup(candidate)
            }
            queues[nextQueue] = task
            nextQueue = (nextQueue + 1) % Self.parallelism
            request = Pending(id: UUID(), task: task)
            pending[key] = request
        }
        let result = await request.task.value
        let size = result.flatMap { $0 > 0 ? $0 : nil }
        if pending[key]?.id == request.id {
            pending.removeValue(forKey: key)
            if entries.count >= DownloadPolicy.maximumCandidates { entries.removeAll() }
            entries[key] = Entry(expires: now() + (size == nil ? 5 : 60), bytes: size)
        }
        return Task.isCancelled ? nil : size
    }
}

/// HEAD checks stop at the response headers. A YouTube MP4 check
/// uses a GET and cancels once the first bytes confirm the MP4 header.
final class MediaFileSizeProbe: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    enum Result: Equatable, Sendable {
        case available(Int64), accessDenied, rateLimited, tryFirstByte, unavailable

        var byteCount: Int64? {
            guard case .available(let count) = self else { return nil }
            return count
        }
    }

    private static let mp4HeaderLength = 12
    private let lock = NSLock()
    private let youTubeMP4: (url: URL, mimeType: String, bytes: Int64?, usesMobileHeaders: Bool)?
    private let firstByteOnly: Bool
    private var continuation: CheckedContinuation<Result, Never>?
    private var session: URLSession?
    private var cancelled = false
    private var redirects = 0
    private var checkedMP4Bytes: Int64?
    private var mp4Header = Data()

    private init(youTubeMP4: (URL, String, Int64?, Bool)? = nil, firstByteOnly: Bool = false) {
        self.youTubeMP4 = youTubeMP4
        self.firstByteOnly = firstByteOnly
    }

    static func lookup(_ candidate: MediaCandidate, configuration: URLSessionConfiguration? = nil) async -> Int64? {
        let address = candidate.xOriginalPhotoURL ?? candidate.url
        guard !Task.isCancelled, candidate.kind != .stream,
              MediaDiscovery.kind(for: candidate.url, mimeType: candidate.mimeType) != .stream,
              address.scheme == "https",
              (try? MediaDiscovery.validatedURL(address.absoluteString)) != nil else { return nil }
        let referer = MediaFileSize.refererOrigin(for: candidate)
        let result = await MediaFileSizeProbe().lookup(address, referer: referer, configuration: configuration)
        guard result == .tryFirstByte, !Task.isCancelled else { return result.byteCount }
        let ranged = await MediaFileSizeProbe(firstByteOnly: true).lookup(address, referer: referer, configuration: configuration)
        return ranged.byteCount
    }

    static func checkYouTubeMP4(_ url: URL, mimeType: String, bytes: Int64?,
                                configuration: URLSessionConfiguration?) async -> Result {
        guard !Task.isCancelled, ["video/mp4", "audio/mp4"].contains(mimeType) else { return .unavailable }
        let usesMobileHeaders: Bool
        if let bytes {
            usesMobileHeaders = YouTubeDiscovery.isSignedMobileMP4URL(url, mimeType: mimeType, bytes: bytes)
            guard bytes >= Int64(mp4HeaderLength),
                  usesMobileHeaders || YouTubeDiscovery.isDownloadURL(url) else { return .unavailable }
        } else {
            guard mimeType == "video/mp4", YouTubeDiscovery.isMobileMP4WithoutLength(url) else { return .unavailable }
            usesMobileHeaders = true
        }
        let probe = MediaFileSizeProbe(youTubeMP4: (url, mimeType, bytes, usesMobileHeaders))
        let referer = usesMobileHeaders ? YouTubeDiscovery.mobileReferer : YouTubeDiscovery.watchReferer
        return await probe.lookup(url, referer: referer, configuration: configuration)
    }

    private func matchesCheckedMP4(_ url: URL) -> Bool {
        guard let youTubeMP4 else { return true }
        return youTubeMP4.usesMobileHeaders ? YouTubeDiscovery.isSameMobileFile(url, as: youTubeMP4.url) : url == youTubeMP4.url
    }

    private func lookup(_ url: URL, referer: String?, configuration: URLSessionConfiguration?) async -> Result {
        return await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { start(url, referer: referer, configuration: configuration, continuation: $0) }
        }, onCancel: { self.cancel() })
    }

    private func start(_ url: URL, referer: String?, configuration: URLSessionConfiguration?,
                       continuation: CheckedContinuation<Result, Never>) {
        lock.lock()
        guard !cancelled else { lock.unlock(); continuation.resume(returning: .unavailable); return }
        let config = (configuration?.copy() as? URLSessionConfiguration) ?? .ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        if youTubeMP4 != nil { config.httpAdditionalHeaders = nil }
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 8
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: config, delegate: self, delegateQueue: queue)
        self.session = session
        self.continuation = continuation
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = youTubeMP4 == nil && !firstByteOnly ? "HEAD" : "GET"
        if firstByteOnly { request.setValue("bytes=0-0", forHTTPHeaderField: "Range") }
        request.httpShouldHandleCookies = false
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue(referer, forHTTPHeaderField: "Referer")
        if let youTubeMP4 {
            if youTubeMP4.usesMobileHeaders { request.setValue(YouTubeDiscovery.mobileUserAgent, forHTTPHeaderField: "User-Agent") }
            request.setValue("*/*", forHTTPHeaderField: "Accept")
        }
        let task = session.dataTask(with: request)
        lock.unlock()
        task.resume()
    }

    private func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
        finish(.unavailable)
    }

    private func finish(_ result: Result) {
        lock.lock()
        let continuation = self.continuation
        let session = self.session
        self.continuation = nil
        self.session = nil
        lock.unlock()
        session?.invalidateAndCancel()
        continuation?.resume(returning: result)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let http = response as? HTTPURLResponse
        if youTubeMP4 != nil, let http, let url = http.url, matchesCheckedMP4(url) {
            switch http.statusCode {
            case 401, 403:
                finish(.accessDenied)
                completionHandler(.cancel)
                return
            case 429:
                finish(.rateLimited)
                completionHandler(.cancel)
                return
            default:
                break
            }
        }
        if let youTubeMP4, let http, let url = http.url, matchesCheckedMP4(url),
           MediaFileSize.isFullMP4Response(http, mimeType: youTubeMP4.mimeType) {
            let reported = MediaFileSize.bytes(from: http)
            if let expected = youTubeMP4.bytes {
                if reported == expected || http.value(forHTTPHeaderField: "Content-Length") == nil {
                    checkedMP4Bytes = expected
                }
            } else if let reported, (Int64(Self.mp4HeaderLength)...YouTubeTrackPair.maximumBytes).contains(reported) {
                checkedMP4Bytes = reported
            }
            if checkedMP4Bytes != nil {
                completionHandler(.allow)
                return
            }
        }
        // Resolve once before cancelling the request; its completion callback
        // cannot replace a valid header result with a cancellation error.
        if youTubeMP4 == nil, let http {
            let size = firstByteOnly ? MediaFileSize.bytes(fromFirstByte: http) : MediaFileSize.bytes(from: http)
            let canTryFirstByte = !firstByteOnly && ([405, 501].contains(http.statusCode)
                || (http.statusCode == 200 && MediaFileSize.isMediaResponse(http) && http.value(forHTTPHeaderField: "Content-Length") == nil))
            finish(size.map(Result.available) ?? (canTryFirstByte ? .tryFirstByte : .unavailable))
        } else {
            finish(.unavailable)
        }
        completionHandler(.cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let checkedMP4Bytes else { finish(.unavailable); return }
        mp4Header.append(data.prefix(Self.mp4HeaderLength - mp4Header.count))
        guard mp4Header.count == Self.mp4HeaderLength else { return }
        finish(mp4Header.dropFirst(4).prefix(4).elementsEqual("ftyp".utf8) ? .available(checkedMP4Bytes) : .unavailable)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        finish(.unavailable)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        redirects += 1
        guard redirects <= 5, let url = request.url, url.scheme == "https",
              (try? MediaDiscovery.validatedURL(url.absoluteString)) != nil,
              MediaDiscovery.kind(for: url) != .stream,
              matchesCheckedMP4(url) else {
            finish(.unavailable)
            completionHandler(nil)
            return
        }
        var safe = request
        safe.httpMethod = firstByteOnly || youTubeMP4 != nil ? "GET" : "HEAD"
        if firstByteOnly { safe.setValue("bytes=0-0", forHTTPHeaderField: "Range") }
        if let youTubeMP4 {
            let referer = youTubeMP4.usesMobileHeaders ? YouTubeDiscovery.mobileReferer : YouTubeDiscovery.watchReferer
            safe.setValue(referer, forHTTPHeaderField: "Referer")
            if youTubeMP4.usesMobileHeaders { safe.setValue(YouTubeDiscovery.mobileUserAgent, forHTTPHeaderField: "User-Agent") }
            safe.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        }
        safe.httpShouldHandleCookies = false
        for header in ["Cookie", "Authorization", "Proxy-Authorization"] { safe.setValue(nil, forHTTPHeaderField: header) }
        completionHandler(safe)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        #if canImport(Security)
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            completionHandler(.performDefaultHandling, nil)
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            finish(.unavailable)
        }
        #else
        completionHandler(.cancelAuthenticationChallenge, nil)
        finish(.unavailable)
        #endif
    }
}

struct DownloadProgressGate {
    private var lastReport: TimeInterval = -.infinity
    private var lastExpected: Int64 = -1

    mutating func shouldReport(received: Int64, expected: Int64, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        guard now - lastReport >= 0.15 || expected != lastExpected || (expected > 0 && received >= expected) else { return false }
        lastReport = now
        lastExpected = expected
        return true
    }
}
