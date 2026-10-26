import SwiftUI
import WebKit
import UIKit

@MainActor
struct MediaBrowserView: View {
    @ObservedObject var model: MediaBrowserModel
    let onQueued: () -> Void
    @State private var address = ""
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
        .onAppear {
            if let url = model.currentURL { address = url.absoluteString }
        }
        .onChange(of: model.currentURL) { _, newURL in
            if !addressFocused { address = newURL?.absoluteString ?? "" }
        }
        .sheet(isPresented: $model.showCandidates) {
            BrowserMediaResults(model: model, onQueued: onQueued)
        }
    }

    private var addressBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.shield")
                .foregroundStyle(DDTheme.muted)
                .accessibilityHidden(true)
            TextField("Enter an HTTPS address", text: $address)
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
                                title: "No source files found",
                                message: "Return to the page, play or reveal the media, and try Find media again. Embedded players on another site may need to be opened directly. Some sites offer only unsupported streams or protected content."
                            )
                        }
                    } else {
                        CandidateSelectionList(candidates: model.candidates, selectedIDs: $selectedIDs)
                        Button(action: addSelected) {
                            HStack(spacing: 10) {
                                if isAdding { ProgressView().tint(DDTheme.background) }
                                else { Image(systemName: "arrow.down.to.line") }
                                Text(isAdding ? "Adding files…" : (selected.count == 1 ? "Download selected file" : "Download \(selected.count) files"))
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
            .navigationTitle("Media on this page")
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
    @Published private(set) var isLoading = false
    @Published private(set) var estimatedProgress = 0.0
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    @Published private(set) var isScanning = false
    @Published private(set) var candidates: [MediaCandidate] = []
    @Published private(set) var scanDescription = ""
    @Published var errorMessage: String?
    @Published var showCandidates = false

    private var observations: [NSKeyValueObservation] = []
    private var scanGeneration = UUID()
    private var navigationSourceURL: URL?

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.defaultWebpagePreferences.preferredContentMode = .mobile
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
            currentURL = url
        }
    }

    func navigate(text: String) {
        do { navigate(to: try MediaDiscovery.validatedURL(text)) }
        catch { errorMessage = error.localizedDescription }
    }

    func navigate(to url: URL) {
        do {
            let validated = try MediaDiscovery.validatedURL(url.absoluteString)
            errorMessage = nil
            webView.load(URLRequest(url: validated))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func reload() {
        errorMessage = nil
        webView.reload()
    }

    func findMedia() {
        guard let pageURL = currentURL, !isScanning else { return }
        errorMessage = nil
        isScanning = true
        let generation = UUID()
        scanGeneration = generation
        // A client content world prevents page scripts from changing this
        // script's JavaScript globals. DOM values remain untrusted data.
        webView.evaluateJavaScript(Self.discoveryScript, in: nil, in: .defaultClient) { [weak self] result in
            Task { @MainActor in
                guard let self, self.scanGeneration == generation else { return }
                self.isScanning = false
                switch result {
                case .failure:
                    self.errorMessage = "This page could not be inspected. Let it finish loading, then try Find media again. A direct file link may also work."
                case .success(let value):
                    guard let payload = value as? [String: Any] else {
                        self.errorMessage = "The page did not return any readable media information."
                        return
                    }
                    self.candidates = Self.parseCandidates(payload, pageURL: pageURL)
                    let count = self.candidates.count
                    let pageName = pageURL.host ?? "this page"
                    self.scanDescription = count == 0 ? "Nothing downloadable was exposed by \(pageName) in this scan." : "\(count) source\(count == 1 ? "" : "s") found on \(pageName)."
                    if payload["capped"] as? Bool == true {
                        self.scanDescription += " Showing the first 250 sources."
                    }
                    self.showCandidates = true
                }
            }
        }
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
        guard (try? MediaDiscovery.validatedURL(url.absoluteString)) != nil else {
            if isMainFrame { errorMessage = "This browser opens HTTPS pages. This link uses a format that cannot be opened here." }
            decisionHandler(.cancel)
            return
        }
        if isMainFrame && (navigationAction.shouldPerformDownload || MediaDiscovery.kind(for: url) == .stream) {
            offerFile(url: url, mimeType: nil)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        guard navigationResponse.isForMainFrame, let url = navigationResponse.response.url else { decisionHandler(.allow); return }
        let response = navigationResponse.response
        let mime = response.mimeType?.lowercased() ?? ""
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            errorMessage = "The website returned HTTP \(http.statusCode). Check the address or sign in if this page requires your account."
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
        scanGeneration = UUID()
        isScanning = false
        errorMessage = nil
        refreshNavigationState()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        refreshNavigationState()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        reportNavigationError(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        reportNavigationError(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        isLoading = false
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
        let candidate = MediaCandidate(
            url: url,
            title: url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent,
            kind: MediaDiscovery.kind(for: url, mimeType: mimeType),
            sourcePageURL: navigationSourceURL,
            mimeType: mimeType
        )
        candidates = [candidate]
        scanDescription = "This link points to a \(candidate.kind == .stream ? "playback stream" : "source file") on \(url.host ?? "this page")."
        showCandidates = true
    }

    private static func parseCandidates(_ payload: [String: Any], pageURL: URL) -> [MediaCandidate] {
        guard let rows = payload["items"] as? [[String: Any]] else { return [] }
        var seen: Set<String> = []
        var result: [MediaCandidate] = []
        for row in rows.prefix(250) {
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
        return result
    }

    // Static app-owned code. This reads DOM attributes and JSON data; it never
    // evaluates website-provided scripts, strings, or player configuration.
    private static let discoveryScript = #"""
    (() => {
      'use strict';
      const items = [], seen = new Set();
      const limit = 250;
      let capped = false;
      const filePattern = /\.(mp4|m4v|mov|webm|mkv|avi|gif|png|jpe?g|webp|avif|heic|svg|mp3|m4a|aac|wav|ogg|flac|opus|pdf|zip|m3u8|mpd)(?:$|[?#])/i;
      const add = (raw, kind, title, mime, doc) => {
        if (!raw || typeof raw !== 'string' || raw.length > 16384) return;
        let url;
        try { url = new URL(raw, doc.baseURI); } catch (_) { return; }
        if (!['https:', 'http:', 'blob:'].includes(url.protocol)) return;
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
      for (let i = 0; i < docs.length && i < 10; i++) {
        for (const frame of Array.from(docs[i].querySelectorAll('iframe')).slice(0, 20)) {
          try { if (frame.contentDocument && !docs.includes(frame.contentDocument)) docs.push(frame.contentDocument); } catch (_) {}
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
    })();
    """#
}
