import UIKit
import WebKit

@MainActor
final class SoundCloudDownloadViewController: UIViewController, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    struct Details {
        var title: String?
        var cover: URL?
    }

    private let requested: URL
    private let availability: SoundCloudTrack.Availability
    private let transferred: (URL, Details) -> Void
    private var destination: URL?
    private var download: WKDownload?
    private var details = Details()
    private var verifiedPage: URL?
    private var resolvedTrack: URL?
    private var explicitDownload = false
    private let notice = UILabel()
    private let downloadInstructions = "Sign in if needed, then check More for Download file."
    private let browser: WKWebView

    init(url: URL, availability: SoundCloudTrack.Availability, transferred: @escaping (URL, Details) -> Void) {
        self.requested = url
        self.availability = availability
        self.transferred = transferred
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.preferredContentMode = .desktop
        browser = WKWebView(frame: .zero, configuration: config)
        super.init(nibName: nil, bundle: nil)
        title = "SoundCloud"
    }

    required init?(coder: NSCoder) { return nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
            self?.cancel()
        })
        notice.text = availability == .unknown || availability == .available ? downloadInstructions : availability.message
        notice.font = .preferredFont(forTextStyle: .footnote)
        notice.numberOfLines = 0
        notice.textAlignment = .center
        let stack = UIStackView(arrangedSubviews: [notice, browser])
        stack.axis = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        browser.navigationDelegate = self
        browser.uiDelegate = self
        browser.load(URLRequest(url: requested))
    }

    private func cancel() {
        browser.stopLoading()
        let active = download
        download = nil
        active?.cancel { _ in }
        removeTemporaryFile()
        dismiss(animated: true)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url, SoundCloudTrack.trustedPage(url) || SoundCloudTrack.trustedDownloadHost(url) {
            webView.load(action.request)
        }
        return nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url,
              SoundCloudTrack.trustedPage(url) || (verifiedPage != nil && SoundCloudTrack.trustedDownloadHost(url)) else {
            decisionHandler(.cancel)
            return
        }
        decisionHandler(verifiedPage != nil && action.shouldPerformDownload && SoundCloudTrack.trustedDownloadHost(url) ? .download : .allow)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let url = webView.url, let page = SoundCloudTrack.canonicalPage(url),
              (resolvedTrack ?? SoundCloudTrack.canonicalPage(requested)).map({ $0.path == page.path }) ?? true else {
            verifiedPage = nil
            return
        }
        resolvedTrack = page
        verifiedPage = page
        webView.evaluateJavaScript("""
            (() => {
                const metadata = name => document.querySelector('meta[property="' + name + '"]')?.content ?? '';
                const permalink = metadata('og:url');
                const tracks = window.__sc_hydration;
                const track = Array.isArray(tracks) && permalink ? tracks.find(entry =>
                    entry?.hydratable === 'sound' && entry.data?.permalink_url === permalink)?.data : null;
                return {
                    title: metadata('og:title'),
                    cover: metadata('og:image'),
                    downloadable: track?.downloadable ?? null,
                    hasDownloadsLeft: track?.has_downloads_left ?? null
                };
            })()
            """) { [weak self] value, _ in
                guard let self, self.verifiedPage == page, let metadata = value as? [String: Any] else { return }
                let title = (metadata["title"] as? String).flatMap { $0.isEmpty ? nil : DownloadPolicy.cleanTitle($0) }
                self.details = Details(title: title, cover: SoundCloudTrack.artworkURL(metadata["cover"] as? String))
                if self.download == nil, let enabled = metadata["downloadable"] as? Bool {
                    let availability = SoundCloudTrack.Availability(downloadable: enabled,
                        hasDownloadsLeft: metadata["hasDownloadsLeft"] as? Bool)
                    self.notice.text = availability == .available ? self.downloadInstructions : availability.message
                }
            }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigation: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if navigation.isForMainFrame, verifiedPage != nil, let response = navigation.response as? HTTPURLResponse,
           Self.originalFilename(response, suggestion: response.suggestedFilename ?? "", userDownload: false) != nil {
            decisionHandler(.download)
        } else {
            decisionHandler(.allow)
        }
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        start(download, explicit: false)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        start(download, explicit: navigationAction.shouldPerformDownload)
    }

    private func start(_ download: WKDownload, explicit: Bool) {
        guard self.download == nil else { download.cancel { _ in }; return }
        self.download = download
        explicitDownload = explicit
        download.delegate = self
        notice.text = "Downloading the original…"
    }

    static func originalFilename(_ response: HTTPURLResponse, suggestion: String, userDownload: Bool) -> String? {
        guard response.expectedContentLength <= AudioExport.maximumSourceBytes,
              SoundCloudTrack.isOriginalDownload(response, downloadLink: userDownload) else { return nil }
        let suggested = DownloadDiskStore.safeFilename(suggestion)
        if AudioExport.isAudioFilename(suggested) { return suggested }
        let named = DownloadDiskStore.filename(suggested, mimeType: response.mimeType)
        return AudioExport.isAudioFilename(named) ? named : nil
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
                  completionHandler: @escaping (URL?) -> Void) {
        guard self.download === download else { completionHandler(nil); return }
        guard verifiedPage != nil, let http = response as? HTTPURLResponse,
              let filename = Self.originalFilename(http, suggestion: suggestedFilename, userDownload: explicitDownload) else {
            self.download = nil
            notice.text = "SoundCloud didn’t return an audio file for this download."
            completionHandler(nil)
            return
        }
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("KimikoTrack-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
            let file = dir.appendingPathComponent(filename)
            destination = file
            completionHandler(file)
        } catch {
            self.download = nil
            completionHandler(nil)
            notice.text = "Couldn’t prepare the track download."
        }
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard self.download === download, let file = destination else { return }
        do {
            try AudioExport.checkSource(file)
            destination = nil
            self.download = nil
            transferred(file, details)
            dismiss(animated: true)
        } catch {
            removeTemporaryFile()
            self.download = nil
            notice.text = error.localizedDescription
        }
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard self.download === download else { return }
        removeTemporaryFile()
        self.download = nil
        notice.text = "Couldn’t finish the track download. Try Download file again."
    }

    private func removeTemporaryFile() {
        if let destination { try? FileManager.default.removeItem(at: destination.deletingLastPathComponent()) }
        destination = nil
    }
}
