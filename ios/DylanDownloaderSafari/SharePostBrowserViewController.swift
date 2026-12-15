import UIKit
import WebKit
#if DYLAN_SHARE_RUNTIME_TESTS
@testable import DylanDownloader
#endif

/// A visible, extension-owned X webpage for a link whose public lookup failed.
/// The user interacts with X directly. No cookies, forms, page text or account
/// credentials are read or copied into a download request.
@MainActor
final class SharePostBrowserViewController: UIViewController, WKNavigationDelegate, WKUIDelegate {
    enum InputError: LocalizedError {
        case invalidPost
        var errorDescription: String? { "Open one complete HTTPS X post link." }
    }

    let postURL: URL
    private let postID: String
    private var onResult: ((PageMediaResult) -> Void)?
    private var onCancel: (() -> Void)?
    private(set) var webView: WKWebView?
    private var observations: [NSKeyValueObservation] = []
    private var committedURL: URL?
    private var mainResponseStatus: Int?
    private var observedURL: URL?
    private var activeNavigation: WKNavigation?
    private var scanID = UUID()
    private var stopped = false
    private var loading = false
    private var scanning = false
    private var clearingSession = false
    private var resetNavigation: WKNavigation?
    private var resetDataStarted = false
    private var lastSnapshot: PageMediaResult?
    private var scanAttempts = 0
    private var lastScanState = "not scanned"

    #if DYLAN_SHARE_RUNTIME_TESTS
    // Offline native fixtures use the actual controller, navigation policy and
    // scanner with a temporary store. These seams are absent from the IPA.
    var fixtureHTML: String?
    var fixtureBaseURL: URL?
    var fixtureWebsiteDataStore: WKWebsiteDataStore?
    var fixtureDocumentEndScript: String?
    private(set) var fixtureResetAtBlankPage = false
    private(set) var fixtureResetCompletions = 0
    var fixtureScanCompletionDelayNanoseconds: UInt64 = 0
    var fixtureCommittedURL: URL? { committedURL }
    var fixtureMainResponseStatus: Int? { mainResponseStatus }
    var fixtureActiveNavigation: WKNavigation? { activeNavigation }
    private(set) var fixtureCommitCount = 0
    #endif

    private let address = UILabel()
    private let status = UILabel()
    private let find = UIButton(type: .system)
    private let returnToPost = UIButton(type: .system)
    private let close = UIButton(type: .system)
    private let clearSignIn = UIButton(type: .system)
    private let copyDiagnostics = UIButton(type: .system)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let background = UIColor(red: 0.03, green: 0.10, blue: 0.14, alpha: 1)
    private let mint = UIColor(red: 0.70, green: 0.97, blue: 0.85, alpha: 1)

