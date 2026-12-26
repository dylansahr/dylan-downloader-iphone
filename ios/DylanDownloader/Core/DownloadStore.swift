import Foundation
import BackgroundTasks
import Combine
import Photos
import UIKit

@MainActor
final class DownloadStore: ObservableObject {
    static let shared = DownloadStore()
    static let backgroundSessionIdentifier = "com.dylan.downloader.original-downloads.v1"

    @Published private(set) var items: [DownloadItem] = []
    @Published private(set) var shareDownloadsAwaitingDelivery = 0
    @Published private(set) var liveShareDownloads: [DownloadItem] = []
    @Published var notice: String?
    var backgroundCompletionHandler: (() -> Void)? {
        didSet { completeBackgroundEventsIfReady() }
    }

    private var disk: DownloadDiskStore?
    private var session: URLSession!
    private var bridge: DownloadSessionDelegate!
    private let shareInbox: ShareDownloadInbox?
    private var shareSessions: [String: ShareBackgroundSession] = [:]
    private var running: [UUID: URLSessionDownloadTask] = [:]
    private var streamTasks: [UUID: Task<Void, Never>] = [:]
    @Published private(set) var backgroundVideoIDs: Set<UUID> = []
    private struct BackgroundVideo {
        let identifier: String
        var completed: Int64 = 0
        var total: Int64 = 1
        var systemProgress: Progress?
        var finish: ((Bool) -> Void)?
    }
    private var backgroundVideos: [UUID: BackgroundVideo] = [:]
    @Published private(set) var savingPhotoID: UUID?
    private var photoTask: Task<Void, Never>?
    private var photoBackgroundTime: UIBackgroundTaskIdentifier = .invalid
    private var downloadProcessing: BGProcessingTask?
    private var backgroundPhotoCompletions: [() -> Void] = []
    private var backgroundPhotoTimeout: Task<Void, Never>?
    private var isReconciling = true
    private var backgroundEventsDrained = false
    private var lastProgressSave = Date.distantPast

    private let streamConfiguration: URLSessionConfiguration
    private let usesSystemDownloads: Bool

    var pendingShareDownloads: Int { max(0, shareDownloadsAwaitingDelivery - liveShareDownloads.count) }

    var activeDownloadCount: Int {
        items.filter { $0.status == .queued || $0.status == .downloading }.count + liveShareDownloads.count
            + (savingPhotoID == nil ? 0 : 1)
    }

    private init(fixtureDirectory: URL? = nil, fixtureConfiguration: URLSessionConfiguration? = nil,
                 fixtureShareInbox: ShareDownloadInbox? = nil) {
        streamConfiguration = fixtureConfiguration ?? .ephemeral
        usesSystemDownloads = fixtureConfiguration == nil
        shareInbox = fixtureConfiguration == nil ? ShareDownloadInbox.installed() : fixtureShareInbox
        do {
            let storage = try fixtureDirectory.map { try DownloadDiskStore(documentsURL: $0, applicationSupportURL: $0) } ?? DownloadDiskStore.applicationStore()
            disk = storage
            do { items = try storage.load() }
            catch {
                DiagnosticsJournal.record(.failure, "Reading the saved queue · " + DownloadDiagnostics.errorCode(error))
                // Keep the unreadable snapshot for recovery. Saved originals
                // remain in Documents/Downloads and are never removed here.
                let backup = storage.stateURL.deletingLastPathComponent().appendingPathComponent("queue-unreadable-\(UUID().uuidString).json")
                try? FileManager.default.copyItem(at: storage.stateURL, to: backup)
                notice = "The saved queue could not be read. Existing originals remain in the app's private storage."
            }
            for index in items.indices {
                if let recovered = storage.recoveredFile(for: items[index]) {
                    items[index].filename = recovered.filename
                    items[index].receivedBytes = recovered.size
                    items[index].expectedBytes = recovered.size
                    items[index].status = .completed
                    items[index].error = nil
                    items[index].taskIdentifier = nil
                } else if items[index].status == .completed && items[index].savedToPhotos != true {
                    items[index].status = .failed
                    items[index].filename = nil
                    items[index].error = "This file was moved or deleted outside the app. Its queue record remains; retry to download another copy."
                }
            }
        } catch {
            DiagnosticsJournal.record(.failure, "Opening download storage · " + DownloadDiagnostics.errorCode(error))
            notice = DownloaderError.storageUnavailable.localizedDescription
        }

        bridge = DownloadSessionDelegate(disk: disk)
        bridge.register(items)
        bridge.deliver = { [weak self] event in
            // Delegate callbacks use one serial queue. Dispatching all events
            // to this one queue preserves completion/progress/drain order.
            DispatchQueue.main.async { self?.receive(event) }
        }
        let configuration = fixtureConfiguration ?? URLSessionConfiguration.background(withIdentifier: Self.backgroundSessionIdentifier)
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        configuration.waitsForConnectivity = true
        configuration.httpMaximumConnectionsPerHost = DownloadPolicy.maximumConcurrentDownloads
        configuration.timeoutIntervalForRequest = 60
        configuration.httpCookieStorage = .shared
        configuration.httpShouldSetCookies = true
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        let queue = OperationQueue()
        queue.name = "DylanDownloader.background-events"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        session = URLSession(configuration: configuration, delegate: bridge, delegateQueue: queue)
        session.getAllTasks { [weak self] tasks in
            DispatchQueue.main.async { self?.reconcile(tasks) }
        }
    }

    func handleBackgroundEvents(identifier: String, completionHandler: @escaping () -> Void) {
        if identifier.hasPrefix(ShareDownloadInbox.sessionPrefix) {
            receiveShareEvents(identifier: identifier, completion: completionHandler)
            return
        }
        guard identifier == Self.backgroundSessionIdentifier else { completionHandler(); return }
        if let previous = backgroundCompletionHandler {
            backgroundCompletionHandler = { previous(); completionHandler() }
        } else {
            backgroundCompletionHandler = completionHandler
        }
    }

