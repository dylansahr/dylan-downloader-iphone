import SwiftUI

@MainActor
struct ContentView: View {
    @EnvironmentObject private var downloads: DownloadStore
    @StateObject private var browser = MediaBrowserModel()
    @State private var selectedTab = MainTab.add

    private enum MainTab: Hashable { case add, browser, downloads }

    private var activeCount: Int {
        downloads.items.filter { $0.status == .queued || $0.status == .downloading }.count
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            NavigationStack {
                AddLinkView { url in
                    if let url { browser.navigate(to: url) }
                    selectedTab = .browser
                } onQueued: {
                    selectedTab = .downloads
                }
            }
            .tabItem { Label("Add link", systemImage: "plus.circle") }
            .tag(MainTab.add)

            NavigationStack {
                MediaBrowserView(model: browser) { selectedTab = .downloads }
            }
            .tabItem { Label("Browser", systemImage: "globe") }
            .tag(MainTab.browser)

            NavigationStack {
                DownloadListView { url in
                    if let url { browser.navigate(to: url) }
                    selectedTab = .browser
                }
            }
            .tabItem { Label("Downloads", systemImage: "arrow.down.to.line") }
            .badge(activeCount)
            .tag(MainTab.downloads)
        }
        .tint(DDTheme.mint)
        .preferredColorScheme(.dark)
        .toolbarBackground(DDTheme.background, for: .tabBar)
        .toolbarBackground(.visible, for: .tabBar)
        .alert("Dylan Downloader", isPresented: Binding(
            get: { downloads.notice != nil },
            set: { if !$0 { downloads.notice = nil } }
        )) {
            Button("OK", role: .cancel) { downloads.notice = nil }
        } message: {
            Text(downloads.notice ?? "")
        }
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
    @FocusState private var linkFocused: Bool

    private var selectedCandidates: [MediaCandidate] {
        candidates.filter { selectedIDs.contains($0.id) && $0.kind != .stream }
    }

    private var failedXPostURL: URL? {
        guard errorMessage != nil, let inspectedURL, XPostDiscovery.isPostURL(inspectedURL) else { return nil }
        return inspectedURL
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                heading
                linkForm
                if let errorMessage {
                    DDNotice(message: errorMessage)
                    if let postURL = failedXPostURL {
                        Button { openBrowser(postURL) } label: {
                            Label("Open post in Browser", systemImage: "globe")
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
                                Text("Looking for source files…").font(.subheadline.weight(.semibold))
                                Text("Reading the link you supplied.").font(.footnote).foregroundStyle(DDTheme.muted)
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

                if candidates.isEmpty && !isInspecting && failedXPostURL == nil {
                    browserCard
                }

                DDInfoNote(
                    icon: "checkmark.seal",
                    title: "Keep the file as it is",
                    message: "Downloads keep the source bytes. GIFs keep their animation; videos stay videos. This version doesn’t convert or re-encode media."
                )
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
        .navigationTitle("Dylan Downloader")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(DDTheme.background, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .onChange(of: link) { oldValue, newValue in
            guard oldValue != newValue, !isInspecting else { return }
            candidates = []
            selectedIDs = []
            inspectedURL = nil
            errorMessage = nil
            didInspect = false
        }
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
            Text("Save the source.")
                .font(.system(.largeTitle, design: .rounded, weight: .bold))
                .minimumScaleFactor(0.75)
            Text("Paste a post or file link. Tap Inspect link, then download the file you want.")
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
                    PasteButton(payloadType: String.self) { values in
                        guard let value = values.first else { return }
                        link = value.trimmingCharacters(in: .whitespacesAndNewlines)
                        errorMessage = nil
                    }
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
                    .onSubmit { inspectLink() }
                Button(action: inspectLink) {
                    Label("Inspect link", systemImage: "magnifyingglass")
                }
                .buttonStyle(DDPrimaryButtonStyle())
                .disabled(link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isInspecting)
                Text("X posts are checked for their attached media. Support for other pages depends on the site.")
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
            if candidates.contains(where: { XPostDiscovery.isGIFVideoURL($0.url) }) {
                DDInfoNote(
                    icon: "play.rectangle",
                    title: "Your X GIF is an MP4",
                    message: "X serves this animation as a video. Downloading the MP4 keeps its source quality and frames."
                )
            }
            Button {
                for candidate in selectedCandidates { downloads.enqueue(candidate) }
                onQueued()
            } label: {
                Label(selectedCandidates.isEmpty ? "Choose a file above" : (selectedCandidates.count == 1 ? "Download selected file" : "Download \(selectedCandidates.count) files"), systemImage: "arrow.down.to.line")
            }
            .buttonStyle(DDPrimaryButtonStyle())
            .disabled(selectedCandidates.isEmpty)
            Button {
                openBrowser(inspectedURL)
            } label: {
                Label("Open this page in Browser", systemImage: "globe")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(DDSecondaryButtonStyle())
        }
    }

    private var noSources: some View {
        DDPanel {
            DDInfoNote(
                icon: "doc.text.magnifyingglass",
                title: "No direct files found yet",
                message: "Open the page in Browser, sign in if needed, then play or reveal the media and tap Find media. Some pages expose only streaming players or protected content."
            )
        }
    }

    private var browserCard: some View {
        DDPanel {
            VStack(alignment: .leading, spacing: 17) {
                DDInfoNote(
                    icon: "globe",
                    title: "Need to open the page first?",
                    message: "Open Browser, sign in if needed, and play the animation. Then tap Find media."
                )
                Button {
                    if link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        openBrowser(nil)
                    } else {
                        do { openBrowser(try MediaDiscovery.inputURL(link)) }
                        catch { errorMessage = error.localizedDescription }
                    }
                } label: {
                    HStack {
                        Text("Open Browser")
                        Spacer()
                        Image(systemName: "arrow.up.right")
                    }
                }
                .buttonStyle(DDSecondaryButtonStyle())
            }
        }
    }

    private func inspectLink() {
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
        inspectionTask = Task { @MainActor in
            do {
                let found = try await MediaDiscovery.inspect(url)
                guard !Task.isCancelled else { return }
                candidates = found
                if let first = found.first(where: { $0.kind != .stream }) { selectedIDs = [first.id] }
                didInspect = true
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
            }
            isInspecting = false
            inspectionTask = nil
        }
    }

    private func cancelInspection() {
        inspectionTask?.cancel()
        inspectionTask = nil
        isInspecting = false
    }
}
