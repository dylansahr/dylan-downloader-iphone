import CoreTransferable
import Foundation
import UniformTypeIdentifiers

final class LocalGIFVideo: Transferable {
    let file: URL
    let directory: URL

    enum ImportError: LocalizedError {
        case unreadableVideo

        var errorDescription: String? { "Kimiko couldn’t read the selected video." }
    }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            try LocalGIFVideo(copying: received.file, fromPhotos: true)
        }
    }

    init(copying source: URL, fromPhotos: Bool = false) throws {
        try Task.checkCancellation()
        let suffix = source.pathExtension.lowercased()
        let format = fromPhotos && suffix.isEmpty ? "mov" : suffix
        guard source.isFileURL, XGIFConverter.movieExtensions.contains(format) else {
            throw XGIFConverter.ConversionError.notMovie
        }
        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true, (values.fileSize ?? 0) > 0 else {
            throw ImportError.unreadableVideo
        }
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent("KimikoVideoGIF-" + UUID().uuidString, isDirectory: true)
        let file = directory.appendingPathComponent(source.deletingPathExtension().lastPathComponent)
            .appendingPathExtension(format)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            try manager.copyItem(at: source, to: file)
            try Task.checkCancellation()
        } catch {
            try? manager.removeItem(at: directory)
            throw error
        }
        self.file = file
        self.directory = directory
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    static func importFromFiles(_ url: URL) async throws -> LocalGIFVideo {
        try Task.checkCancellation()
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var imported: Result<LocalGIFVideo, Error>?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { readableURL in
            imported = Result { try LocalGIFVideo(copying: readableURL) }
        }
        try Task.checkCancellation()
        if let coordinationError { throw coordinationError }
        guard let imported else { throw ImportError.unreadableVideo }
        return try imported.get()
    }
}

struct LocalGIFOutput: Transferable {
    let result: XGIFConverter.Result
    fileprivate let source: LocalGIFVideo

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .gif) { output in
            SentTransferredFile(output.result.fileURL)
        }
    }

    @discardableResult
    func saveToPhotos() async throws -> String { try await PhotoLibrarySaver.save(result.fileURL) }
}

enum LocalGIFBatch {
    struct Input: Sendable {
        let title: String
        let load: @Sendable () async throws -> LocalGIFVideo
    }

    @MainActor
    static func convert(_ inputs: [Input], update: @escaping @Sendable (Int, DownloadDiagnostics.Update) -> Void = { _, _ in },
                        finished: (Int, Result<LocalGIFOutput, Error>) -> Void) async {
        let width = min(2, inputs.count, ProcessInfo.processInfo.activeProcessorCount)
        guard width > 0 else { return }
        let slots = EncodingSlots(capacity: width)

        await withTaskGroup(of: (Int, Result<LocalGIFOutput, Error>).self) { group in
            for index in 0..<width {
                group.addTask { await convertItem(inputs[index], at: index, count: inputs.count, slots: slots, update: update) }
            }
            var next = width
            while let (index, result) = await group.next() {
                finished(index, result)
                if next < inputs.count, !Task.isCancelled {
                    let index = next
                    group.addTask { await convertItem(inputs[index], at: index, count: inputs.count, slots: slots, update: update) }
                    next += 1
                }
            }
        }
    }

    private static func convertItem(_ input: Input, at index: Int, count: Int, slots: EncodingSlots,
                                    update: @escaping @Sendable (Int, DownloadDiagnostics.Update) -> Void)
        async -> (Int, Result<LocalGIFOutput, Error>) {
        let report: @Sendable (DownloadDiagnostics.Update) -> Void = { update(index, $0) }
        do {
            try Task.checkCancellation()
            report(.step("Importing video"))
            let source = try await input.load()
            try Task.checkCancellation()
            report(.step("Reading video size and duration"))
            let movie = try await XGIFConverter.Movie(source.file)
            let original = DownloadDiskStore.safeFilename(source.file.deletingPathExtension().lastPathComponent + ".gif")
            let filename = count > 1 ? DownloadDiskStore.safeFilename("\(index + 1) - " + original) : original
            report(.step("Waiting for a GIF conversion slot"))
            let result = try await slots.encode(movie, into: source.directory, filename: filename, update: report)
            try? FileManager.default.removeItem(at: source.file)
            return (index, .success(LocalGIFOutput(result: result, source: source)))
        } catch {
            return (index, .failure(error))
        }
    }

    private actor EncodingSlots {
        private let capacity: Int
        private var available: Int
        private var waiting: [(weight: Int, continuation: CheckedContinuation<Void, Never>)] = []

        init(capacity: Int) {
            self.capacity = capacity
            available = capacity
        }

        func encode(_ movie: XGIFConverter.Movie, into directory: URL, filename: String,
                    update: @escaping @Sendable (DownloadDiagnostics.Update) -> Void) async throws -> XGIFConverter.Result {
            try Task.checkCancellation()
            // Larger movies get the whole decoder budget. Selecting them in a
            // batch doesn't create extra decoders or change their output size.
            let weight = movie.isSmall ? 1 : capacity
            if available >= weight, waiting.isEmpty { available -= weight }
            else {
                await withCheckedContinuation { waiting.append((weight, $0)) }
            }
            defer { release(weight) }
            try Task.checkCancellation()
            return try await XGIFConverter.convert(movie, into: directory, throttleProgress: true, filename: filename,
                                                   diagnostic: update, progress: { update(.frames($0, $1)) })
        }

        private func release(_ weight: Int) {
            available += weight
            while let first = waiting.first, available >= first.weight {
                available -= waiting.removeFirst().weight
                first.continuation.resume()
            }
        }
    }
}