    #if DEBUG
    static func fixtureStore(directory: URL, configuration: URLSessionConfiguration,
                             shareInbox: ShareDownloadInbox? = nil) -> DownloadStore {
        DownloadStore(fixtureDirectory: directory, fixtureConfiguration: configuration, fixtureShareInbox: shareInbox)
    }
    var fixtureActiveStreamCount: Int { streamTasks.count }
    var fixtureSavePhoto: ((URL, Date?, Bool) async throws -> Void)?
    var fixturePhotoContext: (active: Bool, canAdd: Bool, processing: Bool)?
    func fixtureClose() {
        photoTask?.cancel()
        endPhotoBackgroundTime()
        completeBackgroundPhotoEvents()
        session.invalidateAndCancel()
    }
    #endif

    func canContinueInBackground(_ item: DownloadItem) -> Bool {
        !item.candidate.needsMediaAssembly || backgroundVideoIDs.contains(item.id)
    }

    func offersBackgroundDownload(for selection: [MediaCandidate]) -> Bool {
        !selection.isEmpty && selection.allSatisfy { candidate in
            !candidate.needsMediaAssembly || backgroundVideoIdentifierPrefix(for: candidate) != nil
        }
    }

    func resumePendingWork(recoverShareSessions: Bool = false) {
        importSharedDownloads()
        if recoverShareSessions { recoverShareDownloads() }
        pump()
        resumePhotosSaves()
    }

    private func recoverShareDownloads() {
        guard let shareInbox else { return }
        for batch in shareInbox.batches() {
            let transfer = shareSessions[batch.identifier] ?? connectShareSession(batch, in: shareInbox)
            transfer?.recoverTasks()
        }
    }

