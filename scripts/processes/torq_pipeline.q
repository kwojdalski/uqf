/ torq_pipeline.q - the shared .qtorq block library every scripts/processes/torq_*.q
/ feed and ETL process builds on. Created to close the gap those scripts'
/ own header comments kept documenting: "no shared-constant infra exists
/ across scripts/torq_*.q, each defines its own" (torq_markout_etl.q) - so
/ `fx_pairs` was duplicated in four files (it now lives once, as
/ .qf.demo.pairs in src/etl/synthetic_market.q), the ~25-line subscribe/init/
/ .servers.startup closing block was duplicated in four more, and each of
/ the seven hard-won TorQ invariants below survived only as a prose comment
/ that the next author had to remember to copy.
/ .
/ This file holds the SOURCE/STATE/TRIGGER/SINK blocks as plain helper
/ functions. It deliberately does NOT generate the `upd` handler or run a
/ generic dispatcher: symbol resolution in this environment is fragile in
/ non-obvious ways (see invariant 5 below, found the hard way), so each
/ pipeline still writes its own readable, root-level `upd` and its own
/ compute function. The blocks own the plumbing, not the logic.
/ .
/ The nine invariants, each of which cost a live debugging session
/ somewhere in scripts/torq_*.q before it was written down:
/ .
/   1. .u.upd stamps its own `time` on receipt (see
/      lib/torq/code/processes/segmentedtickerplant.q's .stplg.updtab). A
/      publisher that sends its own `time` makes every message one column
/      too wide - a confirmed-live 'length error, not a silent mismatch.
/      -> .qtorq.publish drops `time` if present.
/   2. Keyed tables (type 99h) are rejected by the tickerplant's upd/.u.upd
/      machinery (Rule S7) - which is why .qpipe.job.posbook.book can never be
/      published directly, only a flat snapshot of it.
/      -> .qtorq.publish unkeys a keyed table rather than letting it through.
/   3. .u.upd derives its row count from column length, so every column must
/      be a vector - never a bare atom, even for a single row (the vendored
/      feed.q always builds n-length vectors, n>=1).
/      -> .qtorq.publish accepts a dict of atoms and enlists it into a
/         1-row table.
/   4. A timer function that throws gets silently deactivated (Rule T3), so
/      every timer target must be trapped - but the textbook niladic trap
/      `.[f;();errfn]` does not work for a niladic {[] ...} function: its
/      handler fires even when f SUCCEEDS, discarding the real result.
/      Measured on KDB-X:
/        .[{[] 1+1};();{`caught}]  ->  `caught     (wrong - nothing threw)
/        @[{[] 1+1};::;{`caught}]  ->  2           (right)
/        @[{[] '"boom"};::;{`caught}] -> `caught    (right)
/      So the `.` form would log a spurious error on every single tick.
/      `@[f;::;errfn]` - @ with a generic-null placeholder arg - is the form
/      that actually works, and it behaves identically on both interpreters.
/      -> .qtorq.safe_timer wraps the function in the working idiom.
/   5. A function defined inside a non-root namespace does not reliably
/      resolve a root global (like the publish handle `h`) by its bare name
/      on this build. Every pipeline therefore defines `upd` and its compute
/      function at ROOT and fully-qualifies its own .<name>.* state refs.
/      -> .qtorq.publish takes the handle as an explicit argument instead of
/         reaching for a global, so it works from either context.
/   6. src/init.q's own \l lines are repo-root-relative and torq.sh does not
/      launch a process from the repo root.
/      -> .qtorq.load_uqf does the cd-there-and-back, and restores the cwd
/         even when the load throws (the hand-rolled copies in
/         torq_cross_etl.q/torq_vectorize_etl.q/torq_posbook_etl.q/
/         torq_markout_etl.q leave the process in the wrong directory if
/         init.q ever fails).
/   7. A real .sub.subscribe subscriber needs .servers.startup[]'s
/      access-listed handle to the tickerplant, which means borrowing an
/      already-credentialed proctype ("metrics") in process.csv.
/      -> .qtorq.connect_etl does the startup/depcycles dance and hands back the
/         publish handle; .qtorq.subscribe_tables subscribes.
/   8. .u.upd onto a table the tickerplant does NOT define discards the rows
/      and reports nothing - no throw at the publisher, no line in the
/      plant's log, no row downstream. It is the quietest failure in this
/      file: fxpositions1 published a correct sixteen-row book every five
/      seconds onto `fx_position` and `fx_limit_breach`, neither of which
/      the generated database.q defined, for as long as it had been running
/      (#287). Both were defined in plant_tables.q the whole time; the
/      registry simply never asked for them.
/      -> .qtorq.assert_publishable refuses to start a process whose
/         declared publishes the plant has no table for, and
/         plant_schema.undefined_published_tables holds the same rule over
/         the registry so it fails at declaration rather than at runtime.
/ .
/   9. The plant sends `(`endofperiod;x;y;z)` and `(`endofday;x;y)` to
/      every subscriber (.stpps.endp / .stpps.end in
/      lib/torq/code/common/pubsub.q), and expects both at ROOT - the same
/      requirement as `upd`, for invariant 5's reason. A subscriber that
/      defines neither throws once a period, and TorQ traps that into the
/      process's own stderr log: four invisible error lines an hour in
/      every uqf process, with nothing else different, until #298.
/      -> .qtorq.install_period_handlers defines both.
/ .
/ Loaded via each pipeline row's own `load` column in the process.csv
/ uqs.stack.runtime.bootstrap() generates - not by src/init.q, and not
/ part of the uqf library proper (this is TorQ plumbing, outside the eFX
/ pricing/risk/execution/microstructure scope src/*.q keeps to).

\d .qtorq

/ NOTE on parameter names: `desc` and `tables` are q builtins, and using
/ either as a lambda PARAMETER name throws a bare 'nyi when the function is
/ called - not at definition time, and regardless of whether the body ever
/ references the parameter (confirmed live on KDB-X while writing this file:
/ {[a;b;c;desc] 1+1}[1;2;3;4] fails, {[a;b;c;s] 1+1}[1;2;3;4] does not).
/ That is why safe_timer takes `timer_desc` and subscribe_tables takes
/ `sub_tables`. Both bugs were latent - they would have surfaced only on the
/ first live call inside TorQ.

/ The tickerplant proctype every pipeline here talks to.
tp_type:`segmentedtickerplant

/ startupdepcycles tuning, previously re-declared as tpconsleep/
/ tpcheckcycles in each ETL.
con_sleep:10
check_cycles:0W

/ ---------------------------------------------------------------- SOURCE

/ Load uqf's own src/init.q (invariant 6), and the transform block with the
/ stream jobs' transforms (src/etl/core/transform.q, src/etl/transforms/
/ stream.q) - every pipeline's computation is a declared .qetl.transform transform, so a
/ pipeline process without them has nothing to call. Restores the cwd even
/ if the load throws, unlike the hand-rolled copies this replaces.
/ @param only the procnames or job names this process runs, whose
/   declarations alone are loaded (#902)
/ @throws error if UQF_ROOT is unset, or if any of the three files fails to load
/ .
/ Says so on stdout before and after, with the time it took: .qetl.log is one of
/ the files being loaded, so it cannot report its own load, and a process
/ that dies here otherwise leaves a log with no line from uqf at all. Then
/ applies -verbose and -trace (see apply_log_flags), -no_lock (.qetl.io.use_no_lock) and loads the source
/ settings (see load_source_settings), so a traced process traces its first
/ source request.
load_uqf:{[only]
    t0:.z.p;
    / What src/etl/init.q loads: these jobs' declarations and their closure
    / (src/etl/core/declaration_load.q). Set before the load, which reads it.
    .qetl.load.only:(),only;
    root:getenv`UQF_ROOT;
    if[0=count root; '"qtorq.load_uqf: UQF_ROOT is not set"];
    -1 string[.z.p]," | qtorq: loading uqf tree from ",root;
    cwd:first system"pwd";
    system"cd ",root;
    outcome:@[{system"l src/init.q"; system"l src/etl/init.q"; `ok};::;{x}];
    system"cd ",cwd;
    if[not outcome~`ok; '"qtorq.load_uqf: could not load uqf and its ETL tree: ",outcome];
    -1 string[.z.p]," | qtorq: uqf tree loaded in ",string[elapsed_ms t0],"ms";
    apply_log_flags .Q.opt .z.x;
    / `uqs start --no-lock` (#3484): the process takes none of the locks the coordinator and its instance lock
    / would take, as a backfill's -no_lock does - never saved, so the next start is locked again.
    .qetl.io.use_no_lock .Q.opt .z.x;
    load_source_settings[];
    }

/ Milliseconds since `t0`, for the timing fields the log lines carry.
/ @param t0 a timestamp, as .z.p returned it
/ @return elapsed milliseconds as a long
elapsed_ms:{[t0] `long$(.z.p-t0)%1000000}

/ Apply -verbose and -trace (.qetl.log.apply_flags, the one mapping), then say
/ who this process is. Every uqf process script takes the same flags, so
/ `-extras -verbose` or `-extras -trace` on a start line - `uqs --debug job
/ backfill`, `uqs start --trace` - is one spelling for all of them. A process
/ already running can be switched too, without a restart:
/ `uqs query ".qetl.log.trace 1b" --port <port>`.
/ @param opts the parsed command line, as .Q.opt returns it
/ @return 1b when debug logging is now on
apply_log_flags:{[opts]
    on:first .qetl.log.apply_flags opts;
    .qetl.log.ch.dbg[`config;"debug logging on";
        `procname`pid`port`cwd!(@[get;`.proc.procname;`];.z.i;system"p";first system"pwd")];
    on}

/ Log that this process is about to block until the tickerplant is up, and
/ block. startupdepcycles with check_cycles 0W waits FOREVER, silently, so
/ a process whose tickerplant is not running used to look hung with nothing
/ in its log to say why. Now the last line says what it is waiting for.
/ @param nm the pipeline's name, for log lines
/ @return the milliseconds it waited
wait_for_tickerplant:{[nm]
    t0:.z.p;
    .qetl.log.ch.info[`ipc;"waiting for the tickerplant - if this is the last line, it is not running";
        (enlist[`job]!enlist nm),`proctype`retry_s`cycles!(tp_type;con_sleep;check_cycles)];
    .servers.startupdepcycles[tp_type;con_sleep;check_cycles];
    ms:elapsed_ms t0;
    .qetl.log.ch.info[`ipc;"tickerplant is up";(enlist[`job]!enlist nm),enlist[`waited_ms]!enlist ms];
    ms}

/ Rows published so far, per table, and batches received, per table - so
/ the FIRST of each is logged at INFO and every one at DEBUG. A job whose output
/ stays empty is then either missing its "first batch received" line (no
/ input arrives) or its "first rows published" one (input arrives and the
/ job publishes nothing), which are different problems.
published:(`symbol$())!`long$()
received:(`symbol$())!`long$()

/ Record one publish, logging the first per table at INFO and every one at DEBUG.
/ @param table_name the table published onto
/ @param n rows published
/ @return n
record_published:{[table_name;n]
    before:0^published table_name;
    .qtorq.published[table_name]:before+n;
    if[0=before; .qetl.log.ch.info[`ipc;"first rows published";`table`rows!(table_name;n)]];
    .qetl.log.ch.dbg[`ipc;"published";`table`rows`total!(table_name;n;before+n)];
    n}

