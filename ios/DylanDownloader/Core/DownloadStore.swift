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
    @Published var notice: String?
    var backgroundCompletionHandler: (() -> Void)? {
        didSet { completeBackgroundEventsIfReady() }
    }

    private var disk: DownloadDiskStore?
    private var session: URLSession!
    private var bridge: DownloadSessionDelegate!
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
    private var isReconciling = true
    private var backgroundEventsDrained = false
    private var lastProgressSave = Date.distantPast

    private let streamConfiguration: URLSessionConfiguration
    private let usesSystemDownloads: Bool

    private init(fixtureDirectory: URL? = nil, fixtureConfiguration: URLSessionConfiguration? = nil) {
        streamConfiguration = fixtureConfiguration ?? .ephemeral
        usesSystemDownloads = fixtureConfiguration == nil
        do {
            let storage = try fixtureDirectory.map { try DownloadDiskStore(documentsURL: $0, applicationSupportURL: $0) } ?? DownloadDiskStore.applicationStore()
            disk = storage
            do { items = try storage.load() }
            catch {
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
        guard identifier == Self.backgroundSessionIdentifier else { completionHandler(); return }
        if let previous = backgroundCompletionHandler {
            backgroundCompletionHandler = { previous(); completionHandler() }
        } else {
            backgroundCompletionHandler = completionHandler
        }
    }

    #if DEBUG
    static func fixtureStore(directory: URL, configuration: URLSessionConfiguration) -> DownloadStore {
        DownloadStore(fixtureDirectory: directory, fixtureConfiguration: configuration)
    }
    var fixtureActiveStreamCount: Int { streamTasks.count }
    func fixtureClose() { session.invalidateAndCancel() }
    #endif

    func canContinueInBackground(_ item: DownloadItem) -> Bool {
        !item.candidate.needsMediaAssembly || backgroundVideoIDs.contains(item.id)
    }

    func offersBackgroundDownload(for selection: [MediaCandidate]) -> Bool {
        !selection.isEmpty && selection.allSatisfy { candidate in
            !candidate.needsMediaAssembly || backgroundVideoIdentifierPrefix(for: candidate) != nil
        }
    }

    func resumePendingWork() {
        pump()
        resumePhotosSaves()
    }

    func enqueue(_ candidate: MediaCandidate, cookies: [HTTPCookie] = [], asGIF: Bool? = nil, withOriginalVideo: Bool = false) {
        enqueue([candidate], cookies: cookies, asGIF: asGIF, withOriginalVideo: withOriginalVideo)
    }

    func enqueue(_ candidates: [MediaCandidate], cookies: [HTTPCookie] = [], asGIF: Bool? = nil, withOriginalVideo: Bool = false) {
        guard !candidates.isEmpty else { return }
        guard disk != nil else { notice = DownloaderError.storageUnavailable.localizedDescription; return }
        var activeURLs = Set(items.lazy.filter { $0.status == .queued || $0.status == .downloading }.map { $0.candidate.url })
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
            guard activeURLs.insert(url).inserted else {
                notice = "This link is already in the download queue."
                continue
            }
            let normalized = MediaCandidate(url: url, title: DownloadPolicy.cleanTitle(candidate.title, fallback: MediaDiscovery.title(for: url)),
                                            kind: candidate.kind, sourcePageURL: candidate.sourcePageURL, mimeType: candidate.mimeType,
                                            quality: candidate.quality, animated: candidate.animated, previewURL: candidate.previewURL,
                                            isCover: candidate.isCover, byteCount: candidate.byteCount,
                                            pixivAnimation: candidate.pixivAnimation, youTubeTracks: candidate.youTubeTracks,
                                            hlsVariantURL: candidate.hlsVariantURL)
            let selectedCookies = candidate.pixivAnimation == nil && candidate.youTubeTracks == nil && !YouTubeDiscovery.isMobileFile(candidate)
                ? DownloadPolicy.eligibleCookies(cookies, for: url) : []
            var item = DownloadItem(candidate: normalized, requiresBrowserSession: !selectedCookies.isEmpty)
            item.diagnostics = DownloadDiagnostics.Timeline()
            item.diagnostics?.record("Waiting for a transfer slot")
            item.autoSaveToPhotos = true
            item.convertToGIF = (asGIF ?? candidate.isVideoAnimation) && candidate.canConvertToGIF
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
        items[index].diagnostics = DownloadDiagnostics.Timeline()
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
        guard item.status != .queued, item.status != .downloading, running[id] == nil, streamTasks[id] == nil, savingPhotoID != id else {
            notice = "Cancel this transfer before removing its queue record."
            return
        }
        items.removeAll { $0.id == id }
        bridge.forget(id)
        _ = persist()
    }

    func fileURL(for item: DownloadItem) -> URL? { item.savedToPhotos == true ? nil : disk?.fileURL(for: item) }

    func recordDiagnostics(_ update: DownloadDiagnostics.Update, for id: UUID) {
        guard let index = index(id) else { return }
        if items[index].diagnostics == nil { items[index].diagnostics = DownloadDiagnostics.Timeline() }
        items[index].diagnostics?.apply(update)
    }

    func recordPhotoFailure(_ error: Error, message: String, for id: UUID) {
        guard let index = index(id) else { return }
        if items[index].diagnostics == nil { items[index].diagnostics = DownloadDiagnostics.Timeline() }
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
        let removed = items.filter { $0.status != .queued && $0.status != .downloading && running[$0.id] == nil && streamTasks[$0.id] == nil && savingPhotoID != $0.id }.map(\.id)
        items.removeAll { removed.contains($0.id) }
        for id in removed { bridge.forget(id) }
        _ = persist()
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

    /// A completed transfer can go to Photos while the app is in the background
    /// if Photos access was already granted. Prompts and GIF conversion wait.
    func resumePhotosSaves() {
        guard savingPhotoID == nil else { return }
        let isActive = UIApplication.shared.applicationState == .active
        let access = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        let canAddInBackground = access == .authorized || access == .limited
        guard isActive || canAddInBackground,
              let item = items.reversed().first(where: {
                  $0.status == .completed && $0.autoSaveToPhotos == true && $0.savedToPhotos != true
                      && (isActive || $0.convertToGIF != true)
              }),
              let file = fileURL(for: item) else { return }
        if canAddInBackground && item.convertToGIF != true {
            photoBackgroundTime = UIApplication.shared.beginBackgroundTask(withName: "Save download to Photos") { [weak self] in
                MainActor.assumeIsolated {
                    self?.photoTask?.cancel()
                    self?.endPhotoBackgroundTime()
                }
            }
        }
        guard isActive || photoBackgroundTime != .invalid else { return }
        savingPhotoID = item.id
        recordDiagnostics(.step("Inspecting the downloaded file before saving"), for: item.id)
        photoTask = Task { @MainActor [weak self] in
            do {
                try Task.checkCancellation()
                let metadata = await VideoMetadata.displayLabel(for: file)
                if let frames = await VideoMetadata.gifFrameCount(for: file) {
                    self?.recordDiagnostics(.frames(frames, frames), for: item.id)
                    self?.recordDiagnostics(.step("Verified \(frames) GIF frames in the downloaded file"), for: item.id)
                }
                if item.convertToGIF == true, item.saveOriginalWithGIF == true, item.originalVideoSavedToPhotos != true {
                    self?.recordDiagnostics(.step("Saving original video to Photos"), for: item.id)
                    _ = try await PhotoLibrarySaver.save(file, downloadedAt: item.downloadedAt,
                        mayRequestAccess: UIApplication.shared.applicationState == .active)
                    self?.recordedOriginalVideoSave(item.id)
                }
                var gif: XGIFConverter.Result? = nil
                if item.convertToGIF == true {
                    self?.recordDiagnostics(.step("Preparing GIF conversion"), for: item.id)
                    let diagnostic: @Sendable (DownloadDiagnostics.Update) -> Void = { [weak self] update in
                        Task { @MainActor [weak self] in
                            guard self?.savingPhotoID == item.id else { return }
                            self?.recordDiagnostics(update, for: item.id)
                        }
                    }
                    gif = try await XGIFConverter.convert(file, throttleProgress: true, diagnostic: diagnostic) {
                        diagnostic(.frames($0, $1))
                    }
                    if let gif { self?.recordDiagnostics(.frames(gif.frames, gif.frames), for: item.id) }
                }
                defer { if let gif { try? FileManager.default.removeItem(at: gif.fileURL) } }
                self?.recordDiagnostics(.step(gif == nil ? "Importing the file into Photos" : "Importing the GIF into Photos"), for: item.id)
                _ = try await PhotoLibrarySaver.save(gif?.fileURL ?? file, downloadedAt: item.downloadedAt,
                    mayRequestAccess: isActive && UIApplication.shared.applicationState == .active)
                guard let self else { return }
                if let index = self.index(item.id) { self.items[index].measuredMetadata = item.convertToGIF == true ? (self.items[index].originalVideoSavedToPhotos == true ? "Original video + animated GIF" : "Animated GIF (converted)") : metadata }
                self.completedPhotosSave(item.id)
                if let index = self.index(item.id) { self.items[index].autoSaveToPhotos = false }
            } catch is CancellationError {
                // The system can end the short background window before Photos
                // commits. Keep the pending save for the next foreground visit.
                self?.recordDiagnostics(.step("Waiting to finish saving to Photos in the app"), for: item.id)
            } catch {
                if let self, let index = self.index(item.id) {
                    self.items[index].autoSaveToPhotos = false
                    let message = self.items[index].originalVideoSavedToPhotos == true
                        ? "Original file saved to Photos. GIF not saved. " + error.localizedDescription + " Retry GIF conversion from Downloads."
                        : error.localizedDescription
                    self.recordPhotoFailure(error, message: message, for: item.id)
                    self.notice = message
                }
            }
            guard let self else { return }
            self.savingPhotoID = nil
            self.photoTask = nil
            _ = self.persist()
            self.endPhotoBackgroundTime()
            if !Task.isCancelled || UIApplication.shared.applicationState == .active {
                self.resumePhotosSaves()
            }
        }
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
            let original = item.useListedXPhoto == true ? nil : item.candidate.xOriginalPhotoURL
            var request = URLRequest(url: original ?? item.candidate.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
            let mobileFile = YouTubeDiscovery.isMobileFile(item.candidate)
            request.httpShouldHandleCookies = !mobileFile
            request.setValue(mobileFile ? YouTubeDiscovery.mobileUserAgent : "DylanDownloader/0.1", forHTTPHeaderField: "User-Agent")
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            // Send only the page's origin as a referrer, never its path/query.
            if let page = item.candidate.sourcePageURL, var origin = URLComponents(url: page, resolvingAgainstBaseURL: false),
               origin.scheme == "https", origin.user == nil, origin.password == nil {
                origin.path = "/"; origin.query = nil; origin.fragment = nil
                request.setValue(origin.string, forHTTPHeaderField: "Referer")
            }
            let task = session.downloadTask(with: request)
            task.taskDescription = item.id.uuidString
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
        completion()
    }
}

private enum DownloadEvent: Sendable {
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
private final class DownloadSessionDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    var deliver: ((DownloadEvent) -> Void)?
    private let disk: DownloadDiskStore?
    private let lock = NSLock()
    private var contexts: [UUID: DownloadItem] = [:]
    // The following collections are only touched on the serial delegate queue.
    private var finished = Set<Int>()
    private var headerChecked = Set<Int>()
    private var failures: [Int: (message: String, code: String)] = [:]
    private var lastProgress: [Int: Date] = [:]

    init(disk: DownloadDiskStore?) { self.disk = disk }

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
