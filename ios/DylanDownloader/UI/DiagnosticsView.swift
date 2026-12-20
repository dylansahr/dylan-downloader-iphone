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
    @State private var reportReadID: UUID?
    @State private var copyFeedbackID: UUID?
    @State private var isClearing = false
    @State private var clearFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Diagnostics")
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal)
                .padding(.top, 8)

            Button {
                UIPasteboard.general.string = report
                copyFeedbackID = UUID()
                UIAccessibility.post(notification: .announcement, argument: "Report copied")
            } label: {
                Label("Copy Report", systemImage: "doc.on.doc")
                    .hidden()
                    .overlay {
                        Label(copyFeedbackID == nil ? "Copy Report" : "Copied", systemImage: "doc.on.doc")
                    }
            }
            .buttonStyle(.bordered)
            .accessibilityLabel("Copy Report")
            .disabled(report.isEmpty)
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
                Button("Refresh Report", systemImage: "arrow.clockwise") { Task { await refresh() } }
                    .labelStyle(.iconOnly)
                    .accessibilityHint("Reloads recent activity in this report.")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button(role: .destructive) {
                    Task { await clearHistory() }
                } label: {
                    Label("Clear Diagnostics", systemImage: "trash")
                }
                .disabled(isClearing || report.isEmpty)
            }
        }
        .alert("Couldn’t Clear Diagnostics", isPresented: $clearFailed) {
            Button("OK", role: .cancel) { }
        } message: {
            Text("Try clearing the history again.")
        }
        .task { await refresh() }
        .task(id: copyFeedbackID) {
            guard let id = copyFeedbackID else { return }
            do { try await Task.sleep(for: .seconds(1.2)) }
            catch { return }
            if copyFeedbackID == id { copyFeedbackID = nil }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await refresh() } }
        }
    }

    private func refresh() async {
        guard reportReadID == nil, !isClearing else { return }
        let id = UUID()
        reportReadID = id
        let snapshot = await Task.detached(priority: .utility) {
            DiagnosticsJournal.installedReport()
        }.value
        guard reportReadID == id else { return }
        report = snapshot
        reportReadID = nil
    }

    private func clearHistory() async {
        guard !isClearing else { return }
        isClearing = true
        // A read that started before clearing may still contain deleted events.
        reportReadID = nil
        let latest = await Task.detached(priority: .utility) {
            let failed = !DiagnosticsJournal.clearInstalledHistory()
            return (report: DiagnosticsJournal.installedReport(), clearFailed: failed)
        }.value
        report = latest.report
        if latest.clearFailed { clearFailed = true }
        isClearing = false
    }
}
