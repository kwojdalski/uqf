/ append_log.q - an append-only log of table rows beside a durable base file (.qetl.alog, #3567).
/ .
/ The reactions ledger and etl_run_meta were rewritten whole on every change. A change now appends ONE record to a tail
/ file with a single write, and the owner folds the tail into its base (durable_set: written, then renamed in) once it
/ holds max_tail records. A record is a 4-byte length and the serialized table, so a record cut short by a crash is
/ recognized: scan stops at it, and the owner is told (torn) to log it. The base is never touched by an append, so a
/ torn tail cannot corrupt it; the torn bytes are cut off before the next append.
/ .
/ No dependency on the rest of the core, so the files that use it do not join a cycle (scripts/gates/policy/core_cycles.py).
/ A fold writes the base BEFORE it clears the tail, so a stop between the two leaves rows in both: a reader takes each
/ record's rows only when the state does not hold them already (new_rows).

\d .

/ How many records the tail holds before its owner folds it into the base.
.qetl.alog.max_tail:256

/ Private: shell-quote one word, as .qetl.job.bounded.state.shell_word does - a local copy, because calling that
/ one makes this file join the core dependency cycle (core_cycles.py).
/ @private
.qetl.alog.shell_word:{[s] "'",(ssr[s;"'";"'\\''"]),"'"}


/ Read a tail: the records it holds, and whether bytes follow the last whole one.
/ @param path the tail file, as a string
/ @return a dictionary of records (a list of tables), valid (bytes of whole records), torn (a boolean)
/ @eg .qetl.alog.scan["/tmp/alog_eg_none"]`torn  ->  0b
.qetl.alog.scan:{[path]
    f:hsym `$path;
    if[()~key f; :`records`valid`torn!((); 0; 0b)];
    x:read1 f; n:count x; off:0; recs:(); go:1b;
    while[go and off+4<=n;
        len:`int$0x0 sv x off+til 4;
        t:$[(len>0) and (off+4+len)<=n; @[-9!;x off+4+til len;{[e] ()}]; ()];
        ok:98h=type t;
        if[ok; recs,:enlist t; off+:4+len];
        go:ok];
    `records`valid`torn!(recs; off; off<n)}

/ Append one record - a table of rows - to a tail with a single write. Call under the owner's lock.
/ A torn end left by a crash is cut off first, so the new record starts where the last whole one ended.
/ @param path the tail file, as a string
/ @param t the rows
/ @return the path
/ @eg .qetl.alog.append["/tmp/alog_eg";([] a:1 2)]
.qetl.alog.append:{[path;t]
    s:.qetl.alog.scan path;
    if[s`torn;
        tmp:path,".tmp";
        (hsym `$tmp) 1: (s`valid)#read1 hsym `$path;
        system "mv -f ",(.qetl.alog.shell_word tmp)," ",.qetl.alog.shell_word path];
    body:-8!t;
    h:hopen hsym `$path;
    h (0x0 vs `int$count body),body;
    hclose h;
    path}

/ Empty a tail, once its rows are in the base.
/ @param path the tail file, as a string
/ @return the path
/ @eg .qetl.alog.clear["/tmp/alog_eg"]
.qetl.alog.clear:{[path] if[not ()~key f:hsym `$path; hdel f]; path}

/ The rows of `t` that `state` does not already hold, whole-row match (a timestamp column narrows the candidates first).
/ @param state a table
/ @param t rows of the same columns
/ @return the rows of t not in state
/ @eg .qetl.alog.new_rows[([] a:1 2);([] a:2 3)]  ->  ([] a:enlist 3)
.qetl.alog.new_rows:{[state;t]
    / only a row sharing a timestamp with the state can be in it, so the whole-row match, slow on a general list, runs on those alone
    tc:first (cols t) where 12h=type each t cols t;
    if[null tc; :t where not (flip value flip t) in flip value flip state];
    cand:where (t tc) in state tc;
    if[0=count cand; :t];
    near:state where (state tc) in t tc;
    hit:(flip value flip t cand) in flip value flip near;
    t where not (til count t) in cand where hit}

\d .
