import XCTest
import Foundation

final class PhotosPermissionUITests: XCTestCase {
    @MainActor
    func testGrantFullPhotosAccessForDisposableFixture() throws {
        continueAfterFailure = true
        let simulator = try XCTUnwrap(ProcessInfo.processInfo.environment["SIMULATOR_UDID"])
        let expectedUUID = try XCTUnwrap(UUID(uuidString: simulator))
        let app = XCUIApplication(bundleIdentifier: "app.dylan.downloader")
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        var verified = false
        defer {
            if !verified { attachDiagnostics(app: app, system: system) }
            app.terminate()
        }
        app.launchArguments = ["--dylan-photos-permission-fixture",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let statusElement = app.staticTexts["photos-fixture-status"]
        guard statusElement.waitForExistence(timeout: 15) else {
            throw PermissionFixtureError("The marked simulator-only Photos preparation screen did not appear.")
        }
        let initial = try readStatus(app)
        try verifyIdentity(initial, expectedUUID: expectedUUID)
        attachJSON(initial, name: "Initial Photos fixture authorization")

        let readPromptAccepted = try resolvePermission(app: app, system: system,
            statusKey: "readWriteStatus", buttonID: "photos-fixture-request-readwrite",
            allowedButtons: ["Allow Full Access", "Allow Access to All Photos",
                             "Allow Access to All Photos and Videos"], expectedUUID: expectedUUID)
        let addPromptAccepted = try resolvePermission(app: app, system: system,
            statusKey: "addOnlyStatus", buttonID: "photos-fixture-request-addonly",
            allowedButtons: ["Allow Photos to Be Added", "Allow Photos to be Added",
                             "Allow Adding Photos", "Allow Add-Only Access"], expectedUUID: expectedUUID)

        let final = try readStatus(app)
        try verifyIdentity(final, expectedUUID: expectedUUID)
        guard final["readWriteStatus"] as? Int == 3, final["addOnlyStatus"] as? Int == 3,
              final["requestPending"] as? Bool == false else {
            throw PermissionFixtureError("The app did not report authorized read/write and add-only access after preparation.")
        }
        attachJSON(final, name: "Final Photos fixture authorization")
        try verifyDownloadButtonsInMainApp(app)
        let report: [String: Any] = [
            "fixtureOnly": true, "success": true, "identityVerified": true,
            "bundleIdentifier": "app.dylan.downloader", "simulatorUDID": expectedUUID.uuidString,
            "expectedSimulatorUDID": expectedUUID.uuidString,
            "readWriteStatus": 3, "addOnlyStatus": 3,
            "initialReadWriteStatus": initial["readWriteStatus"] as? Int ?? -1,
            "initialAddOnlyStatus": initial["addOnlyStatus"] as? Int ?? -1,
            "readWritePromptAccepted": readPromptAccepted, "addOnlyPromptAccepted": addPromptAccepted,
            "backgroundDownloadButtonVisible": true,
            "gifDownloadButtonVisible": true,
            "authorizationMethod": "public-PhotoKit-system-permission-ui"
        ]
        let data = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
        print("PHOTOS_PERMISSION_REPORT " + String(decoding: data, as: UTF8.self))
        verified = true
    }

    @MainActor
    private func verifyDownloadButtonsInMainApp(_ app: XCUIApplication) throws {
        app.terminate()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        try findMedia(in: app, url: "https://example.test/fixture.mp4")
        let download = app.buttons["DownloadSelection"]
        guard download.waitForExistence(timeout: 12), download.isEnabled, download.isHittable,
              download.label.contains("Download in Background") else {
            throw PermissionFixtureError("The main app did not present a visible Download in Background button.")
        }

        app.terminate()
        app.launch()
        try findMedia(in: app, url: "https://video.twimg.com/tweet_video/Fixture.mp4")
        let gif = app.buttons["DownloadSelection"]
        guard gif.waitForExistence(timeout: 12), gif.label == "GIF", gif.isEnabled, gif.isHittable,
              app.buttons["Video"].isHittable, app.buttons["Video + GIF"].isHittable else {
            throw PermissionFixtureError("The main app did not present GIF, Video, and Video + GIF choices for an X animation.")
        }
    }

    @MainActor
    private func findMedia(in app: XCUIApplication, url: String) throws {
        let findMedia = app.buttons["MainFindMedia"]
        guard findMedia.waitForExistence(timeout: 12) else {
            throw PermissionFixtureError("The main app did not show Find Media.")
        }
        let editor = app.textViews["MainMediaLink"]
        let link = editor.exists ? editor : app.textFields["MainMediaLink"]
        guard link.exists, link.isHittable else {
            throw PermissionFixtureError("The main app link field was unavailable.")
        }
        link.tap()
        link.typeText(url)
        findMedia.tap()
    }

    @MainActor
    private func resolvePermission(app: XCUIApplication, system: XCUIApplication, statusKey: String,
                                   buttonID: String, allowedButtons: [String], expectedUUID: UUID) throws -> Bool {
        let before = try readStatus(app)
        try verifyIdentity(before, expectedUUID: expectedUUID)
        if before[statusKey] as? Int == 3, before["requestPending"] as? Bool == false { return false }
        let button = app.buttons[buttonID]
        guard button.waitForExistence(timeout: 5), button.isEnabled else {
            throw PermissionFixtureError("The expected fixture authorization button is unavailable: " + buttonID)
        }
        button.tap()
        let permissionTimeout: TimeInterval = 45
        let deadline = ProcessInfo.processInfo.systemUptime + permissionTimeout
        var accepted = false
        repeat {
            let containers: [XCUIElement] = [system.alerts.firstMatch, system.sheets.firstMatch,
                                           app.alerts.firstMatch, app.sheets.firstMatch]
            var prompt = containers.first { $0.exists }
            // iOS can expose the large Photos permission card without an
            // alert/sheet wrapper. Require its specific single heading before
            // searching the system container for the same explicit choice.
            let expectedHeading = NSPredicate(format: "label CONTAINS[c] %@ AND label CONTAINS[c] %@", "Kimiko", "Photo")
            if prompt == nil, system.staticTexts.matching(expectedHeading).firstMatch.exists {
                prompt = system
            }
            if let prompt {
                guard prompt.staticTexts.matching(expectedHeading).firstMatch.exists else {
                    throw PermissionFixtureError("An unexpected system alert interrupted Photos preparation.")
                }
                let matches = allowedButtons.filter { prompt.buttons[$0].exists }
                guard matches.count == 1, let label = matches.first else {
                    throw PermissionFixtureError("The Photos permission alert did not offer exactly one recognized full-access choice.")
                }
                prompt.buttons[label].tap()
                accepted = true
            }
            if let current = try? readStatus(app) {
                try verifyIdentity(current, expectedUUID: expectedUUID)
                if current[statusKey] as? Int == 3, current["requestPending"] as? Bool == false { return accepted }
                if current["requestPending"] as? Bool == false,
                   let value = current[statusKey] as? Int, value == 1 || value == 2 || value == 4 {
                    throw PermissionFixtureError("PhotoKit returned a restricted, denied, or limited fixture authorization.")
                }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        } while ProcessInfo.processInfo.systemUptime < deadline
        throw PermissionFixtureError("The Photos authorization UI did not resolve within its \(Int(permissionTimeout))-second bound.")
    }

    @MainActor
    private func readStatus(_ app: XCUIApplication) throws -> [String: Any] {
        let element = app.staticTexts["photos-fixture-status"]
        guard element.exists, let data = element.label.data(using: .utf8),
              let status = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw PermissionFixtureError("The app's Photos fixture status is missing or invalid.")
        }
        return status
    }

    private func verifyIdentity(_ status: [String: Any], expectedUUID: UUID) throws {
        guard status["fixtureOnly"] as? Bool == true, status["identityMatched"] as? Bool == true,
              status["bundleIdentifier"] as? String == "app.dylan.downloader",
              let actual = status["simulatorUDID"] as? String, UUID(uuidString: actual) == expectedUUID,
              let marked = status["expectedSimulatorUDID"] as? String, UUID(uuidString: marked) == expectedUUID else {
            throw PermissionFixtureError("Photos preparation must use the exact marked disposable simulator and app host.")
        }
    }

    private func attachJSON(_ value: [String: Any], name: String) {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]) else { return }
        let attachment = XCTAttachment(string: String(decoding: data, as: UTF8.self))
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    private func attachDiagnostics(app: XCUIApplication, system: XCUIApplication) {
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "Photos preparation failure"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        let description = XCTAttachment(string: "App:\n" + app.debugDescription + "\nSystem alerts:\n" + system.alerts.debugDescription)
        description.name = "Photos preparation accessibility diagnostics"
        description.lifetime = .keepAlways
        add(description)
        if let status = try? readStatus(app) { attachJSON(status, name: "Photos fixture failure status") }
    }
}

private struct PermissionFixtureError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}
