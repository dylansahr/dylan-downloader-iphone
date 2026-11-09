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
        case .included: return "Kimiko’s Share option is included"
        case .missing: return "Kimiko’s Share option is missing from this installation"
        case .incomplete: return "Kimiko’s Share option needs a complete update"
        }
    }

    private var installationMessage: String {
        switch installation {
        case .included:
            return "The Share extension is included in this app. iOS controls whether it appears in another app’s Share menu; this check cannot tell whether it is enabled."
        case .missing, .incomplete:
            return "Import the complete Kimiko’s Downloader IPA again through AltStore and keep its app extension if asked. Update the existing app without deleting it first, then open Kimiko’s Downloader once and reopen the other app’s Share menu."
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Text("Share videos and posts directly from X, YouTube or your browser.")
                        .font(.title3.weight(.semibold))

                    DisclosureGroup("Formats and public lookups") {
                        Text("Original files keep their quality. GIF conversion changes colors and timing and removes audio.")
                        Text("When X’s public lookup fails, Kimiko sends the public post ID to FxEmbed for another lookup. No account login is shared.")
                    }
                    .font(.footnote)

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
                        message: "Open the iPhone’s Share menu and look in the horizontal row of app icons for Kimiko’s Downloader or Save with Kimiko. If it is missing, swipe left across that row → More → Edit, then enable Kimiko’s Downloader and add it to Favorites. Drag Kimiko near the top of Favorites. Repeat this setup in each app after reinstalling. The Safari helper setting and Share Favorites are separate."
                    )
                    Button("Check this installation again") {
                        installation = SafariShareInstallation.status()
                    }
                    .font(.subheadline.weight(.semibold))

                    DDInfoNote(
                        icon: "1.circle",
                        title: "Open the video or post",
                        message: "Open the individual post in X or video in YouTube. You can also share an open page from Safari or Chrome."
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
                        title: "Share to Kimiko’s Downloader",
                        message: "In X, tap the post’s Share button and open the system sharing options. In YouTube, tap Share → More. Choose the Kimiko icon in the row of apps. For a browser page, use the browser’s own Share menu."
                    )
                    DDInfoNote(
                        icon: "3.circle",
                        title: "Download to Photos",
                        message: "Choose the video or GIF and tap Download to Photos. Keep this window open and allow Kimiko’s Downloader to add it when asked. Wait for Saved to Photos. Use Save all to save the remaining items in this post, or Convert video to GIF for an optional conversion. Only Photos is used as the destination."
                    )
                    DDInfoNote(
                        icon: "link",
                        title: "If Kimiko’s Downloader says “Link shared”",
                        message: "Kimiko’s Downloader checks the public address. Chrome and other apps typically pass a URL rather than their cookies or player data. If the source app shares an actual movie file, Kimiko’s Downloader can import that file directly; otherwise public lookup needs a downloadable media address. For X links that need sign-in, choose Open X in Kimiko on the save screen. Sign in on X there if needed, return to the post, play the video and tap Find media. Kimiko keeps this separate session until it is cleared or X expires it. YouTube's protected or segmented players remain unsupported."
                    )
                    DDInfoNote(
                        icon: "safari",
                        title: "If public lookup cannot find the media",
                        message: "You can try the open page in Safari: sign in if needed, play the video, then use Safari’s page menu → Share and choose Kimiko’s Downloader. Safari may also provide the open page’s media information. Supported X video streams can be assembled into MP4; other unsupported formats remain unavailable."
                    )
                    DDInfoNote(
                        icon: "info.circle",
                        title: "Keep the source quality",
                        message: "Complete videos and GIFs are added to Photos from their original downloaded file. Supported streams are assembled without re-encoding. GIF files retain animation. Keep videos in their original format for unchanged source quality. Optional video-to-GIF conversion has no audio, uses 256 colors per frame, rounds timing and changes file size. Some sources and formats still cannot be saved."
                    )
                    Text("If Kimiko’s Downloader is still absent from More → Edit, import the complete update again and keep its extension. The app cannot switch on a Share option inside iOS for you.")
                        .font(.footnote)
                        .foregroundStyle(DDTheme.muted)
                    Text("Downloads run on your iPhone. Your PC can stay off. App and browser sign-ins are not transferred to Kimiko’s Downloader.")
                        .font(.footnote)
                        .foregroundStyle(DDTheme.muted)
                    Text("Kimiko’s Downloader \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
                        .font(.caption)
                        .foregroundStyle(DDTheme.muted)
                }
                .padding(24)
                .frame(maxWidth: 650, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background(DDTheme.background)
            .foregroundStyle(DDTheme.text)
            .navigationTitle("Save from another app")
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
