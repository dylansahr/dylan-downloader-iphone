# Kimiko’s Downloader 0.1.38 (39)

Prepared update for Instagram Reel downloads and simpler save controls.

- Reads the selected Instagram Reel’s public media metadata, including the current nested Polaris video format and video-URL-only posts. Keeps signed video addresses unchanged, rejects cover images as video, and ignores metadata from other posts.
- Shows Video, GIF, and Video + GIF as three full-width vertical actions in the main app and Share screen. Removes More. Combined saving still creates two separate Photos assets, closes after both saves succeed, and retains GIF-only retry after the video was already saved.
- Retains PNG compatibility, system Paste, Add Link navigation, and the previous download checks.

The supplied Reel DfxY5MAhjYE was checked with the app’s anonymous request headers. Its exposed MP4 downloaded successfully: 413,391 bytes, H.264 video at 648×1152, AAC audio, about 6.38 seconds. No account session or third-party downloader was used. Live signed URLs and page content are not committed.

Local project/configuration, JavaScript syntax, source-integrity checks and the scoped JavaScript scanner against the returned page passed. The Mac build is configured to require 188 portable core tests and 121 native simulator tests, plus separate Photos permission preparation. These new Apple tests have not run yet; an IPA is published only after the complete gate succeeds. Physical iPhone host-app invocation remains untested.

Build branch: `build/kimiko-0.1.38`. Use the existing AltStore setup for the unsigned IPA and retain both embedded extensions.
