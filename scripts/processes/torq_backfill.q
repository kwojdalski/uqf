/ torq_backfill.q - run a bounded backfill worker as a discoverable TorQ
/ process.
/ .
/ WHAT THIS FIXES. Backfill workers were spawned ad hoc - `system "q ..."`
/ from a test harness - so a running backfill had no presence in
/ `.servers.SERVERS`. Nothing could find it: a backfill could not be a
/ dependency of anything, and an operator had no way to ask the fleet what
/ was running.
/ .
/ Started through torq.sh with proctype `backfill`, TorQ's own startup
/ registers the process with discovery before this script's last line runs.
/ The registration is not code here - it is a consequence of being a declared
/ process, which is why the fix is a Pipeline entry plus this runner rather
/ than a registration call someone has to remember.
/ .
/ BOUNDED, NOT LONG-RUNNING. A backfill runs a window range and exits, which
/ is the opposite of every other process in the registry. Two consequences
/ are deliberate:
/ .
/   startwithall=0   it must not start with the stack. `uqs start` is
/                    for the streaming fleet; a backfill is a job an operator
/                    or Airflow triggers with a range.
/   exit at the end  the process leaves discovery when it finishes, so the
/                    fleet view shows running backfills and not a graveyard
/                    of completed ones.
/ .
/ WHICH WORKER, AND OVER WHAT RANGE, come from this process's command line,
/ so one script serves every worker. `uqs job backfill` appends them to TorQ's
/ start line through torq.sh's own `-extras`:
/ .
/   -worker   the worker name, e.g. demo_deals_backfill
/   -version  the source_version to record coverage under; optional when the
/             worker declares a default source_version
/   -from     inclusive lower bound, a q timestamp
/   -to       exclusive upper bound
/ .
/   -verbose  optional: switch the DEBUG level on for this process - the parsed
/             flags, the worker's declaration, the windows it will cut, every
/             window as it starts and publishes, and each stage's timing.
/             `uqs --debug job backfill` passes it. Not TorQ's own -debug, which
/             also stops the log going to its file.
/   -trace    optional: switch the TRACE level on - every query the source is
/             sent, the SQL statement or the q lambda and its bounds, before
/             it goes and again with the rows and milliseconds it took - and
/             DEBUG with it, as -verbose does: a query is read beside the window
/             it was sent for. `uqs job backfill --trace` passes it.
/   -on_conflict  optional: upsert, replace, ignore, fill, append or fail - what a
/             write does with a row whose row_key is already there, for this
/             run only, over the worker's declared strategy.
/             `uqs job backfill --on-conflict` passes it.
/   -fill_when  optional, under on_conflict fill only: any (the default) or all - patch a stored row
/             on a gap in any checked column, or only when every one is null (#3486).
/             `uqs job backfill --fill-when` passes it.
/   -fill_columns  optional, under on_conflict fill only: the output columns whose gaps count, as
/             words (`-fill_columns bid ask`) - every column but the key and time when not given.
/             `uqs job backfill --fill-columns` passes it.
/   -window_order  optional: oldest_first (the default) or newest_first - the order this
/             run does its windows in (src/etl/core/window_order.q).
/             `uqs job backfill --window-order` passes it.
/   -max_read_span  optional: a q timespan (0D12:00:00), the most one window may read - the
/             window's width plus its source's read_margin (the reference lookback before
/             it and the horizon reach after it). A run with a window over it is refused
/             before any window, never clipped. `uqs job backfill --max-read-span` passes it.
/   -max_duration  optional: a q timespan (0D00:15, 0D01:00) - how long this run may take, over the worker's declared
/             max_duration. Looked at between windows, never inside one: past it the run ends `failed, or `completed
/             with clipped_to set when the worker declares on_max_duration complete (src/etl/core/bounded_stop.q, #3601).
/             `uqs job backfill --max-duration` passes it.
/   -date_skew  optional: whole days - the days either side of a window the worker's source reads, over the
/             source's declared date_skew, to reach a fill the plant received later than that (#3471).
/             Widening only: under the declaration is refused. `uqs job backfill --date-skew` passes it.
/   -set      optional: KEY=VALUE words (one flag, several words) - process settings for this run only: the
/             q options T and g, and the config settings retry_*, webhook_timeout_ms and hdb_lock_wait_seconds. Over the
/             worker's declared `settings`; q refuses an unknown key or a malformed value, naming the known ones
/             (src/etl/core/run_settings.q, #3480). `uqs job backfill --set KEY=VALUE` passes it.
/   -dates   optional, instead of -from and -to: day words (2026.10.19 2026.11.04 ...) - run [D,D+1) for each day
/             given and no day between, in this one process under one lock; a covered day is skipped and named, and a
/             failed day stops the run. Not with -from or -to (src/etl/core/bounded_days.q, #3481).
/             `uqs job backfill --date D --date D2` passes it.
/   -no_lock  optional: run without the worker's instance lock and the HDB write locks, this run only
/             (see .qetl.io.lift_locks); -lock_reason carries why, hex-encoded.
/             `uqs job backfill --no-lock [--reason TEXT]` passes both.
/   -mode     optional: validate, plan, dry_run or run (the default) - see
/             .qetl.job.bounded.runtime.modes. validate opens nothing and
/             plan writes nothing, but plan reads the coverage ledger and, for
/             a live source, opens it to ask complete_through (#1201); dry_run
/             fetches and writes nothing. `uqs job backfill --mode` passes it.
/   -fixture  optional: let a run with no credential write its source's
/             fixture (#1082) - refused otherwise, outside a dry run.
/             Its coverage is recorded under the release tagged ~fixture.
/             `uqs job backfill --fixture` passes it.
/   -once    optional: run ONE planned window and exit (#2798) - the first window
/             the range still has uncovered, validated, published, checkpointed and
/             covered in the order every window is. The rest stay uncovered for the
/             next run. The process writes <status_dir>/once_<procname>.json and exits
/             done 0, failed 1, stopped 4, or no_work 6 (every window already
/             covered) - .qetl.once, src/etl/core/once.q. `uqs job backfill --once`
/             passes it. Not with -mode validate or plan, which run no window.
/ .
/ -worker, -from and -to are required and refused when absent, and -version
/ unless the worker declares a default. A backfill that defaulted a
/ range would publish the wrong window and record it as covered, which is the
/ failure coverage exists to make impossible.
/ .
/ FLAGS, NOT ENVIRONMENT VARIABLES. They used to be UQF_BACKFILL_WORKER and
/ friends, because torq.sh builds the start line from process.csv and the
/ environment was the one channel that reached the process. torq.sh's
/ `-extras` is the channel meant for this. An exported variable outlives the
/ run it was set for, so the next backfill in the same shell silently reused
/ the last range - the very default this script refuses to have.

\d .

/ The flags this process reads are parsed by .qetl.job.bounded.spec_from_flags
/ in src/etl/core/bounded_flags.q - the one parser scripts/jobs/run_backfill.q
/ uses too, so a command line means the same thing to both.

/ Refuse a per-run flag that an environment variable would silently outrank
/ (#1304). Shared with scripts/jobs/run_backfill.q (#1319): the logic is
/ .qetl.job.bounded.runtime.flag_vs_env, this names the launcher in the text.
/ @param k the config key, `mode or `on_conflict
/ @param v the flag's value, a string
/ @return the flag's value
/ @throws flag_vs_env when the environment holds a different value for k
.qproc.backfill.flag_vs_env:{[k;v] .qetl.job.bounded.runtime.flag_vs_env["torq_backfill";k;v]}

/ Apply -on_conflict, when given, as this run's strategy (see
/ .qetl.job.bounded.runtime.use_on_conflict).
/ @param opts the parsed command line, as .Q.opt returns it
/ @return the strategy in force (what .qetl.cfg.raw answers, not the request),
/ or ` when none was given
.qproc.backfill.use_on_conflict:{[opts] .qetl.job.bounded.runtime.use_on_conflict["torq_backfill";opts]}

/ Apply -mode, when given, as this run's mode (see
/ .qetl.job.bounded.runtime.use_mode).
/ @param opts the parsed command line, as .Q.opt returns it
/ @return the mode this run is in
.qproc.backfill.use_mode:{[opts] .qetl.job.bounded.runtime.use_mode["torq_backfill";opts]}

/ Apply -fixture, when given, as the fixture_writes config override, which
/ .qetl.source.fixture_writes_allowed reads.
/ @param opts the parsed command line, as .Q.opt returns it
/ @return 1b when this run may write a fixture
.qproc.backfill.use_fixture:{[opts]
    if[`fixture in key opts; .qetl.cfg.set_override[`fixture_writes;"1"]];
    .qetl.source.fixture_writes_allowed[]}

/ Log a validate or plan report: one summary line, then the planned windows,
/ capped so a year of hourly windows does not bury the summary.
/ @param worker the worker's name
/ @param r what .qetl.job.bounded.validate or plan_only returned
/ @return the report
.qproc.backfill.report:{[worker;r]
    / plan reads the ledger and may open a live source to ask complete_through (#1201, #3401): only "nothing written" holds for both
    .qetl.log.ch.info[`lifecycle;string[r`state]," - nothing written";(enlist[`worker]!enlist worker),`plan _ r];
    if[not `plan in key r; :r];
    ws:r`plan;
    shown:50&count ws;
    {[worker;w] .qetl.log.ch.info[`lifecycle;"would fetch";(enlist[`worker]!enlist worker),w]}[worker] each shown#ws;
    if[shown<count ws; .qetl.log.ch.info[`lifecycle;"and more windows";(enlist[`worker]!enlist worker),enlist[`count]!enlist count[ws]-shown]];
    r}

/ How many windows [range_from;range_to) cuts into at the worker's width, for
/ the log only - so a reader can see progress against a total.
/ @param spec the run specification
/ @param width the worker's declared window width
/ @return the window count
.qproc.backfill.window_count:{[spec;width]
    / integer div/mod as .qetl.job.bounded.runtime.windows plans: a float ceiling drops a
    / nanosecond tail (#975, #3459)
    span:"j"$spec[`range_to]-spec`range_from;
    w:"j"$width;
    (span div w)+0<span mod w}

/ The HDB this backfill writes into: $KDBHDB, which uqs sets for every
/ process it starts (python/uqs/src/uqs/stack/env.py). Refused when unset
/ rather than falling back to memory: a backfill whose rows live only in
/ its own process loses them at exit while coverage records the range as
/ done, so the next run is idle and the rows never arrive anywhere.
/ @return the HDB root as a file symbol
/ @throws error when KDBHDB is unset
.qproc.backfill.hdb_root:{[]
    d:getenv `KDBHDB;
    if[0=count d; '"torq_backfill: KDBHDB is unset - a backfill writes into the HDB, and cannot tell where it is"];
    hsym `$d}

/ ------------------------------------------------------------ HDB RELOAD
/ .
/ WHEN THE HDB IS TOLD TO RELOAD. It used to be once, after the run: a
/ thirty-day backfill showed nothing in the HDB until its last day was
/ written. Now the HDB writer finishes each day as the run moves past it
/ (.qetl.io.flush), and on_hdb_ready asks .qetl.io.due whether to reload now:
/ not while a partition is still being appended to, and mid-run not within
/ hdb_reload_seconds of the last reload. The run's final call always reloads
/ if anything finished since.

/ Seconds between mid-run reloads: hdb_reload_seconds (UQF_HDB_RELOAD_SECONDS),
/ else 30. 0 reloads at every day the run finishes. Unreadable is the
/ default, not an error - a typo here should not fail a backfill that has
/ rows to write.
/ @return the interval, as a timespan
.qproc.backfill.reload_interval:{[]
    v:.qetl.cfg.raw `hdb_reload_seconds;
    n:$[0=count v; 30; null j:"J"$v; 30; j<0; 30; j];
    n*0D00:00:01}

/ What has been finished and not yet reloaded, and when the last reload was.
.qproc.backfill.reload_state:`dirty`last!(0b;0Np)

/ The HDB manager's on_ready: reload when .qetl.io.due says so. What is
/ written stays owed until every registered HDB has reloaded it (#1084):
/ one that refused or failed is asked again at the next on_ready, and the
/ run's final call that still falls short says so - its rows are on disk
/ and covered, but a running HDB is serving the map from before them.
/ The reload holds the root exclusively (.qtorq.reload_hdb_held, #3106); this runs after flush and
/ finish have given their own hold up, never inside one. A reload or wait that fails is logged
/ and leaves the reload owed.
/ @param status `finished`pending`final from .qetl.io.flush or .qetl.io.finish
/ @return 1b when it asked the HDB to reload
.qproc.backfill.on_hdb_ready:{[status]
    d:.qetl.io.due[.qproc.backfill.reload_state;status;.z.p;.qproc.backfill.reload_interval[]];
    s:d`state;
    if[d`act;
        / taken BEFORE the reload is asked: what it maps is what was on disk then
        asked:.z.p;
        / a reload that threw (timed out behind the EOD fence) is a reload nobody acknowledged: the debt stays
        r:@[.qtorq.reload_hdb_held;.qproc.backfill.hdb_root[];{[e] .qetl.log.ch.err[`storage;"hdb reload failed - still owed";enlist[`error]!enlist e]; `registered`opened`reloaded!1 0 0}];
        s:.qetl.io.acknowledged[s;r];
        / every running HDB has it, with nothing open: queryable now (#1094)
        if[not s`dirty; .qetl.coverage.release_ready asked];
        if[s[`dirty] and status`final;
            .qetl.log.ch.err[`storage;"backfill finished with rows a running hdb has not reloaded - they are on disk and covered, and appear there when it reloads or restarts";r]]];
    `.qproc.backfill.reload_state set s;
    d`act}

/ Point every worker that declares no io of its own at the HDB, partitioned
/ by its source's time column. Here rather than in the worker, because where
/ rows belong is a fact about the stack, not about the worker - the same
/ split as a streaming job's publish, which torq_stream.q wires.
/ @param decl the worker's declaration
/ @return the manager now in .qetl.io.default
.qproc.backfill.use_hdb:{[decl]
    root:.qproc.backfill.hdb_root[];
    col:(.qetl.source.def decl`source)`time_column;
    .qetl.job.bounded.lost.root:root;
    .qetl.io.default:.qetl.io.hdb[root;col],enlist[`on_ready]!enlist .qproc.backfill.on_hdb_ready;
    / yesterday is TorQ's until its end of day has moved it: the wdb's directory says when (#2186)
    if[count wdb:getenv `KDBWDB; .qetl.io.watch_eod[root;hsym `$wdb]];
    if[count logs:getenv `KDBTPLOG; .qetl.io.watch_logs[root;hsym `$logs]];
    / coverage here means written; queryable once the HDBs reload (#1094) - the on_ready above defers it
    .qetl.log.ch.info[`storage;"writing into the HDB";`root`partition_col!(root;col)];
    .qetl.io.default}

/ A run on a key whose coverage its HDBs may not show yet - an earlier run
/ ended before they reloaded - owes them a reload even if it writes nothing,
/ or an idle re-run would leave those windows unqueryable for good (#1094).
/ @param worker the worker being run
/ @return 1b when this run took the debt on
.qproc.backfill.catch_up:{[worker]
    if[not .qetl.job.bounded.runtime.allows`finish_store; :0b];
    cfg:.qetl.job.bounded.def worker;
    v:(.qetl.job.bounded.spec worker)`source_version;
    if[not .qetl.coverage.outstanding[cfg`dataset;cfg`partition;v]; :0b];
    `.qetl.coverage.unready set distinct .qetl.coverage.unready,([] dataset:enlist cfg`dataset; partition:enlist cfg`partition; source_version:enlist v);
    @[`.qproc.backfill.reload_state;`dirty;:;1b];
    .qetl.log.ch.info[`coverage;"coverage the hdb has not loaded yet - this run reloads it";(enlist[`worker]!enlist worker),`dataset`source_version!(cfg`dataset;v)];
    1b}

/ The tickerplant handle the run's progress goes out on (#3602), or 0Ni.
.qproc.backfill.h:0Ni

/ Publish this run's progress to job_metrics when a tickerplant is reachable through .servers; otherwise the sink
/ stays unset and the status file is the whole record. A bounded run is short, so this asks once at the start.
/ @return 1b when the sink is wired
.qproc.backfill.metrics_on:{[]
    h:@[{.servers.gethandlebytype[x;`any]};.qtorq.tp_type;{0Ni}];
    if[not $[-6h=type h; not null h; 0b]; :0b];
    `.qproc.backfill.h set h;
    .qetl.metrics.sink:{[rows] .qtorq.publish_reconnecting[`.qproc.backfill.h;`job_metrics;rows]};
    1b}

/ Run the worker named on the command line, and report what it did.
/ .
/ Errors are caught and logged rather than thrown, so the process exits with
/ a status a caller can read instead of a q error trace. The exit CODE is
/ what Airflow reads (Airflow owns retries), so it must distinguish a
/ failed run from a successful one.
/ @return the run's result dictionary
.qproc.backfill.run:{[]
    t0:.z.p;
    .qetl.log.ch.dbg[`config;"command line";enlist[`args]!enlist .z.x];
    s:.qetl.job.bounded.spec_from_flags .Q.opt .z.x;
    worker:s`worker;
    spec:s`spec;
    .qetl.log.ch.info[`lifecycle;"backfill process starting";(enlist[`worker]!enlist worker),spec];
    decl:.qetl.job.bounded.def worker;
    ns:decl`ns;
    .qetl.log.ch.dbg[`config;"declaration";
        (enlist[`worker]!enlist worker),`ns`source`dataset`width`partition!
            (ns;decl`source;decl`dataset;decl`width;.qetl.job.bounded.partition_of worker)];
    .qetl.log.ch.info[`config;"range";
        (enlist[`worker]!enlist worker),`range_from`range_to`span`width`windows!
            (spec`range_from;spec`range_to;spec[`range_to]-spec`range_from;
             decl`width;.qproc.backfill.window_count[spec;decl`width])];
    oc:.qproc.backfill.use_on_conflict .Q.opt .z.x;
    if[not null oc; .qetl.log.ch.info[`config;"on_conflict for this run";(enlist[`worker]!enlist worker),enlist[`on_conflict]!enlist oc]];
    if[count fp:.qetl.job.bounded.use_fill["torq_backfill";worker;.Q.opt .z.x]; .qetl.log.ch.info[`config;"fill policy for this run";(enlist[`worker]!enlist worker),fp]];
    .qetl.log.ch.info[`config;"window order";(enlist[`worker]!enlist worker),enlist[`window_order]!enlist .qetl.job.bounded.use_window_order["torq_backfill";.Q.opt .z.x]];
    if[not null ml:.qetl.job.bounded.deadline.use["torq_backfill";.Q.opt .z.x]; .qetl.log.ch.info[`config;"max_duration for this run";(enlist[`worker]!enlist worker),enlist[`max_duration]!enlist ml]];
    if[0<ds:.qetl.job.bounded.use_date_skew["torq_backfill";worker;.Q.opt .z.x]; .qetl.log.ch.info[`config;"date_skew widened for this run";(enlist[`worker]!enlist worker),enlist[`date_skew]!enlist ds]];
    if[count st:.qetl.settings.start["torq_backfill";decl`settings;.Q.opt .z.x]; .qetl.log.ch.info[`config;"settings for this run";(enlist[`worker]!enlist worker),(`$"set_",/:string key st)!value st]];
    if[count dy:.qetl.job.bounded.days.use[worker;.Q.opt .z.x]; .qetl.log.ch.info[`config;"only these days, none between";(enlist[`worker]!enlist worker),enlist[`days]!enlist .qetl.job.bounded.days.words dy]];
    md:.qproc.backfill.use_mode .Q.opt .z.x;
    .qetl.log.ch.info[`config;"mode";(enlist[`worker]!enlist worker),enlist[`mode]!enlist md];
    .qetl.io.use_no_lock .Q.opt .z.x;
    if[.qproc.backfill.use_fixture .Q.opt .z.x; .qetl.log.ch.info[`config;"fixture writes allowed for this run";(enlist[`worker]!enlist worker),enlist[`fixture_writes]!enlist 1b]];
    / -once asks for the first planned window only, and there is none to run when nothing runs.
    if[.qetl.once.requested .Q.opt .z.x;
        if[md in .qetl.job.bounded.runtime.read_only_modes;
            '"torq_backfill: -once runs one window, and -mode ",string[md]," runs none"];
        .qetl.job.bounded.once.request worker;
        .qetl.log.ch.info[`config;"once: one planned window";enlist[`worker]!enlist worker]];
    / validate and plan stop here: no HDB and no lock; validate opens no ledger and no source, plan reads the
    / ledger and opens a live source only to ask complete_through (#1201).
    if[md~`validate; :.qproc.backfill.report[worker;.qetl.job.bounded.validate[worker;spec]]];
    / the plan is the windows a run would fetch NOW, so it asks the HDB's manager which days end of day has not
    / handed over (#3499): opening it writes nothing
    if[md~`plan; .qproc.backfill.use_hdb decl; .qetl.job.bounded.require_mounted[worker;spec;.qproc.backfill.hdb_root[]]; :.qproc.backfill.report[worker;.qetl.job.bounded.plan_only[worker;spec]]];
    .qproc.backfill.use_hdb decl;
    / an HDB whose volume is not mounted: refused before a new one is made in the mount point and its days claimed
    .qetl.job.bounded.require_mounted[worker;spec;.qproc.backfill.hdb_root[]];
    / The run ledger, attached HERE and unprotected: the worker's own
    / begin_run tolerates any failure, so a ledger it cannot write - one from
    / before etl_runs gained its range and counts columns - would leave this
    / run untracked without a word. Failing the backfill names the fix
    / (`uqs job runs upgrade`) instead.
    / Not on a dry run, which records no run - attaching can create the ledger.
    if[.qetl.job.bounded.runtime.allows`record_run; .qetl.run.attach[]];
    t1:.z.p;
    (` sv ns,`init)[spec];
    .qproc.backfill.catch_up worker;
    .qetl.log.ch.dbg[`lifecycle;"init done";(enlist[`worker]!enlist worker),enlist[`ms]!enlist .qtorq.elapsed_ms t1];
    t2:.z.p;
    r:(` sv ns,`run)[];
    / No reload here: the run's finish step called on_hdb_ready with final
    / set, which reloads if anything finished since the last one - and what
    / it could not get a running HDB to reload is reported beside the run,
    / apart from whether the rows were written (#1084).
    / An idle run never finishes its store, so what it took on in catch_up
    / is reloaded here; a run that wrote has already released or failed to.
    if[count .qetl.coverage.unready; .qproc.backfill.on_hdb_ready `finished`pending`final!(0;0;1b)];
    r:r,enlist[`hdb_unreloaded]!enlist .qproc.backfill.reload_state`dirty;
    .qetl.log.ch.info[`lifecycle;"backfill process finished";
        (enlist[`worker]!enlist worker),r,`run_ms`total_ms!(.qtorq.elapsed_ms t2;.qtorq.elapsed_ms t0)];
    r}

\d .

/ Load uqf's own tree. Same shape as the ETL pipelines: init.q's \l lines are
/ repo-root-relative and torq.sh does not launch us from the repo root, so cd
/ there and back. system"cd" is q's builtin chdir, not a subshell, so it
/ sticks across the two calls.
/ A load that fails - an unknown -worker, a stale plan, a declaration in the
/ closure that throws - puts the directory back and exits 1 (#3324). It ran
/ outside the trap around the run below, and TorQ's loadf0 only logs a
/ script's error without -stop (which uqs never passes), so the process sat
/ idle with no exit code for `uqs job backfill` or a scheduler to read.
{[uqfroot]
  t0:.z.p;
  cwd:first system"pwd";
  r:@[{[uqfroot]
      if[0=count uqfroot; '"torq_backfill: UQF_ROOT is unset - cannot find the uqf tree to load"];
      -1 string[.z.p]," | torq_backfill: loading uqf tree from ",uqfroot;
      system"cd ",uqfroot;
      system"l src/init.q";
      / Only -worker's declarations and what they reach (#902): a worker never
      / loads, let alone backfills, another.
      if[`worker in key o:.Q.opt .z.x; .qetl.load.only:`$o`worker];
      system"l src/etl/init.q";
      ""};uqfroot;{[e] $[count e; e; "torq_backfill: the uqf tree did not load"]}];
  system"cd ",cwd;
  if[count r; -2 string[.z.p]," | torq_backfill: could not load the uqf tree: ",r," - exiting 1"; exit 1];
  -1 string[.z.p]," | torq_backfill: uqf tree loaded in ",string[`long$(.z.p-t0)%1000000],"ms";
 }[getenv[`UQF_ROOT]];

/ What each external source connects to, from TorQ's config layers (#718).
/ Before any worker runs, so a malformed sources.csv stops the process here.
.qtorq.load_source_settings[];

/ -verbose and -trace before anything else logs, so they cover discovery too.
/ .qetl.log is only defined once the tree above has loaded.
.qetl.log.apply_flags .Q.opt .z.x;
.qetl.log.ch.dbg[`lifecycle;"debug logging on";
    `procname`pid`port`cwd!(.proc.procname;.z.i;system"p";first system"pwd")];

/ Register with discovery before doing any work, so the fleet can see the
/ backfill WHILE it runs rather than only after it finishes. .servers.startup
/ opens and registers the handle using this process's own accesslist
/ credentials, exactly as cross1 does.
/ The identity this process connects to the fleet WITH. Its proctype,
/ backfill, has no password file in TorQ or the starter pack, so TorQ fell
/ back to default.txt - whose user is on no access list - and every
/ connection to an HDB was refused: the rows landed on disk and no HDB
/ reloaded them. The ETL processes' file (metrics.txt) carries the identity
/ the access list already accepts for a process reading the fleet. A
/ deployment that gives backfill, or this procname, a file of its own keeps
/ it. Set before discovery, which is the first connection.
{[]
    specific:(raze {.proc.getconfig["passwords/",(string x),".txt";2]} each .proc.proctype,.proc.procname) except `;
    fallback:hsym `$getenv[`KDBAPPCONFIG],"/passwords/metrics.txt";
    c:.qtorq.credential_from[specific;fallback];
    if[`adopted~c`source; .servers.USERPASS:c`userpass];
    $[`missing~c`source;
        .qetl.log.ch.warn[`config;"no outbound credential for this process type, and none to adopt - connections to the fleet will use TorQ's default and be refused";
            enlist[`looked_for]!enlist 1_string fallback];
        .qetl.log.ch.info[`config;"outbound credential";
            `source`file!(c`source;$[`adopted~c`source; 1_string fallback; "this process type's own"])]];
 }[];

/ Discovery connects a process to the types in .servers.CONNECTIONS only; a backfill's is empty, so it would
/ register for nothing and reload_hdb would find no HDB to tell (#3506).
.qtorq.connect_hdbs[];
.qetl.log.ch.dbg[`ipc;"registering with discovery";()!()];
{[t0]
  / the tickerplant too, so a run's progress can be published (#3602); one that is not running is simply not reached
  `.servers.CONNECTIONS set distinct (@[value;`.servers.CONNECTIONS;`symbol$()]),.qtorq.tp_type;
  .servers.startup[];
  .qproc.backfill.metrics_on[];
  .qetl.log.ch.dbg[`ipc;"registered with discovery";
      `ms`servers!(.qtorq.elapsed_ms t0;count .servers.SERVERS)];
 }[.z.p];

/ Run, then leave. Which terminal states count as success is
/ .qetl.job.bounded.exit_code's to say, not this file's - the states are the
/ framework's vocabulary, and holding the mapping here is how `idle` came to
/ exit 1 while run's own comment called it a success.
/ .Q.trp rather than @[], so a failure carries WHERE it happened: the
/ backtrace is logged with the error, which is the one thing a bare message
/ like 'type cannot tell you after the process has gone.
result:.Q.trp[{.qproc.backfill.run[]};::;{[e;bt]
    .qetl.log.ch.err[`lifecycle;"backfill process failed";enlist[`error]!enlist e];
    .qetl.log.ch.err[`lifecycle;"backtrace";enlist[`trace]!enlist .Q.sbt bt];
    `state`error!(`failed;e)}];
/ -once: the outcome file and the once exit codes (.qetl.once). conclude exits the process;
/ the line below it is only reached where a test has replaced the exit.
if[.qetl.once.requested .Q.opt .z.x;
    {[r] w:`$first (.Q.opt .z.x)`worker;
     .qetl.job.bounded.once.conclude[.qetl.once.context[.qetl.once.instance w;w;`bounded];r]} result];
/ and a success that left the end of its range uncovered exits 1, as `uqs job backfill --wait` does for it (#3317)
code:.qetl.job.bounded.stop.result_code result;
/ A non-zero exit is a run that did not do its job, so it is an ERROR line - at
/ INFO, `state=failed` read as routine in a log filtered for problems.
$[0=code; .qetl.log.ch.info; .qetl.log.ch.err][`lifecycle;"exiting";(`state`code!(result`state;code)),$[`uncovered in key result; enlist[`error]!enlist result`uncovered; ()!()]];
exit code;
