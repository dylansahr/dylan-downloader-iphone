# Verification record — iPhone source preview 0.1.0

Prepared October 26, 2026. The current deliverable is source code and build infrastructure. **No signed app or installable IPA has been produced in this workspace.**

## Checks completed

| Check | Result |
| --- | --- |
| Syntax parse of all 10 native Swift files using Swift 6.4.1 in Swift 5 mode | Passed |
| Type checking of the portable Foundation core | Passed |
| Type checking of the 13 portable XCTest methods | Passed |
| Execution of those 13 XCTest cases through the Swift interpreter/JIT | Passed: 13 tests, zero failures |
| Browser discovery JavaScript against synthetic DOM fixtures | Passed |
| Deterministic Xcode project and all source references | Passed |
| Shared scheme, Info.plist, privacy manifest, and app icon assets | Passed |
| Independent OpenStep/XML plist parsing with Swift's `plutil` | Passed |
| Python and Bash build-script syntax | Passed |
| Workflow YAML, full action commit pins, manual trigger, private-repository guard, and minimal permissions | Passed |

The validation Swift toolchain was obtained from Swift's official distribution and its PGP signature was verified. Supporting runtime files stayed outside the delivered source project.

### Portable core tests

The executed tests cover URL and credential rejection; HTTPS policy; playlist detection; HTML/metadata/JSON-LD discovery; relative URLs and signed query preservation; candidate/page bounds; cookie domain, encoded-path and expiry matching; exact original GIF bytes; no overwriting; long Unicode filenames and collision suffixes; plaintext/HTML/error/manifest rejection; response lengths and full-file content ranges; queue persistence; recovery after a move-before-history-save interruption; and rejection of exported symlink paths.

Testing caught and corrected filename problems affecting very long names, numbered duplicates, and a Foundation default suggested filename. It also corrected encoded cookie-path matching and rejection of plaintext website errors masquerading as media.

The JIT harness concatenated the actual three portable core source files and the actual test bodies, removed only their `@testable import DylanDownloaderCore` module import, and appended an explicit `XCTMain` list for all 13 methods. The tests exercised the real implementation and filesystem, not a mock implementation. SwiftPM's manifest link step crashed with signal 11 in this Linux toolchain environment, so this report **does not claim that `swift test` passed here**. The supplied macOS build gate runs the normal `swift test` command independently.

### Browser discovery fixtures

The app-owned JavaScript was checked for video/audio/GIF sources, poster separation, JSON-LD, image-size alternatives, picture sources, image/enclosure metadata, streaming/blob labels, deduplication, unsafe-scheme rejection, source-page attribution, and its candidate limit. This is a logic check using synthetic fixtures; it is not a WebKit or iPhone browser execution test.

## Checks still required on Apple platforms

The complete app has **not** been type-checked against the real SwiftUI/UIKit/WebKit iOS SDK, compiled by Xcode, rendered in the iOS Simulator, signed, installed, or run on an iPhone. The `DownloadStore` background-session implementation and native interface are outside the portable Foundation test target. Syntax parsing cannot prove Apple API compatibility or runtime behavior.

`scripts/verify.sh` is the required next build gate. On a Mac with full Xcode, it validates the project, runs the portable tests through SwiftPM, and compiles the complete app for both simulator and iPhone. `scripts/build-unsigned-ipa.sh` runs that gate before packaging the arm64 app, then checks the IPA's structure and records its SHA-256. The private GitHub workflow invokes the same script.

A successful compile is followed by the real-device checks in `BUILDING.md`: original-file download/export, browser login, HTTP errors, interrupted/cancelled transfers, background relaunch, storage persistence, and the iPhone interface. The current source is an initial native preview; no claim of universal website support or equivalent coverage to the desktop engine is made.

## Network and data boundaries reviewed

The app keeps default App Transport Security, rejects production HTTP URLs, does not bypass certificate errors, and does not set manual Cookie or Authorization headers on background requests. Browser cookies are scoped to eligible hosts and paths; history does not contain cookie values or request headers. Queue metadata is stored in Application Support; completed originals are stored in Documents/Downloads. The app preserves normal device-backup behavior. Its history-clearing actions do not delete downloaded files.

The build workflow is manual and private-repository-only. It contains no Apple account credentials or signing secrets, does not publish releases, and has not been executed in a cloud account as part of this source delivery.
