# Kimiko’s Downloader 0.1.40 (41)

Fixes Pixiv and JoyReactor artwork discovery and the Google/Chrome Share flow.

- Pixiv artwork URLs use exact-artwork metadata for original images and complete image sets. Ugoira animation archives and their frame timings are converted to an actual animated GIF before Photos saving.
- JoyReactor discovery is limited to the selected post’s media. Explicit full/original links take precedence over thumbnails; comments, avatars and other posts are excluded.
- Google/Chrome URL and bounded text sharing recognize individual artwork links and Google wrapper URLs. Wrappers follow real HTTPS redirects; query parameters are not decoded into guessed destinations.
- When public artwork lookup needs a session, **Open page in Kimiko** opens a visible browser. Sign in there if needed, return to the shared artwork, then tap **Find media**. Google/Chrome account cookies are not imported. A visible website check must be completed by the user.
- The same bounded Pixiv reader is used by the main app’s browser. GIF conversion processes frames sequentially; the main download queue runs one Ugoira conversion at a time.
- Existing video, GIF, Video + GIF, batch retry, Instagram/Facebook, Paste and navigation behavior is retained.

The source is prepared for the complete Apple release gate. A successful current-run build record must accompany the IPA before calling it verified. Local source/JavaScript checks do not replace compilation, native tests, or phone testing.

Pixiv/JoyReactor tests use offline synthetic fixtures. The three reported live links, actual account sign-in, and Google/Chrome Share invocation on the user’s physical iPhone are not verified here.

Build branch: `build/kimiko-0.1.40`. Build instructions are in `ios/BUILDING.md`. Install the finished unsigned IPA through the existing AltStore setup, update the installed app, and keep both embedded extensions.
