import UIKit
import WebKit
#if DYLAN_SHARE_RUNTIME_TESTS
@testable import DylanDownloader
#endif

/// A visible browser opened by the user's recovery button, after link lookup
/// failed. Its persistent website session belongs to Kimiko. A source app's
/// cookies, form values and account credentials are never imported or read.
@MainActor
final class ShareArtworkBrowserViewController: UIViewController, WKNavigationDelegate, WKUIDelegate {
    enum InputError: LocalizedError {
        case invalidPost
        var errorDescription: String? { "Open a complete HTTPS link to the individual post." }
    }

    private enum Site: String, CaseIterable {
        case pixiv = "Pixiv"
        case joyReactor = "JoyReactor"
        case rule34 = "Rule34"

        func postID(for url: URL) -> String? {
            switch self {
            case .pixiv: return PixivPostDiscovery.postID(for: url)
            case .joyReactor: return JoyReactorPostDiscovery.postID(for: url)
            case .rule34: return Rule34PostDiscovery.postID(for: url)
            }
        }
    }
    let postURL: URL
    private let site: Site
    private let postID: String
    private var siteName: String { site.rawValue }
    private var onResult: ((PageMediaResult) -> Void)?
    private var onCancel: (() -> Void)?
    private(set) var webView: WKWebView?
    private var observations: [NSKeyValueObservation] = []
    private var committedURL: URL?
    private var observedURL: URL?
    private var mainResponseStatus: Int?
    private var activeNavigation: WKNavigation?
    private var scanID = UUID()
    private var stopped = false
    private var loading = false
    private var scanning = false
    private var clearingSession = false
    private var resetNavigation: WKNavigation?
    private var resetDataStarted = false

    #if DYLAN_SHARE_RUNTIME_TESTS
    // Offline fixtures run the production scanner and navigation delegate.
    // Fixtures use synthetic pages and must make no live requests.
    var fixtureHTML: String?
    var fixtureBaseURL: URL?
    var fixtureWebsiteDataStore: WKWebsiteDataStore?
    var fixtureDocumentEndScript: String?
    var fixtureScanCompletionDelayNanoseconds: UInt64 = 0
    private(set) var fixtureResetAtBlankPage = false
    private(set) var fixtureResetCompletions = 0
    #endif

    private let address = UILabel()
    private let status = UILabel()
    private let find = UIButton(type: .system)
    private let returnToPost = UIButton(type: .system)
    private let close = UIButton(type: .system)
    private let clearSignIn = UIButton(type: .system)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let background = UIColor(red: 0.03, green: 0.10, blue: 0.14, alpha: 1)
    private let mint = UIColor(red: 0.70, green: 0.97, blue: 0.85, alpha: 1)

