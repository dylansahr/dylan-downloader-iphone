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
    private let saveOperation: SaveOperation
    private var task: Task<Void, Never>?

    init(saveOperation: @escaping SaveOperation = { try await PhotoLibrarySaver.save($0) }) {
        self.saveOperation = saveOperation
    }

    func save(id: UUID, url: URL) {
        guard savingID == nil, !savedIDs.contains(id) else { return }
        savingID = id
        errorMessage = nil
        let operation = saveOperation
        task = Task { @MainActor [weak self] in
            do {
                _ = try await operation(url)
                guard let self else { return }
                self.savedIDs.insert(id)
                self.savingID = nil
                self.task = nil
            } catch {
                guard let self else { return }
                self.errorMessage = error.localizedDescription + " The downloaded file is still available; Share file can save a copy to Files."
                self.savingID = nil
                self.task = nil
            }
        }
    }
}

@MainActor
struct DownloadListView: View {
    @EnvironmentObject private var downloads: DownloadStore
    let openBrowser: (URL?) -> Void
    @State private var filter = DownloadFilter.all
    @State private var sharedFile: SharedDownloadFile?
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
            case .active: return item.status == .queued || item.status == .downloading
            case .saved: return item.status == .completed
            }
        }.sorted { $0.createdAt > $1.createdAt }
    }

    private var activeCount: Int { downloads.items.filter { $0.status == .queued || $0.status == .downloading }.count }
    private var savedCount: Int { downloads.items.filter { $0.status == .completed }.count }
    private var hasFinished: Bool {
        downloads.items.contains { $0.status == .completed || $0.status == .failed || $0.status == .cancelled }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Your originals.")
                        .font(.system(.largeTitle, design: .rounded, weight: .bold))
                    Text("\(savedCount) saved · \(activeCount) active")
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

                if visibleItems.isEmpty {
                    emptyState
                } else {
                    LazyVStack(spacing: 14) {
                        ForEach(visibleItems) { item in
                            let fileURL = downloads.fileURL(for: item)
                            DownloadItemCard(
                                item: item,
                                hasFile: fileURL != nil,
                                canSaveToPhotos: fileURL.map(PhotoLibrarySaver.canSave) ?? false,
                                isSavingToPhotos: photoSave.savingID == item.id,
                                savedToPhotos: photoSave.savedIDs.contains(item.id),
                                photoSaveBusy: photoSave.savingID != nil,
                                saveToPhotos: { saveToPhotos(item) },
                                share: { share(item) },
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
                    message: "Tap Save to Photos on a completed video, GIF or photo. Dylan adds the downloaded file without converting it. Share file → Save to Files remains available. Clearing history leaves saved files and Photos copies in place."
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
            Text("Completed, failed and cancelled entries will leave this list. Saved files will stay in the app’s Downloads folder.")
        }
        .sheet(item: $sharedFile) { file in
            DownloadShareSheet(fileURL: file.url)
                .ignoresSafeArea()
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

    private func share(_ item: DownloadItem) {
        guard let fileURL = downloads.fileURL(for: item), FileManager.default.fileExists(atPath: fileURL.path) else {
            downloads.notice = "This saved file is no longer in the app’s Downloads folder. It may have been moved or removed in Files."
            return
        }
        sharedFile = SharedDownloadFile(url: fileURL)
    }

    private func saveToPhotos(_ item: DownloadItem) {
        guard item.status == .completed, let url = downloads.fileURL(for: item),
              FileManager.default.fileExists(atPath: url.path) else {
            downloads.notice = "The downloaded file is no longer available. Download it again before saving to Photos."
            return
        }
        guard PhotoLibrarySaver.canSave(url) else {
            downloads.notice = "Photos does not support this file type. Use Share file → Save to Files to keep the original."
            return
        }
        photoSave.save(id: item.id, url: url)
    }
}

private struct DownloadItemCard: View {
    let item: DownloadItem
    let hasFile: Bool
    let canSaveToPhotos: Bool
    let isSavingToPhotos: Bool
    let savedToPhotos: Bool
    let photoSaveBusy: Bool
    let saveToPhotos: () -> Void
    let share: () -> Void
    let cancel: () -> Void
    let retry: () -> Void
    let remove: () -> Void
    let openBrowser: () -> Void

    private var isActive: Bool { item.status == .queued || item.status == .downloading }

    private var statusLabel: String {
        switch item.status {
        case .queued: return "Queued"
        case .downloading: return "Downloading"
        case .completed: return hasFile ? "Saved" : "File unavailable"
        case .failed: return "Needs attention"
        case .cancelled: return "Cancelled"
        }
    }

    private var statusColor: Color {
        switch item.status {
        case .completed: return hasFile ? DDTheme.mint : DDTheme.warning
        case .failed: return DDTheme.warning
        case .queued, .downloading: return DDTheme.mint
        case .cancelled: return DDTheme.muted
        }
    }

    var body: some View {
        DDPanel {
            VStack(alignment: .leading, spacing: 17) {
                HStack(alignment: .top, spacing: 13) {
                    Image(systemName: item.candidate.kind.ddSymbol)
                        .font(.title3)
                        .foregroundStyle(DDTheme.mint)
                        .frame(width: 44, height: 44)
                        .background(DDTheme.inset, in: RoundedRectangle(cornerRadius: 13))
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
                }

                if item.status == .queued {
                    Text("Waiting for a transfer slot.")
                        .font(.caption)
                        .foregroundStyle(DDTheme.muted)
                }

                if let error = item.error, !error.isEmpty, item.status == .failed {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(DDTheme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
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
                                    Text(isSavingToPhotos ? "Saving to Photos…" : (savedToPhotos ? "Saved to Photos" : "Save to Photos"))
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(DDPrimaryButtonStyle())
                            .disabled(photoSaveBusy || savedToPhotos)
                            .accessibilityHint("Adds the downloaded video, animated GIF or photo to Photos without converting it.")
                        }
                        Button(action: share) {
                            Label("Share file", systemImage: "square.and.arrow.up")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(DDSecondaryButtonStyle())
                        .accessibilityHint("Opens the downloaded file in the system share sheet. Choose Save to Files to export it.")
                    } else {
                        Text("The file may have been moved or removed in Files. Add its source link again to download another copy.")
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
            if !isActive {
                if item.status == .completed, hasFile, canSaveToPhotos {
                    Button(savedToPhotos ? "Saved to Photos" : "Save to Photos", systemImage: "photo.on.rectangle", action: saveToPhotos)
                        .disabled(photoSaveBusy || savedToPhotos)
                }
                Button("Remove from history", systemImage: "trash", role: .destructive, action: remove)
            }
        }
    }
}
