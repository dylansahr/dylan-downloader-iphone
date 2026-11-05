# Kimiko’s Downloader 0.1.13 / build 14 — candidate notes

**Preparation only. No 0.1.13 IPA, successful Apple validation, working X sign-in or download of the reported post is claimed.**

The candidate starts from the successful 0.1.12/build 13 source. Its metadata and artifact gates require 0.1.13/build 14. Four recovery lifecycle tests now cover the system-browser route; two additional HLS fragment regressions and one fresh-page handoff fixture bring the expected diagnostic suite to **72 tests**. All product-test totals are requirements for a future current run, not completed results.

## Reported issue

The user can share the X link to Dylan, but X rejects their first sign-in attempt inside Dylan's embedded browser. The prior live probe established a rendered document only; it did not test an account. The precise cause remains unconfirmed.

This candidate offers **Open post in Apple’s browser** after public lookup cannot expose the media. The user explicitly opens the standard system browser inside the Share extension, plays the post's video, then uses **Share → Kimiko’s Downloader**. A fresh save screen receives the current page and offers **Download to Photos** and **Download for Files** through the existing pipeline. Closing the browser only returns to the initial recovery screen.

The new share uses the post currently viewed, including any intentional navigation since opening the browser. It does not receive an implicit media callback tied to the initial post. The old Share-post WebKit controller remains only for legacy diagnostics in this recovery path.

A separate generic native probe passed all three integration cases, including ordinary standard Share from the browser nested inside an external app's Share extension. Its EAS build is `ae076f9c-cec6-4bb4-a282-c533f3201dd1`. It used a local fixture; it did not test this production binary, account sign-in, reuse of an existing Safari login or an X download.

## Release requirements

| Requirement | Status |
|---|---|
| Final browser-recovery design and implementation review | Pending |
| Current source and native-copy manifests | Pending freeze |
| Portable Linux input identity: 23 recorded files | Must match baseline; no new Linux run claimed |
| Apple portable core: 130 tests | Pending current run |
| Native diagnostics: 72 tests, including four live probes | Pending current run |
| Separate Photos permission UI preparation: one test | Pending current run |
| Simulator and arm64 device compilation | Pending |
| Existing icon catalog, source identity and IPA inspection | Pending |
| New unsigned IPA and verification archive | Not created |
| Actual X account sign-in and reported video download | Not verified |

The source keeps the existing app identities and Kimiko artwork. Quality preservation, original filenames when exposed, Photos saving and complete-media checks remain release requirements. General YouTube downloading is outside this candidate's scope.

The prior Linux summary records 129 passes, but its retained raw log is truncated and does not match the recorded log hash. The unchanged input check and historical summary are retained with that limitation. Fresh execution of all 130 Apple portable tests is still mandatory for this candidate.

The historical release notes named `RELEASE-NOTES-0.1.12.md` document the successful previous EAS build `403b7e83-4ceb-4348-8c6f-368b54542dba`; they must not be treated as 0.1.13 results. Update these candidate notes with the actual final scope, build identity, evidence and artifact hashes only after the new release passes its complete gate.
