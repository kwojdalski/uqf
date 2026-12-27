// run_backfill.q - run one bounded worker in THIS process, with no TorQ.
//
// WHY THIS EXISTS. `uqs job backfill` launches the worker through torq.sh, which
// starts the SYSTEM q. On macOS that q is arm64, and KX ships odbc.so for
// x86_64 only - so an ODBC-backed worker launched that way can never reach a
// driver, whatever the credential says. Every ODBC source in this tree is a
// DuckDB file, which makes that the normal case rather than an edge one.
//
// scripts/dev/odbc_rosetta.sh builds an x86_64 overlay QHOME that CAN load
// the driver, but its `q` verb only opens a REPL. This script is the missing
// half: the same run the backfill process performs, with nothing TorQ-shaped
// around it, so it can be launched under that overlay.
//
//   scripts/dev/odbc_rosetta.sh backfill crypto_market_data_backfill \
//       -version v2 -from 2026.09.11D21:00 -to 2026.09.11D23:00
//
// or, when no driver is needed (the fixture path):
//
//   q scripts/jobs/run_backfill.q -worker crypto_market_data_backfill \
//       -version v2 -from 2026.09.11D21:00 -to 2026.09.11D23:00 -fixture
//
// -fixture is what lets a run with no credential write the fixture (#1082);
// without it that run is refused.
//
// WHAT IT IS NOT. Not a replacement for `uqs job backfill`, and deliberately
// smaller: it does not register with discovery, does not tell a running HDB
// to reload, and does not read KDBHDB. A DEVELOPMENT aid for the one case the
// fleet path cannot serve - reach a real ODBC driver - and for running a
// worker without a stack at all.
//
// Flags are torq_backfill.q's, so a command line moves between the two
// unchanged. -hdb is the one addition: without it the rows stay in this
// process (.qetl.io.memory) and are gone at exit, which is what you want when
// the question is "does the query work", not "fill the database".
//
// THE LEDGER BELONGS WITH THE DESTINATION (#2844). Coverage says which rows a
// destination holds, and a run plans only what its ledger lacks. So a run with
// no -hdb records into a private status directory, made for it and named in
// the log, never UQF_STATUS_DIR: its claims are for rows nothing keeps, and in
// a shared ledger they made the real fill that followed plan nothing. And a
// run with -hdb needs UQF_STATUS_DIR set: the old default, output/uqs/status,
// is the default stack runtime's, whose claims are for another HDB.
// -mode (validate, plan, dry_run, run), -on_conflict, -fill_when, -fill_columns, -window_order, -date_skew, -max_duration and -set are applied the way
// torq_backfill.q applies them (#1319), by the same functions; -mode plan and
// -mode validate open nothing and write nothing, whatever -hdb says.
//
// -once (#2798) runs the first planned window only and exits with the --once codes: 0 done, 1
// failed, 4 stopped, 6 no work (every window already covered, or the range not complete yet), writing
// <UQF_STATUS_DIR>/once_<worker>.json - the same runner torq_backfill.q uses (.qetl.once).
//
// Run from the repository root: init.q's \l lines are root-relative.

if[not `worker in key .Q.opt .z.x;
    -1 "run_backfill: -worker is required. e.g. -worker crypto_market_data_backfill -version v1 -from 2026.09.11D21:00 -to 2026.09.11D23:00";
    exit 2];

\l src/init.q
\l src/etl/init.q

\d .

/ The flags are torq_backfill.q's, parsed by the same function:
/ .qetl.job.bounded.spec_from_flags. -version may be left out for a worker
/ that declares a default source_version, exactly as on the fleet path.

/ Where rows go: the HDB named by -hdb, or this process's memory.
/ .
/ Partitioned by the SOURCE's time column, exactly as torq_backfill.q's
/ use_hdb does - where rows belong is a fact about the source, not about how
/ the worker was launched.
/ @param opts the parsed command line
/ @param worker the worker about to run
/ @return the io manager now installed as the default
.qdev.runbackfill.use_io:{[opts;worker]
    if[not `hdb in key opts;
        .qetl.log.ch.info[`storage;"writing into this process only - pass -hdb <root> to keep the rows";enlist[`status_dir]!enlist getenv `UQF_STATUS_DIR];
        :.qetl.io.default:.qetl.io.memory];
    root:hsym `$first opts`hdb;
    col:(.qetl.source.def (.qetl.job.bounded.def worker)`source)`time_column;
    .qetl.log.ch.info[`storage;"writing into the HDB";`root`partition_col!(root;col)];
    .qetl.job.bounded.lost.root:root;
    .qetl.io.default:.qetl.io.hdb[root;col]}

