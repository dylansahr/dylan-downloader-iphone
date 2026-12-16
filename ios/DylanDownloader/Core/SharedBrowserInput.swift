import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Reads only content explicitly handed to this share extension. A browser
/// page payload and complete movie take precedence over links. An image
/// attachment can be used when the share does not supply a usable link.
@MainActor
enum SharedBrowserInput {
    enum Value {
        case page(PageMediaResult)
        case link(URL)
        case localFile(URL, kind: MediaKind)
    }

    enum InputError: LocalizedError, Equatable {
        case noLink, tooManyItems, invalidPage, timedOut, textTooLarge, unreadableImage

        var errorDescription: String? {
            switch self {
            case .noLink:
                return "Share one complete picture, video or post link, then choose the Kimiko icon."
            case .tooManyItems:
                return "Share one page or file at a time so Kimiko’s Downloader can find the right download."
            case .invalidPage:
                return "The browser could not share this page’s media. Return to the page, let it finish loading, and share it again."
            case .timedOut:
                return "The source app took too long to share this item. Close this window and share the link again."
            case .textTooLarge:
                return "This shared text is too large. Use the app’s Share link option to send just the video or post link."
            case .unreadableImage:
                return "Kimiko couldn’t read the attached picture. Share the picture again or use the post’s Copy link option."
            }
        }
    }

    static func load(items: [NSExtensionItem], timeout: TimeInterval = 12) async throws -> Value {
        guard items.count <= 8 else { throw InputError.tooManyItems }
        let providers = items.flatMap { $0.attachments ?? [] }
        guard providers.count <= 16 else { throw InputError.tooManyItems }
        return try await read(Reader(providers: providers,
                            contentText: items.compactMap { $0.attributedContentText?.string }, timeout: timeout)
        )
    }

    /// Prefer the item providers delivered by Apple's Paste button.
    static func pastedLink(from providers: [NSItemProvider], timeout: TimeInterval = 12) async throws -> URL {
        guard providers.count <= 16 else { throw InputError.tooManyItems }
        let value = try await read(Reader(providers: providers, contentText: [], timeout: timeout, pasteOnly: true))
        guard case .link(let url) = value else { throw InputError.noLink }
        return url
    }

    static func pastedLink(in strings: [String]) throws -> URL {
        guard strings.count <= 16 else { throw InputError.tooManyItems }
        var selected: URL?
        for string in strings {
            guard let url = try link(inSharedText: string, allowGeneralWebLinks: true) else { continue }
            if let selected, selected != url { throw InputError.tooManyItems }
            selected = url
        }
        guard let selected else { throw InputError.noLink }
        return selected
    }

    private static func read(_ reader: Reader) async throws -> Value {
        return try await withTaskCancellationHandler(operation: {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { reader.start($0) }
        }, onCancel: {
            Task { @MainActor in reader.cancel() }
        })
    }

    private static let maximumTextBytes = 32_768

    /// Extract one distinct, explicit HTTPS post or known Google sharing URL
    /// from bounded text. Google/Chrome often supplies only this representation.
    /// A typed URL can still deliberately share another webpage/file. A Google
    /// wrapper is kept intact; only its actual HTTP redirect may select a post.
    static func link(inSharedText text: String, allowGeneralWebLinks: Bool = false) throws -> URL? {
        guard text.utf8.prefix(maximumTextBytes + 1).count <= maximumTextBytes else {
            throw InputError.textTooLarge
        }
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{feff}\u{200b}\u{200e}\u{200f}"))
        let text = allowGeneralWebLinks ? text.trimmingCharacters(in: separators) : text
        if allowGeneralWebLinks, let url = try? MediaDiscovery.inputURL(text), url.scheme == "https" { return url }
        let detector = try NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        let matches = detector.matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard matches.count <= 16 else { throw InputError.tooManyItems }
        var selected: URL?
        for match in matches {
            guard let range = Range(match.range, in: text),
                  let url = try? SharedLinkDiscovery.sharedURL(from: String(text[range])),
                  allowGeneralWebLinks || XPostDiscovery.isPostURL(url) || YouTubeDiscovery.videoID(for: url) != nil
                    || TikTokVideoDiscovery.accepts(url)
                    || SoundCloudTrack.accepts(url)
                    || MediaDiscovery.isFacebookVideoURL(url) || FacebookPostDiscovery.isMediaPostURL(url)
                    || InstagramPostDiscovery.postID(for: url) != nil
                    || InstagramPostDiscovery.story(for: url) != nil
                    || PixivPostDiscovery.postID(for: url) != nil
                    || JoyReactorPostDiscovery.postID(for: url) != nil
                    || Rule34PostDiscovery.postID(for: url) != nil
                    || isGoogleShareURL(url) else {
                throw InputError.noLink
            }
            if let previous = selected, previous != url { throw InputError.tooManyItems }
            selected = url
        }
        return selected
    }

