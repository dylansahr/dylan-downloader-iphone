# Verification record — iPhone preview 0.1.1

## 0.1.1 verification in progress — October 28, 2026

The update adds exact-post X attachment lookup, a scoped browser GIF fallback, rejection of profile/avatar discovery on X, user-address HTTPS normalization, and handling of X app handoffs. The Apple compilation gate is pending for this revision.

The current discovery JavaScript passed 18 DOM fixtures. A live authenticated Chrome check on the previously supplied post `2114152161034600804` returned exactly its original `https://video.twimg.com/tweet_video/HVb6I3lWMAAjmW6.mp4`, with no avatar or reply media. Both previously supplied GIFs' poster-to-MP4 mappings were verified against actual X CDN responses and their earlier source-file sizes. This is not a WKWebView or physical-iPhone runtime test.

Both earlier GIF posts return tombstones through X's public syndication endpoint, so their supported route is the in-app browser while the user can view the post. Public lookup controls returned post metadata; successful live attachment extraction through syndication has not been established here. Synthetic tests cover its response parsing, variant choice, exact post IDs and failure cases. No account session is sent to that public metadata endpoint.

The exact browser error the user reported was emitted by the unsupported-navigation guard. An X app handoff is a handled explanation, but the actual rejected URL on the user's iPhone was not captured. The new code preserves strict HTTPS navigation and cancels recognized X app handoffs from genuine X origins. The app's existing version was reported in use by the user; this update's physical-device behavior remains unverified.

## Previous release: 0.1.0

Updated **October 26, 2026**. An actual macOS/Xcode build has succeeded and produced an unsigned iPhone IPA. **Signing, installation, simulator app launch/rendering, and physical-iPhone runtime behavior remain untested.**

## Successful Apple-platform build

