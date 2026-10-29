import SwiftUI
import WebKit
import UIKit

@MainActor
struct MediaBrowserView: View {
    @ObservedObject var model: MediaBrowserModel
    let onQueued: () -> Void
    @State private var address = ""
    @State private var showXSignInHelp = false
    @FocusState private var addressFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            addressBar
            if model.isLoading {
                ProgressView(value: model.estimatedProgress).tint(DDTheme.mint).frame(height: 2)
            } else {
                Rectangle().fill(DDTheme.line).frame(height: 1)
            }
            if let error = model.errorMessage {
                HStack(alignment: .top, spacing: 8) {
                    DDNotice(message: error)
                    Button { model.errorMessage = nil } label: {
                        Image(systemName: "xmark").frame(width: 36, height: 44)
                    }
                    .accessibilityLabel("Dismiss browser message")
                }
                .padding(10)
            }
            ZStack {
                EmbeddedMediaWebView(model: model)
                if model.currentURL == nil && !model.isLoading {
                    browserStart
                }
            }
            browserControls
        }
        .background(DDTheme.background)
        .foregroundStyle(DDTheme.text)
        .navigationTitle("Browser")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(DDTheme.background, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            if let url = model.currentURL, XPostDiscovery.isLoginURL(url) {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showXSignInHelp = true } label: {
                        Label("Sign-in help", systemImage: "questionmark.circle")
                    }
                    .accessibilityLabel("X sign-in help")
                }
            }
        }
        .onAppear {
            if let url = model.currentURL { address = url.absoluteString }
        }
        .onChange(of: model.currentURL) { _, newURL in
            if !addressFocused { address = newURL?.absoluteString ?? "" }
        }
        .sheet(isPresented: $model.showCandidates) {
            BrowserMediaResults(model: model, onQueued: onQueued)
        }
        .sheet(isPresented: $showXSignInHelp) {
            XSignInHelp()
        }
    }

    private var addressBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.shield")
                .foregroundStyle(DDTheme.muted)
                .accessibilityHidden(true)
            TextField("Enter a website or HTTPS link", text: $address)
                .font(.subheadline)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .focused($addressFocused)
                .onSubmit(go)
                .accessibilityLabel("Browser HTTPS address")
            Button(action: go) {
                Image(systemName: "arrow.right.circle.fill")
                    .font(.title2)
                    .frame(width: 38, height: 44)
            }
            .accessibilityLabel("Open address")
            .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.leading, 14)
        .padding(.trailing, 4)
        .background(DDTheme.panel, in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var browserControls: some View {
        HStack(spacing: 6) {
            Button { model.webView.goBack() } label: {
                Image(systemName: "chevron.left").frame(width: 40, height: 48)
            }
            .disabled(!model.canGoBack)
            .accessibilityLabel("Go back")
            Button { model.webView.goForward() } label: {
                Image(systemName: "chevron.right").frame(width: 40, height: 48)
            }
            .disabled(!model.canGoForward)
            .accessibilityLabel("Go forward")
            Button {
                if model.isLoading { model.webView.stopLoading() }
                else { model.reload() }
            } label: {
                Image(systemName: model.isLoading ? "xmark" : "arrow.clockwise")
                    .frame(width: 40, height: 48)
            }
            .disabled(model.currentURL == nil)
            .accessibilityLabel(model.isLoading ? "Stop loading" : "Reload page")
            Spacer(minLength: 3)
            Button {
                addressFocused = false
                model.findMedia()
            } label: {
                HStack(spacing: 8) {
                    if model.isScanning { ProgressView().tint(DDTheme.background) }
                    else { Image(systemName: "magnifyingglass") }
                    Text(model.isScanning ? "Finding…" : "Find media")
                        .font(.subheadline.weight(.semibold))
                }
                .padding(.horizontal, 15)
                .frame(minHeight: 46)
                .foregroundStyle(DDTheme.background)
                .background(DDTheme.mint, in: RoundedRectangle(cornerRadius: 14))
            }
            .disabled(model.currentURL == nil || model.isScanning)
            .opacity(model.currentURL == nil ? 0.4 : 1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(DDTheme.background)
    }

    private var browserStart: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 25) {
                Image(systemName: "globe")
                    .font(.system(size: 44, weight: .light))
                    .foregroundStyle(DDTheme.mint)
                    .padding(.top, 28)
                Text("Open the page.\nFind the file.")
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                Text("Browse a page, play or reveal its media, then tap Find media. The app looks for source links exposed by that page.")
                    .font(.subheadline)
                    .foregroundStyle(DDTheme.muted)
                    .lineSpacing(4)
                DDInfoNote(
                    icon: "person.crop.circle",
                    title: "Use your own website account",
                    message: "Sign in on the website here when needed. This browser has its own session; Safari’s logins are separate."
                )
                DDInfoNote(
                    icon: "info.circle",
                    title: "Some players don’t expose a file",
                    message: "HLS, DASH, blob players and DRM-protected media aren’t supported. Account access and the site’s download options still apply."
                )
            }
            .padding(28)
            .frame(maxWidth: 650, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(DDTheme.background)
    }

    private func go() {
        addressFocused = false
        model.navigate(text: address)
    }
}

@MainActor
private struct XSignInHelp: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    DDInfoNote(
                        icon: "clock",
                        title: "If X temporarily limits sign-in",
                        message: "That limit comes from X. Pause sign-in attempts and try later. This app cannot remove the limit or predict when it will clear."
                    )
                    DDInfoNote(
                        icon: "arrow.down.circle",
                        title: "Public media can work without sign-in",
                        message: "Paste a post link first. A download can work without an account when X exposes the media publicly. Some posts require an eligible account or age verification on X."
                    )
                    DDInfoNote(
                        icon: "safari",
                        title: "Safari has a separate session",
                        message: "Signing in through Safari does not sign you in to this browser."
                    )
                    Link(destination: URL(string: "https://help.x.com/en/using-x/log-in-issues")!) {
                        Label("X’s official sign-in troubleshooting", systemImage: "arrow.up.right.square")
                            .font(.subheadline.weight(.semibold))
                            .frame(minHeight: 44, alignment: .leading)
                    }
                }
                .padding(24)
                .frame(maxWidth: 650, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background(DDTheme.background)
            .foregroundStyle(DDTheme.text)
            .navigationTitle("X sign-in help")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(DDTheme.background, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(DDTheme.mint)
        .preferredColorScheme(.dark)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

@MainActor
private struct BrowserMediaResults: View {
    @EnvironmentObject private var downloads: DownloadStore
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: MediaBrowserModel
    let onQueued: () -> Void
    @State private var selectedIDs: Set<String> = []
    @State private var isAdding = false

    private var selected: [MediaCandidate] {
        model.candidates.filter { selectedIDs.contains($0.id) && $0.kind != .stream }
    }

    private var emptyResultTitle: String {
        if model.isReelScan { return "No downloadable Reel video found" }
        return model.isXScan ? "The post’s media wasn’t found" : "No source files found"
    }

    private var emptyResultMessage: String {
        if model.isReelScan { return InstagramReelDiscoveryError.noVideo.localizedDescription }
        return model.isXScan
            ? "X didn’t expose a downloadable file for this post. Some media needs an eligible signed-in account or age verification, and some players are unsupported."
            : "Return to the page, play or reveal the media, and try Find media again. Embedded players on another site may need to be opened directly. Some sites offer only unsupported streams or protected content."
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Text(model.scanDescription)
                        .font(.subheadline)
                        .foregroundStyle(DDTheme.muted)
                    if model.candidates.isEmpty {
                        DDPanel {
                            DDInfoNote(
                                icon: "doc.text.magnifyingglass",
                                title: emptyResultTitle,
                                message: emptyResultMessage
                            )
                        }
                    } else {
                        CandidateSelectionList(candidates: model.candidates, selectedIDs: $selectedIDs)
                        if model.candidates.contains(where: { XPostDiscovery.isGIFVideoURL($0.url) }) {
                            DDInfoNote(
                                icon: "play.rectangle",
                                title: "Your X GIF is an MP4",
                                message: "X serves this animation as a video. Downloading the MP4 keeps its source quality and frames."
                            )
                        }
                        Button(action: addSelected) {
                            HStack(spacing: 10) {
                                if isAdding { ProgressView().tint(DDTheme.background) }
                                else { Image(systemName: "arrow.down.to.line") }
                                Text(isAdding ? "Adding files…" : (selected.isEmpty ? "Choose a file above" : (selected.count == 1 ? "Download selected file" : "Download \(selected.count) files")))
                            }
                        }
                        .buttonStyle(DDPrimaryButtonStyle())
                        .disabled(selected.isEmpty || isAdding)
                    }
                    DDInfoNote(
                        icon: "lock.shield",
                        title: "Use your own sign-in",
                        message: "Downloads can use your session in this browser. Files come directly from their source."
                    )
                }
                .padding(20)
                .padding(.bottom, 20)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
            }
            .background(DDTheme.background)
            .foregroundStyle(DDTheme.text)
            .navigationTitle(model.isReelScan ? "Video sources" : (model.isXScan ? "Media from this post" : "Media on this page"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(DDTheme.background, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }.disabled(isAdding)
                }
            }
        }
        .tint(DDTheme.mint)
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(isAdding)
        .onAppear(perform: selectFirst)
        .onChange(of: model.candidates.map(\.id)) { _, _ in selectFirst() }
    }

    private func selectFirst() {
        selectedIDs = []
        // A Reel page may also contain recommendation videos. No exact
        // ownership is established by this DOM scan, so require a choice.
        if model.isReelScan { return }
        if model.isXScan {
            if let video = model.candidates.first(where: { $0.kind == .video || $0.kind == .audio }) {
                selectedIDs = [video.id]
                return
            }
            // A photo beside an unsupported player is not a replacement for
            // the missing animation. Let the user choose any actual photos.
            if model.candidates.contains(where: { $0.kind == .stream }) { return }
        }
        if let first = model.candidates.first(where: { $0.kind != .stream }) { selectedIDs = [first.id] }
    }

    private func addSelected() {
        guard !isAdding else { return }
        let chosen = selected
        isAdding = true
        Task { @MainActor in
            for candidate in chosen {
                let cookies = await model.cookies(for: candidate.url)
                downloads.enqueue(candidate, cookies: cookies)
            }
            isAdding = false
            dismiss()
            onQueued()
        }
    }
}

