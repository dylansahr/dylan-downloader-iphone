import SwiftUI
import UIKit

/// A Photos add operation continues to its real outcome once submitted. One
/// pending operation and remembered successes prevent repeated taps from
/// adding duplicate assets while this Downloads view is in use.
@MainActor
final class DownloadPhotoSaveState: ObservableObject {
    typealias SaveOperation = @Sendable (URL) async throws -> String
    @Published private(set) var savingID: UUID?
    @Published private(set) var savedIDs: Set<UUID> = []
    @Published var errorMessage: String?
    private var originalSavedIDs: Set<UUID> = []
    private let saveOperation: SaveOperation?
    private var task: Task<Void, Never>?

    init(saveOperation: SaveOperation? = nil) {
        self.saveOperation = saveOperation
    }

    func save(id: UUID, url: URL, asGIF: Bool = false, withOriginalVideo: Bool = false,
              originalAlreadySaved: Bool = false, downloadedAt: Date? = nil,
              onOriginalSaved: @escaping @MainActor () -> Void = {},
              diagnostic: @escaping @MainActor @Sendable (DownloadDiagnostics.Update) -> Void = { _ in },
              onFailure: @escaping @MainActor (Error, String) -> Void = { _, _ in },
              onSaved: @escaping @MainActor () -> Void = {}) {
        guard savingID == nil, !savedIDs.contains(id) else { return }
        savingID = id
        errorMessage = nil
        let operation: SaveOperation = saveOperation ?? { @Sendable url in
            try await PhotoLibrarySaver.save(url, downloadedAt: downloadedAt)
        }
        task = Task { @MainActor [weak self] in
            do {
                if asGIF, withOriginalVideo, !originalAlreadySaved, self?.originalSavedIDs.contains(id) != true {
                    diagnostic(.step("Saving original video to Photos"))
                    _ = try await operation(url)
                    self?.originalSavedIDs.insert(id)
                    onOriginalSaved()
                }
                var converted: XGIFConverter.Result? = nil
                if asGIF {
                    diagnostic(.step("Preparing GIF conversion"))
                    let report: @Sendable (DownloadDiagnostics.Update) -> Void = { [weak self] update in
                        Task { @MainActor [weak self] in
                            guard self?.savingID == id else { return }
                            diagnostic(update)
                        }
                    }
                    converted = try await XGIFConverter.convert(url, throttleProgress: true, diagnostic: report) {
                        report(.frames($0, $1))
                    }
                    if let converted { diagnostic(.frames(converted.frames, converted.frames)) }
                } else if let frames = await VideoMetadata.gifFrameCount(for: url) {
                    diagnostic(.frames(frames, frames))
                    diagnostic(.step("Verified \(frames) GIF frames in the downloaded file"))
                }
                defer { if let converted { try? FileManager.default.removeItem(at: converted.fileURL) } }
                diagnostic(.step(asGIF ? "Importing the GIF into Photos" : "Importing the file into Photos"))
                _ = try await operation(converted?.fileURL ?? url)
                guard let self else { return }
                onSaved()
                self.savedIDs.insert(id)
                self.savingID = nil
                self.task = nil
            } catch {
                guard let self else { return }
                let message = (originalAlreadySaved || self.originalSavedIDs.contains(id)
                    ? "Original file saved to Photos. GIF not saved. " : "") + error.localizedDescription + " Your original is still held privately for another Photos attempt."
                self.errorMessage = message
                onFailure(error, message)
                self.savingID = nil
                self.task = nil
            }
        }
    }
}

@MainActor
struct DownloadListView: View {
    @EnvironmentObject private var downloads: DownloadStore
    @Environment(\.scenePhase) private var scenePhase
    let openBrowser: (URL?) -> Void
    @State private var filter = DownloadFilter.all
    @State private var showClearConfirmation = false
    @StateObject private var photoSave = DownloadPhotoSaveState()

