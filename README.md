# Kimiko’s Downloader 0.1.29 (30)

Paste now uses an explicit user action to accept URL-only and text clipboard items. It no longer disables itself from a cached or text-only availability check. iOS may request paste permission when the user taps Paste. No clipboard contents are read in the background.

The English Home Screen display name uses one visible en space. The ASCII bundle names, identifiers and signing names remain unchanged for AltStore compatibility. The localized display string is packaged in en.lproj and checked in the IPA. iOS controls final truncation and Home Screen rendering; physical appearance still needs confirmation.

All 0.1.28 batch saving, conversion, source-quality, Share cleanup and X session behavior is retained. The Apple build passed 105 native plus 151 core tests with zero failures or skips, plus separate Photos permission preparation. The private pasteboard test covers URL-only, plain-text and empty input. The native host and IPA both verify the localized visible separator. Physical Home Screen rendering, paste permission prompts and installation still require iPhone confirmation.

Verified source commit: `ddf46d00a48b9aa2f7fd71090732be6d743bc777`.

Build: https://github.com/Fureason/dylan-downloader-iphone/actions/runs/42407838073
