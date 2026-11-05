# Kimiko’s Downloader 0.1.27 / build 28 — source candidate

This candidate adds an optional X sign-in view to the Share extension. From Chrome or the X app, share one individual X post to Kimiko. Public lookup remains the first step. When it cannot find a downloadable source, tap **Open X in Kimiko**. X loads in a visible WebKit view; sign in on X itself if needed, return to the original post, play its video, and tap **Find media**. Validated sources return to the same Photos save screen. Public sources continue to use the existing direct path.

The view uses its own persistent WebKit store in the extension. It does not import Chrome’s or the X app’s login, and it does not share the main app’s browser session. Use **Clear Kimiko sign-in** to remove this view’s website data. Clearing first navigates to an empty page, then removes WebKit data and reloads the original post. The X and Chrome apps keep their own sessions. A website can expire or reject a session, and installing through a changed sideloading identity can reset its storage.

The same bounded, X-only stream observer used by Kimiko Video Helper now runs at document start in the owned view’s main page world. It observes trusted master playlist addresses supplied to fetch/XHR; it does not inspect headers, passwords, cookies or response bodies. The shared scanner still requires the original post’s matching media identity and ignores quoted posts and avatars. Supported HLS streams reuse the existing assembler. Photos, MP4 videos and recognized GIF animations use the existing Photos save paths. The Safari helper remains available separately.

## Scope and limitations

This is an X-specific implementation, not a universal downloader. X must allow the page to load and make a supported media source available to this session. Google/Apple federated sign-in is not supported by this restricted view; it provides guidance to use X’s own username/email sign-in when those routes are selected. No account authentication, real X media download, persistent session across extension processes, physical Chrome/X Share invocation or iPhone installation has been verified for this candidate. Protected playback and unsupported formats remain unsupported. No pay-per-use X API is used.

The full app name and two ordinary spaces from 0.1.26 remain in the Home Screen label. Bundle names remain printable ASCII and bundle identifiers are unchanged.

## Validation status

Local project/resource checks, Python/shell/JavaScript syntax checks and conditional compilation checks pass. Three meaningful native cases were added for document-start stream observation, session reuse and clearing, and owned-photo selection; the seven recovery tests now exercise the owned browser and its return to the save screen. The full Apple gate requires **101 native diagnostic runtime tests** and **151 portable core tests**. These tests have not been run against this candidate because this workspace has no Apple SDK and Expo refused to start compilation after its monthly free iOS build allowance was exhausted. The Expo login succeeded and the source uploaded successfully; no build ID or compiled IPA was created. Expo reports that this allowance resets on December 1, 2026. There is no 0.1.27 IPA yet. This source archive must not be installed as an IPA.

After build capacity is available, use the existing `native-unsigned` profile to compile and execute the full Apple gate. A release IPA must be a new Apple build of this source; relabeling the old IPA cannot deliver these Swift changes.

## Prepared alternative build route

A manually triggered GitHub Actions macOS workflow is included at `.github/workflows/ios-private-build.yml`. It selects installed Xcode 26 or newer and an available iOS simulator, runs the complete existing build/test script, then uploads the unsigned IPA and verification archive only after success. A separate failure log is retained when needed. This workflow was syntax-checked locally but has not been uploaded to a GitHub repository or run. Private-repository compute and artifact storage depend on the GitHub account’s allowance and billing settings. No subscription upgrade, paid build or GitHub publication was performed.