    private enum DownloadFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case active = "Active"
        case saved = "Saved"
        var id: Self { self }
    }

    private var visibleItems: [DownloadItem] {
        downloads.items.filter { item in
            switch filter {
            case .all: return true
            case .active: return item.status == .queued || item.status == .downloading || item.awaitingPhotosSave
            case .saved: return item.savedToPhotos == true
            }
        }.sorted { $0.createdAt > $1.createdAt }
    }

    private var showShareWork: Bool { filter != .saved && (!downloads.liveShareDownloads.isEmpty || downloads.pendingShareDownloads > 0) }
    private var savedCount: Int { downloads.items.filter { $0.savedToPhotos == true }.count }
    private var hasFinished: Bool {
        downloads.items.contains { ($0.status == .completed && !$0.awaitingPhotosSave) || $0.status == .failed || $0.status == .cancelled }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Your downloads.")
                        .font(.system(.largeTitle, design: .rounded, weight: .bold))
                    Text("\(savedCount) saved · \(downloads.activeDownloadCount) active")
                        .font(.subheadline)
                        .foregroundStyle(DDTheme.muted)
                }
                .padding(.top, 8)

                Picker("Show downloads", selection: $filter) {
                    ForEach(DownloadFilter.allCases) { value in Text(value.rawValue).tag(value) }
                }
                .pickerStyle(.segmented)

                if let error = photoSave.errorMessage {
                    DDNotice(message: error)
                }
                if filter != .saved && downloads.pendingShareDownloads > 0 {
                    Text("\(downloads.pendingShareDownloads) from Share awaiting iOS status")
                        .font(.subheadline)
                        .foregroundStyle(DDTheme.muted)
                }

                if visibleItems.isEmpty && !showShareWork {
                    emptyState
                } else {
                    LazyVStack(spacing: 14) {
                        if filter != .saved {
                            ForEach(downloads.liveShareDownloads) { item in
                                DDPanel {
                                    VStack(alignment: .leading, spacing: 8) {
                                        Text(item.candidate.ddTitle).font(.subheadline.weight(.semibold))
                                        Text("Downloading in background · " + (item.convertToGIF == true
                                            ? (item.saveOriginalWithGIF == true ? "Video + GIF" : "GIF") : item.candidate.formatLabel))
                                            .font(.caption)
                                            .foregroundStyle(DDTheme.muted)
                                        if item.expectedBytes > 0 {
                                            ProgressView(value: min(1, max(0, Double(item.receivedBytes) / Double(item.expectedBytes))))
                                                .tint(DDTheme.mint)
                                                .accessibilityLabel("Download progress")
                                        } else {
                                            ProgressView().tint(DDTheme.mint)
                                        }
                                    }
                                }
                            }
                        }
                        ForEach(visibleItems) { item in
                            let fileURL = downloads.fileURL(for: item)
                            DownloadItemCard(
                                item: item,
                                fileURL: fileURL,
                                canContinueInBackground: downloads.canContinueInBackground(item),
                                canSaveToPhotos: fileURL.map(PhotoLibrarySaver.canSave) ?? false,
                                isSavingToPhotos: photoSave.savingID == item.id || downloads.savingPhotoID == item.id,
                                savedToPhotos: item.savedToPhotos == true || photoSave.savedIDs.contains(item.id),
                                canConvertGIF: item.candidate.canConvertToGIF && fileURL.map { ["mp4", "mov", "m4v"].contains($0.pathExtension.lowercased()) } == true,
                                photoSaveBusy: item.awaitingPhotosSave || photoSave.savingID != nil || downloads.savingPhotoID != nil,
                                saveToPhotos: { saveToPhotos(item) },
                                saveAsGIF: { saveToPhotos(item, asGIF: true) },
                                saveBoth: { saveToPhotos(item, asGIF: true, withOriginalVideo: true) },
                                saveWithPostDetails: { downloads.saveWithXPostDetails(item.id) },
                                cancel: { downloads.cancel(item.id) },
                                retry: { downloads.retry(item.id) },
                                remove: { downloads.removeRecord(item.id) },
                                openBrowser: { openBrowser(item.candidate.sourcePageURL ?? item.candidate.url) }
                            )
                        }
                    }
                }

                DDInfoNote(
                    icon: "photo.on.rectangle",
                    title: "Save videos and GIFs to Photos",
                    message: "Background downloads can continue after Share closes. iOS schedules GIF conversion when Kimiko is in the background."
                )
                .padding(.horizontal, 3)
            }
            .padding(20)
            .padding(.bottom, 24)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .background(DDTheme.background)
        .foregroundStyle(DDTheme.text)
        .navigationTitle("Downloads")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(DDTheme.background, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Clear finished history", systemImage: "list.bullet.rectangle", role: .destructive) {
                        showClearConfirmation = true
                    }
                    .disabled(!hasFinished)
                } label: {
                    Image(systemName: "ellipsis.circle").frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("Download options")
            }
        }
        .confirmationDialog("Clear finished history?", isPresented: $showClearConfirmation, titleVisibility: .visible) {
            Button("Clear history", role: .destructive) { downloads.clearFinished() }
        } message: {
            Text("Completed, failed and cancelled entries leave this list. Media already imported to Photos stays in Photos.")
        }
        .task(id: scenePhase == .active && downloads.pendingShareDownloads > 0) {
            guard scenePhase == .active else { return }
            while downloads.pendingShareDownloads > 0 && !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                downloads.resumePendingWork(recoverShareSessions: true)
            }
        }
    }

    private var emptyState: some View {
        DDPanel {
            VStack(spacing: 18) {
                Image(systemName: filter == .saved ? "folder" : "arrow.down.to.line")
                    .font(.system(size: 35, weight: .light))
                    .foregroundStyle(DDTheme.mint)
                    .frame(width: 78, height: 78)
                    .background(DDTheme.mint.opacity(0.07), in: RoundedRectangle(cornerRadius: 24))
                Text(filter == .active ? "Nothing downloading right now" : (filter == .saved ? "Saved files will appear here" : "A place for your downloads"))
                    .font(.title3.weight(.semibold))
                    .multilineTextAlignment(.center)
                Text(filter == .active ? "Queued and running transfers appear in this view." : "Add a link, choose an available file, and follow its progress here.")
                    .font(.subheadline)
                    .foregroundStyle(DDTheme.muted)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 23)
        }
    }

    private func saveToPhotos(_ item: DownloadItem, asGIF: Bool = false, withOriginalVideo: Bool = false) {
        guard item.status == .completed, let url = downloads.fileURL(for: item),
              FileManager.default.fileExists(atPath: url.path) else {
            downloads.notice = item.savedToPhotos == true ? "Already in Photos." : "The temporary original is no longer available. Download it again."
            return
        }
        guard PhotoLibrarySaver.canSave(url) else {
            downloads.notice = "Photos does not support this file type. No file was exported."
            return
        }
        photoSave.save(id: item.id, url: url, asGIF: asGIF, withOriginalVideo: withOriginalVideo,
            originalAlreadySaved: item.originalVideoSavedToPhotos == true, downloadedAt: item.downloadedAt,
            onOriginalSaved: { downloads.recordedOriginalVideoSave(item.id) },
            diagnostic: { downloads.recordDiagnostics($0, for: item.id) },
            onFailure: { downloads.recordPhotoFailure($0, message: $1, for: item.id) }) {
            downloads.completedPhotosSave(item.id)
        }
    }
}

