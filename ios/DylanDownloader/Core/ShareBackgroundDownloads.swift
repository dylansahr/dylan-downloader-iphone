import Foundation

/// A Share invocation has its own system session and queue snapshot. The
/// containing app connects to that session only when iOS delivers its events.
struct ShareDownloadInbox {
    static let groupIdentifier = "group.app.dylan.downloader.share-downloads"
    static let sessionPrefix = "com.dylan.downloader.share-downloads.v1."
    private static let maximumBatches = 24

    let group: String
    let directory: URL

    init(group: String, container: URL) throws {
        self.group = group
        directory = container.appendingPathComponent("ShareDownloads", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                               attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        guard Self.isDirectory(directory) else { throw DownloaderError.storageUnavailable }
    }

    static func installed() -> ShareDownloadInbox? {
        let altStoreGroups = Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] ?? []
        for group in altStoreGroups.filter({ $0.hasPrefix(groupIdentifier + ".") }) + [groupIdentifier] {
            guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { continue }
            if let inbox = try? ShareDownloadInbox(group: group, container: container) { return inbox }
        }
        return nil
    }

    static func supports(_ candidate: MediaCandidate) -> Bool {
        guard candidate.kind == .image || candidate.kind == .video,
              candidate.isDownloadable, !candidate.needsMediaAssembly,
              (try? SharedLinkDiscovery.sharedURL(from: candidate.url.absoluteString)) == candidate.url else { return false }
        // A site can use an opaque path for a complete file. The transfer
        // delegate verifies the actual response, type and length in either case.
        return PhotoLibrarySaver.canSave(candidate.url) || MediaDiscovery.kind(for: candidate.url) == .file
    }

    private var pendingPostFile: URL { directory.appendingPathComponent("pending-post-link") }

    func savePostLink(_ url: URL) throws {
        guard let post = DiagnosticsJournal.postLink(url), XPostDiscovery.isPostURL(post) else {
            throw DownloaderError.invalidURL
        }
        try Data(post.absoluteString.utf8).write(to: pendingPostFile,
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func takePostLink() throws -> URL? {
        let fileManager = FileManager.default
        let claimed = directory.appendingPathComponent("claimed-post-link-" + UUID().uuidString)
        do { try fileManager.moveItem(at: pendingPostFile, to: claimed) }
        catch let issue as CocoaError where issue.code == .fileNoSuchFile || issue.code == .fileReadNoSuchFile {
            return nil
        }
        defer { try? fileManager.removeItem(at: claimed) }
        let values = try claimed.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size > 0, size <= 1_024,
              let text = String(data: try Data(contentsOf: claimed), encoding: .utf8),
              let url = URL(string: text), let post = DiagnosticsJournal.postLink(url), XPostDiscovery.isPostURL(post) else {
            return nil
        }
        return post
    }

    struct Batch {
        let identifier: String
        let directory: URL
        let disk: DownloadDiskStore

        init(id: UUID, directory: URL) throws {
            self.identifier = ShareDownloadInbox.sessionPrefix + id.uuidString
            self.directory = directory
            disk = try DownloadDiskStore(documentsURL: directory, applicationSupportURL: directory)
        }
    }

    func batch(for identifier: String) -> Batch? {
        guard identifier.hasPrefix(Self.sessionPrefix),
              let id = UUID(uuidString: String(identifier.dropFirst(Self.sessionPrefix.count))),
              identifier == Self.sessionPrefix + id.uuidString else { return nil }
        let path = directory.appendingPathComponent(id.uuidString, isDirectory: true)
        guard Self.isDirectory(path) else { return nil }
        return try? Batch(id: id, directory: path)
    }

    func batches() -> [Batch] {
        let paths = (try? FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])) ?? []
        return paths.compactMap { path in
            guard Self.isDirectory(path), let id = UUID(uuidString: path.lastPathComponent), id.uuidString == path.lastPathComponent else { return nil }
            return try? Batch(id: id, directory: path)
        }
    }

