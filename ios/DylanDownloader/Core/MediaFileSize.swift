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

/// HEAD only. Stop at the response headers even if a server tries to send a
/// body, so checking a large video cannot silently download that video.
final class MediaFileSizeProbe: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let exactMobileMP4URL: URL?
    private var continuation: CheckedContinuation<Int64?, Never>?
    private var session: URLSession?
    private var cancelled = false
    private var redirects = 0

    private init(exactMobileMP4URL: URL?) {
        self.exactMobileMP4URL = exactMobileMP4URL
    }

    static func lookup(_ candidate: MediaCandidate, configuration: URLSessionConfiguration? = nil,
                       requireExactMobileMP4: Bool = false) async -> Int64? {
        guard !Task.isCancelled, candidate.kind != .stream,
              MediaDiscovery.kind(for: candidate.url, mimeType: candidate.mimeType) != .stream,
              candidate.url.scheme == "https",
              (try? MediaDiscovery.validatedURL(candidate.url.absoluteString)) != nil else { return nil }
        if requireExactMobileMP4 && !YouTubeDiscovery.isMobileFile(candidate) { return nil }
        let probe = MediaFileSizeProbe(exactMobileMP4URL: requireExactMobileMP4 ? candidate.url : nil)
        return await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { probe.start(candidate, configuration: configuration, continuation: $0) }
        }, onCancel: { probe.cancel() })
    }

    private func start(_ candidate: MediaCandidate, configuration: URLSessionConfiguration?,
                       continuation: CheckedContinuation<Int64?, Never>) {
        lock.lock()
        guard !cancelled else { lock.unlock(); continuation.resume(returning: nil); return }
        let config = (configuration?.copy() as? URLSessionConfiguration) ?? .ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        if exactMobileMP4URL != nil { config.httpAdditionalHeaders = nil }
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 8
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: config, delegate: self, delegateQueue: queue)
        self.session = session
        self.continuation = continuation
        var request = URLRequest(url: candidate.url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "HEAD"
        request.httpShouldHandleCookies = false
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue(MediaFileSize.refererOrigin(for: candidate), forHTTPHeaderField: "Referer")
        if exactMobileMP4URL != nil {
            request.setValue(YouTubeDiscovery.mobileUserAgent, forHTTPHeaderField: "User-Agent")
        }
        let task = session.dataTask(with: request)
        lock.unlock()
        task.resume()
    }

    private func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
        finish(nil)
    }

    private func finish(_ size: Int64?) {
        lock.lock()
        let continuation = self.continuation
        let session = self.session
        self.continuation = nil
        self.session = nil
        lock.unlock()
        session?.invalidateAndCancel()
        continuation?.resume(returning: size)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let size = (response as? HTTPURLResponse).flatMap { response -> Int64? in
            if let exactMobileMP4URL {
                guard response.url == exactMobileMP4URL, DownloadPolicy.mime(response.mimeType) == "video/mp4",
                      response.value(forHTTPHeaderField: "Content-Range") == nil else { return nil }
            }
            return MediaFileSize.bytes(from: response)
        }
        // Resolve once before cancelling the request; its completion callback
        // cannot replace a valid header result with a cancellation error.
        finish(size)
        completionHandler(.cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        finish(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        finish(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        redirects += 1
        guard exactMobileMP4URL == nil, redirects <= 5, let url = request.url, url.scheme == "https",
              (try? MediaDiscovery.validatedURL(url.absoluteString)) != nil,
              MediaDiscovery.kind(for: url) != .stream else {
            finish(nil)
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
            finish(nil)
        }
        #else
        completionHandler(.cancelAuthenticationChallenge, nil)
        finish(nil)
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