/ Record one batch arriving from the tickerplant, the same way.
/ @param t the table the batch is for
/ @param x the batch: a table, or a list of column vectors
/ @return the batch's row count
record_received:{[t;x]
    n:$[98h=type x; count x; count first x];
    before:0^received t;
    .qtorq.received[t]:before+n;
    if[0=before; .qetl.log.ch.info[`ipc;"first batch received";`table`rows!(t;n)]];
    .qetl.log.ch.dbg[`ipc;"batch received";`table`rows`total!(t;n;before+n)];
    n}

/ Bring this process up as a tickerplant client: register with discovery, wait for the
/ tickerplant, and hand back the publish handle (invariant 7) - without subscribing.
/ .
/ Split out so a streaming job's publish can be wired BEFORE it subscribes
/ (.qetl.job.stream.start): a subscription that replays the log delivers
/ batches during the subscribe call itself, and a job publishing from them
/ needs its publish in place by then.
/ @param nm the pipeline's name, for log lines
/ @return the publish handle to the tickerplant
connect_etl:{[nm]
    .servers.CONNECTIONS:tp_type;
    .qetl.log.ch.dbg[`ipc;"registering with discovery";enlist[`job]!enlist nm];
    .servers.startup[];
    wait_for_tickerplant nm;
    / safe to acquire now - wait_for_tickerplant above blocked until the
    / tickerplant was confirmed up. Separate, unauthenticated handle from the
    / .servers.startup[] subscription handle, same as every ETL did by hand.
    .servers.gethandlebytype[tp_type;`any]}

/ The second half: subscribe to tables, replaying the day's log first when
/ asked. The root `upd` must already be the handler - TorQ's replay calls
/ whatever `upd` is installed when this runs.
/ @param nm the pipeline's name, for log lines
/ @param sub_tables the table(s) to subscribe to
/ @param replay 1b to replay the tickerplant's log before live batches
/ @return the subscription result
/ @throws error if no tickerplant can be found to subscribe to
subscribe_tables:{[nm;sub_tables;replay]
    handles:.sub.getsubscriptionhandles[tp_type;();()!()];
    .qetl.log.ch.dbg[`ipc;"subscription handles";(enlist[`job]!enlist nm),enlist[`count]!enlist count handles];
    if[0=count handles; '"qtorq.subscribe_tables: no ",(string tp_type)," found to subscribe to"];
    subproc:first handles;
    .qetl.log.ch.info[`ipc;"subscribing";`job`tables`publisher`replay!(nm;sub_tables;subproc`procname;replay)];
    .qtorq.schema.announce subproc;     / BEFORE the subscribe: TorQ's replays for minutes, and rows published meanwhile must reach this job as it will take them
    r:.sub.subscribe[sub_tables;`;0b;replay;subproc];
    .qetl.log.ch.dbg[`ipc;"subscribed";(enlist[`job]!enlist nm),enlist[`result]!enlist r];
    r}

/ Have the plant publish what it has logged since its last timer tick. A replay reads what is published, and what is not
/ arrives after it as if live: the opening snapshot of a carrying job killed right after it published it was taken for the
/ new process's own echo, and the book it held was lost.
/ @private
flush_plant:{[]
    @[{[u] (first exec w from .sub.getsubscriptionhandles[tp_type;();()!()]) "if[`ts in key `.stplg; .stplg.ts .proc.cp[]]"};::;
        {[e] .qetl.log.ch.warn[`ipc;"the plant could not be asked to publish what waits";enlist[`error]!enlist e]}];}

/ subscribe_tables, answering the plant day of the log it replayed: which day a job subscribed on, when the plant rolls while it starts.
/ @return a date, 0Nd when nothing was replayed
/ @private
subscribe_on_day:{[nm;sub_tables;replay]
    `.qtorq.replayed_day set 0Nd;
    if[replay; flush_plant[]];
    subscribe_tables[nm;sub_tables;replay];
    .qtorq.replayed_day}

/ Tell the plant, on the handle this job subscribed through, that it takes a schema notice (uqs_live_schema.q does the same for
/ the processes that load it). A plant with no such function only logs the call on its side.
/ @param proc the plant's row, as .sub.subscribe takes it
/ @private
.qtorq.schema.announce:{[proc]
    if[not (enlist"1")~getenv`UQF_EXPERIMENTAL_LIVE_SCHEMA; :(::)];
    @[{neg[x](`.qtorq.schema.register;@[value;`.proc.procname;`unknown])};proc`w;{[e] ::}]; ::}

/ A recorded (empty) schema with columns added at the end, each an empty column of its type: a string or nested column is an empty list.
/ @param c the schema, an empty table
/ @param nm the added columns
/ @param ty their type letters (" " or "C" a string column, upper case a nested one)
/ @return c with the columns added
/ @private
widen_cand:{[c;nm;ty]
    nm:(),nm;
    c,'flip nm!{$[x in "C ";();x in .Q.A;0#enlist (lower x)$();x$()]} each (),ty}

/ Put the shape a live column add makes among a table's candidates: the newest shape lacking the column, widened, in front of the first
/ shape that already has it - or last, when none has. Two adds in one log period are recorded as one shape (old; old+A+B), and the
/ messages logged between them (old+A) fit neither, so the first add must not be taken for known because a LATER shape holds its column.
/ name_columns only moves forward, so the order is the order the plant made the changes in. A shape that is already there is not added again.
/ @param t the table
/ @param nm the added columns
/ @param ty their type letters
/ @return ()
/ @private
add_cand:{[t;nm;ty]
    cs:sub_cands t;
    have:{[nm;c] all nm in cols c}[nm] each cs;
    if[all have; :()];
    i:last where not have;
    w:widen_cand[cs i;nm;ty];
    if[(cols w) in cols each cs; :()];
    j:$[count k:(where have) where (where have)>i; first k; count cs];
    .qtorq.sub_cands[t]:(j#cs),(enlist w),j _ cs;
    if[(t in key sub_sch_at) and sub_sch_at[t]>=j; .qtorq.sub_sch_at[t]+:1];
    ()}

/ A live schema change as a job sees it: a live batch is a table that already names its columns, and a job selects what it declared by
/ name, so there is nothing to widen - but the shapes a replayed message is NAMED by (sub_cands, from the day's meta table) now include
/ one more: a message logged after the marker is wider than any shape the plant opened a log with, and would be quarantined until the next
/ roll. The marker adds the widened shape as a candidate, newest last, so name_columns finds it.
/ @param t the table
/ @param nm the added columns
/ @param ty their type letters (" " or "C" a string column, upper case a nested one)
/ @return ()
/ @private
.qtorq.job_uqf_schema:{[t;nm;ty]
    .qetl.log.ch.info[`ipc;"the plant added columns to a table";`table`columns!(t;nm)];
    if[t in key sub_cands; .qtorq.add_cand[t;nm;ty]];
    / answer the plant, once the work is done, and only on the handle this job subscribed through (a replay inside another call has some other .z.w)
    ph:@[{get sub_handle};::;0N];
    if[(.z.w>0) and $[-6h=type ph; .z.w=ph; 0b];
        .[{[w;t] neg[w](`.qtorq.schema.ack;t;@[value;`.proc.procname;`unknown];`ok;"")};(.z.w;t);{[e] ::}]];
    ()}
/ the ROOT name: this file is in `\d .qtorq`, where a bare `uqf_schema set` would define .qtorq.uqf_schema, which a replay never calls
/ unconditionally: default.q defines a no-op at the root in every process before the -load files, and a job takes the notice itself (it never loads the pad)
@[`.;`uqf_schema;:;.qtorq.job_uqf_schema];

/ The directory the segmented tickerplant keeps one day's logs in:
/ <root>/<plant procname>_<date> (stplog.q createdld).
/ @param root the plant's log root (.stplg.kdbtplog), with or without the colon
/ @param plant the plant's procname
/ @param day the plant day, a date
/ @return the directory as a file symbol
/ @eg .qtorq.day_dir[`$"/data/tplogs";`stp1;2026.10.09]  / `:/data/tplogs/stp1_2026.10.09
day_dir:{[root;plant;day]
    r:$[":"=first string root; root; hsym root];
    ` sv r,`$(string plant),"_",string day}

/ The day a plant day directory is for: the date its name ends in
/ (day_dir's <procname>_<date>).
/ @param dir the day's directory, as a file symbol or a string
/ @return a date, 0Nd when the name does not end in one
/ @eg .qtorq.dir_day `:/data/tplogs/stp1_2026.10.09  / 2026.10.09
dir_day:{[dir] "D"$-10#$[10h=type dir; dir; string dir]}

/ The logs of one plant day that hold any of the wanted tables, in the
/ order the plant opened them. The plant lists every log it opened that
/ day, with the tables each feeds and the SCHEMA of each, in its `stpmeta`
/ file next to them (stpmeta.q) - one log per table and period in the default
/ tabperiod mode, one for all tables in singular mode - so this reads that
/ rather than guessing at file names, and a log is later named by the schema
/ recorded with it, not by whatever the plant's tables are today (#1205). A
/ day with no directory or no stpmeta contributes nothing. A day housekeeping
/ gzipped (tplogzip: `stpmeta.gz` and no `stpmeta`) is refused by name, never
/ read as absent (OPSSCR-6): it is not read gzipped here.
/ @param dir the day's directory, as day_dir returns it
/ @param want the wanted table names
/ @return a table of seq, logname, schema (a table-to-empty-table dictionary), oldest first
/ @throws error when the stpmeta records no schema (one written by an older plant), or the day was gzipped
/ @eg .qtorq.day_logs[`:/nonexistent/stp1_2026.10.09;enlist `trade]  / empty
day_logs:{[dir;want]
    m:` sv dir,`stpmeta;
    if[gzipped_day dir;
        '"qtorq.day_logs: ",(1_string dir)," was gzipped by housekeeping (stpmeta.gz) and a gzipped plant day is not read here - gunzip the directory to replay it"];
    if[() ~ key m; :([] seq:`int$(); logname:`symbol$(); schema:())];
    t:get m;
    if[not `schema in cols t;
        '"qtorq.day_logs: ",(string m)," records no schema, so its logs cannot be named - refusing to guess from the plant's current tables"];
    keep:{[want;fed] any ((),fed) in want}[want] each t`tbls;
    t:select seq,logname,schema from t where keep, not null logname;
    / ONE ROW PER LOG FILE: a plant started twice within a second reuses a log's name and lists it again in stpmeta, and the file was
    / read once per listing. The listings of one file are merged: the earliest seq, and the union of their schemas (the file holds the
    / messages of every run, so it must be named by every table any of them logged; a table named by two keeps its first schema).
    t:0!select seq:min seq, schema:{(,/) reverse x} schema by logname from t;
    `seq`logname xasc `seq`logname`schema#t}

/ The log files a replay is asked to read, one entry per file. TorQ's `.sub.replay` reads each (message count; file) the plant
/ lists, and the plant lists a file once per stpmeta row naming it - a plant started twice within a second reuses a log's name -
/ so a job started on the plant's day replayed that file once per listing. A file listed twice is read once, with the largest
/ count of its listings (0Wj, every message, covers the others), at the place of its first listing.
/ @param logfilelist a list of (message count; file) pairs, as `.sub.replay` takes it
/ @return the list with each file once
/ @eg .qtorq.one_read_per_log ((2;`:/a);(5;`:/b);(0Wj;`:/a))  /  the first file once, at 0Wj, then the second at 5
one_read_per_log:{[logfilelist]
    if[2<>count first logfilelist,enlist 0 0; :logfilelist];
    f:logfilelist[;1];
    g:group f;
    ({[l;g;k] (max l[g k;0]; k)}[logfilelist;g]) each distinct f}

/ The plant day of the logs TorQ's last replay was given, 0Nd before one or when they do not say.
replayed_day:0Nd

/ The plant day a list of log files belongs to: their directory's (dir_day), the latest of several.
/ @param logfilelist a list of (message count; file) pairs, as `.sub.replay` takes it
/ @return a date, 0Nd for none
/ @eg .qtorq.day_of_logs enlist (2;`:/data/tplogs/stp1_2026.10.09/stp1_trade)  / 2026.10.09
day_of_logs:{[logfilelist]
    if[2<>count first logfilelist,enlist 0 0; :0Nd];
    d:{$[-11h=type x; dir_day first ` vs x; 0Nd]} each logfilelist[;1];
    $[count d:d where not null d; max d; 0Nd]}

/ TorQ's replay, behind one_read_per_log. Wrapped once, where this file loads: a process that loads it twice is not wrapped twice.
if[(`replay in key `.sub) and not `sub_replay_orig in key `.qtorq;
    `.qtorq.sub_replay_orig set .sub.replay;
    `.sub.replay set {[tabs;realsubs;schemalist;logfilelist] `.qtorq.replayed_day set .qtorq.day_of_logs logfilelist; .qtorq.sub_replay_orig[tabs;realsubs;schemalist;.qtorq.one_read_per_log logfilelist]}];

/ Whether housekeeping gzipped a plant day (tplogzip): its `stpmeta.gz` is there and its
/ `stpmeta` is not (OPSSCR-6).
/ @param dir the day's directory, as day_dir returns it
/ @return 1b when the day was gzipped
/ @eg .qtorq.gzipped_day `:/nonexistent/stp1_2026.10.09  / 0b
gzipped_day:{[dir] $[() ~ key ` sv dir,`stpmeta; not () ~ key ` sv dir,`$"stpmeta.gz"; 0b]}

/ Whether a plant day has a log holding any of the wanted tables: the log
/ file stpmeta lists is there. For the transport's `has_log` (#1189). A gzipped
/ day has none it can read: 0b, and earlier_days names why.
/ @param root the plant's log root
/ @param plant the plant's procname
/ @param want the wanted table names
/ @param day the plant day, a date
/ @return 1b when at least one such log file exists
/ @eg .qtorq.has_log[`:/nonexistent;`stp1;enlist `trade;2026.10.09]  / 0b
has_log:{[root;plant;want;day]
    if[gzipped_day dir:day_dir[root;plant;day]; :0b];
    logs:day_logs[dir;(),want];
    any {not () ~ key x} each logs`logname}

/ What is wrong with a plant day's logs of the wanted tables, for the transport's `log_fault`: a file stpmeta lists that is
/ not there, or one cut off part way (a crash or a full disk) - earlier_days replays what it can of either.
/ @param root the plant's log root
/ @param plant the plant's procname
/ @param want the wanted table names
/ @param day the plant day, a date
/ @return a string, "" when nothing is; a day with no logs at all is has_log's to report
/ @eg .qtorq.log_fault[`:/nonexistent;`stp1;enlist `trade;2026.10.09]  / ""
log_fault:{[root;plant;want;day]
    if[not has_log[root;plant;want;day]; :""];
    f:{[path] $[()~key path; "its log ",(1_string path)," is gone"; .qetl.job.stream.log_fault path]} each exec logname from day_logs[day_dir[root;plant;day];(),want];
    "; " sv f where 0<count each f}

/ Name a logged message's columns from the schemas recorded with the day's
/ logs, not from the plant's tables as they are today (#2195). A log holds
/ what .u.upd received - a list of columns - and a plant redeployed mid-day
/ with a column added wrote the first half of its logs one column narrower;
/ naming them from today's table threw 'length, and TorQ abandoned the rest of
/ the file. The candidates are in the order the plant opened the logs, a
/ schema changes only forward in time, so the search starts at the one the
/ previous message matched: `start_at`. A schema fits a message with the same
/ number of columns whose types agree, column for column. Two that fit and name
/ the columns differently (a reorder of same-typed columns) are refused: which
/ log wrote the message cannot be told, and either guess may swap values (#3153).
/ @param cands the recorded schemas of one table, oldest log first (empty tables)
/ @param start_at the index to start from - the candidate the last message matched
/ @param x the message: a list of column vectors
/ @return (index of the matching schema; the message as a table)
/ @throws error when no candidate from `start_at` on fits the message, or several fit with different column names
/ @eg .qtorq.name_columns[enlist ([] time:`timestamp$(); sym:`symbol$());0;(enlist 2026.11.06D00:00:00;enlist `EURUSD)]  / (0;table of time,sym)
name_columns:{[cands;start_at;x]
    / an atom of a row logged in atom form is one value of its column: compare by the element's type, as log_messages' flip does
    ty:abs type each x;
    fits:{[ty;s] $[(count cols s)=count ty; ty~type each value flip s; 0b]}[ty] each cands;
    fit:where fits and (til count cands)>=start_at;
    if[0=count fit; '"qtorq.name_columns: no schema recorded with the day's logs fits a message of ",(string count x)," columns (types ",(" " sv string ty),") - ",string count cands," recorded"];
    / two schemas that differ only in the order of same-typed columns both fit: naming the
    / message by the first swapped the values of a reordered column silently (#3153)
    if[1<count names:distinct cols each cands fit;
        '"qtorq.name_columns: ",string[count names]," schemas recorded with the day's logs fit this message by type but name its columns differently (",("; " sv {", " sv string x} each names),") - which log wrote it cannot be told, so it is not named"];
    idx:first fit;
    (idx;flip (cols cands idx)!x)}

/ Private: the wanted messages of ONE log, as (day;seq;time;table;rows).
/ Read with .qetl.tick.replay, which is -11! with a torn tail tolerated and
/ the root upd put back after. A message is a list of columns; they are named
/ by the schema recorded with THIS log (#1205), and a count that disagrees
/ with it is refused, never padded or truncated.
/ @private
log_messages:{[want;day;seq;path;schema]
    `.qtorq.collected set ();
    / a live schema change leaves a `uqf_schema` marker in the log: the messages after it are wider, so the recorded schema widens at the marker
    / (this replay's own copy of it - the job's candidates are not touched by a catch-up of an earlier day)
    `.qtorq.log_schema set schema;
    / the ROOT uqf_schema (see the note above job_uqf_schema on `\d .qtorq`), put back as it was
    kept:$[`uqf_schema in key `.; enlist (`.) `uqf_schema; ()];
    @[`.;`uqf_schema;:;{[t;nm;ty] if[t in key .qtorq.log_schema; .qtorq.log_schema[t]:.qtorq.widen_cand[.qtorq.log_schema t;nm;ty]]; ()}];
    r:.[.qetl.tick.replay;(path;{[path;want;day;seq;t;x]
        if[t in want;
            if[0h=type x;
                if[not t in key .qtorq.log_schema;
                    '"qtorq.log_messages: ",(string path)," recorded no schema for ",string t];
                nm:cols .qtorq.log_schema t;
                if[not (count nm)=count x;
                    '"qtorq.log_messages: ",(string path)," recorded ",(string count nm)," columns for ",(string t)," (",(", " sv string nm),") but its messages hold ",string count x];
                x:flip nm!x];
            ts:$[count x; first x`time; 0Np];
            .qtorq.collected,:enlist (day;seq;ts;t;x)];}[path;want;day;seq]);{[e] (`err;e)}];
    $[count kept; @[`.;`uqf_schema;:;first kept]; ![`.;();0b;enlist `uqf_schema]];  / not a query: deletes a global
    `.qtorq.log_schema set ()!();
    c:collected;
    `.qtorq.collected set ();
    if[(2=count r) and `err~first r; 'last r];
    c}

/ The messages the plant logged for the wanted tables on a span of its days,
/ in the order it logged them: what a carrying job missed by being down
/ across an end of day (#1072), for its `earlier_days` transport hook.
/ .
/ A log holds what .u.upd received - (`upd;table;list of columns), `time`
/ first - and each is read with -11!, as TorQ's own replay does it. The
/ columns are named from the schema stpmeta recorded with that log (#1205),
/ so a log written before a plant table changed shape is named as it was
/ written; asking the plant for its columns today would name an older log
/ wrongly (throwing on a count change, silently swapping values on a
/ reorder). Logs of different tables in one rolling period carry no
/ shared sequence, so within a period they are interleaved by the plant's own
/ `time` stamp, stably. A missing day or log gives nothing, and the caller
/ says what is lost. A day housekeeping gzipped throws, naming it (day_logs).
/ @param root the plant's log root
/ @param plant the plant's procname
/ @param want the wanted table names
/ @param first_day the first plant day to read
/ @param last_day the last plant day to read, inclusive
/ @return a list of (table; rows) pairs
/ @eg .qtorq.earlier_days[`:/nonexistent;`stp1;enlist `trade;2026.10.08;2026.10.09]  / ()
earlier_days:{[root;plant;want;first_day;last_day]
    want:(),want;
    / emptied first too: a log that threw part way left the last call's messages here (#3153)
    `.qtorq.got set ();
    {[root;plant;want;day]
        logs:day_logs[day_dir[root;plant;day];want];
        `.qtorq.got set .qtorq.got,raze log_messages[want;day]'[logs`seq;logs`logname;logs`schema];
        }[root;plant;want] each first_day+til 0|1+last_day-first_day;
    msgs:got;
    `.qtorq.got set ();
    if[0=count msgs; :()];
    t:`day`seq`ts xasc flip `day`seq`ts`t`x!flip msgs;
    flip (t`t;t`x)}

/ Where each plant_hooks instance found the plant's logs, once asked: the
/ memo, keyed by an id the instance holds. A closure cannot update itself.
plant_found:()!()
plant_hook_seq:0

/ Ask the plant where its logs are, the first time a hook needs it, and
/ remember the answer. NOT asked when the hooks are built: a TorQ process has
/ no handle to the plant until its transport's connect has run (#1219), and
/ a probe made earlier found it unset and dropped every hook.
/ @private
plant_loc:{[id;ask]
    if[id in key plant_found; :plant_found id];
    loc:ask[];
    `.qtorq.plant_found set plant_found,enlist[id]!enlist loc;
    loc}

/ Run a hook's body against the plant's location; when the plant cannot
/ answer, log it and return `degraded: the call costs the job its catch-up,
/ never its start (the error a hook threw would stop `start`).
/ @private
plant_try:{[id;ask;what;degraded;f]
    r:.[{[id;ask;f] (1b;f plant_loc[id;ask])};(id;ask;f);{[e] (0b;e)}];
    if[first r; :last r];
    .qetl.log.ch.warn[`ipc;"the plant could not say where its logs are - ",what;enlist[`error]!enlist last r];
    degraded}

/ The recovery hooks a carrying job's transport needs of the plant's
/ logs (#1072, #1190, #1189), over whatever answers for the plant. Always
/ all of them: the plant is asked where it keeps its logs (the root, its
/ procname, and the directory of the day it is on) on the first use of a
/ hook, which is after the transport has connected, and the answer is kept.
/ A plant that cannot answer costs that call a warning and the degraded
/ value (no earlier days, a null day, no log), not the job its start. A log the
/ plant names that cannot be read is an error from earlier_days, not a degraded
/ empty list (#3153): the catch-up reports that day lost.
/ @param ask a niladic function returning (log root; plant procname; current day directory)
/ @param want the tables the job subscribes to
/ @return a dictionary of `earlier_days`plant_day`has_log`log_fault to functions
/ @eg .qtorq.plant_hooks[{(`:/nonexistent;`stp1;`:/nonexistent/stp1_2026.10.09)};enlist `trade][`plant_day][]  / 2026.10.09
plant_hooks:{[ask;want]
    id:1+plant_hook_seq;
    `.qtorq.plant_hook_seq set id;
    `earlier_days`plant_day`has_log`log_fault!(
        {[id;ask;tbls;first_day;last_day]
            / only the plant's silence degrades: a log it names that cannot be read throws,
            / so the catch-up says the day is lost rather than call it replayed (#3153)
            loc:plant_try[id;ask;"earlier_days found nothing to replay";`;{[loc] loc}];
            $[loc~`; (); earlier_days[loc 0;loc 1;tbls;first_day;last_day]]}[id;ask];
        {[id;ask;unused]  / called as plant_day[]: the generic null fills `unused`
            / null, never the host's .z.D: east of the plant's roll zone that is the plant's
            / tomorrow, and today's log was replayed as a missed day and again (#3153).
            / Asked anew each time: the plant rolls, and the answer kept is where its logs were
            `.qtorq.plant_found set (enlist id) _ plant_found;
            plant_try[id;ask;"plant_day cannot say which day the plant is on";0Nd;{[loc] dir_day loc 2}]}[id;ask];
        {[id;ask;want;day]
            plant_try[id;ask;"has_log says no log";0b;{[want;day;loc] has_log[loc 0;loc 1;want;day]}[want;day]]}[id;ask;want];
        {[id;ask;want;day]
            plant_try[id;ask;"log_fault says nothing is wrong";"";{[want;day;loc] log_fault[loc 0;loc 1;want;day]}[want;day]]}[id;ask;want])}

/ How long after a roll the plant may take to open the new day's logs and still have them stand for
/ that roll (#3383): its timer's next tick after the roll, then the end of day itself.
roll_settle:0D00:10

/ The roll a log opened at `began` stands for (#3383): the latest instant at or before it that has a
/ roll's time of day, when that is at most roll_settle earlier, else `began` itself. The STP opens a day's
/ logs AFTER its end of day - a timer tick and the end-of-day work past the roll - and that instant
/ is not the boundary: bars refused every row of the new day's first window as closed by the old day.
/ TorQ computes a roll's time of day as rolltimeoffset less the roll zone's offset in force at the
/ PREVIOUS roll (eodtime.q's getroll reads .z.p), so the offset may be the one at `began` or the one a
/ day before it; the later candidate wins, and the other is an hour before it. A log opened long after
/ any roll - a plant started mid-day with no record on disk - did begin when it opened.
/ @param began the UTC instant the day's first log opened, or null
/ @param adjs the roll zone's offset at began and at began less a day
/ @param offset the plant's rolltimeoffset
/ @return a timestamp: the roll, or began
/ @eg .qtorq.roll_boundary[2026.10.10D00:00:00.300;0D 0D;0D]  / 2026.10.10D00:00:00.000000000
roll_boundary:{[began;adjs;offset]
    if[null began; :began];
    tods:{[offset;a] `timespan$(mod) . "j"$(offset-a;1D)}[offset] each adjs;
    c:max {[b;z] ("d"$b-z)+z}[began] each tods;
    $[(began-c)<=roll_settle; c; began]}

/ roll_boundary for a TorQ 6 plant: the roll its getroll gives half a day before `began` (roll6) - the plant computes a roll at
/ the end of the day before, not at the roll itself - when that lies within roll_settle before began, else began. Its own formula,
/ not a candidate offset: the roll's local time may not exist that day (a spring-forward skips it), and the offsets at began and
/ a day before it then name neither the roll nor an hour near it.
/ @param began the UTC instant the day's first log opened, or null
/ @param off the plant's rolltimeoffset
/ @param rows the zone's table rows: gmtDateTime, adjustment, localDateTime
/ @return a timestamp: the roll, or began
/ @eg .qtorq.roll_boundary6[0Np;0D;()]  / 0Np
roll_boundary6:{[began;off;rows]
    if[null began; :began];
    c:roll6[off;rows;began-0D12];
    $[(c<=began) and (began-c)<=roll_settle; c; began]}

/ The roll after `p` that TorQ 5's getroll gives: the roll's time of day is rolltimeoffset less the
/ roll zone's offset now (its adjtime reads .z.p), the day is p's.
/ @param off the plant's rolltimeoffset
/ @param rows the zone's table rows: gmtDateTime, adjustment, localDateTime
/ @param now the plant's clock
/ @param p an instant (UTC)
/ @return a timestamp
roll5:{[off;rows;now;p]
    tod:`timespan$(mod) . `long$(off-last exec adjustment from rows where gmtDateTime<=now),1D;
    r:(`date$p)+tod;
    $[r<=p;r+1D;r]}

/ The roll after `p` that TorQ 6's getroll gives: the roll's time of day in the zone's local time, converted
/ back with the offset in force at the roll itself.
/ @param off the plant's rolltimeoffset
/ @param rows the zone's table rows: gmtDateTime, adjustment, localDateTime
/ @param p an instant (UTC)
/ @return a timestamp
roll6:{[off;rows;p]
    tod:`timespan$(mod) . `long$off,1D;
    localp:p+last exec adjustment from rows where gmtDateTime<=p;
    r:(`date$localp)+tod;
    r:$[r<=localp;r+1D;r];
    r-last exec adjustment from rows where localDateTime<=r}

/ Which roll model a plant has (#3551), from what its own getroll answered at instants around the zone's
/ clock changes. Nothing is asked of the plant but those calls. Both models answering alike (no clock
/ change to tell them apart, or a zone without one) leaves the model immaterial: TorQ 5, the default.
/ @param off the plant's rolltimeoffset
/ @param rows the zone's table rows: gmtDateTime, adjustment, localDateTime
/ @param now the plant's clock
/ @param at the instants probed
/ @param got the plant's getroll at each
/ @return 5 or 6
/ @throws error naming the instants when the answers fit neither model
roll_model:{[off;rows;now;at;got]
    if[0=count at; :5];
    if[(count[got]<>count at) or 0=count rows; '"roll model: the plant did not answer getroll at ",string[count at]," probe instants"];
    $[all got=roll5[off;rows;now] each at; 5;
      all got=roll6[off;rows] each at; 6;
      '"roll model: the plant's getroll at ",(", " sv string at)," answered ",(", " sv string got),", which is neither TorQ 5's nor TorQ 6's roll"]}

/ The UTC instant the plant's current log began (#2191): the plant's own roll
/ boundary, asked of it, never the job's zone or UTC midnight - the segmented
/ STP rolls at .eodtime.rolltimezone (GMT by default), whatever the host's zone
/ is.
/ .
/ ASKED, NOT DERIVED (#3342 TIME3-1). The segmented STP records when it opened
/ each of the day's logs (.stpm.metatable start, in its data zone: less
/ .eodtime.dailyadj it is UTC), clears that record at each roll and reads it
/ back from disk on a restart, so the earliest start is when the day's logs
/ began - the roll it rolled at, once roll_boundary takes off the time its end
/ of day took (#3383). Deriving it from .eodtime.nextroll and the zone's rules was wrong
/ on the days a clock changes: TorQ 5 computes each roll with the offset in force
/ at the PREVIOUS roll, so a 17:00 New York roll ran at 22:00 UTC on 2026-03-08
/ where the rules said 21:00. TorQ 6 computes it in the zone's local time, so the
/ offset at began is the one the roll used and the day-before candidate is not asked.
/ The plant says which it is (#3551), by being CALLED, never written to: it answers getroll at the
/ instants just before its zone's last clock changes, and roll_model picks the model that gives
/ those answers (TorQ 5 asks the offset in force now, TorQ 6 the one at the roll). A plant that
/ answers neither is refused; one with no clock change to probe is taken as TorQ 5.
/ Only a plant that keeps no log record (none
/ opened, or a plain tickerplant) falls back to the next roll less a day, moved
/ by the zone's offset change across it (#3261).
/ @param h the handle to the plant
/ @return a timestamp
/ @eg .qtorq.plant_roll {[q] (2026.10.11D00:00:00;0D 0D;0Np;0D 0D;0D)}  / 2026.10.10D00:00:00.000000000
plant_roll:{[h]
    r:h"{[n] began:@[{[u] m:.stpm.metatable; $[count m; (min m`start)-.eodtime.dailyadj; 0Np]};::;0Np]; adj:{[t] exec adjustment from .tz.t asof `timezoneID`gmtDateTime!(.eodtime.rolltimezone;t)}; pr:@[{tz:.eodtime.rolltimezone; g:1_exec gmtDateTime from .tz.t where timezoneID=tz,adjustment<>prev adjustment; at:(neg[4&count g where g<.z.p]#g where g<.z.p)-0D00:00:01; (at;.eodtime.getroll each at;.z.p;select gmtDateTime,adjustment,localDateTime from .tz.t where timezoneID=tz)};::;{(`timestamp$();`timestamp$();.z.p;())}]; (n;adj each (n;n-1D);began;$[null began; 0D 0D; adj each (began;began-1D)];@[value;`.eodtime.rolltimeoffset;0D];pr)} .eodtime.nextroll";
    / only the candidates of the day before began are TorQ 5's; TorQ 6 computes the roll in the zone's local time, so a roll that a
    / clock change put in the gap of a spring-forward is converted with the offset BEFORE it: neither candidate, but roll6's own answer
    six:$[5<count r; 6=roll_model[r 4;r[5;3];r[5;2];r[5;0];r[5;1]]; 0b];
    $[null r 2; (r[0]-1D)+r[1;0]-r[1;1]; six; roll_boundary6[r 2;r 4;r[5;3]]; roll_boundary[r 2;r 3;r 4]]}

/ Scratch for earlier_days: one log's messages, and the span's.
collected:()
got:()

/ Refuse to start when the plant has no table for something this process
/ says it publishes.
/ .
/ WHY AT STARTUP. `.u.upd` onto a table the tickerplant does not define
/ neither lands nor complains: the rows go nowhere, the publisher logs
/ nothing, the plant logs nothing, and the only symptom is a downstream
/ table that stays empty. fxpositions1 published a correct sixteen-row book
/ every five seconds for as long as it had been running before anyone
/ noticed the table did not exist (#287). One `tables[]` round trip at
/ startup turns that into a process that refuses to start and names the
/ table.
/ .
/ The generated database.q is checked against the same rule from the other
/ side (procs.undefined_published_tables), so this should never fire in a
/ stack built from this tree - which is the point of a runtime assertion:
/ it covers the case the generator was not the thing that was wrong.
/ @param h the publish handle to the tickerplant
/ @param pub_tables the table(s) this process declares it publishes
/ @return pub_tables
/ @throws error naming every declared table the tickerplant does not define
assert_publishable:{[h;pub_tables]
    / `(),` because a job that publishes ONE table declares it as an atom,
    / and `except` takes a list on the left - an atom there is a 'type, so
    / the single-publish jobs (every feed, and posbook) would each have
    / failed to start on an assertion meant to protect them.
    tbls:(),pub_tables;
    if[0=count tbls; :pub_tables];
    defined:h"tables[]";
    .qetl.log.ch.dbg[`ipc;"tickerplant tables";`declared`defined!(tbls;defined)];
    missing:tbls except defined;
    if[count missing;
        '"qtorq.assert_publishable: the tickerplant defines no table ",
            (", " sv string missing),
            " - rows published onto it are discarded without an error. Add it to ",
            "src/etl/plant_tables.q and restart the stack"];
    / a plant narrower than what this job will publish: plant_tables.q was edited but the plant has not taken the change, and every
    / batch would be refused for as long as the job runs. A handle that cannot answer (a stand-in) is skipped.
    live:$[(enlist"1")~getenv`UQF_EXPERIMENTAL_LIVE_SCHEMA; @[h;"tables[]!count each cols each tables[]";{()}]; ()];
    if[99h=type live;
        want:{@[{count cols .qetl.plant.published x};x;{0N}]} each tbls;
        short:tbls where {[live;t;w] (t in key live) and not null[w] and (live[t]-1)<w}[live]'[tbls;want];
        if[count short;
            '"qtorq.assert_publishable: the plant's ",(", " sv string short)," has fewer columns than this job publishes - plant_tables.q was edited and the plant has not taken it. Apply it (uqs table apply --experimental) or restart the stack"]];
    pub_tables}

/ Refuse to start when the plant has no table for something this job
/ subscribes to: the subscription twin of assert_publishable. Without it the
/ recorded-schema fallback in sub_load_schemas asks the plant for the table
/ and the process stops with q's bare undefined-name error - the table's name
/ and nothing else (#2933). A subscriber of a table the plant lacks would
/ otherwise wait forever on a typo or on a table nobody added to the plant.
/ @param job the job's name
/ @param h the plant handle
/ @param tbls the table(s) the job subscribes to
/ @return tbls
/ @throws error naming the job and every subscribed table the plant does not define
assert_subscribable:{[job;h;tbls]
    want:(),tbls;
    if[0=count want; :tbls];
    missing:want except h"tables[]";
    if[count missing;
        '"qtorq.assert_subscribable: ",string[job]," subscribes to ",(", " sv string missing),
            ", which the tickerplant does not define - check the name in subscribe_to for a typo, or add the table to ",
            "src/etl/plant_tables.q and restart the stack"];
    tbls}

/ Publish handle only, for a feed process that produces rows but subscribes
/ to nothing (torq_fx_feed.q / torq_quotes_feed.q / torq_wide_book_feed.q /
/ torq_fx_trades_feed.q all open with exactly these two lines).
/ @return the publish handle to the tickerplant
feed_handle:{[]
    wait_for_tickerplant `qtorq;
    .servers.gethandlebytype[tp_type;`any]}

/ ------------------------------------------------------- RESUBSCRIPTION
/ What a tickerplant restart costs a streaming subscriber (#2201), and what a
/ replayed message is named by (#2195). torq_stream.q wires it.

/ The job this process subscribes for, and the global holding its plant handle.
sub_job:`
sub_handle:`

/ How often a stream process asks .servers to retry its closed handles.
sub_retry_period:0D00:00:15

/ The longest a failing resubscription waits between attempts (#2214).
sub_retry_cap:0D00:05:00

/ Per table, the consecutive resubscriptions that failed and the earliest time
/ the next may start. A table absent from both has nothing pending.
sub_failures:(`symbol$())!`long$()
sub_next_try:(`symbol$())!`timestamp$()

/ The latest plant `time` received per table: what a resubscription's replay
/ has already been given. Exact when the plant stamps a message once, as the
/ segmented tickerplant does; a second message in the same nanosecond as the
/ last one received before an outage would be dropped as a duplicate.
sub_hwm:(`symbol$())!`timestamp$()

/ Start the high-water marks of a job that does not replay at the PLANT's clock now. The plant
/ stamps `time as .proc.cp[]+.eodtime.dailyadj (TorQ's pubsub.q: .z.P under -localtime, as stp1
/ runs, then its data time zone), so a mark read from this process's UTC clock would, west of
/ UTC, drop every row a resubscription replays within that offset of the start as already received.
/ @param h the plant handle
/ @param tbls the tables
/ @return tbls
/ @private
sub_start_hwm:{[h;tbls] `.qtorq.sub_hwm set tbls!(count tbls)#h({[unused] @[{.proc.cp[]};::;{.z.p}]+@[value;`.eodtime.dailyadj;0D]};::); tbls}

/ While a resubscription replays: the hwm it started from. Empty otherwise,
/ and then nothing is filtered (a startup replay delivers every message once).
sub_since:(`symbol$())!`timestamp$()

/ Per table, the schemas recorded with the day's logs, oldest first, and the
/ index of the one the last message matched.
sub_cands:(`symbol$())!()
sub_sch_at:(`symbol$())!`long$()

/ Read, from the plant's stpmeta, the schema each of the day's logs was written
/ under, per table. A plant that cannot say falls back to its current table:
/ the old behaviour, logged, never a guess made silently.
/ @param h the plant handle
/ @param tbls the tables
/ @return the tables
/ @private
sub_load_schemas:{[h;tbls]
    logs:.[{[h;tbls] loc:h"(.stplg.kdbtplog;.proc.procname;.stplg.dldir)";
            day_logs[day_dir[loc 0;loc 1;dir_day loc 2];tbls]};(h;tbls);
        {[e] .qetl.log.ch.warn[`storage;"could not read the logs' recorded schemas - naming replayed messages from the plant's current tables";enlist[`error]!enlist e];
            ([] seq:`int$(); logname:`symbol$(); schema:())}];
    recorded:exec schema from logs;
    {[h;recorded;t]
        c:(recorded where {[t;s] t in key s}[t] each recorded)@\:t;
        if[0=count c; .qetl.log.ch.warn[`storage;"no log of the day recorded a schema for this table - replayed messages are named from the plant's current table";enlist[`table]!enlist t]];
        .qtorq.sub_cands[t]:$[count c; c; enlist 0#h({value x};t)];
        .qtorq.sub_sch_at[t]:0}[h;recorded] each tbls;
    tbls}

/ A replayed message as the table the job expects, named by the schema its log
/ was written under. A live batch is already a table.
/ @private
sub_shape:{[t;x]
    if[not 0h=type x; :x];
    r:name_columns[sub_cands t;0^sub_sch_at t;x];
    .qtorq.sub_sch_at[t]:r 0;
    r 1}

/ The root `upd` a streaming subscriber installs: shape the message, drop what
/ a resubscription's replay was already given, count it, hand it on. A message
/ that cannot be shaped is quarantined while a catch-up is running (replay
/ would otherwise end there for the whole file, #2195) and raised live.
/ @param job the job's name
/ @param h the job's handler, a function of (table; rows)
/ @param t the table
/ @param x the message: a table (live) or a list of columns (logged)
/ @return the handler's result, () when nothing was handed on
/ @private
sub_upd:{[job;h;t;x]
    r:.[{(1b;sub_shape[x;y])};(t;x);{(0b;x)}];
    if[not first r;
        if[not .qetl.job.stream.trapping; 'last r];
        .qetl.job.stream.quarantine[job;t;.qetl.job.stream.next_position job;last r;x];
        :()];
    x:last r;
    / a batch wider than the shape this job was declared with (the plant took a column live and this job has not been restarted): the job takes what it
    / declared, by name - a transform refuses a column it does not know
    if[98h=type x;
        want:@[{cols .qetl.plant.shape x};t;`symbol$()];
        if[(count want) and (all want in cols x) and not want~cols x; x:want#x]];
    tm:$[`time in cols x; x`time; `timestamp$()];
    if[count tm;
        s:sub_since;
        if[t in key s; x:x where tm>s t];
        .qtorq.sub_hwm[t]:sub_hwm[t]|max tm];
    if[0=count x; :()];
    record_received[t;x];
    h[t;x]}

/ The plant's day, as the plant's own log directory names it, read now: the plant's `plant_day` hook over the handle `sub_handle`
/ names. 0Nd when the plant cannot say (a warning is logged by the hook).
/ @param tbls the tables the hooks are for
/ @return a date, or 0Nd
/ @private
sub_read_plant_day:{[tbls] plant_hooks[{(get sub_handle)"(.stplg.kdbtplog;.proc.procname;.stplg.dldir)"};tbls][`plant_day][]}

/ job -> the plant day its gap was last recorded at, so a second missed roll moves the withholding again.
sub_gap_day:(`symbol$())!`date$()

/ Has the plant rolled while this job was cut off from it? The job records the plant's day when it arms its resubscription
/ (torq_stream.q) and moves it at each end of day it handles (.qetl.job.stream.plant_day); a resubscription that finds the plant
/ LATER than that missed an end of day, and with it the rows logged on the days between and the state they carried. The plant's
/ log of the current day is all a resubscription replays, so those rows cannot be had here: the job is marked GAPPED
/ (.qetl.stream_health.gap: `uqs status` shows it failing, with this reason), one ERROR names the days and the remedy - restart the
/ job, whose catch-up replays the days from the plant's logs - and it publishes no carry snapshot and moves no end-of-day marker
/ until it is restarted (a snapshot or a marker past the gap would make that restart skip the days). The current day is replayed
/ as before. A plant that cannot say its day is an ERROR and changes nothing: the job is not gapped.
/ @param hooks the plant_hooks dictionary
/ @return 1b when the job is gapped
/ @private
sub_check_roll:{[hooks]
    job:sub_job;
    now:hooks[`plant_day][];
    / already gapped: only a plant day LATER than the one the gap was recorded at (a second missed roll) is news - the buffer's hole is wider
    if[(job in key .qetl.stream_health.gapped) and not $[null now; 1b; now>sub_gap_day job]; :1b];
    if[null now; .qetl.log.ch.err[`ipc;"the plant cannot say which day it is on - whether it rolled while this job was cut off is not known, and the resubscription goes ahead as it would without the check";enlist[`job]!enlist job]; :0b];
    want:.qetl.job.stream.plant_day job;
    if[(null want) or now<=want; :0b];
    missed:" " sv string want+til now-want;
    why:"missed the end of day of ",missed," while cut off from its tickerplant: the rows logged on those days and the state they carried are not applied. ",.qetl.job.stream.gap_advice[job],". Until then it publishes no carry snapshot and moves no end-of-day marker";
    .qetl.log.ch.err[`ipc;"resubscribed after the plant rolled - ",why;`job`expected_day`plant_day!(job;want;now)];
    .qtorq.sub_gap_day[job]:now;
    .qetl.job.stream.gap_rolled[job;why];
    1b}

/ TorQ's own resubscription (.sub.autoreconnect, switched on by AUTORECONNECT)
/ calls this for each subscription that went inactive once the tickerplant's
/ handle is back. TorQ's version subscribes WITHOUT replay, so everything the
/ plant logged between coming back and this call was never delivered. This
/ subscribes the same way and replays the log, delivering only what is newer
/ than the last message received (sub_hwm): the job's own replay path, with
/ publish live, because these messages are new to the job.
/ @param row the inactive SUBSCRIPTIONS row with its procname, proctype and new handle
/ @return the subscription result, () when it failed (logged: the subscription then stays inactive and the beat reports it)
/ @private
sub_resubscribe:{[row]
    t:row`table;
    .qetl.log.ch.info[`ipc;"tickerplant is back - resubscribing and replaying what it logged since";`job`table`since!(sub_job;t;sub_hwm t)];
    if[not handle_open get sub_handle; sub_handle set row`w];
    `.qtorq.sub_since set sub_hwm;
    .qetl.job.stream.catching_up[sub_job;1b];
    insts:row`instruments;
    / TorQ's updatesubscriptions deletes EVERY inactive row when this one succeeds: put back the other
    / tables' rows it took, or a table whose resubscription failed has nothing left to retry it from
    pending:select from .sub.SUBSCRIPTIONS where not active, table<>t;
    / capability first, on the same handle, so the plant never strips the rows a replay is catching up on
    .qtorq.schema.announce `procname`proctype`w#row;
    / the schemas inside the trap: a plant that cannot answer for this table is this table's failure, not the tick's
    hooks:plant_hooks[{(get sub_handle)"(.stplg.kdbtplog;.proc.procname;.stplg.dldir)"};enlist t];
    .[sub_check_roll;enlist hooks;{[e] .qetl.log.ch.warn[`ipc;"could not check whether the plant rolled";enlist[`error]!enlist e]}];
    r:.[{[t;insts;proc] sub_load_schemas[proc`w;(),t]; (1b;.sub.subscribe[t;$[((),`)~insts;`;insts];0b;1b;proc])};(t;insts;`procname`proctype`w#row);{(0b;x)}];
    `.qtorq.sub_since set (`symbol$())!`timestamp$();
    .qetl.job.stream.catching_up[sub_job;0b];
    if[not first r;
        sub_note_failure t;
        .qetl.log.ch.err[`ipc;"resubscription failed - retrying with backoff";(enlist[`job]!enlist sub_job),`error`failures`next_try!(last r;sub_failures t;sub_next_try t)];
        :()];
    `.sub.SUBSCRIPTIONS insert select from pending where not table in exec table from .sub.SUBSCRIPTIONS;
    `.qtorq.sub_failures set sub_failures _ t;
    `.qtorq.sub_next_try set sub_next_try _ t;
    last r}

/ Record a failed resubscription: one more consecutive failure, and the next
/ attempt a doubling wait away (capped at sub_retry_cap).
/ @param t the table
/ @private
sub_note_failure:{[t]
    n:1+0^sub_failures t;
    wait:sub_retry_cap&sub_retry_period*`long$2 xexp (n-1)&20;
    .qtorq.sub_failures[t]:n;
    .qtorq.sub_next_try[t]:.z.p+wait;}

/ Whether a table's resubscription may be attempted now. Half a period of
/ slack, so a backoff of exactly one period is not pushed a whole tick later
/ by the timer's jitter.
/ @param t the table
/ @return 1b when no backoff is pending or it has elapsed
/ @private
sub_due:{[t] $[t in key sub_next_try; .z.p>=sub_next_try[t]-`timespan$(`long$sub_retry_period) div 2; 1b]}

/ TorQ's .servers.retry reopens a closed handle and .sub.autoreconnect then
/ resubscribes once. If that resubscription fails the handle stays open, so
/ nothing would try again (#2214): this, on the same tick, retries every table
/ whose subscription is inactive while the plant handle is open, with backoff.
/ @return the tables attempted
/ @private
sub_retry_tick:{[]
    if[not handle_open get sub_handle; :`symbol$()];
    h:get sub_handle;
    rows:select from .sub.SUBSCRIPTIONS where not active;
    rows:rows where sub_due each rows`table;
    if[0=count rows; :`symbol$()];
    / the plant handle as it is now, not the dead one the failed row remembers
    rows[`w]:(count rows)#h;
    sub_resubscribe each rows;
    rows`table}

/ Turn on TorQ's resubscription for this process and point it at ours.
/ @param handle_name the global holding the plant handle, e.g. `.qproc.stream.h
/ @private
sub_arm_resubscribe:{[handle_name]
    `.qtorq.sub_handle set handle_name;
    `.sub.AUTORECONNECT set 1b;
    `.sub.retrysubscription set sub_resubscribe;
    / .servers retries a closed handle every RETRY, five minutes by default and
    / registered when the process booted; that is how long a restarted plant
    / would go unnoticed. TorQ's own retry, run more often (.servers.retry
    / only touches closed handles).
    safe_timer[`servers_retry;sub_retry_period;`.servers.retry;"Retry closed server handles, so a restarted tickerplant is resubscribed promptly"];
    / and the same tick retries a resubscription that failed on an open handle (#2214)
    safe_timer[`sub_retry;sub_retry_period;`.qtorq.sub_retry_tick;"Retry failed resubscriptions, with backoff"];}

/ ----------------------------------------------------------------- STATE

/ The buffer helpers that used to live here - drain and evict - are now
/ .qetl.job.stream.drain and .qetl.job.stream.evict (src/etl/core/stream_job.q). They moved
/ with the jobs that use them: a job is a src/ file now, and nothing in src/
/ may call .qtorq.

/ ------------------------------------------------------------------ SINK

/ Private: coerce whatever a pipeline computed into the flat, unkeyed table
/ .u.upd expects (invariants 2 and 3).
/ @throws error if handed something that isn't a table, keyed table or dict
as_table:{[data]
    t:type data;
    / invariant 2: a keyed table goes out unkeyed. Invariant 3: a dict is ONE
    / row when any value is an atom or every value a string (a string id
    / #3189, a ladder), else flipped to N rows - the rule of
    / .qetl.job.stream.as_rows, the streaming contract's reading of a batch
    / (#3341). Written out, not called: replay_hdb.q loads this file without
    / src/etl; test_stream_job.q holds the two to the same answers.
    if[98h=t; :data];
    if[99h=t;
        if[.Q.qt data; :0!data];
        vt:type each value data;
        :$[(any vt<0) or all vt=10h; enlist data; flip data]];
    '"qtorq.publish: expected a table, keyed table or dict, got type ",string t}

/ Private: is this the list-of-columns form - one vector per column, no
/ names - that .u.upd itself takes?
/ .
/ Every feed under src/etl/streaming/ publishes this shape (a row builder
/ returns `(enlist sym; enlist side; ...)`), and so do cryptorust's two kdb
/ recorders. Until this existed, as_table refused it as "type 0" - which
/ was invisible for as long as the running stack predated #204, because the
/ old per-feed scripts sent to .u.upd directly and never went through
/ publish. Every element must be a LIST: a general list of atoms is
/ invariant 3's own trap (one row that reads as one column) and is still
/ refused, by as_table, with the message that names it.
is_columns:{[data] (0h=type data) and (0<count data) and all 0<=type each data}

/ Define the end-of-period and end-of-day callbacks the plant sends every
/ subscriber (invariant 9).
/ .
/ ROOT, like `upd`, because that is where the plant calls them.
/ .
/ endofperiod is a NO-OP, deliberately. A streaming job here holds RUNNING
/ state - a position book, a merged superbook, a quote history - which must
/ survive a period boundary; clearing it would throw away positions at
/ 19:00. endofday hands the date to each job's declared on_endofday
/ (.qetl.job.stream.end_of_day, #943): a position book carries across days,
/ and says so by publishing its opening snapshot into the new day's log.
/ The rdb and wdb, which DO roll their tables, have their own vendored
/ handlers and never load this file.
/ @return the names defined
/ @eg .qtorq.install_period_handlers[] -> `endofperiod`endofday
install_period_handlers:{[]
    / `` `endofperiod ``, NOT `` `.endofperiod ``. A dotless symbol passed
    / to `set` names the ROOT global even from inside `\d .qtorq`, which is
    / what the plant calls. A LEADING DOT makes it a different name
    / entirely - `.endofperiod` - which is defined, resolvable, and never
    / called by anything. Measured, because both forms look equally
    / plausible and only one of them is a handler:
    /   \d .ns  /  f:{`endofperiod set {..}}  ->  root type 100
    /   \d .ns  /  f:{`.endofday set {..}}    ->  root MISSING, .endofday 100
    `endofperiod set {[current_period;next_period;data] / noqa: QF016 TorQ endofperiod signature
        .qetl.log.ch.info[`eod;"end of period";`from`to!(current_period;next_period)];
        };
    / end of day is the jobs' to act on (#943): each declares on_endofday
    / for the state it carries. The plant has already rolled its log.
    `endofday set {[dt;data] / noqa: QF016 TorQ endofday signature
        .qetl.log.ch.info[`eod;"end of day";enlist[`date]!enlist dt];
        .qetl.job.stream.end_of_day dt;
        };
    `endofperiod`endofday}

/ The call a publish sends in place of a bare `.u.upd`, run ON the plant.
/ .
/ WHY (#2192). TorQ's segmented tickerplant runs in error mode by default
/ (lib/torq/config/settings/segmentedtickerplant.q: errmode:1b), which
/ replaces .u.upd with a trap around the real update, now `.stp.upd`:
/ a failing update is handed to .stplg.badmsg - written to the STP's ERROR
/ log - and the call RETURNS. The publisher sees a success for rows the
/ plant stored and logged nowhere else. The error log is the plant's only
/ record of it, and nothing reads that.
/ .
/ This runs the same trap TorQ installs, but keeps its outcome: it calls
/ .stp.upd under a protected call, still hands a failure to .stplg.badmsg (so
/ the error log is exactly what it was), and returns the error text instead
/ of swallowing it. A plant without error mode has no .stp.upd, so .u.upd is
/ called plainly and a failure reaches the publisher as the error it is.
/ While it runs it says that the sender hears of a refusal (told): only then does
/ the plant take back the rows of a batch it could not log, as only that sender
/ sends them again (uqs_whole_log.q). A plant without that file ignores it.
/ Every name is qualified, because the lambda is evaluated in the plant's
/ context.
/ @param t the table
/ @param x the columns, as .u.upd takes them
/ @return 1b when the plant accepted the batch, otherwise the error text
/ @private
accept_fn:{[t;x]
    .qtorq.wholelog.told:1b;
    r:.[{[t;x] $[`upd in key `.stp; .stp.upd; .u.upd][t;x]; 1b};(t;x);{[e] $[10h=type e; e; "refused"]}];
    .qtorq.wholelog.told:0b;
    if[10h=type r; $[`upd in key `.stp; .stplg.badmsg[r;t;x]; 'r]];
    r}

/ Send one batch to the plant and refuse it unless the plant accepted it.
/ A reply that is a string is the plant's error text (accept_fn); anything
/ else - a stand-in handle's reply included - is acceptance.
/ @param h the publish handle
/ @param t the table
/ @param x the columns, as .u.upd takes them
/ @return nothing
/ @throws error carrying the plant's reason when the plant refused the batch
/ @private
send_batch:{[h;t;x]
    r:h (accept_fn;t;x);
    if[10h=type r;
        '"qtorq.publish: the tickerplant refused a batch of ",string[count first x]," ",string[t]," rows - it is in the tickerplant's error log and was NOT stored: ",r]}

/ Publish rows onto the tickerplant (invariants 1, 2, 3 and 5). The one and
/ only way a pipeline in this demo should send data.
/ @param h the publish handle (passed explicitly, never read from a global -
/   see invariant 5)
/ @param t the destination table name, e.g. `crypto_markout
/ @param x a table, keyed table, a dict (of atoms for one row, or of
/   vectors for many), or a list of column vectors in the table's own order
/ @return the number of rows published
/ @eg .qtorq.publish[h;`crypto_markout;out]
/ @eg .qtorq.publish[h;`trades;`sym`side`price`size`pip_factor!(`EURUSD;1;1.085;1e6;10000)]
/ @eg .qtorq.publish[h;`trades;(enlist `EURUSD;enlist 1;enlist 1.085;enlist 1e6;enlist 10000)]
publish:{[h;t;x]
    if[is_columns x;
        / Straight through: this IS .u.upd's shape, and there are no names
        / to strip a `time` from. The count is the first column's, which
        / is where .u.upd takes it from too.
        n:count first x;
        if[0=n; :0];
        send_batch[h;t;x];
        :record_published[t;n]];
    out:as_table x;
    if[0=count out; :0];
    / invariant 1: .u.upd stamps its own `time` - sending ours makes the
    / message one column too wide.
    out:$[`time in cols out; ![out;();0b;enlist `time]; out];
    send_batch[h;t;value flip out];
    record_published[t;count out]}

/ -------------------------------------------------------------- DELIVERY

/ What a polling feed's publish can learn and recover from (#1651); the
/ framework side, TorQ-free, is src/etl/core/stream_delivery.q.

/ Whether q still holds `h` open to a tickerplant. A handle the plant closed
/ is gone from .z.W, and TorQ's .z.pc has nulled it in .servers.SERVERS. q
/ reuses a closed handle's number for the next connection - an inbound
/ client, the job's own HDB handle - so where the registry is loaded the
/ number must also be a tickerplant's there: .z.W alone sent the next publish
/ to whatever took it. Anything that is not an IPC handle - a test's stand-in
/ function - counts as open.
/ @param h a handle, or a function standing in for one
/ @return 1b when it is open
/ @eg .qtorq.handle_open 999i  ->  0b
handle_open:{[h] $[not -6h=type h; 1b; not h in key .z.W; 0b; not `SERVERS in key `.servers; 1b; h in exec w from .servers.SERVERS where proctype=.qtorq.tp_type]}

/ Reopen the tickerplant handle held in the global `name`, through TorQ's
/ own server registry: .servers.gethandlebytype retries every registered
/ tickerplant whose handle is closed, as it does at start.
/ @param name the global holding the handle, e.g. `.qproc.stream.h
/ @return the new handle, also set into `name`
/ @throws error when no tickerplant can be reached
reopen:{[name]
    h:.servers.gethandlebytype[tp_type;`any];
    / an int handle, or a function standing in for one in a test
    if[not $[-6h=type h; not null h; (type h) within 100 112h];
        '"qtorq.reopen: no ",string[tp_type]," could be reached through .servers - the handle stays closed and nothing was published"];
    name set h;
    .qetl.log.ch.warn[`ipc;"tickerplant handle reopened";`proctype`handle!(tp_type;h)];
    h}

/ Run f on the tickerplant handle held in `name`, reopening it once when it
/ is closed - the tickerplant restarted - and running f again on the new one.
/ .
/ A handle already closed before the call is reopened first, so nothing is
/ sent twice. One that dies DURING the call is reopened and the call made
/ again, and that is logged as possibly duplicated: the old plant may have
/ logged the first send before it went. An error on a handle that is still
/ open is the call's own, and is raised as it is.
/ @param name the global holding the handle
/ @param what what f does, for the log
/ @param f a function of the handle
/ @return what f returns
/ @throws error when the handle cannot be reopened, or f fails again
with_reconnect:{[name;what;f]
    h:get name;
    if[not handle_open h;
        .qetl.log.ch.warn[`ipc;"tickerplant handle closed - reopening it before sending";`what`handle!(what;h)];
        :f reopen name];
    r:.[{[f;h] (1b;f h)};(f;h);{[e] (0b;e)}];
    if[first r; :last r];
    if[handle_open h; 'last r];
    .qetl.log.ch.warn[`ipc;"tickerplant handle lost during the call - reopening it and sending again, possibly duplicated";
        `what`handle`error!(what;h;last r)];
    f reopen name}

/ .qtorq.publish onto the handle held in `name`, reopened once when the
/ tickerplant restarted (with_reconnect). What torq_stream.q wires as a
/ streaming job's publisher.
/ @param name the global holding the handle, e.g. `.qproc.stream.h
/ @param t the destination table
/ @param x the rows, any shape publish takes
/ @return the number of rows published
publish_reconnecting:{[name;t;x] with_reconnect[name;"publish ",string t;{[t;x;h] publish[h;t;sub_unrolled x]}[t;x]]}

/ The rows of a bars job's output that a GAPPED job may still publish: not those of windows the plant's roll has ended. The bars
/ timer's publish reopens the tickerplant handle when it restarted, and the reopen runs the resubscription - the roll check and
/ the withholding (sub_check_roll) - inside that publish, which then went on with the rows it already held: a window of the day
/ before the roll was filed in the day after. Run on the handle f is handed, so after any reopen.
/ @param x the rows about to be published
/ @return x, less the rows of windows ended by the plant's roll when the job is gapped and a bars job
/ @private
sub_unrolled:{[x]
    j:sub_job;
    if[not 98h=type x; :x];  / a feed publishes a list of columns, and `and` below would still ask it for its cols
    if[not (j in key .qetl.stream_health.gapped) and (j in key .qetl.job.stream.bars.registry) and `bar_start in cols x; :x];
    roll:.qetl.job.stream.rolling.plant_roll[j;(get ` sv (.qetl.job.stream.namespace j),`now)[]];
    if[null roll; :x];
    x where not ((x`bar_start)+(.qetl.job.stream.bars.def j)`width)<=roll}

/ How many rows of `t` the segmented tickerplant on `h` has written to its
/ log, read from its own counters (lib/torq/code/segmentedtickerplant/stplog.q).
/ .
/ .stplg.rowcount counts what has been both logged and published. In
/ `defaultbatch` the log write happens in .u.upd and the count only on the
/ next timer, so .stplg.tmprowcount, the rows logged since, is added. In
/ `memorybatch` nothing is logged until the timer, so no publish can be
/ confirmed and this refuses. Sent as one sync call on the publish handle, so
/ it is answered after every .u.upd sent before it.
/ @param h the publish handle
/ @param t the table
/ @return (the plant's day; the rows logged, a long): its counters restart at each day roll
/ @throws error when the plant is in memorybatch, or has no counters
logged_rows:{[h;t]
    / A table a counter has no entry for has counted none. Asked by key, not
    / filled: an empty generic dict indexed by a missing key gives (), and
    / 0^() is still () - an empty list where a count belongs.
    r:h({[t] bm:@[get;`.stplg.batchmode;`];
        n:{[t;v] d:@[get;v;{[e] ()!()}]; $[t in key d; "j"$d t; 0]}[t];
        (bm;n[`.stplg.rowcount]+$[bm~`defaultbatch; n`.stplg.tmprowcount; 0];@[get;`.eodtime.d;0Nd])};t);
    if[`memorybatch~first r;
        '"qtorq.logged_rows: the tickerplant is in memorybatch - it logs only on its timer, so a publish cannot be acknowledged; turn the poll's ack off"];
    if[null first r;
        '"qtorq.logged_rows: the process on this handle has no .stplg.batchmode - it is not a segmented tickerplant"];
    (r 2;"j"$r 1)}

/ The proctype asked which keys a polling feed's in-doubt page already
/ published (#1651).
rdb_type:`rdb

/ A handle to an rdb, registering rdbs from discovery the first time one is
/ asked for: a feed connects to the tickerplant alone, and opens this only
/ when a page is in doubt.
/ @return the handle
/ @throws error when no rdb can be reached
reader_handle:{[]
    if[0=count .servers.getservers[`proctype;rdb_type;()!();1b;1b]; .servers.registerfromdiscovery[enlist rdb_type;1b]];
    h:.servers.gethandlebytype[rdb_type;`any];
    if[not $[-6h=type h; not null h; 0b];
        '"qtorq.reader_handle: no ",string[rdb_type]," could be reached to ask which rows of an in-doubt page are published - nothing was published"];
    h}

/ A handle to the HDB, registering it from discovery the first time it is
/ asked for: a stream process connects to the tickerplant alone, and a job
/ that reads the previous day's books at a restart (.qetl.job.stream.hdb_handle,
/ posbook's seed) opens this. Null when none can be reached - the caller says so
/ and the job restarts knowing only today's log.
/ @return the handle, or 0Ni
hdb_handle:{[]
    if[0=count .servers.getservers[`proctype;hdb_type;()!();1b;1b]; .servers.registerfromdiscovery[enlist hdb_type;1b]];
    h:.servers.gethandlebytype[hdb_type;`any];
    $[-6h=type h; $[null h; 0Ni; h]; h]}

/ Which rows of `k` the table `t` on `h` already holds, matched on k's columns.
/ A table the process does not define holds none.
/ @param h a handle to the process holding `t` (an rdb)
/ @param t the table
/ @param k a table of key columns
/ @return one boolean per row of k
present_keys:{[h;t;k] h({[t;k] $[t in tables[]; k in (cols k)#0!get t; (count k)#0b]};t;k)}

/ --------------------------------------------------------------- TRIGGER

/ Register a repeating timer that runs fn and can never throw (invariant 4).
/ Creates a niladic wrapper .qtorq.tick_<nm> around fn and registers THAT
/ with .timer.repeat.
/ .
/ The wrapper is built by string-eval rather than as a projection because
/ .timer.repeat calls its target as (`name;`) and every working timer
/ function in this demo is a genuine niladic {[] ...} - a projection with
/ remaining parameters is not the same rank and does not stand in for one.
/ The generated wrapper is a real, inspectable function: call
/ .qtorq.tick_markout[] by hand to test it.
/ @param name the pipeline's name - also names the wrapper and tags log lines
/ @param interval a timespan, e.g. 0D00:00:01.000
/ @param f the fully-qualified name of the niladic function to run
/ @param timer_desc the description .timer.repeat shows
/ @return the generated wrapper's name
/ @eg .qtorq.safe_timer[`crypto_markout;0D00:00:01.000;`.qproc.stream.tick;"Run the markout streaming job"]
safe_timer:{[name;interval;f;timer_desc]
    wrapper:`$".qtorq.tick_",string name;
    / `value` the lambda EXPRESSION only, then `set` the name - not
    / `value "name:{...}"`. Evaluating an assignment statement through
    / `value` from inside a lambda throws 'nyi on this build (confirmed
    / live while writing this file); parsing a bare lambda and assigning it
    / with `set` is well-defined and does the same job.
    body:"{[] @[get `",(string f),";::;{[e] .qetl.log.ch.err[`lifecycle;\"timer function failed\";`job`fn`error!(`",(string name),";`",(string f),";e)]}]}";
    wrapper set value body;
    .timer.repeat[.proc.cp[];0Wp;interval;(wrapper;`);timer_desc];
    .qetl.log.ch.dbg[`lifecycle;"timer installed";(enlist[`transform]!enlist name),`fn`interval`wrapper!(f;interval;wrapper)];
    wrapper}

/ The HDB process type to tell when a backfill has written into its
/ partitions - the same default the RDB's own end-of-day uses (rdb.q's
/ hdbtypes).
hdb_type:`hdb

/ The gateways to tell `reloadend` once the HDBs have reloaded: TorQ's gateway re-reads the dates
/ and tables each server holds only then, and getdata routes by them (#3315 did it for the
/ attached path, attached_lib.q).
gateway_type:`gateway

/ Make discovery hand this process the HDBs, which it must reach to tell them to reload.
/ .
/ .servers.startup[] connects to the process types in .servers.CONNECTIONS and to no others,
/ and a proctype with no row of its own in default.q has none: a backfill registered with
/ discovery for NOTHING, so reload_hdb found no HDB registered, counted no shortfall, and the
/ run reported its rows queryable while a running HDB kept serving the old map (#3506). Call
/ it before .servers.startup[]; what was already asked for stays.
/ @return the process types the process now connects to
/ @eg .qtorq.connect_hdbs[]
connect_hdbs:{[]
    `.servers.CONNECTIONS set c:distinct (),(@[value;`.servers.CONNECTIONS;`symbol$()]),.qtorq.hdb_type,.qtorq.gateway_type;
    c}

/ Tell every running HDB to reload, so rows a backfill wrote straight into
/ its partitions (.qetl.io.hdb) become queryable.
/ .
/ The same message the RDB sends at end-of-day - (`reload;date), which
/ TorQ's hdbstandard.q answers by re-mapping the database - found through
/ discovery the same way connect_etl finds the tickerplant. An HDB that
/ is not running is not an error: it maps the partitions when it starts. One
/ that fails to reload is logged and does not fail the backfill, whose rows
/ are already on disk and its coverage recorded.
/ @return `registered`opened`reloaded - so a caller can tell a reload owed
/   (#1084) from none needed
/ @eg .qtorq.reload_hdb[]
reload_hdb:{[]
    / getservers returns only the handles that OPENED, so an HDB that refused
    / this process vanishes from its answer - which is how a refused reload
    / used to log as `hdbs=0`, word for word what "no HDB running" logs.
    / What discovery has registered is counted separately, so the two differ.
    / .qtorq.hdb_type in full: a bare `hdb_type` inside an exec is not looked
    / up in this function's namespace, and threw 'hdb_type after every
    / backfill's rows were written.
    registered:exec count i from .servers.SERVERS where proctype=.qtorq.hdb_type;
    hs:exec w from .servers.getservers[`proctype;hdb_type;()!();1b;0b];
    r:reload_handles[registered;hs];
    inform_gateways exec w from .servers.getservers[`proctype;.qtorq.gateway_type;()!();1b;0b];
    r}

/ Tell each gateway `reloadend`, as TorQ's wdb.q informgateway does: `(`reloadend;`)`. Not
/ reloadstart, which fails every query a gateway has in flight (#3383). A gateway that fails is
/ logged: the rows are on disk and the HDBs reloaded, only its routing is stale until it is told.
/ @param hs the gateways' handles, each a handle or anything callable with (`reloadend;`)
/ @return how many took it
/ @eg .qtorq.inform_gateways ()  ->  0
inform_gateways:{[hs]
    hs:hs where not null hs;
    sum "j"$({[h] @[{[h] h(`reloadend;`); 1b};h;{[e] .qetl.log.ch.err[`eod;"gateway reloadend failed";enlist[`error]!enlist e]; 0b}]} each hs),0b}

/ .qtorq.reload_hdb holding the HDB root exclusively (#3106): after every live claim on it has ended,
/ with none started until the reload is sent - so a running HDB never maps a partition a writer is
/ part-way through swapping (its two renames), or one a compression is replacing files in. The rule
/ for every reload uqf sends: the CLI's (`uqs data compress`), the scheduled compression's and a
/ backfill's. Waits up to .qetl.io.hdb_lock_wait, and reports the wait; a caller that runs inside a
/ claim of its own must not call it, as it would wait for itself.
/ @param hdb the HDB root, a file symbol
/ @return .qtorq.reload_hdb's `registered`opened`reloaded counts
/ @throws the lock's error when the root is still held after the wait
/ @eg .qtorq.reload_hdb_held `:/tmp/uqf_eg_claims/hdb
reload_hdb_held:{[hdb] .qetl.io.locked_within[hdb;.qetl.io.lock_wait[];.qtorq.reload_hdb;enlist (::)]}

/ Ask each handle to reload, and report how many were registered, opened
/ and reloaded - so "none running", "running but refused us" and "reloaded"
/ read differently. A shortfall is an ERROR naming the likely cause: TorQ
/ logs the refusal itself as `connection to ... failed: access`, and the
/ cause is nearly always this process's outbound credential. Never fails
/ the caller: the rows are on disk and the coverage recorded whatever the
/ HDB does.
/ @param registered how many HDBs discovery has registered
/ @param hs the handles that opened, each a handle or anything callable
/   with (`reload;date)
/ @return `registered`opened`reloaded counts
/ @eg .qtorq.reload_handles[0;()]  ->  `registered`opened`reloaded!0 0 0
reload_handles:{[registered;hs]
    hs:hs where not null hs;
    if[registered>count hs;
        .qetl.log.ch.err[`eod;"hdb reload: could not open a handle to every registered hdb - refused (this process's outbound credential, TorQ's passwords/<proctype>.txt, is not on the hdb's access list) or unreachable; the rows are on disk, the hdb has not reloaded them";
            `registered`opened!(registered;count hs)]];
    ok:{[h] @[{[h] h(`reload;.z.d); 1b};h;{[e] .qetl.log.ch.err[`eod;"hdb reload failed";enlist[`error]!enlist e]; 0b}]} each hs;
    / "j"$ before sum: `sum` over booleans is an INT (2i, not the 2 this
    / documents), and `each` over no handles gives a general empty list that
    / `sum` leaves as () - not the 0 "nothing to reload" should read as.
    r:`registered`opened`reloaded!("j"$registered;count hs;sum "j"$ok);
    .qetl.log.ch.info[`eod;"hdb reload requested";r];
    r}

/ The outbound identity a process should connect to the fleet with, when
/ TorQ's own lookup found nothing specific to it.
/ .
/ TorQ picks its user:password from passwords/default.txt, then
/ <parent proctype>.txt, <proctype>.txt and <procname>.txt, the last found
/ winning. A process type the starter pack never had - `backfill` - finds
/ only default.txt, whose torquser is on no access list, so every connection
/ it opens is refused with `access`. This adopts another type's file - the
/ one an ETL process uses - unless the deployment has given the process a
/ file of its own, which then stands.
/ .
/ Returns the user:password for the caller to set as .servers.USERPASS, and
/ never logs it.
/ @param specific the proctype and procname password files TorQ looked for
/ @param fallback the file to adopt when none of them exists
/ @return dict: source (`own, `adopted or `missing) and userpass (` unless adopted)
/ @eg .qtorq.credential_from[();`:/no/such/file]  ->  `source`userpass!(`missing;`)
credential_from:{[specific;fallback]
    / TorQ's .proc.getconfig[..;2] returns colon-less symbols, which key cannot
    / see on KDB-X; hsym of one that has the colon is a no-op (#1305).
    exists:{[x] s:string x; not ()~key hsym `$$[":"=first s; 1_s; s]};
    if[any exists each specific,(); :`source`userpass!(`own;`)];
    if[()~key fallback; :`source`userpass!(`missing;`)];
    `source`userpass!(`adopted;first `$read0 fallback)}

/ The environment variables a sources.csv setting may use as ${VAR}: the
/ directories uqs gives every process (python/uqs/src/uqs/stack/env.py), so
/ a local source can say ${KDBHDB} rather than an absolute path that holds on
/ one machine only. Expanded by .qetl.source when the source connects.
source_settings_path_vars:`UQF_ROOT`TORQDATA`KDBHDB`KDBWDB

/ Load sources.csv - what each external source connects to (#718) - from
/ TorQ's own config layers. .proc.getconfigfile picks it as it picks
/ process.csv, a whole file at a time with no row merging: the application
/ layer's (KDBAPPCONFIG, operator-owned and gitignored) over the service
/ layer's (KDBSERVCONFIG, this tree's scripts/torqconfig) over TorQ's base.
/ uqs's `uqs config sources` selects by the same rule, so both read one file.
/ .
/ No file in any layer is not an error: every source then runs as it did
/ before, on UQF_SOURCE_CRED_<SOURCE> or its fixture. A file that is there
/ and wrong is, and stops the process before any window is fetched.
/ Fleet credentials are untouched: .servers.USERPASS stays TorQ's.
/ @return how many sources the file configures
/ @throws whatever .qetl.source.read_settings throws for a malformed file
load_source_settings:{[]
    / `first`, as torq.q takes process.csv's: getconfig enlists its answer.
    f:hsym first .proc.getconfigfile "sources.csv";
    if[()~key f;
        .qetl.log.ch.info[`config;"no sources.csv in TorQ's config layers - sources use UQF_SOURCE_CRED_<SOURCE> or their fixtures";()!()];
        :0];
    n:.qetl.source.load_settings[f;source_settings_path_vars];
    .qetl.log.ch.info[`config;"source settings loaded";`file`sources!(1_string f;n)];
    n}

\d .
