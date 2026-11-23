import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum MediaFileSize {
    static func label(_ bytes: Int64?) -> String {
        guard let bytes, bytes > 0 else { return "Size unavailable" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    static func bytes(from response: HTTPURLResponse) -> Int64? {
        guard response.statusCode == 200, let url = response.url,
              url.scheme == "https", url.user == nil, url.password == nil,
              let raw = response.value(forHTTPHeaderField: "Content-Length"),
              let count = Int64(raw.trimmingCharacters(in: .whitespaces)), count > 0,
              (response.value(forHTTPHeaderField: "Content-Encoding") ?? "identity").lowercased() == "identity",
              !["text/html", "application/xhtml+xml"].contains(DownloadPolicy.mime(response.mimeType)),
              MediaDiscovery.kind(for: url, mimeType: response.mimeType) != .stream else { return nil }
        return count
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
    private struct Key: Hashable { let url: String; let referer: String? }
    private struct Entry { let expires: TimeInterval; let bytes: Int64? }
    private struct Pending { let id: UUID; let task: Task<Int64?, Never> }
    private var entries: [Key: Entry] = [:]
    private var pending: [Key: Pending] = [:]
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
        if let size = candidate.byteCount, size > 0 { return size }
        let key = Key(url: candidate.url.absoluteString, referer: MediaFileSize.refererOrigin(for: candidate))
        entries = entries.filter { $0.value.expires > now() }
        if let cached = entries[key] { return cached.bytes }
        let request: Pending
        if let existing = pending[key] { request = existing }
        else {
            guard pending.count < DownloadPolicy.maximumCandidates else { return nil }
            let lookup = self.lookup
            // A deselected row must not cancel a check another row is using.
            // The probe itself has an eight-second resource timeout.
            request = Pending(id: UUID(), task: Task { await lookup(candidate) })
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

/// HEAD checks stop at the response headers. YouTube's signed mobile MP4 check
/// uses a GET and cancels once the first bytes confirm the MP4 header.
final class MediaFileSizeProbe: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    enum Result: Equatable, Sendable {
        case available(Int64), accessDenied, rateLimited, unavailable

        var byteCount: Int64? {
            guard case .available(let count) = self else { return nil }
            return count
        }
    }

    private static let mp4HeaderLength = 12
    private let lock = NSLock()
    private let mobileMP4: (url: URL, mimeType: String, bytes: Int64)?
    private var continuation: CheckedContinuation<Result, Never>?
    private var session: URLSession?
    private var cancelled = false
    private var redirects = 0
    private var checkingMP4Header = false
    private var mp4Header = Data()

    private init(mobileMP4: (URL, String, Int64)? = nil) {
        self.mobileMP4 = mobileMP4
    }

    static func lookup(_ candidate: MediaCandidate, configuration: URLSessionConfiguration? = nil) async -> Int64? {
        guard !Task.isCancelled, candidate.kind != .stream,
              MediaDiscovery.kind(for: candidate.url, mimeType: candidate.mimeType) != .stream,
              candidate.url.scheme == "https",
              (try? MediaDiscovery.validatedURL(candidate.url.absoluteString)) != nil else { return nil }
        let result = await MediaFileSizeProbe().lookup(candidate.url, referer: MediaFileSize.refererOrigin(for: candidate),
                                                        configuration: configuration)
        return result.byteCount
    }

    static func checkYouTubeMP4(_ url: URL, mimeType: String, bytes: Int64,
                                configuration: URLSessionConfiguration?) async -> Result {
        guard !Task.isCancelled, bytes >= Int64(mp4HeaderLength),
              YouTubeDiscovery.isSignedMobileMP4URL(url, mimeType: mimeType, bytes: bytes) else { return .unavailable }
        let probe = MediaFileSizeProbe(mobileMP4: (url, mimeType, bytes))
        return await probe.lookup(url, referer: YouTubeDiscovery.mobileReferer, configuration: configuration)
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
        if mobileMP4 != nil { config.httpAdditionalHeaders = nil }
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 8
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: config, delegate: self, delegateQueue: queue)
        self.session = session
        self.continuation = continuation
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = mobileMP4 == nil ? "HEAD" : "GET"
        request.httpShouldHandleCookies = false
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue(referer, forHTTPHeaderField: "Referer")
        if mobileMP4 != nil {
            request.setValue(YouTubeDiscovery.mobileUserAgent, forHTTPHeaderField: "User-Agent")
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
        if let mobileMP4, let http, http.url == mobileMP4.url {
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
        if let mobileMP4, let http, http.url == mobileMP4.url, http.statusCode == 200,
           DownloadPolicy.mime(http.mimeType) == mobileMP4.mimeType,
           http.value(forHTTPHeaderField: "Content-Range") == nil,
           (http.value(forHTTPHeaderField: "Content-Encoding") ?? "identity").lowercased() == "identity",
           http.value(forHTTPHeaderField: "Content-Length") == nil || MediaFileSize.bytes(from: http) == mobileMP4.bytes {
            checkingMP4Header = true
            completionHandler(.allow)
            return
        }
        // Resolve once before cancelling the request; its completion callback
        // cannot replace a valid header result with a cancellation error.
        let size = mobileMP4 == nil ? http.flatMap(MediaFileSize.bytes(from:)) : nil
        finish(size.map(Result.available) ?? .unavailable)
        completionHandler(.cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let mobileMP4, checkingMP4Header else { finish(.unavailable); return }
        mp4Header.append(data.prefix(Self.mp4HeaderLength - mp4Header.count))
        guard mp4Header.count == Self.mp4HeaderLength else { return }
        finish(mp4Header.dropFirst(4).prefix(4).elementsEqual("ftyp".utf8) ? .available(mobileMP4.bytes) : .unavailable)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        finish(.unavailable)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        redirects += 1
        guard mobileMP4 == nil, redirects <= 5, let url = request.url, url.scheme == "https",
              (try? MediaDiscovery.validatedURL(url.absoluteString)) != nil,
              MediaDiscovery.kind(for: url) != .stream else {
            finish(.unavailable)
            completionHandler(nil)
            return
        }
        var safe = request
        safe.httpMethod = "HEAD"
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
