# Kimiko’s Downloader 0.1.48 (52)

- Share or paste a public Reddit post, gallery or short share link. Kimiko selects the post’s own photos and GIFs. For supported Reddit videos, it combines the video and any advertised AAC audio into one MP4.
- In the YouTube app, tap **Share**, tap **More** if needed, then choose **Save with Kimiko**. Kimiko can save a combined MP4 or join separate H.264 video and AAC audio files into one MP4. If the first file is unavailable, Kimiko checks more of the video’s advertised MP4 and AAC options. When it can’t find a complete copy with sound, the Share panel shows the reason and lets you retry there.
- Share or paste a SoundCloud track link to check whether it offers a free file download. For an available track, open SoundCloud in Kimiko and choose **More → Download file**. Kimiko exports the original audio, MP3, Ogg Vorbis, FLAC, AAC, Apple Lossless, WAV, or AIFF to Files, with an option to include cover art. Use **Convert Audio from Files** to convert a file you already have.
- File sizes appear as results load, when the server reports a total. GIF conversion reuses its rotation canvas, and batches of original videos can transfer in parallel.
- The Paste button reads the copied link text. For a public Instagram photo, Kimiko also checks the matching post’s embed for a full-frame photo when the public page has only a preview.
- The primary save button saves recognized animations as GIFs. The **Video** and **Video + GIF** options remain available for convertible sources. While saving a video batch as GIFs, Kimiko can download the next video during conversion.

## Other download features

- Share an X post or paste its link to save the full-size version of each eligible photo. The menu shows a small preview while the save requests the original directly. If X reports that the original is gone, Kimiko tries the photo URL from the post once.
- Photo batches in the share menu download up to three pictures at a time, save the selected pictures in order, and close after the batch saves.
- Supported video streams fetch up to three parts in parallel and assemble the original video and audio in order.
- GIF conversion avoids an extra copy of each decoded frame and keeps the existing frame timing.

The release build and test instructions are in `ios/BUILDING.md`. The verified IPA can be installed through AltStore with both embedded extensions.
