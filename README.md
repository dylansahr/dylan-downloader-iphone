# Kimiko’s Downloader 0.1.39 (40)

Prepared fix for downloading and converting multiple selected animations.

- Video, GIF, and Video + GIF apply to all selected compatible items in the Share screen and main app. The three video actions stay vertically stacked.
- MP4 animations are converted individually. Existing GIFs retain their original animated bytes. Static covers are not converted into pretend GIF animations.
- Video + GIF creates two separate Photos assets for every selected video. The menu closes after all requested saves succeed.
- Retrying a partial batch skips completed items and reuses a retained original video when its GIF conversion failed. The remaining pairs continue in combined mode. Cancellation stops further work without repeating completed saves.

The existing Instagram Reel, Facebook, PNG compatibility, system Paste, and Add Link navigation fixes are retained. GIF palette/timing limits remain format constraints.

The Mac release gate requires 189 portable core tests and 126 native simulator tests, plus separate Photos permission preparation and IPA inspection. Local configuration/source checks do not replace Apple compilation or executed native tests. This update is prepared; those new Mac checks are pending. Physical iPhone host-app invocation is not verified.

Build branch: `build/kimiko-0.1.39`. Install the finished unsigned IPA through the existing AltStore setup and keep both embedded extensions.