    static func isGoogleShareURL(_ url: URL) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "https", parts.user == nil, parts.password == nil,
              parts.port == nil || parts.port == 443,
              let host = parts.host?.lowercased(), ["share.google", "search.app"].contains(host),
              !parts.path.isEmpty, parts.path != "/" else { return false }
        return true
    }

    private static func plainTextType(for provider: NSItemProvider) -> String? {
        if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            return UTType.plainText.identifier
        }
        // A host may register public.text directly. Do not request public.text
        // merely because a rich-text/HTML or preview representation conforms.
        return provider.registeredTypeIdentifiers.contains(UTType.text.identifier) ? UTType.text.identifier : nil
    }

    private static func text(from item: NSSecureCoding?, isPaste: Bool) throws -> String? {
        if let text = item as? String { return text }
        if isPaste, let url = item as? URL { return url.absoluteString }
        if isPaste, let attributed = item as? NSAttributedString { return attributed.string }
        guard let data = item as? Data else { return nil }
        guard data.count <= maximumTextBytes else { throw InputError.textTooLarge }
        if data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff]) {
            return String(data: data, encoding: .utf16)
        }
        return String(data: data, encoding: .utf8)
    }

    @MainActor
    private final class Reader {
        let providers: [NSItemProvider]
        let contentText: [String]
        let timeout: TimeInterval
        let pasteOnly: Bool
        var continuation: CheckedContinuation<Value, Error>?
        var timer: Task<Void, Never>?
        var finished = false
        var urlProviders: [NSItemProvider] = []
        var urlIndex = 0
        var sharedURL: URL?
        var textProviders: [(NSItemProvider, String)] = []
        var textIndex = 0

        init(providers: [NSItemProvider], contentText: [String], timeout: TimeInterval, pasteOnly: Bool = false) {
            self.providers = providers
            self.contentText = contentText
            self.timeout = max(0.01, min(timeout, 30))
            self.pasteOnly = pasteOnly
        }

        func start(_ continuation: CheckedContinuation<Value, Error>) {
            guard !finished else { continuation.resume(throwing: CancellationError()); return }
            self.continuation = continuation
            timer = Task { [weak self, timeout] in
                do { try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000)) }
                catch { return }
                self?.finish(.failure(InputError.timedOut))
            }
            // Match a manual paste: when iOS supplies both a visible string
            // and a typed URL, use the text the user copied.
            if pasteOnly { startReadingText(); return }
            let pageProviders = providers.filter {
                $0.hasItemConformingToTypeIdentifier(UTType.propertyList.identifier)
            }
            if !pageProviders.isEmpty {
                guard pageProviders.count == 1 else { finish(.failure(InputError.tooManyItems)); return }
                pageProviders[0].loadItem(forTypeIdentifier: UTType.propertyList.identifier, options: nil) { [weak self] item, error in
                    Task { @MainActor [weak self] in
                        guard let self, !self.finished else { return }
                        guard error == nil,
                              let envelope = item as? [String: Any],
                              let payload = envelope[NSExtensionJavaScriptPreprocessingResultsKey] as? [String: Any] else {
                            self.finish(.failure(InputError.invalidPage)); return
                        }
                        do { self.finish(.success(.page(try PageMediaDiscovery.parse(payload)))) }
                        catch { self.finish(.failure(error)) }
                    }
                }
                return
            }
            // Prefer an actual complete movie when offered. Some browsers
            // advertise a preview movie that cannot be loaded, so retain the
            // normal URL/text fallback instead of failing the whole share.
            let movies = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.movie.identifier) }
            if !movies.isEmpty {
                guard movies.count == 1 else { finish(.failure(InputError.tooManyItems)); return }
                let movie = movies[0]
                let type = movie.hasItemConformingToTypeIdentifier(UTType.mpeg4Movie.identifier)
                    ? UTType.mpeg4Movie.identifier : UTType.movie.identifier
                loadMedia(movie, type: type, kind: .video)
                return
            }
            startReadingLinks()
        }

        func startReadingLinks() {
            urlProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.url.identifier) }
            if !urlProviders.isEmpty { readNextURL() }
            else { startReadingText() }
        }

        func startReadingImage() {
            guard !pasteOnly else { finish(.failure(InputError.noLink)); return }
            let images = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }
            guard let image = images.first else { finish(.failure(InputError.noLink)); return }
            guard images.count == 1 else { finish(.failure(InputError.tooManyItems)); return }
            let type = image.registeredTypeIdentifiers.first {
                $0 != UTType.image.identifier && UTType($0)?.conforms(to: .image) == true
            } ?? UTType.image.identifier
            loadMedia(image, type: type, kind: .image)
        }

        func loadMedia(_ provider: NSItemProvider, type: String, kind: MediaKind) {
            let suggestedName = provider.suggestedName
            provider.loadFileRepresentation(forTypeIdentifier: type) { [weak self] source, error in
                // Copy inside the callback, while the provider's temporary file is valid.
                var destination: URL?
                if error == nil, let source {
                    destination = try? Self.copyMedia(source, suggestedName: suggestedName, kind: kind)
                }
                Task { @MainActor [weak self, destination] in
                    guard let self, !self.finished else {
                        if let destination {
                            try? FileManager.default.removeItem(at: destination.deletingLastPathComponent())
                        }
                        return
                    }
                    if let destination {
                        self.finish(.success(.localFile(destination, kind: kind)))
                    } else if kind == .video {
                        self.startReadingLinks()
                    } else {
                        self.finish(.failure(InputError.unreadableImage))
                    }
                }
            }
        }

        nonisolated private static func copyMedia(_ source: URL, suggestedName: String?, kind: MediaKind) throws -> URL {
            guard source.isFileURL else { throw InputError.noLink }
            let sourceValues = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard sourceValues.isRegularFile == true, sourceValues.isSymbolicLink != true else { throw InputError.noLink }
            let manager = FileManager.default
            let directory = manager.temporaryDirectory
                .appendingPathComponent("DylanImported-" + UUID().uuidString, isDirectory: true)
            try manager.createDirectory(at: directory, withIntermediateDirectories: false,
                                        attributes: [.posixPermissions: 0o700])
            do {
                let copy = directory.appendingPathComponent("shared-media")
                try manager.copyItem(at: source, to: copy)
                let attrs = try copy.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                guard attrs.isRegularFile == true, attrs.isSymbolicLink != true,
                      (attrs.fileSize ?? 0) > 16 else { throw InputError.noLink }
                let ext: String
                if kind == .image {
                    guard let image = CGImageSourceCreateWithURL(copy as CFURL,
                            [kCGImageSourceShouldCache: false] as CFDictionary),
                          CGImageSourceGetCount(image) > 0,
                          let identifier = CGImageSourceGetType(image) as String?,
                          let imageType = UTType(identifier), imageType.conforms(to: .image),
                          let suffix = imageType.preferredFilenameExtension else { throw InputError.unreadableImage }
                    ext = suffix
                } else {
                    let handle = try FileHandle(forReadingFrom: copy)
                    defer { try? handle.close() }
                    let header = try handle.read(upToCount: 12) ?? Data()
                    guard header.count >= 12, header[4..<8].elementsEqual(Array("ftyp".utf8)) else {
                        throw InputError.noLink
                    }
                    let suffix = source.pathExtension.lowercased()
                    ext = ["mp4", "mov", "m4v"].contains(suffix) ? suffix : "mp4"
                }
                let fallback = kind == .image ? "Shared picture" : "Shared video"
                let suggested = ((suggestedName ?? fallback) as NSString).deletingPathExtension
                    .replacingOccurrences(of: "/", with: "_")
                    .replacingOccurrences(of: "\\", with: "_")
                let name = String((suggested.isEmpty ? fallback : suggested).prefix(80))
                let destination = directory.appendingPathComponent(name).appendingPathExtension(ext)
                try manager.moveItem(at: copy, to: destination)
                return destination
            } catch {
                try? manager.removeItem(at: directory)
                throw error
            }
        }

        func startReadingText() {
            do {
                for text in contentText { try acceptText(text) }
                textProviders = providers.compactMap { provider in
                    if pasteOnly, let exact = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .plainText) == true }) {
                        return (provider, exact)
                    }
                    return SharedBrowserInput.plainTextType(for: provider).map { (provider, $0) }
                }
                readNextText()
            } catch { finish(.failure(error)) }
        }

        func acceptText(_ text: String) throws {
            do {
                guard let url = try SharedBrowserInput.link(inSharedText: text, allowGeneralWebLinks: pasteOnly) else { return }
                if let previous = sharedURL, previous != url { throw InputError.tooManyItems }
                sharedURL = url
            } catch InputError.noLink {
                // An optional caption may have no supported post link.
            }
        }

        func readNextText() {
            guard !finished else { return }
            guard textIndex < textProviders.count else {
                if let sharedURL { finish(.success(.link(sharedURL))) }
                else if pasteOnly {
                    urlProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.url.identifier) }
                    readNextURL()
                }
                else { startReadingImage() }
                return
            }
            let (provider, type) = textProviders[textIndex]
            textIndex += 1
            provider.loadItem(forTypeIdentifier: type, options: nil) { [weak self] item, error in
                Task { @MainActor [weak self] in
                    guard let self, !self.finished else { return }
                    guard error == nil else { self.readNextText(); return }
                    do {
                        if let text = try SharedBrowserInput.text(from: item, isPaste: self.pasteOnly) {
                            try self.acceptText(text)
                        }
                        self.readNextText()
                    } catch { self.finish(.failure(error)) }
                }
            }
        }

        func readNextURL() {
            guard !finished else { return }
            guard urlIndex < urlProviders.count else {
                if let sharedURL { finish(.success(.link(sharedURL))) }
                else if pasteOnly { finish(.failure(InputError.noLink)) }
                else { startReadingText() }
                return
            }
            let provider = urlProviders[urlIndex]
            urlIndex += 1
            provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { [weak self] item, error in
                Task { @MainActor [weak self] in
                    guard let self, !self.finished else { return }
                    guard error == nil else { self.readNextURL(); return }
                    let text: String?
                    if let url = item as? URL { text = url.absoluteString }
                    else if let value = item as? String { text = value }
                    else if let data = item as? Data, data.count <= 8_192 { text = String(data: data, encoding: .utf8) }
                    else { text = nil }
                    do {
                        if self.pasteOnly {
                            if let text { try self.acceptText(text) }
                            self.readNextURL()
                            return
                        }
                        guard let text, let url = try? SharedLinkDiscovery.sharedURL(from: text) else {
                            self.readNextURL()
                            return
                        }
                        if let previous = self.sharedURL, previous != url { throw InputError.tooManyItems }
                        self.sharedURL = url
                        self.readNextURL()
                    } catch { self.finish(.failure(error)) }
                }
            }
        }

        func cancel() { finish(.failure(CancellationError())) }

        func finish(_ value: Result<Value, Error>) {
            guard !finished else { return }
            finished = true
            timer?.cancel()
            timer = nil
            let pending = continuation
            continuation = nil
            pending?.resume(with: value)
        }
    }
}
