# Kimiko’s Downloader native iPhone project

**Source revision 0.1.13 / app build 14 — preparation.** This folder contains native Swift app and Share-extension sources, tests and the existing artwork. It is not an IPA. Current source freezing and Apple validation remain pending until the release records identify a successful run of this exact source.

## System-browser recovery from an X share

A native X share contains a post link, not the X app's signed-in session. Public lookup did not expose media for the reported post, and X rejected the user's first sign-in attempt in the 0.1.12 embedded WebKit browser. The precise cause is not established.

The 0.1.13 candidate offers an explicit **Open post in Apple’s browser** action after a public lookup failure. It presents a standard `SFSafariViewController` inside the Share extension. From the page, the browser's normal **Share → Kimiko’s Downloader** action starts a fresh extension invocation that receives the current page's preprocessing result. That invocation offers the existing **Download to Photos** and **Download for Files** actions. Browser dismissal restores the original recovery screen and does not imply a saved video.

Each new share is scoped to the page and post currently shared, including a different post that the user intentionally navigated to. Within that page, quoted posts, recommendations, thumbnails and unassociated streams remain ineligible as substitutes. No initial-post media callback is carried across the browser boundary. The existing Share transfer still verifies complete supported video/audio before saving to Photos or Files.

The old Share-post WebKit controller and its readiness tests remain as legacy diagnostics, not the active recovery path. The separate native probe passed generic nested standard Share/preprocessing with a local fixture and no credentials. It does not validate X account sign-in, reuse of an existing Safari session or a live download, and it does not replace the candidate's full Apple build gate.

## Retained behavior

- Complete direct files preserve the site's source bytes and exposed filename.
- Supported complete, unencrypted fragmented-MP4 X streams use passthrough assembly, preserving encoded media rather than recompressing it.
- HLS source fragment continuity, video/audio completeness and timing checks remain required.
- Photos saving and Files export remain available through the Share extension.
- App identifiers, saved-file layout and icon artwork are unchanged from the verified 0.1.12 baseline.
- Safari preprocessing remains supported for users who choose that route.

YouTube share-link intake remains limited to exact-video responses that already expose a supported complete MP4 with audio. This is not general YouTube download support. Live/encrypted streams, unsupported containers and media requiring an unavailable session remain unsupported.

## Validation and building

See `VERIFICATION.md` for the required evidence and `BUILDING.md` for the complete native build command. Earlier 0.1.12 test results are historical evidence, not passing results for this source. Physical iPhone installation, authenticated X sign-in and the exact reported video remain device checks.
