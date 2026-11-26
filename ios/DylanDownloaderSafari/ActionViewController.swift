import UIKit
import UniformTypeIdentifiers
import ImageIO
import AVFoundation
import WebKit
#if DYLAN_SHARE_RUNTIME_TESTS
@testable import DylanDownloader
#endif

/// Browsers can share an exposed page payload; native apps can share a URL or
/// a supported link in text. After an unsuccessful supported-post lookup, the
/// user can explicitly open the original page in Kimiko's own website session.
/// Browser dismissal is not a save result; only a validated page can add sources.
@MainActor
final class ActionViewController: UIViewController, UIAdaptivePresentationControllerDelegate {
    private enum Stage: Equatable { case loading, browsing, choices, downloading, ready, convertingGIF, savingPhotos, savedPhotos, empty, failed }
    private var stage: Stage = .loading
    private var result: PageMediaResult?
    private var selectedAssetIndices: Set<Int> = []
    private var selectedIndex: Int?
    private var savedCandidateIndices: Set<Int> = []
    private var batchIndices: [Int] = []
    private var batchActive = false
    private enum BatchFormat: Equatable { case automatic, original, gif, both }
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
    private var choiceButtons: [UIButton] = []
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
    private var ytDownBrowser: ShareYTDownViewController?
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
    private let progressView = UIProgressView(progressViewStyle: .default)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let choices = UIStackView()
    private let primary = UIButton(type: .system)
    private var showDetails = false
    private var detailMessage = ""
    private var lastReceivedBytes: Int64 = 0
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
    private let ytDownButton = UIButton(type: .system)
    private let batchButton = UIButton(type: .system)
    private let closeButton = UIButton(type: .system)
    private let extraActions = UIStackView()

