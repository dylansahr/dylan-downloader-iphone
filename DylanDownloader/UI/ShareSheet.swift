import SwiftUI
import UIKit

/// Shares the downloaded file itself. Choosing “Save to Files” copies that file;
/// it does not export a webpage link or re-encode a video/GIF.
struct DownloadShareSheet: UIViewControllerRepresentable {
    let fileURL: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [fileURL], applicationActivities: nil)
        if let popover = controller.popoverPresentationController {
            popover.sourceView = controller.view
            popover.sourceRect = CGRect(x: controller.view.bounds.midX, y: controller.view.bounds.midY, width: 1, height: 1)
            popover.permittedArrowDirections = []
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

struct SharedDownloadFile: Identifiable {
    let id = UUID()
    let url: URL
}
