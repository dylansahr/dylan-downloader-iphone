import SwiftUI
import UIKit

@MainActor
final class DiagnosticsShortcut: ObservableObject {
    static let shared = DiagnosticsShortcut()
    static let type = "app.dylan.downloader.diagnostics"

    @Published private(set) var isPending = false

    @discardableResult
    func handle(_ shortcut: UIApplicationShortcutItem) -> Bool {
        guard shortcut.type == Self.type else { return false }
        isPending = true
        return true
    }

    func didOpen() { isPending = false }
}

@MainActor
struct DiagnosticsView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var report = ""
    @State private var copied = false

    var body: some View {
        ScrollView {
            Text(report.isEmpty ? "Loading diagnostics…" : report)
                .font(.system(.footnote, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .accessibilityIdentifier("KimikoDiagnosticsReport")
        }
        .navigationTitle("Diagnostics")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await refresh() } }
                    .labelStyle(.iconOnly)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button(copied ? "Copied" : "Copy Report") {
                    UIPasteboard.general.string = report
                    copied = true
                }
                .disabled(report.isEmpty)
            }
        }
        .task { await refresh() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await refresh() } }
        }
    }

    private func refresh() async {
        let latest = await Task.detached(priority: .utility) { DiagnosticsJournal.installedReport() }.value
        guard !Task.isCancelled else { return }
        report = latest
        copied = false
    }
}