    private func receiveShareEvents(identifier: String, completion: @escaping () -> Void) {
        let finishDelivery: () -> Void = { [weak self] in
            if let self { self.finishDownloadEvents(completion) }
            else { completion() }
        }
        if let transfer = shareSessions[identifier] {
            transfer.receiveEvents(finishDelivery)
            return
        }
        guard let inbox = shareInbox, let batch = inbox.batch(for: identifier) else {
            finishDelivery()
            return
        }
        if handOffShareDelivery(batch, in: inbox, completion: finishDelivery) { return }

        // iOS can deliver this wake while Share still holds the batch near
        // the end of a transfer. Keep the wake long enough to import its file.
        DiagnosticsJournal.record(.activity, "Waiting for the Share extension to hand off the download")
        Task { @MainActor [weak self] in
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(2))
            while clock.now < deadline {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { break }
                guard let self else { break }
                if self.handOffShareDelivery(batch, in: inbox, completion: finishDelivery) { return }
                if !FileManager.default.fileExists(atPath: batch.directory.path) { break }
            }
            finishDelivery()
        }
    }

    private func handOffShareDelivery(_ batch: ShareDownloadInbox.Batch, in inbox: ShareDownloadInbox,
                                      completion: @escaping () -> Void) -> Bool {
        if let existing = shareSessions[batch.identifier] {
            existing.receiveEvents(completion)
            return true
        }
        var ownership = batch.claimSession()
        guard ownership != nil else { return false }
        let transfer = connectShareSession(batch, in: inbox, ownership: ownership)
        // A finished batch needs to release the lock before Photos import.
        ownership = nil
        if let transfer { transfer.receiveEvents(completion) }
        else { completion() }
        return true
    }

    private func connectShareSession(_ batch: ShareDownloadInbox.Batch, in inbox: ShareDownloadInbox,
                                     ownership: ShareSessionOwnership? = nil) -> ShareBackgroundSession? {
        guard let ownership = ownership ?? batch.claimSession(), let saved = try? batch.disk.load(),
              saved.contains(where: { $0.status == .queued || $0.status == .downloading }) else { return nil }
        let transfer = ShareBackgroundSession(batch: batch, ownership: ownership, group: inbox.group,
                                              items: saved, configuration: usesSystemDownloads ? nil : streamConfiguration)
        let identifier = batch.identifier
        transfer.onActivityChanged = { [weak self] in
            self?.refreshLiveShareDownloads()
            self?.finishProcessingIfIdle()
        }
        transfer.onFinished = { [weak self] in
            guard let self else { return }
            self.shareSessions.removeValue(forKey: identifier)
            self.refreshLiveShareDownloads()
            self.resumePendingWork()
        }
        shareSessions[identifier] = transfer
        return transfer
    }

    private func refreshLiveShareDownloads() {
        liveShareDownloads = shareSessions.values.flatMap(\.activeItems).sorted { $0.createdAt > $1.createdAt }
    }

    private func importSharedDownloads() {
        guard let disk, let shareInbox else { return }
        var pending = 0
        for batch in shareInbox.batches() {
            guard let shared = try? batch.disk.load(), !shared.isEmpty else { continue }
            let waiting = shared.filter { $0.status == .queued || $0.status == .downloading }
            if !waiting.isEmpty {
                pending += waiting.count
                continue
            }
            let known = Set(items.map(\.id))
            var additions = shared.filter { !known.contains($0.id) }
            guard items.count + additions.count <= DownloadPolicy.maximumRecords else {
                pending += additions.count
                continue
            }
            // A completed transfer may still be saving to Photos in Share.
            guard let ownership = batch.claimSession() else {
                pending += additions.count
                continue
            }
            defer { withExtendedLifetime(ownership) {} }
            guard let latest = try? batch.disk.load(),
                  latest.allSatisfy({ $0.status != .queued && $0.status != .downloading }) else {
                pending += additions.count
                continue
            }
            additions = latest.filter { !known.contains($0.id) }
            do {
                for index in additions.indices {
                    additions[index].taskIdentifier = nil
                    if additions[index].status == .completed && additions[index].savedToPhotos != true {
                        let file = try disk.takeSharedFile(for: additions[index], from: batch.disk)
                        additions[index].filename = file.filename
                        additions[index].receivedBytes = file.size
                        additions[index].expectedBytes = file.size
                    }
                }
                let previous = items
                items.insert(contentsOf: additions.reversed(), at: 0)
                guard additions.isEmpty || persist() else {
                    items = previous
                    pending += additions.count
                    continue
                }
                bridge.register(additions)
                try? FileManager.default.removeItem(at: batch.directory)
            } catch {
                pending += additions.count
            }
        }
        if shareDownloadsAwaitingDelivery != pending { shareDownloadsAwaitingDelivery = pending }
    }

    func enqueue(_ candidate: MediaCandidate, cookies: [HTTPCookie] = [], asGIF: Bool? = nil,
                 withOriginalVideo: Bool = false, includeXPostDetails: Bool = false) {
        enqueue([candidate], cookies: cookies, asGIF: asGIF, withOriginalVideo: withOriginalVideo, includeXPostDetails: includeXPostDetails)
    }

    func enqueue(_ candidates: [MediaCandidate], cookies: [HTTPCookie] = [], asGIF: Bool? = nil,
                 withOriginalVideo: Bool = false, includeXPostDetails: Bool = false) {
        guard !candidates.isEmpty else { return }
        guard !includeXPostDetails || candidates.allSatisfy(\.canSaveWithXPostDetails) else {
            notice = XPostExport.Failure.missingDetails.localizedDescription
            return
        }
        guard disk != nil else { notice = DownloaderError.storageUnavailable.localizedDescription; return }
        var activeSources = Set(items.lazy.filter { $0.status == .queued || $0.status == .downloading }.map { $0.candidate.id })
        var queued: [DownloadItem] = []
        var cookiesToStore: [HTTPCookie] = []
        for candidate in candidates {
            let url: URL
            do { url = try MediaDiscovery.validatedURL(candidate.url.absoluteString) }
            catch { notice = error.localizedDescription; continue }
            if candidate.youTubeTracks != nil && !YouTubeDiscovery.canSavePair(candidate) {
                notice = YouTubeDiscoveryError.unsupportedPlayback.localizedDescription
                continue
            }
            guard (candidate.kind != .stream && MediaDiscovery.kind(for: url, mimeType: candidate.mimeType) != .stream) || candidate.canAssembleVideo else {
                notice = DownloaderError.unsupportedStream.localizedDescription
                continue
            }
            guard items.count + queued.count < DownloadPolicy.maximumRecords else {
                notice = "Clear some finished queue records before adding more. Clearing history keeps your downloaded files."
                break
            }
            guard activeSources.insert(candidate.id).inserted else {
                notice = "This link is already in the download queue."
                continue
            }
            let normalized = MediaCandidate(url: url, title: DownloadPolicy.cleanTitle(candidate.title, fallback: MediaDiscovery.title(for: url)),
                                            kind: candidate.kind, sourcePageURL: candidate.sourcePageURL, mimeType: candidate.mimeType,
                                            quality: candidate.quality, animated: candidate.animated, previewURL: candidate.previewURL,
                                            isCover: candidate.isCover, byteCount: candidate.byteCount,
                                            pixivAnimation: candidate.pixivAnimation, youTubeTracks: candidate.youTubeTracks,
                                            hlsVariantURL: candidate.hlsVariantURL, xPostDetails: candidate.xPostDetails,
                                            instagramPostMusic: candidate.isInstagramMusicVideo ? candidate.instagramPostMusic : nil)
            let selectedCookies = candidate.pixivAnimation == nil && candidate.youTubeTracks == nil
                && !candidate.isInstagramMusicVideo && !YouTubeDiscovery.isMobileFile(candidate)
                ? DownloadPolicy.eligibleCookies(cookies, for: url) : []
            var item = DownloadItem(candidate: normalized, requiresBrowserSession: !selectedCookies.isEmpty)
            item.diagnostics = DownloadDiagnostics.Timeline()
            item.diagnostics?.identifyPost(normalized.sourcePageURL)
            item.diagnostics?.record("Waiting for a transfer slot")
            item.autoSaveToPhotos = true
            item.includeXPostDetails = includeXPostDetails ? true : nil
            item.convertToGIF = (asGIF ?? (!includeXPostDetails && candidate.isVideoAnimation)) && candidate.canConvertToGIF
            item.saveOriginalWithGIF = item.convertToGIF == true && withOriginalVideo
            queued.append(item)
            cookiesToStore.append(contentsOf: selectedCookies)
        }
        guard !queued.isEmpty else { return }
        items.insert(contentsOf: queued.reversed(), at: 0)
        // Store the batch in one write before creating any OS-managed transfers.
        guard persist() else {
            for index in queued.indices {
                items[index].status = .failed
                items[index].error = DownloaderError.storageUnavailable.localizedDescription
            }
            return
        }
        for cookie in cookiesToStore { HTTPCookieStorage.shared.setCookie(cookie) }
        bridge.register(queued)
        pump()
    }

    func cancel(_ id: UUID) {
        guard let index = index(id), items[index].status == .queued || items[index].status == .downloading else { return }
        items[index].status = .cancelled
        items[index].error = nil
        items[index].diagnostics?.record("Canceled by the user")
        bridge.register([items[index]])
        running[id]?.cancel()
        streamTasks[id]?.cancel()
        _ = persist()
        if running[id] == nil && streamTasks[id] == nil { pump() }
    }

    func retry(_ id: UUID) {
        guard let index = index(id), items[index].status == .failed || items[index].status == .cancelled else { return }
        guard running[id] == nil, streamTasks[id] == nil else { notice = "The previous transfer is still stopping. Retry in a moment."; return }
        if items[index].savedToPhotos == true {
            notice = "Already saved to Photos."
            return
        }
        if let recovered = disk?.recoveredFile(for: items[index]) {
            items[index].filename = recovered.filename
            items[index].receivedBytes = recovered.size
            items[index].expectedBytes = recovered.size
            items[index].status = .completed
            items[index].error = nil
            _ = persist()
            notice = "This original is already saved. You can export it from its download card."
            return
        }
        if items[index].requiresBrowserSession && eligibleStoredCookies(for: items[index].candidate.url).isEmpty {
            items[index].error = "This download used a browser login that is no longer available. Sign in in the in-app browser and choose the media again."
            notice = items[index].error
            _ = persist()
            return
        }
        items[index].status = .queued
        items[index].receivedBytes = 0
        items[index].expectedBytes = -1
        items[index].filename = nil
        items[index].downloadedAt = nil
        items[index].error = nil
        items[index].taskIdentifier = nil
        items[index].useListedXPhoto = nil
        let postURL = items[index].candidate.sourcePageURL
        items[index].diagnostics = DownloadDiagnostics.Timeline()
        items[index].diagnostics?.identifyPost(postURL)
        items[index].diagnostics?.record("Retry queued")
        guard persist() else {
            items[index].status = .failed
            items[index].error = DownloaderError.storageUnavailable.localizedDescription
            return
        }
        bridge.register([items[index]])
        pump()
    }

    func removeRecord(_ id: UUID) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        guard item.status != .queued, item.status != .downloading, !item.awaitingPhotosSave,
              running[id] == nil, streamTasks[id] == nil, savingPhotoID != id else {
            notice = "This item still has work queued in Downloads."
            return
        }
        items.removeAll { $0.id == id }
        bridge.forget(id)
        _ = persist()
    }

    func fileURL(for item: DownloadItem) -> URL? { item.savedToPhotos == true ? nil : disk?.fileURL(for: item) }

    func saveWithXPostDetails(_ id: UUID) {
        guard savingPhotoID == nil, let index = index(id), items[index].status == .completed,
              MediaSaveFormat.postDetails.supports(items[index].candidate), fileURL(for: items[index]) != nil else { return }
        let previous = items[index]
        if previous.includeXPostDetails != true {
            items[index].includeXPostDetails = true
            items[index].convertToGIF = false
            items[index].saveOriginalWithGIF = false
        }
        items[index].autoSaveToPhotos = true
        items[index].error = nil
        guard persist() else {
            items[index] = previous
            notice = DownloaderError.storageUnavailable.localizedDescription
            return
        }
        resumePhotosSaves()
    }

    func recordDiagnostics(_ update: DownloadDiagnostics.Update, for id: UUID) {
        guard let index = index(id) else { return }
        if items[index].diagnostics == nil { items[index].diagnostics = DownloadDiagnostics.Timeline() }
        items[index].diagnostics?.apply(update)
    }

    func recordPhotoFailure(_ error: Error, message: String, for id: UUID) {
        guard let index = index(id) else { return }
        let postURL = items[index].candidate.sourcePageURL
        if items[index].diagnostics == nil { items[index].diagnostics = DownloadDiagnostics.Timeline() }
        items[index].diagnostics?.identifyPost(postURL)
        items[index].diagnostics?.recordFailure(error)
        items[index].error = message
        _ = persist()
    }

    /// Invoke only after PhotoKit confirms a successful import. Persist the
    /// Photos record BEFORE removing the private temporary original; on a
    /// queue-write failure, keep the original so it can be retried safely.
    func recordedOriginalVideoSave(_ id: UUID) {
        guard let index = index(id) else { return }
        items[index].originalVideoSavedToPhotos = true
        _ = persist()
    }

    func completedPhotosSave(_ id: UUID) {
        guard let index = index(id), items[index].status == .completed,
              let disk, items[index].savedToPhotos != true else { return }
        let original = items[index]
        items[index].savedToPhotos = true
        items[index].filename = nil
        items[index].error = nil
        items[index].diagnostics?.clearFailure()
        items[index].diagnostics?.record("Photos confirmed the save")
        guard persist() else {
            items[index] = original
            return
        }
        try? FileManager.default.removeItem(at: disk.jobDirectory(id))
    }

    func clearFinished() {
        let removed = items.filter { $0.status != .queued && $0.status != .downloading && !$0.awaitingPhotosSave
            && running[$0.id] == nil && streamTasks[$0.id] == nil && savingPhotoID != $0.id }.map(\.id)
        items.removeAll { removed.contains($0.id) }
        for id in removed { bridge.forget(id) }
        _ = persist()
        if pendingShareDownloads > 0 { resumePendingWork() }
    }

    private func index(_ id: UUID) -> Int? { items.firstIndex { $0.id == id } }

    @discardableResult
    private func persist() -> Bool {
        guard let disk = disk else { notice = DownloaderError.storageUnavailable.localizedDescription; return false }
        do { try disk.save(items); return true }
        catch {
            notice = "Queue history could not be updated. Temporary originals remain privately stored until Photos confirms a save."
            return false
        }
    }

    private func eligibleStoredCookies(for url: URL) -> [HTTPCookie] {
        DownloadPolicy.eligibleCookies(HTTPCookieStorage.shared.cookies(for: url) ?? [], for: url)
    }

    /// Assembly keeps the same verified manifest, segment, and muxing pipeline.
    /// On supported iOS versions the system can keep a user-started X stream running.
    private func startStream(_ item: DownloadItem) {
        guard let disk, let position = index(item.id) else { return }
        items[position].status = .downloading
        items[position].taskIdentifier = nil
        recordDiagnostics(.step("Starting media transfer"), for: item.id)
        let traceID = items[position].diagnostics?.id
        guard persist() else { items[position].status = .failed; return }
        let directory = disk.jobDirectory(item.id)
        requestBackgroundVideo(for: item)
        streamTasks[item.id] = Task { @MainActor [weak self] in
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let progress: @Sendable (Int64, Int64) -> Void = { bytes, expected in
                    Task { @MainActor [weak self] in
                        guard let self, let index = self.index(item.id), self.items[index].status == .downloading,
                              self.items[index].diagnostics?.id == traceID else { return }
                        self.items[index].receivedBytes = max(self.items[index].receivedBytes, bytes)
                        self.items[index].expectedBytes = expected
                        self.items[index].diagnostics?.received(bytes, expected: expected)
                    }
                }
                let diagnostic: @Sendable (DownloadDiagnostics.Update) -> Void = { update in
                    Task { @MainActor [weak self] in
                        guard let self, let index = self.index(item.id), self.items[index].status == .downloading,
                              self.items[index].diagnostics?.id == traceID else { return }
                        self.recordDiagnostics(update, for: item.id)
                    }
                }
                let file: URL
                var frames: Int? = nil
                if item.candidate.pixivAnimation != nil {
                    let gif = try await PixivAnimationDownload.download(candidate: item.candidate, directory: directory,
                        progress: progress, configuration: self?.streamConfiguration ?? .ephemeral, diagnostic: diagnostic)
                    file = gif.fileURL
                    frames = gif.frames
                } else {
                    file = try await HLSVideoDownload.download(candidate: item.candidate, directory: directory,
                        progress: progress, configuration: self?.streamConfiguration ?? .ephemeral, diagnostic: diagnostic,
                        segmentProgress: { [weak self] completed, total in
                            Task { @MainActor [weak self] in
                                guard let self, let index = self.index(item.id),
                                      self.items[index].diagnostics?.id == traceID else { return }
                                self.updateBackgroundVideo(id: item.id, completed: completed, total: total)
                            }
                        })
                }
                if Task.isCancelled {
                    try? FileManager.default.removeItem(at: file)
                    throw CancellationError()
                }
                guard let self, let index = self.index(item.id), self.items[index].status == .downloading else {
                    try? FileManager.default.removeItem(at: file); return
                }
                self.items[index].filename = file.lastPathComponent
                self.items[index].receivedBytes = DownloadDiskStore.fileSize(file) ?? 0
                self.items[index].expectedBytes = self.items[index].receivedBytes
                self.items[index].status = .completed
                self.items[index].downloadedAt = Date()
                self.items[index].error = nil
                if let frames { self.items[index].diagnostics?.countFrames(frames, total: frames) }
                self.items[index].diagnostics?.record("Media file is ready")
            } catch {
                if let self, let index = self.index(item.id), self.items[index].status == .downloading {
                    self.items[index].status = error is CancellationError ? .cancelled : .failed
                    self.items[index].error = error is CancellationError ? nil : error.localizedDescription
                    if !(error is CancellationError) { self.items[index].diagnostics?.recordFailure(error) }
                }
            }
            guard let self else { return }
            self.streamTasks.removeValue(forKey: item.id)
            _ = self.persist()
            let succeeded = self.index(item.id).map { self.items[$0].status == .completed } ?? false
            self.resumePendingWork()
            self.finishBackgroundVideo(id: item.id, success: succeeded)
        }
    }

    private func backgroundVideoIdentifierPrefix(for candidate: MediaCandidate) -> String? {
        guard #available(iOS 26.0, *), HLSDownloadPolicy.source(for: candidate) == .x,
              candidate.canAssembleVideo, let bundleID = Bundle.main.bundleIdentifier else { return nil }
        let prefix = bundleID + ".video-download."
        let permitted = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String] ?? []
        return permitted.contains { $0.hasSuffix(".*") && prefix.hasPrefix(String($0.dropLast())) } ? prefix : nil
    }

    private func requestBackgroundVideo(for item: DownloadItem) {
        guard #available(iOS 26.0, *), usesSystemDownloads, UIApplication.shared.applicationState == .active,
              let prefix = backgroundVideoIdentifierPrefix(for: item.candidate) else { return }
        let identifier = prefix + UUID().uuidString
        let scheduler = BGTaskScheduler.shared
        guard scheduler.register(forTaskWithIdentifier: identifier, using: .main, launchHandler: { [weak self] task in
            MainActor.assumeIsolated {
                guard let task = task as? BGContinuedProcessingTask, let self,
                      let activity = self.backgroundVideos[item.id], activity.identifier == identifier else {
                    task.setTaskCompleted(success: false)
                    return
                }
                task.progress.totalUnitCount = activity.total
                task.progress.completedUnitCount = activity.completed
                task.expirationHandler = { [weak self] in
                    Task { @MainActor [weak self] in
                        self?.expireBackgroundVideo(id: item.id, identifier: identifier)
                    }
                }
                self.backgroundVideos[item.id]?.systemProgress = task.progress
                self.backgroundVideos[item.id]?.finish = { success in
                    task.expirationHandler = nil
                    if success { task.progress.completedUnitCount = task.progress.totalUnitCount }
                    task.setTaskCompleted(success: success)
                }
                self.backgroundVideoIDs.insert(item.id)
            }
        }) else { return }

        let request = BGContinuedProcessingTaskRequest(identifier: identifier,
            title: "Downloading X video", subtitle: "Downloading and assembling the video")
        request.strategy = .fail
        backgroundVideos[item.id] = BackgroundVideo(identifier: identifier)
        do { try scheduler.submit(request) }
        catch { backgroundVideos.removeValue(forKey: item.id) }
    }

    private func updateBackgroundVideo(id: UUID, completed: Int, total: Int) {
        guard let activity = backgroundVideos[id], Int64(completed) >= activity.completed else { return }
        backgroundVideos[id]?.total = Int64(total)
        backgroundVideos[id]?.completed = Int64(completed)
        activity.systemProgress?.totalUnitCount = Int64(total)
        activity.systemProgress?.completedUnitCount = Int64(completed)
    }

    private func expireBackgroundVideo(id: UUID, identifier: String) {
        guard backgroundVideos[id]?.identifier == identifier else { return }
        if let index = index(id), items[index].status == .downloading {
            items[index].status = .failed
            items[index].error = "iOS ended the background video download. Retry from Downloads."
            items[index].diagnostics?.recordFailure(DownloaderError.interrupted)
            _ = persist()
        }
        streamTasks[id]?.cancel()
        finishBackgroundVideo(id: id, success: false)
    }

    private func finishBackgroundVideo(id: UUID, success: Bool) {
        guard let activity = backgroundVideos.removeValue(forKey: id) else { return }
        backgroundVideoIDs.remove(id)
        if let finish = activity.finish {
            finish(success)
        } else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: activity.identifier)
        }
    }

    func schedulePendingProcessing(earliest: Date? = nil) {
        let access = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        guard usesSystemDownloads, downloadProcessing == nil,
              shareDownloadsAwaitingDelivery > 0 || ((access == .authorized || access == .limited)
                  && items.contains(where: { $0.awaitingPhotosSave && fileURL(for: $0) != nil })) else { return }
        ShareDownloadInbox.scheduleProcessing(earliest: earliest)
    }

    func runBackgroundProcessing(_ task: BGProcessingTask) {
        guard downloadProcessing == nil else { task.setTaskCompleted(success: false); return }
        downloadProcessing = task
        task.expirationHandler = { [weak self, weak task] in
            Task { @MainActor [weak self, weak task] in
                guard let self, let task, self.downloadProcessing === task else { return }
                self.photoTask?.cancel()
                self.completeProcessing(task, success: false)
            }
        }
        resumePendingWork(recoverShareSessions: true)
    }

    private func finishProcessingIfIdle() {
        guard let task = downloadProcessing, savingPhotoID == nil,
              !shareSessions.values.contains(where: \.isCheckingTasks) else { return }
        completeProcessing(task, success: true)
    }

    private func completeProcessing(_ task: BGProcessingTask, success: Bool) {
        downloadProcessing = nil
        task.expirationHandler = nil
        if UIApplication.shared.applicationState == .background {
            schedulePendingProcessing(earliest: Date().addingTimeInterval(60))
        }
        task.setTaskCompleted(success: success)
    }

    /// The short transfer wake saves originals. Exports can use a separate
    /// iOS processing window.
    func resumePhotosSaves() {
        guard savingPhotoID == nil else { return }
        var isActive = UIApplication.shared.applicationState == .active
        let access = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        var canAddInBackground = access == .authorized || access == .limited
        var hasProcessingTime = downloadProcessing != nil
        #if DEBUG
        if let context = fixturePhotoContext {
            isActive = context.active
            canAddInBackground = context.canAdd
            hasProcessingTime = context.processing
        }
        #endif
        let mayConvert = isActive || hasProcessingTime
        guard isActive || canAddInBackground,
              let (item, file) = items.reversed().lazy.compactMap({ item -> (DownloadItem, URL)? in
                  guard item.awaitingPhotosSave,
                        mayConvert || !item.requiresPhotosProcessing || item.shouldSaveOriginalVideoFirst,
                        let file = self.fileURL(for: item) else { return nil }
                  return (item, file)
              }).first else {
            completeBackgroundPhotoEvents()
            if downloadProcessing == nil && UIApplication.shared.applicationState == .background { schedulePendingProcessing() }
            finishProcessingIfIdle()
            return
        }
        let saveVideoOnly = !mayConvert && item.shouldSaveOriginalVideoFirst
        let hasSessionDeliveryTime = !backgroundPhotoCompletions.isEmpty
        if !hasProcessingTime && !hasSessionDeliveryTime && canAddInBackground &&
            (saveVideoOnly || !item.requiresPhotosProcessing) {
            photoBackgroundTime = UIApplication.shared.beginBackgroundTask(withName: "Save download to Photos") { [weak self] in
                MainActor.assumeIsolated {
                    self?.photoTask?.cancel()
                    self?.endPhotoBackgroundTime()
                }
            }
        }
        guard isActive || hasProcessingTime || hasSessionDeliveryTime || photoBackgroundTime != .invalid else {
            if UIApplication.shared.applicationState == .background { schedulePendingProcessing() }
            return
        }
        savingPhotoID = item.id
        recordDiagnostics(.step("Preparing to save to Photos"), for: item.id)
        photoTask = Task { @MainActor [weak self] in
            do {
                try Task.checkCancellation()
                let metadata = isActive && !item.requiresPhotosProcessing ? await VideoMetadata.displayLabel(for: file) : nil
                if isActive, let frames = await VideoMetadata.gifFrameCount(for: file) {
                    self?.recordDiagnostics(.frames(frames, frames), for: item.id)
                    self?.recordDiagnostics(.step("Verified \(frames) GIF frames in the downloaded file"), for: item.id)
                }
                if item.shouldSaveOriginalVideoFirst {
                    self?.recordDiagnostics(.step("Saving original video to Photos"), for: item.id)
                    try await self?.saveFileToPhotos(file, downloadedAt: item.downloadedAt,
                                                    mayRequestAccess: isActive && UIApplication.shared.applicationState == .active)
                    self?.recordedOriginalVideoSave(item.id)
                }
                if saveVideoOnly {
                    self?.recordDiagnostics(.step("Original saved. GIF queued for background processing"), for: item.id)
                } else {
                    try await self?.finishPhotosSave(item, file: file, metadata: metadata, mayRequestAccess: isActive)
                }
            } catch is CancellationError {
                self?.recordDiagnostics(.step("Waiting for the next Photos processing window"), for: item.id)
            } catch {
                if let self, let index = self.index(item.id) {
                    self.items[index].autoSaveToPhotos = false
                    let message = self.items[index].originalVideoSavedToPhotos == true
                        ? "Video saved to Photos. " + error.localizedDescription + " Retry the GIF from Downloads."
                        : item.includeXPostDetails == true
                        ? error.localizedDescription + " The original is ready in Downloads."
                        : error.localizedDescription
                    self.recordPhotoFailure(error, message: message, for: item.id)
                    if isActive { self.notice = message }
                }
            }
            guard let self else { return }
            self.savingPhotoID = nil
            self.photoTask = nil
            _ = self.persist()
            self.endPhotoBackgroundTime()
            if !Task.isCancelled || UIApplication.shared.applicationState == .active {
                self.resumePhotosSaves()
            } else {
                self.completeBackgroundPhotoEvents()
                self.finishProcessingIfIdle()
            }
        }
    }

    private func finishPhotosSave(_ item: DownloadItem, file: URL, metadata: String?, mayRequestAccess: Bool) async throws {
        try Task.checkCancellation()
        let workFolder = file.deletingLastPathComponent().appendingPathComponent("GIF-Conversion", isDirectory: true)
        if item.requiresPhotosProcessing {
            // An interrupted export may leave a partial file here.
            if FileManager.default.fileExists(atPath: workFolder.path) { try FileManager.default.removeItem(at: workFolder) }
            try FileManager.default.createDirectory(at: workFolder, withIntermediateDirectories: false)
        }
        defer { if item.requiresPhotosProcessing { try? FileManager.default.removeItem(at: workFolder) } }
        let diagnostic: @Sendable (DownloadDiagnostics.Update) -> Void = { [weak self] update in
            Task { @MainActor [weak self] in
                guard self?.savingPhotoID == item.id else { return }
                self?.recordDiagnostics(update, for: item.id)
            }
        }
        var gif: XGIFConverter.Result?
        var postOutput: URL?
        if item.includeXPostDetails == true {
            let saveVideo: (@MainActor (URL) async throws -> Void)?
            if item.shouldSaveVideoFirst {
                saveVideo = { video in
                    self.recordDiagnostics(.step("Importing the video with post details into Photos"), for: item.id)
                    try await self.saveFileToPhotos(video, downloadedAt: item.downloadedAt,
                                                    mayRequestAccess: mayRequestAccess && UIApplication.shared.applicationState == .active)
                    self.recordedOriginalVideoSave(item.id)
                }
            } else {
                saveVideo = nil
            }
            postOutput = try await XPostExport.renderOutput(file, candidate: item.candidate, into: workFolder,
                                                            asGIF: item.convertToGIF == true, savePairedVideo: saveVideo,
                                                            diagnostic: diagnostic)
        } else if item.convertToGIF == true {
            recordDiagnostics(.step("Preparing GIF conversion"), for: item.id)
            gif = try await XGIFConverter.convert(file, into: workFolder, throttleProgress: true, diagnostic: diagnostic) {
                diagnostic(.frames($0, $1))
            }
            if let gif { recordDiagnostics(.frames(gif.frames, gif.frames), for: item.id) }
        }
        try Task.checkCancellation()
        recordDiagnostics(.step("Importing into Photos"), for: item.id)
        try await saveFileToPhotos(postOutput ?? gif?.fileURL ?? file, downloadedAt: item.downloadedAt,
                                   mayRequestAccess: mayRequestAccess && UIApplication.shared.applicationState == .active)
        if let index = index(item.id) {
            if postOutput != nil {
                items[index].measuredMetadata = item.saveOriginalWithGIF == true ? "Video + GIF with X post details" :
                    item.convertToGIF == true ? "GIF with X post details" : "Saved with X post details"
            } else if gif != nil {
                items[index].measuredMetadata = items[index].originalVideoSavedToPhotos == true ? "Original video + animated GIF" : "Animated GIF (converted)"
            } else if let metadata { items[index].measuredMetadata = metadata }
        }
        completedPhotosSave(item.id)
        if let index = index(item.id) { items[index].autoSaveToPhotos = false }
    }

    private func saveFileToPhotos(_ file: URL, downloadedAt: Date?, mayRequestAccess: Bool) async throws {
        #if DEBUG
        if let fixtureSavePhoto {
            try await fixtureSavePhoto(file, downloadedAt, mayRequestAccess)
            return
        }
        #endif
        _ = try await PhotoLibrarySaver.save(file, downloadedAt: downloadedAt, mayRequestAccess: mayRequestAccess)
    }

    private func endPhotoBackgroundTime() {
        let task = photoBackgroundTime
        photoBackgroundTime = .invalid
        if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
    }

    private func pump() {
        guard !isReconciling, disk != nil else { return }
        let canStartAssembly = !usesSystemDownloads || UIApplication.shared.applicationState == .active
        while running.count + streamTasks.count < DownloadPolicy.maximumConcurrentDownloads,
              let index = items.indices.reversed().first(where: {
                  let item = items[$0]
                  return item.status == .queued && running[item.id] == nil && streamTasks[item.id] == nil
                      && (canStartAssembly || !item.candidate.needsMediaAssembly) && canStartAnimation(item)
              }) {
            let item = items[index]
            do { _ = try MediaDiscovery.validatedURL(item.candidate.url.absoluteString) }
            catch {
                items[index].status = .failed
                items[index].error = error.localizedDescription
                _ = persist()
                continue
            }
            if item.requiresBrowserSession && eligibleStoredCookies(for: item.candidate.url).isEmpty {
                items[index].status = .failed
                items[index].error = "The browser session has expired. Sign in in the in-app browser and select this media again."
                _ = persist()
                continue
            }
            if item.candidate.needsMediaAssembly {
                startStream(item)
                continue
            }
            let task = DownloadSessionDelegate.makeTask(for: item, in: session, useCookies: true)
            items[index].taskIdentifier = task.taskIdentifier
            items[index].status = .downloading
            items[index].error = nil
            recordDiagnostics(.step("Waiting for the server response"), for: item.id)
            items[index].diagnostics?.networkTaskID = task.taskIdentifier
            bridge.register([items[index]])
            guard persist() else {
                items[index].status = .failed
                items[index].taskIdentifier = nil
                items[index].error = DownloaderError.storageUnavailable.localizedDescription
                bridge.register([items[index]])
                task.cancel()
                break
            }
            backgroundEventsDrained = false
            running[item.id] = task
            task.resume()
        }
    }

    /// One frame decoder at a time keeps a batch of large animations from
    /// multiplying its working memory. Ordinary downloads keep their slots.
    private func canStartAnimation(_ item: DownloadItem) -> Bool {
        guard item.candidate.pixivAnimation != nil else { return true }
        return !items.contains { streamTasks[$0.id] != nil && $0.candidate.pixivAnimation != nil }
    }

    private func reconcile(_ tasks: [URLSessionTask]) {
        var grouped: [UUID: [URLSessionDownloadTask]] = [:]
        for task in tasks {
            guard let download = task as? URLSessionDownloadTask, let description = task.taskDescription,
                  let id = UUID(uuidString: description), index(id) != nil else { task.cancel(); continue }
            grouped[id, default: []].append(download)
        }
        for index in items.indices {
            let id = items[index].id
            let existing = grouped[id] ?? []
            guard items[index].status == .queued || items[index].status == .downloading else {
                for task in existing { task.cancel() }
                items[index].taskIdentifier = nil
                continue
            }
            let chosen = existing.first(where: { $0.taskIdentifier == items[index].taskIdentifier }) ?? existing.first
            if let task = chosen {
                for other in existing where other.taskIdentifier != task.taskIdentifier { other.cancel() }
                items[index].taskIdentifier = task.taskIdentifier
                items[index].status = .downloading
                if items[index].diagnostics == nil { items[index].diagnostics = DownloadDiagnostics.Timeline() }
                items[index].diagnostics?.networkTaskID = task.taskIdentifier
                running[id] = task
                bridge.register([items[index]])
                if task.state == .suspended { task.resume() }
            } else if items[index].status == .downloading {
                items[index].taskIdentifier = nil
                items[index].status = .failed
                items[index].error = DownloaderError.interrupted.localizedDescription
                items[index].diagnostics?.recordFailure(DownloaderError.interrupted)
            }
        }
        isReconciling = false
        _ = persist()
        pump()
        completeBackgroundEventsIfReady()
        resumePhotosSaves()
    }

    private func receive(_ event: DownloadEvent) {
        if case .drained = event {
            backgroundEventsDrained = true
            completeBackgroundEventsIfReady()
            return
        }
        backgroundEventsDrained = false
        let id = event.id
        guard let index = index(id) else { return }
        if case .diagnostic(_, let taskID, let update) = event {
            guard items[index].diagnostics?.networkTaskID == taskID else { return }
            recordDiagnostics(update, for: id)
            if case .connection = update { _ = persist() }
            return
        }
        guard items[index].taskIdentifier == event.taskIdentifier || items[index].taskIdentifier == nil && isReconciling else { return }
        switch event {
        case .progress(_, _, let received, let expected):
            guard items[index].status == .queued || items[index].status == .downloading else { return }
            items[index].status = .downloading
            items[index].receivedBytes = max(0, received)
            items[index].expectedBytes = expected
            items[index].diagnostics?.received(received, expected: expected)
            if Date().timeIntervalSince(lastProgressSave) > 2 {
                lastProgressSave = Date()
                _ = persist()
            }
        case .completed(_, _, let saved):
            items[index].filename = saved.filename
            items[index].receivedBytes = saved.size
            items[index].expectedBytes = saved.size
            items[index].status = .completed
            items[index].downloadedAt = Date()
            items[index].error = nil
            items[index].taskIdentifier = nil
            items[index].diagnostics?.record("Verified and stored the downloaded file")
            running.removeValue(forKey: id)
            bridge.register([items[index]])
            _ = persist()
            pump()
            resumePhotosSaves()
        case .failed(_, _, let message, let cancelled, let code):
            running.removeValue(forKey: id)
            items[index].taskIdentifier = nil
            if items[index].status != .completed {
                let wasCancelled = cancelled || items[index].status == .cancelled
                items[index].status = wasCancelled ? .cancelled : .failed
                items[index].error = wasCancelled ? nil : message
                if !wasCancelled { items[index].diagnostics?.recordFailureCode(code) }
            }
            bridge.register([items[index]])
            _ = persist()
            pump()
        case .retryListedXPhoto:
            running.removeValue(forKey: id)
            items[index].taskIdentifier = nil
            if items[index].status == .downloading || items[index].status == .queued {
                items[index].useListedXPhoto = true
                items[index].status = .queued
                items[index].receivedBytes = 0
                items[index].expectedBytes = -1
                items[index].diagnostics?.record("Retrying the image at the size listed by the post")
            }
            if !persist(), items[index].status == .queued {
                items[index].status = .failed
                items[index].error = DownloaderError.storageUnavailable.localizedDescription
            }
            bridge.register([items[index]])
            pump()
        case .diagnostic, .drained: break
        }
    }

    private func completeBackgroundEventsIfReady() {
        guard backgroundEventsDrained, !isReconciling, let completion = backgroundCompletionHandler else { return }
        backgroundEventsDrained = false
        backgroundCompletionHandler = nil
        _ = persist()
        finishDownloadEvents(completion)
    }

    private func finishDownloadEvents(_ completion: @escaping () -> Void) {
        // The URLSession wake grants time to handle downloaded files. Keep
        // it until permitted Photos adds settle, even if UIKit grants no
        // separate background task. Release promptly if Photos is unavailable.
        backgroundPhotoCompletions.append(completion)
        resumePendingWork()
        guard !backgroundPhotoCompletions.isEmpty, backgroundPhotoTimeout == nil else { return }
        backgroundPhotoTimeout = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            guard !Task.isCancelled else { return }
            self?.completeBackgroundPhotoEvents()
        }
    }

    private func completeBackgroundPhotoEvents() {
        let completions = backgroundPhotoCompletions
        backgroundPhotoCompletions.removeAll()
        backgroundPhotoTimeout?.cancel()
        backgroundPhotoTimeout = nil
        for complete in completions { complete() }
    }
}