/ An HDB whose volume is not mounted: refused, in every mode, before a new one is made in the mount point and its days claimed.
.qdev.runbackfill.require_mounted:{[opts;worker;spec] if[`hdb in key opts; .qetl.job.bounded.require_mounted[worker;spec;hsym `$first opts`hdb]]}

\d .

/ A status directory is required by the lock, the checkpoint and the coverage
/ ledger, and it must be the one that belongs with where the rows go (#2844,
/ THE LEDGER above). No -hdb: a private one, so the claims die with the rows.
/ -hdb: the operator's, refused when unset rather than defaulted to a ledger
/ that another destination's claims fill.
/ The private one is removed at exit, as the rows are gone then (OPSSCR-11): every run
/ used to leave one behind in the temporary directory, a plan or a validate too. Kept
/ only under -once, whose outcome file it holds for whoever reads it.
$[not `hdb in key .Q.opt .z.x;
    [setenv[`UQF_STATUS_DIR;first system "mktemp -d"];
     if[not .qetl.once.requested .Q.opt .z.x;
         .z.exit:{[dir;code] @[system;"rm -rf ",.qetl.job.bounded.state.shell_word dir;::];}[getenv `UQF_STATUS_DIR]]; / noqa: QF016 .z.exit takes the exit code
     -1 "run_backfill: no -hdb - the rows stay in this process, and their coverage goes to a private status directory no other run reads",
        $[.qetl.once.requested .Q.opt .z.x; ""; ", removed at exit"],": ",getenv `UQF_STATUS_DIR];
  ""~getenv `UQF_STATUS_DIR;
    [-1 "run_backfill: -hdb needs UQF_STATUS_DIR - set it to the status directory that belongs with ",(first (.Q.opt .z.x)`hdb),
        ": its coverage ledger says which rows that HDB holds, and a run plans only what it lacks";
     exit 2];
  ::];
/ as one shell word: a status directory with a space made mkdir two directories (GH2-16)
.qetl.job.bounded.state.ensure_dir getenv `UQF_STATUS_DIR;

/ Caught rather than thrown: a bad flag reaching q's own handler prints a
/ trace and exits 0, which is the worst of both - it looks like a clean run
/ to a shell and like a crash to a reader.
s:@[.qetl.job.bounded.spec_from_flags;.Q.opt .z.x;{[e] -1 e; exit 2}];
worker:s`worker;
ns:(.qetl.job.bounded.def worker)`ns;

.qetl.log.ch.info[`lifecycle;"run_backfill starting";(enlist[`worker]!enlist worker),s`spec];
if[`fixture in key .Q.opt .z.x; .qetl.cfg.set_override[`fixture_writes;"1"]];
/ -on_conflict then -mode, as torq_backfill.q does, and BEFORE any io is
/ opened: a bad value, or a variable that outranks the flag, is refused here
/ rather than ignored (#1319). A -mode plan the script dropped wrote rows
/ into the -hdb root.
@[{[w;o] .qetl.job.bounded.runtime.use_on_conflict["run_backfill";o]; .qetl.job.bounded.use_fill["run_backfill";w;o]; .qetl.job.bounded.use_window_order["run_backfill";o]; .qetl.job.bounded.use_date_skew["run_backfill";w;o]; .qetl.job.bounded.deadline.use["run_backfill";o]; .qetl.settings.start["run_backfill";(.qetl.job.bounded.def w)`settings;o]; .qetl.job.bounded.days.use[w;o]; .qetl.job.bounded.runtime.use_mode["run_backfill";o]; .qetl.io.use_no_lock o}[worker];
    .Q.opt .z.x;{[e] -1 e; exit 2}];
/ A read-only mode stops here: nothing written - plan still reads the ledger and opens a live source to ask
/ complete_through (#1201, #3401).
md:.qetl.job.bounded.runtime.mode[];
/ -once asks for the first planned window, and a read-only mode runs none: refused, as torq_backfill.q
/ refuses it, rather than ignored (GH2-9).
if[(.qetl.once.requested .Q.opt .z.x) and md in .qetl.job.bounded.runtime.read_only_modes;
    -1 "run_backfill: -once runs one window, and -mode ",string[md]," runs none";
    exit 2];
/ A plan asks the manager which days end of day has not handed over, as the run will (#3499): opening it writes nothing.
if[md~`plan; .qdev.runbackfill.use_io[.Q.opt .z.x;worker]];
if[md in `validate`plan;
    / Caught like the flag refusals above (#1373): validate and plan_only throw
    / on their first refusal - an unaligned range, a bad source row - and an
    / untrapped throw is a raw trace, or a debug prompt on a terminal.
    r:@[{[w;sp;m] $[m~`validate; .qetl.job.bounded.validate[w;sp]; [.qdev.runbackfill.require_mounted[.Q.opt .z.x;w;sp]; .qetl.job.bounded.plan_only[w;sp]]]}[worker;s`spec];
        md;{[e] -1 "run_backfill: ",e; exit 2}];
    .qetl.log.ch.info[`lifecycle;string[md]," - nothing written";(enlist[`worker]!enlist worker),`plan _ r];
    exit 0];
/ -once: the first planned window only, as torq_backfill.q does (#2798). A read-only mode ran no window.
if[.qetl.once.requested .Q.opt .z.x; .qetl.job.bounded.once.request worker];
.qdev.runbackfill.use_io[.Q.opt .z.x;worker];

/ A last, ignored parameter so {...}[ns;spec;w] is a PROJECTION: .Q.trp calls
/ what it is given with one argument, and a lambda with every parameter
/ supplied is a finished value, which .Q.trp refuses with a bare 'type.
/ The refusal of an unmounted HDB is inside it, so that -once writes its outcome file for it too.
result:.Q.trp[{[ns;spec;w;ignored] .qdev.runbackfill.require_mounted[.Q.opt .z.x;w;spec]; (` sv ns,`init)[spec]; (` sv ns,`run)[]}[ns;s`spec;worker];::;
    {[e;bt]
        .qetl.log.ch.err[`lifecycle;"run failed";enlist[`error]!enlist e];
        .qetl.log.ch.err[`lifecycle;"backtrace";enlist[`trace]!enlist .Q.sbt bt];
        `state`error!(`failed;e)}];

.qetl.log.ch.info[`lifecycle;"run_backfill finished";(enlist[`worker]!enlist worker),result];
/ -once: the outcome file and the once exit codes (.qetl.once); conclude exits the process.
if[.qetl.once.requested .Q.opt .z.x;
    .qetl.job.bounded.once.conclude[.qetl.once.context[worker;worker;`bounded];result]];
/ a success that left the end of its range uncovered exits 1, as `uqs job backfill --wait` does for it (#3317)
code:.qetl.job.bounded.stop.result_code result;
if[`uncovered in key result; .qetl.log.ch.err[`lifecycle;"the range is not covered to its end";(enlist[`worker]!enlist worker),enlist[`error]!enlist result`uncovered]];
exit code;
