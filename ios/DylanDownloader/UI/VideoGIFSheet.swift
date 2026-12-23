import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct VideoGIFSheet: View {
    private struct Clip {
        let title: String
        var timeline = DownloadDiagnostics.Timeline()
        var progress = 0.0
        var output: LocalGIFOutput?
        var error: String?
        var savedToPhotos = false

        var isFinished: Bool { output != nil || error != nil }
    }

    private enum Phase { case idle, converting, canceling, saving }

    @Environment(\.dismiss) private var dismiss
    @State private var photos = [PhotosPickerItem]()
    @State private var importingFiles = false
    @State private var exportingFiles = false
    @State private var clips = [Clip]()
    @State private var work: Task<Void, Never>?
    @State private var phase: Phase = .idle
    @State private var batchID = UUID()
    @State private var errorMessage: String?
    @State private var filesSaved = 0

    private var busy: Bool { phase != .idle }
    private var outputs: [LocalGIFOutput] { clips.compactMap(\.output) }
    private var photosSaved: Int { clips.filter(\.savedToPhotos).count }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    videoPicker
                    if !clips.isEmpty { batchActions }
                    ForEach(clips.indices, id: \.self) { index in
                        clipRow(clips[index])
                    }
                    if let errorMessage { DDNotice(message: errorMessage) }
                }
                .padding(20)
            }
            .background(DDTheme.background)
            .foregroundStyle(DDTheme.text)
            .navigationTitle("Video to GIF")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }.disabled(busy || exportingFiles)
                }
            }
            .fileImporter(isPresented: $importingFiles, allowedContentTypes: [.movie], allowsMultipleSelection: true,
                          onCompletion: { result in
                switch result {
                case .success(let urls):
                    convert(urls.map { url in
                        LocalGIFBatch.Input(title: url.lastPathComponent) { try await LocalGIFVideo.importFromFiles(url) }
                    })
                case .failure(let error):
                    errorMessage = error.localizedDescription
                }
            })
            .fileExporter(isPresented: $exportingFiles, items: outputs, contentTypes: [.gif], onCompletion: { result in
                switch result {
                case .success(let files):
                    filesSaved = files.count
                    errorMessage = nil
                case .failure(let error):
                    errorMessage = error.localizedDescription
                }
            })
        }
        .interactiveDismissDisabled(busy || exportingFiles)
        .onChange(of: photos) { _, selection in
            guard !selection.isEmpty else { return }
            photos = []
            convert(selection.enumerated().map { index, item in
                LocalGIFBatch.Input(title: "Video \(index + 1)") {
                    guard let video = try await item.loadTransferable(type: LocalGIFVideo.self) else {
                        throw LocalGIFVideo.ImportError.unreadableVideo
                    }
                    return video
                }
            })
        }
    }

    private var videoPicker: some View {
        DDPanel {
            VStack(alignment: .leading, spacing: 12) {
                PhotosPicker(selection: $photos, selectionBehavior: .ordered, matching: .videos, preferredItemEncoding: .current) {
                    Label("Choose from Photos", systemImage: "photo.on.rectangle")
                }
                .buttonStyle(DDSecondaryButtonStyle())
                Button { importingFiles = true } label: {
                    Label("Choose from Files", systemImage: "folder")
                }
                .buttonStyle(DDSecondaryButtonStyle())
            }
            .disabled(busy || exportingFiles)
        }
    }

    private var batchActions: some View {
        DDPanel {
            VStack(alignment: .leading, spacing: 12) {
                if phase == .converting || phase == .canceling {
                    Text(phase == .canceling ? "Stopping conversion…" : "Processed \(clips.filter(\.isFinished).count) of \(clips.count)")
                        .font(.headline)
                    let progress = clips.reduce(0) { $0 + ($1.isFinished ? 1 : $1.progress) }
                    ProgressView(value: progress, total: Double(clips.count))
                    if phase == .converting {
                        Button("Stop Conversion") {
                            phase = .canceling
                            work?.cancel()
                        }
                        .buttonStyle(DDSecondaryButtonStyle())
                    }
                } else if phase == .saving {
                    ProgressView("Saving to Photos · \(photosSaved) of \(outputs.count)")
                } else {
                    Text("Converted \(outputs.count) of \(clips.count) videos").font(.headline)
                    if !outputs.isEmpty {
                        let title = photosSaved == outputs.count ? "Saved to Photos"
                            : outputs.count == 1 ? "Save GIF to Photos" : "Save GIFs to Photos"
                        Button(title, action: saveToPhotos)
                            .buttonStyle(DDPrimaryButtonStyle())
                            .disabled(photosSaved == outputs.count || exportingFiles)
                        Button(outputs.count == 1 ? "Save GIF to Files" : "Save GIFs to Files") { exportingFiles = true }
                            .buttonStyle(DDSecondaryButtonStyle())
                        if filesSaved > 0 {
                            Label("Saved \(filesSaved) to Files", systemImage: "checkmark.circle")
                        }
                    }
                }
            }
        }
    }

    private func clipRow(_ clip: Clip) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(clip.output?.result.fileURL.lastPathComponent ?? clip.title)
                .font(.subheadline.bold())
            if let error = clip.error {
                Text(error).foregroundStyle(DDTheme.warning)
            } else if let gif = clip.output?.result {
                Text(clip.savedToPhotos ? "Saved to Photos" : "\(gif.width) × \(gif.height) · \(gif.frames) frames")
                    .foregroundStyle(DDTheme.muted)
            } else {
                let frames = clip.progress < 1 ? clip.timeline.framesSummary : nil
                Text(busy ? frames ?? clip.timeline.currentStep ?? "Waiting" : "Stopped")
                    .foregroundStyle(DDTheme.muted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(DDTheme.panel, in: RoundedRectangle(cornerRadius: 14))
    }

    private func convert(_ selection: [LocalGIFBatch.Input]) {
        guard !busy, !selection.isEmpty else { return }
        phase = .converting
        batchID = UUID()
        let id = batchID
        clips = selection.map { Clip(title: $0.title) }
        errorMessage = nil
        filesSaved = 0
        let started = ProcessInfo.processInfo.systemUptime
        DiagnosticsJournal.record(.activity, "Started Video to GIF for \(selection.count) videos", operation: id)

        work = Task {
            await LocalGIFBatch.convert(selection, update: { index, update in
                Task { @MainActor in
                    guard batchID == id, phase == .converting, !clips[index].isFinished else { return }
                    if clips[index].timeline.currentStep == nil {
                        clips[index].timeline.record("Video \(index + 1) of \(selection.count)")
                    }
                    clips[index].timeline.apply(update)
                    if case .frames(let done, let total?) = update, total > 0 {
                        clips[index].progress = min(1, Double(done) / Double(total))
                    }
                }
            }) { index, result in
                if clips[index].timeline.currentStep == nil, !Task.isCancelled {
                    clips[index].timeline.record("Video \(index + 1) of \(selection.count)")
                }
                switch result {
                case .success(let output):
                    clips[index].output = output
                    clips[index].timeline.record("GIF ready to save")
                case .failure(let error):
                    if !Task.isCancelled {
                        clips[index].timeline.recordFailure(error)
                        clips[index].error = error.localizedDescription
                    }
                }
            }
            let failed = clips.filter { $0.output == nil && $0.error != nil }.count
            let stopped = clips.count - outputs.count - failed
            let elapsed = Int((ProcessInfo.processInfo.systemUptime - started) * 1_000)
            DiagnosticsJournal.record(.gifBatch,
                "\(outputs.count) converted, \(failed) failed, \(stopped) stopped · \(elapsed) ms", operation: id)
            phase = .idle
            work = nil
        }
    }

    private func saveToPhotos() {
        guard !busy else { return }
        phase = .saving
        errorMessage = nil
        work = Task {
            defer {
                phase = .idle
                work = nil
            }
            for index in clips.indices where !clips[index].savedToPhotos {
                guard let output = clips[index].output else { continue }
                clips[index].error = nil
                clips[index].timeline.record("Saving the GIF to Photos")
                do {
                    try await output.saveToPhotos()
                    clips[index].savedToPhotos = true
                    clips[index].timeline.record("Photos confirmed the GIF save")
                } catch {
                    clips[index].timeline.recordFailure(error)
                    clips[index].error = error.localizedDescription
                    switch error as? PhotoLibrarySaveError {
                    case .permissionDenied, .restricted: return
                    default: break
                    }
                }
            }
        }
    }
}
