/ uqs_replay_clean.q - tpreplay1 empties a day although one of its tables has no partition there.
/ .
/ tickerlogreplay.q's cleanhdb deletes the tables it replays one after another with .os.deldir (`rm -r`), which throws on a
/ directory that is not there: the replay died with the tables before it already deleted, and every later one died there too.
/ A day holding only backfilled tables, or a table added since, is such a day. `uqs data replay` always names the tables
/ (python/uqs/src/uqs/stack/replay_tables.py), so it is reached. Nothing to delete is nothing to do.
/ tpreplay1 loads this BEFORE tickerlogreplay.q, which replays as it loads (VENDORED_LOAD_OVERLAY in
/ python/uqs/src/uqs/stack/procs.py).
if[not `uqs_deldir in key `.os; .os.uqs_deldir:.os.deldir];
.os.deldir:{[dir] if[not ()~key hsym `$.os.pth dir; .os.uqs_deldir dir]};
