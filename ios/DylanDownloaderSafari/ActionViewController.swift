import UIKit
import UniformTypeIdentifiers
import ImageIO
import Photos
#if DYLAN_SHARE_RUNTIME_TESTS
@testable import DylanDownloader
#endif

/// Browsers can share an exposed page payload; native apps can share a URL or
/// a supported link in text. After an unsuccessful supported-post lookup, the
/// user can explicitly open the original page in Kimiko's own website session.
/// Browser dismissal is not a save result; only a validated page can add sources.
@MainActor
final class ActionViewController: UIViewController, UIAdaptivePresentationControllerDelegate, UIScrollViewDelegate {
    private enum Stage: Equatable { case loading, browsing, choices, downloading, ready, convertingGIF, renderingPost, savingPhotos, savedPhotos, empty, failed }
    private var stage: Stage = .loading
    private var result: PageMediaResult?
    private var selectedAssetIndices: Set<Int> = []
    private var selectedIndex: Int?
    private var savedCandidateIndices: Set<Int> = []
    private var batchIndices: [Int] = []
    private var batchActive = false
    private enum BatchFormat: Equatable { case automatic, original, gif, both, postDetails, instagramMusic }
    private var batchFormat: BatchFormat = .automatic
    private struct PrefetchedDownload: Sendable {
        let id: UUID
        let transfer: SafariDownloadTransfer
        var result: Result<SafariDownloadedFile, Error>?
    }
    private var prefetchedDownloads: [Int: PrefetchedDownload] = [:]
    private var recoveryAttempts = 0
    private var lookup: Task<Void, Never>?
    private var lookupID: UUID?
    private var transfer: SafariDownloadTransfer?
    private var transferID: UUID?
    private var file: SafariDownloadedFile?
    private var hasFinished = false
    private var needsSafariFinalization = false
    private var receivedLink = false
    private var saveToPhotosWhenReady = false
    private var saveAsGIFWhenReady = false
    private var saveVideoAndGIFWhenReady = false
    private var originalVideoSavedForGIF = false
    private var hasSavedToPhotos = false
    private var photoSave: Task<Void, Never>?
    private var receivedLocalFileDirectory: URL?
    private struct ChoiceRow {
        let button: UIButton
        let thumbnail: UIImageView
        let previewSource: MediaPreviewSource
        var requestedThumbnail = false
    }
    private var choiceRows: [ChoiceRow] = []
    private var choiceThumbnailTasks: [Int: Task<Void, Never>] = [:]
    private let choiceThumbnailSize = CGSize(width: 56, height: 44)
    private var sharedPostURL: URL?
    private var sharedArtworkURL: URL?
    private var inputURL: URL?
    private var lastSaveError: String?
    private var postBrowser: SharePostBrowserViewController?
    private var postBrowserID: UUID?
    private var pendingPostBrowser = false
    private var artworkBrowser: ShareArtworkBrowserViewController?
    private var artworkBrowserID: UUID?
    private var pendingArtworkBrowser = false
    private var pendingAudioTrack: URL?
    private var hasAppeared = false

    #if DYLAN_SHARE_RUNTIME_TESTS
    // The native tests compile these same controller/transfer sources without
    // changing the installed app or the extension's release dependencies.
    var fixtureSharedItems: [NSExtensionItem]?
    var fixtureEndingContext: NSExtensionContext?
    var fixtureSessionConfiguration: URLSessionConfiguration?
    var fixtureTemporaryDirectory: URL?
    var fixtureSharedLinkLookup: ((URL) async throws -> PageMediaResult)?
    // Configure offline HTML before presenting the real production controller.
    var fixturePreparePostBrowser: ((SharePostBrowserViewController) -> Void)?
    var fixturePrepareArtworkBrowser: ((ShareArtworkBrowserViewController) -> Void)?
    var fixtureSavedPhotoIdentifier: String?
    var fixtureSavedPhotoIdentifiers: [String] = []
    var fixtureSaveOriginal: ((URL) async throws -> String)?
    var fixtureDisableAutomaticPhotoSave = false
    var fixturePreviewLoader: ((URL) async -> UIImage?)?
    var fixtureChoiceThumbnailLoader: ((URL) async -> UIImage?)?
    var fixtureCopyBackgroundLink: ((URL) -> Void)?
    var fixturePostLinkInbox: ShareDownloadInbox?
    var fixtureQueueBackground: (([MediaCandidate], ShareDownloadInbox.Output) throws -> Void)?
    var fixtureSizeLookup: (@MainActor (MediaCandidate) async -> Int64?)?

    private func fixtureBytes(for candidate: MediaCandidate) async -> Int64? {
        await fixtureSizeLookup?(candidate)
    }
    #endif

    private let background = UIColor(red: 0.03, green: 0.10, blue: 0.14, alpha: 1)
    private let panel = UIColor(red: 0.07, green: 0.15, blue: 0.20, alpha: 1)
    private let mint = UIColor(red: 0.70, green: 0.97, blue: 0.85, alpha: 1)
    private let muted = UIColor(red: 0.66, green: 0.73, blue: 0.78, alpha: 1)
    private let titleLabel = UILabel()
    private let sourceLabel = UILabel()
    private let inputLabel = UILabel()
    private let messageLabel = UILabel()
    private let recoveryLabel = UILabel()
    private let progressLabel = UILabel()
    private let batchProgressLabel = UILabel()
    private let progressView = UIProgressView(progressViewStyle: .default)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let scroll = UIScrollView()
    private let choices = UIStackView()
    private let primary = UIButton(type: .system)
    private var showDetails = false
    private var detailMessage = ""
    private var diagnosticError: String?
    private let shareRequest = UUID()
    private lazy var timeline = DownloadDiagnostics.Timeline(shareRequest: shareRequest)
    private var lastReceivedBytes: Int64 = 0
    private var expectedTransferBytes: Int64?
    private let detailsLabel = UILabel()
    private let detailsButton = UIButton(type: .system)
    private let diagnosticsButton = UIButton(type: .system)
    private let previewImage = UIImageView()
    private var previewTask: Task<Void, Never>?
    private var previewSource: MediaPreviewSource?
    private var sizeTask: Task<Void, Never>?
    private var sizes: [String: Int64] = [:]
    private var checkedSizes: Set<String> = []
    private let gifButton = UIButton(type: .system)
    private let bothButton = UIButton(type: .system)
    private let postDetailsButton = UIButton(type: .system)
    private let instagramMusicButton = UIButton(type: .system)
    private let gifSlot = UIView()
    private let bothSlot = UIView()
    private let batchButton = UIButton(type: .system)
    private let copyBackgroundLinkButton = UIButton(type: .system)
    private let sendPostLinkButton = UIButton(type: .system)
    private let backgroundDownloadButton = UIButton(type: .system)
    private lazy var shareDownloadInbox = ShareDownloadInbox.installed()
    private var requestingBackgroundPhotoAccess = false
    private let closeButton = UIButton(type: .system)
    private let extraActions = UIStackView()

    override func viewDidLoad() {
        super.viewDidLoad()
        DiagnosticsJournal.record(.openedShare, "Share request opened", shareRequest: shareRequest)
        buildInterface()
        readSharedPage()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !hasFinished else { return }
        hasAppeared = true
        DiagnosticsJournal.record(.activity, "Share screen appeared", shareRequest: shareRequest)
        if presentationController?.delegate == nil { presentationController?.delegate = self }
        presentPendingPostBrowser()
        presentPendingArtworkBrowser()
        presentPendingAudioTrack()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        loadVisibleChoiceThumbnails()
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        DiagnosticsJournal.record(.system, "The Share extension received a memory warning", shareRequest: shareRequest)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        loadVisibleChoiceThumbnails()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        hasAppeared = false
        if isBeingDismissed || navigationController?.isBeingDismissed == true || parent?.isBeingDismissed == true {
            finishExtension()
        }
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        if let browser = presentationController.presentedViewController as? SharePostBrowserViewController,
           postBrowser === browser, let operationID = postBrowserID {
            returnFromPostBrowser(operationID: operationID, dismiss: false)
        } else if let browser = presentationController.presentedViewController as? ShareArtworkBrowserViewController,
                  artworkBrowser === browser, let operationID = artworkBrowserID {
            returnFromArtworkBrowser(operationID: operationID, dismiss: false)
        } else if presentationController.presentedViewController === self {
            finishExtension()
        }
    }

    deinit {
        lookup?.cancel()
        previewTask?.cancel()
        for task in choiceThumbnailTasks.values { task.cancel() }
        sizeTask?.cancel()
        photoSave?.cancel()
        transfer?.cleanup()
        if let receivedLocalFileDirectory { try? FileManager.default.removeItem(at: receivedLocalFileDirectory) }
        for photo in prefetchedDownloads.values { photo.transfer.cleanup() }
    }

