# Kimiko’s Downloader 0.1.13 — native iPhone source

**Version 0.1.13 / build 14. Source freezing and Apple validation are pending until the current-run records report success.** This is native Swift source and build configuration, not an installable IPA.

The previous successful release was 0.1.12 / build 13, EAS build `403b7e83-4ceb-4348-8c6f-368b54542dba`. The retained 0.1.12 notes and copied source manifest describe that baseline only; they do not validate this revision. The manifest must be replaced by a reviewed current source freeze before this candidate can pass the build wrapper.

## Purpose of this update

The installed 0.1.12 app can receive an X link and load the exact post's sign-in page, but X rejected the user's first sign-in attempt inside that browser. The cause is not established. This candidate changes the recovery route to Apple's system browser, presented inside the Share extension only after the user chooses **Open post in Apple’s browser**.

On the page, play the video and use the browser's standard **Share → Kimiko’s Downloader** action. A new extension instance receives that current page's preprocessing result and uses the existing download, Photos and Files pipeline. If the user has navigated to another post, the new share is scoped to that current post; the originally opened post is not an implicit media callback target. Browser dismissal only restores the original recovery screen.

The old Share-post WebKit controller remains for legacy diagnostic tests. A separate credential-free native probe passed the generic nested browser/standard Share flow using a local fixture; its evidence is separate from this candidate's required production build tests and does not verify X authentication.

The native suite includes two additional HLS fragment completeness/timing regression tests and one new current-page handoff fixture, plus four updated browser lifecycle cases. The required full native total is **72**, with execution still pending. Final review and the complete current-source Apple gate remain required before release.

Existing HLS passthrough integrity requirements, original file handling, Photos saving, bundle identifiers and icon artwork remain required. General YouTube downloading is outside this change.

## Build

Use the complete native Xcode project and full gate described in `ios/BUILDING.md`. The configured build-service profile is `native-unsigned`; it runs the same native scripts on a Mac. No GitHub repository or Expo runtime is required by the app.

```sh
cd ios
bash scripts/build-unsigned-ipa.sh
```

The build gate must pass its exact portable and native test counts, separate Photos permission preparation, simulator/device compilation, source identity, icon catalog and IPA inspection before any release is staged. Signed-in X credentials, a signing certificate and a provisioning profile are not included in this source package.

Successful wrapper outputs are:

- `eas-artifacts/DylanDownloader-0.1.13-unsigned.ipa`
- `eas-artifacts/DylanDownloader-0.1.13-verification.zip`

Install a successful unsigned IPA using the existing personal signing method, retaining the bundled **Save with Kimiko** extension. Opening an IPA alone in Safari does not install it.