    override func viewDidLoad() {
        super.viewDidLoad()
        buildInterface()
        readSharedPage()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        hasAppeared = true
        if presentationController?.delegate == nil { presentationController?.delegate = self }
        presentPendingPostBrowser()
        presentPendingArtworkBrowser()
        presentPendingAudioTrack()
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
        sizeTask?.cancel()
        photoSave?.cancel()
        transfer?.cleanup()
        for photo in prefetchedDownloads.values { photo.transfer.cleanup() }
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
        extraActions.axis = .vertical
        extraActions.spacing = 4
        for button in [batchButton, detailsButton, diagnosticsButton, closeButton] {
            extraActions.addArrangedSubview(button)
        }
        extraActions.isHidden = true
        let mainRow = UIStackView(arrangedSubviews: [primary, gifButton, bothButton, ytDownButton])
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
        recoveryLabel.text = "For X videos that have no shared stream address:\n\n1. In Settings → Apps → Safari → Extensions, enable Kimiko Video Helper and allow X (iOS 18 or newer).\n2. Open the link in the Safari app itself, reload the individual post and play its video.\n3. Share the current page with Safari’s Share button → Kimiko’s Downloader.\n\nThe helper observes stream addresses as the page loads. Apps such as Chrome share a link without their signed-in session. For X links, Open X in Kimiko offers a separate sign-in view; Safari with Kimiko Video Helper remains another option."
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
        ytDownButton.configuration = gifConfiguration
        ytDownButton.configuration?.title = "Save to Photos with YTDown"
        ytDownButton.configuration?.image = UIImage(systemName: "arrow.down.to.line")
        ytDownButton.addTarget(self, action: #selector(openYTDown), for: .touchUpInside)
        ytDownButton.accessibilityIdentifier = "SafariOpenYTDown"
        batchButton.configuration = gifConfiguration
        batchButton.configuration?.titleLineBreakMode = .byWordWrapping
        batchButton.configuration?.image = UIImage(systemName: "square.and.arrow.down.on.square")
        batchButton.accessibilityIdentifier = "SafariSaveAll"
        batchButton.addTarget(self, action: #selector(batchTapped), for: .touchUpInside)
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
        let arrangedViews: [UIView] = [previewImage, titleLabel, sourceLabel, inputLabel, messageLabel, spinner, choices, recoveryLabel, progressView, progressLabel, detailsLabel]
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
        var items = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        #if DYLAN_SHARE_RUNTIME_TESTS
        items = fixtureSharedItems ?? items
        #endif
        needsSafariFinalization = items.contains { item in
            item.attachments?.contains { $0.hasItemConformingToTypeIdentifier(UTType.propertyList.identifier) } == true
        }
        lookup = Task { @MainActor [weak self] in
            defer {
                if self?.lookupID == operationID {
                    self?.lookup = nil
                    self?.lookupID = nil
                }
            }
            do {
                let input = try await SharedBrowserInput.load(items: items)
                try Task.checkCancellation()
                guard self?.hasFinished == false, self?.lookupID == operationID else { return }
                switch input {
                case .page(let page):
                    self?.inputURL = page.pageURL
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
                case .localFile(let local):
                    self?.receivedLink = false
                    self?.receivedLocalFileDirectory = local.deletingLastPathComponent()
                    self?.inputLabel.text = "Media file shared"
                    self?.inputLabel.isHidden = false
                    self?.sourceLabel.text = "From Chrome or another app"
                    let size = ((try? FileManager.default.attributesOfItem(atPath: local.path))?[.size] as? NSNumber)?.int64Value ?? 0
                    guard size > 0 else { throw PhotoLibrarySaveError.missingFile }
                    self?.file = SafariDownloadedFile(url: local, byteCount: size)
                    self?.result = PageMediaResult(pageURL: local, candidates: [
                        MediaCandidate(url: local, title: "Shared video", kind: .video)
                    ], mode: .generic, explanation: "A complete video file was shared.", capped: false)
                    self?.selectedIndex = 0
                    self?.show(.ready, message: "Save the shared original unchanged, or choose the optional GIF conversion.")
                    self?.loadPreview()
                case .link(let url):
                    self?.inputURL = url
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
                self?.show(.empty, message: message)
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
            show(.empty, message: "This link could not be opened in Kimiko. Share one complete X post link and try again.")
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
            show(.empty, message: "This link could not be opened in Kimiko. Share one complete Pixiv artwork or JoyReactor post link and try again.")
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
        show(downloadable.isEmpty ? .empty : .choices, message: explanation)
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
                    self.choiceButtons[index].configuration?.subtitle = self.choiceSubtitle(for: candidate, index: index)
                    enqueueNext()
                }
            }
        }
    }

    private func canDownload(_ candidate: MediaCandidate) -> Bool {
        candidate.isDownloadable
    }

    private func makeChoices(_ candidates: [MediaCandidate]) {
        for child in choices.arrangedSubviews { choices.removeArrangedSubview(child); child.removeFromSuperview() }
        choiceButtons = candidates.enumerated().map { index, candidate in
            let button = UIButton(type: .system)
            var configuration = UIButton.Configuration.filled()
            configuration.baseBackgroundColor = panel
            configuration.baseForegroundColor = .white
            configuration.cornerStyle = .medium
            if candidate.isCover == true { configuration.title = "Cover image" }
            else if candidate.isAnimation { configuration.title = "GIF animation" }
            else if candidate.kind == .image { configuration.title = "Photo \(index + 1)" }
            else if HLSDownloadPolicy.source(for: candidate) == .xVideos {
                configuration.title = candidate.isDownloadable ? "High-quality video" : "Stream quality"
            } else { configuration.title = "Video \(index + 1)" }
            configuration.subtitle = choiceSubtitle(for: candidate, index: index)
            configuration.titleLineBreakMode = .byWordWrapping
            configuration.subtitleLineBreakMode = .byWordWrapping
            configuration.imagePadding = 12
            configuration.contentInsets = NSDirectionalEdgeInsets(top: 14, leading: 14, bottom: 14, trailing: 14)
            button.configuration = configuration
            button.contentHorizontalAlignment = .leading
            button.tag = index
            button.isEnabled = canDownload(candidate)
            button.alpha = canDownload(candidate) ? 1 : 0.6
            button.addTarget(self, action: #selector(choose(_:)), for: .touchUpInside)
            button.accessibilityIdentifier = "SafariMediaChoice\(index)"
            choices.addArrangedSubview(button)
            return button
        }
    }

    private func choiceSubtitle(for candidate: MediaCandidate, index: Int) -> String {
        let description = showDetails ? detail(for: candidate, index: index) : candidate.choiceSubtitle
        return description + " · " + sizeLabel(for: candidate)
    }

    private func detail(for candidate: MediaCandidate, index: Int) -> String {
        let format = RedditPostDiscovery.canDownloadVideo(candidate) ? "Assemble as MP4"
            : HLSDownloadPolicy.canDownload(candidate) ? "HLS · Assemble as MP4"
            : candidate.kind == .stream ? "Unsupported playback stream"
            : XPostDiscovery.isGIFVideoURL(candidate.url) ? "MP4 animation" : candidate.formatLabel
        let isVideo = candidate.kind == .video || candidate.kind == .stream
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

    private var isSharedYouTubeLink: Bool {
        inputURL.map(YouTubeDiscovery.isWebsiteURL) == true
    }

    private var canOpenYTDown: Bool {
        (stage == .empty || stage == .choices || stage == .failed)
            && inputURL.flatMap(YouTubeDiscovery.YTDown.target(for:)) != nil
    }

    @objc private func openYTDown() {
        guard !hasFinished, canOpenYTDown, presentedViewController == nil,
              let inputURL, let target = YouTubeDiscovery.YTDown.target(for: inputURL) else { return }
        let browser = ShareYTDownViewController(videoID: target.videoID, watchURL: target.watchURL,
            onFile: { [weak self] file in
                guard let self, !self.hasFinished, self.ytDownBrowser != nil else {
                    try? FileManager.default.removeItem(at: file.url.deletingLastPathComponent())
                    return
                }
                self.receiveYTDown(file, pageURL: target.watchURL)
            }, onClose: { [weak self] in self?.dismissYTDownBrowser(animated: true) })
        let navigation = UINavigationController(rootViewController: browser)
        navigation.isModalInPresentation = true
        ytDownBrowser = browser
        present(navigation, animated: true)
    }

    private func receiveYTDown(_ saved: SafariDownloadedFile, pageURL: URL) {
        releaseTemporaryMedia()
        discardPrefetchedDownloads()
        batchActive = false
        batchIndices = []
        batchFormat = .original
        hasSavedToPhotos = false
        originalVideoSavedForGIF = false
        receivedLocalFileDirectory = saved.url.deletingLastPathComponent()
        file = saved
        result = PageMediaResult(pageURL: pageURL, candidates: [
            MediaCandidate(url: saved.url, title: "YouTube video", kind: .video,
                           sourcePageURL: pageURL, mimeType: "video/mp4", byteCount: saved.byteCount)
        ], mode: .generic, explanation: "Video and audio downloaded from YTDown.", capped: false)
        selectedIndex = 0
        selectedAssetIndices = [0]
        savedCandidateIndices = []
        lastSaveError = nil
        sourceLabel.text = "From YTDown"
        progressLabel.text = MediaFileSize.label(saved.byteCount)
        show(.ready, message: "Video and audio are ready for Photos.")
        dismissYTDownBrowser(animated: true) { [weak self] in
            guard let self, !self.hasFinished else { return }
            self.saveToPhotos()
        }
    }

    private func dismissYTDownBrowser(animated: Bool, completion: (() -> Void)? = nil) {
        let browser = ytDownBrowser
        ytDownBrowser = nil
        browser?.stop()
        if let navigation = browser?.navigationController {
            navigation.dismiss(animated: animated, completion: completion)
        } else {
            completion?()
        }
    }

    private func show(_ stage: Stage, message: String) {
        self.stage = stage
        detailMessage = message
        detailsLabel.text = message
        switch stage {
        case .loading: messageLabel.text = "Finding your video…"
        case .choices: break
        case .downloading: messageLabel.text = "Downloading" + batchProgress + "… Keep this screen open."
        case .ready: messageLabel.text = lastSaveError ?? "Ready for Photos."
        case .convertingGIF: messageLabel.text = "Creating GIF" + batchProgress + "… Keep this screen open."
        case .savingPhotos: messageLabel.text = "Saving to Photos" + batchProgress + "…"
        case .savedPhotos: messageLabel.text = savedCandidateIndices.count > 1
            ? "Saved \(savedCandidateIndices.count) items to Photos." : "Saved to Photos."
        case .failed: messageLabel.text = "Couldn’t finish saving. Your original has not been replaced."
        case .empty where isSharedYouTubeLink: messageLabel.text = message
        case .empty: messageLabel.text = sharedPostURL != nil
            ? "This post needs another lookup. Open X in Kimiko to use its separate sign-in and find the media."
            : sharedArtworkURL != nil
            ? "This post needs another lookup. Open page in Kimiko, then tap Find media."
            : (result?.xVideoCount ?? 0) > 0
            ? "Video player found; no downloadable source was available."
            : "No downloadable source was available for this shared link."
        case .browsing: messageLabel.text = "Open the post in Kimiko and tap Find media."
        }
        updateControls()
    }

    private func updateControls() {
        guard !hasFinished else {
            spinner.stopAnimating()
            primary.isEnabled = false
            batchButton.isEnabled = false
            detailsButton.isEnabled = false
            diagnosticsButton.isEnabled = false
            gifButton.isEnabled = false
            bothButton.isEnabled = false
            ytDownButton.isEnabled = false
            closeButton.isEnabled = false
            isModalInPresentation = false
            return
        }
        detailsLabel.isHidden = !showDetails
        diagnosticsButton.isHidden = !showDetails && stage != .failed && stage != .empty
        detailsButton.setTitle(showDetails ? "Hide details" : "Details", for: .normal)
        let working = stage == .loading || stage == .downloading || stage == .convertingGIF || stage == .savingPhotos
        if working { spinner.startAnimating() } else { spinner.stopAnimating() }
        let remaining = remainingOriginalIndices
        batchButton.isHidden = !((stage == .choices || stage == .failed) && remaining.count > 1)
        batchButton.isEnabled = !working && !remaining.isEmpty
        batchButton.configuration?.title = "Save all \(remaining.count) to Photos"
        choices.isHidden = !(stage == .choices || stage == .empty || stage == .failed)
        ytDownButton.isHidden = !canOpenYTDown
        recoveryLabel.isHidden = isSharedYouTubeLink || (stage != .empty && stage != .failed)
            || (!receivedLink && sharedPostURL == nil && sharedArtworkURL == nil)
        if sharedPostURL != nil {
            recoveryLabel.text = "Open the post in Kimiko. Sign in if needed, play the video, then tap Find media."
        } else if sharedArtworkURL != nil {
            recoveryLabel.text = "Open the page in Kimiko. Sign in or complete the website’s check if needed, return to the shared page, then tap Find media. This view keeps its own sign-in; Google and Chrome do not share theirs."
        } else {
            recoveryLabel.text = "Open the page in Safari, play the media, then share the page again."
        }
        progressView.isHidden = stage != .downloading
        progressLabel.isHidden = !(stage == .downloading || stage == .convertingGIF) && (!showDetails || !(stage == .ready || stage == .savingPhotos || stage == .savedPhotos))
        primary.configuration?.baseBackgroundColor = mint
        primary.configuration?.baseForegroundColor = background
        primary.isHidden = working || stage == .browsing || (stage == .savedPhotos && remaining.isEmpty)
        let selected = selectedRemainingIndices.compactMap { result?.candidates[$0] }
        let allGIFs = !selected.isEmpty && selected.allSatisfy { $0.canSaveAsGIF }
        let allVideos = !selected.isEmpty && selected.allSatisfy { $0.canConvertToGIF }
        let hasGIFChoice = selected.contains { $0.canSaveAsGIF }
        let readyGIF = stage == .ready && file != nil && selectedCandidate?.canSaveAsGIF == true
        let choosing = stage == .choices || stage == .failed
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
        } else if stage == .choices, let candidate = selected.first, candidate.isVideoAnimation {
            messageLabel.text = "Source format: \(candidate.animationFileFormat)."
        } else if stage == .choices {
            messageLabel.text = "Choose what to save."
        }
        bothButton.isHidden = !(choosing && selected.contains { $0.canConvertToGIF } || readyGIF && selectedCandidate?.canConvertToGIF == true)
            || originalVideoSavedForGIF
        bothButton.isEnabled = gifButton.isEnabled && (choosing ? allVideos : selectedCandidate?.canConvertToGIF == true)
        extraActions.isHidden = ((choosing && hasGIFChoice && stage != .failed) || readyGIF) && lastSaveError == nil
        primary.configuration?.title = stage == .savedPhotos ? "Choose another item from this post" :
            stage == .empty ? (sharedPostURL != nil ? "Open X in Kimiko" : sharedArtworkURL != nil ? "Open page in Kimiko" : "Check shared link again") : stage == .failed ? "Try download again" :
            stage == .ready ? "Save original to Photos" : selected.count > 1 ? "Save selected to Photos" : (selected.first?.defaultSaveTitle ?? "Save to Photos")
        if stage == .choices && automaticGIFs {
            primary.configuration?.title = selected.count == 1 ? "Save GIF" : "Save GIFs"
        } else if stage == .ready && originalAlternative {
            primary.configuration?.title = "Save GIF"
        } else if (stage == .choices && allVideos || stage == .ready && selectedCandidate?.canConvertToGIF == true) {
            primary.configuration?.title = "Video"
        }
        primary.configuration?.image = UIImage(systemName: stage == .empty && sharedPostURL != nil ? "person.crop.circle" : stage == .empty && sharedArtworkURL != nil ? "globe" : stage == .empty || stage == .failed ? "arrow.clockwise" : "arrow.down.to.line")
        primary.configuration?.imagePadding = 10
        closeButton.configuration?.title = stage == .convertingGIF ? "Cancel GIF conversion" : stage == .downloading ? "Cancel download" :
            (stage == .ready && !originalVideoSavedForGIF ? "Discard and close" : stage == .savedPhotos ? "Done" : "Close")
        closeButton.isEnabled = stage != .savingPhotos
        isModalInPresentation = working
        for (index, button) in choiceButtons.enumerated() {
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
                else { batchFormat = .original; saveToPhotos() }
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

    @objc private func toggleDetails() { showDetails.toggle(); updateControls() }
    @objc private func copyDiagnostics() {
        UIPasteboard.general.string = DownloadDiagnostics.report(candidate: selectedCandidate, sourceURL: inputURL, stage: String(describing: stage),
                                                               bytes: file?.byteCount ?? lastReceivedBytes, error: detailMessage, page: result)
            + "\nX sign-in route: \(sharedPostURL == nil ? "not applicable" : "available"); opened=\(recoveryAttempts)"
            + "\nArtwork page route: \(sharedArtworkURL == nil ? "not applicable" : "available"); opened=\(recoveryAttempts)"
            + "\nItems: found=\(result?.candidates.count ?? 0); saved=\(savedCandidateIndices.count); batch-active=\(batchActive)"
        diagnosticsButton.setTitle("Diagnostics copied", for: .normal)
    }
    private func loadPreview() {
        guard let candidate = selectedCandidate else {
            previewTask?.cancel(); previewSource = nil
            previewImage.image = nil; previewImage.isHidden = true
            return
        }
        let source = MediaPreviewSource(candidate, localVideo: file?.url)
        guard source != previewSource else { return }
        previewTask?.cancel()
        previewSource = source
        previewImage.image = nil
        previewImage.isHidden = true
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
            self.previewImage.isHidden = image == nil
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
        discardPrefetchedDownloads(keeping: Set(indices))
        batchIndices = indices
        batchActive = indices.count > 1
        batchFormat = format
        selectedIndex = indices[0]
        startBatchDownload()
    }

    private func startBatchDownload() {
        let convert = selectedCandidate?.canConvertToGIF == true
            && (batchFormat == .automatic ? selectedCandidate?.isVideoAnimation == true : batchFormat != .original)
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
        progressView.progress = 0
        progressLabel.text = "Starting…"
        let assemblesVideo = page.candidates[index].canAssembleVideo
        show(.downloading, message: page.candidates[index].pixivAnimation != nil
             ? "Downloading the animation frames and creating a GIF. Keep this screen open until it is ready to save."
             : assemblesVideo
             ? "Downloading and assembling the video without reducing its quality. Keep this screen open until it is ready to save."
             : "Downloading the source file. Keep this screen open until it is ready to save.")
        if let photo {
            transfer = photo.transfer
            if let result = photo.result { completed(result, operationID: operationID) }
        } else {
            do {
                let download = try makeDownload(page.candidates[index], at: index, id: operationID)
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
        }, completion: { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self, !self.hasFinished else { return }
                if self.transferID == id {
                    self.completed(result, operationID: id)
                } else if self.prefetchedDownloads[index]?.id == id {
                    self.prefetchedDownloads[index]?.result = result
                }
            }
        })
    }

    private func startFollowingDownloads(after index: Int, in page: PageMediaResult) {
        let kind = page.candidates[index].kind
        func canPrefetch(_ candidate: MediaCandidate) -> Bool {
            guard candidate.kind == kind, candidate.youTubeTracks == nil else { return false }
            return kind == .image && !candidate.isAnimation && candidate.pixivAnimation == nil
                || kind == .video && MediaDiscovery.kind(for: candidate.url, mimeType: candidate.mimeType) != .stream
        }
        guard batchActive, canPrefetch(page.candidates[index]) else { return }
        // Video-only batches can fill the transfer slots. Keep just one
        // ahead while the ordered save pipeline runs the GIF encoder.
        let needsConversion = batchFormat == .gif || batchFormat == .both || (batchFormat == .automatic
            && batchIndices.contains { page.candidates[$0].isVideoAnimation })
        let aheadLimit = kind == .video && needsConversion ? 1 : DownloadPolicy.maximumConcurrentDownloads - 1
        let next = batchIndices.drop(while: { $0 != index }).dropFirst()
        for position in next.prefix(while: { canPrefetch(page.candidates[$0]) }) {
            guard prefetchedDownloads.count < aheadLimit else { break }
            guard !savedCandidateIndices.contains(position), prefetchedDownloads[position] == nil else { continue }
            let id = UUID()
            guard let transfer = try? makeDownload(page.candidates[position], at: position, id: id) else { break }
            prefetchedDownloads[position] = PrefetchedDownload(id: id, transfer: transfer, result: nil)
            transfer.start()
        }
    }

    private func discardPrefetchedDownloads(keeping retainedIndices: Set<Int> = []) {
        for index in Array(prefetchedDownloads.keys) where !retainedIndices.contains(index) {
            prefetchedDownloads.removeValue(forKey: index)?.transfer.cleanup()
        }
    }

    private func updateProgress(received: Int64, expected: Int64) {
        guard !hasFinished, stage == .downloading else { return }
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
            progressLabel.text = saved.url.lastPathComponent + " · " + ByteCountFormatter.string(fromByteCount: saved.byteCount, countStyle: .file)
            let supportsPhotos = PhotoLibrarySaver.canSave(saved.url)
            show(.ready, message: supportsPhotos
                 ? (selectedCandidate?.pixivAnimation != nil ? "Animated GIF created and ready for Photos." : "Ready for Photos. Videos can be saved as video or converted to animated GIF.")
                 : "Photos cannot import this format. No copy was written to Files.")
            var shouldSave = saveToPhotosWhenReady && supportsPhotos
            #if DYLAN_SHARE_RUNTIME_TESTS
            if fixtureDisableAutomaticPhotoSave { shouldSave = false }
            #endif
            if shouldSave {
                if saveAsGIFWhenReady { saveAsGIFToPhotos(saveOriginalToo: saveVideoAndGIFWhenReady) }
                else { saveToPhotos() }
            } else { loadPreview() }
        case .failure(let error):
            batchActive = false
            transfer?.cleanup()
            transfer = nil
            file = nil
            show(.failed, message: Self.message(for: error) + " You can try again or choose another source.")
            checkVisibleSizes()
        }
    }

    private func saveToPhotos() {
        guard stage == .ready, !hasSavedToPhotos, photoSave == nil,
              let file, FileManager.default.fileExists(atPath: file.url.path) else { return }
        lastSaveError = nil
        show(.savingPhotos, message: selectedCandidate?.pixivAnimation != nil ? "Saving the animated GIF to Photos…" : "Saving the original file to Photos…")
        photoSave = Task { @MainActor [weak self] in
            do {
                if self?.selectedCandidate?.pixivAnimation != nil || (self?.batchFormat == .gif && self?.selectedCandidate?.isOriginalGIF == true) {
                    guard let source = CGImageSourceCreateWithURL(file.url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                          CGImageSourceGetType(source) as String? == UTType.gif.identifier else { throw PhotoLibrarySaveError.unsupportedFormat }
                }
                async let measurement = VideoMetadata.displayLabel(for: file.url)
                let savedIdentifier: String
                #if DYLAN_SHARE_RUNTIME_TESTS
                if let save = self?.fixtureSaveOriginal { savedIdentifier = try await save(file.url) }
                else { savedIdentifier = try await PhotoLibrarySaver.save(file.url) }
                #else
                savedIdentifier = try await PhotoLibrarySaver.save(file.url)
                #endif
                let measured = await measurement
                guard let self, !self.hasFinished else { return }
                #if DYLAN_SHARE_RUNTIME_TESTS
                self.fixtureSavedPhotoIdentifiers.append(savedIdentifier)
                #endif
                self.finishedSavingSelectedItem(message: "Saved to Photos. Temporary files were removed from Kimiko’s Downloader." +
                    (measured.map { " Video: " + $0 } ?? ""))
            } catch {
                guard let self, !self.hasFinished else { return }
                self.photoSave = nil
                self.lastSaveError = error.localizedDescription
                self.show(.ready, message: error.localizedDescription + " Your temporary download remains available to retry Photos until you close this window.")
            }
        }
    }

    private func saveAsGIFToPhotos(saveOriginalToo: Bool = false) {
        guard stage == .ready, photoSave == nil, !hasSavedToPhotos,
              let original = file?.url, ["mp4", "mov", "m4v"].contains(original.pathExtension.lowercased()),
              selectedCandidate.map({ $0.canConvertToGIF }) == true else { return }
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
                    else { identifier = try await PhotoLibrarySaver.save(original) }
                    #else
                    identifier = try await PhotoLibrarySaver.save(original)
                    #endif
                    guard let self, !self.hasFinished else { return }
                    self.originalVideoSavedForGIF = true
                    #if DYLAN_SHARE_RUNTIME_TESTS
                    self.fixtureSavedPhotoIdentifiers.append(identifier)
                    #endif
                    self.show(.convertingGIF, message: "Original file saved. Creating its GIF… Keep this screen open.")
                }
                try Task.checkCancellation()
                let result = try await XGIFConverter.convert(original, into: original.deletingLastPathComponent(), throttleProgress: true) { [weak self] done, total in
                    Task { @MainActor [weak self] in
                        guard let self, !self.hasFinished, self.stage == .convertingGIF else { return }
                        self.progressLabel.text = "Frame \(done) of \(total)"
                    }
                }
                defer { try? FileManager.default.removeItem(at: result.fileURL) }
                try Task.checkCancellation()
                guard let self, !self.hasFinished else { return }
                self.show(.savingPhotos, message: "Adding the completed GIF to Photos…")
                let savedIdentifier = try await PhotoLibrarySaver.save(result.fileURL)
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
                self.lastSaveError = self.originalVideoSavedForGIF
                    ? "Original file saved to Photos. GIF not saved. " + detail + " Retry the GIF here without saving the original again."
                    : detail + " You can still save the original file to Photos."
                self.show(.ready, message: self.lastSaveError!)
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
        if stage == .convertingGIF { photoSave?.cancel(); return }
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
        previewTask?.cancel()
        dismissPostBrowser(animated: false)
        dismissArtworkBrowser(animated: false)
        dismissYTDownBrowser(animated: false)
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
        var returningItems: [NSExtensionItem] = []
        if needsSafariFinalization {
            let item = NSExtensionItem()
            item.attachments = [NSItemProvider(item: [NSExtensionJavaScriptFinalizeArgumentKey:
                ["version": 1, "closed": true]] as NSDictionary, typeIdentifier: UTType.propertyList.identifier)]
            returningItems = [item]
        }
        context?.completeRequest(returningItems: returningItems, completionHandler: nil)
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

/// Uses the provider's public form. The user chooses the quality on that page,
/// and WebKit downloads its result in the same session that requested it.
@MainActor
private final class ShareYTDownViewController: UIViewController, WKNavigationDelegate, WKDownloadDelegate {
    private let videoID: String
    private let watchURL: URL
    private let onFile: (SafariDownloadedFile) -> Void
    private let onClose: () -> Void
    private let browser: WKWebView
    private let status = UILabel()
    private var filledLink = false
    private var stopped = false
    private var activeDownload: WKDownload?
    private var progressObservation: NSKeyValueObservation?
    private var response: HTTPURLResponse?
    private var directory: URL?
    private var validation: Task<Void, Never>?

    init(videoID: String, watchURL: URL, onFile: @escaping (SafariDownloadedFile) -> Void, onClose: @escaping () -> Void) {
        self.videoID = videoID
        self.watchURL = watchURL
        self.onFile = onFile
        self.onClose = onClose
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        browser = WKWebView(frame: .zero, configuration: configuration)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(videoID:watchURL:onFile:onClose:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "YTDown"
        view.backgroundColor = .systemBackground
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(closeTapped))
        status.text = "Choose an MP4 quality on YTDown."
        status.font = .preferredFont(forTextStyle: .footnote)
        status.textColor = .secondaryLabel
        status.numberOfLines = 0
        status.adjustsFontForContentSizeCategory = true
        let stack = UIStackView(arrangedSubviews: [status, browser])
        stack.axis = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: safe.topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -12)
        ])
        browser.navigationDelegate = self
        browser.load(URLRequest(url: YouTubeDiscovery.YTDown.page))
    }

    @objc private func closeTapped() { onClose() }

    func stop() {
        guard !stopped else { return }
        stopped = true
        resetDownload()
        browser.navigationDelegate = nil
        browser.stopLoading()
    }

    deinit {
        validation?.cancel()
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !stopped, !filledLink, webView.url.map(YouTubeDiscovery.YTDown.isPage) == true else { return }
        filledLink = true
        webView.callAsyncJavaScript("""
            if (location.origin !== "https://app.ytdown.to") return false;
            const input = document.getElementById("mn-url");
            if (!(input instanceof HTMLInputElement)) return false;
            if (!input.value) {
                input.value = link;
                input.dispatchEvent(new Event("input", { bubbles: true }));
            }
            return true;
            """, arguments: ["link": watchURL.absoluteString], in: nil, in: .page) { [weak self] result in
                guard let self, !self.stopped else { return }
                if case .success(let value) = result, value as? Bool == true { return }
                self.status.text = "Enter the shared YouTube link on YTDown, then choose an MP4 quality."
            }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard !stopped, let url = navigationAction.request.url else { decisionHandler(.cancel); return }
        if YouTubeDiscovery.YTDown.isFile(url, for: videoID) {
            let canDownload = filledLink && activeDownload == nil && validation == nil
            decisionHandler(canDownload ? .download : .cancel)
        } else {
            decisionHandler(YouTubeDiscovery.YTDown.isPage(url) && navigationAction.targetFrame != nil ? .allow : .cancel)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        guard !stopped, let url = navigationResponse.response.url else { decisionHandler(.cancel); return }
        if let http = navigationResponse.response as? HTTPURLResponse,
           YouTubeDiscovery.YTDown.isMP4Response(http, for: videoID), filledLink, activeDownload == nil, validation == nil {
            decisionHandler(.download)
        } else {
            decisionHandler(YouTubeDiscovery.YTDown.isPage(url) && navigationResponse.canShowMIMEType ? .allow : .cancel)
        }
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        begin(download)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        begin(download)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard !stopped, !filledLink else { return }
        status.text = "Kimiko could not load YTDown. Close this view to try again."
    }

    private func begin(_ download: WKDownload) {
        guard !stopped, activeDownload == nil, validation == nil else { download.cancel(nil); return }
        activeDownload = download
        download.delegate = self
        status.text = "Downloading the MP4…"
        progressObservation = download.progress.observe(\.completedUnitCount, options: .new) { [weak self, weak download] progress, _ in
            guard progress.completedUnitCount > YouTubeTrackPair.maximumBytes else { return }
            Task { @MainActor [weak self, weak download] in
                guard let self, let download, self.activeDownload === download else { return }
                self.fail("This video exceeds Kimiko’s download size limit.")
            }
        }
    }

    func download(_ download: WKDownload, willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest,
                  decisionHandler: @escaping @MainActor @Sendable (WKDownload.RedirectPolicy) -> Void) {
        let allowed = !stopped && activeDownload === download
            && request.url.map { YouTubeDiscovery.YTDown.isFile($0, for: videoID) } == true
        decisionHandler(allowed ? .allow : .cancel)
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
                  completionHandler: @escaping @MainActor @Sendable (URL?) -> Void) {
        guard !stopped, activeDownload === download, directory == nil else { completionHandler(nil); return }
        guard let http = response as? HTTPURLResponse, YouTubeDiscovery.YTDown.isMP4Response(http, for: videoID) else {
            completionHandler(nil)
            fail("YTDown did not return an MP4 for this video. Choose a video quality on the page.")
            return
        }
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("YTDown-" + UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
            directory = temporary
            self.response = http
            completionHandler(temporary.appendingPathComponent("YouTube-video.mp4"))
        } catch {
            completionHandler(nil)
            fail("Kimiko could not create the temporary download. Check the iPhone’s free storage.")
        }
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard !stopped, activeDownload === download, let response, let directory else { return }
        progressObservation = nil
        download.delegate = nil
        activeDownload = nil
        let file = directory.appendingPathComponent("YouTube-video.mp4")
        status.text = "Checking the video and audio…"
        validation = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let bytes = try DownloadDiskStore.validate(temporaryURL: file, response: response, expectedKind: .video)
                guard bytes <= YouTubeTrackPair.maximumBytes else { throw DownloaderError.invalidMedia }
                let handle = try FileHandle(forReadingFrom: file)
                let header = try handle.read(upToCount: 12) ?? Data()
                try handle.close()
                guard header.count == 12, header.dropFirst(4).prefix(4).elementsEqual("ftyp".utf8) else {
                    throw DownloaderError.invalidMedia
                }
                let asset = AVURLAsset(url: file)
                let video = try await asset.loadTracks(withMediaType: .video)
                let audio = try await asset.loadTracks(withMediaType: .audio)
                guard !video.isEmpty, !audio.isEmpty, try await asset.load(.isPlayable) else { throw DownloaderError.invalidMedia }
                try Task.checkCancellation()
                guard !self.stopped else { return }
                self.validation = nil
                self.directory = nil
                self.response = nil
                self.onFile(SafariDownloadedFile(url: file, byteCount: bytes))
            } catch {
                guard !Task.isCancelled, !self.stopped else { return }
                self.fail("Kimiko could not verify a playable video with sound. Choose an MP4 on YTDown to retry.")
            }
        }
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard !stopped, activeDownload === download else { return }
        fail("The YTDown download did not finish. You can try again on the page.")
    }

    private func fail(_ message: String) {
        resetDownload()
        status.text = message
    }

    private func resetDownload() {
        validation?.cancel()
        validation = nil
        progressObservation = nil
        let download = activeDownload
        activeDownload = nil
        download?.delegate = nil
        download?.cancel(nil)
        if let directory { try? FileManager.default.removeItem(at: directory) }
        directory = nil
        response = nil
    }
}