    private func buildInterface() {
        view.backgroundColor = background
        overrideUserInterfaceStyle = .dark
        scroll.delegate = self
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 18
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        extraActions.axis = .vertical
        extraActions.spacing = 4
        for button in [backgroundDownloadButton, batchButton, sendPostLinkButton, copyBackgroundLinkButton, detailsButton, diagnosticsButton, closeButton] {
            extraActions.addArrangedSubview(button)
        }
        extraActions.isHidden = true
        // Keep the format rows' measured heights while the selection changes.
        for (slot, button) in [(gifSlot, gifButton), (bothSlot, bothButton)] {
            button.translatesAutoresizingMaskIntoConstraints = false
            slot.addSubview(button)
            NSLayoutConstraint.activate([
                button.topAnchor.constraint(equalTo: slot.topAnchor),
                button.bottomAnchor.constraint(equalTo: slot.bottomAnchor),
                button.leadingAnchor.constraint(equalTo: slot.leadingAnchor),
                button.trailingAnchor.constraint(equalTo: slot.trailingAnchor)
            ])
        }
        let mainRow = UIStackView(arrangedSubviews: [primary, postDetailsButton, instagramMusicButton, gifSlot, bothSlot])
        mainRow.axis = .vertical
        mainRow.distribution = .fill
        mainRow.spacing = 8
        let actions = UIStackView(arrangedSubviews: [mainRow, extraActions])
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
        titleLabel.text = "Save with Kimiko"
        titleLabel.font = .preferredFont(forTextStyle: .largeTitle)
        titleLabel.textColor = .white
        titleLabel.numberOfLines = 0
        titleLabel.adjustsFontForContentSizeCategory = true
        sourceLabel.font = .preferredFont(forTextStyle: .subheadline)
        sourceLabel.textColor = mint
        sourceLabel.numberOfLines = 0
        sourceLabel.adjustsFontForContentSizeCategory = true
        sourceLabel.text = "From your shared link or page"
        inputLabel.font = .preferredFont(forTextStyle: .headline)
        inputLabel.textColor = mint
        inputLabel.numberOfLines = 0
        inputLabel.adjustsFontForContentSizeCategory = true
        inputLabel.accessibilityIdentifier = "DylanSharedInputKind"
        inputLabel.isHidden = true
        messageLabel.font = .preferredFont(forTextStyle: .body)
        messageLabel.textColor = .white
        messageLabel.numberOfLines = 0
        messageLabel.adjustsFontForContentSizeCategory = true
        messageLabel.accessibilityIdentifier = "DylanShareStatus"
        recoveryLabel.font = .preferredFont(forTextStyle: .body)
        recoveryLabel.textColor = .white
        recoveryLabel.numberOfLines = 0
        recoveryLabel.adjustsFontForContentSizeCategory = true
        recoveryLabel.accessibilityIdentifier = "DylanSafariPageInstructions"
        recoveryLabel.text = "For X videos that have no shared stream address:\n\n1. In Settings → Apps → Safari → Extensions, enable Kimiko Video Helper and allow X (iOS 18 or newer).\n2. Open the link in the Safari app itself, reload the individual post and play its video.\n3. Share the current page with Safari’s Share button → Kimiko’s Downloader.\n\nThe helper observes stream addresses as the page loads. Apps such as Chrome share a link without their signed-in session. For X links, Browse X Here offers a separate sign-in view; Safari with Kimiko Video Helper remains another option."
        progressLabel.font = .preferredFont(forTextStyle: .subheadline)
        progressLabel.textColor = muted
        progressLabel.numberOfLines = 0
        progressLabel.adjustsFontForContentSizeCategory = true
        batchProgressLabel.font = .preferredFont(forTextStyle: .footnote)
        batchProgressLabel.textColor = muted
        batchProgressLabel.numberOfLines = 0
        batchProgressLabel.adjustsFontForContentSizeCategory = true
        batchProgressLabel.isHidden = true
        batchProgressLabel.accessibilityIdentifier = "SafariBatchProgress"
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
        primaryConfiguration.titleLineBreakMode = .byWordWrapping
        primaryConfiguration.contentInsets = NSDirectionalEdgeInsets(top: 16, leading: 20, bottom: 16, trailing: 20)
        primary.configuration = primaryConfiguration
        primary.addTarget(self, action: #selector(primaryTapped), for: .touchUpInside)
        primary.accessibilityIdentifier = "SafariDownloadPrimary"
        var gifConfiguration = UIButton.Configuration.plain()
        gifConfiguration.baseForegroundColor = mint
        gifConfiguration.image = UIImage(systemName: "photo.on.rectangle.angled")
        gifConfiguration.imagePadding = 10
        gifConfiguration.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14)
        gifButton.configuration = gifConfiguration
        gifButton.addTarget(self, action: #selector(gifTapped), for: .touchUpInside)
        gifButton.accessibilityIdentifier = "SafariSaveAsGIF"
        bothButton.configuration = gifConfiguration
        bothButton.configuration?.title = "Video + GIF"
        bothButton.configuration?.image = UIImage(systemName: "square.stack")
        bothButton.addTarget(self, action: #selector(bothTapped), for: .touchUpInside)
        bothButton.accessibilityIdentifier = "SafariSaveVideoAndGIF"
        postDetailsButton.configuration = gifConfiguration
        postDetailsButton.configuration?.title = "Save with Post Details"
        postDetailsButton.configuration?.titleLineBreakMode = .byWordWrapping
        postDetailsButton.configuration?.image = UIImage(systemName: "person.text.rectangle")
        postDetailsButton.accessibilityIdentifier = "SafariSaveWithPostDetails"
        postDetailsButton.accessibilityHint = "Saves a photo or video with its X post details. Keep this screen open while Kimiko creates it."
        postDetailsButton.addTarget(self, action: #selector(postDetailsTapped), for: .touchUpInside)
        instagramMusicButton.configuration = gifConfiguration
        instagramMusicButton.configuration?.title = "Save with Music"
        instagramMusicButton.configuration?.image = UIImage(systemName: "music.note")
        instagramMusicButton.accessibilityIdentifier = "SafariSaveWithMusic"
        instagramMusicButton.accessibilityHint = "Creates a video from each selected photo and the Instagram soundtrack."
        instagramMusicButton.addTarget(self, action: #selector(instagramMusicTapped), for: .touchUpInside)
        batchButton.configuration = gifConfiguration
        batchButton.configuration?.titleLineBreakMode = .byWordWrapping
        batchButton.configuration?.image = UIImage(systemName: "square.and.arrow.down.on.square")
        batchButton.accessibilityIdentifier = "SafariSaveAll"
        batchButton.addTarget(self, action: #selector(batchTapped), for: .touchUpInside)
        var backgroundLinkConfiguration = UIButton.Configuration.tinted()
        backgroundLinkConfiguration.baseForegroundColor = mint
        backgroundLinkConfiguration.title = "Copy Link for Background Download"
        backgroundLinkConfiguration.titleLineBreakMode = .byWordWrapping
        backgroundLinkConfiguration.image = UIImage(systemName: "arrow.down.circle")
        backgroundLinkConfiguration.imagePadding = 10
        backgroundLinkConfiguration.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14)
        copyBackgroundLinkButton.configuration = backgroundLinkConfiguration
        copyBackgroundLinkButton.accessibilityIdentifier = "SafariCopyBackgroundLink"
        copyBackgroundLinkButton.accessibilityHint = "Copies the link to continue in the Kimiko’s Downloader app."
        copyBackgroundLinkButton.addTarget(self, action: #selector(copyBackgroundLinkTapped), for: .touchUpInside)
        var postLinkConfiguration = backgroundLinkConfiguration
        postLinkConfiguration.title = "Send Link to Kimiko"
        postLinkConfiguration.image = UIImage(systemName: "arrow.up.right.square")
        sendPostLinkButton.configuration = postLinkConfiguration
        sendPostLinkButton.accessibilityIdentifier = "SafariSendPostLink"
        sendPostLinkButton.accessibilityHint = "Prepares this post in Add link for the next time you open Kimiko’s Downloader."
        sendPostLinkButton.addTarget(self, action: #selector(sendPostLinkTapped), for: .touchUpInside)
        backgroundLinkConfiguration.title = "Download in Background"
        backgroundLinkConfiguration.subtitle = "Save original files to Photos"
        backgroundDownloadButton.configuration = backgroundLinkConfiguration
        backgroundDownloadButton.accessibilityIdentifier = "SafariDownloadInBackground"
        backgroundDownloadButton.addTarget(self, action: #selector(backgroundDownloadTapped), for: .touchUpInside)
        var closeConfiguration = UIButton.Configuration.plain()
        closeConfiguration.baseForegroundColor = mint
        closeConfiguration.contentInsets = NSDirectionalEdgeInsets(top: 14, leading: 14, bottom: 14, trailing: 14)
        closeButton.configuration = closeConfiguration
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        closeButton.accessibilityIdentifier = "SafariDownloadClose"
        detailsLabel.font = .preferredFont(forTextStyle: .footnote)
        detailsLabel.textColor = muted
        detailsLabel.numberOfLines = 0
        detailsLabel.isHidden = true
        detailsButton.setTitle("Details", for: .normal)
        detailsButton.accessibilityIdentifier = "SafariDetails"
        detailsButton.addTarget(self, action: #selector(toggleDetails), for: .touchUpInside)
        diagnosticsButton.setTitle("Copy diagnostics", for: .normal)
        diagnosticsButton.accessibilityIdentifier = "SafariCopyDiagnostics"
        diagnosticsButton.addTarget(self, action: #selector(copyDiagnostics), for: .touchUpInside)
        previewImage.contentMode = .scaleAspectFit
        previewImage.clipsToBounds = true
        previewImage.isHidden = true
        previewImage.accessibilityIdentifier = "SafariMediaPreview"
        previewImage.accessibilityLabel = "Media preview"
        previewImage.isAccessibilityElement = true
        let previewHeight = previewImage.heightAnchor.constraint(equalToConstant: 160)
        previewHeight.priority = .defaultHigh
        previewHeight.isActive = true
        let arrangedViews: [UIView] = [previewImage, titleLabel, sourceLabel, inputLabel, messageLabel, spinner, choices, recoveryLabel, progressView, progressLabel, batchProgressLabel, detailsLabel]
        for item in arrangedViews {
            stack.addArrangedSubview(item)
        }
        show(.loading, message: "Reading your shared link or page…")
    }

    private func readSharedPage() {
        guard !hasFinished else { return }
        sizeTask?.cancel()
        dismissPostBrowser(animated: false)
        dismissArtworkBrowser(animated: false)
        sharedPostURL = nil
        sharedArtworkURL = nil
        inputURL = nil
        previewSource = nil
        previewTask?.cancel()
        previewImage.image = nil
        previewImage.isHidden = true
        lastSaveError = nil
        extraActions.isHidden = true
        showDetails = false
        lookup?.cancel()
        let operationID = UUID()
        lookupID = operationID
        transferID = nil
        transfer?.cleanup()
        transfer = nil
        discardPrefetchedDownloads()
        file = nil
        if let receivedLocalFileDirectory { try? FileManager.default.removeItem(at: receivedLocalFileDirectory) }
        receivedLocalFileDirectory = nil
        result = nil
        timeline = DownloadDiagnostics.Timeline(shareRequest: shareRequest)
        expectedTransferBytes = nil
        lastReceivedBytes = 0
        needsSafariFinalization = false
        selectedIndex = nil
        selectedAssetIndices = []
        hasSavedToPhotos = false
        originalVideoSavedForGIF = false
        savedCandidateIndices = []
        batchIndices = []
        batchActive = false
        batchFormat = .automatic
        recoveryAttempts = 0
        makeChoices([])
        show(.loading, message: "Reading your shared link or page…")
        timeline.record("Reading the shared inputs")
        var items = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        #if DYLAN_SHARE_RUNTIME_TESTS
        items = fixtureSharedItems ?? items
        #endif
        lookup = Task { @MainActor [weak self] in
            defer {
                if self?.lookupID == operationID {
                    self?.lookup = nil
                    self?.lookupID = nil
                }
            }
            do {
                let input = try await SharedBrowserInput.load(items: items)
                guard !Task.isCancelled, self?.hasFinished == false, self?.lookupID == operationID else {
                    if case .localFile(let local, _) = input {
                        try? FileManager.default.removeItem(at: local.deletingLastPathComponent())
                    }
                    return
                }
                switch input {
                case .page(let page):
                    self?.needsSafariFinalization = true
                    self?.timeline.record("Read Safari page snapshot")
                    self?.inputURL = page.pageURL
                    self?.timeline.identifyPost(page.pageURL)
                    if SoundCloudTrack.accepts(page.pageURL) { self?.openAudioTrack(page.pageURL); return }
                    self?.sharedPostURL = XPostDiscovery.isPostURL(page.pageURL) ? page.pageURL : nil
                    self?.sharedArtworkURL = ShareArtworkBrowserViewController.recognizedPost(page.pageURL) ? page.pageURL : nil
                    self?.receivedLink = false
                    self?.inputLabel.text = "Open page scanned"
                    self?.inputLabel.isHidden = false
                    if SafariPageRecovery.needsPublicVideoLookup(page) {
                        self?.sourceLabel.text = "From " + (page.pageURL.host ?? "your browser")
                        self?.show(.loading, message: "Checking this post for a downloadable video…")
                    }
                    let recovered = try await SafariPageRecovery.resolve(page)
                    try Task.checkCancellation()
                    guard self?.hasFinished == false, self?.lookupID == operationID else { return }
                    if recovered.candidates != page.candidates {
                        self?.inputLabel.text = "Open page and public link checked"
                    }
                    self?.receive(recovered)
                case .localFile(let local, let kind):
                    let picture = kind == .image
                    self?.timeline.record(picture ? "Read shared picture file" : "Read shared media file")
                    self?.receivedLink = false
                    self?.receivedLocalFileDirectory = local.deletingLastPathComponent()
                    self?.inputLabel.text = picture ? "Picture file shared" : "Media file shared"
                    self?.inputLabel.isHidden = false
                    self?.sourceLabel.text = picture ? "From the sharing app" : "From Chrome or another app"
                    let size = ((try? FileManager.default.attributesOfItem(atPath: local.path))?[.size] as? NSNumber)?.int64Value ?? 0
                    guard size > 0 else { throw PhotoLibrarySaveError.missingFile }
                    self?.file = SafariDownloadedFile(url: local, byteCount: size)
                    self?.result = PageMediaResult(pageURL: local, candidates: [
                        MediaCandidate(url: local, title: picture ? "Shared picture" : "Shared video", kind: kind)
                    ], mode: .generic, explanation: picture ? "A picture file was shared." : "A complete video file was shared.", capped: false)
                    self?.selectedIndex = 0
                    self?.show(.ready, message: picture ? "Save this picture to Photos."
                        : "Save the shared original unchanged, or choose the optional GIF conversion.")
                    self?.loadPreview()
                case .link(let url):
                    self?.timeline.record("Read shared link")
                    self?.inputURL = url
                    self?.timeline.identifyPost(url)
                    if SoundCloudTrack.accepts(url) { self?.openAudioTrack(url); return }
                    self?.receivedLink = true
                    self?.sharedPostURL = XPostDiscovery.isPostURL(url) ? url : nil
                    self?.sharedArtworkURL = ShareArtworkBrowserViewController.recognizedPost(url) ? url : nil
                    self?.inputLabel.text = "Link shared"
                    self?.inputLabel.isHidden = false
                    self?.sourceLabel.text = "From " + (url.host ?? "your shared link")
                    self?.show(.loading, message: "Looking for downloadable media at this link…")
                    let page: PageMediaResult
                    #if DYLAN_SHARE_RUNTIME_TESTS
                    if let inspect = self?.fixtureSharedLinkLookup { page = try await inspect(url) }
                    else { page = try await SharedLinkDiscovery.inspect(url) }
                    #else
                    page = try await SharedLinkDiscovery.inspect(url)
                    #endif
                    try Task.checkCancellation()
                    guard self?.hasFinished == false, self?.lookupID == operationID else { return }
                    self?.receive(page)
                }
            } catch {
                guard self?.hasFinished == false, self?.lookupID == operationID, !Task.isCancelled else { return }
                if let failure = error as? XPostLookupFailure,
                   let post = DiagnosticsJournal.postLink(failure.pageURL), XPostDiscovery.isPostURL(post) {
                    self?.sharedPostURL = post
                    self?.sourceLabel.text = "From " + (post.host ?? "X")
                }
                self?.timeline.recordFailure(error)
                if let failure = error as? ArtworkLookupFailure, let original = self?.inputURL,
                   let observed = try? SharedLinkDiscovery.sharedURL(from: failure.pageURL.absoluteString),
                   observed == failure.pageURL, ShareArtworkBrowserViewController.recognizedPost(observed),
                   ShareArtworkBrowserViewController.samePost(original, observed) || SharedBrowserInput.isGoogleShareURL(original) {
                    // Only the bounded loader's actual final URL can recover a
                    // Google wrapper. Never decode a query into a guessed post.
                    self?.sharedArtworkURL = observed
                    self?.sourceLabel.text = "From " + (observed.host ?? "your shared page")
                }
                let message = (error as? SharedBrowserInput.InputError)?.localizedDescription
                    ?? (error as? PageMediaDiscoveryError)?.localizedDescription
                    ?? SharedLinkDiscovery.message(for: error)
                self?.show(.empty, message: message, error: message)
            }
        }
    }

    private func openAudioTrack(_ url: URL) {
        pendingAudioTrack = url
        show(.browsing, message: "Preparing the SoundCloud track…")
        presentPendingAudioTrack()
    }

    private func presentPendingAudioTrack() {
        guard hasAppeared, !hasFinished, presentedViewController == nil, let track = pendingAudioTrack else { return }
        pendingAudioTrack = nil
        let audio = AudioExportViewController(track: track) { [weak self] in self?.finishExtension() }
        let navigation = UINavigationController(rootViewController: audio)
        navigation.isModalInPresentation = true
        present(navigation, animated: true)
    }

    /// Public lookup remains the fast path. The separate persistent X view
    /// opens only after the user requests it, and never imports a host login.
    private func presentPendingPostBrowser() {
        guard pendingPostBrowser, !hasFinished, stage == .empty,
              let postURL = sharedPostURL, postBrowser == nil,
              presentedViewController == nil, hasAppeared, isViewLoaded, view.window != nil else { return }
        pendingPostBrowser = false
        recoveryAttempts += 1
        let operationID = UUID()
        postBrowserID = operationID
        do {
            let browser = try SharePostBrowserViewController(postURL: postURL,
                onResult: { [weak self] page in
                    self?.receivePostBrowserResult(page, operationID: operationID)
                }, onCancel: { [weak self] in
                    self?.returnFromPostBrowser(operationID: operationID, dismiss: true)
                })
            #if DYLAN_SHARE_RUNTIME_TESTS
            fixturePreparePostBrowser?(browser)
            #endif
            postBrowser = browser
            show(.browsing, message: "Sign in on X here if needed, return to the shared post, play its video and tap Find media.")
            present(browser, animated: true) { [weak self, weak browser] in
                guard let self, let browser, !self.hasFinished,
                      self.postBrowserID == operationID, self.postBrowser === browser else { return }
                browser.presentationController?.delegate = self
            }
            browser.presentationController?.delegate = self
        } catch {
            postBrowserID = nil
            let message = "This link could not be opened in Kimiko. Share one complete X post link and try again."
            show(.empty, message: message, error: message)
        }
    }

    private func receivePostBrowserResult(_ page: PageMediaResult, operationID: UUID) {
        guard !hasFinished, stage == .browsing, postBrowserID == operationID,
              postBrowser != nil, let original = sharedPostURL,
              page.mode == .xPost, XPostDiscovery.postID(for: page.pageURL) == XPostDiscovery.postID(for: original),
              page.candidates.allSatisfy({ candidate in
                  candidate.sourcePageURL.flatMap { XPostDiscovery.postID(for: $0) } == XPostDiscovery.postID(for: original)
              }) else { return }
        dismissPostBrowser(animated: true)
        inputURL = page.pageURL
        inputLabel.text = "Kimiko page scanned"
        inputLabel.isHidden = false
        receive(page)
    }

    private func returnFromPostBrowser(operationID: UUID, dismiss: Bool) {
        guard !hasFinished, postBrowserID == operationID, let browser = postBrowser else { return }
        pendingPostBrowser = false
        postBrowserID = nil
        postBrowser = nil
        browser.stop()
        browser.presentationController?.delegate = nil
        show(.empty, message: "The X view is closed. You can reopen the same post. Kimiko keeps its own sign-in until you clear it or X expires it; closing the view does not save media.")
        if dismiss { browser.dismiss(animated: true) }
    }

    private func dismissPostBrowser(animated: Bool) {
        pendingPostBrowser = false
        postBrowserID = nil
        let browser = postBrowser
        postBrowser = nil
        browser?.stop()
        browser?.presentationController?.delegate = nil
        browser?.dismiss(animated: animated)
    }

    /// A failed anonymous lookup never starts this browser automatically. Its
    /// only entry point is the visible Open page in Kimiko recovery action.
    private func presentPendingArtworkBrowser() {
        guard pendingArtworkBrowser, !hasFinished, stage == .empty,
              let postURL = sharedArtworkURL, artworkBrowser == nil, postBrowser == nil,
              presentedViewController == nil, hasAppeared, isViewLoaded, view.window != nil else { return }
        pendingArtworkBrowser = false
        recoveryAttempts += 1
        let operationID = UUID()
        artworkBrowserID = operationID
        do {
            let browser = try ShareArtworkBrowserViewController(postURL: postURL,
                onResult: { [weak self] page in
                    self?.receiveArtworkBrowserResult(page, operationID: operationID)
                }, onCancel: { [weak self] in
                    self?.returnFromArtworkBrowser(operationID: operationID, dismiss: true)
                })
            #if DYLAN_SHARE_RUNTIME_TESTS
            fixturePrepareArtworkBrowser?(browser)
            #endif
            artworkBrowser = browser
            show(.browsing, message: "Sign in or complete the website’s check here if needed, return to the shared page, then tap Find media.")
            present(browser, animated: true) { [weak self, weak browser] in
                guard let self, let browser, !self.hasFinished,
                      self.artworkBrowserID == operationID, self.artworkBrowser === browser else { return }
                browser.presentationController?.delegate = self
            }
            browser.presentationController?.delegate = self
        } catch {
            artworkBrowserID = nil
            let message = "This link could not be opened in Kimiko. Share the link to the individual post and try again."
            show(.empty, message: message, error: message)
        }
    }

    private func receiveArtworkBrowserResult(_ page: PageMediaResult, operationID: UUID) {
        guard !hasFinished, stage == .browsing, artworkBrowserID == operationID,
              artworkBrowser != nil, let original = sharedArtworkURL, page.mode == .generic,
              ShareArtworkBrowserViewController.samePost(page.pageURL, original), !page.candidates.isEmpty,
              page.candidates.allSatisfy({ candidate in
                  candidate.sourcePageURL.map { ShareArtworkBrowserViewController.samePost($0, original) } == true
              }) else { return }
        dismissArtworkBrowser(animated: true)
        inputURL = page.pageURL
        inputLabel.text = "Kimiko page scanned"
        inputLabel.isHidden = false
        receive(page)
    }

    private func returnFromArtworkBrowser(operationID: UUID, dismiss: Bool) {
        guard !hasFinished, artworkBrowserID == operationID, let browser = artworkBrowser else { return }
        pendingArtworkBrowser = false
        artworkBrowserID = nil
        artworkBrowser = nil
        browser.stop()
        browser.presentationController?.delegate = nil
        show(.empty, message: "The page view is closed. You can reopen the same shared page. Kimiko keeps its own sign-in until you clear it or the website expires it; closing the view does not save media.")
        if dismiss { browser.dismiss(animated: true) }
    }

    private func dismissArtworkBrowser(animated: Bool) {
        pendingArtworkBrowser = false
        artworkBrowserID = nil
        let browser = artworkBrowser
        artworkBrowser = nil
        browser?.stop()
        browser?.presentationController?.delegate = nil
        browser?.dismiss(animated: animated)
    }

    private func receive(_ original: PageMediaResult) {
        discardPrefetchedDownloads()
        if ShareArtworkBrowserViewController.recognizedPost(original.pageURL) {
            sharedArtworkURL = original.pageURL
        }
        sizeTask?.cancel()
        sizes = [:]
        checkedSizes = []
        let page = PageMediaResult(pageURL: original.pageURL,
                                   candidates: MediaCandidate.selectableAssets(in: MediaQuality.orderedCandidates(original.candidates)),
                                   mode: original.mode, explanation: original.explanation, capped: original.capped,
                                   xVideoState: original.xVideoState, xVideoCount: original.xVideoCount, xDiscovery: original.xDiscovery)
        result = page
        timeline.identifyPost(page.pageURL)
        if sharedPostURL == nil, XPostDiscovery.isPostURL(page.pageURL) {
            sharedPostURL = page.pageURL
        }
        selectedIndex = nil
        selectedAssetIndices = []
        sourceLabel.text = "From " + (page.pageURL.host ?? "your browser")
        makeChoices(page.candidates)
        let downloadable = page.candidates.indices.filter { canDownload(page.candidates[$0]) }
        if original.candidates.count == 1, let first = original.candidates.first,
           let index = page.candidates.firstIndex(where: { $0.id == first.id }), downloadable.contains(index) {
            selectedIndex = index
            selectedAssetIndices = [index]
        }
        let hasStream = page.candidates.contains { $0.canAssembleVideo }
        let explanation = hasStream
            ? "Found this post’s video stream. Download will check its format and assemble the exposed video and audio into an MP4. Keep this screen open."
            : page.explanation
        if downloadable.isEmpty, timeline.postURL != nil {
            timeline.recordFailureCode("No downloadable media found on this post")
            show(.empty, message: explanation, error: explanation)
        } else {
            show(downloadable.isEmpty ? .empty : .choices, message: explanation)
        }
        loadPreview()
        checkVisibleSizes()
    }

    private func sizeLabel(for candidate: MediaCandidate) -> String {
        if let bytes = MediaFileSize.knownBytes(for: candidate) ?? sizes[candidate.id] { return MediaFileSize.label(bytes) }
        if !MediaFileSize.needsLookup(candidate) || checkedSizes.contains(candidate.id) { return "Size unavailable" }
        return "Checking size…"
    }

    private func checkVisibleSizes() {
        sizeTask?.cancel()
        guard let page = result, stage == .choices || stage == .failed else { return }
        let indices = page.candidates.indices.filter {
            let candidate = page.candidates[$0]
            return MediaFileSize.needsLookup(candidate) && !checkedSizes.contains(candidate.id)
        }
        sizeTask = Task { @MainActor [weak self] in
            await withTaskGroup(of: (Int, Int64?).self) { group in
                var remaining = indices.makeIterator()
                func enqueueNext() {
                    guard let index = remaining.next() else { return }
                    let candidate = page.candidates[index]
                    group.addTask { [weak self] in
                        #if DYLAN_SHARE_RUNTIME_TESTS
                        let bytes = await self?.fixtureBytes(for: candidate)
                        #else
                        let bytes = await MediaFileSizeCache.shared.bytes(for: candidate)
                        #endif
                        return (index, bytes)
                    }
                }
                for _ in 0..<MediaFileSizeCache.parallelism { enqueueNext() }
                for await (index, bytes) in group {
                    guard !Task.isCancelled, let self, !self.hasFinished,
                          self.result?.pageURL == page.pageURL else { group.cancelAll(); return }
                    let candidate = page.candidates[index]
                    self.sizes[candidate.id] = bytes
                    self.checkedSizes.insert(candidate.id)
                    self.choiceRows[index].button.configuration?.subtitle = self.choiceSubtitle(for: candidate, index: index)
                    enqueueNext()
                }
            }
        }
    }

    private func canDownload(_ candidate: MediaCandidate) -> Bool {
        candidate.isDownloadable
    }

    private func makeChoices(_ candidates: [MediaCandidate]) {
        cancelChoiceThumbnails()
        for child in choices.arrangedSubviews { choices.removeArrangedSubview(child); child.removeFromSuperview() }
        choiceRows = candidates.enumerated().map { index, candidate in
            let button = UIButton(type: .system)
            let thumbnail = UIImageView(image: UIImage(systemName: candidate.kind == .image ? "photo" : "play.rectangle"))
            thumbnail.tintColor = muted
            thumbnail.backgroundColor = background
            thumbnail.contentMode = .center
            thumbnail.layer.cornerRadius = 7
            thumbnail.clipsToBounds = true
            thumbnail.translatesAutoresizingMaskIntoConstraints = false
            thumbnail.accessibilityIdentifier = "SafariMediaChoiceThumbnail\(index)"
            button.addSubview(thumbnail)
            let rowInset: CGFloat = 14
            NSLayoutConstraint.activate([
                thumbnail.leadingAnchor.constraint(equalTo: button.leadingAnchor, constant: rowInset),
                thumbnail.centerYAnchor.constraint(equalTo: button.centerYAnchor),
                thumbnail.widthAnchor.constraint(equalToConstant: choiceThumbnailSize.width),
                thumbnail.heightAnchor.constraint(equalToConstant: choiceThumbnailSize.height),
                button.heightAnchor.constraint(greaterThanOrEqualToConstant: 64)
            ])
            var configuration = UIButton.Configuration.filled()
            configuration.baseBackgroundColor = panel
            configuration.baseForegroundColor = .white
            configuration.cornerStyle = .medium
            if candidate.isCover == true { configuration.title = "Cover image" }
            else if candidate.savesAsGIFByDefault { configuration.title = "GIF animation" }
            else if candidate.kind == .image { configuration.title = "Photo \(index + 1)" }
            else if HLSDownloadPolicy.source(for: candidate) == .xVideos {
                configuration.title = candidate.isDownloadable ? "High-quality video" : "Stream quality"
            } else { configuration.title = "Video \(index + 1)" }
            configuration.subtitle = choiceSubtitle(for: candidate, index: index)
            configuration.titleLineBreakMode = .byWordWrapping
            configuration.subtitleLineBreakMode = .byWordWrapping
            configuration.imagePlacement = .trailing
            configuration.imagePadding = 12
            configuration.contentInsets = NSDirectionalEdgeInsets(top: rowInset, leading: rowInset + choiceThumbnailSize.width + 12,
                                                                      bottom: rowInset, trailing: rowInset)
            button.configuration = configuration
            button.contentHorizontalAlignment = .leading
            button.tag = index
            button.isEnabled = canDownload(candidate)
            button.alpha = canDownload(candidate) ? 1 : 0.6
            button.addTarget(self, action: #selector(choose(_:)), for: .touchUpInside)
            button.accessibilityIdentifier = "SafariMediaChoice\(index)"
            choices.addArrangedSubview(button)
            return ChoiceRow(button: button, thumbnail: thumbnail, previewSource: MediaPreviewSource(candidate))
        }
    }

    private func loadVisibleChoiceThumbnails() {
        let available = 3 - choiceThumbnailTasks.count
        guard available > 0, !hasFinished, !choices.isHidden, scroll.window != nil else { return }
        let viewport = scroll.bounds.insetBy(dx: 0, dy: -44)
        let visibleRows = choiceRows.indices.lazy.filter { [self] index in
            let row = self.choiceRows[index]
            return !row.requestedThumbnail && (row.previewSource.poster != nil || row.previewSource.video != nil)
                && viewport.intersects(row.button.convert(row.button.bounds, to: self.scroll))
        }
        for index in Array(visibleRows.prefix(available)) {
            choiceRows[index].requestedThumbnail = true
            let source = choiceRows[index].previewSource
            choiceThumbnailTasks[index] = Task { @MainActor [weak self] in
                let image: UIImage?
                #if DYLAN_SHARE_RUNTIME_TESTS
                if let address = source.poster ?? source.video { image = await self?.fixtureChoiceThumbnailLoader?(address) }
                else { image = nil }
                #else
                image = await MediaPreviewLoader.shared.image(for: source)
                #endif
                guard !Task.isCancelled, let self else { return }
                self.choiceThumbnailTasks[index] = nil
                if let image, let pixels = image.cgImage {
                    let thumbnail = self.choiceRows[index].thumbnail
                    let scale = max(1, thumbnail.traitCollection.displayScale)
                    let size = CGSize(width: self.choiceThumbnailSize.width * scale, height: self.choiceThumbnailSize.height * scale)
                    let needsResizing = CGFloat(pixels.width) > size.width || CGFloat(pixels.height) > size.height
                    if let fitted = needsResizing ? image.preparingThumbnail(of: size) : image {
                        thumbnail.image = fitted
                        thumbnail.contentMode = .scaleAspectFill
                    }
                }
                self.loadVisibleChoiceThumbnails()
            }
        }
    }

    private func cancelChoiceThumbnails() {
        for task in choiceThumbnailTasks.values { task.cancel() }
        choiceThumbnailTasks.removeAll()
    }

    private func choiceSubtitle(for candidate: MediaCandidate, index: Int) -> String {
        let description = showDetails ? detail(for: candidate, index: index) : candidate.choiceSubtitle
        return description + " · " + sizeLabel(for: candidate)
    }

    private func detail(for candidate: MediaCandidate, index: Int) -> String {
        let format = candidate.savesAsGIFByDefault ? "GIF"
            : RedditPostDiscovery.canDownloadVideo(candidate) ? "Assemble as MP4"
            : HLSDownloadPolicy.canDownload(candidate) ? "HLS · Assemble as MP4"
            : candidate.kind == .stream ? "Unsupported playback stream"
            : candidate.formatLabel
        let isVideo = !candidate.savesAsGIFByDefault && (candidate.kind == .video || candidate.kind == .stream)
        var parts = isVideo ? [candidate.quality?.displayLabel ?? "Resolution checked after downloading", format] : [format]
        parts.append(candidate.url.host ?? "Source file")
        if isVideo && candidate.quality == nil {
            let name = DownloadPolicy.cleanTitle(String(candidate.url.lastPathComponent.prefix(70)))
            parts.append("Source \(index + 1)" + (name.isEmpty ? "" : " · " + name))
        }
        return parts.joined(separator: " · ")
    }

    @objc private func choose(_ sender: UIButton) {
        guard stage == .choices || stage == .failed, let page = result,
              page.candidates.indices.contains(sender.tag), !savedCandidateIndices.contains(sender.tag),
              canDownload(page.candidates[sender.tag]) else { return }
        if !selectedAssetIndices.insert(sender.tag).inserted { selectedAssetIndices.remove(sender.tag) }
        selectedIndex = sender.tag
        if stage == .failed { show(.choices, message: "Choose the source you want, then try the download again.") }
        else { updateControls() }
        loadPreview()
    }

    private var batchProgress: String {
        guard batchIndices.count > 1, let index = selectedIndex, let position = batchIndices.firstIndex(of: index) else { return "" }
        return " \(position + 1)/\(batchIndices.count)"
    }

    private var usesSiteSpecificLookup: Bool {
        inputURL.map {
            YouTubeDiscovery.isWebsiteURL($0) || TikTokVideoDiscovery.isWebsiteURL($0)
                || InstagramPostDiscovery.story(for: $0) != nil
        } == true
    }

    private func show(_ stage: Stage, message: String, error: String? = nil) {
        self.stage = stage
        detailMessage = message
        diagnosticError = error
        timeline.record(error == nil ? String(describing: stage) : "\(stage) failed")
        detailsLabel.text = message
        switch stage {
        case .loading: messageLabel.text = "Finding downloadable media…"
        case .choices: break
        case .downloading: messageLabel.text = "Downloading" + batchProgress + "… Keep this screen open."
        case .ready: messageLabel.text = lastSaveError ?? "Ready for Photos."
        case .convertingGIF: messageLabel.text = "Creating GIF" + batchProgress + "… Keep this screen open."
        case .renderingPost: messageLabel.text = "Adding post details" + batchProgress + "… Keep this screen open."
        case .savingPhotos: messageLabel.text = "Saving to Photos" + batchProgress + "…"
        case .savedPhotos: messageLabel.text = savedCandidateIndices.count > 1
            ? "Saved \(savedCandidateIndices.count) items to Photos."
            : batchFormat == .postDetails ? "Saved with post details to Photos."
            : batchFormat == .instagramMusic ? "Saved video with music to Photos." : "Saved to Photos."
        case .failed: messageLabel.text = "Couldn’t finish saving. Your original has not been replaced."
        case .empty where usesSiteSpecificLookup: messageLabel.text = message
        case .empty: messageLabel.text = sharedPostURL != nil
            ? "Kimiko found no downloadable file for this X post. Tap Browse X Here. Play the video if there is one, then tap Find media."
            : sharedArtworkURL != nil
            ? "This post needs another lookup. Open page in Kimiko, then tap Find media."
            : (result?.xVideoCount ?? 0) > 0
            ? "Video player found; no downloadable source was available."
            : "No downloadable source was available for this shared link."
        case .browsing: messageLabel.text = "Open the post and tap Find media."
        }
        updateControls()
    }

    private func updateControls() {
        guard !hasFinished else {
            spinner.stopAnimating()
            primary.isEnabled = false
            batchButton.isEnabled = false
            copyBackgroundLinkButton.isEnabled = false
            sendPostLinkButton.isEnabled = false
            backgroundDownloadButton.isEnabled = false
            detailsButton.isEnabled = false
            diagnosticsButton.isEnabled = false
            gifButton.isEnabled = false
            bothButton.isEnabled = false
            postDetailsButton.isEnabled = false
            instagramMusicButton.isEnabled = false
            closeButton.isEnabled = false
            isModalInPresentation = false
            return
        }
        detailsLabel.isHidden = !showDetails
        diagnosticsButton.isHidden = !showDetails && stage != .failed && stage != .empty
        detailsButton.setTitle(showDetails ? "Hide details" : "Details", for: .normal)
        let working = stage == .loading || stage == .downloading || stage == .convertingGIF || stage == .renderingPost || stage == .savingPhotos
        if working { spinner.startAnimating() } else { spinner.stopAnimating() }
        let remaining = remainingOriginalIndices
        batchButton.isHidden = !((stage == .choices || stage == .failed) && remaining.count > 1)
        batchButton.isEnabled = !working && !remaining.isEmpty
        batchButton.configuration?.title = "Save all \(remaining.count) to Photos"
        choices.isHidden = !(stage == .choices || stage == .empty || stage == .failed)
        recoveryLabel.isHidden = usesSiteSpecificLookup || (stage != .empty && stage != .failed)
            || (!receivedLink && sharedPostURL == nil && sharedArtworkURL == nil)
        if sharedPostURL != nil {
            recoveryLabel.text = "Browse X in this Share sheet. Sign in if needed, play the video, then tap Find media."
        } else if sharedArtworkURL != nil {
            recoveryLabel.text = "Open the page in Kimiko. Sign in or complete the website’s check if needed, return to the shared page, then tap Find media. This view keeps its own sign-in; Google and Chrome do not share theirs."
        } else {
            recoveryLabel.text = "Open the page in Safari, play the media, then share the page again."
        }
        progressView.isHidden = stage != .downloading
        progressLabel.isHidden = !(stage == .downloading || stage == .convertingGIF) && (!showDetails || !(stage == .ready || stage == .savingPhotos || stage == .savedPhotos))
        updateBatchProgress()
        primary.configuration?.baseBackgroundColor = mint
        primary.configuration?.baseForegroundColor = background
        primary.isHidden = working || stage == .browsing || (stage == .savedPhotos && remaining.isEmpty)
        let selected = selectedRemainingIndices.compactMap { result?.candidates[$0] }
        let allGIFs = !selected.isEmpty && selected.allSatisfy { $0.canSaveAsGIF }
        let allVideos = !selected.isEmpty && selected.allSatisfy { $0.canConvertToGIF }
        let hasGIFChoice = selected.contains { $0.canSaveAsGIF }
        let readyGIF = stage == .ready && file != nil && selectedCandidate?.canSaveAsGIF == true
        let choosing = stage == .choices || stage == .failed
        postDetailsButton.isHidden = !(choosing && !selected.isEmpty && selected.allSatisfy(\.canSaveWithXPostDetails)
            || stage == .ready && file != nil && selectedCandidate?.canSaveWithXPostDetails == true)
        postDetailsButton.isEnabled = !working
        instagramMusicButton.isHidden = !(choosing && !selected.isEmpty && selected.allSatisfy(\.canSaveWithInstagramMusic))
        instagramMusicButton.isEnabled = !working && !instagramMusicButton.isHidden
        let backgroundAvailable = choosing && usesSharedDownloadQueue
            && remaining.contains { index in
                result.map { ShareDownloadInbox.supports($0.candidates[index]) } == true
            }
        backgroundDownloadButton.isHidden = !backgroundAvailable
        backgroundDownloadButton.isEnabled = backgroundAvailable && !requestingBackgroundPhotoAccess
            && !selected.isEmpty && selected.allSatisfy(ShareDownloadInbox.supports)
        backgroundDownloadButton.configuration?.subtitle = selected.contains(where: \.canConvertToGIF) && allGIFs
            ? "Choose video or GIF" : "Save to Photos"
        let offersPostHandoff = stage == .empty && sharedPostURL != nil
        sendPostLinkButton.isHidden = !offersPostHandoff
        sendPostLinkButton.isEnabled = offersPostHandoff
        copyBackgroundLinkButton.isHidden = offersPostHandoff || backgroundDownloadLink == nil || backgroundDownloadButton.isEnabled
        let automaticGIFs = !selected.isEmpty && selected.allSatisfy(\.savesAsGIFByDefault)
        let originalAlternative = offersOriginalInsteadOfGIF
        primary.isEnabled = stage == .empty || (stage == .ready && !originalVideoSavedForGIF) || (stage == .savedPhotos && !remaining.isEmpty) ||
            (choosing && !selected.isEmpty && selected.allSatisfy { prefersPhotos($0) })
        gifButton.isHidden = !(choosing && hasGIFChoice || readyGIF)
            || (choosing && automaticGIFs && !selected.contains(where: \.canConvertToGIF))
        gifButton.isEnabled = !working && (choosing && allGIFs || readyGIF)
        gifButton.configuration?.title = originalAlternative ? (allVideos || stage == .ready ? "Video" : "Originals") : "GIF"
        gifButton.accessibilityHint = originalVideoSavedForGIF ? "Retry the GIF, then continue the selected batch without saving this video again." : "Save each selected animation as a GIF without audio."
        bothButton.configuration?.title = "Video + GIF"
        if stage == .choices, selected.count > 1 {
            messageLabel.text = "\(selected.count) selected"
        } else if stage == .choices {
            messageLabel.text = "Choose what to save."
        }
        bothButton.isHidden = !(choosing && selected.contains { $0.canConvertToGIF } || readyGIF && selectedCandidate?.canConvertToGIF == true)
            || originalVideoSavedForGIF
        bothButton.isEnabled = gifButton.isEnabled && (choosing ? allVideos : selectedCandidate?.canConvertToGIF == true)
        let availableChoices = remaining.compactMap { result?.candidates[$0] }
        gifSlot.isHidden = gifButton.isHidden && !(choosing && availableChoices.contains(where: \.canSaveAsGIF))
        bothSlot.isHidden = bothButton.isHidden && !(choosing && availableChoices.contains(where: \.canConvertToGIF))
        extraActions.isHidden = readyGIF && lastSaveError == nil
        primary.configuration?.title = stage == .savedPhotos ? "Choose another item from this post" :
            stage == .empty ? (sharedPostURL != nil ? "Browse X Here" : sharedArtworkURL != nil ? "Open page in Kimiko" : "Check shared link again") : stage == .failed ? "Try download again" :
            stage == .ready ? (batchFormat == .instagramMusic ? "Save video to Photos" : "Save original to Photos")
            : selected.count > 1 ? "Save selected to Photos" : (selected.first?.defaultSaveTitle ?? "Save to Photos")
        if stage == .choices && automaticGIFs {
            primary.configuration?.title = selected.count == 1 ? "Save GIF" : "Save GIFs"
        } else if stage == .ready && receivedLocalFileDirectory != nil && selectedCandidate?.kind == .image {
            primary.configuration?.title = "Save to Photos"
        } else if stage == .ready && originalAlternative {
            primary.configuration?.title = "Save GIF"
        } else if (stage == .choices && allVideos || stage == .ready && selectedCandidate?.canConvertToGIF == true) {
            primary.configuration?.title = "Video"
        }
        primary.configuration?.image = UIImage(systemName: stage == .empty && sharedPostURL != nil ? "person.crop.circle" : stage == .empty && sharedArtworkURL != nil ? "globe" : stage == .empty || stage == .failed ? "arrow.clockwise" : "arrow.down.to.line")
        primary.configuration?.imagePadding = 10
        closeButton.configuration?.title = stage == .renderingPost ? "Cancel post export" : stage == .convertingGIF ? "Cancel GIF conversion" : stage == .downloading ? "Cancel download" :
            (stage == .ready && !originalVideoSavedForGIF ? "Discard and close" : stage == .savedPhotos ? "Done" : "Close")
        closeButton.isEnabled = stage != .savingPhotos
        isModalInPresentation = working
        for (index, row) in choiceRows.enumerated() {
            let button = row.button
            button.isEnabled = !working && !savedCandidateIndices.contains(index) && (result.map { canDownload($0.candidates[index]) } ?? false)
            let unsupported = result.map { !canDownload($0.candidates[index]) } ?? true
            if let candidate = result?.candidates[index] {
                button.configuration?.subtitle = choiceSubtitle(for: candidate, index: index)
            }
            if savedCandidateIndices.contains(index) { button.configuration?.subtitle = "Saved to Photos" }
            let selected = selectedAssetIndices.contains(index)
            button.configuration?.image = UIImage(systemName: unsupported ? "play.slash" : (selected ? "checkmark.circle.fill" : "circle"))
            button.accessibilityValue = selected ? "Selected" : "Not selected"
            if selected { button.accessibilityTraits.insert(.selected) }
            else { button.accessibilityTraits.remove(.selected) }
        }
    }

    private var backgroundDownloadLink: URL? {
        guard stage == .loading || stage == .choices || stage == .failed || stage == .empty || stage == .downloading,
              let url = sharedPostURL ?? sharedArtworkURL ?? inputURL,
              let safeURL = try? SharedLinkDiscovery.sharedURL(from: url.absoluteString) else { return nil }
        if stage == .empty, InstagramPostDiscovery.story(for: safeURL) != nil { return nil }
        guard let post = XPostDiscovery.browserPostURL(for: safeURL),
              var link = URLComponents(url: post, resolvingAgainstBaseURL: false) else { return safeURL }
        link.query = nil
        link.fragment = nil
        return link.url
    }

    private var usesSharedDownloadQueue: Bool {
        #if DYLAN_SHARE_RUNTIME_TESTS
        fixtureQueueBackground != nil
        #else
        shareDownloadInbox != nil
        #endif
    }

    @objc private func backgroundDownloadTapped() {
        guard !hasFinished, presentedViewController == nil, backgroundDownloadButton.isEnabled, usesSharedDownloadQueue,
              stage == .choices || stage == .failed else { return }
        let selected = selectedRemainingIndices.compactMap { result?.candidates[$0] }
        guard !selected.isEmpty, selected.allSatisfy(ShareDownloadInbox.supports) else { return }
        guard selected.contains(where: \.canConvertToGIF), selected.allSatisfy(ShareDownloadInbox.Output.gif.supports) else {
            prepareBackgroundDownload(selected, output: .original)
            return
        }
        let formats = UIAlertController(title: "Download in Background",
            message: "iOS schedules GIF conversion after the download.", preferredStyle: .actionSheet)
        formats.addAction(UIAlertAction(title: selected.allSatisfy(\.canConvertToGIF) ? "Video" : "Originals", style: .default) { [weak self] _ in
            self?.prepareBackgroundDownload(selected, output: .original)
        })
        formats.addAction(UIAlertAction(title: "GIF", style: .default) { [weak self] _ in
            self?.prepareBackgroundDownload(selected, output: .gif)
        })
        if selected.allSatisfy(ShareDownloadInbox.Output.videoAndGIF.supports) {
            formats.addAction(UIAlertAction(title: "Video + GIF", style: .default) { [weak self] _ in
                self?.prepareBackgroundDownload(selected, output: .videoAndGIF)
            })
        }
        formats.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        formats.popoverPresentationController?.sourceView = backgroundDownloadButton
        formats.popoverPresentationController?.sourceRect = backgroundDownloadButton.bounds
        present(formats, animated: true)
    }

    private func prepareBackgroundDownload(_ selected: [MediaCandidate], output: ShareDownloadInbox.Output) {
        #if !DYLAN_SHARE_RUNTIME_TESTS
        // A background wake can't present the first Photos permission prompt.
        if PHPhotoLibrary.authorizationStatus(for: .addOnly) == .notDetermined {
            requestingBackgroundPhotoAccess = true
            backgroundDownloadButton.isEnabled = false
            Task { @MainActor [weak self] in
                _ = await PhotoLibrarySaver.requestAddAccessIfNeeded()
                guard let self else { return }
                self.requestingBackgroundPhotoAccess = false
                self.enqueueBackgroundDownload(selected, output: output)
            }
            return
        }
        #endif
        enqueueBackgroundDownload(selected, output: output)
    }

    private func enqueueBackgroundDownload(_ selected: [MediaCandidate], output: ShareDownloadInbox.Output) {
        guard !hasFinished, stage == .choices || stage == .failed else { return }
        timeline.record("Handing the download to iOS")
        do {
            #if DYLAN_SHARE_RUNTIME_TESTS
            if let enqueue = fixtureQueueBackground { try enqueue(selected, output) }
            #else
            guard let shareDownloadInbox else { throw DownloaderError.storageUnavailable }
            try shareDownloadInbox.enqueue(selected, output: output, estimatedBytes: sizes, shareRequest: shareRequest)
            #endif
            timeline.record("Background download queued")
            UIAccessibility.post(notification: .announcement, argument: "Downloading in the background")
            finishExtension()
        } catch {
            timeline.recordFailure(error)
            show(.choices, message: "Couldn’t queue this background download. " + error.localizedDescription,
                 error: error.localizedDescription)
        }
    }

    @objc private func copyBackgroundLinkTapped() {
        guard !hasFinished, presentedViewController == nil, let link = backgroundDownloadLink else { return }
        #if DYLAN_SHARE_RUNTIME_TESTS
        if let copy = fixtureCopyBackgroundLink {
            copy(link)
            return
        }
        #endif
        UIPasteboard.general.setItems([[UTType.url.identifier: link as NSURL]], options: [.localOnly: true])
        let isTransferring = stage == .downloading
        let nextSteps = "Open Kimiko’s Downloader and tap Paste, then Find Media. Choose what to save and tap Download in Background when available."
        let instructions = UIAlertController(title: "Link copied",
            message: isTransferring ? "Closing this sheet stops this transfer. " + nextSteps : nextSteps,
            preferredStyle: .alert)
        if isTransferring {
            instructions.addAction(UIAlertAction(title: "Keep Downloading Here", style: .cancel))
        }
        instructions.addAction(UIAlertAction(title: "Close Share", style: .default) { [weak self] _ in self?.finishExtension() })
        present(instructions, animated: true)
    }

    @objc private func sendPostLinkTapped() {
        guard !hasFinished, stage == .empty, presentedViewController == nil,
              let post = DiagnosticsJournal.postLink(sharedPostURL), XPostDiscovery.isPostURL(post) else { return }
        let inbox: ShareDownloadInbox?
        #if DYLAN_SHARE_RUNTIME_TESTS
        inbox = fixturePostLinkInbox ?? ShareDownloadInbox.installed()
        #else
        inbox = ShareDownloadInbox.installed()
        #endif
        let instructions: UIAlertController
        do {
            guard let inbox else { throw DownloaderError.storageUnavailable }
            try inbox.savePostLink(post)
            instructions = UIAlertController(title: "Link sent to Kimiko",
                message: "Open Kimiko’s Downloader when you’re ready. The post will be in Add link.", preferredStyle: .alert)
        } catch {
            UIPasteboard.general.setItems([[UTType.url.identifier: post as NSURL]], options: [.localOnly: true])
            instructions = UIAlertController(title: "Link copied",
                message: "Open Kimiko’s Downloader and tap Paste in Add link.", preferredStyle: .alert)
        }
        instructions.addAction(UIAlertAction(title: "Close Share", style: .default) { [weak self] _ in self?.finishExtension() })
        present(instructions, animated: true)
    }

    @objc private func primaryTapped() {
        guard !hasFinished else { return }
        if stage == .savedPhotos {
            selectedIndex = remainingOriginalIndices.count == 1 ? remainingOriginalIndices.first : nil
            selectedAssetIndices = Set(selectedIndex.map { [$0] } ?? [])
            show(.choices, message: "Choose another item, or save all remaining originals. Already saved items are marked.")
            loadPreview()
            checkVisibleSizes()
            return
        }
        if stage == .empty {
            if sharedPostURL != nil {
                pendingPostBrowser = true
                presentPendingPostBrowser()
            } else if sharedArtworkURL != nil {
                pendingArtworkBrowser = true
                presentPendingArtworkBrowser()
            } else { readSharedPage() }
            return
        }
        if stage == .ready {
            if !originalVideoSavedForGIF {
                if offersOriginalInsteadOfGIF { saveAsGIFToPhotos() }
                else {
                    if batchFormat != .instagramMusic { batchFormat = .original }
                    saveToPhotos()
                }
            }
            return
        }
        if stage == .choices || stage == .failed {
            beginSelectedSave(stage == .failed ? batchFormat : .automatic)
        }
    }

    @objc private func gifTapped() {
        guard !hasFinished else { return }
        if offersOriginalInsteadOfGIF {
            if stage == .ready { batchFormat = .original; saveToPhotos() }
            else { beginSelectedSave(.original) }
            return
        }
        if stage == .ready {
            // A GIF retry after the paired video was saved keeps combined
            // mode for later items. Otherwise this button chooses GIF-only.
            if !originalVideoSavedForGIF { batchFormat = .gif }
            if selectedCandidate?.isOriginalGIF == true || selectedCandidate?.pixivAnimation != nil { saveToPhotos() }
            else { saveAsGIFToPhotos(saveOriginalToo: batchFormat == .both) }
        }
        else if stage == .choices || stage == .failed {
            beginSelectedSave(.gif)
        }
    }

    @objc private func bothTapped() {
        guard !hasFinished else { return }
        if stage == .ready { batchFormat = .both; saveAsGIFToPhotos(saveOriginalToo: true) }
        else if stage == .choices || stage == .failed {
            beginSelectedSave(.both)
        }
    }

    @objc private func postDetailsTapped() {
        guard !hasFinished else { return }
        timeline.record("Save with post details selected")
        if stage == .ready {
            batchFormat = .postDetails
            saveWithPostDetails()
        } else {
            beginSelectedSave(.postDetails)
        }
    }

    @objc private func instagramMusicTapped() {
        beginSelectedSave(.instagramMusic)
    }

    @objc private func toggleDetails() { showDetails.toggle(); updateControls() }
    @objc private func copyDiagnostics() {
        let candidate = stage == .choices
            ? selectedRemainingIndices.first.flatMap { result?.candidates[$0] }
            : selectedCandidate
        var report = DownloadDiagnostics.report(candidate: candidate, sourceURL: inputURL, stage: String(describing: stage),
            bytes: file?.byteCount ?? lastReceivedBytes, expectedBytes: expectedTransferBytes, status: detailMessage,
            error: diagnosticError, page: result, timeline: timeline,
            isActive: [.loading, .downloading, .convertingGIF, .renderingPost, .savingPhotos].contains(stage))
        if sharedPostURL != nil { report += "\nX sign-in route: available; opened=\(recoveryAttempts)" }
        if sharedArtworkURL != nil { report += "\nArtwork page route: available; opened=\(recoveryAttempts)" }
        report += "\nItems: found=\(result?.candidates.count ?? 0); selected=\(selectedRemainingIndices.count); saved=\(savedCandidateIndices.count); batch-active=\(batchActive)"
        UIPasteboard.general.string = report
        diagnosticsButton.setTitle("Diagnostics copied", for: .normal)
    }
    private func loadPreview() {
        guard let candidate = selectedCandidate else {
            previewTask?.cancel(); previewSource = nil
            previewImage.image = nil
            previewImage.isAccessibilityElement = false
            return
        }
        let source = MediaPreviewSource(candidate, localVideo: file?.url)
        guard source != previewSource else { return }
        previewTask?.cancel()
        previewSource = source
        previewImage.image = nil
        previewImage.isAccessibilityElement = false
        guard source.poster != nil || source.video != nil else { return }
        previewTask = Task { @MainActor [weak self] in
            let image: UIImage?
            #if DYLAN_SHARE_RUNTIME_TESTS
            if let loader = self?.fixturePreviewLoader, let url = source.poster ?? source.video { image = await loader(url) }
            else { image = await MediaPreviewLoader.shared.image(for: source) }
            #else
            image = await MediaPreviewLoader.shared.image(for: source)
            #endif
            guard !Task.isCancelled, let self, !self.hasFinished, self.previewSource == source else { return }
            self.previewImage.image = image
            self.previewImage.isAccessibilityElement = image != nil
            if image != nil { self.previewImage.isHidden = false }
        }
    }

    private var selectedCandidate: MediaCandidate? {
        guard let page = result, let index = selectedIndex, page.candidates.indices.contains(index) else { return nil }
        return page.candidates[index]
    }

    private func prefersPhotos(_ candidate: MediaCandidate) -> Bool {
        if candidate.canAssembleVideo || PhotoLibrarySaver.canSave(candidate.url) { return true }
        // An opaque CDN path can still be a valid video. Its actual file
        // signature/type is checked before Photos is offered after download.
        return (candidate.kind == .video || candidate.kind == .image)
            && MediaDiscovery.kind(for: candidate.url) == .file
    }

    private var remainingOriginalIndices: [Int] {
        guard let page = result else { return [] }
        var seen = Set(savedCandidateIndices.compactMap { index in
            page.candidates.indices.contains(index) ? page.candidates[index].url : nil
        })
        return page.candidates.indices.filter { index in
            let candidate = page.candidates[index]
            return canDownload(candidate) && prefersPhotos(candidate) && seen.insert(candidate.url).inserted
        }
    }

    private var selectedRemainingIndices: [Int] {
        remainingOriginalIndices.filter { selectedAssetIndices.contains($0) }
    }

    private var offersOriginalInsteadOfGIF: Bool {
        if stage == .ready {
            return !originalVideoSavedForGIF && batchFormat != .original && selectedCandidate?.isVideoAnimation == true
        }
        let selected = selectedRemainingIndices.compactMap { result?.candidates[$0] }
        return selected.contains(where: \.canConvertToGIF) && selected.allSatisfy(\.savesAsGIFByDefault)
    }

    private func beginSelectedSave(_ format: BatchFormat) {
        beginSave(indices: selectedRemainingIndices, format: format)
    }

    private func beginSave(indices: [Int], format: BatchFormat) {
        guard !hasFinished, stage == .choices || stage == .failed, let page = result, !indices.isEmpty else { return }
        let candidates = indices.map { page.candidates[$0] }
        if format == .gif, !candidates.allSatisfy({ $0.canSaveAsGIF }) { return }
        if format == .both, !candidates.allSatisfy({ $0.canConvertToGIF }) { return }
        if format == .postDetails, !candidates.allSatisfy(\.canSaveWithXPostDetails) { return }
        if format == .instagramMusic, !candidates.allSatisfy(\.canSaveWithInstagramMusic) { return }
        discardPrefetchedDownloads(keeping: format == .instagramMusic ? [] : Set(indices))
        batchIndices = indices
        batchActive = indices.count > 1
        batchFormat = format
        selectedIndex = indices[0]
        startBatchDownload()
    }

    private func startBatchDownload() {
        let convert = selectedCandidate?.canConvertToGIF == true
            && (batchFormat == .gif || batchFormat == .both ||
                batchFormat == .automatic && selectedCandidate?.isVideoAnimation == true)
        startSelectedDownload(saveToPhotos: true, asGIF: convert, withOriginalVideo: batchFormat == .both)
    }

    @objc private func batchTapped() {
        selectedAssetIndices = Set(remainingOriginalIndices)
        beginSave(indices: remainingOriginalIndices, format: .automatic)
    }

    private func finishedSavingSelectedItem(message: String) {
        hasSavedToPhotos = true
        if let index = selectedIndex { savedCandidateIndices.insert(index) }
        photoSave = nil
        releaseTemporaryMedia()
        if batchActive, let next = batchIndices.first(where: { !savedCandidateIndices.contains($0) }) {
            selectedIndex = next
            stage = .choices
            startBatchDownload()
            return
        }
        batchActive = false
        show(.savedPhotos, message: message)
        finishExtension()
    }

    private func startSelectedDownload(saveToPhotos: Bool, asGIF: Bool = false, withOriginalVideo: Bool = false) {
        guard stage == .choices || stage == .failed, let page = result, let index = selectedIndex,
              page.candidates.indices.contains(index), !savedCandidateIndices.contains(index),
              canDownload(page.candidates[index]) else { return }
        sizeTask?.cancel()
        transferID = nil
        transfer?.cleanup()
        transfer = nil
        file = nil
        hasSavedToPhotos = false
        originalVideoSavedForGIF = false
        let photo = prefetchedDownloads.removeValue(forKey: index)
        let operationID = photo?.id ?? UUID()
        transferID = operationID
        saveToPhotosWhenReady = saveToPhotos
        saveAsGIFWhenReady = asGIF
        saveVideoAndGIFWhenReady = asGIF && withOriginalVideo
        lastReceivedBytes = 0
        expectedTransferBytes = nil
        if photo != nil { timeline.record("Used a transfer started earlier in the batch") }
        progressView.progress = 0
        progressLabel.text = "Starting…"
        let assemblesVideo = page.candidates[index].canAssembleVideo || page.candidates[index].youTubeTracks != nil
        show(.downloading, message: batchFormat == .instagramMusic
             ? "Downloading the Instagram photo and music. Keep this screen open until the video is saved."
             : page.candidates[index].pixivAnimation != nil
             ? "Downloading the animation frames and creating a GIF. Keep this screen open until it is ready to save."
             : assemblesVideo
             ? "Downloading and assembling the video without reducing its quality. Keep this screen open until it is ready to save."
             : "Downloading the source file. Keep this screen open until it is ready to save.")
        if let photo {
            transfer = photo.transfer
            if let result = photo.result { completed(result, operationID: operationID) }
        } else {
            do {
                var candidate = page.candidates[index]
                if batchFormat == .instagramMusic {
                    guard let video = candidate.instagramMusicVideo else { throw InstagramMusicExport.Failure.unavailable }
                    candidate = video
                }
                let download = try makeDownload(candidate, at: index, id: operationID)
                transfer = download
                download.start()
            } catch {
                completed(.failure(error), operationID: operationID)
            }
        }
        startFollowingDownloads(after: index, in: page)
    }

    private func makeDownload(_ candidate: MediaCandidate, at index: Int, id: UUID) throws -> SafariDownloadTransfer {
        var configuration: URLSessionConfiguration? = nil
        var temporaryDirectory: URL? = nil
        #if DYLAN_SHARE_RUNTIME_TESTS
        configuration = fixtureSessionConfiguration
        temporaryDirectory = fixtureTemporaryDirectory
        #endif
        return try SafariDownloadTransfer(candidate: candidate, configuration: configuration, temporaryDirectory: temporaryDirectory,
                                          progress: { [weak self] received, expected in
            Task { @MainActor [weak self] in
                guard self?.transferID == id else { return }
                self?.updateProgress(received: received, expected: expected)
            }
        }, diagnostic: { [weak self] update in
            Task { @MainActor [weak self] in
                guard let self, self.transferID == id, !self.hasFinished else { return }
                self.timeline.apply(update)
                switch update {
                case .step(let step): self.progressLabel.text = step
                case .frames: self.progressLabel.text = self.timeline.framesSummary
                case .connection: break
                }
            }
        }, completion: { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self, !self.hasFinished else { return }
                if self.transferID == id {
                    self.completed(result, operationID: id)
                } else if self.prefetchedDownloads[index]?.id == id {
                    self.prefetchedDownloads[index]?.result = result
                    self.updateBatchProgress()
                }
            }
        })
    }

    private func startFollowingDownloads(after index: Int, in page: PageMediaResult) {
        guard batchActive, batchFormat != .instagramMusic else { return }
        let aheadLimit = DownloadPolicy.maximumConcurrentDownloads - 1
        let next = batchIndices.drop(while: { $0 != index }).dropFirst()
        for position in next where ShareDownloadInbox.supports(page.candidates[position]) {
            guard prefetchedDownloads.count < aheadLimit else { break }
            guard !savedCandidateIndices.contains(position), prefetchedDownloads[position] == nil else { continue }
            let id = UUID()
            guard let transfer = try? makeDownload(page.candidates[position], at: position, id: id) else { break }
            prefetchedDownloads[position] = PrefetchedDownload(id: id, transfer: transfer, result: nil)
            transfer.start()
        }
        updateBatchProgress()
    }

    private func updateBatchProgress() {
        batchProgressLabel.isHidden = !batchActive
        guard batchActive else { return }
        let saved = batchIndices.filter { savedCandidateIndices.contains($0) }.count
        let incoming = prefetchedDownloads.values.filter { $0.result == nil }.count + (stage == .downloading ? 1 : 0)
        let ready = prefetchedDownloads.values.filter { download in
            if case .success? = download.result { return true }
            return false
        }.count
        batchProgressLabel.text = "\(saved) of \(batchIndices.count) saved · \(incoming) downloading · \(ready) downloaded"
    }

    private func discardPrefetchedDownloads(keeping retainedIndices: Set<Int> = []) {
        for index in Array(prefetchedDownloads.keys) where !retainedIndices.contains(index) {
            prefetchedDownloads.removeValue(forKey: index)?.transfer.cleanup()
        }
    }

    private func updateProgress(received: Int64, expected: Int64) {
        guard !hasFinished, stage == .downloading else { return }
        timeline.received(received, expected: expected)
        if expected > 0 { expectedTransferBytes = expected }
        lastReceivedBytes = max(lastReceivedBytes, received)
        let receivedText = ByteCountFormatter.string(fromByteCount: received, countStyle: .file)
        if expected > 0 {
            progressView.setProgress(Float(min(1, Double(received) / Double(expected))), animated: true)
            progressLabel.text = receivedText + " of " + ByteCountFormatter.string(fromByteCount: expected, countStyle: .file)
        } else {
            progressLabel.text = receivedText + " received"
        }
    }

    private func completed(_ result: Result<SafariDownloadedFile, Error>, operationID: UUID) {
        guard !hasFinished, transferID == operationID else { return }
        transferID = nil
        switch result {
        case .success(let saved):
            file = saved
            lastReceivedBytes = max(lastReceivedBytes, saved.byteCount)
            progressLabel.text = saved.url.lastPathComponent + " · " + ByteCountFormatter.string(fromByteCount: saved.byteCount, countStyle: .file)
            let supportsPhotos = PhotoLibrarySaver.canSave(saved.url)
            show(.ready, message: supportsPhotos
                 ? (batchFormat == .instagramMusic ? "Video with music ready for Photos." :
                    selectedCandidate?.pixivAnimation != nil ? "Animated GIF created and ready for Photos." : "Ready for Photos. Videos can be saved as video or converted to animated GIF.")
                 : "Photos cannot import this format. No copy was written to Files.",
                 error: supportsPhotos ? nil : PhotoLibrarySaveError.unsupportedFormat.localizedDescription)
            var shouldSave = saveToPhotosWhenReady && supportsPhotos
            #if DYLAN_SHARE_RUNTIME_TESTS
            if fixtureDisableAutomaticPhotoSave { shouldSave = false }
            #endif
            if shouldSave {
                if batchFormat == .postDetails { saveWithPostDetails() }
                else if saveAsGIFWhenReady { saveAsGIFToPhotos(saveOriginalToo: saveVideoAndGIFWhenReady) }
                else { saveToPhotos() }
            } else { loadPreview() }
        case .failure(let error):
            batchActive = false
            transfer?.cleanup()
            transfer = nil
            file = nil
            let message = Self.message(for: error)
            timeline.recordFailure(error)
            show(.failed, message: message + " You can try again or choose another source.", error: message)
            checkVisibleSizes()
        }
    }

    private func saveToPhotos() {
        guard stage == .ready, !hasSavedToPhotos, photoSave == nil,
              let file, FileManager.default.fileExists(atPath: file.url.path) else { return }
        lastSaveError = nil
        show(.savingPhotos, message: batchFormat == .instagramMusic ? "Saving the video with music to Photos…" :
             selectedCandidate?.pixivAnimation != nil ? "Saving the animated GIF to Photos…" : "Saving the original file to Photos…")
        photoSave = Task { @MainActor [weak self] in
            do {
                if self?.selectedCandidate?.pixivAnimation != nil || (self?.batchFormat == .gif && self?.selectedCandidate?.isOriginalGIF == true) {
                    guard let source = CGImageSourceCreateWithURL(file.url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                          CGImageSourceGetType(source) as String? == UTType.gif.identifier else { throw PhotoLibrarySaveError.unsupportedFormat }
                }
                if let frames = await VideoMetadata.gifFrameCount(for: file.url) {
                    self?.timeline.countFrames(frames, total: frames)
                    self?.timeline.record("Verified \(frames) GIF frames in the downloaded file")
                }
                self?.timeline.record("Importing the file into Photos")
                let savedIdentifier: String
                #if DYLAN_SHARE_RUNTIME_TESTS
                if let save = self?.fixtureSaveOriginal { savedIdentifier = try await save(file.url) }
                else { savedIdentifier = try await PhotoLibrarySaver.save(file.url, downloadedAt: file.downloadedAt) }
                #else
                savedIdentifier = try await PhotoLibrarySaver.save(file.url, downloadedAt: file.downloadedAt)
                #endif
                guard let self, !self.hasFinished else { return }
                #if DYLAN_SHARE_RUNTIME_TESTS
                self.fixtureSavedPhotoIdentifiers.append(savedIdentifier)
                #endif
                self.finishedSavingSelectedItem(message: "Saved to Photos. Temporary files were removed from Kimiko’s Downloader.")
            } catch {
                guard let self, !self.hasFinished else { return }
                self.photoSave = nil
                self.timeline.recordFailure(error)
                self.lastSaveError = error.localizedDescription
                self.show(.ready, message: error.localizedDescription + " Your temporary download remains available to retry Photos until you close this window.", error: error.localizedDescription)
            }
        }
    }

    private func saveWithPostDetails() {
        guard stage == .ready, photoSave == nil, !hasSavedToPhotos, let file, let candidate = selectedCandidate,
              candidate.canSaveWithXPostDetails else { return }
        lastSaveError = nil
        show(.renderingPost, message: "Creating an X post card with the selected media.")
        photoSave = Task { @MainActor [weak self] in
            do {
                let card = try await XPostExport.render(file.url, candidate: candidate) { [weak self] step in
                    await MainActor.run { [weak self] in
                        guard let self, !self.hasFinished else { return }
                        self.timeline.record(step)
                        self.progressLabel.text = step
                    }
                }
                defer { try? FileManager.default.removeItem(at: card.deletingLastPathComponent()) }
                try Task.checkCancellation()
                guard let self, !self.hasFinished else { return }
                self.show(.savingPhotos, message: "Adding the post card to Photos…")
                self.timeline.record("Importing the post card into Photos")
                #if DYLAN_SHARE_RUNTIME_TESTS
                let savedIdentifier: String
                if let save = self.fixtureSaveOriginal { savedIdentifier = try await save(card) }
                else { savedIdentifier = try await PhotoLibrarySaver.save(card, downloadedAt: file.downloadedAt) }
                self.fixtureSavedPhotoIdentifiers.append(savedIdentifier)
                #else
                _ = try await PhotoLibrarySaver.save(card, downloadedAt: file.downloadedAt)
                #endif
                guard !self.hasFinished else { return }
                self.finishedSavingSelectedItem(message: "Saved with post details to Photos.")
            } catch {
                guard let self, !self.hasFinished else { return }
                self.photoSave = nil
                if !(error is CancellationError) { self.timeline.recordFailure(error) }
                let detail = error is CancellationError ? "Post export cancelled." : error.localizedDescription
                self.lastSaveError = detail + " The original is ready to save."
                self.show(.ready, message: self.lastSaveError!, error: error is CancellationError ? nil : detail)
            }
        }
    }

    private func saveAsGIFToPhotos(saveOriginalToo: Bool = false) {
        guard stage == .ready, photoSave == nil, !hasSavedToPhotos,
              let file, ["mp4", "mov", "m4v"].contains(file.url.pathExtension.lowercased()),
              selectedCandidate.map({ $0.canConvertToGIF }) == true else { return }
        let original = file.url
        lastSaveError = nil
        progressLabel.text = "Preparing frames…"
        show(.convertingGIF, message: "Creating a GIF one frame at a time, then saving to Photos. Keep this screen open.")
        photoSave = Task { @MainActor [weak self] in
            do {
                if saveOriginalToo, self?.originalVideoSavedForGIF != true {
                    self?.show(.savingPhotos, message: "Saving the original file before creating its GIF…")
                    let identifier: String
                    #if DYLAN_SHARE_RUNTIME_TESTS
                    if let save = self?.fixtureSaveOriginal { identifier = try await save(original) }
                    else { identifier = try await PhotoLibrarySaver.save(original, downloadedAt: file.downloadedAt) }
                    #else
                    identifier = try await PhotoLibrarySaver.save(original, downloadedAt: file.downloadedAt)
                    #endif
                    guard let self, !self.hasFinished else { return }
                    self.originalVideoSavedForGIF = true
                    #if DYLAN_SHARE_RUNTIME_TESTS
                    self.fixtureSavedPhotoIdentifiers.append(identifier)
                    #endif
                    self.show(.convertingGIF, message: "Original file saved. Creating its GIF… Keep this screen open.")
                }
                try Task.checkCancellation()
                let diagnostic: @Sendable (DownloadDiagnostics.Update) -> Void = { [weak self] update in
                    Task { @MainActor [weak self] in
                        guard let self, !self.hasFinished, self.stage == .convertingGIF else { return }
                        self.timeline.apply(update)
                        switch update {
                        case .step(let step): self.progressLabel.text = step
                        case .frames: self.progressLabel.text = self.timeline.framesSummary
                        case .connection: break
                        }
                    }
                }
                let result = try await XGIFConverter.convert(original, into: original.deletingLastPathComponent(),
                    throttleProgress: true, diagnostic: diagnostic) { diagnostic(.frames($0, $1)) }
                defer { try? FileManager.default.removeItem(at: result.fileURL) }
                try Task.checkCancellation()
                guard let self, !self.hasFinished else { return }
                self.timeline.countFrames(result.frames, total: result.frames)
                self.show(.savingPhotos, message: "Adding the completed GIF to Photos…")
                let savedIdentifier = try await PhotoLibrarySaver.save(result.fileURL, downloadedAt: file.downloadedAt)
                #if DYLAN_SHARE_RUNTIME_TESTS
                self.fixtureSavedPhotoIdentifier = savedIdentifier
                self.fixtureSavedPhotoIdentifiers.append(savedIdentifier)
                #endif
                guard !self.hasFinished else { return }
                self.finishedSavingSelectedItem(message: (self.originalVideoSavedForGIF ? "Saved the original file and a looping GIF to Photos: " : "Saved as a looping GIF to Photos: ") + " \(result.width) × \(result.height), \(result.frames) frames. Color depth and timing follow GIF limits.")
            } catch {
                guard let self, !self.hasFinished else { return }
                self.photoSave = nil
                let detail = error is CancellationError ? "GIF conversion cancelled." : error.localizedDescription
                if !(error is CancellationError) { self.timeline.recordFailure(error) }
                self.lastSaveError = self.originalVideoSavedForGIF
                    ? "Original file saved to Photos. GIF not saved. " + detail + " Retry the GIF here without saving the original again."
                    : detail + " You can still save the original file to Photos."
                self.show(.ready, message: self.lastSaveError!, error: error is CancellationError ? nil : detail)
            }
        }
    }

    private func releaseTemporaryMedia() {
        transfer?.cleanup()
        transfer = nil
        file = nil
        if let receivedLocalFileDirectory { try? FileManager.default.removeItem(at: receivedLocalFileDirectory) }
        receivedLocalFileDirectory = nil
    }

    @objc private func closeTapped() {
        if stage == .convertingGIF || stage == .renderingPost { photoSave?.cancel(); return }
        if stage == .ready && !originalVideoSavedForGIF {
            let alert = UIAlertController(title: "Discard this file?", message: "It has not been saved to Photos yet.", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Keep file", style: .cancel))
            alert.addAction(UIAlertAction(title: "Discard", style: .destructive) { [weak self] _ in self?.finishExtension() })
            present(alert, animated: true)
        } else {
            finishExtension()
        }
    }

    private func finishExtension() {
        sizeTask?.cancel()
        guard !hasFinished else { return }
        hasFinished = true
        timeline.record("Finishing the Share request")
        previewTask?.cancel()
        cancelChoiceThumbnails()
        dismissPostBrowser(animated: false)
        dismissArtworkBrowser(animated: false)
        lookupID = nil
        transferID = nil
        lookup?.cancel()
        lookup = nil
        pendingAudioTrack = nil
        photoSave?.cancel()
        photoSave = nil
        releaseTemporaryMedia()
        discardPrefetchedDownloads()
        updateControls()
        // Completing the Share request closes its UI, not a Photos save. The
        // saved state is reported separately above. Returning a user-cancelled
        // error from an ordinary Close can leave Safari's preprocessing request
        // in a failed state; close the host request normally after cleanup.
        let context: NSExtensionContext?
        #if DYLAN_SHARE_RUNTIME_TESTS
        context = fixtureEndingContext ?? extensionContext
        #else
        context = extensionContext
        #endif
        batchActive = false
        batchIndices = []
        // Safari's documented preprocessing/finalization handshake closes the
        // page invocation too. Never return media, page data or credentials.
        var returningItems: [NSExtensionItem]? = nil
        if needsSafariFinalization {
            let item = NSExtensionItem()
            item.attachments = [NSItemProvider(item: [NSExtensionJavaScriptFinalizeArgumentKey:
                ["version": 1, "closed": true]] as NSDictionary, typeIdentifier: UTType.propertyList.identifier)]
            returningItems = [item]
        }
        if let context {
            DiagnosticsJournal.record(.finishedShare, "Requested a normal return to the sharing app", shareRequest: shareRequest)
            context.completeRequest(returningItems: returningItems, completionHandler: nil)
        }
    }

    static func message(for error: Error) -> String {
        if let failure = error as? UgoiraGIFConverter.ConversionError { return failure.localizedDescription }
        if let failure = error as? PixivPostDiscovery.LookupError { return failure.localizedDescription }
        if let failure = error as? HLSPlaylistError { return failure.localizedDescription }
        if let failure = error as? HLSVideoDownloadError { return failure.localizedDescription }
        if let failure = error as? DownloaderError {
            switch failure {
            case .authenticationRequired, .htmlInsteadOfFile:
                return "The website did not allow this source file to download separately. Your browser login is not transferred to this action. No file was saved."
            case .invalidMedia:
                return "The website returned a picture or another response instead of the selected media file. No file was saved. Return to the post and share its media again."
            case .unsupportedStream:
                return "This source is streaming playback rather than a complete media file. This version cannot save that stream. No file was saved."
            case .httpStatus(let code) where code == 429:
                return "The website is limiting requests. Pause downloads and try later. No file was saved."
            case .httpStatus(let code) where code == 404 || code == 410:
                return "This source link has expired or is unavailable. Return to the page, play the media and share it again."
            default:
                return failure.localizedDescription
            }
        }
        if error is CancellationError { return "Download cancelled. No file was saved." }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            if nsError.code == NSURLErrorTimedOut {
                return "The download took too long. Return to your browser and share the page again when your connection is ready. No file was saved."
            }
            return "The source file could not be downloaded on this connection. Return to your browser and check that the media still plays. No file was saved."
        }
        return "The file could not be saved. Check the iPhone’s free storage, then return to your browser and share the page again."
    }
}
