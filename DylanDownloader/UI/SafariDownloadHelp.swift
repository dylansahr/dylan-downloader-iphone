import SwiftUI
import UIKit

/// Checks this installation's own bundle only. It does not inspect Safari's
/// enabled share destinations or claim that iOS has registered the extension.
enum SafariShareInstallation {
    enum Status: Equatable { case included, missing, incomplete }

    static func status(in bundle: Bundle = .main) -> Status {
        status(pluginsDirectory: bundle.builtInPlugInsURL)
    }

    static func status(pluginsDirectory: URL?) -> Status {
        guard let pluginsDirectory else { return .missing }
        let directory = pluginsDirectory.appendingPathComponent("DylanDownloaderSafari.appex", isDirectory: true)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory) else { return .missing }
        guard isDirectory.boolValue,
              let bundle = Bundle(url: directory),
              bundle.object(forInfoDictionaryKey: "CFBundlePackageType") as? String == "XPC!",
              let extensionInfo = bundle.object(forInfoDictionaryKey: "NSExtension") as? [String: Any],
              extensionInfo["NSExtensionPointIdentifier"] as? String == "com.apple.share-services",
              let principal = extensionInfo["NSExtensionPrincipalClass"] as? String,
              principal.hasSuffix(".ActionViewController"),
              let attributes = extensionInfo["NSExtensionAttributes"] as? [String: Any],
              attributes["NSExtensionJavaScriptPreprocessingFile"] as? String == "SafariMedia",
              let executable = bundle.executableURL,
              let script = bundle.url(forResource: "SafariMedia", withExtension: "js"),
              nonemptyFile(executable), nonemptyFile(script) else { return .incomplete }
        return .included
    }

    private static func nonemptyFile(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, let size = values.fileSize else { return false }
        return size > 0
    }
}

@MainActor
struct SafariDownloadHelp: View {
    let pageURL: URL?
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    @State private var installation = SafariShareInstallation.status()

    private var installationTitle: String {
        switch installation {
        case .included: return "Dylan’s Share option is included"
        case .missing: return "Dylan’s Share option is missing from this installation"
        case .incomplete: return "Dylan’s Share option needs a complete update"
        }
    }

    private var installationMessage: String {
        switch installation {
        case .included:
            return "The Share extension is included in this app. iOS controls whether it appears in Safari; this check cannot tell whether it is enabled."
        case .missing, .incomplete:
            return "Import the complete Dylan Downloader IPA again through AltStore and keep its app extension if asked. Update the existing app without deleting it first, then open Dylan once and reopen Safari’s Share menu."
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Text("Save videos and GIFs from your browser to Photos.")
                        .font(.title3.weight(.semibold))

                    DDPanel {
                        DDInfoNote(
                            icon: installation == .included ? "checkmark.circle" : "exclamationmark.circle",
                            title: installationTitle,
                            message: installationMessage
                        )
                    }
                    .accessibilityIdentifier("DylanShareInstallationStatus")
                    DDInfoNote(
                        icon: "square.and.arrow.up",
                        title: "Find the Kimiko plushie in Share",
                        message: "In Safari, open Share and look in the horizontal row of app icons for Dylan Downloader or Save with Dylan. If it is missing, swipe left across that row → More → Edit, then enable Dylan and add it to Favorites. This option is in the app row, above the list of actions."
                    )
                    Button("Check this installation again") {
                        installation = SafariShareInstallation.status()
                    }
                    .font(.subheadline.weight(.semibold))

                    DDInfoNote(
                        icon: "1.circle",
                        title: "Open the video or post",
                        message: "Open the individual video or post in Chrome or Safari on your iPhone. Play the video so the page has loaded its media."
                    )
                    if let pageURL {
                        Button {
                            UIPasteboard.general.url = pageURL
                            copied = true
                        } label: {
                            Label(copied ? "Link copied" : "Copy link", systemImage: copied ? "checkmark" : "doc.on.doc")
                        }
                        .buttonStyle(DDPrimaryButtonStyle())
                    }
                    DDInfoNote(
                        icon: "2.circle",
                        title: "Use the browser’s Share menu",
                        message: "In Safari, tap the page-menu button to the left of the address bar → Share. Some layouts have a Share button in the toolbar instead. In Chrome, tap Share beside the address bar. Tap Dylan’s Kimiko plushie icon in the row of apps."
                    )
                    DDInfoNote(
                        icon: "3.circle",
                        title: "Download to Photos",
                        message: "Choose the video or GIF and tap Download to Photos. Keep this window open and allow Dylan to add it when asked. Wait for Saved to Photos. Download for Files remains available for other formats or if you prefer a file copy."
                    )
                    DDInfoNote(
                        icon: "link",
                        title: "If Dylan says “Link shared”",
                        message: "Dylan received an address and checks for public files. Your browser login is not included. A video that plays in your browser may still be unavailable through its link."
                    )
                    DDInfoNote(
                        icon: "safari",
                        title: "Safari can share the open page",
                        message: "Sign in and play the video in Safari, then use Safari’s page menu → Share and tap Dylan’s Kimiko icon. On X, “Share post via…” sends only a link. Safari’s own menu can also send the open page’s media information. Supported X video streams can be assembled into MP4."
                    )
                    DDInfoNote(
                        icon: "info.circle",
                        title: "Keep the source quality",
                        message: "Complete videos and GIFs are added to Photos from their original downloaded file. Supported streams are assembled without re-encoding. GIF files keep their animation; X’s MP4 animations remain videos. Some sources and formats still cannot be saved."
                    )
                    Text("If Dylan is still absent from More → Edit, import the complete update again and keep its extension. The app cannot switch on a Share option inside iOS for you.")
                        .font(.footnote)
                        .foregroundStyle(DDTheme.muted)
                    Text("Downloads run on your iPhone. Your PC can stay off. Browser sign-ins are not transferred to Dylan.")
                        .font(.footnote)
                        .foregroundStyle(DDTheme.muted)
                    Text("Dylan Downloader \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
                        .font(.caption)
                        .foregroundStyle(DDTheme.muted)
                }
                .padding(24)
                .frame(maxWidth: 650, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background(DDTheme.background)
            .foregroundStyle(DDTheme.text)
            .navigationTitle("Save from your browser")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(DDTheme.background, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(DDTheme.mint)
        .preferredColorScheme(.dark)
        .presentationDragIndicator(.visible)
        .onAppear { installation = SafariShareInstallation.status() }
    }
}
