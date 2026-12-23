import SwiftUI
import UIKit
import UniformTypeIdentifiers

@MainActor
struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var downloads: DownloadStore
    @Environment(\.openURL) private var openURL
    @State private var selectedTab = MainTab.add
    @State private var sharedPostLink: URL?
    @ObservedObject private var diagnosticsShortcut = DiagnosticsShortcut.shared

    private enum MainTab: Hashable { case add, downloads, diagnostics }

    var body: some View {
        TabView(selection: $selectedTab) {
            NavigationStack {
                AddLinkView(openBrowser: openInBrowser, openDownloads: { selectedTab = .downloads },
                            sharedPostLink: $sharedPostLink)
            }
            .tabItem { Label("Add link", systemImage: "plus.circle") }
            .tag(MainTab.add)

            NavigationStack {
                DownloadListView { url in
                    openInBrowser(url)
                }
            }
            .tabItem { Label("Downloads", systemImage: "arrow.down.to.line") }
            .badge(downloads.activeDownloadCount)
            .tag(MainTab.downloads)

            NavigationStack { DiagnosticsView() }
                .tabItem { Label("Diagnostics", systemImage: "waveform.path.ecg") }
                .tag(MainTab.diagnostics)
        }
        .onAppear {
            downloads.resumePendingWork(recoverShareSessions: scenePhase == .active)
            takeSharedPostLink()
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                DiagnosticsJournal.record(.activity, "App became active")
                downloads.resumePendingWork(recoverShareSessions: true)
                takeSharedPostLink()
            case .background:
                DiagnosticsJournal.record(.activity, "App entered the background")
                downloads.schedulePendingProcessing()
            case .inactive: DiagnosticsJournal.record(.activity, "App became inactive")
            @unknown default: break
            }
        }
        .onChange(of: diagnosticsShortcut.isPending, initial: true) { _, pending in
            if pending {
                selectedTab = .diagnostics
                diagnosticsShortcut.didOpen()
            }
        }
        .tint(DDTheme.mint)
        .preferredColorScheme(.dark)
        .toolbarBackground(DDTheme.background, for: .tabBar)
        .toolbarBackground(.visible, for: .tabBar)
        .alert("Kimiko’s Downloader", isPresented: Binding(
            get: { downloads.notice != nil },
            set: { if !$0 { downloads.notice = nil } }
        )) {
            Button("OK", role: .cancel) { downloads.notice = nil }
        } message: {
            Text(downloads.notice ?? "")
        }
    }

    private func takeSharedPostLink() {
        guard let inbox = ShareDownloadInbox.installed(), let post = try? inbox.takePostLink() else { return }
        sharedPostLink = post
        selectedTab = .add
    }

    private func openInBrowser(_ url: URL?) {
        if let url, let safe = try? MediaDiscovery.validatedURL(url.absoluteString), safe.scheme == "https" {
            openURL(safe)
        }
    }
}

@MainActor
private struct LinkPasteControl: UIViewRepresentable {
    let enabled: Bool
    let onPaste: ([NSItemProvider]) -> Void

    func makeCoordinator() -> PasteTarget { PasteTarget(onPaste: onPaste) }

    func makeUIView(context: Context) -> UIPasteControl {
        let configuration = UIPasteControl.Configuration()
        configuration.baseBackgroundColor = UIColor(DDTheme.mint.opacity(0.6))
        configuration.baseForegroundColor = .white
        configuration.cornerStyle = .capsule
        configuration.displayMode = .iconAndLabel
        let control = UIPasteControl(configuration: configuration)
        control.target = context.coordinator
        control.accessibilityIdentifier = "MainPasteLink"
        return control
    }

    func updateUIView(_ control: UIPasteControl, context: Context) {
        context.coordinator.onPaste = onPaste
        control.isUserInteractionEnabled = enabled
    }

    final class PasteTarget: UIResponder {
        var onPaste: ([NSItemProvider]) -> Void

        init(onPaste: @escaping ([NSItemProvider]) -> Void) {
            self.onPaste = onPaste
            super.init()
            pasteConfiguration = UIPasteConfiguration(acceptableTypeIdentifiers: [
                UTType.url.identifier, UTType.plainText.identifier, UTType.text.identifier
            ])
        }

