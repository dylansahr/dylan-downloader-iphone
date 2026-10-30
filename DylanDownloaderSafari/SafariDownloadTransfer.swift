import Foundation

struct SafariDownloadedFile: Sendable {
    let url: URL
    let byteCount: Int64
}

/// One foreground transfer owned by an open Safari action. It has no browser
/// cookies, credential store, retry loop, background task or shared container.
/// Direct files are copied unchanged. Supported X HLS uses the native
/// passthrough assembler; compressed video/audio are never re-encoded.
final class SafariDownloadTransfer: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let candidate: MediaCandidate
    private let directory: URL
    private let progressHandler: @Sendable (Int64, Int64) -> Void
    private let completionHandler: @Sendable (Result<SafariDownloadedFile, Error>) -> Void
    private let lock = NSLock()
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var streamTask: Task<Void, Never>?
    private var started = false
    private var finished = false
    private var downloadedFile: SafariDownloadedFile?
    private var pendingError: Error?
    private var redirects = 0
    private var checkedResponse = false
    private var lastProgressTime = Date.distantPast

    init(candidate: MediaCandidate,
         progress: @escaping @Sendable (Int64, Int64) -> Void,
         completion: @escaping @Sendable (Result<SafariDownloadedFile, Error>) -> Void) throws {
        _ = try MediaDiscovery.validatedURL(candidate.url.absoluteString)
        let isStream = candidate.kind == .stream || MediaDiscovery.kind(for: candidate.url, mimeType: candidate.mimeType) == .stream
        guard !isStream || HLSDownloadPolicy.canDownload(candidate) else {
            throw DownloaderError.unsupportedStream
        }
        self.candidate = candidate
        self.progressHandler = progress
        self.completionHandler = completion
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("DylanSafari-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        super.init()
    }

    func start() {
        lock.lock()
        guard !finished, !started else { lock.unlock(); return }
        started = true
        if HLSDownloadPolicy.canDownload(candidate) {
            streamTask = Task { [self] in
                do {
                    let url = try await HLSVideoDownload.download(candidate: candidate, directory: directory,
                                                                 progress: progressHandler)
                    try Task.checkCancellation()
                    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
                    guard let size = (attributes[.size] as? NSNumber)?.int64Value, size > 0 else {
                        throw DownloaderError.emptyFile
                    }
                    finish(.success(SafariDownloadedFile(url: url, byteCount: size)))
                } catch {
                    finish(.failure(error))
                }
            }
            lock.unlock()
            return
        }
        lock.unlock()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 45
        configuration.timeoutIntervalForResource = 180
        configuration.httpMaximumConnectionsPerHost = 1
        let queue = OperationQueue()
        queue.name = "DylanSafariDownload"
        queue.maxConcurrentOperationCount = 1
        let newSession = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
        var request = URLRequest(url: candidate.url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpShouldHandleCookies = false
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        // An origin is enough for ordinary CDN requests. Never forward the
        // page's query, cookies, credentials or other browsing information.
        if let page = candidate.sourcePageURL,
           let parts = URLComponents(url: page, resolvingAgainstBaseURL: false),
           parts.scheme == "https", let host = parts.host,
           parts.user == nil, parts.password == nil {
            let port = parts.port.map { ":\($0)" } ?? ""
            request.setValue("https://\(host)\(port)/", forHTTPHeaderField: "Referer")
        }
        let newTask = newSession.downloadTask(with: request)
        lock.lock()
        guard !finished, session == nil else {
            lock.unlock()
            newSession.invalidateAndCancel()
            return
        }
        session = newSession
        task = newTask
        lock.unlock()
        newTask.resume()
    }

    func cancel() {
        lock.lock()
        let activeTask = task
        let activeStream = streamTask
        lock.unlock()
        activeTask?.cancel()
        activeStream?.cancel()
        finish(.failure(CancellationError()))
    }

    /// Call after Files has copied the original, or when the action closes.
    func cleanup() {
        cancel()
        try? FileManager.default.removeItem(at: directory)
    }

    private func fail(_ error: Error, cancelling task: URLSessionTask) {
        lock.lock()
        if pendingError == nil { pendingError = error }
        lock.unlock()
        task.cancel()
    }

    private func finish(_ result: Result<SafariDownloadedFile, Error>) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        let activeSession = session
        let activeStream = streamTask
        session = nil
        task = nil
        streamTask = nil
        lock.unlock()
        activeSession?.invalidateAndCancel()
        if case .failure = result {
            activeStream?.cancel()
            try? FileManager.default.removeItem(at: directory)
        }
        completionHandler(result)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        do {
            guard let url = request.url else { throw DownloaderError.invalidURL }
            _ = try MediaDiscovery.validatedURL(url.absoluteString)
            guard MediaDiscovery.kind(for: url) != .stream else { throw DownloaderError.unsupportedStream }
            lock.lock()
            redirects += 1
            let allowed = redirects <= 5 && !finished
            lock.unlock()
            guard allowed else { throw DownloaderError.invalidResponse }
            var clean = request
            clean.httpShouldHandleCookies = false
            for header in ["Cookie", "Authorization", "Proxy-Authorization"] {
                clean.setValue(nil, forHTTPHeaderField: header)
            }
            completionHandler(clean)
        } catch {
            completionHandler(nil)
            fail(error, cancelling: task)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            completionHandler(.performDefaultHandling, nil)
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            fail(DownloaderError.authenticationRequired, cancelling: task)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        if !checkedResponse {
            checkedResponse = true
            do {
                guard let response = downloadTask.response as? HTTPURLResponse else {
                    throw DownloaderError.invalidResponse
                }
                try DownloadDiskStore.validateHeaders(response)
                if candidate.kind == .video && DownloadPolicy.mime(response.mimeType).hasPrefix("image/") {
                    throw DownloaderError.invalidMedia
                }
                if totalBytesExpectedToWrite > 0,
                   let available = (try? FileManager.default.attributesOfFileSystem(forPath: directory.path)[.systemFreeSize] as? NSNumber)?.int64Value {
                    let remaining = max(0, totalBytesExpectedToWrite - totalBytesWritten)
                    if remaining > available { throw DownloaderError.insufficientSpace }
                }
            } catch {
                fail(error, cancelling: downloadTask)
                return
            }
        }
        let now = Date()
        if now.timeIntervalSince(lastProgressTime) >= 0.15 || totalBytesWritten == totalBytesExpectedToWrite {
            lastProgressTime = now
            progressHandler(totalBytesWritten, totalBytesExpectedToWrite)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        lock.lock()
        let alreadyFinished = finished
        lock.unlock()
        guard !alreadyFinished else { return }
        do {
            guard let response = downloadTask.response as? HTTPURLResponse else {
                throw DownloaderError.invalidResponse
            }
            let byteCount = try DownloadDiskStore.validate(temporaryURL: location,
                                                          response: response,
                                                          expectedKind: candidate.kind)
            let pathName = response.url?.lastPathComponent ?? candidate.url.lastPathComponent
            let disposition = response.value(forHTTPHeaderField: "Content-Disposition") ?? ""
            let namedByServer = disposition.range(of: #"(?:^|;)\s*filename\*?\s*="#,
                                                   options: [.regularExpression, .caseInsensitive]) != nil
            let rawName = namedByServer ? (response.suggestedFilename ?? pathName) : (pathName.isEmpty ? "download" : pathName)
            let filename = DownloadDiskStore.filename(rawName,
                                                     mimeType: response.mimeType ?? candidate.mimeType)
            let destination = directory.appendingPathComponent(filename, isDirectory: false)
            try FileManager.default.moveItem(at: location, to: destination)
            let file = SafariDownloadedFile(url: destination, byteCount: byteCount)
            lock.lock()
            let keepFile = !finished
            if keepFile { downloadedFile = file }
            lock.unlock()
            if !keepFile { try? FileManager.default.removeItem(at: destination) }
        } catch {
            lock.lock()
            if pendingError == nil { pendingError = error }
            lock.unlock()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didCompleteWithError error: Error?) {
        lock.lock()
        let failure = pendingError ?? error
        let file = downloadedFile
        lock.unlock()
        if let failure { finish(.failure(failure)) }
        else if let file { finish(.success(file)) }
        else { finish(.failure(DownloaderError.invalidResponse)) }
    }
}
