import SwiftUI
import UIKit

@MainActor
struct SafariDownloadHelp: View {
    let pageURL: URL?
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Text("Use your browser’s Share menu to save an available file.")
                        .font(.title3.weight(.semibold))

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
                        message: "In Safari, tap the page-menu button to the left of the address bar → Share. Some layouts have a Share button in the toolbar instead. In Chrome, tap Share beside the address bar. Choose Save with Dylan in the actions list."
                    )
                    DDInfoNote(
                        icon: "3.circle",
                        title: "Download, then Save to Files",
                        message: "Choose the file and tap Download file. Keep this window open. When it is ready, tap Save to Files and choose a folder. These files are saved there, separately from this app’s Downloads list."
                    )
                    DDInfoNote(
                        icon: "link",
                        title: "If Dylan says “Link shared”",
                        message: "Dylan received an address and checks for public files. Your browser login is not included. A video that plays in your browser may still be unavailable through its link."
                    )
                    DDInfoNote(
                        icon: "safari",
                        title: "Safari can share the open page",
                        message: "Sign in and play the video in Safari, then use Safari’s page menu → Share → Save with Dylan. On X, “Share post via…” sends only a link. Safari’s own menu can also send the open page’s media information. Some sites still do not expose a complete file."
                    )
                    DDInfoNote(
                        icon: "info.circle",
                        title: "An available file is required",
                        message: "The action keeps the bytes of the source file it finds. Some players expose only a stream or require additional access; the action will explain when it cannot save a complete file."
                    )
                    Text("If Save with Dylan is missing, scroll down in Share and check Edit Actions. Keep the app extension when installing through AltStore.")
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
    }
}