@MainActor
private struct EmbeddedMediaWebView: UIViewRepresentable {
    @ObservedObject var model: MediaBrowserModel

    func makeUIView(context: Context) -> WKWebView { model.webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

/// Owns the browser's isolated WebKit session. No Safari data or external
/// downloader service is used. The only evaluated script is the literal below.
@MainActor
final class MediaBrowserModel: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    let webView: WKWebView
    @Published private(set) var currentURL: URL?
    @Published private(set) var committedURL: URL?
    @Published private(set) var isLoading = false
    @Published private(set) var estimatedProgress = 0.0
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    @Published private(set) var isScanning = false
    @Published private(set) var candidates: [MediaCandidate] = []
    @Published private(set) var scanDescription = ""
    @Published private(set) var isXScan = false
    @Published private(set) var isReelScan = false
    @Published var errorMessage: String?
    @Published var showCandidates = false

    private var observations: [NSKeyValueObservation] = []
    private var scanGeneration = UUID()
    private var scanTask: Task<Void, Never>?
    private var navigationSourceURL: URL?
    private var pendingPageURL: URL?

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.defaultWebpagePreferences.preferredContentMode = .mobile
        // Keep WebKit's native OS, engine, device and Mobile user-agent fields.
        // X sends plain WKWebView clients to an x-safari-https app handoff;
        // this Safari compatibility product keeps its website in this browser.
        // 604.1 is a compatibility token, not a claimed OS or engine version.
        let nativeApplicationName = configuration.applicationNameForUserAgent ?? "Mobile/15E148"
        let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development"
        configuration.applicationNameForUserAgent = "\(nativeApplicationName) Safari/604.1 DylanDownloader/\(appVersion)"
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.isOpaque = false
        webView.backgroundColor = UIColor(DDTheme.background)
        webView.scrollView.backgroundColor = UIColor(DDTheme.background)
        observations = [
            webView.observe(\.estimatedProgress, options: [.new]) { [weak self] _, _ in self?.scheduleRefresh() },
            webView.observe(\.isLoading, options: [.new]) { [weak self] _, _ in self?.scheduleRefresh() },
            webView.observe(\.canGoBack, options: [.new]) { [weak self] _, _ in self?.scheduleRefresh() },
            webView.observe(\.canGoForward, options: [.new]) { [weak self] _, _ in self?.scheduleRefresh() },
            webView.observe(\.url, options: [.new]) { [weak self] _, _ in self?.scheduleRefresh() }
        ]
    }

