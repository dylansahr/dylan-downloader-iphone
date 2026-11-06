# Kimiko’s Downloader 0.1.28 / build 29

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

The complete GitHub Actions Mac build passed **105 native iOS runtime tests and 151 portable core tests**, with zero failures or skips, plus one separate Photos permission preparation test. Xcode compiled new simulator and arm64 iPhone products for the app, Share extension, and Safari helper. The downloaded unsigned IPA was independently checked against its frozen native source, bundle metadata, capture resources, test evidence, and SHA-256 records.

The new video/GIF batch fixture creates real Photos assets and reads back each original resource byte for byte. Other fixtures cover retry without repeating completed saves, cancellation, choosing another item in the same controller, ordinary Close completion, and real Photos GIF imports from animation, ordinary-video and local-movie inputs. Tests do not equate host-request completion with a Photos save.

The first run stopped without publishing an IPA because an existing delayed-source fixture timed out loading its offline WebKit document. The corrected fixture allows a finite 30-second cold start and verifies a per-load document identifier before running the same source and completion assertions. The complete gate then ran again from the corrected frozen source; no test was skipped.

Real X account sign-in, persistence across actual Share-extension processes, physical Safari/Chrome/X Share availability, reported-post downloading, and iPhone installation still require phone testing. The WebKit session fixture uses an isolated persistent store and synthetic cookie. Its result does not establish that X will accept a particular real account or session, or that Safari will keep the app visible in its Share row.

## Build and installation

Source commit: `bacee6bb88fa6e30826bd77d612d80409c4e9603`.

[Verified build run](https://github.com/Fureason/dylan-downloader-iphone/actions/runs/42287385958)

The manual workflow at `.github/workflows/ios-private-build.yml` runs on a Mac with installed Xcode 26 or newer and a compatible iPhone simulator. It publishes an unsigned IPA and verification archive only after the complete native gate passes. It uses no Expo service or X API. Private-repository build capacity depends on the account’s included allowance and billing settings.

Install the unsigned IPA with the existing AltStore signing setup and keep both extensions. If the IPA link cannot be downloaded, extract the Install ZIP in Files and select its IPA with AltStore’s + button. Confirm 0.1.28 (29) after installation. After a reset, set Share Favorites again and sign in separately within **Open X in Kimiko** when needed. Keep the foreground Share screen open during batch saving or conversion. Test repeated Close/reopen and Save/Done on the phone.
