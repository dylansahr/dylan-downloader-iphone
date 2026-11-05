# Kimiko’s Downloader 0.1.27 / build 28

This release adds an optional X sign-in view to the Share extension. From Chrome or the X app, share one individual X post to Kimiko. Public lookup remains the first step. When it cannot find a downloadable source, tap **Open X in Kimiko**. X loads in a visible WebKit view; sign in on X itself if needed, return to the original post, play its video, and tap **Find media**. Validated sources return to the same Photos save screen. Public sources continue to use the existing direct path.

The view uses its own persistent WebKit store in the extension. It does not import Chrome’s or the X app’s login, and it does not share the main app’s browser session. Use **Clear Kimiko sign-in** to remove this view’s website data. Clearing first navigates to an empty page, then removes WebKit data and reloads the original post. The X and Chrome apps keep their own sessions. A website can expire or reject a session, and installing through a changed sideloading identity can reset its storage.

The same bounded, X-only stream observer used by Kimiko Video Helper now runs at document start in the owned view’s main page world. It observes trusted master playlist addresses supplied to fetch/XHR; it does not inspect headers, passwords, cookies or response bodies. The shared scanner still requires the original post’s matching media identity and ignores quoted posts and avatars. Supported HLS streams reuse the existing assembler. Photos, MP4 videos and recognized GIF animations use the existing Photos save paths. The Safari helper remains available separately.

## Scope and limitations

This is an X-specific implementation, not a universal downloader. X must allow the page to load and make a supported media source available to this session. Google/Apple federated sign-in is not supported by this restricted view; it provides guidance to use X’s own username/email sign-in when those routes are selected. No account authentication, real X media download, persistent session across extension processes, physical Chrome/X Share invocation or iPhone installation has been verified for this candidate. Protected playback and unsupported formats remain unsupported. No pay-per-use X API is used.

The full app name and two ordinary spaces from 0.1.26 remain in the Home Screen label. Bundle names remain printable ASCII and bundle identifiers are unchanged.

## Validation status

The complete GitHub Actions Mac build passed **101 native iOS runtime tests and 151 portable core tests**, with zero failures or skips, plus one separate Photos permission preparation test. Xcode compiled new simulator and arm64 iPhone products for the app, Share extension, and Safari helper. The downloaded unsigned IPA was independently checked against its frozen native source, bundle metadata, capture resources, test evidence, and SHA-256 records.

The first run stopped without publishing an IPA because an existing offline WebKit readiness fixture exceeded its startup bound. The corrected fixture allows a finite 30-second cold start and requires the exact local document before making the same layout and user-agent assertions. The full gate then ran again from fresh source; no test was skipped or replaced by a success flag.

Real X account sign-in, persistence across actual Share-extension processes, physical Chrome/X Share invocation, reported-post downloading, and iPhone installation still require phone testing. The runtime session test uses an isolated persistent WebKit store and a synthetic cookie. Its result does not establish that X will accept a particular real account or session.

## Build and installation

Source commit: `bd43f64733c0133271e4cec511b450fcb601f89b`.

[Verified build run](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/41957349287)

The manual workflow at `.github/workflows/ios-private-build.yml` runs on a Mac with installed Xcode 26 or newer and a compatible iPhone simulator. It publishes an unsigned IPA and verification archive only after the complete native gate passes. It uses no Expo service or X API. Private-repository build capacity still depends on the account’s included allowance and billing settings.

Install the unsigned IPA with your existing AltStore signing setup. Keep both extensions. If the IPA link cannot be downloaded, extract the Install ZIP in Files and select its IPA with AltStore’s + button. Confirm 0.1.27 (28) after installation. From Chrome or X, share an individual X post to Kimiko, then use **Open X in Kimiko** when lookup needs the separate X session. Sign in on X, return to the original post, play its video, and tap **Find media**.
