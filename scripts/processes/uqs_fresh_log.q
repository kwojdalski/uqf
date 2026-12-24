/ uqs_fresh_log.q - stp1 waits for the next second before it opens its logs, so no two runs of it write one file.
/ .
/ TorQ names a log by the second it is opened in (.stplg.gentimeformat). A plant started again within that second reopened the
/ earlier run's file and listed it twice in stpmeta, and every subscriber that replays on starting (rdb1, wdb1, a job) read it once
/ per listing: duplicate rows, which wdb1 then saved to the HDB. This run began after the last one ended, so a log opened in a
/ later second than this load has a name of its own. stp1 loads this BEFORE segmentedtickerplant.q, which opens the logs as it
/ loads (VENDORED_LOAD_OVERLAY in python/uqs/src/uqs/stack/procs.py). It costs a start up to about a second.
system "sleep ",string 1.01-((("j"$.z.p) mod 1000000000)%1e9);
