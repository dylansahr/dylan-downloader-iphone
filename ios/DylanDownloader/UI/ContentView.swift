import SwiftUI
import UIKit
import UniformTypeIdentifiers

@MainActor
struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var downloads: DownloadStore
    @State private var safariPage: SafariPage?
    @State private var selectedTab = MainTab.add

    private enum MainTab: Hashable { case add, browser, downloads }

    private var activeCount: Int {
        downloads.items.filter { $0.status == .queued || $0.status == .downloading }.count
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            NavigationStack {
                AddLinkView { url in
                    openSafari(url)
                } onQueued: {
                    selectedTab = .downloads
                }
            }
            .tabItem { Label("Add link", systemImage: "plus.circle") }
            .tag(MainTab.add)

            NavigationStack {
                SafariLaunchView { openSafari($0) }
            }
            .tabItem { Label("Safari", systemImage: "safari") }
            .tag(MainTab.browser)

            NavigationStack {
                DownloadListView { url in
                    openSafari(url)
                }
            }
            .tabItem { Label("Downloads", systemImage: "arrow.down.to.line") }
            .badge(activeCount)
            .tag(MainTab.downloads)
        }
        .sheet(item: $safariPage) { SafariBrowserPage(url: $0.url).ignoresSafeArea() }
        .onAppear { downloads.resumePhotosSaves() }
        .onChange(of: scenePhase) { _, phase in if phase == .active { downloads.resumePhotosSaves() } }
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
    private func openSafari(_ url: URL?) {
        if let url, let safe = try? MediaDiscovery.validatedURL(url.absoluteString), safe.scheme == "https" {
            safariPage = SafariPage(url: safe)
        } else { selectedTab = .browser }
    }
}

@MainActor
private struct AddLinkView: View {
    @EnvironmentObject private var downloads: DownloadStore
    let openBrowser: (URL?) -> Void
    let onQueued: () -> Void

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
    @FocusState private var linkFocused: Bool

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
            VStack(alignment: .leading, spacing: 26) {
                heading
                linkForm
                if let errorMessage {
                    DDNotice(message: "Couldn’t find a downloadable source.")
                    DisclosureGroup("Details") {
                        Text(errorMessage).font(.footnote)
                        Button("Copy diagnostics") { UIPasteboard.general.string = DownloadDiagnostics.report(candidate: candidates.first, sourceURL: inspectedURL, stage: "lookup", error: errorMessage) }
                    }
                    if failedXPostURL != nil {
                        Button { openBrowser(failedXPostURL) } label: {
                            Label("Open post in Safari", systemImage: "safari")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(DDPrimaryButtonStyle())
                        Text("Open the post in Safari, let its media load, then use Share → Kimiko’s Downloader.")
                            .font(.footnote)
                            .foregroundStyle(DDTheme.muted)
                    } else if let postURL = failedReelURL {
                        Button { openBrowser(postURL) } label: {
                            Label("Open Reel in Safari", systemImage: "globe")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(DDPrimaryButtonStyle())
                    }
                }

                if isInspecting {
                    DDPanel {
                        HStack(spacing: 14) {
                            ProgressView().tint(DDTheme.mint)
                            VStack(alignment: .leading, spacing: 5) {
                                Text("Finding your download…").font(.subheadline.weight(.semibold))
                                Text("Checking the link you supplied.").font(.footnote).foregroundStyle(DDTheme.muted)
                            }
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

                if candidates.isEmpty && !isInspecting && failedXPostURL == nil && failedReelURL == nil {
                    browserButton
                }

                Text("Original quality is saved to Photos. Videos also offer an optional GIF conversion. If X’s public lookup fails, Kimiko sends the public post ID to FxEmbed for another lookup; no account login is shared.")
                    .font(.footnote)
                    .foregroundStyle(DDTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 3)
            }
            .padding(20)
            .padding(.bottom, 22)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .background(DDTheme.background)
        .foregroundStyle(DDTheme.text)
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
                .accessibilityLabel("How to share to Kimiko’s Downloader from X, YouTube, Chrome or Safari")
            }
        }
        .sheet(isPresented: $showSafariHelp) {
            SafariDownloadHelp(pageURL: inspectedURL ?? (try? MediaDiscovery.inputURL(link)))
        }
        .onChange(of: link) { oldValue, newValue in
            guard oldValue != newValue, !isInspecting else { return }
            resetResults()
        }
        .onDisappear { cancelInspection() }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 7) {
                Circle().fill(DDTheme.mint).frame(width: 6, height: 6)
                Text("ON YOUR IPHONE")
                    .font(.caption2.weight(.bold))
                    .tracking(2)
                    .foregroundStyle(DDTheme.mint)
            }
            Text("Save to Photos.")
                .font(.system(.largeTitle, design: .rounded, weight: .bold))
                .minimumScaleFactor(0.75)
            Text("Paste a link or share a video to Kimiko’s Downloader. Choose the media and save its original quality to Photos.")
                .font(.subheadline)
                .foregroundStyle(DDTheme.muted)
                .lineSpacing(4)
        }
        .padding(.top, 8)
    }

