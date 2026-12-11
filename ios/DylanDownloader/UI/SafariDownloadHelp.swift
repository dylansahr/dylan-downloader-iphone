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
                VStack(alignment: .leading, spacing: 20) {
                    DDInfoNote(icon: "1.circle", title: "Share or paste a link",
                        message: "Open the individual picture, video or post. Choose Kimiko’s Downloader in Share, or paste its link on Add link.")
                    DDInfoNote(icon: "arrow.down.circle", title: "Download in Background",
                        message: "In the main app, tap Find Media, select the pictures, videos or GIFs, and tap Download in Background when available. From Share, tap Copy Link for Background Download first.")
                    DDInfoNote(icon: "photo.on.rectangle", title: "Save to Photos",
                        message: "Allow Kimiko to add to Photos when asked. Check Downloads for progress and whether you can switch apps.")
                    DisclosureGroup("Help and supported formats") {
                        VStack(alignment: .leading, spacing: 16) {
                            DDInfoNote(icon: installation == .included ? "checkmark.circle" : "exclamationmark.circle",
                                title: installationTitle, message: installationMessage)
                                .accessibilityIdentifier("DylanShareInstallationStatus")
                            Button("Check this installation again") { installation = SafariShareInstallation.status() }
                            Text("If Kimiko is missing from Share, scroll across the row of app icons → More → Edit, then enable Kimiko’s Downloader and add it to Favorites.")
                            Text("Still WebP, AVIF and other readable picture formats that need conversion are saved as PNG. Supported original photos, videos and GIFs keep their format. Converting video to GIF removes audio and changes colors and timing.")
                            Text("A shared link does not include your other app’s sign-in. Private posts, unavailable sources and some YouTube players cannot be downloaded. For X, Open X in Kimiko on the Share screen can use its separate sign-in.")
                            if let pageURL {
                                Button(copied ? "Link copied" : "Copy link") {
                                    UIPasteboard.general.url = pageURL
                                    copied = true
                                }
                            }
                            Text("Downloads run on your iPhone. Your PC can stay off.")
                        }
                        .font(.footnote)
                        .padding(.top, 12)
                    }
                    Text("Kimiko’s Downloader \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""))")
                        .font(.caption).foregroundStyle(DDTheme.muted)
                }
                .padding(24)
                .frame(maxWidth: 650, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background(DDTheme.background).foregroundStyle(DDTheme.text)
            .navigationTitle("Save from another app").navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(DDTheme.background, for: .navigationBar).toolbarBackground(.visible, for: .navigationBar)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
        }
        .tint(DDTheme.mint).preferredColorScheme(.dark).presentationDragIndicator(.visible)
        .onAppear { installation = SafariShareInstallation.status() }
    }
}
