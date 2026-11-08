# Kimiko’s Downloader 0.1.30 (31)

Save video + GIF saves the original video, then creates and imports a GIF in the same session. The action appears in Share, link results and Downloads. If GIF conversion or import fails after the video is saved, the app reports that partial result and can retry the GIF without saving another copy of the video. Original source bytes are preserved.

GIF conversion no longer has the former 30-second, 1,500-frame or 256 MB output caps. It streams frames with lookahead, checks free storage, and removes failed partial output. Dimensions and source picture frames are retained within the existing per-frame limits (4 megapixels, 4,096 pixels per side). GIF still has 256-color palettes, hundredth-second timing and no audio. Unsupported timing is rejected instead of dropping frames or silently stretching every fast frame. Playback apps may impose their own timing; keep the original video for exact quality and frame timing. Long conversions need storage and a foreground screen; iOS execution limits still apply.

Safari page input now returns the documented finalization item on Close and Done. The idempotent JavaScript finalizer releases polling work without reloading the document or clearing captured media. A native WebKit fixture closes once and saves the same video twice in one unchanged document. This is a candidate fix for the reported disappearing Share entry; physical iPhone Share-menu visibility still needs confirmation.

The Apple build passed 110 native runtime and 151 core tests with zero failures or skips, plus separate Photos permission preparation. Tests include real PhotoKit video/GIF readback, partial-save recovery without duplicate video imports, a 64.04-second/1,601-frame movie, 60 fps cumulative GIF timing, source-byte preservation, storage policy and cancellation cleanup. The working Home Screen separator, explicit Paste action, batch original saves and X-session behavior are retained.

Verified source commit: `ce15a0e2c0af17e9e57cd5b73f6b7b4eb981fa68`.

Build: https://github.com/Fureason/dylan-downloader-iphone/actions/runs/42462019535
