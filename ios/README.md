# Kimiko’s Downloader native iOS project

Source version **0.1.41 / build 42**. See the repository README for this update’s behavior and limits.

The app and Share extension share the bounded media-discovery and download code in `DylanDownloader/Core`. The visible artwork browser supplies only validated media metadata from the exact post. Native Ugoira conversion reads PNG/JPEG frames in metadata order, preserves representable timing and binary transparency, and checks the ZIP before producing a GIF. Unsupported archives, partial transparency, unsafe dimensions and unrepresentable timing produce clear errors.

The GIF format uses a palette and hundredths-of-a-second timing; conversion is not a claim of lossless original color reproduction. No arbitrary frame rate replaces the artwork’s timing. The original archive is temporary and removed after completion/cancellation.

The source and generated project are versioned together. Build artifacts are emitted only after the full gate described in `BUILDING.md` passes. `VERIFICATION.md` distinguishes fixture coverage from physical-device checks.
