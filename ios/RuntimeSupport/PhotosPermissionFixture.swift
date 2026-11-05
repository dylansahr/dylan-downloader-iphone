#if DEBUG && targetEnvironment(simulator) && DYLAN_PHOTOS_FIXTURE
import SwiftUI
import Photos

/// Compiled only for the simulator fixture build. The release app has no
/// authorization screen and continues to request add-only access when saving.
@MainActor
enum PhotosPermissionFixture {
    struct Identity {
        let bundleIdentifier: String
        let simulatorUDID: String
        let expectedSimulatorUDID: String
    }

    static var identity: Identity? {
        guard ProcessInfo.processInfo.arguments.contains("--dylan-photos-permission-fixture"),
              Bundle.main.bundleIdentifier == "app.dylan.downloader",
              let marker = Bundle.main.object(forInfoDictionaryKey: "DylanPhotosFixture") as? [String: Any],
              marker["fixtureOnly"] as? Bool == true,
              let expected = marker["simulatorUDID"] as? String,
              let expectedUUID = UUID(uuidString: expected),
              let actual = ProcessInfo.processInfo.environment["SIMULATOR_UDID"],
              let actualUUID = UUID(uuidString: actual), actualUUID == expectedUUID,
              let purpose = Bundle.main.object(forInfoDictionaryKey: "NSPhotoLibraryUsageDescription") as? String,
              !purpose.isEmpty else { return nil }
        return Identity(bundleIdentifier: "app.dylan.downloader", simulatorUDID: actualUUID.uuidString,
                        expectedSimulatorUDID: expectedUUID.uuidString)
    }

    static var isEnabled: Bool { identity != nil }
}

@MainActor
struct PhotosPermissionFixtureView: View {
    @StateObject private var model = PhotosPermissionFixtureModel()

    var body: some View {
        VStack(spacing: 24) {
            Text("Photos fixture preparation").font(.title2)
            Text("Disposable simulator only")
            Text("Read/write: \(model.readWriteStatus.rawValue) · Add only: \(model.addOnlyStatus.rawValue)")
                .accessibilityIdentifier("photos-fixture-status")
                .accessibilityLabel(model.statusJSON)
            Button("Request full Photos fixture access") { model.request(.readWrite) }
                .accessibilityIdentifier("photos-fixture-request-readwrite")
                .buttonStyle(.borderedProminent)
                .disabled(model.requestPending)
            Button("Request add-only Photos fixture access") { model.request(.addOnly) }
                .accessibilityIdentifier("photos-fixture-request-addonly")
                .buttonStyle(.bordered)
                .disabled(model.requestPending)
        }
        .padding()
        .onAppear { model.refresh() }
    }
}

@MainActor
private final class PhotosPermissionFixtureModel: ObservableObject {
    @Published private(set) var readWriteStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @Published private(set) var addOnlyStatus = PHPhotoLibrary.authorizationStatus(for: .addOnly)
    @Published private(set) var requestPending = false
    @Published private(set) var lastRequestedAccess = "none"

    var statusJSON: String {
        let identity = PhotosPermissionFixture.identity
        let status: [String: Any] = [
            "fixtureOnly": true, "identityMatched": identity != nil,
            "bundleIdentifier": identity?.bundleIdentifier ?? "",
            "simulatorUDID": identity?.simulatorUDID ?? "",
            "expectedSimulatorUDID": identity?.expectedSimulatorUDID ?? "",
            "readWriteStatus": readWriteStatus.rawValue, "addOnlyStatus": addOnlyStatus.rawValue,
            "requestPending": requestPending, "lastRequestedAccess": lastRequestedAccess
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: status, options: [.sortedKeys]) else {
            return "{\"fixtureOnly\":true,\"identityMatched\":false}"
        }
        return String(decoding: data, as: UTF8.self)
    }

    func refresh() {
        readWriteStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        addOnlyStatus = PHPhotoLibrary.authorizationStatus(for: .addOnly)
    }

    func request(_ access: PHAccessLevel) {
        guard PhotosPermissionFixture.isEnabled, !requestPending else { return }
        lastRequestedAccess = access == .readWrite ? "readWrite" : "addOnly"
        requestPending = true
        PHPhotoLibrary.requestAuthorization(for: access) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refresh()
                self?.requestPending = false
            }
        }
    }
}
#endif