private struct DownloadItemCard: View {
    let item: DownloadItem
    let fileURL: URL?
    let canContinueInBackground: Bool
    let canSaveToPhotos: Bool
    let isSavingToPhotos: Bool
    let savedToPhotos: Bool
    let canConvertGIF: Bool
    let photoSaveBusy: Bool
    let saveToPhotos: () -> Void
    let saveAsGIF: () -> Void
    let saveBoth: () -> Void
    let saveWithPostDetails: () -> Void
    let cancel: () -> Void
    let retry: () -> Void
    let remove: () -> Void
    let openBrowser: () -> Void

    private var isActive: Bool { item.status == .queued || item.status == .downloading }
    private var hasFile: Bool { fileURL != nil }
    private var postDetailsOutput: String {
        if item.convertToGIF != true { return "Post Details" }
        if item.saveOriginalWithGIF == true, item.originalVideoSavedToPhotos != true { return "Video + GIF with Post Details" }
        return "GIF with Post Details"
    }

    private var statusLabel: String {
        if isSavingToPhotos { return "Saving to Photos" }
        if item.awaitingPhotosSave {
            if item.includeXPostDetails == true { return "\(postDetailsOutput) queued" }
            return item.convertToGIF == true ? "GIF queued for processing" : "Queued for Photos"
        }
        switch item.status {
        case .queued: return "Queued"
        case .downloading: return "Downloading"
        case .completed: return savedToPhotos ? "Saved in Photos" : hasFile ? "Ready for Photos" : "File unavailable"
        case .failed: return "Needs attention"
        case .cancelled: return "Cancelled"
        }
    }

