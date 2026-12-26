/ uqs_sym_check.q - judge the HDB's sym file before a TorQ process enumerates into it while it loads.
/ .
/ wdb.q clears its day and replays the tickerplant's log as it loads, saving down on the way, and tickerlogreplay.q deletes a day
/ and writes it again: both through .Q.en, before uqs_hdb_fence.q or any other overlay loaded after them exists. On an HDB whose
/ sym file was gone or cut short that made a new one from the day's rows, by which every stored partition reads as other symbols.
/ Loaded BEFORE each of them, after the coordinator's files (VENDORED_LOAD_OVERLAY in python/uqs/src/uqs/stack/procs.py), and the
/ process does not start on such an HDB: nothing is deleted, nothing written.
/ .
/ THE REMEDY IS TO START IT AGAIN. A WDB start deletes what the WDB saved of its day and makes it again from the log, so once the
/ HDB's own sym file is back - any copy that holds what the partitions need - the day is enumerated against that copy. The day's
/ own directory is therefore not judged here; one the WDB saved for an earlier day, not yet moved, is.

if[not `require_domain in key `.qetl.io; '"uqs_sym_check: load src/etl/core/backfill_state.q, lock_wait.q, io_hdb.q and io_hdb_claims.q before this file"];

/ What the check returned, for the record made once the load is over (.qtorq.sym_check.record); () when none was made.
.qtorq.sym_check.root:()
.qtorq.sym_check.stopped:""

/ Judge a root's sym file, against the root and a WDB's own directory.
/ @param root the HDB root, a file symbol
/ @param savedir the WDB's directory, a file symbol; ` for none
/ @param today the day the process makes again, whose directory is not judged
/ @return why the process must not start, "" when it may
.qtorq.sym_check.run:{[root;savedir;today]
    if[not null savedir; .qetl.io.domain_also[savedir]:.qtorq.sym_check.not_judged[savedir;today]];
    r:@[{[root] (1b;.qetl.io.require_domain root)};root;{[e] (0b;e)}];
    .qetl.io.domain_also:(`symbol$())!();
    if[not first r; :last r];
    .qtorq.sym_check.root:root;
    .qtorq.sym_check.stopped:last r;
    ""}

/ The partitions of a WDB's directory the start makes again: today's and any later.
/ @param savedir the directory
/ @param today the date
/ @return their names
.qtorq.sym_check.not_judged:{[savedir;today] k:@[key;savedir;()]; $[11h=type k; k where today<="D"$string k; `symbol$()]}

/ Record the sym file's size after the load, which enumerated outside the coordinator.
.qtorq.sym_check.record:{[] if[not ()~.qtorq.sym_check.root; .qetl.io.record_domain[.qtorq.sym_check.root;.qtorq.sym_check.stopped]];}

/ A value a process's settings gave, ` when they gave none.
.qtorq.sym_check.setting:{[n] v:@[get;n;`]; $[-11h=type v; $[null v; `; hsym v]; `]}

{[]
    replay:`hdbdir in key `.replay;
    root:.qtorq.sym_check.setting $[replay; `.replay.hdbdir; `.wdb.hdbdir];
    if[null root; :()];
    why:.qtorq.sym_check.run[root;$[replay; `; .qtorq.sym_check.setting `.wdb.savedir];@[{.proc.cd[]};::;{[e] .z.d}]];
    if[0=count why; :()];
    .lg.e[`init;"not started - nothing was deleted or written; start it again once this is put right: ",why];
    exit 1}[];
