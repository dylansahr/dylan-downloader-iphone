import Foundation

/// Shared by the app and Safari extension. The archive is downloaded to disk
/// with a hard byte cap, converted from its actual frames, then removed.
enum PixivAnimationDownload {
    static func download(candidate: MediaCandidate, directory: URL,
                         progress: @escaping @Sendable (Int64, Int64) -> Void,
                         configuration: URLSessionConfiguration = .ephemeral,
                         diagnostic: @escaping @Sendable (DownloadDiagnostics.Update) -> Void = { _ in }) async throws -> UgoiraGIFConverter.Result {
        try Task.checkCancellation()
        guard directory.isFileURL, let animation = candidate.pixivAnimation,
              animation.zipURL == candidate.url, let page = candidate.sourcePageURL,
              isArchiveURL(candidate.url, for: page) else { throw DownloaderError.invalidURL }
        if let advertised = candidate.byteCount, advertised > Int64(UgoiraZIPArchive.maximumArchiveBytes) {
            throw UgoiraGIFConverter.ConversionError.tooLarge
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent("ugoira-source-\(UUID().uuidString).zip")
        let transfer = PixivArchiveTransfer(url: candidate.url, sourcePage: page, destination: destination,
                                            configuration: configuration, progress: progress)
        diagnostic(.step("Downloading the archive for \(animation.frames.count) animation frames"))
        let archive = try await transfer.fetch()
        defer { try? FileManager.default.removeItem(at: archive) }
        try Task.checkCancellation()
        let result = try await UgoiraGIFConverter.convert(input: archive, animation: animation, into: directory,
                                                         diagnostic: diagnostic)
        if Task.isCancelled {
            try? FileManager.default.removeItem(at: result.fileURL)
            throw CancellationError()
        }
        return result
    }

    fileprivate static func isArchiveURL(_ url: URL, for page: URL) -> Bool {
        PixivPostDiscovery.postID(for: page) != nil &&
            PixivPostDiscovery.isMediaURL(url, for: page) &&
            url.path.contains("/img-zip-ugoira/") && url.pathExtension.lowercased() == "zip"
    }
}

private final class PixivArchiveTransfer: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let url: URL
    private let sourcePage: URL
    private let destination: URL
    private let configuration: URLSessionConfiguration
    private let progress: @Sendable (Int64, Int64) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, Error>?
    private var terminalResult: Result<URL, Error>?
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var downloadedURL: URL?
    private var started = false
    private var redirects = 0
    private var checkedResponse = false
    private var progressGate = DownloadProgressGate()
    private static let maximumBytes = Int64(UgoiraZIPArchive.maximumArchiveBytes)

    init(url: URL, sourcePage: URL, destination: URL, configuration: URLSessionConfiguration,
         progress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.url = url
        self.sourcePage = sourcePage
        self.destination = destination
        self.configuration = (configuration.copy() as? URLSessionConfiguration) ?? .ephemeral
        self.progress = progress
        super.init()
    }

