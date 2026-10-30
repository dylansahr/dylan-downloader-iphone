# Verification record — iPhone preview 0.1.10

## 0.1.10, app build 11 — browser discovery, Share icon and Photos delivery

**Status: IMPLEMENTED, NOT RELEASED. Verification is blocked and no 0.1.10 IPA is available.** Source is retained on the isolated build branch; `main` remains at the last verified 0.1.9 release, build #17. Its evidence and all earlier history remain unchanged below. A complete 0.1.10 gate, exact Photos byte/filename preservation and physical-device behavior are not claimed as verified.

### New user report and limits of the screenshots

The user reports that the installed update worked, then failed to detect a visibly playable X video. New screenshots `IMG_0364.jpeg` and `IMG_0365.jpeg` show the post and Safari's Share sheet, with no Save with Dylan entry visible. The user independently confirms the missing entry and requests that its white-box icon become the approved full-color Kimiko icon. They also require preservation of source quality/all frames and request Photos as the default video/GIF save destination.

The screenshots do not include the app's new no-video message, the exact post URL, the actual shared item representations or the extension installation state. They do not establish a unique root cause or reproduce the undisclosed source. The screenshots are treated as debugging evidence; their pictured account/media is not fetched or reproduced.

### Sharing eligibility and full-color icon

The 0.1.9 extension omitted `NSExtensionActivationDictionaryVersion`. Apple's [activation-key reference](https://developer.apple.com/library/archive/documentation/General/Reference/InfoPlistKeyReference/Articles/AppExtensionKeys.html) documents that the omitted/default version 1 requires all offered asset types to match. Version 2 permits a supported representation alongside unused preview types. The new rule uses version 2 and strict matching true while retaining one webpage/one web URL. It does not add text/image/movie eligibility or a catch-all predicate. The bounded input reader retains its existing page priority, URL validation and preview exclusion.

