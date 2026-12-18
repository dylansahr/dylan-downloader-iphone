import Foundation

/// A bounded history shared by the app and its Share extension. Write each
/// event independently so a process exit or another writer cannot lose a log.
final class DiagnosticsJournal: @unchecked Sendable {
    enum Source: String, Codable, Sendable {
        case app = "App"
        case share = "Share extension"
    }

    enum Kind: String, Codable, Sendable {
        case activity = "Activity"
        case openedShare = "Opened Share"
        case finishedShare = "Finished Share"
        case stage = "Stage"
        case transfer = "Transfer"
        case timing = "Network timing"
        case failure = "Error"
        case system = "iOS"
    }

    struct Entry: Codable, Sendable {
        let date: Date
        let source: Source
        let kind: Kind
        let message: String
        let operation: UUID?
        let shareRequest: UUID?
        let elapsedMilliseconds: Int?
    }

    static let maximumEntries = 320
    private static let maximumEntryBytes = 4_096
    private let directory: URL
    private let includesShare: Bool
    private let fileManager = FileManager.default
    private let writeLock = NSLock()
    private var writesSinceTrim = 0

    init(directory: URL, includesShare: Bool = false) throws {
        self.directory = directory
        self.includesShare = includesShare
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        #if os(iOS)
        var folder = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        #endif
    }

    private static let source: Source = Bundle.main.bundleURL.pathExtension == "appex" ? .share : .app

    private static let installed: DiagnosticsJournal? = {
        #if os(iOS) && !SWIFT_PACKAGE
        if let inbox = ShareDownloadInbox.installed() {
            let base = inbox.directory.deletingLastPathComponent()
            if let journal = try? DiagnosticsJournal(
                directory: base.appendingPathComponent("KimikoDiagnostics", isDirectory: true),
                includesShare: true
            ) { return journal }
        }
        guard source == .app, let folder = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first else { return nil }
        return try? DiagnosticsJournal(directory: folder.appendingPathComponent("KimikoDiagnostics", isDirectory: true))
        #else
        return nil
        #endif
    }()

    /// Messages are app-defined stage labels, timing summaries and error codes.
    /// Do not pass source URLs, post text, headers or error userInfo here.
    static func record(_ kind: Kind, _ message: String, operation: UUID? = nil,
                       shareRequest: UUID? = nil, elapsedMilliseconds: Int? = nil) {
        installed?.append(Entry(date: Date(), source: source, kind: kind, message: message,
                                operation: operation, shareRequest: shareRequest,
                                elapsedMilliseconds: elapsedMilliseconds))
    }

    func append(_ entry: Entry) {
        let microseconds = Int64(entry.date.timeIntervalSince1970 * 1_000_000)
        let name = String(format: "%020lld", microseconds) + "-" + UUID().uuidString + ".json"
        let file = directory.appendingPathComponent(name)
        guard let data = try? JSONEncoder().encode(entry), data.count <= Self.maximumEntryBytes else { return }
        do {
            #if os(iOS)
            try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            #else
            try data.write(to: file, options: .atomic)
            #endif
        } catch {
            // Diagnostic storage failure must never interrupt the download.
            return
        }
        let shouldTrim = writeLock.withLock {
            writesSinceTrim = (writesSinceTrim + 1) % 24
            return writesSinceTrim == 1
        }
        if shouldTrim {
            DispatchQueue.global(qos: .utility).async { [weak self] in self?.trim() }
        }
    }

    func recentEntries() -> [Entry] {
        guard let files = try? eventFiles() else { return [] }
        return files.suffix(Self.maximumEntries).compactMap { file in
            guard let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                  info.isRegularFile == true, info.isSymbolicLink != true,
                  let size = info.fileSize, size <= Self.maximumEntryBytes,
                  let data = try? Data(contentsOf: file) else { return nil }
            return try? JSONDecoder().decode(Entry.self, from: data)
        }
    }

    private func eventFiles() throws -> [URL] {
        let files = try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                        options: .skipsHiddenFiles)
        return files.filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func trim() {
        guard let files = try? eventFiles() else { return }
        for file in files.dropLast(Self.maximumEntries) {
            try? fileManager.removeItem(at: file)
        }
    }

    func clearHistory() throws {
        // Keep the shared directory available for new app and Share events.
        for file in try eventFiles() {
            do {
                try fileManager.removeItem(at: file)
            } catch let error as CocoaError where error.code == .fileNoSuchFile {
                // Either process may have trimmed this entry already.
            }
        }
    }

    static func clearInstalledHistory() -> Bool {
        guard let installed else { return false }
        do {
            try installed.clearHistory()
            return true
        } catch {
            return false
        }
    }

    static func installedReport() -> String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Unknown"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "Unknown"
        let header = "Kimiko’s Downloader \(version) (\(build))\n\(ProcessInfo.processInfo.operatingSystemVersionString)"
        guard let installed else { return header + "\n\nDiagnostic storage unavailable" }
        return header + "\n\n" + installed.report()
    }

    func report() -> String {
        let entries = recentEntries()
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = .current
        var lines = [
            "Report time: " + formatter.string(from: Date()),
            includesShare ? "Recording app and Share activity" : "Recording app activity in local storage",
            "Recent events: \(entries.count)"
        ]
        let latestShare = entries.last(where: { $0.kind == .openedShare })
        if let request = latestShare?.shareRequest {
            let shareEvents = entries.filter { $0.shareRequest == request }
            if let last = shareEvents.last {
                let outcome = shareEvents.last { $0.kind == .stage && ($0.message == "savedPhotos" || $0.message.hasSuffix(" failed")) }
                let saved = last.kind == .finishedShare && outcome?.message == "savedPhotos"
                lines.append("Latest Share request: " + (saved ? "Saved to Photos" : last.message))
            }
        }
        if let failure = entries.last(where: { $0.kind == .failure }) {
            let label = latestShare.map { failure.date < $0.date } == true ? "Earlier error" : "Latest error"
            let request = failure.shareRequest.map { " · Share \($0.uuidString.prefix(8))" } ?? ""
            lines.append("\(label): \(failure.message) · \(formatter.string(from: failure.date))\(request)")
        }
        if let systemEvent = entries.last(where: { $0.kind == .system }) {
            lines.append("Latest iOS event: \(systemEvent.message)")
        }
        lines.append("")
        var followingStage = [UUID: Int]()
        var stageDurations = [Int: Int]()
        for index in entries.indices.reversed() {
            let entry = entries[index]
            guard entry.kind == .stage, let task = entry.operation, let start = entry.elapsedMilliseconds else { continue }
            if let end = followingStage.updateValue(start, forKey: task), end >= start {
                stageDurations[index] = end - start
            }
        }
        for (index, entry) in entries.enumerated() {
            let request = entry.shareRequest.map { " · Share \($0.uuidString.prefix(8))" } ?? ""
            let operation = entry.operation.map { " · Task \($0.uuidString.prefix(8))" } ?? ""
            let elapsed = entry.elapsedMilliseconds.map { " · +\($0) ms" } ?? ""
            let duration = stageDurations[index].map { " · \($0) ms spent in this step" } ?? ""
            lines.append("\(formatter.string(from: entry.date)) · \(entry.source.rawValue)\(request)\(operation)\(elapsed)")
            lines.append("  \(entry.kind.rawValue) · \(entry.message)\(duration)")
        }
        return lines.joined(separator: "\n")
    }
}
