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
                    Text("Save from Chrome or Safari on your iPhone.")
                        .font(.title3.weight(.semibold))

                    DDInfoNote(
                        icon: "1.circle",
                        title: "Open the video or post",
                        message: "Use Chrome or Safari on your iPhone. Open the individual post or file you want, and play or reveal its media."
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
                        title: "Share → Save with Dylan",
                        message: "Tap your browser’s Share button, then choose Save with Dylan in the actions list. Scroll down if needed. If it is missing, check Edit Actions. Keep the app extension when installing through AltStore."
                    )
                    DDInfoNote(
                        icon: "3.circle",
                        title: "Download, then Save to Files",
                        message: "Choose the file and tap Download file. Keep this window open. When it is ready, tap Save to Files and choose a folder. These files are saved there, separately from this app’s Downloads list."
                    )
                    DDInfoNote(
                        icon: "link",
                        title: "When Chrome shares a link",
                        message: "Dylan looks for public video sources or the direct file. Your Chrome login stays in Chrome. If the website needs your account, the link alone may not provide a downloadable video."
                    )
                    DDInfoNote(
                        icon: "safari",
                        title: "For a page that needs sign-in",
                        message: "You can also open it in Safari, sign in there, play the video, then use Share → Save with Dylan. Safari can share media information from the open page. Some sites still do not expose a complete file."
                    )
                    DDInfoNote(
                        icon: "info.circle",
                        title: "An available file is required",
                        message: "The action keeps the bytes of the source file it finds. Some players expose only a stream or require additional access; the action will explain when it cannot save a complete file."
                    )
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
