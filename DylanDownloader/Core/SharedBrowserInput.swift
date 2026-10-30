import Foundation
import UniformTypeIdentifiers

/// Reads only the attachments explicitly handed to this action. A browser
/// page payload takes precedence; a URL share never implies a shared login.
@MainActor
enum SharedBrowserInput {
    enum Value {
        case page(PageMediaResult)
        case link(URL)
    }

    enum InputError: LocalizedError, Equatable {
        case noLink, tooManyItems, invalidPage, timedOut

        var errorDescription: String? {
            switch self {
            case .noLink:
                return "Open one video or post in your browser, tap Share, then choose Dylan’s Kimiko plushie icon in the app row."
            case .tooManyItems:
                return "Share one page or file at a time so Dylan can find the right download."
            case .invalidPage:
                return "The browser could not share this page’s media. Return to the page, let it finish loading, and share it again."
            case .timedOut:
                return "The browser took too long to share this page. Close this window and share the page again."
            }
        }
    }

    static func load(items: [NSExtensionItem], timeout: TimeInterval = 12) async throws -> Value {
        guard items.count <= 8 else { throw InputError.tooManyItems }
        let providers = items.flatMap { $0.attachments ?? [] }
        guard providers.count <= 16 else { throw InputError.tooManyItems }
        let reader = Reader(providers: providers, timeout: timeout)
        return try await withTaskCancellationHandler(operation: {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { reader.start($0) }
        }, onCancel: {
            Task { @MainActor in reader.cancel() }
        })
    }

    @MainActor
    private final class Reader {
        let providers: [NSItemProvider]
        let timeout: TimeInterval
        var continuation: CheckedContinuation<Value, Error>?
        var timer: Task<Void, Never>?
        var finished = false
        var urlProviders: [NSItemProvider] = []
        var urlIndex = 0
        var sharedURL: URL?

        init(providers: [NSItemProvider], timeout: TimeInterval) {
            self.providers = providers
            self.timeout = max(0.01, min(timeout, 30))
        }

        func start(_ continuation: CheckedContinuation<Value, Error>) {
            guard !finished else { continuation.resume(throwing: CancellationError()); return }
            self.continuation = continuation
            timer = Task { [weak self, timeout] in
                do { try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000)) }
                catch { return }
                self?.finish(.failure(InputError.timedOut))
            }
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
            urlProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.url.identifier) }
            guard !urlProviders.isEmpty else { finish(.failure(InputError.noLink)); return }
            readNextURL()
        }

        func readNextURL() {
            guard !finished else { return }
            guard urlIndex < urlProviders.count else {
                if let sharedURL { finish(.success(.link(sharedURL))) }
                else { finish(.failure(InputError.noLink)) }
                return
            }
            let provider = urlProviders[urlIndex]
            urlIndex += 1
            provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { [weak self] item, error in
                Task { @MainActor [weak self] in
                    guard let self, !self.finished else { return }
                    guard error == nil else { self.finish(.failure(InputError.noLink)); return }
                    let text: String?
                    if let url = item as? URL { text = url.absoluteString }
                    else if let value = item as? String { text = value }
                    else if let data = item as? Data, data.count <= 8_192 { text = String(data: data, encoding: .utf8) }
                    else { text = nil }
                    do {
                        guard let text else { throw InputError.noLink }
                        let url = try SharedLinkDiscovery.sharedURL(from: text)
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