    private var statusColor: Color {
        switch item.status {
        case .completed: return savedToPhotos || hasFile ? DDTheme.mint : DDTheme.warning
        case .failed: return DDTheme.warning
        case .queued, .downloading: return DDTheme.mint
        case .cancelled: return DDTheme.muted
        }
    }

    var body: some View {
        DDPanel {
            VStack(alignment: .leading, spacing: 17) {
                HStack(alignment: .top, spacing: 13) {
                    MediaPreview(candidate: item.candidate, localVideo: fileURL, allowRemoteVideo: false)
                    VStack(alignment: .leading, spacing: 7) {
                        Text(item.filename ?? item.candidate.ddTitle)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(3)
                            .textSelection(.enabled)
                        Text(item.candidate.url.host ?? "Source file")
                            .font(.caption)
                            .foregroundStyle(DDTheme.muted)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }

                HStack(alignment: .firstTextBaseline) {
                    Text(statusLabel)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(statusColor)
                    Spacer()
                    Text(item.candidate.ddTypeLabel)
                        .font(.caption)
                        .foregroundStyle(DDTheme.muted)
                }
                if let quality = item.candidate.quality {
                    Text(quality.displayLabel)
                        .font(.caption)
                        .foregroundStyle(DDTheme.muted)
                }

                if item.status == .downloading {
                    VStack(alignment: .leading, spacing: 8) {
                        if item.expectedBytes > 0 {
                            ProgressView(value: min(1, max(0, Double(item.receivedBytes) / Double(item.expectedBytes))))
                                .tint(DDTheme.mint)
                                .accessibilityLabel("Download progress")
                            Text("\(ddBytes(item.receivedBytes)) of \(ddBytes(item.expectedBytes))")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(DDTheme.muted)
                        } else {
                            HStack(spacing: 10) {
                                ProgressView().controlSize(.small).tint(DDTheme.mint)
                                Text("\(ddBytes(item.receivedBytes)) received · total size unknown")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(DDTheme.muted)
                            }
                        }
                    }
                    Text(canContinueInBackground
                         ? "You can switch apps during this download."
                         : "Keep Kimiko open while assembling this media.")
                        .font(.caption)
                        .foregroundStyle(DDTheme.muted)
                }

                if item.status == .queued {
                    Text("Waiting for a transfer slot.")
                        .font(.caption)
                        .foregroundStyle(DDTheme.muted)
                }

                if let metadata = item.measuredMetadata { Text(metadata).font(.caption).foregroundStyle(DDTheme.muted) }
                if (isActive || isSavingToPhotos), let step = item.diagnostics?.currentStep {
                    Text(step).font(.caption).foregroundStyle(DDTheme.muted)
                    if let frames = item.diagnostics?.framesSummary {
                        Text(frames).font(.caption.monospacedDigit()).foregroundStyle(DDTheme.muted)
                    }
                }
                DisclosureGroup("Details") {
                    if let error = item.error { Text(error).font(.footnote).foregroundStyle(DDTheme.warning) }
                    if let timeline = item.diagnostics, !timeline.summary.isEmpty {
                        Text(timeline.summary).font(.caption.monospacedDigit()).textSelection(.enabled)
                    }
                    Button("Copy diagnostics") {
                        UIPasteboard.general.string = DownloadDiagnostics.report(candidate: item.candidate, stage: statusLabel,
                                                                                bytes: item.receivedBytes, expectedBytes: item.expectedBytes,
                                                                                status: item.measuredMetadata, error: item.error,
                                                                                timeline: item.diagnostics,
                                                                                outputFormat: item.includeXPostDetails == true ? postDetailsOutput : item.convertToGIF == true ?
                                                                                    (item.saveOriginalWithGIF == true ? "Video and GIF" : "GIF") : nil,
                                                                                isActive: isActive || isSavingToPhotos)
                    }
                }

                if item.status == .completed {
                    if hasFile {
                        Text("\(ddBytes(item.receivedBytes)) · \(item.createdAt.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption)
                            .foregroundStyle(DDTheme.muted)
                        if canSaveToPhotos {
                            Button(action: saveToPhotos) {
                                HStack(spacing: 8) {
                                    if isSavingToPhotos { ProgressView().tint(DDTheme.background) }
                                    else { Image(systemName: savedToPhotos ? "checkmark.circle.fill" : "photo.on.rectangle") }
                                    Text(isSavingToPhotos ? "Saving to Photos…" : (savedToPhotos ? "Saved to Photos" : item.originalVideoSavedToPhotos == true ? "Original file saved" : item.candidate.originalSaveTitle))
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(DDPrimaryButtonStyle())
                            .disabled(photoSaveBusy || savedToPhotos || item.originalVideoSavedToPhotos == true)
                            .accessibilityHint("Adds the downloaded video, animated GIF or photo to Photos without converting it.")
                        }
                        if MediaSaveFormat.postDetails.supports(item.candidate) {
                            Button(action: saveWithPostDetails) {
                                Label(item.includeXPostDetails == true && item.error != nil
                                      ? "Retry \(postDetailsOutput)" : "Save with Post Details", systemImage: "person.text.rectangle")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(DDSecondaryButtonStyle())
                            .disabled(photoSaveBusy || savedToPhotos)
                        }
                        if canConvertGIF && !(item.includeXPostDetails == true && item.originalVideoSavedToPhotos == true) {
                            Button(action: saveBoth) {
                                Label(item.candidate.combinedGIFSaveTitle, systemImage: "square.stack")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(DDSecondaryButtonStyle())
                            .disabled(photoSaveBusy || savedToPhotos)
                            Button(action: saveAsGIF) {
                                Label(item.candidate.isVideoAnimation ? "Save as GIF" : "Save as animated GIF", systemImage: "photo.on.rectangle.angled")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(DDSecondaryButtonStyle())
                            .disabled(photoSaveBusy || savedToPhotos)
                            Text("GIF conversion preserves all frames but is limited to 256 colors per frame and centisecond timing.")
                                .font(.caption)
                                .foregroundStyle(DDTheme.muted)
                        }
                    } else if savedToPhotos {
                        Text("The temporary original was removed after importing it into Photos.")
                            .font(.caption)
                            .foregroundStyle(DDTheme.muted)
                    } else {
                        Text("The temporary original is unavailable. Add the source link again to download another copy.")
                            .font(.footnote)
                            .foregroundStyle(DDTheme.muted)
                    }
                }

                if isActive {
                    Button(action: cancel) {
                        Label("Cancel download", systemImage: "xmark")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(DDSecondaryButtonStyle())
                } else if item.status == .failed || item.status == .cancelled {
                    HStack(spacing: 10) {
                        Button(action: retry) {
                            Label("Retry", systemImage: "arrow.clockwise")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(DDSecondaryButtonStyle())
                        Button(action: remove) {
                            Image(systemName: "trash").frame(minWidth: 22)
                        }
                        .buttonStyle(DDSecondaryButtonStyle())
                        .accessibilityLabel("Remove download from history")
                    }
                    if item.status == .failed {
                        Button(action: openBrowser) {
                            Text("Need to sign in? Open Browser")
                                .font(.caption.weight(.medium))
                                .frame(minHeight: 44, alignment: .leading)
                        }
                        Text("After signing in, find and select the media again to use the new browser session.")
                            .font(.caption)
                            .foregroundStyle(DDTheme.muted)
                    }
                }
            }
        }
        .contextMenu {
            Button {
                UIPasteboard.general.url = item.candidate.url
            } label: {
                Label("Copy source link", systemImage: "link")
            }
            if !isActive && !item.awaitingPhotosSave {
                if item.status == .completed, hasFile, canSaveToPhotos {
                    Button(savedToPhotos ? "Saved to Photos" : item.candidate.originalSaveTitle, systemImage: "photo.on.rectangle", action: saveToPhotos)
                        .disabled(photoSaveBusy || savedToPhotos)
                    if canConvertGIF && !(item.includeXPostDetails == true && item.originalVideoSavedToPhotos == true) {
                        Button("Save as animated GIF", systemImage: "photo.on.rectangle.angled", action: saveAsGIF)
                            .disabled(photoSaveBusy || savedToPhotos)
                    }
                }
                Button("Remove from history", systemImage: "trash", role: .destructive, action: remove)
            }
        }
    }
}