        override func paste(itemProviders: [NSItemProvider]) { onPaste(itemProviders) }
    }
}

@MainActor
private struct AddLinkView: View {
    @EnvironmentObject private var downloads: DownloadStore
    let openBrowser: (URL?) -> Void
    let openDownloads: () -> Void
    @Binding var sharedPostLink: URL?

    @State private var link = ""
    @State private var candidates: [MediaCandidate] = []
    @State private var selectedIDs: Set<String> = []
    @State private var inspectedURL: URL?
    @State private var errorMessage: String?
    @State private var isInspecting = false
    @State private var didInspect = false
    @State private var inspectionTask: Task<Void, Never>?
    @State private var inspectionGeneration = UUID()
    @State private var showSafariHelp = false
    @State private var showVideoGIF = false
    @State private var audioSheet: AudioSheetRequest?
    @State private var pasteTask: Task<Void, Never>?
    @State private var isPasting = false
    @State private var diagnosticStage = "Link lookup"
    @State private var lookupTimeline = DownloadDiagnostics.Timeline()
    @State private var recentJobIDs: Set<UUID> = []
    @FocusState private var linkFocused: Bool

    private struct AudioSheetRequest: Identifiable {
        let id = UUID()
        let track: URL?
    }

    private var selectedCandidates: [MediaCandidate] {
        candidates.filter { selectedIDs.contains($0.id) && $0.isDownloadable }
    }

    private var failedXPostURL: URL? {
        guard errorMessage != nil, let inspectedURL, XPostDiscovery.isPostURL(inspectedURL) else { return nil }
        return inspectedURL
    }

    private var failedReelURL: URL? {
        guard errorMessage != nil, let inspectedURL, MediaDiscovery.isInstagramReelURL(inspectedURL) else { return nil }
        return inspectedURL
    }

    private var isReelResult: Bool {
        if let inspectedURL, MediaDiscovery.isInstagramReelURL(inspectedURL) { return true }
        return candidates.contains { candidate in
            candidate.sourcePageURL.map { MediaDiscovery.isInstagramReelURL($0) } ?? false
        }
    }

