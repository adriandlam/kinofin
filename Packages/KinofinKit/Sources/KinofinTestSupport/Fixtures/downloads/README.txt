Downloads folders as today's two engines leave them on disk, written by hand (2026-12-20). Each folder here is a
Downloads root: <server>/<item>/ with download.json, the file or its .part, and item.json; rules.json sits at the root.

mac-partial, mac-finished: KinofinKit/Downloader.swift. The .part holds the real bytes so far (1,024 of 4,096) and the
manifest carries the server's Last-Modified for the Range and If-Range of a resume. No owner.

phone-partial, phone-finished: KinofinModels/TouchDownloads.swift. The .part is empty: the bytes are in URLSession's
own temporary file, their count is receivedBytes, and resume.data is what the system gave when the task was stopped
(here a stand-in: real resume data only means something to the system that made it, so the partial is a paused one
and no test resumes it). The manifest names its owner.

rules-without-owners is how the Mac writes rules.json; rules-with-owners how the iPhone does.

DownloadDiskCompatTests and DownloadEngineContractTests copy a folder to a scratch place and read it there. They are
the proof that downloads already on someone's disk keep working: do not edit these to make a test pass.