    init(postURL: URL, onResult: @escaping (PageMediaResult) -> Void,
         onCancel: @escaping () -> Void) throws {
        guard let checked = try? MediaDiscovery.validatedURL(postURL.absoluteString),
              checked == postURL, let postID = XPostDiscovery.postID(for: checked) else {
            throw InputError.invalidPost
        }
        self.postURL = XPostDiscovery.browserPostURL(for: checked) ?? checked
        self.postID = postID
        self.onResult = onResult
        self.onCancel = onCancel
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(postURL:onResult:onCancel:).") }

    /// Match the proven main-app WK transport. Keep native engine/device/OS
    /// tokens; the Safari compatibility product prevents X's pre-commit native
    /// handoff. This does not impersonate an account or import another session.
    static func webViewConfiguration(dataStore: WKWebsiteDataStore? = nil) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore ?? .default()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.defaultWebpagePreferences.preferredContentMode = .mobile
        let applicationName = configuration.applicationNameForUserAgent ?? "Mobile/15E148"
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development"
        configuration.applicationNameForUserAgent = "\(applicationName) Safari/604.1 DylanDownloader/\(version)"
        if let path = Bundle.main.url(forResource: "KimikoCapture", withExtension: "js"),
           let source = try? String(contentsOf: path, encoding: .utf8) {
            configuration.userContentController.addUserScript(WKUserScript(source: source,
                injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
        }
        return configuration
    }

    static func allowsTopLevelURL(_ url: URL) -> Bool {
        // Browser routes may carry a fragment, including X's onboarding
        // routes. Download URL normalization removes fragments; compare that
        // normalized portion without rewriting the browser's actual URL.
        guard XPostDiscovery.isWebsiteURL(url),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        parts.fragment = nil
        guard let withoutFragment = parts.url else { return false }
        return (try? MediaDiscovery.validatedURL(url.absoluteString)) == withoutFragment
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        guard !stopped else { return }
        view.backgroundColor = background
        overrideUserInterfaceStyle = .dark
        var dataStore: WKWebsiteDataStore?
        #if DYLAN_SHARE_RUNTIME_TESTS
        dataStore = fixtureWebsiteDataStore ?? (fixtureHTML != nil ? .nonPersistent() : nil)
        #endif
        let configuration = Self.webViewConfiguration(dataStore: dataStore)
        #if DYLAN_SHARE_RUNTIME_TESTS
        if let source = fixtureDocumentEndScript {
            configuration.userContentController.addUserScript(WKUserScript(source: source,
                injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .page))
        }
        #endif
        let browser = WKWebView(frame: .zero, configuration: configuration)
        webView = browser
        browser.navigationDelegate = self
        browser.uiDelegate = self
        browser.allowsBackForwardNavigationGestures = false
        browser.accessibilityIdentifier = "DylanPostBrowserWebView"
        browser.translatesAutoresizingMaskIntoConstraints = false

        let heading = UILabel()
        heading.text = "Open post in Kimiko’s Downloader"
        heading.font = .preferredFont(forTextStyle: .headline)
        heading.textColor = .white
        heading.adjustsFontForContentSizeCategory = true
        address.text = postURL.absoluteString
        address.font = .preferredFont(forTextStyle: .caption1)
        address.textColor = mint
        address.numberOfLines = 3
        address.lineBreakMode = .byTruncatingMiddle
        address.adjustsFontForContentSizeCategory = true
        address.accessibilityIdentifier = "DylanPostBrowserAddress"
        status.font = .preferredFont(forTextStyle: .subheadline)
        status.textColor = .white
        status.numberOfLines = 0
        status.adjustsFontForContentSizeCategory = true
        status.accessibilityIdentifier = "DylanPostBrowserStatus"
        spinner.color = mint
        spinner.hidesWhenStopped = true
        spinner.accessibilityIdentifier = "DylanPostBrowserSpinner"

        var primary = UIButton.Configuration.filled()
        primary.title = "Find media"
        primary.image = UIImage(systemName: "arrow.down.circle")
        primary.imagePadding = 8
        primary.baseBackgroundColor = mint
        primary.baseForegroundColor = background
        primary.cornerStyle = .large
        primary.contentInsets = NSDirectionalEdgeInsets(top: 13, leading: 16, bottom: 13, trailing: 16)
        find.configuration = primary
        find.accessibilityIdentifier = "DylanPostBrowserFind"
        find.addTarget(self, action: #selector(findVideo), for: .touchUpInside)
        var secondary = UIButton.Configuration.plain()
        secondary.baseForegroundColor = mint
        secondary.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 8, bottom: 10, trailing: 8)
        returnToPost.configuration = secondary
        returnToPost.configuration?.title = "Return to shared post"
        returnToPost.accessibilityIdentifier = "DylanPostBrowserReturn"
        returnToPost.addTarget(self, action: #selector(loadPost), for: .touchUpInside)
        close.configuration = secondary
        close.configuration?.title = "Close"
        close.accessibilityIdentifier = "DylanPostBrowserClose"
        close.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        clearSignIn.configuration = secondary
        clearSignIn.configuration?.title = "Clear Kimiko sign-in"
        clearSignIn.accessibilityIdentifier = "KimikoPostBrowserClearSignIn"
        clearSignIn.addTarget(self, action: #selector(clearSignInTapped), for: .touchUpInside)
        copyDiagnostics.configuration = secondary
        copyDiagnostics.configuration?.title = "Copy diagnostics"
        copyDiagnostics.accessibilityIdentifier = "KimikoPostBrowserCopyDiagnostics"
        copyDiagnostics.addTarget(self, action: #selector(copyBrowserDiagnostics), for: .touchUpInside)

        let titleRow = UIStackView(arrangedSubviews: [heading, spinner])
        titleRow.spacing = 10
        let header = UIStackView(arrangedSubviews: [titleRow, address, status])
        header.axis = .vertical
        header.spacing = 8
        let secondaryRow = UIStackView(arrangedSubviews: [returnToPost, close])
        secondaryRow.spacing = 12
        secondaryRow.distribution = .fillProportionally
        let sessionRow = UIStackView(arrangedSubviews: [clearSignIn, copyDiagnostics])
        sessionRow.distribution = .fillEqually
        let footer = UIStackView(arrangedSubviews: [find, secondaryRow, sessionRow])
        footer.axis = .vertical
        footer.spacing = 2
        for item in [header, browser, footer] {
            item.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(item)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            browser.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 12),
            browser.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            browser.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            browser.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -10),
            footer.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            footer.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            footer.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8)
        ])
        observations = [browser.observe(\.url, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.refreshURL() }
        }]
        loadPost()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || navigationController?.isBeingDismissed == true || parent?.isBeingDismissed == true {
            stop()
        }
    }

