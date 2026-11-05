# Kimiko’s Downloader 0.1.12 / build 13 — release notes

This unsigned iPhone release passed its complete Apple build gate in EAS build `403b7e83-4ceb-4348-8c6f-368b54542dba`. The current-run evidence records **69 native tests, 130 Apple portable tests and one separate Photos permission preparation test**, all with zero skips or failures, plus simulator/device compilation, source checks, IPA inspection and native icon checks. Downloaded artifacts were separately validated against the exact current source.

## Changes

- When anonymous X lookup cannot expose the media, the Share extension can open the exact shared post inside Dylan. The user can reveal/play the video or sign in on X's own page there, then continue into the existing download and Photos/Files flow without switching to Safari.
- The in-extension browser has its own persistent WebKit session. It does not import credentials from the X app, Safari or the main app browser. Real X sign-in may still require the user's own account checks and is not claimed as verified by controlled fixtures.
- The page scanner must match the exact shared post before returning a result. Another post, a quotation, an unrelated preview or a stale browser callback cannot substitute for it. Browser closure and cancellation stop the pending scan.
- Supported direct MP4/GIF sources and supported X HLS sources continue through the existing validated transfer. The 0.1.11 HLS shared editing timescale and raw fragment-continuity checks are retained; encoded video/audio, completeness and timing checks remain required.
- Existing Photos saving, exposed source filenames, identifiers, stored files, icon artwork and YouTube limitations are retained.

## What is still unverified

**The exact reported X clip was not downloaded during development.** Both tested first-party public lookup paths returned a tombstone without media for post `2116279269261500626`, reproducing the 0.1.11 direct-share error before download. The new browser path is an on-device continuation for that failure. Its controlled tests do not establish that real X authentication or this particular clip now works on the user's phone.

**YouTube support remains limited.** Direct Share intake accepts a supported YouTube link as input to the resolver; downloading still requires its exact-video response to supply an accessible complete MP4 containing both video and audio. The two public samples inspected during implementation exposed unsupported adaptive playback metadata. No live YouTube complete-file download was verified; parser fixtures and link intake do not establish general YouTube download support.

The test results cover the recorded simulator tests and fixtures. Personal signing and installation, physical-iPhone Share-menu visibility and stability, and real X/YouTube, Photos and Files workflows remain to be checked on the phone. No device crash log established the system-level cause of the reported disappearing Share entry. The unchanged artwork was validated through the compiled catalog and six native appearance renders; physical-iPhone icon behavior remains pending.

## Exact release identity

| Item | Value |
|---|---|
| EAS build | `403b7e83-4ceb-4348-8c6f-368b54542dba` |
| Version / build | `0.1.12 / 13` |
| IPA SHA-256 | `55d1352173cef48ab4c9554a91926353f36e6920dd860f14a2a7835001d5caf9` |
| Verification ZIP SHA-256 | `addc19c2bd75dcd3e08756c0fbf1817ae0f4389466e65c9456f504e196052dcb` |
| Native copy manifest SHA-256 | `7e6c96522338f3b5e98d998911154b1ea6e20c6a596fc41b200b904f882752b7` |
| Prepared native tree | `9e7e4d73959d5e6bbbf2bf4cceb3886d5c91a4a603c68b969f10c5dd7fb78e66` |
| Build-input tree | `88325e4d11d34512bfd08aa17fb34a3936e4aa62229d1f2a86e0f5c309f21b0e` |

The release evidence is under `verification/eas-release/403b7e83-4ceb-4348-8c6f-368b54542dba/`. `artifact-validation.json` records the subsequent read-only artifact check; `native-evidence/` retains the original build records and execution evidence. The validation report's absolute evidence-directory path is historical workspace metadata; the portable evidence location is this relative directory.

`HOWTO.md`, the investigation/local-preparation records and `ios/VERIFICATION.md` retain their pre-build wording as historical snapshots. The successful records above supersede their pending-build status. Every frozen `ios/` source file and the exact `native-copy-manifest.json` bytes remain unchanged from the successful build. The 0.1.11 baseline is historical provenance only.