    private var requiresVideoChoice: Bool {
        if isReelResult { return true }
        if let inspectedURL, MediaDiscovery.isSnapchatVideoURL(inspectedURL) { return true }
        return candidates.contains { candidate in
            candidate.sourcePageURL.map(MediaDiscovery.isSnapchatVideoURL) ?? false
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                linkForm
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { conversionButtons }
                        .fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 8) { conversionButtons }
                }
                if !recentJobIDs.isEmpty {
                    let jobs = downloads.items.filter { recentJobIDs.contains($0.id) }
                    if !jobs.isEmpty, jobs.allSatisfy({ $0.savedToPhotos == true }) {
                        Label("Saved to Photos", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(DDTheme.mint)
                    } else if jobs.contains(where: { $0.status == .failed || $0.status == .cancelled || ($0.status == .completed && $0.error != nil) }) {
                        DDNotice(message: "Couldn’t save. Open Downloads to retry.")
                    } else if jobs.contains(where: { $0.status == .queued || $0.status == .downloading }) {
                        let active = jobs.filter { $0.status == .queued || $0.status == .downloading }
                        Label(active.allSatisfy { downloads.canContinueInBackground($0) }
                              ? "You can switch apps during this download."
                              : "Keep Kimiko open while preparing this media.",
                              systemImage: "arrow.down.circle")
                            .font(.subheadline)
                        Button("View Downloads", action: openDownloads)
                            .buttonStyle(DDSecondaryButtonStyle())
                    } else if !jobs.isEmpty {
                        HStack { ProgressView(); Text("Saving to Photos…") }.font(.subheadline)
                    }
                }
                if let errorMessage {
                    DDNotice(message: errorMessage)
                    if failedXPostURL != nil {
                        Button { openBrowser(failedXPostURL) } label: {
                            Label("Open post in browser", systemImage: "globe")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(DDPrimaryButtonStyle())
                    } else if let postURL = failedReelURL {
                        Button { openBrowser(postURL) } label: {
                            Label("Open Reel in browser", systemImage: "globe")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(DDPrimaryButtonStyle())
                    }
                }

                if isInspecting {
                    DDPanel {
                        HStack(spacing: 14) {
                            ProgressView().tint(DDTheme.mint)
                            Text("Checking link…").font(.subheadline.weight(.semibold))
                            Spacer()
                            Button("Cancel") { cancelInspection() }
                                .font(.footnote.weight(.semibold))
                                .frame(minHeight: 44)
                        }
                    }
                } else if !candidates.isEmpty {
                    results
                } else if didInspect && errorMessage == nil {
                    noSources
                }
                if isInspecting || isPasting || didInspect || errorMessage != nil || diagnosticStage == "Paste" {
                    DisclosureGroup("Details") {
                        Button("Copy diagnostics") {
                            UIPasteboard.general.string = DownloadDiagnostics.report(candidate: selectedCandidates.first,
                                sourceURL: inspectedURL ?? (try? MediaDiscovery.inputURL(link)), stage: diagnosticStage,
                                status: isPasting ? "Reading the copied link" :
                                    (isInspecting ? "Checking this link" : (didInspect ? "Found \(candidates.count) choices" : nil)),
                                error: errorMessage, timeline: lookupTimeline,
                                operation: diagnosticStage == "Paste" ? "Read the copied link" : nil,
                                isActive: isInspecting || isPasting)
                        }
                    }
                }

            }
            .padding(20)
            .padding(.bottom, 22)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .background(DDTheme.background)
        .foregroundStyle(DDTheme.text)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if candidates.contains(where: \.isDownloadable) { downloadActions }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Kimiko’s Downloader")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(DDTheme.background, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showSafariHelp = true } label: {
                    Label("Save from another app", systemImage: "square.and.arrow.down")
                }
                .accessibilityLabel("How to share pictures and videos to Kimiko’s Downloader")
            }
        }
        .sheet(isPresented: $showSafariHelp) {
            SafariDownloadHelp(pageURL: inspectedURL ?? (try? MediaDiscovery.inputURL(link)))
        }
        .sheet(isPresented: $showVideoGIF) { VideoGIFSheet() }
        .sheet(item: $audioSheet) { request in AudioExportSheet(track: request.track) }
        .onChange(of: sharedPostLink, initial: true) { _, post in
            guard let post else { return }
            cancelInspection()
            pasteTask?.cancel()
            resetResults()
            link = post.absoluteString
            sharedPostLink = nil
        }
        .onChange(of: link) { oldValue, newValue in
            guard oldValue != newValue, !isInspecting else { return }
            resetResults()
        }
        .onDisappear { cancelInspection(); pasteTask?.cancel() }
    }

    @ViewBuilder private var conversionButtons: some View {
        Button { showVideoGIF = true } label: {
            Label("Video to GIF", systemImage: "film")
        }
        .buttonStyle(DDSecondaryButtonStyle())
        Button { audioSheet = AudioSheetRequest(track: nil) } label: {
            Label("Convert Audio from Files", systemImage: "waveform")
        }
        .buttonStyle(DDSecondaryButtonStyle())
    }

    private var linkForm: some View {
        DDPanel {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Label("Your link", systemImage: "link").font(.headline)
                    Spacer()
                    LinkPasteControl(enabled: !isInspecting && !isPasting, onPaste: pasteLink)
                        .fixedSize()
                        .submitScope()
                }
                TextField("https://…", text: $link, axis: .vertical)
                    .font(.body)
                    .lineLimit(2...4)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .focused($linkFocused)
                    .disabled(isInspecting || isPasting)
                    .padding(15)
                    .background(DDTheme.inset, in: RoundedRectangle(cornerRadius: 14))
                    .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(DDTheme.line) }
                    .accessibilityLabel("Media or webpage HTTPS link")
                    .accessibilityIdentifier("MainMediaLink")
                    .onSubmit { downloadLink() }
                if candidates.isEmpty {
                    Button(action: downloadLink) {
                        let isTrack = (try? MediaDiscovery.inputURL(link)).map(SoundCloudTrack.accepts) == true
                        Label(isTrack ? "Open SoundCloud Track" : "Find Media", systemImage: isTrack ? "waveform" : "magnifyingglass")
                    }
                    .buttonStyle(DDPrimaryButtonStyle())
                    .disabled(link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isInspecting || isPasting)
                    .accessibilityIdentifier("MainFindMedia")
                }

            }
        }
    }

    private var results: some View {
        VStack(alignment: .leading, spacing: 10) {
            CandidateSelectionList(candidates: candidates, selectedIDs: $selectedIDs)
            if requiresVideoChoice && selectedCandidates.isEmpty {
                Text("Choose the clip you want. The page may list more than one.")
                    .font(.caption)
                    .foregroundStyle(DDTheme.muted)
            }
        }
    }

    private var downloadActions: some View {
        let selected = selectedCandidates
        let allGIF = selected.allSatisfy(\.savesAsGIFByDefault)
        let allVideo = !selected.isEmpty && selected.allSatisfy(\.canConvertToGIF)
        let canChooseGIF = selected.contains(where: \.canConvertToGIF) && selected.allSatisfy(\.canSaveAsGIF)
        return VStack(spacing: 8) {
            DownloadSelectionButton(selection: selected, savesAsGIF: allGIF) { queueCandidates(selected) }
            if !selected.isEmpty, selected.allSatisfy(\.canSaveWithXPostDetails) {
                Button("Save with Post Details") { queueCandidates(selected, includeXPostDetails: true) }
                    .buttonStyle(DDSecondaryButtonStyle())
                    .accessibilityHint("Creates a photo or video with the X post details when Kimiko is open.")
            }
            if !selected.isEmpty, selected.allSatisfy(\.canSaveWithInstagramMusic) {
                Button("Save with Music") { queueCandidates(selected.compactMap(\.instagramMusicVideo)) }
                    .buttonStyle(DDSecondaryButtonStyle())
                    .accessibilityHint("Creates a video from each selected photo and the Instagram soundtrack.")
            }
            if canChooseGIF || allVideo {
                HStack(spacing: 8) {
                    if canChooseGIF {
                        Button(allGIF ? (allVideo ? "Video" : "Save originals") : "GIF") {
                            queueCandidates(selected, asGIF: !allGIF)
                        }.buttonStyle(DDSecondaryButtonStyle())
                    }
                    if allVideo {
                        Button("Video + GIF") { queueCandidates(selected, asGIF: true, withOriginalVideo: true) }
                            .buttonStyle(DDSecondaryButtonStyle())
                    }
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity)
        .background(DDTheme.background)
    }

    private var noSources: some View {
        DDPanel {
            DDInfoNote(
                icon: "doc.text.magnifyingglass",
                title: isReelResult ? "No downloadable Reel video found" : "No downloadable file found",
                message: isReelResult
                    ? InstagramReelDiscoveryError.noVideo.localizedDescription
                    : "Share the individual video, picture or post link to Kimiko’s Downloader."
            )
        }
    }

    private func downloadLink() {
        guard !isInspecting, !isPasting else { return }
        diagnosticStage = "Link lookup"
        lookupTimeline = DownloadDiagnostics.Timeline()
        lookupTimeline.record("Checking the link")
        let url: URL
        do { url = try MediaDiscovery.inputURL(link) }
        catch {
            errorMessage = error.localizedDescription
            lookupTimeline.recordFailure(error)
            return
        }
        linkFocused = false
        if SoundCloudTrack.accepts(url) {
            resetResults()
            audioSheet = AudioSheetRequest(track: url)
            return
        }
        inspectionTask?.cancel()
        errorMessage = nil
        candidates = []
        selectedIDs = []
        inspectedURL = url
        didInspect = false
        isInspecting = true
        lookupTimeline.identifyPost(url)
        let generation = UUID()
        let submittedLink = link
        inspectionGeneration = generation
        inspectionTask = Task { @MainActor in
            defer {
                if inspectionGeneration == generation {
                    isInspecting = false
                    inspectionTask = nil
                }
            }
            do {
                lookupTimeline.record("Requesting the page and looking for downloadable files")
                let found = try await MediaDiscovery.inspect(url)
                guard !Task.isCancelled, inspectionGeneration == generation,
                      inspectedURL == url, link == submittedLink else { return }
                candidates = MediaCandidate.selectableAssets(in: MediaQuality.orderedCandidates(found))
                // Reel/Snapchat pages can include other videos. Keep these
                // choices unselected because filtering does not prove ownership.
                if !requiresVideoChoice, let first = found.first(where: { $0.isDownloadable }) { selectedIDs = [first.id] }
                let downloadable = candidates.filter(\.isDownloadable).count
                lookupTimeline.record("Found \(candidates.count) choices, \(downloadable) downloadable")
                didInspect = true
            } catch {
                guard !Task.isCancelled, inspectionGeneration == generation,
                      inspectedURL == url, link == submittedLink else { return }
                if let failure = error as? XPostLookupFailure { inspectedURL = failure.pageURL }
                errorMessage = error.localizedDescription
                lookupTimeline.recordFailure(error)
            }
        }
    }

    private func pasteLink(_ providers: [NSItemProvider]) {
        guard !isInspecting, !isPasting else { return }
        let previousLink = link
        isPasting = true
        diagnosticStage = "Paste"
        errorMessage = nil
        linkFocused = false
        lookupTimeline = DownloadDiagnostics.Timeline()
        lookupTimeline.record("Reading the copied link")
        lookupTimeline.record("iOS supplied \(providers.count) paste item(s)")
        pasteTask = Task { @MainActor in
            defer { isPasting = false; pasteTask = nil }
            do {
                let url: URL
                do {
                    url = try await SharedBrowserInput.pastedLink(from: providers, timeout: 4)
                } catch let issue as SharedBrowserInput.InputError where issue == .noLink || issue == .timedOut {
                    guard !Task.isCancelled, link == previousLink else { return }
                    // Some apps supply an item provider iOS accepts but cannot
                    // decode into a link. Read only URL/text on this explicit tap.
                    lookupTimeline.record(issue == .timedOut
                        ? "The iOS paste item timed out. Trying the copied text and URL types"
                        : "Trying the copied text and URL types")
                    let board = UIPasteboard.general
                    do { url = try SharedBrowserInput.pastedLink(in: board.hasStrings ? board.strings ?? [] : []) }
                    catch SharedBrowserInput.InputError.noLink {
                        do { url = try SharedBrowserInput.pastedLink(in: board.hasURLs ? board.urls?.map(\.absoluteString) ?? [] : []) }
                        catch SharedBrowserInput.InputError.noLink { throw issue }
                    }
                }
                guard !Task.isCancelled, link == previousLink else { return }
                resetResults()
                link = url.absoluteString
                lookupTimeline.record("Filled the link field")
            } catch {
                guard !Task.isCancelled, link == previousLink else { return }
                switch error as? SharedBrowserInput.InputError {
                case .tooManyItems: errorMessage = "The copied item contains more than one link. Copy the track or post link on its own."
                case .timedOut: errorMessage = "The copied item took too long to open. Copy the link again and retry Paste."
                case .textTooLarge: errorMessage = "The copied text is too large. Use Copy Link in the source app."
                default: errorMessage = "Kimiko couldn’t read a web link from the copied item. Use Copy Link in the source app."
                }
                lookupTimeline.recordFailure(error)
            }
        }
    }

    private func cancelInspection() {
        inspectionGeneration = UUID()
        inspectionTask?.cancel()
        inspectionTask = nil
        isInspecting = false
    }

    private func resetResults() {
        candidates = []
        selectedIDs = []
        inspectedURL = nil
        errorMessage = nil
        didInspect = false
    }

    private func queueCandidates(_ chosen: [MediaCandidate], asGIF: Bool? = nil, withOriginalVideo: Bool = false,
                                 includeXPostDetails: Bool = false) {
        guard !chosen.isEmpty else { return }
        cancelInspection()
        let previousIDs = Set(downloads.items.map(\.id))
        downloads.enqueue(chosen, asGIF: asGIF, withOriginalVideo: withOriginalVideo, includeXPostDetails: includeXPostDetails)
        // Keep the link and choices if the queue refused every file. Its
        // existing notice explains a duplicate, storage error or queue limit.
        guard downloads.items.contains(where: {
            !previousIDs.contains($0.id) && ($0.status == .queued || $0.status == .downloading)
        }) else { return }
        link = ""
        resetResults()
        recentJobIDs = Set(downloads.items.filter { !previousIDs.contains($0.id) }.map(\.id))
    }
}
