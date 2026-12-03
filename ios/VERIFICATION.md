# Verification scope — 0.1.48 / build 52

This file describes the required checks. Actual executed counts, outcomes, source hashes and artifact hashes belong to the current IPA’s `build-record.json` and verification archive. Source preparation alone is not a passing release result.

The X photo fixtures check URL formats, original and preview selection, single fallback for a missing original, preservation of downloaded bytes, and handling of access-denied responses. The streaming fixtures check that three requests can be in flight and cancel together, and compare assembled video and audio with the input samples. ImageIO readback checks GIF frame order, dimensions, timing, local palettes, loop behavior and transparency.

Photo batch fixtures hold an early response open to check that three requests start in parallel. They verify ordered saves, reuse of successful transfers after retry, cleanup on cancellation, and dismissal after the last save.

Paste fixtures supply conflicting URL and text representations and verify that Paste uses the copied text. Instagram fixtures check the fallback to a public embed owned by the exact post and reject cropped preview images. GIF batch fixtures exercise the default animation format and check that the next video can start transferring during conversion. Audio fixtures verify each exported container and compare the unconverted file with the original bytes. SoundCloud fixtures check the selected track’s download setting, reject unrelated track metadata, and verify extensionless original audio attachments.

The YouTube fixtures verify exact-video matching, desktop quality priority, and mobile lookups using the original signed GET. The fixtures check that lookup can recover after YouTube refuses a combined file, video track or audio track. Both separate tracks must pass the lookup before Kimiko offers the video. A failed lookup keeps the retry in the Share panel and displays the failure that occurred. Native fixtures check that YouTube share text leads to a video with audio saved to Photos and that the menu closes after saving. They also check that desktop and mobile video and audio tracks survive muxing with their original timing and that a short audio response leaves no partial output.

The Reddit fixtures check post ownership after short links resolve, ordered gallery files, GIF originals, and complete video and AAC tracks. The native fixture checks that muxing keeps both encoded tracks and that a missing audio track prevents a silent save.

The gate includes download, X/HLS, Instagram/Facebook, Pixiv/JoyReactor, video/GIF batch, Photos, and navigation regression tests. It also inspects build metadata, compiled arm64 app and extensions, native icon resources, and privacy declarations.

## Device checks still needed

- Install the update through the existing AltStore setup with both extensions retained.
- Share an X photo post to Kimiko and compare the saved photo’s dimensions in Photos with X’s full-size image.
- Save a streamed video and a GIF and confirm playback. Compare download and conversion times on the same source and connection.
- Open a SoundCloud track with an enabled **Download file** action. After saving the track from Files, verify playback and cover art.
- From the YouTube app, share a video to **Save with Kimiko**. Confirm that the MP4 plays with sound in Photos and the menu closes after saving.
- Share a Reddit photo gallery and native video from the Reddit app. Compare the gallery to the post and play the saved MP4 with audio in Photos.
