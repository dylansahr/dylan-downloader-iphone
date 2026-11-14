import SwiftUI
import UIKit
import UniformTypeIdentifiers

@MainActor
struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var downloads: DownloadStore
    @Environment(\.openURL) private var openURL
    @State private var selectedTab = MainTab.add

    private enum MainTab: Hashable { case add, downloads }

    private var activeCount: Int {
        downloads.items.filter { $0.status == .queued || $0.status == .downloading }.count
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            NavigationStack {
                AddLinkView { url in
                    openInBrowser(url)
                }
            }
            .tabItem { Label("Add link", systemImage: "plus.circle") }
            .tag(MainTab.add)

            NavigationStack {
                DownloadListView { url in
                    openInBrowser(url)
                }
            }
            .tabItem { Label("Downloads", systemImage: "arrow.down.to.line") }
            .badge(activeCount)
            .tag(MainTab.downloads)
        }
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
    private func openInBrowser(_ url: URL?) {
        if let url, let safe = try? MediaDiscovery.validatedURL(url.absoluteString), safe.scheme == "https" {
            openURL(safe)
        }
    }
}

@MainActor
private struct AddLinkView: View {
    @EnvironmentObject private var downloads: DownloadStore
    let openBrowser: (URL?) -> Void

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
    @State private var pasteTask: Task<Void, Never>?
    @State private var isPasting = false
    @State private var recentJobIDs: Set<UUID> = []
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
            VStack(alignment: .leading, spacing: 16) {
                linkForm
                if !recentJobIDs.isEmpty {
                    let jobs = downloads.items.filter { recentJobIDs.contains($0.id) }
                    if !jobs.isEmpty, jobs.allSatisfy({ $0.savedToPhotos == true }) {
                        Label("Saved to Photos", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(DDTheme.mint)
                    } else if jobs.contains(where: { $0.status == .failed || $0.status == .cancelled || ($0.status == .completed && $0.error != nil) }) {
                        DDNotice(message: "Couldn’t save. Open Downloads to retry.")
                    } else if !jobs.isEmpty {
                        HStack { ProgressView(); Text("Saving to Photos…") }.font(.subheadline)
                    }
                }
                if let errorMessage {
                    DDNotice(message: "Couldn’t find a downloadable source.")
                    DisclosureGroup("Details") {
                        Text(errorMessage).font(.footnote)
                        Button("Copy diagnostics") { UIPasteboard.general.string = DownloadDiagnostics.report(candidate: candidates.first, sourceURL: inspectedURL, stage: "lookup", error: errorMessage) }
                    }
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
                .accessibilityLabel("How to share pictures and videos to Kimiko’s Downloader")
            }
        }
        .sheet(isPresented: $showSafariHelp) {
            SafariDownloadHelp(pageURL: inspectedURL ?? (try? MediaDiscovery.inputURL(link)))
        }
        .onChange(of: link) { oldValue, newValue in
            guard oldValue != newValue, !isInspecting else { return }
            resetResults()
        }
        .onDisappear { cancelInspection(); pasteTask?.cancel(); isPasting = false }
    }

    private var linkForm: some View {
        DDPanel {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Label("Your link", systemImage: "link").font(.headline)
                    Spacer()
                    PasteButton(supportedContentTypes: [.url, .plainText, .text]) { providers in
                        let previousLink = link
                        pasteTask?.cancel()
                        isPasting = true
                        pasteTask = Task { @MainActor in
                            defer { isPasting = false }
                            do {
                                let url = try await SharedBrowserInput.pastedLink(from: providers)
                                guard !Task.isCancelled, link == previousLink else { return }
                                link = url.absoluteString
                                errorMessage = nil
                            } catch {
                                guard !Task.isCancelled, link == previousLink else { return }
                                errorMessage = "Copy one complete link, then tap Paste again."
                            }
                        }
                    }
                    .accessibilityIdentifier("MainPasteLink")
                    .buttonBorderShape(.capsule)
                    .labelStyle(.titleAndIcon)
                    .disabled(isInspecting || isPasting)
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
                    .disabled(link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isInspecting || isPasting)
                }

            }
        }
    }

    private var results: some View {
        VStack(alignment: .leading, spacing: 18) {
            CandidateSelectionList(candidates: candidates, selectedIDs: $selectedIDs)
            if requiresVideoChoice && selectedCandidates.isEmpty {
                Text("Choose the clip you want. The page may list more than one.")
                    .font(.caption)
                    .foregroundStyle(DDTheme.muted)
            }
            if selectedCandidates.count == 1, let candidate = selectedCandidates.first, candidate.canConvertToGIF {
                HStack(spacing: 10) {
                    Button("Video") { queueCandidates([candidate]) }
                        .buttonStyle(DDPrimaryButtonStyle())
                    Button("GIF") { queueCandidates([candidate], asGIF: true) }
                        .buttonStyle(DDSecondaryButtonStyle())
                    moreActions.buttonStyle(DDSecondaryButtonStyle())
                }
            } else {
                Button {
                    queueCandidates(selectedCandidates)
                } label: {
                    Label(selectedCandidates.isEmpty ? "Choose a file above" : (selectedCandidates.count == 1 ? selectedCandidates[0].originalSaveTitle : "Save \(selectedCandidates.count) to Photos"), systemImage: "arrow.down.to.line")
                }
                .buttonStyle(DDPrimaryButtonStyle())
                .disabled(selectedCandidates.isEmpty)
                moreActions
            }

        }
    }

    private var moreActions: some View {
        Menu {
            if selectedCandidates.count == 1, let candidate = selectedCandidates.first, candidate.canConvertToGIF {
                Button("Video + GIF") { queueCandidates([candidate], asGIF: true, withOriginalVideo: true) }
            }
            Button("Open in browser", systemImage: "globe") { openBrowser(inspectedURL) }
        } label: {
            Text("More")
        }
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
                candidates = MediaCandidate.selectableAssets(in: MediaQuality.orderedCandidates(found))
                // Reel/Snapchat pages can include other videos. Keep these
                // choices unselected because filtering does not prove ownership.
                if !requiresVideoChoice, let first = found.first(where: { $0.isDownloadable }) { selectedIDs = [first.id] }
                didInspect = true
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
        recentJobIDs = Set(downloads.items.filter { !previousIDs.contains($0.id) }.map(\.id))
    }
}
