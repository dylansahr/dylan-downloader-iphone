import BackgroundTasks
import MetricKit
import SwiftUI
import UIKit

@main
@MainActor
struct DylanDownloaderApp: App {
    @UIApplicationDelegateAdaptor(DownloadAppDelegate.self) private var appDelegate
    @StateObject private var downloads = DownloadStore.shared

    var body: some Scene {
        WindowGroup {
            #if DEBUG && targetEnvironment(simulator) && DYLAN_PHOTOS_FIXTURE
            if PhotosPermissionFixture.isEnabled {
                PhotosPermissionFixtureView()
            } else {
                ContentView()
                    .environmentObject(downloads)
            }
            #else
            ContentView()
                .environmentObject(downloads)
            #endif
        }
    }
}

@MainActor
final class DownloadAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        DiagnosticsJournal.record(.activity, "Kimiko launched")
        MXMetricManager.shared.add(KimikoSystemDiagnostics.shared)
        guard let identifier = ShareDownloadInbox.processingIdentifier else { return true }
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            MainActor.assumeIsolated {
                guard let processing = task as? BGProcessingTask else {
                    task.setTaskCompleted(success: false)
                    return
                }
                DownloadStore.shared.runBackgroundProcessing(processing)
            }
        }
        if !registered {
            DiagnosticsJournal.record(.system, "iOS did not register the background Photos task")
        }
        return true
    }

    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        if session.role == .windowApplication { configuration.delegateClass = DownloadSceneDelegate.self }
        return configuration
    }

    func applicationDidReceiveMemoryWarning(_ application: UIApplication) {
        DiagnosticsJournal.record(.system, "The app received a memory warning")
    }

    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        let isShare = identifier.hasPrefix(ShareDownloadInbox.sessionPrefix)
        DiagnosticsJournal.record(.activity, isShare ? "iOS delivered a background Share download" : "iOS delivered background download events")
        DownloadStore.shared.handleBackgroundEvents(
            identifier: identifier,
            completionHandler: completionHandler
        )
    }
}

@MainActor
final class DownloadSceneDelegate: NSObject, UIWindowSceneDelegate {
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        if let shortcut = options.shortcutItem { DiagnosticsShortcut.shared.handle(shortcut) }
    }

    func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem,
                     completionHandler: @escaping (Bool) -> Void) {
        completionHandler(DiagnosticsShortcut.shared.handle(shortcutItem))
    }
}

private final class KimikoSystemDiagnostics: NSObject, MXMetricManagerSubscriber {
    static let shared = KimikoSystemDiagnostics()

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads {
            for crash in payload.crashDiagnostics ?? [] {
                let codes = [
                    crash.exceptionType.map { "exception type \($0)" },
                    crash.exceptionCode.map { "exception code \($0)" },
                    crash.signal.map { "signal \($0)" }
                ].compactMap { $0 }
                let detail = codes.isEmpty ? "" : " · " + codes.joined(separator: " · ")
                DiagnosticsJournal.record(.system, "iOS reported a previous app termination" + detail)
            }
            for hang in payload.hangDiagnostics ?? [] {
                let milliseconds = hang.hangDuration.converted(to: .milliseconds).value
                DiagnosticsJournal.record(.system, String(format: "iOS reported a hang lasting %.0f ms", milliseconds))
            }
        }
    }
}
