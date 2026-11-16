# 0.1.39 (40) — prepared update

GIF and Video + GIF actions operate on the complete selected video batch in the Share screen and main app. Actual GIF sources can be saved with the GIF action without reconversion. Mixed video/GIF selections produce animated GIFs, while static pictures and cover images must be deselected for GIF conversion.

The Share controller processes one file at a time, imports each output into Photos, and closes after the entire requested batch succeeds. Video + GIF produces two separate assets per selected video. Completed items are skipped on retry; a retained video whose GIF failed is reused without saving its original again, and the remaining combined pairs continue in their original mode. Cancelling stops the active transfer and retains earlier successful Photos saves.

Local project/configuration and source checks are required before building. The complete Mac gate requires 189 portable core tests and 126 native simulator tests, including new batch conversion, unchanged GIF resource, retry and cancellation cases. The Apple build and tests are pending; no new IPA has been produced yet.