    private nonisolated func scheduleRefresh() {
        Task { @MainActor [weak self] in self?.refreshNavigationState() }
    }

    private func refreshNavigationState() {
        estimatedProgress = webView.estimatedProgress
        isLoading = webView.isLoading
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
        if let url = webView.url, (try? MediaDiscovery.validatedURL(url.absoluteString)) != nil {
            if currentURL != url { cancelScan() }
            currentURL = url
        }
    }

    func navigate(text: String) {
        do { navigate(to: try MediaDiscovery.inputURL(text)) }
        catch { errorMessage = error.localizedDescription }
    }

    func navigate(to url: URL) {
        do {
            let validated = try MediaDiscovery.validatedURL(url.absoluteString)
            cancelScan()
            candidates = []
            showCandidates = false
            errorMessage = nil
            pendingPageURL = validated
            webView.load(URLRequest(url: validated))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func reload() {
        cancelScan()
        candidates = []
        showCandidates = false
        errorMessage = nil
        if let pendingPageURL {
            // A canceled pre-commit handoff has no webpage to reload yet.
            navigate(to: pendingPageURL)
        } else if committedURL == nil, let currentURL {
            navigate(to: currentURL)
        } else {
            webView.reload()
        }
    }

    func findMedia() {
        guard let pageURL = currentURL, !isScanning else { return }
        if Self.isInstagramSignInURL(pageURL) {
            candidates = []
            scanDescription = ""
            showCandidates = false
            isXScan = false
            isReelScan = false
            errorMessage = "Finish Instagram’s sign-in steps, open the Reel’s page, then tap Find media. This app can use only media that your session can access."
            return
        }
        if XPostDiscovery.isWebsiteURL(pageURL), !XPostDiscovery.isPostURL(pageURL) {
            candidates = []
            scanDescription = ""
            showCandidates = false
            isXScan = false
            isReelScan = false
            errorMessage = "Open the individual post containing your video or GIF, then tap Find media."
            return
        }
        errorMessage = nil
        candidates = []
        isXScan = XPostDiscovery.isPostURL(pageURL)
        isReelScan = MediaDiscovery.isInstagramReelURL(pageURL)
        isScanning = true
        let generation = UUID()
        scanGeneration = generation
        if isXScan {
            scanTask = Task { @MainActor [weak self] in
                do {
                    let found = try await XPostDiscovery.inspect(pageURL)
                    guard let self, !Task.isCancelled,
                          self.scanGeneration == generation, self.currentURL == pageURL else { return }
                    self.candidates = found
                    self.scanDescription = "Found the media attached to this X post. Choose a file, then tap Download selected file."
                    self.isScanning = false
                    self.scanTask = nil
                    self.showCandidates = true
                } catch {
                    guard let self, !Task.isCancelled,
                          self.scanGeneration == generation, self.currentURL == pageURL else { return }
                    self.scanTask = nil
                    // Some playable posts have no public embed metadata. Use
                    // only this exact post's visible player in that case.
                    self.inspectPage(pageURL, generation: generation, xPost: true, publicDiscoveryError: error)
                }
            }
            return
        }
        inspectPage(pageURL, generation: generation, xPost: false)
    }

    private func inspectPage(_ pageURL: URL, generation: UUID, xPost: Bool, publicDiscoveryError: Error? = nil) {
        // A client content world prevents page scripts from changing this
        // script's JavaScript globals. DOM values remain untrusted data.
        let script = xPost ? Self.xPostDiscoveryScript : Self.discoveryScript(reelOnly: MediaDiscovery.isInstagramReelURL(pageURL))
        webView.evaluateJavaScript(script, in: nil, in: .defaultClient) { [weak self] result in
            Task { @MainActor in
                guard let self, self.scanGeneration == generation, self.currentURL == pageURL else { return }
                self.isScanning = false
                switch result {
                case .failure:
                    self.errorMessage = publicDiscoveryError?.localizedDescription
                        ?? "This page could not be inspected. Let it finish loading, then try Find media again. A direct file link may also work."
                case .success(let value):
                    guard let payload = value as? [String: Any] else {
                        self.errorMessage = publicDiscoveryError?.localizedDescription
                            ?? "The page did not return any readable media information."
                        return
                    }
                    self.candidates = xPost
                        ? Self.parseXPostCandidates(payload, pageURL: pageURL)
                        : Self.parseCandidates(payload, pageURL: pageURL)
                    let count = self.candidates.count
                    if !self.candidates.contains(where: { $0.kind != .stream }), let publicDiscoveryError {
                        // The DOM fallback makes no new request. If it has no
                        // media, preserve the public lookup's original error,
                        // particularly a rate limit, instead of suggesting a rescan.
                        self.errorMessage = publicDiscoveryError.localizedDescription
                        self.showCandidates = false
                        return
                    }
                    let pageName = pageURL.host ?? "this page"
                    if xPost {
                        if count == 0 {
                            self.scanDescription = "X didn’t expose a file for this post. Profile pictures and other posts were ignored."
                        } else if self.candidates.contains(where: { $0.kind == .video && !XPostDiscovery.isGIFVideoURL($0.url) }) {
                            self.scanDescription = "Found this post’s player file. X didn’t provide its original media details, so a higher-quality version may exist."
                        } else {
                            self.scanDescription = "Found media in this post’s player. Profile pictures and other posts were ignored."
                        }
                    } else if MediaDiscovery.isInstagramReelURL(pageURL) {
                        if count == 0 {
                            self.scanDescription = "The app found no downloadable Reel video on this page."
                        } else if self.candidates.contains(where: { $0.kind == .video }) {
                            self.scanDescription = "Video sources found on this page. Other videos may appear; choose the Reel’s video before downloading."
                        } else {
                            self.scanDescription = "Only unsupported playback streams were exposed. This version cannot save them as a Reel video."
                        }
                    } else {
                        self.scanDescription = count == 0 ? "Nothing downloadable was exposed by \(pageName) in this scan." : "\(count) source\(count == 1 ? "" : "s") found on \(pageName)."
                    }
                    if !xPost, payload["capped"] as? Bool == true {
                        self.scanDescription += " Showing the first 250 sources."
                    }
                    self.showCandidates = true
                }
            }
        }
    }

    private func cancelScan() {
        scanTask?.cancel()
        scanTask = nil
        scanGeneration = UUID()
        isScanning = false
    }

    func cookies(for url: URL) async -> [HTTPCookie] {
        let allCookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                continuation.resume(returning: cookies)
            }
        }
        guard let host = url.host?.lowercased(), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return [] }
        let requestPath = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? "/"
        let path = requestPath.isEmpty ? "/" : requestPath
        let now = Date()
        return allCookies.filter { cookie in
            let rawDomain = cookie.domain.lowercased()
            let domain = rawDomain.hasPrefix(".") ? String(rawDomain.dropFirst()) : rawDomain
            guard !domain.isEmpty else { return false }
            let domainMatches = host == domain || (rawDomain.hasPrefix(".") && host.hasSuffix("." + domain))
            let cookiePath = cookie.path.isEmpty ? "/" : cookie.path
            let pathMatches = path == cookiePath || path.hasPrefix(cookiePath.hasSuffix("/") ? cookiePath : cookiePath + "/")
            return domainMatches && pathMatches && (!cookie.isSecure || scheme == "https") && (cookie.expiresDate == nil || cookie.expiresDate! > now)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else { decisionHandler(.cancel); return }
        let isMainFrame = navigationAction.targetFrame?.isMainFrame != false
        if isMainFrame {
            let sourceURL = navigationAction.sourceFrame.request.url
            navigationSourceURL = sourceURL.flatMap { try? MediaDiscovery.validatedURL($0.absoluteString) }
            if navigationSourceURL == nil, currentURL != url { navigationSourceURL = currentURL }
        }
        if url.absoluteString == "about:blank" || url.absoluteString == "about:srcdoc" {
            decisionHandler(.allow)
            return
        }
        if url.scheme?.lowercased() == "blob" {
            if isMainFrame { offerFile(url: url, mimeType: nil) }
            decisionHandler(.cancel)
            return
        }
        // A website may use a data document inside its own frame; it is never
        // accepted as an address, download, or top-level page.
        if !isMainFrame && url.scheme?.lowercased() == "data" { decisionHandler(.allow); return }
        if isMainFrame,
           XPostDiscovery.isAppHandoff(url, from: navigationAction.sourceFrame.request.url) {
            // X sometimes attempts to leave its working webpage for its app.
            // Stay on the page instead of treating that attempt as a failed
            // HTTPS address. Never open or rewrite the custom app URL.
            if navigationAction.navigationType == .linkActivated {
                errorMessage = "This button opens the X app. Keep using the webpage here to download media."
            } else if pendingPageURL != nil || committedURL == nil {
                errorMessage = "X tried to open its app before the webpage loaded. Tap reload to try the webpage again."
            }
            decisionHandler(.cancel)
            return
        }
        guard (try? MediaDiscovery.validatedURL(url.absoluteString)) != nil else {
            if isMainFrame {
                if url.scheme?.lowercased() == "http" {
                    errorMessage = "This page tried to open an unsecured address. Use its https:// link."
                } else if navigationAction.navigationType == .linkActivated {
                    errorMessage = "This link isn’t a web address that can open here. Use the site’s HTTPS page instead."
                } else if pendingPageURL != nil || committedURL == nil {
                    errorMessage = "The webpage could not finish loading because it tried to open another app or browser. Tap reload to retry the webpage."
                } else {
                    errorMessage = "The page tried to open an unsupported link. You can keep using its HTTPS webpage here."
                }
            }
            decisionHandler(.cancel)
            return
        }
        if isMainFrame && (navigationAction.shouldPerformDownload || MediaDiscovery.kind(for: url) == .stream) {
            offerFile(url: url, mimeType: nil)
            decisionHandler(.cancel)
            return
        }
        if navigationAction.targetFrame?.isMainFrame == true {
            pendingPageURL = try? MediaDiscovery.validatedURL(url.absoluteString)
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        guard navigationResponse.isForMainFrame, let url = navigationResponse.response.url else { decisionHandler(.allow); return }
        let response = navigationResponse.response
        let mime = response.mimeType?.lowercased() ?? ""
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            errorMessage = http.statusCode == 429
                ? "This website is limiting requests (HTTP 429). Pause attempts and wait before trying again."
                : "The website returned HTTP \(http.statusCode). Check the address or sign in if this page requires your account."
            decisionHandler(.allow)
            return
        }
        let attachment = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")?.lowercased().contains("attachment") ?? false
        let kind = MediaDiscovery.kind(for: url, mimeType: mime)
        let isMedia = mime.hasPrefix("video/") || mime.hasPrefix("audio/") || mime.hasPrefix("image/") || kind == .stream
        let isHTML = mime == "text/html" || mime == "application/xhtml+xml"
        if !isHTML && (isMedia || attachment || !navigationResponse.canShowMIMEType) {
            offerFile(url: url, mimeType: mime.isEmpty ? nil : mime)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        cancelScan()
        errorMessage = nil
        refreshNavigationState()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        refreshNavigationState()
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        committedURL = webView.url.flatMap { try? MediaDiscovery.validatedURL($0.absoluteString) }
        if pendingPageURL == committedURL { pendingPageURL = nil }
        refreshNavigationState()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        reportNavigationError(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        reportNavigationError(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        cancelScan()
        candidates = []
        showCandidates = false
        isLoading = false
        committedURL = nil
        errorMessage = "The browser page stopped running. Reload the page to continue."
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url,
           (try? MediaDiscovery.validatedURL(url.absoluteString)) != nil {
            webView.load(navigationAction.request)
        }
        return nil
    }

    private func reportNavigationError(_ error: Error) {
        let nsError = error as NSError
        refreshNavigationState()
        // Intentional cancellation is normal when a file opens in our picker.
        guard !(nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled),
              !(nsError.domain == "WebKitErrorDomain" && nsError.code == 102) else { return }
        errorMessage = error.localizedDescription
    }

    private func offerFile(url: URL, mimeType: String?) {
        cancelScan()
        let candidate = MediaCandidate(
            url: url,
            title: url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent,
            kind: MediaDiscovery.kind(for: url, mimeType: mimeType),
            sourcePageURL: navigationSourceURL,
            mimeType: mimeType
        )
        candidates = [candidate]
        isXScan = false
        isReelScan = false
        scanDescription = "This link points to a \(candidate.kind == .stream ? "playback stream" : "source file") on \(url.host ?? "this page")."
        showCandidates = true
    }

    private static func parseCandidates(_ payload: [String: Any], pageURL: URL) -> [MediaCandidate] {
        guard let rows = payload["items"] as? [[String: Any]] else { return [] }
        let reelOnly = MediaDiscovery.isInstagramReelURL(pageURL)
        var seen: Set<String> = []
        var result: [MediaCandidate] = []
        for row in rows.prefix(250) {
            // An image or audio source cannot become a Reel video just
            // because its URL or a nearby MIME hint looks like a movie.
            if reelOnly, let hint = row["kind"] as? String, ["image", "audio"].contains(hint) { continue }
            guard let rawURL = row["url"] as? String, rawURL.count <= 16_384,
                  let url = URL(string: rawURL), seen.insert(url.absoluteString).inserted else { continue }
            let isBlob = url.scheme?.lowercased() == "blob"
            guard isBlob || (try? MediaDiscovery.validatedURL(rawURL)) != nil else { continue }
            let mime = row["mime"] as? String
            var kind = MediaDiscovery.kind(for: url, mimeType: mime)
            if isBlob { kind = .stream }
            if kind == .file, let hint = row["kind"] as? String, let hintedKind = MediaKind(rawValue: hint), hintedKind != .stream {
                kind = hintedKind
            }
            let title = String((row["title"] as? String ?? "").prefix(300))
            let source = (row["sourceURL"] as? String).flatMap { try? MediaDiscovery.validatedURL($0) } ?? pageURL
            result.append(MediaCandidate(url: url, title: title, kind: kind, sourcePageURL: source, mimeType: mime))
        }
        return MediaDiscovery.reelCandidates(in: result, pageURL: pageURL)
    }

    private static func isInstagramSignInURL(_ url: URL) -> Bool {
        guard url.absoluteString.utf8.count <= 8_192,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil,
              parts.port == nil || parts.port == 443,
              let host = parts.host?.lowercased(),
              ["instagram.com", "www.instagram.com", "m.instagram.com"].contains(host),
              parts.percentEncodedPath == parts.path else { return false }
        return parts.path == "/accounts/login" || parts.path == "/accounts/login/"
    }

    private static func parseXPostCandidates(_ payload: [String: Any], pageURL: URL) -> [MediaCandidate] {
        guard let postID = XPostDiscovery.postID(for: pageURL),
              payload["postID"] as? String == postID,
              payload["matchedPost"] as? Bool == true,
              let rows = payload["items"] as? [[String: Any]] else { return [] }
        var seen: Set<String> = []
        var output: [MediaCandidate] = []
        func append(_ url: URL, kind: MediaKind, title: String, mime: String?) {
            guard seen.insert(url.absoluteString).inserted else { return }
            output.append(MediaCandidate(url: url, title: title, kind: kind, sourcePageURL: pageURL, mimeType: mime))
        }
        for row in rows.prefix(20) {
            let raw = row["url"] as? String ?? ""
            let parsed = raw.utf8.count <= 8_192 ? (try? MediaDiscovery.validatedURL(raw)) : nil
            let safe = parsed.flatMap { url in
                url.scheme?.lowercased() == "https" && (url.port == nil || url.port == 443) ? url : nil
            }
            let host = safe?.host?.lowercased()
            let videoHost = host == "video.twimg.com" || host == "video-s.twimg.com"
            if row["kind"] as? String == "video" {
                if let url = safe, videoHost, url.pathExtension.lowercased() == "mp4" {
                    let title = XPostDiscovery.isGIFVideoURL(url) ? "X GIF · \(postID)" : "X video · player file"
                    append(url, kind: .video, title: title, mime: "video/mp4")
                    continue
                }
                // Only the exact target post's <video poster> reaches here.
                // X uses this verified thumbnail/file mapping for GIF videos.
                if let poster = row["poster"] as? String, poster.utf8.count <= 8_192,
                   let posterURL = URL(string: poster), let gifURL = XPostDiscovery.gifURL(fromPoster: posterURL) {
                    append(gifURL, kind: .video, title: "X GIF · \(postID)", mime: "video/mp4")
                    continue
                }
                if let url = safe, videoHost, MediaDiscovery.kind(for: url) == .stream {
                    append(url, kind: .stream, title: "X video · playback stream", mime: nil)
                } else if raw.utf8.count <= 8_192, let url = URL(string: raw), url.scheme?.lowercased() == "blob" {
                    append(url, kind: .stream, title: "X video · in-browser player", mime: nil)
                }
            } else if row["kind"] as? String == "image", let url = safe,
                      host == "pbs.twimg.com", url.path.hasPrefix("/media/"),
                      !XPostDiscovery.isProfileImageURL(url) {
                append(url, kind: .image, title: "X photo · \(postID)", mime: nil)
            }
        }
        return output
    }

    // Separate from generic discovery: X post pages also contain avatars,
    // replies, quotes and recommended posts. A timestamp permalink must identify
    // exactly one article before anything in its own player is considered.
    private static let xPostDiscoveryScript = #"""
    (() => {
      'use strict';
      const items = [], seen = new Set();
      const pageBase = document.baseURI || document.location.href;
      const statusID = raw => {
        if (!raw || typeof raw !== 'string' || raw.length > 8192) return null;
        try {
          const url = new URL(raw, pageBase);
          if (url.protocol !== 'https:' || url.username || url.password || url.port) return null;
          if (!['x.com', 'www.x.com', 'mobile.x.com', 'twitter.com', 'www.twitter.com', 'mobile.twitter.com'].includes(url.hostname.toLowerCase())) return null;
          const match = url.pathname.match(/^\/(?:[A-Za-z0-9_]{1,30}\/status|i\/web\/status|statuses)\/([1-9][0-9]{0,19})(?:\/(?:photo|video)\/[1-9][0-9]?)?\/?$/);
          return match ? match[1] : null;
        } catch (_) { return null; }
      };
      const postID = statusID(document.location.href);
      if (!postID) return {items, postID: '', matchedPost: false};
      const ownedBy = (node, article) => {
        for (let element = node; element && element !== article; element = element.parentElement) {
          if (element.tagName === 'ARTICLE') return false;
          if (element.getAttribute('data-testid') === 'quoteTweet') return false;
          if (element.tagName !== 'A' && element.getAttribute('role') === 'link') return false;
          if (element.tagName === 'A') {
            const linkedID = statusID(element.getAttribute('href') || '');
            if (linkedID && linkedID !== postID) return false;
          }
          if (element.parentElement === article) return true;
        }
        return false;
      };
      const articles = [];
      for (const time of Array.from(document.querySelectorAll('article time')).slice(0, 500)) {
        const link = time.closest('a[href]');
        const article = time.closest('article');
        if (!link || !article || statusID(link.getAttribute('href')) !== postID || !ownedBy(time, article)) continue;
        if (!articles.includes(article)) articles.push(article);
      }
      if (articles.length !== 1) return {items, postID, matchedPost: false};
      const article = articles[0];
      const absolute = raw => {
        if (!raw || typeof raw !== 'string' || raw.length > 8192) return '';
        try { return new URL(raw, pageBase).href; } catch (_) { return ''; }
      };
      const add = (raw, kind, poster = '') => {
        const url = absolute(raw);
        const posterURL = absolute(poster);
        const key = kind + ':' + url + ':' + posterURL;
        if ((!url && !posterURL) || seen.has(key) || items.length >= 20) return;
        seen.add(key);
        items.push({url, kind, poster: posterURL});
      };
      for (const video of Array.from(article.querySelectorAll('video')).slice(0, 20)) {
        if (!ownedBy(video, article)) continue;
        const sources = [video.currentSrc, video.getAttribute('src'),
          ...Array.from(video.querySelectorAll('source')).slice(0, 10).map(source => source.getAttribute('src'))]
          .map(absolute).filter(Boolean);
        // A complete MP4 explicitly attached to this player takes precedence.
        const mp4 = sources.find(raw => {
          try {
            const url = new URL(raw);
            return url.protocol === 'https:' && !url.port && !url.username && !url.password && ['video.twimg.com', 'video-s.twimg.com'].includes(url.hostname.toLowerCase()) && /\.mp4$/i.test(url.pathname);
          } catch (_) { return false; }
        });
        add(mp4 || sources[0] || '', 'video', video.getAttribute('poster') || '');
      }
      for (const link of Array.from(article.querySelectorAll('a[href]')).slice(0, 300)) {
        const href = link.getAttribute('href') || '';
        if (statusID(href) !== postID || !/\/photo\/[1-9][0-9]?(?:[/?#]|$)/.test(href) || !ownedBy(link, article)) continue;
        for (const img of Array.from(link.querySelectorAll('img')).slice(0, 4)) {
          if (ownedBy(img, article)) add(img.currentSrc || img.getAttribute('src'), 'image');
        }
      }
      return {items, postID, matchedPost: true};
    })();
    """#

    // Static app-owned code. This reads DOM attributes and JSON data; it never
    // evaluates website-provided scripts, strings, or player configuration.
    private static func discoveryScript(reelOnly: Bool) -> String {
        // Only an app-owned Boolean is supplied; no page values become code.
        "(" + discoveryFunction + ")(\(reelOnly ? "true" : "false"));"
    }

    private static let discoveryFunction = #"""
    (reelOnly) => {
      'use strict';
      const items = [], seen = new Set();
      const limit = 250;
      let capped = false;
      const filePattern = /\.(mp4|m4v|mov|webm|mkv|avi|gif|png|jpe?g|webp|avif|heic|svg|mp3|m4a|aac|wav|ogg|flac|opus|pdf|zip|m3u8|mpd)(?:$|[?#])/i;
      const add = (raw, kind, title, mime, doc) => {
        if (!raw || typeof raw !== 'string' || raw.length > 16384) return;
        // Discard image-origin rows before inference, deduplication and the
        // result cap. A Reel cover can never stand in for the movie.
        if (reelOnly && (kind === 'image' || kind === 'audio')) return;
        let url;
        try { url = new URL(raw, doc.baseURI); } catch (_) { return; }
        if (!['https:', 'http:', 'blob:'].includes(url.protocol)) return;
        if (reelOnly) {
          const type = typeof mime === 'string' ? mime.split(';')[0].trim().toLowerCase() : '';
          const stream = url.protocol === 'blob:' || /\.(m3u8?|mpd)$/i.test(url.pathname) || /mpegurl|dash\+xml/.test(type);
          if (/^image\//.test(type) || (!stream && /^audio\//.test(type)) || ['text/html', 'application/xhtml+xml'].includes(type)) return;
          if (/\.(gif|png|jpe?g|webp|avif|heic|heif|svg|bmp|tiff?|mp3|m4a|aac|wav|ogg|flac|opus|html?)$/i.test(url.pathname)) return;
          const video = kind === 'video' || /^video\//.test(type) || /\.(mp4|m4v|mov|webm|mkv|avi|mpeg|mpg|3gp)$/i.test(url.pathname);
          if (!stream && !video) return;
        }
        if (seen.has(url.href)) return;
        if (items.length >= limit) { capped = true; return; }
        seen.add(url.href);
        const shortTitle = typeof title === 'string' ? title.trim().slice(0, 300) : '';
        items.push({url: url.href, kind: url.protocol === 'blob:' ? 'stream' : kind,
                    title: shortTitle, mime: typeof mime === 'string' ? mime.slice(0, 150) : '',
                    sourceURL: doc.location.href});
      };
      const addSrcset = (text, title, mime, doc) => {
        if (!text || typeof text !== 'string' || text.length > 100000) return;
        const entries = [];
        let cursor = 0;
        while (cursor < text.length && entries.length < 100) {
          while (cursor < text.length && /[\s,]/.test(text[cursor])) cursor++;
          const start = cursor;
          while (cursor < text.length && !/\s/.test(text[cursor])) cursor++;
          let raw = text.slice(start, cursor), descriptor = '';
          if (raw.endsWith(',')) raw = raw.replace(/,+$/, '');
          else {
            const descriptorStart = cursor;
            while (cursor < text.length && text[cursor] !== ',') cursor++;
            descriptor = text.slice(descriptorStart, cursor).trim();
          }
          if (raw) entries.push({raw, descriptor});
        }
        entries.sort((a, b) => (parseFloat(b.descriptor) || 0) - (parseFloat(a.descriptor) || 0));
        for (const entry of entries) add(entry.raw, 'image', title + (entry.descriptor ? ' · ' + entry.descriptor : ''), mime, doc);
      };
      const docs = [document];
      if (!reelOnly) {
        for (let i = 0; i < docs.length && i < 10; i++) {
          for (const frame of Array.from(docs[i].querySelectorAll('iframe')).slice(0, 20)) {
            try { if (frame.contentDocument && !docs.includes(frame.contentDocument)) docs.push(frame.contentDocument); } catch (_) {}
          }
        }
      }
      for (const doc of docs.slice(0, 10)) {
        const pageTitle = doc.title || '';
        for (const node of Array.from(doc.querySelectorAll('video, audio')).slice(0, 300)) {
          const kind = node.tagName.toLowerCase() === 'audio' ? 'audio' : 'video';
          const title = node.getAttribute('title') || node.getAttribute('aria-label') || pageTitle;
          add(node.currentSrc, kind, title, node.getAttribute('type'), doc);
          add(node.getAttribute('src'), kind, title, node.getAttribute('type'), doc);
          for (const source of Array.from(node.querySelectorAll('source')).slice(0, 50)) {
            add(source.getAttribute('src'), kind, title, source.getAttribute('type'), doc);
          }
          if (kind === 'video') add(node.getAttribute('poster'), 'image', title + ' — poster image', 'image/*', doc);
        }
        const ogVideoType = doc.querySelector('meta[property="og:video:type"]')?.getAttribute('content') || '';
        for (const node of Array.from(doc.querySelectorAll('meta[property], meta[name]')).slice(0, 500)) {
          const key = (node.getAttribute('property') || node.getAttribute('name') || '').toLowerCase();
          if (/^(og:video(?::url|:secure_url)?|twitter:player:stream)$/.test(key) && !/html/i.test(ogVideoType)) {
            add(node.getAttribute('content'), 'video', pageTitle, ogVideoType, doc);
          } else if (/^og:audio(?::url|:secure_url)?$/.test(key)) {
            add(node.getAttribute('content'), 'audio', pageTitle, '', doc);
          } else if (/^(og:image(?::url|:secure_url)?|twitter:image(?::src)?)$/.test(key)) {
            add(node.getAttribute('content'), 'image', pageTitle, '', doc);
          }
        }
        let visited = 0;
        const walkJSON = (value, depth) => {
          if (!value || typeof value !== 'object' || depth > 10 || ++visited > 2000) return;
          if (Array.isArray(value)) { for (const child of value.slice(0, 100)) walkJSON(child, depth + 1); return; }
          const type = Array.isArray(value['@type']) ? value['@type'].join(' ') : String(value['@type'] || '');
          const kind = /VideoObject/i.test(type) ? 'video' : /AudioObject/i.test(type) ? 'audio' : /ImageObject/i.test(type) ? 'image' : 'file';
          const sources = value.contentUrl || value.contentURL;
          for (const source of (Array.isArray(sources) ? sources : [sources]).slice(0, 100)) {
            add(source, kind, value.name || pageTitle, value.encodingFormat, doc);
          }
          if (kind === 'image') add(value.url, 'image', value.name || pageTitle, value.encodingFormat, doc);
          for (const key of Object.keys(value).slice(0, 100)) walkJSON(value[key], depth + 1);
        };
        for (const node of Array.from(doc.querySelectorAll('script[type="application/ld+json"]')).slice(0, 30)) {
          const text = node.textContent || '';
          if (text.length > 1000000) continue;
          try { walkJSON(JSON.parse(text), 0); } catch (_) {}
        }
        for (const node of Array.from(doc.querySelectorAll('a[href]')).slice(0, 3000)) {
          const raw = node.getAttribute('href') || '';
          if (node.hasAttribute('download') || filePattern.test(raw)) {
            add(raw, 'file', node.getAttribute('download') || node.textContent || pageTitle, '', doc);
          }
        }
        for (const node of Array.from(doc.querySelectorAll('link[rel]')).slice(0, 200)) {
          const rel = (node.getAttribute('rel') || '').toLowerCase().split(/\s+/);
          if (rel.includes('image_src')) add(node.getAttribute('href'), 'image', pageTitle, node.getAttribute('type'), doc);
          if (rel.includes('enclosure')) add(node.getAttribute('href'), 'file', pageTitle, node.getAttribute('type'), doc);
        }
        for (const node of Array.from(doc.querySelectorAll('picture source[srcset]')).slice(0, 300)) {
          addSrcset(node.getAttribute('srcset'), pageTitle, node.getAttribute('type'), doc);
        }
        for (const node of Array.from(doc.querySelectorAll('img')).slice(0, 600)) {
          const title = node.getAttribute('alt') || node.getAttribute('title') || pageTitle;
          add(node.getAttribute('data-original'), 'image', title, '', doc);
          add(node.getAttribute('data-full'), 'image', title, '', doc);
          addSrcset(node.getAttribute('srcset') || node.getAttribute('data-srcset'), title, '', doc);
          add(node.currentSrc, 'image', title, '', doc);
          add(node.getAttribute('src'), 'image', title, '', doc);
          add(node.getAttribute('data-src'), 'image', title, '', doc);
        }
        if (filePattern.test(doc.location.href)) add(doc.location.href, 'file', pageTitle, doc.contentType, doc);
      }
      return {items, capped};
    }
    """#
}