    /// Safe before presentation, after result delivery, and on every close path.
    func stop() {
        guard !stopped else { return }
        stopped = true
        clearingSession = false
        resetNavigation = nil
        invalidateScan()
        loading = false
        onResult = nil
        onCancel = nil
        observations.forEach { $0.invalidate() }
        observations = []
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.uiDelegate = nil
        webView?.removeFromSuperview()
        webView = nil
        activeNavigation = nil
        committedURL = nil
        mainResponseStatus = nil
        updateControls()
    }

    private func invalidateScan() {
        scanID = UUID()
        scanning = false
    }

    @objc private func loadPost() {
        guard !stopped, !clearingSession, let browser = webView else { return }
        invalidateScan()
        loading = true
        committedURL = nil
        mainResponseStatus = nil
        status.text = "Loading the shared post here…"
        address.text = postURL.absoluteString
        updateControls()
        #if DYLAN_SHARE_RUNTIME_TESTS
        if let fixtureHTML {
            activeNavigation = browser.loadHTMLString(fixtureHTML, baseURL: fixtureBaseURL ?? postURL)
            return
        }
        #endif
        activeNavigation = browser.load(URLRequest(url: postURL))
    }

    private func refreshURL() {
        guard !stopped, let browser = webView else { return }
        if observedURL != browser.url {
            invalidateScan()
            observedURL = browser.url
        }
        if let url = browser.url, Self.allowsTopLevelURL(url) {
            address.text = url.absoluteString
            if !loading {
                if let code = mainResponseStatus, code >= 400 {
                    status.text = code == 429
                        ? "X is limiting page requests. Wait before returning to the shared post."
                        : "X could not open this post here (HTTP \(code)). You can retry with Return to shared post."
                } else { showPageInstructions(url) }
            }
        }
        updateControls()
    }

    private func showPageInstructions(_ url: URL) {
        if XPostDiscovery.isLoginURL(url) {
            status.text = "Sign in on X here if needed, then return to the shared post. This view keeps its own X session."
        } else if XPostDiscovery.postID(for: url) == postID {
            status.text = "Play the video here, then tap Find media. If X asks you to sign in, use its sign-in page here."
        } else {
            status.text = "Return to the shared post to find its video. Other posts will not be downloaded."
        }
    }

    private var isOnSharedPost: Bool {
        guard let url = webView?.url, let committedURL, (mainResponseStatus ?? 200) < 400 else { return false }
        return Self.allowsTopLevelURL(url) && XPostDiscovery.postID(for: url) == postID
            && XPostDiscovery.postID(for: committedURL) == postID
    }

    private func updateControls() {
        find.isEnabled = !stopped && !clearingSession && !loading && !scanning && isOnSharedPost
        returnToPost.isEnabled = !stopped && !clearingSession
        clearSignIn.isEnabled = !stopped && !clearingSession
        close.isEnabled = !stopped
        if !stopped && (loading || scanning) { spinner.startAnimating() }
        else { spinner.stopAnimating() }
    }

