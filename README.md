# Dylan Downloader for iPhone

A personal native iPhone downloader. Download processing happens on the iPhone; no Windows computer or hosted downloader needs to be running.

**Version 0.1.7, app build 8.** This update uses the picture approved by the user as the app icon. The full artwork is fitted onto an opaque white square, preserving the ears and feet. The app name, identifiers, saved-data layout, and all download/sharing code are unchanged from 0.1.6. Downloads run on the iPhone; your Windows PC can remain off.

[Build #12](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/40989979175) passed **66 package tests** and **15 native simulator tests**, with zero failures. Both the app and Save with Dylan extension compiled for simulator and iPhone. The downloaded IPA passed its checksum and structural checks, all 18 production-source and 10 icon/source-asset hashes matched, and the compiled primary icon matched the approved artwork pixel for pixel. Version 0.1.7/build 8 is ready for personal signing; earlier 0.1.6 evidence is retained below.

The action first uses an exposed webpage payload when a browser supplies one. When it receives only a URL, it looks for publicly available media or a directly linked file. This does not transfer Chrome's login or guarantee that every video player exposes a downloadable file. The Safari page-scanner route remains available. Preview images, avatars and Reel covers are not substituted for videos.

The user's screen recording establishes that the previous update opens from Chrome and accepts its URL. It also shows X's **Share post via…** menu being used in Safari, which again sends a link. It does not show Safari's open-page scanner being invoked. The 0.1.6 sharing update clarified that distinction; 0.1.7 changes the icon only and adds no authenticated Chrome downloads or streaming assembly.

The previous 0.1.6 [build #11](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/40985499050) passed **66 package tests** and **15 native simulator tests**, with zero failures. Both the app and Save with Dylan extension compiled for simulator and iPhone. The downloaded IPA passed structural and checksum validation; all **18 production source hashes** and **10 original icon/source-asset hashes** matched the build record. The verified IPA is ready for personal signing. See `VERIFICATION.md` for the source commit, exact checksum, and remaining physical-device checks.

## Update your installed app

1. Save `DylanDownloader-0.1.7-unsigned.ipa` to **Files** on your iPhone.
2. In **AltStore Classic → My Apps**, use the add/import control and choose the IPA. Use the same Apple account and your existing signing setup: **Remote AltServer** with Wi-Fi and LocalDevVPN, or your home AltServer.
3. If AltStore asks about app extensions, **keep the extension**. Save with Dylan needs it. Bundled extensions require another App ID; AltStore explains its [App ID limit](https://faq.altstore.io/altstore-classic/app-ids).
4. Open **Dylan Downloader** once, then use the Chrome or Safari steps below.

**Update the existing app; do not delete it first.** Deleting it can remove downloaded files. This release keeps the same app identifier and storage layout.

## Save from Chrome: quick steps

1. Open the individual video, post, or direct media file in **Chrome** on the iPhone.
2. Tap the browser's **Share** button, then **Save with Dylan** in the actions list. Scroll down if necessary; check **Edit Actions** if it is hidden.
3. Choose the source file and tap **Download file**. Keep this window open.
4. Tap **Save to Files**, choose a folder, and save.

The URL-sharing path can save direct files, public X attachments and videos/GIFs exposed in a public webpage. It uses the same bounded media lookup as the app, with video-focused filtering before the candidate limit. It does not run a browser player, inherit Chrome cookies, decrypt protected media, assemble HLS/DASH streams, or promise every X/Instagram link will work. If a page needs your account, try the Safari page route below; that still requires an exposed complete file.

Chrome's source shares a URL through an `NSItemProvider` with the public URL type. The native input tests exercise that shape, but do not constitute a test of the installed Chrome app or its actual Share menu. A valid page-preprocessing payload is preferred if a browser supplies one. Malformed page payloads, multiple different shared URLs and insecure/app links fail explicitly. Closing the action cancels lookup; a stalled input provider has a bounded timeout.

## Save from Safari: quick steps

1. Open the individual post in **Safari** on the iPhone. Use the account that can already view it, then play or reveal the media.
2. Tap Safari's **page-menu button to the left of the address bar → Share → Save with Dylan**. Some layouts have a direct Share button in the toolbar. X's **Share post via…** sends only a link. If the action is missing, check **Edit Actions** and that AltStore kept the app extension.
3. Choose the source file and tap **Download**. Keep this window open while it downloads.
4. Tap **Save to Files**, choose a folder, and save. These exports are separate from the containing app's Downloads list.

The action reads bounded media metadata from that page only when chosen. It does not read passwords, cookies, browsing history, or page-body text, and it does not submit another login. Its native file request cannot inherit Safari authentication cookies. An exposed signed/direct media URL can work; a file that requires additional cookie authentication may still be denied.

The action shows **Open page scanned** when it receives the scanner's page data. **Link shared** means it received only an address and is using public lookup. Seeing a playable video in the browser does not by itself make that link downloadable. Apple documents the [Safari page-menu Share control](https://support.apple.com/guide/iphone/iph1fbef4daa/ios).

For X, only the uniquely identified post's own media is considered. Recognized GIF players can expose a complete MP4 through the existing verified mapping. Direct MP4 players can be saved unchanged, but the page's player URL is not proof of the highest available quality. HLS, DASH and `blob:`-only players remain unsupported. For a Reel or ordinary webpage, sources require an explicit choice because other videos may appear.

The action downloads to its own temporary storage and exports to Files. It does not require App Groups, a remote server, or the main app to be running. Keep it open through download and export; it is not a background download queue. Cancel stops the transfer, and canceling the Files picker keeps the completed temporary file available for another export attempt until the action is closed.

## Paste a public post or direct file

1. Paste the individual post link in **Add link → Download**. A single verified public attachment starts downloading automatically. If choices appear, select the file and tap **Download file** or **Download N files**.
2. If public X lookup cannot provide the file, tap **Save from Safari** for the steps above. The main Download lookup is anonymous even if the app's browser is signed in. If the embedded browser already works for you, open the post there and use **Find media** to inspect that session's page.
3. In **Downloads**, tap **Share file → Save to Files**.

X serves these GIF animations as MP4 files. This app saves that original without converting colors, dimensions, or frames. It does not convert the MP4 into a `.gif` file.

The app looks up attachments belonging to the exact post, with a browser fallback restricted to that post's own player. Profile pictures, replies, quoted posts and unrelated page images are excluded. If X provides no usable file, the app says so. You can browse a profile, but open the individual post before tapping **Find media**.

You can enter `x.com/username` without typing `https://`. External app and browser handoffs remain blocked. If a handoff prevents the webpage from loading, the app explains that failure and **Reload** retries the pending HTTPS page. The app still rejects insecure HTTP and other unsupported addresses.

### If X temporarily limits your login

On X's login page, **Sign-in help** links to the Safari workflow. If Safari sign-in works, use the action there. Pause repeated failed attempts inside the app. [X's login-lock help](https://help.x.com/en/managing-your-account/locked-out-after-too-many-login-attempts) describes about an hour for a particular lock caused by failed attempts; that is not a guaranteed wait for the screenshot's “temporarily limited your login” message. The app cannot clear that restriction, and the message alone does not establish an account-wide lock.

The public download route still works without an account when X exposes a usable file. X may require an eligible signed-in account for [adult or age-restricted content](https://help.x.com/en/rules-and-policies/notices-on-x); this app cannot guarantee logged-out viewing or downloading of those posts. Its browser session is separate from Safari and the X app.

## What this first version is for

- Save direct HTTPS video, audio, GIF, image, and other file links.
- Share a public video/page or direct file from Chrome through **Share → Save with Dylan**.
- Save an exposed source from Safari through the same action, using the page you already opened there.
- Look for accessible media links in ordinary webpages.
- Open a webpage in the app's browser, sign in there if necessary, and look for media exposed by that page.
- Keep original downloaded file bytes without resizing, reducing frame rate, or converting the media.
- Keep a download queue with progress, cancel, retry, and a saved history.
- Export completed files through the iPhone share menu, including **Save to Files**.

This is an initial native implementation. It does not yet include the desktop app's yt-dlp/gallery-dl website extractors, video-to-GIF conversion, or extraction of audio from video. A native GIF stays a GIF; an animation served as MP4 stays MP4. There is no claim that every social-media post or website works.

## Downloading other files

1. Copy the media link or webpage link.
2. Open **Dylan Downloader → Add link** and paste the link.
3. Tap **Download**. One supported direct file starts automatically; otherwise choose from the results and tap **Download file** or **Download N files**.
4. If the page needs interaction or your own login, open it in **Browser** and tap **Find media** after the media appears.
5. Open **Downloads** to see progress and any error.
6. When it finishes, tap **Share file** and choose **Save to Files** or another destination offered by iOS.

The app's saved originals also appear in **Files → Browse → On My iPhone → Dylan Downloader → Downloads** when the app has created its documents folder. Files exported elsewhere remain separate copies.

## Quality and format

Downloads keep the file delivered by the source. The app does not transcode video, change image dimensions, remove GIF frames, or add watermarks. The website still determines what quality is available. When several files are discovered, choose the source or variant you want; the app cannot infer that every thumbnail or preview is the full-quality original.

There is no video-to-GIF converter in this first iPhone version. Keeping a source MP4 avoids a GIF conversion's color and timing limitations. Some formats are downloadable to Files even when Photos or the built-in player cannot display them.

## Which links need more support

- **Direct HTTPS file:** the intended primary download path.
- **X/Twitter post:** public attachment lookup selects the highest-bitrate complete MP4 exposed for each video or GIF. If unavailable, the browser inspects only the selected post's player. A normal video's browser fallback may expose a playback-quality MP4; the app warns when original variant details are unavailable. GIFs can use the verified complete-file mapping from the selected player's GIF poster.
- **Instagram Reel:** recognized Reel links exclude cover/profile pictures and retain video or unsupported-stream results. If no video file is found, use **Open Reel in Browser**, play the Reel if Instagram permits it, then tap **Find media**. Video sources start unselected and show their source page; other videos may appear, so choose the Reel's video yourself. The app also rejects a detected image returned for a video download. This guard does not provide full Instagram extraction or guarantee that the reported Reel can be downloaded.
- **Ordinary webpage:** the app looks for actual media links in video/audio/source elements, media metadata, supported structured metadata, and images exposed by the page.
- **Page requiring login:** if it works in Safari, use **Share → Save with Dylan** on that page. The action can save exposed files that do not need additional cookie authentication. The app's separate embedded browser remains available for supported sessions; a website may reject it or require an unsupported sign-in flow.
- **Streaming-only player:** HLS `.m3u8`, DASH `.mpd`, and browser-only `blob:` addresses are not ordinary media files and are not supported by this version.
- **Protected content:** there is no payment, account-permission, or DRM bypass.
- **Expired link:** reopen the source page to obtain a fresh link.

Images found on ordinary pages can include thumbnails, icons, and advertisements. X pages use the separate post-only logic, and recognized Instagram Reel links use the video-only filter described above. Ordinary image downloads and Instagram `/p/` photo or mixed-carousel discovery keep their existing behavior. Page discovery remains a best-effort convenience, not a guarantee of full-site coverage.

HTML inspection is limited to 2 MiB. The ordinary-page inspector returns up to 150 sources; the browser inspector returns up to 250. The queue keeps up to 300 records and runs up to three transfers at a time. There is no fixed 4 GiB media limit: actual download size is constrained by available phone storage and the source. Clearing finished history makes room for new queue records without deleting downloaded files.

## Downloads and app lifecycle

The app uses Apple's background download sessions. iOS controls scheduling, network availability, and when a suspended app can run. A background session is not a promise that a download will continue after every kind of interruption. Force-quitting the app can cancel background transfers; reopen it and retry affected items. Keep it open while first inspecting a page or signing in.

Cancelled or failed jobs can be retried. A site may require you to inspect the page again if its temporary link or login has expired. Clearing finished history removes queue records; it does not delete the original files from the Downloads folder. To delete files, use Files. Uninstalling the app removes its private storage, so export anything you want to retain first.

## Privacy

There is no app-operated account, analytics service, advertising service, or remote downloader. Requests go to the websites you open and their media hosts. Those websites receive ordinary network information and any session cookies appropriate to the requested host.

Embedded-browser sign-ins stay in this app's WebKit storage. The app and Safari action do not import Safari's or another app's cookies. Eligible embedded-browser cookies can be used for a download you request there; cookies are not written into download-history JSON. The Safari action uses an ephemeral, cookie-free foreground session for its selected source file and keeps its temporary file only for export. Normal iPhone backups and exported Files locations follow your device/account settings.

## Installation routes

The [private source repository](https://github.com/Fureason/dylan-downloader-iphone) includes an Xcode project and a manually triggered Apple build. `VERIFICATION.md` records each release's tests, exact checksums, artifact expiration and remaining device checks. The workflow contains no Apple account credentials and does not publish an App Store release.

- **Access to a Mac:** open the Xcode project and choose your Apple account/team to build onto your connected iPhone.
- **Already using AltStore Classic:** import the verified update with the same account and signing setup. You do not need a Mac or to build the code yourself.

A free personal Apple account has a seven-day provisioning period. Refresh before it expires to keep the app launchable. [AltStore Classic 2.3 and later](https://faq.altstore.io/release-notes/altstore) supports [Remote AltServer](https://faq.altstore.io/altstore-classic/remote-altservers) installation and refresh over Wi-Fi with LocalDevVPN. AltStore also documents [fully on-device setup on iOS 27](https://bsky.app/profile/altstore.io/post/3mviuyldlt22q). Your configured home AltServer remains an alternative. Media downloads themselves run on the iPhone.

See `BUILDING.md` for exact build steps and `VERIFICATION.md` for the completed Apple build and simulator checks, plus the checks still required on a physical iPhone.

## Official references

- [Apple: personal developer account and seven-day provisioning](https://developer.apple.com/help/account/basics/about-your-developer-account/)
- [Apple: Xcode system requirements](https://developer.apple.com/xcode/system-requirements/)
- [Apple: background downloads](https://developer.apple.com/documentation/foundation/downloading-files-in-the-background)
- [Google: Share tabs in Chrome on iPhone](https://support.google.com/chrome/answer/10051760?co=GENIE.Platform%3DiOS&hl=en)
- [Apple: Safari extension webpage preprocessing](https://developer.apple.com/library/archive/documentation/General/Conceptual/ExtensibilityPG/ExtensionScenarios.html)
- [Apple: making Documents available through Files](https://developer.apple.com/library/archive/documentation/General/Reference/InfoPlistKeyReference/Articles/LaunchServicesKeys.html)
- [AltStore Classic: Windows installation](https://faq.altstore.io/altstore-classic/how-to-install-altstore-windows)
- [AltStore Classic: refresh behavior](https://faq.altstore.io/altstore-classic/your-altstore)
- [AltStore Classic: remote refresh](https://faq.altstore.io/altstore-classic/remote-altservers)
- [X: temporary login locks](https://help.x.com/en/managing-your-account/locked-out-after-too-many-login-attempts)
- [X: notices and age-restricted content](https://help.x.com/en/rules-and-policies/notices-on-x)

## Development

SwiftUI, Foundation, WebKit, UIKit, and Apple's JavaScriptCore; no third-party runtime packages. Requires iOS 17 or newer. JavaScriptCore runs a fixed public embed-token calculation, never website-provided code. The download core is separate from the iPhone interface so its URL, discovery, file-validation, and storage logic can be tested independently. Code changes must pass the Apple build gate. Successful compilation does not replace signing, installation, or real-device behavior checks.
