# Kimiko’s Downloader 0.1.28 / build 29 — source candidate

This update adds **Save all remaining originals to Photos** for a post with multiple detected files. The foreground Share screen downloads and saves each file in turn, marks completed items and skips them on a retry. **Choose another item from this post** returns to the chooser without closing the extension or asking Safari to share again. A cancelled transfer removes its partial private files; already completed Photos saves remain saved.

The Share extension now closes its host UI request normally after cleanup, including an ordinary Close without a save. Host-request completion is separate from Photos-save success. Activation uses fuzzy version-2 matching for the existing supported URL, webpage, bounded text and movie types. These changes address the reported repeated-invocation failure; actual Share-row visibility on the user's iPhone still needs testing. The app cannot control Safari's Share Favorites or its address-bar long-press menu. After reinstalling, use **Share → More → Edit**, enable Kimiko and add it to Favorites in each host app.

Ordinary supported videos now offer GIF conversion as well as recognized animations. This includes a complete movie file explicitly shared by another app. The user can choose the unchanged original or an optional GIF. Conversion is limited to 30 seconds, 1,500 frames and 4 megapixels; it does not silently resize or discard source frames. GIF uses limited colors and centisecond frame delays, has no audio and changes file size. Converted GIFs cannot be a byte-identical substitute for the source video.

## X sharing and sign-in

X and Chrome can share an individual post link. Public lookup remains first. When it does not expose media, **Open X in Kimiko** opens a visible, restricted X webpage with its own persistent WebKit session. Sign in on X there if needed, return to the original post, play its video and tap **Find media**. A phone reset, reinstall or changed sideloading identity can remove that separate session. Chrome's and the X app's logins are not imported. Empty Safari page input now also offers this route. Both the initial save screen and the owned X view provide diagnostics that distinguish lookup from an actual browser scan, without URLs, credentials, cookies or page content.

The document-start observer and exact-post media checks remain in place. This implementation does not use the paid X API and cannot guarantee every website, protected player or account will expose a supported source.

## Source quality and efficiency

Direct photos, GIFs and videos are imported using the downloaded original resource. The app does not recompress, resize or reduce their frame rate. Supported HLS video/audio are assembled with passthrough export and validated encoded samples; the MP4 container and total file size can differ from the stream segments. The available website/CDN source may already differ from the creator's upload. Photos may display a derivative, but the original imported resource is retained.

Photos staging first tries a same-volume hard link and falls back to a byte copy, avoiding a second complete copy where supported. File metadata is measured alongside Photos import. Batch work stays bounded and foreground; this does not promise a particular network speed or introduce a quality-reducing shortcut.

## Validation status

Local project and resource checks pass. The Apple gate requires **105 native iOS runtime tests and 151 portable core tests**, plus separate Photos permission preparation. New or expanded checks cover real Photos imports of a video/GIF batch with exact byte readback, retry without duplicate saves, cancellation, choosing another item in the same controller, and GIF conversion from animation, ordinary-video and local-movie inputs. A native build and these tests are pending; there is no compiled 0.1.28 IPA yet.

The first Apple test attempt stopped without publishing an IPA when the existing delayed-source fixture timed out loading its local WebKit page. Its offline load now allows a finite 30-second cold start and verifies a per-load document identifier before running the unchanged source and completion assertions. The full gate must pass from this new source.

The manual private GitHub workflow at `.github/workflows/ios-private-build.yml` runs the full native gate before publishing the unsigned IPA and verification archive. It uses installed Xcode and an iPhone simulator without Expo. A passing simulator run does not establish real X sign-in, physical Share-menu visibility, personal signing or iPhone installation.
