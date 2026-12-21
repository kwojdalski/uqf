/ torq_tap.q - a generic debug tap: subscribes to some (or, by default,
/ every) table on the tickerplant and logs each incoming batch as it
/ arrives, unmodified - "print out all data being added to kdb". Table
/ filter comes from process.csv's `extras` field (-tables t1 t2 ...), the
/ same convention other processes here already use for CLI flags (e.g.
/ sctp1's -parentproctype); blank/unset means every table. Change it live
/ with `uqs config set tap1 "extras=-tables quote wide_orderbook"` then
/ restart tap1 - no orchestrator-side code needed for the filtering.
/ .
/ Not loaded by src/init.q or anything else uqf itself runs - registered
/ only in the process.csv uqs.stack.runtime.bootstrap() generates on
/ the fly (port {KDBBASEPORT}+28 - see scripts/processes/process_ports.csv).
/ startwithall=0 (a debug utility, not part of the standing demo stack) -
/ start it explicitly with `uqs start tap1`, then watch it with
/ `uqs logs -f tap1`. Each line's `id` field (see
/ stack/logs.py's parse_log_line/_LOG_FIELDS) is the channel, `ipc`; the table
/ that ticked is in the trailing context as table=`quotes, so
/ `uqs logs -f tap1 | grep quotes`-style filtering works even
/ without narrowing the subscription itself.

/ Logging goes through .qetl.log like every other process's. tap1 runs no job,
/ so it does not load uqf's tree - only log.q, which has no load-time
/ dependencies (TorQ's .lg is looked up per call; it loads render.q itself).
if[0=count getenv`UQF_ROOT; '"torq_tap: UQF_ROOT is not set"];
/ `\l` refuses a path holding a space ('nyi): change into the directory, load by name, change back
{[f]
    here:system "cd";
    system "cd ",f;
    r:@[{system "l log.q"; ""};(::);{[e] e}];
    system "cd ",here;
    if[count r; 'r]} getenv[`UQF_ROOT],"/src/etl/core";

/ -verbose and -trace, the same flags every uqf process script takes.
.qetl.log.apply_flags .Q.opt .z.x;

\d .

.qproc.tap.opts:.Q.opt[.z.x];
/ blank symbol = subscribe to every table - same "no filter" convention
/ .sub.subscribe/RDB's own default subtabs already use.
.qproc.tap.tap_tables:$[`tables in key .qproc.tap.opts; `$.qproc.tap.opts[`tables]; `];

.qproc.tap.tickerplanttypes:`segmentedtickerplant;
.qproc.tap.requiredprocs:.qproc.tap.tickerplanttypes;
.qproc.tap.tpconsleep:10;
.qproc.tap.tpcheckcycles:0W;

.qproc.tap.subscribe:{
  / Said rather than returned silently: a tap with nothing to subscribe to
  / otherwise sits idle with no line in its log to say why.
  if[0=count s:.sub.getsubscriptionhandles[.qproc.tap.tickerplanttypes;();()!()];
    .qetl.log.ch.warn[`ipc;"no tickerplant to tap - nothing will arrive";
        enlist[`proctype]!enlist .qproc.tap.tickerplanttypes];
    :()];
  subproc:first s;
  / tap_tables is either the blank atom `` (subscribe to everything) or a
  / symbol vector (from -tables t1 t2 ...) - string of an atom is already
  / flat, string of a vector needs an explicit join, or "," ends up
  / splicing individual characters in among the table names instead of
  / joining them (threw a 'type error the first time this shipped).
  .qetl.log.ch.info[`ipc;"tapping";`tables`publisher!(.qproc.tap.tap_tables;subproc`procname)];
  / setschema=1b (unlike cross1/vectorize1, which pre-define their own
  / namespaced mirror table): tap1 has no local table of its own for any
  / of this - .sub.subscribe's createtables auto-creates a matching empty
  / root-level table per subscribed table, which the underlying dispatch
  / needs to exist before it'll actually call upd (confirmed empirically:
  / without this, subscription "succeeds" and upd works fine when called
  / manually, but never fires for real ticks - no error, just silently
  / dropped).
  r:.sub.subscribe[.qproc.tap.tap_tables;`;1b;0b;subproc];
  / a live schema change: say this tap takes the notice (it only logs it - `upd` prints each batch as it came)
  if[(enlist"1")~getenv`UQF_EXPERIMENTAL_LIVE_SCHEMA; @[{neg[x](`.qtorq.schema.register;`tap1)};subproc`w;{[e] ::}]];
  .qetl.log.ch.dbg[`ipc;"subscribed";enlist[`result]!enlist r];
  r
 };

.qproc.tap.init:{
  / startupdepcycles with 0W cycles blocks forever and says nothing, so say
  / what it is waiting for first - see .qtorq.wait_for_tickerplant.
  .qetl.log.ch.info[`ipc;"waiting for the tickerplant - if this is the last line, it is not running";
      `proctype`retry_s!(.qproc.tap.requiredprocs;.qproc.tap.tpconsleep)];
  .servers.startupdepcycles[.qproc.tap.requiredprocs;.qproc.tap.tpconsleep;.qproc.tap.tpcheckcycles];
  .qetl.log.ch.info[`ipc;"tickerplant is up";()!()];
  .qproc.tap.subscribe[];
 };

\d .

/ Receive every tapped table's ticks and log the table name (in the log
/ line's table= context; its `id` field is the channel, ipc) plus the raw batch, unmodified - .Q.s1 handles whatever
/ shape x happens to arrive in (a table, or a list of columns) without
/ needing to know which.
/ .
/ At INFO on purpose, though it is one line per batch: printing the batches is
/ this process's whole job, it runs only on demand and writes its own log, so
/ at DEBUG `uqs logs -f tap1` would show nothing.
/ .
/ At ROOT, where the tickerplant calls it (scripts/processes/torq_pipeline.q,
/ invariant 5). Everything else this process owns is in .qproc.tap.
upd:{[t;x]
  .qetl.log.ch.info[`ipc;.Q.s1 x;enlist[`table]!enlist t];
 }

/ same reasoning as torq_cross_etl.q/torq_vectorize_etl.q: a real
/ .sub.subscribe subscriber needs .servers.startup[] to open a live,
/ access-listed handle to stp1 - tap1's proctype "metrics" in process.csv
/ (model/registry.py) borrows an already-credentialed type for that.
.servers.CONNECTIONS:.qproc.tap.requiredprocs;
.servers.startup[];
.qproc.tap.init[];

/ The plant sends `(`endofperiod;x;y;z)` and `(`endofday;x;y)` to every
/ subscriber and expects both at ROOT. tap1 is a subscriber like any other,
/ and without these it throws once a period into its own stderr log, where
/ nothing looks. Defined here rather than via
/ .qtorq.install_period_handlers because tap1 does its own subscribing and
/ deliberately does not load the adapter (loads_qtorq=False) - see
/ scripts/processes/torq_pipeline.q, invariant 9, for the reasoning behind
/ the empty bodies.
endofperiod:{[current_period;next_period;data] / noqa: QF016 TorQ endofperiod signature
    .qetl.log.ch.info[`eod;"end of period";`from`to!(current_period;next_period)];
    }

endofday:{[dt;data] .qetl.log.ch.info[`eod;"end of day";enlist[`date]!enlist dt]; } / noqa: QF016 TorQ endofday signature

/ A live schema change's notice: the tap keeps no table of its own that matters, so it logs it.
/ unconditionally: default.q defines a no-op at the root before the -load files
`uqf_schema set {[t;nm;ty] / noqa: QF016 the notice's signature: (table; columns; types)
    .qetl.log.ch.info[`ipc;"the plant added columns to a table";`table`columns!(t;nm)];
    if[.z.w>0; .[{[w;t] neg[w](`.qtorq.schema.ack;t;`tap1;`ok;"")};(.z.w;t);{[e] ::}]];
    ()}