    private var linkForm: some View {
        DDPanel {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Label("Your link", systemImage: "link").font(.headline)
                    Spacer()
                    Button {
                        if let value = LinkPasteboard.read(.general) {
                            link = value
                            errorMessage = nil
                        } else {
                            errorMessage = "No link was available to paste. Copy the link again and allow pasting if iOS asks. You can also paste directly into the link field."
                        }
                    } label: {
                        Label("Paste", systemImage: "doc.on.clipboard")
                    }
                    .accessibilityIdentifier("MainPasteLink")
                    .buttonBorderShape(.capsule)
                    .labelStyle(.titleAndIcon)
                    .disabled(isInspecting)
                }
                TextField("https://…", text: $link, axis: .vertical)
                    .font(.body)
                    .lineLimit(2...4)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .focused($linkFocused)
                    .disabled(isInspecting)
                    .padding(15)
                    .background(DDTheme.inset, in: RoundedRectangle(cornerRadius: 14))
                    .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(DDTheme.line) }
                    .accessibilityLabel("Media or webpage HTTPS link")
                    .onSubmit { downloadLink() }
                if candidates.isEmpty {
                    Button(action: downloadLink) {
                        Label("Save to Photos", systemImage: "arrow.down.to.line")
                    }
                    .buttonStyle(DDPrimaryButtonStyle())
                    .disabled(link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isInspecting)
                }
                Text("If there’s a choice, pick a file. In X, YouTube, Chrome or Safari, you can also open Share and choose the Kimiko icon.")
                    .font(.caption)
                    .foregroundStyle(DDTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var results: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let inspectedURL {
                Label("From \(inspectedURL.host ?? "your link")", systemImage: "link")
                    .font(.caption)
                    .foregroundStyle(DDTheme.muted)
            }
            CandidateSelectionList(candidates: candidates, selectedIDs: $selectedIDs)
            if isReelResult {
                DDInfoNote(
                    icon: "play.rectangle",
                    title: candidates.contains(where: { $0.kind == .video }) ? "Choose your Reel video" : "Unsupported playback stream",
                    message: candidates.contains(where: { $0.kind == .video })
                        ? "Video sources on this page may include other videos. Check your choice before downloading."
                        : "The page exposed only a playback stream. This version cannot save it as a Reel video."
                )
            }
            if candidates.contains(where: { $0.canConvertToGIF }) {
                DDInfoNote(
                    icon: "play.rectangle",
                    title: "Video original or converted GIF",
                    message: "Save the original for unchanged quality. GIF conversion keeps the source dimensions and frames within supported size and timing limits, changes colors and timing, and removes audio. Long conversions need free storage; keep this screen open."
                )
            }
            Button {
                queueCandidates(selectedCandidates)
            } label: {
                Label(selectedCandidates.isEmpty ? "Choose a file above" : (selectedCandidates.count == 1 ? "Save to Photos" : "Save \(selectedCandidates.count) to Photos"), systemImage: "arrow.down.to.line")
            }
            .buttonStyle(DDPrimaryButtonStyle())
            .disabled(selectedCandidates.isEmpty)
            if !selectedCandidates.isEmpty, selectedCandidates.allSatisfy({ $0.coverCandidate != nil }) {
                Button("Save video + cover") {
                    var seen: Set<String> = []
                    let assets = selectedCandidates.flatMap { [$0] + ($0.coverCandidate.map { [$0] } ?? []) }
                        .filter { seen.insert($0.id).inserted }
                    queueCandidates(assets)
                }
                .buttonStyle(DDSecondaryButtonStyle())
                Text("Saves the site's offered cover image as a separate photo.").font(.caption).foregroundStyle(DDTheme.muted)
            }
            if selectedCandidates.count == 1, selectedCandidates.first?.canConvertToGIF == true {
                Button("Save video + GIF") { queueCandidates(selectedCandidates, asGIF: true, withOriginalVideo: true) }
                    .buttonStyle(DDSecondaryButtonStyle())
                Button("Save as animated GIF") { queueCandidates(selectedCandidates, asGIF: true) }
                    .buttonStyle(DDSecondaryButtonStyle())
                Text("GIF conversion reduces color depth and rounds frame timing.").font(.caption).foregroundStyle(DDTheme.muted)
            }
            Button {
                openBrowser(inspectedURL)
            } label: {
                Label(isReelResult ? "Open Reel in Safari" : "Open this page in Safari", systemImage: "globe")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(DDSecondaryButtonStyle())
        }
    }