    init(postURL: URL, onResult: @escaping (PageMediaResult) -> Void,
         onCancel: @escaping () -> Void) throws {
        guard let checked = try? MediaDiscovery.validatedURL(postURL.absoluteString), checked == postURL,
              let site = Self.site(for: checked),
              let id = site.postID(for: checked) else {
            throw InputError.invalidPost
        }
        self.postURL = checked
        self.postID = id
        self.site = site
        self.onResult = onResult
        self.onCancel = onCancel
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(postURL:onResult:onCancel:).") }

    private static func site(for url: URL) -> Site? {
        Site.allCases.first { $0.postID(for: url) != nil }
    }

    static func recognizedPost(_ url: URL) -> Bool { site(for: url) != nil }

    private static func hostFamily(_ url: URL) -> String {
        let host = url.host?.lowercased() ?? ""
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// JoyReactor's .com and .cc sites can reuse numeric IDs. Keep their
    /// identities separate, even when two URLs happen to end in the same ID.
    static func samePost(_ first: URL, _ second: URL) -> Bool {
        guard let firstSite = site(for: first), firstSite == site(for: second) else { return false }
        return (firstSite != .joyReactor || hostFamily(first) == hostFamily(second))
            && firstSite.postID(for: first) == firstSite.postID(for: second)
    }

    static func allowsTopLevelURL(_ url: URL, for postURL: URL) -> Bool {
        guard let originalSite = site(for: postURL), url.scheme == "https",
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.user == nil, parts.password == nil, parts.port == nil || parts.port == 443 else { return false }
        parts.fragment = nil
        guard let normalized = parts.url,
              (try? MediaDiscovery.validatedURL(url.absoluteString)) == normalized else { return false }
        let host = url.host?.lowercased() ?? ""
        if originalSite == .pixiv {
            return ["pixiv.net", "www.pixiv.net", "accounts.pixiv.net"].contains(host)
        }
        if originalSite == .rule34 { return Rule34PostDiscovery.isWebsiteURL(normalized) }
        return hostFamily(url) == hostFamily(postURL)
            && ["joyreactor.com", "www.joyreactor.com", "joyreactor.cc", "www.joyreactor.cc"].contains(host)
    }

    static func webViewConfiguration(for postURL: URL, dataStore: WKWebsiteDataStore? = nil) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        // Dedicated stable stores preserve this browser's sign-in on reopen
        // without sharing or clearing the existing X browser's default store.
        let identifier: String
        if PixivPostDiscovery.postID(for: postURL) != nil {
            identifier = "1B606762-A116-4B19-BB8F-20F52B3943C1"
        } else if Rule34PostDiscovery.postID(for: postURL) != nil {
            identifier = "D0F88D74-583F-41AD-9C0F-259456810B1F"
        } else if hostFamily(postURL) == "joyreactor.cc" {
            identifier = "B369E05E-4266-4A91-A3DC-3B1CA426C28D"
        } else {
            identifier = "E252E905-CDB2-46AC-B6E1-9F34452F5BAA"
        }
        configuration.websiteDataStore = dataStore ?? WKWebsiteDataStore(forIdentifier: UUID(uuidString: identifier)!)
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.defaultWebpagePreferences.preferredContentMode = .mobile
        let product = configuration.applicationNameForUserAgent ?? "Mobile/15E148"
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development"
        configuration.applicationNameForUserAgent = "\(product) Safari/604.1 DylanDownloader/\(version)"
        return configuration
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
        let configuration = Self.webViewConfiguration(for: postURL, dataStore: dataStore)
        #if DYLAN_SHARE_RUNTIME_TESTS
        if let script = fixtureDocumentEndScript {
            configuration.userContentController.addUserScript(WKUserScript(source: script,
                injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
        }
        #endif
        let browser = WKWebView(frame: .zero, configuration: configuration)
        webView = browser
        browser.navigationDelegate = self
        browser.uiDelegate = self
        browser.allowsBackForwardNavigationGestures = false
        browser.accessibilityIdentifier = "KimikoArtworkBrowserWebView"
        let heading = UILabel()
        heading.text = "Open \(siteName) in Kimiko"
        heading.font = .preferredFont(forTextStyle: .headline)
        heading.textColor = .white
        heading.adjustsFontForContentSizeCategory = true
        address.text = postURL.absoluteString
        address.font = .preferredFont(forTextStyle: .caption1)
        address.textColor = mint
        address.numberOfLines = 3
        address.lineBreakMode = .byTruncatingMiddle
        address.adjustsFontForContentSizeCategory = true
        address.accessibilityIdentifier = "KimikoArtworkBrowserAddress"
        status.font = .preferredFont(forTextStyle: .subheadline)
        status.textColor = .white
        status.numberOfLines = 0
        status.adjustsFontForContentSizeCategory = true
        status.accessibilityIdentifier = "KimikoArtworkBrowserStatus"
        spinner.color = mint
        spinner.hidesWhenStopped = true
        spinner.accessibilityIdentifier = "KimikoArtworkBrowserSpinner"
        var primary = UIButton.Configuration.filled()
        primary.title = "Find media"
        primary.image = UIImage(systemName: "arrow.down.circle")
        primary.imagePadding = 8
        primary.baseBackgroundColor = mint
        primary.baseForegroundColor = background
        primary.cornerStyle = .large
        primary.contentInsets = NSDirectionalEdgeInsets(top: 13, leading: 16, bottom: 13, trailing: 16)
        find.configuration = primary
        find.accessibilityIdentifier = "KimikoArtworkBrowserFind"
        find.addTarget(self, action: #selector(findMedia), for: .touchUpInside)
        var secondary = UIButton.Configuration.plain()
        secondary.baseForegroundColor = mint
        secondary.contentInsets = NSDirectionalEdgeInsets(top: 9, leading: 8, bottom: 9, trailing: 8)
        for button in [returnToPost, close, clearSignIn] { button.configuration = secondary }
        returnToPost.configuration?.title = "Return to shared page"
        returnToPost.accessibilityIdentifier = "KimikoArtworkBrowserReturn"
        returnToPost.addTarget(self, action: #selector(loadPost), for: .touchUpInside)
        close.configuration?.title = "Close"
        close.accessibilityIdentifier = "KimikoArtworkBrowserClose"
        close.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        clearSignIn.configuration?.title = "Clear Kimiko sign-in for \(siteName)"
        clearSignIn.accessibilityIdentifier = "KimikoArtworkBrowserClearSignIn"
        clearSignIn.addTarget(self, action: #selector(clearSignInTapped), for: .touchUpInside)
        let titleRow = UIStackView(arrangedSubviews: [heading, spinner])
        titleRow.spacing = 10
        let header = UIStackView(arrangedSubviews: [titleRow, address, status])
        header.axis = .vertical
        header.spacing = 8
        let buttons = UIStackView(arrangedSubviews: [returnToPost, close])
        buttons.distribution = .fillProportionally
        buttons.spacing = 12
        let footer = UIStackView(arrangedSubviews: [find, buttons, clearSignIn])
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
        if isBeingDismissed || navigationController?.isBeingDismissed == true || parent?.isBeingDismissed == true { stop() }
    }

    func stop() {
        guard !stopped else { return }
        invalidateScan()
        stopped = true
        loading = false
        clearingSession = false
        resetNavigation = nil
        onResult = nil
        onCancel = nil
        observations.forEach { $0.invalidate() }
        observations = []
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.uiDelegate = nil
        webView?.removeFromSuperview()
        webView = nil
        committedURL = nil
        activeNavigation = nil
        mainResponseStatus = nil
        updateControls()
    }

    private func invalidateScan() {
        if scanning, site == .pixiv {
            webView?.callAsyncJavaScript("const key = Symbol.for('app.kimiko.artwork-scan.v1'); const scan = globalThis[key]; if (scan && scan.token === token) scan.abort.abort();",
                arguments: ["token": scanID.uuidString], in: nil, in: .defaultClient, completionHandler: nil)
        }
        scanID = UUID()
        scanning = false
    }

    @objc private func loadPost() {
        guard !stopped, !clearingSession, let browser = webView else { return }
        invalidateScan()
        browser.stopLoading()
        loading = true
        committedURL = nil
        mainResponseStatus = nil
        status.text = "Loading the shared page here…"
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

    private var isOnSharedPost: Bool {
        guard let url = webView?.url, let committedURL, (mainResponseStatus ?? 200) < 400 else { return false }
        return Self.allowsTopLevelURL(url, for: postURL) && Self.samePost(url, postURL)
            && Self.samePost(committedURL, postURL)
    }

    private func refreshURL() {
        guard !stopped, let browser = webView else { return }
        if observedURL != browser.url { invalidateScan(); observedURL = browser.url }
        if let url = browser.url, Self.allowsTopLevelURL(url, for: postURL) {
            address.text = url.absoluteString
            if !loading {
                if let code = mainResponseStatus, code >= 400 {
                    status.text = code == 429 ? "\(siteName) is limiting requests. Wait before trying again."
                        : "\(siteName) could not open this page here (HTTP \(code)). Return to the shared page to retry."
                } else if Self.samePost(url, postURL) {
                    status.text = "Let this page finish loading, reveal its media, then tap Find media. Complete any sign-in or website check here if requested."
                } else {
                    status.text = "Sign in or complete the website’s check here if needed, then return to the shared page. Only the shared post can be scanned."
                }
            }
        }
        updateControls()
    }

    private func updateControls() {
        find.isEnabled = !stopped && !loading && !scanning && !clearingSession && isOnSharedPost
        returnToPost.isEnabled = !stopped && !clearingSession
        clearSignIn.isEnabled = !stopped && !clearingSession
        close.isEnabled = !stopped
        if !stopped && (loading || scanning) { spinner.startAnimating() } else { spinner.stopAnimating() }
    }

    @objc private func findMedia() {
        guard !stopped, !clearingSession, !loading, !scanning, isOnSharedPost,
              let browser = webView, !browser.isLoading, let pageURL = browser.url else { return }
        let script: String
        do {
            script = site == .pixiv ? ArtworkPageScanner.pixivScanScript :
                "(function () { const state = " + ArtworkPageScanner.pageGuardScript + "; return {version:1,pageURL:location.href,state:state,media:state === 'ready' ? "
                + (try PageMediaDiscovery.script()) + " : null}; })()"
        } catch {
            status.text = "The page scanner is missing from this installation. Reinstall the complete update."
            return
        }
        let operationID = UUID()
        scanID = operationID
        scanning = true
        status.text = "Checking the shared page’s media…"
        updateControls()
        let completion: (Result<Any, Error>) -> Void = { [weak self, weak browser] outcome in
            Task { @MainActor [weak self, weak browser] in
                #if DYLAN_SHARE_RUNTIME_TESTS
                let delay = self?.fixtureScanCompletionDelayNanoseconds ?? 0
                if delay > 0 { try? await Task.sleep(nanoseconds: delay) }
                #endif
                guard let self, let browser, !self.stopped, self.scanID == operationID,
                      self.webView === browser, !self.loading, !browser.isLoading,
                      browser.url == pageURL, self.isOnSharedPost else { return }
                self.finishScan(outcome, pageURL: pageURL)
            }
        }
        if site == .pixiv {
            browser.callAsyncJavaScript(script, arguments: ["artworkID": postID,
                "expectedURL": pageURL.absoluteString, "scanToken": operationID.uuidString,
                "maximumBytes": DownloadPolicy.maximumHTMLBytes], in: nil, in: .defaultClient, completionHandler: completion)
        } else {
            browser.evaluateJavaScript(script, in: nil, in: .defaultClient, completionHandler: completion)
        }
    }

    private func finishScan(_ outcome: Result<Any, Error>, pageURL: URL) {
        scanning = false
        defer { updateControls() }
        do {
            guard let payload = try outcome.get() as? [String: Any], payload["version"] as? Int == 1,
                  payload["pageURL"] as? String == pageURL.absoluteString,
                  let state = payload["state"] as? String else { throw PageMediaDiscoveryError.invalidPayload }
            guard state == "ready" else {
                switch state {
                case "signIn": status.text = "\(siteName) needs sign-in for this page. Sign in here, return to the shared page, then tap Find media."
                case "challenge": status.text = "Complete the website’s visible check here, then return to the shared page and tap Find media."
                case "rateLimited": status.text = "\(siteName) is limiting requests. Wait before tapping Find media again."
                case "tooLarge": status.text = "This page’s media information exceeds the safe scan limit. No file was selected."
                case "timedOut": status.text = "The media check took too long. Let the page load, then tap Find media again."
                default: status.text = "\(siteName) did not expose downloadable media for this page. Let it finish loading or return to the shared page to retry."
                }
                return
            }
            let normalized = try MediaDiscovery.validatedURL(pageURL.absoluteString)
            let candidates: [MediaCandidate]
            if site == .pixiv {
                guard let snapshot = payload["pixiv"] as? [String: Any] else { throw PageMediaDiscoveryError.invalidPayload }
                candidates = try PixivPostDiscovery.snapshotCandidates(in: snapshot, for: normalized)
            } else {
                guard let snapshot = payload["media"] as? [String: Any] else { throw PageMediaDiscoveryError.invalidPayload }
                let parsed = try PageMediaDiscovery.parse(snapshot)
                guard parsed.pageURL == normalized, parsed.mode == .generic,
                      parsed.candidates.allSatisfy({ candidate in
                          if site == .rule34 { return Rule34PostDiscovery.accepts(candidate) }
                          return (candidate.kind == .image || candidate.kind == .video)
                              && JoyReactorPostDiscovery.trustedMediaURL(candidate.url.absoluteString) == candidate.url
                      }) else { throw PageMediaDiscoveryError.invalidPayload }
                candidates = parsed.candidates
            }
            guard candidates.count <= DownloadPolicy.maximumCandidates,
                  candidates.allSatisfy({ $0.sourcePageURL.map { Self.samePost($0, postURL) } == true }) else {
                throw PageMediaDiscoveryError.invalidPayload
            }
            guard !candidates.isEmpty else {
                status.text = "The shared post did not expose downloadable media in this scan. Reveal its media and tap Find media again."
                return
            }
            let selected = PageMediaResult(pageURL: normalized, candidates: MediaQuality.orderedCandidates(candidates),
                mode: .generic, explanation: "Found media from the shared \(siteName) page opened in Kimiko. Choose what to save to Photos.", capped: false)
            let completion = onResult
            stop()
            completion?(selected)
        } catch {
            status.text = "The page changed or did not return verified media for this post. Return to the shared page, then tap Find media again."
        }
    }

    @objc private func closeTapped() {
        guard !stopped else { return }
        let cancellation = onCancel
        stop()
        cancellation?()
    }

    @objc private func clearSignInTapped() {
        guard !stopped, !clearingSession, let browser = webView else { return }
        invalidateScan()
        clearingSession = true
        resetDataStarted = false
        loading = true
        committedURL = nil
        mainResponseStatus = nil
        browser.stopLoading()
        status.text = "Clearing Kimiko’s \(siteName) sign-in…"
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
        guard !stopped, clearingSession, !resetDataStarted, browser === webView,
              browser.url?.absoluteString == "about:blank" else { return }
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

    private func showBlockedNavigation() {
        if committedURL == nil { loading = false }
        status.text = site == .pixiv
            ? "This view stays on Pixiv and its sign-in page. Use Pixiv’s own sign-in here, then return to the shared artwork. External account sign-in is not supported here."
            : "This view stays on the shared \(siteName) website. Return to the shared post to find its media."
        updateControls()
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard !stopped, let url = navigationAction.request.url else { decisionHandler(.cancel); return }
        if clearingSession { decisionHandler(url.absoluteString == "about:blank" ? .allow : .cancel); return }
        let mainFrame = navigationAction.targetFrame?.isMainFrame != false
        if url.absoluteString == "about:blank" || (!mainFrame && url.absoluteString == "about:srcdoc") {
            decisionHandler(.allow); return
        }
        if !mainFrame {
            let permitted = url.scheme == "data" || (url.scheme == "https" && (try? MediaDiscovery.validatedURL(url.absoluteString)) != nil)
            decisionHandler(permitted ? .allow : .cancel); return
        }
        guard Self.allowsTopLevelURL(url, for: postURL) else {
            showBlockedNavigation(); decisionHandler(.cancel); return
        }
        invalidateScan()
        updateControls()
        if navigationAction.targetFrame == nil {
            activeNavigation = webView.load(navigationAction.request)
            decisionHandler(.cancel); return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard !stopped, !clearingSession else { return }
        activeNavigation = navigation
        committedURL = nil
        mainResponseStatus = nil
        invalidateScan()
        loading = true
        status.text = "Loading \(siteName) here…"
        updateControls()
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard !stopped, !clearingSession, activeNavigation == nil || activeNavigation === navigation else { return }
        committedURL = webView.url.flatMap { Self.allowsTopLevelURL($0, for: postURL) ? $0 : nil }
        refreshURL()
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        guard !stopped else { decisionHandler(.cancel); return }
        if clearingSession { decisionHandler(navigationResponse.response.url?.absoluteString == "about:blank" ? .allow : .cancel); return }
        guard navigationResponse.isForMainFrame else { decisionHandler(.allow); return }
        guard let url = navigationResponse.response.url,
              Self.allowsTopLevelURL(url, for: postURL) || url.absoluteString == "about:blank" else {
            showBlockedNavigation(); decisionHandler(.cancel); return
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
        if failure.domain == NSURLErrorDomain, failure.code == NSURLErrorCancelled {
            guard loading, let navigation, let activeNavigation, navigation === activeNavigation else { return }
            invalidateScan()
            loading = false
            if (status.text ?? "").hasPrefix("Loading") {
                status.text = "Page loading was canceled. Return to the shared page to retry here."
            }
            updateControls()
            return
        }
        invalidateScan()
        loading = false
        committedURL = nil
        DiagnosticsJournal.record(.failure, "Share browser navigation · " + DownloadDiagnostics.errorCode(error))
        status.text = "\(siteName) could not load here. Check your connection, then return to the shared page to retry."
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
        status.text = "The page stopped running. Return to the shared page to reload it here."
        updateControls()
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard !stopped, !clearingSession, navigationAction.targetFrame == nil,
              let url = navigationAction.request.url else { return nil }
        guard Self.allowsTopLevelURL(url, for: postURL) else { showBlockedNavigation(); return nil }
        invalidateScan()
        activeNavigation = webView.load(navigationAction.request)
        return nil
    }

}
