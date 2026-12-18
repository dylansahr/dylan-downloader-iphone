import Foundation
#if DYLAN_SHARE_RUNTIME_TESTS
@testable import DylanDownloader
#endif

struct SafariDownloadedFile: Sendable {
    let url: URL
    let byteCount: Int64
    let downloadedAt = Date()
}

/// One foreground transfer owned by an open Safari action. It has no browser
/// cookies, credential store, background task or shared container.
/// Direct files are copied unchanged. Supported X HLS uses the native
/// passthrough assembler; compressed video/audio are never re-encoded.
final class SafariDownloadTransfer: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let candidate: MediaCandidate
    private let directory: URL
    private let configuration: URLSessionConfiguration?
    private let progressHandler: @Sendable (Int64, Int64) -> Void
    private let diagnostic: @Sendable (DownloadDiagnostics.Update) -> Void
    private let completionHandler: @Sendable (Result<SafariDownloadedFile, Error>) -> Void
    private let lock = NSLock()
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var streamTask: Task<Void, Never>?
    private var started = false
    private var finished = false
    private var discardTemporaryFiles = false
    private var downloadedFile: SafariDownloadedFile?
    private var pendingError: Error?
    private var redirects = 0
    private var checkedResponse = false
    private var progressGate = DownloadProgressGate()

    init(candidate: MediaCandidate,
         configuration: URLSessionConfiguration? = nil, temporaryDirectory: URL? = nil,
         progress: @escaping @Sendable (Int64, Int64) -> Void,
         diagnostic: @escaping @Sendable (DownloadDiagnostics.Update) -> Void = { _ in },
         completion: @escaping @Sendable (Result<SafariDownloadedFile, Error>) -> Void) throws {
        _ = try MediaDiscovery.validatedURL(candidate.url.absoluteString)
        let isStream = candidate.kind == .stream || MediaDiscovery.kind(for: candidate.url, mimeType: candidate.mimeType) == .stream
        guard !isStream || candidate.canAssembleVideo else {
            throw DownloaderError.unsupportedStream
        }
        if candidate.youTubeTracks != nil && !YouTubeDiscovery.canSavePair(candidate) {
            throw YouTubeDiscoveryError.unsupportedPlayback
        }
        self.candidate = candidate
        self.configuration = configuration?.copy() as? URLSessionConfiguration
        self.progressHandler = progress
        self.diagnostic = diagnostic
        self.completionHandler = completion
        directory = (temporaryDirectory ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent("DylanSafari-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        super.init()
    }

    func start() {
        lock.lock()
        guard !finished, !started else { lock.unlock(); return }
        started = true
        if candidate.pixivAnimation != nil {
            streamTask = Task { [self] in
                do {
                    let converted = try await PixivAnimationDownload.download(candidate: candidate, directory: directory,
                        progress: { [weak self] received, expected in
                            self?.reportProgress(received: received, expected: expected)
                        }, configuration: self.configuration ?? .ephemeral, diagnostic: diagnostic)
                    try Task.checkCancellation()
                    guard let size = DownloadDiskStore.fileSize(converted.fileURL), size > 0 else { throw DownloaderError.emptyFile }
                    finish(.success(SafariDownloadedFile(url: converted.fileURL, byteCount: size)))
                } catch { finish(.failure(error)) }
            }
            lock.unlock()
            return
        }
        if candidate.youTubeTracks != nil || candidate.canAssembleVideo || candidate.isInstagramMusicVideo {
            streamTask = Task { [self] in
                do {
                    let url = try await HLSVideoDownload.download(candidate: candidate, directory: directory,
                                                                 progress: { [weak self] received, expected in
                                                                     self?.reportProgress(received: received, expected: expected)
                                                                 }, configuration: self.configuration ?? .ephemeral, diagnostic: diagnostic)
                    try Task.checkCancellation()
                    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
                    guard let size = (attributes[.size] as? NSNumber)?.int64Value, size > 0 else {
                        throw DownloaderError.emptyFile
                    }
                    let namedURL = directory.appendingPathComponent(DownloadDiskStore.assembledVideoFilename(for: candidate))
                    if namedURL != url { try FileManager.default.moveItem(at: url, to: namedURL) }
                    finish(.success(SafariDownloadedFile(url: namedURL, byteCount: size)))
                } catch {
                    finish(.failure(error))
                }
            }
            lock.unlock()
            return
        }
        lock.unlock()
        let configuration = (self.configuration?.copy() as? URLSessionConfiguration) ?? .ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 45
        configuration.timeoutIntervalForResource = 1_800
        configuration.httpMaximumConnectionsPerHost = 1
        let queue = OperationQueue()
        queue.name = "DylanSafariDownload"
        queue.maxConcurrentOperationCount = 1
        let newSession = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
        var request = URLRequest(url: candidate.xOriginalPhotoURL ?? candidate.url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpShouldHandleCookies = false
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        if YouTubeDiscovery.isMobileFile(candidate) {
            request.setValue(YouTubeDiscovery.mobileUserAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        }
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
        diagnostic(.step("Waiting for the server response"))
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
        lock.lock()
        discardTemporaryFiles = true
        lock.unlock()
        cancel()
        try? FileManager.default.removeItem(at: directory)
    }

    private func fail(_ error: Error, cancelling task: URLSessionTask) {
        lock.lock()
        if !finished, pendingError == nil { pendingError = error }
        lock.unlock()
        task.cancel()
    }

    private func finish(_ result: Result<SafariDownloadedFile, Error>) {
        lock.lock()
        guard !finished else {
            let discard = discardTemporaryFiles
            lock.unlock()
            // A cancelled stream may have been finishing an asynchronous
            // filesystem operation when cleanup first removed its directory.
            // Its final callback must remove any resulting temporary residue.
            if discard { try? FileManager.default.removeItem(at: directory) }
            return
        }
        finished = true
        if case .failure = result { discardTemporaryFiles = true }
        let activeSession = session
        let activeStream = streamTask
        session = nil
        task = nil
        streamTask = nil
        downloadedFile = nil
        pendingError = nil
        lock.unlock()
        activeSession?.invalidateAndCancel()
        if case .failure = result {
            activeStream?.cancel()
            try? FileManager.default.removeItem(at: directory)
        }
        completionHandler(result)
    }

    private func reportProgress(received: Int64, expected: Int64) {
        lock.lock()
        let active = !finished && progressGate.shouldReport(received: received, expected: expected)
        lock.unlock()
        if active { progressHandler(received, expected) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        do {
            guard let url = request.url else { throw DownloaderError.invalidURL }
            _ = try MediaDiscovery.validatedURL(url.absoluteString)
            guard MediaDiscovery.kind(for: url) != .stream else { throw DownloaderError.unsupportedStream }
            if YouTubeDiscovery.isMobileFile(candidate), !YouTubeDiscovery.isSameMobileFile(url, as: candidate.url) {
                throw DownloaderError.invalidResponse
            }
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
        lock.lock()
        let active = !finished
        lock.unlock()
        guard active else { return }
        if !checkedResponse {
            checkedResponse = true
            do {
                guard let response = downloadTask.response as? HTTPURLResponse else {
                    throw DownloaderError.invalidResponse
                }
                diagnostic(.step("Received HTTP \(response.statusCode). Checking the response headers"))
                try DownloadDiskStore.validateHeaders(response)
                if candidate.kind == .video && DownloadPolicy.mime(response.mimeType).hasPrefix("image/") {
                    throw DownloaderError.invalidMedia
                }
                if totalBytesExpectedToWrite > 0,
                   let available = (try? FileManager.default.attributesOfFileSystem(forPath: directory.path)[.systemFreeSize] as? NSNumber)?.int64Value {
                    let remaining = max(0, totalBytesExpectedToWrite - totalBytesWritten)
                    if remaining > available { throw DownloaderError.insufficientSpace }
                }
                diagnostic(.step("Downloading the source file"))
            } catch {
                fail(error, cancelling: downloadTask)
                return
            }
        }
        reportProgress(received: totalBytesWritten, expected: totalBytesExpectedToWrite)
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
            reportProgress(received: downloadTask.countOfBytesReceived, expected: downloadTask.countOfBytesExpectedToReceive)
            diagnostic(.step("Verifying the downloaded file after HTTP \(response.statusCode)"))
            let byteCount = try DownloadDiskStore.validate(temporaryURL: location, response: response,
                expectedKind: candidate.kind,
                expectedMP4Bytes: YouTubeDiscovery.isMobileFile(candidate) ? candidate.byteCount : nil)
            let filename = DownloadDiskStore.sourceFilename(response: response, originalURL: candidate.url,
                                                           mimeType: candidate.mimeType, fileURL: location)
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
            if !finished, pendingError == nil { pendingError = error }
            lock.unlock()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didCompleteWithError error: Error?) {
        lock.lock()
        // A missing original can fall back to this photo's observed CDN URL.
        // The new request's URL differs, so this branch can run only once.
        if !finished, self.task === task, var request = task.originalRequest,
           request.url == candidate.xOriginalPhotoURL, candidate.isMissingXPhotoOriginal(task.response) {
            request.url = candidate.url
            let fallback = session.downloadTask(with: request)
            self.task = fallback
            pendingError = nil
            checkedResponse = false
            redirects = 0
            progressGate = DownloadProgressGate()
            lock.unlock()
            diagnostic(.step("Retrying the image at the size listed by the post"))
            fallback.resume()
            return
        }
        let failure = pendingError ?? error
        let file = downloadedFile
        lock.unlock()
        if let failure { finish(.failure(failure)) }
        else if let file { finish(.success(file)) }
        else { finish(.failure(DownloaderError.invalidResponse)) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        diagnostic(.connection(DownloadDiagnostics.connectionTiming(metrics)))
    }
}
