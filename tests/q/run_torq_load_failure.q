/ run_torq_load_failure.q - a TorQ process script loaded the way TorQ's loadf0 loads it without -stop (lib/torq/torq.q),
/ for .qt.qetl.load.test_a_torq_process_whose_load_fails_exits_1 (#3324). Run as a CHILD process:
/   UQF_ROOT=<repo> q tests/q/run_torq_load_failure.q <script> <its flags>
/ .
/ loadf0 logs a script's error and carries on, so a script that does not exit on a failed load leaves the process
/ running. This prints LOAD_RETURNED and exits 0 when the script returned; the script itself must exit 1 first. Only
/ .qtorq.load_uqf of TorQ's side is defined (scripts/processes/torq_pipeline.q, which TorQ loads before a stream);
/ no TorQ starts and no port opens.

\l scripts/processes/torq_pipeline.q
.lg.e:{[id;msg] -1 "TorQ ERROR ",string[id],": ",msg};
@[system;"l ",first .z.x;{.lg.e[`fileload;"failed to load: ",x]}];
-1 "LOAD_RETURNED";
exit 0
