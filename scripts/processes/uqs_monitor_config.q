/ uqs_monitor_config.q - point TorQ's monitor at the checks uqs generates (#3609).
/ .
/ Loaded by monitor1 BEFORE ${KDBCODE}/processes/monitor.q (VENDORED_LOAD_OVERLAY in
/ python/uqs/src/uqs/stack/procs.py). monitor.q reads its config path once, as
/ `.monitor.configcsv:@[value;`.monitor.configcsv;...]`, when it loads, so a value set here
/ is the one it keeps. The generated file holds the starter pack's rows and a stale-beat
/ and a passed-deadline check per job process (python/uqs/src/uqs/stack/monitor_checks.py),
/ written into TORQDATA by bootstrap on every start.

\d .monitor

configcsv:hsym `$getenv[`TORQDATA],"/monitorconfig.csv";

\d .
