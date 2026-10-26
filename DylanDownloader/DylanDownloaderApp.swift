import SwiftUI
import UIKit

@main
@MainActor
struct DylanDownloaderApp: App {
    @UIApplicationDelegateAdaptor(DownloadAppDelegate.self) private var appDelegate
    @StateObject private var downloads = DownloadStore.shared

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(downloads)
        }
    }
}

/// Reattaches the app to the system-managed download session after a background launch.
@MainActor
final class DownloadAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        DownloadStore.shared.handleBackgroundEvents(
            identifier: identifier,
            completionHandler: completionHandler
        )
    }
}
