# Kimiko’s Downloader 0.1.31 (32)

Video and cover images are separate selections in Share and Add link. Choose either one or both, then save the selection to Photos. Covers are offered when a supported video exposes a poster; repeated covers are deduplicated and cannot crowd out original media. A failed cover save can be retried without importing the already-saved video again.

When X’s public embed lookup returns no supported media, Kimiko checks FxEmbed with only the public post ID. It sends no passwords, cookies or account tokens. Results must identify the exact requested public post and use trusted X media hosts. Quoted posts, protected-post responses and proxy download addresses are rejected. The UI discloses the provider. This does not remove a site's sign-in or age requirements or import the X app's or Chrome's login.

Facebook Reel/share-video pages no longer report cover metadata as a video download. Exposed media files and exact-video JSON sources can supply a video; covers remain optional photos attached to available videos. The supplied live Reel returned cover metadata without a public video address, so its live video retrieval remains unverified. A signed-in Safari page may expose a usable source; some players still do not.

The Apple gate passed 113 native simulator tests and 161 portable core tests, with zero failures or skips, plus separate Photos permission preparation. Native fixtures verify the public X fallback through Share and real PhotoKit readback, Facebook cover rejection, video-only/cover-only/combined selections, source-byte preservation and cover retry without duplicate video imports. No physical X, Chrome, Facebook or Safari host invocation was tested.

The existing original video + GIF action, long-video GIF conversion, Safari finalization handshake, batch originals, explicit Paste action and working localized Home Screen separator are retained. Original file downloads remain unchanged; GIF conversion changes color depth and timing and removes audio.

Verified source commit: `df3ed0e536369daf82dd9eb3e2e08813976ed6df`.

Build: https://github.com/Fureason/dylan-downloader-iphone/actions/runs/42531344392
