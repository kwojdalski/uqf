/ stop_signal.q - whether the uqs that runs this q has asked it to stop, or has gone (.qstop).
/ .
/ replay_hdb.q and compress_offline.q load it and ask at their own safe points, where they look for --stop-file. The other half is
/ python/uqs/src/uqs/stack/q_child.py: this q starts with the signals that end a command blocked, so nothing a terminal or an operator
/ sends ends it but SIGKILL. uqs makes the file UQF_STOP_FILE names when it is signalled itself, and wrote its own pid beside it: a uqs
/ that was killed outright (SIGKILL, an out-of-memory kill) can ask for nothing, so its pid being gone asks too. The pid itself, not
/ this q's parent: QCMD may be a wrapper that stays between the two, and outlives uqs.

/ The pid of the uqs that runs this q, from beside its stop file; null for a q uqs did not start.
/ @return the pid, a long
.qstop.uqs:{[] $[count f:getenv`UQF_STOP_FILE; @[{"J"$first read0 hsym `$x,".parent"};f;{[e] 0N}]; 0N]}

/ Is a process there? One that has ended and waits for its parent to read its status is not.
/ @param pid the pid, a long
/ @return a boolean
/ @private
.qstop.running:{[pid]
    p:string pid;
    ask:"case \"$(ps -o stat= -p ",p," 2>/dev/null)\" in Z*) echo gone;; *) kill -0 ",p," 2>/dev/null && echo up || echo gone;; esac";
    "up"~@[{first system x};ask;{[e] "up"}]}

/ Whether that pid could be seen from here when this q started. One that cannot - a QCMD that runs q in a container - is never
/ missed.
.qstop.watched:$[null .qstop.uqs[]; 0b; .qstop.running .qstop.uqs[]]

/ When it is next looked at: a shell each time, so once a second.
.qstop.next:0Np

/ Why uqs wants this q to stop, "" while it does not. Always "" for a q uqs did not start.
/ @return a string
.qstop.reason:{[]
    f:getenv`UQF_STOP_FILE;
    if[0=count f; :""];
    if[not ()~key hsym `$f; :"interrupted by a signal"];
    if[(not .qstop.watched) or .z.p<.qstop.next; :""];
    .qstop.next:.z.p+0D00:00:01;
    $[.qstop.running .qstop.uqs[]; ""; "the uqs that started this is gone"]}
