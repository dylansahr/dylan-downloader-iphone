#if DEBUG
import SwiftUI
import WebKit
import UIKit

@MainActor
struct MediaBrowserView: View {
    @ObservedObject var model: MediaBrowserModel
    let onQueued: () -> Void
    @State private var address = ""
    @State private var showXSignInHelp = false
    @State private var showSafariHelp = false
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
                    VStack(alignment: .leading, spacing: 8) {
                        DDNotice(message: "Couldn’t find a downloadable source.")
                        DisclosureGroup("Details") {
                            Text(error).font(.footnote)
                            Button("Copy diagnostics") { UIPasteboard.general.string = DownloadDiagnostics.report(candidate: model.candidates.first, sourceURL: model.currentURL, stage: "browser lookup", error: error) }
                        }
                        if let url = model.currentURL, XPostDiscovery.isPostURL(url) {
                            Button { showSafariHelp = true } label: {
                                Label("Save from Safari", systemImage: "safari")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(minHeight: 44, alignment: .leading)
                            }
                        }
                    }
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
        .sheet(isPresented: $showSafariHelp) {
            SafariDownloadHelp(pageURL: model.currentURL)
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
                    message: "This browser can save supported files and X streams directly into Photos. Play the media and tap Find media. Some players still do not expose a supported source."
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
    @State private var showSafariHelp = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    DDInfoNote(
                        icon: "safari",
                        title: "If sign-in works in Safari",
                        message: "Open the post here, sign in on X if asked, play the media and tap Find media. This browser keeps its own session."
                    )
                    Button { showSafariHelp = true } label: {
                        Label("Save from Safari", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(DDPrimaryButtonStyle())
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
        .sheet(isPresented: $showSafariHelp) {
            SafariDownloadHelp(pageURL: nil)
        }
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
    @State private var showSafariHelp = false

    private var selected: [MediaCandidate] {
        model.candidates.filter { selectedIDs.contains($0.id) && $0.isDownloadable }
    }

    private var emptyResultTitle: String {
        if model.isXScan, model.observedXVideoCount > 0 { return "Video player found" }
        if model.isReelScan { return "No downloadable Reel video found" }
        return model.isXScan ? "The post’s media wasn’t found" : "No source files found"
    }

    private var emptyResultMessage: String {
        if !model.scanDescription.isEmpty { return model.scanDescription }
        if model.isReelScan { return InstagramReelDiscoveryError.noVideo.localizedDescription }
        return model.isXScan
            ? "X didn’t expose a downloadable file for this post. Some media needs an eligible signed-in account or age verification, and some players are unsupported."
            : "Return to the page, play or reveal the media, and try Find media again. Embedded players on another site may need to be opened directly. Some sites offer only unsupported streams or protected content."
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if !model.candidates.isEmpty {
                        Text(model.scanDescription)
                            .font(.subheadline)
                            .foregroundStyle(DDTheme.muted)
                    }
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
                        if model.candidates.contains(where: { $0.canConvertToGIF }) {
                            DDInfoNote(
                                icon: "play.rectangle",
                                title: "X GIF · original MP4 available",
                                message: "X delivers an MP4. After downloading, save the original to Photos or convert it into an animated GIF with reduced colors."
                            )
                        }
                    }
                    if model.isXScan && (model.candidates.isEmpty || model.candidates.allSatisfy { !$0.isDownloadable }) {
                        Button { showSafariHelp = true } label: {
                            Label("Save from Safari", systemImage: "safari")
                                .frame(minHeight: 44)
                        }
                        .buttonStyle(DDPrimaryButtonStyle())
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
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if model.candidates.contains(where: \.isDownloadable) {
                    VStack(spacing: 8) {
                        DownloadSelectionButton(selection: selected, isSubmitting: isAdding) { addSelected() }
                        if !selected.isEmpty, selected.allSatisfy(\.canSaveWithXPostDetails) {
                            Button("Save with Post Details") { addSelected(includeXPostDetails: true) }
                                .buttonStyle(DDSecondaryButtonStyle())
                                .disabled(isAdding)
                                .accessibilityHint("Creates a photo or video with the X post details when Kimiko is open.")
                        }
                        if !selected.isEmpty, selected.allSatisfy(\.canSaveWithInstagramMusic) {
                            Button("Save with Music") { addSelected(includeInstagramMusic: true) }
                                .buttonStyle(DDSecondaryButtonStyle())
                                .disabled(isAdding)
                                .accessibilityHint("Creates a video from each selected photo and the Instagram soundtrack.")
                        }
                        if selected.count == 1, selected.first?.canConvertToGIF == true {
                            Button("Save as animated GIF") { addSelected(asGIF: true) }
                                .buttonStyle(DDSecondaryButtonStyle())
                                .disabled(isAdding)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 8)
                    .frame(maxWidth: 720)
                    .frame(maxWidth: .infinity)
                    .background(DDTheme.background)
                }
            }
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
        .sheet(isPresented: $showSafariHelp) {
            SafariDownloadHelp(pageURL: model.currentURL)
        }
    }

    private func selectFirst() {
        selectedIDs = []
        // A Reel page may also contain recommendation videos. No exact
        // ownership is established by this DOM scan, so require a choice.
        if model.isReelScan { return }
        if let page = model.currentURL, MediaDiscovery.isSnapchatVideoURL(page) { return }
        if model.isXScan {
            if let video = model.candidates.first(where: { $0.isDownloadable && ($0.kind == .video || $0.kind == .audio || $0.kind == .stream) }) {
                selectedIDs = [video.id]
                return
            }
            // A photo beside an unsupported player is not a replacement for
            // the missing animation. Let the user choose any actual photos.
            if model.candidates.contains(where: { $0.kind == .stream }) { return }
        }
        if let first = model.candidates.first(where: { $0.isDownloadable }) { selectedIDs = [first.id] }
    }

    private func addSelected(asGIF: Bool = false, includeXPostDetails: Bool = false, includeInstagramMusic: Bool = false) {
        guard !isAdding else { return }
        let chosen = includeInstagramMusic ? selected.compactMap(\.instagramMusicVideo) : selected
        guard !chosen.isEmpty else { return }
        isAdding = true
        Task { @MainActor in
            for candidate in chosen {
                let cookies = candidate.isInstagramMusicVideo ? [] : await model.cookies(for: candidate.url)
                downloads.enqueue(candidate, cookies: cookies, asGIF: asGIF, includeXPostDetails: includeXPostDetails)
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
/// downloader service is used. Only the app's bundled, bounded scanners run.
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
    @Published private(set) var observedXVideoCount = 0
    @Published var errorMessage: String?
    @Published var showCandidates = false

    private var observations: [NSKeyValueObservation] = []
    private var scanGeneration = UUID()
    private var scanTask: Task<Void, Never>?
    private var artworkScanGeneration: UUID?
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
        if ["pixiv.net", "www.pixiv.net", "accounts.pixiv.net"].contains(pageURL.host?.lowercased() ?? ""),
           PixivPostDiscovery.postID(for: pageURL) == nil {
            candidates = []
            scanDescription = ""
            showCandidates = false
            isXScan = false
            isReelScan = false
            errorMessage = "Finish Pixiv’s sign-in or website check here, open the individual artwork, then tap Find media."
            return
        }
        if PageMediaDiscovery.isInstagramSignInURL(pageURL) {
            candidates = []
            scanDescription = ""
            showCandidates = false
            isXScan = false
            isReelScan = false
            errorMessage = "Finish signing in to Instagram, open the individual post, Reel or Story, then tap Find media."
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
        observedXVideoCount = 0
        isXScan = XPostDiscovery.isPostURL(pageURL)
        isReelScan = MediaDiscovery.isInstagramReelURL(pageURL)
        isScanning = true
        let generation = UUID()
        scanGeneration = generation
        if YouTubeDiscovery.isWebsiteURL(pageURL) || TikTokVideoDiscovery.isWebsiteURL(pageURL) {
            scanTask = Task { @MainActor [weak self] in
                let result: Result<PageMediaResult, Error>
                do { result = .success(try await SharedLinkDiscovery.inspect(pageURL)) }
                catch { result = .failure(error) }
                guard let self, !Task.isCancelled,
                      self.scanGeneration == generation, self.currentURL == pageURL else { return }
                self.scanTask = nil
                self.isScanning = false
                switch result {
                case .success(let page): self.receivePageSnapshot(page)
                case .failure(let error):
                    self.showCandidates = false
                    self.errorMessage = SharedLinkDiscovery.message(for: error)
                }
            }
            return
        }
        if PixivPostDiscovery.postID(for: pageURL) != nil {
            inspectPixivPage(pageURL, generation: generation)
            return
        }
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

    /// Pixiv's original gallery pages and ugoira timing are exposed through
    /// its own artwork endpoints, not generic thumbnail elements. This runs
    /// only after Find media in the visible browser and uses its own session.
    private func inspectPixivPage(_ pageURL: URL, generation: UUID) {
        guard let artworkID = PixivPostDiscovery.postID(for: pageURL),
              webView.url == pageURL, !webView.isLoading, let committedURL,
              PixivPostDiscovery.postID(for: committedURL) == artworkID else {
            isScanning = false
            showCandidates = false
            errorMessage = "Let the Pixiv artwork finish loading here, then tap Find media."
            return
        }
        artworkScanGeneration = generation
        webView.callAsyncJavaScript(ArtworkPageScanner.pixivScanScript, arguments: [
            "artworkID": artworkID, "expectedURL": pageURL.absoluteString,
            "scanToken": generation.uuidString, "maximumBytes": DownloadPolicy.maximumHTMLBytes
        ], in: nil, in: .defaultClient) { [weak self] outcome in
            Task { @MainActor [weak self] in
                guard let self, self.scanGeneration == generation else { return }
                self.artworkScanGeneration = nil
                self.isScanning = false
                guard self.currentURL == pageURL, self.webView.url == pageURL, !self.webView.isLoading,
                      self.committedURL.flatMap({ PixivPostDiscovery.postID(for: $0) }) == artworkID else {
                    self.showCandidates = false
                    return
                }
                do {
                    guard let payload = try outcome.get() as? [String: Any], payload["version"] as? Int == 1,
                          payload["pageURL"] as? String == pageURL.absoluteString,
                          let state = payload["state"] as? String else { throw PageMediaDiscoveryError.invalidPayload }
                    guard state == "ready" else {
                        self.showCandidates = false
                        switch state {
                        case "signIn": self.errorMessage = "Sign in to Pixiv here, return to the artwork, then tap Find media."
                        case "challenge": self.errorMessage = "Complete Pixiv’s visible website check here, then tap Find media again."
                        case "rateLimited": self.errorMessage = "Pixiv is limiting requests. Wait before tapping Find media again."
                        case "tooLarge": self.errorMessage = "This artwork’s media information exceeds the safe scan limit. No file was selected."
                        case "timedOut": self.errorMessage = "Pixiv’s media check took too long. Let the artwork finish loading, then retry."
                        default: self.errorMessage = "Pixiv did not expose this artwork’s original media. Return to the artwork, finish any sign-in steps, then try Find media again."
                        }
                        return
                    }
                    guard let media = payload["pixiv"] as? [String: Any] else { throw PageMediaDiscoveryError.invalidPayload }
                    let normalized = try MediaDiscovery.validatedURL(pageURL.absoluteString)
                    let found = try PixivPostDiscovery.snapshotCandidates(in: media, for: normalized)
                    guard !found.isEmpty, found.count <= DownloadPolicy.maximumCandidates,
                          found.allSatisfy({ $0.sourcePageURL.flatMap { PixivPostDiscovery.postID(for: $0) } == artworkID }) else {
                        throw PageMediaDiscoveryError.invalidPayload
                    }
                    self.receivePageSnapshot(PageMediaResult(pageURL: normalized,
                        candidates: MediaQuality.orderedCandidates(found), mode: .generic,
                        explanation: "Found this Pixiv artwork’s original media. Choose what to save to Photos.", capped: false))
                } catch {
                    self.showCandidates = false
                    self.errorMessage = "Pixiv did not return verified original media for this artwork. Return to the artwork and try Find media again."
                }
            }
        }
    }

    private func inspectPage(_ pageURL: URL, generation: UUID, xPost: Bool, publicDiscoveryError: Error? = nil) {
        // A client content world prevents page scripts from changing this
        // script's JavaScript globals. DOM values remain untrusted data.
        let script: String
        do { script = try PageMediaDiscovery.script() }
        catch {
            isScanning = false
            errorMessage = publicDiscoveryError?.localizedDescription ?? error.localizedDescription
            return
        }
        webView.evaluateJavaScript(script, in: nil, in: .defaultClient) { [weak self] result in
            guard let self, self.scanGeneration == generation, self.currentURL == pageURL else { return }
            self.scanTask = Task { @MainActor [weak self] in
                guard let self, !Task.isCancelled, self.scanGeneration == generation, self.currentURL == pageURL else { return }
                defer {
                    if self.scanGeneration == generation { self.isScanning = false; self.scanTask = nil }
                }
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
                    let snapshot: PageMediaResult
                    do {
                        snapshot = try PageMediaDiscovery.parse(payload)
                        guard snapshot.pageURL == (try MediaDiscovery.validatedURL(pageURL.absoluteString)) else {
                            throw PageMediaDiscoveryError.invalidPayload
                        }
                    } catch {
                        self.errorMessage = publicDiscoveryError?.localizedDescription ?? error.localizedDescription
                        self.showCandidates = false
                        return
                    }
                    let resolved = (try? await MediaDiscovery.resolveBrowserPageQuality(snapshot)) ?? snapshot
                    guard !Task.isCancelled, self.scanGeneration == generation, self.currentURL == pageURL else { return }
                    self.receivePageSnapshot(resolved, publicDiscoveryError: publicDiscoveryError)
                }
            }
        }
    }

    /// A failed public lookup must not erase a player observed on the exact
    /// open post. The app's queue still accepts only complete source files;
    /// detected streams remain visible with the Safari recovery route.
    func receivePageSnapshot(_ snapshot: PageMediaResult, publicDiscoveryError: Error? = nil) {
        candidates = snapshot.candidates
        isXScan = snapshot.mode == .xPost
        isReelScan = snapshot.mode == .instagramReel
        observedXVideoCount = snapshot.xVideoCount
        scanDescription = snapshot.explanation
        if candidates.isEmpty, snapshot.xVideoCount == 0, snapshot.xVideoState != .sourcePending,
           let publicDiscoveryError {
            errorMessage = publicDiscoveryError.localizedDescription
            showCandidates = false
            return
        }
        errorMessage = nil
        if isXScan, candidates.contains(where: HLSDownloadPolicy.canDownload) {
            scanDescription = "Found this post’s video. Choose it below and follow its progress in Downloads."
        }
        showCandidates = true
    }

    private func cancelScan() {
        scanTask?.cancel()
        scanTask = nil
        if let generation = artworkScanGeneration {
            webView.callAsyncJavaScript("const key = Symbol.for('app.kimiko.artwork-scan.v1'); const scan = globalThis[key]; if (scan && scan.token === token) scan.abort.abort();",
                arguments: ["token": generation.uuidString], in: nil, in: .defaultClient, completionHandler: nil)
        }
        artworkScanGeneration = nil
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
        DiagnosticsJournal.record(.system, "The browser’s WebKit process exited")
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
        DiagnosticsJournal.record(.failure, "Browser navigation · " + DownloadDiagnostics.errorCode(error))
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

}

#endif