    private var noSources: some View {
        DDPanel {
            DDInfoNote(
                icon: "doc.text.magnifyingglass",
                title: isReelResult ? "No downloadable Reel video found" : "No downloadable file found",
                message: isReelResult
                    ? InstagramReelDiscoveryError.noVideo.localizedDescription
                    : "Open the page in Safari, let its media load, then use Share → Kimiko’s Downloader."
            )
        }
    }

    private var browserButton: some View {
        Button {
            if link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                openBrowser(nil)
            } else {
                do { openBrowser(try MediaDiscovery.inputURL(link)) }
                catch { errorMessage = error.localizedDescription }
            }
        } label: {
            Label("Open Safari", systemImage: "safari")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(DDSecondaryButtonStyle())
    }

    private func downloadLink() {
        guard !isInspecting else { return }
        linkFocused = false
        let url: URL
        do { url = try MediaDiscovery.inputURL(link) }
        catch {
            errorMessage = error.localizedDescription
            return
        }
        inspectionTask?.cancel()
        errorMessage = nil
        candidates = []
        selectedIDs = []
        inspectedURL = url
        didInspect = false
        isInspecting = true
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
                let found = try await MediaDiscovery.inspect(url)
                guard !Task.isCancelled, inspectionGeneration == generation,
                      inspectedURL == url, link == submittedLink else { return }
                candidates = MediaQuality.orderedCandidates(found)
                // Reel/Snapchat pages can include other videos. Keep these
                // choices unselected because filtering does not prove ownership.
                if !requiresVideoChoice, let first = found.first(where: { $0.isDownloadable }) { selectedIDs = [first.id] }
                didInspect = true
                if let single = MediaDiscovery.automaticDownloadCandidate(in: found, requestedURL: url) {
                    queueCandidates([single])
                }
            } catch {
                guard !Task.isCancelled, inspectionGeneration == generation,
                      inspectedURL == url, link == submittedLink else { return }
                errorMessage = error.localizedDescription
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

    private func queueCandidates(_ chosen: [MediaCandidate], asGIF: Bool = false, withOriginalVideo: Bool = false) {
        guard !chosen.isEmpty else { return }
        cancelInspection()
        let previousIDs = Set(downloads.items.map(\.id))
        for candidate in chosen { downloads.enqueue(candidate, asGIF: asGIF, withOriginalVideo: withOriginalVideo) }
        // Keep the link and choices if the queue refused every file. Its
        // existing notice explains a duplicate, storage error or queue limit.
        guard downloads.items.contains(where: {
            !previousIDs.contains($0.id) && ($0.status == .queued || $0.status == .downloading)
        }) else { return }
        link = ""
        resetResults()
        onQueued()
    }
}


/// Read only after the user's explicit Paste action. URL-only clipboard items
/// and plain text are both supported; no cached availability disables Paste.
@MainActor
enum LinkPasteboard {
    static func read(_ pasteboard: UIPasteboard) -> String? {
        let rawURL = pasteboard.value(forPasteboardType: UTType.url.identifier)
        let value = pasteboard.url?.absoluteString
            ?? (rawURL as? URL)?.absoluteString
            ?? (rawURL as? String)
            ?? (rawURL as? Data).flatMap { String(data: $0, encoding: .utf8) }
            ?? pasteboard.string
        guard let text = value?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }
}
