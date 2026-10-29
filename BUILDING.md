# Build and privately install Dylan Downloader for iPhone

This native iPhone project targets iOS 17 or later and uses Swift 5 language mode with Apple's SwiftUI, UIKit, WebKit, Foundation and JavaScriptCore. The downloader runs on the phone; the build computer is not a download server.

**Version 0.1.4, app build 5** adds the Safari **Save with Dylan** Action extension. Its Apple build and required checks passed in build #9; consult `VERIFICATION.md` for the evidence. An unsigned IPA still requires personal signing. Safari Share activation, authenticated downloading and Files export on the physical iPhone remain unverified until exercised there.

## Updating the installed app to 0.1.4

1. Save the verified `DylanDownloader-0.1.4-unsigned.ipa` to **Files** on the iPhone.
2. Open **AltStore Classic → My Apps**, use the add/import control, and select the IPA. Use the same Apple account and existing Remote AltServer or home AltServer setup.
3. **Keep the app extension** if AltStore asks. Removing it removes Save with Dylan from Safari. An extension consumes an additional App ID under AltStore's documented [App ID limit](https://faq.altstore.io/altstore-classic/app-ids).
4. Open Dylan Downloader once. Then open the post in **Safari**, play/reveal its media, and choose **Share → Save with Dylan**. Select a file, download it while keeping the action open, then **Save to Files**.

**Update the existing app; do not delete it first.** The containing app retains the same identifier and storage layout. Safari exports go to the Files destination you select and do not appear in the app's background Downloads queue.

## 0.1.4 scope and release gate

The user can sign in normally in Safari, while X rejects sign-in inside the embedded browser. The new workflow runs a packaged, bounded JavaScript preprocessor against the page Safari already displays. It transfers media metadata only, not Safari cookies or credentials, and makes no new login attempt. The native extension asks the user to select a file before downloading it through an ephemeral foreground URL session.

The Action extension has bundle identifier `app.dylan.downloader.safari-action` and is embedded under the app's `PlugIns/` directory. It shares only extension-safe core source files and the `SafariMedia.js` resource with the main app. It does not require App Groups or use private app-launch tricks. Its API restriction is compiled with `APPLICATION_EXTENSION_API_ONLY=YES`.

The exact-post X scanner is shared between the app and extension. It rejects avatars, replies, quoted posts and ambiguous post matches, preserves complete signed URLs, and uses only the existing narrow GIF poster-to-MP4 mapping. Generic and Reel sources require explicit selection; Reel cover images remain excluded. The extension validates the actual downloaded file and preserves its bytes. HLS/DASH/blob-only playback and files requiring additional Safari cookies remain unsupported; a visible player is not a guarantee of a complete downloadable source.

The required gate includes Core parser/file-validation tests, native WebKit fixtures for the packaged Safari preprocessor and existing browser tests, simulator and iPhone builds of the containing app and extension, and validation of both executable bundles and their shared script in the IPA. A fixture test is not proof that the action was activated from Safari's real Share sheet. Personal signing with the extension retained and real Safari→download→Files behavior must be checked on a device.

## Verified build: 0.1.4