    func fetch() async throws -> URL {
        try Task.checkCancellation()
        let file = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in start(continuation) }
        } onCancel: { cancel() }
        // Cancellation may race the delegate's single successful completion.
        if Task.isCancelled {
            try? FileManager.default.removeItem(at: file)
            throw CancellationError()
        }
        return file
    }

    private func start(_ continuation: CheckedContinuation<URL, Error>) {
        lock.lock()
        if let terminalResult {
            lock.unlock()
            continuation.resume(with: terminalResult)
            return
        }
        guard !started else {
            lock.unlock()
            continuation.resume(throwing: DownloaderError.invalidResponse)
            return
        }
        started = true
        self.continuation = continuation
        lock.unlock()

        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.httpAdditionalHeaders = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 45
        configuration.timeoutIntervalForResource = 1_800
        configuration.httpMaximumConnectionsPerHost = 1
        configuration.waitsForConnectivity = false
        let queue = OperationQueue()
        queue.name = "KimikoPixivAnimationArchive"
        queue.maxConcurrentOperationCount = 1
        let newSession = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
        let newTask = newSession.downloadTask(with: cleanRequest(for: url))
        lock.lock()
        guard terminalResult == nil else {
            lock.unlock()
            newSession.invalidateAndCancel()
            return
        }
        session = newSession
        task = newTask
        lock.unlock()
        newTask.resume()
    }

    private func cleanRequest(for url: URL) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 45)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue("application/zip, application/octet-stream;q=0.9", forHTTPHeaderField: "Accept")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        // Only the origin is sent. Artwork queries, cookies and account
        // credentials are never forwarded to an archive CDN or redirect.
        request.setValue("https://www.pixiv.net/", forHTTPHeaderField: "Referer")
        return request
    }

    private func cancel() { finish(.failure(CancellationError())) }

    private func isActive() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return terminalResult == nil
    }

    private func finish(_ result: Result<URL, Error>) {
        lock.lock()
        guard terminalResult == nil else { lock.unlock(); return }
        terminalResult = result
        let continuation = self.continuation
        let session = self.session
        self.continuation = nil
        self.session = nil
        task = nil
        downloadedURL = nil
        lock.unlock()
        switch result {
        case .success:
            session?.finishTasksAndInvalidate()
        case .failure:
            session?.invalidateAndCancel()
            try? FileManager.default.removeItem(at: destination)
        }
        continuation?.resume(with: result)
    }

    private func validate(_ response: HTTPURLResponse) throws {
        guard let url = response.url, PixivAnimationDownload.isArchiveURL(url, for: sourcePage) else {
            throw DownloaderError.invalidResponse
        }
        if response.statusCode == 401 || response.statusCode == 403 { throw DownloaderError.authenticationRequired }
        guard response.statusCode == 200 else {
            if response.statusCode == 206 { throw DownloaderError.incompleteFile }
            throw DownloaderError.httpStatus(response.statusCode)
        }
        let mime = DownloadPolicy.mime(response.mimeType)
        if mime == "text/html" || mime == "application/xhtml+xml" { throw DownloaderError.htmlInsteadOfFile }
        guard ["", "application/zip", "application/x-zip", "application/x-zip-compressed",
               "application/octet-stream", "binary/octet-stream"].contains(mime) else { throw DownloaderError.invalidMedia }
        let encoding = response.value(forHTTPHeaderField: "Content-Encoding")?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard encoding == nil || encoding == "identity" else { throw DownloaderError.invalidResponse }
        guard response.expectedContentLength <= Self.maximumBytes else { throw UgoiraGIFConverter.ConversionError.tooLarge }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard isActive() else { return }
        do {
            guard totalBytesWritten >= 0, totalBytesWritten <= Self.maximumBytes,
                  totalBytesExpectedToWrite <= Self.maximumBytes else { throw UgoiraGIFConverter.ConversionError.tooLarge }
            if !checkedResponse {
                guard let response = downloadTask.response as? HTTPURLResponse else { throw DownloaderError.invalidResponse }
                try validate(response)
                checkedResponse = true
            }
            lock.lock()
            let shouldReport = terminalResult == nil && progressGate.shouldReport(received: totalBytesWritten,
                                                                                 expected: totalBytesExpectedToWrite)
            lock.unlock()
            if shouldReport { progress(totalBytesWritten, totalBytesExpectedToWrite) }
        } catch { finish(.failure(error)) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        guard isActive() else {
            try? FileManager.default.removeItem(at: location)
            return
        }
        do {
            guard let response = downloadTask.response as? HTTPURLResponse else { throw DownloaderError.invalidResponse }
            try validate(response)
            let values = try location.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true, let count = values.fileSize, count > 0 else { throw DownloaderError.emptyFile }
            guard count <= UgoiraZIPArchive.maximumArchiveBytes else { throw UgoiraGIFConverter.ConversionError.tooLarge }
            if response.expectedContentLength >= 0, Int64(count) != response.expectedContentLength {
                throw DownloaderError.incompleteFile
            }
            let input = try FileHandle(forReadingFrom: location)
            let signature: Data?
            do {
                signature = try input.read(upToCount: 4)
                try input.close()
            } catch {
                try? input.close()
                throw error
            }
            guard signature == Data([0x50, 0x4b, 0x03, 0x04]) else { throw UgoiraGIFConverter.ConversionError.invalidArchive }
            try FileManager.default.moveItem(at: location, to: destination)
            lock.lock()
            let keep = terminalResult == nil
            if keep { downloadedURL = destination }
            lock.unlock()
            // The move can finish after cancellation removed an earlier path.
            // A late delegate callback must not recreate an orphaned ZIP.
            if !keep { try? FileManager.default.removeItem(at: destination) }
        } catch {
            try? FileManager.default.removeItem(at: location)
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let file = downloadedURL
        let active = terminalResult == nil
        lock.unlock()
        guard active else { return }
        if let error { finish(.failure(error)) }
        else if let file { finish(.success(file)) }
        else { finish(.failure(DownloaderError.invalidResponse)) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        lock.lock()
        redirects += 1
        let allowed = terminalResult == nil && redirects <= 5 &&
            request.url.map { PixivAnimationDownload.isArchiveURL($0, for: sourcePage) } == true
        lock.unlock()
        guard allowed, let url = request.url else {
            completionHandler(nil)
            finish(.failure(DownloaderError.invalidResponse))
            return
        }
        completionHandler(cleanRequest(for: url))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        handle(challenge, completionHandler: completionHandler)
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        handle(challenge, completionHandler: completionHandler)
    }

    private func handle(_ challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            completionHandler(.performDefaultHandling, nil)
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            finish(.failure(DownloaderError.authenticationRequired))
        }
    }
}
