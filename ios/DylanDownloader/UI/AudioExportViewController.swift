import SwiftUI
import UIKit
import UniformTypeIdentifiers

@MainActor
struct AudioExportSheet: UIViewControllerRepresentable {
    let track: URL?
    func makeUIViewController(context: Context) -> UINavigationController {
        UINavigationController(rootViewController: AudioExportViewController(track: track))
    }
    func updateUIViewController(_ controller: UINavigationController, context: Context) {}
}

@MainActor
final class AudioExportViewController: UIViewController, UIDocumentPickerDelegate {
    private let track: URL?
    private let finished: (() -> Void)?
    private var source: URL?
    private var sourceDirectory: URL?
    private var export: AudioExport.Result?
    private var work: Task<Void, Never>?
    private var trackLookup: Task<Void, Never>?
    private var trackPage: SoundCloudTrack.Page?
    private var previewTask: Task<Void, Never>?
    private var details = SoundCloudDownloadViewController.Details()
    private var coverURL: URL?
    private var format: AudioExportFormat = .original
    private var sourceIsPlayback = false
    private var diagnostics = DownloadDiagnostics.Timeline()
    private var diagnosticError: String?
    private var exportAttempt = UUID()
    private var diagnosticFormat: String?
    private enum ExportKind: Equatable { case audio, cover, video }
    private var exportKind: ExportKind?
    private let header = UILabel()
    private let cover = UIImageView()
    private let formatButton = UIButton(type: .system)
    private let saveButton = UIButton(type: .system)
    private let importButton = UIButton(type: .system)
    private let saveCoverButton = UIButton(type: .system)
    private let saveVideoButton = UIButton(type: .system)
    private let playbackButton = UIButton(type: .system)
    private let includeCover = UISwitch()
    private let status = UILabel()
    private let copyDiagnostics = UIButton(type: .system)

    init(track: URL?, finished: (() -> Void)? = nil) {
        self.track = track
        self.finished = finished
        super.init(nibName: nil, bundle: nil)
        title = track == nil ? "Convert Audio" : "SoundCloud Audio"
    }

    required init?(coder: NSCoder) { return nil }

