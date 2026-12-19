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
    @State private var isUpdating = false
    @State private var clearFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Diagnostics")
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal)
                .padding(.top, 8)

            Button(role: .destructive) {
                Task { await refresh(clearingHistory: true) }
            } label: {
                Label("Clear Diagnostics", systemImage: "trash")
            }
            .buttonStyle(.bordered)
            .disabled(isUpdating || report.isEmpty)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)

            ScrollView {
                Text(report.isEmpty ? "Loading diagnostics…" : report)
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                    .accessibilityIdentifier("KimikoDiagnosticsReport")
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await refresh() } }
                    .labelStyle(.iconOnly)
                    .disabled(isUpdating)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button(copied ? "Copied" : "Copy Report") {
                    UIPasteboard.general.string = report
                    copied = true
                }
                .disabled(isUpdating || report.isEmpty)
            }
        }
        .alert("Couldn’t Clear Diagnostics", isPresented: $clearFailed) {
            Button("OK", role: .cancel) { }
        } message: {
            Text("Try clearing the history again.")
        }
        .task { await refresh() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await refresh() } }
        }
    }

    private func refresh(clearingHistory: Bool = false) async {
        guard !isUpdating else { return }
        isUpdating = true
        let latest = await Task.detached(priority: .utility) {
            let failed = clearingHistory && !DiagnosticsJournal.clearInstalledHistory()
            return (report: DiagnosticsJournal.installedReport(), clearFailed: failed)
        }.value
        report = latest.report
        copied = false
        if latest.clearFailed { clearFailed = true }
        isUpdating = false
    }
}
