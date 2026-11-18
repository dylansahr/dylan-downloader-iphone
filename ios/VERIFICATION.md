# Verification scope — 0.1.40 / build 41

This file describes the required checks. Actual executed counts, outcomes, source hashes and artifact hashes belong to the current IPA’s `build-record.json` and verification archive. Source preparation alone is not a passing release result.

New offline coverage includes exact Pixiv artwork metadata, complete image sets, animation archive identity and timing, signed URL preservation, JoyReactor post ownership and media selection, Google text/URL sharing, visible browser recovery, separate sessions, cancellation and stale-result rejection. Real ImageIO GIF readback checks frame order, dimensions, timing, loop behavior and binary transparency. Invalid ZIP structures, CRC mismatches, duplicate/traversal entries, expansion limits, malformed media and cancelled work must leave no partial output.

The gate retains all previous download, X/HLS, Instagram/Facebook, video/GIF batch, Photos, and navigation regression tests. Build metadata, compiled arm64 app/extensions, native icon resources and privacy declarations are inspected after compilation.

## Device checks still needed

- Install the update through the existing AltStore setup with both extensions retained.
- In Google or Chrome, open the exact post and choose Share → Kimiko Downloader.
- Check an ordinary image, JoyReactor GIF/video and Pixiv Ugoira; verify the resulting asset animates in Photos.
- If the shared link requires an account, use Open page in Kimiko, sign in there, return to the artwork, and tap Find media.
- Verify cancellation and batch saving on the phone.

No live Pixiv/JoyReactor account or reported artwork was accessed by the test suite. Offline fixture success does not establish that a specific remote post is accessible, or that the service will permit a separate media download. Site challenges and permissions are respected.
