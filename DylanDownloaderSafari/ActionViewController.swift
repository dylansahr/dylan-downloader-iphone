import UIKit
import UniformTypeIdentifiers

/// Safari owns the signed-in page. This action receives only its selected
/// media URLs and saves a complete source file without importing the login.
@MainActor
final class ActionViewController: UIViewController, UIDocumentPickerDelegate {
    private enum Stage: Equatable { case loading, choices, downloading, ready, exporting, empty, failed }
    private var stage: Stage = .loading
    private var result: PageMediaResult?
    private var selectedIndex: Int?
    private var transfer: SafariDownloadTransfer?
    private var file: SafariDownloadedFile?
    private var hasFinished = false
    private var choiceButtons: [UIButton] = []

    private let background = UIColor(red: 0.03, green: 0.10, blue: 0.14, alpha: 1)
    private let panel = UIColor(red: 0.07, green: 0.15, blue: 0.20, alpha: 1)
    private let mint = UIColor(red: 0.70, green: 0.97, blue: 0.85, alpha: 1)
    private let muted = UIColor(red: 0.66, green: 0.73, blue: 0.78, alpha: 1)
    private let titleLabel = UILabel()
    private let sourceLabel = UILabel()
    private let messageLabel = UILabel()
    private let progressLabel = UILabel()
    private let progressView = UIProgressView(progressViewStyle: .default)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let choices = UIStackView()
    private let primary = UIButton(type: .system)
    private let closeButton = UIButton(type: .system)

    override func viewDidLoad() {
        super.viewDidLoad()
        buildInterface()
        readSafariPage()
    }

    deinit {
        transfer?.cleanup()
    }

