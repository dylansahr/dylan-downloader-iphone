import CoreTransferable
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

final class LocalGIFVideo: Transferable {
    let file: URL
    let directory: URL

    enum ImportError: LocalizedError {
        case unreadableVideo

        var errorDescription: String? { "Kimiko couldn’t read the selected video." }
    }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            try LocalGIFVideo(copying: received.file, fromPhotos: true)
        }
    }

    init(copying source: URL, fromPhotos: Bool = false) throws {
        try Task.checkCancellation()
        let suffix = source.pathExtension.lowercased()
        let format = fromPhotos && suffix.isEmpty ? "mov" : suffix
        guard source.isFileURL, XGIFConverter.movieExtensions.contains(format) else {
            throw XGIFConverter.ConversionError.notMovie
        }
        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true, (values.fileSize ?? 0) > 0 else {
            throw ImportError.unreadableVideo
        }
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent("KimikoVideoGIF-" + UUID().uuidString, isDirectory: true)
        let file = directory.appendingPathComponent(source.deletingPathExtension().lastPathComponent)
            .appendingPathExtension(format)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            try manager.copyItem(at: source, to: file)
            try Task.checkCancellation()
        } catch {
            try? manager.removeItem(at: directory)
            throw error
        }
        self.file = file
        self.directory = directory
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    static func importFromFiles(_ url: URL) async throws -> LocalGIFVideo {
        try Task.checkCancellation()
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var imported: Result<LocalGIFVideo, Error>?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { readableURL in
            imported = Result { try LocalGIFVideo(copying: readableURL) }
        }
        try Task.checkCancellation()
        if let coordinationError { throw coordinationError }
        guard let imported else { throw ImportError.unreadableVideo }
        return try imported.get()
    }
}

struct LocalGIFOutput: Transferable {
    let result: XGIFConverter.Result
    private let source: LocalGIFVideo

    var name: String { source.file.deletingPathExtension().lastPathComponent }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .gif) { output in
            SentTransferredFile(output.result.fileURL)
        }
    }

    static func convert(_ source: LocalGIFVideo, update: @escaping @Sendable (DownloadDiagnostics.Update) -> Void = { _ in })
        async throws -> LocalGIFOutput {
        let result = try await XGIFConverter.convert(source.file, into: source.directory, throttleProgress: true,
                                                     diagnostic: update, progress: { update(.frames($0, $1)) })
        try? FileManager.default.removeItem(at: source.file)
        return LocalGIFOutput(result: result, source: source)
    }

    @discardableResult
    func saveToPhotos() async throws -> String { try await PhotoLibrarySaver.save(result.fileURL) }
}

@MainActor
struct VideoGIFSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var photo: PhotosPickerItem?
    @State private var importingFiles = false
    @State private var exportingFiles = false
    @State private var output: LocalGIFOutput?
    @State private var work: Task<Void, Never>?
    @State private var phase: Phase = .idle
    @State private var progress: Double?
    @State private var timeline = DownloadDiagnostics.Timeline()
    @State private var errorMessage: String?
    @State private var savedToPhotos = false
    @State private var savedToFiles = false

    private enum Phase { case idle, converting, canceling, saving }
    private var busy: Bool { phase != .idle }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    DDPanel {
                        VStack(alignment: .leading, spacing: 12) {
                            PhotosPicker(selection: $photo, matching: .videos, preferredItemEncoding: .current) {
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
                    if busy {
                        DDPanel {
                            VStack(alignment: .leading, spacing: 12) {
                                Text(phase == .canceling ? "Canceling…" : timeline.currentStep ?? "Preparing video")
                                if let progress { ProgressView(value: progress) }
                                else { ProgressView() }
                                if phase == .converting {
                                    Button("Cancel conversion") {
                                        phase = .canceling
                                        work?.cancel()
                                    }
                                    .buttonStyle(DDSecondaryButtonStyle())
                                }
                            }
                        }
                    } else if let output {
                        DDPanel {
                            VStack(alignment: .leading, spacing: 12) {
                                Text(output.result.fileURL.lastPathComponent).font(.headline)
                                Text("\(output.result.width) × \(output.result.height) · \(output.result.frames) frames")
                                    .foregroundStyle(DDTheme.muted)
                                Button(savedToPhotos ? "Saved to Photos" : "Save GIF to Photos") { saveToPhotos(output) }
                                    .buttonStyle(DDPrimaryButtonStyle())
                                    .disabled(savedToPhotos || exportingFiles)
                                Button("Save GIF to Files") { exportingFiles = true }
                                    .buttonStyle(DDSecondaryButtonStyle())
                                if savedToFiles { Label("Saved to Files", systemImage: "checkmark.circle") }
                            }
                        }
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
            .fileImporter(isPresented: $importingFiles, allowedContentTypes: [.movie]) { result in
                switch result {
                case .success(let url):
                    convert { try await LocalGIFVideo.importFromFiles(url) }
                case .failure(let error):
                    errorMessage = error.localizedDescription
                }
            }
            .fileExporter(
                isPresented: $exportingFiles, item: output, contentTypes: [.gif], defaultFilename: output?.name,
                onCompletion: { result in
                    switch result {
                    case .success:
                        savedToFiles = true
                        errorMessage = nil
                    case .failure(let error):
                        errorMessage = error.localizedDescription
                    }
                }
            )
        }
        .interactiveDismissDisabled(busy || exportingFiles)
        .onChange(of: photo) { _, selection in
            guard let selection else { return }
            photo = nil
            convert {
                guard let video = try await selection.loadTransferable(type: LocalGIFVideo.self) else {
                    throw LocalGIFVideo.ImportError.unreadableVideo
                }
                return video
            }
        }
    }

    private func convert(_ load: @escaping () async throws -> LocalGIFVideo) {
        guard !busy else { return }
        phase = .converting
        output = nil
        errorMessage = nil
        progress = nil
        savedToPhotos = false
        savedToFiles = false
        timeline = DownloadDiagnostics.Timeline()
        timeline.record("Importing a video for GIF conversion")
        let attempt = timeline.id
        work = Task {
            defer {
                phase = .idle
                work = nil
            }
            do {
                let source = try await load()
                try Task.checkCancellation()
                let converted = try await LocalGIFOutput.convert(source) { update in
                    Task { @MainActor in
                        guard phase == .converting, timeline.id == attempt else { return }
                        timeline.apply(update)
                        if case .frames(let count, let total?) = update, total > 0 {
                            progress = min(1, Double(count) / Double(total))
                        }
                    }
                }
                try Task.checkCancellation()
                output = converted
                timeline.record("Local GIF ready to save")
            } catch {
                if Task.isCancelled { timeline.record("Canceled local GIF conversion") }
                else {
                    timeline.recordFailure(error)
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func saveToPhotos(_ output: LocalGIFOutput) {
        guard !busy, !savedToPhotos else { return }
        phase = .saving
        progress = nil
        errorMessage = nil
        timeline.record("Saving the GIF to Photos")
        work = Task {
            defer {
                phase = .idle
                work = nil
            }
            do {
                try await output.saveToPhotos()
                savedToPhotos = true
                timeline.record("Photos confirmed the GIF save")
            } catch {
                timeline.recordFailure(error)
                errorMessage = error.localizedDescription
            }
        }
    }
}