    @objc private func findVideo() {
        guard !stopped, !clearingSession, !loading, !scanning, isOnSharedPost,
              let browser = webView, !browser.isLoading, let pageURL = browser.url,
              let expectedPageURL = try? MediaDiscovery.validatedURL(pageURL.absoluteString) else { return }
        let script: String
        do { script = try PageMediaDiscovery.script() }
        catch {
            status.text = "The page scanner is missing from this installation. Reinstall the complete update."
            return
        }
        let operationID = UUID()
        scanAttempts += 1
        lastScanState = "scanning"
        scanID = operationID
        scanning = true
        status.text = "Checking this post’s video…"
        updateControls()
        browser.evaluateJavaScript(script, in: nil, in: .defaultClient) { [weak self, weak browser] outcome in
            Task { @MainActor [weak self, weak browser] in
                #if DYLAN_SHARE_RUNTIME_TESTS
                let delay = self?.fixtureScanCompletionDelayNanoseconds ?? 0
                if delay > 0 { try? await Task.sleep(nanoseconds: delay) }
                #endif
                guard let self, let browser, !self.stopped, self.scanID == operationID,
                      self.webView === browser, !self.loading, !browser.isLoading,
                      browser.url == pageURL, self.isOnSharedPost else { return }
                self.scanning = false
                defer { self.updateControls() }
                do {
                    let value = try outcome.get()
                    guard let payload = value as? [String: Any] else { throw PageMediaDiscoveryError.invalidPayload }
                    let snapshot = try PageMediaDiscovery.parse(payload)
                    // The parser applies this same URL validator, removing
                    // fragments while preserving the query. The raw browser
                    // URL comparison above still rejects intervening navigation.
                    guard snapshot.mode == .xPost, snapshot.pageURL == expectedPageURL,
                          XPostDiscovery.postID(for: snapshot.pageURL) == self.postID else {
                        throw PageMediaDiscoveryError.invalidPayload
                    }
                    self.lastSnapshot = snapshot
                    let media = snapshot.candidates.filter {
                        $0.sourcePageURL.flatMap { XPostDiscovery.postID(for: $0) } == self.postID
                            && ($0.kind == .image || $0.kind == .video || HLSDownloadPolicy.canDownload($0))
                    }
                    guard !media.isEmpty else {
                        self.lastScanState = "no exposed source"
                        self.status.text = snapshot.xVideoCount > 0
                            ? "The video player is present, but its file is not exposed yet. Play it here, then tap Find media again."
                            : "This scan did not find the shared post’s video. Let the post finish loading, reveal or play its video, then try again."
                        return
                    }
                    let selected = PageMediaResult(pageURL: snapshot.pageURL,
                        candidates: MediaQuality.orderedCandidates(media), mode: .xPost,
                        explanation: "Found media from the shared post opened in Kimiko’s Downloader. Choose it to save to Photos.",
                        capped: snapshot.capped, xVideoState: snapshot.xVideoState,
                        xVideoCount: snapshot.xVideoCount, xDiscovery: snapshot.xDiscovery)
                    let completion = self.onResult
                    self.lastScanState = "source found"
                    self.stop()
                    completion?(selected)
                } catch {
                    self.lastScanState = "scanner failed or page changed"
                    self.status.text = "The page changed or could not be scanned. Return to the shared post, play its video, then try again."
                }
            }
        }
    }

    @objc private func copyBrowserDiagnostics() {
        let location = isOnSharedPost ? "shared post" : (webView?.url.map(XPostDiscovery.isLoginURL) == true ? "X sign-in page" : "other X page or not loaded")
        UIPasteboard.general.string = DownloadDiagnostics.report(candidate: nil, sourceURL: postURL,
            stage: "owned X browser", error: lastScanState, page: lastSnapshot)
            + "\nBrowser: \(location); HTTP=\(mainResponseStatus.map { String($0) } ?? "unknown"); loading=\(loading); scans=\(scanAttempts)"
        copyDiagnostics.configuration?.title = "Diagnostics copied"
    }

    @objc private func closeTapped() {
        guard !stopped else { return }
        let cancellation = onCancel
        stop()
        cancellation?()
    }

    /// Navigate away from X before clearing WebKit data, so the previous page
    /// cannot immediately recreate its session. This store belongs to this
    /// extension; clearing it does not change the X app or Chrome's sessions.
    @objc private func clearSignInTapped() {
        guard !stopped, !clearingSession, let browser = webView else { return }
        invalidateScan()
        clearingSession = true
        resetDataStarted = false
        loading = true
        committedURL = nil
        mainResponseStatus = nil
        browser.stopLoading()
        status.text = "Clearing Kimiko’s X sign-in…"
        updateControls()
        resetNavigation = browser.loadHTMLString("<!doctype html><html><body></body></html>", baseURL: nil)
        if resetNavigation == nil {
            clearingSession = false
            loading = false
            status.text = "Kimiko could not clear its sign-in. Try Clear Kimiko sign-in again."
            updateControls()
        }
    }

