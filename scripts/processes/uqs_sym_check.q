/ uqs_sym_check.q - judge the HDB's sym file before a TorQ process enumerates into it while it loads.
/ .
/ wdb.q clears its day and replays the tickerplant's log as it loads, saving down on the way, and tickerlogreplay.q deletes a day
/ and writes it again: both through .Q.en, before uqs_hdb_fence.q or any other overlay loaded after them exists. On an HDB whose
/ sym file was gone or cut short that made a new one from the day's rows, by which every stored partition reads as other symbols.
/ Loaded BEFORE each of them, after the coordinator's files (VENDORED_LOAD_OVERLAY in python/uqs/src/uqs/stack/procs.py), and the
/ process does not start on such an HDB: nothing is deleted, nothing written.
/ .
/ THE REMEDY IS TO START IT AGAIN. A WDB start deletes what the WDB saved of its day and makes it again from the log, so once the
/ HDB's own sym file is back - any copy that holds what the partitions need - the day is enumerated against that copy. So the HDB
/ alone is judged. An earlier day left in the WDB's directory (the stack stopped before its end of day, and the HDB was replaced since)
/ that needs more than the file holds cannot be read with it whatever is done here: it is named at WARN, and the process starts.

if[not `require_domain in key `.qetl.io; '"uqs_sym_check: load src/etl/core/backfill_state.q, lock_wait.q, io_hdb.q and io_hdb_claims.q before this file"];

/ What the check returned, for the record made once the load is over (.qtorq.sym_check.record); () when none was made.
.qtorq.sym_check.root:()
.qtorq.sym_check.stopped:""

/ Judge a root's sym file.
/ @param root the HDB root, a file symbol
/ @return why the process must not start, "" when it may
.qtorq.sym_check.run:{[root]
    r:@[{[root] (1b;.qetl.io.require_domain root)};root;{[e] (0b;e)}];
    if[not first r; :last r];
    .qtorq.sym_check.root:root;
    .qtorq.sym_check.stopped:last r;
    ""}

/ The earlier days left in a WDB's directory whose rows the sym file does not cover.
/ @param root the HDB root, a file symbol
/ @param savedir the WDB's directory, a file symbol
/ @param today the day the process makes again
/ @return their names
.qtorq.sym_check.left_over:{[root;savedir;today]
    k:@[key;savedir;()];
    ds:$[11h=type k; k where .qetl.io.is_partition each k; `symbol$()];
    ds:ds where today>"D"$string ds;
    n:.qetl.io.domain_count root;
    ds where {[root;n;savedir;d] 0<count .qetl.io.domain_past[root;n;(d;` sv savedir,d)]}[root;n;savedir] each ds}

/ Record the sym file's size after a replay, which enumerated outside the coordinator: `uqs data replay` holds the root for the whole run.
.qtorq.sym_check.record:{[] if[not ()~.qtorq.sym_check.root; .qetl.io.record_domain[.qtorq.sym_check.root;.qtorq.sym_check.stopped]];}

/ A value a process's settings gave, ` when they gave none.
.qtorq.sym_check.setting:{[n] v:@[get;n;`]; $[-11h=type v; $[null v; `; hsym v]; `]}

{[]
    replay:`hdbdir in key `.replay;
    root:.qtorq.sym_check.setting $[replay; `.replay.hdbdir; `.wdb.hdbdir];
    if[null root; :()];
    / a WDB that saved into an empty mount point would hide the day, and enumerate it by a sym file of its own
    why:$[replay; ""; @[{.qtorq.mounted.refusal . x,hsym `$getenv each `KDBTPLOG`KDBWDB};root;{[e] .lg.w[`init;"could not tell whether the HDB is mounted: ",e]; ""}]];
    if[0=count why; why:.qtorq.sym_check.run root];
    if[count why;
        .lg.e[`init;"not started - nothing was deleted or written; start it again once this is put right: ",why];
        exit 1];
    if[not replay; @[.qtorq.mounted.no_longer_new;root;::]];
    savedir:$[replay; `; .qtorq.sym_check.setting `.wdb.savedir];
    if[null savedir; :()];
    if[count left:.qtorq.sym_check.left_over[root;savedir;@[{.proc.cd[]};::;{[e] .z.d}]];
        .lg.w[`init;"the WDB's directory ",(1_string savedir)," still holds ",(", " sv string left),
            ", whose rows cannot be read back with the HDB's present sym file (",(1_string root),"/sym), which is not the one they were saved with: move that day out of the directory. It stops nothing, today is saved as usual"]]}[];
