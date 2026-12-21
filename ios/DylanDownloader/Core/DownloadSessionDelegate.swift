import Foundation

enum DownloadEvent: Sendable {
    case progress(UUID, Int, Int64, Int64)
    case diagnostic(UUID, Int, DownloadDiagnostics.Update)
    case completed(UUID, Int, SavedDownload)
    case failed(UUID, Int, String, Bool, String)
    case retryListedXPhoto(UUID, Int)
    case drained

    var id: UUID {
        switch self {
        case .progress(let id, _, _, _), .diagnostic(let id, _, _), .completed(let id, _, _),
             .failed(let id, _, _, _, _), .retryListedXPhoto(let id, _): return id
        case .drained: preconditionFailure("A drain event has no download identifier")
        }
    }
    var taskIdentifier: Int {
        switch self {
        case .progress(_, let task, _, _), .diagnostic(_, let task, _), .completed(_, let task, _),
             .failed(_, let task, _, _, _), .retryListedXPhoto(_, let task): return task
        case .drained: preconditionFailure("A drain event has no task identifier")
        }
    }
}

/// No MainActor hop occurs until the temporary download has been inspected and
/// moved. URLSession may delete its temporary URL as soon as this delegate
/// returns, including when iOS relaunches the app for a background completion.
final class DownloadSessionDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    var deliver: ((DownloadEvent) -> Void)?
    var invalidated: (() -> Void)?
    private let disk: DownloadDiskStore?
    private let lock = NSLock()
    private var contexts: [UUID: DownloadItem] = [:]
    // The following collections are only touched on the serial delegate queue.
    private var finished = Set<Int>()
    private var headerChecked = Set<Int>()
    private var failures: [Int: (message: String, code: String)] = [:]
    private var lastProgress: [Int: Date] = [:]

    init(disk: DownloadDiskStore?) { self.disk = disk }

    static func request(for item: DownloadItem, useCookies: Bool) -> URLRequest {
        let original = item.useListedXPhoto == true ? nil : item.candidate.xOriginalPhotoURL
        var request = URLRequest(url: original ?? item.candidate.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        let mobileFile = YouTubeDiscovery.isMobileFile(item.candidate)
        request.httpShouldHandleCookies = useCookies && !mobileFile
        request.setValue(mobileFile ? YouTubeDiscovery.mobileUserAgent : "DylanDownloader/0.1", forHTTPHeaderField: "User-Agent")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        // Referer contains only the origin, including when Share supplies it.
        if let page = item.candidate.sourcePageURL, var origin = URLComponents(url: page, resolvingAgainstBaseURL: false),
           origin.scheme == "https", origin.user == nil, origin.password == nil {
            origin.path = "/"
            origin.query = nil
            origin.fragment = nil
            request.setValue(origin.string, forHTTPHeaderField: "Referer")
        }
        return request
    }

    static func makeTask(for item: DownloadItem, in session: URLSession, useCookies: Bool,
                         estimatedBytes: Int64? = nil) -> URLSessionDownloadTask {
        let task = session.downloadTask(with: request(for: item, useCookies: useCookies))
        task.taskDescription = item.id.uuidString
        task.priority = URLSessionTask.highPriority
        let headerAllowance: Int64 = 16 * 1_024
        task.countOfBytesClientExpectsToSend = headerAllowance
        // A retry may use a different photo variant. Estimates are hints to
        // the system scheduler, separate from actual response validation.
        if item.useListedXPhoto != true,
           let bytes = estimatedBytes ?? MediaFileSize.knownBytes(for: item.candidate),
           (1...(Int64.max - headerAllowance)).contains(bytes) {
            task.countOfBytesClientExpectsToReceive = bytes + headerAllowance
        }
        return task
    }

    func register(_ items: [DownloadItem]) {
        lock.lock()
        for item in items { contexts[item.id] = item }
        lock.unlock()
    }

    func forget(_ id: UUID) {
        lock.lock(); contexts.removeValue(forKey: id); lock.unlock()
    }

    private func context(_ task: URLSessionTask) -> DownloadItem? {
        guard let text = task.taskDescription, let id = UUID(uuidString: text) else { return nil }
        lock.lock(); let item = contexts[id]; lock.unlock()
        guard item?.taskIdentifier == nil || item?.taskIdentifier == task.taskIdentifier else { return nil }
        return item
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let item = context(downloadTask), failures[downloadTask.taskIdentifier] == nil else { return }
        if !headerChecked.contains(downloadTask.taskIdentifier), let response = downloadTask.response as? HTTPURLResponse {
            deliver?(.diagnostic(item.id, downloadTask.taskIdentifier, .step("Checking HTTP \(response.statusCode) response headers")))
            do {
                try DownloadDiskStore.validateHeaders(response)
                let encoding = response.value(forHTTPHeaderField: "Content-Encoding")?.lowercased() ?? "identity"
                if encoding == "identity", totalBytesExpectedToWrite > 0, let free = disk?.availableBytes(),
                   totalBytesExpectedToWrite - totalBytesWritten > free { throw DownloaderError.insufficientSpace }
                headerChecked.insert(downloadTask.taskIdentifier)
                deliver?(.diagnostic(item.id, downloadTask.taskIdentifier, .step("Downloading the source file")))
            } catch {
                failures[downloadTask.taskIdentifier] = (Self.message(for: error), DownloadDiagnostics.errorCode(error))
                downloadTask.cancel()
                return
            }
        }
        let now = Date()
        if now.timeIntervalSince(lastProgress[downloadTask.taskIdentifier] ?? .distantPast) >= 0.2 {
            lastProgress[downloadTask.taskIdentifier] = now
            deliver?(.progress(item.id, downloadTask.taskIdentifier, totalBytesWritten, totalBytesExpectedToWrite))
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let item = context(downloadTask) else { return }
        finished.insert(downloadTask.taskIdentifier)
        if item.status == .cancelled {
            deliver?(.failed(item.id, downloadTask.taskIdentifier, "", true, "Canceled"))
            return
        }
        if retryListedXPhoto(for: item, task: downloadTask) { return }
        if let failure = failures[downloadTask.taskIdentifier] {
            deliver?(.failed(item.id, downloadTask.taskIdentifier, failure.message, false, failure.code))
            return
        }
        do {
            guard let disk = disk else { throw DownloaderError.storageUnavailable }
            guard let response = downloadTask.response as? HTTPURLResponse else { throw DownloaderError.invalidResponse }
            deliver?(.progress(item.id, downloadTask.taskIdentifier, downloadTask.countOfBytesReceived, downloadTask.countOfBytesExpectedToReceive))
            deliver?(.diagnostic(item.id, downloadTask.taskIdentifier, .step("Checking the downloaded file after HTTP \(response.statusCode)")))
            let result = try disk.commit(temporaryURL: location, item: item, response: response)
            deliver?(.completed(item.id, downloadTask.taskIdentifier, result))
        } catch {
            deliver?(.failed(item.id, downloadTask.taskIdentifier, Self.message(for: error), false, DownloadDiagnostics.errorCode(error)))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        defer {
            finished.remove(task.taskIdentifier)
            headerChecked.remove(task.taskIdentifier)
            failures.removeValue(forKey: task.taskIdentifier)
            lastProgress.removeValue(forKey: task.taskIdentifier)
        }
        guard !finished.contains(task.taskIdentifier), let item = context(task) else { return }
        if retryListedXPhoto(for: item, task: task) { return }
        if let failure = failures[task.taskIdentifier] {
            deliver?(.failed(item.id, task.taskIdentifier, failure.message, false, failure.code))
        } else if let error = error {
            let nsError = error as NSError
            let cancelled = nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
            deliver?(.failed(item.id, task.taskIdentifier, Self.message(for: error), cancelled, DownloadDiagnostics.errorCode(error)))
        } else {
            deliver?(.failed(item.id, task.taskIdentifier, DownloaderError.incompleteFile.localizedDescription, false,
                             DownloadDiagnostics.errorCode(DownloaderError.incompleteFile)))
        }
    }

    func urlSession(_ session: URLSession, taskIsWaitingForConnectivity task: URLSessionTask) {
        guard let item = context(task) else { return }
        deliver?(.diagnostic(item.id, task.taskIdentifier, .step("iOS is waiting for a network connection")))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        guard let item = context(task) else { return }
        deliver?(.diagnostic(item.id, task.taskIdentifier, .connection(DownloadDiagnostics.connectionTiming(metrics))))
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) { deliver?(.drained) }

    func urlSession(_ session: URLSession, didBecomeInvalidWithError error: Error?) {
        if error != nil { invalidated?() }
    }

    private func retryListedXPhoto(for item: DownloadItem, task: URLSessionTask) -> Bool {
        guard item.status == .downloading, item.useListedXPhoto != true,
              task.originalRequest?.url == item.candidate.xOriginalPhotoURL,
              item.candidate.isMissingXPhotoOriginal(task.response) else { return false }
        deliver?(.retryListedXPhoto(item.id, task.taskIdentifier))
        return true
    }

    // Background URLSession follows redirects itself; it does not call a
    // willPerformHTTPRedirection delegate. ATS stays enabled, and this code
    // never attaches manual Cookie/Authorization headers to redirected tasks.
    private static func message(for error: Error) -> String {
        if let known = error as? DownloaderError { return known.localizedDescription }
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain && error.code == NSFileWriteOutOfSpaceError {
            return DownloaderError.insufficientSpace.localizedDescription
        }
        if error.domain == NSURLErrorDomain {
            switch error.code {
            case NSURLErrorTimedOut: return "The transfer timed out waiting for the server."
            case NSURLErrorNotConnectedToInternet: return "The iPhone was offline when the transfer tried to connect."
            case NSURLErrorNetworkConnectionLost: return "The network connection dropped during the transfer."
            case NSURLErrorCannotFindHost: return "The iPhone couldn’t find the media server."
            case NSURLErrorCannotConnectToHost: return "The iPhone couldn’t connect to the media server."
            case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasBadDate, NSURLErrorAppTransportSecurityRequiresSecureConnection:
                return "The website could not establish a trusted HTTPS connection. The app keeps connection security enabled; try the site's current secure link."
            case NSURLErrorCancelled: return "Cancelled"
            case NSURLErrorUserAuthenticationRequired: return DownloaderError.authenticationRequired.localizedDescription
            default: return "iOS could not finish this transfer. Retry or choose a fresh media link."
            }
        }
        // System error descriptions can contain signed URLs or local paths.
        // Keep user-facing failures bounded and free of credential-bearing text.
        return DownloaderError.storageUnavailable.localizedDescription
    }
}
