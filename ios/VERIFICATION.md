# Verification status — 0.1.13 / build 14

**Status: preparation; source freezing and current Apple validation are pending.** Expected test counts in the native scripts are gates, not passing results. No successful Apple run or new IPA is claimed for this revision. A successful earlier build does not validate this update.

## Reported case

The earlier 0.1.11 extension received X post `2116279269261500626` directly from X, but public lookups returned no media. The 0.1.12 baseline added an exact-post page within the Share extension. Its Apple tests passed, including a live document-readiness check, but those tests did not attempt account sign-in. The user now reports that X rejected their first sign-in attempt in that browser and that this happened previously too. The message alone does not establish the cause or a retry interval.

## Current candidate and separate probe

After an X public lookup failure, this candidate waits for the explicit **Open post in Apple’s browser** action and presents `SFSafariViewController` inside the Share extension. Its standard **Share → Kimiko’s Downloader** action creates a new extension invocation with the current page's preprocessing result. That fresh invocation uses the existing Photos/Files pipeline. The old screen receives no media callback when the browser closes; it retains the original post for reopening.

The current-page handoff fixture deliberately uses a post other than the initial link. It checks that the new page's identity owns the offered media and that a separate explicit download action is required. Four updated recovery tests exercise presentation, dismissal, stale callbacks, cancellation and public-lookup policy. Two additional HLS regressions check complete fragment data and timestamp continuity. All production-candidate native execution remains pending.

The separate generic system-browser probe passed all three cases in EAS build `ae076f9c-cec6-4bb4-a282-c533f3201dd1`, including **external host → Share extension → system browser → standard Share → fresh extension preprocessing → clean return**. It used only a loopback fixture and no account credentials. Its frozen source tree is `3b5ebae1dd31d6046affafbf7ea2963cdcfdb566cdd754027be970b7b76c6f2b`. The preparation helper preserves the report and source manifest under `verification/system-browser-probe/` separately from product test evidence.

That probe did not run the production binary or establish X sign-in, Safari-session reuse or a live download. The old Share-post WebKit controller and its live readiness test remain legacy diagnostics; they do not validate the active system-browser recovery route.

## Required checks

The complete gate retains the previous HLS, media discovery, Photos, Share activation and transfer-recovery coverage, updates four recovery lifecycle cases, and adds two HLS regressions plus one current-page handoff fixture. Test totals must match the frozen expectations exactly, with no skips, failures or unexpected failures.

| Gate | Required tests | Current result |
|---|---:|---|
| Linux portable input identity | 23 files | Must match historical 0.1.12 inputs; no new Linux run claimed |
| Apple portable core | 130 | Pending current run |
| Native diagnostic suite | 72 | Pending current run |
| Native ordinary suite, without four live probes | 68 | Optional alternative; full release uses diagnostic suite |
| Separate Photos permission preparation | 1 | Pending current run |

It also requires:

- The separate Photos permission preparation test.
- Fresh portable core tests on Apple, with historical Linux evidence kept separately.
- Simulator app/extension/test compilation and arm64 iPhone app/extension compilation.
- Exact source manifests, identical staged resource bytes, matching 0.1.13/build 14 metadata and IPA structural inspection.
- Existing compiled icon catalog and six appearance renders, with unchanged source artwork.
- Native HLS fixtures preserving video and audio samples, timestamps and frame counts; corrupted, missing or overlapping source fragments remain rejected.

## Scope limits

Simulator fixtures verify controlled data and lifecycle behavior. They do not establish that the exact reported X clip was downloaded, that real X sign-in succeeded, or that iPhone Share-menu stability is fixed. A live page navigation probe also does not prove media download. These outcomes remain explicit phone checks after installing the new IPA.

The historical 0.1.12 Linux run summary records 129 passing tests, and all 23 recorded source/test input hashes match this candidate. The retained raw log is truncated and differs from the log hash in that summary, so it cannot independently reconstruct the prior run's full total. Preparation records that limitation and the checked input identity; it does not relabel the prior summary as a current Linux execution. The mandatory fresh 130-test Apple portable gate remains unchanged.

The 0.1.12 baseline passed 69 native tests, 130 Apple portable tests and one separate Photos preparation test in EAS build `403b7e83-4ceb-4348-8c6f-368b54542dba`. Its retained release notes and copied manifest describe that earlier source only. The current manifest and native checksum file must be frozen from the final reviewed 0.1.13 source; the copied versions are not valid preparation evidence for this candidate. Final successful build records and release notes, when created, supersede this preparation status without modifying the frozen native source.
