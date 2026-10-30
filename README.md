# Dylan Downloader for iPhone

A personal native iPhone downloader. Download processing happens on the iPhone; no Windows computer or hosted downloader needs to be running.

**Version 0.1.10, app build 11 — implemented, not released.** The source changes cover browser discovery, the Kimiko Share icon, direct Photos saving, preserved filenames and source-quality labels. **Verification is blocked and no 0.1.10 IPA is available.** The changes remain on the isolated build branch; `main` stays at the last verified 0.1.9 release, [build #17](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/41002874603), which passed 82 portable and 24 native tests.

The existing extension is now an iOS **Share extension**. Look for the approved **Kimiko icon in the Share sheet's app row**, normally labeled **Dylan Downloader**; some layouts may retain **Save with Dylan**. The window inside still says Save with Dylan. This uses the containing app's existing icon, including its supported system appearances, and keeps the same extension identifier. No extra extension or App ID is added.

The sharing rule now accepts a supported page/URL representation alongside unused preview formats. Input remains limited and validated: previews are not downloads, multiple distinct links are rejected, and browser cookies are not imported. Seeing a player without an accessible media URL must produce a source/loading explanation rather than claim that the post has no video. The exact new screenshot's post URL has not been supplied, so its source has not been reproduced.

The approved icon artwork, app identifiers and saved-data layout are retained. Complete-file downloads preserve source bytes. The existing HLS route uses native passthrough and preserves the selected source's compressed video/audio without resizing, setting a lower bitrate, capping frame rate or converting GIF animations. Available quality depends on the variants the source exposes. The Share window offers **Download to Photos** for supported videos/GIFs, and the main Downloads list has **Save to Photos**. The original file resource and filename are supplied to Photos; Files remains available when preferred or when Photos cannot import a format.

The gate expects **109 portable tests and 46 native tests**; these are not passing totals. Build #19 supplied partial evidence of **44 passing native tests out of 46**, with two failures. The latest [build #24](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/41024332650) failed twice without a runner name, job steps, native test execution or artifacts in the available API records. Log retrieval returned `BlobNotFound`. The GitHub Actions web annotation confirms a billing/spending-limit hold before runner assignment. Validation must wait for the included compute allowance to reset or an explicit user decision on paid build time. Exact Photos original-byte/filename checks and the complete release gate remain unverified.

The configured runner uses Xcode 26.3, device SDK 26.2 and an explicitly selected iOS 26.1/iPhone 16 simulator. Synthetic Photos verification uses a disposable Debug installation with one permission grant before ordinary project/scheme test execution; production code still requests add-only access. The instructions below describe the implemented 0.1.10 behavior and apply only after a verified IPA becomes available.

## Update after 0.1.10 is verified

1. Once a verified build is available, save `DylanDownloader-0.1.10-unsigned.ipa` to **Files** on your iPhone.
2. In **AltStore Classic → My Apps**, use the add/import control and choose the IPA. Use the same Apple account and your existing signing setup: **Remote AltServer** with Wi-Fi and LocalDevVPN, or your home AltServer.
3. If AltStore asks about app extensions, **keep the extension**. Save with Dylan needs it. Bundled extensions require another App ID; AltStore explains its [App ID limit](https://faq.altstore.io/altstore-classic/app-ids).
4. Open **Dylan Downloader** once, then use the Chrome or Safari steps below.

**Update the existing app; do not delete it first.** Deleting it can remove downloaded files. This release keeps the same app identifier and storage layout.

## Choose the icon appearance

On the iPhone Home Screen, touch and hold an empty area, then tap **Edit → Customize**. Choose **Auto** for light/dark icon switching, or **Dark** to keep dark icons. On iOS 26 or later, choose **Clear → Light, Dark, or Auto** for the translucent Liquid Glass appearance. These are Home Screen appearance settings; installing Dylan Downloader does not change them automatically. See [Apple’s Home Screen customization guide](https://support.apple.com/en-gb/guide/iphone/iph385473442/26/ios/26).

Light keeps a white background, and Dark uses black around the character. Clear is an iOS-rendered translucent icon tile that adapts to the wallpaper; it is not a completely invisible square. The character’s white fur remains part of the artwork. Dark icon customization requires iOS 18 or later, and Clear requires iOS 26 or later. The app still supports iOS 17, using an older-system icon generated by Apple’s asset compiler.

## Save from Chrome: quick steps

1. Open the individual video, post, or direct media file in **Chrome** on the iPhone.
2. Tap the browser's **Share** button and find the **Kimiko icon in the app row**, normally named **Dylan Downloader** (or Save with Dylan). Swipe that row to **More**, then **Edit**, if it is hidden.
3. Choose the video or GIF and tap **Download to Photos**. Keep this window open.
4. Allow Dylan to add to Photos if asked, then wait for **Saved to Photos**. For a file copy instead, use **Download for Files** and **Save to Files**.

The URL-sharing path can save direct files, public X attachments and videos/GIFs exposed in a public webpage. It uses the same bounded media lookup as the app, with video-focused filtering before the candidate limit. It does not run a browser player, inherit Chrome cookies, decrypt protected media, or promise every X/Instagram link will work. The new stream route requires the selected X post's open-page payload from Safari; sharing only a link does not provide that payload.

Chrome's source shares a URL through an `NSItemProvider` with the public URL type. The native input tests exercise that shape, but do not constitute a test of the installed Chrome app or its actual Share menu. A valid page-preprocessing payload is preferred if a browser supplies one. Malformed page payloads, multiple different shared URLs and insecure/app links fail explicitly. Closing the action cancels lookup; a stalled input provider has a bounded timeout.

## Save from Safari: quick steps

1. Open the individual post in **Safari** on the iPhone. Use the account that can already view it, then play or reveal the media.
2. Tap Safari's **page-menu button to the left of the address bar → Share**, then the **Kimiko icon in the app row**, normally named **Dylan Downloader** (or Save with Dylan). Some layouts have a direct Share button. Swipe the app row to **More → Edit** if necessary, and keep the app extension when installing. X's **Share post via…** sends only a link.
3. Choose the video/GIF or supported X HLS source and tap **Download to Photos**. Keep this window open while it downloads and prepares the original media.
4. Allow add-only Photos access if asked and wait for **Saved to Photos**. **Download for Files** and **Save to Files** remain available. Browser exports are separate from the containing app's Downloads list.

The action reads bounded media metadata from that page only when chosen. It does not read passwords, cookies, browsing history, or page-body text, and it does not submit another login. Its native file request cannot inherit Safari authentication cookies. An exposed signed/direct media URL can work; a file that requires additional cookie authentication may still be denied.

The action shows **Open page scanned** when it receives the scanner's page data. **Link shared** means it received only an address and is using public lookup. Seeing a playable video in the browser does not by itself make that link downloadable. Apple documents the [Safari page-menu Share control](https://support.apple.com/guide/iphone/iph1fbef4daa/ios).

For X, only the uniquely identified post's own media is considered. Recognized GIF players can expose a complete MP4 through the existing verified mapping. Direct MP4 files are saved unchanged. Supported fMP4 HLS streams are assembled into MP4, including the selected audio rendition when the master playlist declares one. A bare media-playlist URL exposes only that rendition, not all higher-quality or separate-audio choices. MPEG-TS HLS, DASH, `blob:`-only players, encrypted or unfinished/live streams, and playlists with changing initialization data or discontinuous timelines remain unsupported. For a Reel or ordinary webpage, sources require an explicit choice because other videos may appear.

The Share extension downloads to its own temporary storage and adds eligible media to Photos or exports a copy to Files. It does not require App Groups, a remote server, or the main app to be running. Keep it open through download and export; it is not a background download queue. Cancel stops the transfer, and canceling the Files picker keeps the completed temporary file available for another export attempt until the action is closed.

If Dylan is absent from the Share app row, swipe to **More → Edit** and enable it. The app's **Save from your browser** help shows whether its Share extension is included, missing or incomplete. Included does not prove that iOS has enabled it. If it is absent from More as well, import the complete update again and keep the extension.

A visible X player can appear before its media URL. The scanner waits briefly for that source and can try one bounded public lookup for the exact post. It preserves the visible-player explanation if no file can be resolved, rather than claiming that no video exists. Other posts, replies and quote cards remain excluded.

## Paste a public post or direct file

1. Paste the individual post link in **Add link → Download**. A single verified public attachment starts downloading automatically. If choices appear, select the file and tap **Download file** or **Download N files**.
2. If public X lookup cannot provide the file, tap **Save from Safari** for the steps above. The main Download lookup is anonymous even if the app's browser is signed in. If the embedded browser already works for you, open the post there and use **Find media** to inspect that session's page.
3. In **Downloads**, tap **Save to Photos** for a completed supported video, GIF or photo. **Share file → Save to Files** remains available.

X serves these GIF animations as MP4 files. This app saves that original without converting colors, dimensions, or frames. It does not convert the MP4 into a `.gif` file.

The app looks up attachments belonging to the exact post, with a browser fallback restricted to that post's own player. Profile pictures, replies, quoted posts and unrelated page images are excluded. If X provides no usable file, the app says so. You can browse a profile, but open the individual post before tapping **Find media**.

You can enter `x.com/username` without typing `https://`. External app and browser handoffs remain blocked. If a handoff prevents the webpage from loading, the app explains that failure and **Reload** retries the pending HTTPS page. The app still rejects insecure HTTP and other unsupported addresses.

### If X temporarily limits your login

On X's login page, **Sign-in help** links to the Safari workflow. If Safari sign-in works, use the action there. Pause repeated failed attempts inside the app. [X's login-lock help](https://help.x.com/en/managing-your-account/locked-out-after-too-many-login-attempts) describes about an hour for a particular lock caused by failed attempts; that is not a guaranteed wait for the screenshot's “temporarily limited your login” message. The app cannot clear that restriction, and the message alone does not establish an account-wide lock.

The public download route still works without an account when X exposes a usable file. X may require an eligible signed-in account for [adult or age-restricted content](https://help.x.com/en/rules-and-policies/notices-on-x); this app cannot guarantee logged-out viewing or downloading of those posts. Its browser session is separate from Safari and the X app.

## What this first version is for

- Save direct HTTPS video, audio, GIF, image, and other file links.
- Share a public video/page or direct file from Chrome through **Share → Dylan Downloader (Kimiko icon)**.
- Save an exposed source from Safari through the same action, including supported fMP4 HLS video from the selected X post.
- Look for accessible media links in ordinary webpages.
- Open a webpage in the app's browser, sign in there if necessary, and look for media exposed by that page.
- Keep complete-file downloads byte for byte; assemble supported X HLS into MP4 without re-encoding the compressed media.
- Keep a download queue with progress, cancel, retry, and a saved history.
- Add completed videos, GIFs and photos directly to **Photos**, retaining **Share file → Save to Files** for originals in other formats.

This is an initial native implementation. It does not yet include the desktop app's yt-dlp/gallery-dl website extractors, video-to-GIF conversion, or extraction of audio from video. A native GIF stays a GIF; an animation served as MP4 stays MP4. There is no claim that every social-media post or website works.

## Downloading other files

1. Copy the media link or webpage link.
2. Open **Dylan Downloader → Add link** and paste the link.
3. Tap **Download**. One supported direct file starts automatically; otherwise choose from the results and tap **Download file** or **Download N files**.
4. If the page needs interaction or your own login, open it in **Browser** and tap **Find media** after the media appears.
5. Open **Downloads** to see progress and any error.
6. When it finishes, use **Save to Photos** for supported videos, GIFs and photos, or **Share file → Save to Files** for any original file.

The app's saved originals also appear in **Files → Browse → On My iPhone → Dylan Downloader → Downloads** when the app has created its documents folder. Files exported elsewhere remain separate copies.

## Quality and format

Quality labels show resolution, frame rate and bitrate only when the source reports them or its URL contains an identifiable hint. Hints are labeled, and unknown resolution stays unknown. Higher available quality sorts first, but different links can be different videos; review the source before choosing. These labels do not resize, upscale or re-encode anything.

For recognized Snapchat video links, discovery filters out cover images, logos and unrelated pictures before filling the result list. Filenames use the server/original source name when safe; an opaque suffix is paired with the validated media extension, so an MP4 is saved as an MP4 rather than an unknown file type.

Complete-file downloads keep the exact bytes delivered by the source. The Safari HLS path combines source fragments and repackages their compressed tracks into MP4 using passthrough, so the container bytes change while the video/audio is not re-encoded. It does not resize frames, reduce frame rate, remove GIF frames or add watermarks. Selection uses only the renditions declared by the exposed playlist; it cannot guarantee the uploader's original or undisclosed higher-quality versions.

There is no video-to-GIF converter in this first iPhone version. Keeping a source MP4 avoids a GIF conversion's color and timing limitations. Some formats are downloadable to Files even when Photos or the built-in player cannot display them.

## Which links need more support

- **Direct HTTPS file:** the intended primary download path.
- **X/Twitter post:** public attachment lookup selects the highest-bitrate complete MP4 exposed for each video or GIF. If unavailable, the browser inspects only the selected post's player. A normal video's browser fallback may expose a playback-quality MP4; the app warns when original variant details are unavailable. GIFs can use the verified complete-file mapping from the selected player's GIF poster.
- **Instagram Reel:** recognized Reel links exclude cover/profile pictures and retain video or unsupported-stream results. If no video file is found, use **Open Reel in Browser**, play the Reel if Instagram permits it, then tap **Find media**. Video sources start unselected and show their source page; other videos may appear, so choose the Reel's video yourself. The app also rejects a detected image returned for a video download. This guard does not provide full Instagram extraction or guarantee that the reported Reel can be downloaded.
- **Ordinary webpage:** the app looks for actual media links in video/audio/source elements, media metadata, supported structured metadata, and images exposed by the page.
- **Page requiring login:** if it works in Safari, use **Share → Dylan Downloader (Kimiko icon)** on that page. The action can save exposed files that do not need additional cookie authentication. The app's separate embedded browser remains available for supported sessions; a website may reject it or require an unsupported sign-in flow.
- **X HLS in Safari:** the selected post's secure `.m3u8` can be saved when it is completed, unencrypted fMP4 with supported continuous tracks. The main app queue, URL-only sharing and other websites do not gain general HLS support.
- **Other streaming-only players:** MPEG-TS HLS, DASH `.mpd`, browser-only `blob:`, encrypted/live playlists and unsupported timeline changes still require more support.
- **Protected content:** there is no payment, account-permission, or DRM bypass.
- **Expired link:** reopen the source page to obtain a fresh link.

Images found on ordinary pages can include thumbnails, icons, and advertisements. X pages use the separate post-only logic, and recognized Instagram Reel links use the video-only filter described above. Ordinary image downloads and Instagram `/p/` photo or mixed-carousel discovery keep their existing behavior. Page discovery remains a best-effort convenience, not a guarantee of full-site coverage.

HTML inspection is limited to 2 MiB. The ordinary-page inspector returns up to 150 sources; the browser inspector returns up to 250. The queue keeps up to 300 records and runs up to three transfers at a time. Complete-file transfers have no fixed 4 GiB limit; available phone storage and the source constrain them. The foreground HLS path has additional manifest, segment, duration and storage bounds and requires the action to remain open. Clearing finished history makes room for new queue records without deleting downloaded files.

## Downloads and app lifecycle

The app uses Apple's background download sessions. iOS controls scheduling, network availability, and when a suspended app can run. A background session is not a promise that a download will continue after every kind of interruption. Force-quitting the app can cancel background transfers; reopen it and retry affected items. Keep it open while first inspecting a page or signing in.

Cancelled or failed jobs can be retried. A site may require you to inspect the page again if its temporary link or login has expired. Clearing finished history removes queue records; it does not delete the original files from the Downloads folder. To delete files, use Files. Uninstalling the app removes its private storage, so export anything you want to retain first.

## Privacy

There is no app-operated account, analytics service, advertising service, or remote downloader. Requests go to the websites you open and their media hosts. Those websites receive ordinary network information and any session cookies appropriate to the requested host.

Embedded-browser sign-ins stay in this app's WebKit storage. The app and Safari action do not import Safari's or another app's cookies. Eligible embedded-browser cookies can be used for a download you request there; cookies are not written into download-history JSON. The Safari action uses an ephemeral, cookie-free foreground session for the selected file or supported X playlist and fragments. Its temporary output is kept only for export. Normal iPhone backups and exported Files locations follow your device/account settings.

## Installation routes

The [private source repository](https://github.com/Fureason/dylan-downloader-iphone) includes an Xcode project and a manually triggered Apple build. `VERIFICATION.md` records each release's tests, exact checksums, artifact expiration and remaining device checks. The workflow contains no Apple account credentials and does not publish an App Store release.

- **Access to a Mac:** open the Xcode project and choose your Apple account/team to build onto your connected iPhone.
- **Already using AltStore Classic:** import the verified update with the same account and signing setup. You do not need a Mac or to build the code yourself.

A free personal Apple account has a seven-day provisioning period. Refresh before it expires to keep the app launchable. [AltStore Classic 2.3 and later](https://faq.altstore.io/release-notes/altstore) supports [Remote AltServer](https://faq.altstore.io/altstore-classic/remote-altservers) installation and refresh over Wi-Fi with LocalDevVPN. AltStore also documents [fully on-device setup on iOS 27](https://bsky.app/profile/altstore.io/post/3mviuyldlt22q). Your configured home AltServer remains an alternative. Media downloads themselves run on the iPhone.

See `BUILDING.md` for exact build steps and `VERIFICATION.md` for the current release's build status and the checks still required on a physical iPhone.

## Official references

- [Apple: personal developer account and seven-day provisioning](https://developer.apple.com/help/account/basics/about-your-developer-account/)
- [Apple: Xcode system requirements](https://developer.apple.com/xcode/system-requirements/)
- [Apple: background downloads](https://developer.apple.com/documentation/foundation/downloading-files-in-the-background)
- [Google: Share tabs in Chrome on iPhone](https://support.google.com/chrome/answer/10051760?co=GENIE.Platform%3DiOS&hl=en)
- [Apple: extension icon inheritance and templates](https://developer.apple.com/library/archive/documentation/General/Conceptual/ExtensibilityPG/ExtensionCreation.html)
- [Apple: extension activation dictionary versions](https://developer.apple.com/library/archive/documentation/General/Reference/InfoPlistKeyReference/Articles/AppExtensionKeys.html)
- [Apple: Safari extension webpage preprocessing](https://developer.apple.com/library/archive/documentation/General/Conceptual/ExtensibilityPG/ExtensionScenarios.html)
- [Apple: making Documents available through Files](https://developer.apple.com/library/archive/documentation/General/Reference/InfoPlistKeyReference/Articles/LaunchServicesKeys.html)
- [AltStore Classic: Windows installation](https://faq.altstore.io/altstore-classic/how-to-install-altstore-windows)
- [AltStore Classic: refresh behavior](https://faq.altstore.io/altstore-classic/your-altstore)
- [AltStore Classic: remote refresh](https://faq.altstore.io/altstore-classic/remote-altservers)
- [X: temporary login locks](https://help.x.com/en/managing-your-account/locked-out-after-too-many-login-attempts)
- [X: notices and age-restricted content](https://help.x.com/en/rules-and-policies/notices-on-x)

## Development

SwiftUI, Foundation, WebKit, UIKit, and Apple's JavaScriptCore; no third-party runtime packages. Requires iOS 17 or newer. JavaScriptCore runs a fixed public embed-token calculation, never website-provided code. The download core is separate from the iPhone interface so its URL, discovery, file-validation, and storage logic can be tested independently. Code changes must pass the Apple build gate. Successful compilation does not replace signing, installation, or real-device behavior checks.
