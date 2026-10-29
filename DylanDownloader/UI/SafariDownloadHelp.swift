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
                    Text("Download from the page you already have open in Safari.")
                        .font(.title3.weight(.semibold))

                    DDInfoNote(
                        icon: "1.circle",
                        title: "Open the post in Safari",
                        message: "Use Safari on your iPhone. Sign in there if the website asks, open the individual post, and play or reveal its media."
                    )
                    if let pageURL {
                        Button {
                            UIPasteboard.general.url = pageURL
                            copied = true
                        } label: {
                            Label(copied ? "Link copied" : "Copy link for Safari", systemImage: copied ? "checkmark" : "doc.on.doc")
                        }
                        .buttonStyle(DDPrimaryButtonStyle())
                    }
                    DDInfoNote(
                        icon: "2.circle",
                        title: "Share → Save with Dylan",
                        message: "Tap Safari’s Share button, then choose Save with Dylan in the actions list. If it is missing, check Edit Actions in that list. Keep the app extension when installing this update through AltStore."
                    )
                    DDInfoNote(
                        icon: "3.circle",
                        title: "Download, then Save to Files",
                        message: "Choose the file and tap Download. Keep the download window open. When it is ready, tap Save to Files and choose a folder. Safari downloads are saved there, separately from this app’s Downloads list."
                    )
                    DDInfoNote(
                        icon: "info.circle",
                        title: "An available file is required",
                        message: "The action keeps the bytes of the source file it finds. Some players expose only a stream or require additional access; the action will explain when it cannot save a complete file."
                    )
                    Text("Your Safari sign-in stays in Safari. Save with Dylan reads media links only when you choose it from Share.")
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
            .navigationTitle("Save from Safari")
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
