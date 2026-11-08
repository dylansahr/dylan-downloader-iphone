# Kimiko’s Downloader 0.1.32 (33)

GIF-style animations delivered as MP4 now show their actual source format. Save original animation (MP4) preserves the supplied file, Save as GIF creates an animated image, and Save MP4 + GIF saves both formats. Actual GIF sources remain images. Video and cover selections remain independent.

If a Facebook Reel page omits the video source, the app checks Facebook’s public embedded player for the exact Reel. It parses bounded JSON data without executing page scripts, requires matching video IDs and approved media hosts, and prefers a complete HD MP4 with SD as a fallback. The earlier reported Reel exposed a complete 720×1280 H.264/AAC file through this route. Private, restricted or non-embeddable Reels can still fail. No login or cookies are imported, and covers are never saved as the requested video.

The Apple build passed 114 native simulator tests and 165 core tests, with zero failures or skips, plus separate Photos permission preparation. Tests verify the GIF format choices, animated GIF resource readback, exact-Reel and signed-source validation, MP4 and audio preservation through Photos, and independent cover selection. The live public MP4 was verified separately; physical iPhone host-app invocation was not tested.

The X public-post fallback, Safari finalization, batch saves, long GIF conversion, explicit Paste and localized Home Screen spacing are retained.

Verified source: `84ba1d8a921b79bc1eed50c3a9b47f21a62c07a9`.

Build: https://github.com/Fureason/dylan-downloader-iphone/actions/runs/42534605078
