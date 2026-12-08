import UIKit
import WebKit

@MainActor
final class SoundCloudDownloadViewController: UIViewController, WKNavigationDelegate {
    struct Details {
        var title: String?
        var cover: URL?
    }

    private let requested: URL
    private let trackPage: SoundCloudTrack.Page?
    private let transferred: (URL, Details) -> Void
    private let browser: WKWebView
    private let notice = UILabel()
    private var verifiedPage: URL?
    private var playbackTask: Task<Void, Never>?
    private var isTransferring = false
    private var diagnostics = DownloadDiagnostics.Timeline()
    private var diagnosticError: String?
    private var receivedBytes: Int64 = 0

    init(url: URL, trackPage: SoundCloudTrack.Page?, transferred: @escaping (URL, Details) -> Void) {
        requested = url
        self.trackPage = trackPage
        self.transferred = transferred
        browser = WKWebView(frame: .zero, configuration: Self.playerConfiguration())
        super.init(nibName: nil, bundle: nil)
        title = "SoundCloud"
    }

    required init?(coder: NSCoder) { return nil }

    static func playerConfiguration() -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.preferredContentMode = .desktop
        configuration.allowsInlineMediaPlayback = true
        configuration.userContentController.addUserScript(WKUserScript(source: Self.observePlayback,
            injectionTime: .atDocumentStart, forMainFrameOnly: true))
        return configuration
    }

    static func evaluate(_ script: String, in browser: WKWebView) async -> Any? {
        await withCheckedContinuation { continuation in
            var result: CheckedContinuation<Any?, Never>? = continuation
            let watchdog = Task { @MainActor in
                do { try await Task.sleep(for: .seconds(4)) }
                catch { return }
                let waiting = result
                result = nil
                waiting?.resume(returning: nil)
            }
            browser.evaluateJavaScript(script) { value, error in
                let waiting = result
                result = nil
                watchdog.cancel()
                waiting?.resume(returning: error == nil ? value : nil)
            }
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
            self?.playbackTask?.cancel()
            self?.browser.stopLoading()
            self?.dismiss(animated: true)
        })
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "Find Audio", primaryAction: UIAction { [weak self] _ in
            self?.findPlayback()
        })
        navigationItem.rightBarButtonItem?.isEnabled = false
        notice.text = "Opening this SoundCloud track…"
        notice.font = .preferredFont(forTextStyle: .footnote)
        notice.numberOfLines = 0
        notice.textAlignment = .center
        diagnostics.record("Opening the SoundCloud player")
        let copy = UIButton(type: .system)
        copy.setTitle("Copy diagnostics", for: .normal)
        copy.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            UIPasteboard.general.string = DownloadDiagnostics.report(candidate: nil, sourceURL: self.verifiedPage ?? self.requested,
                stage: "SoundCloud playback", bytes: self.receivedBytes, status: self.notice.text,
                error: self.diagnosticError, timeline: self.diagnostics, operation: "Get playback audio",
                isActive: self.isTransferring)
        }, for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [notice, copy, browser])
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
        browser.load(URLRequest(url: requested))
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url, let frame = action.targetFrame else {
            decisionHandler(.cancel)
            return
        }
        let allowed = frame.isMainFrame
            ? SoundCloudTrack.allowsLookup(from: verifiedPage ?? requested, to: url)
            : SoundCloudTrack.trustedPage(url) || url.absoluteString == "about:blank"
        decisionHandler(allowed ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let url = webView.url, let page = SoundCloudTrack.canonicalPage(url),
              SoundCloudTrack.allowsLookup(from: verifiedPage ?? requested, to: page) else { return }
        verifiedPage = page
        navigationItem.rightBarButtonItem?.isEnabled = true
        notice.text = "Tap Play on this track to get its audio."
        findPlayback()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let failure = error as NSError
        if failure.domain != NSURLErrorDomain || failure.code != NSURLErrorCancelled {
            notice.text = "Couldn’t open the SoundCloud player."
            diagnosticError = notice.text
            diagnostics.recordFailure(error)
        }
    }

    private func findPlayback() {
        guard let page = verifiedPage, !isTransferring else { return }
        playbackTask?.cancel()
        diagnosticError = nil
        diagnostics.clearFailure()
        diagnostics.record("Looking for playback of this track")
        playbackTask = Task { @MainActor [weak self] in
            var observedPlayback = false
            let deadline = Date().addingTimeInterval(50)
            while Date() < deadline {
                guard let self, !Task.isCancelled,
                      self.browser.url.flatMap(SoundCloudTrack.canonicalPage)?.path == page.path else { return }
                let value = await Self.evaluate("window.kimikoSoundCloudPlayback?.()", in: self.browser)
                guard !Task.isCancelled else { return }
                if let data = value as? [String: Any] {
                    if let source = Self.playbackSource(data, page: page, trackPage: self.trackPage) {
                        await self.savePlayback(source, metadata: data)
                        return
                    }
                    if data["playing"] as? Bool == true, !observedPlayback {
                        observedPlayback = true
                        self.diagnostics.record("SoundCloud is playing the track. Checking for the complete audio source")
                        self.notice.text = "Checking the audio SoundCloud is playing…"
                    }
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
            if !Task.isCancelled {
                self?.notice.text = observedPlayback
                    ? "SoundCloud played the track, but Kimiko couldn’t verify a complete audio source."
                    : "Play this track, then tap Find Audio to check again."
                if observedPlayback { self?.diagnosticError = self?.notice.text }
                self?.diagnostics.record(observedPlayback ? "No complete audio source found" : "Waiting for the track to play")
            }
        }
    }

    private func savePlayback(_ source: (url: URL, duration: Double), metadata: [String: Any]) async {
        isTransferring = true
        browser.isUserInteractionEnabled = false
        navigationItem.rightBarButtonItem?.isEnabled = false
        notice.text = "Downloading the full playback audio…"
        receivedBytes = 0
        diagnostics.record("Found audio for the selected track")
        defer {
            isTransferring = false
            browser.isUserInteractionEnabled = true
            navigationItem.rightBarButtonItem?.isEnabled = true
        }
        do {
            let file = try await HLSVideoDownload.downloadSoundCloudAudio(source.url,
                expectedDuration: source.duration, directory: FileManager.default.temporaryDirectory,
                progress: { [weak self] bytes, expected in
                    Task { @MainActor [weak self] in
                        guard let self, self.isTransferring else { return }
                        self.receivedBytes = max(self.receivedBytes, bytes)
                        self.diagnostics.received(bytes, expected: expected)
                    }
                }, diagnostic: { [weak self] update in
                    Task { @MainActor [weak self] in
                        guard let self, self.isTransferring else { return }
                        self.diagnostics.apply(update)
                        if case .step(let step) = update { self.notice.text = step + "…" }
                    }
                })
            guard !Task.isCancelled else {
                try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
                return
            }
            let title = (metadata["title"] as? String).flatMap { $0.isEmpty ? nil : DownloadPolicy.cleanTitle($0) }
            let cover = SoundCloudTrack.artworkURL(metadata["cover"] as? String)
            browser.stopLoading()
            let details = Details(title: trackPage?.title ?? title, cover: trackPage?.cover ?? cover)
            let transferred = transferred
            dismiss(animated: true) { transferred(file, details) }
        } catch HLSPlaylistError.encrypted {
            notice.text = "SoundCloud provided protected playback for this track."
            diagnosticError = notice.text
            diagnostics.recordFailure(HLSPlaylistError.encrypted)
        } catch {
            if !Task.isCancelled {
                diagnosticError = error.localizedDescription
                notice.text = diagnosticError
                diagnostics.recordFailure(error)
            }
        }
    }

    static func playbackSource(_ metadata: [String: Any], page: URL,
                               trackPage: SoundCloudTrack.Page?) -> (url: URL, duration: Double)? {
        func path(_ raw: Any?) -> String? {
            (raw as? String).flatMap { URL(string: $0) }.flatMap(SoundCloudTrack.canonicalPage)?.path
        }
        guard path(metadata["page"]) == page.path else { return nil }
        let pageMatches = trackPage?.url.path == page.path
        let track = metadata["track"] as? [String: Any]
        let trackMatches = path(track?["url"]) == page.path
        let expectedID = pageMatches ? trackPage?.trackID : nil
        let observedID = trackMatches ? track?["id"] as? String : nil
        if let expectedID, let observedID, expectedID != observedID { return nil }
        let expected = (pageMatches ? trackPage?.playbackDuration : nil) ?? (trackMatches
            ? SoundCloudTrack.publicPlaybackDuration(sharing: track?["sharing"] as? String,
                streamable: track?["streamable"] as? Bool, policy: track?["policy"] as? String,
                access: track?["access"] as? String, duration: track?["duration"] as? Double,
                fullDuration: track?["fullDuration"] as? Double)
            : nil)
        guard let expected else { return nil }

        func playbackURL(_ value: Any?) -> URL? {
            guard let raw = value as? String, raw.utf8.count <= HLSDownloadPolicy.maximumURLBytes,
                  let url = URL(string: raw), url.absoluteString == raw,
                  SoundCloudTrack.playbackExtension(url) != nil else { return nil }
            return url
        }

        // A playback response for the exact track works even when Web Audio has
        // no media element or duration. The transfer validates the full length.
        if let id = expectedID ?? observedID,
           let responses = metadata["responses"] as? [[String: String]], responses.count <= 16 {
            let matches = responses.filter { $0["trackID"] == id }.compactMap { playbackURL($0["url"]) }
            if let url = matches.last(where: { $0.path.contains("/aac_160k/") }) ?? matches.last {
                return (url, expected)
            }
        }

        let active = path(metadata["activeTrack"]) == page.path || metadata["clickedTrack"] as? Bool == true
        guard active, metadata["playing"] as? Bool == true else { return nil }
        if let duration = metadata["playingDuration"] as? Double,
           !SoundCloudTrack.durationMatches(duration, expected: expected) { return nil }
        if let direct = playbackURL(metadata["source"]) { return (direct, expected) }
        guard let resources = metadata["resources"] as? [String], resources.count <= 16 else { return nil }
        let streams = Set(resources.compactMap { playbackURL($0) }.filter { $0.pathExtension.lowercased() == "m3u8" })
        let masters = streams.filter { $0.lastPathComponent == "playlist.m3u8" }
        if masters.count == 1, let master = masters.first { return (master, expected) }
        guard streams.count == 1, let single = streams.first else { return nil }
        return (single, expected)
    }

    static let observePlayback = #"""
        (() => {
            const pages = new Set(['soundcloud.com', 'www.soundcloud.com', 'm.soundcloud.com']);
            if (location.protocol !== 'https:' || !pages.has(location.hostname)) return;
            const responses = new Map(), resources = new Map();
            const address = input => {
                try {
                    const value = typeof Request !== 'undefined' && input instanceof Request ? input.url : input;
                    const url = new URL(value, location.href);
                    return url.protocol === 'https:' && !url.username && !url.password && !url.port ? url : null;
                } catch (_) { return null; }
            };
            const trackPath = input => {
                const url = address(input);
                return url && pages.has(url.hostname) ? url.pathname.replace(/\/$/, '') : '';
            };
            const resolverID = input => {
                const url = address(input);
                if (!url || !['api-v2.soundcloud.com', 'api.soundcloud.com'].includes(url.hostname)) return null;
                return url.pathname.match(/^\/media\/soundcloud(?::|%3a)tracks(?::|%3a)([0-9]+)\/[^/]+\/stream\/(?:hls|progressive)\/?$/i)?.[1]
                    ?? url.pathname.match(/^\/tracks\/([0-9]+)\/streams\/?$/)?.[1] ?? null;
            };
            const mediaURL = input => {
                const url = address(input);
                if (!url || url.href.length > 8192 || url.hash || !/\.(?:m3u8|m4a|mp3|aac)$/i.test(url.pathname)) return '';
                return url.hostname === 'playback.media-streaming.soundcloud.cloud' ||
                    /^(?:cf|ec)-(?:hls-(?:aac-)?)?media\.sndcdn\.com$/.test(url.hostname) ? url.href : '';
            };
            const insert = (map, key, value) => {
                map.delete(key);
                map.set(key, value);
                if (map.size > 16) map.delete(map.keys().next().value);
            };
            const record = input => {
                const url = mediaURL(input);
                if (url) insert(resources, url, Date.now());
            };
            const receive = (id, value) => {
                const url = mediaURL(value?.url ?? value?.hls_aac_160_url ?? value?.hls_aac_96_url);
                if (url) insert(responses, url, {trackID: id, url});
            };

            // Observe responses the signed-out player already requested. No
            // request headers, client identifiers or account data are copied.
            const readFetchResponse = async (id, response) => {
                try {
                    if (!response.ok || !response.headers.get('content-type')?.includes('json') ||
                        Number(response.headers.get('content-length')) > 16384) return;
                    const text = await response.clone().text();
                    if (text.length <= 16384) receive(id, JSON.parse(text));
                } catch (_) {}
            };
            try {
                const fetch = window.fetch;
                window.fetch = function (...args) {
                    const result = Reflect.apply(fetch, this, args);
                    record(args[0]);
                    const id = resolverID(args[0]);
                    if (id) result.then(response => readFetchResponse(id, response), () => {});
                    return result;
                };
            } catch (_) {}
            try {
                const open = XMLHttpRequest.prototype.open, send = XMLHttpRequest.prototype.send;
                const requestAddresses = new WeakMap();
                XMLHttpRequest.prototype.open = function (...args) {
                    const result = Reflect.apply(open, this, args);
                    requestAddresses.set(this, args[1]);
                    return result;
                };
                XMLHttpRequest.prototype.send = function (...args) {
                    const target = requestAddresses.get(this);
                    record(target);
                    const id = resolverID(target);
                    if (id) this.addEventListener('load', () => {
                        try {
                            if (this.status !== 200) return;
                            if (this.responseType === 'json') receive(id, this.response);
                            else if ((this.responseType === '' || this.responseType === 'text') &&
                                this.responseText.length <= 16384) receive(id, JSON.parse(this.responseText));
                        } catch (_) {}
                    }, {once: true});
                    return Reflect.apply(send, this, args);
                };
            } catch (_) {}
            try {
                new PerformanceObserver(list => list.getEntries().forEach(entry => record(entry.name)))
                    .observe({type: 'resource', buffered: true});
            } catch (_) {}

            let element, clickedPage = '', selectedAt = 0;
            document.addEventListener('click', event => {
                if (!event.isTrusted || !event.target?.closest?.('.soundTitle__playButton, .soundTitle .playButton')) return;
                clickedPage = trackPath(location.href);
                selectedAt = Date.now();
            }, true);
            document.addEventListener('playing', event => {
                if (event.target instanceof HTMLAudioElement) element = event.target;
            }, true);
            try {
                const play = HTMLMediaElement.prototype.play;
                HTMLMediaElement.prototype.play = function (...args) {
                    const result = Reflect.apply(play, this, args);
                    if (this instanceof HTMLAudioElement) element = this;
                    return result;
                };
            } catch (_) {}

            window.kimikoSoundCloudPlayback = () => {
                const meta = name => document.querySelector('meta[property="' + name + '"]')?.content ?? '';
                const currentPath = trackPath(location.href);
                const matches = Array.isArray(window.__sc_hydration) ? window.__sc_hydration.filter(entry =>
                    entry?.hydratable === 'sound' && trackPath(entry.data?.permalink_url) === currentPath) : [];
                const track = matches.length === 1 ? matches[0].data : null;
                const active = document.querySelector('.playbackSoundBadge__titleLink, .playbackSoundBadge__title a, .playbackSoundBadge a.playbackSoundBadge__title');
                const playing = element && !element.paused && element.currentTime > 0 ? element :
                    Array.from(document.querySelectorAll('audio')).find(item => !item.paused && item.currentTime > 0);
                const clickedTrack = !!currentPath && clickedPage === currentPath;
                return {
                    page: location.href, activeTrack: active?.href ?? '', clickedTrack,
                    playing: !!playing || responses.size > 0 || (clickedTrack && resources.size > 0),
                    playingDuration: playing && Number.isFinite(playing.duration) ? playing.duration : null,
                    source: playing?.currentSrc ?? '',
                    resources: [...resources].filter(([, at]) => Date.now() - at < 90000 && at >= selectedAt - 250)
                        .map(([url]) => url),
                    responses: [...responses.values()],
                    title: track?.title ?? meta('og:title'), cover: meta('og:image') || track?.artwork_url,
                    track: track ? {url: track.permalink_url, id: String(track.id ?? ''),
                        sharing: track.sharing ?? null, streamable: track.streamable ?? null, policy: track.policy ?? null,
                        access: track.access ?? null, duration: track.duration ?? null, fullDuration: track.full_duration ?? null} : null
                };
            };
        })();
        """#
}
