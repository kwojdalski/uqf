/ run_selected_load.q - the declaration load a process makes when it names what it runs (#3314). Run as a CHILD process
/ through .qt.support.selected_load: q tests/q/run_selected_load.q <job or process name>
/ .
/ Sets .qetl.load.only to the name, as scripts/processes/torq_backfill.q does for -worker, loads the tree, and prints
/ RESULT|ok|<every bounded worker defined, space-separated>, or RESULT|fail|<the load's error>. It names no job itself, so a
/ feature's removal takes only its own test. The parent has loaded the whole tree, so a selected load needs a fresh process.

.qetl.load.only:enlist `$first .z.x;
r:@[{system "l src/init.q"; system "l src/etl/init.q"; ""};::;{x}];
-1 "RESULT|",$[count r; "fail|",r; "ok|"," " sv string .qetl.job.bounded.defined[]];
exit 0
