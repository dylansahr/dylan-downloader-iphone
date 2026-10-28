# Dylan Downloader for iPhone

A personal native iPhone downloader. Download processing happens on the iPhone; no Windows computer or hosted downloader needs to be running.

**Version 0.1.2, app build 3.** This update addresses the blank X/Twitter browser page reported after installing 0.1.1. X was sending the embedded browser to a Safari-only link before loading the webpage. The browser now includes a Safari compatibility product alongside its own app identity while preserving WebKit's native device and engine information. It also provides an **Open post in Browser** button directly beneath an unsuccessful X lookup.

The 0.1.2 IPA passed the Apple build and actual iPhone Simulator browser checks in [build #7](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/40778207728). The simulator loaded X's sign-in page for the reported post. Signing in and downloading its animation on a physical iPhone still need to be checked. The IPA needs your personal signing setup before it can launch.

## Update your installed app

1. Save `DylanDownloader-0.1.2-unsigned.ipa` to **Files** on your iPhone. It is also inside the ZIP from the [verified build #7 artifact](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/40778207728/artifacts/12855099968).
2. In **AltStore Classic → My Apps**, use the add/import control and choose that IPA. Use the same Apple account as your existing installation and keep AltServer reachable for signing.
3. Open **Dylan Downloader**, then follow the X/GIF steps below.

**Update the existing app; do not delete it first.** Deleting it can remove downloaded files. This release keeps the same app identifier and storage layout.

## X/Twitter GIFs: quick steps

1. Paste the individual post link in **Add link → Inspect link**. If X does not provide its media, tap **Open post in Browser** and sign in there if X asks.
2. Play the animation, tap **Find media**, choose **X GIF · MP4 original**, then tap **Download selected file**.
3. In **Downloads**, tap **Share file → Save to Files**.

X serves these GIF animations as MP4 files. This app saves that original without converting colors, dimensions, or frames. It does not convert the MP4 into a `.gif` file.

The app looks up attachments belonging to the exact post, with a browser fallback restricted to that post's own player. Profile pictures, replies, quoted posts and unrelated page images are excluded. If X provides no usable file, the app says so. You can browse a profile, but open the individual post before tapping **Find media**.

You can enter `x.com/username` without typing `https://`. External app and browser handoffs remain blocked. If a handoff prevents the webpage from loading, the app explains that failure and **Reload** retries the pending HTTPS page. The app still rejects insecure HTTP and other unsupported addresses.

## What this first version is for

- Save direct HTTPS video, audio, GIF, image, and other file links.
- Look for accessible media links in ordinary webpages.
- Open a webpage in the app's browser, sign in there if necessary, and look for media exposed by that page.
- Keep original downloaded file bytes without resizing, reducing frame rate, or converting the media.
- Keep a download queue with progress, cancel, retry, and a saved history.
- Export completed files through the iPhone share menu, including **Save to Files**.

This is an initial native implementation. It does not yet include the desktop app's yt-dlp/gallery-dl website extractors, video-to-GIF conversion, or extraction of audio from video. A native GIF stays a GIF; an animation served as MP4 stays MP4. There is no claim that every social-media post or website works.

## Downloading other files

1. Copy the media link or webpage link.
2. Open **Dylan Downloader → Add link** and paste the link.
3. Tap **Inspect link**, select the media you want, then tap **Download selected file**.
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
- **Ordinary webpage:** the app looks for actual media links in video/audio/source elements, media metadata, supported structured metadata, and images exposed by the page.
- **Page requiring login:** use the app's own browser. Its sign-in session is separate from Safari, X, and other iPhone apps. A website can still reject embedded browsers or require an unsupported authentication flow.
- **Streaming-only player:** HLS `.m3u8`, DASH `.mpd`, and browser-only `blob:` addresses are not ordinary media files and are not supported by this version.
- **Protected content:** there is no payment, account-permission, or DRM bypass.
- **Expired link:** reopen the source page to obtain a fresh link.

Images found on ordinary pages can include thumbnails, icons, and advertisements. X pages use the separate post-only logic above. Page discovery remains a best-effort convenience, not a guarantee of full-site coverage.

HTML inspection is limited to 2 MiB. The ordinary-page inspector returns up to 150 sources; the browser inspector returns up to 250. The queue keeps up to 300 records and runs up to three transfers at a time. There is no fixed 4 GiB media limit: actual download size is constrained by available phone storage and the source. Clearing finished history makes room for new queue records without deleting downloaded files.

## Downloads and app lifecycle

The app uses Apple's background download sessions. iOS controls scheduling, network availability, and when a suspended app can run. A background session is not a promise that a download will continue after every kind of interruption. Force-quitting the app can cancel background transfers; reopen it and retry affected items. Keep it open while first inspecting a page or signing in.

Cancelled or failed jobs can be retried. A site may require you to inspect the page again if its temporary link or login has expired. Clearing finished history removes queue records; it does not delete the original files from the Downloads folder. To delete files, use Files. Uninstalling the app removes its private storage, so export anything you want to retain first.

## Privacy

There is no app-operated account, analytics service, advertising service, or remote downloader. Requests go to the websites you open and their media hosts. Those websites receive ordinary network information and any session cookies appropriate to the requested host.

Browser sign-ins stay in this app's WebKit storage. The app does not import Safari's or another app's cookies. Eligible browser cookies can be used for a download you request; cookies are not written into download-history JSON. Normal iPhone backups and exported Files locations follow your device/account settings.

## Installation routes

The [private source repository](https://github.com/Fureason/dylan-downloader-iphone) includes an Xcode project, a macOS build script, and a manually triggered GitHub Actions workflow. The 0.1.2 packaging gate includes actual iOS Simulator browser checks before the device IPA is produced. Build #7 passed that gate and produced the verified unsigned IPA. See `VERIFICATION.md` for exact results, checksums and artifact expiration. The workflow contains no Apple account credentials and does not publish an App Store release.

- **Access to a Mac:** open the Xcode project and choose your Apple account/team to build onto your connected iPhone.
- **Windows only:** use the 0.1.2 IPA from its successful build, then use AltStore Classic/AltServer to sign and install it for your own phone. If an older version is installed, follow **Update your installed app** above. You do not need to build the code yourself.

A free personal Apple account has a seven-day provisioning period. Refresh before it expires to keep the app launchable. AltStore's available refresh methods are separate from the downloader: a native download does not require your PC to be running. Current AltStore Classic also supports Remote AltServer refresh over Wi-Fi after its initial computer pairing and LocalDevVPN setup; see `BUILDING.md`.

See `BUILDING.md` for exact build steps and `VERIFICATION.md` for the completed Apple build and simulator checks, plus the checks still required on a physical iPhone.

## Official references

- [Apple: personal developer account and seven-day provisioning](https://developer.apple.com/help/account/basics/about-your-developer-account/)
- [Apple: Xcode system requirements](https://developer.apple.com/xcode/system-requirements/)
- [Apple: background downloads](https://developer.apple.com/documentation/foundation/downloading-files-in-the-background)
- [Apple: making Documents available through Files](https://developer.apple.com/library/archive/documentation/General/Reference/InfoPlistKeyReference/Articles/LaunchServicesKeys.html)
- [AltStore Classic: Windows installation](https://faq.altstore.io/altstore-classic/how-to-install-altstore-windows)
- [AltStore Classic: refresh behavior](https://faq.altstore.io/altstore-classic/your-altstore)
- [AltStore Classic: remote refresh](https://faq.altstore.io/altstore-classic/remote-altservers)

## Development

SwiftUI, Foundation, WebKit, UIKit, and Apple's JavaScriptCore; no third-party runtime packages. Requires iOS 17 or newer. JavaScriptCore runs a fixed public embed-token calculation, never website-provided code. The download core is separate from the iPhone interface so its URL, discovery, file-validation, and storage logic can be tested independently. Code changes must pass the Apple build gate. Successful compilation does not replace signing, installation, or real-device behavior checks.