[Private GitHub Actions build #2](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/40418241444) built source commit [`ef16a88c9c58a02dd5437d661a2187108d72fba0`](https://github.com/Fureason/dylan-downloader-iphone/commit/ef16a88c9c58a02dd5437d661a2187108d72fba0) from the [private repository](https://github.com/Fureason/dylan-downloader-iphone). The job used macOS 15 ARM64, Xcode 26.3 (`17C529`), and Apple Swift 6.2.4 in Swift 5 language mode.

| Check | Result |
| --- | --- |
| Deterministic project, all 10 Swift source references, shared scheme, plist files, privacy manifest and assets | Passed |
| Portable Core package compilation and linking through SwiftPM on macOS | Passed |
| Normal `swift test` execution on macOS | **13 XCTest cases, zero failures** |
| Complete app compilation against the real iOS simulator SDK | **BUILD SUCCEEDED** |
| Release app compilation against the real iPhone SDK | **BUILD SUCCEEDED** |
| Unsigned IPA structure, arm64 Mach-O binary, bundle metadata and compiled asset catalog | Passed |
| Private build artifact upload | Passed |
| Downloaded outer artifact ZIP and inner IPA checksum verification | Passed |
| Revalidation of the downloaded IPA with `scripts/inspect_ipa.py` | Passed |

The simulator and device builds type-checked the native SwiftUI/UIKit/WebKit interface and iOS-only `DownloadStore` against Apple's SDK. They did not launch the app or exercise its UI, browser sessions or background transfers.

### Exact artifact

The [build #2 artifact](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/40418241444/artifacts/12696775854), named `DylanDownloader-iPhone-unsigned-2`, contains the unsigned IPA, `build-record.json`, and `SHA256SUMS`. GitHub artifact access requires permission to read the private repository. Its recorded expiration is November 2, 2026, at 23:15:33 UTC.

| File | Bytes | SHA-256 |
| --- | ---: | --- |
| `DylanDownloader-0.1.0-unsigned.ipa` | 484,385 | `60a9b08d9ac70c04e60cea7918e9fa605d90832579880882f725f0be3272ee3f` |
| GitHub's outer artifact ZIP | 486,841 | `ab9132f0e54f74f56746629734bd043686606f06a5129f966781db9397a06701` |

The build record identifies the source commit, source-file hashes, Xcode/Swift/SDK versions, and completed checks. The IPA remains unsigned; passing its structural checks does not make it installable without personal signing.

### Correction found by the first Mac run

[Build #1](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/40417737797) compiled and linked the Core package, then exposed a Darwin Foundation difference in the cookie-scope test: an unrestricted version-0 cookie could report an empty port list, which the filter treated as permitting no ports. The correction treats an empty version-0 port list as absent while preserving explicit nonempty restrictions and rejecting an empty version-1 restriction. The test also uses a safe unwrap so a failed expectation cannot trigger an array-index crash, and checks allowed and mismatched version-1 ports. Build #2 passed the corrected cookie test and all 12 other Core tests.

### Nonblocking build warnings

The compiler reported `reference to captured var 'self' in concurrently-executing code` at `DownloadStore.swift:76:40`, in the nested main-queue callback used to reconcile background tasks. This was a warning in the configured Swift 5 language mode and did not prevent either build. Background-task behavior still needs the device checks below. Xcode also skipped AppIntents metadata extraction because this app has no `AppIntents.framework` dependency.

## Earlier source-delivery checks

Before the first Mac build, the original source delivery was checked in a Linux environment:

| Check | Result at source delivery |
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

That validation toolchain came from Swift's official distribution and its PGP signature was verified. Supporting runtime files stayed outside the delivered source project. These historical Linux checks did not establish Darwin Foundation behavior; the later Mac build found the cookie compatibility issue described above.

### Portable core tests

The tests cover URL and credential rejection; HTTPS policy; playlist detection; HTML/metadata/JSON-LD discovery; relative URLs and signed query preservation; candidate/page bounds; cookie domain, encoded-path, expiry and port matching; exact original GIF bytes; no overwriting; long Unicode filenames and collision suffixes; plaintext/HTML/error/manifest rejection; response lengths and full-file content ranges; queue persistence; recovery after a move-before-history-save interruption; and rejection of exported symlink paths.

Testing caught and corrected filename problems affecting very long names, numbered duplicates, and a Foundation default suggested filename. It also corrected encoded cookie-path matching and rejection of plaintext website errors masquerading as media.

The historical Linux JIT harness concatenated the actual three portable Core source files and actual test bodies, removed only their `@testable import DylanDownloaderCore` module import, and appended an explicit `XCTMain` list for all 13 methods. Those tests exercised the real implementation and filesystem. SwiftPM's manifest link step crashed with signal 11 in that Linux environment, so no successful Linux `swift test` run is claimed. **Normal SwiftPM compilation, linking and `swift test` execution subsequently passed on macOS in build #2.**

### Browser discovery fixtures

The app-owned JavaScript was checked for video/audio/GIF sources, poster separation, JSON-LD, image-size alternatives, picture sources, image/enclosure metadata, streaming/blob labels, deduplication, unsafe-scheme rejection, source-page attribution, and its candidate limit. This is a logic check using synthetic fixtures; it is not a WebKit or iPhone browser execution test.

## Checks still required

The app has not yet been launched or rendered in the iOS Simulator, personally signed, installed, or run on a physical iPhone. Background download/relaunch behavior, in-app browser authentication, file export, accessibility and visual presentation therefore remain unverified at runtime. The macOS Core tests do not execute the native UI or iOS-only background-session implementation.

`scripts/verify.sh` and `scripts/build-unsigned-ipa.sh` completed successfully in build #2. Future code changes should pass the same test, compilation and packaging gates. The next installation step is to sign the verified IPA for the user's device through their chosen personal installation tool.

After installation, complete the real-device checks in `BUILDING.md`: original-file download/export, browser login, HTTP errors, interrupted/cancelled transfers, background relaunch, storage persistence, and the iPhone interface. This remains an initial native preview; no claim of universal website support or coverage equivalent to the desktop engine is made.

## Network and data boundaries reviewed

The app keeps default App Transport Security, rejects production HTTP URLs, does not bypass certificate errors, and does not set manual Cookie or Authorization headers on background requests. Browser cookies are scoped to eligible hosts, paths and applicable ports; history does not contain cookie values or request headers. Queue metadata is stored in Application Support; completed originals are stored in Documents/Downloads. The app preserves normal device-backup behavior. Its history-clearing actions do not delete downloaded files.

The build workflow is manual and private-repository-only. It contains no Apple account credentials or signing secrets and does not publish releases. It was run in the user's authorized private GitHub repository on October 26, 2026; build #2 produced the verified unsigned artifact described above.
