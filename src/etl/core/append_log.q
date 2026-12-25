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


/ The lengths' chain of a tail: where each whole record starts and how long its body is, and where the chain ends - the first
/ byte that is not the start of a record whose length fits the file. Only the lengths are read; nothing is deserialized.
/ @param x the tail's bytes
/ @return a dictionary of starts, lens and end
/ @private
.qetl.alog.chain:{[x]
    n:count x; off:0; sa:`long$(); la:`long$(); go:1b;
    while[go and off+4<=n;
        len:`long$`int$0x0 sv x off+til 4;
        go:(len>0) and (off+4+len)<=n;
        if[go; sa,:off; la,:len; off+:4+len]];
    `starts`lens`end!(sa;la;off)}

/ Read a tail: the records it holds, which whole-length records could not be read, and whether bytes follow the last
/ whole one. A record is skipped when ITS bytes do not deserialize to a table, however many follow it; the chain of lengths
/ is what ends a scan - a record cut short by a crash, or a length field damaged, so that nothing after it can be told apart.
/ @param path the tail file, as a string
/ @return a dictionary of records (a list of tables, the readable ones), n (whole-length records, readable or not), bad (one
/   row per unreadable record: its place, offset and length), valid (bytes of whole-length records) and torn (bytes follow them)
/ @eg .qetl.alog.scan["/tmp/alog_eg_none"]`torn  ->  0b
.qetl.alog.scan:{[path]
    f:hsym `$path;
    if[()~key f; :`records`n`bad`valid`torn!((); 0; ([] place:`long$(); offset:`long$(); length:`long$()); 0; 0b)];
    x:read1 f; c:.qetl.alog.parse x;
    ok:c`ok;
    `records`n`bad`valid`torn!((c`tables) where ok; count ok;
        ([] place:where not ok; offset:(c`starts) where not ok; length:4+(c`lens) where not ok); c`end; (c`end)<count x)}

/ Private: a tail's chain (chain) with each whole-length record read: its table, or not, by `ok`.
/ @private
.qetl.alog.parse:{[x]
    c:.qetl.alog.chain x;
    t:{[x;o;l] @[-9!;x o+4+til l;{[e] ()}]}[x]'[c`starts;c`lens];
    c,`tables`ok!(t;98h=type each t)}

/ What a scan found that is damaged, as a sentence for a log line - "" when it is whole.
/ @param s a scan's answer
/ @return text naming the unreadable records by place (from 1) and any bytes after the last whole record
/ @eg .qetl.alog.damage[.qetl.alog.scan "/tmp/alog_eg_none"]  ->  ""
.qetl.alog.damage:{[s]
    b:s`bad;
    txt:$[count b; (string count b)," unreadable record(s) skipped, number ",(", " sv string 1+b`place),$[s`torn;"; ";""]; ""];
    txt,$[s`torn; "bytes after the last whole record dropped from the tail"; ""]}

/ Keep what a rewrite or a clear would remove from a tail - the unreadable records and the bytes after the last whole one -
/ each in a file of its own, <path>.damaged.<k> with the first k free: nothing readable is ever deleted, and what could not be
/ read stays for someone who can.
/ @param path the tail file, as a string
/ @param x the tail's bytes
/ @param s the scan of those bytes
/ @return the files written, as strings
/ @private
.qetl.alog.keep:{[path;x;s]
    b:s`bad;
    pieces:{[x;o;l] x o+til l}[x]'[b`offset;b`length];
    if[s`torn; pieces,:enlist (s`valid)_x];
    {[path;piece]
        k:0; while[not ()~key hsym `$path,".damaged.",string k; k+:1];
        (hsym `$path,".damaged.",string k) 1: piece;
        path,".damaged.",string k}[path] each pieces}

/ Append one record - a table of rows - to a tail with a single write. Call under the owner's lock.
/ A torn end left by a crash, and any record that cannot be read, are cut off first - kept beside the tail (keep) - so the new
/ record starts where the last whole one ended and the readable records stay as they were.
/ @param path the tail file, as a string
/ @param t the rows
/ @return the path
/ @eg .qetl.alog.append["/tmp/alog_eg";([] a:1 2)]
.qetl.alog.append:{[path;t]
    s:.qetl.alog.scan path;
    if[(s`torn) or count s`bad;
        x:read1 hsym `$path;
        c:.qetl.alog.parse x;
        .qetl.alog.keep[path;x;s];
        tmp:path,".tmp";
        / bytes even when no record can be read: the () raze gives then is written as a serialized list, which hides all that follows
        (hsym `$tmp) 1: (0#0x00),raze {[x;o;l] x o+til 4+l}[x]'[(c`starts) where c`ok;(c`lens) where c`ok];
        system "mv -f ",(.qetl.alog.shell_word tmp)," ",.qetl.alog.shell_word path];
    body:-8!t;
    h:hopen hsym `$path;
    h (0x0 vs `int$count body),body;
    hclose h;
    path}

/ Empty a tail, once its rows are in the base. What it holds that could not be read is kept beside it first (keep).
/ @param path the tail file, as a string
/ @return the path
/ @eg .qetl.alog.clear["/tmp/alog_eg"]
.qetl.alog.clear:{[path]
    if[not ()~key f:hsym `$path;
        s:.qetl.alog.scan path;
        if[(s`torn) or count s`bad; .qetl.alog.keep[path;read1 f;s]];
        hdel f];
    path}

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