[Build #9](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/40946539103) passed **54 package tests** and **10 native browser/scanner tests**, with zero failures. The containing app and Safari action compiled for simulator and iPhone. The downloaded IPA passed structural, embedded-extension, shared-resource and checksum checks; all **15 production Swift files plus the shared JavaScript** matched the build record.

The source is [`bec6223e46628b9276e5a7b0216088b80006dc33`](https://github.com/Fureason/dylan-downloader-iphone/commit/bec6223e46628b9276e5a7b0216088b80006dc33), built on October 29, 2026 using Xcode 26.3 (`17C529`), Apple Swift 6.2.4 and the iOS 26.2 SDK. The 10 hosted tests ran on an iPhone Air simulator with iOS 26.2. The Safari-specific checks used local WebKit fixtures; they do not prove real Safari Share dispatch or the user's authenticated file access.

The [unsigned build #9 artifact](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/40946539103/artifacts/12930335617) contains the IPA, `SHA256SUMS` and `build-record.json`, and expires on **November 05, 2026 at 2:16:06 PM CST**. The IPA is **712,862 bytes**, SHA-256 `040654c868b2d7958666157270c2cb845e9b03b7a5b5e3095ef2c0a5350ae396`. It contains the original app identifier `app.dylan.downloader` and the child `app.dylan.downloader.safari-action`, both version 0.1.4/build 5. The workflow completed successfully in 6m26s; workflow number 9 is separate from app build 5.

## Historical 0.1.3 scope and release gate

The change simplifies the main download action and adds **Sign-in help** for X login pages. Generic webpages, multiple files and unsupported streams do not auto-queue. An empty browser scan retains a useful public-lookup failure, including a rate limit, and HTTP 429 receives clearer guidance. The anonymous public lookup, authentication, cookie scope, WebKit configuration and retry behavior are unchanged.

Recognized Instagram Reel routes exclude images, audio and generic-file results, retaining videos and unsupported-stream guidance. If only a cover or profile picture is exposed, the app explains that no video was found and offers **Open Reel in Browser**. Video sources start unselected and display their page source because the page may contain other videos. File validation also rejects recognized image bytes or an image MIME type when a video is expected. Ordinary image downloads and Instagram `/p/` photo/mixed-carousel discovery are unchanged. This is not a complete Instagram extractor or account-access bypass. The reported `DfDWT6axByl` Reel could not be inspected through web search; downloading it remains unverified.

The screenshot shows X's own temporary-login warning on a loaded page. It does not establish a new app authentication defect or a guaranteed recovery time. Updating the downloader cannot lift that restriction. Follow [X's login help](https://help.x.com/en/managing-your-account/locked-out-after-too-many-login-attempts); logged-out access to [age-restricted content](https://help.x.com/en/rules-and-policies/notices-on-x) is not guaranteed.

The native browser gate, Core tests, simulator/device builds and IPA validation passed for 0.1.3. Their scope and artifact validation are recorded in `VERIFICATION.md`.

## Historical verified build: 0.1.3

[Actions build #8](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/40927587105), job `123637120688`, succeeded on **October 29, 2026**, for source [`1432f829012657eeb083c09e9e53b804ec6d74d7`](https://github.com/Fureason/dylan-downloader-iphone/commit/1432f829012657eeb083c09e9e53b804ec6d74d7). All **46 package tests** (25 Core and 21 X/input) and **5 hosted native browser tests** passed with zero failures. The native tests used an **iPhone Air simulator with iOS 26.2**, **Xcode 26.3 (`17C529`)**, Apple Swift **6.2.4** and iPhone SDK **26.2**. Complete simulator/device compilation and IPA validation passed.

The exact reported X post returned **HTTP 200** and rendered its genuine post-specific sign-in page with one document commit and no navigation cancellations or failures. No video was exposed while logged out. These native checks verify page loading; they do not establish a successful X login or media download.

The [DylanDownloader-iPhone-unsigned-8 artifact](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/40927587105/artifacts/12921518502) contains `DylanDownloader-0.1.3-unsigned.ipa`, `SHA256SUMS` and `build-record.json`, and expires on **November 5, 2026, at 18:18:00 UTC**. The IPA is **558,785 bytes**. Its checksums and downloaded structure, the outer ZIP digest and all **11 production Swift source hashes** were checked. Exact values are in `VERIFICATION.md`. Workflow number **#8** is separate from app build number **4**.

## Historical verified build: 0.1.2

[Private Actions build #7](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/40778207728), job `123132893566`, succeeded on **October 28, 2026**, for source commit [`ed38de60970dcdea17752661605b11a75de5710a`](https://github.com/Fureason/dylan-downloader-iphone/commit/ed38de60970dcdea17752661605b11a75de5710a). All **32 Core tests** and **5 hosted native browser tests** passed with zero failures. The browser tests ran on an **iPhone Air simulator with iOS 26.2**, using **Xcode 26.3**. The complete simulator and iPhone Release builds and IPA structural validation also passed.

The exact reported X post returned **HTTP 200**, committed once and rendered X's genuine sign-in page identifying that post, with no navigation cancellations or failures. There was no video in the logged-out response. This confirms the reproduced blank-page regression is fixed in the tested simulator; it does not verify authenticated downloading on the user's phone.

The historical [DylanDownloader-iPhone-unsigned-7 artifact](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/40778207728/artifacts/12855099968) contains `DylanDownloader-0.1.2-unsigned.ipa`, `SHA256SUMS` and `build-record.json`. It expires on **November 4, 2026, at 22:23:58 UTC**. The IPA is **527,323 bytes**; its checksums, downloaded structure, build record and all **11 production Swift source hashes** were verified. See `VERIFICATION.md` for the exact values. GitHub's workflow number **#7** is separate from the app build number **3**.

## 0.1.2 browser fix and required runtime gate

The user's exact post, `https://x.com/gummitonic/status/2115090090796228984`, reproduced the blank-page cause without any account session: X answered the default mobile WKWebView request with an HTTP 302 redirect to `x-safari-https://redirect.x.com/...`. The app correctly rejected that external-browser scheme, but no webpage had committed yet, so the view stayed blank. The same public request with `Safari/604.1` and the app's `DylanDownloader/0.1.2` identity returned HTTP 200 HTML. A direct HTTPS request to the redirect host returned HTTP 301 to the post, demonstrating why rewriting the external scheme alone could loop.

The new configuration appends that Safari compatibility product and the app identity to WebKit's existing application name. Native OS, engine, device and Mobile fields remain intact, and `customUserAgent` remains unset. It does not claim to launch Safari, import Safari's session, strip share queries, or follow an external-browser URI. Pending and committed pages are tracked separately so failed pre-commit navigation receives an accurate error and Reload can retry the pending HTTPS address.

The required browser gate is:

```bash
bash scripts/test-browser-runtime.sh --live
```

It creates a disposable iPhone Simulator and runs a hosted XCTest bundle against the production app's `MediaBrowserModel` and `MediaBrowserView` in a real window. The checks cover nonzero browser layout, the actual native WebKit user agent with its compatibility/app suffix, safe rejection of an external-browser navigation, and committed visible HTTPS pages including the reported X post. An unset `customUserAgent` is compared with an untouched WKWebView baseline; it is not assumed to have a `nil` getter. The default-user-agent transport result is diagnostic; successful production-browser commits are required.

The X check accepts the exact post's article or X's own exact-post sign-in/restricted page, identified by matching canonical and Open Graph URLs, X site metadata, visible main content and a visible X login link. HTTP 2xx, allowed HTTPS origin, document commit, nonzero layout and nonempty body checks remain required. No account login is supplied, and a visible sign-in page is not evidence that the animation was downloaded. Runtime logs and the `.xcresult` bundle are written under `build/BrowserRuntime`, and the disposable simulator is removed afterward.

The device-IPA build must stop if this gate fails. Build #7 passed it before producing the verified 0.1.2 IPA. This gate does not establish physical-phone installation, an authenticated X session, downloading/exporting the user's media, or background download behavior. The release record in `VERIFICATION.md` includes the native results and earlier harness corrections.

## Historical verified build: 0.1.1

[Private Actions build #4](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/40770047862) succeeded on **October 28, 2026**, for source commit [`6d61decd083facff6eebec390fad73bb6e234ce5`](https://github.com/Fureason/dylan-downloader-iphone/commit/6d61decd083facff6eebec390fad73bb6e234ce5). All **32 XCTest cases passed with zero failures**. The complete app compiled for the iOS simulator and for an iPhone Release build; IPA packaging and structural validation passed.

The release is **0.1.1, app build 2**. That app build number is separate from GitHub's workflow run number, **#4**. Download the [DylanDownloader-iPhone-unsigned-4 artifact](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/40770047862/artifacts/12852446483) to obtain `DylanDownloader-0.1.1-unsigned.ipa`, `SHA256SUMS` and `build-record.json`. Its IPA is **522,148 bytes**, and its checksum, build record, all 11 native source hashes and local IPA structure have been verified. Exact checksums and validation evidence are recorded in `VERIFICATION.md`.

This successful build did not exercise the browser at runtime. The user subsequently installed 0.1.1 and supplied screenshots of the exact-post public-lookup failure and blank browser page. Those observations prompted the 0.1.2 browser fix and runtime gate above; they do not establish the rest of the app's device behavior.

## Previous verified build: 0.1.0

[Private build #2](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/40418241444) succeeded on **October 26, 2026**, for source commit [`ef16a88c9c58a02dd5437d661a2187108d72fba0`](https://github.com/Fureason/dylan-downloader-iphone/commit/ef16a88c9c58a02dd5437d661a2187108d72fba0). It ran on macOS 15 ARM64 with Xcode 26.3 and Apple Swift 6.2.4 in Swift 5 language mode. All **13 Core XCTest cases passed with zero failures**, the complete app compiled for simulator and iPhone, and IPA structural validation passed.

The historical [DylanDownloader-iPhone-unsigned-2 artifact](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/40418241444/artifacts/12696775854) contained `DylanDownloader-0.1.0-unsigned.ipa`. Its recorded expiration is November 2, 2026, at 23:15:33 UTC. This earlier release does **not** contain the later X discovery and browser fixes.

The **IPA itself** is **484,385 bytes**, with SHA-256:

```text
60a9b08d9ac70c04e60cea7918e9fa605d90832579880882f725f0be3272ee3f
```

This identifies the IPA inside the artifact ZIP. The downloaded artifact ZIP and inner IPA checksums were verified, and the downloaded IPA passed `scripts/inspect_ipa.py` again locally. The artifact also contains `SHA256SUMS` and `build-record.json`.

## Choose a route for future builds

| Route | What you need | Result |
| --- | --- | --- |
| Build on your Mac | Full Xcode, its iOS platform, Python 3 | An unsigned IPA for AltStore Classic, or a directly signed Xcode installation |
| Build from Windows using GitHub | A private repository you control and available GitHub Actions macOS usage | The same unsigned IPA, downloadable from the completed workflow |

Both unsigned-IPA routes produce an app that still needs your signing tool. Downloading an IPA in Safari does not install it. This project does not include an Apple account, signing certificate, paid developer membership, TestFlight listing, or App Store listing.

### Build environment

Use full **Xcode 16 or newer**, with the iOS platform installed. Command Line Tools alone are insufficient. The supplied workflow selects **Xcode 26.3 on `macos-15`**, a combination listed in GitHub's runner image inventory when this project was prepared. The deployment target stays at iOS 17 even when compiling with a newer SDK. Apple publishes the supported macOS/SDK combinations in its [Xcode requirements](https://developer.apple.com/xcode/system-requirements).

Use Python 3 from the developer tools or your normal local Python installation. Project generation, asset generation and structural validation use only the Python standard library. The Swift package has no external packages, and the iPhone app has no third-party runtime dependencies.

## Route A: build the unsigned IPA on a Mac

1. Install Xcode from Apple, open it once, accept its license, and install the iOS platform if prompted. In **Xcode → Settings → Locations**, select this Xcode version for Command Line Tools.
2. Extract the complete project to a normal writable folder. Open Terminal in the folder containing `DylanDownloader.xcodeproj` and `Package.swift`.
3. Run:

```bash
bash scripts/build-unsigned-ipa.sh
```

The script validates the project and assets, runs the portable core tests, compiles the complete app for the iOS simulator, runs the required live browser runtime gate, compiles a Release iPhone app with signing disabled, and checks the IPA before saving it. It never signs into an Apple account or contacts Apple's provisioning service.

On success, `dist/` contains:

- `DylanDownloader-0.1.4-unsigned.ipa` — the arm64 iPhone app and embedded Safari action, ready for your signing tool.
- `SHA256SUMS` — the IPA's SHA-256 checksum.
- `build-record.json` — the Xcode/Swift/SDK versions, source hashes, and checks that ran. It explicitly records that installation and iPhone behavior are still untested.

Build intermediates stay in `build/`. A failed test or build stops the script before it packages a new IPA. No downloaded media, browsing data, Apple credentials, provisioning profiles, or personal signing material belongs in the project or artifact.

For verification without packaging, run:

```bash
bash scripts/verify.sh
```

### Install directly from Xcode instead

If you have a Mac, you can open `DylanDownloader.xcodeproj`, choose the **DylanDownloader** scheme, and connect your iPhone. In the app target's **Signing & Capabilities** pane, select your own team and a unique bundle identifier. Choose your iPhone as the destination, then press Run. Xcode will explain any device trust or Developer Mode steps required. Apple documents [signing with a personal team](https://help.apple.com/xcode/mac/current/en.lproj/dev60b6fbbc7.html).

These personal signing selections change your local project file. Keep them private. The generated project included here has no team selected; regenerating it restores that unsigned-source configuration. If you want to use the strict unsigned build script after editing project settings, first regenerate the project as described below.

## Route B: build from Windows with a private GitHub repository

The included workflow uses a Mac hosted by GitHub to compile the iPhone app. It does not use your Windows machine to compile Apple's SDK, and no SDK is downloaded from an unofficial source.

1. Use the existing [private repository](https://github.com/Fureason/dylan-downloader-iphone). If setting up a separate copy, create a private repository under your own account and put the complete project contents at its root, including `.github/workflows/ios-private-build.yml`. The workflow expects `Package.swift`, `scripts/`, and `DylanDownloader.xcodeproj` at the repository root. Do not put the enclosing project folder one level deeper.
2. Check your account's available Actions allowance and budget before starting a run. Private repository macOS builds and artifact storage are subject to [GitHub Actions billing](https://docs.github.com/en/billing/concepts/product-billing/github-actions). This project does not guarantee that a run is free.
3. Open the repository's **Actions** tab. Select **Build private iPhone IPA**, choose **Run workflow**, and select the branch containing your reviewed source. The workflow file must be on the default branch for GitHub's manual-run button to appear.
4. Wait for the native browser runtime gate, Core tests, simulator compile, device compile and packaging steps to pass. If a step fails, the run log shows the failure and no new IPA is uploaded.
5. On the successful run page, download the artifact named `DylanDownloader-iPhone-unsigned-<run number>`. Extract the ZIP to obtain the IPA and its build record, then install through AltStore Classic as described below.

The workflow runs **only when manually dispatched**, checks that the repository is private, grants its repository token only `contents: read`, disables checkout credential persistence, and uploads the IPA, checksum file and build record with seven-day retention. Browser runtime diagnostics have one-day retention. It has no signing secrets, release-publishing step, deployment step, paid external build service, or automatic push trigger. People signed into GitHub with read access to the repository can download its artifacts; see [GitHub's artifact access documentation](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/download-workflow-artifacts).

The two official actions are pinned to complete commit hashes verified against their release tags:

| Action | Release | Pinned commit |
| --- | --- | --- |
| `actions/checkout` | [v7.0.1](https://github.com/actions/checkout/releases/tag/v7.0.1) | `3d3c42e5aac5ba805825da76410c181273ba90b1` |
| `actions/upload-artifact` | [v7.0.2](https://github.com/actions/upload-artifact/releases/tag/v7.0.2) | `cf430e030ddbb5b0abf93d22962f4752f3646cd9` |

GitHub's runner image can change over time. If the selected Xcode path is removed, use the official [macOS runner inventory](https://github.com/actions/runner-images/blob/main/images/macos/macos-15-Readme.md) to update `DEVELOPER_DIR` to an installed compatible Xcode version, then review the build log and build record. Never silently replace the Apple SDK with a third-party download.

## Sign and update with AltStore Classic

Use **AltStore Classic** to sign a personal IPA. Keep the existing Dylan Downloader installation and Apple account. Choose the signing route you use:

- **Remote AltServer:** [Classic 2.3 and later](https://faq.altstore.io/release-notes/altstore) supports installation and refresh without your home computer running. In AltStore Settings, follow **Set up Remote AltServer**, then connect to **Wi-Fi and LocalDevVPN** as its [official guide](https://faq.altstore.io/altstore-classic/remote-altservers) directs. AltStore's [iOS 27 announcement](https://bsky.app/profile/altstore.io/post/3mviuyldlt22q) confirms fully on-device setup; older systems may require the guide's computer-pairing step.
- **Your configured home AltServer:** keep it reachable while signing or refreshing. This remains an alternative if you already use it; no Mac is required for the Windows route.

Save the verified 0.1.3 IPA in Files and select it with the add/import control in **AltStore Classic → My Apps**. Open Dylan Downloader after the update. Your media downloads run on the iPhone independently of either signing route.

With a free Apple account, AltStore documents a seven-day app expiration and a three-active-app limit. Refresh before expiry using AltStore/AltServer; otherwise the app will stop opening until refreshed. See [AltStore's Getting Started guide](https://faq.altstore.io/altstore-classic/your-altstore) and [active-app limits](https://faq.altstore.io/altstore-classic/activating-apps). Account limits and installation steps can change; follow the current official instructions.

The Remote AltServer Wi-Fi requirement concerns signing and refresh, not ordinary media transfers. [Current AltStore Classic releases](https://faq.altstore.io/release-notes/altstore) require iOS 17.4 or later; Dylan Downloader itself targets iOS 17.

Keep an exported copy of important downloads in Files. Removing an iOS app can remove its private data. Refreshing an existing installation and deleting/reinstalling it are different operations.

## Device checks after updating

Compilation is a necessary check, but it does not verify the download lifecycle on a real phone. Before relying on this preview, check these behaviors with small files you own or have permission to download:

1. **Original download:** download a direct HTTPS video or GIF, export it, and compare its SHA-256 hash with the source. Confirm that the app does not re-encode it.
2. **Real file detection:** try an ordinary HTML page and an expired/auth-required link. The app should offer discovered media or explain the failure; it must not mark an HTML error page as a video.
3. **Stream guidance:** try an HLS/DASH playlist or a `blob:` URL. It should explain that this first version cannot save that stream as a standalone original.
4. **Background transfer:** start a larger download, switch apps, then reopen. Check progress and completion. iOS schedules background work; force-quitting the app can prevent automatic resumption until you reopen it.
5. **Cancel and recovery:** cancel a transfer, retry it, restart the app, and verify history and files remain consistent. Try a network interruption and an unavailable server.
6. **Browser session:** sign into a site you are authorized to use in the in-app browser. Check that discovered direct media works with that session and that an expired session produces a useful error.
7. **Storage and sharing:** find the file under **Files → On My iPhone → Dylan Downloader → Downloads**, share it, and verify that clearing history does not erase the exported file.
8. **Presentation:** inspect a small-screen iPhone, larger text sizes, landscape, VoiceOver labels, and the browser's close/back controls.

Downloads and background relaunch need a real device check. A green CI run means the listed tests and compilations passed; it is not a claim that every site, account flow, or iPhone behavior works.

## Project maintenance

The checked-in `.xcodeproj` is a normal Xcode project with a shared scheme. You do not need XcodeGen, CocoaPods or a package manager to open it. The generator discovers every `.swift` file under `DylanDownloader/` and embeds the asset catalog plus any privacy manifest present there.

After adding or renaming Swift files, regenerate and validate:

```bash
python3 scripts/generate_project.py
python3 scripts/validate_project.py
```

`--check` validates the generated project without changing it:

```bash
python3 scripts/generate_project.py --check
```

The original icon's editable vector is `resources/AppIcon.svg`. Matching opaque PNGs are already included; `python3 scripts/generate_icons.py` regenerates them from the same simple geometry without fonts or downloaded artwork. There is no image-generation service dependency.

`PrivacyInfo.xcprivacy` declares app-container file metadata access (`C617.1`) and the available-space check that prevents downloads when storage is low (`E174.1`). These correspond to the file APIs in `DownloadStorage.swift`; no tracking domains or developer data collection are declared. Update the manifest if future code changes the actual API use. Apple's [required-reason API documentation](https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api) defines those declarations.

The portable Swift package excludes the iOS-only download store and all UI. On a machine with an official Swift toolchain, `swift test` exercises only the package's Core sources. `swiftc -frontend -parse -swift-version 5` can check Swift syntax without Apple's frameworks, but cannot type-check those framework APIs. Full Apple SDK validation is the job of `scripts/verify.sh` on macOS.

## Common build problems

| Symptom | What to do |
| --- | --- |
| `xcrun` cannot find the iPhone SDK | Install the iOS platform in full Xcode and select that Xcode in its Locations settings. |
| The project is reported stale | Run `python3 scripts/generate_project.py`; this also resets personal signing edits in the generated project. |
| GitHub skips the job immediately | Check that the repository is private. The supplied workflow deliberately has a private-repository condition. |
| No Run workflow button | Put the workflow file on the repository's default branch and confirm that Actions is enabled for the repository. |
| GitHub cannot find the configured Xcode version | Consult its official runner inventory, update the explicit Xcode path, and rerun. |
| AltStore says the app cannot be opened or has expired | Follow its official refresh/signing instructions; a successful compile does not refresh an expired signature. |
| X says it has temporarily limited login | Pause repeated attempts and follow X's login help. This app update cannot clear X's restriction or promise a recovery time. |
| A site finds no downloadable media | This native preview discovers accessible direct media; it does not contain desktop yt-dlp, HLS/DASH reconstruction, or paywall/DRM circumvention. |

Official references: [Apple command-line build documentation](https://developer.apple.com/library/archive/technotes/tn2339/_index.html), [Apple signing workflow](https://help.apple.com/xcode/mac/current/en.lproj/dev60b6fbbc7.html), [manual GitHub workflow runs](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/manually-running-a-workflow), and the AltStore and runner links above.
