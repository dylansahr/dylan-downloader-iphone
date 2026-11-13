# Kimiko’s Downloader 0.1.36 (37)

Prepared source update; an installable IPA has not been built or tested yet.

- Keep Video, GIF and More together on the main app’s video selection screen. Video + GIF stays under More. The Share popup still closes only after the requested Photos saves succeed.
- Combine simultaneous file-size checks for the same signed URL and requesting origin. Reuse successful sizes for 60 seconds and unavailable sizes for five seconds. Size checks remain optional HEAD requests and never block saving.
- Avoid copying each entire encoded GIF frame into a second byte array. Throttle Share conversion progress updates while retaining every encoded frame and its existing timing, dimensions and palette handling.
- Keep known sizes and cover labels when adding a download to the app queue.
- Keep the selected YouTube video’s title and valid reported complete-file size. YouTube watch links, Shorts and youtu.be links already enter the Share flow. The current resolver can offer only an exposed complete MP4 containing video and audio; player-processing, separate-track, live and protected playback remain unsupported. This update does not establish reliable downloading of every YouTube video.

No measured download-speed improvement or IPA size reduction is claimed. The previous 0.1.35 IPA was 7,678,458 bytes. No new third-party runtime dependency is added.

Validation before the Mac build: project generation, resource/configuration validation, source-copy integrity and whitespace checks. Five new portable regression tests cover simultaneous checks, cancellation, cache expiry, signed URL/origin separation, playlist and metadata handling, and YouTube title/size parsing. The required Mac gate is 177 portable tests and 117 native tests; it has not run for this update yet.
