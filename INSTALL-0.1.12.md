# Install Kimiko’s Downloader 0.1.12 / build 13

Use **the same personal signing and installation method you used previously** with `DylanDownloader-0.1.12-unsigned.ipa`. The IPA is unsigned and requires personal signing. Keep the embedded **Save with Kimiko** Share extension when signing and installing.

1. Use an update installation over the existing Kimiko’s Downloader app with the same signing identity and identifiers to preserve its downloaded files. Avoid deleting the existing app first.
2. Keep the Share extension included when your installer processes the IPA. The app's bundle identifier is `app.dylan.downloader`; the extension's is `app.dylan.downloader.safari-action`.
3. After installation, open Kimiko’s Downloader. In X's Share menu, choose **Kimiko’s Downloader's Kimiko icon** in the apps row; it opens the **Save with Kimiko** panel.
4. Share the reported post from X. If public lookup cannot find the media, the post opens inside Dylan. Sign in on X's own page there if prompted, then use **Return to shared post**, play or reveal the video, and tap **Find video** followed by **Download to Photos**. Use X's email or username sign-in in this view; Google and Apple sign-in cannot complete here. The browser keeps its own session, so this route does not require Safari.
5. Confirm the expected duration and synchronized audio in the saved file, and check Photos saving and Files export. The exact reported clip was not downloaded during development, so this remains a device check.
6. After a failed attempt, try the retry action and check that Share remains available. Also check a cancelled transfer before starting another share.

Opening the IPA in Safari does not install it. This release's automated simulator results do not substitute for the installation and physical-device checks above. Accepting a YouTube link through Share does not establish download availability: the exact-video response must already supply an accessible complete MP4 with audio, and no live YouTube download was verified.

Use `RELEASE-NOTES-0.1.12.md` for tested scope, remaining limitations and exact release hashes. The successful EAS build ID is `403b7e83-4ceb-4348-8c6f-368b54542dba`.
