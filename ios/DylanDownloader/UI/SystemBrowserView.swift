import SwiftUI
import SafariServices
import UIKit

struct SafariPage: Identifiable {
    let id = UUID()
    let url: URL
}

/// Apple's standard browser UI, with its own Share control. No custom WebKit
/// view, page script, or cookie access is hosted by the containing app.
@MainActor
struct SafariBrowserPage: UIViewControllerRepresentable {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    static func controller(for url: URL) -> SFSafariViewController {
        let configuration = SFSafariViewController.Configuration()
        configuration.entersReaderIfAvailable = false
        let browser = SFSafariViewController(url: url, configuration: configuration)
        browser.dismissButtonStyle = .done
        return browser
    }
    func makeUIViewController(context: Context) -> SFSafariViewController {
        let browser = Self.controller(for: url)
        browser.delegate = context.coordinator
        return browser
    }
    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator { dismiss() } }
    final class Coordinator: NSObject, SFSafariViewControllerDelegate {
        let onDone: () -> Void
        init(onDone: @escaping () -> Void) { self.onDone = onDone }
        func safariViewControllerDidFinish(_ controller: SFSafariViewController) { onDone() }
    }
}

@MainActor
struct SafariLaunchView: View {
    let openPageAction: (URL?) -> Void
    @State private var link = ""
    @State private var error: String?
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text("Open a page in Safari").font(.title2.bold())
                Text("Let the photo or video load, then tap Safari’s Share button → Kimiko’s Downloader.")
                    .foregroundStyle(DDTheme.muted)
                Text("For X videos: enable Kimiko Video Helper in Settings → Apps → Safari → Extensions and allow X. Open the post in the Safari app itself, reload it, play its video, then share. Requires iOS 18 or newer.")
                    .font(.callout).foregroundStyle(DDTheme.muted)
                TextField("Website or post link", text: $link)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("SafariPageAddress")
                Button("Paste link") { if let value = UIPasteboard.general.string { link = value } }
                Button { openPage() } label: { Label("Open Safari", systemImage: "safari") }
                    .buttonStyle(DDPrimaryButtonStyle()).disabled(link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("DylanOpenSafari")
                if let error { DDNotice(message: error) }
                Text("Safari’s Share menu starts a new save screen with the current page. Browser logins are managed by the website and browser.")
                    .font(.footnote).foregroundStyle(DDTheme.muted)
            }.padding(22)
        }.background(DDTheme.background).foregroundStyle(DDTheme.text).navigationTitle("Safari")
    }
    private func openPage() {
        do { error = nil; openPageAction(try MediaDiscovery.inputURL(link)) }
        catch { self.error = error.localizedDescription }
    }
}