The same extension bundle now uses `com.apple.share-services`. Apple documents that Share extensions inherit the containing app's icon, while a custom Action extension requires a template image. Reusing the approved app icon provides the full-color Kimiko entry without altering the artwork, adding another extension/App ID or creating a separate icon. [Apple's extension guide](https://developer.apple.com/library/archive/documentation/General/Conceptual/ExtensibilityPG/ExtensionCreation.html) and [Share guide](https://developer.apple.com/library/archive/documentation/General/Conceptual/ExtensibilityPG/Share.html) also establish that the existing custom UIViewController and Safari preprocessing are supported. The entry moves to the Share sheet's app row, normally labeled Dylan Downloader; the inner window still says Save with Dylan.

Four new native tests inspect the embedded extension, its version/executable/strict activation configuration and matching preprocessing script; exercise a real URL provider with PNG/text representations while asserting the previews are not read; retain page-payload priority among mixed attachments; and reject preview/text-only input. They test bundled metadata and actual input handling, not iOS's private eligibility matcher. The configuration report explicitly records physical Share-sheet visibility as untested. Static project/IPA checks enforce the new extension point, icon inheritance and exact activation keys.

### Quality requirement

Read-only review found no encoder, video resize, target bitrate, frame-rate cap, time scaling or trim range. Complete downloads move the original downloaded file; HLS inserts the full track ranges and uses only native passthrough. Missing/truncated fragments fail, and capacity/unsupported-format errors do not silently select a lower-quality conversion. The retained native HLS test demonstrates 24 compressed input/output video samples with equal SHA-256 and codec, plus audio presence.

This evidence preserves the selected available source; it does not recover an uploader's undisclosed original. HLS selection ranks exposed resolution then bandwidth, not every possible frame-rate/codec tradeoff. Runtime output validation checks track presence, dimensions and duration, while the exact per-sample comparison is a fixture test rather than a production audit of every download. No transfer-engine edits were made solely for the quality assurance response.

### X player detection and exact-post recovery

The scanner now records whether a uniquely owned X player exists, how many were observed, and whether its source is pending or available. Safari preprocessing can wait up to two seconds for a missing article/player source to appear, completes once, and refuses to switch posts if navigation changes during that wait. It prefers an explicitly exposed complete MP4, then a trusted HTTPS HLS source, ahead of a blob URL. Recognized lazy-player containers can supply the existing strict GIF-poster mapping; ordinary thumbnails are never relabeled as videos.

If the exact page still lacks a downloadable video, `SafariPageRecovery` performs one bounded anonymous public lookup. Returned candidates must pass the exact-post and trusted-CDN validation again. No other post or image-only result can replace the requested movie, and a failed lookup retains the original page evidence without a retry. The native browser likewise keeps an observed stream or pending player visible even when public lookup fails; an actually empty snapshot retains the original rate-limit/error message. Its queue remains complete-file-only, with an explicit Safari recovery button for supported X streams.

The Share help screen checks only the app's own embedded extension, expected Share metadata, executable and scanner resource. It distinguishes missing, incomplete and included bundles. Included does not mean enabled or registered in iOS; the instructions direct the user to the app row's **More → Edit**, or to import the complete update with its extension kept. No private system settings are read or changed.

### Photos delivery and source filenames

For eligible media in the browser extension, **Download to Photos** downloads the original and then adds it to Photos after an explicit user tap. **Download for Files** remains a separate choice. Completed videos, GIFs and supported photos in the main app's Downloads list have **Save to Photos**, with **Share file** retained. Repeated taps are disabled while a Photos operation runs; a successful operation is remembered in that view/extension session to avoid duplicate additions. A failed import retains the downloaded file and offers retry or Files.

`PhotoLibrarySaver` requests only add-only access, triggered by the save action. It copies the original file to private temporary staging before awaiting permission, then supplies that file directly to `PHAssetCreationRequest.addResource`, sets its original filename and uses `shouldMoveFile = false`. It neither reads existing Photos assets nor creates a `UIImage`, flattens a GIF, trims a video or invokes an encoder. Cancellation is checked before commitment; after PhotoKit begins the transaction, the app waits for the real outcome because PhotoKit does not provide an import-cancellation API. See Apple's [asset creation documentation](https://developer.apple.com/documentation/photos/phassetcreationrequest) and [add-only access level](https://developer.apple.com/documentation/photos/phaccesslevel/addonly).

Download names now prefer a valid server-supplied or original URL filename, sanitize unsafe path characters, and preserve the source's name as closely as possible. Opaque names acquire the extension identified by the validated response format, so an MP4 is not left with a random unknown suffix. Both the app and browser extension share this policy. An assembled HLS file uses a stable post-based MP4 name because the playlist has no single original media-file name. The change is a filename correction, not a media conversion. No user-supplied media bytes or source-identifying metadata were added to repository fixtures.

### Quality labels and Snapchat video filtering

Candidate metadata can report dimensions, frame rate and bitrate. Quality labels distinguish source-reported information from URL hints and say when resolution is unknown. Display ordering ranks available reported/hinted quality while preserving distinct sources and existing selection IDs; it does not auto-select an unrelated movie or transcode it. Known response MIME types and extensions determine format labels, so an arbitrary identifier suffix is not displayed as a media format.

Recognized Snapchat `/t/` and `/spotlight/` pages use video-focused discovery before deduplication and candidate limits, excluding cover pictures, logos and other page images. The same filter is used for native HTML discovery and the shared browser scanner. This is scoped to recognized video URLs; generic photo downloads retain their existing behavior, and every Snapchat page is not claimed to be supported.

### Regression coverage and partial execution evidence

The source adds scanner fixtures for lazy players, HLS precedence, bounded hydration and exact-post isolation; core tests for diagnostic payloads, scoped fallback, filenames, quality metadata and Snapchat filtering; native tests for Share-bundle/input behavior and Photos resource handling; and nine recovery/UI-state tests. The latter preserve HLS/pending/blob evidence appropriately, keep a real empty-page rate limit, distinguish extension installation states, suppress repeated Photos taps, and retain the source file after a failed Photos add. New report labels include `safari-discovery-recovery`, `safari-extension-installation` and `photos-save-ui-state`. Build #19 recorded 44 passing native tests out of 46, with two failures. That is partial execution evidence, not a successful release gate. Exact Photos original-resource byte and filename checks remain pending, and no physical-phone outcome is inferred.

### Blocked Apple validation and runner isolation

[Build #24](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/41024332650), source `46f502db54becc13b8ae8dd0c2a7259906016585`, is the latest attempted validation and **failed in both attempts before any recorded runner work**. The source expects **109 portable and 46 native tests**; these are not successful execution totals.

| Attempt | Job ID | Reported duration | Available result |
| --- | --- | --- | --- |
| 1 | `123958744473` | 8 seconds | Failed; empty runner name and step list; no artifacts |
| 2 | `123960317121` | 10 seconds | Failed; empty runner name and step list; no artifacts |

Neither attempt ran native tests. Log retrieval returned `BlobNotFound`. Subsequent inspection of the GitHub Actions web annotation confirmed a billing/spending-limit hold before runner assignment. Validation is awaiting the included compute allowance reset or an explicit user decision on paid build time. No billing settings were changed and no further build was started. There is no 0.1.10 IPA or artifact digest to verify or deliver.

[Build #23](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/41023563995), source `905a99c70a68d63d85e3c5716bf9e79ec70ece64`, established a healthy iOS 26.1/iPhone 16 boot, then failed when Xcode rejected `UseDestinationArtifacts` as a physical-device-only option. It did not complete the release gate. Build #24 removes that unsupported test configuration and restores ordinary project/scheme `test-without-building`.

Repeated startup attempts on the hosted iOS 26.2/iPhone Air simulator encountered first-boot migration failures. The current workflow keeps Xcode **26.3** and the iPhone/device SDK **26.2**, while explicitly selecting **iOS 26.1 and iPhone 16** through `DYLAN_SIMULATOR_RUNTIME_VERSION` and `DYLAN_SIMULATOR_DEVICE_NAME`. It fails when that requested installed configuration is unavailable. Each run creates a fresh owned simulator; a strict boot gate permits only one bounded restart, rejects explicit migration failure even with a zero process status, and stops if the second boot is not clean.

The runner uses `build-for-testing`, then adds a read-purpose string only to the compiled Debug simulator host for synthetic Photos original-resource readback. The script installs and verifies that host, makes one full Photos grant before launch, and invokes the ordinary project/scheme `test-without-building` command. Xcode controls the supported simulator installation and launch sequence, and the native authorization report remains a required check of actual fixture access. No custom destination-artifact `.xctestrun`, live permission watcher or in-test grant mutation is used.

These runner permissions do not change release behavior: `PhotoLibrarySaver` still requests add-only access on the explicit save action, and the shipped app and Share extension must both omit the read-purpose key. The strict release inspection rejects its presence. Test fixture readback is confined to synthetic resources in the fresh simulator; user media, source identifiers and Photos-library content are not placed in repository tests or documentation. No gate or assertion is credited as passed until the real run and required reports succeed.

### Required release and device checks

Release remains blocked by the confirmed Actions billing/spending-limit hold. After the included compute allowance resets, or the user explicitly decides to enable paid build time, run the complete unchanged gate, including the pending Photos original-byte/filename fixtures. Only a successful run may supply the final built source, actual passing counts and IPA. That IPA must then match its build checksum/source evidence and contain the updated Share extension, add-only production privacy declarations and reviewed icon. Until those checks complete, keep verified 0.1.9 as the main release and do not label the implemented source as an installable update.

Physical checks remain: update the existing app while retaining its extension, find the Kimiko entry in Safari's app row, share the same post, verify its complete video/audio/timing, grant add-only Photos permission if offered, and inspect Photos or the explicit Files fallback. No physical-phone success is claimed from metadata or synthetic fixtures alone.

## 0.1.9, app build 10 — Safari X fMP4 HLS downloads

**Version 0.1.9/build 10 is verified and ready for personal signing.** Build #17 passed 82 portable tests, 24 native tests and six icon renders, with zero test failures. Independent downloaded-IPA, source-hash, bundle and compiled-icon checks also passed. Physical-phone behavior and the user's undisclosed X manifest remain unverified. Historical 0.1.8-and-earlier evidence is retained unchanged after this section.

### Reported failure and scope

The user reports installing 0.1.8. Their October 29 screenshots (`IMG_0362.png` and `IMG_0363.jpeg`) show **Save with Dylan**, **Open page scanned**, the **X video · playback stream** row and the 0.1.8 version label. This establishes installation and Safari page-preprocessing activation on the physical phone. The code produces that row for a secure X CDN URL classified as a stream; blob-only media has a different label. The screenshot does not reveal the URL, manifest type, codecs or contents, and no exact-post reproduction is claimed.

The 0.1.9 change adds a foreground Safari-action path for the selected X post's unencrypted, completed fMP4 HLS video. A master playlist's declared resolution/bandwidth determines the video selection, paired with that variant's default audio rendition. Source initialization data and fragments are assembled locally, and native passthrough export produces MP4 without re-encoding compressed tracks. A bare media playlist only describes its own rendition; it does not disclose every higher-quality or separate-audio choice.

The approved native icon assets, existing scanner, exact-post ownership checks, credential boundaries, app identifiers and saved-data layout are retained. The main app's browser/background queue does not gain stream assembly. MPEG-TS HLS, DASH, blob-only media, encrypted or unfinished/live playlists, and unsupported timeline or initialization changes remain explicit failures. The action must remain open through transfer/export; no background HLS guarantee is made.

### Primary-source design basis

- [Apple's fMP4 authoring session](https://developer.apple.com/videos/play/wwdc2020/10011/) describes initialization (`ftyp`/`moov`) followed by fragment (`moof`/`mdat`) pairs and permits those segments in one file. The implementation therefore creates local assets before native export.
- [RFC 8216](https://www.rfc-editor.org/rfc/rfc8216.html) defines initialization maps, variant/audio relationships, byte ranges, encryption markers and discontinuities. Unsupported features must be rejected rather than silently omitted.
- [Apple's passthrough preset](https://developer.apple.com/documentation/avfoundation/avassetexportpresetpassthrough) preserves the asset's current format where permitted; compatibility and completed output still require validation. It is not returned by the general compatible-preset enumeration. [Apple's transform guidance](https://developer.apple.com/library/archive/qa/qa1744/_index.html) explains preserving track transforms during passthrough.
- [Apple's export guide](https://developer.apple.com/library/archive/documentation/AudioVideo/Conceptual/AVFoundationPG/Articles/05_Export.html) excludes reading an HTTP live stream directly with AVAssetReader. [Offline HLS downloading](https://developer.apple.com/videos/play/wwdc2020/10655/) targets offline playback and does not itself establish a shareable MP4 export.

### Manifest-only X research

Public, non-adult technical examples were selected from yt-dlp's own issue tracker, not the user's pictured post/account. The Earth-orbit source appears in [issue 17105](https://github.com/yt-dlp/yt-dlp/issues/17105), and the gaming-video example in [issue 17738](https://github.com/yt-dlp/yt-dlp/issues/17738). Requests retrieved text playlists only; **no video, audio or initialization-segment bytes were fetched**. The successful captures support fMP4 as a contemporary X format without proving the user's exact source uses it.

| Captured playlist | Result | SHA-256 |
| --- | --- | --- |
| Earth master | Four declared H.264 variants, 480×270 through 1920×1080; no audio group; video-only codec declarations | `ff8e064dce9054ac95245810c594f5db73b7bcab0dc9d697a79dc1405f850c08` |
| Earth 1920×1080 media | One MP4 initialization map, 17 `.m4s` segments, 50 seconds, ENDLIST, no encryption or discontinuity | `08e60b383fd03209b8c98e815ba2a30a3ba154eabea822cd7237fce941f44e44` |
| Gaming 720×1280 media | One MP4 initialization map, 10 `.m4s` segments, 29.4 seconds, ENDLIST, no encryption or discontinuity | `af0863d1b84b9b02b71cda3def8656ceefcc81bea55beb7362856adcef9cd27d` |

The origin-only `Referer: https://x.com/` succeeded for both media captures on **October 29, 2026 at approximately 11:02 PM CDT**. Some requests returned 403, including an Earth master retry and the gaming audio playlist. Earth media also returned 403 once with a full-page Referer after an earlier success, so no universal header-based fix or availability guarantee is inferred. The gaming issue's successful download log documents separate video and 128 kbps audio; the audio manifest itself was not independently retrieved successfully. No full-post Referer, cookies or authenticated session is required by the new design.

### First build and test-evidence repairs

[Build #16](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/41001439904), source `dd06517f6b9928057d0b900345ca3c4c44c73d48`, passed all six native icon renders, then executed all **24 native tests: 22 passed and two failed**. The 15 existing tests and seven of the nine new HLS tests passed. After slow fresh-simulator startup, actual native test execution took **24.84 seconds**. Both failing success fixtures completed MP4 assembly and track/duration checks before the test's `compressedVideoSamples` helper attempted to unwrap a nil `CMBlockBuffer` at its then-line 228. The gate stopped correctly; **no IPA was produced**.

The test helper now recognizes only valid, data-ready marker buffers with zero samples, zero bytes and no image payload. Every real compressed-media sample still requires valid, ready data and a nonempty block buffer. The tests retain the **24-frame count, exact compressed-sample SHA-256 comparison and codec check**; no production transfer/remux code changed. The repaired `RuntimeTests/HLSVideoDownloadTests.swift` SHA-256 is `72c4bb33a5fd482512c39b5e7cebd46fb69cd6a94bfd2e40fd9f4dff92cb447c`; production `HLSVideoDownload.swift` remains `f4def6e9b1a57662d1c99db00b9cef60a475d7e9e089d70bdd4ab5a32dc07a26`.

A separate evidence-parser repair in `scripts/test-browser-runtime.sh` replaces a greedy JSON regular expression with `JSONDecoder.raw_decode`, reading exactly one JSON object after each report marker. WebKit stderr had been interleaved around the otherwise complete `shared-url-input` report. A local check against the actual build #16 line recovered its original values. Required report labels are unchanged, and build #16 still lacks the HLS success report because those tests failed. This repair changes build-evidence handling only. Script SHA-256: `03ffe6e3f63c2ee74eaa931755df34c957a86751f5f75dcdd2e1843756f6f11a`.

[Build #17](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/41002874603) passed the corrected complete gate at source `927b2f763bbfd3df281ecd1d4725302a1f6a5fd1`. The release adds **16 portable parser/policy tests and nine native HLS tests** to the retained suites; neither repair changes production transfer/remux code.

### Successful Apple build and native stream evidence

Run `41002874603`, job `123891070691`, completed successfully on **October 29, 2026 at 11:37:14 PM CDT**, after starting at **11:26:08 PM CDT**, a duration of **11m6s**. Source tree: `7bc2a5f833ab3c644093037c790ce5423376523a`. All **82 portable tests and 24 native simulator tests passed: 106 tests, zero failures**. The app and Save with Dylan extension compiled for both simulator and iPhone SDKs, all six native icon renders passed, and packaging and strict IPA checks completed. The toolchain was Xcode **26.3 (`17C529`)**, Swift **6.2.4**, with iPhone SDK **26.2**. Build-record timestamp: `2026-10-30T04:36:58.959791+00:00`.

The native `hls-vod-passthrough` fixture assembled a **2-second, 160×90 MP4 with one video track and one audio track**. It selected the highest advertised variant and used credential-free requests. The output retained **24 compressed video samples**, matching the 24 input samples, with identical SHA-256 `c61c1581e2387d0e20bbce63e3745e4e3daaef99e0dfabd6b713e0728f953953` and matching codec. Four valid empty markers were observed on each side and excluded from the media-sample digest. The report records `fixtureOnly`, `highestAdvertisedVariantSelected`, `allRequestsCredentialFree` and `videoSamplesUnchanged` as true. These results demonstrate local synthetic-source assembly, audio presence and unchanged compressed video; they are not a live download of the user's X post.

| Private build artifact | ID | ZIP bytes | SHA-256 |
| --- | ---: | ---: | --- |
| Unsigned IPA and build record | `12954990367` | 7,149,980 | `04de2cdac4203dbef4aa39a536a50e56a8fbb18d79a383f8a12f5f0d3677435f` |
| Native icon evidence | `12954571534` | 10,280,930 | `903ecdc65cb13c68a987cfd8ca92d346a8d9de33cdf155baef90c57430ebd42d` |
| Runtime evidence | `12954431727` | 184,775 | `81051df2401125a95515a56f09dd6dd7595b9f4ac16e46c0c172c1410e67a0cf` |

The IPA artifact expires **November 5, 2026 at 10:37:01 PM CST**, native icon evidence at **10:37:05 PM CST** that day, and runtime evidence on **October 30, 2026 at 11:37:03 PM CDT**. These are artifact ZIP digests, distinct from the inner IPA checksum below.

### Downloaded IPA verification

`DylanDownloader-0.1.9-unsigned.ipa` is **7,132,098 bytes**, SHA-256 **`5b5e3ed30cb4d072b1c7e4ae27f27c65f96c595ee546eff5ce4ac4923e8edd0b`**. The downloaded artifact ZIPs matched their recorded lengths and SHA-256 digests and passed archive CRC checks. The inner IPA matched `SHA256SUMS` and its build record; independent inspection confirmed both unsigned arm64 bundles at **0.1.9/build 10**, the existing app/extension identifiers, embedded action configuration, shared JavaScript/privacy resources and compiled native icon.

All **20 production-source hashes** match source `927b2f763bbfd3df281ecd1d4725302a1f6a5fd1`. Relative to 0.1.8, the only new or changed production files are `HLSPlaylist.swift`, `HLSVideoDownload.swift`, `ActionViewController.swift` and `SafariDownloadTransfer.swift`; there are no production-source deletions. All **13 icon/source-asset hashes are unchanged**, and all **six native icon PNGs match the reviewed 0.1.8 output byte for byte**. The actual IPA's compiled catalog SHA-256 is `f1d73b7a955400fb17f0605779af9f6b96c868e92eb28c1c4df1ede783683be0`; its native layered hierarchy and dark appearance passed inspection. The downloaded HLS runtime evidence agrees with the successful log and the sample-preservation result above.

### Release gate and remaining device checks

The completed Apple gate retains earlier browser/input/core coverage, simulator and device app-and-extension builds, strict IPA inspection and all six native icon renders, with additional parser and native transfer/remux coverage. Independent downloaded-file checks passed, and the unsigned IPA is ready for personal signing. Earlier passing counts below apply only to their recorded releases.

The remaining physical-phone check is to update with the verified 0.1.9 IPA, keep Save with Dylan, share the same individual post through Safari's page menu, and confirm a complete exported MP4 with expected picture, audio, duration and synchronization. Cancel, interruption, unsupported-format errors and Files export also require device checks. The original screenshot's undisclosed manifest remains unverified.

## 0.1.8, app build 9 — dark and Liquid Glass icon appearances

The user requested that the existing picture’s white background become black in dark mode and support Liquid Glass or a transparent appearance. The new native `DylanDownloader/AppIcon.icon` keeps the character in a transparent foreground layer and specifies separate white default and black dark backgrounds. Clear and Tinted appearances are produced by the system’s Mono rendering. The white fur and costume details remain foreground artwork.

The authored background-removal asset is preserved at `resources/AppIcon-foreground.png`; the committed native layer is `DylanDownloader/AppIcon.icon/Assets/Dylan-character.png`. The canonical RGBA artwork is prepared on a 1024x1024 canvas with a transparent safety inset; the regeneration script copies those exact bytes into the native icon package. The original opaque `resources/AppIcon-source.png` and eight catalog images remain as legacy references. The `.icon` resource is authoritative, and Xcode generates older-system fallbacks. Native glass rendering is not expected to match the old flattened PNG pixel for pixel.

Only icon assets, their project/build/validation helpers, version/build metadata, these release records and the test-only WebKit readiness setup described below change. The app remains Dylan Downloader; `app.dylan.downloader` and `app.dylan.downloader.safari-action` are retained. All 18 production Swift/JavaScript hashes match verified 0.1.7. The minimum supported system remains iOS 17. Dark icon customization requires iOS 18 or later, and Clear requires iOS 26 or later.

Appearance selection belongs to iOS: hold an empty Home Screen area, tap **Edit → Customize**, and choose **Auto** for light/dark switching or **Clear → Light, Dark, or Auto** for the translucent style. Installing the app does not select a global Home Screen style. The Clear appearance is an iOS-rendered translucent tile, not an independently forced fully invisible background. See [Apple’s customization guide](https://support.apple.com/en-gb/guide/iphone/iph385473442/26/ios/26) and [Icon Composer documentation](https://developer.apple.com/documentation/xcode/creating-your-app-icon-using-icon-composer).

### Artwork preparation

The built-in image-editing tool performed background extraction from the approved 0.1.7 artwork. The final prompt requested background removal only, preserving the character, white foreground fur and costume areas, colors, linework, scale and composition; transparent outside/background gaps; clean silhouette edges without speckles or halos; and genuine RGBA output without added graphics or effects. The selected output was technically resized from its returned 1254px canvas to 992px and centered on a 1024px transparent canvas with a 16px safety inset. No white-to-black recoloring was baked into the foreground. `resources/AppIcon-foreground.png` and `DylanDownloader/AppIcon.icon/Assets/Dylan-character.png` are the identical canonical output; the generated source image remains available separately from the project. Appearance colors and glass are controlled by the native manifest and Apple renderer.

### First build attempt and catalog-check correction

[Build #13](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/40994015328), source `02731e148467554c117ae329a551dc6fefb21b43`, exported all six native icon renditions, passed **15 native simulator tests** and **66 package tests**, and compiled the app and extension for both iOS SDKs. It stopped before producing an IPA because the new catalog verifier expected an explicit icon-stack asset-type label. On this macOS 15 runner, `assetutil` reports `DumpToolVersion` 918.8 while the Xcode 26.3 catalog uses CoreUI 972; the dump labels the six composition records `Unknown`.

Inspection of the actual catalog established three `AppIcon` roots and three `AppIcon/Group` nodes for the default, Dark and Tintable appearances, a separate nonopaque 1024px ARGB character image, and independent white/black materials. The corrected verifier requires that complete hierarchy, foreground, materials and compatibility images; it does not accept arbitrary `Unknown` records. A focused check accepted the actual catalog and rejected flattened-only data, a missing dark group, and an opaque character layer. No app code or icon artwork changed for this correction.

The Default, Dark, Clear Light and Clear Dark native renders from build #13 were visually reviewed. Background samples were `[255, 255, 255]` for Default and `[0, 0, 1]` for Dark; the Clear renditions showed the native translucent treatment. The 13 icon/source-asset hashes and 18 production-source hashes matched the expected files. These are native-render and compiled-catalog checks, not a physical-iPhone appearance test.

[Build #14](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/40995242378), source `f9801368e609210a2d7b935e8cd211ee271370be`, then ran the complete release gate with the corrected catalog verifier. Both attempts stopped at the simulator startup timeout described below; neither produced an IPA.

### Simulator retry on build 14

Build #14, attempt 1, used the corrected checker at source `f9801368e609210a2d7b935e8cd211ee271370be`. All six native icon renders passed again. The iPhone Air / iOS 26.2 simulator completed 14 of 15 native tests, but the existing `testProductionSwiftUIViewGivesTheBrowserANonzeroFrame` test encountered `BrowserRuntimeHarness Code=2: Timed out waiting for WebKit JavaScript`. The same unchanged test had passed in build #13. Packaging correctly stopped; no IPA was produced or presented as verified. The fresh-runner retry used the same source and all the same required checks, without increasing timeouts or disabling assertions.

### Repeated startup timeout and test-harness repair

Build #14, attempt 2, again hit the same production-view JavaScript startup timeout while the other 14 native tests and all six icon renders passed. This reproducible timing dependency was confined to the test querying a newly created blank WKWebView before its WebContent process was ready. The layout test now loads a self-contained local `about:blank` readiness document in both its production view and native reference view, then waits for a new native document commit and loading completion before comparing user agents. The new readiness phase has a 10-second bound and fails hard if not satisfied; the existing five-second JavaScript watchdog is unchanged. All 15 test methods and all 57 XCTest assertions remain, including the original visible-frame and native-identity checks. No production Swift/JavaScript or icon assets changed. Runtime test source SHA-256: `363a5894f929967a5e2cdf83fd49e1f038214a95f4e2704b13b35bd3222c27f0`.

### Successful build and downloaded-artifact evidence

[Build #15](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/40997305597), run `40997305597`, job `123873302570`, built source `6c2695c246be711fc5261239547024cdc2f8e03a` and completed successfully on **October 29, 2026 at 10:35:43 PM CDT**. It started at 10:25:34 PM CDT and took **10m9s**. This run passed on its first attempt following build #13’s verifier issue and build #14’s two simulator startup failures described above.

- **66 package tests** and **15 native simulator tests** passed with zero failures. All 15 test methods and 57 XCTest assertions were retained.
- The app and Save with Dylan extension compiled successfully for both the simulator and iPhone SDKs; native icon catalog checks and strict IPA inspection passed.
- Xcode **26.3 (`17C529`)**, Apple Swift **6.2.4**, iPhone SDK **26.2**, and an iPhone Air simulator on iOS **26.2** were used.
- All **18 production-source hashes** and **13 icon/source-asset hashes** matched the downloaded build record and prepared files. Production Swift/JavaScript remains identical to verified 0.1.7.

| File | Bytes | SHA-256 |
| --- | ---: | --- |
| `DylanDownloader-0.1.8-unsigned.ipa` | 7,021,717 | `0ff81a3b02f7aa34158e77fedc3cf4cbe825bd08c6f9e681551705ccbd7f6a88` |
| IPA artifact ZIP, build #15 | 7,038,682 | `1cd14e200ecdbf2ad1d8ecc6c025dac39d255ef08659c865705d4229643145a5` |
| Native icon evidence artifact ZIP, build #15 | 10,280,929 | `ae763319c22abc2174f1e76c969d174727add99ef7b0b4a12f7c8e2aaf51a1ad` |

The downloaded outer archive matched its recorded size and checksum. The inner IPA matched `SHA256SUMS` and the build record; strict local inspection confirmed both unsigned arm64 bundles, **0.1.8/build 9**, the existing identifiers and extension configuration, matching shared JavaScript/privacy resources, and the compiled primary icon.

The actual IPA’s `Assets.car` SHA-256 is `a6877d6ab0c9aa56cc7d5db31b6de48142b53db588331655c5c460140c1d74a7`, matching the build record. Its complete light/dark/mono layered hierarchy, independent nonopaque 1024px character image, white/black background materials and compatibility images passed the corrected catalog check. Apple’s native renderer successfully exported Default, Dark, Clear Light, Clear Dark, Tinted Light and Tinted Dark at 1024x1024. All six PNG files exactly match the already reviewed build #13 outputs, including the demonstrated white-to-black backgrounds and Clear treatment.

IPA artifact `12952327081` expires **November 5, 2026 at 9:35:33 PM CST**. Native icon evidence artifact: `12952352020`. Build-record timestamp: `2026-10-30T03:35:31.961347+00:00`. The unsigned IPA is ready for personal signing through the user’s existing AltStore setup with the Save with Dylan extension retained.

Personal AltStore signing, physical iPhone installation, automatic light/dark Home Screen switching, Clear rendering and actual media downloading on the user’s phone remain unverified. The completed checks establish native rendered and compiled-asset evidence, not a physical-phone test.

## 0.1.7, app build 8 — approved picture as app icon

The user supplied a new JPEG and explicitly requested using it as the app icon after downloading 0.1.6. This supersedes the earlier icon deferral. The picture is fitted in full onto a 1024x1024 opaque white square, without a crop, with 32 pixels of top/bottom margin. The canonical PNG contains pixels only; source EXIF metadata is not retained. All eight catalog sizes are generated from this approved square artwork.

Only icon assets, their generation/validation/build-record helpers, version/build metadata and release documentation change. The app remains Dylan Downloader; `app.dylan.downloader` and `app.dylan.downloader.safari-action` are retained. All 18 production Swift/JavaScript hashes must match the verified 0.1.6 release. No media-discovery, authentication, storage or transfer change is included.

The old hardcoded glyph generator is replaced with an explicit artwork resizer. Regeneration requires Pillow, but normal builds use committed PNGs and remain independent of Pillow. The source must be a 1024x1024 opaque RGB PNG and match the marketing icon. The old SVG is retained as a legacy reference; it is not used to generate or package the new icon.

Local project generation, metadata checks, icon dimensions/CRCs, and visual review at 1024px and 180px passed. [Build #12](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/40989979175) passed **66 package tests** and **15 native simulator tests**, with zero failures. Both the app and Save with Dylan extension compiled for simulator and iPhone. The downloaded IPA passed its checksum and structural checks, all 18 production-source and 10 icon/source-asset hashes matched, and the compiled primary icon matched the approved artwork pixel for pixel.

### Actual build and artifact evidence

- Build source: `5cf29b93128c4eefaefd3705eb5185009ce138a6`; approved icon/source commit: `24e4f52fe79aa6cbea3ca8ecb551181b0f7e671b`. The difference is the exact-branch trigger for this one build; main retains its manual-only workflow.
- Run `40989979175`, job `123849757569`, first attempt, conclusion `success`. Completed **October 29, 2026 at 9:19 PM CDT**, in **10m57s**.
- **66 package tests** and **15 native simulator tests**, zero failures; native execution reported `TEST SUCCEEDED`, and both SDK compilations reported `BUILD SUCCEEDED`.
- Xcode 26.3 (`17C529`), Swift 6.2.4, iPhone SDK 26.2, iPhone Air simulator with iOS 26.2.

| File | Bytes | SHA-256 |
| --- | ---: | --- |
| `DylanDownloader-0.1.7-unsigned.ipa` | 1,747,969 | `4b7e537f21202ff4c9b1a094b77d16a768af61c8802a1b740e02387f0b000591` |
| `DylanDownloader-iPhone-build-12.zip` | 1,753,665 | `56752eb568eb538aa1f64ee910fd7d78d72f3d1ce358a027e69c4ac27359d1d5` |

The downloaded outer archive matched GitHub's digest/size and passed safe-member and CRC checks. The inner IPA matched `SHA256SUMS` and its build record. The committed `inspect_ipa.py` passed against the downloaded file, confirming both unsigned arm64 bundles, version/build metadata, extension configuration, shared resources and the compiled primary icon. All 18 source hashes and 10 icon/source-asset hashes match the prepared release. The 18 production code hashes also match verified 0.1.6 exactly.

### Compiled icon verification

The actual IPA member `Payload/DylanDownloader.app/AppIcon60x60@2x.png` is an Apple CgBI PNG. A local verifier checked its chunk CRCs, reversed raw DEFLATE and PNG row filtering, converted opaque BGRA to RGB, and compared all decoded 120x120 pixels with the committed `Icon-120.png`. Every pixel matched; the decoded icon was also visually inspected.

- Compiled PNG SHA-256: `3f87381b63582a263cce1c308b4e96b4a086677acae84ac026f2434a5fd944b7`.
- Decoded RGB pixel SHA-256: `933a36959109773f05582045768a2a19fae680982bf36d96c48be277c616087e`.
- Canonical 1024px artwork SHA-256: `ef3bb78a5408438f4bd7bbc03fb8f8cef07dbe0e010d09faa267f91d7dbe8059`.

IPA artifact `12949326773` expires **November 5, 2026 at 8:19 PM CST**. Runtime artifact `12949197385` is 162,121 bytes, SHA-256 `0fe402f0a65c872755f18c12e13dc221134a9d3292ced9fa551f3fcf5da3f226`, with one-day retention. Build-record timestamp: `2026-10-30T02:19:42.155096+00:00`.

The user has downloaded but has not yet tested 0.1.6. Personal signing, installation, Home Screen appearance and actual media downloading on the user's physical iPhone remain unverified. No new extraction, authentication or transfer behavior is claimed.

## 0.1.6, app build 7 — clear sharing instructions

The user's approximately 52-second screen recording on October 29 shows **Save with Dylan** opening from Chrome and reporting the existing anonymous X lookup failure. That error uniquely identifies the URL-input path. Later, Safari is used with X's in-page **Share post via…** menu; the action again says it is looking up a link. The recording ends before that lookup's result and does not demonstrate a Safari page-preprocessing failure or a successful media download. Physical URL-share activation is observed for the prior installation; this new build's installation remains untested.

Version 0.1.6 shows **Link shared** for URL input and **Open page scanned** for valid preprocessing input. It gives the exact Safari control path: page-menu button to the left of the address bar → Share → Save with Dylan, or the toolbar Share button in other layouts. URL-only failures no longer instruct the user to repeat the same ambiguous sharing action. Source discovery, authentication, video selection and transfer logic remain unchanged. No authenticated-Chrome or universal-video fix is claimed.

This release retains the existing app icon. On October 29, the user explicitly deferred the custom icon change. No custom artwork is included. Icon hashes record the existing committed assets and SVG source.

[Build #11](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/40985499050) passed **66 package tests** and **15 native simulator tests**, with zero failures. Both the app and Save with Dylan extension compiled for simulator and iPhone. The downloaded IPA passed structural and checksum validation; all **18 production source hashes** and **10 original icon/source-asset hashes** matched the build record.

### Actual build and downloaded-file evidence

- Source commit: `425c47bb75e5aea9896957270313cd85e83464a6`; run `40985499050`, job `123835442097`. Production code is identical to main's reviewed `4b0079b42d0548cd8b6a433c58c5f726f3d7726b`; only the isolated branch's workflow trigger differs.
- **66 package tests:** 25 core/file tests, 8 page parser tests, 12 shared-link tests, and 21 X/input tests; zero failures.
- **15 native tests:** 3 live public-navigation probes and 12 deterministic browser/scanner/shared-input tests; zero failures. Both SDK compiles reported `BUILD SUCCEEDED`, and native execution reported `TEST SUCCEEDED`.
- Xcode 26.3 (`17C529`), Apple Swift 6.2.4, iPhone SDK 26.2, and iPhone Air simulator with iOS 26.2.
- Run completed on October 29, 2026 at **8:34 PM CDT**; its recorded start-to-completion interval was **11m17s**. It passed on the first attempt with all existing gates retained.
- The live X probe returned HTTP 200, committed once, rendered the exact post's sign-in page, and reported zero navigation failures and zero videos. This verifies page loading and does not establish account sign-in or media access.

| File | Bytes | SHA-256 |
| --- | ---: | --- |
| `DylanDownloader-0.1.6-unsigned.ipa` | 791,692 | `0d569d74c20b9ab0ec2f38bd663d424208cc1997cc54a98457e256f0c45f560c` |
| `DylanDownloader-iPhone-build-11.zip` | 797,381 | `9d00990fea7a28fa752d3a873fae16543f9003287719a72cb012ca64c7eeffa5` |

The downloaded outer ZIP matched GitHub's digest/size and passed safe-path/member/CRC checks. The inner IPA matched `SHA256SUMS` and the build record. Running the committed `inspect_ipa.py` locally confirmed both unsigned arm64 executable bundles, version/build identifiers, the retained Save with Dylan extension, compiled primary icon, matching JavaScript/privacy resources, and absence of unexpected bundles, signing profiles, or tests. All 18 source hashes and 10 original-icon/source-asset hashes were independently compared with pinned repository bytes.

IPA artifact `12947491578` expires on November 5, 2026 at **7:33 PM CST**. The runtime artifact is `12946579184`, 161,735 bytes, SHA-256 `fe5577c7ae43ce4c9e6e1993850eab08c4223c07c7b63030df0d22b70eb76077`, with one-day retention. Build-record timestamp: `2026-10-30T01:33:55.817252+00:00`.

A single exact-branch push trigger launched the authorized build because the source connector did not expose dispatch. It did not add automatic builds to main. The user's actual Safari page scan, media download, Files export, personal signing, physical iPhone behavior, X account login, and live Instagram Reel download remain unverified.

## 0.1.5, app build 6 — Chrome URL sharing

The user requested saving videos through Chrome's iPhone Share menu. The action now accepts the public URL attachment shape used by Chromium's iOS sharing code, while keeping valid Safari-style preprocessing payloads as the preferred input. URL-only shares use bounded public discovery; browser login is not transferred. A direct file or publicly exposed video may work, but no universal-player, streaming-assembly, DRM or authenticated-Chrome claim is made.

[Build #10](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/40950599988) passed **66 package tests** and **15 native simulator tests**, with zero failures. Both the app and Share action compiled for simulator and iPhone. The downloaded IPA passed checks for its metadata, executable bundles, shared resources and checksums; all **17 production Swift files plus the shared JavaScript** matched the build record. Build #10 completed successfully on **October 29, 2026 at 3:47 PM CDT**. The first attempt passed; there were no reruns or weakened checks.

### Actual build and test evidence

- Source commit: `fe56a456408f9781807f354b42516aa7be013394`; run `40950599988`, job `123717393951`.
- **66 package tests:** 25 core/file tests,8 page-scanner parser tests,12 shared-link tests and21 X/input tests; zero failures.
- **15 hosted native tests:** 3 live public-navigation probes and12 deterministic browser/scanner/shared-input tests; zero failures. All15 required evidence reports were present.
- New native reports: `shared-url-input` (NSURL and NSString representations, signed URL preserved), `shared-page-precedence` (one page candidate preferred over a different URL), `shared-input-invalid` (six rejected cases), `shared-input-cancel` (cancellation and timeout), and `shared-link-video-policy` (one video found after300 ignored pictures).
- Simulator and iPhone app/action builds both reported `BUILD SUCCEEDED`; native tests reported `TEST SUCCEEDED`.
- Xcode26.3 (`17C529`), Apple Swift6.2.4 in Swift5 language mode, iPhone SDK26.2, iPhone Air simulator on iOS26.2.
- Total workflow10m12s; job10m8s. The simulator's startup migration message did not prevent successful native execution. Existing Swift5 concurrency and AppIntents metadata warnings were nonfatal; no new shared-input compiler error occurred.

The native input fixtures exercise actual `NSItemProvider` loading, but do not launch Chrome or use an authenticated account. Existing native WebKit and public X navigation probes remained required; the public X probe's visible sign-in page is not evidence of media access.

### Downloaded artifact validation

| File | Bytes | SHA-256 |
| --- | ---: | --- |
| `DylanDownloader-0.1.5-unsigned.ipa` | 789,526 | `1024ca0a2793469a67c830525b91ecdb8385029a215f8cf17424a35038aab659` |
| `DylanDownloader-iPhone-build-10.zip` | 793,794 | `b5b3d8fa8383a0d88c3c5c3d2257c79d73d093c0a6fd0dd6d95ed1629f32f028` |

The outer archive's GitHub digest/size, CRCs, safe member paths, inner IPA checksum, `SHA256SUMS`, release version and source-commit record all agree. Both executable bundles are unsigned arm64 with the unchanged IDs, matching0.1.5/build6 metadata, matching JavaScript/privacy resources, no unexpected bundle, no provisioning profile and no XCTest bundle. All18 production source hashes match the local built source.

The [IPA artifact](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/40950599988/artifacts/12932405819), ID12932405819, expires **November 5, 2026 at 2:46:59 PM CST**. Runtime artifact12930594762 is162,435 bytes with SHA-256 `e48c547fdb57d850ad3797c1ddc1943529752d0d13396e75a1e81bfc5d51e6f4` and one-day retention. Build record timestamp: `2026-10-29T20:46:57.004337+00:00`.

### Remaining device checks

Personal AltStore signing with the extension retained, Chrome/Safari Share-menu activation, any Chrome preprocessing delivery, actual authenticated media downloading and Files export on the user's phone remain unverified. The extension does not inherit either browser's login, repair embedded X login, assemble playback streams, or claim live Instagram Reel success. It remains a foreground download flow. The final documentation update changes only README, BUILDING and VERIFICATION; the shipped source is the commit above.

## 0.1.4, app build 5 — Safari Share download action

[Build #9](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/40946539103) passed **54 package tests** and **10 native browser/scanner tests**, with zero failures. The containing app and Safari action compiled for simulator and iPhone. The downloaded IPA passed structural, embedded-extension, shared-resource and checksum checks; all **15 production Swift files plus the shared JavaScript** matched the build record. Build #9 completed successfully on **October 29, 2026 at 3:16 PM CDT**. Physical Safari Share invocation, personal signing and the user’s authenticated download/export remain unverified.

### Evidence and design

After installing the newer interface, the user supplied `IMG_0318.png` and `IMG_0319.png`: public X lookup returned no usable media, and X's embedded sign-in page showed a temporary-login restriction. The user then confirmed that signing in normally in Safari succeeds. This narrows the observed failure to the app/browser context rather than proving an account-wide login lock; it does not establish the exact restriction mechanism.

Version0.1.4 adds **Save with Dylan**, a user-invoked Safari Action extension. The page preprocessor inspects the already accessible Safari document. It returns bounded media metadata without cookies, credentials, body text, resource-timing history or extra website requests. The extension's foreground file transfer is cookie-free and saves a selected complete source through the Files picker. No session is imported into WKWebView, and the embedded X login issue is not claimed to be repaired.

The existing X article ownership and trusted-media rules are shared by both callers in `SafariMedia.js` and `PageMediaDiscovery.swift`. X GIF/MP4 sources may work when exposed; unsupported streams remain marked unsupported. Reel sources require a choice and covers are excluded. Actual file validation rejects HTML/login/error data, incomplete bytes, and images masquerading as video. Original downloaded bytes are not transcoded.

### Required validation

- Portable Core tests for malformed, mismatched, ambiguous, bounded and correctly scoped page snapshots, alongside existing discovery/storage tests.
- Native WebKit fixtures that exercise the packaged JS: exact X post versus replies/quotes/avatars, preserved signed MP4, GIF poster mapping, ambiguous/missing post, login page, stream-only player, Reel cover filtering, and Safari `run`/main-app `scan` parity.
- Existing production browser layout/navigation and live public-page regression gate.
- Complete simulator and Release iPhone builds with extension-safe API enforcement.
- Strict IPA inspection of the containing app plus exactly one expected `.appex`, both arm64 executables, matching metadata/versions, shared JS and privacy resource, source hashes and safe archive paths.

### Completed Apple build and artifact validation

- Run **40946539103**, job **123703284132**, source [`bec6223e46628b9276e5a7b0216088b80006dc33`](https://github.com/Fureason/dylan-downloader-iphone/commit/bec6223e46628b9276e5a7b0216088b80006dc33). One build attempt; no gates were skipped or weakened.
- **54 package tests:** 25 storage/Core, 8 new page-snapshot/parser, 21 X/input; zero failures.
- **10 hosted native tests:** 5 existing browser/live-page checks and 5 new Safari scanner fixtures; zero failures. The driver requires all 10 reports.
- Both full simulator and Release iPhone builds succeeded, including the Action extension compiled with extension-safe API enforcement.
- The native exact-post live probe rendered X's own signed-out page with HTTP 200, 1 commit, 407 body characters and no navigation cancellations/failures. It exposed no video and does not establish login or media access.
- Toolchain: Xcode 26.3 (`17C529`), Apple Swift 6.2.4, iPhone SDK 26.2; hosted iPhone Air simulator on iOS 26.2.
- Source hashes for 15 production Swift files plus 1 shared JS resource matched the downloaded build record. Both packaged script copies matched the reviewed source byte for byte.
- Both executable bundles passed arm64, identifier, version/build, minimum OS, extension metadata and safe-archive checks. No test bundle, signing profile or code-signature directory was present.
- Outer artifact SHA-256, IPA SHA-256, `SHA256SUMS`, build record, source commit and ZIP CRC checks all passed independently after download.

| File | Bytes | SHA-256 |
| --- | ---: | --- |
| `DylanDownloader-0.1.4-unsigned.ipa` | 712,862 | `040654c868b2d7958666157270c2cb845e9b03b7a5b5e3095ef2c0a5350ae396` |
| Outer artifact ZIP | 716,743 | `0e3beb44362cd65b053e11ad965003445de575c9a980824ab42969a2b92f9bc3` |

The [IPA artifact](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/40946539103/artifacts/12930335617), ID 12930335617, expires **November 05, 2026 at 2:16:06 PM CST**. The runtime-evidence artifact, ID 12930335623, is 143,340 bytes with SHA-256 `931c2d17ef5d64cc9d77a954bce9dba69e0c383339a49ab66b952fdd73817bda`. Its retention is one day. Build record timestamp: `2026-10-29T20:16:05.357707+00:00`. Version 0.1.4 and app build 5 are recorded for both app and extension.

### Remaining physical-device checks

Safari Share activation, personal AltStore signing with the extension retained, downloading the user's authenticated X post, saving it to Files, and background/interruption behavior remain unverified. The Safari action is a foreground flow and must stay open. It cannot inherit Safari cookies for the native file request or save streaming-only playback as MP4.


## Historical 0.1.3, app build 4 — simpler downloads, Reel image filtering and X login guidance

**Actions build #8 passed on October 29, 2026:** 46 package tests, 5 hosted native browser tests, complete simulator/device compilation and IPA validation. The downloaded IPA, artifact ZIP digest and all 11 production Swift source hashes were verified. Physical-iPhone behavior, successful X authentication and downloading the supplied Instagram Reel remain unverified. Historical 0.1.2 evidence is retained below.

The user's latest screenshot, `IMG_0208`, shows a loaded X webpage reporting: “We've temporarily limited your login. Please try again later.” It establishes that X displayed a restriction, not its exact cause, duration or a new app authentication defect. [X documents an approximately one-hour failed-attempt lock](https://help.x.com/en/managing-your-account/locked-out-after-too-many-login-attempts); that timing is not a guaranteed recovery period for this screenshot's message. X also documents [account and age conditions for viewing adult content](https://help.x.com/en/rules-and-policies/notices-on-x). The app cannot lift those restrictions or guarantee anonymous access to affected posts.

Before CI dispatch, the user also reported that `https://www.instagram.com/reel/DfDWT6axByl/` saved a picture. The pending workflow dialog was canceled before dispatch; no build of that earlier 0.1.3 draft started. Web search could not inspect the live Reel, so its actual exposed media and successful download are not established. This release includes a narrow filter and file-content guard against pictures being presented or saved as a Reel video; the subsequent source passed build #8.

### Changes included

- **Add link → Download** automatically queues only one eligible validated direct file or one attachment verified for the exact requested public X post, then opens Downloads. Generic webpage results, multiple candidates, shortened links that do not identify the post, and unsupported streams remain subject to review. A rejected queue insertion keeps the link and choices; canceling or leaving the tab invalidates the pending inspection.
- Recognized HTTPS Instagram `/reel/<code>` and `/reels/<code>` routes retain video and unsupported-stream candidates while excluding images, audio and generic files. The requested Reel intent survives redirects; cover-only or login imagery produces a no-video explanation and **Open Reel in Browser**. Video sources start unselected and show their source page because a page can contain other videos; the app does not assert that every result belongs to the requested Reel.
- File validation rejects recognized image bytes or an image MIME type when a video is expected, even if its URL or declared type suggests a video. Ordinary image downloads and Instagram photo/mixed-carousel `/p/` discovery retain their existing behavior. These guards do not add a full Instagram extractor or bypass account restrictions. Downloading the exact reported Reel remains unverified.
- **Sign-in help** opens the **X sign-in help** sheet on recognized, trusted X login URLs. This is contextual guidance, not automatic detection of a particular website error. Empty DOM fallback retains useful public-discovery errors, including rate limits, and HTTP 429 has clearer wording. No account restriction is bypassed.
- The public discovery route remains anonymous. No authentication flow, user-agent strategy, cookie handling, network endpoint or automatic retry behavior is changed.
- Update instructions now include AltStore Classic's supported Remote AltServer route instead of requiring the user's PC for every update. The official [Remote AltServer guide](https://faq.altstore.io/altstore-classic/remote-altservers), [2.3 release notes](https://faq.altstore.io/release-notes/altstore) and [iOS 27 on-device setup announcement](https://bsky.app/profile/altstore.io/post/3mviuyldlt22q) support the revised guidance. The user's configured home AltServer remains an option.

### Final 0.1.3 Apple build details

[Actions build #8](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/40927587105), job `123637120688`, completed successfully on **October 29, 2026**, for source [`1432f829012657eeb083c09e9e53b804ec6d74d7`](https://github.com/Fureason/dylan-downloader-iphone/commit/1432f829012657eeb083c09e9e53b804ec6d74d7). It used macOS 15 ARM64, **Xcode 26.3 (`17C529`)**, Apple Swift **6.2.4** in Swift 5 language mode and iPhone SDK **26.2**. Hosted native tests ran on an **iPhone Air simulator with iOS 26.2**.

| Check | Result |
| --- | --- |
| Core package compilation and normal `swift test` | **46 tests, zero failures:** 25 Core and 21 X/input cases |
| Hosted native browser tests using the production app | **5 tests, zero failures** |
| Complete production app compilation for the iOS simulator | **BUILD SUCCEEDED** |
| Release app compilation for the iPhone SDK | **BUILD SUCCEEDED** |
| Project metadata and unsigned IPA structural validation | Passed |
| Downloaded outer IPA artifact ZIP matched GitHub's digest | Passed |
| Downloaded IPA matched `SHA256SUMS` and `build-record.json` | Passed |
| All 11 production Swift SHA-256 hashes matched the local source | Passed |
| Downloaded IPA revalidation: arm64 Mach-O, bundle metadata and compiled assets | Passed |

The five native cases covered the diagnostic legacy transport baseline, ordinary HTTPS control, exact reported X post, production user-agent/layout and unsupported-navigation handling. The HTTPS control and exact X post each returned **HTTP 200**, committed **once**, and recorded **zero** navigation cancellations or failures. The X page displayed **407 visible characters** in a **420-point-wide × 625-point-high** view. Exact canonical/Open Graph URLs, expected conversation ID, X site identity, rendered main content and a visible login link confirmed a genuine **post-specific server-rendered sign-in page**. No post article or video was exposed while logged out. This verifies page loading, not successful login or access to media.

The package regressions cover the restricted automatic-download choice, trusted Reel route/filter behavior, image-versus-video file validation and existing Core/X behavior. Fixture and file-content checks do not establish that Instagram exposes a downloadable video for the supplied Reel. No live Instagram download, account sign-in, physical-iPhone download/export, background behavior or recovery from X's restriction is claimed.

The [IPA artifact](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/40927587105/artifacts/12921518502), `DylanDownloader-iPhone-unsigned-8`, contains the IPA, checksum file and build record. It expires on **November 5, 2026, at 18:18:00 UTC**. The [native runtime artifact](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/40927587105/artifacts/12921693243), `DylanDownloader-browser-runtime-8`, expires on **October 30, 2026, at 18:18:02 UTC**. Both require access to the private repository.

| File | Bytes | SHA-256 |
| --- | ---: | --- |
| `DylanDownloader-0.1.3-unsigned.ipa` | 558,785 | `4bfc44e9c1bcf03d99bb7cc7f5bd53ecb0b650833ba5959c4cc09f10408965b4` |
| GitHub's outer IPA artifact ZIP | 561,614 | `a7c2f8867e0ef141fd22aa6066143233b65d2a8de4fb0e1eebd1319251267c36` |
| Runtime diagnostics ZIP, as reported by GitHub | 109,987 | `6544858e1a861dabd6f0994c4b66214273bf548d50fd741c81184084b541f7c7` |

The build record was created at `2026-10-29T18:17:57.647935+00:00` and identifies version `0.1.3`, the source commit above and the completed checks. IPA inspection confirmed bundle `app.dylan.downloader` and app build `4`. Workflow run **#8** and app build **4** are separate numbers. The IPA remains unsigned and requires personal signing; no physical-iPhone installation or account-authentication result is inferred from these checks.

## Historical release: 0.1.2, app build 3 — browser regression and release gate

**Actions build #7 passed on October 28, 2026:** 32 Core tests, 5 hosted native browser tests, complete simulator/device compilation and IPA validation. The downloaded IPA and all 11 production Swift source hashes were independently checked. The exact reported X URL loaded its genuine post-specific sign-in page in the iPhone Simulator. Physical-iPhone installation, authenticated media access, downloading/exporting and background behavior had not been verified at that release.

This update addresses a reproduced failure in the installed 0.1.1 browser. The user supplied the exact post `https://x.com/gummitonic/status/2115090090796228984` and screenshots showing both an unavailable public-media lookup and a blank browser with the unsupported-navigation warning. These are distinct stages: a public lookup may legitimately provide no media, but the browser must still load an accessible webpage so the user can sign in and play it.

### Reproduced cause

Public HTTP checks were repeated independently by the UI investigator and the root agent. No account, cookie, or authorization header was supplied.

| Request | Observed response | Implication |
| --- | --- | --- |
| The exact supplied X post with the default mobile WKWebView user agent | HTTP **302**, `Location: x-safari-https://redirect.x.com/gummitonic/status/2115090090796228984` | X handed the request to an external-browser scheme before a webpage committed. |
| The same request with `Safari/604.1` and `DylanDownloader/0.1.2` appended to the native application-name suffix | HTTP **200**, HTML | The compatibility product prevents the reproduced handoff without changing the post or its query. |
| The corresponding `https://redirect.x.com/...` address | HTTP **301** back to the X post | Merely rewriting the external scheme to HTTPS could repeat the same redirect cycle. |

The old navigation guard correctly rejected `x-safari-https`, which is not HTTPS and is not one of the handled `twitter`/`x` app schemes. Cancellation before the initial page commit left the view blank. The old message incorrectly assumed a working webpage already existed. The screenshots do not indicate that the user pasted an invalid URL: that URL had already passed input validation and reached the X resolver.

### Source changes reviewed

- The browser appends the verified `Safari/604.1` compatibility product and its own `DylanDownloader/<version>` identity to `WKWebViewConfiguration.applicationNameForUserAgent`. It preserves the getter's native Mobile suffix, leaves `customUserAgent` unset, and retains WebKit's native OS, device and engine fields. This is still the app's WKWebView; it does not open Safari or use Safari's session.
- Pending and committed page URLs are tracked separately. Failed pre-commit navigation now produces an accurate loading error, and Reload can retry the pending HTTPS page. External-browser URIs remain rejected; there is no custom-scheme rewrite or automatic retry loop.
- Starting a typed or **Open post in Browser** navigation, reloading, and web-content-process termination immediately invalidate outstanding media scans and hide stale results. Their generation checks reject late callbacks from the canceled scan. SPA URL changes remain supported without requiring another document commit.
- After an unsuccessful X post lookup, a prominent **Open post in Browser** button appears directly below the error. This preserves the exact supplied post URL and its query.

Apple's [WebKit configuration implementation](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/Cocoa/WKWebViewConfiguration.mm) defines the default iOS application-name suffix as `Mobile/15E148`; assigning a replacement suffix without preserving that value would remove it. The app appends to the existing value. The compatibility marker is not a claim that the app is Safari or that its underlying WebKit engine has been replaced.

The existing attachment selection, source-byte preservation, cookie scope, HTTPS download validation and file storage behavior are unchanged by this browser fix. Public X lookup remains best effort, and some posts need the user's own in-app sign-in. No media-access restriction is bypassed.

### New required Apple runtime gate

`bash scripts/test-browser-runtime.sh --live` creates a disposable iPhone Simulator and runs a hosted XCTest bundle that imports the production app. It mounts the real `MediaBrowserModel` and SwiftUI `MediaBrowserView` in a visible window and observes real WebKit navigation, including `didCommit`.

The gate covers production browser layout and the actual native user-agent fields; rejection of an unsupported external-browser navigation while preserving an existing document; a diagnostic default-user-agent transport baseline; a committed visible ordinary HTTPS control page; and a committed visible page for the exact reported X post. The app does not set `customUserAgent`; its observed getter is compared with an untouched WKWebView baseline rather than assumed to be `nil`. The actual user agent must retain its native fields and contain the expected compatibility and app-identity suffix.

The fixed production-browser checks require a successful HTTP 2xx response, an allowed HTTPS origin, a nonzero view frame, a real document commit, and nonempty visible body content. For X, the page must contain either the requested post's article or X's own sign-in/restricted page with both canonical and `og:url` metadata identifying that exact post, X site metadata, visible main content, and a visible X login link. A React-specific wrapper is not required: X also serves legitimate pages without that wrapper. This is a browser-loading regression check; it does not log into X or claim that the user's media was downloaded.

Outputs are written under `build/BrowserRuntime`, including the `.xcresult` bundle and driver log. Navigation diagnostics are sanitized; account cookies, authorization headers, private queries and user media contents are not logged. The disposable simulator is removed afterward. The device-IPA build is gated on this runtime command as well as the existing Core tests, simulator/device compilations and IPA validation.

### Initial 0.1.2 runtime attempt and harness correction

[Actions build #5](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/40774341608), job `123119561482`, used source commit [`ea50974999801144621b080030bcc4d4c53e22d0`](https://github.com/Fureason/dylan-downloader-iphone/commit/ea50974999801144621b080030bcc4d4c53e22d0). It compiled and launched the production app and hosted test bundle, then stalled after starting its first browser test at **21:51:34 UTC on October 28, 2026**. The last stage involved whole-store website-data clearing, with nearby simulator service warnings; the exact cause was not established. Cancellation was requested at **21:53:52 UTC** and recorded in the job log at **21:54:12 UTC**. IPA packaging was skipped and diagnostics uploaded. This was neither a completed runtime gate nor an app assertion failure.

For the retry, the harness removed unnecessary whole-store data clearing because the runner already creates a fresh disposable simulator, isolated the legacy transport probe in a nonpersistent website-data store, and added stage diagnostics plus a five-second single-completion watchdog for JavaScript evaluation. These were test-harness changes; the production app's browser fix was unchanged.

### Second runtime attempt: executed tests and corrected expectations

[Actions build #6](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/40776079005), job `123125617194`, used source commit [`b53aef5b574456635b420d9e778c0d16f53df487`](https://github.com/Fureason/dylan-downloader-iphone/commit/b53aef5b574456635b420d9e778c0d16f53df487). All **five native browser tests executed**, but **two assertions failed**: an expected `nil` instead of an empty `customUserAgent` getter, and an expected React root on the live X page. The runtime gate did not pass, and this run did not produce a release IPA.

The HTTPS control passed and the legacy browser reproduced the pre-commit `x-safari-https` failure. The fixed browser reached the X URL with **HTTP 200, a real commit, zero navigation cancellations/failures and 407 visible characters** in a **420-point-wide × 625-point-high** view. Independent inspection confirmed X's exact-post sign-in/restricted page with matching canonical/Open Graph URLs, site metadata, visible main content and login links. It lacked a React root or post article. These observations established page loading, not access to the animation.

The subsequent harness revision compared the unset override with an untouched WKWebView baseline and checked the actual native user agent plus its exact suffix. Apple's [WKWebView getter](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/Cocoa/WKWebView.mm), [WTF string conversion](https://github.com/WebKit/WebKit/blob/main/Source/WTF/wtf/text/WTFString.h), and [WebPageProxy user-agent selection](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/WebPageProxy.cpp) explain the empty-string representation while native user-agent selection remains active. The revised X check accepts the narrowly identified exact-post sign-in/restricted page and retains all HTTP, origin, commit, layout and body checks. Production app code was unchanged from `ea50974999801144621b080030bcc4d4c53e22d0`; these harness corrections passed in build #7 below.

### Final 0.1.2 Apple build details

[Private Actions build #7](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/40778207728), job `123132893566`, completed successfully on **October 28, 2026**, for source commit [`ed38de60970dcdea17752661605b11a75de5710a`](https://github.com/Fureason/dylan-downloader-iphone/commit/ed38de60970dcdea17752661605b11a75de5710a). It used macOS 15 ARM64, **Xcode 26.3 (`17C529`)**, Apple Swift **6.2.4** in Swift 5 language mode, and iPhone SDK **26.2**. The hosted browser tests ran on an **iPhone Air simulator with iOS 26.2**. The app's deployment target remains iOS 17.

| Check | Result |
| --- | --- |
| Hosted native browser tests using the production app | **5 tests, zero failures** |
| Core package compilation and normal `swift test` on macOS | **32 tests, zero failures**: 13 Core and 19 X/input cases |
| Complete production app compilation for the iOS simulator | **BUILD SUCCEEDED** |
| Release app compilation for the iPhone SDK | **BUILD SUCCEEDED** |
| Project metadata and unsigned IPA structural validation | Passed |
| Downloaded outer artifact ZIP matched GitHub's SHA-256 digest | Passed |
| Downloaded IPA matched `SHA256SUMS` and `build-record.json` | Passed |
| All 11 production Swift source hashes matched the build record | Passed |
| Downloaded IPA revalidation: arm64 Mach-O, bundle metadata and compiled assets | Passed |

The five native cases covered the legacy transport baseline, the production HTTPS control, the production exact X post, native user-agent/layout checks, and deterministic unsupported-navigation cancellation. Their actual page-loading results were:

| Browser request or check | Native result |
| --- | --- |
| Default WKWebView user agent, reported X post | Actual `x-safari-https` handoff canceled before any document commit; blank body. This baseline records the reproduced failure and is diagnostic. |
| Fixed production browser, `https://example.com/` | HTTP **200**, **1** document commit, **0** canceled actions, **0** failures; nonempty visible page. |
| Fixed production browser, exact reported X post | HTTP **200**, **1** document commit, **0** canceled actions, **0** failures; **407 visible characters** in a **420-point-wide × 625-point-high** view. |
| Production native user-agent and layout | Native fields and Mobile suffix preserved, exact `Safari/604.1 DylanDownloader/0.1.2` suffix present, override matched untouched WKWebView baseline, nonzero visible browser frame. |
| Unsupported-navigation fixture | Both an unsupported scheme and `x-safari-https` were canceled while the existing document remained visible. |

The X response was a genuine **post-specific server-rendered sign-in page**, not the post's video: exact canonical and `og:url` checks, expected conversation ID, X site identity, rendered main content and a visible X login link were all true. No post article, React root or video was present while logged out. No account session was supplied. The native test establishes that the reproduced blank-page failure is resolved in this simulator; **authenticated viewing, media download/export and physical-iPhone behavior remain unverified**.

The [build #7 IPA artifact](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/40778207728/artifacts/12855099968), `DylanDownloader-iPhone-unsigned-7`, contains the IPA, `SHA256SUMS` and `build-record.json`. It expires on **November 4, 2026, at 22:23:58 UTC**. The [browser runtime diagnostics artifact](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/40778207728/artifacts/12857215220), `DylanDownloader-browser-runtime-7`, contains the sanitized runtime evidence and expires on **October 29, 2026, at 22:23:59 UTC**. Private-repository access is required to download either artifact.

| File | Bytes | SHA-256 |
| --- | ---: | --- |
| `DylanDownloader-0.1.2-unsigned.ipa` | 527,323 | `e47a9281290c4e845ccf847b4218985799e193771f7151a98e2404363435ff0a` |
| GitHub's outer IPA artifact ZIP | 530,083 | `8805fb1da204a5e89a5f0c06ec5fe75d95090245b30205e5c7541a76fd345d7d` |

The downloaded build record was created at `2026-10-28T22:23:56.215497+00:00`. It records version `0.1.2`, the exact source commit above and the completed checks. Independent inspection of the IPA confirmed bundle `app.dylan.downloader` and app build `3`. The app build number **3** is separate from workflow run **#7**. This IPA is unsigned and still requires personal signing; simulator success does not establish signing or installation on the user's phone.

## Historical release: 0.1.1, app build 2 — October 28, 2026

This update added exact-post X attachment lookup, a scoped browser GIF fallback, rejection of profile/avatar discovery on X, user-address HTTPS normalization, and handling of X app handoffs. **The 0.1.1 Apple build gate passed, and its downloaded unsigned IPA was independently validated.** That gate did not launch the app. The user subsequently installed 0.1.1 and supplied the browser-failure screenshots described above; those observations do not verify the rest of the app's runtime behavior.

[Private Actions build #4](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/40770047862), job `123104486385`, built source commit [`6d61decd083facff6eebec390fad73bb6e234ce5`](https://github.com/Fureason/dylan-downloader-iphone/commit/6d61decd083facff6eebec390fad73bb6e234ce5). The build used macOS 15, Xcode 26.3 (`17C529`), Apple Swift 6.2.4 in Swift 5 language mode, and iPhone SDK 26.2. The app's deployment target remains iOS 17.

| Check | Result |
| --- | --- |
| Deterministic project, all 11 native Swift source references, shared scheme, plist files, privacy manifest and assets | Passed |
| Core package compilation and linking through SwiftPM on macOS | Passed |
| Normal `swift test` execution on macOS | **32 XCTest cases, zero failures**: 13 existing Core tests and 19 new X/input tests |
| Complete app compilation against the real iOS simulator SDK | **BUILD SUCCEEDED** |
| Release app compilation against the real iPhone SDK | **BUILD SUCCEEDED** |
| Unsigned IPA structure, arm64 Mach-O binary, bundle metadata and compiled assets | Passed |
| Private build artifact upload | Passed |
| Downloaded outer artifact ZIP matched GitHub's artifact digest | Passed |
| Downloaded IPA matched `SHA256SUMS` and `build-record.json` | Passed |
| All 11 current native Swift source hashes matched the build record | Passed |
| Revalidation of the downloaded IPA with `scripts/inspect_ipa.py` | Passed |

The new tests cover GIF MP4s with zero bitrate; the best complete MP4 per attachment; exact large post IDs and signed queries; exclusion of avatars, quotes and replies; photo attachments; missing movies and profile links; malformed or bounded responses; trusted media hosts; exact GIF-poster mapping; typed website addresses; and X app-handoff origin restrictions. A profile inspection returns the explicit `choosePost` error before any network request.

### Historical 0.1.1 artifact

The [build #4 artifact](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/40770047862/artifacts/12852446483), named `DylanDownloader-iPhone-unsigned-4`, contains the IPA, `build-record.json` and `SHA256SUMS`. It expires on **November 4, 2026, at 21:15:27 UTC**. Artifact access requires permission to read the private repository; retain a downloaded copy.

| File | Bytes | SHA-256 |
| --- | ---: | --- |
| `DylanDownloader-0.1.1-unsigned.ipa` | 522,148 | `5bbab81ad8c44474d54d6aa61ec931d7a285376edd7f6fee33081ba21f54dcc8` |
| GitHub's outer artifact ZIP | 524,721 | `37373316852e019c99b79b20cc75502b0d665ee5965b0e028d285c1f32a8b844` |

The bundle identifier is `app.dylan.downloader`, the version is `0.1.1`, and the app build number is `2`. The build record was created at `2026-10-28T21:15:20.894099Z`. GitHub's workflow run number, **#4**, is separate from the app build number. The IPA remains unsigned and needs the user's personal signing setup.

### Correction to the first 0.1.1 test run

The preceding build attempt passed 31 tests but failed one token-format expectation for the synthetic post ID `1`: JavaScriptCore and V8 produced different trailing digits when formatting a very small floating-point value in base 36. The test had incorrectly required V8's exact representation. The correction removed that synthetic expectation and kept the exact vectors for actual large post IDs, a large-ID boundary, and all invalid-input checks. The production JavaScriptCore algorithm was unchanged. Build #4 passed all 32 tests.

### 0.1.1 nonblocking build messages

The existing warning at `DownloadStore.swift:76:40`, `reference to captured var 'self' in concurrently-executing code`, remains a warning in the configured Swift 5 language mode. It did not prevent either app compilation. Xcode also skipped AppIntents metadata extraction because the app has no `AppIntents.framework` dependency. These messages do not establish background-transfer behavior; that still needs device testing.

### Browser and live-source checks

The 0.1.1 discovery JavaScript passed 18 DOM fixtures. A live authenticated Chrome check on the previously supplied post `2114152161034600804` returned exactly its original `https://video.twimg.com/tweet_video/HVb6I3lWMAAjmW6.mp4`, with no avatar or reply media. Both previously supplied GIFs' poster-to-MP4 mappings were verified against actual X CDN responses and their earlier source-file sizes. This was not a WKWebView or physical-iPhone runtime test.

Both earlier GIF posts return tombstones through X's public syndication endpoint, so their supported route is the in-app browser while the user can view the post. Public lookup controls returned post metadata; successful live attachment extraction through syndication has not been established here. Synthetic tests cover its response parsing, variant choice, exact post IDs and failure cases. No account session is sent to that public metadata endpoint.

At 0.1.1 delivery, the exact rejected navigation URL had not been captured; a recognized X app handoff was an explanation under consideration. The subsequent exact-post public HTTP reproduction established the different `x-safari-https` handoff before commit. That later evidence and the resulting 0.1.2 fix are recorded at the top of this document rather than treating the earlier compilation and DOM checks as browser-runtime proof.

## Previous release: 0.1.0

At the original delivery on **October 26, 2026**, an actual macOS/Xcode build had succeeded and produced an unsigned iPhone IPA. Signing, installation, simulator app launch/rendering, and physical-iPhone runtime behavior had not been exercised in that verification workflow. The records below describe that earlier release.

## Historical 0.1.0 Apple-platform build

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

### Historical 0.1.0 artifact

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

## Historical 0.1.0 source-delivery checks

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

Version 0.1.3 passed its required Apple gate and downloaded-artifact validation. Personal signing and physical-iPhone behavior remain unverified. Background download/relaunch behavior, in-app browser authentication, original-file download/export, the reported Instagram Reel, accessibility and broader visual presentation still need device checks. Core package tests do not execute the iOS-only background-session implementation. The user's screenshot confirms a loaded X page with a restriction, not a successful sign-in or download.

Import the verified `DylanDownloader-0.1.3-unsigned.ipa` through the same AltStore Classic account and supported signing setup as the existing app. Update without deleting the installation, because deletion can remove downloaded files. The Remote AltServer and configured home-AltServer options are described in `BUILDING.md`.

After updating, paste the individual post in **Add link → Download**. Check automatic queuing only for one eligible file and manual review for other results. If lookup fails, use **Open post in Browser**; when X permits viewing, use **play → Find media → X GIF · MP4 original → Download selected file**, then **Downloads → Share file → Save to Files**. If X limits login, follow its guidance rather than repeatedly retrying. The real-device checks in `BUILDING.md` still cover download/export, browser sessions, HTTP errors, interrupted transfers, background relaunch, storage and presentation. Universal website support is not claimed.

## Network and data boundaries reviewed

The app keeps default App Transport Security, rejects production HTTP URLs, does not bypass certificate errors, and does not set manual Cookie or Authorization headers on background requests. Browser cookies are scoped to eligible hosts, paths and applicable ports; history does not contain cookie values or request headers. Queue metadata is stored in Application Support; completed originals are stored in Documents/Downloads. The app preserves normal device-backup behavior. Its history-clearing actions do not delete downloaded files.

The X public metadata lookup is bounded to 2 MiB and uses an ephemeral session without account cookies, credential storage or a response cache. It rejects redirects, validates the exact requested post ID, and accepts media only from the expected X media hosts. The browser fallback examines the selected post's own player; it does not inspect account credentials or send the browser's session to a separate downloader service.

The build workflow is manual and private-repository-only. It contains no Apple account credentials or signing secrets and does not publish releases. It ran in the user's authorized private GitHub repository on October 29, 2026; Actions build #8 produced the verified 0.1.3 unsigned artifact and native browser evidence above. Earlier 0.1.2, 0.1.1 and 0.1.0 records remain as history.
