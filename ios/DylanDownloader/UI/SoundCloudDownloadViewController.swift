import UIKit
import WebKit

@MainActor
final class SoundCloudDownloadViewController: UIViewController, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    struct Details {
        var title: String?
        var cover: URL?
    }

    private let requested: URL
    private let transferred: (URL, Details) -> Void
    private var destination: URL?
    private var download: WKDownload?
    private var details = Details()
    private var verifiedPage: URL?
    private var resolvedTrack: URL?
    private var explicitDownload = false
    private let notice = UILabel()
    private let browser: WKWebView

    init(url: URL, transferred: @escaping (URL, Details) -> Void) {
        self.requested = url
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
        notice.text = "Sign in if needed, then choose Download file."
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
        if let download { download.cancel { _ in } }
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
                    downloadsOff: track?.downloadable === false || track?.has_downloads_left === false
                };
            })()
            """) { [weak self] value, _ in
                guard let self, self.verifiedPage == page, let metadata = value as? [String: Any] else { return }
                let title = (metadata["title"] as? String).flatMap { $0.isEmpty ? nil : DownloadPolicy.cleanTitle($0) }
                self.details = Details(title: title, cover: SoundCloudTrack.artworkURL(metadata["cover"] as? String))
                if self.download == nil, metadata["downloadsOff"] as? Bool == true {
                    self.notice.text = "Downloads are off for this track. Import the audio from Files."
                }
            }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigation: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if navigation.isForMainFrame, let response = navigation.response as? HTTPURLResponse,
           acceptsOriginal(response, filename: response.suggestedFilename ?? "", userDownload: false) {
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

    private func acceptsOriginal(_ response: HTTPURLResponse, filename: String, userDownload: Bool) -> Bool {
        verifiedPage != nil
            && AudioExport.isAudioFilename(filename)
            && response.expectedContentLength <= AudioExport.maximumSourceBytes
            && SoundCloudTrack.isOriginalDownload(response, downloadLink: userDownload)
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
                  completionHandler: @escaping (URL?) -> Void) {
        guard let http = response as? HTTPURLResponse, acceptsOriginal(http, filename: suggestedFilename, userDownload: explicitDownload) else {
            completionHandler(nil)
            return
        }
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("KimikoTrack-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
            let filename = DownloadDiskStore.filename(suggestedFilename, mimeType: http.mimeType)
            let file = dir.appendingPathComponent(filename)
            destination = file
            completionHandler(file)
        } catch {
            completionHandler(nil)
            notice.text = "Couldn’t prepare the track download."
        }
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let file = destination else { return }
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
        removeTemporaryFile()
        self.download = nil
        notice.text = "Couldn’t finish the track download. Try Download file again."
    }

    private func removeTemporaryFile() {
        if let destination { try? FileManager.default.removeItem(at: destination.deletingLastPathComponent()) }
        destination = nil
    }
}
