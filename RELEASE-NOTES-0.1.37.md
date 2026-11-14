# Kimiko’s Downloader 0.1.37 (38)

Prepared source update. An installable IPA and the Mac test results are pending.

- Save still WebP, AVIF, BMP and other Image I/O-readable formats that need conversion as PNG. Keep the full decoded picture dimensions, apply orientation and retain transparency. Original source files are not overwritten. Photos-native JPEG, PNG, HEIF, TIFF and GIF files retain their original format.
- Reject animated/multiple-page non-native images instead of silently flattening them. Automatic conversion is limited to 24 megapixels; oversized, corrupt or unsupported originals stay available after a failed save. No automatic resizing is introduced.
- Use Apple’s Paste button and the item providers it delivers. Remove direct clipboard reads from the main Paste action. Pasted text can contain a single link; ambiguous links are rejected. This does not change the system’s Photos permission requirement.
- Remove the Safari tab and in-app Safari launcher. Keep Add Link selected while a save runs and after it completes. Show a short saving/saved status there. Downloads remains available as a manual tab. Optional Open in browser actions use the user’s default browser. The Share extension and optional browser helper remain included.
- Recognize Facebook profile-video title paths and video.php links. Regular videos use the regular public player rather than a Reel URL. An exposed public player is also checked when a known video’s page refuses anonymous access.
- Inspect attachments of the exact Facebook post, including attached videos whose IDs differ from the post ID, and read nested complete-file delivery fields. Support Facebook photo links and full-frame photo attachments, with scoped photo metadata fallback. Do not substitute avatars, recommendations or Reel covers for selected media.
- Accept Facebook and Instagram media links in text-only shares. Keep signed media URLs unchanged. No Facebook account login is imported, and private or unavailable sources remain unsupported. The user no longer has the failing Facebook link, so that particular post cannot be verified.
- Simplify the sharing help to three short steps, with extra details collapsed.

Local validation covers project generation, references, resources, source-copy integrity and script syntax. The required Mac gate is 184 portable tests and 119 native tests, plus the separate Photos-permission preparation. New and updated fixtures cover scoped Facebook posts/photos, PNG Photos resources, animation/corrupt-image rejection, delivered paste providers and the main tab after a Photos save. No physical-device result or measured speed/size improvement is claimed before the build.
