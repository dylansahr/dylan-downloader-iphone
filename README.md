# Dylan Downloader for iPhone

A personal native iPhone downloader. Download processing happens on the iPhone; no Windows computer or hosted downloader needs to be running.

**Build status:** version **0.1.0** passed its actual macOS/Xcode build on **October 26, 2026**, in [private build #2](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/40418241444), using source commit [`ef16a88c9c58a02dd5437d661a2187108d72fba0`](https://github.com/Fureason/dylan-downloader-iphone/commit/ef16a88c9c58a02dd5437d661a2187108d72fba0). All 13 Core XCTest cases passed, both simulator and iPhone compilations succeeded, and the unsigned IPA passed structural checks. The app has not yet been launched or rendered in the simulator, signed, installed, or tested on a physical iPhone.

The [build #2 artifact](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/40418241444/artifacts/12696775854) contains `DylanDownloader-0.1.0-unsigned.ipa`, its checksum, and its build record. The IPA must be signed for your device before it can launch. See `BUILDING.md` for installation and `VERIFICATION.md` for the exact artifact identity and remaining checks.

## What this first version is for

- Save direct HTTPS video, audio, GIF, image, and other file links.
- Look for accessible media links in ordinary webpages.
- Open a webpage in the app's browser, sign in there if necessary, and look for media exposed by that page.
- Keep original downloaded file bytes without resizing, reducing frame rate, or converting the media.
- Keep a download queue with progress, cancel, retry, and a saved history.
- Export completed files through the iPhone share menu, including **Save to Files**.

This is an initial native implementation. It does not yet include the desktop app's yt-dlp/gallery-dl website extractors, video-to-GIF conversion, or extraction of audio from video. A native GIF stays a GIF; an animation served as MP4 stays MP4. There is no claim that every social-media post or website works.

## After the app has been built and installed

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
- **Ordinary webpage:** the app looks for actual media links in video/audio/source elements, media metadata, supported structured metadata, and images exposed by the page.
- **Page requiring login:** use the app's own browser. Its sign-in session is separate from Safari, X, and other iPhone apps. A website can still reject embedded browsers or require an unsupported authentication flow.
- **Streaming-only player:** HLS `.m3u8`, DASH `.mpd`, and browser-only `blob:` addresses are not ordinary media files and are not supported by this version.
- **Protected content:** there is no payment, account-permission, or DRM bypass.
- **Expired link:** reopen the source page to obtain a fresh link.

Images found on a page can include thumbnails, icons, and advertisements. Review the source and media type before saving. Page discovery is a best-effort convenience, not a guarantee of full-site coverage.

HTML inspection is limited to 2 MiB. The ordinary-page inspector returns up to 150 sources; the browser inspector returns up to 250. The queue keeps up to 300 records and runs up to three transfers at a time. There is no fixed 4 GiB media limit: actual download size is constrained by available phone storage and the source. Clearing finished history makes room for new queue records without deleting downloaded files.

## Downloads and app lifecycle

The app uses Apple's background download sessions. iOS controls scheduling, network availability, and when a suspended app can run. A background session is not a promise that a download will continue after every kind of interruption. Force-quitting the app can cancel background transfers; reopen it and retry affected items. Keep it open while first inspecting a page or signing in.

Cancelled or failed jobs can be retried. A site may require you to inspect the page again if its temporary link or login has expired. Clearing finished history removes queue records; it does not delete the original files from the Downloads folder. To delete files, use Files. Uninstalling the app removes its private storage, so export anything you want to retain first.

## Privacy

There is no app-operated account, analytics service, advertising service, or remote downloader. Requests go to the websites you open and their media hosts. Those websites receive ordinary network information and any session cookies appropriate to the requested host.

Browser sign-ins stay in this app's WebKit storage. The app does not import Safari's or another app's cookies. Eligible browser cookies can be used for a download you request; cookies are not written into download-history JSON. Normal iPhone backups and exported Files locations follow your device/account settings.

## Installation routes

The [private source repository](https://github.com/Fureason/dylan-downloader-iphone) includes an Xcode project, a macOS build script, and a manually triggered GitHub Actions workflow. Build #2 has produced an **unsigned** IPA for personal signing. The workflow contains no Apple account credentials and does not publish an App Store release.

- **Access to a Mac:** open the Xcode project and choose your Apple account/team to build onto your connected iPhone.
- **Windows only:** use the verified build #2 IPA, then use AltStore Classic/AltServer to sign and install it for your own phone. The private macOS workflow is available when you need to build a later source revision.

A free personal Apple account has a seven-day provisioning period. Refresh before it expires to keep the app launchable. AltStore's available refresh methods are separate from the downloader: a native download does not require your PC to be running. Current AltStore Classic also supports Remote AltServer refresh over Wi-Fi after its initial computer pairing and LocalDevVPN setup; see `BUILDING.md`.

See `BUILDING.md` for exact build steps and `VERIFICATION.md` for the distinction between checks run here and checks still required on Apple platforms.

## Official references

- [Apple: personal developer account and seven-day provisioning](https://developer.apple.com/help/account/basics/about-your-developer-account/)
- [Apple: Xcode system requirements](https://developer.apple.com/xcode/system-requirements/)
- [Apple: background downloads](https://developer.apple.com/documentation/foundation/downloading-files-in-the-background)
- [Apple: making Documents available through Files](https://developer.apple.com/library/archive/documentation/General/Reference/InfoPlistKeyReference/Articles/LaunchServicesKeys.html)
- [AltStore Classic: Windows installation](https://faq.altstore.io/altstore-classic/how-to-install-altstore-windows)
- [AltStore Classic: refresh behavior](https://faq.altstore.io/altstore-classic/your-altstore)
- [AltStore Classic: remote refresh](https://faq.altstore.io/altstore-classic/remote-altservers)

## Development

SwiftUI, Foundation, WebKit, and UIKit; no third-party runtime packages. Requires iOS 17 or newer. The download core is separate from the iPhone interface so its URL, discovery, file-validation, and storage logic can be tested independently. The complete native app compiled against the real Apple SDK in build #2; future code changes should pass the same build gate. Successful compilation does not replace signing, installation, or real-device behavior checks.