    deinit {
        work?.cancel()
        trackLookup?.cancel()
        previewTask?.cancel()
        if let sourceDirectory { try? FileManager.default.removeItem(at: sourceDirectory) }
        if let export { try? FileManager.default.removeItem(at: export.directory) }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
            self?.close()
        })
        header.font = .preferredFont(forTextStyle: .headline)
        header.numberOfLines = 2
        header.text = track.flatMap { SoundCloudTrack.canonicalPage($0)?.lastPathComponent.replacingOccurrences(of: "-", with: " ") }
        header.isHidden = header.text?.isEmpty != false
        cover.isHidden = true
        cover.contentMode = .scaleAspectFit
        cover.heightAnchor.constraint(equalToConstant: 140).isActive = true
        saveCoverButton.configuration = .tinted()
        saveCoverButton.configuration?.title = "Save Cover Art"
        saveCoverButton.configuration?.image = UIImage(systemName: "photo")
        saveCoverButton.configuration?.imagePadding = 8
        saveCoverButton.isHidden = track == nil
        saveCoverButton.addAction(UIAction { [weak self] _ in self?.saveCover() }, for: .touchUpInside)
        saveVideoButton.configuration = .tinted()
        saveVideoButton.configuration?.title = "Save Video with Cover Art"
        saveVideoButton.configuration?.image = UIImage(systemName: "film")
        saveVideoButton.configuration?.imagePadding = 8
        saveVideoButton.isHidden = track == nil
        saveVideoButton.addAction(UIAction { [weak self] _ in self?.saveCoverVideo() }, for: .touchUpInside)
        playbackButton.configuration = .filled()
        playbackButton.configuration?.title = "Get Playback Audio"
        playbackButton.configuration?.image = UIImage(systemName: "waveform")
        playbackButton.configuration?.imagePadding = 8
        playbackButton.isHidden = track == nil
        playbackButton.addAction(UIAction { [weak self] _ in self?.openSoundCloud() }, for: .touchUpInside)
        importButton.configuration = .tinted()
        importButton.configuration?.title = "Import Audio from Files"
        importButton.addAction(UIAction { [weak self] _ in self?.importAudio() }, for: .touchUpInside)
        formatButton.configuration = .tinted()
        formatButton.configuration?.image = UIImage(systemName: "chevron.down")
        formatButton.configuration?.imagePlacement = .trailing
        formatButton.configuration?.imagePadding = 12
        formatButton.showsMenuAsPrimaryAction = true
        formatButton.accessibilityIdentifier = "KimikoAudioFormat"
        includeCover.isOn = true
        includeCover.accessibilityLabel = "Include cover art"
        let coverLabel = UILabel()
        coverLabel.text = "Include cover art"
        coverLabel.font = .preferredFont(forTextStyle: .body)
        let coverControls = UIStackView(arrangedSubviews: [coverLabel, includeCover])
        coverControls.alignment = .center
        status.font = .preferredFont(forTextStyle: .footnote)
        status.numberOfLines = 0
        status.textColor = .secondaryLabel
        status.text = track == nil ? "Choose an audio file." : "Checking this SoundCloud track…"
        copyDiagnostics.configuration = .plain()
        copyDiagnostics.configuration?.title = "Copy diagnostics"
        copyDiagnostics.addAction(UIAction { [weak self] _ in self?.copyExportDiagnostics() }, for: .touchUpInside)
        saveButton.configuration = .filled()
        saveButton.configuration?.title = "Save to Files"
        saveButton.configuration?.image = UIImage(systemName: "folder")
        saveButton.configuration?.imagePadding = 8
        saveButton.addAction(UIAction { [weak self] _ in self?.save() }, for: .touchUpInside)
        let scroll = UIScrollView()
        let stack = UIStackView(arrangedSubviews: [header, cover, playbackButton, saveCoverButton, saveVideoButton,
                                                   importButton, formatButton, coverControls, saveButton, status, copyDiagnostics])
        stack.axis = .vertical
        stack.spacing = 14
        scroll.translatesAutoresizingMaskIntoConstraints = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -20),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -20),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -40)
        ])
        configureFormat()
        updateSaveButton()
        if let track { checkTrack(track) }
    }

    private func configureFormat() {
        let label: (AudioExportFormat) -> String = { [sourceIsPlayback] option in
            sourceIsPlayback && option == .original ? "Playback Format" : option.rawValue
        }
        formatButton.configuration?.title = label(format)
        formatButton.menu = UIMenu(title: "Audio format", children: AudioExportFormat.allCases.map { option in
            UIAction(title: label(option), state: option == format ? .on : .off) { [weak self] _ in
                self?.format = option
                self?.configureFormat()
            }
        })
    }

    private func updateSaveButton() {
        let ready = work == nil
        saveButton.isEnabled = source != nil && ready
        formatButton.isEnabled = ready
        includeCover.isEnabled = ready
        importButton.isEnabled = ready
        saveCoverButton.isEnabled = ready && coverURL != nil
        saveVideoButton.isEnabled = ready && source != nil && coverURL != nil
        playbackButton.isEnabled = ready && trackLookup == nil
    }

    private func checkTrack(_ track: URL) {
        trackLookup = Task { @MainActor [weak self] in
            let page = try? await MediaDiscovery.inspectSoundCloud(track)
            guard let self else { return }
            self.trackLookup = nil
            self.updateSaveButton()
            guard !Task.isCancelled else { return }
            self.trackPage = page
            if self.source != nil {
                // Imported audio can use the track cover even if its lookup took longer.
                if !self.sourceIsPlayback, self.details.cover == nil {
                    self.details.cover = page?.cover
                    self.displayCover(page?.cover)
                }
                return
            }
            if let title = page?.title {
                self.header.text = title
                self.header.isHidden = false
            }
            self.status.text = page?.cover == nil ? "Cover art is unavailable for this track." : nil
            self.displayCover(page?.cover)
        }
        updateSaveButton()
    }

    private func openSoundCloud() {
        guard let track = trackPage?.url ?? track, SoundCloudTrack.accepts(track) else { return }
        let page = SoundCloudDownloadViewController(url: track, trackPage: trackPage) { [weak self] file, details in
            guard let self else { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()); return }
            self.receive(file, details: .init(title: details.title ?? self.trackPage?.title,
                                               cover: details.cover ?? self.trackPage?.cover), playback: true)
        }
        let sheet = UINavigationController(rootViewController: page)
        sheet.isModalInPresentation = true
        present(sheet, animated: true)
    }

    private func importAudio() {
        let types = [UTType.audio, UTType(filenameExtension: "ogg"), UTType(filenameExtension: "flac")].compactMap { $0 }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.delegate = self
        present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        if let exportKind {
            self.exportKind = nil
            discardExport()
            diagnostics.record("Files confirmed the save")
            if exportKind == .cover { status.text = "Cover art saved to Files." }
            else if exportKind == .video, finished == nil { status.text = "MP4 saved to Files." }
            else { close() }
            return
        }
        guard let file = urls.first else { return }
        work = Task { @MainActor [weak self] in
            let transfer = Task.detached {
                let access = file.startAccessingSecurityScopedResource()
                defer { if access { file.stopAccessingSecurityScopedResource() } }
                try AudioExport.checkSource(file)
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent("KimikoAudioImport-" + UUID().uuidString)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
                do {
                    let local = dir.appendingPathComponent(DownloadDiskStore.filename(file.lastPathComponent, mimeType: nil))
                    try FileManager.default.copyItem(at: file, to: local)
                    return local
                } catch { try? FileManager.default.removeItem(at: dir); throw error }
            }
            do {
                let local = try await transfer.value
                guard let self, !Task.isCancelled else { try? FileManager.default.removeItem(at: local.deletingLastPathComponent()); return }
                self.receive(local, details: .init())
            } catch {
                if !Task.isCancelled { self?.status.text = error.localizedDescription }
            }
            self?.work = nil
            self?.updateSaveButton()
        }
        updateSaveButton()
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        if exportKind != nil { diagnostics.record("Canceled the Files picker") }
        if exportKind == .cover { status.text = nil }
        if exportKind == .video { status.text = "Video save canceled." }
        exportKind = nil
        discardExport()
    }

    private func receive(_ file: URL, details: SoundCloudDownloadViewController.Details, playback: Bool = false) {
        if playback { trackLookup?.cancel() }
        if let sourceDirectory { try? FileManager.default.removeItem(at: sourceDirectory) }
        sourceDirectory = file.deletingLastPathComponent()
        source = file
        sourceIsPlayback = playback
        self.details = details
        self.details.cover = details.cover ?? trackPage?.cover
        header.text = details.title ?? file.deletingPathExtension().lastPathComponent
        header.isHidden = false
        status.text = playback ? "Playback audio ready. Choose a format and save." : "Choose a format and save."
        diagnostics.record(playback ? "Received playback audio" : "Imported audio from Files")
        configureFormat()
        displayCover(self.details.cover)
        updateSaveButton()
    }

    private func displayCover(_ artwork: URL?) {
        coverURL = artwork
        updateSaveButton()
        cover.image = nil
        cover.isHidden = true
        previewTask?.cancel()
        if let artwork {
            previewTask = Task { @MainActor [weak self] in
                let image = await MediaPreviewLoader.shared.image(for: artwork)
                guard !Task.isCancelled, let self else { return }
                self.cover.image = image
                self.cover.isHidden = image == nil
            }
        }
    }

    private func saveCover() {
        guard work == nil, let coverURL else { return }
        discardExport()
        let title = details.title ?? trackPage?.title ?? "SoundCloud track"
        beginDiagnostics("Preparing cover image", format: "Cover image")
        status.text = "Preparing cover art…"
        work = Task { @MainActor [weak self] in
            do {
                let output = try await AudioExport.exportCover(coverURL, title: title)
                guard let self, !Task.isCancelled else { try? FileManager.default.removeItem(at: output.directory); return }
                self.presentExport(output, kind: .cover, message: "Choose where to save the cover art.")
            } catch {
                if !Task.isCancelled { self?.showExportError(error) }
            }
            self?.work = nil
            self?.updateSaveButton()
        }
        updateSaveButton()
    }

    private func saveCoverVideo() {
        guard work == nil, let source, let coverURL else { return }
        discardExport()
        let title = details.title ?? trackPage?.title ?? source.deletingPathExtension().lastPathComponent
        let attempt = beginDiagnostics("Creating a video with cover art", format: "MP4")
        let preview = cover.image?.jpegData(compressionQuality: 0.9)
        status.text = "Creating the cover art video…"
        work = Task { @MainActor [weak self] in
            do {
                let output = try await AudioExport.exportCoverVideo(source, title: title, cover: coverURL, previewArtwork: preview) { [weak self] step in
                    Task { @MainActor [weak self] in
                        guard let self, self.work != nil, self.exportAttempt == attempt else { return }
                        self.diagnostics.record(step)
                        self.status.text = step + "…"
                    }
                }
                guard let self, !Task.isCancelled else { try? FileManager.default.removeItem(at: output.directory); return }
                self.presentExport(output, kind: .video, message: "Choose where to save the MP4.")
            } catch {
                if !Task.isCancelled { self?.showExportError(error) }
            }
            self?.work = nil
            self?.updateSaveButton()
        }
        updateSaveButton()
    }

    private func save() {
        guard work == nil, let source else { return }
        discardExport()
        let format = format
        let details = details
        let includeArtwork = includeCover.isOn
        let outputFormat = format.extensionName.isEmpty ? source.pathExtension.uppercased() : format.rawValue
        beginDiagnostics("Preparing audio export", format: outputFormat)
        status.text = format == .original ? "Preparing the audio…" : "Converting to \(format.rawValue)…"
        work = Task { @MainActor [weak self] in
            do {
                let output = try await AudioExport.export(source, format: format, title: details.title,
                    artist: nil, cover: details.cover, includeArtwork: includeArtwork)
                guard let self, !Task.isCancelled else { try? FileManager.default.removeItem(at: output.directory); return }
                self.presentExport(output, kind: .audio,
                    message: includeArtwork && !output.includedCover ? "Audio ready. No cover art found." : "Ready to save.")
            } catch {
                if !Task.isCancelled { self?.showExportError(error) }
            }
            self?.work = nil
            self?.updateSaveButton()
        }
        updateSaveButton()
    }

    private func presentExport(_ output: AudioExport.Result, kind: ExportKind, message: String) {
        export = output
        exportKind = kind
        status.text = message
        let size = output.files.compactMap(DownloadDiskStore.fileSize).reduce(0, +)
        diagnostics.record("Prepared \(output.files.count) item(s), \(size) bytes. Waiting for Files destination")
        let picker = UIDocumentPickerViewController(forExporting: output.files, asCopy: true)
        picker.delegate = self
        present(picker, animated: true)
    }

    @discardableResult
    private func beginDiagnostics(_ step: String, format: String) -> UUID {
        exportAttempt = UUID()
        diagnostics = DownloadDiagnostics.Timeline()
        diagnosticError = nil
        diagnosticFormat = format
        diagnostics.record(step)
        if let source {
            let bytes = DownloadDiskStore.fileSize(source) ?? 0
            diagnostics.record("Input audio: \(source.pathExtension.uppercased()), \(bytes) bytes")
        }
        return exportAttempt
    }

    private func showExportError(_ error: Error) {
        if let failure = error as? AudioExport.CoverVideoError {
            diagnostics.record(failure.step)
            diagnostics.recordFailure(failure.underlying)
        } else {
            diagnostics.recordFailure(error)
        }
        diagnosticError = error.localizedDescription
        status.text = diagnosticError
    }

    private func copyExportDiagnostics() {
        UIPasteboard.general.string = DownloadDiagnostics.report(candidate: nil, sourceURL: trackPage?.url ?? track,
            stage: "Audio and cover art", status: status.text, error: diagnosticError, timeline: diagnostics,
            operation: "Audio or cover export", outputFormat: diagnosticFormat, isActive: work != nil)
    }

    private func discardExport() {
        if let export { try? FileManager.default.removeItem(at: export.directory) }
        export = nil
    }

    private func close() {
        work?.cancel()
        trackLookup?.cancel()
        previewTask?.cancel()
        discardExport()
        let container = (navigationController as UIViewController?) ?? self
        container.presentingViewController?.dismiss(animated: true, completion: finished)
    }
}
