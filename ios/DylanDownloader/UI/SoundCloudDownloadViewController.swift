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
    private let playback: Bool
    private let expectedDuration: Double?
    private let transferred: (URL, Details) -> Void
    private var destination: URL?
    private var download: WKDownload?
    private var details = Details()
    private var verifiedPage: URL?
    private var resolvedTrack: URL?
    private var explicitDownload = false
    private var playbackTask: Task<Void, Never>?
    private let notice = UILabel()
    private let downloadInstructions = "Sign in if needed, then check More for Download file."
    private let browser: WKWebView

    init(url: URL, availability: SoundCloudTrack.Availability, playback: Bool = false, duration: Double? = nil,
         transferred: @escaping (URL, Details) -> Void) {
        self.requested = url
        self.availability = availability
        self.playback = playback
        self.expectedDuration = duration
        self.transferred = transferred
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.preferredContentMode = .desktop
        if playback {
            config.websiteDataStore = .nonPersistent()
            config.allowsInlineMediaPlayback = true
            config.userContentController.addUserScript(WKUserScript(source: Self.observePlayback,
                injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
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
        if playback {
            notice.text = "Tap Play on this SoundCloud track."
            navigationItem.rightBarButtonItem = UIBarButtonItem(title: "Find Audio", primaryAction: UIAction { [weak self] _ in
                self?.findPlayback()
            })
        } else {
            notice.text = availability == .unknown || availability == .available ? downloadInstructions : availability.message
        }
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
        playbackTask?.cancel()
        playbackTask = nil
        browser.stopLoading()
        let active = download
        download = nil
        active?.cancel { _ in }
        removeTemporaryFile()
        dismiss(animated: true)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard !playback else { return nil }
        if let url = action.request.url, SoundCloudTrack.trustedPage(url) || SoundCloudTrack.trustedDownloadHost(url) {
            webView.load(action.request)
        }
        return nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if playback, action.targetFrame?.isMainFrame != false {
            let allowed = action.request.url.map {
                SoundCloudTrack.allowsLookup(from: resolvedTrack ?? requested, to: $0)
            } == true
            decisionHandler(allowed ? .allow : .cancel)
            return
        }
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
        if playback { findPlayback(); return }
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
        if playback { decisionHandler(.allow); return }
        if navigation.isForMainFrame, verifiedPage != nil, let response = navigation.response as? HTTPURLResponse,
           Self.originalFilename(response, suggestion: response.suggestedFilename ?? "", userDownload: false) != nil {
            decisionHandler(.download)
        } else {
            decisionHandler(.allow)
        }
    }

    private func findPlayback() {
        guard playback, playbackTask == nil, let page = verifiedPage else { return }
        notice.text = "Tap Play on this SoundCloud track."
        navigationItem.rightBarButtonItem?.isEnabled = false
        playbackTask = Task { @MainActor [weak self] in
            defer {
                self?.playbackTask = nil
                self?.navigationItem.rightBarButtonItem?.isEnabled = true
                self?.browser.isUserInteractionEnabled = true
            }
            for _ in 0..<90 {
                guard let self, !Task.isCancelled,
                      self.browser.url.flatMap(SoundCloudTrack.canonicalPage)?.path == page.path else { return }
                let value = try? await self.browser.evaluateJavaScript("window.kimikoSoundCloudPlayback?.()")
                guard !Task.isCancelled else { return }
                if let metadata = value as? [String: Any],
                   let audio = Self.playbackSource(metadata, page: page, duration: self.expectedDuration) {
                    self.browser.isUserInteractionEnabled = false
                    self.notice.text = "Preparing the full playback audio…"
                    do {
                        let file = try await HLSVideoDownload.downloadSoundCloudAudio(audio.url,
                            expectedDuration: audio.duration, directory: FileManager.default.temporaryDirectory)
                        guard !Task.isCancelled else {
                            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
                            return
                        }
                        let title = (metadata["title"] as? String).flatMap { $0.isEmpty ? nil : DownloadPolicy.cleanTitle($0) }
                        self.details = Details(title: title, cover: SoundCloudTrack.artworkURL(metadata["cover"] as? String))
                        self.transferred(file, self.details)
                        self.dismiss(animated: true)
                    } catch HLSPlaylistError.encrypted {
                        self.notice.text = "SoundCloud provided protected playback for this track."
                    } catch {
                        if !Task.isCancelled { self.notice.text = "Kimiko couldn’t save the full playback audio." }
                    }
                    return
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
            if !Task.isCancelled { self?.notice.text = "Kimiko couldn’t find the full playback audio. Play the track and tap Find Audio to try again." }
        }
    }

    static func playbackSource(_ metadata: [String: Any], page: URL, duration: Double?) -> (url: URL, duration: Double)? {
        guard let track = (metadata["track"] as? String).flatMap({ URL(string: $0) }),
              SoundCloudTrack.canonicalPage(track)?.path == page.path else { return nil }
        let expected = duration ?? SoundCloudTrack.publicPlaybackDuration(sharing: metadata["sharing"] as? String,
            streamable: metadata["streamable"] as? Bool, policy: metadata["policy"] as? String,
            access: metadata["access"] as? String, duration: metadata["duration"] as? Double,
            fullDuration: metadata["fullDuration"] as? Double)
        guard let expected, let playingDuration = metadata["playingDuration"] as? Double,
              SoundCloudTrack.durationMatches(playingDuration, expected: expected) else { return nil }
        if let direct = (metadata["source"] as? String).flatMap({ URL(string: $0) }),
           SoundCloudTrack.playbackExtension(direct) != nil { return (direct, expected) }
        guard let addresses = metadata["resources"] as? [String], addresses.count <= 12 else { return nil }
        let streams = Set(addresses.compactMap { raw -> URL? in
            guard let url = URL(string: raw), SoundCloudTrack.playbackExtension(url) == "m3u8" else { return nil }
            return url
        })
        let masters = streams.filter { $0.lastPathComponent == "playlist.m3u8" }
        if masters.count == 1, let master = masters.first { return (master, expected) }
        guard streams.count == 1, let stream = streams.first else { return nil }
        return (stream, expected)
    }

    private static let observePlayback = #"""
        (() => {
            const hosts = new Set(['soundcloud.com', 'www.soundcloud.com', 'm.soundcloud.com']);
            if (location.protocol !== 'https:' || !hosts.has(location.hostname)) return;
            let media;
            const sources = new Set();
            const trackPath = raw => {
                try {
                    const url = new URL(raw, location.href);
                    return hosts.has(url.hostname) && url.protocol === 'https:' ? url.pathname.replace(/\/$/, '') : '';
                } catch (_) { return ''; }
            };
            const observeMediaRequests = list => {
                for (const entry of list.getEntries()) {
                    try {
                        const url = new URL(entry.name);
                        if (url.protocol === 'https:' && url.pathname.endsWith('.m3u8') &&
                            (url.hostname.endsWith('.sndcdn.com') || url.hostname === 'playback.media-streaming.soundcloud.cloud') &&
                            entry.name.length <= 8192 && sources.size < 12) sources.add(entry.name);
                    } catch (_) {}
                }
            };
            try { new PerformanceObserver(observeMediaRequests).observe({type: 'resource', buffered: true}); } catch (_) {}
            document.addEventListener('playing', event => {
                if (event.target instanceof HTMLMediaElement) media = event.target;
            }, true);
            try {
                const play = HTMLMediaElement.prototype.play;
                HTMLMediaElement.prototype.play = function (...args) {
                    const result = Reflect.apply(play, this, args);
                    if (this instanceof HTMLAudioElement) media = this;
                    return result;
                };
            } catch (_) {}
            window.kimikoSoundCloudPlayback = () => {
                const badge = document.querySelector('.playbackSoundBadge__titleLink');
                if (!badge || trackPath(badge.href) !== trackPath(location.href)) return null;
                const playing = media && !media.paused ? media :
                    [...document.querySelectorAll('audio')].find(item => !item.paused && item.currentTime > 0);
                if (!playing || !Number.isFinite(playing.duration) || playing.currentTime <= 0) return null;
                const meta = name => document.querySelector('meta[property="' + name + '"]')?.content ?? '';
                const matches = Array.isArray(window.__sc_hydration) ? window.__sc_hydration.filter(entry =>
                    entry?.hydratable === 'sound' && trackPath(entry.data?.permalink_url ?? '') === trackPath(location.href)) : [];
                const track = matches.length === 1 ? matches[0].data : {};
                return {track: badge.href, source: playing.currentSrc, playingDuration: playing.duration,
                    resources: [...sources], title: track.title ?? meta('og:title'), cover: meta('og:image') || track.artwork_url,
                    sharing: track.sharing ?? null, streamable: track.streamable ?? null, policy: track.policy ?? null,
                    access: track.access ?? null, duration: track.duration ?? null, fullDuration: track.full_duration ?? null};
            };
        })();
        """#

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