    private func clearBrowserData(_ browser: WKWebView) {
        guard !stopped, clearingSession, !resetDataStarted,
              browser === webView, browser.url?.absoluteString == "about:blank" else { return }
        resetDataStarted = true
        #if DYLAN_SHARE_RUNTIME_TESTS
        fixtureResetAtBlankPage = true
        #endif
        browser.configuration.websiteDataStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                                                          modifiedSince: .distantPast) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.stopped, self.clearingSession else { return }
                self.clearingSession = false
                self.resetNavigation = nil
                #if DYLAN_SHARE_RUNTIME_TESTS
                self.fixtureResetCompletions += 1
                #endif
                self.loadPost()
            }
        }
    }

    private func showBlockedNavigation(_ url: URL?) {
        if committedURL == nil { loading = false }
        let host = url?.host?.lowercased()
        if host == "accounts.google.com" || host == "appleid.apple.com" {
            status.text = "Google and Apple sign-in are not supported here. Use X’s email or username sign-in here, then return to the shared post."
        } else {
            status.text = "This view stays on X. Use X’s webpage here, or return to the shared post."
        }
        updateControls()
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard !stopped, let url = navigationAction.request.url else { decisionHandler(.cancel); return }
        if clearingSession {
            decisionHandler(url.absoluteString == "about:blank" ? .allow : .cancel)
            return
        }
        let mainFrame = navigationAction.targetFrame?.isMainFrame != false
        if url.absoluteString == "about:blank" || (!mainFrame && url.absoluteString == "about:srcdoc") {
            decisionHandler(.allow)
            return
        }
        if !mainFrame {
            // Website-owned frames can render their normal HTTPS resources.
            // Neither a frame nor a custom URL becomes a downloadable source.
            let permitted = url.scheme == "data" || (try? MediaDiscovery.validatedURL(url.absoluteString)) != nil
            decisionHandler(permitted ? .allow : .cancel)
            return
        }
        guard Self.allowsTopLevelURL(url) else {
            showBlockedNavigation(url)
            decisionHandler(.cancel)
            return
        }
        invalidateScan()
        updateControls()
        if navigationAction.targetFrame == nil {
            activeNavigation = webView.load(navigationAction.request)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard !stopped else { return }
        if clearingSession { return }
        activeNavigation = navigation
        committedURL = nil
        mainResponseStatus = nil
        invalidateScan()
        loading = true
        status.text = "Loading X here…"
        updateControls()
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard !clearingSession else { return }
        guard !stopped, activeNavigation == nil || activeNavigation === navigation else { return }
        committedURL = webView.url.flatMap { Self.allowsTopLevelURL($0) ? $0 : nil }
        #if DYLAN_SHARE_RUNTIME_TESTS
        fixtureCommitCount += 1
        #endif
        refreshURL()
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        guard !stopped else { decisionHandler(.cancel); return }
        if clearingSession {
            decisionHandler(navigationResponse.response.url?.absoluteString == "about:blank" ? .allow : .cancel)
            return
        }
        guard navigationResponse.isForMainFrame else { decisionHandler(.allow); return }
        guard let url = navigationResponse.response.url,
              Self.allowsTopLevelURL(url) || url.absoluteString == "about:blank" else {
            showBlockedNavigation(navigationResponse.response.url)
            decisionHandler(.cancel)
            return
        }
        mainResponseStatus = (navigationResponse.response as? HTTPURLResponse)?.statusCode
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if clearingSession {
            if resetNavigation === navigation { clearBrowserData(webView) }
            return
        }
        guard !stopped, activeNavigation == nil || activeNavigation === navigation else { return }
        loading = false
        refreshURL()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        reportFailure(error, navigation: navigation)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        reportFailure(error, navigation: navigation)
    }

    private func reportFailure(_ error: Error, navigation: WKNavigation?) {
        if clearingSession {
            guard resetNavigation === navigation else { return }
            clearingSession = false
            resetNavigation = nil
            activeNavigation = navigation
        }
        guard !stopped, activeNavigation == nil || navigation == nil || activeNavigation === navigation else { return }
        let failure = error as NSError
        if failure.domain == NSURLErrorDomain && failure.code == NSURLErrorCancelled {
            // A replaced navigation can report cancellation after the next
            // load starts. Only settle the active load, keeping any page that
            // already committed and any specific blocked-sign-in guidance.
            guard loading, let navigation, let activeNavigation, navigation === activeNavigation else { return }
            invalidateScan()
            loading = false
            if (status.text ?? "").hasPrefix("Loading") {
                if committedURL != nil, let url = webView?.url { showPageInstructions(url) }
                else { status.text = "Page loading was canceled. Tap Return to shared post to retry here." }
            }
            updateControls()
            return
        }
        invalidateScan()
        loading = false
        committedURL = nil
        DiagnosticsJournal.record(.failure, "Share browser navigation · " + DownloadDiagnostics.errorCode(error))
        status.text = "X could not load here. Check your connection, then tap Return to shared post to retry."
        updateControls()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard !stopped else { return }
        DiagnosticsJournal.record(.system, "The Share browser’s WebKit process exited")
        clearingSession = false
        resetNavigation = nil
        invalidateScan()
        loading = false
        committedURL = nil
        status.text = "The page stopped running. Tap Return to shared post to reload it here."
        updateControls()
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard !stopped, navigationAction.targetFrame == nil,
              let url = navigationAction.request.url else { return nil }
        guard !clearingSession else { return nil }
        guard Self.allowsTopLevelURL(url) else {
            showBlockedNavigation(url)
            return nil
        }
        invalidateScan()
        activeNavigation = webView.load(navigationAction.request)
        return nil
    }
}