    @MainActor
    func enqueue(_ candidates: [MediaCandidate], estimatedBytes: [String: Int64] = [:],
                 configuration: URLSessionConfiguration? = nil, shareRequest: UUID? = nil) throws {
        guard !candidates.isEmpty, candidates.count <= DownloadPolicy.maximumCandidates,
              candidates.allSatisfy(Self.supports), Set(candidates.map(\.id)).count == candidates.count,
              batches().count < Self.maximumBatches else { throw DownloaderError.storageUnavailable }
        let id = UUID()
        let folder = directory.appendingPathComponent(id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                               attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        do {
            let batch = try Batch(id: id, directory: folder)
            let items = candidates.map { candidate in
                var item = DownloadItem(candidate: candidate)
                item.autoSaveToPhotos = true
                item.diagnostics = DownloadDiagnostics.Timeline(shareRequest: shareRequest)
                item.diagnostics?.identifyPost(candidate.sourcePageURL)
                item.diagnostics?.record("Queued in the Share sheet")
                return item
            }
            let transfer = ShareBackgroundSession(batch: batch, group: group, items: items,
                                                  estimatedBytes: estimatedBytes, configuration: configuration)
            try transfer.start()
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    private static func isDirectory(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        return values?.isDirectory == true && values?.isSymbolicLink != true
    }
}

@MainActor
final class ShareBackgroundSession {
    let batch: ShareDownloadInbox.Batch
    private let configuration: URLSessionConfiguration
    private let bridge: DownloadSessionDelegate
    private let estimatedBytes: [String: Int64]
    private var items: [DownloadItem]
    private var session: URLSession?
    private var starter: ShareBackgroundSession?
    private var eventCompletions: [() -> Void] = []
    var onFinished: (() -> Void)?

    init(batch: ShareDownloadInbox.Batch, group: String, items: [DownloadItem],
         estimatedBytes: [String: Int64] = [:], configuration: URLSessionConfiguration? = nil) {
        self.batch = batch
        self.items = items
        self.estimatedBytes = estimatedBytes
        bridge = DownloadSessionDelegate(disk: batch.disk)
        let config = configuration ?? .background(withIdentifier: batch.identifier)
        if configuration == nil { config.sharedContainerIdentifier = group }
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        config.waitsForConnectivity = true
        config.httpMaximumConnectionsPerHost = DownloadPolicy.maximumConcurrentDownloads
        config.timeoutIntervalForRequest = 60
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        self.configuration = config
    }

    func start() throws {
        starter = self
        let session = connect()
        let tasks = items.indices.map { makeTask(at: $0, in: session) }
        do {
            try batch.disk.save(items)
        } catch {
            session.invalidateAndCancel()
            self.session = nil
            starter = nil
            throw error
        }
        for task in tasks { task.resume() }
    }

    func receiveEvents(_ completion: @escaping () -> Void) {
        eventCompletions.append(completion)
        _ = connect()
    }

    private func connect() -> URLSession {
        if let session { return session }
        bridge.register(items)
        bridge.deliver = { [weak self] event in
            DispatchQueue.main.async { self?.receive(event) }
        }
        let callbacks = OperationQueue()
        callbacks.maxConcurrentOperationCount = 1
        callbacks.qualityOfService = .utility
        let session = URLSession(configuration: configuration, delegate: bridge, delegateQueue: callbacks)
        self.session = session
        return session
    }

    private func makeTask(at index: Int, in session: URLSession) -> URLSessionDownloadTask {
        let item = items[index]
        let task = DownloadSessionDelegate.makeTask(for: item, in: session, useCookies: false,
                                                    estimatedBytes: estimatedBytes[item.candidate.id])
        items[index].taskIdentifier = task.taskIdentifier
        items[index].diagnostics?.networkTaskID = task.taskIdentifier
        items[index].status = .downloading
        bridge.register([items[index]])
        return task
    }

    private func receive(_ event: DownloadEvent) {
        if case .drained = event {
            recoverCommittedFiles()
            let completions = eventCompletions
            eventCompletions.removeAll()
            finishIfPossible()
            for complete in completions { complete() }
            return
        }
        guard let index = items.firstIndex(where: { $0.id == event.id && $0.taskIdentifier == event.taskIdentifier }),
              items[index].status == .downloading else { return }
        switch event {
        case .diagnostic(_, _, let update):
            items[index].diagnostics?.apply(update)
            return
        case .progress(_, _, let bytes, let expected):
            items[index].receivedBytes = bytes
            items[index].expectedBytes = expected
            items[index].diagnostics?.received(bytes, expected: expected)
            return
        case .completed(_, _, let file):
            items[index].filename = file.filename
            items[index].receivedBytes = file.size
            items[index].expectedBytes = file.size
            items[index].downloadedAt = Date()
            items[index].status = .completed
            items[index].error = nil
            items[index].diagnostics?.record("Verified and stored the shared download")
        case .failed(_, _, let message, let cancelled, let code):
            items[index].status = cancelled ? .cancelled : .failed
            items[index].error = cancelled ? nil : message
            if !cancelled { items[index].diagnostics?.recordFailureCode(code) }
        case .retryListedXPhoto:
            guard let session else { return }
            items[index].useListedXPhoto = true
            items[index].receivedBytes = 0
            items[index].expectedBytes = -1
            let task = makeTask(at: index, in: session)
            do {
                try batch.disk.save(items)
                task.resume()
            } catch {
                task.cancel()
            }
            return
        case .drained: return
        }
        items[index].taskIdentifier = nil
        bridge.forget(items[index].id)
        try? batch.disk.save(items)
        finishIfPossible()
    }

    private func recoverCommittedFiles() {
        var restored = false
        for index in items.indices where items[index].status == .downloading {
            guard let file = batch.disk.recoveredFile(for: items[index]) else { continue }
            items[index].filename = file.filename
            items[index].receivedBytes = file.size
            items[index].expectedBytes = file.size
            items[index].downloadedAt = Date()
            items[index].status = .completed
            items[index].taskIdentifier = nil
            bridge.forget(items[index].id)
            restored = true
        }
        if restored { try? batch.disk.save(items) }
    }

    private func finishIfPossible() {
        guard items.allSatisfy({ $0.status != .downloading && $0.status != .queued }),
              let session, eventCompletions.isEmpty else { return }
        session.finishTasksAndInvalidate()
        self.session = nil
        starter = nil
        onFinished?()
    }
}
