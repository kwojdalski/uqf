/ stop_signal.q - whether the uqs that runs this q has asked it to stop, or has gone (.qstop).
/ .
/ replay_hdb.q and compress_offline.q load it and ask at their own safe points, where they look for --stop-file. The other half is
/ python/uqs/src/uqs/stack/q_child.py: this q starts with the signals that end a command blocked, so nothing a terminal or an operator
/ sends ends it but SIGKILL. uqs makes the file UQF_STOP_FILE names when it is signalled itself, and wrote its own pid beside it: a uqs
/ that was killed outright (SIGKILL, an out-of-memory kill) can ask for nothing, so its pid no longer being this q's parent asks too.

/ The pid of this process's parent now; null where ps cannot say.
/ @return the pid, a long
.qstop.ppid:{[] @[{"J"$trim first system "ps -o ppid= -p ",string .z.i};::;{[e] 0N}]}

/ When the parent is next looked at: ps is a process of its own, so once a second.
.qstop.next:0Np

/ Why uqs wants this q to stop, "" while it does not. Always "" for a q uqs did not start.
/ @return a string
/ @eg .qstop.reason[]  ->  ""
.qstop.reason:{[]
    f:getenv`UQF_STOP_FILE;
    if[0=count f; :""];
    if[not ()~key hsym `$f; :"interrupted by a signal"];
    if[.z.p<.qstop.next; :""];
    .qstop.next:.z.p+0D00:00:01;
    was:@[{"J"$first read0 hsym `$x,".parent"};f;{[e] 0N}];
    now:.qstop.ppid[];
    $[(null was) or null now; ""; was=now; ""; "the uqs that started this is gone"]}