    private func buildInterface() {
        view.backgroundColor = background
        overrideUserInterfaceStyle = .dark
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 18
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        let actions = UIStackView(arrangedSubviews: [primary, closeButton])
        actions.axis = .vertical
        actions.spacing = 4
        actions.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(actions)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: actions.topAnchor, constant: -12),
            actions.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 22),
            actions.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -22),
            actions.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 24),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 22),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -22),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -44)
        ])
        titleLabel.text = "Save with Dylan"
        titleLabel.font = .preferredFont(forTextStyle: .largeTitle)
        titleLabel.textColor = .white
        titleLabel.numberOfLines = 0
        titleLabel.adjustsFontForContentSizeCategory = true
        sourceLabel.font = .preferredFont(forTextStyle: .subheadline)
        sourceLabel.textColor = mint
        sourceLabel.numberOfLines = 0
        sourceLabel.adjustsFontForContentSizeCategory = true
        sourceLabel.text = "From your Safari page"
        messageLabel.font = .preferredFont(forTextStyle: .body)
        messageLabel.textColor = .white
        messageLabel.numberOfLines = 0
        messageLabel.adjustsFontForContentSizeCategory = true
        progressLabel.font = .preferredFont(forTextStyle: .subheadline)
        progressLabel.textColor = muted
        progressLabel.numberOfLines = 0
        progressLabel.adjustsFontForContentSizeCategory = true
        progressView.progressTintColor = mint
        progressView.trackTintColor = panel
        spinner.color = mint
        spinner.hidesWhenStopped = true
        choices.axis = .vertical
        choices.spacing = 10

        var primaryConfiguration = UIButton.Configuration.filled()
        primaryConfiguration.baseBackgroundColor = mint
        primaryConfiguration.baseForegroundColor = background
        primaryConfiguration.cornerStyle = .large
        primaryConfiguration.contentInsets = NSDirectionalEdgeInsets(top: 16, leading: 20, bottom: 16, trailing: 20)
        primary.configuration = primaryConfiguration
        primary.addTarget(self, action: #selector(primaryTapped), for: .touchUpInside)
        primary.accessibilityIdentifier = "SafariDownloadPrimary"
        var closeConfiguration = UIButton.Configuration.plain()
        closeConfiguration.baseForegroundColor = mint
        closeConfiguration.contentInsets = NSDirectionalEdgeInsets(top: 14, leading: 14, bottom: 14, trailing: 14)
        closeButton.configuration = closeConfiguration
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        closeButton.accessibilityIdentifier = "SafariDownloadClose"
        let footer = UILabel()
        footer.text = "Source files keep their quality. X GIFs may be MP4 videos. Safari saves go to Files."
        footer.font = .preferredFont(forTextStyle: .footnote)
        footer.textColor = muted
        footer.numberOfLines = 0
        footer.adjustsFontForContentSizeCategory = true
        let arrangedViews: [UIView] = [titleLabel, sourceLabel, messageLabel, spinner, choices, progressView, progressLabel, footer]
        for item in arrangedViews {
            stack.addArrangedSubview(item)
        }
        show(.loading, message: "Reading this Safari page…")
    }

    private func readSafariPage() {
        let items = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        let providers = items.prefix(2).flatMap { $0.attachments ?? [] }
        guard let provider = providers.prefix(8).first(where: {
            $0.hasItemConformingToTypeIdentifier(UTType.propertyList.identifier)
        }) else {
            showSafariSteps()
            return
        }
        provider.loadItem(forTypeIdentifier: UTType.propertyList.identifier, options: nil) { [weak self] item, error in
            Task { @MainActor [weak self] in
                guard let self, !self.hasFinished else { return }
                guard error == nil,
                      let envelope = item as? [String: Any],
                      let payload = envelope[NSExtensionJavaScriptPreprocessingResultsKey] as? [String: Any] else {
                    self.showSafariSteps()
                    return
                }
                self.receive(payload)
            }
        }
    }

    private func showSafariSteps() {
        show(.empty, message: "Open the post in Safari, play or reveal its media, then use Safari’s Share button → Save with Dylan. Sharing only a link from another app does not include the signed-in webpage.")
    }

    private func receive(_ payload: [String: Any]) {
        do {
            let page = try PageMediaDiscovery.parse(payload)
            result = page
            sourceLabel.text = "From " + (page.pageURL.host ?? "Safari")
            makeChoices(page.candidates)
            let downloadable = page.candidates.indices.filter { page.candidates[$0].kind != .stream }
            if page.mode == .xPost, page.candidates.count == 1, downloadable.count == 1 {
                selectedIndex = downloadable.first
            }
            if downloadable.isEmpty {
                show(.empty, message: page.explanation)
            } else {
                show(.choices, message: page.explanation)
            }
        } catch {
            show(.empty, message: error.localizedDescription)
        }
    }

    private func makeChoices(_ candidates: [MediaCandidate]) {
        for child in choices.arrangedSubviews { choices.removeArrangedSubview(child); child.removeFromSuperview() }
        choiceButtons = candidates.enumerated().map { index, candidate in
            let button = UIButton(type: .system)
            var configuration = UIButton.Configuration.filled()
            configuration.baseBackgroundColor = panel
            configuration.baseForegroundColor = .white
            configuration.cornerStyle = .medium
            configuration.title = DownloadPolicy.cleanTitle(candidate.title)
            configuration.subtitle = detail(for: candidate)
            configuration.titleLineBreakMode = .byWordWrapping
            configuration.subtitleLineBreakMode = .byWordWrapping
            configuration.imagePadding = 12
            configuration.contentInsets = NSDirectionalEdgeInsets(top: 14, leading: 14, bottom: 14, trailing: 14)
            button.configuration = configuration
            button.contentHorizontalAlignment = .leading
            button.tag = index
            button.isEnabled = candidate.kind != .stream
            button.alpha = candidate.kind == .stream ? 0.6 : 1
            button.addTarget(self, action: #selector(choose(_:)), for: .touchUpInside)
            button.accessibilityIdentifier = "SafariMediaChoice\(index)"
            choices.addArrangedSubview(button)
            return button
        }
    }

    private func detail(for candidate: MediaCandidate) -> String {
        if candidate.kind == .stream { return "Streaming playback · Cannot save in this version" }
        let format: String
        if XPostDiscovery.isGIFVideoURL(candidate.url) { format = "MP4 animation" }
        else {
            let suffix = candidate.url.pathExtension.uppercased()
            format = suffix.isEmpty ? candidate.kind.rawValue.capitalized : suffix
        }
        return format + " · " + (candidate.url.host ?? "Source file")
    }

    @objc private func choose(_ sender: UIButton) {
        guard stage == .choices, let page = result,
              page.candidates.indices.contains(sender.tag), page.candidates[sender.tag].kind != .stream else { return }
        selectedIndex = sender.tag
        updateControls()
    }

    private func show(_ stage: Stage, message: String) {
        self.stage = stage
        messageLabel.text = message
        updateControls()
    }

    private func updateControls() {
        let working = stage == .loading || stage == .downloading
        if working { spinner.startAnimating() } else { spinner.stopAnimating() }
        choices.isHidden = !(stage == .choices || stage == .empty)
        progressView.isHidden = stage != .downloading
        progressLabel.isHidden = !(stage == .downloading || stage == .ready || stage == .exporting)
        primary.isHidden = stage == .loading || stage == .downloading || stage == .empty || stage == .failed
        primary.isEnabled = (stage == .choices && selectedIndex != nil) || stage == .ready
        primary.configuration?.title = stage == .ready || stage == .exporting ? "Save to Files" : "Download file"
        primary.configuration?.image = UIImage(systemName: stage == .ready || stage == .exporting ? "folder" : "arrow.down.to.line")
        primary.configuration?.imagePadding = 10
        closeButton.configuration?.title = stage == .downloading ? "Cancel download" : (stage == .ready ? "Discard and close" : "Back to Safari")
        closeButton.isEnabled = stage != .exporting
        isModalInPresentation = stage == .downloading || stage == .exporting
        for (index, button) in choiceButtons.enumerated() {
            let stream = result?.candidates[index].kind == .stream
            button.configuration?.image = UIImage(systemName: stream ? "play.slash" : (selectedIndex == index ? "checkmark.circle.fill" : "circle"))
            if selectedIndex == index { button.accessibilityTraits.insert(.selected) }
            else { button.accessibilityTraits.remove(.selected) }
        }
    }

    @objc private func primaryTapped() {
        if stage == .ready { exportFile(); return }
        guard stage == .choices, let page = result, let index = selectedIndex,
              page.candidates.indices.contains(index) else { return }
        progressView.progress = 0
        progressLabel.text = "Starting…"
        show(.downloading, message: "Downloading the source file. Keep this screen open until it is ready to save.")
        do {
            let download = try SafariDownloadTransfer(candidate: page.candidates[index], progress: { [weak self] received, expected in
                Task { @MainActor [weak self] in self?.updateProgress(received: received, expected: expected) }
            }, completion: { [weak self] result in
                Task { @MainActor [weak self] in self?.completed(result) }
            })
            transfer = download
            download.start()
        } catch {
            completed(.failure(error))
        }
    }

    private func updateProgress(received: Int64, expected: Int64) {
        guard !hasFinished, stage == .downloading else { return }
        let receivedText = ByteCountFormatter.string(fromByteCount: received, countStyle: .file)
        if expected > 0 {
            progressView.setProgress(Float(min(1, Double(received) / Double(expected))), animated: true)
            progressLabel.text = receivedText + " of " + ByteCountFormatter.string(fromByteCount: expected, countStyle: .file)
        } else {
            progressLabel.text = receivedText + " received"
        }
    }

    private func completed(_ result: Result<SafariDownloadedFile, Error>) {
        guard !hasFinished else { return }
        switch result {
        case .success(let saved):
            file = saved
            progressLabel.text = saved.url.lastPathComponent + " · " + ByteCountFormatter.string(fromByteCount: saved.byteCount, countStyle: .file)
            show(.ready, message: "Your source file is ready. Save it to a folder in Files.")
        case .failure(let error):
            show(.failed, message: Self.message(for: error))
        }
    }

    private func exportFile() {
        guard let file, FileManager.default.fileExists(atPath: file.url.path) else {
            show(.failed, message: "The temporary file is no longer available. Return to Safari and share the page again.")
            return
        }
        show(.exporting, message: "Choose where to save your file.")
        let picker = UIDocumentPickerViewController(forExporting: [file.url], asCopy: true)
        picker.delegate = self
        picker.shouldShowFileExtensions = true
        present(picker, animated: true)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        guard !hasFinished else { return }
        show(.ready, message: "The file is still ready. Tap Save to Files to choose a destination; it will not download again.")
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard !urls.isEmpty else { documentPickerWasCancelled(controller); return }
        finishExtension()
    }

    @objc private func closeTapped() {
        if stage == .ready {
            let alert = UIAlertController(title: "Discard this file?", message: "It has not been saved to Files yet.", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Keep file", style: .cancel))
            alert.addAction(UIAlertAction(title: "Discard", style: .destructive) { [weak self] _ in self?.finishExtension() })
            present(alert, animated: true)
        } else {
            finishExtension()
        }
    }

    private func finishExtension() {
        guard !hasFinished else { return }
        hasFinished = true
        transfer?.cleanup()
        transfer = nil
        file = nil
        extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
    }

    static func message(for error: Error) -> String {
        if let failure = error as? DownloaderError {
            switch failure {
            case .authenticationRequired, .htmlInsteadOfFile:
                return "The website did not allow this source file to download outside Safari. Your Safari login is not transferred to this action. No file was saved."
            case .invalidMedia:
                return "The website returned a picture or another response instead of the selected media file. No file was saved. Return to the post in Safari and choose its media again."
            case .unsupportedStream:
                return "Safari exposed streaming playback rather than a complete media file. This version cannot save that stream. No file was saved."
            case .httpStatus(let code) where code == 429:
                return "The website is limiting requests. Pause downloads and try later. No file was saved."
            case .httpStatus(let code) where code == 404 || code == 410:
                return "This source link has expired or is unavailable. Return to the page in Safari, play the media and share it again."
            default:
                return failure.localizedDescription
            }
        }
        if error is CancellationError { return "Download cancelled. No file was saved." }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            if nsError.code == NSURLErrorTimedOut {
                return "The download took too long. Return to Safari and share the page again when your connection is ready. No file was saved."
            }
            return "The source file could not be downloaded on this connection. Return to Safari and check that the media still plays. No file was saved."
        }
        return "The file could not be saved. Check the iPhone’s free storage, then return to Safari and share the page again."
    }
}
