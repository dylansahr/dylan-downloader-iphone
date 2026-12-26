import BackgroundTasks
import Darwin
import Foundation
import Photos

/// A Share invocation has its own system session and queue snapshot.
struct ShareDownloadInbox {
    static let groupIdentifier = "group.app.dylan.downloader.share-downloads"
    static let sessionPrefix = "com.dylan.downloader.share-downloads.v1."
    private static let originalProcessingIdentifier = "app.dylan.downloader.finish-downloads"
    private static let maximumBatches = 24
    @MainActor private static var processingDenied = false

    static var processingIdentifier: String? {
        let bundle = Bundle.main
        let containingApp: Bundle
        if bundle.bundleURL.pathExtension == "appex" {
            let application = bundle.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
            guard application.pathExtension == "app", let parent = Bundle(url: application) else { return nil }
            containingApp = parent
        } else {
            containingApp = bundle
        }
        let permitted = containingApp.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String] ?? []
        return processingIdentifier(bundleIdentifier: containingApp.bundleIdentifier, permitted: permitted)
    }

    static func processingIdentifier(bundleIdentifier: String?, permitted: [String]) -> String? {
        if let current = bundleIdentifier.map({ $0 + ".finish-downloads" }), permitted.contains(current) {
            return current
        }
        // Some installers preserve the original explicit identifier.
        return permitted.contains(originalProcessingIdentifier) ? originalProcessingIdentifier : nil
    }

    typealias Output = MediaSaveFormat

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

        func claimSession() -> ShareSessionOwnership? {
            ShareSessionOwnership(file: directory.appendingPathComponent(".session-owner"))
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
    func enqueue(_ candidates: [MediaCandidate], output: Output = .original, estimatedBytes: [String: Int64] = [:],
                 configuration: URLSessionConfiguration? = nil, shareRequest: UUID? = nil,
                 saveOriginalInShare: ((URL, Date?) async throws -> Void)? = nil) throws {
        guard !candidates.isEmpty, candidates.count <= DownloadPolicy.maximumCandidates,
              candidates.allSatisfy({ Self.supports($0) && output.supportsBackgroundDownload($0) }),
              Set(candidates.map(\.id)).count == candidates.count,
              batches().count < Self.maximumBatches else { throw DownloaderError.storageUnavailable }
        let id = UUID()
        let folder = directory.appendingPathComponent(id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                               attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        do {
            let batch = try Batch(id: id, directory: folder)
            guard let ownership = batch.claimSession() else { throw DownloaderError.storageUnavailable }
            let items = candidates.map { candidate in
                var item = DownloadItem(candidate: candidate)
                item.autoSaveToPhotos = true
                item.convertToGIF = output.includesGIF && candidate.canConvertToGIF
                item.saveOriginalWithGIF = output.savesVideoWithGIF
                item.includeXPostDetails = output.includesPostDetails ? true : nil
                item.diagnostics = DownloadDiagnostics.Timeline(shareRequest: shareRequest)
                item.diagnostics?.identifyPost(candidate.sourcePageURL)
                item.diagnostics?.record("Queued in the Share sheet")
                return item
            }
            var saveOriginal = saveOriginalInShare
            if configuration == nil {
                let access = PHPhotoLibrary.authorizationStatus(for: .addOnly)
                if access == .authorized || access == .limited {
                    saveOriginal = { url, date in
                        _ = try await PhotoLibrarySaver.save(url, downloadedAt: date, mayRequestAccess: false)
                    }
                }
            }
            let transfer = ShareBackgroundSession(batch: batch, ownership: ownership, group: group, items: items,
                                                  estimatedBytes: estimatedBytes, configuration: configuration,
                                                  saveOriginal: saveOriginal)
            try transfer.start()
            if configuration == nil { Self.scheduleProcessing() }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    @MainActor
    static func scheduleProcessing(earliest: Date? = nil) {
        guard !processingDenied else { return }
        guard let processingIdentifier else {
            processingDenied = true
            DiagnosticsJournal.record(.system, "No Photos processing task is declared in the installed app")
            return
        }
        let request = BGProcessingTaskRequest(identifier: processingIdentifier)
        request.earliestBeginDate = earliest
        do { try BGTaskScheduler.shared.submit(request) }
        catch {
            let code = DownloadDiagnostics.errorCode(error)
            if let failure = error as? BGTaskScheduler.Error, failure.code == .notPermitted {
                processingDenied = true
                DiagnosticsJournal.record(.system, "iOS denied background Photos processing · \(code). Pending saves resume when Kimiko opens.")
            } else {
                DiagnosticsJournal.record(.system, "Could not schedule background Photos processing · " + code)
            }
        }
    }

    private static func isDirectory(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        return values?.isDirectory == true && values?.isSymbolicLink != true
    }
}

/// The app and extension share a single owner for each session snapshot.
/// The kernel releases the lock if iOS terminates the owner.
final class ShareSessionOwnership {
    private let descriptor: Int32

    init?(file: URL) {
        let descriptor = open(file.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { return nil }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor)
            return nil
        }
        self.descriptor = descriptor
    }

    deinit { close(descriptor) }
}

@MainActor
final class ShareBackgroundSession {
    let batch: ShareDownloadInbox.Batch
    private var ownership: ShareSessionOwnership?
    private let configuration: URLSessionConfiguration
    private let bridge: DownloadSessionDelegate
    private let estimatedBytes: [String: Int64]
    private let saveOriginal: ((URL, Date?) async throws -> Void)?
    private var items: [DownloadItem]
    private var session: URLSession?
    private var starter: ShareBackgroundSession?
    private var eventCompletions: [() -> Void] = []
    private var liveIDs: Set<UUID> = []
    private var recoveryCheck: Task<Void, Never>?
    private var savingOriginal = false
    private var triedOriginalSaves = Set<UUID>()
    private var sessionWasInvalidated = false
    private(set) var isCheckingTasks = false
    var onActivityChanged: (() -> Void)?
    var onFinished: (() -> Void)?

    var activeItems: [DownloadItem] { items.filter { liveIDs.contains($0.id) } }

    init(batch: ShareDownloadInbox.Batch, ownership: ShareSessionOwnership, group: String, items: [DownloadItem],
         estimatedBytes: [String: Int64] = [:], configuration: URLSessionConfiguration? = nil,
         saveOriginal: ((URL, Date?) async throws -> Void)? = nil) {
        self.batch = batch
        self.ownership = ownership
        self.items = items
        self.estimatedBytes = estimatedBytes
        self.saveOriginal = saveOriginal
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
        recoverTasks()
    }

    func recoverTasks() {
        guard !isCheckingTasks else { return }
        isCheckingTasks = true
        inspect(connect(), confirmMissing: false)
    }

    private func inspect(_ session: URLSession, confirmMissing: Bool) {
        session.getAllTasks { [weak self] tasks in
            DispatchQueue.main.async { self?.reconcile(tasks, confirmingMissing: confirmMissing) }
        }
    }

    private func reconcile(_ tasks: [URLSessionTask], confirmingMissing: Bool) {
        guard let session else { return }
        recoverCommittedFiles()
        let waiting = items.indices.filter { items[$0].status == .downloading || items[$0].status == .queued }
        liveIDs.removeAll()
        var missing: [Int] = []
        for index in waiting {
            let item = items[index]
            guard let task = tasks.first(where: { $0.taskDescription == item.id.uuidString
                && $0.taskIdentifier == item.taskIdentifier && $0.state != .completed }) else {
                missing.append(index)
                continue
            }
            if task.state == .suspended { task.resume() }
            if task.state == .running {
                liveIDs.insert(item.id)
                items[index].receivedBytes = max(item.receivedBytes, task.countOfBytesReceived)
                if task.countOfBytesExpectedToReceive > 0 { items[index].expectedBytes = task.countOfBytesExpectedToReceive }
            }
        }
        if !missing.isEmpty && !confirmingMissing {
            // Completed tasks can disappear ahead of their file callbacks.
            recoveryCheck = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, let self, let session = self.session else { return }
                self.inspect(session, confirmMissing: true)
            }
        } else {
            for index in missing {
                items[index].status = .failed
                items[index].error = DownloaderError.interrupted.localizedDescription
                items[index].diagnostics?.recordFailure(DownloaderError.interrupted)
                items[index].taskIdentifier = nil
                bridge.forget(items[index].id)
            }
            if !missing.isEmpty { try? batch.disk.save(items) }
            isCheckingTasks = false
            recoveryCheck = nil
        }
        finishIfPossible(confirmedMissing: confirmingMissing && !missing.isEmpty)
        onActivityChanged?()
    }

    private func connect() -> URLSession {
        if let session { return session }
        bridge.register(items)
        bridge.deliver = { [weak self] event in
            DispatchQueue.main.async { self?.receive(event) }
        }
        bridge.invalidated = { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                self.sessionWasInvalidated = true
                if !self.savingOriginal { self.disconnect(invalidate: false) }
            }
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
        guard session != nil else { return }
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
            liveIDs.insert(items[index].id)
            items[index].receivedBytes = bytes
            items[index].expectedBytes = expected
            items[index].diagnostics?.received(bytes, expected: expected)
            onActivityChanged?()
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
                items[index].status = .failed
                items[index].error = DownloaderError.storageUnavailable.localizedDescription
            }
            if items[index].status == .downloading { return }
        case .drained: return
        }
        items[index].taskIdentifier = nil
        liveIDs.remove(items[index].id)
        bridge.forget(items[index].id)
        try? batch.disk.save(items)
        finishIfPossible()
        onActivityChanged?()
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
            liveIDs.remove(items[index].id)
            bridge.forget(items[index].id)
            restored = true
        }
        if restored { try? batch.disk.save(items) }
    }

    private func finishIfPossible(confirmedMissing: Bool = false) {
        saveNextOriginalIfPossible()
        guard items.allSatisfy({ $0.status != .downloading && $0.status != .queued }),
              eventCompletions.isEmpty || confirmedMissing, !savingOriginal else { return }
        if starter != nil, configuration.identifier != nil, items.contains(where: \.awaitingPhotosSave) {
            ShareDownloadInbox.scheduleProcessing()
        }
        disconnect()
    }

    private func saveNextOriginalIfPossible() {
        guard let saveOriginal, !savingOriginal, !sessionWasInvalidated,
              let index = items.firstIndex(where: {
                  $0.awaitingPhotosSave && (!$0.requiresPhotosProcessing || $0.shouldSaveOriginalVideoFirst)
                      && !triedOriginalSaves.contains($0.id)
              }), let file = batch.disk.fileURL(for: items[index]) else { return }
        let item = items[index]
        savingOriginal = true
        triedOriginalSaves.insert(item.id)
        items[index].diagnostics?.record("Saving the background download to Photos")
        Task { @MainActor in
            do {
                try await saveOriginal(file, item.downloadedAt)
                if item.shouldSaveOriginalVideoFirst {
                    items[index].originalVideoSavedToPhotos = true
                } else {
                    items[index].savedToPhotos = true
                    items[index].autoSaveToPhotos = false
                    items[index].filename = nil
                }
                items[index].diagnostics?.record(item.shouldSaveOriginalVideoFirst
                    ? "Original saved. GIF queued for background processing" : "Photos confirmed the save")
                try batch.disk.save(items)
                if !item.shouldSaveOriginalVideoFirst { try? FileManager.default.removeItem(at: batch.disk.jobDirectory(item.id)) }
            } catch {
                items[index].diagnostics?.recordFailure(error)
                items[index].diagnostics?.record("Queued for the app to finish saving to Photos")
            }
            savingOriginal = false
            if sessionWasInvalidated { disconnect(invalidate: false) }
            else { finishIfPossible() }
        }
    }

    private func disconnect(invalidate: Bool = true) {
        guard let session else { return }
        if invalidate { session.finishTasksAndInvalidate() }
        self.session = nil
        recoveryCheck?.cancel()
        recoveryCheck = nil
        isCheckingTasks = false
        liveIDs.removeAll()
        ownership = nil
        starter = nil
        onFinished?()
        let completions = eventCompletions
        eventCompletions.removeAll()
        for complete in completions { complete() }
    }
}
